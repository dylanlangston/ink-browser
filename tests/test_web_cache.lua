local Net = dofile('src/net.lua')
local Cache = dofile('src/http_cache.lua')

local function files_for(store)
  local files = {}
  function files:size(name)
    return store[name] and #store[name] or 0
  end
  function files:read(name, at, len)
    local data = store[name]
    if not data then
      return nil, 'not_found'
    end
    return data:sub(at + 1, at + len)
  end
  function files:write(name, data)
    store[name] = data
    return true
  end
  function files:append(name, data)
    store[name] = (store[name] or '') .. data
    return true
  end
  function files:remove(name)
    store[name] = nil
    return true
  end
  function files:list()
    local out = {}
    for name in pairs(store) do
      out[#out + 1] = name
    end
    table.sort(out)
    return out
  end
  return files
end

local function net_ctx(handler, store)
  local seen = {}
  local ctx = {}
  ctx.net = {
    request = function(self, opts, fn)
      local copy = {}
      for k, v in pairs(opts) do
        if k ~= 'headers' and k ~= 'save' then
          copy[k] = v
        end
      end
      copy.headers = {}
      for k, v in pairs(opts.headers or {}) do
        copy.headers[k] = v
      end
      copy.save = opts.save
          and {
            name = opts.save.name,
            to = opts.save.to,
            keep = opts.save.keep,
            max_bytes = opts.save.max_bytes,
          }
        or nil
      seen[#seen + 1] = copy
      local resp = handler(copy)
      if opts.save and resp.status and resp.status >= 200 and resp.status < 300 then
        if ctx.files then
          pcall(function()
            ctx.files:write(opts.save.name, resp.body or '')
          end)
        end
        resp.saved = true
        resp.bytes = #(resp.body or '')
        resp.body = ''
      end
      fn(ctx, resp)
      return { cancel = function() end }
    end,
  }
  if store then
    ctx.files = files_for(store)
  end
  return ctx, seen
end

local function fetch(ctx, url, opts)
  local out = {}
  Net.get(ctx, url, opts, function(body, err, headers, nbytes, status, final_url)
    out.body, out.err, out.headers, out.nbytes, out.status, out.final_url =
      body, err, headers, nbytes, status, final_url
  end)
  return out
end

local page_ctx, seen = net_ctx(function(opts)
  if opts.headers['If-None-Match'] == '"v1"' then
    return { ok = true, status = 304, headers = { ETag = '"v1"' }, body = '' }
  end
  return { ok = true, status = 200, headers = { ETag = '"v1"' }, body = 'hello' }
end)
local first = fetch(page_ctx, 'https://x.test/page')
eq(first.body, 'hello', 'first response body')
eq(first.err, nil, 'first response no error')
eq(first.status, 200, 'first status')
local cached = fetch(page_ctx, 'https://x.test/page')
eq(cached.body, 'hello', '304 reuses cached body')
eq(cached.err, nil, '304 reuse no error')
eq(cached.status, 200, '304 reuse reports cached status')
eq(seen[2].headers['If-None-Match'], '"v1"', 'conditional If-None-Match sent')
eq(seen[1].headers['If-None-Match'], nil, 'no conditional header without cache entry')
local lm_ctx, lm_seen = net_ctx(function(opts)
  if opts.headers['If-Modified-Since'] == 'Wed, 21 Oct 2026 07:28:00 GMT' then
    return { ok = true, status = 304, headers = {}, body = '' }
  end
  return {
    ok = true,
    status = 200,
    headers = { ['Last-Modified'] = 'Wed, 21 Oct 2026 07:28:00 GMT' },
    body = 'lm-body',
  }
end)
eq(fetch(lm_ctx, 'https://x.test/lm').body, 'lm-body', 'last-modified seed')
eq(fetch(lm_ctx, 'https://x.test/lm').body, 'lm-body', 'last-modified 304 reuse')
eq(lm_seen[2].headers['If-Modified-Since'], 'Wed, 21 Oct 2026 07:28:00 GMT', 'If-Modified-Since sent')

local cp_ctx, cp_seen = net_ctx(function(opts)
  if opts.headers['If-None-Match'] == '"cp"' then
    return { ok = true, status = 304, headers = { ETag = '"cp"' }, body = '' }
  end
  return {
    ok = true,
    status = 200,
    headers = { ETag = '"cp"', ['Content-Type'] = 'text/plain; charset=windows-1252' },
    body = 'caf\233',
  }
end)
eq(fetch(cp_ctx, 'https://x.test/cp').body, 'caf\195\169', 'non-saved response charset decoded')
eq(fetch(cp_ctx, 'https://x.test/cp').body, 'caf\195\169', '304 cached response charset decoded')
eq(cp_seen[2].headers['If-None-Match'], '"cp"', 'charset cache conditional sent')

local nocache_ctx, nocache_seen = net_ctx(function(opts)
  return { ok = true, status = 200, headers = { ETag = '"n"' }, body = 'raw' }
end)
fetch(nocache_ctx, 'https://x.test/nocache', { cache = false })
fetch(nocache_ctx, 'https://x.test/nocache', { cache = false })
eq(nocache_seen[2].headers['If-None-Match'], nil, 'cache=false disables conditions')
local post_ctx, post_seen = net_ctx(function(opts)
  return { ok = true, status = 200, headers = { ETag = '"p"' }, body = 'ok' }
end)
fetch(post_ctx, 'https://x.test/post', { method = 'POST', body = 'a=1' })
fetch(post_ctx, 'https://x.test/post', { method = 'POST', body = 'a=1' })
eq(post_seen[2].headers['If-None-Match'], nil, 'POST responses not cached')
local nostore_ctx, nostore_seen = net_ctx(function(opts)
  return {
    ok = true,
    status = 200,
    headers = { ETag = '"n"', ['Cache-Control'] = 'no-store' },
    body = 'fresh',
  }
end)
fetch(nostore_ctx, 'https://x.test/nostore')
fetch(nostore_ctx, 'https://x.test/nostore')
eq(nostore_seen[2].headers['If-None-Match'], nil, 'no-store responses not cached')

local saved_store = {}
local saved_ctx, saved_seen = net_ctx(function(opts)
  if opts.headers['If-None-Match'] == '"s1"' then
    return { ok = true, status = 304, headers = { ETag = '"s1"' }, body = '' }
  end
  return {
    ok = true,
    status = 200,
    headers = { ETag = '"s1"', ['Content-Type'] = 'text/html; charset=utf-8' },
    body = '<html>saved cache</html>',
  }
end, saved_store)
local save1 = { to = 'files', name = 't1.tmp', keep = true, max_bytes = 131072 }
local r1 = fetch(saved_ctx, 'https://x.test/saved', { save = save1 })
eq(r1.err, nil, 'saved response no error')
eq(r1.status, 200, 'saved response status')
eq(saved_store['t1.tmp'], '<html>saved cache</html>', 'saved response file present')
local save2 = { to = 'files', name = 't2.tmp', keep = true, max_bytes = 131072 }
local r2 = fetch(saved_ctx, 'https://x.test/saved', { save = save2 })
eq(r2.err, nil, 'saved 304 reuse no error')
eq(r2.status, 200, 'saved 304 reuse status')
eq(r2.nbytes, 24, 'saved 304 reuse reports size')
eq(r2.headers['content-type'], 'text/html; charset=utf-8', 'cached headers replayed')
eq(saved_store['t2.tmp'], '<html>saved cache</html>', 'saved 304 restores cached body to file')
eq(saved_seen[2].headers['If-None-Match'], '"s1"', 'saved response sends conditional')
local save3 = { to = 'files', name = 't3.tmp', keep = false, max_bytes = 131072 }
local r3 = fetch(saved_ctx, 'https://x.test/saved', { save = save3 })
eq(r3.body, '<html>saved cache</html>', 'saved 304 non-keep returns cached body')
local tiny = fetch(
  saved_ctx,
  'https://x.test/saved',
  { save = { to = 'files', name = 't4.tmp', keep = true, max_bytes = 4 } }
)
eq(tiny.err, 'too_large', 'saved 304 respects save max_bytes')

local fallback_store = {}
local fallback_body = 'fallback body'
local fallback_ctx, fallback_seen = net_ctx(function(opts)
  if opts.headers['If-None-Match'] == '"fb"' then
    return { ok = true, status = 304, headers = { ETag = '"fb"' }, body = '' }
  end
  return {
    ok = true,
    status = 200,
    headers = { ETag = '"fb"', ['Content-Type'] = 'text/html' },
    body = fallback_body,
  }
end, fallback_store)
fetch(fallback_ctx, 'https://x.test/fallback')
local original_read = fallback_ctx.files.read
local fail_cache_read = true
fallback_ctx.files.read = function(self, name, at, len)
  if fail_cache_read and name:match('^hc_') then
    fail_cache_read = false
    return nil, 'io_error'
  end
  return original_read(self, name, at, len)
end
local fallback_save = { to = 'files', name = 'fb.tmp', keep = true, max_bytes = 131072 }
local fallback_result = fetch(fallback_ctx, 'https://x.test/fallback', { save = fallback_save })
eq(fallback_result.err, nil, 'failed 304 cache replay retries the network')
eq(fallback_result.status, 200, 'network retry reports 200')
eq(fallback_store['fb.tmp'], fallback_body, 'network retry restores the saved page')
eq(fallback_seen[3].headers['If-None-Match'], nil, 'retry drops stale conditional header')

local fresh_fallback_store = {}
local fresh_fallback_count = 0
local fresh_fallback_ctx, fresh_fallback_seen = net_ctx(function()
  fresh_fallback_count = fresh_fallback_count + 1
  return {
    ok = true,
    status = 200,
    headers = { ['Cache-Control'] = 'max-age=3600' },
    body = 'fresh-' .. fresh_fallback_count,
  }
end, fresh_fallback_store)
eq(fetch(fresh_fallback_ctx, 'https://x.test/fresh').body, 'fresh-1', 'fresh cache seed')
local fresh_read = fresh_fallback_ctx.files.read
local fresh_fail = true
fresh_fallback_ctx.files.read = function(self, name, at, len)
  if fresh_fail and name:match('^hc_') then
    fresh_fail = false
    return nil, 'io_error'
  end
  return fresh_read(self, name, at, len)
end
local fresh_save = { to = 'files', name = 'fresh.tmp', keep = true, max_bytes = 131072 }
local fresh_result = fetch(fresh_fallback_ctx, 'https://x.test/fresh', { save = fresh_save })
eq(fresh_result.err, nil, 'failed fresh cache replay falls back to the network')
eq(fresh_result.status, 200, 'fresh fallback reports 200')
eq(fresh_fallback_store['fresh.tmp'], 'fresh-2', 'fresh fallback saves the new response')
eq(#fresh_fallback_seen, 2, 'fresh fallback performs one network request')

local cache_store = {}
local cache_ctx = net_ctx(function()
  return { ok = true, status = 200, headers = {}, body = 'x' }
end, cache_store)
Cache.clear(cache_ctx)
for i = 1, Cache.MAX_ENTRIES + 3 do
  local url = 'https://cache.test/' .. i
  local body = 'body-' .. i
  eq(
    Cache.store(cache_ctx, url, { ETag = '"e' .. i .. '"' }, 200, body, #body, false),
    true,
    'cache store ' .. i
  )
end
local hc_count = 0
for name in pairs(cache_store) do
  if name:match('^hc_') then
    hc_count = hc_count + 1
  end
end
eq(hc_count, Cache.MAX_ENTRIES, 'cache entry count bounded')
check(Cache.lookup(cache_ctx, 'https://cache.test/1') == nil, 'oldest cache entry evicted')
check(
  Cache.lookup(cache_ctx, 'https://cache.test/' .. (Cache.MAX_ENTRIES + 3)) ~= nil,
  'newest cache entry kept'
)
local reload_ctx = net_ctx(function()
  return { ok = true, status = 200, headers = {}, body = 'x' }
end, cache_store)
local _ = cache_ctx
check(
  Cache.lookup(reload_ctx, 'https://cache.test/' .. (Cache.MAX_ENTRIES + 3)) ~= nil,
  'cache index survives reload'
)

eq(Cache.MAX_ENTRIES, 32, 'cache entry count allows a larger library')
eq(Cache.MAX_ENTRY_BYTES, 8 * 1024 * 1024, 'cache entry supports the 8 MB host saved-file cap')
eq(Cache.MAX_TOTAL_BYTES, 32 * 1024 * 1024, 'cache total supports tens of megabytes on SD')
eq(Cache.MAX_MEMORY_BYTES, 131072, 'non-saved cache bodies stay bounded in RAM')
eq(Cache.MAX_RAM_BYTES, 262144, 'in-memory cache bodies have a total RAM cap')

local ram_ctx = {}
Cache.clear(ram_ctx)
local ram_body = string.rep('r', 60000)
for i = 1, 5 do
  check(
    Cache.store(
      ram_ctx,
      'https://ram.test/' .. i,
      { ETag = '"r' .. i .. '"' },
      200,
      ram_body,
      #ram_body,
      false
    ),
    'ram cache store ' .. i
  )
end
check(Cache.stats(ram_ctx).count <= 4, 'ram cache entry count bounded by total bytes')
check(Cache.lookup(ram_ctx, 'https://ram.test/1') == nil, 'oldest memory body evicted at RAM cap')
check(Cache.lookup(ram_ctx, 'https://ram.test/5') ~= nil, 'newest memory body kept at RAM cap')

local big_store = {}
local big_body = '<html>' .. string.rep('a', 300 * 1024) .. '</html>'
local big_ctx = net_ctx(function(opts)
  if opts.headers['If-None-Match'] == '"big"' then
    return { ok = true, status = 304, headers = { ETag = '"big"' }, body = '' }
  end
  return {
    ok = true,
    status = 200,
    headers = { ETag = '"big"', ['Content-Type'] = 'text/html' },
    body = big_body,
  }
end, big_store)
local big1 = fetch(
  big_ctx,
  'https://big.test/page',
  { save = { to = 'files', name = 'b1.tmp', keep = true, max_bytes = 8 * 1024 * 1024 } }
)
eq(big1.err, nil, 'large saved response succeeds')
check(Cache.lookup(big_ctx, 'https://big.test/page') ~= nil, 'large page cached on disk')
local big2 = fetch(
  big_ctx,
  'https://big.test/page',
  { save = { to = 'files', name = 'b2.tmp', keep = true, max_bytes = 8 * 1024 * 1024 } }
)
eq(big2.err, nil, 'large cached replay succeeds')
eq(big2.status, 200, 'large cached replay status')
check(big_store['b2.tmp'] == big_body, 'large cached body replayed in chunks')
check(
  not Cache.store({}, 'https://big.test/string', { ETag = '"s"' }, 200, big_body, #big_body, false),
  'large unsaved string body is not retained in RAM cache'
)
big_store['hc_deadbeef_99.dat'] = 'orphan'
local orphan_ctx = net_ctx(function()
  return { ok = true, status = 200, headers = {}, body = '' }
end, big_store)
check(Cache.lookup(orphan_ctx, 'https://big.test/page') ~= nil, 'large cache index reloads')
eq(big_store['hc_deadbeef_99.dat'], nil, 'orphan cache body file is removed on index load')

local both_ctx, both_seen = net_ctx(function(opts)
  if
    opts.headers['If-None-Match'] == '"b"'
    and opts.headers['If-Modified-Since'] == 'Wed, 21 Oct 2026 07:28:00 GMT'
  then
    return { ok = true, status = 304, headers = {}, body = '' }
  end
  return {
    ok = true,
    status = 200,
    headers = { ETag = '"b"', ['Last-Modified'] = 'Wed, 21 Oct 2026 07:28:00 GMT' },
    body = 'both',
  }
end)
eq(fetch(both_ctx, 'https://x.test/both').body, 'both', 'both validators seed')
eq(fetch(both_ctx, 'https://x.test/both').body, 'both', 'both validators 304 reuse')
eq(both_seen[2].headers['If-None-Match'], '"b"', 'both validators send ETag condition')
eq(
  both_seen[2].headers['If-Modified-Since'],
  'Wed, 21 Oct 2026 07:28:00 GMT',
  'both validators send Last-Modified condition'
)

local net_cookie_ctx, cookie_seen = net_ctx(function(opts)
  if opts.url == 'https://site.test/set' then
    return {
      ok = true,
      status = 302,
      headers = { ['Set-Cookie'] = 'sid=abc; Path=/', Location = '/final' },
      body = '',
    }
  end
  if opts.url == 'https://site.test/final' then
    return { ok = true, status = 200, headers = {}, body = 'done' }
  end
  return { ok = true, status = 200, headers = {}, body = 'other' }
end)
local cr = fetch(net_cookie_ctx, 'https://site.test/set')
eq(cr.body, 'done', 'redirect followed')
eq(cookie_seen[2].headers['Cookie'], 'sid=abc', 'Set-Cookie on redirect sent on next hop')
fetch(net_cookie_ctx, 'https://site.test/other')
eq(cookie_seen[3].headers['Cookie'], 'sid=abc', 'cookie sent on later request')
fetch(net_cookie_ctx, 'https://other.test/other')
eq(cookie_seen[4].headers['Cookie'], nil, 'cookie isolated across hosts')
local explicit_ctx, explicit_seen = net_ctx(function()
  return { ok = true, status = 200, headers = {}, body = 'x' }
end)
fetch(explicit_ctx, 'https://site.test/x', { headers = { Cookie = 'manual=1' } })
eq(explicit_seen[1].headers['Cookie'], 'manual=1', 'explicit Cookie header preserved')

local fresh_now = 1000
local fresh_ctx, fresh_seen = net_ctx(function()
  return {
    ok = true,
    status = 200,
    headers = { ['Cache-Control'] = 'public, max-age=60', ['Content-Type'] = 'text/plain' },
    body = 'fresh-body',
  }
end, {})
fresh_ctx.clock = {
  millis = function()
    return fresh_now
  end,
}
eq(fetch(fresh_ctx, 'https://x.test/fresh').body, 'fresh-body', 'max-age seeds cache without validator')
eq(fetch(fresh_ctx, 'https://x.test/fresh').body, 'fresh-body', 'max-age fresh reuse returns body')
eq(#fresh_seen, 1, 'max-age fresh reuse skips network')
fresh_now = fresh_now + 61000
eq(fetch(fresh_ctx, 'https://x.test/fresh').body, 'fresh-body', 'max-age expired refetches')
eq(#fresh_seen, 2, 'max-age expired sends request')
local maxzero_ctx, maxzero_seen = net_ctx(function()
  return { ok = true, status = 200, headers = { ['Cache-Control'] = 'max-age=0' }, body = 'zero' }
end, {})
fetch(maxzero_ctx, 'https://x.test/zero')
fetch(maxzero_ctx, 'https://x.test/zero')
eq(#maxzero_seen, 2, 'max-age zero is not stored without validators')
