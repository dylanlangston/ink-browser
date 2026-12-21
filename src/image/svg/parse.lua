local Values = dofile('src/css_values.lua')
local Async = dofile('src/async.lua')
local Path = dofile('src/image/svg/path.lua')
local Style = dofile('src/image/svg/style.lua')
local Gradient = dofile('src/image/svg/gradient.lua')
local floor, ceil, max, min, sqrt, cos, sin, tan, pi =
  math.floor, math.ceil, math.max, math.min, math.sqrt, math.cos, math.sin, math.tan, math.pi

local Parse = {}

Parse.MAX_PIXELS = 65536
Parse.MAX_SHAPES = 128
Parse.MAX_SIDE = 384
Parse.MAX_POINTS = 2048
Parse.MAX_SUBPATHS = 256
Parse.MAX_DEPTH = 128
Parse.MAX_TAG = 32768

local ATTR_KEYS = {}
for k in
  ([[x y width height cx cy r rx ry x1 y1 x2 y2 points d fill stroke stroke-width transform viewbox opacity fill-opacity stroke-opacity id class style display offset stop-color stop-opacity font-size text-anchor gradientunits spreadmethod filter dx dy]]):gmatch(
    '%S+'
  )
do
  ATTR_KEYS[k] = true
end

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
  local rawtrim = trim(raw)
  local s = rawtrim:lower()
  if s == 'none' or s == 'transparent' then
    return nil
  end
  if s == 'currentcolor' then
    return fallback
  end
  if s:match('^url%s*%(') then
    local id = rawtrim:match('^[Uu][Rr][Ll]%s*%(%s*["\']?#([^)"\']+)') or rawtrim:match('#([^)"\']+)')
    if id then
      return { g = id }
    end
    return nil
  end
  local c = Values.parse_color(s)
  if not c then
    return fallback
  end
  return {
    floor(c.r * 255 + 0.5),
    floor(c.g * 255 + 0.5),
    floor(c.b * 255 + 0.5),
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
      local rad = deg * pi / 180
      local c, s = cos(rad), sin(rad)
      local cx, cy = a[2] or 0, a[3] or 0
      t = { c, s, -s, c, cx - c * cx + s * cy, cy - s * cx - c * cy }
    elseif name == 'skewx' then
      t = { 1, 0, tan((a[1] or 0) * pi / 180), 1, 0, 0 }
    elseif name == 'skewy' then
      t = { 1, tan((a[1] or 0) * pi / 180), 0, 1, 0, 0 }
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
  if color.g then
    return { g = color.g, al = (color.al or 1) * factor }
  end
  return { color[1], color[2], color[3], (color[4] or 1) * factor }
end

local function ellipse_points(cx, cy, rx, ry)
  local pts = {}
  for i = 0, 23 do
    local a = i * 2 * pi / 24
    pts[#pts + 1] = cx + cos(a) * rx
    pts[#pts + 1] = cy + sin(a) * ry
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

local function add_text_shape(shapes, ctx, text, x, y, fs, anchor)
  if #shapes >= Parse.MAX_SHAPES or text == '' then
    return
  end
  local a = ctx.opacity or 1
  shapes[#shapes + 1] = {
    kind = 'text',
    text = text,
    x = x,
    y = y,
    fs = fs,
    anchor = anchor,
    fill = scaled_color(ctx.fill, a * (ctx.fill_opacity or 1)),
    matrix = ctx.matrix,
  }
end

local function read_text(source, pos, limit)
  local parts, i = {}, pos
  while i <= limit do
    local lt = source:find('<', i, true)
    if not lt then
      parts[#parts + 1] = source:sub(i, limit)
      break
    end
    parts[#parts + 1] = source:sub(i, lt - 1)
    local gt = source:find('>', lt + 1, true) or limit
    if source:sub(lt, lt + 1) == '</' and (source:match('^</%s*([%w:_%-]+)', lt) or ''):lower() == 'text' then
      i = gt + 1
      break
    end
    i = gt + 1
  end
  return trim(table.concat(parts)):sub(1, 512), i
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
  local rw, rh, vbx, vby, vbw, vbh
  local shapes, grads, filters = {}, {}, {}
  local css = Style.parse_svg(source)
  local budget = { points = 0, subpaths = 0 }
  local stack, depth = {}, 0
  local inherited = {
    fill = { 0, 0, 0, 1 },
    stroke = nil,
    sw = 1,
    matrix = identity(),
    opacity = 1,
    fill_opacity = 1,
    stroke_opacity = 1,
    hid = false,
    gd = nil,
    fd = nil,
    fz = 16,
    ta = 'start',
  }
  local pos, n = root_pos, #source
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
      local e = source:find('?>', lt + 2, true) or source:find('>', lt + 2, true)
      pos = e and (e + 1) or (n + 1)
    else
      local gt = source:find('>', lt + 1, true)
      if not gt then
        break
      end
      local ts, closing = lt + 1, false
      if source:sub(ts, ts) == '/' then
        closing, ts = true, ts + 1
      end
      local tag = source:match('^([%w:_%-]+)', ts)
      if tag then
        tag = tag:lower()
        local selfclose = not closing and source:sub(gt - 1, gt - 1) == '/'
        local style
        if not closing then
          local as = ts + #tag
          if gt - 1 - as >= 0 and gt - 1 - as <= Parse.MAX_TAG then
            style = Style.compute(tag, parse_attrs(source:sub(as, gt - 1)), css)
          end
        end
        if closing then
          if depth > 0 then
            if depth <= Parse.MAX_DEPTH then
              inherited = table.remove(stack) or inherited
            end
            depth = depth - 1
          end
          pos = gt + 1
        else
          local base, ctx, consume = inherited, inherited, nil
          if style then
            local hid = base.hid or tostring(style.display or ''):lower() == 'none'
            ctx = {
              fill = parse_color(attr(style, 'fill'), base.fill),
              stroke = parse_color(attr(style, 'stroke'), base.stroke),
              sw = parse_length(attr(style, 'stroke-width'), 100, base.sw or 1),
              matrix = parse_transform(attr(style, 'transform'), base.matrix),
              opacity = (base.opacity or 1) * parse_opacity(attr(style, 'opacity'), 1),
              fill_opacity = (base.fill_opacity or 1) * parse_opacity(attr(style, 'fill-opacity'), 1),
              stroke_opacity = (base.stroke_opacity or 1) * parse_opacity(attr(style, 'stroke-opacity'), 1),
              hid = hid,
              gd = base.gd,
              fd = base.fd,
              fz = parse_length(attr(style, 'font-size'), 100, base.fz or 16),
              ta = attr(style, 'text-anchor') or base.ta or 'start',
            }
            local flt = style.filter and style.filter:match('#([^)]+)')
            if flt and filters[flt] then
              local f = filters[flt]
              ctx.matrix = multiply(ctx.matrix, { 1, 0, 0, 1, f.dx, f.dy })
            end
            if tag == 'svg' and not seen_root then
              seen_root = true
              rw = parse_length(attr(style, 'width'), 300, nil)
              rh = parse_length(attr(style, 'height'), 150, nil)
              local vb = attr(style, 'viewbox')
              if vb then
                local q = parse_numbers(vb, 4)
                vbx, vby, vbw, vbh = q[1] or 0, q[2] or 0, q[3] or 0, q[4] or 0
                if vbw <= 0 or vbh <= 0 then
                  vbx, vby, vbw, vbh = nil, nil, nil, nil
                end
              end
            end
            if tag == 'filter' then
              local id = attr(style, 'id')
              if id then
                ctx.fd = { dx = 0, dy = 0 }
                filters[id] = ctx.fd
              end
            elseif tag == 'feoffset' and base.fd then
              base.fd.dx = base.fd.dx + number(attr(style, 'dx'), 0)
              base.fd.dy = base.fd.dy + number(attr(style, 'dy'), 0)
            elseif tag == 'lineargradient' or tag == 'radialgradient' then
              local id = attr(style, 'id')
              if id then
                local grad = { k = tag == 'radialgradient' and 'radial' or 'linear', a = style, stops = {} }
                grads[id], ctx.gd = grad, grad
              end
            elseif tag == 'stop' and base.gd and #base.gd.stops < 8 then
              local col = parse_color(attr(style, 'stop-color') or style.color, { 0, 0, 0, 1 })
              if col and not col.g then
                local so = parse_opacity(attr(style, 'stop-opacity'), 1)
                base.gd.stops[#base.gd.stops + 1] = {
                  o = max(0, min(1, parse_length(attr(style, 'offset'), 1, 0))),
                  c = { col[1], col[2], col[3], (col[4] or 1) * so },
                }
              end
            elseif tag == 'text' and not selfclose then
              local text, after = read_text(source, gt + 1, n)
              if not hid then
                add_text_shape(
                  shapes,
                  ctx,
                  text,
                  number(attr(style, 'x'), 0),
                  number(attr(style, 'y'), 0),
                  ctx.fz,
                  ctx.ta
                )
              end
              consume = after
            elseif not hid then
              if tag == 'rect' then
                local x, y = number(attr(style, 'x'), 0), number(attr(style, 'y'), 0)
                local w, h = number(attr(style, 'width'), 0), number(attr(style, 'height'), 0)
                if w > 0 and h > 0 then
                  add_shape(shapes, budget, ctx, 'polygon', { x, y, x + w, y, x + w, y + h, x, y + h }, {
                    { p0 = 1, n = 4, closed = true },
                  })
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
                  local pts =
                    ellipse_points(number(attr(style, 'cx'), 0), number(attr(style, 'cy'), 0), rx, ry)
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
                  add_shape(
                    shapes,
                    budget,
                    ctx,
                    tag,
                    pts,
                    { { p0 = 1, n = count, closed = tag == 'polygon' } }
                  )
                end
              elseif tag == 'path' then
                local mp, ms = Parse.MAX_POINTS - budget.points, Parse.MAX_SUBPATHS - budget.subpaths
                if mp > 0 and ms > 0 then
                  local pts, subs = Path.parse(attr(style, 'd') or '', mp, ms)
                  if #subs > 0 then
                    add_shape(shapes, budget, ctx, 'path', pts, subs)
                  end
                end
              end
            end
          end
          if not consume and not selfclose then
            if depth < Parse.MAX_DEPTH then
              stack[#stack + 1] = base
              inherited = ctx
            end
            depth = depth + 1
          end
          pos = consume or (gt + 1)
        end
      else
        pos = gt + 1
      end
    end
  end
  local iw, ih = rw or vbw or 100, rh or vbh or 100
  if vbw and vbh and (not rw or not rh) then
    iw, ih = vbw, vbh
  end
  if iw <= 0 or ih <= 0 then
    return nil
  end
  local mw, mh = opts.max_w == nil and 256 or opts.max_w, opts.max_h == nil and 256 or opts.max_h
  local sc = min(1, mw / iw, mh / ih)
  local ow, oh = max(1, floor(iw * sc + 0.5)), max(1, floor(ih * sc + 0.5))
  if ow > Parse.MAX_SIDE or oh > Parse.MAX_SIDE or ow * oh > Parse.MAX_PIXELS then
    local cap = min(Parse.MAX_PIXELS / (ow * oh), Parse.MAX_SIDE / max(ow, oh))
    ow, oh = max(1, floor(ow * cap)), max(1, floor(oh * cap))
  end
  local vx, vy, vw, vh = vbx or 0, vby or 0, vbw or iw, vbh or ih
  local view = { ow / vw, 0, 0, oh / vh, -vx * ow / vw, -vy * oh / vh }
  local sf = ow / vw
  local function gp(p, box)
    if p and p.g then
      return Gradient.build(p, grads, box)
    end
    return p
  end
  for _, s in ipairs(shapes) do
    local orig = s.matrix
    local m = multiply(view, orig)
    if s.kind == 'text' then
      local tx, ty = m[1] * s.x + m[3] * s.y + m[5], m[2] * s.x + m[4] * s.y + m[6]
      local sx, sy = sqrt(m[1] * m[1] + m[2] * m[2]), sqrt(m[3] * m[3] + m[4] * m[4])
      local fp = max(1, s.fs * (sy > 0 and sy or sx))
      local w = #s.text * fp * 4 / 5
      if s.anchor == 'middle' then
        tx = tx - w / 2
      elseif s.anchor == 'end' then
        tx = tx - w
      end
      local top = ty - fp
      local box = { minx = tx, miny = top, w = max(0.0001, w), h = max(0.0001, fp) }
      s.fill = gp(s.fill, box)
      s.x, s.y, s.fp, s.matrix = tx, ty, fp, nil
      s.y0, s.y1 = max(0, floor(top)), min(oh - 1, ceil(ty))
    else
      local pts = s.pts
      local m1, m2, m3, m4, m5, m6 = m[1], m[2], m[3], m[4], m[5], m[6]
      local mnx, mny, mxx, mxy
      for i = 1, #pts - 1, 2 do
        local px, py = pts[i], pts[i + 1]
        local x, y = m1 * px + m3 * py + m5, m2 * px + m4 * py + m6
        pts[i], pts[i + 1] = x, y
        if not mnx or x < mnx then
          mnx = x
        end
        if not mxx or x > mxx then
          mxx = x
        end
        if not mny or y < mny then
          mny = y
        end
        if not mxy or y > mxy then
          mxy = y
        end
      end
      for _, sub in ipairs(s.subs) do
        local lo, hi, p0, pn = nil, nil, sub.p0, sub.n
        for j = 0, pn - 1 do
          local y = pts[(p0 + j) * 2]
          if not lo or y < lo then
            lo = y
          end
          if not hi or y > hi then
            hi = y
          end
        end
        sub.y0, sub.y1 = lo and max(0, floor(lo)) or 0, hi and min(oh - 1, ceil(hi)) or -1
      end
      local box = {
        minx = mnx or 0,
        miny = mny or 0,
        w = max(0.0001, (mxx or 0) - (mnx or 0)),
        h = max(0.0001, (mxy or 0) - (mny or 0)),
      }
      s.fill, s.stroke = gp(s.fill, box), gp(s.stroke, box)
      local margin = 0
      if s.stroke then
        s.width = max(0.65, (s.sw or 1) * sf)
        margin = ceil(s.width / 2 + 1)
      end
      if mny then
        s.y0, s.y1 = max(0, floor(mny) - margin), min(oh - 1, ceil(mxy) + margin)
      else
        s.y0, s.y1 = 0, -1
      end
      s.matrix = nil
    end
  end
  return { w = ow, h = oh, shapes = shapes }
end
return Parse
