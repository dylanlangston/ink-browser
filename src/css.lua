-- Small CSS subset: compound selectors and layout-relevant declarations.
local CSS = {}

CSS.PROPS = {
  ['display'] = true,
  ['visibility'] = true,
  ['font-size'] = true,
  ['text-align'] = true,
  ['white-space'] = true,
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

local function parse_decls(text)
  local props = nil
  for part in (text or ''):gmatch('[^;]+') do
    local name, value = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
    if name then
      name = name:lower()
      value = value:gsub('%s*!important%s*$', ''):lower()
      if CSS.PROPS[name] then
        props = props or {}
        props[name] = trim(value)
      end
    end
  end
  return props
end

CSS.inline = function(text)
  return parse_decls(text)
end

local function parse_selector(sel)
  sel = trim(sel)
  if sel == '' or sel:find('[%s>+~:%[%]@%*]') then
    return nil
  end
  local tag = sel:match('^([%a][%w%-]*)')
  local rest = sel
  if tag then
    tag = tag:lower()
    rest = sel:sub(#tag + 1)
  end
  local id, classes = nil, nil
  while #rest > 0 do
    local c = rest:sub(1, 1)
    local name
    if c == '#' then
      name = rest:match('^#([%w%-_]+)')
      if not name then
        return nil
      end
      id = name
      rest = rest:sub(#name + 2)
    elseif c == '.' then
      name = rest:match('^%.([%w%-_]+)')
      if not name then
        return nil
      end
      classes = classes or {}
      classes[#classes + 1] = name
      rest = rest:sub(#name + 2)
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
