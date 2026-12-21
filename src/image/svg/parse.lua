local Values = dofile('src/css_values.lua')
local Async = dofile('src/async.lua')
local Path = dofile('src/image/svg/path.lua')

local Parse = {}

Parse.MAX_PIXELS = 65536
Parse.MAX_SHAPES = 128
Parse.MAX_SIDE = 384
Parse.MAX_POINTS = 2048
Parse.MAX_SUBPATHS = 256
Parse.MAX_DEPTH = 128
Parse.MAX_TAG = 32768

local ATTR_KEYS = {
  x = true,
  y = true,
  width = true,
  height = true,
  cx = true,
  cy = true,
  r = true,
  rx = true,
  ry = true,
  x1 = true,
  y1 = true,
  x2 = true,
  y2 = true,
  points = true,
  d = true,
  fill = true,
  stroke = true,
  ['stroke-width'] = true,
  transform = true,
  viewbox = true,
  opacity = true,
  ['fill-opacity'] = true,
  ['stroke-opacity'] = true,
}

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function parse_numbers(s, limit)
  local out = {}
  for tok in tostring(s or ''):gmatch('[+-]?%d*%.?%d+') do
    out[#out + 1] = tonumber(tok)
    if limit and #out >= limit then
      break
    end
  end
  return out
end

local function number(raw, default)
  if raw == nil then
    return default
  end
  local n = tostring(raw):match('[+-]?%d*%.?%d+')
  return n and tonumber(n) or default
end

local function parse_attrs(text)
  local attrs = {}
  local function put(name, value)
    name = name:lower()
    if ATTR_KEYS[name] and #value <= Parse.MAX_TAG then
      attrs[name] = value
    end
  end
  for name, value in text:gmatch('([%w_:%-]+)%s*=%s*"([^"]*)"') do
    put(name, value)
  end
  for name, value in text:gmatch("([%w_:%-]+)%s*=%s*'([^']*)'") do
    put(name, value)
  end
  for name, value in text:gmatch('([%w_:%-]+)%s*=%s*([^%s>"\']+)') do
    if attrs[name:lower()] == nil then
      put(name, value)
    end
  end
  return attrs
end

local function apply_style(attrs)
  local text = attrs.style
  if text and text ~= '' then
    for part in text:gmatch('[^;]+') do
      local k, v = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
      if k then
        k = k:lower()
        if ATTR_KEYS[k] then
          attrs[k] = v
        end
      end
    end
  end
  attrs.style = nil
  return attrs
end

local function attr(attrs, name)
  local v = attrs[name]
  if v == nil then
    v = attrs[name:lower()]
  end
  return v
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

local function parse_opacity(raw, default)
  if raw == nil or raw == '' then
    return default
  end
  local s = trim(raw)
  local pct = s:match('^([+-]?%d*%.?%d+)%%$')
  local n = pct and (tonumber(pct) / 100) or tonumber(s:match('^([+-]?%d*%.?%d+)'))
  if not n then
    return default
  end
  if n < 0 then
    return 0
  elseif n > 1 then
    return 1
  end
  return n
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
    c.a or 1,
  }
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

local function parse_transform(raw, parent)
  local m = parent or identity()
  if not raw or raw == '' then
    return m
  end
  for raw_name, args in tostring(raw):gmatch('([%a]+)%s*%(([^%)]*)%)') do
    local name = raw_name:lower()
    local a = parse_numbers(args, 3)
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

local function scaled_color(color, factor)
  if not color or factor == 1 then
    return color
  end
  return { color[1], color[2], color[3], (color[4] or 1) * factor }
end

