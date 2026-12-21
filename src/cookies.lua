local Parse = dofile('src/cookies/parse.lua')
local Store = dofile('src/cookies/store.lua')

local Cookies = {}

Cookies.FILE = Store.FILE
Cookies.MAX_COOKIES = Store.MAX_COOKIES
Cookies.MAX_PER_HOST = Store.MAX_PER_HOST
Cookies.MAX_NAME = Store.MAX_NAME
Cookies.MAX_VALUE = Store.MAX_VALUE
Cookies.MAX_PATH = Store.MAX_PATH
Cookies.MAX_DOMAIN = Store.MAX_DOMAIN
Cookies.MAX_HEADER = Store.MAX_HEADER
Cookies.MAX_FILE = Store.MAX_FILE
Cookies.FALLBACK_EPOCH = Store.FALLBACK_EPOCH
Cookies.parse_date = Parse.date

local function truthy_attr(v)
  return v == true or (type(v) == 'string' and v ~= '' and v:lower() ~= 'false')
end

local function parse_set_cookie(ctx, state, url, header, from_document)
  if type(header) ~= 'string' or header == '' or #header > 4096 then
    return false
  end
  if header:find('[%z\r\n]') then
    return false
  end
  local host, req_path = Parse.url_parts(url)
  if not host then
    return false
  end
  local first, rest = header:match('^([^;]*)(.*)$')
  local name, value = first:match('^%s*([^=;%s]+)%s*=%s*(.-)%s*$')
  if not name or name == '' or #name > Store.MAX_NAME or #value > Store.MAX_VALUE then
    return false
  end
  if name:find('[%s%c;=,]') or value:find('[%z]') then
    return false
  end
  local attrs = {}
  for part in rest:gmatch(';([^;]*)') do
    local k, v = part:match('^%s*([%w%-]+)%s*=%s*(.-)%s*$')
    if k then
      attrs[k:lower()] = v
    else
      local flag = part:match('^%s*([%w%-]+)%s*$')
      if flag then
        attrs[flag:lower()] = true
      end
    end
  end
  local host_only, domain = true, host
  if type(attrs.domain) == 'string' then
    local d = attrs.domain:lower():gsub('^%.', '')
    if d == '' or #d > Store.MAX_DOMAIN or d:find('[%s%c]') or d:find('[^%w%-%._]') then
      return false
    end
    if not Parse.domain_match(host, d, false) then
      return false
    end
    host_only, domain = false, d
  end
  local path = Parse.default_path(req_path)
  if type(attrs.path) == 'string' and attrs.path:sub(1, 1) == '/' and #attrs.path <= Store.MAX_PATH then
    path = attrs.path
  end
  local secure = truthy_attr(attrs.secure)
  local http_only = (not from_document) and truthy_attr(attrs.httponly)
  local delete, expires, expires_mono = false, nil, nil
  local max_age = type(attrs['max-age']) == 'string' and tonumber(attrs['max-age']) or nil
  if max_age then
    if max_age ~= max_age or max_age <= 0 then
      delete = true
    else
      expires_mono = Store.clock_ms(ctx) + math.floor(max_age * 1000)
    end
  elseif type(attrs.expires) == 'string' then
    local date = Parse.date(attrs.expires)
    if date then
      if date <= Store.now_epoch(state, ctx) then
        delete = true
      else
        expires = date
      end
    end
  end
  if delete then
    if Store.remove_matching(state, name, domain, path) then
      Store.persist(ctx, state)
    end
    return true
  end
  Store.remove_matching(state, name, domain, path)
  local count = 0
  for _, e in ipairs(state.entries) do
    if e.domain == domain then
      count = count + 1
    end
  end
  if count >= Store.MAX_PER_HOST then
    Store.find_oldest(state, domain)
  end
  if #state.entries >= Store.MAX_COOKIES then
    Store.find_oldest(state)
  end
  state.seq = state.seq + 1
  state.entries[#state.entries + 1] = {
    name = name,
    value = value,
    domain = domain,
    host_only = host_only,
    path = path,
    secure = secure,
    http_only = http_only,
    expires = expires,
    expires_mono = expires_mono,
    seq = state.seq,
  }
  Store.persist(ctx, state)
  return true
end

function Cookies.capture(ctx, url, headers)
  if type(headers) ~= 'table' then
    return
  end
  local state = Store.ensure(ctx)
  local dates, cookies = {}, {}
  for k, v in pairs(headers) do
    local lk = tostring(k):lower()
    if lk == 'date' and type(v) == 'string' then
      dates[#dates + 1] = v
    elseif lk == 'set-cookie' then
      if type(v) == 'table' then
        for _, item in ipairs(v) do
          cookies[#cookies + 1] = item
        end
      elseif type(v) == 'string' then
        cookies[#cookies + 1] = v
      end
    end
  end
  for _, d in ipairs(dates) do
    Store.observe_date(state, ctx, d)
  end
  for _, c in ipairs(cookies) do
    parse_set_cookie(ctx, state, url, c, false)
  end
end

local function collect(state, ctx, url, for_document)
  local host, req_path, scheme = Parse.url_parts(url)
  if not host then
    return nil
  end
  local secure_ok = scheme == 'https'
  local items = {}
  for _, e in ipairs(state.entries) do
    if
      (not e.secure or secure_ok)
      and (not for_document or not e.http_only)
      and Parse.domain_match(host, e.domain, e.host_only)
      and Parse.path_match(req_path, e.path)
      and not Store.expired(state, ctx, e)
    then
      items[#items + 1] = e
    end
  end
  table.sort(items, function(a, b)
    if #a.path ~= #b.path then
      return #a.path > #b.path
    end
    return a.seq < b.seq
  end)
  return items
end

local function join_items(items)
  if not items then
    return nil
  end
  local parts, total = {}, 0
  for _, e in ipairs(items) do
    local pair = e.name .. '=' .. e.value
    local add = #pair + (#parts > 0 and 2 or 0)
    if total + add > Store.MAX_HEADER then
      break
    end
    parts[#parts + 1] = pair
    total = total + add
  end
  return table.concat(parts, '; ')
end

function Cookies.header(ctx, url)
  local state = Store.ensure(ctx)
  local text = join_items(collect(state, ctx, url, false))
  if text == '' then
    return nil
  end
  return text
end

function Cookies.get_document(ctx, url)
  local state = Store.ensure(ctx)
  return join_items(collect(state, ctx, url, true)) or ''
end

function Cookies.set_document(ctx, url, text)
  local state = Store.ensure(ctx)
  return parse_set_cookie(ctx, state, url, tostring(text or ''), true)
end

function Cookies.clear(ctx)
  local state = Store.ensure(ctx)
  state.entries = {}
  state.seq = 0
  Store.persist(ctx, state)
  return true
end

return Cookies
