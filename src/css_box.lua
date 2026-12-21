local Style = dofile('src/css_style.lua')
local Inline = dofile('src/css_inline.lua')
local Flex = dofile('src/css_flex.lua')
local Grid = dofile('src/css_grid.lua')
local URL = dofile('src/url.lua')
local Async = dofile('src/async.lua')

local Box = {}

local SIDES = { 'top', 'right', 'bottom', 'left' }
local MAX_BOXES = 4096
local MAX_FLOATS = 256
local MAX_POSITIONED = 256
local MAX_ITEMS = 8192
local MAX_FLOAT_STEPS = 128

local function num(style, raw, base, allow_auto)
  if raw == nil then
    return nil
  end
  local v = Style.compute_length(raw, style.font_size, style.font_size, base, allow_auto)
  if v == 'auto' then
    return 'auto'
  end
  return v
end

local function border_width(style, side, base)
  local b = style.border[side]
  if not b or b.style == 'none' or b.style == 'hidden' then
    return 0
  end
  local w = tostring(b.width or '0'):lower():match('^%s*(.-)%s*$')
  if w == 'thin' then
    return 1
  elseif w == 'medium' then
    return 3
  elseif w == 'thick' then
    return 5
  end
  local v = num(style, w, base, false)
  return type(v) == 'number' and v or 0
end

local function new_box(node, style, kind, text)
  return {
    node = node,
    style = style,
    kind = kind or 'element',
    text = text,
    children = {},
    x = 0,
    y = 0,
    w = 0,
    h = 0,
    lines = {},
    positioned = {},
    m = { top = 0, right = 0, bottom = 0, left = 0 },
    p = { top = 0, right = 0, bottom = 0, left = 0 },
    b = { top = 0, right = 0, bottom = 0, left = 0 },
    auto_margin = {},
    laid = false,
  }
end

