local Parse = {}

local MONTHS = {
  jan = 1,
  feb = 2,
  mar = 3,
  apr = 4,
  may = 5,
  jun = 6,
  jul = 7,
  aug = 8,
  sep = 9,
  oct = 10,
  nov = 11,
  dec = 12,
}

local function days_from_civil(y, m, d)
  if m <= 2 then
    y = y - 1
  end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

function Parse.date(s)
  if type(s) ~= 'string' then
    return nil
  end
  s = s:match('^%s*(.-)%s*$')
  local d, mon, y, h, mi, sec = s:match('^%a+,?%s*(%d%d?)%s+([%a]+)%s+(%d%d%d%d)%s+(%d%d?):(%d%d):(%d%d)')
  if not d then
    d, mon, y, h, mi, sec = s:match('^%a+,?%s*(%d%d?)-([%a]+)-(%d%d)%s+(%d%d?):(%d%d):(%d%d)')
    if d then
      y = tonumber(y)
      if y < 70 then
        y = y + 2000
      else
        y = y + 1900
      end
    end
  end
  if not d then
    mon, d, h, mi, sec, y = s:match('^%a+%s+([%a]+)%s+(%d%d?)%s+(%d%d?):(%d%d):(%d%d)%s+(%d%d%d%d)')
  end
  if not d then
    return nil
  end
  local month = MONTHS[tostring(mon):lower():sub(1, 3)]
  if not month then
    return nil
  end
  y, d, h, mi, sec = tonumber(y), tonumber(d), tonumber(h), tonumber(mi), tonumber(sec)
  if not (y and d and h and mi and sec) or d < 1 or d > 31 or h > 23 or mi > 59 or sec > 60 then
    return nil
  end
  return days_from_civil(y, month, d) * 86400 + h * 3600 + mi * 60 + sec
end

function Parse.url_parts(url)
  local scheme, auth, path = tostring(url or ''):match('^(%a[%w+.-]*)://([^/?#]*)([^#]*)')
  if not scheme then
    return nil
  end
  auth = auth:gsub('^.*@', '')
  local host
  if auth:sub(1, 1) == '[' then
    host = auth:match('^(%[[^%]]+%])') or auth
  else
    host = auth:gsub(':%d+$', '')
  end
  host = host:lower()
  path = path:match('^[^?#]*') or '/'
  if path == '' then
    path = '/'
  end
  return host, path, scheme:lower()
end

local function is_ip(host)
  return host:find(':', 1, true) ~= nil or host:match('^%d+%.%d+%.%d+%.%d+$') ~= nil
end

function Parse.domain_match(host, domain, host_only)
  if host_only or is_ip(host) then
    return host == domain
  end
  return host == domain or host:sub(-#domain - 1) == '.' .. domain
end

function Parse.path_match(req_path, cookie_path)
  if req_path == cookie_path then
    return true
  end
  if req_path:sub(1, #cookie_path) ~= cookie_path then
    return false
  end
  return cookie_path:sub(-1) == '/' or req_path:sub(#cookie_path + 1, #cookie_path + 1) == '/'
end

function Parse.default_path(path)
  if not path or path:sub(1, 1) ~= '/' then
    return '/'
  end
  local last = 0
  for i = 1, #path do
    if path:sub(i, i) == '/' then
      last = i
    end
  end
  if last <= 1 then
    return '/'
  end
  return path:sub(1, last - 1)
end

function Parse.split_fields(line)
  local out, at = {}, 1
  while true do
    local tab = line:find('\t', at, true)
    if not tab then
      out[#out + 1] = line:sub(at)
      break
    end
    out[#out + 1] = line:sub(at, tab - 1)
    at = tab + 1
  end
  return out
end

return Parse
