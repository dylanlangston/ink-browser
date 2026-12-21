-- Static ad/tracker matching with optional downloaded rules and user lists.
if package and package.loaded and package.loaded['src/adblock.lua'] then
  return package.loaded['src/adblock.lua']
end

local Rules = dofile('src/adblock/rules.lua')
local Pattern = dofile('src/adblock/pattern.lua')
local Lists = dofile('src/adblock/lists.lua')
local Parse = dofile('src/adblock/parse.lua')

local Adblock = {}

local function set_of(list)
  local out = {}
  for _, value in ipairs(list or {}) do
    out[value] = true
  end
  return out
end

local BUILTIN = Rules.empty()
local HOSTS, QUERY, CLASSES, IDS, ATTRS, PREFIXES = {}, {}, {}, {}, {}, {}
local STRUCTURAL = { html = true, head = true, body = true, title = true, main = true }

local function set_builtin(rules)
  BUILTIN = rules or Rules.empty()
  HOSTS = set_of(BUILTIN.hosts)
  QUERY = set_of(BUILTIN.query)
  CLASSES = set_of(BUILTIN.classes)
  IDS = set_of(BUILTIN.ids)
  ATTRS = set_of(BUILTIN.attrs)
  PREFIXES = BUILTIN.query_prefixes or {}
end

local active = Parse.empty()

function Adblock.load(ctx)
  set_builtin(Rules.load(ctx))
  return Adblock
end

function Adblock.set_builtin(rules)
  set_builtin(rules)
  return Adblock
end

local function host_blocked(host, page_host)
  if host == page_host then
    return false
  end
  return Pattern.in_host_set(HOSTS, host)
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

local function is_wikimedia(host)
  return host == 'wikimedia.org'
    or host:sub(-14) == '.wikimedia.org'
    or host == 'wikipedia.org'
    or host:sub(-14) == '.wikipedia.org'
end

local function exception_allowed(ctx)
  if Pattern.in_host_set(active.exception_hosts, ctx.host) then
    return true
  end
  for _, rule in ipairs(active.exceptions) do
    if Pattern.match_rule(rule, ctx) then
      return true
    end
  end
  return false
end

local function whitelisted(settings, ctx)
  return settings ~= nil and Lists.match(settings.adblock_whitelist, ctx)
end

function Adblock.set_rules(rules)
  active = rules or Parse.empty()
  return active
end

function Adblock.rules()
  return active
end

function Adblock.enabled(settings)
  return not (settings and settings.adblock == false)
end

function Adblock.match(url, opts)
  opts = opts or {}
  if opts.enabled == false then
    return false
  end
  local ctx = Pattern.context(url)
  if not ctx then
    return false
  end
  local settings = opts.settings
  if whitelisted(settings, ctx) or exception_allowed(ctx) then
    return false
  end
  if settings ~= nil and Lists.match(settings.adblock_blacklist, ctx) then
    return true
  end
  local host = ctx.host
  local page_host = opts.page_url and Pattern.host_of(opts.page_url) or nil
  if page_host ~= host and Pattern.in_host_set(active.hosts, host) then
    return true
  end
  for _, rule in ipairs(active.rules) do
    if not (rule.kind == 'domain' and host == page_host) and Pattern.match_rule(rule, ctx) then
      return true
    end
  end
  if host_blocked(host, page_host) then
    return true
  end
  local path_match = ctx.path .. '/'
  for _, pattern in ipairs(BUILTIN.paths) do
    if path_match:find(pattern, 1, true) then
      return true
    end
  end
  if is_wikimedia(host) then
    return false
  end
  return query_blocked(ctx.query)
end

function Adblock.hidden(tag, attrs, classes, opts)
  opts = opts or {}
  if opts.enabled == false then
    return false
  end
  tag = tostring(tag or ''):lower()
  if STRUCTURAL[tag] then
    return false
  end
  if opts.page_url then
    local page = Pattern.context(opts.page_url)
    if page and (whitelisted(opts.settings, page) or exception_allowed(page)) then
      return false
    end
  end
  if attrs then
    local id = attrs.id and tostring(attrs.id):lower() or nil
    if id and (active.ids[id] or IDS[id]) then
      return true
    end
    for name in pairs(ATTRS) do
      if attrs[name] ~= nil then
        return true
      end
    end
  end
  for _, class in ipairs(classes or {}) do
    local name = tostring(class):lower()
    if active.classes[name] or CLASSES[name] then
      return true
    end
  end
  return false
end

if package and package.loaded then
  package.loaded['src/adblock.lua'] = Adblock
end

return Adblock