local function build_boxes(node, styles, pseudos, base, counter, parent_style)
  if node.type == 'document' or node.type == 'fragment' then
    local root = new_box(node, parent_style, 'root')
    for _, c in ipairs(node.children or {}) do
      local b = build_boxes(c, styles, pseudos, base, counter, parent_style)
      if b then
        root.children[#root.children + 1] = b
      end
    end
    return root
  elseif node.type == 'text' then
    if counter.n >= MAX_BOXES then
      counter.limited = true
      return nil
    end
    counter.n = counter.n + 1
    return new_box(node, parent_style, 'text', node.data or '')
  elseif node.type == 'element' then
    local style = styles[node]
    if not style or style.display == 'none' then
      return nil
    end
    if counter.n >= MAX_BOXES then
      counter.limited = true
      return nil
    end
    counter.n = counter.n + 1
    local box = new_box(node, style, 'element')
    if node.tag == 'a' and node.attrs and node.attrs.href then
      local href = URL.absolute(base or '', node.attrs.href)
      if href then
        box.link = { href = href, download = node.attrs.download }
      end
    end
    local pseudo = pseudos[node]
    if pseudo and pseudo.before then
      box.children[#box.children + 1] = new_box(node, pseudo.before, 'pseudo', pseudo.before.content)
    end
    for _, c in ipairs(node.children or {}) do
      local child = build_boxes(c, styles, pseudos, base, counter, style)
      if child then
        box.children[#box.children + 1] = child
      end
    end
    if pseudo and pseudo.after then
      box.children[#box.children + 1] = new_box(node, pseudo.after, 'pseudo', pseudo.after.content)
    end
    return box
  end
  return nil
end

local function shift_box(box, dx, dy, force)
  if box.fixed and not force then
    return
  end
  box.x = box.x + dx
  box.y = box.y + dy
  for _, line in ipairs(box.lines or {}) do
    line.x = line.x + dx
    line.y = line.y + dy
    for _, run in ipairs(line.runs or {}) do
      run.x = run.x + dx
    end
  end
  for _, c in ipairs(box.children or {}) do
    local cs = c.style
    if not (cs and (cs.position == 'absolute' or cs.position == 'fixed')) then
      shift_box(c, dx, dy, force)
    end
  end
  for _, c in ipairs(box.positioned or {}) do
    shift_box(c, dx, dy, force)
  end
end

local function resolve_edges(box, cb_w)
  local s = box.style
  for _, side in ipairs(SIDES) do
    local raw_m = s['margin_' .. side]
    local m = num(s, raw_m, cb_w or 0, true)
    if m == 'auto' then
      box.m[side] = 0
      box.auto_margin[side] = true
    else
      box.m[side] = type(m) == 'number' and m or 0
    end
    local p = num(s, s['padding_' .. side], cb_w or 0, false)
    box.p[side] = type(p) == 'number' and p or 0
    box.b[side] = border_width(s, side, cb_w or 0)
  end
end

local function border_w(box)
  return box.b.left + box.p.left + box.w + box.p.right + box.b.right
end

local function border_h(box)
  return box.b.top + box.p.top + box.h + box.p.bottom + box.b.bottom
end

local function outer_w(box)
  return box.m.left + border_w(box) + box.m.right
end

local function outer_h(box)
  return box.m.top + border_h(box) + box.m.bottom
end

local function measure_box(box, cb_w, opts)
  opts = opts or {}
  resolve_edges(box, cb_w)
  local s = box.style
  local width = num(s, s.width, cb_w, true)
  local content_w
  if opts.force_w then
    content_w = opts.force_w - box.b.left - box.p.left - box.p.right - box.b.right
  elseif width and width ~= 'auto' then
    content_w = width
  else
    content_w = cb_w - box.m.left - box.m.right - box.b.left - box.b.right - box.p.left - box.p.right
  end
  if opts.block_flow and (box.auto_margin.left or box.auto_margin.right) and width and width ~= 'auto' then
    local fixed = box.b.left + box.p.left + content_w + box.p.right + box.b.right
    local ml = box.auto_margin.left and 0 or box.m.left
    local mr = box.auto_margin.right and 0 or box.m.right
    local rem = cb_w - fixed - ml - mr
    if rem > 0 then
      if box.auto_margin.left and box.auto_margin.right then
        ml = ml + rem / 2
        mr = mr + rem / 2
      elseif box.auto_margin.left then
        ml = ml + rem
      else
        mr = mr + rem
      end
    end
    box.m.left, box.m.right = ml, mr
  end
  local max_w = num(s, s.max_width, cb_w, true)
  if type(max_w) == 'number' and content_w > max_w then
    content_w = max_w
  end
  local min_w = num(s, s.min_width, cb_w, true)
  if type(min_w) == 'number' and content_w < min_w then
    content_w = min_w
  end
  content_w = math.max(0, content_w)
  box.w = content_w
  return content_w
end

local function content_x(box)
  return box.x + box.b.left + box.p.left
end

local function content_y(box)
  return box.y + box.b.top + box.p.top
end

local function margin_set(v)
  v = v or 0
  return { pos = math.max(v, 0), neg = math.min(v, 0) }
end

local function zero_set()
  return { pos = 0, neg = 0 }
end

local function combine_set(a, b)
  return { pos = math.max(a.pos, b.pos), neg = math.min(a.neg, b.neg) }
end

local function set_value(s)
  return s.pos + s.neg
end

local function style_bfc(box)
  local s = box.style
  return s.float ~= 'none'
    or s.position == 'absolute'
    or s.position == 'fixed'
    or s.display == 'inline-block'
    or s.display == 'table'
    or s.display == 'table-cell'
    or s.display == 'flex'
    or s.display == 'inline-flex'
    or s.display == 'grid'
    or s.display == 'inline-grid'
    or s.display == 'masonry'
    or s.display == 'inline-masonry'
    or s.overflow == 'hidden'
    or s.overflow == 'auto'
    or s.overflow == 'scroll'
end

local function text_has_content(text)
  if not text or text == '' then
    return false
  end
  return text:gsub('[ \t\r\n\f]', '') ~= ''
end

local function has_line_content(box)
  for _, c in ipairs(box.children or {}) do
    if c.kind == 'text' then
      if text_has_content(c.text) then
        return true
      end
    elseif c.kind == 'element' or c.kind == 'pseudo' then
      local cs = c.style
      if cs and cs.position ~= 'absolute' and cs.position ~= 'fixed' and cs.float == 'none' then
        local tag = c.node and c.node.tag
        if tag == 'img' or tag == 'input' or tag == 'object' or tag == 'br' then
          return true
        end
        if has_line_content(c) then
          return true
        end
      end
    end
  end
  return false
end

local function child_content_height(box, cb_h)
  local h = num(box.style, box.style.height, cb_h, true)
  if type(h) == 'number' then
    return h
  end
  return nil
end

local function empty_box(box, cb_w, cb_h)
  local height = num(box.style, box.style.height, cb_h, true)
  if type(height) == 'number' and height ~= 0 then
    return false
  end
  local min_h = num(box.style, box.style.min_height, cb_h, true)
  if type(min_h) == 'number' and min_h > 0 then
    return false
  end
  if box.p.top > 0 or box.p.bottom > 0 or box.b.top > 0 or box.b.bottom > 0 then
    return false
  end
  if has_line_content(box) then
    return false
  end
  for _, c in ipairs(box.children or {}) do
    if (c.kind == 'element' or c.kind == 'pseudo') and c.style then
      local cs = c.style
      if
        cs.position ~= 'absolute'
        and cs.position ~= 'fixed'
        and cs.float == 'none'
        and not Inline.is_inline(c)
      then
        measure_box(c, box.w or cb_w, { block_flow = true })
        if not empty_box(c, box.w or cb_w, cb_h) then
          return false
        end
      end
    end
  end
  return true
end

local function first_in_flow_block(box)
  for _, c in ipairs(box.children or {}) do
    if c.kind == 'text' then
      if text_has_content(c.text) then
        return nil
      end
    elseif (c.kind == 'element' or c.kind == 'pseudo') and c.style then
      local cs = c.style
      if cs.position ~= 'absolute' and cs.position ~= 'fixed' and cs.float == 'none' then
        if Inline.is_inline(c) then
          if has_line_content(c) then
            return nil
          end
        else
          if cs.clear and cs.clear ~= 'none' then
            return nil
          end
          return c
        end
      end
    end
  end
  return nil
end

local function last_in_flow_block(box)
  for i = #(box.children or {}), 1, -1 do
    local c = box.children[i]
    if c.kind == 'text' then
      if text_has_content(c.text) then
        return nil
      end
    elseif (c.kind == 'element' or c.kind == 'pseudo') and c.style then
      local cs = c.style
      if cs.position ~= 'absolute' and cs.position ~= 'fixed' and cs.float == 'none' then
        if Inline.is_inline(c) then
          if has_line_content(c) then
            return nil
          end
        else
          return c
        end
      end
    end
  end
  return nil
end

local margin_info

margin_info = function(box, cb_w, cb_h)
  measure_box(box, cb_w, { block_flow = true })
  local s = box.style
  local top = margin_set(box.m.top)
  local bottom = margin_set(box.m.bottom)
  local empty = empty_box(box, cb_w, cb_h)
  local bfc = style_bfc(box)
  local height = num(s, s.height, cb_h, true)
  local height_auto = height == nil or height == 'auto'
  local collapse_top = not bfc and box.p.top == 0 and box.b.top == 0
  local collapse_bottom = not bfc and box.p.bottom == 0 and box.b.bottom == 0 and height_auto
  local child_h = child_content_height(box, cb_h)
  if empty then
    local combined = combine_set(top, bottom)
    for _, c in ipairs(box.children or {}) do
      if (c.kind == 'element' or c.kind == 'pseudo') and c.style then
        local cs = c.style
        if
          cs.position ~= 'absolute'
          and cs.position ~= 'fixed'
          and cs.float == 'none'
          and not Inline.is_inline(c)
        then
          local info = margin_info(c, box.w or cb_w, child_h)
          combined = combine_set(combined, info.top)
          combined = combine_set(combined, info.bottom)
        end
      end
    end
    top, bottom = combined, combined
  else
    if collapse_top then
      local first = first_in_flow_block(box)
      if first then
        local info = margin_info(first, box.w or cb_w, child_h)
        top = combine_set(top, info.top)
      end
    end
    if collapse_bottom then
      local last = last_in_flow_block(box)
      if last then
        local info = margin_info(last, box.w or cb_w, child_h)
        bottom = combine_set(bottom, info.bottom)
      end
    end
  end
  return { top = top, bottom = bottom, empty = empty }
end

local function clear_target(fctx, mode)
  local out = nil
  for _, fl in ipairs(fctx.floats) do
    if mode == 'both' or mode == fl.side then
      if not out or fl.bottom > out then
        out = fl.bottom
      end
    end
  end
  return out
end

local function preferred_box_content_width(box, cb_w, env)
  local s = box.style
  local w = num(s, s.width, cb_w, true)
  if type(w) == 'number' then
    return w
  end
  local best = Inline.preferred_width(box, env.fonts, env.text_scale or 1)
  for _, c in ipairs(box.children or {}) do
    if c.kind == 'element' or c.kind == 'pseudo' then
      local cs = c.style
      if cs and cs.position ~= 'absolute' and cs.position ~= 'fixed' and not Inline.is_inline(c) then
        measure_box(c, box.w or cb_w, { block_flow = true })
        local cw = num(cs, cs.width, box.w or cb_w, true)
        local content_w
        if type(cw) == 'number' then
          content_w = cw
        else
          content_w = preferred_box_content_width(c, box.w or cb_w, env)
        end
        local outer = content_w + c.p.left + c.p.right + c.b.left + c.b.right + c.m.left + c.m.right
        if outer > best then
          best = outer
        end
      end
    end
  end
  return best
end

local function clear_y(fctx, mode, y)
  local out = y
  for _, fl in ipairs(fctx.floats) do
    if (mode == 'both' or mode == fl.side) and fl.bottom > out then
      out = fl.bottom
    end
  end
  return out
end

local function establishes_bfc(box, opts)
  local s = box.style
  return (opts and (opts.bfc or opts.positioned))
    or s.float ~= 'none'
    or s.position == 'absolute'
    or s.position == 'fixed'
    or s.display == 'inline-block'
    or s.display == 'table'
    or s.display == 'table-cell'
    or s.display == 'flex'
    or s.display == 'inline-flex'
    or s.display == 'grid'
    or s.display == 'inline-grid'
    or s.display == 'masonry'
    or s.display == 'inline-masonry'
    or s.overflow == 'hidden'
    or s.overflow == 'auto'
    or s.overflow == 'scroll'
end

local layout_box

local function place_float(child, side, parent, parent_env, cx, ypos, content_h)
  measure_box(child, parent.w, {})
  local width = num(child.style, child.style.width, parent.w, true)
  if not width or width == 'auto' then
    local pref = preferred_box_content_width(child, parent.w, parent_env)
    local avail = parent.w
      - child.m.left
      - child.m.right
      - child.b.left
      - child.b.right
      - child.p.left
      - child.p.right
    child.w = math.max(0, math.min(pref, math.max(0, avail)))
  end
  local box_w = parent.w
  layout_box(child, 0, 0, box_w, content_h, parent_env, { measured = true })
  local ow = outer_w(child)
  local oh = outer_h(child)
  local fctx = parent_env.fctx
  local candidate = ypos
  local clear = child.style.clear
  if clear and clear ~= 'none' then
    local target = clear_target(fctx, clear)
    if target and target > candidate then
      candidate = target
    end
  end
  local left_limit, right_limit, placed_x = cx, cx + box_w, nil
  for _ = 1, MAX_FLOAT_STEPS do
    left_limit = cx
    right_limit = cx + box_w
    local blocked = false
    local next_y = nil
    for _, fl in ipairs(fctx.floats) do
      if fl.bottom > candidate and fl.top < candidate + oh then
        blocked = true
        if fl.side == 'left' then
          left_limit = math.max(left_limit, fl.right)
        else
          right_limit = math.min(right_limit, fl.left)
        end
        if not next_y or fl.bottom < next_y then
          next_y = fl.bottom
        end
      end
    end
    if ow <= right_limit - left_limit + 0.001 then
      if side == 'left' then
        placed_x = left_limit
      else
        placed_x = right_limit - ow
      end
      break
    end
    if blocked and next_y and next_y > candidate then
      candidate = next_y
    else
      if side == 'left' then
        placed_x = left_limit
      else
        placed_x = right_limit - ow
      end
      break
    end
  end
  placed_x = placed_x or (side == 'left' and left_limit or right_limit - ow)
  local final_x = placed_x + child.m.left
  local final_y = candidate + child.m.top
  shift_box(child, final_x - child.x, final_y - child.y, true)
  if #fctx.floats < MAX_FLOATS then
    fctx.floats[#fctx.floats + 1] = {
      side = side,
      left = placed_x,
      top = candidate,
      right = placed_x + ow,
      bottom = candidate + oh,
    }
  else
    fctx.limited = true
  end
end

local function layout_positioned(box, box_env, env)
  for _, abs in ipairs(box.positioned or {}) do
    local as = abs.style
    local fixed = as.position == 'fixed' or env.fixed
    abs.fixed = fixed or nil
    local cb
    if as.position == 'fixed' then
      cb = { x = 0, y = 0, w = env.viewport_w, h = env.viewport_h }
    else
      cb = box_env.abs_cb or { x = 0, y = 0, w = env.viewport_w, h = env.viewport_h }
    end
    measure_box(abs, cb.w, {})
    local aw = num(as, as.width, cb.w, true)
    local left = num(as, as.left, cb.w, true)
    local right = num(as, as.right, cb.w, true)
    if aw == nil or aw == 'auto' then
      local content_w
      if type(left) == 'number' and type(right) == 'number' then
        content_w = cb.w
          - left
          - right
          - abs.m.left
          - abs.m.right
          - abs.b.left
          - abs.b.right
          - abs.p.left
          - abs.p.right
      else
        local pref = preferred_box_content_width(abs, cb.w, env)
        local avail = cb.w
          - (type(left) == 'number' and left or 0)
          - (type(right) == 'number' and right or 0)
          - abs.m.left
          - abs.m.right
          - abs.b.left
          - abs.b.right
          - abs.p.left
          - abs.p.right
        content_w = math.max(0, math.min(pref, math.max(0, avail)))
      end
      abs.w = math.max(0, content_w)
    end
    local top = num(as, as.top, cb.h, true)
    local bottom = num(as, as.bottom, cb.h, true)
    local abs_env = {
      fonts = env.fonts,
      fctx = { floats = {} },
      viewport_w = env.viewport_w,
      viewport_h = env.viewport_h,
      abs_cb = cb,
      text_scale = env.text_scale or 1,
      fixed = fixed,
    }
    layout_box(abs, 0, 0, cb.w, cb.h, abs_env, { measured = true })
    local ow = outer_w(abs)
    local oh = outer_h(abs)
    local ax, ay
    if type(left) == 'number' then
      ax = cb.x + left + abs.m.left
    elseif type(right) == 'number' then
      ax = cb.x + cb.w - right - ow + abs.m.left
    elseif abs.static_x then
      ax = abs.static_x
    else
      ax = cb.x + abs.m.left
    end
    if type(top) == 'number' then
      ay = cb.y + top + abs.m.top
    elseif type(bottom) == 'number' then
      ay = cb.y + cb.h - bottom - oh + abs.m.top
    elseif abs.static_y then
      ay = abs.static_y
    else
      ay = cb.y + abs.m.top
    end
    shift_box(abs, ax - abs.x, ay - abs.y, true)
  end
end

local function table_spacing(box, cb_w)
  local raw = tostring(box.style.border_spacing or '0')
  local first = raw:match('^%s*(%S+)') or '0'
  local v = num(box.style, first, cb_w, false)
  return type(v) == 'number' and v or 0
end

local function layout_table_box(box, cx, cy, cb_w, cb_h, child_env, env, content_h)
  local s = box.style
  local rows, anon = {}, nil
  local function add_row_cells(row, container)
    for _, cc in ipairs(container.children or {}) do
      if (cc.kind == 'element' or cc.kind == 'pseudo') and cc.style then
        local ccs = cc.style
        if ccs.position == 'static' and ccs.float == 'none' then
          if ccs.display == 'table-cell' then
            row.cells[#row.cells + 1] = { box = cc, cell = true }
          elseif ccs.display ~= 'table-row' then
            row.cells[#row.cells + 1] = { box = cc, cell = false }
          end
        end
      end
    end
  end
  for _, child in ipairs(box.children or {}) do
    if (child.kind == 'element' or child.kind == 'pseudo') and child.style then
      local cs = child.style
      if cs.position == 'absolute' or cs.position == 'fixed' then
        if #box.positioned < MAX_POSITIONED then
          box.positioned[#box.positioned + 1] = child
        else
          box.limited = true
        end
      elseif cs.float == 'none' then
        local d = cs.display
        if d == 'table-row' then
          local row = { cells = {} }
          add_row_cells(row, child)
          rows[#rows + 1] = row
          anon = nil
        elseif d == 'table-row-group' or d == 'table-header-group' or d == 'table-footer-group' then
          for _, rc in ipairs(child.children or {}) do
            if (rc.kind == 'element' or rc.kind == 'pseudo') and rc.style then
              local rcs = rc.style
              if rcs.position == 'static' and rcs.float == 'none' then
                if rcs.display == 'table-row' then
                  local row = { cells = {} }
                  add_row_cells(row, rc)
                  rows[#rows + 1] = row
                  anon = nil
                elseif rcs.display == 'table-cell' then
                  if not anon then
                    anon = { cells = {} }
                    rows[#rows + 1] = anon
                  end
                  anon.cells[#anon.cells + 1] = { box = rc, cell = true }
                end
              end
            end
          end
        elseif not Inline.is_inline(child) then
          if not anon then
            anon = { cells = {} }
            rows[#rows + 1] = anon
          end
          anon.cells[#anon.cells + 1] = { box = child, cell = d == 'table-cell' }
        end
      end
    end
  end
  local spacing = table_spacing(box, cb_w)
  local table_avail = cb_w or 0
  if #rows == 0 then
    if content_h then
      box.h = content_h
    else
      local pref = preferred_box_content_width(box, table_avail, env)
      if box.w <= 0 then
        box.w = pref
      end
      box.h = 0
    end
    return
  end
  local cur_y = cy
  local max_row_w = 0
  for _, row in ipairs(rows) do
    local x = cx + spacing
    local row_h = 0
    for _, entry in ipairs(row.cells) do
      local b = entry.box
      local cs = b.style
      if entry.cell then
        measure_box(b, table_avail, {})
        local bw = num(cs, cs.width, table_avail, true)
        if not bw or bw == 'auto' then
          b.w = preferred_box_content_width(b, table_avail, env)
        end
        local min_w = num(cs, cs.min_width, table_avail, true)
        local max_w = num(cs, cs.max_width, table_avail, true)
        if type(max_w) == 'number' and b.w > max_w then
          b.w = max_w
        end
        if type(min_w) == 'number' and b.w < min_w then
          b.w = min_w
        end
        entry.width = border_w(b)
        layout_box(b, x, cur_y, table_avail, cb_h, child_env, { measured = true })
        local nh = border_h(b)
        entry.natural_h = nh
        if nh > row_h then
          row_h = nh
        end
      else
        measure_box(b, table_avail, { block_flow = true })
        local bw = num(cs, cs.width, table_avail, true)
        if not bw or bw == 'auto' then
          local pref = preferred_box_content_width(b, table_avail, env)
          b.w = math.max(0, pref)
        end
        entry.width = border_w(b) + b.m.left + b.m.right
        layout_box(b, x, cur_y, table_avail, cb_h, child_env, { measured = true })
        local nh = border_h(b)
        entry.natural_h = nh
        if nh > row_h then
          row_h = nh
        end
      end
      entry.x = x
      x = x + entry.width + spacing
    end
    local row_w = x - cx
    if row_w > max_row_w then
      max_row_w = row_w
    end
    for _, entry in ipairs(row.cells) do
      if entry.cell then
        local b = entry.box
        local inner_pb = b.p.top + b.p.bottom + b.b.top + b.b.bottom
        local stretch = math.max(0, row_h - inner_pb)
        if stretch > b.h then
          b.h = stretch
        end
      end
    end
    cur_y = cur_y + row_h + spacing
  end
  box.w = max_row_w
  local table_width = num(s, s.width, cb_w, true)
  if type(table_width) == 'number' and table_width > box.w then
    box.w = table_width
  end
  local h = cur_y - cy - spacing
  if content_h then
    box.h = content_h
  else
    box.h = math.max(0, h)
  end
end

local box_count = 0

local flex_api = {
  measure = function(child, cb_w, opts)
    return measure_box(child, cb_w, opts)
  end,
  layout = function(child, x, y, cb_w, cb_h, env, opts)
    return layout_box(child, x, y, cb_w, cb_h, env, opts)
  end,
  preferred_width = function(child, cb_w, env)
    return preferred_box_content_width(child, cb_w, env)
  end,
  shift = shift_box,
  outer_w = outer_w,
  outer_h = outer_h,
  border_w = border_w,
  border_h = border_h,
  new_box = new_box,
}

local function copy_style(style)
  local out = {}
  for k, v in pairs(style) do
    if type(v) == 'table' then
      local t = {}
      for k2, v2 in pairs(v) do
        t[k2] = v2
      end
      out[k] = t
    else
      out[k] = v
    end
  end
  for _, side in ipairs(SIDES) do
    out['margin_' .. side] = '0'
    out['padding_' .. side] = '0'
    if out.border and out.border[side] then
      out.border[side] = { width = '0', style = 'none', color = 'currentcolor' }
    end
  end
  out.display = 'block'
  out.position = 'static'
  out.float = 'none'
  out.width = 'auto'
  out.height = 'auto'
  out.min_width = 'auto'
  out.max_width = 'none'
  out.min_height = 'auto'
  out.max_height = 'none'
  return out
end

local function flow_items(box, cx, cy)
  local items = {}
  for _, child in ipairs(box.children or {}) do
    if child.kind == 'text' then
      if text_has_content(child.text) then
        local st = copy_style(child.style or box.style)
        local wrapper = new_box(nil, st, 'element')
        child.style = st
        wrapper.children[1] = child
        items[#items + 1] = wrapper
      end
    elseif (child.kind == 'element' or child.kind == 'pseudo') and child.style then
      local cs = child.style
      if cs.position == 'absolute' or cs.position == 'fixed' then
        measure_box(child, box.w, {})
        child.static_x = cx + child.m.left
        child.static_y = cy + child.m.top
        if #box.positioned < MAX_POSITIONED then
          box.positioned[#box.positioned + 1] = child
        else
          box.limited = true
        end
      else
        items[#items + 1] = child
      end
    end
  end
  return items
end

layout_box = function(box, x, y, cb_w, cb_h, env, opts)
  opts = opts or {}
  box_count = box_count + 1
  if box_count % 128 == 0 then
    Async.checkpoint()
  end
  if not opts.measured then
    measure_box(box, cb_w, opts)
  end
  local s = box.style
  box.x, box.y = x, y
  box.laid = true
  if s.position == 'fixed' or env.fixed then
    box.fixed = true
  end
  local new_bfc = establishes_bfc(box, opts)
  local fctx = new_bfc and { floats = {} } or env.fctx
  local child_env = {
    fonts = env.fonts,
    fctx = fctx,
    viewport_w = env.viewport_w,
    viewport_h = env.viewport_h,
    abs_cb = env.abs_cb,
    text_scale = env.text_scale or 1,
    fixed = box.fixed == true,
  }
  local own_cb
  if s.position ~= 'static' then
    own_cb = { x = box.x + box.b.left, y = box.y + box.b.top, w = box.w + box.p.left + box.p.right, h = 0 }
    child_env.abs_cb = own_cb
  end
  local cx = content_x(box)
  local cy = content_y(box)
  local height = num(s, s.height, cb_h, true)
  local content_h = (type(height) == 'number') and math.max(0, height) or nil
  box.h = content_h or 0
  local flow_edge = cy
  local pending = zero_set()
  local first_block = true
  local has_content = false
  local ypos = cy
  local inline_items = {}
  local function flush_inline()
    if #inline_items == 0 then
      return
    end
    local items = inline_items
    inline_items = {}
    local start_y
    if has_content then
      start_y = flow_edge + set_value(pending)
    else
      start_y = cy
    end
    local before = #box.lines
    local new_y = Inline.layout(box, items, cx, box.w, fctx, env.fonts, start_y, env.text_scale or 1)
    if #box.lines > before then
      ypos = new_y
      flow_edge = ypos
      has_content = true
      first_block = false
      pending = zero_set()
    end
  end
  local collapse_top_inside = not new_bfc and box.p.top == 0 and box.b.top == 0
  local collapse_bottom_inside = not new_bfc and box.p.bottom == 0 and box.b.bottom == 0 and content_h == nil
  local did_table = false
  local display = s.display
  local rows_masonry = tostring(s.grid_template_rows or ''):lower():find('masonry', 1, true) ~= nil
    or tostring(s.grid_template_columns or ''):lower():find('masonry', 1, true) ~= nil
  local is_flex = display == 'flex' or display == 'inline-flex'
  local is_masonry = display == 'masonry'
    or display == 'inline-masonry'
    or ((display == 'grid' or display == 'inline-grid') and rows_masonry)
  local is_grid = (display == 'grid' or display == 'inline-grid') and not is_masonry
  if display == 'table' then
    layout_table_box(box, cx, cy, cb_w, cb_h, child_env, env, content_h)
    did_table = true
    has_content = box.h > 0
    flow_edge = cy + box.h
    ypos = flow_edge
  elseif is_flex or is_grid or is_masonry then
    local items = flow_items(box, cx, cy)
    local used_h
    if is_flex then
      used_h = Flex.layout(flex_api, box, cx, cy, box.w, cb_h, child_env, env, content_h, items)
    elseif is_masonry then
      used_h = Grid.masonry(flex_api, box, cx, cy, box.w, cb_h, child_env, env, content_h, items)
    else
      used_h = Grid.layout(flex_api, box, cx, cy, box.w, cb_h, child_env, env, content_h, items)
    end
    box.h = content_h or math.max(0, used_h or 0)
    did_table = true
    has_content = box.h > 0
    flow_edge = cy + box.h
    ypos = flow_edge
  else
    for _, child in ipairs(box.children or {}) do
      if child.kind == 'text' then
        if child.style and #inline_items < MAX_ITEMS then
          inline_items[#inline_items + 1] =
            { kind = 'text', text = child.text or '', style = child.style, link = box.link }
        elseif child.style then
          box.limited = true
        end
      elseif Inline.is_inline(child) then
        Inline.collect(child, nil, inline_items)
      else
        flush_inline()
        local cs = child.style
        if cs then
          if cs.position == 'absolute' or cs.position == 'fixed' then
            measure_box(child, box.w, {})
            child.static_x = cx + child.m.left
            child.static_y = flow_edge + set_value(pending) + child.m.top
            if #box.positioned < MAX_POSITIONED then
              box.positioned[#box.positioned + 1] = child
            else
              box.limited = true
            end
          elseif cs.float == 'left' or cs.float == 'right' then
            local float_y = flow_edge + set_value(pending)
            place_float(child, cs.float, box, child_env, cx, float_y, content_h)
          else
            measure_box(child, box.w, { block_flow = true })
            local info = margin_info(child, box.w, child_content_height(box, cb_h))
            if info.empty then
              local combined = combine_set(pending, info.top)
              local empty_y = flow_edge + set_value(combined)
              layout_box(child, cx + child.m.left, empty_y, box.w, content_h, child_env, { measured = true })
              pending = combined
            else
              local child_border_top
              local child_clear = cs.clear
              if
                collapse_top_inside
                and first_block
                and not has_content
                and not (child_clear and child_clear ~= 'none')
              then
                child_border_top = cy
              else
                local combined = combine_set(pending, info.top)
                local hypo = flow_edge + set_value(combined)
                local clear = cs.clear
                if clear and clear ~= 'none' then
                  local target = clear_target(fctx, clear)
                  if target and target > hypo then
                    hypo = target
                  end
                end
                child_border_top = hypo
              end
              local child_x = cx + child.m.left
              layout_box(child, child_x, child_border_top, box.w, content_h, child_env, { measured = true })
              flow_edge = child_border_top + border_h(child)
              ypos = flow_edge
              pending = info.bottom
              has_content = true
              first_block = false
            end
          end
        end
      end
    end
    flush_inline()
  end
  if not did_table then
    if content_h then
      box.h = content_h
    else
      local auto_h = 0
      if has_content then
        local bottom_edge = flow_edge
        if not collapse_bottom_inside then
          bottom_edge = bottom_edge + set_value(pending)
        end
        auto_h = bottom_edge - cy
      end
      if new_bfc then
        for _, fl in ipairs(fctx.floats) do
          local h = fl.bottom - cy
          if h > auto_h then
            auto_h = h
          end
        end
      end
      if ypos - cy > auto_h then
        auto_h = ypos - cy
      end
      box.h = math.max(0, auto_h)
    end
  end
  local max_h = num(s, s.max_height, cb_h, true)
  if type(max_h) == 'number' and box.h > max_h then
    box.h = max_h
  end
  local min_h = num(s, s.min_height, cb_h, true)
  if type(min_h) == 'number' and box.h < min_h then
    box.h = min_h
  end
  if own_cb then
    own_cb.h = box.h + box.p.top + box.p.bottom
  end
  layout_positioned(box, child_env, env)
  if s.position == 'relative' then
    local dx, dy = 0, 0
    local left = num(s, s.left, cb_w, true)
    local right = num(s, s.right, cb_w, true)
    local top = num(s, s.top, cb_h, true)
    local bottom = num(s, s.bottom, cb_h, true)
    if type(left) == 'number' then
      dx = left
    elseif type(right) == 'number' then
      dx = -right
    end
    if type(top) == 'number' then
      dy = top
    elseif type(bottom) == 'number' then
      dy = -bottom
    end
    if dx ~= 0 or dy ~= 0 then
      shift_box(box, dx, dy)
    end
  end
  return box
end

local function find_tag(box, tag)
  if box.node and box.node.tag == tag then
    return box
  end
  for _, c in ipairs(box.children or {}) do
    local hit = find_tag(c, tag)
    if hit then
      return hit
    end
  end
  return nil
end

local function text_content(node)
  local parts = {}
  for _, c in ipairs(node.children or {}) do
    if c.type == 'text' then
      parts[#parts + 1] = c.data or ''
    end
  end
  return table.concat(parts)
end

function Box.build(doc, fonts, width, height, text_scale, opts)
  local styles, pseudos = Style.compute_tree(doc, {
    width = width,
    height = height,
    stylesheets = opts and opts.stylesheets,
  })
  local counter = { n = 0 }
  local root = build_boxes(doc, styles, pseudos, doc.base, counter, nil)
  local html_box = find_tag(root, 'html')
  if not html_box then
    html_box = root
  end
  local env = {
    fonts = fonts,
    fctx = { floats = {} },
    viewport_w = width,
    viewport_h = height,
    text_scale = text_scale or 1,
  }
  measure_box(html_box, width, { block_flow = true })
  layout_box(html_box, 0, 0, width, height, env, { measured = true, bfc = true })
  local max_x, box_max_x, max_y = width, width, 0
  local limited = counter.limited == true or env.limited == true or env.fctx.limited == true
  local function scan(box)
    if box.limited then
      limited = true
    end
    if not box.laid then
      return
    end
    local box_right = box.x + border_w(box) + (box.m.right or 0)
    local right = box_right
    local bottom = box.y + border_h(box) + (box.m.bottom or 0)
    if box_right > box_max_x then
      box_max_x = box_right
    end
    for _, line in ipairs(box.lines or {}) do
      if line.x + line.w > right then
        right = line.x + line.w
      end
      if line.y + line.h > bottom then
        bottom = line.y + line.h
      end
    end
    if right > max_x then
      max_x = right
    end
    if bottom > max_y then
      max_y = bottom
    end
    for _, c in ipairs(box.children or {}) do
      scan(c)
    end
    for _, c in ipairs(box.positioned or {}) do
      scan(c)
    end
  end
  scan(html_box)
  local title_node
  local function find_title(node)
    if node.type == 'element' and node.tag == 'title' then
      title_node = node
      return
    end
    for _, c in ipairs(node.children or {}) do
      find_title(c)
    end
  end
  find_title(doc)
  local title = title_node and text_content(title_node) or ''
  return {
    rich = true,
    html = html_box,
    width = width,
    height = height,
    max_x = max_x,
    box_max_x = box_max_x,
    max_y = max_y,
    title = Style.trim(title:gsub('%s+', ' ')),
    limited = limited,
  }
end

return Box
