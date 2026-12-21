local fixture = {}

local function read_file(path)
  local f = assert(io.open(path, 'rb'))
  local s = f:read('*a')
  f:close()
  return s
end

local NAMES = {
  'ar',
  'bo',
  'cs',
  'de',
  'el',
  'en',
  'es',
  'fr',
  'hu',
  'id',
  'it',
  'ja',
  'ko',
  'ms',
  'nl',
  'pl',
  'pt',
  'ru',
  'sv',
  'th',
  'tr',
  'vi',
  'zh',
  'zh_tw',
}

local data, names = {}, {}
for _, lang in ipairs(NAMES) do
  local name = 'locale_' .. lang .. '.txt'
  data[name] = read_file('data/' .. name)
  names[#names + 1] = name
end
table.sort(names)
for _, name in ipairs({ 'adblock.tsv', 'icons.tsv' }) do
  data[name] = read_file('data/' .. name)
end

fixture.data = data
fixture.names = names

function fixture.ctx(opts)
  opts = opts or {}
  local data_map, files_map = opts.data or data, opts.files or {}
  local package = {
    exists = function(self, n)
      return data_map[n] ~= nil
    end,
    size = function(self, n)
      local v = data_map[n]
      if v == nil then
        return nil, 'not_found'
      end
      return #v
    end,
    read = function(self, n)
      local v = data_map[n]
      if v == nil then
        return nil, 'not_found'
      end
      return v
    end,
  }
  return {
    package = package,
    files = {
      exists = function(self, n)
        return files_map[n] ~= nil
      end,
      size = function(self, n)
        return files_map[n] and #files_map[n] or 0
      end,
      read = function(self, n, offset, len)
        local v = files_map[n]
        if v == nil then
          return nil, 'not_found'
        end
        offset, len = offset or 0, len or #v
        return v:sub(offset + 1, offset + len)
      end,
    },
  }
end

return fixture
