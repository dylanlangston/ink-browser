local Values = dofile('src/css_values.lua')
local Chars = dofile('src/image/chars.lua')

local Svg = {}

local BYTE = Chars.byte
local MAX_PIXELS = 65536
local MAX_SHAPES = 128
local MAX_SIDE = 384

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function attr(attrs, name)
  local v = attrs[name] or attrs[name:lower()]
  if v == nil then
    v = attrs[name:upper()]
  end
  return v
end

local function parse_attrs(text)
  local attrs = {}
  for name, value in text:gmatch('([%w_:%-]+)%s*=%s*"([^"]*)"') do
    attrs[name:lower()] = value
  end
  for name, value in text:gmatch("([%w_:%-]+)%s*=%s*'([^']*)'") do
    attrs[name:lower()] = value
  end
  for name, value in text:gmatch('([%w_:%-]+)%s*=%s*([^%s>"\']+)') do
    if attrs[name:lower()] == nil then
      attrs[name:lower()] = value
    end
  end
  return attrs
end

local function parse_style(text, attrs)
  local out = {}
  for k, v in pairs(attrs) do
    out[k] = v
  end
  if text and text ~= '' then
    for part in text:gmatch('[^;]+') do
      local k, v = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
      if k then
        out[k:lower()] = v
      end
    end
  end
  return out
end

local function number(raw, default)
  if raw == nil then
    return default
  end
  local n = tostring(raw):match('([+-]?%d*%.?%d+)')
  return n and tonumber(n) or default
end

