local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')

local RasterCache = {}

RasterCache.INDEX = 'rastercache.idx'
RasterCache.MAX_ENTRIES = 16
RasterCache.MAX_TOTAL_BYTES = 524288
RasterCache.MAX_ENTRY_BYTES = 196608
RasterCache.MAX_KEY = 1024
RasterCache.MAX_INDEX = 65536
RasterCache.FILE_PATTERN = '^ir_%x+_%d+%.bmp$'

local states = setmetatable({}, { __mode = 'k' })
local fallback_ctx = {}

local function state_for(ctx)
  if type(ctx) ~= 'table' then
    ctx = fallback_ctx
  end
  local state = states[ctx]
  if not state then
    state = { loaded = false, entries = {}, total = 0, count = 0, seq = 0 }
    states[ctx] = state
  end
  return state
end

local function remove_entry(state, ctx, key)
  local entry = state.entries[key]
  if not entry then
    return false
  end
  state.entries[key] = nil
  state.count = state.count - 1
  state.total = state.total - (entry.size or 0)
  Files.remove(ctx, entry.file)
  return true
end

local function split_fields(line)
  local out, at = {}, 1
  while true do
    local tab = line:find('\t', at, true)
    if not tab then
      out[#out + 1] = line:sub(at)
      break
    end
    out[#out + 1] = line:sub(at, tab - 1)
    at = tab + 1
  end
  return out
end

local function persist(ctx, state)
  if not (ctx and ctx.files) then
    return false
  end
  local list = {}
  for _, entry in pairs(state.entries) do
    list[#list + 1] = entry
  end
  if #list == 0 then
    Files.remove(ctx, RasterCache.INDEX)
    return true
  end
  table.sort(list, function(a, b)
    return a.seq < b.seq
  end)
  local lines = {}
  for _, entry in ipairs(list) do
    lines[#lines + 1] = table.concat({
      Codec.field(entry.key),
      Codec.field(entry.file),
      tostring(entry.size),
      tostring(entry.seq),
    }, '\t')
  end
  return Files.write(ctx, RasterCache.INDEX, table.concat(lines, '\n') .. '\n', RasterCache.MAX_INDEX) == true
end

local function load(ctx, state)
  state.loaded = true
  local text, err = Files.read(ctx, RasterCache.INDEX, RasterCache.MAX_INDEX)
  if type(text) ~= 'string' then
    if err == 'too_large' then
      Files.remove(ctx, RasterCache.INDEX)
    end
    return
  end
  local entries = {}
  for line in text:gmatch('[^\n]+') do
    local f = split_fields(line)
    if #f >= 4 then
      local key = Codec.unfield(f[1])
      local file = Codec.unfield(f[2])
      local size = tonumber(f[3])
      local seq = tonumber(f[4]) or 0
      if
        #key > 0
        and #key <= RasterCache.MAX_KEY
        and size
        and size > 0
        and size <= RasterCache.MAX_ENTRY_BYTES
        and type(file) == 'string'
        and file:match(RasterCache.FILE_PATTERN)
      then
        if Files.size(ctx, file) == size then
          entries[#entries + 1] = { key = key, file = file, size = size, seq = seq }
          if seq > state.seq then
            state.seq = seq
          end
        else
          Files.remove(ctx, file)
        end
      elseif type(file) == 'string' and file:match(RasterCache.FILE_PATTERN) then
        Files.remove(ctx, file)
      end
    end
  end
  table.sort(entries, function(a, b)
    return a.seq < b.seq
  end)
  local kept = {}
  for _, entry in ipairs(entries) do
    if
      state.count < RasterCache.MAX_ENTRIES
      and state.total + entry.size <= RasterCache.MAX_TOTAL_BYTES
      and not state.entries[entry.key]
    then
      state.entries[entry.key] = entry
      state.count = state.count + 1
      state.total = state.total + entry.size
      kept[entry.file] = true
    else
      Files.remove(ctx, entry.file)
    end
  end
  local ok, names = pcall(function()
    return ctx.files:list()
  end)
  if ok and type(names) == 'table' then
    for _, name in ipairs(names) do
      if type(name) == 'string' and name:match(RasterCache.FILE_PATTERN) and not kept[name] then
        Files.remove(ctx, name)
      end
    end
  end
end

local function ensure(ctx)
  local state = state_for(ctx)
  if not state.loaded then
    load(ctx or fallback_ctx, state)
  end
  return state
end

function RasterCache.key(source, w, h)
  source = tostring(source or '')
  w = math.floor(tonumber(w) or 0)
  h = math.floor(tonumber(h) or 0)
  if source == '' or w <= 0 or h <= 0 then
    return nil
  end
  local key = source .. '|' .. tostring(w) .. 'x' .. tostring(h)
  if #key > RasterCache.MAX_KEY then
    return nil
  end
  return key
end

function RasterCache.get(ctx, key)
  if type(key) ~= 'string' or #key == 0 or #key > RasterCache.MAX_KEY then
    return nil
  end
  if not (ctx and ctx.files) then
    return nil
  end
  local state = ensure(ctx)
  local entry = state.entries[key]
  if not entry then
    return nil
  end
  local data = Files.read(ctx, entry.file, RasterCache.MAX_ENTRY_BYTES)
  if type(data) ~= 'string' or #data ~= entry.size or data:sub(1, 2) ~= 'BM' then
    remove_entry(state, ctx, key)
    persist(ctx, state)
    return nil
  end
  state.seq = state.seq + 1
  entry.seq = state.seq
  persist(ctx, state)
  return data
end

function RasterCache.put(ctx, key, data)
  if type(key) ~= 'string' or #key == 0 or #key > RasterCache.MAX_KEY then
    return false
  end
  if type(data) ~= 'string' or #data < 2 or #data > RasterCache.MAX_ENTRY_BYTES or data:sub(1, 2) ~= 'BM' then
    return false
  end
  if not (ctx and ctx.files) then
    return false
  end
  local state = ensure(ctx)
  if state.entries[key] then
    remove_entry(state, ctx, key)
  end
  while state.count >= RasterCache.MAX_ENTRIES or state.total + #data > RasterCache.MAX_TOTAL_BYTES do
    local oldest, oldest_key = nil, nil
    for entry_key, entry in pairs(state.entries) do
      if not oldest or entry.seq < oldest.seq then
        oldest, oldest_key = entry, entry_key
      end
    end
    if not oldest then
      break
    end
    remove_entry(state, ctx, oldest_key)
  end
  state.seq = state.seq + 1
  local file = string.format('ir_%s_%d.bmp', Codec.hash(key), state.seq)
  if not Files.write(ctx, file, data, RasterCache.MAX_ENTRY_BYTES) then
    return false
  end
  local size = Files.size(ctx, file)
  if size ~= #data then
    Files.remove(ctx, file)
    return false
  end
  state.entries[key] = { key = key, file = file, size = size, seq = state.seq }
  state.count = state.count + 1
  state.total = state.total + size
  persist(ctx, state)
  return true
end

function RasterCache.remove(ctx, key)
  if not (ctx and ctx.files) or type(key) ~= 'string' then
    return false
  end
  local state = ensure(ctx)
  if not remove_entry(state, ctx, key) then
    return false
  end
  persist(ctx, state)
  return true
end

function RasterCache.clear(ctx)
  if not (ctx and ctx.files) then
    return false
  end
  local state = ensure(ctx)
  for key in pairs(state.entries) do
    remove_entry(state, ctx, key)
  end
  state.entries = {}
  state.total = 0
  state.count = 0
  persist(ctx, state)
  return true
end

function RasterCache.stats(ctx)
  if not (ctx and ctx.files) then
    return { count = 0, total = 0 }
  end
  local state = ensure(ctx)
  return { count = state.count, total = state.total }
end

return RasterCache
