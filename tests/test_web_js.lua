local VM = dofile('src/js/vm.lua')
local DOM = dofile('src/js/dom.lua')
local Cookies = dofile('src/cookies.lua')

local V = VM.V

local function mem_ctx(store)
  store = store or {}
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
  local ctx = { files = files }
  ctx.clock = {
    millis = function()
      return 100000
    end,
  }
  return ctx, store
end

local function build_vm(ctx, store, base)
  store['page.html'] = '<html><head><title>T</title></head><body><main><p>x</p></main></body></html>'
  local doc = DOM.build(ctx, 'page.html', base, {})
  local rt = VM.new()
  DOM.install(rt, doc)
  return rt
end

local function run(rt, src)
  local ok, res = pcall(VM.run, rt, src)
  if not ok then
    return nil, type(res) == 'table' and V.to_string(rt, res.value or res) or tostring(res)
  end
  if res == nil then
    local err = rawget(rt.global.props, 'result')
    return V.to_string(rt, err), nil
  end
  return V.to_string(rt, rawget(rt.global.props, 'result')), nil
end

local ctx, store = mem_ctx()
local A = 'https://a.test/page'
local B = 'https://b.test/page'
local rt = build_vm(ctx, store, A)
local out, err = run(
  rt,
  [[
localStorage.setItem('k', 'v');
result = localStorage.getItem('k') + '|' + localStorage.length + '|' + localStorage.key(0);
]]
)
eq(err, nil, 'storage methods run')
eq(out, 'v|1|k', 'localStorage set get length key')
out = run(
  rt,
  [[
localStorage.foo = 'bar';
var a = localStorage.foo;
delete localStorage.foo;
var b = localStorage.getItem('foo');
localStorage.removeItem('k');
result = a + '|' + b + '|' + localStorage.length;
]]
)
eq(out, 'bar|null|0', 'property access delete and removeItem')
out = run(
  rt,
  [[
sessionStorage.setItem('s', '1');
localStorage.setItem('k', 'v2');
result = sessionStorage.getItem('s') + '|' + sessionStorage.length;
]]
)
eq(out, '1|1', 'sessionStorage works')
out = run(
  rt,
  [[
var caught = '';
try { localStorage.setItem('huge', 'x'.repeat(70001)); } catch (e) { caught = e.name; }
result = caught + '|' + localStorage.getItem('huge');
]]
)
eq(out, 'QuotaExceededError|null', 'quota error thrown and nothing stored')
out = run(
  rt,
  [[
var caught = '';
try { localStorage.setItem('big', 'x'.repeat(33000)); localStorage.setItem('big2', 'x'.repeat(33000)); }
catch (e) { caught = e.name; }
result = caught + '|' + (localStorage.getItem('big') || '').length;
]]
)
eq(out, 'QuotaExceededError|33000', 'second write over quota rejected')
out = run(
  rt,
  [[
localStorage.clear();
result = localStorage.length + '|' + localStorage.getItem('k');
]]
)
eq(out, '0|null', 'localStorage clear')
eq(run(rt, "localStorage.setItem('persist', 'yes'); result = 'ok';"), 'ok', 'persist seed')
eq(run(rt, "sessionStorage.setItem('only', 'session'); result = 'ok';"), 'ok', 'session seed')

local ctx2 = mem_ctx(store)
local rt2 = build_vm(ctx2, store, A)
eq(run(rt2, "result = localStorage.getItem('persist');"), 'yes', 'localStorage survives reload')
eq(
  run(rt2, "result = String(sessionStorage.getItem('only'));"),
  'null',
  'sessionStorage does not survive reload'
)
local rtB = build_vm(ctx2, store, B)
eq(run(rtB, "result = String(localStorage.getItem('persist'));"), 'null', 'localStorage origin isolated')
eq(
  run(rtB, "sessionStorage.setItem('x', 'b'); result = sessionStorage.getItem('x');"),
  'b',
  'session storage writes'
)
eq(run(rt2, "result = String(sessionStorage.getItem('x'));"), 'null', 'session storage origin isolated')

