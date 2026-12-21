local V = dofile('src/js/values.lua')
local URL = dofile('src/url.lua')

local XHR = {}

local function native(rt, fn, name, length)
  return V.native(rt, fn, name, length or 0)
end

local function str(rt, value)
  if value == nil then
    return 'undefined'
  end
  return V.to_string(rt, value)
end

local function make_event(rt, kind, target)
  local ev = V.new_object(rt, rt.Object_proto, 'Event')
  V.set(rt, ev, 'type', kind)
  V.set(rt, ev, 'target', target)
  V.set(rt, ev, 'currentTarget', target)
  V.set(rt, ev, 'bubbles', false)
  V.set(rt, ev, 'cancelable', false)
  V.set(rt, ev, 'defaultPrevented', false)
  return ev
end

function XHR.install(rt, doc, ctx, client, page)
  local proto = V.new_object(rt, rt.Object_proto, 'XMLHttpRequest')
  local methods = {}

  local function fire(data, kind)
    local ev = make_event(rt, kind, data.obj)
    local prop = rawget(data.obj.props, 'on' .. kind)
    if V.is_function(prop) then
      pcall(function()
        rt.call(prop, data.obj, { ev })
      end)
    end
    local list = data.listeners[kind]
    if list then
      for _, fn in ipairs(list) do
        if V.is_function(fn) then
          pcall(function()
            rt.call(fn, data.obj, { ev })
          end)
        end
      end
    end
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

  local function complete(data, status, headers, body, err)
    if data.aborted or (page and page.cancelled) then
      return
    end
    if err then
      data.status = 0
      data.statusText = ''
      data.responseText = ''
      data.response = ''
      data.responseHeaders = {}
      data.readyState = 4
      fire(data, 'readystatechange')
      fire(data, 'error')
      fire(data, 'loadend')
      return
    end
    data.status = tonumber(status) or 0
    data.statusText = data.status == 200 and 'OK' or ''
    data.responseHeaders = header_map(headers)
    data.responseText = type(body) == 'string' and body or ''
    data.response = data.responseText
    data.responseURL = data.url or ''
    data.readyState = 2
    fire(data, 'readystatechange')
    if data.aborted then
      return
    end
    data.readyState = 3
    fire(data, 'readystatechange')
    if data.aborted then
      return
    end
    data.readyState = 4
    fire(data, 'readystatechange')
    fire(data, 'load')
    fire(data, 'loadend')
  end

  methods.open = native(rt, function(_, this, args)
    local data = this.host.data
    if data.entry then
      data.entry.cancel()
      data.entry = nil
    end
    local method = str(rt, args[1] or 'GET'):upper()
    local raw = str(rt, args[2] or '')
    local resolved = URL.resolve(doc.base or '', raw)
    if not URL.is_web(resolved) then
      resolved = nil
    end
    data.method = method
    data.url = resolved
    data.requestHeaders = {}
    data.requestBytes = 0
    data.responseHeaders = {}
    data.responseText = ''
    data.response = ''
    data.status = 0
    data.statusText = ''
    data.aborted = false
    data.sent = false
    data.readyState = 1
    return V.UNDEF
  end, 2)

  methods.setRequestHeader = native(rt, function(_, this, args)
    local data = this.host.data
    if data.sent or data.readyState ~= 1 then
      return V.UNDEF
    end
    local name = str(rt, args[1] or '')
    local value = str(rt, args[2] or '')
    if name == '' or #name > 128 or #value > 1024 or name:find('[\r\n%z]') or value:find('[\r\n%z]') then
      return V.UNDEF
    end
    local count = 0
    for _ in pairs(data.requestHeaders) do
      count = count + 1
    end
    if count >= 32 or data.requestBytes + #name + #value > 4096 then
      return V.UNDEF
    end
    local existing = data.requestHeaders[name]
    if existing then
      data.requestHeaders[name] = existing .. ', ' .. value
    else
      data.requestHeaders[name] = value
    end
    data.requestBytes = data.requestBytes + #name + #value
    return V.UNDEF
  end, 2)

  methods.send = native(rt, function(_, this, args)
    local data = this.host.data
    if data.readyState ~= 1 or data.sent then
      V.throw(rt, V.make_error(rt, 'InvalidStateError', 'XMLHttpRequest is not open'))
    end
    if not data.url then
      data.readyState = 4
      fire(data, 'readystatechange')
      fire(data, 'error')
      fire(data, 'loadend')
      return V.UNDEF
    end
    data.sent = true
    local body = args[1]
    if body == nil or body == V.UNDEF or body == V.NULL then
      body = nil
    else
      body = str(rt, body)
    end
    if data.method == 'GET' or data.method == 'HEAD' then
      body = nil
    end
    if body and #body > 131072 then
      data.readyState = 4
      fire(data, 'readystatechange')
      fire(data, 'error')
      fire(data, 'loadend')
      return V.UNDEF
    end
    local headers = {}
    for k, v in pairs(data.requestHeaders) do
      headers[k] = v
    end
    local entry
    entry = client.request(data.url, {
      method = data.method == 'GET' and nil or data.method,
      body = body,
      headers = headers,
      timeout_ms = 30000,
    }, function(resp_body, err, resp_headers, _nbytes, status, final_url)
      if data.entry ~= nil and data.entry ~= entry then
        return
      end
      data.entry = nil
      if final_url then
        data.url = final_url
      end
      complete(data, status, resp_headers, resp_body, err)
    end)
    if not entry.finished then
      data.entry = entry
    end
    if data.aborted then
      entry.cancel()
    end
    return V.UNDEF
  end, 1)

  methods.abort = native(rt, function(_, this)
    local data = this.host.data
    data.aborted = true
    if data.entry then
      data.entry.cancel()
      data.entry = nil
    end
    data.readyState = 0
    data.status = 0
    data.statusText = ''
    data.responseText = ''
    data.response = ''
    return V.UNDEF
  end, 0)

  methods.getResponseHeader = native(rt, function(_, this, args)
    local data = this.host.data
    local name = str(rt, args[1] or ''):lower()
    local value = data.responseHeaders[name]
    return value or V.NULL
  end, 1)

  methods.getAllResponseHeaders = native(rt, function(_, this)
    local data = this.host.data
    local keys = {}
    for k in pairs(data.responseHeaders) do
      keys[#keys + 1] = k
    end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
      parts[#parts + 1] = k .. ': ' .. data.responseHeaders[k] .. '\r\n'
    end
    return table.concat(parts)
  end, 0)

  methods.addEventListener = native(rt, function(_, this, args)
    local data = this.host.data
    local kind = str(rt, args[1] or '')
    data.listeners[kind] = data.listeners[kind] or {}
    data.listeners[kind][#data.listeners[kind] + 1] = args[2]
    return V.UNDEF
  end, 2)

  methods.removeEventListener = native(rt, function(_, this, args)
    local data = this.host.data
    local list = data.listeners[str(rt, args[1] or '')]
    if list then
      for i, fn in ipairs(list) do
        if fn == args[2] then
          table.remove(list, i)
          break
        end
      end
    end
    return V.UNDEF
  end, 2)

  for name, fn in pairs(methods) do
    V.set(rt, proto, name, fn)
  end
  for name, value in pairs({ UNSENT = 0, OPENED = 1, HEADERS_RECEIVED = 2, LOADING = 3, DONE = 4 }) do
    V.set(rt, proto, name, value)
  end

  local function get(data, key)
    if key == 'readyState' then
      return data.readyState
    elseif key == 'status' then
      return data.status
    elseif key == 'statusText' then
      return data.statusText
    elseif key == 'responseText' then
      return data.responseText
    elseif key == 'response' then
      return data.response
    elseif key == 'responseURL' then
      return data.responseURL or ''
    elseif key == 'responseType' then
      local v = rawget(data.obj.props, 'responseType')
      return v == nil and '' or v
    end
    return V.NOTFOUND
  end

  local function XHR_ctor()
    local data = {
      readyState = 0,
      status = 0,
      statusText = '',
      responseText = '',
      response = '',
      responseHeaders = {},
      requestHeaders = {},
      requestBytes = 0,
      listeners = {},
      aborted = false,
      sent = false,
    }
    local obj = V.new_host(rt, 'XMLHttpRequest', data, get, nil)
    data.obj = obj
    obj.proto = proto
    return obj
  end
  local ctor = native(rt, XHR_ctor, 'XMLHttpRequest', 0)
  V.set(rt, proto, 'constructor', ctor)
  V.set(rt, ctor, 'prototype', proto)
  V.set(rt, rt.global, 'XMLHttpRequest', ctor)
  local _ = ctx
end

return XHR
