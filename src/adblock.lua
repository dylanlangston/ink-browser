-- Static ad/tracker matching for subresources and common ad containers.
local Rules = dofile('src/adblock/rules.lua')

local Adblock = {}

local function set_of(list)
  local out = {}
  for _, value in ipairs(list or {}) do
    out[value] = true
  end
  return out
end

local HOSTS = set_of(Rules.hosts)
local QUERY = set_of(Rules.query)
local CLASSES = set_of(Rules.classes)
local IDS = set_of(Rules.ids)
local ATTRS = set_of(Rules.attrs)
local PREFIXES = Rules.query_prefixes or {}
local STRUCTURAL = { html = true, head = true, body = true, title = true, main = true }

local function host_of(url)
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

local function host_blocked(host, page_host)
  if host == page_host then
    return false
  end
  local at = host
  while at do
    if HOSTS[at] then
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

local function query_blocked(query)
  if query == '' then
    return false
  end
  for part in query:gmatch('[^&]+') do
    local key = part:match('^([^=]+)') or part
    if QUERY[key] then
      return true
    end
    for _, prefix in ipairs(PREFIXES) do
      if key:sub(1, #prefix) == prefix then
        return true
      end
    end
  end
  return false
end

function Adblock.enabled(settings)
  return not (settings and settings.adblock == false)
end

function Adblock.match(url, opts)
  opts = opts or {}
  if opts.enabled == false then
    return false
  end
  local host = host_of(url)
  if not host then
    return false
  end
  local page_host = opts.page_url and host_of(opts.page_url) or nil
  if host_blocked(host, page_host) then
    return true
  end
  local lower = tostring(url):lower()
  local rest = lower:match('^%a[%w+.-]*://[^/?#]*(.*)$') or ''
  local path = rest:match('^([^?#]*)') or ''
  local query = rest:match('%?([^#]*)') or ''
  local path_match = path .. '/'
  for _, pattern in ipairs(Rules.paths) do
    if path_match:find(pattern, 1, true) then
      return true
    end
  end
  if
    host == 'wikimedia.org'
    or host:sub(-14) == '.wikimedia.org'
    or host == 'wikipedia.org'
    or host:sub(-14) == '.wikipedia.org'
  then
    return false
  end
  return query_blocked(query)
end

function Adblock.hidden(tag, attrs, classes)
  tag = tostring(tag or ''):lower()
  if STRUCTURAL[tag] then
    return false
  end
  if attrs then
    for name in pairs(ATTRS) do
      if attrs[name] ~= nil then
        return true
      end
    end
    if attrs.id and IDS[tostring(attrs.id):lower()] then
      return true
    end
  end
  for _, class in ipairs(classes or {}) do
    if CLASSES[tostring(class):lower()] then
      return true
    end
  end
  return false
end

return Adblock
