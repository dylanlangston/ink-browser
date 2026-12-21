local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local URL = dofile('src/url.lua')
local Settings = dofile('src/settings.lua')
local NET = dofile('src/net.lua')
local Stream = dofile('src/stream.lua')
local LOG = dofile('src/log.lua')
local Name = dofile('src/download_name.lua')

local Downloads = {}

Downloads.MAX_BYTES = 8388608
Downloads.CHUNK = 32768

local job, gen, counter = nil, 0, 0

local function ua_for(url)
  if Settings.desktop_for(S.settings, URL.host(url)) then
    return NET.DESKTOP_USER_AGENT
  end
  return NET.USER_AGENT
end

local function remove(name)
  if name then
    pcall(function()
      S.ctx.files:remove(name)
    end)
  end
end

local function invalidate()
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
end

function Downloads.choose_name(headers, url, opts)
  return Name.choose(headers, url, opts)
end

function Downloads.should_save(headers, force)
  return Name.should_save(headers, force)
end

function Downloads.save(ctx, temp, headers, url, opts)
  opts = opts or {}
  local limit = opts.max_bytes or Downloads.MAX_BYTES
  local reader = Stream.reader(ctx, temp)
  local size = reader.size
  if size > limit then
    return nil, 'too_large'
  end
  local name = Name.choose(headers, url, opts)
  local dest = name
  local function remove_dest()
    if dest then
      local target = dest
      dest = nil
      pcall(function()
        ctx.files:remove(target)
      end)
    end
  end
  Async.on_cancel(remove_dest)
  if size == 0 then
    local ok, result = pcall(function()
      return ctx.files:write(name, '')
    end)
    if not ok or result == false then
      remove_dest()
      return nil, 'io_error'
    end
    dest = nil
    return name, 0
  end
  local writer = Stream.writer(ctx, name)
  local total = 0
  while true do
    Async.checkpoint()
    local data = reader:read(Downloads.CHUNK)
    if not data then
      break
    end
    local ok = writer:write(data)
    if not ok then
      remove_dest()
      return nil, 'io_error'
    end
    total = total + #data
    if total > limit then
      remove_dest()
      return nil, 'too_large'
    end
  end
  local ok = writer:close()
  if not ok then
    remove_dest()
    return nil, 'io_error'
  end
  if total ~= size then
    remove_dest()
    return nil, 'io_error'
  end
  dest = nil
  return name, total
end

function Downloads.cancel()
  gen = gen + 1
  if job then
    Async.cancel(job)
    job = nil
  end
end

function Downloads.start(url, opts)
  opts = opts or {}
  if not (S.ctx and url and url ~= '') then
    return
  end
  Downloads.cancel()
  local mygen = gen
  counter = counter + 1
  local temp = 'd' .. tostring(counter % 1000) .. '.tmp'
  local function cleanup()
    remove(temp)
  end
  S.download = { state = 'saving', name = Name.choose(nil, url, opts) }
  S.menu = false
  invalidate()
  local function fail(why)
    if mygen ~= gen then
      return
    end
    cleanup()
    job = nil
    S.download = { state = 'error', err = why }
    LOG.warn('download', 'failed ' .. url .. ' ' .. tostring(why))
    LOG.flush()
    invalidate()
  end
  local task = Async.spawn(function()
    Async.on_cancel(cleanup)
    local result = Async.await(function(resolve)
      return NET.get(S.ctx, url, {
        headers = opts.headers or { ['Accept'] = NET.ACCEPT },
        user_agent = ua_for(url),
        user_agent_for = ua_for,
        save = { to = 'files', name = temp, keep = true, max_bytes = opts.max_bytes or Downloads.MAX_BYTES },
        timeout_ms = opts.timeout_ms or 30000,
      }, function(body, err, headers, nbytes, status, final_url)
        resolve({ body, err, headers, nbytes, status, final_url })
      end)
    end)
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    local err, headers, final_url = result[2], result[3], result[6]
    if err then
      return fail(err)
    end
    local name, size = Downloads.save(S.ctx, temp, headers, final_url or url, opts)
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    cleanup()
    if not name then
      return fail(size)
    end
    job = nil
    S.download = { state = 'done', name = name, size = size }
    LOG.info('download', 'saved ' .. name .. ' ' .. tostring(size))
    LOG.flush()
    invalidate()
  end, {
    on_error = function(e)
      LOG.error('download', 'task error ' .. tostring(e))
      if mygen == gen then
        cleanup()
        job = nil
        S.download = { state = 'error', err = 'io_error' }
        invalidate()
      end
    end,
  })
  if not task.done then
    job = task
  end
end

return Downloads
