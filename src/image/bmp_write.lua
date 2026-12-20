-- 8-bit grayscale BMP writer.
local Chars = dofile('src/image/chars.lua')

local BMPWrite = {}

local CHAR = Chars.byte

local function u16(n)
  return CHAR[n % 256] .. CHAR[math.floor(n / 256) % 256]
end

local function u32(n)
  return u16(n % 65536) .. u16(math.floor(n / 65536) % 65536)
end

local palette = {}
for i = 0, 255 do
  palette[#palette + 1] = CHAR[i] .. CHAR[i] .. CHAR[i] .. '\0'
end
palette = table.concat(palette)

BMPWrite.gray = function(w, h, rows)
  local stride = math.floor((w + 3) / 4) * 4
  local pad = stride > w and string.rep('\0', stride - w) or ''
  local offset = 54 + 1024
  local size = offset + stride * h
  local parts = {
    'BM',
    u32(size),
    '\0\0\0\0',
    u32(offset),
    u32(40),
    u32(w),
    u32(h),
    u16(1),
    u16(8),
    u32(0),
    u32(stride * h),
    u32(2835),
    u32(2835),
    u32(256),
    u32(256),
    palette,
  }
  for y = h, 1, -1 do
    local row = rows[y] or ''
    if #row < w then
      row = row .. string.rep('\0', w - #row)
    end
    parts[#parts + 1] = row:sub(1, w) .. pad
  end
  return table.concat(parts)
end

return BMPWrite
