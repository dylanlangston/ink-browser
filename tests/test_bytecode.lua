local Compiler = dofile('src/js/compiler.lua')
local Bytecode = dofile('src/js/bytecode.lua')
local ByteStore = dofile('src/js/bytecode_store.lua')
local ByteVM = dofile('src/js/bytecode_vm.lua')
local VM = dofile('src/js/vm.lua')
local Platform = dofile('src/platform.lua')
local V = VM.V

local function same_value(a, b)
  if type(a) == 'number' and type(b) == 'number' and a ~= a and b ~= b then
    return true
  end
  return a == b
end

local function same_list(a, b, label)
  a, b = a or {}, b or {}
  check(#a == #b, label .. ' length')
  for i = 1, #a do
    check(same_value(a[i], b[i]), label .. '[' .. i .. ']')
  end
end

local function same_chunk(a, b, label)
  check(type(a) == 'table' and type(b) == 'table', label .. ' is a table')
  if a then
    check((a.name or '') == (b.name or ''), label .. ' name')
    same_list(a.params, b.params, label .. ' params')
    same_list(a.vars, b.vars, label .. ' vars')
    check(#a.code == #b.code, label .. ' code length')
    for i = 1, #a.code do
      check(same_value(a.code[i], b.code[i]), label .. ' code[' .. i .. ']')
    end
    check(#a.consts == #b.consts, label .. ' const count')
    for i = 1, #a.consts do
      local ca, cb = a.consts[i], b.consts[i]
      if type(ca) == 'table' or type(cb) == 'table' then
        check(type(ca) == 'table' and type(cb) == 'table', label .. ' const table')
        if ca and cb then
          if ca.__regex or cb.__regex then
            check(ca.__regex == true and cb.__regex == true, label .. ' regex tag')
            check(ca.pattern == cb.pattern and ca.flags == cb.flags, label .. ' regex')
          else
            same_chunk(ca, cb, label .. ' const fn')
          end
        end
      else
        check(same_value(ca, cb), label .. ' const[' .. i .. ']')
      end
    end
    check(a.rest_name == b.rest_name, label .. ' rest_name')
    check(same_value(a.rest_index, b.rest_index), label .. ' rest_index')
    check(same_value(a.length, b.length), label .. ' length')
    same_list(a.imports, b.imports, label .. ' imports')
    for _, field in ipairs({ 'is_global', 'is_module', 'is_arrow', 'is_class', 'is_async', 'needs_extra' }) do
      check((a[field] == true) == (b[field] == true), label .. ' ' .. field)
    end
  end
end

local ROUNDTRIP = {
  'result = 1 + 2 * 3;',
  'function fib(n){return n<=1?n:fib(n-1)+fib(n-2);} var s=0; for(var i=0;i<20;i++){s+=fib(i);} result=s;',
  'var k=""; for (var p in {a:1,b:2}) k += p; result=k;',
  'var r=""; switch(2){case 1:r="a";case 2:r="b";break;default:r="c";} result=r;',
  'function outer(){var x=1; return function(){x++; return x;};} var g=outer(); g(); result=g();',
  'try { throw new TypeError("x"); } catch (e) { result = e instanceof TypeError; }',
  'var r=/a+/gi; result=r.test("BAA");',
  'const f=(a=2,b=a+1,...r)=>{return a+b+r.length;}; result=f();',
  'var a=[1,...[2,3]]; result=a.length;',
  'class A{constructor(x){this.x=x;} get y(){return this.x*2;}} class B extends A{constructor(x){super(x);} m(){return super.m();}} var b=new B(2); result=b.y;',
  'var t=`a${1+2}c`; result=t;',
  'var {a:{b}}=({a:{b:3}}); result=b;',
  'import { x } from "./m.js"; export const y = x + 1;',
  'result = 1392019789 + 0.5;',
}
for i, source in ipairs(ROUNDTRIP) do
  local ok, chunk = pcall(Compiler.compile, source)
  check(ok, 'compile fixture ' .. i .. ': ' .. tostring(chunk))
  if ok then
    local packed = Bytecode.encode(chunk)
    local decoded = Bytecode.decode(packed)
    same_chunk(chunk, decoded, 'fixture ' .. i)
    check(#packed < #source * 4 + 64, 'packed fixture ' .. i .. ' is bounded')
  end
end

local function vm_result(chunk)
  local rt = VM.new()
  local ok, err = pcall(VM.run, rt, chunk)
  if not ok then
    return nil, tostring(err)
  end
  return V.to_string(rt, rt.global.props.result)
end

local EXECUTE = {
  'result = 1 + 2 * 3;',
  'function fib(n){return n<=1?n:fib(n-1)+fib(n-2);} result=fib(10);',
  'var s=0; for(var i=0;i<100;i++){s=s+(i%7)*2;} result=s;',
  'function add(a,b){return a+b;} result=add(3,4);',
  'var i=0,s=0; while(i<10){i++;s+=i;} result=s;',
  'result = "a" + "b";',
  'function f(a){if(a==3)return 9; return a*2;} result=f(3)+f(4);',
}
for i, source in ipairs(EXECUTE) do
  local chunk = Compiler.compile(source)
  local packed = Bytecode.encode(chunk)
  local want = vm_result(chunk)
  local decoded = Bytecode.decode(packed)
  local got_table = vm_result(decoded)
  eq(got_table, want, 'decoded execution ' .. i)
  local state = ByteVM.start(packed)
  local status = 'running'
  local guard = 0
  while status == 'running' and guard < 10000 do
    status = ByteVM.step(state, 37)
    guard = guard + 1
  end
  eq(status, 'done', 'bytecode vm status ' .. i)
  local got = state.global_env.vars.result
  local got_text = got == ByteVM.UNDEF and 'undefined' or tostring(got)
  eq(got_text, want, 'bytecode vm execution ' .. i)
  check(guard > 0 and state.steps > 0, 'bytecode vm steps ' .. i)
end

local unsupported = Bytecode.encode(Compiler.compile('result = ({a:1}).a;'))
local bad_state = ByteVM.start(unsupported)
local bad_status, bad_err = ByteVM.step(bad_state, 1000)
eq(bad_status, 'error', 'bytecode vm rejects unsupported opcode')
check(type(bad_err) == 'string' and #bad_err > 0, 'bytecode vm error text')

local packed_fib =
  Bytecode.encode(Compiler.compile('function fib(n){return n<=1?n:fib(n-1)+fib(n-2);} result=fib(12);'))
local full = ByteVM.start(packed_fib)
eq(ByteVM.step(full, 1000000), 'done', 'full bytecode vm run finishes')
local sliced = ByteVM.start(packed_fib)
local packed_big = Bytecode.encode(Compiler.compile('var x=0;' .. string.rep('x=x+1;', 90) .. 'result=x;'))
check(#packed_big > 512, 'large bytecode spans chunks')
local reads, max_read = 0, 0
local sized = Bytecode.IO.chunk_reader(function(offset, len)
  reads = reads + 1
  max_read = math.max(max_read, len)
  return packed_big:sub(offset + 1, offset + len)
end, #packed_big, 256)
local chunked = Bytecode.decode(sized)
same_chunk(Bytecode.decode(packed_big), chunked, 'chunked decode')
check(reads > 1, 'chunked decode reads multiple chunks')
check(max_read <= 256, 'chunked decode respects chunk size')

local step_count = 0
local slice_status = 'running'
while slice_status == 'running' do
  slice_status = ByteVM.step(sliced, 13)
  step_count = step_count + 1
end
eq(slice_status, 'done', 'sliced bytecode vm finishes')
eq(sliced.global_env.vars.result, full.global_env.vars.result, 'sliced result matches')
check(step_count > 1, 'sliced execution resumes across steps')

check(pcall(Bytecode.decode, packed_fib:sub(1, #packed_fib - 1)) == false, 'truncated bytecode rejected')
check(pcall(Bytecode.decode, packed_fib .. 'x') == false, 'trailing bytecode rejected')
check(pcall(Bytecode.decode, 'BAD!' .. packed_fib:sub(5)) == false, 'bad magic rejected')
check(pcall(Bytecode.encode, { code = { 255 } }) == false, 'unknown opcode rejected')
check(pcall(Bytecode.encode, nil) == false, 'nil chunk rejected')
check(pcall(
  Bytecode.decode,
  Bytecode.IO.chunk_reader(function()
    return nil
  end, #packed_fib, 256)
) == false, 'failed chunk read rejected')

local function fake_sha(data)
  local h1, h2 = 1, 7
  for i = 1, #data do
    local b = data:byte(i)
    h1 = (h1 * 31 + b) % 65521
    h2 = (h2 * 17 + b) % 65519
  end
  return string.rep(string.format('%04x%04x', h1, h2), 4)
end

local counts = { b64enc = 0, b64dec = 0, sha = 0 }
local ctx = {
  base64 = {
    encode = function(_, data)
      counts.b64enc = counts.b64enc + 1
      return ByteStore.b64encode(data)
    end,
    decode = function(_, data)
      counts.b64dec = counts.b64dec + 1
      return ByteStore.b64decode(data)
    end,
  },
  hash = {
    sha256 = function(_, data)
      counts.sha = counts.sha + 1
      return fake_sha(data)
    end,
  },
}
local platform = Platform.new(ctx)
local sample = Compiler.compile(EXECUTE[2])
local sealed = ByteStore.pack(platform, sample)
eq(sealed:byte(5), 1, 'store packs a sha256 digest when native hash exists')
same_chunk(ByteStore.open(platform, sealed), sample, 'store raw round trip')
check(counts.sha >= 2, 'store invokes native sha256 through platform')
local tampered = sealed:sub(1, 5) .. sealed:sub(6, #sealed - 1) .. string.char(sealed:byte(#sealed) + 1)
local bad_open, bad_reason = ByteStore.open(platform, tampered)
eq(bad_open, nil, 'tampered packed bytecode rejected')
eq(bad_reason, 'checksum_mismatch', 'tampered packed bytecode reason')
local text_blob = ByteStore.pack(platform, sample, { base64 = true })
check(text_blob:sub(1, 4) ~= ByteStore.MAGIC, 'base64 blob is text')
check(counts.b64enc >= 1, 'store uses native base64 encode')
same_chunk(ByteStore.open(platform, text_blob), sample, 'store base64 round trip')
check(counts.b64dec >= 1, 'store uses native base64 decode')
eq(ByteStore.open(platform, 'not base64!'), nil, 'invalid base64 rejected')
local plain_blob = ByteStore.pack(nil, sample)
eq(plain_blob:byte(5), 0, 'no digest without platform')
same_chunk(ByteStore.open(nil, plain_blob), sample, 'store works without platform')
same_chunk(
  ByteStore.open(nil, ByteStore.pack(nil, sample, { base64 = true })),
  sample,
  'store fallback base64'
)
local no_hash = Platform.new({})
local unverified = ByteStore.pack(no_hash, sample)
eq(unverified:byte(5), 0, 'missing native hash omits digest')
same_chunk(ByteStore.open(no_hash, unverified), sample, 'store opens without native hash')
local hashed_without_hash = ByteStore.pack(platform, sample)
eq(ByteStore.open(no_hash, hashed_without_hash), nil, 'digest requires native hash to verify')
eq(select(2, ByteStore.open(no_hash, hashed_without_hash)), 'hash_unavailable', 'missing hash reason')

local Arena = dofile('src/arena.lua')
local file_store = {}
local file_calls = { read = 0, write = 0 }
local fake_files = {}
function fake_files:size(name)
  return file_store[name] and #file_store[name] or 0
end
function fake_files:exists(name)
  return file_store[name] ~= nil
end
function fake_files:list()
  local out = {}
  for name in pairs(file_store) do
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end
function fake_files:read(name, offset, len)
  file_calls.read = file_calls.read + 1
  if len > 65536 then
    return nil, 'invalid_argument'
  end
  local data = file_store[name]
  if not data then
    return nil, 'not_found'
  end
  return data:sub(offset + 1, offset + len)
end
function fake_files:write(name, data)
  file_calls.write = file_calls.write + 1
  if #data > 262144 then
    return false
  end
  file_store[name] = data
  return true
end
function fake_files:append(name, data)
  file_calls.write = file_calls.write + 1
  if #data > 262144 then
    return false
  end
  file_store[name] = (file_store[name] or '') .. data
  return true
end
function fake_files:remove(name)
  file_store[name] = nil
  return true
end
local arena_platform = Platform.new({ files = fake_files, hash = ctx.hash, base64 = ctx.base64 })
local arena = assert(Arena.open(arena_platform, 'ir', { chunk = 256, fresh = true }))
local arena_blob = ByteStore.pack(arena_platform, sample)
local arena_handle = assert(arena:put(arena_blob))
assert(arena:put(ByteStore.pack(arena_platform, sample, { base64 = true })))
check(arena:stats().chunks >= 2, 'bytecode arena spans chunks')
assert(arena:compact())
same_chunk(
  ByteStore.open(arena_platform, arena:get(arena_handle)),
  sample,
  'arena stored bytecode round trip'
)
check(file_calls.read > 0 and file_calls.write > 0, 'arena bytecode exercised host files')
