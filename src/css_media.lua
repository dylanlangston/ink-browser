local Media = {}

local function trim(s)
  local out = tostring(s or '')
  out = out:gsub('^%s+', '')
  out = out:gsub('%s+$', '')
  return out
end

local function media_length(token)
  token = trim(token):lower()
  local n, unit = token:match('^([+-]?%d*%.?%d+)([%a%%]*)$')
  n = tonumber(n)
  if not n then
    return nil
  end
  if unit == '' or unit == 'px' then
    return n
  elseif unit == 'em' or unit == 'rem' then
    return n * 16
  elseif unit == 'pt' then
    return n * 96 / 72
  elseif unit == 'in' then
    return n * 96
  elseif unit == 'cm' then
    return n * 96 / 2.54
  elseif unit == 'mm' then
    return n * 96 / 25.4
  end
  return nil
end

local function eval_feature(raw, opts)
  local name, value = trim(raw):lower():match('^([%w%-_]+)%s*:%s*(.-)$')
  if not name then
    return false
  end
  local width = tonumber(opts.width) or 480
  local height = tonumber(opts.height) or 800
  if name == 'max-width' or name == 'max-device-width' then
    local v = media_length(value)
    return v ~= nil and width <= v + 0.001
  elseif name == 'min-width' or name == 'min-device-width' then
    local v = media_length(value)
    return v ~= nil and width >= v - 0.001
  elseif name == 'max-height' or name == 'max-device-height' then
    local v = media_length(value)
    return v ~= nil and height <= v + 0.001
  elseif name == 'min-height' or name == 'min-device-height' then
    local v = media_length(value)
    return v ~= nil and height >= v - 0.001
  elseif name == 'orientation' then
    return (value == 'portrait' and height >= width) or (value == 'landscape' and width > height)
  elseif name == 'prefers-color-scheme' then
    return opts.color_scheme ~= nil and opts.color_scheme == value
  elseif name == 'min-device-pixel-ratio' or name == '-webkit-min-device-pixel-ratio' then
    local v = tonumber(trim(value))
    return v ~= nil and (tonumber(opts.pixel_ratio) or 1) >= v
  elseif name == 'max-device-pixel-ratio' or name == '-webkit-max-device-pixel-ratio' then
    local v = tonumber(trim(value))
    return v ~= nil and (tonumber(opts.pixel_ratio) or 1) <= v
  end
  return false
end

local function query_matches(query, opts)
  query = trim(query):lower()
  if query == '' then
    return false
  end
  local negate = false
  if query:match('^not%s+') then
    negate = true
    query = query:gsub('^not%s+', '', 1)
  end
  query = query:gsub('^only%s+', '', 1)
  local head = query:match('^([%w%-_]+)') or ''
  local type_ok = true
  local type_names = {
    screen = true,
    all = true,
    handheld = true,
    print = false,
    speech = false,
    tty = false,
    tv = false,
  }
  local rest = query
  if head ~= '' and type_names[head] ~= nil then
    type_ok = type_names[head]
    rest = query:sub(#head + 1)
  elseif head ~= '' and not query:match('^%(') then
    type_ok = false
    rest = query:sub(#head + 1)
  end
  if not type_ok then
    return negate
  end
  local features = 0
  local pos = 1
  while true do
    local open = rest:find('(', pos, true)
    if not open then
      break
    end
    local close = rest:find(')', open + 1, true)
    if not close then
      return negate
    end
    features = features + 1
    if not eval_feature(rest:sub(open + 1, close - 1), opts) then
      return negate
    end
    pos = close + 1
  end
  if features == 0 and not trim(rest):match('^$') then
    return negate
  end
  return not negate
end

local function split_queries(text)
  local out, cur, depth = {}, {}, 0
  for i = 1, #text do
    local c = text:sub(i, i)
    if c == '(' then
      depth = depth + 1
    elseif c == ')' then
      depth = math.max(0, depth - 1)
    end
    if c == ',' and depth == 0 then
      out[#out + 1] = table.concat(cur)
      cur = {}
    else
      cur[#cur + 1] = c
    end
  end
  out[#out + 1] = table.concat(cur)
  return out
end

function Media.matches(text, opts)
  if not opts or not opts.width then
    return false
  end
  for _, query in ipairs(split_queries(tostring(text or ''))) do
    if query_matches(query, opts) then
      return true
    end
  end
  return false
end

function Media.attr_allows(text, opts)
  if not text or text == '' then
    return true
  end
  if not opts or not opts.width then
    return true
  end
  return Media.matches(text, opts)
end

return Media
