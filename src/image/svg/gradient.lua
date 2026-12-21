local max, min, sqrt = math.max, math.min, math.sqrt
local G = {}

local function c(r, ref, d)
  if not r or r == '' then
    return d
  end
  r = r:gsub('^%s+', ''):gsub('%s+$', '')
  local p = r:match('^([+-]?%d*%.?%d+)%%$')
  if p then
    return tonumber(p) * (ref or 0) / 100
  end
  return tonumber(r:match('^[+-]?%d*%.?%d+')) or d
end

function G.build(p, defs, box)
  local d = defs[p.g]
  if not (d and d.stops and d.stops[1]) then
    return nil
  end
  local s = {}
  for i = 1, #d.stops do
    local e = d.stops[i]
    local x = e.c
    if x then
      s[#s + 1] = { o = max(0, min(1, tonumber(e.o) or 0)), c = { x[1], x[2], x[3], x[4] or 1 } }
    end
  end
  if #s == 0 then
    return nil
  end
  local a = d.a
  local g = { k = d.k == 'radial' and 'r' or 'l', b = box, s = s, al = tonumber(p.al) or 1 }
  if g.k == 'r' then
    g.x, g.y, g.r = c(a.cx, 1, 0.5), c(a.cy, 1, 0.5), max(0.0001, c(a.r, 1, 0.5))
  else
    g.x1, g.y1, g.x2, g.y2 = c(a.x1, 1, 0), c(a.y1, 1, 0), c(a.x2, 1, 1), c(a.y2, 1, 0)
  end
  return g
end

function G.sample(g, px, py)
  local b = g.b
  local x = b.w > 0 and (px - b.minx) / b.w or 0.5
  local y = b.h > 0 and (py - b.miny) / b.h or 0.5
  local t
  if g.k == 'r' then
    t = sqrt((x - g.x) * (x - g.x) + (y - g.y) * (y - g.y)) / g.r
  else
    local dx, dy = g.x2 - g.x1, g.y2 - g.y1
    local d = dx * dx + dy * dy
    t = d > 0 and ((x - g.x1) * dx + (y - g.y1) * dy) / d or 0
  end
  if t < 0 then
    t = 0
  elseif t > 1 then
    t = 1
  end
  local s = g.s
  local a, z = s[1], s[#s]
  local c1, c2, f = z.c, z.c, 0
  if t <= a.o then
    c1, c2 = a.c, a.c
  elseif t < z.o then
    for i = 2, #s do
      local b2 = s[i]
      if t <= b2.o then
        local sp = b2.o - a.o
        c1, c2, f = a.c, b2.c, sp > 0 and (t - a.o) / sp or 0
        break
      end
      a = b2
    end
  end
  return (c1[1] or 0) + ((c2[1] or 0) - (c1[1] or 0)) * f,
    (c1[2] or 0) + ((c2[2] or 0) - (c1[2] or 0)) * f,
    (c1[3] or 0) + ((c2[3] or 0) - (c1[3] or 0)) * f,
    ((c1[4] or 1) + ((c2[4] or 1) - (c1[4] or 1)) * f) * (g.al or 1)
end

return G