local function parse_numbers(s)
  local out = {}
  for tok in tostring(s or ''):gmatch('[+-]?%d*%.?%d+') do
    out[#out + 1] = tonumber(tok)
  end
  return out
end

local function parse_points(raw)
  local nums = parse_numbers(raw)
  local pts = {}
  for i = 1, #nums - 1, 2 do
    pts[#pts + 1] = { nums[i], nums[i + 1] }
  end
  return pts
end

local function identity()
  return { 1, 0, 0, 1, 0, 0 }
end

local function multiply(m1, m2)
  return {
    m1[1] * m2[1] + m1[3] * m2[2],
    m1[2] * m2[1] + m1[4] * m2[2],
    m1[1] * m2[3] + m1[3] * m2[4],
    m1[2] * m2[3] + m1[4] * m2[4],
    m1[1] * m2[5] + m1[3] * m2[6] + m1[5],
    m1[2] * m2[5] + m1[4] * m2[6] + m1[6],
  }
end

local function apply(m, x, y)
  return m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6]
end

local function parse_transform(raw, parent)
  local m = parent or identity()
  if not raw or raw == '' then
    return m
  end
  for raw_name, args in tostring(raw):gmatch('([%a]+)%s*%(([^%)]*)%)') do
    local name = raw_name:lower()
    local a = parse_numbers(args)
    local t
    if name == 'translate' then
      t = { 1, 0, 0, 1, a[1] or 0, a[2] or 0 }
    elseif name == 'scale' then
      local sx = a[1] or 1
      local sy = a[2] or sx
      t = { sx, 0, 0, sy, 0, 0 }
    elseif name == 'rotate' then
      local deg = a[1] or 0
      local rad = deg * math.pi / 180
      local c, s = math.cos(rad), math.sin(rad)
      local cx, cy = a[2] or 0, a[3] or 0
      t = { c, s, -s, c, cx - c * cx + s * cy, cy - s * cx - c * cy }
    elseif name == 'skewx' then
      t = { 1, 0, math.tan((a[1] or 0) * math.pi / 180), 1, 0, 0 }
    elseif name == 'skewy' then
      t = { 1, math.tan((a[1] or 0) * math.pi / 180), 0, 1, 0, 0 }
    end
    if t then
      m = multiply(m, t)
    end
  end
  return m
end

local function polygon_rect(a)
  local x, y = a.x or 0, a.y or 0
  local w, h = a.width or 0, a.height or 0
  if w <= 0 or h <= 0 then
    return nil
  end
  return { { x, y }, { x + w, y }, { x + w, y + h }, { x, y + h } }
end

local function polygon_ellipse(cx, cy, rx, ry)
  local pts = {}
  local n = 24
  for i = 0, n - 1 do
    local a = i * 2 * math.pi / n
    pts[#pts + 1] = { cx + math.cos(a) * rx, cy + math.sin(a) * ry }
  end
  return pts
end

local function parse_path(d)
  local subpaths = {}
  local cur, start = nil, nil
  local nums = {}
  local ops = {}
  local i, n = 1, #d
  while i <= n do
    local c = d:sub(i, i)
    if c:match('[%a]') then
      ops[#ops + 1] = { cmd = c, values = {} }
      i = i + 1
    elseif c:match('[%d%.%+%-]') then
      local s, e = d:find('^[+-]?%d*%.?%d+[eE]?[+-]?%d*', i)
      if s and e >= s then
        if #ops == 0 then
          ops[1] = { cmd = 'M', values = {} }
        end
        local list = ops[#ops].values
        list[#list + 1] = tonumber(d:sub(s, e))
        i = e + 1
      else
        i = i + 1
      end
    else
      i = i + 1
    end
  end
  local function add_subpath(pts)
    if pts and #pts > 0 then
      subpaths[#subpaths + 1] = pts
    end
  end
  local x, y = 0, 0
  for _, op in ipairs(ops) do
    local cmd = op.cmd
    local v = op.values
    local idx = 1
    if cmd == 'M' or cmd == 'm' then
      while idx <= #v do
        local nx, ny = v[idx], v[idx + 1]
        if idx == 1 and cmd == 'm' then
          nx, ny = (cur and cur[1] or 0) + nx, (cur and cur[2] or 0) + ny
        end
        if idx > 1 or not cur then
          add_subpath(cur)
          cur = { { nx, ny } }
          start = cur
        else
          cur = { { nx, ny } }
          start = cur
        end
        x, y = nx, ny
        idx = idx + 2
      end
    elseif cmd == 'L' or cmd == 'l' then
      while idx <= #v do
        local nx, ny = v[idx], v[idx + 1]
        if cmd == 'l' then
          nx, ny = x + nx, y + ny
        end
        if not cur then
          cur = { { x, y } }
        end
        cur[#cur + 1] = { nx, ny }
        x, y = nx, ny
        idx = idx + 2
      end
    elseif cmd == 'H' or cmd == 'h' then
      while idx <= #v do
        local nx = cmd == 'h' and x + v[idx] or v[idx]
        if not cur then
          cur = { { x, y } }
        end
        cur[#cur + 1] = { nx, y }
        x = nx
        idx = idx + 1
      end
    elseif cmd == 'V' or cmd == 'v' then
      while idx <= #v do
        local ny = cmd == 'v' and y + v[idx] or v[idx]
        if not cur then
          cur = { { x, y } }
        end
        cur[#cur + 1] = { x, ny }
        y = ny
        idx = idx + 1
      end
    elseif cmd == 'C' or cmd == 'c' then
      while idx + 5 <= #v do
        local x1, y1, x2, y2, x3, y3 = v[idx], v[idx + 1], v[idx + 2], v[idx + 3], v[idx + 4], v[idx + 5]
        if cmd == 'c' then
          x1, y1, x2, y2, x3, y3 = x + x1, y + y1, x + x2, y + y2, x + x3, y + y3
        end
        for s = 1, 8 do
          local t = s / 8
          local u = 1 - t
          local px = u * u * u * x + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x3
          local py = u * u * u * y + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * y3
          cur[#cur + 1] = { px, py }
        end
        x, y = x3, y3
        idx = idx + 6
      end
    elseif cmd == 'Q' or cmd == 'q' then
      while idx + 3 <= #v do
        local x1, y1, x2, y2 = v[idx], v[idx + 1], v[idx + 2], v[idx + 3]
        if cmd == 'q' then
          x1, y1, x2, y2 = x + x1, y + y1, x + x2, y + y2
        end
        for s = 1, 6 do
          local t = s / 6
          local u = 1 - t
          local px = u * u * x + 2 * u * t * x1 + t * t * x2
          local py = u * u * y + 2 * u * t * y1 + t * t * y2
          cur[#cur + 1] = { px, py }
        end
        x, y = x2, y2
        idx = idx + 4
      end
    elseif cmd == 'S' or cmd == 's' then
      while idx + 3 <= #v do
        local x1, y1, x2, y2 =
          x - (cur and cur[#cur - 1] and cur[#cur][1] - cur[#cur - 1][1] or 0),
          y - (cur and cur[#cur - 1] and cur[#cur][2] - cur[#cur - 1][2] or 0),
          v[idx],
          v[idx + 1]
        local x3, y3 = v[idx + 2], v[idx + 3]
        if cmd == 's' then
          x1, y1, x2, y2, x3, y3 = x + x1, y + y1, x + x2, y + y2, x + x3, y + y3
        end
        for s = 1, 8 do
          local t = s / 8
          local u = 1 - t
          local px = u * u * u * x + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x3
          local py = u * u * u * y + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * y3
          cur[#cur + 1] = { px, py }
        end
        x, y = x3, y3
        idx = idx + 4
      end
    elseif cmd == 'T' or cmd == 't' then
      while idx + 1 <= #v do
        local x2, y2 = v[idx], v[idx + 1]
        if cmd == 't' then
          x2, y2 = x + x2, y + y2
        end
        local prev = cur and #cur >= 2 and cur[#cur - 1] or nil
        local x1, y1 = x, y
        if prev then
          x1, y1 = 2 * x - prev[1], 2 * y - prev[2]
        end
        for s = 1, 6 do
          local t = s / 6
          local u = 1 - t
          local px = u * u * x + 2 * u * t * x1 + t * t * x2
          local py = u * u * y + 2 * u * t * y1 + t * t * y2
          cur[#cur + 1] = { px, py }
        end
        x, y = x2, y2
        idx = idx + 2
      end
    elseif cmd == 'Z' or cmd == 'z' then
      add_subpath(cur)
      cur = nil
      x, y = start and start[1][1] or x, start and start[1][2] or y
    elseif cmd == 'A' or cmd == 'a' then
      while idx + 6 <= #v do
        local nx, ny = v[idx + 5], v[idx + 6]
        if cmd == 'a' then
          nx, ny = x + nx, y + ny
        end
        if not cur then
          cur = { { x, y } }
        end
        cur[#cur + 1] = { nx, ny }
        x, y = nx, ny
        idx = idx + 7
      end
    else
      break
    end
  end
  add_subpath(cur)
  return subpaths
end

local function parse_color(raw, fallback)
  if raw == nil or raw == '' then
    return fallback
  end
  local s = trim(raw):lower()
  if s == 'none' or s == 'transparent' then
    return nil
  end
  if s == 'currentcolor' then
    return fallback
  end
  local c = Values.parse_color(s)
  if not c then
    return fallback
  end
  return {
    math.floor(c.r * 255 + 0.5),
    math.floor(c.g * 255 + 0.5),
    math.floor(c.b * 255 + 0.5),
    (c.a or 1),
  }
end

local function parse_length(raw, ref, default)
  if raw == nil or raw == '' then
    return default
  end
  raw = trim(raw)
  if raw:match('%%$') then
    return (tonumber(raw:match('([+-]?%d*%.?%d+)')) or 0) * (ref or 0) / 100
  end
  return number(raw, default)
end

local function parse_svg(source, opts)
  opts = opts or {}
  local root_w, root_h, vb_x, vb_y, vb_w, vb_h
  local shapes = {}
  local stack = {}
  local inherited = {
    fill = { 0, 0, 0, 1 },
    stroke = nil,
    sw = 1,
    matrix = identity(),
  }
  local pos = 1
  local n = #source
  while pos <= n and #shapes < MAX_SHAPES do
    local lt = source:find('<', pos, true)
    if not lt then
      break
    end
    if source:sub(lt, lt + 3) == '<!--' then
      local e = source:find('-->', lt + 4, true)
      pos = e and (e + 3) or (n + 1)
    elseif source:sub(lt, lt + 1) == '<!' or source:sub(lt, lt + 1) == '<?' then
      local e = source:find('>', lt + 2, true)
      pos = e and (e + 1) or (n + 1)
    else
      local gt = source:find('>', lt + 1, true)
      if not gt then
        break
      end
      local inner = source:sub(lt + 1, gt - 1)
      pos = gt + 1
      local closing = inner:sub(1, 1) == '/'
      inner = inner:gsub('^/', ''):gsub('/%s*$', '')
      local tag = inner:match('^([%w:_%-]+)')
      if tag then
        tag = tag:lower()
        local selfclose = source:sub(gt - 1, gt - 1) == '/'
        local attrs = parse_attrs(inner:sub(#tag + 1))
        local style = parse_style(attrs.style, attrs)
        if tag == 'svg' and not closing then
          root_w = parse_length(attr(style, 'width'), 300, nil)
          root_h = parse_length(attr(style, 'height'), 150, nil)
          local vb = attr(style, 'viewbox')
          if vb then
            local nums = parse_numbers(vb)
            vb_x, vb_y, vb_w, vb_h = nums[1] or 0, nums[2] or 0, nums[3] or 0, nums[4] or 0
            if vb_w <= 0 or vb_h <= 0 then
              vb_x, vb_y, vb_w, vb_h = nil, nil, nil, nil
            end
          end
        end
        if closing then
          local top = table.remove(stack)
          if top then
            inherited = top
          end
        else
          local base = inherited
          local ctx = {
            fill = parse_color(attr(style, 'fill'), base.fill),
            stroke = parse_color(attr(style, 'stroke'), base.stroke),
            sw = parse_length(attr(style, 'stroke-width'), 100, base.sw or 1),
            matrix = parse_transform(attr(style, 'transform'), base.matrix),
          }
          local function add_shape(kind, data)
            if #shapes < MAX_SHAPES then
              shapes[#shapes + 1] = {
                kind = kind,
                data = data,
                fill = ctx.fill,
                stroke = ctx.stroke,
                sw = ctx.sw,
                matrix = ctx.matrix,
              }
            end
          end
          if tag == 'rect' then
            local a = {
              x = number(attr(style, 'x'), 0),
              y = number(attr(style, 'y'), 0),
              width = number(attr(style, 'width'), 0),
              height = number(attr(style, 'height'), 0),
            }
            local pts = polygon_rect(a)
            if pts then
              add_shape('polygon', { pts })
            end
          elseif tag == 'circle' then
            local r = number(attr(style, 'r'), 0)
            if r > 0 then
              add_shape(
                'polygon',
                { polygon_ellipse(number(attr(style, 'cx'), 0), number(attr(style, 'cy'), 0), r, r) }
              )
            end
          elseif tag == 'ellipse' then
            local rx, ry = number(attr(style, 'rx'), 0), number(attr(style, 'ry'), 0)
            if rx > 0 and ry > 0 then
              add_shape(
                'polygon',
                { polygon_ellipse(number(attr(style, 'cx'), 0), number(attr(style, 'cy'), 0), rx, ry) }
              )
            end
          elseif tag == 'line' then
            add_shape('polyline', {
              {
                { number(attr(style, 'x1'), 0), number(attr(style, 'y1'), 0) },
                { number(attr(style, 'x2'), 0), number(attr(style, 'y2'), 0) },
              },
            })
          elseif tag == 'polyline' or tag == 'polygon' then
            local pts = parse_points(attr(style, 'points'))
            if #pts > 1 then
              add_shape(tag, { pts })
            end
          elseif tag == 'path' then
            local subs = parse_path(attr(style, 'd') or '')
            if #subs > 0 then
              add_shape('path', subs)
            end
          end
          if not selfclose then
            stack[#stack + 1] = inherited
            inherited = ctx
          end
        end
      end
    end
  end
  local iw = root_w or vb_w or 100
  local ih = root_h or vb_h or 100
  if vb_w and vb_h then
    if not root_w or not root_h then
      iw, ih = vb_w, vb_h
    end
  end
  if iw <= 0 or ih <= 0 then
    return nil
  end
  local max_w = opts.max_w or 256
  local max_h = opts.max_h or 256
  local scale = math.min(1, max_w / iw, max_h / ih)
  local out_w = math.max(1, math.floor(iw * scale + 0.5))
  local out_h = math.max(1, math.floor(ih * scale + 0.5))
  if out_w > MAX_SIDE or out_h > MAX_SIDE or out_w * out_h > MAX_PIXELS then
    local cap = math.min(MAX_PIXELS / (out_w * out_h), MAX_SIDE / math.max(out_w, out_h))
    out_w = math.max(1, math.floor(out_w * cap))
    out_h = math.max(1, math.floor(out_h * cap))
  end
  local vx, vy, vw, vh = vb_x or 0, vb_y or 0, vb_w or iw, vb_h or ih
  local view = { out_w / vw, 0, 0, out_h / vh, -vx * out_w / vw, -vy * out_h / vh }
  local pixels = {}
  local total = out_w * out_h
  for i = 1, total * 4 do
    pixels[i] = 0
  end
  local function put(x, y, color)
    if x < 0 or y < 0 or x >= out_w or y >= out_h then
      return
    end
    local base = (y * out_w + x) * 4
    local a = color[4] or 1
    if a >= 1 then
      pixels[base + 1] = math.floor(color[1] + 0.5)
      pixels[base + 2] = math.floor(color[2] + 0.5)
      pixels[base + 3] = math.floor(color[3] + 0.5)
      pixels[base + 4] = 255
    else
      local old_a = (pixels[base + 4] or 0) / 255
      local out_a = a + old_a * (1 - a)
      if out_a > 0 then
        pixels[base + 1] = math.floor((color[1] * a + pixels[base + 1] * old_a * (1 - a)) / out_a + 0.5)
        pixels[base + 2] = math.floor((color[2] * a + pixels[base + 2] * old_a * (1 - a)) / out_a + 0.5)
        pixels[base + 3] = math.floor((color[3] * a + pixels[base + 3] * old_a * (1 - a)) / out_a + 0.5)
        pixels[base + 4] = math.floor(out_a * 255 + 0.5)
      end
    end
  end
  local function transform_points(m, pts)
    local out = {}
    for i, p in ipairs(pts) do
      local x, y = apply(m, p[1], p[2])
      out[i] = { x, y }
    end
    return out
  end
  local function fill_polygon(pts, color)
    local min_y, max_y = pts[1][2], pts[1][2]
    for _, p in ipairs(pts) do
      if p[2] < min_y then
        min_y = p[2]
      elseif p[2] > max_y then
        max_y = p[2]
      end
    end
    local y0 = math.max(0, math.floor(min_y))
    local y1 = math.min(out_h - 1, math.ceil(max_y))
    for y = y0, y1 do
      local yc = y + 0.5
      local xs = {}
      for i = 1, #pts do
        local a = pts[i]
        local b = pts[(i % #pts) + 1]
        if (a[2] <= yc and b[2] > yc) or (b[2] <= yc and a[2] > yc) then
          xs[#xs + 1] = a[1] + (yc - a[2]) * (b[1] - a[1]) / (b[2] - a[2])
        end
      end
      table.sort(xs)
      for i = 1, #xs - 1, 2 do
        local xa = math.max(0, math.floor(xs[i] + 0.5))
        local xb = math.min(out_w - 1, math.floor(xs[i + 1] - 0.5))
        for x = xa, xb do
          put(x, y, color)
        end
      end
    end
  end
  local function stroke_segment(a, b, color, width)
    local half = math.max(0.5, width / 2)
    local min_x = math.max(0, math.floor(math.min(a[1], b[1]) - half - 1))
    local max_x = math.min(out_w - 1, math.ceil(math.max(a[1], b[1]) + half + 1))
    local min_y = math.max(0, math.floor(math.min(a[2], b[2]) - half - 1))
    local max_y = math.min(out_h - 1, math.ceil(math.max(a[2], b[2]) + half + 1))
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local len2 = dx * dx + dy * dy
    for y = min_y, max_y do
      for x = min_x, max_x do
        local px, py = x + 0.5, y + 0.5
        local t = len2 > 0 and ((px - a[1]) * dx + (py - a[2]) * dy) / len2 or 0
        if t < 0 then
          t = 0
        elseif t > 1 then
          t = 1
        end
        local cx, cy = a[1] + t * dx, a[2] + t * dy
        local ddx, ddy = px - cx, py - cy
        if ddx * ddx + ddy * ddy <= half * half then
          put(x, y, color)
        end
      end
    end
  end
  local scale_factor = out_w / vw
  for _, shape in ipairs(shapes) do
    local m = multiply(view, shape.matrix)
    if shape.fill then
      if shape.kind == 'polygon' or shape.kind == 'path' then
        for _, pts in ipairs(shape.data) do
          if #pts >= 3 and (shape.kind == 'polygon' or #pts >= 3) then
            local tp = transform_points(m, pts)
            fill_polygon(tp, shape.fill)
          end
        end
      end
    end
    if shape.stroke and (shape.kind == 'polyline' or shape.kind == 'polygon' or shape.kind == 'path') then
      local width = math.max(0.65, (shape.sw or 1) * scale_factor)
      for _, pts in ipairs(shape.data) do
        local tp = transform_points(m, pts)
        for i = 1, #tp - 1 do
          stroke_segment(tp[i], tp[i + 1], shape.stroke, width)
        end
        if shape.kind ~= 'polyline' and #tp > 2 then
          stroke_segment(tp[#tp], tp[1], shape.stroke, width)
        end
      end
    end
  end
  local out = {}
  for i = 1, #pixels do
    out[i] = BYTE[pixels[i]]
  end
  return { w = out_w, h = out_h, pixels = table.concat(out) }
end

function Svg.decode(source, opts)
  if type(source) ~= 'string' or #source == 0 or #source > 262144 then
    return nil
  end
  local lower = source:sub(1, 1024):lower()
  if not lower:find('<svg', 1, true) then
    return nil
  end
  local ok, result = pcall(parse_svg, source, opts or {})
  if ok and result and result.w > 0 and result.h > 0 and #result.pixels == result.w * result.h * 4 then
    return result
  end
  return nil
end

return Svg
