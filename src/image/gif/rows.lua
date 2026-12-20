-- GIF row compositing: palette-to-luma maps and row merges.
-- Opaque full rows are transformed by a table-driven gsub in C; transparent
-- or truncated rows fall back to a chunked byte loop that keeps old pixels.

local Chars = dofile('src/image/chars.lua')

local Rows = {}

local CHAR = Chars.byte
local byte, sub, concat = string.byte, string.sub, table.concat

Rows.palette_map = function(colors)
  local map, bychar = {}, {}
  for i = 0, 255 do
    local c = CHAR[(colors and colors[i]) or 0]
    map[i] = c
    bychar[CHAR[i]] = c
  end
  return map, bychar
end

Rows.merge = function(indices, base, old, left, vis_w, map, bychar, transparent)
  local src = sub(indices, base + 1, base + vis_w)
  if not transparent and #src == vis_w then
    local over = src:gsub('.', bychar)
    if left == 0 and vis_w == #old then
      return over
    end
    return sub(old, 1, left) .. over .. sub(old, left + vis_w + 1)
  end
  local parts, buf, blen = {}, {}, 0
  for x = 0, vis_w - 1 do
    local idx = byte(src, x + 1)
    local c
    if idx and idx ~= transparent then
      c = map[idx]
    else
      local o = byte(old, left + x + 1)
      c = o and CHAR[o] or '\0'
    end
    blen = blen + 1
    buf[blen] = c
    if blen == 1024 then
      parts[#parts + 1] = concat(buf, '', 1, 1024)
      blen = 0
    end
  end
  if blen > 0 then
    parts[#parts + 1] = concat(buf, '', 1, blen)
  end
  local over = concat(parts)
  if left == 0 and vis_w == #old then
    return over
  end
  return sub(old, 1, left) .. over .. sub(old, left + vis_w + 1)
end

return Rows
