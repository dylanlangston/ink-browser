-- Keyframe intra mode decoding. Prev/current row mode arrays are swapped each
-- macroblock row; bmodes live in flat per-column arrays and are returned as a
-- table plus base offset for the reconstructor.

local Bool = dofile('src/image/vp8/bool.lua')
local Data = dofile('src/image/vp8/data.lua')

local Modes = {}

local get = Bool.get
local byte, floor = string.byte, math.floor
local KF_BMODE = Data.KF_BMODE

local KF_YMODE = { 145, 156, 163, 128 }
local KF_UVMODE = { 142, 114, 183 }
local YMODE_TREE = { -4, 2, 4, 6, 0, -1, -2, -3 }
local UVMODE_TREE = { 0, 2, -1, 4, -2, -3 }
local BMODE_TREE = { 0, 2, -1, 4, -2, 6, 8, 12, -3, 10, -5, -6, -4, 14, -7, 16, -8, -9 }
local MB_TO_B = { 0, 2, 3, 1 }
local B_PRED = 4
local HALF = {}
for i = 0, 32 do
  HALF[i + 1] = floor(i / 2)
end

Modes.new = function(cols)
  local above_ym, row_ym = {}, {}
  local above_bm, row_bm = {}, {}
  for c = 1, cols do
    above_ym[c], row_ym[c] = 0, 0
  end
  for i = 1, cols * 16 do
    above_bm[i], row_bm[i] = 0, 0
  end
  return { cols = cols, above_ym = above_ym, row_ym = row_ym, above_bm = above_bm, row_bm = row_bm }
end

Modes.next_row = function(M)
  M.above_ym, M.row_ym = M.row_ym, M.above_ym
  M.above_bm, M.row_bm = M.row_bm, M.above_bm
end

Modes.decode = function(M, bool, col)
  local row_ym, row_bm, above_bm = M.row_ym, M.row_bm, M.above_bm
  local curbase = (col - 1) * 16
  local leftbase = (col - 2) * 16
  local above_ym = M.above_ym[col]
  local left_ym = col > 1 and row_ym[col - 1] or 0
  local ym = Bool.tree(bool, YMODE_TREE, KF_YMODE)
  if ym == B_PRED then
    for b = 1, 16 do
      local a, l
      if b < 5 then
        if above_ym ~= B_PRED then
          a = MB_TO_B[above_ym + 1]
        else
          a = above_bm[curbase + b + 12]
        end
      else
        a = row_bm[curbase + b - 4]
      end
      if b % 4 == 1 then
        if left_ym ~= B_PRED then
          l = MB_TO_B[left_ym + 1]
        else
          l = row_bm[leftbase + b + 3]
        end
      else
        l = row_bm[curbase + b - 1]
      end
      local base = (a * 10 + l) * 9
      local i = 0
      repeat
        local bit = get(bool, byte(KF_BMODE, base + HALF[i + 1] + 1))
        i = BMODE_TREE[i + 1 + bit]
      until i <= 0
      row_bm[curbase + b] = -i
    end
  end
  Bool.tree(bool, UVMODE_TREE, KF_UVMODE)
  row_ym[col] = ym
  return ym, row_bm, curbase
end

return Modes
