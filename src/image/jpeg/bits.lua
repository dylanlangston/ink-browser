-- Entropy reader tables and chunked byte source for baseline JPEG.
-- POW holds exact powers of two so reservoir arithmetic stays inside a signed
-- 32-bit integer; fast_table pads Huffman codes up to 8 bits into a direct
-- lookup indexed by the next eight bits of the stream.

local Bits = {}

local POW = { [0] = 1 }
for i = 1, 27 do
  POW[i] = POW[i - 1] * 2
end
Bits.POW = POW

local CHUNK = 8192
local byte, floor = string.byte, math.floor

Bits.fast_table = function(t)
  local sym, len = {}, {}
  for l = 1, 8 do
    local count = t.counts[l]
    if count > 0 then
      local shift = 8 - l
      local pad = POW[shift]
      local at = t.first[l] * pad
      local base = t.index[l]
      for k = 0, count - 1 do
        local s = t.symbols[base + k]
        for p = 0, pad - 1 do
          sym[at + p] = s
          len[at + p] = l
        end
        at = at + pad
      end
    end
  end
  return sym, len
end

Bits.load_chunk = function(src, pos)
  local raw = src:sub(pos, pos + CHUNK - 1)
  local n = #raw
  if n == 0 then
    return nil, pos, nil
  end
  if byte(raw, n) == 0xFF then
    if n == 1 then
      local more = src:sub(pos + 1, pos + 1)
      if more == '' then
        return nil, pos + 1, nil
      end
      raw = raw .. more
      n = 2
    end
    raw = raw:sub(1, n - 1)
    n = n - 1
  end
  local marker
  local m = raw:find('\255[^%z]')
  if m then
    marker = pos + m - 1
    raw = raw:sub(1, m - 1)
    n = m - 1
  end
  local clean = raw:gsub('\255\0', '\255')
  return clean, marker or (pos + n), marker
end

Bits.refill_slow = function(S)
  local buf, count = S.buf, S.count
  while count < 20 do
    if S.cpos > S.clen then
      if S.marker_at then
        S.eof = true
      else
        local clean, next_pos, marker = Bits.load_chunk(S.src, S.load_pos)
        S.load_pos = next_pos
        if marker then
          S.marker_at = marker
        end
        if clean and #clean > 0 then
          S.chunk, S.cpos, S.clen = clean, 1, #clean
        else
          S.eof = true
        end
      end
    end
    if S.eof or S.cpos > S.clen then
      break
    end
    buf = buf * 256 + byte(S.chunk, S.cpos)
    S.cpos = S.cpos + 1
    count = count + 8
  end
  S.buf, S.count = buf, count
end

Bits.slow_symbol = function(S, t)
  local buf, count = S.buf, S.count
  local code, l = 0, 0
  while l < 16 do
    if count < 1 then
      Bits.refill_slow(S)
      buf, count = S.buf, S.count
    end
    local bit = 0
    if count > 0 then
      count = count - 1
      if buf >= POW[count] then
        buf = buf - POW[count]
        bit = 1
      end
    end
    code = code * 2 + bit
    l = l + 1
    local off = code - t.first[l]
    if off >= 0 and off < t.counts[l] then
      S.buf, S.count = buf, count
      if count < 20 and not S.eof then
        Bits.refill_slow(S)
      end
      return t.symbols[t.index[l] + off]
    end
  end
  S.buf, S.count = buf, count
  return 0
end

return Bits
