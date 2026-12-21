local Async = dofile('src/async.lua')
local abs, acos, ceil, cos, max, min, pi, rad, sin, sqrt =
  math.abs, math.acos, math.ceil, math.cos, math.max, math.min, math.pi, math.rad, math.sin, math.sqrt

local Path = {}

local function next_token(d, state)
  local i, n = state.i, state.n
  state.ticks = (state.ticks or 0) + 1
  if state.ticks % 256 == 0 then
    Async.checkpoint()
  end
  while i <= n do
    local b = d:byte(i)
    if (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then
      state.i = i + 1
      return 'cmd', string.char(b)
    elseif (b >= 48 and b <= 57) or b == 46 or b == 43 or b == 45 then
      local s, e = d:find('^[+-]?%d*%.?%d+[eE][+-]?%d+', i)
      if not s then
        s, e = d:find('^[+-]?%d*%.?%d+', i)
      end
      if s and e >= s then
        local v = tonumber(d:sub(s, e))
        if v then
          state.i = e + 1
          return 'num', v
        end
        i = e + 1
      else
        i = i + 1
      end
    else
      i = i + 1
    end
  end
  state.i = i
  return nil
end

function Path.parse(d, max_points, max_subs)
  d = tostring(d or '')
  max_points = max(0, tonumber(max_points) or 0)
  max_subs = max(0, tonumber(max_subs) or 0)
  local pts = {}
  local subs = {}
  local count = 0
  local state = { i = 1, n = #d, ticks = 0 }
  local stopped = false
  local x, y = 0, 0
  local start_x, start_y = 0, 0
  local cur_p0, cur_n = 1, 0
  local last_cx, last_cy, last_cubic = 0, 0, false
  local last_qx, last_qy, last_quad = 0, 0, false

  local function add_point(px, py)
    if count >= max_points then
      stopped = true
      return false
    end
    pts[count * 2 + 1] = px
    pts[count * 2 + 2] = py
    count = count + 1
    return true
  end

  local function flush(closed)
    if cur_n > 0 then
      if #subs < max_subs then
        subs[#subs + 1] = { p0 = cur_p0, n = cur_n, closed = closed }
      end
      cur_n = 0
    end
  end

  local function start_at(px, py)
    if cur_n == 0 and #subs >= max_subs then
      stopped = true
      return false
    end
    cur_p0 = count + 1
    if not add_point(px, py) then
      return false
    end
    cur_n = 1
    start_x, start_y = px, py
    return true
  end

  local function ensure_open()
    if cur_n == 0 then
      return start_at(x, y)
    end
    return true
  end

  local function point_to(px, py)
    if not ensure_open() then
      return false
    end
    if not add_point(px, py) then
      return false
    end
    cur_n = cur_n + 1
    return true
  end

  local function move_to(px, py)
    flush(false)
    return start_at(px, py)
  end

  local function line_to(px, py)
    if not point_to(px, py) then
      return false
    end
    x, y = px, py
    return true
  end

  local function reset_controls()
    last_cubic, last_quad = false, false
  end

  local function cubic_to(x1, y1, x2, y2, x3, y3)
    for s = 1, 8 do
      local t = s / 8
      local u = 1 - t
      local px = u * u * u * x + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x3
      local py = u * u * u * y + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * y3
      if not point_to(px, py) then
        return false
      end
    end
    x, y = x3, y3
    last_cx, last_cy, last_cubic = x2, y2, true
    last_quad = false
    return true
  end

  local function quad_to(x1, y1, x2, y2)
    for s = 1, 6 do
      local t = s / 6
      local u = 1 - t
      local px = u * u * x + 2 * u * t * x1 + t * t * x2
      local py = u * u * y + 2 * u * t * y1 + t * t * y2
      if not point_to(px, py) then
        return false
      end
    end
    x, y = x2, y2
    last_qx, last_qy, last_quad = x1, y1, true
    last_cubic = false
    return true
  end

  local function vec_angle(ax, ay, bx, by)
    local dot = ax * bx + ay * by
    local len = sqrt((ax * ax + ay * ay) * (bx * bx + by * by))
    local a = acos(max(-1, min(1, len > 0 and dot / len or 1)))
    if ax * by - ay * bx < 0 then
      return -a
    end
    return a
  end

  local function arc_to(rx, ry, rotation, large, sweep, x2, y2)
    rx, ry = abs(rx), abs(ry)
    if x == x2 and y == y2 then
      return true
    end
    if rx == 0 or ry == 0 then
      return line_to(x2, y2)
    end
    local phi = rad(rotation)
    local cosphi, sinphi = cos(phi), sin(phi)
    local dx, dy = (x - x2) / 2, (y - y2) / 2
    local x1p = cosphi * dx + sinphi * dy
    local y1p = -sinphi * dx + cosphi * dy
    local lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lam > 1 then
      local s = sqrt(lam)
      rx, ry = rx * s, ry * s
    end
    local rx2, ry2 = rx * rx, ry * ry
    local den = rx2 * y1p * y1p + ry2 * x1p * x1p
    local num = rx2 * ry2 - den
    local coef = 0
    if den > 0 then
      coef = sqrt(max(0, num / den))
      if large == sweep then
        coef = -coef
      end
    end
    local cxp = coef * (rx * y1p / ry)
    local cyp = coef * (-ry * x1p / rx)
    local cx = cosphi * cxp - sinphi * cyp + (x + x2) / 2
    local cy = sinphi * cxp + cosphi * cyp + (y + y2) / 2
    local ux, uy = (x1p - cxp) / rx, (y1p - cyp) / ry
    local vx, vy = (-x1p - cxp) / rx, (-y1p - cyp) / ry
    local theta1 = vec_angle(1, 0, ux, uy)
    local dtheta = vec_angle(ux, uy, vx, vy)
    if not sweep and dtheta > 0 then
      dtheta = dtheta - 2 * pi
    elseif sweep and dtheta < 0 then
      dtheta = dtheta + 2 * pi
    end
    local steps = max(2, min(32, ceil(abs(dtheta) / (pi / 8))))
    for s = 1, steps - 1 do
      local t = theta1 + dtheta * s / steps
      local ex = cosphi * rx * cos(t) - sinphi * ry * sin(t) + cx
      local ey = sinphi * rx * cos(t) + cosphi * ry * sin(t) + cy
      if not point_to(ex, ey) then
        return false
      end
    end
    return line_to(x2, y2)
  end

  local tok_kind, tok_val = next_token(d, state)
  while tok_kind and not stopped do
    local cmd
    if tok_kind == 'cmd' then
      cmd = tok_val
      tok_kind, tok_val = next_token(d, state)
    elseif tok_kind == 'num' then
      cmd = 'M'
    end
    if cmd == 'Z' or cmd == 'z' then
      flush(true)
      x, y = start_x, start_y
      reset_controls()
      while tok_kind == 'num' do
        tok_kind, tok_val = next_token(d, state)
      end
    elseif cmd == 'M' or cmd == 'm' then
      local first = true
      while tok_kind == 'num' and not stopped do
        local nx = tok_val
        tok_kind, tok_val = next_token(d, state)
        if tok_kind ~= 'num' then
          break
        end
        local ny = tok_val
        tok_kind, tok_val = next_token(d, state)
        if cmd == 'm' then
          nx, ny = x + nx, y + ny
        end
        if first then
          move_to(nx, ny)
          first = false
        else
          point_to(nx, ny)
        end
        x, y = nx, ny
        reset_controls()
      end
    elseif cmd == 'L' or cmd == 'l' then
      while tok_kind == 'num' and not stopped do
        local nx = tok_val
        tok_kind, tok_val = next_token(d, state)
        if tok_kind ~= 'num' then
          break
        end
        local ny = tok_val
        tok_kind, tok_val = next_token(d, state)
        if cmd == 'l' then
          nx, ny = x + nx, y + ny
        end
        line_to(nx, ny)
        reset_controls()
      end
    elseif cmd == 'H' or cmd == 'h' then
      while tok_kind == 'num' and not stopped do
        local nx = tok_val
        tok_kind, tok_val = next_token(d, state)
        if cmd == 'h' then
          nx = x + nx
        end
        line_to(nx, y)
        reset_controls()
      end
    elseif cmd == 'V' or cmd == 'v' then
      while tok_kind == 'num' and not stopped do
        local ny = tok_val
        tok_kind, tok_val = next_token(d, state)
        if cmd == 'v' then
          ny = y + ny
        end
        line_to(x, ny)
        reset_controls()
      end
    elseif cmd == 'C' or cmd == 'c' then
      while tok_kind == 'num' and not stopped do
        local values = {}
        local complete = true
        for i = 1, 6 do
          if tok_kind ~= 'num' then
            complete = false
            break
          end
          values[i] = tok_val
          tok_kind, tok_val = next_token(d, state)
        end
        if not complete then
          break
        end
        local x1, y1, x2, y2, x3, y3 = values[1], values[2], values[3], values[4], values[5], values[6]
        if cmd == 'c' then
          x1, y1, x2, y2, x3, y3 = x + x1, y + y1, x + x2, y + y2, x + x3, y + y3
        end
        if not cubic_to(x1, y1, x2, y2, x3, y3) then
          break
        end
      end
    elseif cmd == 'Q' or cmd == 'q' then
      while tok_kind == 'num' and not stopped do
        local values = {}
        local complete = true
        for i = 1, 4 do
          if tok_kind ~= 'num' then
            complete = false
            break
          end
          values[i] = tok_val
          tok_kind, tok_val = next_token(d, state)
        end
        if not complete then
          break
        end
        local x1, y1, x2, y2 = values[1], values[2], values[3], values[4]
        if cmd == 'q' then
          x1, y1, x2, y2 = x + x1, y + y1, x + x2, y + y2
        end
        if not quad_to(x1, y1, x2, y2) then
          break
        end
      end
    elseif cmd == 'S' or cmd == 's' then
      while tok_kind == 'num' and not stopped do
        local values = {}
        local complete = true
        for i = 1, 4 do
          if tok_kind ~= 'num' then
            complete = false
            break
          end
          values[i] = tok_val
          tok_kind, tok_val = next_token(d, state)
        end
        if not complete then
          break
        end
        local x2, y2, x3, y3 = values[1], values[2], values[3], values[4]
        if cmd == 's' then
          x2, y2, x3, y3 = x + x2, y + y2, x + x3, y + y3
        end
        local x1, y1 = x, y
        if last_cubic then
          x1, y1 = 2 * x - last_cx, 2 * y - last_cy
        end
        if not cubic_to(x1, y1, x2, y2, x3, y3) then
          break
        end
      end
    elseif cmd == 'T' or cmd == 't' then
      while tok_kind == 'num' and not stopped do
        local x2, y2 = tok_val, 0
        tok_kind, tok_val = next_token(d, state)
        if tok_kind ~= 'num' then
          break
        end
        y2 = tok_val
        tok_kind, tok_val = next_token(d, state)
        if cmd == 't' then
          x2, y2 = x + x2, y + y2
        end
        local x1, y1 = x, y
        if last_quad then
          x1, y1 = 2 * x - last_qx, 2 * y - last_qy
        end
        if not quad_to(x1, y1, x2, y2) then
          break
        end
      end
    elseif cmd == 'A' or cmd == 'a' then
      while tok_kind == 'num' and not stopped do
        local values = {}
        local complete = true
        for i = 1, 7 do
          if tok_kind ~= 'num' then
            complete = false
            break
          end
          values[i] = tok_val
          tok_kind, tok_val = next_token(d, state)
        end
        if not complete then
          break
        end
        local nx, ny = values[6], values[7]
        if cmd == 'a' then
          nx, ny = x + nx, y + ny
        end
        if not arc_to(values[1], values[2], values[3], values[4] ~= 0, values[5] ~= 0, nx, ny) then
          break
        end
        reset_controls()
      end
    else
      break
    end
  end
  flush(false)
  return pts, subs, count
end

return Path
