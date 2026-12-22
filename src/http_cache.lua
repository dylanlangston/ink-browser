local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')
local Index = dofile('src/http_cache/index.lua')
local Body = dofile('src/http_cache/body.lua')

local Cache = {}

Cache.INDEX = Index.INDEX
Cache.MAX_ENTRIES = Index.MAX_ENTRIES
Cache.MAX_ENTRY_BYTES = Index.MAX_ENTRY_BYTES
Cache.MAX_TOTAL_BYTES = Index.MAX_TOTAL_BYTES
Cache.MAX_MEMORY_BYTES = Index.MAX_MEMORY_BYTES
Cache.MAX_RAM_BYTES = 262144
Cache.MAX_KEY = Index.MAX_KEY
Cache.MAX_INDEX = Index.MAX_INDEX
Cache.MAX_HEADER = Index.MAX_HEADER
Cache.FIELDS = Index.FIELDS

local states = setmetatable({}, { __mode = 'k' })
local fallback_ctx = {}

local function clock_ms(ctx)
  local ok, ms = pcall(function()
    return tonumber(ctx.clock:millis()) or 0
  end)
  return ok and ms or 0
end

local function state_for(ctx)
  if type(ctx) ~= 'table' then
    ctx = fallback_ctx
  end
  local state = states[ctx]
  if not state then
    state = { loaded = false, entries = {}, total = 0, ram = 0, count = 0, seq = 0 }
    states[ctx] = state
  end
  return state
end

local function ensure(ctx)
  local state = state_for(ctx)
  if not state.loaded then
    state.loaded = true
    Index.load(ctx, state)
  end
  return state
end

local function remove_entry(state, ctx, key)
  local entry = state.entries[key]
  if not entry then
    return
  end
  state.entries[key] = nil
  state.count = math.max(0, state.count - 1)
  state.total = math.max(0, state.total - entry.size)
  if entry.body then
    state.ram = state.ram - #entry.body
  end
  if entry.file and ctx and ctx.files then
    Files.remove(ctx, entry.file)
  end
end

local function oldest_entry(state)
  local best
  for _, entry in pairs(state.entries) do
    if not best or entry.seq < best.seq then
      best = entry
    end
  end
  return best
end

local function evict_for(state, ctx, size, ram)
  while
    state.count >= Cache.MAX_ENTRIES
    or (state.count > 0 and state.total + size > Cache.MAX_TOTAL_BYTES)
    or (ram and state.count > 0 and state.ram + ram > Cache.MAX_RAM_BYTES)
  do
    local old = oldest_entry(state)
    if not old then
      break
    end
    remove_entry(state, ctx, old.key)
  end
end

local function add_entry(state, ctx, entry)
  state.entries[entry.key] = entry
  state.count = state.count + 1
  state.total = state.total + entry.size
  if entry.body then
    state.ram = state.ram + #entry.body
  end
end

function Cache.lookup(ctx, key)
  if type(key) ~= 'string' or key == '' or #key > Cache.MAX_KEY then
    return nil
  end
  local state = ensure(ctx)
  local entry = state.entries[key]
  if not entry then
    return nil
  end
  if entry.file and ctx and ctx.files and Files.size(ctx, entry.file) ~= entry.size then
    remove_entry(state, ctx, key)
    Index.persist(ctx, state)
    return nil
  end
  return entry
end

function Cache.fresh(ctx, key)
  local entry = Cache.lookup(ctx, key)
  if not entry or not entry.fresh_until then
    return nil
  end
  if clock_ms(ctx) >= entry.fresh_until then
    return nil
  end
  return entry
end

function Cache.conditional_headers(ctx, key)
  local entry = Cache.lookup(ctx, key)
  if not entry then
    return nil
  end
  local out = {}
  if entry.etag then
    out['If-None-Match'] = entry.etag
  end
  if entry.last_modified then
    out['If-Modified-Since'] = entry.last_modified
  end
  if next(out) == nil then
    return nil
  end
  return out
