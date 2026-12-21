local Penalty = {}

local function scan_line(line, n, lost)
  local prev, run = line[0], 1
  for i = 1, n - 1 do
    local value = line[i]
    if value == prev then
      run = run + 1
    else
      if run >= 5 then
        lost = lost + run - 2
      end
      prev, run = value, 1
    end
  end
  if run >= 5 then
    lost = lost + run - 2
  end
  for i = 0, n - 11 do
    local b0, b1, b2, b3, b4 = line[i], line[i + 1], line[i + 2], line[i + 3], line[i + 4]
    local b5, b6, b7, b8, b9, b10 =
      line[i + 5], line[i + 6], line[i + 7], line[i + 8], line[i + 9], line[i + 10]
    local p1 = b0
      and not b1
      and b2
      and b3
      and b4
      and not b5
      and b6
      and not b7
      and not b8
      and not b9
      and not b10
    local p2 = not b0
      and not b1
      and not b2
      and not b3
      and b4
      and not b5
      and b6
      and b7
      and b8
      and not b9
      and b10
    if p1 or p2 then
      lost = lost + 40
    end
  end
  return lost
end

function Penalty.score(m, n)
  local lost = 0
  for r = 0, n - 1 do
    lost = scan_line(m[r], n, lost)
  end
  local col = {}
  for c = 0, n - 1 do
    for r = 0, n - 1 do
      col[r] = m[r][c]
    end
    lost = scan_line(col, n, lost)
  end
  for r = 0, n - 2 do
    for c = 0, n - 2 do
      local v = m[r][c]
      if m[r][c + 1] == v and m[r + 1][c] == v and m[r + 1][c + 1] == v then
        lost = lost + 3
      end
    end
  end
  local dark = 0
  for r = 0, n - 1 do
    for c = 0, n - 1 do
      if m[r][c] then
        dark = dark + 1
      end
    end
  end
  local percent = dark / (n * n)
  lost = lost + math.floor(math.abs(percent * 100 - 50) / 5) * 10
  return lost
end

return Penalty
