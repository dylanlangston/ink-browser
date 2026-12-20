-- 4x4 luma intra prediction over row-table planes.
-- R[base] is the above row and R[base+1..4] are the four output rows.
-- Averages use precomputed integer tables so the inner math stays exact and
-- branch-light; the optional residual is added after clamping the prediction.

local Chars = dofile('src/image/chars.lua')

local Sub = {}

local CHAR = Chars.byte
local byte, floor = string.byte, math.floor
local A2, A4 = {}, {}
for s = 0, 510 do
  A2[s + 1] = CHAR[floor((s + 1) / 2)]
end
for s = 0, 1020 do
  A4[s + 1] = CHAR[floor((s + 2) / 4)]
end
A2, A4 = table.concat(A2), table.concat(A4)

local OUT = {}

local predict_rows

predict_rows = function(R, base, x0, mode, res)
  local above = R[base]
  local cx = x0 + 2
  local lx = x0 + 1
  local am = above[lx]
  local a0, a1, a2, a3 = above[cx], above[cx + 1], above[cx + 2], above[cx + 3]
  local a4, a5, a6, a7 = above[cx + 4], above[cx + 5], above[cx + 6], above[cx + 7]
  local c1, c2, c3, c4 = R[base + 1], R[base + 2], R[base + 3], R[base + 4]
  local l0, l1, l2, l3 = c1[lx], c2[lx], c3[lx], c4[lx]
  local o = OUT
  if mode == 0 then
    local v = floor((4 + a0 + a1 + a2 + a3 + l0 + l1 + l2 + l3) / 8)
    for i = 1, 16 do
      o[i] = v
    end
  elseif mode == 1 then
    local a = am
    for y = 1, 4 do
      local l = R[base + y][lx]
      local k = (y - 1) * 4
      o[k + 1] = l + a0 - a
      o[k + 2] = l + a1 - a
      o[k + 3] = l + a2 - a
      o[k + 4] = l + a3 - a
    end
  elseif mode == 2 then
    local p0 = byte(A4, am + 2 * a0 + a1 + 1)
    local p1 = byte(A4, a0 + 2 * a1 + a2 + 1)
    local p2 = byte(A4, a1 + 2 * a2 + a3 + 1)
    local p3 = byte(A4, a2 + 2 * a3 + a4 + 1)
    for y = 0, 3 do
      local k = y * 4
      o[k + 1], o[k + 2], o[k + 3], o[k + 4] = p0, p1, p2, p3
    end
  elseif mode == 3 then
    local p0 = byte(A4, am + 2 * l0 + l1 + 1)
    local p1 = byte(A4, l0 + 2 * l1 + l2 + 1)
    local p2 = byte(A4, l1 + 2 * l2 + l3 + 1)
    local p3 = byte(A4, l2 + 2 * l3 + l3 + 1)
    o[1], o[2], o[3], o[4] = p0, p0, p0, p0
    o[5], o[6], o[7], o[8] = p1, p1, p1, p1
    o[9], o[10], o[11], o[12] = p2, p2, p2, p2
    o[13], o[14], o[15], o[16] = p3, p3, p3, p3
  elseif mode == 4 then
    local p0 = byte(A4, a0 + 2 * a1 + a2 + 1)
    local p1 = byte(A4, a1 + 2 * a2 + a3 + 1)
    local p2 = byte(A4, a2 + 2 * a3 + a4 + 1)
    local p3 = byte(A4, a3 + 2 * a4 + a5 + 1)
    local p4 = byte(A4, a4 + 2 * a5 + a6 + 1)
    local p5 = byte(A4, a5 + 2 * a6 + a7 + 1)
    local p6 = byte(A4, a6 + 3 * a7 + 1)
    o[1], o[2], o[3], o[4] = p0, p1, p2, p3
    o[5], o[6], o[7], o[8] = p1, p2, p3, p4
    o[9], o[10], o[11], o[12] = p2, p3, p4, p5
    o[13], o[14], o[15], o[16] = p3, p4, p5, p6
  elseif mode == 5 then
    local p0 = byte(A4, l0 + 2 * am + a0 + 1)
    local p1 = byte(A4, am + 2 * a0 + a1 + 1)
    local p2 = byte(A4, a0 + 2 * a1 + a2 + 1)
    local p3 = byte(A4, a1 + 2 * a2 + a3 + 1)
    local p4 = byte(A4, l1 + 2 * l0 + am + 1)
    local p5 = byte(A4, l2 + 2 * l1 + l0 + 1)
    local p6 = byte(A4, l3 + 2 * l2 + l1 + 1)
    o[1], o[2], o[3], o[4] = p0, p1, p2, p3
    o[5], o[6], o[7], o[8] = p4, p0, p1, p2
    o[9], o[10], o[11], o[12] = p5, p4, p0, p1
    o[13], o[14], o[15], o[16] = p6, p5, p4, p0
  elseif mode == 6 then
    local r0 = byte(A2, am + a0 + 1)
    local r1 = byte(A2, a0 + a1 + 1)
    local r2 = byte(A2, a1 + a2 + 1)
    local r3 = byte(A2, a2 + a3 + 1)
    local s0 = byte(A4, am + 2 * a0 + a1 + 1)
    local s1 = byte(A4, a0 + 2 * a1 + a2 + 1)
    local s2 = byte(A4, a1 + 2 * a2 + a3 + 1)
    local s3 = byte(A4, a2 + 2 * a3 + a4 + 1)
    local u0 = byte(A4, l0 + 2 * am + a0 + 1)
    local u1 = byte(A4, l1 + 2 * l0 + am + 1)
    local u2 = byte(A4, l2 + 2 * l1 + l0 + 1)
    o[1], o[2], o[3], o[4] = r0, r1, r2, r3
    o[5], o[6], o[7], o[8] = u0, s0, s1, s2
    o[9], o[10], o[11], o[12] = u1, r0, r1, r2
    o[13], o[14], o[15], o[16] = u2, u0, s0, s1
  elseif mode == 7 then
    local r0 = byte(A2, a0 + a1 + 1)
    local r1 = byte(A2, a1 + a2 + 1)
    local r2 = byte(A2, a2 + a3 + 1)
    local r3 = byte(A2, a3 + a4 + 1)
    local s0 = byte(A4, a0 + 2 * a1 + a2 + 1)
    local s1 = byte(A4, a1 + 2 * a2 + a3 + 1)
    local s2 = byte(A4, a2 + 2 * a3 + a4 + 1)
    local s3 = byte(A4, a3 + 2 * a4 + a5 + 1)
    o[1], o[2], o[3], o[4] = r0, r1, r2, r3
    o[5], o[6], o[7], o[8] = s0, s1, s2, s3
    o[9], o[10], o[11], o[12] = r1, r2, r3, byte(A4, a4 + 2 * a5 + a6 + 1)
    o[13], o[14], o[15], o[16] = s1, s2, s3, byte(A4, a5 + 2 * a6 + a7 + 1)
  elseif mode == 8 then
    local p0 = byte(A2, l0 + am + 1)
    local p1 = byte(A4, l0 + 2 * am + a0 + 1)
    local p2 = byte(A4, am + 2 * a0 + a1 + 1)
    local p3 = byte(A4, a0 + 2 * a1 + a2 + 1)
    local p4 = byte(A2, l1 + l0 + 1)
    local p5 = byte(A4, l1 + 2 * l0 + am + 1)
    local p6 = byte(A2, l2 + l1 + 1)
    local p7 = byte(A4, l2 + 2 * l1 + l0 + 1)
    local p8 = byte(A2, l3 + l2 + 1)
    local p9 = byte(A4, l3 + 2 * l2 + l1 + 1)
    o[1], o[2], o[3], o[4] = p0, p1, p2, p3
    o[5], o[6], o[7], o[8] = p4, p5, p0, p1
    o[9], o[10], o[11], o[12] = p6, p7, p4, p5
    o[13], o[14], o[15], o[16] = p8, p9, p6, p7
  else
    local h0 = byte(A2, l0 + l1 + 1)
    local h1 = byte(A4, l0 + 2 * l1 + l2 + 1)
    local h2 = byte(A2, l1 + l2 + 1)
    local h3 = byte(A4, l1 + 2 * l2 + l3 + 1)
    local h4 = byte(A2, l2 + l3 + 1)
    local h5 = byte(A4, l2 + 3 * l3 + 1)
    o[1], o[2], o[3], o[4] = h0, h1, h2, h3
    o[5], o[6], o[7], o[8] = h2, h3, h4, h5
    o[9], o[10], o[11], o[12] = h4, h5, l3, l3
    o[13], o[14], o[15], o[16] = l3, l3, l3, l3
  end
  for y = 0, 3 do
    local row = R[base + 1 + y]
    local k = y * 4
    for x = 0, 3 do
      local p = o[k + x + 1]
      if p < 0 then
        p = 0
      elseif p > 255 then
        p = 255
      end
      if res then
        p = p + res[k + x + 1]
        if p < 0 then
          p = 0
        elseif p > 255 then
          p = 255
        end
      end
      row[cx + x] = p
    end
  end
end

Sub.predict_rows = predict_rows

Sub.predict = function(P, x0, y0, mode)
  predict_rows(P.rows, y0, x0, mode, nil)
end

return Sub