out = run(
  rt2,
  [[
document.cookie = 'sid=1; Path=/';
document.cookie = 'theme=dark; Path=/';
result = document.cookie;
]]
)
check(out:find('sid=1', 1, true) ~= nil, 'document.cookie getter sees set cookie')
check(out:find('theme=dark', 1, true) ~= nil, 'document.cookie sees second cookie')
local header = Cookies.header(ctx2, A) or ''
check(header:find('sid=1', 1, true) ~= nil, 'document.cookie feeds request header')
local rt3 = build_vm(mem_ctx(store), store, A)
out = run(rt3, 'result = document.cookie;')
check(out:find('sid=1', 1, true) ~= nil, 'document.cookie survives reload')
local rtB2 = build_vm(mem_ctx(store), store, B)
eq(run(rtB2, 'result = document.cookie;'), '', 'document.cookie origin isolated')
Cookies.capture(ctx2, A, { ['Set-Cookie'] = 'secret=1; Path=/; HttpOnly' })
out = run(rt3, 'result = document.cookie;')
check(out:find('secret=1', 1, true) == nil, 'httponly hidden from document.cookie js')
check((Cookies.header(ctx2, A) or ''):find('secret=1', 1, true) ~= nil, 'httponly sent in request header')
eq(
  run(rt3, 'result = typeof localStorage + "|" + typeof sessionStorage + "|" + typeof document.cookie;'),
  'object|object|string',
  'web globals exposed'
)

local prt = VM.new()
local function p_run(src)
  local ok, res = pcall(VM.run, prt, src)
  if not ok then
    return nil, type(res) == 'table' and V.to_string(prt, res.value or res) or tostring(res)
  end
  return V.to_string(prt, rawget(prt.global.props, 'result')), nil
end
local po, pe = p_run([[
result = 'pending';
Promise.resolve(1).then(function(v) { return v + 1; }).then(function(v) { result = String(v); });
]])
eq(pe, nil, 'promise chain runs')
eq(po, '2', 'promise chain resolves')
p_run([[
result = 'none';
new Promise(function(resolve, reject) { resolve(5); }).then(function(v) { return v * 2; }).then(function(v) { result = String(v); });
]])
eq(p_run('result = result;'), '10', 'promise executor resolve')
p_run([[
result = 'none';
new Promise(function(resolve, reject) { reject('bad'); }).catch(function(e) { result = 'caught ' + e; });
]])
eq(p_run('result = result;'), 'caught bad', 'promise catch')
p_run([[
result = 'none';
Promise.reject('err').then(function() { result = 'ok'; }, function(e) { result = 'handled ' + e; });
]])
eq(p_run('result = result;'), 'handled err', 'promise then rejection handler')
p_run([[
result = 'none';
Promise.all([Promise.resolve('a'), 'b']).then(function(v) { result = v.join('-'); });
]])
eq(p_run('result = result;'), 'a-b', 'promise all')
eq(p_run('result = typeof Promise;'), 'function', 'Promise global exposed')

local se_ctx, se_store = mem_ctx()
local se_rt = build_vm(se_ctx, se_store, A)
local se_out, se_err = run(
  se_rt,
  [[
var events = [];
window.addEventListener('storage', function (e) {
  events.push(String(e.key) + ':' + String(e.oldValue) + ':' + String(e.newValue) + ':' + e.storageArea.length);
});
localStorage.setItem('a', '1');
localStorage.setItem('a', '2');
localStorage.removeItem('a');
localStorage.setItem('b', '3');
localStorage.clear();
var ev = new StorageEvent('storage', { key: 'k', newValue: 'v' });
result = events.join(',') + '|' + ev.type + ':' + ev.key + ':' + ev.newValue;
]]
)
eq(se_err, nil, 'StorageEvent listeners run')
eq(
  se_out,
  'a:null:1:1,a:1:2:1,a:2:null:0,b:null:3:1,null:null:null:0|storage:k:v',
  'StorageEvent dispatched for set remove and clear'
)

local abort_ctx, abort_store = mem_ctx()
abort_ctx.net = {
  request = function()
    return { cancel = function() end }
  end,
}
abort_store['page.html'] = '<html><body><main><p>x</p></main></body></html>'
local abort_doc = DOM.build(abort_ctx, 'page.html', A, {})
local abort_page = { schedule = function() end, mark_active = function() end }
local abort_rt = VM.new()
DOM.install(abort_rt, abort_doc, { page = abort_page, ctx = abort_ctx })
local abort_out, abort_err = run(
  abort_rt,
  [[
var x = new XMLHttpRequest();
x.open('GET', '/slow', true);
x.send();
x.abort();
result = x.readyState;
]]
)
eq(abort_err, nil, 'aborted xhr runs')
eq(abort_out, '0', 'aborted xhr resets readyState')
eq(#abort_page.web.entries, 0, 'aborted xhr is removed from in-flight entries')