local function ellipse_points(cx, cy, rx, ry)
  local pts = {}
  for i = 0, 23 do
    local a = i * 2 * math.pi / 24
    pts[#pts + 1] = cx + math.cos(a) * rx
    pts[#pts + 1] = cy + math.sin(a) * ry
  end
  return pts
end

local function parse_points_flat(raw, max_points)
  local pts = {}
  local count = 0
  local x = nil
  for tok in tostring(raw or ''):gmatch('[+-]?%d*%.?%d+') do
    local v = tonumber(tok)
    if x == nil then
      x = v
    else
      if count < max_points then
        pts[#pts + 1] = x
        pts[#pts + 1] = v
        count = count + 1
      end
      x = nil
      if count >= max_points then
        break
      end
    end
  end
  return pts, count
end

local function add_shape(shapes, budget, ctx, kind, pts, subs)
  local count = #pts / 2
  if count <= 0 or #shapes >= Parse.MAX_SHAPES then
    return false
  end
  if budget.points + count > Parse.MAX_POINTS or budget.subpaths + #subs > Parse.MAX_SUBPATHS then
    return false
  end
  local alpha = ctx.opacity or 1
  budget.points = budget.points + count
  budget.subpaths = budget.subpaths + #subs
  shapes[#shapes + 1] = {
    kind = kind,
    pts = pts,
    subs = subs,
    fill = scaled_color(ctx.fill, alpha * (ctx.fill_opacity or 1)),
    stroke = scaled_color(ctx.stroke, alpha * (ctx.stroke_opacity or 1)),
    sw = ctx.sw,
    matrix = ctx.matrix,
  }
  return true
end

local function has_close(source, root, gt)
  local tag_text = source:sub(root, gt)
  if tag_text:match('/%s*>$') then
    return true
  end
  local pos = gt + 1
  local n = #source
  while pos <= n do
    local lt = source:find('</', pos, true)
    if not lt then
      return false
    end
    local name = source:match('^</%s*([%w:_%-]+)', lt)
    if name and name:lower():match('([^:]+)$') == 'svg' then
      return true
    end
    pos = lt + 2
  end
  return false
end

local function skip_decl(source, at, n)
  local quote, depth = nil, 0
  local i = at + 2
  while i <= n do
    local c = source:byte(i)
    if quote then
      if c == quote then
        quote = nil
      end
    elseif c == 34 or c == 39 then
      quote = c
    elseif c == 91 then
      depth = depth + 1
    elseif c == 93 and depth > 0 then
      depth = depth - 1
    elseif c == 62 and depth == 0 then
      return i + 1
    end
    i = i + 1
  end
  return n + 1
end

function Parse.has_close(source, root, gt)
  return has_close(source, root, gt)
end

function Parse.compile(source, root_pos, opts)
  opts = opts or {}
  local root_w, root_h, vb_x, vb_y, vb_w, vb_h
  local shapes = {}
  local budget = { points = 0, subpaths = 0 }
  local stack = {}
  local depth = 0
  local inherited = {
    fill = { 0, 0, 0, 1 },
    stroke = nil,
    sw = 1,
    matrix = identity(),
    opacity = 1,
    fill_opacity = 1,
    stroke_opacity = 1,
  }
  local pos = root_pos
  local n = #source
  local seen_root = false
  while pos <= n and #shapes < Parse.MAX_SHAPES do
    Async.checkpoint()
    local lt = source:find('<', pos, true)
    if not lt then
      break
    end
    if source:sub(lt, lt + 3) == '<!--' then
      local e = source:find('-->', lt + 4, true)
      pos = e and (e + 3) or (n + 1)
    elseif source:sub(lt, lt + 1) == '<!' then
      pos = skip_decl(source, lt, n)
    elseif source:sub(lt, lt + 1) == '<?' then
      local e = source:find('?>', lt + 2, true)
      if not e then
        e = source:find('>', lt + 2, true)
      end
      pos = e and (e + 1) or (n + 1)
    else
      local gt = source:find('>', lt + 1, true)
      if not gt then
        break
      end
      local tag_start = lt + 1
      local closing = false
      if source:sub(tag_start, tag_start) == '/' then
        closing = true
        tag_start = tag_start + 1
      end
      local tag = source:match('^([%w:_%-]+)', tag_start)
      if tag then
        tag = tag:lower()
        local selfclose = (not closing) and source:sub(gt - 1, gt - 1) == '/'
        local style
        if not closing then
          local attr_start = tag_start + #tag
          local attr_len = gt - 1 - attr_start
          if attr_len >= 0 and attr_len <= Parse.MAX_TAG then
            style = apply_style(parse_attrs(source:sub(attr_start, gt - 1)))
          else
            style = {}
          end
          if tag == 'svg' and not seen_root then
            seen_root = true
            root_w = parse_length(attr(style, 'width'), 300, nil)
            root_h = parse_length(attr(style, 'height'), 150, nil)
            local vb = attr(style, 'viewbox')
            if vb then
              local nums = parse_numbers(vb, 4)
              vb_x, vb_y, vb_w, vb_h = nums[1] or 0, nums[2] or 0, nums[3] or 0, nums[4] or 0
              if vb_w <= 0 or vb_h <= 0 then
                vb_x, vb_y, vb_w, vb_h = nil, nil, nil, nil
              end
            end
          end
        end
        if closing then
          if depth > 0 then
            if depth <= Parse.MAX_DEPTH then
              local top = table.remove(stack)
              if top then
                inherited = top
              end
            end
            depth = depth - 1
          end
        else
          local base = inherited
          local ctx = base
          if style then
            ctx = {
              fill = parse_color(attr(style, 'fill'), base.fill),
              stroke = parse_color(attr(style, 'stroke'), base.stroke),
              sw = parse_length(attr(style, 'stroke-width'), 100, base.sw or 1),
              matrix = parse_transform(attr(style, 'transform'), base.matrix),
              opacity = (base.opacity or 1) * parse_opacity(attr(style, 'opacity'), 1),
              fill_opacity = (base.fill_opacity or 1) * parse_opacity(attr(style, 'fill-opacity'), 1),
              stroke_opacity = (base.stroke_opacity or 1) * parse_opacity(attr(style, 'stroke-opacity'), 1),
            }
            if tag == 'rect' then
              local x, y = number(attr(style, 'x'), 0), number(attr(style, 'y'), 0)
              local w, h = number(attr(style, 'width'), 0), number(attr(style, 'height'), 0)
              if w > 0 and h > 0 then
                local pts = { x, y, x + w, y, x + w, y + h, x, y + h }
                add_shape(shapes, budget, ctx, 'polygon', pts, { { p0 = 1, n = 4, closed = true } })
              end
            elseif tag == 'circle' then
              local r = number(attr(style, 'r'), 0)
              if r > 0 then
                local pts = ellipse_points(number(attr(style, 'cx'), 0), number(attr(style, 'cy'), 0), r, r)
                add_shape(shapes, budget, ctx, 'polygon', pts, { { p0 = 1, n = 24, closed = true } })
              end
            elseif tag == 'ellipse' then
              local rx, ry = number(attr(style, 'rx'), 0), number(attr(style, 'ry'), 0)
              if rx > 0 and ry > 0 then
                local pts = ellipse_points(number(attr(style, 'cx'), 0), number(attr(style, 'cy'), 0), rx, ry)
                add_shape(shapes, budget, ctx, 'polygon', pts, { { p0 = 1, n = 24, closed = true } })
              end
            elseif tag == 'line' then
              local pts = {
                number(attr(style, 'x1'), 0),
                number(attr(style, 'y1'), 0),
                number(attr(style, 'x2'), 0),
                number(attr(style, 'y2'), 0),
              }
              add_shape(shapes, budget, ctx, 'polyline', pts, { { p0 = 1, n = 2, closed = false } })
            elseif tag == 'polyline' or tag == 'polygon' then
              local pts, count = parse_points_flat(attr(style, 'points'), Parse.MAX_POINTS - budget.points)
              if count > 1 then
                local subs = { { p0 = 1, n = count, closed = tag == 'polygon' } }
                add_shape(shapes, budget, ctx, tag, pts, subs)
              end
            elseif tag == 'path' then
              local max_points = Parse.MAX_POINTS - budget.points
              local max_subs = Parse.MAX_SUBPATHS - budget.subpaths
              if max_points > 0 and max_subs > 0 then
                local pts, subs = Path.parse(attr(style, 'd') or '', max_points, max_subs)
                if #subs > 0 then
                  add_shape(shapes, budget, ctx, 'path', pts, subs)
                end
              end
            end
          end
          if not selfclose then
            if depth < Parse.MAX_DEPTH then
              stack[#stack + 1] = base
              inherited = ctx
            end
            depth = depth + 1
          end
        end
      end
      pos = gt + 1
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
  local max_w = opts.max_w == nil and 256 or opts.max_w
  local max_h = opts.max_h == nil and 256 or opts.max_h
  local scale = math.min(1, max_w / iw, max_h / ih)
  local out_w = math.max(1, math.floor(iw * scale + 0.5))
  local out_h = math.max(1, math.floor(ih * scale + 0.5))
  if out_w > Parse.MAX_SIDE or out_h > Parse.MAX_SIDE or out_w * out_h > Parse.MAX_PIXELS then
    local cap = math.min(Parse.MAX_PIXELS / (out_w * out_h), Parse.MAX_SIDE / math.max(out_w, out_h))
    out_w = math.max(1, math.floor(out_w * cap))
    out_h = math.max(1, math.floor(out_h * cap))
  end
  local vx, vy, vw, vh = vb_x or 0, vb_y or 0, vb_w or iw, vb_h or ih
  local view = { out_w / vw, 0, 0, out_h / vh, -vx * out_w / vw, -vy * out_h / vh }
  local scale_factor = out_w / vw
  for _, shape in ipairs(shapes) do
    local m = multiply(view, shape.matrix)
    local pts = shape.pts
    local m1, m2, m3, m4, m5, m6 = m[1], m[2], m[3], m[4], m[5], m[6]
    for i = 1, #pts - 1, 2 do
      local px, py = pts[i], pts[i + 1]
      pts[i] = m1 * px + m3 * py + m5
      pts[i + 1] = m2 * px + m4 * py + m6
    end
    shape.matrix = nil
    local shape_min, shape_max
    for _, sub in ipairs(shape.subs) do
      local min_y, max_y = nil, nil
      local p0, pn = sub.p0, sub.n
      for j = 0, pn - 1 do
        local py = pts[(p0 + j) * 2]
        if not min_y or py < min_y then
          min_y = py
        end
        if not max_y or py > max_y then
          max_y = py
        end
      end
      if min_y then
        sub.y0 = math.max(0, math.floor(min_y))
        sub.y1 = math.min(out_h - 1, math.ceil(max_y))
        if not shape_min or min_y < shape_min then
          shape_min = min_y
        end
        if not shape_max or max_y > shape_max then
          shape_max = max_y
        end
      else
        sub.y0, sub.y1 = 0, -1
      end
    end
    local margin = 0
    if shape.stroke then
      shape.width = math.max(0.65, (shape.sw or 1) * scale_factor)
      margin = math.ceil(shape.width / 2 + 1)
    end
    if shape_min then
      shape.y0 = math.max(0, math.floor(shape_min) - margin)
      shape.y1 = math.min(out_h - 1, math.ceil(shape_max) + margin)
    else
      shape.y0, shape.y1 = 0, -1
    end
  end
  return { w = out_w, h = out_h, shapes = shapes }
end

return Parse
