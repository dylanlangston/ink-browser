local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local NET = dofile('src/net.lua')
local Stream = dofile('src/stream.lua')
local Adblock = dofile('src/adblock.lua')
local Parse = dofile('src/adblock/parse.lua')
local Settings = dofile('src/settings.lua')
local LOG = dofile('src/log.lua')

local Store = {}

Store.CACHE_FILE = 'adblock.txt'
Store.MAX_BYTES = Parse.MAX_BYTES
Store.MAX_NETWORK = Parse.MAX_NETWORK
Store.MAX_COSMETIC = Parse.MAX_COSMETIC

local job, gen, counter = nil, 0, 0
local active_temp, active_cache = nil, nil

local function empty_counts()
  return {
    hosts = 0,
    network = 0,
    exceptions = 0,
    classes = 0,
    ids = 0,
    cosmetic = 0,
    total = 0,
    truncated = false,
  }
end

function Store.idle_status()
  return { state = 'idle', counts = empty_counts(), cached = false }
end

local function invalidate()
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
end

local function remove(ctx, name)
  if ctx and name then
    pcall(function()
      ctx.files:remove(name)
    end)
  end
end

local function read_text(ctx, name, size)
  local reader = Stream.reader(ctx, name, { chunk = Stream.CHUNK })
  local parts, at = {}, 0
  while at < size do
    Async.checkpoint()
    local chunk = reader:read(math.min(Stream.CHUNK, size - at))
    if not chunk or chunk == '' then
      return nil
    end
    parts[#parts + 1] = chunk
    at = at + #chunk
  end
  return table.concat(parts)
end

local function write_cache(ctx, text)
  local writer = Stream.writer(ctx, Store.CACHE_FILE, { chunk = Stream.CHUNK })
  local at, size = 1, #text
  while at <= size do
    Async.checkpoint()
    local chunk = text:sub(at, math.min(size, at + Stream.CHUNK - 1))
    local ok = writer:write(chunk)
    if not ok then
      remove(ctx, Store.CACHE_FILE)
      return nil, 'io_error'
    end
    at = at + #chunk
  end
  local ok = writer:close()
  if not ok then
    remove(ctx, Store.CACHE_FILE)
    return nil, 'io_error'
  end
  return true
end

function Store.load_cache(ctx)
  local status = Store.idle_status()
  Adblock.set_rules(nil)
  if not (ctx and ctx.files) then
    return status
  end
  local ok, size = pcall(function()
    return tonumber(ctx.files:size(Store.CACHE_FILE) or 0)
  end)
  if not ok then
    status.state = 'error'
    status.err = 'io_error'
    return status
  end
  if size <= 0 then
    return status
  end
  if size > Store.MAX_BYTES then
    remove(ctx, Store.CACHE_FILE)
    status.state = 'error'
    status.err = 'too_large'
    return status
  end
  local text = read_text(ctx, Store.CACHE_FILE, size)
  if type(text) ~= 'string' or text == '' then
    status.state = 'error'
    status.err = 'io_error'
    return status
  end
  local compiled, perr = Parse.compile(text)
  if not compiled then
    status.state = 'error'
    status.err = perr or 'invalid'
    return status
  end
  if compiled.counts.total == 0 then
    status.state = 'error'
    status.err = 'empty'
    return status
  end
  Adblock.set_rules(compiled)
  status.state = 'cached'
  status.counts = compiled.counts
  status.cached = true
  LOG.info('adblock', 'cached ' .. tostring(compiled.counts.total) .. ' rules')
  return status
end

function Store.cancel()
  gen = gen + 1
  if job then
    Async.cancel(job)
    job = nil
  end
  if active_temp then
    remove(S.ctx, active_temp)
    active_temp = nil
  end
  if active_cache then
    remove(S.ctx, Store.CACHE_FILE)
    active_cache = nil
  end
end

function Store.update()
  local ctx = S.ctx
  if not (ctx and ctx.files) then
    return false
  end
  local settings = S.settings or Settings.default()
  S.settings = settings
  local url = Settings.adblock_url(settings)
  if not Settings.valid_adblock_url(url) then
    local prev = S.adblock_status or Store.idle_status()
    S.adblock_status = {
      state = 'error',
      err = 'invalid_url',
      counts = prev.counts or empty_counts(),
      cached = prev.cached == true,
    }
    invalidate()
    return false
  end
  if job or active_temp or active_cache then
    Store.cancel()
  end
  gen = gen + 1
  local mygen = gen
  local prev = S.adblock_status or Store.idle_status()
  S.adblock_status = { state = 'loading', counts = prev.counts, cached = prev.cached == true }
  invalidate()
  counter = counter + 1
  local temp = 'a' .. tostring(counter % 1000) .. '.tmp'
  active_temp = temp

  local function cleanup()
    if active_temp == temp then
      remove(ctx, temp)
      active_temp = nil
    end
    if active_cache == temp then
      remove(ctx, Store.CACHE_FILE)
      active_cache = nil
    end
  end

  local function fail(why)
    if mygen ~= gen then
      return
    end
    cleanup()
    job = nil
    S.adblock_status = {
      state = 'error',
      err = why,
      counts = prev.counts or empty_counts(),
      cached = prev.cached == true,
    }
    LOG.warn('adblock', 'update failed ' .. tostring(why))
    LOG.flush()
    invalidate()
  end

  local task = Async.spawn(function()
    Async.on_cancel(cleanup)
    local result = Async.await(function(resolve)
      return NET.get(ctx, url, {
        headers = { ['Accept'] = 'text/plain,*/*;q=0.5' },
        user_agent = NET.USER_AGENT,
        save = { to = 'files', name = temp, keep = true, max_bytes = Store.MAX_BYTES },
        timeout_ms = 20000,
      }, function(body, err, headers, nbytes, status, final_url)
        resolve({ body, err, headers, nbytes, status, final_url })
      end)
    end)
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    local err = result and result[2]
    if err then
      return fail(err)
    end
    local size = 0
    pcall(function()
      size = tonumber(ctx.files:size(temp) or 0)
    end)
    if size <= 0 then
      return fail('empty')
    end
    if size > Store.MAX_BYTES then
      return fail('too_large')
    end
    local text = read_text(ctx, temp, size)
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    if type(text) ~= 'string' or text == '' then
      return fail('io_error')
    end
    remove(ctx, temp)
    if active_temp == temp then
      active_temp = nil
    end
    local compiled, perr = Parse.compile(text)
    if not compiled then
      return fail(perr or 'invalid')
    end
    if compiled.counts.total == 0 then
      return fail('empty')
    end
    if Async.cancelled() or mygen ~= gen then
      return
    end
    active_cache = temp
    local saved, serr = write_cache(ctx, text)
    if not saved then
      if active_cache == temp then
        active_cache = nil
      end
      if Async.cancelled() or mygen ~= gen then
        return
      end
      return fail(serr or 'io_error')
    end
    if Async.cancelled() or mygen ~= gen then
      if active_cache == temp then
        remove(ctx, Store.CACHE_FILE)
        active_cache = nil
      end
      return
    end
    if active_cache == temp then
      active_cache = nil
    end
    Adblock.set_rules(compiled)
    job = nil
    S.adblock_status = { state = 'done', counts = compiled.counts, cached = true }
    LOG.info('adblock', 'updated ' .. tostring(compiled.counts.total) .. ' rules')
    LOG.flush()
    invalidate()
  end, {
    on_error = function(e)
      LOG.error('adblock', 'task error ' .. tostring(e))
      if mygen == gen then
        cleanup()
        job = nil
        S.adblock_status = {
          state = 'error',
          err = 'crash',
          counts = prev.counts or empty_counts(),
          cached = prev.cached == true,
        }
        invalidate()
      end
    end,
  })
  if not task.done then
    job = task
  end
  return true
end

function Store.clear()
  Store.cancel()
  if S.ctx and S.ctx.files then
    remove(S.ctx, Store.CACHE_FILE)
  end
  Adblock.set_rules(nil)
  S.adblock_status = Store.idle_status()
  invalidate()
  return true
end

return Store
