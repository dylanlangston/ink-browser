-- Macroblock luma prediction over row-table planes.
-- R[0] is the row above the macroblock, R[1..16] are its output rows;
-- columns are offset by two so x=-1 is index 1.

local Predict = {}

local floor = math.floor

Predict.fixup_left = function(R, mode, top)
  if mode == 0 and not top then
    local above = R[0]
    for i = 0, 15 do
      R[i + 1][1] = above[i + 2]
    end
  elseif top then
    for i = 1, 16 do
      R[i][1] = 129
    end
  else
    for i = 0, 16 do
      R[i][1] = 129
    end
  end
end

Predict.copy_down = function(R, x0)
  local above = R[0]
  local col = x0 + 18
  local r4, r8, r12 = R[4], R[8], R[12]
  for i = 0, 3 do
    local v = above[col + i]
    r4[col + i] = v
    r8[col + i] = v
    r12[col + i] = v
  end
end

Predict.fill = function(R, x0, mode)
  local above = R[0]
  local cx = x0 + 2
  local lx = x0 + 1
  if mode == 0 then
    local sum = 0
    for y = 1, 16 do
      sum = sum + R[y][lx]
    end
    for x = 0, 15 do
      sum = sum + above[cx + x]
    end
    local v = floor((sum + 16) / 32)
    for y = 1, 16 do
      local row = R[y]
      for x = cx, cx + 15 do
        row[x] = v
      end
    end
  elseif mode == 1 then
    for y = 1, 16 do
      local row = R[y]
      for x = 0, 15 do
        row[cx + x] = above[cx + x]
      end
    end
  elseif mode == 2 then
    for y = 1, 16 do
      local row = R[y]
      local lv = R[y][lx]
      for x = cx, cx + 15 do
        row[x] = lv
      end
    end
  else
    local p = above[lx]
    for y = 1, 16 do
      local row = R[y]
      local lv = row[lx] - p
      for x = 0, 15 do
        local v = above[cx + x] + lv
        if v < 0 then
          v = 0
        elseif v > 255 then
          v = 255
        end
        row[cx + x] = v
      end
    end
  end
end

return Predict
