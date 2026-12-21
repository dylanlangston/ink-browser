local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')

local Index = {}

Index.INDEX = 'httpcache.idx'
Index.MAX_ENTRIES = 32
Index.MAX_ENTRY_BYTES = 8 * 1024 * 1024
Index.MAX_TOTAL_BYTES = 32 * 1024 * 1024
Index.MAX_MEMORY_BYTES = 131072
Index.MAX_KEY = 1024
Index.MAX_INDEX = 262144
Index.MAX_HEADER = 512
Index.FIELDS = {
  'content-type',
  'content-disposition',
  'content-length',
  'cache-control',
  'expires',
  'date',
}

local function lower_headers(headers)
  local out = {}
  if type(headers) ~= 'table' then
    return out
  end
  for k, v in pairs(headers) do
    local lk = tostring(k):lower()
    if type(v) == 'string' and #v <= Index.MAX_HEADER then
      out[lk] = v
    end
  end
  return out
end

function Index.cacheable(headers)
  local low = lower_headers(headers)
  local cc = low['cache-control']
  if cc and (cc:lower():find('no-store', 1, true) or cc:lower():find('no-cache', 1, true)) then
    return false
  end
  for k, v in pairs(headers or {}) do
    if tostring(k):lower() == 'vary' and type(v) == 'string' and v:find('*', 1, true) then
      return false
    end
  end
  return true
end

function Index.max_age(headers)
  local cc = lower_headers(headers)['cache-control']
  if type(cc) ~= 'string' then
    return nil
  end
  local _, _, value = cc:lower():find('max%-age%s*=%s*(%d+)')
  return tonumber(value)
end

function Index.extract(headers)
  local low = lower_headers(headers)
  local selected = {}
  for _, name in ipairs(Index.FIELDS) do
    if low[name] then
      selected[name] = low[name]
    end
  end
  local etag = low['etag']
  local last_modified = low['last-modified']
  if etag and (#etag == 0 or #etag > Index.MAX_HEADER) then
    etag = nil
  end
  if last_modified and (#last_modified == 0 or #last_modified > Index.MAX_HEADER) then
    last_modified = nil
  end
  return etag, last_modified, selected
end

function Index.full_headers(entry)
  local out = {}
  for k, v in pairs(entry.headers or {}) do
    out[k] = v
  end
  if entry.etag then
    out['etag'] = entry.etag
  end
  if entry.last_modified then
    out['last-modified'] = entry.last_modified
  end
  return out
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

function Index.persist(ctx, state)
  if not (ctx and ctx.files) then
    return false
  end
  local list = {}
  for _, entry in pairs(state.entries) do
    list[#list + 1] = entry
  end
  if #list == 0 then
    Files.remove(ctx, Index.INDEX)
    return true
  end
  table.sort(list, function(a, b)
    return a.seq < b.seq
  end)
  local lines = {}
  for _, e in ipairs(list) do
    local f = {
      Codec.field(e.key),
      Codec.field(e.file or ''),
      Codec.field(e.etag or ''),
      Codec.field(e.last_modified or ''),
      tostring(e.status or 200),
      tostring(e.size),
      tostring(e.seq),
    }
    for _, name in ipairs(Index.FIELDS) do
      f[#f + 1] = Codec.field((e.headers or {})[name] or '')
    end
    lines[#lines + 1] = table.concat(f, '\t')
  end
  return Files.write(ctx, Index.INDEX, table.concat(lines, '\n') .. '\n', Index.MAX_INDEX) == true
end

function Index.load(ctx, state)
  if not (ctx and ctx.files) then
    return
  end
  local text, err = Files.read(ctx, Index.INDEX, Index.MAX_INDEX)
  if type(text) ~= 'string' then
    if err == 'too_large' then
      Files.remove(ctx, Index.INDEX)
    end
    return
  end
  local entries = {}
  for line in text:gmatch('[^\n]+') do
    local f = split_fields(line)
    if #f >= 7 + #Index.FIELDS then
      local key = Codec.unfield(f[1])
      local file = Codec.unfield(f[2])
      local size = tonumber(f[6])
      local seq = tonumber(f[7]) or 0
      if
        #key > 0
        and #key <= Index.MAX_KEY
        and size
        and size > 0
        and size <= Index.MAX_ENTRY_BYTES
        and file:match('^hc_%x+_%d+%.dat$')
        and Files.size(ctx, file) == size
      then
        local headers = {}
        for i, name in ipairs(Index.FIELDS) do
          local value = Codec.unfield(f[7 + i] or '')
          if value ~= '' then
            headers[name] = value
          end
        end
        entries[#entries + 1] = {
          key = key,
          file = file,
          etag = Codec.unfield(f[3]),
          last_modified = Codec.unfield(f[4]),
          status = tonumber(f[5]) or 200,
          size = size,
          seq = seq,
          headers = headers,
        }
        if seq > state.seq then
          state.seq = seq
        end
      end
    end
  end
  table.sort(entries, function(a, b)
    return a.seq < b.seq
  end)
  local kept = {}
  for _, entry in ipairs(entries) do
    if entry.etag == '' then
      entry.etag = nil
    end
    if entry.last_modified == '' then
      entry.last_modified = nil
    end
    if state.count < Index.MAX_ENTRIES and state.total + entry.size <= Index.MAX_TOTAL_BYTES then
      if not state.entries[entry.key] then
        state.entries[entry.key] = entry
        state.count = state.count + 1
        state.total = state.total + entry.size
        kept[entry.file] = true
      end
    else
      Files.remove(ctx, entry.file)
    end
  end
  local ok, names = pcall(function()
    return ctx.files:list()
  end)
  if ok and type(names) == 'table' then
    for _, name in ipairs(names) do
      if type(name) == 'string' and name:match('^hc_%x+_%d+%.dat$') and not kept[name] then
        Files.remove(ctx, name)
      end
    end
  end
end

return Index