end

function Cache.store(ctx, key, headers, status, body_or_src, size, is_file)
  if type(key) ~= 'string' or key == '' or #key > Cache.MAX_KEY then
    return false
  end
  if tonumber(status) ~= 200 or not Index.cacheable(headers) then
    return false
  end
  local etag, last_modified, selected = Index.extract(headers)
  local max_age = Index.max_age(headers)
  if not etag and not last_modified and not (max_age and max_age > 0) then
    return false
  end
  local fresh_until = max_age and max_age > 0 and (clock_ms(ctx) + max_age * 1000) or nil
  size = tonumber(size) or 0
  if size <= 0 or size > Cache.MAX_ENTRY_BYTES then
    return false
  end
  local state = ensure(ctx)
  if ctx and ctx.files then
    remove_entry(state, ctx, key)
    state.seq = state.seq + 1
    local file = 'hc_' .. Codec.hash(key) .. '_' .. tostring(state.seq) .. '.dat'
    local wrote
    if is_file then
      wrote = Files.copy(ctx, body_or_src, file, Cache.MAX_ENTRY_BYTES)
    elseif type(body_or_src) == 'string' and Files.write(ctx, file, body_or_src, Cache.MAX_ENTRY_BYTES) then
      wrote = #body_or_src
    end
    if not wrote or wrote ~= size then
      Files.remove(ctx, file)
      return false
    end
    evict_for(state, ctx, size)
    if state.total + size > Cache.MAX_TOTAL_BYTES then
      Files.remove(ctx, file)
      return false
    end
    local entry = {
      key = key,
      file = file,
      etag = etag,
      last_modified = last_modified,
      status = 200,
      size = size,
      seq = state.seq,
      headers = selected,
      fresh_until = fresh_until,
    }
    add_entry(state, ctx, entry)
    Index.persist(ctx, state)
    return true
  end
  if is_file or type(body_or_src) ~= 'string' or size > Cache.MAX_MEMORY_BYTES then
    return false
  end
  remove_entry(state, ctx, key)
  evict_for(state, ctx, size, size)
  if state.total + size > Cache.MAX_TOTAL_BYTES or state.ram + size > Cache.MAX_RAM_BYTES then
    return false
  end
  state.seq = state.seq + 1
  local entry = {
    key = key,
    body = body_or_src,
    etag = etag,
    last_modified = last_modified,
    status = 200,
    size = size,
    seq = state.seq,
    headers = selected,
    fresh_until = fresh_until,
  }
  add_entry(state, ctx, entry)
  return true
end

function Cache.refresh(ctx, entry, headers)
  if not entry then
    return
  end
  local etag, last_modified, selected = Index.extract(headers)
  if etag then
    entry.etag = etag
  end
  if last_modified then
    entry.last_modified = last_modified
  end
  entry.headers = entry.headers or {}
  for _, name in ipairs(Cache.FIELDS) do
    if selected[name] then
      entry.headers[name] = selected[name]
    end
  end
  local max_age = Index.max_age(headers)
  if max_age then
    entry.fresh_until = max_age > 0 and (clock_ms(ctx) + max_age * 1000) or nil
  end
  Index.persist(ctx, ensure(ctx))
end

function Cache.replay(ctx, entry, save)
  return Body.replay(ctx, entry, save)
end

function Cache.stats(ctx)
  local state = ensure(ctx)
  return { count = state.count, total = state.total }
end

function Cache.remove(ctx, key)
  local state = ensure(ctx)
  if not state.entries[key] then
    return false
  end
  remove_entry(state, ctx, key)
  Index.persist(ctx, state)
  return true
end

function Cache.clear(ctx)
  local state = ensure(ctx)
  for key in pairs(state.entries) do
    remove_entry(state, ctx, key)
  end
  state.entries = {}
  state.total = 0
  state.ram = 0
  state.count = 0
  Index.persist(ctx, state)
  return true
end

return Cache
