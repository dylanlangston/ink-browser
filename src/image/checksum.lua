-- CRC32 and Adler32 for the PNG writer, using nibble lookup tables and bulk
-- unsigned accumulation so all intermediate values fit a 32-bit Lua integer.
-- The CRC tables are built on first use so codecs that never encode PNG do
-- not pay their heap cost.

local Chars = dofile('src/image/chars.lua')
local Checksum = {}

local CHAR = Chars.byte
local floor = math.floor

local X4, X4H, LO, HI, L16, H16, CRC_T
local built = false

local build = function()
  X4, X4H = {}, {}
  for a = 0, 15 do
    for b = 0, 15 do
      local x, y, r, place = a, b, 0, 1
      for _ = 1, 4 do
        if x % 2 ~= y % 2 then
          r = r + place
        end
        x, y, place = floor(x / 2), floor(y / 2), place * 2
      end
      X4[a * 16 + b] = r
    end
  end
  for i = 0, 255 do
    X4H[i] = 16 * X4[i]
  end
  LO, HI, L16, H16 = {}, {}, {}, {}
  for a = 0, 255 do
    local l, h = a % 16, floor(a / 16)
    LO[a], HI[a], L16[a], H16[a] = l, h, l * 16, h * 16
  end
  local xor8 = function(a, b)
    return X4[LO[a] * 16 + LO[b]] + 16 * X4[HI[a] * 16 + HI[b]]
  end
  local xor16 = function(a, b)
    return xor8(a % 256, b % 256) + 256 * xor8(floor(a / 256), floor(b / 256))
  end
  local crc_table = {}
  for n = 0, 255 do
    local hi, lo = 0, n
    for _ = 1, 8 do
      local low = lo % 2
      hi, lo = floor(hi / 2), floor(lo / 2) + (hi % 2) * 32768
      if low == 1 then
        hi, lo = xor16(hi, 60856), xor16(lo, 33568)
      end
    end
    crc_table[n + 1] = CHAR[floor(hi / 256)] .. CHAR[hi % 256] .. CHAR[floor(lo / 256)] .. CHAR[lo % 256]
  end
  CRC_T = table.concat(crc_table)
  built = true
end

local function native_crc(a, b)
  local host = rawget(_ENV, 'ctx')
  local hash = type(host) == 'table' and host.hash
  if type(hash) ~= 'table' or type(hash.crc32) ~= 'function' then
    return nil
  end
  local ok, n = pcall(hash.crc32, hash, a .. b)
  if not ok or type(n) ~= 'number' or n ~= n or n ~= floor(n) then
    return nil
  end
  if n < -2147483648 or n >= 4294967296 then
    return nil
  end
  local b0 = n % 256
  local q = (n - b0) / 256
  local b1 = q % 256
  q = (q - b1) / 256
  local b2 = q % 256
  q = (q - b2) / 256
  local b3 = q % 256
  return CHAR[b3] .. CHAR[b2] .. CHAR[b1] .. CHAR[b0]
end

Checksum.crc = function(a, b)
  local native = native_crc(a, b)
  if native then
    return native
  end
  if not built then
    build()
  end
  local c0, c1, c2, c3 = 255, 255, 255, 255
  local byte = string.byte
  local x4, x4h, lo, hi, l16, h16, ct = X4, X4H, LO, HI, L16, H16, CRC_T
  for pass = 1, 2 do
    local s = pass == 1 and a or b
    for i = 1, #s do
      local d = byte(s, i)
      local idx = x4[l16[c3] + lo[d]] + x4h[h16[c3] + hi[d]]
      local j = idx * 4 + 1
      local t0, t1, t2, t3 = byte(ct, j, j + 3)
      c0, c1, c2, c3 =
        t0,
        x4[l16[c0] + lo[t1]] + x4h[h16[c0] + hi[t1]],
        x4[l16[c1] + lo[t2]] + x4h[h16[c1] + hi[t2]],
        x4[l16[c2] + lo[t3]] + x4h[h16[c2] + hi[t3]]
    end
  end
  return CHAR[255 - c0] .. CHAR[255 - c1] .. CHAR[255 - c2] .. CHAR[255 - c3]
end

Checksum.adler_feed = function(a, b, data)
  local byte = string.byte
  local n, i = #data, 1
  while i + 7 <= n do
    local stop = i + 1992
    if stop > n - 7 then
      stop = n - 7
    end
    while i <= stop do
      local b1, b2, b3, b4, b5, b6, b7, b8 = byte(data, i, i + 7)
      b = b + 8 * a + 8 * b1 + 7 * b2 + 6 * b3 + 5 * b4 + 4 * b5 + 3 * b6 + 2 * b7 + b8
      a = a + b1 + b2 + b3 + b4 + b5 + b6 + b7 + b8
      i = i + 8
    end
    a, b = a % 65521, b % 65521
  end
  while i <= n do
    local d = byte(data, i)
    a = a + d
    b = b + a
    i = i + 1
  end
  return a % 65521, b % 65521
end

return Checksum
