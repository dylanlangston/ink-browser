local Data = dofile('src/data.lua')

local Rules = {}

Rules.FILE = 'adblock.tsv'
Rules.MAX_BYTES = 16384
Rules.MAX_ITEM = 128
Rules.LIMITS = {
  host = 80,
  path = 32,
  query = 32,
  prefix = 16,
  class = 32,
  id = 24,
  attr = 8,
}
Rules.FIELDS = {
  host = 'hosts',
  path = 'paths',
  query = 'query',
  prefix = 'query_prefixes',
  class = 'classes',
  id = 'ids',
  attr = 'attrs',
}

function Rules.empty()
  return { hosts = {}, paths = {}, query = {}, query_prefixes = {}, classes = {}, ids = {}, attrs = {} }
end

function Rules.parse(text)
  local out = Rules.empty()
  if type(text) ~= 'string' or text == '' or #text > Rules.MAX_BYTES then
    return out
  end
  for raw in text:gmatch('[^\n]+') do
    local line = raw:gsub('\r$', '')
    if line ~= '' and line:sub(1, 1) ~= '#' then
      local kind, value = line:match('^([^\t]+)\t(.+)$')
      local field = kind and Rules.FIELDS[kind]
      if field and #value <= Rules.MAX_ITEM and not value:find('[%c]') then
        local list = out[field]
        if #list < Rules.LIMITS[kind] then
          list[#list + 1] = value
        end
      end
    end
  end
  return out
end

function Rules.load(ctx)
  local ok, text = pcall(Data.read, ctx, Rules.FILE, Rules.MAX_BYTES)
  if not ok or type(text) ~= 'string' then
    return Rules.empty()
  end
  return Rules.parse(text)
end

return Rules
