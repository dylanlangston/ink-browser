local Values = dofile('src/css_values.lua')

local Flex = {}

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function num(style, raw, base, allow_auto)
  if raw == nil or raw == '' or raw == 'normal' then
    return nil
  end
  if raw == 'auto' then
    return allow_auto and 'auto' or nil
  end
  local v = Values.compute_length(raw, style.font_size, style.font_size, base, allow_auto)
  if v == 'auto' then
    return 'auto'
  end
  return v
end

local function gap_pair(style, base)
  local rg = num(style, style.row_gap, base, false)
  local cg = num(style, style.column_gap, base, false)
  return type(rg) == 'number' and rg or 0, type(cg) == 'number' and cg or 0
end

local function item_edges(child)
  return child.m.left + child.m.right + child.p.left + child.p.right + child.b.left + child.b.right
end

local function item_edges_v(child)
  return child.m.top + child.m.bottom + child.p.top + child.p.bottom + child.b.top + child.b.bottom
end

local function measure_item(api, child, cb_w)
  api.measure(child, cb_w, {})
  local cs = child.style
  return cs, child
end

local function preferred(api, child, cb_w, env)
  local ok, w = pcall(api.preferred_width, child, cb_w, env)
  if ok and type(w) == 'number' then
    return math.max(0, w)
  end
  return math.max(0, child.w or 0)
end

local function set_width(api, child, cb_w, content_w)
  local total = math.max(0, content_w) + child.p.left + child.p.right + child.b.left + child.b.right
  api.measure(child, cb_w, { force_w = total })
  return total
end

local function layout_item(api, child, cb_w, cb_h, child_env, content_w)
  local total = set_width(api, child, cb_w, content_w)
  api.layout(child, child.m.left, child.m.top, cb_w, cb_h, child_env, { measured = true })
  return total
end

local function align_offset(align, extra)
  if extra <= 0 then
    return 0
  end
  if align == 'center' then
    return extra / 2
  elseif align == 'flex-end' or align == 'end' then
    return extra
  end
  return 0
end

local function line_justify(style, leftover, count)
  local jc = style.justify_content or 'flex-start'
  if leftover <= 0 then
    jc = 'flex-start'
  end
  if jc == 'flex-end' or jc == 'end' then
    return leftover, 0
  elseif jc == 'center' then
    return leftover / 2, 0
  elseif jc == 'space-between' and count > 1 then
    return 0, leftover / (count - 1)
  elseif jc == 'space-around' and count > 0 then
    local gap = leftover / count
    return gap / 2, gap
  elseif jc == 'space-evenly' and count > 0 then
    local gap = leftover / (count + 1)
    return gap, gap
  end
  return 0, 0
end

local function prepare_metas(api, items, available_w, env, row, content_h)
  local metas = {}
  for i, child in ipairs(items) do
    local cs = measure_item(api, child, available_w)
    local basis_raw = cs.flex_basis
    local basis = nil
    if basis_raw and basis_raw ~= 'auto' and basis_raw ~= 'content' then
      local v = num(cs, basis_raw, available_w, false)
      if type(v) == 'number' then
        basis = v
      end
    end
    if type(basis) ~= 'number' then
      if row then
        local w = num(cs, cs.width, available_w, true)
        if type(w) == 'number' then
          basis = w
        end
      else
        local h = num(cs, cs.height, content_h, true)
        if type(h) == 'number' then
          basis = h
        end
      end
    end
    if type(basis) ~= 'number' then
      if row then
        basis = preferred(api, child, available_w, env)
      else
        basis = 0
      end
    end
    local edges = item_edges(child)
    local outer = basis + edges
    if row then
      outer = math.min(outer, math.max(0, available_w))
    end
    metas[#metas + 1] = {
      box = child,
      idx = i,
      order = tonumber(cs.order) or 0,
      grow = math.max(0, tonumber(cs.flex_grow) or 0),
      shrink = math.max(0, tonumber(cs.flex_shrink) or 1),
      basis = basis,
      edges = edges,
      outer_base = math.max(edges, outer),
    }
  end
  table.sort(metas, function(a, b)
    if a.order ~= b.order then
      return a.order < b.order
    end
    return a.idx < b.idx
  end)
  return metas
end

