-- VP8 boolean arithmetic decoder. State is a flat array so hot reads use the
-- array part of the table: range, value, count, pos, stop, chunk, cstart,
-- clen, data. Hot callers localize Bool.get and pass the state explicitly.
-- Input bytes are fetched in 4 KB chunks from string or Source sources.

local Bool = {}

local CHUNK = 4096
local byte, floor = string.byte, math.floor
local sub = string.sub

local HALF = {}
for i = 0, 32 do
  HALF[i + 1] = floor(i / 2)
end

local fetch = function(data, a, b)
  if type(data) == 'string' then
    return sub(data, a, b)
  end
  local s = data:sub(a, b)
  return s or ''
end

Bool.new = function(data, at, len)
  local size = #data
  if type(data) ~= 'string' and data.size then
    size = data:size()
  end
  local stop = at + (len or (size - at + 1))
  local B = {
    255,
    0,
    0,
    at,
    stop,
    '',
    at,
    0,
    data,
  }
  if stop - at >= 2 then
    local hi = at + CHUNK - 1
    if hi >= stop then
      hi = stop - 1
    end
    local chunk = fetch(data, at, hi)
    B[6], B[7], B[8] = chunk, at, #chunk
    B[2] = byte(chunk, 1) * 256 + byte(chunk, 2)
    B[4] = at + 2
  else
    B[4] = stop
  end
  return B
end

Bool.get = function(B, prob)
  local range, value = B[1], B[2]
  local split = 1 + floor((range - 1) * prob / 256)
  local big = split * 256
  local bit
  if value >= big then
    bit = 1
    range = range - split
    value = value - big
  else
    bit = 0
    range = split
  end
  if range < 128 then
    local count, pos = B[3], B[4]
    local stop = B[5]
    repeat
      value = value * 2
      range = range * 2
      count = count + 1
      if count == 8 then
        count = 0
        if pos < stop then
          local cstart = B[7]
          local idx = pos - cstart + 1
          local clen = B[8]
          local chunk = B[6]
          if idx > clen then
            local hi = pos + CHUNK - 1
            if hi >= stop then
              hi = stop - 1
            end
            chunk = fetch(B[9], pos, hi)
            B[6], B[7], B[8] = chunk, pos, #chunk
            cstart, idx, clen = pos, 1, #chunk
          end
          if idx <= clen then
            value = value + byte(chunk, idx)
            pos = pos + 1
          else
            pos = stop
          end
        end
      end
    until range >= 128
    B[3], B[4] = count, pos
  end
  B[1], B[2] = range, value
  return bit
end

Bool.bit = function(B)
  return Bool.get(B, 128)
end

Bool.uint = function(B, bits)
  local z = 0
  for _ = 1, bits do
    z = z * 2 + Bool.get(B, 128)
  end
  return z
end

Bool.int = function(B, bits)
  local z = Bool.uint(B, bits)
  return Bool.get(B, 128) == 1 and -z or z
end

Bool.maybe_int = function(B, bits)
  if Bool.get(B, 128) == 1 then
    return Bool.int(B, bits)
  end
  return 0
end

Bool.tree = function(B, tree, probs)
  local i = 0
  repeat
    local bit = Bool.get(B, probs[HALF[i + 1] + 1])
    i = tree[i + 1 + bit]
  until i <= 0
  return -i
end

return Bool
