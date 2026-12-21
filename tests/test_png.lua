local PNG = dofile('src/image/png.lua')
local Checksum = dofile('src/image/checksum.lua')

local hex = function(s)
  return (s:gsub('.', function(c)
    return string.format('%02x', c:byte())
  end))
end

local GOLDEN =
  '89504e470d0a1a0a0000000d4948445200000003000000020800000000b81f39c600000013494441547801010800f7ff0000010200030405002e00105dd9c1160000000049454e44ae426082'
eq(hex(PNG.gray(3, 2, string.char(0, 1, 2, 3, 4, 5))), GOLDEN, 'small grayscale PNG matches the golden bytes')

local make = function(w, h)
  local parts = {}
  for y = 0, h - 1 do
    for x = 0, w - 1 do
      parts[#parts + 1] = string.char((x * 7 + y * 13) % 256)
    end
  end
  return table.concat(parts)
end

local w, h = 100, 200
local pixels = make(w, h)
local gray = PNG.gray(w, h, pixels)

local parts = {}
local sink = {
  write = function(_, data)
    parts[#parts + 1] = data
    return true
  end,
}
local enc = PNG.encoder(sink, w, h)
for y = 0, h - 1 do
  assert(enc:row(pixels:sub(y * w + 1, (y + 1) * w)))
end
assert(enc:finish())
eq(table.concat(parts), gray, 'row streaming encoder matches PNG.gray across flushes')

parts = {}
local enc2 = PNG.encoder(sink, w, h)
assert(enc2:pixels(pixels, w * h))
assert(enc2:finish())
eq(table.concat(parts), gray, 'pixel chunk encoder matches PNG.gray')

local split = {}
local sink2 = {
  write = function(_, data)
    split[#split + 1] = data
    return true
  end,
}
local enc3 = PNG.encoder(sink2, w, h)
local at = 1
while at <= #pixels do
  local n = math.min(777, #pixels - at + 1)
  assert(enc3:pixels(pixels:sub(at, at + n - 1), n))
  at = at + n
end
assert(enc3:finish())
eq(table.concat(split), gray, 'odd-sized pixel chunks reassemble rows')

local bad = PNG.encoder(sink, 4, 1)
local ok, err = bad:row('abc')
eq(ok, nil, 'a short row is refused')
eq(err, 'row_size', 'with a row_size error')
local fok, ferr = bad:finish()
eq(fok, nil, 'finish refuses a short image')
eq(ferr, 'row_count', 'with a row_count error')

local fail_sink = {
  write = function()
    return nil, 'write_failed'
  end,
}
local fail_enc = PNG.encoder(fail_sink, 2, 1)
local fok2, ferr2 = fail_enc:row('ab')
eq(fok2, nil, 'row propagates a failing sink')
eq(ferr2, 'write_failed', 'with the sink error')
local fok3 = fail_enc:finish()
eq(fok3, nil, 'finish propagates a failing sink')

local false_sink = {
  write = function()
    return false
  end,
}
local false_enc = PNG.encoder(false_sink, 2, 1)
local fa = false_enc:row('ab')
eq(fa, nil, 'a false sink result fails')

local short_png, short_err = PNG.gray(2, 1, 'a')
eq(short_png, nil, 'PNG.gray refuses short pixel data')
eq(short_err, 'row_size', 'with a row_size error')

local wide = PNG.gray(70000, 1, string.rep('a', 70000))
check(type(wide) == 'string' and #wide > 70000, 'wide rows split across deflate blocks and chunks')
eq(wide:sub(1, 8), '\137PNG\r\n\26\n', 'wide PNG signature')

local crc_expected = Checksum.crc('abc', '')
local err_expected = Checksum.crc('err', '')
local seen_crc
local previous_ctx = rawget(_ENV, 'ctx')
rawset(_ENV, 'ctx', {
  hash = {
    crc32 = function(_, data)
      seen_crc = data
      return 891568578
    end,
  },
})
eq(Checksum.crc('abc', ''), crc_expected, 'native crc32 matches the Lua checksum bytes')
eq(seen_crc, 'abc', 'native crc32 receives combined data')
rawset(_ENV, 'ctx', {
  hash = {
    crc32 = function(_, data)
      if data == 'neg' then
        return -1
      end
      error('crc failed')
    end,
  },
})
eq(Checksum.crc('neg', ''), '\255\255\255\255', 'signed native crc32 converts to four bytes')
eq(Checksum.crc('err', ''), err_expected, 'native crc32 errors fall back to Lua')
rawset(_ENV, 'ctx', previous_ctx)
