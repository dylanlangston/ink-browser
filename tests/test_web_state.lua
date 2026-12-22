local Storage = dofile('src/web_storage.lua')
local Cookies = dofile('src/cookies.lua')
local Charset = dofile('src/charset.lua')

local function mem_ctx(store)
  store = store or {}
  local stats = { max_read = 0, max_write = 0, writes = 0, appends = 0 }
  local files = {}
  function files:size(name)
    return store[name] and #store[name] or 0
  end
  function files:read(name, at, len)
    stats.max_read = math.max(stats.max_read, len)
    local data = store[name]
    if not data then
      return nil, 'not_found'
    end
    return data:sub(at + 1, at + len)
  end
  function files:write(name, data)
    stats.writes = stats.writes + 1
    stats.max_write = math.max(stats.max_write, #data)
    store[name] = data
    return true
  end
  function files:append(name, data)
    stats.appends = stats.appends + 1
    stats.max_write = math.max(stats.max_write, #data)
    store[name] = (store[name] or '') .. data
    return true
  end
  function files:remove(name)
    store[name] = nil
    return true
  end
  local millis = 100000
  local ctx = { files = files }
  ctx.clock = {
    millis = function()
      return millis
    end,
  }
  ctx.advance = function(ms)
    millis = millis + ms
  end
  return ctx, store, stats
end

local function temp_files(store)
  for name in pairs(store) do
    if name:sub(-4) == '.tmp' then
      return name
    end
  end
  return nil
end

local ctx, store, stats = mem_ctx()
local A, B = 'https://a.test', 'https://b.test'
eq(Storage.origin('HTTPS://Example.Org:8080/path'), 'https://example.org:8080', 'origin normalized lowercase')
eq(Storage.set(ctx, 'local', A, 'k', 'v'), true, 'local set')
eq(Storage.get(ctx, 'local', A, 'k'), 'v', 'local get')
eq(Storage.length(ctx, 'local', A), 1, 'length counts items')
eq(Storage.key(ctx, 'local', A, 0), 'k', 'key zero based')
eq(Storage.key(ctx, 'local', A, 1), nil, 'out of range key nil')
eq(Storage.key(ctx, 'local', A, -1), nil, 'negative key nil')
eq(Storage.get(ctx, 'local', B, 'k'), nil, 'storage isolated by origin')
eq(Storage.length(ctx, 'local', B), 0, 'other origin empty')
eq(Storage.set(ctx, 'local', A, 'k2', 'v2'), true, 'second item')
eq(Storage.length(ctx, 'local', A), 2, 'length two')
eq(Storage.remove(ctx, 'local', A, 'k'), true, 'remove existing')
eq(Storage.get(ctx, 'local', A, 'k'), nil, 'removed item gone')
eq(Storage.remove(ctx, 'local', A, 'missing'), false, 'remove missing returns false')
eq(Storage.length(ctx, 'local', A), 1, 'length after remove')
eq(Storage.key(ctx, 'local', A, 0), 'k2', 'order closes after remove')

Storage.set(ctx, 'local', B, 'b', 'origin-b')
local ls_names = {}
for name in pairs(store) do
  if name:sub(1, 3) == 'ls_' then
    ls_names[#ls_names + 1] = name
    check(not name:find('[/\\]'), 'storage filename has no path separator')
    check(name:match('^ls_[%w_]+_%x+%.dat$') ~= nil, 'storage filename sanitized')
  end
end
eq(#ls_names, 2, 'one storage file per origin')
eq(temp_files(store), nil, 'no storage temp file left behind')

local ctx2 = mem_ctx(store)
eq(Storage.get(ctx2, 'local', A, 'k2'), 'v2', 'localStorage survives relaunch')
eq(Storage.get(ctx2, 'local', B, 'b'), 'origin-b', 'second origin also persists')
eq(Storage.get(ctx2, 'session', A, 'k2'), nil, 'sessionStorage not persisted')

Storage.set(ctx, 'session', A, 's', 'session-only')
eq(Storage.get(ctx, 'session', A, 's'), 'session-only', 'session set')
eq(Storage.get(ctx, 'session', B, 's'), nil, 'session isolated by origin')
eq(Storage.set(ctx, 'session', A, 's', 'updated'), true, 'session update')
eq(Storage.get(ctx, 'session', A, 's'), 'updated', 'session updated')
eq(Storage.get(ctx, 'local', A, 's'), nil, 'session does not touch local')

eq(Storage.set(ctx, 'local', A, string.rep('k', 257), 'v'), nil, 'long key rejected')
eq(select(2, Storage.set(ctx, 'local', A, string.rep('k', 257), 'v')), 'key_too_long', 'long key reason')
eq(
  select(2, Storage.set(ctx, 'local', A, 'big', string.rep('x', Storage.MAX_VALUE + 1))),
  'value_too_long',
  'long value reason'
)
eq(Storage.set(ctx, 'local', A, 'big', string.rep('x', 60000)), true, 'large value fits quota')
eq(Storage.get(ctx, 'local', A, 'big'):len(), 60000, 'large value stored')
eq(select(2, Storage.set(ctx, 'local', A, 'big2', string.rep('y', 60000))), 'quota', 'quota enforced')
eq(Storage.get(ctx, 'local', A, 'big'):len(), 60000, 'quota failure keeps old value')
eq(Storage.get(ctx, 'local', A, 'big2'), nil, 'quota failure does not add item')
Storage.clear(ctx, 'local', A)
eq(Storage.length(ctx, 'local', A), 0, 'clear empties origin')
eq(Storage.get(ctx, 'local', A, 'big2'), nil, 'clear removes entries')
for name in pairs(store) do
  if name:find('a_test', 1, true) then
    fail('clear should remove emptied storage file')
  end
end

eq(Storage.MAX_ORIGINS, 8, 'web storage caps cached origins')
local evict_ctx = mem_ctx()
for i = 1, Storage.MAX_ORIGINS do
  Storage.set(evict_ctx, 'session', 'https://s' .. i .. '.test', 'k', 'v')
end
Storage.set(evict_ctx, 'session', 'https://s' .. (Storage.MAX_ORIGINS + 1) .. '.test', 'k', 'v')
eq(Storage.get(evict_ctx, 'session', 'https://s1.test', 'k'), nil, 'oldest session origin evicted')
eq(
  Storage.get(evict_ctx, 'session', 'https://s' .. (Storage.MAX_ORIGINS + 1) .. '.test', 'k'),
  'v',
  'newest session origin retained'
)

local item_ctx = mem_ctx()
for i = 1, Storage.MAX_ITEMS do
  eq(Storage.set(item_ctx, 'local', A, 'k' .. i, ''), true, 'item within cap ' .. i)
end
eq(Storage.length(item_ctx, 'local', A), Storage.MAX_ITEMS, 'item count capped')
eq(select(2, Storage.set(item_ctx, 'local', A, 'overflow', '')), 'quota', 'item count cap enforced')

local big_ctx, big_store, big_stats = mem_ctx()
eq(Storage.set(big_ctx, 'local', A, 'large', string.rep('z', 40000)), true, 'chunked save starts')
check(big_stats.max_write <= 32768, 'storage writes chunked')
check(big_stats.appends > 0, 'storage save appends chunks')
eq(temp_files(big_store), nil, 'chunked save cleans temp')

local cookie_ctx, cookie_store = mem_ctx()
local base = 'https://example.com/a/b'
local function header(url)
  return Cookies.header(cookie_ctx, url) or ''
end
local function doc_cookie(url)
  return Cookies.get_document(cookie_ctx, url)
end
Cookies.capture(cookie_ctx, base, {
  ['Set-Cookie'] = 'sid=abc; Path=/; HttpOnly',
  Date = 'Wed, 21 Oct 2026 07:28:00 GMT',
})
eq(Cookies.capture(cookie_ctx, base, { ['Set-Cookie'] = 'p=1; Path=/a' }), nil, 'capture returns nothing')
Cookies.capture(cookie_ctx, base, { ['Set-Cookie'] = 'd=2; Domain=example.com; Path=/' })
Cookies.capture(cookie_ctx, base, { ['Set-Cookie'] = 's=3; Secure; Path=/' })
Cookies.capture(cookie_ctx, base, { ['Set-Cookie'] = 'h=4; Path=/' })
check(header(base):find('sid=abc', 1, true) ~= nil, 'cookie header includes host cookie')
check(header(base):find('p=1', 1, true) ~= nil, 'cookie path matches')
check(header('https://example.com/other'):find('p=1', 1, true) == nil, 'cookie path mismatch excluded')
check(header('https://sub.example.com/a/b'):find('d=2', 1, true) ~= nil, 'domain cookie reaches subdomain')
check(
  header('https://sub.example.com/a/b'):find('sid=abc', 1, true) == nil,
  'host-only cookie not sent to subdomain'
)
check(header('https://example.com/a/b'):find('s=3', 1, true) ~= nil, 'secure cookie sent over https')
check(header('http://example.com/a/b'):find('s=3', 1, true) == nil, 'secure cookie not sent over http')
check(doc_cookie(base):find('p=1', 1, true) ~= nil, 'document cookie includes path cookie')
check(doc_cookie(base):find('sid=abc', 1, true) == nil, 'httponly hidden from document.cookie')
check(doc_cookie('http://example.com/a/b'):find('s=3', 1, true) == nil, 'secure hidden from http document')
check(doc_cookie('https://example.com/a/b'):find('s=3', 1, true) ~= nil, 'secure visible on https document')

eq(Cookies.set_document(cookie_ctx, base, 'theme=dark; Path=/; Max-Age=60'), true, 'document cookie set')
check(doc_cookie(base):find('theme=dark', 1, true) ~= nil, 'document cookie visible')
check(
  doc_cookie('https://sub.example.com/a/b'):find('theme=dark', 1, true) == nil,
  'document host-only cookie'
)
eq(Cookies.set_document(cookie_ctx, base, 'bad=1; Domain=evil.com'), false, 'invalid domain rejected')
check(doc_cookie(base):find('bad=1', 1, true) == nil, 'mismatched domain cookie rejected')
eq(Cookies.set_document(cookie_ctx, base, 'sub=1; Domain=example.com; Path=/'), true, 'domain cookie set')
check(
  header('https://sub.example.com/a/b'):find('sub=1', 1, true) ~= nil,
  'document domain cookie reaches sub'
)
eq(Cookies.set_document(cookie_ctx, base, 'theme=; Path=/; Max-Age=0'), true, 'max-age zero removes')
check(doc_cookie(base):find('theme=', 1, true) == nil, 'max-age zero deleted cookie')
eq(
  Cookies.set_document(cookie_ctx, base, 'p=; Path=/a; Expires=Wed, 21 Oct 2015 07:28:00 GMT'),
  true,
  'past expires removes'
)
check(header('https://example.com/a/b'):find('p=1', 1, true) == nil, 'past expires deleted cookie')
eq(
  Cookies.set_document(cookie_ctx, base, 'future=1; Path=/; Expires=Fri, 01 Jan 2030 00:00:00 GMT'),
  true,
  'future expires set'
)
check(doc_cookie(base):find('future=1', 1, true) ~= nil, 'future expires accepted')
cookie_ctx.advance(61000)
check(doc_cookie(base):find('theme=dark', 1, true) == nil, 'max-age expires with clock')
Cookies.set_document(cookie_ctx, base, 'short=1; Path=/; Max-Age=1')
check(header(base):find('short=1', 1, true) ~= nil, 'short max-age cookie present')
cookie_ctx.advance(2000)
check(header(base):find('short=1', 1, true) == nil, 'short max-age cookie expired')
eq(
  Cookies.set_document(cookie_ctx, base, 'x=' .. string.rep('v', Cookies.MAX_VALUE + 1)),
  false,
  'oversize cookie value rejected'
)
eq(
  Cookies.set_document(cookie_ctx, base, string.rep('n', Cookies.MAX_NAME + 1) .. '=v'),
  false,
  'oversize cookie name rejected'
)

local cookie_ctx2 = mem_ctx(cookie_store)
check(
  Cookies.header(cookie_ctx2, 'https://sub.example.com/a/b'):find('sub=1', 1, true) ~= nil,
  'cookie jar survives relaunch'
)
check(
  Cookies.header(cookie_ctx2, 'https://example.com/a/b'):find('sid=abc', 1, true) ~= nil,
  'httponly cookie persisted'
)
eq(temp_files(cookie_store), nil, 'cookie persist cleans temp')
Cookies.clear(cookie_ctx)
eq(header(base), '', 'clear drops cookies')
eq(cookie_store['cookies.txt'], nil, 'clear removes cookie file')

local cap_ctx, cap_store = mem_ctx()
for i = 1, 60 do
  Cookies.set_document(cap_ctx, base, 'c' .. i .. '=' .. string.rep('x', 50))
end
local lines = 0
for _ in (cap_store['cookies.txt'] or ''):gmatch('[^\n]+') do
  lines = lines + 1
end
check(lines <= Cookies.MAX_COOKIES, 'cookie count bounded')
for i = 1, 8 do
  Cookies.set_document(cap_ctx, base, 'long' .. i .. '=' .. string.rep('y', 1000))
end
local capped_header = Cookies.header(cap_ctx, base) or ''
check(#capped_header <= Cookies.MAX_HEADER, 'cookie header bounded')
check(capped_header ~= '', 'bounded header still has cookies')

eq(Cookies.parse_date('Wed, 21 Oct 2015 07:28:00 GMT'), 1445412480, 'rfc1123 date parses')
eq(Cookies.parse_date('Sunday, 06-Nov-94 08:49:37 GMT'), 784111777, 'rfc850 date parses')
eq(Cookies.parse_date('Sun Nov  6 08:49:37 1994'), 784111777, 'asctime date parses')

eq(Charset.normalize(' "Windows-1252" '), 'windows-1252', 'charset normalized')
eq(
  Charset.from_headers({ ['Content-Type'] = 'text/html; charset=windows-1252' }),
  'windows-1252',
  'header charset'
)
eq(
  Charset.from_headers({ ['content-type'] = 'text/html; charset="ISO-8859-1"' }),
  'iso-8859-1',
  'quoted header charset'
)
eq(Charset.from_headers({ ['content-type'] = 'text/html' }), nil, 'no charset header')
eq(Charset.decode('\128', 'windows-1252'), '\226\130\172', 'cp1252 euro sign decodes')
eq(
  Charset.decode('\147quoted\148', 'windows-1252'),
  '\226\128\156quoted\226\128\157',
  'cp1252 smart quotes decode'
)
eq(Charset.decode('caf\233', 'iso-8859-1'), 'caf\195\169', 'latin1 e acute decodes')
eq(Charset.decode('\239\187\191hi', 'utf-8'), 'hi', 'utf-8 bom stripped')
eq(Charset.decode('plain', nil), 'plain', 'nil charset leaves text untouched')
eq(Charset.sniff('<html><head><meta charset="Windows-1252"></head>'), 'windows-1252', 'meta charset sniffed')
eq(
  Charset.sniff('<meta http-equiv="content-type" content="text/html; charset=iso-8859-1">'),
  'iso-8859-1',
  'meta http-equiv charset sniffed'
)
eq(Charset.sniff('<html><body>plain</body></html>'), nil, 'no meta charset leaves nil')
