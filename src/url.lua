-- URL resolution and input normalization.
local URL = {}

local normalize = function(segs)
  local out = {}
  for _, seg in ipairs(segs) do
    if seg == '..' then
      table.remove(out)
    elseif seg ~= '.' and seg ~= '' then
      out[#out + 1] = seg
    end
  end
  return out
end

local split = function(s)
  local out = {}
  for part in (s or ''):gmatch('[^/]+') do
    out[#out + 1] = part
  end
  return out
end

local cache_base, cache_scheme, cache_auth, cache_path, cache_dir

local parse_base = function(base)
  if base == cache_base then
    return cache_scheme, cache_auth, cache_path, cache_dir
  end
  local scheme, auth, path = (base or ''):match('^(%a[%w+.-]*)://([^/?#]*)([^#]*)')
  cache_base, cache_scheme, cache_auth, cache_path = base, scheme, auth, path
  cache_dir = scheme and (path:match('^(.*/)') or '/') or nil
  return cache_scheme, cache_auth, cache_path, cache_dir
end

function URL.resolve(base, href)
  if not href or href == '' then
    return base
  end
  local colon = href:find(':', 1, true)
  if colon and href:match('^%a[%w+.-]*:') then
    return href
  end
  local scheme, auth, path, dir = parse_base(base)
  if not scheme then
    return href
  end
  if href:sub(1, 2) == '//' then
    return scheme .. ':' .. href
  end
  if href:sub(1, 1) == '/' then
    return scheme .. '://' .. auth .. href
  end
  local switch = href:sub(1, 1)
  if switch == '?' or switch == '#' then
    local keep = switch == '?' and path:gsub('[?#].*$', '') or path:gsub('#.*$', '')
    return scheme .. '://' .. auth .. keep .. href
  end
  local joined = dir .. href
  local tail = joined:match('([?#].*)$') or ''
  local body = joined:sub(1, #joined - #tail)
  if not body:find('//', 1, true) and not body:find('/.', 1, true) then
    return scheme .. '://' .. auth .. body .. tail
  end
  local segs = normalize(split(body))
  local slash = body:sub(-1) == '/' and #segs > 0 and '/' or ''
  return scheme .. '://' .. auth .. '/' .. table.concat(segs, '/') .. slash .. tail
end

function URL.trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

function URL.urlencode(s)
  return (tostring(s):gsub('[^%w%-%._~]', function(c)
    return string.format('%%%02X', c:byte())
  end))
end

function URL.origin(url)
  return (tostring(url or ''):match('^(%a+://[^/?#]+)'))
end

function URL.host(url)
  local authority = tostring(url or ''):match('^%a[%w+.-]*://([^/?#]+)')
  if not authority then
    return nil
  end
  authority = authority:gsub('^.*@', ''):lower()
  if authority == '' then
    return nil
  end
  return authority
end

function URL.without_fragment(url)
  return (tostring(url or ''):gsub('#.*$', ''))
end

function URL.scheme(url)
  return (tostring(url or ''):match('^(%a[%w+.-]*)://'))
end

function URL.is_web(url)
  local scheme = URL.scheme(url)
  return scheme == 'http' or scheme == 'https'
end

function URL.absolute(base, href)
  if type(href) ~= 'string' then
    return nil
  end
  href = URL.trim(href)
  if href == '' or href:sub(1, 1) == '#' then
    return nil
  end
  local lower = href:lower()
  for _, bad in ipairs({ 'javascript:', 'mailto:', 'tel:', 'data:', 'about:', 'blob:' }) do
    if lower:sub(1, #bad) == bad then
      return nil
    end
  end
  local out = URL.without_fragment(URL.resolve(base, href))
  if URL.is_web(out) then
    return out
  end
  return nil
end

function URL.normalize_url(text)
  local s = URL.trim(text)
  if s == '' then
    return nil
  end
  local scheme, rest = s:match('^(%a[%w+.-]*)://(.*)$')
  if scheme then
    scheme = scheme:lower()
    if scheme ~= 'http' and scheme ~= 'https' then
      return nil
    end
    local host = rest:match('^([^/?#]+)')
    if not host or host == '' then
      return nil
    end
    return URL.without_fragment(s)
  end
  if s:sub(1, 2) == '//' then
    local host = s:sub(3):match('^([^/?#]+)')
    if not host or host == '' then
      return nil
    end
    return 'https:' .. URL.without_fragment(s)
  end
  if s:find('%s') then
    return nil
  end
  local host = s:match('^([^/?#]+)') or ''
  if host == '' or host:sub(1, 1) == '.' then
    return nil
  end
  local lower = host:lower()
  if lower == 'localhost' or lower:match('^localhost:') then
    return 'http://' .. URL.without_fragment(s)
  end
  if s:match('^[%a][%w+.-]*:') then
    local prefix = s:match('^([^:]+):')
    if prefix and not prefix:find('%.') then
      return nil
    end
  end
  if not host:find('%.') then
    return nil
  end
  return 'https://' .. URL.without_fragment(s)
end

function URL.normalize_input(text, search)
  local s = URL.trim(text)
  if s == '' then
    return nil
  end
  local target = URL.normalize_url(s)
  if target then
    return target
  end
  if type(search) == 'function' then
    return search(s)
  end
  return nil
end

function URL.query(pairs)
  local parts = {}
  for _, pair in ipairs(pairs or {}) do
    if pair[1] and pair[1] ~= '' then
      parts[#parts + 1] = URL.urlencode(pair[1]) .. '=' .. URL.urlencode(pair[2] or '')
    end
  end
  return table.concat(parts, '&')
end

return URL
