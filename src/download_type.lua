local Type = {}

local function header(headers, name)
  if not headers then
    return nil
  end
  for k, v in pairs(headers) do
    if tostring(k):lower() == name then
      return tostring(v)
    end
  end
  return nil
end

function Type.content_type(headers)
  local value = header(headers, 'content-type')
  if not value then
    return ''
  end
  return ((value:match('^%s*([^;]+)') or ''):gsub('%s+$', '')):lower()
end

function Type.is_renderable(ctype)
  ctype = tostring(ctype or ''):lower()
  if ctype == '' then
    return true
  end
  if ctype:sub(1, 5) == 'text/' then
    return true
  end
  if ctype == 'application/xhtml+xml' or ctype == 'application/xml' or ctype == 'application/json' then
    return true
  end
  return ctype:match('^application/[%w%.%+%-]+%+xml$') ~= nil
end

function Type.parse_disposition(value)
  local kind, params = '', {}
  if type(value) ~= 'string' then
    return kind, params
  end
  kind = (value:match('^%s*([%w%-_]+)') or ''):lower()
  local n = #value
  local i = value:find(';', 1, true) or (n + 1)
  while i <= n do
    i = i + 1
    while i <= n and value:sub(i, i):match('%s') do
      i = i + 1
    end
    local name, at = value:match('^([%w%*%-_]+)%s*=%s*()', i)
    if not name then
      break
    end
    name = name:lower()
    local val
    local q = value:sub(at, at)
    if q == '"' or q == "'" then
      local j, buf = at + 1, {}
      while j <= n do
        local c = value:sub(j, j)
        if c == '\\' and j < n then
          j = j + 1
          buf[#buf + 1] = value:sub(j, j)
        elseif c == q then
          break
        else
          buf[#buf + 1] = c
        end
        j = j + 1
      end
      val = table.concat(buf)
      i = value:find(';', j, true) or (n + 1)
    else
      local stop = value:find(';', at, true)
      val = (value:sub(at, (stop and stop - 1) or n):gsub('%s+$', ''))
      i = stop or (n + 1)
    end
    if params[name] == nil and #val <= 2048 then
      params[name] = val
    end
  end
  return kind, params
end

function Type.disposition(headers)
  return Type.parse_disposition(header(headers, 'content-disposition'))
end

function Type.should_save(headers, force)
  if force then
    return true
  end
  local kind = Type.disposition(headers)
  if kind == 'attachment' then
    return true
  end
  return not Type.is_renderable(Type.content_type(headers))
end

function Type.size_text(n)
  n = tonumber(n) or 0
  if n >= 1048576 then
    return string.format('%.1f MB', n / 1048576)
  end
  if n >= 1024 then
    return string.format('%.1f KB', n / 1024)
  end
  return tostring(math.floor(n)) .. ' B'
end

return Type
