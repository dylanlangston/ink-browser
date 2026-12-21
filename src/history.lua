local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')
local LOG = dofile('src/log.lua')

local History = {}

History.FILE = 'history.txt'
History.MAX_ENTRIES = 100
History.MAX_BYTES = 32768
History.MAX_URL = 2048
History.MAX_TITLE = 256

local entries = {}
local ctx_ref = nil
local loaded = false

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function serialize(list, count)
  local lines = {}
  for i = 1, count do
    local entry = list[i]
    lines[i] = Codec.field(entry.url) .. '\t' .. Codec.field(entry.title)
  end
  return table.concat(lines, '\n') .. '\n'
end

local function save(ctx)
  local list = {}
  for i, entry in ipairs(entries) do
    list[i] = entry
  end
  local count = #list
  local text = serialize(list, count)
  while count > 0 and #text > History.MAX_BYTES do
    count = count - 1
    text = serialize(list, count)
  end
  while #entries > count do
    table.remove(entries)
  end
  if count == 0 then
    Files.remove(ctx, History.FILE)
    return true
  end
  local ok, err = Files.write(ctx, History.FILE, text, History.MAX_BYTES)
  if not ok then
    LOG.warn('history', 'save failed ' .. tostring(err))
    return false
  end
  return true
end

function History.load(ctx)
  if loaded and ctx_ref == ctx then
    return entries
  end
  ctx_ref = ctx
  loaded = true
  entries = {}
  if not (ctx and ctx.files) then
    return entries
  end
  local text, err = Files.read(ctx, History.FILE, History.MAX_BYTES)
  if type(text) ~= 'string' then
    if err == 'too_large' then
      Files.remove(ctx, History.FILE)
    end
    return entries
  end
  local seen = {}
  for line in text:gmatch('[^\n]+') do
    if #entries >= History.MAX_ENTRIES then
      break
    end
    local tab = line:find('\t', 1, true)
    if tab then
      local url = Codec.unfield(line:sub(1, tab - 1))
      local title = trim(Codec.unfield(line:sub(tab + 1)))
      if url ~= '' and #url <= History.MAX_URL and not seen[url] then
        if title == '' then
          title = url
        elseif #title > History.MAX_TITLE then
          title = title:sub(1, History.MAX_TITLE)
        end
        seen[url] = true
        entries[#entries + 1] = { url = url, title = title }
      end
    end
  end
  return entries
end

function History.record(ctx, url, title)
  url = trim(url)
  if url == '' or #url > History.MAX_URL then
    return false
  end
  title = trim(title)
  if title == '' then
    title = url
  elseif #title > History.MAX_TITLE then
    title = title:sub(1, History.MAX_TITLE)
  end
  History.load(ctx)
  for i = #entries, 1, -1 do
    if entries[i].url == url then
      table.remove(entries, i)
    end
  end
  table.insert(entries, 1, { url = url, title = title })
  while #entries > History.MAX_ENTRIES do
    table.remove(entries)
  end
  return save(ctx)
end

function History.entries()
  return entries
end

function History.clear(ctx)
  ctx_ref = ctx or ctx_ref
  loaded = true
  entries = {}
  if ctx_ref and ctx_ref.files then
    Files.remove(ctx_ref, History.FILE)
  end
  return true
end

return History
