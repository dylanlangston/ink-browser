-- Luma plane. Decoder rows are a 17-row sliding window: row 0 is the row
-- above the current macroblock row, rows 1..16 are the current macroblock
-- row. Each row is offset by two so x=-1 is index 1. Plane.new keeps the
-- full-height form used by the predictor tests.

local Plane = {}

local ROW_EXTRA = 5

Plane.new = function(w, h)
  local len = w + ROW_EXTRA
  local rows = {}
  local top = {}
  for x = 1, len do
    top[x] = 127
  end
  rows[0] = top
  for y = 1, h do
    local row = {}
    row[1] = 129
    rows[y] = row
  end
  return { w = w, h = h, rows = rows }
end

Plane.stream = function(pw)
  local len = pw + ROW_EXTRA
  local rows = {}
  for y = 0, 16 do
    local row = {}
    for x = 1, len do
      row[x] = 0
    end
    rows[y] = row
  end
  local top = rows[0]
  for x = 1, len do
    top[x] = 127
  end
  for y = 1, 16 do
    rows[y][1] = 129
  end
  return rows
end

Plane.rotate = function(rows)
  local bottom = rows[16]
  for i = 16, 1, -1 do
    rows[i] = rows[i - 1]
  end
  rows[0] = bottom
end

Plane.get = function(P, x, y)
  local row = P.rows[y + 1]
  return row and row[x + 2]
end

Plane.put = function(P, x, y, v)
  if v < 0 then
    v = 0
  elseif v > 255 then
    v = 255
  end
  P.rows[y + 1][x + 2] = v
end

return Plane
