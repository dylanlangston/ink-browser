local Values = dofile('src/css_values.lua')
local Image = dofile('src/css_image.lua')
local Color = dofile('src/css_color.lua')

local Paint = {}

local MAX_OPS = 8000
local SIDES = { 'top', 'right', 'bottom', 'left' }

local function push(ops, op)
  if #ops < MAX_OPS then
    ops[#ops + 1] = op
  else
    ops._limited = true
  end
end

local function shade(color)
  return Color.density(color)
end

local function snap(v)
  return math.floor(v + 0.5)
end

local function rounded_pattern(ops, d, x, y, w, h, radius, fixed)
  local r = math.max(0, math.min(radius, math.floor(math.min(w, h) / 2)))
  if r <= 0 then
    push(ops, { kind = 'pattern', x = x, y = y, w = w, h = h, density = d, fixed = fixed })
    return
  end
  local step = math.max(1, math.ceil(r / 8))
  local function inset(dy)
    local rr = r - dy - 0.5
    if rr <= 0 then
      return 0
    end
    return r - math.sqrt(math.max(0, r * r - rr * rr))
  end
  local function strip(sy, sh, edge)
    local ix = math.floor(inset(edge) + 0.5)
    local sw = w - ix * 2
    if sw > 0 then
      push(ops, { kind = 'pattern', x = x + ix, y = sy, w = sw, h = sh, density = d, fixed = fixed })
    end
  end
  local top = 0
  while top < r do
    local rows = math.min(step, r - top)
    strip(y + top, rows, top + rows - 1)
    top = top + rows
  end
  if h - 2 * r > 0 then
    push(ops, { kind = 'pattern', x = x, y = y + r, w = w, h = h - 2 * r, density = d, fixed = fixed })
  end
  local bottom = 0
  while bottom < r do
    local rows = math.min(step, r - bottom)
    strip(y + h - bottom - rows, rows, bottom + rows - 1)
    bottom = bottom + rows
  end
end

local function add_density(ops, d, x, y, w, h, fixed, radius)
  if not d or w <= 0 or h <= 0 then
    return
  end
  local rx = snap(x)
  local ry = snap(y)
  local rw = math.max(1, snap(w))
  local rh = math.max(1, snap(h))
  local r = radius and radius > 0 and math.max(1, math.min(snap(radius), math.floor(math.min(rw, rh) / 2)))
    or 0
  if d >= 5 and d <= 95 then
    push(ops, { kind = 'fill', x = rx, y = ry, w = rw, h = rh, color = 0, radius = r, fixed = fixed })
    rounded_pattern(ops, d, rx, ry, rw, rh, r, fixed)
  else
    push(ops, {
      kind = 'fill',
      x = rx,
      y = ry,
      w = rw,
      h = rh,
      color = d >= 96 and 15 or 0,
      radius = r,
      fixed = fixed,
    })
  end
end

local function add_fill(ops, color, x, y, w, h, fixed, radius)
  if not color or w <= 0 or h <= 0 then
    return
  end
  add_density(ops, shade(color), x, y, w, h, fixed, radius)
end

local function clip_rect(clip, x, y, w, h)
  if not clip then
    return x, y, w, h
  end
  local x0 = math.max(x, clip.x)
  local y0 = math.max(y, clip.y)
  local x1 = math.min(x + w, clip.x + clip.w)
  local y1 = math.min(y + h, clip.y + clip.h)
  if x1 <= x0 or y1 <= y0 then
    return nil
  end
  return x0, y0, x1 - x0, y1 - y0
end

local function add_fill_clipped(ops, color, x, y, w, h, clip, fixed, radius)
  local cx, cy, cw, ch = clip_rect(clip, x, y, w, h)
  if cx then
    add_fill(ops, color, cx, cy, cw, ch, fixed, radius)
  end
end

local function text_color(color)
  return Color.text_ink(color)
end

local function border_color(style, side)
  local b = style.border[side]
  local raw = b and b.color
  if raw == nil or raw == 'currentcolor' or raw == 'inherit' then
    return style.color
  end
  if raw == 'transparent' then
    return nil
  end
  return Values.parse_color(raw) or style.color
end

local function border_w(box)
  return box.b.left + box.p.left + box.w + box.p.right + box.b.right
end

local function border_h(box)
  return box.b.top + box.p.top + box.h + box.p.bottom + box.b.bottom
end

local function radius_length(raw, base, font_size)
  if not raw then
    return 0
  end
  local text = tostring(raw):lower()
  if text == '' or text == '0' then
    return 0
  end
  local pct = text:match('^([+-]?%d*%.?%d+)%%$')
  if pct then
    return base * (tonumber(pct) or 0) / 100
  end
  local v = Values.compute_length(text, font_size, font_size, base, false)
  return type(v) == 'number' and v or 0
end

local function style_radius(style, w, h)
  if not style or w <= 0 or h <= 0 then
    return 0
  end
  local base = math.min(w, h)
  local font_size = style.font_size or 16
  local r1 = radius_length(style.border_top_left_radius, base, font_size)
  local r2 = radius_length(style.border_top_right_radius, base, font_size)
  local r3 = radius_length(style.border_bottom_right_radius, base, font_size)
  local r4 = radius_length(style.border_bottom_left_radius, base, font_size)
  local r = math.min(r1, r2, r3, r4)
  if r <= 0 then
    return 0
  end
  return math.min(r, math.floor(base / 2))
end

local function box_radius(box)
  return style_radius(box.style, border_w(box), border_h(box))
end

local function add_quad(ops, color, poly, clip, fixed)
  local density = shade(color)
  if not density then
    return
  end
  local min_y, max_y = poly[1][2], poly[1][2]
  for i = 2, #poly do
    local py = poly[i][2]
    if py < min_y then
      min_y = py
    elseif py > max_y then
      max_y = py
    end
  end
  local row_start = math.ceil(min_y - 0.5)
  local row_end = math.ceil(max_y - 0.5)
  if clip then
    row_start = math.max(row_start, math.floor(clip.y))
    row_end = math.min(row_end, math.ceil(clip.y + clip.h))
  end
  local runs = {}
  local n = #poly
  for y = row_start, row_end - 1 do
    local yc = y + 0.5
    local xs = {}
    for i = 1, n do
      local a = poly[i]
      local b = poly[(i % n) + 1]
      local y1, y2 = a[2], b[2]
      if (y1 <= yc and y2 > yc) or (y2 <= yc and y1 > yc) then
        xs[#xs + 1] = a[1] + (yc - y1) * (b[1] - a[1]) / (y2 - y1)
      end
    end
    table.sort(xs)
    for k = 1, #xs - 1, 2 do
      local x_start = math.ceil(xs[k] - 0.5)
      local x_end = math.ceil(xs[k + 1] - 0.5)
      if clip then
        x_start = math.max(x_start, math.floor(clip.x))
        x_end = math.min(x_end, math.ceil(clip.x + clip.w))
      end
      if x_end > x_start then
        runs[#runs + 1] = { y = y, x = x_start, w = x_end - x_start }
      end
    end
  end
  local i = 1
  while i <= #runs do
    local first = runs[i]
    local last = first
    local j = i + 1
    while j <= #runs and runs[j].x == first.x and runs[j].w == first.w and runs[j].y == last.y + 1 do
      last = runs[j]
      j = j + 1
    end
    add_density(ops, density, first.x, first.y, first.w, last.y - first.y + 1, fixed)
    i = j
  end
end

local function paint_borders(ops, box, clip, fixed)
  local bx, by = box.x, box.y
  local bw, bh = border_w(box), border_h(box)
  if bw <= 0 or bh <= 0 then
    return
  end
  local bl, br, bt, bb = box.b.left, box.b.right, box.b.top, box.b.bottom
  local all_same = bl > 0 and br > 0 and bt > 0 and bb > 0
  local first_color = nil
  if all_same then
    for _, side in ipairs(SIDES) do
      local b = box.style.border[side]
      if not b or b.style == 'none' or b.style == 'hidden' then
        all_same = false
        break
      end
      local color = border_color(box.style, side)
      local d = shade(color)
      if not d then
        all_same = false
        break
      end
      if first_color == nil then
        first_color = d
      elseif first_color ~= d then
        all_same = false
        break
      end
    end
  end
  local radius = box_radius(box)
  local unclipped = not clip
    or (bx >= clip.x and by >= clip.y and bx + bw <= clip.x + clip.w and by + bh <= clip.y + clip.h)
  if all_same and radius > 0 and unclipped then
    local color = border_color(box.style, 'top')
    local width = math.max(1, snap(bl))
    local op = {
      kind = 'outline',
      x = snap(bx),
      y = snap(by),
      w = math.max(1, snap(bw)),
      h = math.max(1, snap(bh)),
      line_width = width,
      radius = math.max(1, snap(radius)),
      fixed = fixed,
    }
    if Color.is_light(color) then
      op.color = 0
    end
    push(ops, op)
    return
  end
  if all_same then
    local color = border_color(box.style, 'top')
    add_fill_clipped(ops, color, bx, by, bw, bt, clip, fixed)
    add_fill_clipped(ops, color, bx, by + bh - bb, bw, bb, clip, fixed)
    add_fill_clipped(ops, color, bx, by + bt, bl, math.max(0, bh - bt - bb), clip, fixed)
    add_fill_clipped(ops, color, bx + bw - br, by + bt, br, math.max(0, bh - bt - bb), clip, fixed)
    return
  end
  local quads = {
    top = { { bx, by }, { bx + bw, by }, { bx + bw - br, by + bt }, { bx + bl, by + bt } },
    right = {
      { bx + bw, by },
      { bx + bw, by + bh },
      { bx + bw - br, by + bh - bb },
      { bx + bw - br, by + bt },
    },
    bottom = {
      { bx + bw, by + bh },
      { bx, by + bh },
      { bx + bl, by + bh - bb },
      { bx + bw - br, by + bh - bb },
    },
    left = { { bx, by + bh }, { bx, by }, { bx + bl, by + bt }, { bx + bl, by + bh - bb } },
  }
  for _, side in ipairs(SIDES) do
    local width = box.b[side]
    local b = box.style.border[side]
    if width > 0 and b and b.style ~= 'none' and b.style ~= 'hidden' then
      local color = border_color(box.style, side)
      if color then
        add_quad(ops, color, quads[side], clip, fixed)
      end
    end
  end
end

local function image_average(img)
  local cache = img._avg
  if cache ~= nil then
    return cache or nil
  end
  local pixels = img.pixels
  local sr, sg, sb, sa = 0, 0, 0, 0
  for i = 0, img.w * img.h - 1 do
    local p = i * 4
    local a = pixels:byte(p + 4)
    if a and a > 0 then
      sr = sr + pixels:byte(p + 1) * a
      sg = sg + pixels:byte(p + 2) * a
      sb = sb + pixels:byte(p + 3) * a
      sa = sa + a
    end
  end
  if sa == 0 then
    img._avg = false
    return nil
  end
  local avg = { r = sr / sa / 255, g = sg / sa / 255, b = sb / sa / 255, a = 1 }
  img._avg = avg
  return avg
end

local function bg_position(raw, area, image_size, font_size)
  raw = tostring(raw or '0'):lower():match('^%s*(.-)%s*$')
  if raw == 'left' or raw == 'top' or raw == '0' then
    return 0
  elseif raw == 'right' or raw == 'bottom' then
    return area - image_size
  elseif raw == 'center' then
    return (area - image_size) / 2
  end
  local pct = raw:match('^([+-]?%d*%.?%d+)%%$')
  if pct then
    return tonumber(pct) * (area - image_size) / 100
  end
  local v = Values.compute_length(raw, font_size, font_size, area, false)
  return type(v) == 'number' and v or 0
end

local function box_bg_density(box)
  local s = box.style
  if not s or not s.background_color then
    return nil
  end
  local fg = box.lines and #box.lines > 0 and s.color or nil
  return Color.background_density(s.background_color, fg)
end

local function paint_background(ops, box, clip, fixed, ctx)
  local s = box.style
  local bw, bh = border_w(box), border_h(box)
  local radius = box_radius(box)
  if s.background_color then
    local d = box_bg_density(box)
    local cx, cy, cw, ch = clip_rect(clip, box.x, box.y, bw, bh)
    if cx and d then
      local inside = not clip or (cx == box.x and cy == box.y and cw == bw and ch == bh)
      add_density(ops, d, cx, cy, cw, ch, fixed, inside and radius or 0)
    end
  end
  if s.background_image then
    local img = Image.decode_data_uri(s.background_image)
    if img then
      local avg = image_average(img)
      if avg then
        local repeat_ = s.background_repeat or 'repeat'
        if repeat_ == 'repeat' then
          add_fill_clipped(ops, avg, box.x, box.y, bw, bh, clip, fixed, radius)
        else
          local area_w, area_h = bw, bh
          if s.background_attachment == 'fixed' then
            area_w = ctx.viewport_w or 480
            area_h = ctx.viewport_h or 800
          end
          local px = bg_position(s.background_position_x, area_w, img.w, s.font_size)
          local py = bg_position(s.background_position_y, area_h, img.h, s.font_size)
          local cx, cy, cw, ch = clip_rect(clip, box.x, box.y, bw, bh)
          if cx and shade(avg) then
            push(ops, {
              kind = 'bgtile',
              x = cx,
              y = cy,
              w = cw,
              h = ch,
              density = shade(avg),
              attachment = s.background_attachment or 'scroll',
              ['repeat'] = repeat_,
              pos_x = px,
              pos_y = py,
              tile_w = img.w,
              tile_h = img.h,
              fixed = fixed,
            })
          end
        end
      end
    end
  end
end

local function paint_box_decor(box, ops, fixed, clip, skip_bg, ctx)
  local s = box.style
  if not s or s.visibility == 'hidden' then
    return
  end
  if not skip_bg then
    paint_background(ops, box, clip, fixed, ctx)
  end
  paint_borders(ops, box, clip, fixed)
end

local function paint_image_pixels(ops, img, x, y, w, h, fixed, clip)
  if not img or w <= 0 or h <= 0 then
    return
  end
  local iw, ih = img.w, img.h
  local pixels = img.pixels
  for iy = 0, ih - 1 do
    local py0 = y + iy * h / ih
    local py1 = y + (iy + 1) * h / ih
    local run_key, run_x, run_w = nil, 0, 0
    local function flush()
      if run_key then
        local cx, cy, cw, ch = clip_rect(clip, run_x, py0, run_w, py1 - py0)
        if cx then
          local d = tonumber(run_key)
          if d <= 0 or d >= 100 then
            push(ops, {
              kind = 'fill',
              x = snap(cx),
              y = snap(cy),
              w = math.max(1, snap(cw)),
              h = math.max(1, snap(ch)),
              color = d >= 100 and 15 or 0,
              fixed = fixed,
            })
          else
            push(ops, {
              kind = 'pattern',
              x = snap(cx),
              y = snap(cy),
              w = math.max(1, snap(cw)),
              h = math.max(1, snap(ch)),
              density = d,
              fixed = fixed,
            })
          end
        end
      end
      run_key = nil
    end
    for ix = 0, iw - 1 do
      local p = (iy * iw + ix) * 4
      local a = pixels:byte(p + 4) or 0
      local key = nil
      if a > 0 then
        local r = pixels:byte(p + 1) / 255
        local g = pixels:byte(p + 2) / 255
        local b = pixels:byte(p + 3) / 255
        local af = a / 255
        if af < 1 then
          r = r * af + (1 - af)
          g = g * af + (1 - af)
          b = b * af + (1 - af)
        end
        local d = shade({ r = r, g = g, b = b, a = 1 })
        if d then
          if d <= 24 then
            key = '0'
          elseif d <= 62 then
            key = '50'
          elseif d <= 88 then
            key = '78'
          else
            key = '100'
          end
        end
      end
      local px0 = x + ix * w / iw
      local px1 = x + (ix + 1) * w / iw
      if key == run_key then
        run_w = px1 - run_x
      else
        flush()
        if key then
          run_key = key
          run_x = px0
          run_w = px1 - px0
        end
      end
    end
    flush()
  end
end

local function paint_replaced_run(ops, line, run, fixed, clip)
  local m = run.metrics
  local temp = {
    x = run.x,
    y = line.y + (run.y_off or 0),
    w = math.max(0, run.w - m.border.left - m.border.right - m.pad.left - m.pad.right),
    h = math.max(0, run.h - m.border.top - m.border.bottom - m.pad.top - m.pad.bottom),
    p = m.pad,
    b = m.border,
    style = run.style,
  }
  paint_box_decor(temp, ops, fixed, clip, false, { viewport_w = 480, viewport_h = 800 })
  local cx = temp.x + m.border.left + m.pad.left
  local cy = temp.y + m.border.top + m.pad.top
  paint_image_pixels(ops, run.image, cx, cy, temp.w, temp.h, fixed, clip)
end

local function line_visible_in_clip(line, clip)
  if not clip then
    return true
  end
  return line.y + line.h > clip.y and line.y < clip.y + clip.h
end

local function paint_box_lines(box, ops, fixed, clip, ctx, backdrop)
  if not box.style or box.style.visibility == 'hidden' then
    return
  end
  local shaded = backdrop and backdrop >= 5 and backdrop <= 95
  for _, line in ipairs(box.lines or {}) do
    if line_visible_in_clip(line, clip) then
      if shaded then
        local left, right = nil, nil
        local light, dark = 0, 0
        for _, run in ipairs(line.runs or {}) do
          if
            run.kind == 'text'
            and run.text
            and run.text ~= ''
            and not (run.style and run.style.visibility == 'hidden')
          then
            local x0, x1 = run.x, run.x + (run.w or 0)
            if not left or x0 < left then
              left = x0
            end
            if not right or x1 > right then
              right = x1
            end
            if text_color(run.style and run.style.color) == 0 then
              light = light + 1
            else
              dark = dark + 1
            end
          end
        end
        if left and right then
          push(ops, {
            kind = 'fill',
            x = snap(left - 3),
            y = snap(line.y - 2),
            w = math.max(1, snap(right - left + 6)),
            h = math.max(1, snap(line.h + 4)),
            color = light > 0 and dark == 0 and 15 or 0,
            radius = 3,
            fixed = fixed,
          })
        end
      end
      for _, run in ipairs(line.runs or {}) do
        local color = run.style and run.style.color
        if not (run.style and run.style.visibility == 'hidden') then
          if run.kind == 'text' then
            local op = {
              kind = 'text',
              x = snap(run.x),
              y = snap(line.y),
              text = run.text,
              font = run.font,
              fixed = fixed,
            }
            local tc = text_color(color)
            if tc ~= nil then
              op.color = tc
            end
            push(ops, op)
            if run.href then
              push(ops, {
                kind = 'link',
                x = snap(run.x),
                y = snap(line.y),
                w = math.max(1, snap(run.w)),
                h = math.max(1, snap(line.h)),
                href = run.href,
                download = run.download,
                fixed = fixed,
              })
            end
          elseif run.kind == 'control' then
            local tc = text_color(color)
            if run.control == 'radio' then
              local size = math.min(run.w, run.h or run.w)
              local op = {
                kind = 'circle',
                x = snap(run.x + run.w / 2),
                y = snap(line.y + line.h / 2),
                r = math.max(3, math.floor(size / 2)),
                fixed = fixed,
              }
              if tc ~= nil then
                op.color = tc
              end
              push(ops, op)
            else
              local h = math.max(1, snap(run.h or 12))
              local w = math.max(1, snap(run.w))
              local op = {
                kind = 'outline',
                x = snap(run.x),
                y = snap(line.y + (line.h - (run.h or 12)) / 2),
                w = w,
                h = h,
                radius = style_radius(run.style, w, h),
                fixed = fixed,
              }
              if tc ~= nil then
                op.color = tc
              end
              push(ops, op)
            end
          elseif run.kind == 'replaced' then
            paint_replaced_run(ops, line, run, fixed, clip)
            if run.href then
              push(ops, {
                kind = 'link',
                x = snap(run.x),
                y = snap(line.y + (run.y_off or 0)),
                w = math.max(1, snap(run.w)),
                h = math.max(1, snap(run.h)),
                href = run.href,
                download = run.download,
                fixed = fixed,
              })
            end
          end
        end
      end
    end
  end
end

local function z_value(style)
  local z = tonumber(style.z_index)
  return z or 0
end

local function intersect_clip(a, b)
  if not a then
    return b
  end
  if not b then
    return a
  end
  local x0 = math.max(a.x, b.x)
  local y0 = math.max(a.y, b.y)
  local x1 = math.min(a.x + a.w, b.x + b.w)
  local y1 = math.min(a.y + a.h, b.y + b.h)
  if x1 <= x0 or y1 <= y0 then
    return { x = 0, y = 0, w = 0, h = 0 }
  end
  return { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

local function children_clip(box, clip, is_root)
  if is_root then
    return clip
  end
  local s = box.style
  if s and (s.overflow == 'hidden' or s.overflow == 'scroll' or s.overflow == 'auto') then
    local own = {
      x = box.x + box.b.left,
      y = box.y + box.b.top,
      w = box.w + box.p.left + box.p.right,
      h = box.h + box.p.top + box.p.bottom,
    }
    return intersect_clip(clip, own)
  end
  return clip
end

local paint_context

local function backdrop_for(box, inherited)
  local own = box_bg_density(box)
  if own ~= nil then
    return own
  end
  return inherited
end

local function paint_atomic(box, ops, parent_fixed, clip, skip_bg, ctx, inherited)
  local fixed = parent_fixed or box.fixed == true
  paint_context(box, ops, fixed, clip, skip_bg, ctx, inherited)
end

paint_context = function(root, ops, fixed, clip, skip_bg, ctx, inherited)
  local is_root = root == ctx.root
  local root_fixed = fixed or root.fixed == true
  local root_backdrop = backdrop_for(root, inherited)
  paint_box_decor(root, ops, root_fixed, clip, skip_bg, ctx)
  local root_child_clip = children_clip(root, clip, is_root)
  local normal_nodes = {}
  local floats = {}
  local positioned = {}
  local order = 0
  local function collect_normal(b, bfixed, bclip, parent_backdrop)
    local active = backdrop_for(b, parent_backdrop)
    paint_box_decor(b, ops, bfixed, bclip, false, ctx)
    local line_clip = children_clip(b, bclip, false)
    normal_nodes[#normal_nodes + 1] = { box = b, fixed = bfixed, clip = line_clip, backdrop = active }
    for _, c in ipairs(b.children or {}) do
      if c.laid and c.style then
        if c.style.position ~= 'static' then
          order = order + 1
          positioned[#positioned + 1] = {
            box = c,
            fixed = bfixed or c.fixed == true,
            clip = line_clip,
            order = order,
            z = z_value(c.style),
            backdrop = active,
          }
        elseif c.style.float ~= 'none' then
          floats[#floats + 1] = {
            box = c,
            fixed = bfixed or c.fixed == true,
            clip = line_clip,
            backdrop = active,
          }
        else
          collect_normal(c, bfixed or c.fixed == true, line_clip, active)
        end
      end
    end
  end
  for _, c in ipairs(root.children or {}) do
    if c.laid and c.style then
      if c.style.position ~= 'static' then
        order = order + 1
        positioned[#positioned + 1] = {
          box = c,
          fixed = root_fixed or c.fixed == true,
          clip = root_child_clip,
          order = order,
          z = z_value(c.style),
          backdrop = root_backdrop,
        }
      elseif c.style.float ~= 'none' then
        floats[#floats + 1] = {
          box = c,
          fixed = root_fixed or c.fixed == true,
          clip = root_child_clip,
          backdrop = root_backdrop,
        }
      else
        collect_normal(c, root_fixed or c.fixed == true, root_child_clip, root_backdrop)
      end
    end
  end
  table.sort(positioned, function(a, b)
    if a.z ~= b.z then
      return a.z < b.z
    end
    return a.order < b.order
  end)
  for _, p in ipairs(positioned) do
    if p.z < 0 then
      paint_atomic(p.box, ops, p.fixed, p.clip, false, ctx, p.backdrop)
    end
  end
  for _, fl in ipairs(floats) do
    paint_atomic(fl.box, ops, fl.fixed, fl.clip, false, ctx, fl.backdrop)
  end
  paint_box_lines(root, ops, root_fixed, root_child_clip, ctx, root_backdrop)
  for _, n in ipairs(normal_nodes) do
    paint_box_lines(n.box, ops, n.fixed, n.clip, ctx, n.backdrop)
  end
  for _, p in ipairs(positioned) do
    if p.z >= 0 then
      paint_atomic(p.box, ops, p.fixed, p.clip, false, ctx, p.backdrop)
    end
  end
end

function Paint.paint_canvas(ops, color, w, h)
  add_fill(ops, color, 0, 0, w, h, false)
end

function Paint.paint_tree(root, ops, opts)
  opts = opts or {}
  local ctx = {
    root = root,
    viewport_w = opts.viewport_w or 480,
    viewport_h = opts.viewport_h or 800,
  }
  paint_context(root, ops, false, nil, opts.skip_bg == true, ctx)
end

return Paint
