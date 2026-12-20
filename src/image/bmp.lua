-- Uncompressed BMP (BI_RGB, 8/24/32 bpp) streaming to grayscale rows.
local Source = dofile('src/image/source.lua')
local Async = dofile('src/async.lua')
local Chars = dofile('src/image/chars.lua')

local BMP = {}

BMP.MAX_PIXELS = 1048576

local CHAR = Chars.byte
local byte, floor = string.byte, math.floor
local char, concat = string.char, table.concat
local unpack = rawget(table, 'unpack')

local pack_row = function(t, n)
  local parts, np, x0 = {}, 0, 0
  while x0 < n do
    local x1 = x0 + 1024
    if x1 > n then
      x1 = n
    end
    np = np + 1
    parts[np] = char(unpack(t, x0 + 1, x1))
    x0 = x1
  end
  if np == 1 then
    return parts[1]
  end
  return concat(parts, '', 1, np)
end

local u16 = function(s, at)
  local a, b = s:byte(at), s:byte(at + 1)
  if not a or not b then
    return nil
  end
  return a + b * 256
end

local u32 = function(s, at)
  local a, b, c, d = s:byte(at), s:byte(at + 1), s:byte(at + 2), s:byte(at + 3)
  if not a or not b or not c or not d then
    return nil
  end
  return a + b * 256 + c * 65536 + d * 16777216
end

local i32 = function(s, at)
  local v = u32(s, at)
  if not v then
    return nil
  end
  if v >= 2147483648 then
    return v - 4294967296
  end
  return v
end

local luma = function(r, g, b)
  return floor(0.299 * r + 0.587 * g + 0.114 * b + 0.5)
end

BMP.open = function(value, opts)
  opts = opts or {}
  local src = Source.of(value)
  if not Source.is(src) or src:sub(1, 2) ~= 'BM' or src:size() < 54 then
    return nil, 'not_bmp'
  end
  local offset = u32(src, 11)
  local dib = u32(src, 15)
  local width = i32(src, 19)
  local height = i32(src, 23)
  local bpp = u16(src, 29)
  local compression = u32(src, 31)
  if not offset or not dib or not width or not height or not bpp or not compression then
    return nil, 'truncated'
  end
  if compression ~= 0 or width < 1 or height == 0 then
    return nil, 'unsupported'
  end
  if dib < 40 or 14 + dib > src:size() then
    return nil, 'bad_header'
  end
  if offset < 14 + dib or offset > src:size() then
    return nil, 'bad_offset'
  end
  if bpp ~= 8 and bpp ~= 24 and bpp ~= 32 then
    return nil, 'unsupported'
  end
  local topdown = height < 0
  local h = topdown and -height or height
  local w = width
  if w * h > (opts.max_pixels or BMP.MAX_PIXELS) then
    return nil, 'too_large'
  end
  local stride = floor((bpp * w + 31) / 32) * 4
  if offset + stride * h > src:size() then
    return nil, 'truncated'
  end
  local pmap
  if bpp == 8 then
    local count = math.min(256, floor((offset - 14 - dib) / 4))
    local palette = {}
    for i = 0, count - 1 do
      local at = 15 + dib + i * 4
      palette[i] = CHAR[luma(src:byte(at + 2), src:byte(at + 1), src:byte(at))]
    end
    pmap = {}
    for i = 0, 255 do
      pmap[CHAR[i]] = palette[i] or '\0'
    end
  end

  local job = { width = w, height = h, format = 'bmp' }
  job.run = function(self, emit)
    local chars = {}
    local token = opts.token
    for y = 0, h - 1 do
      if token and token.cancelled then
        return nil, 'cancelled'
      end
      local fy = topdown and y or (h - 1 - y)
      local at = offset + fy * stride + 1
      local row = src:sub(at, at + stride - 1)
      local out
      if bpp == 8 then
        local line = row:sub(1, w)
        if #line < w then
          line = line .. string.rep('\0', w - #line)
        end
        out = line:gsub('.', pmap)
      else
        local step = bpp / 8
        local at3 = 1
        for x = 1, w do
          local b, g, r = byte(row, at3, at3 + 2)
          chars[x] = luma(r or 0, g or 0, b or 0)
          at3 = at3 + step
        end
        out = pack_row(chars, w)
      end
      local ok, err = emit(out, y)
      if ok == false then
        return nil, err
      end
      if y % 8 == 0 then
        Async.checkpoint()
      end
      if opts.on_progress and (y % 16 == 0 or y == h - 1) then
        pcall(opts.on_progress, (y + 1) / h)
      end
    end
    return true
  end
  return job
end

BMP.decode = function(value, opts)
  opts = opts or {}
  local job, err = BMP.open(value, opts)
  if not job then
    return nil, err
  end
  local rows = {}
  local ok, run_err = job:run(function(row, y)
    rows[y + 1] = row
  end)
  if not ok then
    return nil, run_err
  end
  return { width = job.width, height = job.height, pixels = table.concat(rows) }
end

return BMP
