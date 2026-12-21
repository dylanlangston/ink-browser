if package and package.loaded and package.loaded['src/js/url_builtins.lua'] then
  return package.loaded['src/js/url_builtins.lua']
end

local V = dofile('src/js/values.lua')
local UNDEF, NULL = V.UNDEF, V.NULL

local UrlExtra = {}

local function scheme_valid(s)
  return s:match('^[%a][%w+%-%._]*$') ~= nil
end

local function encode_path(s)
  return (
    s:gsub("[^%w%-%._~!$&'()*+,;=:@/%%]", function(c)
      return string.format('%%%02X', c:byte())
    end)
  )
end

local function parse_url(str)
  local scheme, rest = str:match('^([%a][%w+%-%._]*):(.*)$')
  if not scheme or not scheme_valid(scheme) then
    return nil
  end
  scheme = scheme:lower()
  local hash = ''
  local hp = rest:find('#', 1, true)
  if hp then
    hash = rest:sub(hp)
    rest = rest:sub(1, hp - 1)
  end
  local search = ''
  local qp = rest:find('?', 1, true)
  if qp then
    search = rest:sub(qp)
    rest = rest:sub(1, qp - 1)
  end
  local has_authority = false
  local authority, pathname = nil, rest
  if rest:sub(1, 2) == '//' then
    has_authority = true
    local after = rest:sub(3)
    local slash = after:find('/', 1, true)
    if slash then
      authority = after:sub(1, slash - 1)
      pathname = after:sub(slash)
    else
      authority = after
      pathname = ''
    end
  end
  local username, password, hostname, port = '', '', '', ''
  if authority then
    local last_at = nil
    for p in authority:gmatch('()@') do
      last_at = p
    end
    local hostport = authority
    if last_at then
      local userinfo = authority:sub(1, last_at - 1)
      hostport = authority:sub(last_at + 1)
      local colon = userinfo:find(':', 1, true)
      if colon then
        username = userinfo:sub(1, colon - 1)
        password = userinfo:sub(colon + 1)
      else
        username = userinfo
      end
    end
    if hostport:sub(1, 1) == '[' then
      local close = hostport:find(']', 2, true)
      if close then
        hostname = hostport:sub(1, close)
        local tail = hostport:sub(close + 1)
        if tail:sub(1, 1) == ':' then
          port = tail:sub(2)
        end
      else
        hostname = hostport
      end
    else
      local colon = hostport:find(':', 1, true)
      if colon then
        hostname = hostport:sub(1, colon - 1)
        port = hostport:sub(colon + 1)
      else
        hostname = hostport
      end
    end
    hostname = hostname:lower()
  end
  if has_authority and pathname == '' then
    pathname = '/'
  end
  pathname = encode_path(pathname)
  return {
    scheme = scheme,
    has_authority = has_authority,
    username = username,
    password = password,
    hostname = hostname,
    port = port,
    pathname = pathname,
    search = search,
    hash = hash,
  }
end

local function authority_text(u)
  local auth = ''
  if u.has_authority then
    local userinfo = ''
    if u.username ~= '' or u.password ~= '' then
      userinfo = u.username .. (u.password ~= '' and (':' .. u.password) or '') .. '@'
    end
    auth = '//' .. userinfo .. u.hostname .. (u.port ~= '' and (':' .. u.port) or '')
  end
  return auth
end

local function url_href(u)
  local path = u.pathname
  if u.has_authority and (path == '' or path:sub(1, 1) ~= '/') then
    path = '/' .. path
  end
  return u.scheme .. ':' .. authority_text(u) .. path .. u.search .. u.hash
end

