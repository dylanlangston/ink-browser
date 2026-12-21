-- Small CSS subset: selectors and layout-relevant declarations.
local Selector = dofile('src/css_selector.lua')
local Media = dofile('src/css_media.lua')
local CSS = {}

CSS.PROPS = {
  ['display'] = true,
  ['visibility'] = true,
  ['font-size'] = true,
  ['text-align'] = true,
  ['white-space'] = true,
  ['color'] = true,
  ['background-color'] = true,
  ['background'] = true,
  ['text-decoration'] = true,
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
      if name == 'background' then
        local color = nil
        for tok in value:gmatch('%S+') do
          if valid_color(tok) then
            color = tok
          end
        end
        if color then
          props = props or {}
          props['background-color'] = color
        end
      elseif CSS.PROPS[name] and ((name ~= 'color' and name ~= 'background-color') or valid_color(value)) then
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

local function parse_selector(sel)
  return Selector.parse(sel)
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
    general = {},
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

local function parse_into(sheet, text, opts, depth)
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
      local kind = nil
      while j <= n do
        local c = text:sub(j, j)
        if quote then
          if c == quote then
            quote = nil
          end
        elseif c == '"' or c == "'" then
          quote = c
        elseif c == '{' then
          local prelude = text:sub(i + 1, j - 1)
          local after = skip_block(text, j)
          local inner_end = after <= n and after - 2 or n
          if depth < 6 and prelude:lower():match('^%s*media%s+') then
            if Media.matches(prelude:match('^%s*[Mm][Ee][Dd][Ii][Aa]%s+(.*)$'), opts) then
              parse_into(sheet, text:sub(j + 1, inner_end), opts, depth + 1)
            end
          end
          i = after
          kind = 'block'
          break
        elseif c == ';' then
          i = j + 1
          kind = 'semi'
          break
        end
        j = j + 1
      end
      if j > n and not kind then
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
        for _, part in ipairs(Selector.split(selectors) or {}) do
          local parsed = parse_selector(part)
          if parsed and sheet.count < 1024 then
            sheet.count = sheet.count + 1
            parsed.order = sheet.count
            parsed.props = props
            sheet.rules[#sheet.rules + 1] = parsed
            local last = parsed.parts[#parsed.parts]
            if last.id then
              add_bucket(sheet.by_id, last.id, parsed)
            elseif last.tag then
              add_bucket(sheet.by_tag, last.tag, parsed)
            elseif last.classes and #last.classes > 0 then
              add_bucket(sheet.by_class, last.classes[1], parsed)
            else
              add_bucket(sheet.general, 'all', parsed)
            end
          end
        end
      end
      i = close + 1
    end
  end
end

CSS.parse = function(sheet, text, opts)
  text = strip_comments(text or '')
  parse_into(sheet, text, opts, 0)
end

local function match_node(el)
  if el.attrs then
    return el
  end
  local attrs = {}
  if el.id then
    attrs.id = el.id
  end
  if el.classes and #el.classes > 0 then
    attrs.class = table.concat(el.classes, ' ')
  end
  return { type = 'element', tag = el.tag, attrs = attrs, parent = el.parent, children = el.children }
end

local function node_key(node)
  local parts, depth = {}, 0
  local cur = node
  while cur do
    depth = depth + 1
    if depth > 16 then
      return nil
    end
    local attrs = cur.attrs or {}
    if not cur.attrs and cur.classes then
      attrs = { id = cur.id, class = table.concat(cur.classes, ' ') }
    end
    parts[#parts + 1] = tostring(cur.tag or '')
    parts[#parts + 1] = '\0'
    parts[#parts + 1] = tostring(attrs.id or '')
    parts[#parts + 1] = '\0'
    parts[#parts + 1] = tostring(attrs.class or '')
    local keys = {}
    for k in pairs(attrs) do
      if k ~= 'id' and k ~= 'class' then
        keys[#keys + 1] = k
      end
    end
    table.sort(keys)
    for _, k in ipairs(keys) do
      parts[#parts + 1] = '\1'
      parts[#parts + 1] = tostring(k)
      parts[#parts + 1] = '='
      parts[#parts + 1] = tostring(attrs[k])
    end
    parts[#parts + 1] = '\2'
    cur = cur.parent
  end
  local key = table.concat(parts)
  if #key > 2048 then
    return nil
  end
  return key
end

CSS.decls = function(sheet, el)
  if sheet.count == 0 then
    return nil
  end
  local node = match_node(el)
  local key = node_key(node)
  local hit = key and sheet.cache[key]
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
        if Selector.match(node, rule) then
          found[#found + 1] = rule
        end
      end
    end
  end
  consider(sheet.general.all)
  consider(sheet.by_tag[node.tag])
  if node.attrs.id then
    consider(sheet.by_id[node.attrs.id])
  end
  if node.attrs.class then
    for c in node.attrs.class:gmatch('%S+') do
      consider(sheet.by_class[c])
    end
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
  if key then
    if sheet.caches >= 128 then
      sheet.cache, sheet.caches = {}, 0
    end
    sheet.cache[key] = props or false
    sheet.caches = sheet.caches + 1
  end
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
