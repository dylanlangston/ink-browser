local V = dofile('src/js/values.lua')
local URL = dofile('src/url.lua')

local Fetch = {}

local function native(rt, fn, name, length)
  return V.native(rt, fn, name, length or 0)
end

local function str(rt, value)
  if value == nil then
    return 'undefined'
  end
  return V.to_string(rt, value)
end

local function make_deferred(rt)
  local ctor = rawget(rt.global.props, 'Promise')
  if not ctor then
    return nil
  end
  local resolve_fn, reject_fn
  local executor = native(rt, function(_, _, args)
    resolve_fn, reject_fn = args[1], args[2]
    return V.UNDEF
  end, '', 2)
  local promise = rt.call(ctor, V.UNDEF, { executor })
  return promise, resolve_fn, reject_fn
end

local function resolved(rt, value)
  local ctor = rawget(rt.global.props, 'Promise')
  if not ctor then
    return value
  end
  local resolve = V.get(rt, ctor, 'resolve')
  if V.is_function(resolve) then
    return rt.call(resolve, ctor, { value })
  end
  return value
end

local function rejected(rt, err)
  local ctor = rawget(rt.global.props, 'Promise')
  if not ctor then
    return V.NULL
  end
  local reject = V.get(rt, ctor, 'reject')
  if V.is_function(reject) then
    return rt.call(reject, ctor, { err })
  end
  return V.NULL
end

local function header_map(headers)
  local out = {}
  if type(headers) == 'table' then
    for k, v in pairs(headers) do
      if type(v) == 'string' then
        out[tostring(k):lower()] = v
      end
    end
  end
  return out
end

local function make_headers(rt, map)
  local obj = V.new_object(rt, rt.Object_proto, 'Headers')
  V.set(
    rt,
    obj,
    'get',
    native(rt, function(_, _, args)
      local name = str(rt, args[1] or ''):lower()
      local value = map[name]
      return value or V.NULL
    end, 1)
  )
  V.set(
    rt,
    obj,
    'has',
    native(rt, function(_, _, args)
      return map[str(rt, args[1] or ''):lower()] ~= nil
    end, 1)
  )
  return obj
end

local function make_response(rt, status, url, headers, body)
  local map = header_map(headers)
  local data = {
    status = tonumber(status) or 0,
    statusText = tonumber(status) == 200 and 'OK' or '',
    url = url or '',
    body = type(body) == 'string' and body or '',
    headers = make_headers(rt, map),
  }
  local function get(key)
    if key == 'ok' then
      return data.status >= 200 and data.status < 300
    elseif key == 'status' then
      return data.status
    elseif key == 'statusText' then
      return data.statusText
    elseif key == 'url' then
      return data.url
    elseif key == 'headers' then
      return data.headers
    elseif key == 'bodyUsed' then
      return false
    elseif key == 'redirected' then
      return false
    elseif key == 'type' then
      return 'basic'
    end
    return V.NOTFOUND
  end
  local obj = V.new_host(rt, 'Response', data, function(d, key)
    return get(key)
  end, nil)
  V.set(
    rt,
    obj,
    'text',
    native(rt, function()
      return resolved(rt, data.body)
    end, 'text', 0)
  )
  V.set(
    rt,
    obj,
    'json',
    native(rt, function()
      local json = rawget(rt.global.props, 'JSON')
      local parse = json and V.get(rt, json, 'parse')
      if not V.is_function(parse) then
        return rejected(rt, V.make_error(rt, 'SyntaxError', 'bad JSON'))
      end
      local ok, value = pcall(function()
        return rt.call(parse, json, { data.body })
      end)
      if ok then
        return resolved(rt, value)
      end
      local err = type(value) == 'table' and value.__js_error and value.value or value
      return rejected(rt, err)
    end, 'json', 0)
  )
  return obj
end

function Fetch.install(rt, doc, ctx, client)
  local function fetch_native(_, _, args)
    local raw = str(rt, args[1] or '')
    local url = URL.resolve(doc.base or '', raw)
    if not ctx or not ctx.net or not URL.is_web(url) then
      return rejected(rt, V.make_error(rt, 'TypeError', 'Failed to fetch'))
    end
    local opts = args[2]
    local method, headers, body = 'GET', {}, nil
    if V.is_object(opts) then
      local m = V.get(rt, opts, 'method')
      if m ~= nil and m ~= V.UNDEF and m ~= V.NULL then
        method = str(rt, m):upper()
      end
      local h = V.get(rt, opts, 'headers')
      if V.is_object(h) then
        local header_count, header_bytes = 0, 0
        for _, key in ipairs(V.keys(rt, h)) do
          local value = V.get(rt, h, key)
          if value ~= nil and value ~= V.UNDEF and value ~= V.NULL then
            local name = str(rt, key)
            local text = str(rt, value)
            if
              header_count < 32
              and header_bytes + #name + #text <= 4096
              and #name <= 128
              and #text <= 1024
              and not name:find('[\r\n%z]')
              and not text:find('[\r\n%z]')
            then
              headers[name] = text
              header_count = header_count + 1
              header_bytes = header_bytes + #name + #text
            end
          end
        end
      end
      local b = V.get(rt, opts, 'body')
      if b ~= nil and b ~= V.UNDEF and b ~= V.NULL then
        body = str(rt, b)
      end
    end
    if body and #body > 131072 then
      return rejected(rt, V.make_error(rt, 'TypeError', 'Request body too large'))
    end
    local promise, resolve_fn, reject_fn = make_deferred(rt)
    if not promise then
      return V.NULL
    end
    client.request(url, {
      method = method == 'GET' and nil or method,
      body = body,
      headers = headers,
      timeout_ms = 30000,
    }, function(resp_body, err, resp_headers, _nbytes, status, final_url)
      if err then
        if reject_fn then
          pcall(function()
            rt.call(
              reject_fn,
              V.UNDEF,
              { V.make_error(rt, 'TypeError', 'Failed to fetch: ' .. tostring(err)) }
            )
          end)
        end
        return
      end
      local response = make_response(rt, status, final_url or url, resp_headers, resp_body or '')
      if resolve_fn then
        pcall(function()
          rt.call(resolve_fn, V.UNDEF, { response })
        end)
      end
    end)
    return promise
  end
  V.set(rt, rt.global, 'fetch', native(rt, fetch_native, 'fetch', 2))
end

return Fetch
