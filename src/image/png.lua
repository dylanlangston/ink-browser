-- Minimal grayscale PNG writer.
-- The zlib stream uses stored (uncompressed) deflate blocks, so no compressor
-- is needed. CRC32 and Adler32 live in checksum.lua and keep exact arithmetic
-- on 32-bit and 64-bit Lua without bitwise operators.

local Chars = dofile('src/image/chars.lua')
local Checksum = dofile('src/image/checksum.lua')
local Async = dofile('src/async.lua')

local PNG = {}

local SIGNATURE = '\137PNG\r\n\26\n'
local CHAR = Chars.byte

local u32 = function(hi, lo)
  return CHAR[math.floor(hi / 256) % 256]
    .. CHAR[hi % 256]
    .. CHAR[math.floor(lo / 256) % 256]
    .. CHAR[lo % 256]
end
local u32n = function(n)
  return u32(math.floor(n / 65536) % 65536, n % 65536)
end

local function chunk(kind, data)
  return u32n(#data) .. kind .. data .. Checksum.crc(kind, data)
end

local sink_write = function(sink, data)
  local ok, r1, r2
  if sink.write then
    ok, r1, r2 = pcall(function()
      return sink:write(data)
    end)
  else
    ok, r1, r2 = pcall(sink, data)
  end
  if not ok then
    return nil, r1
  end
  if r1 == false or r1 == nil then
    return nil, r2 or 'write_failed'
  end
  return true
end

local string_sink = function()
  local parts = {}
  return {
    write = function(_, data)
      parts[#parts + 1] = data
      return true
    end,
    result = function()
      return table.concat(parts)
    end,
  }
end

local FLUSH_BYTES = 16384

PNG.encoder = function(sink, w, h, opts)
  opts = opts or {}
  local encoder = {
    w = w,
    h = h,
    rows = 0,
    raw = {},
    raw_len = 0,
    a = 1,
    b = 0,
    partial = '',
    sink = sink,
    first_idat = true,
    started = false,
  }

  local function ensure_started()
    if encoder.started then
      return true
    end
    if
      type(w) ~= 'number'
      or type(h) ~= 'number'
      or w < 1
      or h < 1
      or w % 1 ~= 0
      or h % 1 ~= 0
      or w > 2147483647
      or h > 2147483647
    then
      return nil, 'bad_size'
    end
    local ok, err = sink_write(sink, SIGNATURE .. chunk('IHDR', u32n(w) .. u32n(h) .. '\8\0\0\0\0'))
    if not ok then
      return nil, err
    end
    encoder.started = true
    return true
  end

  local function flush(final)
    local started, serr = ensure_started()
    if not started then
      return nil, serr
    end
    local data = table.concat(encoder.raw)
    encoder.raw, encoder.raw_len = {}, 0
    local parts, np = {}, 0
    if encoder.first_idat then
      encoder.first_idat = false
      np = np + 1
      parts[np] = '\120\1'
    end
    local n, at = #data, 1
    if n == 0 then
      np = np + 1
      parts[np] = CHAR[final and 1 or 0] .. '\0\0\255\255'
    else
      while at <= n do
        local len = math.min(65535, n - at + 1)
        local last = final and at + len - 1 == n
        np = np + 1
        parts[np] = CHAR[last and 1 or 0]
          .. CHAR[len % 256]
          .. CHAR[math.floor(len / 256) % 256]
          .. CHAR[255 - len % 256]
          .. CHAR[255 - math.floor(len / 256) % 256]
        np = np + 1
        parts[np] = data:sub(at, at + len - 1)
        at = at + len
      end
    end
    encoder.a, encoder.b = Checksum.adler_feed(encoder.a, encoder.b, data)
    if final then
      np = np + 1
      parts[np] = u32(encoder.b, encoder.a)
    end
    local ok, err = sink_write(sink, chunk('IDAT', table.concat(parts, '', 1, np)))
    Async.checkpoint()
    if not ok then
      return nil, err
    end
    return true
  end

  encoder.row = function(_, row)
    local started, serr = ensure_started()
    if not started then
      return nil, serr
    end
    if #row ~= w then
      return nil, 'row_size'
    end
    local raw = encoder.raw
    raw[#raw + 1] = '\0'
    raw[#raw + 1] = row
    encoder.raw_len = encoder.raw_len + w + 1
    encoder.rows = encoder.rows + 1
    if encoder.raw_len >= FLUSH_BYTES then
      local ok, err = flush(false)
      if not ok then
        return nil, err
      end
    end
    return true
  end

  encoder.pixels = function(_, data, len)
    local started, serr = ensure_started()
    if not started then
      return nil, serr
    end
    len = len or #data
    if encoder.rows >= h then
      return nil, 'too_many_rows'
    end
    local parts = {}
    local at = 1
    if #encoder.partial > 0 then
      local need = w - #encoder.partial
      local take = data:sub(1, math.min(need, len))
      local merged = encoder.partial .. take
      at = #take + 1
      if #merged == w then
        parts[#parts + 1] = merged
        encoder.partial = ''
      else
        encoder.partial = merged
      end
    end
    while at + w - 1 <= len do
      parts[#parts + 1] = data:sub(at, at + w - 1)
      at = at + w
    end
    if at <= len then
      encoder.partial = data:sub(at, len)
    end
    for _, row in ipairs(parts) do
      local ok, err = encoder:row(row)
      if not ok then
        return nil, err
      end
    end
    return true
  end

  encoder.finish = function()
    local started, serr = ensure_started()
    if not started then
      return nil, serr
    end
    if encoder.rows ~= h then
      return nil, 'row_count'
    end
    if #encoder.partial > 0 then
      return nil, 'partial_row'
    end
    local ok, err = flush(true)
    if not ok then
      return nil, err
    end
    ok, err = sink_write(sink, chunk('IEND', ''))
    if not ok then
      return nil, err
    end
    return true
  end

  return encoder
end

PNG.gray = function(w, h, pixels)
  local sink = string_sink()
  local enc = PNG.encoder(sink, w, h)
  local ok, err = enc:pixels(pixels, w * h)
  if not ok then
    return nil, err
  end
  ok, err = enc:finish()
  if not ok then
    return nil, err
  end
  return sink.result()
end

return PNG
