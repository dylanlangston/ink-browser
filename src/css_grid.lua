local Values = dofile('src/css_values.lua')

local Grid = {}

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

local function split_tokens(s)
  local out, cur, depth, quote, i, n = {}, {}, 0, nil, 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if quote then
      cur[#cur + 1] = c
      if c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
      cur[#cur + 1] = c
    elseif c == '(' then
      depth = depth + 1
      cur[#cur + 1] = c
    elseif c == ')' then
      depth = depth - 1
      cur[#cur + 1] = c
    elseif depth == 0 and c:match('%s') then
      if #cur > 0 then
        out[#out + 1] = table.concat(cur)
        cur = {}
      end
    else
      cur[#cur + 1] = c
    end
    i = i + 1
  end
  if #cur > 0 then
    out[#out + 1] = table.concat(cur)
  end
  return out
end

local function top_comma(s)
  local depth = 0
  for i = 1, #s do
    local c = s:sub(i, i)
    if c == '(' then
      depth = depth + 1
    elseif c == ')' then
      depth = depth - 1
    elseif c == ',' and depth == 0 then
      return i
    end
  end
  return nil
end

local function expand_tokens(tokens, depth)
  if depth > 3 then
    return tokens
  end
  local out = {}
  for _, tok in ipairs(tokens) do
    if #out >= 24 then
      break
    end
    local inner = tok:match('^repeat%((.*)%)$')
    if inner then
      local comma = top_comma(inner)
      local count = comma and tonumber(trim(inner:sub(1, comma - 1)))
      local rest = comma and inner:sub(comma + 1) or nil
      if count and rest and count >= 1 then
        local sub = expand_tokens(split_tokens(rest), depth + 1)
        for _ = 1, math.min(16, math.floor(count)) do
          for _, item in ipairs(sub) do
            if #out < 24 then
              out[#out + 1] = item
            end
          end
        end
      end
    else
      out[#out + 1] = tok
    end
  end
  return out
end

local function track_token_ok(tok)
  return tok ~= '' and #tok <= 128 and tok:match('^[%w%._%-%(%)%s%%,%%%*%+]+$') ~= nil
end

local function parse_track_tokens(style, raw)
  if not raw or raw == '' or raw == 'none' then
    return nil
  end
  raw = trim(raw):lower()
  if raw == 'masonry' then
    return { masonry = true }
  end
  local tokens = expand_tokens(split_tokens(raw), 0)
  for _, tok in ipairs(tokens) do
    if not track_token_ok(tok) then
      return nil
    end
  end
  return tokens
end

local function track_widths(style, tokens, available, gap)
  if not tokens or #tokens == 0 then
    return { available }
  end
  if tokens.masonry then
    return { available }
  end
  local tracks = {}
  local fixed, fr_total, auto_count = 0, 0, 0
  for _, tok in ipairs(tokens) do
    local fr = tonumber(tok:match('^([%d%.]+)fr$') or '')
    if not fr then
      local minmax = tok:match('^minmax%((.*)%)$')
      if minmax then
        local comma = top_comma(minmax)
        if comma then
          tok = trim(minmax:sub(comma + 1)):lower()
          fr = tonumber(tok:match('^([%d%.]+)fr$') or '')
        end
      end
    end
    if fr then
      tracks[#tracks + 1] = { kind = 'fr', value = fr }
      fr_total = fr_total + fr
    elseif tok == 'auto' or tok == 'min-content' or tok == 'max-content' or tok:match('^fit%-content') then
      tracks[#tracks + 1] = { kind = 'auto' }
      auto_count = auto_count + 1
    else
      local length = Values.compute_length(tok, style.font_size, style.font_size, available, false)
      if type(length) == 'number' then
        tracks[#tracks + 1] = { kind = 'fixed', value = length }
        fixed = fixed + length
      else
        tracks[#tracks + 1] = { kind = 'auto' }
        auto_count = auto_count + 1
      end
    end
  end
  local usable = math.max(0, available - gap * math.max(0, #tracks - 1))
  local remaining = math.max(0, usable - fixed)
  local fr_unit = fr_total > 0 and remaining / fr_total or 0
  local auto_unit = (fr_total == 0 and auto_count > 0) and remaining / auto_count or 0
  local out = {}
  for i, track in ipairs(tracks) do
    local w = 0
    if track.kind == 'fixed' then
      w = track.value
    elseif track.kind == 'fr' then
      w = fr_total > 0 and remaining * track.value / fr_total or 0
    else
      w = fr_total > 0 and 0 or auto_unit
    end
    out[i] = math.max(0, w)
  end
  return out
end

local function gap_values(style, base)
  local rg = num(style, style.row_gap, base, false)
  local cg = num(style, style.column_gap, base, false)
  return type(rg) == 'number' and rg or 0, type(cg) == 'number' and cg or 0
end

local function parse_placement(raw)
  if not raw or raw == '' or raw == 'auto' then
    return nil
  end
  raw = trim(raw):lower()
  local function one(v)
    v = trim(v)
    local span = v:match('^span%s+(%d+)$')
    if span then
      return { span = math.max(1, math.min(16, tonumber(span))) }
    end
    local n = tonumber(v)
    if n and n > 0 and n == math.floor(n) then
      return { line = math.min(64, n) }
    end
    return nil
  end
  local before, after = raw:match('^([^/]+)/(.+)$')
  if before then
    local a, b = one(before), one(after)
    if a and b then
      if a.span then
        return { span = a.span }
      end
      if b.span then
        return { start = a.line, span = b.span }
      end
      if b.line then
        return { start = a.line, span = math.max(1, math.min(16, b.line - a.line)) }
      end
      return { start = a.line, span = 1 }
    elseif a then
      return a.span and { span = a.span } or { start = a.line, span = 1 }
    elseif b then
      return b.span and { span = b.span } or { start = b.line, span = 1 }
    end
    return nil
  end
  local single = one(raw)
  if single then
    return single.span and { span = single.span } or { start = single.line, span = 1 }
  end
  return nil
end

local function item_edges_v(child)
  return child.m.top + child.m.bottom + child.p.top + child.p.bottom + child.b.top + child.b.bottom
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

local function cell_fits(occupied, row, col, rs, cs, cols)
  if col < 1 or col + cs - 1 > cols then
    return false
  end
  for r = row, row + rs - 1 do
    for c = col, col + cs - 1 do
      if occupied[r * 128 + c] then
        return false
      end
    end
  end
  return true
end

local function occupy(occupied, row, col, rs, cs)
  for r = row, row + rs - 1 do
    for c = col, col + cs - 1 do
      occupied[r * 128 + c] = true
    end
  end
end

local function find_slot(occupied, cols, col_place, row_place, rs, cs)
  local start_col = col_place and col_place.start or nil
  local start_row = row_place and row_place.start or nil
  local max_row = 64
  if start_row and start_col then
    return start_row, start_col
  elseif start_col then
    for row = 1, max_row do
      if cell_fits(occupied, row, start_col, rs, cs, cols) then
        return row, start_col
      end
    end
  elseif start_row then
    for col = 1, cols - cs + 1 do
      if cell_fits(occupied, start_row, col, rs, cs, cols) then
        return start_row, col
      end
    end
  else
    for row = 1, max_row do
      for col = 1, cols - cs + 1 do
        if cell_fits(occupied, row, col, rs, cs, cols) then
          return row, col
        end
      end
    end
  end
  return nil, nil
end

function Grid.layout(api, box, cx, cy, cb_w, cb_h, child_env, env, content_h, items)
  local s = box.style
  local item_styles = {}
  for _, child in ipairs(items) do
    api.measure(child, cb_w, {})
    item_styles[#item_styles + 1] = child
  end
  local row_gap, column_gap = gap_values(s, cb_w)
  local template = parse_track_tokens(s, s.grid_template_columns)
  local row_tokens = parse_track_tokens(s, s.grid_template_rows)
  local columns = parse_placement(s.grid_column)
  local rows = parse_placement(s.grid_row)
  local placements = {}
  local max_cols = template and #template or 1
  for i, child in ipairs(item_styles) do
    local cs = child.style
    local cp = parse_placement(cs.grid_column) or columns
    local rp = parse_placement(cs.grid_row) or rows
    local span_c = cp and cp.span or 1
    local span_r = rp and rp.span or 1
    placements[i] = { box = child, col = cp, row = rp, span_c = span_c, span_r = span_r }
    if cp and cp.start then
      max_cols = math.max(max_cols, cp.start + span_c - 1)
    end
  end
  max_cols = math.max(1, math.min(16, max_cols))
  local col_tokens = {}
  if template then
    for _, t in ipairs(template) do
      col_tokens[#col_tokens + 1] = t
    end
  end
  while #col_tokens < max_cols do
    col_tokens[#col_tokens + 1] = 'auto'
  end
  local col_widths = track_widths(s, col_tokens, cb_w, column_gap)
  local cols = #col_widths
  local occupied = {}
  local max_row = 1
  for _, p in ipairs(placements) do
    local r, c = find_slot(occupied, cols, p.col, p.row, p.span_r, p.span_c)
    if not r then
      r, c = 1, 1
    end
    p.row_start, p.col_start = r, c
    occupy(occupied, r, c, p.span_r, p.span_c)
    if r + p.span_r - 1 > max_row then
      max_row = r + p.span_r - 1
    end
  end
  local row_heights = {}
  for r = 1, max_row do
    row_heights[r] = 0
  end
  for ri = 1, max_row do
    local token = row_tokens and row_tokens[ri]
    if token and not row_tokens.masonry then
      local h = Values.compute_length(token, s.font_size, s.font_size, cb_h or 0, false)
      if type(h) == 'number' and h > 0 then
        row_heights[ri] = h
      end
    end
  end
  local function cell_width(c, cs)
    local w = 0
    for i = c, c + cs - 1 do
      w = w + (col_widths[i] or 0)
    end
    return w + column_gap * math.max(0, cs - 1)
  end
  local function cell_y(r)
    local y = cy
    for i = 1, r - 1 do
      y = y + (row_heights[i] or 0) + row_gap
    end
    return y
  end
  local function cell_x(c)
    local x = cx
    for i = 1, c - 1 do
      x = x + (col_widths[i] or 0) + column_gap
    end
    return x
  end
  for _, p in ipairs(placements) do
    local child = p.box
    local cw = cell_width(p.col_start, p.span_c)
    local content_w = math.max(
      0,
      cw - child.m.left - child.m.right - child.p.left - child.p.right - child.b.left - child.b.right
    )
    local total = math.max(0, content_w) + child.p.left + child.p.right + child.b.left + child.b.right
    api.measure(child, cb_w, { force_w = total })
    api.layout(child, child.m.left, child.m.top, cb_w, cb_h, child_env, { measured = true })
    local outer_h = api.outer_h(child)
    if p.span_r == 1 then
      if outer_h > row_heights[p.row_start] then
        row_heights[p.row_start] = outer_h
      end
    else
      local rows_sum = row_gap * (p.span_r - 1)
      for r = p.row_start, p.row_start + p.span_r - 1 do
        rows_sum = rows_sum + (row_heights[r] or 0)
      end
      if rows_sum < outer_h then
        row_heights[p.row_start + p.span_r - 1] = (row_heights[p.row_start + p.span_r - 1] or 0)
          + (outer_h - rows_sum)
      end
    end
  end
  for _, p in ipairs(placements) do
    local child = p.box
    local cw = cell_width(p.col_start, p.span_c)
    local ch = 0
    for r = p.row_start, p.row_start + p.span_r - 1 do
      ch = ch + (row_heights[r] or 0)
    end
    ch = ch + row_gap * math.max(0, p.span_r - 1)
    local align_items = s.align_items == 'auto' and 'stretch' or (s.align_items or 'stretch')
    local align = child.style.align_self
    if not align or align == 'auto' then
      align = align_items
    end
    local outer_h = api.outer_h(child)
    if align == 'stretch' and (child.style.height == nil or child.style.height == 'auto') then
      local inner = math.max(0, ch - item_edges_v(child))
      if inner > child.h then
        child.h = inner
      end
      outer_h = ch
    end
    local y_off = align_offset(align, ch - outer_h)
    local target_x = cell_x(p.col_start) + child.m.left
    local target_y = cell_y(p.row_start) + y_off + child.m.top
    api.shift(child, target_x - child.x, target_y - child.y)
  end
  local total_h = 0
  for r = 1, max_row do
    total_h = total_h + (row_heights[r] or 0)
  end
  total_h = total_h + row_gap * math.max(0, max_row - 1)
  return math.max(0, total_h)
end

function Grid.masonry(api, box, cx, cy, cb_w, cb_h, child_env, env, content_h, items)
  local s = box.style
  local row_gap, column_gap = gap_values(s, cb_w)
  local template = parse_track_tokens(s, s.grid_template_columns)
  local columns
  if template and not template.masonry then
    columns = track_widths(s, template, cb_w, column_gap)
  else
    local count = 2
    local widths = {}
    local w = math.max(0, (cb_w - column_gap * (count - 1)) / count)
    for i = 1, count do
      widths[i] = w
    end
    columns = widths
  end
  local count = math.max(1, #columns)
  local col_x, col_y, col_heights = {}, {}, {}
  local x = cx
  for i = 1, count do
    col_x[i] = x
    col_y[i] = cy
    col_heights[i] = 0
    x = x + (columns[i] or 0) + column_gap
  end
  local metas = {}
  for i, child in ipairs(items) do
    api.measure(child, cb_w, {})
    metas[#metas + 1] = { box = child, idx = i, order = tonumber(child.style.order) or 0 }
  end
  table.sort(metas, function(a, b)
    if a.order ~= b.order then
      return a.order < b.order
    end
    return a.idx < b.idx
  end)
  for _, m in ipairs(metas) do
    local best = 1
    for i = 2, count do
      if col_heights[i] < col_heights[best] then
        best = i
      end
    end
    local child = m.box
    local w = columns[best] or 0
    local content_w = math.max(
      0,
      w - child.m.left - child.m.right - child.p.left - child.p.right - child.b.left - child.b.right
    )
    local total = content_w + child.p.left + child.p.right + child.b.left + child.b.right
    api.measure(child, cb_w, { force_w = total })
    api.layout(child, child.m.left, child.m.top, cb_w, cb_h, child_env, { measured = true })
    local target_x = col_x[best] + child.m.left
    local target_y = col_y[best] + child.m.top
    api.shift(child, target_x - child.x, target_y - child.y)
    local h = api.outer_h(child)
    col_y[best] = col_y[best] + h + row_gap
    col_heights[best] = col_heights[best] + h + row_gap
  end
  local max_h = 0
  for i = 1, count do
    local h = col_heights[i] - (col_heights[i] > 0 and row_gap or 0)
    if h > max_h then
      max_h = h
    end
  end
  return math.max(0, max_h)
end

return Grid
