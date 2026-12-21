local Data = dofile('src/data.lua')

eq(Data.normalize_name('locale_en.txt'), 'locale_en.txt', 'normalizes a locale catalog name')
eq(Data.normalize_name('locale_zh_tw.txt'), 'locale_zh_tw.txt', 'normalizes underscored names')
eq(Data.normalize_name('../secret.txt'), nil, 'rejects traversal')
eq(Data.normalize_name('dir/file.txt'), nil, 'rejects slashes')
eq(Data.normalize_name('UPPER.txt'), nil, 'rejects upper-case data names')
eq(Data.normalize_name('file.lua'), nil, 'rejects lua data files')
eq(Data.normalize_name(''), nil, 'rejects empty names')

local function reader(text)
  return {
    exists = function(self, name)
      return text[name] ~= nil
    end,
    size = function(self, name)
      local v = text[name]
      if v == nil then
        return nil, 'not_found'
      end
      return #v
    end,
    read = function(self, name)
      if text[name] == nil then
        return nil, 'not_found'
      end
      return text[name]
    end,
    read_text = function(self, name)
      if text[name] == nil then
        return nil, 'not_found'
      end
      return text[name]
    end,
  }
end

local ctx = {
  package = reader({ ['locale_en.txt'] = 'app.title\tInk Browser\n' }),
  data = reader({ ['locale_en.txt'] = 'app.title\tFrom data\n' }),
  files = {
    exists = function(self, name)
      return name == 'override.txt'
    end,
    size = function(self, name)
      return name == 'override.txt' and 9 or 0
    end,
    read = function(self, name, offset, len)
      return 'override!'
    end,
  },
}

eq((Data.read(ctx, 'locale_en.txt')), 'app.title\tInk Browser\n', 'reads packaged data through ctx.package')
eq((Data.read(ctx, 'missing.txt')), nil, 'missing packaged data returns nil')
local text, err = Data.read(ctx, '../locale_en.txt')
eq(text, nil, 'invalid packaged name returns nil')
eq(err, 'invalid_name', 'invalid packaged name reason')
text, err = Data.read(ctx, 'locale_en.txt', 4)
eq(text, nil, 'packaged data respects byte cap')
eq(err, 'too_large', 'oversized packaged data reason')

local legacy = { data = reader({ ['locale_en.txt'] = 'legacy' }) }
eq((Data.read(legacy, 'locale_en.txt')), 'legacy', 'falls back to ctx.data read_text')
local fallback = {
  package = reader({}),
  data = reader({ ['locale_en.txt'] = 'legacy fallback' }),
}
eq((Data.read(fallback, 'locale_en.txt')), 'legacy fallback', 'missing package entry falls back to ctx.data')

eq((Data.override(ctx, 'override.txt')), 'override!', 'reads files override')
eq((Data.override(ctx, 'missing.txt')), nil, 'missing override returns nil')
local broken = {
  package = {
    read = function()
      error('boom')
    end,
  },
  data = {
    read_text = function()
      error('boom')
    end,
  },
  files = {
    exists = function()
      error('boom')
    end,
  },
}
eq((Data.read(broken, 'locale_en.txt')), nil, 'throwing data read returns nil')
eq((Data.override(broken, 'locale_en.txt')), nil, 'throwing override returns nil')

local parsed = Data.parse_catalog('a.b\tone\n# comment\na.c\tx\ty\r\nempty\t\n')
eq(parsed['a.b'], 'one', 'parses first field as key')
eq(parsed['a.c'], 'x\ty', 'keeps tabs in value')
eq(parsed['empty'], '', 'keeps empty value')
eq(parsed['# comment'], nil, 'skips comments')
eq(next(Data.parse_catalog('')), nil, 'empty catalog is empty')
eq(next(Data.parse_catalog(string.rep('x', Data.MAX_BYTES + 1))), nil, 'oversized catalog is ignored')
