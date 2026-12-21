local Values = {}

local COLOR_NAMES = {
  black = 0x000000,
  silver = 0xc0c0c0,
  gray = 0x808080,
  grey = 0x808080,
  white = 0xffffff,
  maroon = 0x800000,
  red = 0xff0000,
  purple = 0x800080,
  fuchsia = 0xff00ff,
  magenta = 0xff00ff,
  green = 0x008000,
  lime = 0x00ff00,
  olive = 0x808000,
  yellow = 0xffff00,
  navy = 0x000080,
  blue = 0x0000ff,
  teal = 0x008080,
  aqua = 0x00ffff,
  cyan = 0x00ffff,
  orange = 0xffa500,
}

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end
Values.trim = trim

local function split_ws(s)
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

local function hue(p, q, t)
  if t < 0 then
    t = t + 1
  elseif t > 1 then
    t = t - 1
  end
  if t < 1 / 6 then
    return p + (q - p) * 6 * t
  elseif t < 1 / 2 then
    return q
  elseif t < 2 / 3 then
    return p + (q - p) * (2 / 3 - t) * 6
  end
  return p
end

local function parse_fn_color(fn, body)
  local parts = {}
  for part in body:gmatch('[^,]+') do
    parts[#parts + 1] = trim(part)
  end
  if #parts < 3 then
    parts = {}
    for tok in body:gmatch('%S+') do
      parts[#parts + 1] = tok
    end
  end
  if fn == 'rgb' or fn == 'rgba' then
    if #parts < 3 then
      return nil
    end
    local out = { a = 1 }
    for i = 1, 3 do
      local v = parts[i]
      local n = tonumber(v:match('^([+-]?%d*%.?%d+)%%?$'))
      if not n then
        return nil
      end
      if v:sub(-1) == '%' then
        n = n * 255 / 100
      end
      out[({ 'r', 'g', 'b' })[i]] = math.max(0, math.min(1, n / 255))
    end
    if #parts >= 4 then
      local a = parts[4]
      local n = tonumber(a:match('^([+-]?%d*%.?%d+)%%?$'))
      if not n then
        return nil
      end
      if a:sub(-1) == '%' then
        n = n / 100
      end
      out.a = math.max(0, math.min(1, n))
    end
    return out
  end
  if fn == 'hsl' or fn == 'hsla' then
    if #parts < 3 then
      return nil
    end
    local h = tonumber(parts[1]:match('^([+-]?%d*%.?%d+)'))
    local s = tonumber(parts[2]:match('^([+-]?%d*%.?%d+)%%$'))
    local l = tonumber(parts[3]:match('^([+-]?%d*%.?%d+)%%$'))
    if not (h and s and l) then
      return nil
    end
    local hh, ss, ll = h / 360, s / 100, l / 100
    local q = ll < 0.5 and ll * (1 + ss) or ll + ss - ll * ss
    local p = 2 * ll - q
    local out = {
      r = hue(p, q, hh + 1 / 3),
      g = hue(p, q, hh),
      b = hue(p, q, hh - 1 / 3),
      a = 1,
    }
    if #parts >= 4 then
      local al = parts[4]
      local n = tonumber(al:match('^([+-]?%d*%.?%d+)%%?$'))
      if not n then
        return nil
      end
      if al:sub(-1) == '%' then
        n = n / 100
      end
      out.a = math.max(0, math.min(1, n))
    end
    return out
  end
  return nil
end

local function parse_color(value)
  value = trim(value):lower()
  if value == '' or value == 'transparent' then
    return nil
  end
  local named = COLOR_NAMES[value]
  local hex
  if named then
    hex = string.format('%06x', named)
  else
    hex = value:match('^#(%x%x%x%x%x%x)$') or value:match('^#(%x%x%x)$')
  end
  if hex then
    if #hex == 3 then
      hex = hex:sub(1, 1):rep(2) .. hex:sub(2, 2):rep(2) .. hex:sub(3, 3):rep(2)
    end
    return {
      r = tonumber(hex:sub(1, 2), 16) / 255,
      g = tonumber(hex:sub(3, 4), 16) / 255,
      b = tonumber(hex:sub(5, 6), 16) / 255,
      a = 1,
    }
  end
  local fn, body = value:match('^([a-z]+)%s*%((.-)%)$')
  if fn then
    return parse_fn_color(fn, body)
  end
  return nil
end
Values.parse_color = parse_color

local function length_ok(token, allow_auto)
  if token == 'inherit' then
    return true
  end
  if allow_auto and token == 'auto' then
    return true
  end
  return token == '0'
    or token:match('^[+-]?%d*%.?%d+px$') ~= nil
    or token:match('^[+-]?%d*%.?%d+em$') ~= nil
    or token:match('^[+-]?%d*%.?%d+rem$') ~= nil
    or token:match('^[+-]?%d*%.?%d+%%$') ~= nil
    or token:match('^[+-]?%d*%.?%d+mm$') ~= nil
    or token:match('^[+-]?%d*%.?%d+pt$') ~= nil
    or token:match('^[+-]?%d*%.?%d+in$') ~= nil
    or token:match('^[+-]?%d*%.?%d+cm$') ~= nil
end

local function compute_length(token, font_size, parent_size, base, allow_auto)
  token = trim(token):lower()
  if token == '' or token == 'auto' then
    return allow_auto and 'auto' or nil
  end
  if token == '0' then
    return 0
  end
  local n, unit = token:match('^([+-]?%d*%.?%d+)([%a%%]*)$')
  if not n then
    return nil
  end
  n = tonumber(n)
  if n == nil then
    return nil
  end
  if unit == 'px' then
    return n
  elseif unit == 'em' then
    return n * (font_size or 16)
  elseif unit == 'rem' then
    return n * (parent_size or 16)
  elseif unit == '%' then
    if base then
      return n * base / 100
    end
    return nil
  elseif unit == 'mm' then
    return n * 96 / 25.4
  elseif unit == 'pt' then
    return n * 96 / 72
  elseif unit == 'in' then
    return n * 96
  elseif unit == 'cm' then
    return n * 96 / 2.54
  end
  return nil
end
Values.compute_length = compute_length

local function parse_size(token, parent_size)
  token = trim(token):lower()
  local keywords = {
    ['xx-small'] = 9,
    ['x-small'] = 10,
    small = 13,
    medium = 16,
    large = 18,
    ['x-large'] = 24,
    ['xx-large'] = 32,
    smaller = (parent_size or 16) * 0.8,
    larger = (parent_size or 16) * 1.2,
  }
  if keywords[token] then
    return keywords[token]
  end
  local pct = token:match('^([+-]?%d*%.?%d+)%%$')
  if pct then
    return (tonumber(pct) or 100) * (parent_size or 16) / 100
  end
  return compute_length(token, parent_size, parent_size, nil, false) or parent_size or 16
end
Values.parse_size = parse_size

local function parse_line_height(value, font_size)
  value = trim(value):lower()
  if value == '' or value == 'normal' then
    return font_size * 1.2
  end
  local n = tonumber(value)
  if n and not value:match('%%$') and not value:match('^[+-]?%d*%.?%d+[%a]') then
    return n * font_size
  end
  local v = compute_length(value, font_size, font_size, font_size, false)
  return v or font_size * 1.2
end
Values.parse_line_height = parse_line_height

local function four_values(value)
  local t = split_ws(value)
  if #t == 1 then
    return t[1], t[1], t[1], t[1]
  elseif #t == 2 then
    return t[1], t[2], t[1], t[2]
  elseif #t == 3 then
    return t[1], t[2], t[3], t[2]
  elseif #t == 4 then
    return t[1], t[2], t[3], t[4]
  end
  return nil
end

local function emit(out, name, value, important)
  out[#out + 1] = { name = name, value = trim(value), important = important }
end

local function border_side(out, prefix, value, important)
  local tokens = split_ws(value)
  if #tokens == 0 then
    return false
  end
  if #tokens == 1 and tokens[1]:lower() == 'inherit' then
    emit(out, prefix .. '-width', 'inherit', important)
    emit(out, prefix .. '-style', 'inherit', important)
    emit(out, prefix .. '-color', 'inherit', important)
    return true
  end
  local width, style, color = nil, nil, nil
  for _, tok in ipairs(tokens) do
    local lower = tok:lower()
    if
      lower == 'none'
      or lower == 'hidden'
      or lower == 'solid'
      or lower == 'dashed'
      or lower == 'dotted'
      or lower == 'double'
    then
      style = lower
    elseif lower == 'thin' or lower == 'medium' or lower == 'thick' or length_ok(lower) then
      width = lower
    elseif parse_color(lower) or lower == 'inherit' or lower == 'currentcolor' or lower == 'transparent' then
      color = lower
    else
      return false
    end
  end
  emit(out, prefix .. '-width', width or 'medium', important)
  emit(out, prefix .. '-style', style or 'none', important)
  emit(out, prefix .. '-color', color or 'currentcolor', important)
  return true
end

local REPEAT_KEYWORDS = {
  ['repeat'] = true,
  ['no-repeat'] = true,
  ['repeat-x'] = true,
  ['repeat-y'] = true,
}
local ATTACH_KEYWORDS = { fixed = true, scroll = true }
local POSITION_KEYWORDS = { left = true, right = true, top = true, bottom = true, center = true }

local function background_url(tok)
  local img = tok:match('^url%s*%(%s*(.-)%s*%)$')
  if img then
    return (img:gsub('^["\']', ''):gsub('["\']$', ''))
  end
  return nil
end

local function position_ok(token)
  return POSITION_KEYWORDS[token] or length_ok(token)
end

local function expand_background(out, value, important)
  local tokens = split_ws(value)
  if #tokens == 0 then
    return false
  end
  local color, image, repeat_, attachment, pos = nil, nil, 'repeat', 'scroll', {}
  local image_seen = false
  for _, tok in ipairs(tokens) do
    local lower = tok:lower()
    local url = background_url(tok)
    if lower == 'transparent' or parse_color(lower) then
      if color then
        return false
      end
      color = lower
    elseif url then
      if image_seen then
        return false
      end
      image = url
      image_seen = true
    elseif lower == 'none' then
      if image_seen then
        return false
      end
      image = 'none'
      image_seen = true
    elseif REPEAT_KEYWORDS[lower] then
      repeat_ = lower
    elseif ATTACH_KEYWORDS[lower] then
      attachment = lower
    elseif position_ok(lower) then
      if #pos >= 2 then
        return false
      end
      pos[#pos + 1] = lower
    else
      return false
    end
  end
  emit(out, 'background-color', color or 'transparent', important)
  emit(out, 'background-image', image or 'none', important)
  emit(out, 'background-repeat', repeat_, important)
  emit(out, 'background-attachment', attachment, important)
  emit(out, 'background-position-x', pos[1] or '0', important)
  emit(out, 'background-position-y', pos[2] or '0', important)
  return true
end

local function expand_font(out, value, important)
  local tokens = split_ws(value)
  local style, weight, size, lh, family_start = nil, nil, nil, nil, nil
  for i, tok in ipairs(tokens) do
    local lower = tok:lower()
    if lower == 'italic' or lower == 'oblique' or lower == 'normal' then
      if not size then
        style = lower
      end
    elseif lower == 'bold' or lower == 'bolder' or lower == 'lighter' or lower:match('^[1-9]00$') then
      if not size then
        weight = lower
      end
    elseif lower == 'small-caps' or lower == 'inherit' then
      if lower == 'inherit' and i == 1 and #tokens == 1 then
        emit(out, 'font-style', 'inherit', important)
        emit(out, 'font-weight', 'inherit', important)
        emit(out, 'font-size', 'inherit', important)
        emit(out, 'line-height', 'inherit', important)
        emit(out, 'font-family', 'inherit', important)
        return true
      end
    else
      local sz, line = tok:match('^([^/]+)/(.+)$')
      sz = sz or tok
      if length_ok(sz:lower()) or sz:lower():match('^[a-z%-]+$') then
        local parsed = sz:match('^[+-]?%d') or sz:match('^%.%d')
        if parsed then
          size = sz
          lh = line
          family_start = i + 1
          break
        end
      end
    end
  end
  if not size then
    return false
  end
  emit(out, 'font-style', style or 'normal', important)
  emit(out, 'font-weight', weight or 'normal', important)
  emit(out, 'font-size', size, important)
  emit(out, 'line-height', lh or 'normal', important)
  local family = {}
  for i = family_start or (#tokens + 1), #tokens do
    family[#family + 1] = tokens[i]
  end
  if #family > 0 then
    emit(out, 'font-family', table.concat(family, ' '), important)
  end
  return true
end

local DISPLAY_VALUES = {
  block = true,
  inline = true,
  ['list-item'] = true,
  table = true,
  ['table-row'] = true,
  ['table-cell'] = true,
  ['table-row-group'] = true,
  ['table-header-group'] = true,
  ['table-footer-group'] = true,
  ['table-column'] = true,
  ['table-column-group'] = true,
  ['table-caption'] = true,
  ['inline-block'] = true,
  ['flow-root'] = true,
  flex = true,
  ['inline-flex'] = true,
  grid = true,
  ['inline-grid'] = true,
  masonry = true,
  ['inline-masonry'] = true,
  none = true,
}

local ALIGN_VALUES = {
  ['flex-start'] = true,
  ['flex-end'] = true,
  ['start'] = true,
  ['end'] = true,
  center = true,
  stretch = true,
  baseline = true,
  ['space-between'] = true,
  ['space-around'] = true,
  ['space-evenly'] = true,
  auto = true,
  normal = true,
}

local function track_list_ok(value)
  value = trim(value):lower()
  if value == 'none' or value == 'masonry' then
    return true
  end
  if #value == 0 or #value > 512 then
    return false
  end
  if not value:match('^[%w%._%-%s%(%)%,%*/%%]+$') then
    return false
  end
  local depth = 0
  for i = 1, #value do
    local c = value:sub(i, i)
    if c == '(' then
      depth = depth + 1
    elseif c == ')' then
      depth = depth - 1
      if depth < 0 then
        return false
      end
    end
  end
  return depth == 0
end

local function gap_values_ok(value)
  local toks = split_ws(value)
  if #toks < 1 or #toks > 2 then
    return false
  end
  for _, tok in ipairs(toks) do
    if not (tok == 'normal' or length_ok(tok, false)) then
      return false
    end
  end
  return true
end

local SIMPLE_PROPS = {
  display = true,
  visibility = true,
  position = true,
  float = true,
  clear = true,
  ['vertical-align'] = true,
  width = true,
  height = true,
  ['min-width'] = true,
  ['max-width'] = true,
  ['min-height'] = true,
  ['max-height'] = true,
  top = true,
  right = true,
  bottom = true,
  left = true,
  ['line-height'] = true,
  ['font-size'] = true,
  ['font-weight'] = true,
  ['font-style'] = true,
  ['font-family'] = true,
  ['text-align'] = true,
  ['white-space'] = true,
  overflow = true,
  ['z-index'] = true,
  ['border-spacing'] = true,
  ['list-style'] = true,
  ['background-repeat'] = true,
  ['background-attachment'] = true,
  ['background-position-x'] = true,
  ['background-position-y'] = true,
}

local LENGTH_PROPERTIES = {
  width = true,
  height = true,
  ['min-width'] = true,
  ['min-height'] = true,
  ['max-width'] = true,
  ['max-height'] = true,
  top = true,
  right = true,
  bottom = true,
  left = true,
}

local function length_value_ok(token, allow_auto, allow_none)
  token = trim(token):lower()
  if token == 'inherit' or token == 'currentcolor' then
    return true
  end
  if allow_none and token == 'none' then
    return true
  end
  if allow_auto and token == 'auto' then
    return true
  end
  return length_ok(token, false)
end

local function line_height_ok(token)
  token = trim(token):lower()
  if token == 'normal' or token == 'inherit' then
    return true
  end
  if token:match('^[+-]?%d*%.?%d+$') then
    return true
  end
  return length_ok(token, false)
end

local function border_length_ok(token)
  return token == 'thin'
    or token == 'medium'
    or token == 'thick'
    or (length_ok(token, false) and not token:match('%%$'))
end

local function decode_property_name(s)
  if not s:find('\\', 1, true) then
    return s
  end
  local out, i, n = {}, 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if c == '\\' and i < n then
      local j, hex = i + 1, ''
      while j <= n and #hex < 6 and s:sub(j, j):match('%x') do
        hex = hex .. s:sub(j, j)
        j = j + 1
      end
      if #hex > 0 then
        if j <= n and s:sub(j, j):match('%s') then
          j = j + 1
        end
        local cp = tonumber(hex, 16) or 0
        if cp < 32 or cp >= 127 then
          return nil
        end
        out[#out + 1] = string.char(cp)
        i = j
      else
        local ch = s:sub(i + 1, i + 1)
        if ch == '\n' or ch == '\r' or ch == '\f' then
          return nil
        end
        out[#out + 1] = ch
        i = i + 2
      end
    elseif c:match('[%w%-_]') then
      out[#out + 1] = c
      i = i + 1
    else
      return nil
    end
  end
  return table.concat(out)
end

local function expand_declaration(out, name, value, important)
  name = name:lower()
  local lower = trim(value):lower()
  if name == 'margin' or name == 'padding' then
    local t, r, b, l = four_values(value)
    if not t then
      return false
    end
    local allow_auto = name == 'margin'
    for _, v in ipairs({ t, r, b, l }) do
      if not length_value_ok(v, allow_auto, false) then
        return false
      end
    end
    emit(out, name .. '-top', t, important)
    emit(out, name .. '-right', r, important)
    emit(out, name .. '-bottom', b, important)
    emit(out, name .. '-left', l, important)
  elseif name:match('^margin%-%a+$') or name:match('^padding%-%a+$') then
    local allow_auto = name:sub(1, 6) == 'margin'
    if not length_value_ok(lower, allow_auto, false) then
      return false
    end
    emit(out, name, value, important)
  elseif name == 'border' then
    for _, side in ipairs({ 'top', 'right', 'bottom', 'left' }) do
      if not border_side(out, 'border-' .. side, value, important) then
        return false
      end
    end
  elseif
    name == 'border-top'
    or name == 'border-right'
    or name == 'border-bottom'
    or name == 'border-left'
  then
    return border_side(out, name, value, important)
  elseif name == 'border-width' or name == 'border-style' or name == 'border-color' then
    local t, r, b, l = four_values(value)
    if not t then
      return false
    end
    local kind = name:sub(8)
    local vals = { t, r, b, l }
    for i, side in ipairs({ 'top', 'right', 'bottom', 'left' }) do
      local v = vals[i]:lower()
      if kind == 'width' and not border_length_ok(v) then
        return false
      end
      if
        kind == 'style'
        and not ({
          none = true,
          hidden = true,
          solid = true,
          dashed = true,
          dotted = true,
          double = true,
          inherit = true,
        })[v]
      then
        return false
      end
      if
        kind == 'color'
        and not (parse_color(v) or v == 'inherit' or v == 'currentcolor' or v == 'transparent')
      then
        return false
      end
      emit(out, 'border-' .. side .. '-' .. kind, vals[i], important)
    end
  elseif name:match('^border%-%a+%-width$') then
    if not border_length_ok(lower) then
      return false
    end
    emit(out, name, value, important)
  elseif name:match('^border%-%a+%-style$') then
    local allowed = {
      none = true,
      hidden = true,
      solid = true,
      dashed = true,
      dotted = true,
      double = true,
      inherit = true,
    }
    if not allowed[lower] then
      return false
    end
    emit(out, name, value, important)
  elseif name:match('^border%-%a+%-color$') then
    if
      not (parse_color(lower) or lower == 'inherit' or lower == 'currentcolor' or lower == 'transparent')
    then
      return false
    end
    emit(out, name, value, important)
  elseif name == 'border-radius' then
    local t, r, b, l = four_values(value)
    if not t then
      return false
    end
    for _, v in ipairs({ t, r, b, l }) do
      if not length_value_ok(v, false, false) then
        return false
      end
    end
    emit(out, 'border-top-left-radius', t, important)
    emit(out, 'border-top-right-radius', r, important)
    emit(out, 'border-bottom-right-radius', b, important)
    emit(out, 'border-bottom-left-radius', l, important)
  elseif name:match('^border%-%a+%-%a+%-radius$') then
    if not length_value_ok(lower, false, false) then
      return false
    end
    emit(out, name, value, important)
  elseif name == 'background' then
    return expand_background(out, value, important)
  elseif name == 'background-color' or name == 'color' then
    if parse_color(lower) or lower == 'transparent' or lower == 'inherit' or lower == 'currentcolor' then
      emit(out, name, value, important)
    else
      return false
    end
  elseif name == 'background-image' then
    local img = background_url(value)
    if img then
      emit(out, name, img, important)
    elseif lower == 'none' or lower == 'inherit' then
      emit(out, name, lower, important)
    else
      return false
    end
  elseif name == 'background-repeat' then
    if not (REPEAT_KEYWORDS[lower] or lower == 'inherit') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'background-attachment' then
    if not (ATTACH_KEYWORDS[lower] or lower == 'inherit') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'background-position-x' or name == 'background-position-y' then
    if not (position_ok(lower) or lower == 'inherit') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'font' then
    return expand_font(out, value, important)
  elseif name == 'content' then
    local v = trim(value)
    if v == 'none' or v == 'normal' then
      v = ''
    elseif (v:sub(1, 1) == '"' and v:sub(-1) == '"') or (v:sub(1, 1) == "'" and v:sub(-1) == "'") then
      v = v:sub(2, -2)
    end
    emit(out, 'content', 'raw:' .. v, important)
  elseif name == 'list-style' then
    emit(out, 'list-style', lower:find('none', 1, true) and 'none' or lower, important)
  elseif LENGTH_PROPERTIES[name] then
    local allow_auto = not name:match('^m[ai][xn]%-')
    local allow_none = name == 'max-width' or name == 'max-height'
    if not length_value_ok(lower, allow_auto, allow_none) then
      return false
    end
    emit(out, name, value, important)
  elseif name == 'line-height' then
    if not line_height_ok(lower) then
      return false
    end
    emit(out, name, value, important)
  elseif name == 'font-size' then
    local keywords = {
      ['xx-small'] = true,
      ['x-small'] = true,
      small = true,
      medium = true,
      large = true,
      ['x-large'] = true,
      ['xx-large'] = true,
      smaller = true,
      larger = true,
      inherit = true,
    }
    if not (keywords[lower] or length_value_ok(lower, false, false)) then
      return false
    end
    emit(out, name, value, important)
  elseif name == 'display' then
    if not (DISPLAY_VALUES[lower] or lower == 'inherit') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'position' then
    if not ({ static = true, relative = true, absolute = true, fixed = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'float' then
    if not ({ left = true, right = true, none = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'clear' then
    if not ({ left = true, right = true, both = true, none = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'overflow' then
    if not ({ visible = true, hidden = true, scroll = true, auto = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'white-space' then
    if
      not ({
        normal = true,
        pre = true,
        nowrap = true,
        ['pre-wrap'] = true,
        ['pre-line'] = true,
        inherit = true,
      })[lower]
    then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'text-align' then
    if not ({ left = true, right = true, center = true, justify = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'vertical-align' then
    local allowed = {
      baseline = true,
      sub = true,
      super = true,
      top = true,
      ['text-top'] = true,
      middle = true,
      bottom = true,
      ['text-bottom'] = true,
      inherit = true,
    }
    if not (allowed[lower] or length_value_ok(lower, false, false)) then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'visibility' then
    if not ({ visible = true, hidden = true, collapse = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'z-index' then
    if not (lower == 'auto' or lower == 'inherit' or tonumber(lower) ~= nil) then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'border-spacing' then
    local toks = split_ws(value)
    if #toks == 0 or #toks > 2 then
      return false
    end
    for _, tok in ipairs(toks) do
      if not length_value_ok(tok, false, false) then
        return false
      end
    end
    emit(out, name, value, important)
  elseif name == 'flex' then
    local toks = split_ws(lower)
    if #toks == 1 and toks[1] == 'none' then
      emit(out, 'flex-grow', '0', important)
      emit(out, 'flex-shrink', '0', important)
      emit(out, 'flex-basis', 'auto', important)
    elseif #toks == 1 and toks[1] == 'auto' then
      emit(out, 'flex-grow', '1', important)
      emit(out, 'flex-shrink', '1', important)
      emit(out, 'flex-basis', 'auto', important)
    elseif #toks >= 1 and #toks <= 3 then
      local grow, shrink, basis = '1', '1', '0%'
      local idx = 1
      if tonumber(toks[idx] or '') then
        grow = toks[idx]
        idx = idx + 1
      end
      if tonumber(toks[idx] or '') then
        shrink = toks[idx]
        idx = idx + 1
      end
      if toks[idx] then
        basis = toks[idx]
      end
      if not length_value_ok(basis, true, false) and basis ~= 'content' then
        return false
      end
      emit(out, 'flex-grow', grow, important)
      emit(out, 'flex-shrink', shrink, important)
      emit(out, 'flex-basis', basis, important)
    else
      return false
    end
  elseif name == 'flex-flow' then
    local toks = split_ws(lower)
    if #toks < 1 or #toks > 2 then
      return false
    end
    for _, tok in ipairs(toks) do
      if
        not ({
          row = true,
          ['row-reverse'] = true,
          column = true,
          ['column-reverse'] = true,
          nowrap = true,
          wrap = true,
          ['wrap-reverse'] = true,
          inherit = true,
        })[tok]
      then
        return false
      end
      if tok == 'row' or tok == 'row-reverse' or tok == 'column' or tok == 'column-reverse' then
        emit(out, 'flex-direction', tok, important)
      else
        emit(out, 'flex-wrap', tok, important)
      end
    end
  elseif name == 'flex-direction' then
    if
      not ({ row = true, ['row-reverse'] = true, column = true, ['column-reverse'] = true, inherit = true })[lower]
    then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'flex-wrap' then
    if not ({ nowrap = true, wrap = true, ['wrap-reverse'] = true, inherit = true })[lower] then
      return false
    end
    emit(out, name, lower, important)
  elseif
    name == 'justify-content'
    or name == 'align-items'
    or name == 'align-content'
    or name == 'align-self'
    or name == 'justify-items'
    or name == 'justify-self'
  then
    if not (ALIGN_VALUES[lower] or lower == 'inherit') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'flex-grow' or name == 'flex-shrink' or name == 'order' then
    local n = tonumber(lower)
    if not n or (name ~= 'order' and n < 0) or lower:find('%s') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'flex-basis' then
    if not (length_value_ok(lower, true, false) or lower == 'content') then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'gap' or name == 'grid-gap' then
    if not gap_values_ok(value) then
      return false
    end
    local toks = split_ws(lower)
    emit(out, 'row-gap', toks[1], important)
    emit(out, 'column-gap', toks[2] or toks[1], important)
  elseif name == 'grid-row-gap' or name == 'row-gap' then
    if not (lower == 'normal' or length_value_ok(lower, false, false)) then
      return false
    end
    emit(out, 'row-gap', lower, important)
  elseif name == 'grid-column-gap' or name == 'column-gap' then
    if not (lower == 'normal' or length_value_ok(lower, false, false)) then
      return false
    end
    emit(out, 'column-gap', lower, important)
  elseif
    name == 'grid-template-columns'
    or name == 'grid-template-rows'
    or name == 'grid-auto-rows'
    or name == 'grid-auto-columns'
  then
    if not track_list_ok(lower) then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'grid-auto-flow' then
    if
      not ({
        row = true,
        column = true,
        dense = true,
        ['row dense'] = true,
        ['column dense'] = true,
        inherit = true,
      })[lower]
    then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'grid-column' or name == 'grid-row' then
    if not lower:match('^[%w%s/%-]+$') or #lower > 64 then
      return false
    end
    emit(out, name, lower, important)
  elseif name == 'grid-template-areas' then
    if #lower > 512 then
      return false
    end
    emit(out, name, lower, important)
  elseif SIMPLE_PROPS[name] then
    emit(out, name, value, important)
  else
    return false
  end
  return true
end

local MAX_DECLS = 96

local function parse_decl_list(text, out)
  out = out or {}
  local i, n = 1, #text
  while i <= n and #out < MAX_DECLS do
    while i <= n and text:sub(i, i):match('[%s;]') do
      i = i + 1
    end
    if i > n then
      break
    end
    local start, i0 = i, i
    local depth, quote, colon = 0, nil, nil
    while i <= n do
      local c = text:sub(i, i)
      if quote then
        if c == '\\' then
          i = i + 1
        elseif c == quote then
          quote = nil
        end
      elseif c == '"' or c == "'" then
        quote = c
      elseif c == '(' then
        depth = depth + 1
      elseif c == ')' then
        depth = depth - 1
      elseif c == '\\' then
        i = i + 1
      elseif c == ':' and depth == 0 and not colon then
        colon = i
      elseif c == ';' and depth == 0 then
        break
      end
      i = i + 1
    end
    local part_end = i - 1
    i = i + 1
    if colon then
      local name = decode_property_name(trim(text:sub(start, colon - 1)):lower())
      local value = trim(text:sub(colon + 1, part_end))
      local important = false
      local base = value:gsub('%s*!%s*important%s*$', '')
      if base ~= value then
        important = true
        value = base
      elseif value:find('!', 1, true) then
        value = nil
      end
      if value and value ~= '' and name and name:match('^[%w%-]+$') then
        expand_declaration(out, name, value, important)
      end
    end
    if i <= i0 then
      i = i0 + 1
    end
  end
  return out
end
Values.parse_decls = parse_decl_list

return Values
