local Pattern = {}

Pattern.MAX_RULE_LEN = 512

local MAGIC = '^$()%.[]*+-?'

function Pattern.trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

function Pattern.host_of(url)
  local host = tostring(url or ''):lower():match('^%a[%w+.-]*://([^/?#]*)')
  if not host then
    return nil
  end
  host = host:gsub('^[^@]*@', ''):gsub(':%d+$', ''):gsub('%.$', '')
  if host == '' then
    return nil
  end
  return host
end

function Pattern.valid_host(host)
  if type(host) ~= 'string' then
    return false
  end
  host = host:lower():gsub('%.$', '')
  if #host < 3 or #host > 253 or not host:find('.', 1, true) then
    return false
  end
  if host:find('[^%a%d%.%-]') or host:sub(1, 1) == '.' or host:find('..', 1, true) then
    return false
  end
  if host:find('-.', 1, true) or host:find('.-', 1, true) or host:sub(-1) == '-' then
    return false
  end
  local count = 0
  for label in host:gmatch('[^.]+') do
    count = count + 1
    if #label > 63 then
      return false
    end
  end
  local last = host:match('([^.]+)$') or ''
  if last:match('^%d+$') then
    return false
  end
  return count >= 2
end

function Pattern.host_suffix(host, suffix)
  if not host or not suffix then
    return false
  end
  if host == suffix then
    return true
  end
  return #host > #suffix and host:sub(-#suffix - 1) == '.' .. suffix
end

function Pattern.in_host_set(set, host)
  if type(set) ~= 'table' or not host then
    return false
  end
  local at = host
  while at do
    if set[at] then
      return true
    end
    local dot = at:find('.', 1, true)
    if not dot then
      break
    end
    at = at:sub(dot + 1)
  end
  return false
end

function Pattern.context(url)
  local raw = tostring(url or ''):lower()
  local host = Pattern.host_of(raw)
  if not host then
    return nil
  end
  local no_frag = raw:gsub('#.*$', '')
  local rest = raw:match('^%a[%w+.-]*://[^/?#]*(.*)$') or ''
  local path = rest:match('^([^?#]*)') or ''
  local query = rest:match('%?([^#]*)') or ''
  local path_query = path
  if query ~= '' then
    path_query = path_query .. '?' .. query
  end
  return {
    raw = raw,
    url = no_frag,
    host = host,
    path = path,
    query = query,
    path_query = path_query,
  }
end

local function escape_part(part)
  local out = {}
  for i = 1, #part do
    local c = part:sub(i, i)
    if c == '^' then
      out[#out + 1] = '[^%w_%-%.]'
    elseif MAGIC:find(c, 1, true) then
      out[#out + 1] = '%' .. c
    else
      out[#out + 1] = c
    end
  end
  return table.concat(out)
end

local function split_parts(pattern)
  local parts, start = {}, 1
  while true do
    local star = pattern:find('*', start, true)
    if not star then
      parts[#parts + 1] = escape_part(pattern:sub(start))
      break
    end
    parts[#parts + 1] = escape_part(pattern:sub(start, star - 1))
    start = star + 1
  end
  return parts
end

local function match_parts(target, parts, anchor_start, anchor_end)
  local pos = 1
  for i, part in ipairs(parts) do
    local s, e
    if part == '' then
      s, e = pos, pos - 1
    else
      s, e = target:find(part, pos)
    end
    if not s or (i == 1 and anchor_start and s ~= 1) then
      return false
    end
    pos = e + 1
  end
  if anchor_end and pos ~= #target + 1 then
    return false
  end
  return true
end

local function match_pattern(rule, target)
  if type(target) ~= 'string' then
    return false
  end
  return match_parts(target, rule.parts, rule.anchor_start, rule.anchor_end)
end

function Pattern.compile_network(filter)
  filter = Pattern.trim(tostring(filter or ''):lower())
  if filter == '' or #filter > Pattern.MAX_RULE_LEN or filter:find('$', 1, true) then
    return nil
  end
  if filter:sub(1, 2) == '@@' then
    filter = filter:sub(3)
  end
  if filter == '' or not filter:find('%w') then
    return nil
  end
  if filter:sub(1, 2) == '||' then
    local body = filter:sub(3)
    local host, rest = body:match('^([^/^?*:]+)(.*)$')
    if not host then
      return nil
    end
    host = host:gsub('%.$', '')
    if not Pattern.valid_host(host) or rest:sub(1, 1) == ':' then
      return nil
    end
    if rest == '' or rest == '^' then
      return { kind = 'host', host = host }
    end
    if rest:sub(1, 1) == '/' then
      return {
        kind = 'domain',
        host = host,
        tail = {
          parts = split_parts(rest),
          anchor_start = true,
          anchor_end = false,
          target = 'rest',
        },
      }
    end
    if rest:sub(1, 1) == '^' then
      local tail = rest:sub(2)
      if tail == '' then
        return { kind = 'host', host = host }
      end
      return {
        kind = 'domain',
        host = host,
        tail = {
          parts = split_parts(tail),
          anchor_start = false,
          anchor_end = false,
          target = 'rest',
        },
      }
    end
    return nil
  end
  if filter:sub(1, 1) == '|' then
    local body = filter:sub(2)
    local anchor_end = false
    if body:sub(-1) == '|' then
      body = body:sub(1, -2)
      anchor_end = true
    end
    if body == '' then
      return nil
    end
    return {
      kind = 'pattern',
      target = 'url',
      parts = split_parts(body),
      anchor_start = true,
      anchor_end = anchor_end,
    }
  end
  if filter:sub(1, 1) == '/' then
    return {
      kind = 'pattern',
      target = 'path',
      parts = split_parts(filter),
      anchor_start = false,
      anchor_end = false,
    }
  end
  if not filter:find('[*?^/]') and Pattern.valid_host(filter) then
    return { kind = 'host', host = filter }
  end
  return {
    kind = 'pattern',
    target = 'url',
    parts = split_parts(filter),
    anchor_start = false,
    anchor_end = false,
  }
end

function Pattern.match_rule(rule, ctx)
  if not rule or not ctx then
    return false
  end
  if rule.kind == 'host' then
    return Pattern.host_suffix(ctx.host, rule.host)
  end
  if rule.kind == 'domain' then
    if not Pattern.host_suffix(ctx.host, rule.host) then
      return false
    end
    if not rule.tail then
      return true
    end
    return match_pattern(rule.tail, ctx.path_query)
  end
  if rule.kind == 'pattern' then
    if rule.target == 'path' then
      return match_pattern(rule, ctx.path)
    end
    if rule.target == 'rest' then
      return match_pattern(rule, ctx.path_query)
    end
    return match_pattern(rule, ctx.url)
  end
  return false
end

return Pattern
