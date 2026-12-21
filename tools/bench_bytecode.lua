local Compiler = dofile('src/js/compiler.lua')
local Bytecode = dofile('src/js/bytecode.lua')
local ByteVM = dofile('src/js/bytecode_vm.lua')
local Meta = dofile('src/js/bytecode_meta.lua')
local VM = dofile('src/js/vm.lua')
local Op = dofile('src/js/opcodes.lua')
local V = VM.V

local floor = math.floor

local function read_file(path)
  local f = io.open(path, 'rb')
  if not f then
    return ''
  end
  local data = f:read('a') or ''
  f:close()
  return data
end

local function extract_scripts(path)
  local html = read_file(path)
  local out = {}
  for body in html:gmatch('<[Ss][Cc][Rr][Ii][Pp][Tt][^>]*>(.-)</[Ss][Cc][Rr][Ii][Pp][Tt]>') do
    if body:match('%S') then
      out[#out + 1] = body
    end
  end
  return out
end

local function synthetic_source(n)
  local out = {}
  for i = 1, n do
    out[#out + 1] = string.format(
      'function f%d(x){var s=0; for(var j=0;j<8;j++){s=s+x*j+%d;} return s;}',
      i,
      i
    )
  end
  out[#out + 1] = 'var total=0;'
  for i = 1, n do
    out[#out + 1] = string.format('total+=f%d(%d);', i, i)
  end
  out[#out + 1] = 'result=total;'
  return table.concat(out, '\n')
end

local function chunk_stats(chunk, acc)
  acc = acc or { functions = 0, instructions = 0, code_elems = 0, consts = 0, strings = 0, string_bytes = 0 }
  acc.functions = acc.functions + 1
  acc.code_elems = acc.code_elems + #chunk.code
  local code = chunk.code
  local i = 1
  while i <= #code do
    local op = code[i]
    local kind = Bytecode.OPERAND[Op.NAMES[op]]
    acc.instructions = acc.instructions + 1
    i = i + (kind and 2 or 1)
  end
  for _, c in ipairs(chunk.consts or {}) do
    acc.consts = acc.consts + 1
    if type(c) == 'string' then
      acc.strings = acc.strings + 1
      acc.string_bytes = acc.string_bytes + #c
    elseif type(c) == 'table' and c.__regex ~= true and c.code then
      chunk_stats(c, acc)
    end
  end
  return acc
end

local function same_number(a, b)
  return a == b or (type(a) == 'number' and type(b) == 'number' and a ~= a and b ~= b)
end

local function chunk_equal(a, b)
  if (a.name or '') ~= (b.name or '') or #a.code ~= #b.code or #a.consts ~= #b.consts then
    return false
  end
  for i = 1, #a.code do
    if not same_number(a.code[i], b.code[i]) then
      return false
    end
  end
  for i = 1, #a.consts do
    local ca, cb = a.consts[i], b.consts[i]
    if type(ca) == 'table' or type(cb) == 'table' then
      if type(ca) ~= 'table' or type(cb) ~= 'table' then
        return false
      end
      if ca.__regex or cb.__regex then
        if ca.pattern ~= cb.pattern or ca.flags ~= cb.flags then
          return false
        end
      elseif not chunk_equal(ca, cb) then
        return false
      end
    elseif not same_number(ca, cb) then
      return false
    end
  end
  return true
end

local function gc_bytes()
  collectgarbage('collect')
  collectgarbage('collect')
  return floor(collectgarbage('count') * 1024)
end

local function ms(start)
  return (os.clock() - start) * 1000
end

local sources = {}
for _, path in ipairs({
  'fixtures/acid3.html',
  'fixtures/wikipedia-portal.html',
  'fixtures/wikipedia-article.html',
  'fixtures/wikipedia-search.html',
  'fixtures/wikipedia-desktop.html',
}) do
  for _, body in ipairs(extract_scripts(path)) do
    sources[#sources + 1] = body
  end
end
sources[#sources + 1] = synthetic_source(120)

local source_bytes, compiled_sources, failed = 0, 0, 0
for _, source in ipairs(sources) do
  source_bytes = source_bytes + #source
  local ok = pcall(Compiler.compile, source)
  if ok then
    compiled_sources = compiled_sources + 1
  else
    failed = failed + 1
  end
end

local base_heap = gc_bytes()
local t0 = os.clock()
local chunks = {}
for _, source in ipairs(sources) do
  local ok, chunk = pcall(Compiler.compile, source)
  if ok then
    chunks[#chunks + 1] = chunk
  end
end
local compile_ms = ms(t0)
local table_heap = gc_bytes() - base_heap

local agg = { functions = 0, instructions = 0, code_elems = 0, consts = 0, strings = 0, string_bytes = 0 }
for _, chunk in ipairs(chunks) do
  chunk_stats(chunk, agg)
end

t0 = os.clock()
local packed = {}
for i, chunk in ipairs(chunks) do
  packed[i] = Bytecode.encode(chunk)
end
local encode_ms = ms(t0)
local packed_bytes = 0
for _, p in ipairs(packed) do
  packed_bytes = packed_bytes + #p
end

t0 = os.clock()
local roundtrip_ok, decoded_check = 0, 0
for i, p in ipairs(packed) do
  local decoded = Bytecode.decode(p)
  decoded_check = decoded_check + chunk_stats(decoded).code_elems
  if chunk_equal(chunks[i], decoded) then
    roundtrip_ok = roundtrip_ok + 1
  end
end
local decode_ms = ms(t0)

chunks = nil
collectgarbage('collect')
collectgarbage('collect')
local packed_only_heap = gc_bytes() - base_heap

local sample_blob = Bytecode.encode(Compiler.compile('function fib(n){return n<=1?n:fib(n-1)+fib(n-2);} result=fib(10);'))
t0 = os.clock()
for _ = 1, 200 do
  Meta.parse(sample_blob)
end
local meta_parse_ms = ms(t0)

print(string.format('engine=%s maxint=%s', _VERSION, tostring(math.maxinteger)))
print(
  string.format(
    'corpus sources=%d compiled=%d failed=%d source_bytes=%d',
    #sources,
    compiled_sources,
    failed,
    source_bytes
  )
)
print(
  string.format(
    'size packed_bytes=%d bytes_per_instruction=%.2f bytes_per_source_byte=%.3f functions=%d instructions=%d code_elems=%d consts=%d string_consts=%d string_const_bytes=%d',
    packed_bytes,
    packed_bytes / math.max(1, agg.instructions),
    packed_bytes / math.max(1, source_bytes),
    agg.functions,
    agg.instructions,
    agg.code_elems,
    agg.consts,
    agg.strings,
    agg.string_bytes
  )
)
print(string.format('heap table_bytes=%d packed_bytes=%d', table_heap, packed_bytes))
print(
  string.format(
    'time compile_ms=%.2f encode_ms=%.2f decode_ms=%.2f meta_parse_us=%.2f',
    compile_ms,
    encode_ms,
    decode_ms,
    meta_parse_ms * 1000 / 200
  )
)
print(string.format('roundtrip_ok=%d/%d decoded_code_elems=%d', roundtrip_ok, #packed, decoded_check))

local function run_vm(chunk, rt)
  local state = VM.start(rt, chunk)
  local status = VM.step(state, 100000000)
  if status ~= 'done' then
    return nil, nil
  end
  return V.to_string(rt, rt.global.props.result), state.steps
end

local programs = {
  {
    name = 'arith_loop',
    source = 'var s=0; for(var i=0;i<4000;i++){s=s+(i%7)*2-(i%3);} result=s;',
    runs = 10,
  },
  {
    name = 'fib14',
    source = 'function fib(n){return n<=1?n:fib(n-1)+fib(n-2);} result=fib(14);',
    runs = 10,
  },
  {
    name = 'call_loop',
    source = 'var add=function(a,b){return a+b;}; var s=0; for(var i=0;i<3000;i++){s=add(s,i%13);} result=s;',
    runs = 10,
  },
}

for _, program in ipairs(programs) do
  local chunk = Compiler.compile(program.source)
  local blob = Bytecode.encode(chunk)
  local decoded_chunk = Bytecode.decode(blob)
  local rt = VM.new()
  local expected, steps_table = run_vm(chunk, rt)
  local got_dec = run_vm(decoded_chunk, rt)
  assert(expected == got_dec, program.name .. ' decoded mismatch')
  local byte_state = ByteVM.start(blob)
  local bstatus = ByteVM.step(byte_state, 100000000)
  assert(bstatus == 'done', program.name .. ' bytevm failed: ' .. tostring(bstatus))
  local got_byte = byte_state.global_env.vars.result
  local got_byte_text = got_byte == ByteVM.UNDEF and 'undefined' or tostring(got_byte)
  assert(got_byte_text == expected, program.name .. ' bytevm mismatch')
  local steps_byte = byte_state.steps

  local table_ms, decoded_ms, byte_ms = 0, 0, 0
  for _ = 1, program.runs do
    local t = os.clock()
    assert(run_vm(chunk, rt))
    table_ms = table_ms + ms(t)
    t = os.clock()
    assert(run_vm(decoded_chunk, rt))
    decoded_ms = decoded_ms + ms(t)
    t = os.clock()
    local state = ByteVM.start(blob)
    local status = ByteVM.step(state, 100000000)
    assert(status == 'done')
    byte_ms = byte_ms + ms(t)
  end
  print(
    string.format(
      'bench %s source_bytes=%d packed_bytes=%d instructions=%d vm_steps=%d byte_steps=%d table_ms=%.3f decoded_ms=%.3f bytevm_ms=%.3f bytevm_ratio=%.2f table_steps_per_s=%.0f bytevm_steps_per_s=%.0f',
      program.name,
      #program.source,
      #blob,
      chunk_stats(chunk).instructions,
      steps_table,
      steps_byte,
      table_ms,
      decoded_ms,
      byte_ms,
      byte_ms / math.max(0.000001, table_ms),
      (steps_table * program.runs) / math.max(0.000001, table_ms / 1000),
      (steps_byte * program.runs) / math.max(0.000001, byte_ms / 1000)
    )
  )
end
