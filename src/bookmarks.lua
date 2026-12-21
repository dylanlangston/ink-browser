local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')
local LOG = dofile('src/log.lua')

local Bookmarks = {}

Bookmarks.FILE = 'bookmarks.txt'
Bookmarks.MAX_ENTRIES = 100
Bookmarks.MAX_BYTES = 32768
Bookmarks.MAX_URL = 2048
Bookmarks.MAX_TITLE = 256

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
  while count > 0 and #text > Bookmarks.MAX_BYTES do
    count = count - 1
    text = serialize(list, count)
  end
  while #entries > count do
    table.remove(entries)
  end
  if count == 0 then
    Files.remove(ctx, Bookmarks.FILE)
    return true
  end
  local ok, err = Files.write(ctx, Bookmarks.FILE, text, Bookmarks.MAX_BYTES)
  if not ok then
    LOG.warn('bookmarks', 'save failed ' .. tostring(err))
    return false
  end
  return true
end

function Bookmarks.load(ctx)
  if loaded and ctx_ref == ctx then
    return entries
  end
  ctx_ref = ctx
  loaded = true
  entries = {}
  if not (ctx and ctx.files) then
    return entries
  end
  local text, err = Files.read(ctx, Bookmarks.FILE, Bookmarks.MAX_BYTES)
  if type(text) ~= 'string' then
    if err == 'too_large' then
      Files.remove(ctx, Bookmarks.FILE)
    end
    return entries
  end
  local seen = {}
  for line in text:gmatch('[^\n]+') do
    if #entries >= Bookmarks.MAX_ENTRIES then
      break
    end
    local tab = line:find('\t', 1, true)
    if tab then
      local url = Codec.unfield(line:sub(1, tab - 1))
      local title = trim(Codec.unfield(line:sub(tab + 1)))
      if url ~= '' and #url <= Bookmarks.MAX_URL and not seen[url] then
        if title == '' then
          title = url
        elseif #title > Bookmarks.MAX_TITLE then
          title = title:sub(1, Bookmarks.MAX_TITLE)
        end
        seen[url] = true
        entries[#entries + 1] = { url = url, title = title }
      end
    end
  end
  return entries
end

function Bookmarks.add(ctx, url, title)
  url = trim(url)
  if url == '' or #url > Bookmarks.MAX_URL then
    return false, 'invalid'
  end
  title = trim(title)
  if title == '' then
    title = url
  elseif #title > Bookmarks.MAX_TITLE then
    title = title:sub(1, Bookmarks.MAX_TITLE)
  end
  Bookmarks.load(ctx)
  for _, entry in ipairs(entries) do
    if entry.url == url then
      return false, 'exists'
    end
  end
  if #entries >= Bookmarks.MAX_ENTRIES then
    return false, 'limit'
  end
  table.insert(entries, 1, { url = url, title = title })
  if not save(ctx) then
    table.remove(entries, 1)
    return false, 'io_error'
  end
  return true
end

function Bookmarks.entries()
  return entries
end

function Bookmarks.remove(ctx, url)
  url = trim(url)
  if url == '' then
    return false, 'invalid'
  end
  Bookmarks.load(ctx)
  for i, entry in ipairs(entries) do
    if entry.url == url then
      table.remove(entries, i)
      if not save(ctx) then
        table.insert(entries, i, entry)
        return false, 'io_error'
      end
      return true
    end
  end
  return false, 'missing'
end

return Bookmarks
