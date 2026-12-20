-- Small GIF helpers: little-endian reads, palette to luma, sub-block joining
-- and the row order for interlaced frames. Reads past the end are zero bytes.

local Blocks = {}

Blocks.is_source = function(x)
  return type(x) == 'table' and type(x.byte) == 'function' and type(x.size) == 'function'
end

local size_of = function(s)
  if type(s) == 'string' then
    return #s
  end
  return s and s.size and s:size() or 0
end

local byte = function(s, at)
  if not s or type(at) ~= 'number' then
    return 0
  end
  return s:byte(at) or 0
end

Blocks.u16 = function(s, at)
  if type(at) ~= 'number' then
    return 0
  end
  return byte(s, at) + byte(s, at + 1) * 256
end

local luma = function(r, g, b)
  return math.floor(0.299 * r + 0.587 * g + 0.114 * b + 0.5)
end

Blocks.palette = function(data, at, count)
  local out = {}
  if type(at) ~= 'number' or type(count) ~= 'number' then
    return out
  end
  for i = 0, count - 1 do
    out[i] = luma(byte(data, at + i * 3), byte(data, at + i * 3 + 1), byte(data, at + i * 3 + 2))
  end
  return out
end

Blocks.sub_blocks = function(data, at)
  local parts = {}
  if (type(data) ~= 'string' and not Blocks.is_source(data)) or type(at) ~= 'number' then
    return '', 1
  end
  local total = size_of(data)
  while true do
    local n = data:byte(at)
    if not n then
      return table.concat(parts), total + 1
    end
    if n == 0 then
      return table.concat(parts), at + 1
    end
    if at + n > total then
      parts[#parts + 1] = data:sub(at + 1)
      return table.concat(parts), total + 1
    end
    parts[#parts + 1] = data:sub(at + 1, at + n)
    at = at + n + 1
  end
end

Blocks.row_order = function(h, interlaced)
  if type(h) ~= 'number' or h < 1 then
    return {}
  end
  h = math.floor(h)
  if not interlaced then
    local order = {}
    for y = 0, h - 1 do
      order[#order + 1] = y
    end
    return order
  end
  local order = {}
  for _, pass in ipairs({ { 0, 8 }, { 4, 8 }, { 2, 4 }, { 1, 2 } }) do
    for y = pass[1], h - 1, pass[2] do
      order[#order + 1] = y
    end
  end
  return order
end

return Blocks
