-- HTTP client over ctx.net: headers, redirects, saved files and cancellation.
local URL = dofile('src/url.lua')
local LOG = dofile('src/log.lua')
local Cookies = dofile('src/cookies.lua')
local Cache = dofile('src/http_cache.lua')
local Charset = dofile('src/charset.lua')

local Net = {}

Net.ACCEPT = 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
Net.USER_AGENT = 'Opera/9.80 (Android; Opera Mini/7.5.54678/28.2555; U; en) Presto/2.10.289 Version/12.02'
Net.DESKTOP_USER_AGENT =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
Net.MAX_REDIRECTS = 8
Net.CHUNK = 65536
Net.BUSY_DELAY = 150
Net.MAX_BUSY = 80

function Net.auth(ctx, user, pass)
  if not user or user == '' then
    return nil
  end
  return 'Basic ' .. ctx.base64:encode(user .. ':' .. (pass or ''))
end

Net.header = function(headers, name)
  if not headers then
    return nil
  end
  for k, v in pairs(headers) do
    if tostring(k):lower() == name:lower() then
      return v
    end
  end
end

local read_all = function(reader, name, size)
  local parts, at = {}, 0
  while at < size do
    local data = reader:read(name, at, math.min(Net.CHUNK, size - at))
    if not data or data == '' then
      break
    end
    parts[#parts + 1] = data
    at = at + #data
  end
  return table.concat(parts)
end

local saved_file = function(ctx, save, headers, status, done)
  local reader = save.to == 'storage' and ctx.storage or ctx.files
  local ok, size = pcall(function()
    return tonumber(reader:size(save.name) or 0)
  end)
  if not ok or not size then
    LOG.warn('net', 'save size failed ' .. tostring(save.name))
    return done(nil, 'io_error')
  end
  if size > (save.max_bytes or 786432) then
    pcall(function()
      reader:remove(save.name)
    end)
    return done(nil, 'too_large', headers, size, status)
  end
  if save.keep then
    return done(nil, nil, headers, size, status)
  end
  local fine, data = pcall(read_all, reader, save.name, size)
  pcall(function()
    reader:remove(save.name)
  end)
  if not fine or data == '' then
    return done(nil, 'io_error')
  end
  done(data, nil, headers, nil, status)
end

local host_error = function(resp)
  local why = resp.err
  if why == 'limit_exceeded' or why == 'out_of_memory' then
    return 'too_large'
  end
  return 'network'
end

function Net.get(ctx, url, opts, cb)
  opts = opts or {}
  local headers =
    { ['Accept'] = opts.accept or Net.ACCEPT, ['User-Agent'] = opts.user_agent or Net.USER_AGENT }
  for k, v in pairs(opts.headers or {}) do
    headers[k] = v
  end
  local auth = Net.auth(ctx, opts.user, opts.pass)
  if auth then
    headers['Authorization'] = auth
  end
  local fixed_ua = opts.headers ~= nil and Net.header(opts.headers, 'User-Agent') ~= nil
  local fixed_cookie = opts.headers ~= nil and Net.header(opts.headers, 'Cookie') ~= nil
  local fixed_cond = opts.headers ~= nil
    and (
      Net.header(opts.headers, 'If-None-Match') ~= nil
      or Net.header(opts.headers, 'If-Modified-Since') ~= nil
    )
  local settled, hops, cancelled, job, busies = false, 0, false, nil, 0
  local method, payload = opts.method, opts.body
  local final_url = url
  local retried_cache = false
  local function remove_save()
    if opts.save and opts.save.to ~= 'storage' and ctx and ctx.files then
      pcall(function()
        ctx.files:remove(opts.save.name)
      end)
    end
  end
  local function done(body, err, resp_headers, nbytes, status, at_url)
    if settled or cancelled then
      return
    end
    settled = true
    job = nil
    if cb then
      cb(body, err, resp_headers, nbytes, status, at_url or final_url)
    end
  end
  local send
  local function response(target, resp)
    if settled or cancelled then
      return
    end
    if not resp then
      LOG.error('net', 'no response ' .. target)
      return done(nil, 'network')
    end
    if resp.headers then
      pcall(Cookies.capture, ctx, target, resp.headers)
    end
    if resp.ok == false then
      LOG.warn('net', 'failed ' .. target .. ' ' .. tostring(resp.err))
      return done(nil, host_error(resp), resp.headers, resp.bytes, tonumber(resp.status))
    end
    if resp.err then
      LOG.warn('net', 'error ' .. target .. ' ' .. tostring(resp.err))
      return done(nil, host_error(resp), resp.headers, resp.bytes, tonumber(resp.status))
    end
    local st = tonumber(resp.status) or 0
    local loc = st >= 300 and st < 400 and Net.header(resp.headers, 'location')
    if loc and opts.follow ~= false then
      LOG.debug('net', 'redirect ' .. target .. ' -> ' .. loc)
      if hops >= Net.MAX_REDIRECTS then
        return done(nil, 'too_many_redirects')
      end
      hops = hops + 1
      local next_url = URL.resolve(target, loc)
      final_url = next_url
      if URL.origin(next_url) ~= URL.origin(target) then
        headers['Authorization'] = nil
        headers['Cookie'] = nil
      end
      if st == 303 or (method == 'POST' and st ~= 307 and st ~= 308) then
        method, payload = nil, nil
        headers['Content-Type'] = nil
      end
      return send(next_url)
    end
    if st == 401 or st == 403 then
      LOG.warn('net', 'auth ' .. st .. ' ' .. target)
      return done(nil, 'auth')
    end
    if st >= 400 then
      LOG.warn('net', 'http ' .. st .. ' ' .. target)
      return done(nil, 'http_' .. st)
    end
    local get_request = method == nil or method == 'GET'
    if st == 304 and get_request and opts.cache ~= false then
      local entry = Cache.lookup(ctx, target)
      if entry then
        Cache.refresh(ctx, entry, resp.headers)
        local rbody, rerr, rheaders, rbytes, rstatus = Cache.replay(ctx, entry, opts.save)
        if not rerr then
          if not opts.save and type(rbody) == 'string' then
            local charset = Charset.from_headers(rheaders)
            if charset then
              rbody = Charset.decode(rbody, charset)
            end
          end
          return done(rbody, nil, rheaders, rbytes, rstatus)
        end
        LOG.warn('net', 'cache replay failed ' .. target .. ' ' .. tostring(rerr))
        Cache.remove(ctx, target)
        headers['If-None-Match'] = nil
        headers['If-Modified-Since'] = nil
        remove_save()
        if not retried_cache then
          retried_cache = true
          return send(target)
        end
      end
    end
    if opts.save then
      if resp.saved == false then
        LOG.warn('net', 'save failed ' .. target)
        return done(nil, 'io_error')
      end
      if get_request and st == 200 and opts.cache ~= false and opts.save.to ~= 'storage' then
        local reader = ctx.files
        local size = 0
        pcall(function()
          size = tonumber(reader:size(opts.save.name) or 0)
        end)
        if size > 0 and size <= Cache.MAX_ENTRY_BYTES then
          pcall(Cache.store, ctx, target, resp.headers, st, opts.save.name, size, true)
        end
      end
      return saved_file(ctx, opts.save, resp.headers, st, done)
    end
    local body = resp.body or ''
    if get_request and st == 200 and opts.cache ~= false and type(body) == 'string' then
      pcall(Cache.store, ctx, target, resp.headers, st, body, #body, false)
      local charset = Charset.from_headers(resp.headers)
      if charset then
        body = Charset.decode(body, charset)
      end
    end
    done(body, nil, resp.headers, resp.bytes, st)
  end
  send = function(target)
    if settled or cancelled then
      return
    end
    remove_save()
    if (method == nil or method == 'GET') and opts.cache ~= false and not fixed_cond then
      local fresh = Cache.fresh(ctx, target)
      if fresh then
        local rbody, rerr, rheaders, rbytes, rstatus = Cache.replay(ctx, fresh, opts.save)
        if not rerr then
          if not opts.save and type(rbody) == 'string' then
            local charset = Charset.from_headers(rheaders)
            if charset then
              rbody = Charset.decode(rbody, charset)
            end
          end
          return done(rbody, nil, rheaders, rbytes or fresh.size, rstatus or 200)
        end
        LOG.warn('net', 'cache replay failed ' .. target .. ' ' .. tostring(rerr))
        Cache.remove(ctx, target)
        remove_save()
      end
    end
    if opts.user_agent_for and not fixed_ua then
      local ok_ua, ua = pcall(opts.user_agent_for, target)
      if ok_ua and ua then
        headers['User-Agent'] = ua
      end
    end
    if not fixed_cookie and opts.cookies ~= false then
      local cookie = Cookies.header(ctx, target)
      headers['Cookie'] = cookie
    end
    if not fixed_cond then
      headers['If-None-Match'] = nil
      headers['If-Modified-Since'] = nil
      if method == nil or method == 'GET' then
        if opts.cache ~= false then
          local cond = Cache.conditional_headers(ctx, target)
          for k, v in pairs(cond or {}) do
            headers[k] = v
          end
        end
      end
    end
    local req = { url = target, headers = headers, timeout_ms = opts.timeout_ms or 30000 }
    if method then
      req.method = method
    end
    if payload then
      req.body = payload
    end
    if opts.save then
      req.save = opts.save
    end
    local ok, started, start_err = pcall(ctx.net.request, ctx.net, req, function(_, resp)
      job = nil
      response(target, resp)
    end)
    if not ok then
      if settled then
        error(started, 0)
      end
      LOG.warn('net', 'request error ' .. target .. ' ' .. tostring(started))
      return done(nil, 'network')
    end
    if settled or cancelled then
      return
    end
    if not started then
      if start_err == 'busy' and busies < Net.MAX_BUSY then
        busies = busies + 1
        LOG.debug('net', 'busy, retrying ' .. target)
        local ok_after = pcall(ctx.after, ctx, Net.BUSY_DELAY, function()
          if not settled and not cancelled then
            send(target)
          end
        end)
        if not ok_after then
          done(nil, 'network')
        end
        return
      end
      LOG.warn('net', 'start failed ' .. target .. ' ' .. tostring(start_err))
      return done(nil, 'network')
    end
    busies = 0
    job = started
  end
  send(url)
  return function()
    cancelled = true
    if job and job.cancel then
      pcall(job.cancel, job)
    end
    job = nil
  end
end

return Net
