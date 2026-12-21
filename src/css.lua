-- Small CSS subset: compound selectors and layout-relevant declarations.
local CSS = {}

CSS.PROPS = {
  ['display'] = true,
  ['visibility'] = true,
  ['font-size'] = true,
  ['text-align'] = true,
  ['white-space'] = true,
  ['color'] = true,
}

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function strip_comments(s)
  local out, at = {}, 1
  while true do
    local a = s:find('/*', at, true)
    if not a then
      out[#out + 1] = s:sub(at)
      break
    end
    out[#out + 1] = s:sub(at, a - 1)
    local b = s:find('*/', a + 2, true)
    if not b then
      break
    end
    at = b + 2
  end
  return table.concat(out)
end

local function valid_color(value)
  if value == 'transparent' or value == 'currentcolor' or value == 'inherit' then
    return true
  end
  if
    value:match('^#%x%x%x$')
    or value:match('^#%x%x%x%x$')
    or value:match('^#%x%x%x%x%x%x$')
    or value:match('^#%x%x%x%x%x%x%x%x$')
    or value:match('^[a-z]+$')
  then
    return true
  end
  local fn, body = value:match('^([a-z]+)%((.-)%)$')
  if not fn then
    return false
  end
  local args = {}
  for part in body:gmatch('[^,]+') do
    args[#args + 1] = trim(part)
  end
  local function number(s)
    return s:match('^[+-]?%d*%.?%d+$') ~= nil
  end
  local function percent(s)
    return s:match('^[+-]?%d*%.?%d+%%$') ~= nil
  end
  local function alpha(s)
    return number(s) or percent(s)
  end
  if fn == 'rgb' or fn == 'rgba' then
    if #args ~= (fn == 'rgb' and 3 or 4) then
      return false
    end
    for i = 1, 3 do
      if not number(args[i]) and not percent(args[i]) then
        return false
      end
    end
    if #args == 4 and not alpha(args[4]) then
      return false
    end
    return true
  elseif fn == 'hsl' or fn == 'hsla' then
    if #args ~= (fn == 'hsl' and 3 or 4) then
      return false
    end
    if not number(args[1]) or not percent(args[2]) or not percent(args[3]) then
      return false
    end
    if #args == 4 and not alpha(args[4]) then
      return false
    end
    return true
  end
  return false
end

local function parse_decls(text)
  local props = nil
  for part in (text or ''):gmatch('[^;]+') do
    local name, value = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
    if name then
      name = name:lower()
      value = trim(value:gsub('%s*!important%s*$', '')):lower()
      if CSS.PROPS[name] and (name ~= 'color' or valid_color(value)) then
        props = props or {}
        props[name] = value
      end
    end
  end
  return props
end

CSS.inline = function(text)
  return parse_decls(text)
end

local function trim_selector(s)
  s = tostring(s or ''):gsub('^%s+', '')
  while #s > 0 and s:sub(-1):match('%s') do
    local backslashes = 0
    local i = #s - 1
    while i >= 1 and s:sub(i, i) == '\\' do
      backslashes = backslashes + 1
      i = i - 1
    end
    if backslashes % 2 == 1 then
      break
    end
    s = s:sub(1, -2)
  end
  return s
end

local function utf8_char(cp)
  if cp < 128 then
    return string.char(cp)
  elseif cp < 2048 then
    return string.char(192 + math.floor(cp / 64), 128 + cp % 64)
  elseif cp < 65536 then
    return string.char(224 + math.floor(cp / 4096), 128 + math.floor(cp / 64) % 64, 128 + cp % 64)
  end
  return string.char(
    240 + math.floor(cp / 262144),
    128 + math.floor(cp / 4096) % 64,
    128 + math.floor(cp / 64) % 64,
    128 + cp % 64
  )
end

local function read_ident(s, i)
  local out = {}
  local n = #s
  while i <= n do
    local c = s:sub(i, i)
    if c:match('[%w%-_]') or c:byte() >= 128 then
      out[#out + 1] = c
      i = i + 1
    elseif c == '\\' and i < n then
      local j = i + 1
      local hex = ''
      while j <= n and #hex < 6 and s:sub(j, j):match('%x') do
        hex = hex .. s:sub(j, j)
        j = j + 1
      end
      if #hex > 0 then
        if j <= n and s:sub(j, j):match('%s') then
          j = j + 1
        end
        out[#out + 1] = utf8_char(tonumber(hex, 16) or 0)
        i = j
      else
        local ch = s:sub(i + 1, i + 1)
        if ch ~= '\n' and ch ~= '\r' and ch ~= '\f' then
          out[#out + 1] = ch
          i = i + 2
        else
          return nil
        end
      end
    else
      break
    end
  end
  if #out == 0 then
    return nil
  end
  return table.concat(out), i
end

local function parse_selector(sel)
  sel = trim_selector(sel)
  if sel == '' then
    return nil
  end
  local i, n = 1, #sel
  local tag, id, classes = nil, nil, nil
  if sel:sub(1, 1):match('[%a_\\]') then
    local name
    name, i = read_ident(sel, i)
    if not name then
      return nil
    end
    tag = name:lower()
  end
  while i <= n do
    local c = sel:sub(i, i)
    if c == '#' or c == '.' then
      local name
      name, i = read_ident(sel, i + 1)
      if not name then
        return nil
      end
      if c == '#' then
        id = name
      else
        classes = classes or {}
        classes[#classes + 1] = name
      end
    else
      return nil
    end
  end
  if not tag and not id and not classes then
    return nil
  end
  local spec = (id and 100 or 0) + (#(classes or {}) * 10) + (tag and 1 or 0)
  return { tag = tag, id = id, classes = classes, spec = spec }
end

local function skip_block(s, at)
  local depth, i, quote = 1, at + 1, nil
  while i <= #s do
    local c = s:sub(i, i)
    if quote then
      if c == '\\' then
        i = i + 1
      elseif c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
    elseif c == '{' then
      depth = depth + 1
    elseif c == '}' then
      depth = depth - 1
      if depth == 0 then
        return i + 1
      end
    end
    i = i + 1
  end
  return #s + 1
end

CSS.new = function()
  return {
    rules = {},
    by_tag = {},
    by_class = {},
    by_id = {},
    count = 0,
    cache = {},
    caches = 0,
    gen = 0,
  }
end

local function add_bucket(map, key, rule)
  local list = map[key]
  if not list then
    list = {}
    map[key] = list
  end
  list[#list + 1] = rule
end

CSS.parse = function(sheet, text)
  text = strip_comments(text or '')
  local i, n = 1, #text
  while i <= n and sheet.count < 1024 do
    while i <= n and text:sub(i, i):match('[%s;}]') do
      i = i + 1
    end
    if i > n then
      break
    end
    if text:sub(i, i) == '@' then
      local j, quote = i + 1, nil
      while j <= n do
        local c = text:sub(j, j)
        if quote then
          if c == quote then
            quote = nil
          end
        elseif c == '"' or c == "'" then
          quote = c
        elseif c == '{' then
          i = skip_block(text, j)
          break
        elseif c == ';' then
          i = j + 1
          break
        end
        j = j + 1
      end
      if j > n then
        break
      end
    else
      local brace = text:find('{', i, true)
      if not brace then
        break
      end
      local close = text:find('}', brace + 1, true)
      if not close then
        break
      end
      local selectors = text:sub(i, brace - 1)
      local props = parse_decls(text:sub(brace + 1, close - 1))
      if props then
        for part in selectors:gmatch('[^,]+') do
          local parsed = parse_selector(part)
          if parsed and sheet.count < 1024 then
            sheet.count = sheet.count + 1
            parsed.order = sheet.count
            parsed.props = props
            sheet.rules[#sheet.rules + 1] = parsed
            if parsed.id then
              add_bucket(sheet.by_id, parsed.id, parsed)
            elseif parsed.tag then
              add_bucket(sheet.by_tag, parsed.tag, parsed)
            elseif parsed.classes then
              add_bucket(sheet.by_class, parsed.classes[1], parsed)
            end
          end
        end
      end
      i = close + 1
    end
  end
end

local function matches(rule, el)
  if rule.tag and rule.tag ~= el.tag then
    return false
  end
  if rule.id and rule.id ~= el.id then
    return false
  end
  if rule.classes then
    for _, c in ipairs(rule.classes) do
      if not el.set[c] then
        return false
      end
    end
  end
  return true
end

CSS.decls = function(sheet, el)
  local key = el.tag .. '\0' .. (el.id or '') .. '\0' .. table.concat(el.classes, ',')
  local hit = sheet.cache[key]
  if hit ~= nil then
    return hit or nil
  end
  sheet.gen = sheet.gen + 1
  local gen = sheet.gen
  local found = {}
  local function consider(list)
    if not list then
      return
    end
    for _, rule in ipairs(list) do
      if rule.seen ~= gen then
        rule.seen = gen
        if matches(rule, el) then
          found[#found + 1] = rule
        end
      end
    end
  end
  consider(sheet.by_tag[el.tag])
  if el.id then
    consider(sheet.by_id[el.id])
  end
  for _, c in ipairs(el.classes) do
    consider(sheet.by_class[c])
  end
  local props = nil
  if #found > 0 then
    table.sort(found, function(a, b)
      if a.spec ~= b.spec then
        return a.spec < b.spec
      end
      return a.order < b.order
    end)
    props = {}
    for _, rule in ipairs(found) do
      for k, v in pairs(rule.props) do
        props[k] = v
      end
    end
  end
  if sheet.caches >= 512 then
    sheet.cache, sheet.caches = {}, 0
  end
  sheet.cache[key] = props or false
  sheet.caches = sheet.caches + 1
  return props
end

function CSS.merge(base, extra)
  if not base then
    return extra
  end
  if not extra then
    return base
  end
  local out = {}
  for k, v in pairs(base) do
    out[k] = v
  end
  for k, v in pairs(extra) do
    out[k] = v
  end
  return out
end

return CSS