local function normalize_path(path)
  local leading = path:sub(1, 1) == '/'
  local parts = {}
  for seg in path:gmatch('[^/]+') do
    if seg == '.' then
      if not leading then
        parts[#parts + 1] = ''
      end
    elseif seg == '..' then
      if #parts > 0 and parts[#parts] ~= '..' then
        table.remove(parts)
      elseif not leading then
        parts[#parts + 1] = '..'
      end
      if leading and #parts == 0 then
        path = '/'
      end
    else
      parts[#parts + 1] = seg
    end
  end
  local out = table.concat(parts, '/')
  if leading then
    return '/' .. out
  end
  return out
end

local function resolve_url(input, base)
  local abs = parse_url(input)
  if abs then
    if abs.has_authority then
      abs.pathname = normalize_path(abs.pathname)
    end
    return abs
  end
  if not base then
    return nil
  end
  local b = parse_url(base)
  if not b then
    return nil
  end
  if input:sub(1, 2) == '//' then
    return parse_url(b.scheme .. ':' .. input)
  elseif input:sub(1, 1) == '/' then
    return parse_url(b.scheme .. ':' .. authority_text(b) .. normalize_path(input))
  elseif input:sub(1, 1) == '?' then
    return parse_url(b.scheme .. ':' .. authority_text(b) .. b.pathname .. input)
  elseif input:sub(1, 1) == '#' then
    local copy = {}
    for k, v in pairs(b) do
      copy[k] = v
    end
    copy.hash = input
    return copy
  elseif input == '' then
    local copy = {}
    for k, v in pairs(b) do
      copy[k] = v
    end
    copy.hash = ''
    return copy
  end
  local dir = b.pathname:match('^(.*/)') or '/'
  local merged = dir .. input
  local hash = ''
  local hp = merged:find('#', 1, true)
  if hp then
    hash = merged:sub(hp)
    merged = merged:sub(1, hp - 1)
  end
  local search = ''
  local qp = merged:find('?', 1, true)
  if qp then
    search = merged:sub(qp)
    merged = merged:sub(1, qp - 1)
  end
  local copy = {}
  for k, v in pairs(b) do
    copy[k] = v
  end
  copy.pathname = normalize_path(merged)
  copy.search = search
  copy.hash = hash
  return copy
end

local function pct_decode(s, plus)
  if plus then
    s = s:gsub('+', ' ')
  end
  return (s:gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end))
end

local function pct_encode(s)
  return (s:gsub('[^%w%*%-%._]', function(c)
    return string.format('%%%02X', c:byte())
  end))
end

local function parse_query(search)
  local pairs_list = {}
  local q = search or ''
  if q:sub(1, 1) == '?' then
    q = q:sub(2)
  end
  if q == '' then
    return pairs_list
  end
  local count = 0
  for part in q:gmatch('[^&]+') do
    count = count + 1
    if count > 1024 then
      break
    end
    local k, v = part:match('^([^=]*)=(.*)$')
    if not k then
      k, v = part, ''
    end
    pairs_list[#pairs_list + 1] = { pct_decode(k, true), pct_decode(v, true) }
  end
  return pairs_list
end

local function query_text(pairs_list)
  local parts = {}
  for i = 1, #pairs_list do
    local p = pairs_list[i]
    local k = pct_encode(p[1]):gsub('%%20', '+')
    local v = pct_encode(p[2]):gsub('%%20', '+')
    parts[#parts + 1] = k .. '=' .. v
  end
  return table.concat(parts, '&')
end

function UrlExtra.install(rt)
  local function native(name, fn, length)
    return V.native(rt, fn, name, length or 0)
  end
  local function put(obj, name, val)
    V.set(rt, obj, name, val)
  end
  local function method(proto, name, fn, length)
    put(proto, name, native(name, fn, length))
  end
  local function ctor_with_proto(proto, fn, name, length)
    local c = native(name, fn, length)
    put(proto, 'constructor', c)
    put(c, 'prototype', proto)
    return c
  end
  local function getter(proto, name, fn)
    proto.getters = proto.getters or {}
    proto.getters[name] = native('get ' .. name, fn, 0)
  end
  local function setter(proto, name, fn)
    proto.setters = proto.setters or {}
    proto.setters[name] = native('set ' .. name, fn, 1)
  end
  local function make_object(proto, class)
    return V.new_object(rt, proto, class or 'Object')
  end

  local iter_proto = make_object(rt.Object_proto, 'Iterator')
  method(iter_proto, 'next', function(_, this)
    local list = this._iter_list or {}
    local pos = this._iter_pos or 1
    local out = make_object(rt.Object_proto, 'Object')
    if pos <= #list then
      put(out, 'value', list[pos])
      put(out, 'done', false)
      this._iter_pos = pos + 1
    else
      put(out, 'value', UNDEF)
      put(out, 'done', true)
    end
    return out
  end, 0)
  local function make_iterator(list)
    local it = make_object(iter_proto, 'Iterator')
    it._iter_list = list
    it._iter_pos = 1
    return it
  end

  local sp_proto = make_object(rt.Object_proto, 'URLSearchParams')
  rt.URLSearchParams_proto = sp_proto
  local function sync_sp(sp)
    local owner = sp._owner
    if owner and owner._url then
      local query = query_text(sp._search_pairs)
      owner._url.search = query == '' and '' or ('?' .. query)
    end
  end
  local function new_sp(pairs_list, owner)
    local sp = make_object(sp_proto, 'URLSearchParams')
    sp._search_pairs = pairs_list
    sp._owner = owner
    return sp
  end
  local function find_param(pairs_list, name)
    for i = 1, #pairs_list do
      if pairs_list[i][1] == name then
        return i
      end
    end
    return nil
  end
  getter(sp_proto, 'size', function(_, this)
    return #(this._search_pairs or {})
  end)
  method(sp_proto, 'append', function(_, this, args)
    local pairs_list = this._search_pairs
    if #pairs_list >= 1024 then
      V.throw(rt, V.range_error(rt, 'URLSearchParams size limit exceeded'))
    end
    pairs_list[#pairs_list + 1] = { V.to_string(rt, args[1]), V.to_string(rt, args[2]) }
    sync_sp(this)
    return UNDEF
  end, 2)
  method(sp_proto, 'delete', function(_, this, args)
    local pairs_list = this._search_pairs
    local name = V.to_string(rt, args[1])
    for i = #pairs_list, 1, -1 do
      if pairs_list[i][1] == name then
        table.remove(pairs_list, i)
      end
    end
    sync_sp(this)
    return UNDEF
  end, 1)
  method(sp_proto, 'get', function(_, this, args)
    local idx = find_param(this._search_pairs, V.to_string(rt, args[1]))
    if idx then
      return this._search_pairs[idx][2]
    end
    return NULL
  end, 1)
  method(sp_proto, 'getAll', function(_, this, args)
    local name = V.to_string(rt, args[1])
    local out = V.new_array(rt)
    local pairs_list = this._search_pairs
    for i = 1, #pairs_list do
      if pairs_list[i][1] == name then
        V.array_push(out, pairs_list[i][2])
      end
    end
    return out
  end, 1)
  method(sp_proto, 'has', function(_, this, args)
    return find_param(this._search_pairs, V.to_string(rt, args[1])) ~= nil
  end, 1)
  method(sp_proto, 'set', function(_, this, args)
    local pairs_list = this._search_pairs
    local name = V.to_string(rt, args[1])
    local value = V.to_string(rt, args[2])
    local idx = find_param(pairs_list, name)
    if idx then
      pairs_list[idx][2] = value
      for i = #pairs_list, idx + 1, -1 do
        if pairs_list[i][1] == name then
          table.remove(pairs_list, i)
        end
      end
    else
      if #pairs_list >= 1024 then
        V.throw(rt, V.range_error(rt, 'URLSearchParams size limit exceeded'))
      end
      pairs_list[#pairs_list + 1] = { name, value }
    end
    sync_sp(this)
    return UNDEF
  end, 2)
  method(sp_proto, 'sort', function(_, this)
    table.sort(this._search_pairs, function(a, b)
      return a[1] < b[1]
    end)
    sync_sp(this)
    return UNDEF
  end, 0)
  method(sp_proto, 'forEach', function(_, this, args)
    local pairs_list = this._search_pairs
    for i = 1, #pairs_list do
      rt.call(args[1], args[2], { pairs_list[i][2], pairs_list[i][1], this })
    end
    return UNDEF
  end, 1)
  method(sp_proto, 'keys', function(_, this)
    local list = {}
    for i = 1, #this._search_pairs do
      list[#list + 1] = this._search_pairs[i][1]
    end
    return make_iterator(list)
  end, 0)
  method(sp_proto, 'values', function(_, this)
    local list = {}
    for i = 1, #this._search_pairs do
      list[#list + 1] = this._search_pairs[i][2]
    end
    return make_iterator(list)
  end, 0)
  method(sp_proto, 'entries', function(_, this)
    local list = {}
    for i = 1, #this._search_pairs do
      local p = this._search_pairs[i]
      list[#list + 1] = V.new_array(rt, { p[1], p[2] })
    end
    return make_iterator(list)
  end, 0)
  method(sp_proto, 'toString', function(_, this)
    return query_text(this._search_pairs)
  end, 0)
  local function init_sp(sp, arg)
    if arg == nil or arg == UNDEF then
      sp._search_pairs = {}
    elseif V.is_object(arg) and arg.class == 'URLSearchParams' then
      local copy = {}
      for i = 1, #arg._search_pairs do
        local p = arg._search_pairs[i]
        copy[#copy + 1] = { p[1], p[2] }
      end
      sp._search_pairs = copy
    elseif
      V.is_object(arg)
      and arg.class ~= 'Array'
      and not arg._iter_list
      and not arg._map_entries
      and not arg._set_entries
    then
      local pairs_list = {}
      for _, k in ipairs(V.keys(rt, arg)) do
        pairs_list[#pairs_list + 1] = { k, V.to_string(rt, V.get(rt, arg, k)) }
      end
      sp._search_pairs = pairs_list
    elseif V.is_object(arg) then
      local pairs_list = {}
      local items = V.iter_values(rt, arg, 1024)
      for i = 1, #items do
        local item = items[i]
        pairs_list[#pairs_list + 1] = {
          V.to_string(rt, V.get(rt, item, 0)),
          V.to_string(rt, V.get(rt, item, 1)),
        }
      end
      sp._search_pairs = pairs_list
    else
      sp._search_pairs = parse_query(V.to_string(rt, arg))
    end
    return sp
  end
  local function URLSearchParams_ctor(_, this, args)
    local sp = this
    if not V.is_object(sp) or sp == rt.global then
      sp = new_sp({}, nil)
    end
    sp.class = 'URLSearchParams'
    return init_sp(sp, args[1])
  end
  local URLSearchParams_fn = ctor_with_proto(sp_proto, URLSearchParams_ctor, 'URLSearchParams', 0)
  put(rt.global, 'URLSearchParams', URLSearchParams_fn)

  local url_proto = make_object(rt.Object_proto, 'URL')
  rt.URL_proto = url_proto
  local function url_prop(u, prop)
    if prop == 'href' then
      return url_href(u)
    elseif prop == 'protocol' then
      return u.scheme .. ':'
    elseif prop == 'username' then
      return u.username
    elseif prop == 'password' then
      return u.password
    elseif prop == 'hostname' then
      return u.hostname
    elseif prop == 'port' then
      return u.port
    elseif prop == 'host' then
      return u.hostname .. (u.port ~= '' and (':' .. u.port) or '')
    elseif prop == 'pathname' then
      return u.pathname
    elseif prop == 'search' then
      return u.search
    elseif prop == 'hash' then
      return u.hash
    elseif prop == 'origin' then
      if
        u.has_authority
        and (u.scheme == 'http' or u.scheme == 'https' or u.scheme == 'ws' or u.scheme == 'wss')
      then
        return u.scheme .. '://' .. u.hostname .. (u.port ~= '' and (':' .. u.port) or '')
      end
      return 'null'
    end
    return UNDEF
  end
  local URL_ctor
  local function replace_url(this, parsed)
    this._url = parsed
    this._url_params = nil
  end
  local function set_url_prop(this, prop, val)
    local u = this._url
    if not u then
      return
    end
    local s = V.to_string(rt, val)
    if prop == 'href' then
      local p = resolve_url(s, url_href(u))
      if not p then
        V.throw(rt, V.type_error(rt, 'Invalid URL'))
      end
      replace_url(this, p)
    elseif prop == 'protocol' then
      u.scheme = s:gsub(':$', ''):lower()
    elseif prop == 'username' then
      u.username = s
    elseif prop == 'password' then
      u.password = s
    elseif prop == 'hostname' then
      u.hostname = s:lower()
    elseif prop == 'port' then
      u.port = s
    elseif prop == 'host' then
      local colon = s:find(':', 1, true)
      if colon then
        u.hostname = s:sub(1, colon - 1):lower()
        u.port = s:sub(colon + 1)
      else
        u.hostname = s:lower()
        u.port = ''
      end
    elseif prop == 'pathname' then
      u.pathname = encode_path(normalize_path(s:sub(1, 1) == '/' and s or ('/' .. s)))
    elseif prop == 'search' then
      if s == '' or s == '?' then
        u.search = ''
      else
        u.search = s:sub(1, 1) == '?' and s or ('?' .. s)
      end
      if this._url_params then
        this._url_params._search_pairs = parse_query(u.search)
      end
    elseif prop == 'hash' then
      if s == '' or s == '#' then
        u.hash = ''
      else
        u.hash = s:sub(1, 1) == '#' and s or ('#' .. s)
      end
    end
  end
  local props = {
    'href',
    'protocol',
    'username',
    'password',
    'hostname',
    'port',
    'host',
    'pathname',
    'search',
    'hash',
    'origin',
  }
  for _, prop in ipairs(props) do
    getter(url_proto, prop, function(_, this)
      return url_prop(this._url, prop)
    end)
  end
  for _, prop in ipairs({
    'href',
    'protocol',
    'username',
    'password',
    'hostname',
    'port',
    'host',
    'pathname',
    'search',
    'hash',
  }) do
    setter(url_proto, prop, function(_, this, args)
      set_url_prop(this, prop, args[1])
      return UNDEF
    end)
  end
  getter(url_proto, 'searchParams', function(_, this)
    if this._url_params then
      return this._url_params
    end
    local sp = new_sp(parse_query(this._url.search), this)
    sp.class = 'URLSearchParams'
    this._url_params = sp
    return sp
  end)
  setter(url_proto, 'searchParams', function(_, this, args)
    local arg = args[1]
    if V.is_object(arg) and arg.class == 'URLSearchParams' then
      this._url_params = new_sp(parse_query('?' .. query_text(arg._search_pairs)), this)
      this._url.search = '?' .. query_text(arg._search_pairs)
    end
    return UNDEF
  end)
  method(url_proto, 'toString', function(_, this)
    return url_href(this._url)
  end, 0)
  method(url_proto, 'toJSON', function(_, this)
    return url_href(this._url)
  end, 0)
  URL_ctor = function(_, this, args)
    local input = V.to_string(rt, args[1])
    local base = nil
    if args[2] ~= nil and args[2] ~= UNDEF then
      base = V.to_string(rt, args[2])
    end
    local parsed = resolve_url(input, base)
    if not parsed then
      V.throw(rt, V.type_error(rt, 'Invalid URL'))
    end
    if parsed.has_authority then
      parsed.pathname = normalize_path(parsed.pathname)
    end
    local obj = this
    if not V.is_object(obj) or obj == rt.global then
      obj = make_object(url_proto, 'URL')
    end
    obj.class = 'URL'
    replace_url(obj, parsed)
    return obj
  end
  local URL_fn = ctor_with_proto(url_proto, URL_ctor, 'URL', 1)
  put(rt.global, 'URL', URL_fn)
  put(
    URL_fn,
    'canParse',
    native('canParse', function(_, _, args)
      local input = V.to_string(rt, args[1])
      local base = nil
      if args[2] ~= nil and args[2] ~= UNDEF then
        base = V.to_string(rt, args[2])
      end
      return resolve_url(input, base) ~= nil
    end, 1)
  )

  if package and package.loaded then
    package.loaded['src/js/url_builtins.lua'] = UrlExtra
  end
end

if package and package.loaded then
  package.loaded['src/js/url_builtins.lua'] = UrlExtra
end

return UrlExtra