local function layout_flex_row(api, box, cx, cy, available_w, content_h, child_env, env, items)
  local s = box.style
  local metas = prepare_metas(api, items, available_w, env, true, content_h)
  if #metas == 0 then
    return 0
  end
  local reverse = s.flex_direction == 'row-reverse'
  local wrap = s.flex_wrap == 'wrap' or s.flex_wrap == 'wrap-reverse'
  local row_gap, column_gap = gap_pair(s, available_w)
  local main_gap = column_gap
  local lines, current, current_w = {}, {}, 0
  for _, m in ipairs(metas) do
    local needed = m.outer_base + (#current > 0 and main_gap or 0)
    if wrap and #current > 0 and current_w + needed > available_w + 0.01 then
      lines[#lines + 1] = current
      current, current_w = {}, 0
      needed = m.outer_base
    end
    current[#current + 1] = m
    current_w = current_w + needed
  end
  if #current > 0 then
    lines[#lines + 1] = current
  end
  local y_cursor = cy
  for li, line in ipairs(lines) do
    if reverse then
      local flipped = {}
      for i = #line, 1, -1 do
        flipped[#flipped + 1] = line[i]
      end
      line = flipped
      lines[li] = line
    end
    local sum_base, total_grow, total_shrink_weight = 0, 0, 0
    for _, m in ipairs(line) do
      sum_base = sum_base + m.outer_base
      total_grow = total_grow + m.grow
      total_shrink_weight = total_shrink_weight + m.shrink * math.max(1, m.basis)
    end
    local gaps = main_gap * math.max(0, #line - 1)
    local free = available_w - gaps - sum_base
    for _, m in ipairs(line) do
      local outer = m.outer_base
      if free > 0 and total_grow > 0 then
        outer = m.outer_base + free * m.grow / total_grow
      elseif free < 0 and total_shrink_weight > 0 and m.basis > 0 then
        outer = m.outer_base + free * (m.shrink * math.max(1, m.basis)) / total_shrink_weight
      end
      m.main_outer = math.max(m.edges, outer)
      m.content_main = math.max(0, m.main_outer - m.edges)
      layout_item(api, m.box, available_w, content_h, child_env, m.content_main)
      m.cross_outer = api.outer_h(m.box)
    end
    local line_cross = 0
    for _, m in ipairs(line) do
      if m.cross_outer > line_cross then
        line_cross = m.cross_outer
      end
    end
    local align_items = (s.align_items or 'stretch') == 'auto' and 'stretch' or (s.align_items or 'stretch')
    for _, m in ipairs(line) do
      local align = m.box.style.align_self
      if not align or align == 'auto' then
        align = align_items
      end
      local target_outer = m.cross_outer
      if align == 'stretch' and (m.box.style.height == nil or m.box.style.height == 'auto') then
        local want = math.max(0, line_cross - m.box.m.top - m.box.m.bottom)
        local inner = math.max(0, want - m.box.p.top - m.box.p.bottom - m.box.b.top - m.box.b.bottom)
        if inner > m.box.h then
          m.box.h = inner
        end
        target_outer = line_cross
      end
      m.cross_offset = align_offset(align, line_cross - target_outer)
    end
    local used = 0
    for _, m in ipairs(line) do
      used = used + m.main_outer
    end
    used = used + gaps
    local start_offset, gap_extra = line_justify(s, available_w - used, #line)
    local x_cursor = cx + start_offset
    for _, m in ipairs(line) do
      local border_x = x_cursor + m.box.m.left
      local border_y = y_cursor + m.cross_offset + m.box.m.top
      api.shift(m.box, border_x - m.box.x, border_y - m.box.y)
      x_cursor = x_cursor + m.main_outer + main_gap + gap_extra
    end
    y_cursor = y_cursor + line_cross + row_gap
  end
  local total = y_cursor - row_gap - cy
  return math.max(0, total)
end

local function layout_flex_column(api, box, cx, cy, available_w, content_h, child_env, env, items)
  local s = box.style
  local metas = prepare_metas(api, items, available_w, env, false, content_h)
  if #metas == 0 then
    return 0
  end
  local reverse = s.flex_direction == 'column-reverse'
  local row_gap = gap_pair(s, available_w)
  local align_items = (s.align_items or 'stretch') == 'auto' and 'stretch' or (s.align_items or 'stretch')
  if reverse then
    local flipped = {}
    for i = #metas, 1, -1 do
      flipped[#flipped + 1] = metas[i]
    end
    metas = flipped
  end
  local available_h = content_h
  local total_h, used_gap = 0, row_gap * math.max(0, #metas - 1)
  for _, m in ipairs(metas) do
    local cs = m.box.style
    local align = cs.align_self
    if not align or align == 'auto' then
      align = align_items
    end
    local w = num(cs, cs.width, available_w, true)
    local content_w
    if type(w) == 'number' then
      content_w = w
    elseif align == 'stretch' then
      content_w = math.max(0, available_w - item_edges(m.box))
    else
      content_w = math.min(available_w - item_edges(m.box), preferred(api, m.box, available_w, env))
    end
    m.content_w = math.max(0, content_w)
    layout_item(api, m.box, available_w, content_h, child_env, m.content_w)
    m.cross_outer = api.border_w(m.box) + m.box.m.left + m.box.m.right
    m.main_outer = api.outer_h(m.box)
    total_h = total_h + m.main_outer
  end
  total_h = total_h + used_gap
  local leftover = available_h and math.max(0, available_h - total_h) or 0
  local grow_total = 0
  for _, m in ipairs(metas) do
    grow_total = grow_total + m.grow
  end
  if leftover > 0 and grow_total > 0 then
    for _, m in ipairs(metas) do
      local add = leftover * m.grow / grow_total
      m.box.h = m.box.h + add
      m.main_outer = m.main_outer + add
    end
    leftover = 0
  end
  local start_offset, gap_extra = line_justify(s, leftover, #metas)
  local y_cursor = cy + start_offset
  for _, m in ipairs(metas) do
    local align = m.box.style.align_self
    if not align or align == 'auto' then
      align = align_items
    end
    local extra = math.max(0, available_w - m.cross_outer)
    local offset = align_offset(align == 'stretch' and 'flex-start' or align, extra)
    local border_x = cx + offset + m.box.m.left
    local border_y = y_cursor + m.box.m.top
    api.shift(m.box, border_x - m.box.x, border_y - m.box.y)
    y_cursor = y_cursor + m.main_outer + row_gap + gap_extra
  end
  return available_h or math.max(0, total_h)
end

function Flex.layout(api, box, cx, cy, cb_w, cb_h, child_env, env, content_h, items)
  items = items or {}
  if box.style.display == 'flex' or box.style.display == 'inline-flex' then
    local dir = box.style.flex_direction or 'row'
    if dir == 'column' or dir == 'column-reverse' then
      return layout_flex_column(api, box, cx, cy, cb_w, content_h, child_env, env, items)
    end
    return layout_flex_row(api, box, cx, cy, cb_w, content_h, child_env, env, items)
  end
  return nil
end

return Flex
