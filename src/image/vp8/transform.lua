-- VP8 inverse Walsh and IDCT into caller-supplied tmp/out arrays.
-- Coefficients are read from a flat block table at base+1..base+16 and
-- dequantized on the fly (f1 for the DC coefficient, f2 for the rest).

local Transform = {}

local COS = 20091
local SIN = 35468
local floor = math.floor

Transform.walsh = function(inp, base, f1, f2, tmp, out)
  for i = 0, 3 do
    local x1 = inp[base + i + 1] * (i == 0 and f1 or f2)
    local x13 = inp[base + i + 13] * f2
    local x5 = inp[base + i + 5] * f2
    local x9 = inp[base + i + 9] * f2
    local a1 = x1 + x13
    local b1 = x5 + x9
    local c1 = x5 - x9
    local d1 = x1 - x13
    tmp[i + 1], tmp[i + 5] = a1 + b1, c1 + d1
    tmp[i + 9], tmp[i + 13] = a1 - b1, d1 - c1
  end
  for i = 0, 3 do
    local b = i * 4
    local a1 = tmp[b + 1] + tmp[b + 4]
    local b1 = tmp[b + 2] + tmp[b + 3]
    local c1 = tmp[b + 2] - tmp[b + 3]
    local d1 = tmp[b + 1] - tmp[b + 4]
    out[b + 1] = floor((a1 + b1 + 3) / 8)
    out[b + 2] = floor((c1 + d1 + 3) / 8)
    out[b + 3] = floor((a1 - b1 + 3) / 8)
    out[b + 4] = floor((d1 - c1 + 3) / 8)
  end
end

Transform.idct = function(inp, base, f1, f2, dc, tmp, out)
  for i = 0, 3 do
    local c1
    if i == 0 then
      c1 = dc ~= nil and dc or inp[base + 1] * f1
    else
      c1 = inp[base + i + 1] * f2
    end
    local c9 = inp[base + i + 9] * f2
    local c5 = inp[base + i + 5] * f2
    local c13 = inp[base + i + 13] * f2
    local a1 = c1 + c9
    local b1 = c1 - c9
    local t1 = floor(c5 * SIN / 65536)
    local t2 = c13 + floor(c13 * COS / 65536)
    local cc = t1 - t2
    t1 = c5 + floor(c5 * COS / 65536)
    t2 = floor(c13 * SIN / 65536)
    local d1 = t1 + t2
    tmp[i + 1] = a1 + d1
    tmp[i + 13] = a1 - d1
    tmp[i + 5] = b1 + cc
    tmp[i + 9] = b1 - cc
  end
  for i = 0, 3 do
    local b = i * 4
    local a1 = tmp[b + 1] + tmp[b + 3]
    local b1 = tmp[b + 1] - tmp[b + 3]
    local t1 = floor(tmp[b + 2] * SIN / 65536)
    local t2 = tmp[b + 4] + floor(tmp[b + 4] * COS / 65536)
    local c1 = t1 - t2
    t1 = tmp[b + 2] + floor(tmp[b + 2] * COS / 65536)
    t2 = floor(tmp[b + 4] * SIN / 65536)
    local d1 = t1 + t2
    out[b + 1] = floor((a1 + d1 + 4) / 8)
    out[b + 4] = floor((a1 - d1 + 4) / 8)
    out[b + 2] = floor((b1 + c1 + 4) / 8)
    out[b + 3] = floor((b1 - c1 + 4) / 8)
  end
end

return Transform
