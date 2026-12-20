-- Macroblock reconstruction: prediction, dequant/IDCT of luma blocks and
-- addition of residuals into the sliding row window.

local Transform = dofile('src/image/vp8/transform.lua')
local Predict = dofile('src/image/vp8/predict.lua')
local Sub = dofile('src/image/vp8/submodes.lua')

local Recon = {}

local B_PRED = 4

Recon.mb = function(R, x0, mode, bmodes, bm_off, coeffs, factor, top, nz, tmp, out, y2)
  if x0 == 0 then
    Predict.fixup_left(R, mode, top)
  end
  local y1 = factor.y1
  if mode ~= B_PRED then
    Predict.fill(R, x0, mode)
    if coeffs then
      local y2f = factor.y2
      local y2nz = nz[17]
      if y2nz then
        Transform.walsh(coeffs, 256, y2f[1], y2f[2], tmp, y2)
      end
      local f1, f2 = y1[1], y1[2]
      for b = 0, 15 do
        local dc = y2nz and y2[b + 1] or 0
        if nz[b + 1] or dc ~= 0 then
          Transform.idct(coeffs, b * 16, f1, f2, dc, tmp, out)
          local bc = b % 4
          local br = (b - bc) / 4
          local r0 = br * 4 + 1
          local cx = x0 + bc * 4 + 2
          for y = 0, 3 do
            local row = R[r0 + y]
            local o = y * 4
            local v = row[cx] + out[o + 1]
            if v < 0 then
              v = 0
            elseif v > 255 then
              v = 255
            end
            row[cx] = v
            v = row[cx + 1] + out[o + 2]
            if v < 0 then
              v = 0
            elseif v > 255 then
              v = 255
            end
            row[cx + 1] = v
            v = row[cx + 2] + out[o + 3]
            if v < 0 then
              v = 0
            elseif v > 255 then
              v = 255
            end
            row[cx + 2] = v
            v = row[cx + 3] + out[o + 4]
            if v < 0 then
              v = 0
            elseif v > 255 then
              v = 255
            end
            row[cx + 3] = v
          end
        end
      end
    end
  else
    Predict.copy_down(R, x0)
    local f1, f2 = y1[1], y1[2]
    for r = 0, 3 do
      local base = r * 4
      for c = 0, 3 do
        local b = base + c
        local has = coeffs and nz[b + 1]
        if has then
          Transform.idct(coeffs, b * 16, f1, f2, nil, tmp, out)
        end
        Sub.predict_rows(R, base, x0 + c * 4, bmodes[bm_off + b + 1] or 0, has and out or nil)
      end
    end
  end
end

return Recon
