local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local Adblock = dofile('src/adblock.lua')
local Rules = dofile('src/adblock/rules.lua')
local Fixture = dofile('tests/data_fixture.lua')
Adblock.set_builtin(Rules.load(Fixture.ctx()))
if package and package.loaded then
  package.loaded['src/state.lua'] = S
  package.loaded['src/async.lua'] = Async
  package.loaded['src/adblock.lua'] = Adblock
end
local Store = dofile('src/adblock/store.lua')
local Settings = dofile('src/settings.lua')

local function memory_ctx(initial, net)
  local data, requests, timers, counter = {}, {}, {}, 0
  for k, v in pairs(initial or {}) do
    data[k] = v
  end
  local function add_timer(ms, fn)
    counter = counter + 1
    timers[#timers + 1] = { at = counter + math.floor((ms or 0) / 100), fn = fn }
  end
  local ctx = {
    files = {
      size = function(_, name)
        local d = data[name]
        return d and #d or 0
      end,
      read = function(_, name, offset, len)
        assert(len <= 65536, 'read over 64 KB')
        local d = data[name]
        if not d then
          return nil, 'not_found'
        end
        return d:sub(offset + 1, offset + len)
      end,
      write = function(_, name, text)
        data[name] = text
        return true
      end,
      append = function(_, name, text)
        data[name] = (data[name] or '') .. text
        return true
      end,
      remove = function(_, name)
        data[name] = nil
        return true
      end,
      exists = function(_, name)
        return data[name] ~= nil
      end,
    },
    net = {
      request = function(_, opts, fn)
        requests[#requests + 1] = opts
        return net(opts, fn, data, ctx)
      end,
    },
    clock = {
      millis = function()
        return 0
      end,
    },
    after = function(_, ms, fn)
      add_timer(ms, fn)
    end,
    longtask = { start = function() end, feed = function() end, stop = function() end },
    budget = { extend = function() end },
    invalidate = function() end,
  }
  return ctx, data, requests, timers
end

local function advance(timers)
  local at = 1
  while at <= #timers do
    local timer = timers[at]
    timers[at] = nil
    at = at + 1
    timer.fn()
  end
end

local function response(status, body)
  return {
    ok = status ~= nil,
    status = status,
    body = body or '',
    headers = {},
    bytes = #(body or ''),
    err = nil,
  }
end

local list_text = table.concat({
  '! test list',
  '||tracker.example^',
  '/banner/',
  '0.0.0.0 hosts-ad.example',
  '##.promo-ad',
  '###promo-id',
  '@@||allowed.example^',
}, '\n')

local ctx, data, requests, timers = memory_ctx({}, function(opts, fn, files, host)
  local save = opts.save
  files[save.name] = list_text
  fn(host, response(200, ''))
  return { cancel = function() end }
end)
Async.bind(ctx)
S.ctx = ctx
S.settings = Settings.default()
S.settings.adblock_url = 'https://lists.test/abp.txt'
S.adblock_status = Store.idle_status()

local idle = Store.load_cache(ctx)
eq(idle.state, 'idle', 'missing cache starts idle')
check(
  not Adblock.match('https://tracker.example/x.png', { page_url = 'https://example.org/' }),
  'no cache uses builtins only'
)

eq(Store.update(), true, 'update starts')
advance(timers)
eq(S.adblock_status.state, 'done', 'update succeeds')
eq(S.adblock_status.counts.hosts, 2, 'cached host count')
eq(S.adblock_status.counts.network, 1, 'cached network count')
eq(S.adblock_status.counts.cosmetic, 2, 'cached cosmetic count')
eq(requests[1].url, 'https://lists.test/abp.txt', 'configured list fetched')
eq(requests[1].save.name:match('%.tmp$') ~= nil, true, 'download uses temp file')
eq(requests[1].save.keep, true, 'download keeps temp for parsing')
eq(requests[1].save.max_bytes, Store.MAX_BYTES, 'download size cap passed')
eq(data[Store.CACHE_FILE], list_text, 'raw list cached in adblock.txt')
local temp_left = false
for name in pairs(data) do
  if name:match('%.tmp$') then
    temp_left = true
  end
end
check(not temp_left, 'temp file cleaned after update')
check(
  Adblock.match('https://tracker.example/x.png', { page_url = 'https://example.org/' }),
  'downloaded rule active'
)
check(
  not Adblock.match('https://allowed.example/x.png', { page_url = 'https://example.org/' }),
  'downloaded exception active'
)
check(Adblock.hidden('div', {}, { 'promo-ad' }), 'downloaded cosmetic active')

local offline_ctx, offline_data = memory_ctx({ [Store.CACHE_FILE] = data[Store.CACHE_FILE] }, function()
  error('offline should not fetch')
end)
Async.bind(offline_ctx)
local cached = Store.load_cache(offline_ctx)
eq(cached.state, 'cached', 'offline startup loads cached list')
eq(cached.cached, true, 'cache flag set')
eq(cached.counts.total, S.adblock_status.counts.total, 'cached rule counts restored')
check(
  Adblock.match('https://hosts-ad.example/x.png', { page_url = 'https://example.org/' }),
  'cached rules active offline'
)
check(offline_data[Store.CACHE_FILE] ~= nil, 'cache file kept on load')

local fail_ctx, fail_data = memory_ctx({ [Store.CACHE_FILE] = list_text }, function(opts, fn, files, host)
  fn(host, response(500, 'boom'))
  return { cancel = function() end }
end)
Async.bind(fail_ctx)
S.ctx = fail_ctx
S.settings.adblock_url = 'https://lists.test/bad.txt'
eq(Store.update(), true, 'failing update starts')
advance(timers)
eq(S.adblock_status.state, 'error', 'failed update status')
eq(S.adblock_status.err, 'http_500', 'http error surfaced')
eq(S.adblock_status.counts.total, cached.counts.total, 'failed update keeps previous counts')
eq(fail_data[Store.CACHE_FILE], list_text, 'failed update keeps cached list')
check(
  Adblock.match('https://hosts-ad.example/x.png', { page_url = 'https://example.org/' }),
  'failed update keeps previous rules'
)
local fail_temp = false
for name in pairs(fail_data) do
  if name:match('%.tmp$') then
    fail_temp = true
  end
end
check(not fail_temp, 'temp cleaned after failed update')

local huge = string.rep('x', Store.MAX_BYTES + 1)
local big_ctx, big_data = memory_ctx({ [Store.CACHE_FILE] = list_text }, function(opts, fn, files, host)
  files[opts.save.name] = huge
  fn(host, response(200, ''))
  return { cancel = function() end }
end)
Async.bind(big_ctx)
S.ctx = big_ctx
eq(Store.update(), true, 'oversized update starts')
advance(timers)
eq(S.adblock_status.state, 'error', 'oversized update fails')
eq(S.adblock_status.err, 'too_large', 'oversized list error')
eq(big_data[Store.CACHE_FILE], list_text, 'oversized update keeps old cache')
check(
  Adblock.match('https://tracker.example/x.png', { page_url = 'https://example.org/' }),
  'oversized update keeps old rules'
)
local big_temp = false
for name in pairs(big_data) do
  if name:match('%.tmp$') then
    big_temp = true
  end
end
check(not big_temp, 'oversized temp cleaned')

local empty_ctx, _, empty_requests, empty_timers = memory_ctx({}, function(opts, fn, files, host)
  fn(host, response(200, '! only comments\n'))
  return { cancel = function() end }
end)
Async.bind(empty_ctx)
S.ctx = empty_ctx
eq(Store.update(), true, 'empty list update starts')
advance(empty_timers)
eq(S.adblock_status.state, 'error', 'empty list rejected')
eq(S.adblock_status.err, 'empty', 'empty rules error')
eq(#empty_requests, 1, 'empty list fetched once')

local invalid_ctx, _, invalid_requests = memory_ctx({}, function()
  error('invalid url should not fetch')
end)
Async.bind(invalid_ctx)
S.ctx = invalid_ctx
S.settings.adblock_url = ''
eq(Store.update(), false, 'missing list URL rejected')
eq(S.adblock_status.state, 'error', 'missing URL status error')
eq(S.adblock_status.err, 'invalid_url', 'missing URL error code')
eq(#invalid_requests, 0, 'missing URL makes no request')

local cancel_ctx, cancel_data, cancel_requests, cancel_timers = memory_ctx({}, function(opts, fn, files)
  files[opts.save.name] = 'partial'
  return {
    cancel = function() end,
  }
end)
Async.bind(cancel_ctx)
S.ctx = cancel_ctx
S.settings.adblock_url = 'https://lists.test/slow.txt'
S.adblock_status = Store.idle_status()
eq(Store.update(), true, 'slow update starts')
eq(S.adblock_status.state, 'loading', 'loading status while pending')
eq(#cancel_requests, 1, 'slow request started')
Store.cancel()
advance(cancel_timers)
local cancel_temp = false
for name in pairs(cancel_data) do
  if name:match('%.tmp$') then
    cancel_temp = true
  end
end
check(not cancel_temp, 'cancel removes temp file')

local clear_ctx, clear_data = memory_ctx({ [Store.CACHE_FILE] = list_text }, function()
  error('clear should not fetch')
end)
Async.bind(clear_ctx)
S.ctx = clear_ctx
S.settings = Settings.default()
S.settings.adblock_url = 'https://lists.test/abp.txt'
Store.load_cache(clear_ctx)
check(
  Adblock.match('https://tracker.example/x.png', { page_url = 'https://example.org/' }),
  'cache loaded before clear'
)
eq(Store.clear(), true, 'clear succeeds')
eq(clear_data[Store.CACHE_FILE], nil, 'clear removes cached list')
eq(S.adblock_status.state, 'idle', 'clear resets status')
check(
  not Adblock.match('https://tracker.example/x.png', { page_url = 'https://example.org/' }),
  'clear restores builtin fallback'
)
check(
  Adblock.match('https://doubleclick.net/x.png', { page_url = 'https://example.org/' }),
  'builtin blocking preserved after clear'
)
Adblock.set_rules(nil)
