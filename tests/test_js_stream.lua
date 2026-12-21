local VM = dofile('src/js/vm.lua')
local Compiler = dofile('src/js/compiler.lua')
local Lexer = dofile('src/js/lexer.lua')
local Bytecode = dofile('src/js/bytecode.lua')
local V = VM.V

local function run_chunk(chunk)
  local rt = VM.new()
  local ok, err = pcall(VM.run, rt, chunk)
  if not ok then
    return nil, tostring(err)
  end
  return V.to_string(rt, rawget(rt.global.props, 'result'))
end

local function reader_for(source, fail_after)
  local reads, max_read = 0, 0
  local failed = false
  local function read_fn(offset, len)
    reads = reads + 1
    max_read = math.max(max_read, len)
    if fail_after and reads > fail_after then
      failed = true
      return nil, 'io_error'
    end
    return source:sub(offset + 1, offset + len)
  end
  return read_fn, function()
    return reads, max_read, failed
  end
end

local function stream_compile(source, opts)
  opts = opts or {}
  local read_fn, stats = reader_for(source)
  local lexer =
    Lexer.from_reader(read_fn, #source, { chunk = opts.chunk or 256, first = opts.first, last = opts.last })
  local chunk, err = VM.compile_lexer(lexer, opts)
  local reads, max_read = stats()
  return chunk, err, reads, max_read
end

local sources = {
  'result = 1 + 2 * 3;',
  'var s="a\\n\\x41\\u0042\\u{43}"; result=s;',
  'var t=`x${1+2}y${`z${4}`}q`; result=t;',
  'var r=/a[b\\/]c+/gi; result=r.test("ABc")+","+r.flags;',
  '/* comment with newline\nand */ var x=1; result=x;',
  '// line comment\nvar x=2; result=x;',
  'function fib(n){return n<=1?n:fib(n-1)+fib(n-2);} result=fib(8);',
  'const f=({a,b=2},...r)=>a+b+r.length; result=f({a:1},9);',
  'var n=0; for (var i=0;i<4;i++){ if(i==2) continue; n+=i; } result=n;',
  'var x=0x1234abcd; result=x;',
  'var s="' .. string.rep('q', 700) .. '"; result=s.length;',
  '/*' .. string.rep('a', 250) .. '*/ var y=3; result=y;',
  'var x=1; try { throw "e"; } catch(e) { x=e; } result=x;',
  'var t=`line1\r\nline2\\`x${1+2}`; result=t;',
  'var t=`' .. string.rep('templ ', 140) .. '${40+2}' .. string.rep(' tail', 70) .. '`; result=t.length;',
}

for i, source in ipairs(sources) do
  local text_chunk = assert(Compiler.compile(source))
  for _, chunk_size in ipairs({ 256, 333 }) do
    local chunk, err, reads, max_read = stream_compile(source, { chunk = chunk_size })
    check(chunk ~= nil, 'stream compile ' .. i .. ' chunk ' .. chunk_size .. ': ' .. tostring(err))
    if chunk then
      eq(
        Bytecode.encode(chunk),
        Bytecode.encode(text_chunk),
        'stream bytecode matches ' .. i .. ' chunk ' .. chunk_size
      )
      local want = run_chunk(text_chunk)
      local got = run_chunk(chunk)
      eq(got, want, 'stream execution matches ' .. i .. ' chunk ' .. chunk_size)
      check(max_read <= chunk_size, 'stream read respects chunk cap ' .. i)
    end
  end
end

local boundary = '/*' .. string.rep('x', 256 - 4) .. '*/ var a = 1; result = a + 2;'
local boundary_chunk = assert(stream_compile(boundary, { chunk = 256 }))
eq(run_chunk(boundary_chunk), '3', 'block comment close across chunk boundary')

local line_boundary = '//' .. string.rep('x', 255) .. '\nvar b = 4; result = b;'
local line_chunk = assert(stream_compile(line_boundary, { chunk = 256 }))
eq(run_chunk(line_chunk), '4', 'line comment newline across chunk boundary')

local pattern_boundary = 'var z = 0x' .. string.rep('a', 260) .. '; result = 1;'
local pattern_chunk, pattern_err = stream_compile(pattern_boundary, { chunk = 256 })
check(pattern_chunk ~= nil, 'hex number across chunks ' .. tostring(pattern_err))

local module_source = 'import { x } from "./m.js"; export const y = x + 1; result = y;'
local module_text = Compiler.compile(module_source, { module = true })
local module_stream = assert(stream_compile(module_source, { module = true }))
eq(Bytecode.encode(module_stream), Bytecode.encode(module_text), 'module stream compile matches')
check(module_stream.imports and module_stream.imports[1] == './m.js', 'module imports preserved')

local extra_chunk, extra_err = VM.compile_stream(function(offset, len)
  return module_source:sub(offset + 1, offset + len)
end, #module_source, { needs_extra = true, chunk = 256 })
check(extra_chunk ~= nil, 'compile_stream accepts needs_extra: ' .. tostring(extra_err))
check(extra_chunk.needs_extra == true, 'compile_stream preserves needs_extra flag')

local bad_source = 'var x = 1;\nvar y = 2;\nvar z = ;'
local ok_text, err_text = pcall(Compiler.compile, bad_source)
check(not ok_text, 'text syntax error fails')
local bad_lexer = Lexer.from_reader(function(offset, len)
  return bad_source:sub(offset + 1, offset + len)
end, #bad_source, { chunk = 256 })
local ok_stream, err_stream = pcall(Compiler.compile_lexer, bad_lexer)
check(not ok_stream, 'stream syntax error fails')
eq(err_stream, err_text, 'stream syntax error matches text error')

local comment_error = '/*' .. string.rep('line\n', 120) .. '*/\nvar bad = ;'
local ok_ce, err_ce = pcall(Compiler.compile, comment_error)
check(not ok_ce, 'comment line syntax error fails')
local ce_lexer = Lexer.from_reader(function(offset, len)
  return comment_error:sub(offset + 1, offset + len)
end, #comment_error, { chunk = 256 })
local ok_cs, err_cs = pcall(Compiler.compile_lexer, ce_lexer)
check(not ok_cs, 'stream comment line syntax error fails')
eq(err_cs, err_ce, 'block comment line numbers match text lexer')

local fail_source = 'var x = 1;' .. string.rep(' ', 300) .. 'result = x;'
local fail_reads = 0
local fail_chunk, fail_err = VM.compile_stream(function(offset, len)
  fail_reads = fail_reads + 1
  if fail_reads > 1 then
    return nil, 'io_error'
  end
  return fail_source:sub(offset + 1, offset + len)
end, #fail_source, { chunk = 256 })
eq(fail_chunk, nil, 'read failure aborts stream compile')
check(type(fail_err) == 'string' and fail_err:find('read failed', 1, true) ~= nil, 'read failure error text')

local scan_cases = {
  { 'var s = "Promise"; result = 1;', true },
  { 'var x = 1; result = x;', false },
  { 'result = new Map();', true },
  { 'var xPromise = 1; result = xPromise;', false },
  { 'var x = 1; // fetch\n result = x;', true },
  { 'var x = 1; // note\n result = x;', false },
  { 'async function f(){ await 1; } result=1;', true },
}
for i, case in ipairs(scan_cases) do
  local source, want_extra = case[1], case[2]
  local scan, serr = VM.scan_source(function(offset, len)
    return source:sub(offset + 1, offset + len)
  end, #source, { chunk = 256 })
  check(scan ~= nil, 'scan succeeds ' .. i .. ': ' .. tostring(serr))
  if scan then
    eq(scan.extra, want_extra, 'scan extra flag ' .. i)
    if scan.extra then
      local first = source:find('%S')
      local last = #source
      while last >= 1 and source:sub(last, last):match('%s') do
        last = last - 1
      end
      eq(scan.first, first, 'scan trim first ' .. i)
      eq(scan.last, last, 'scan trim last ' .. i)
    end
  end
end

local split_prefix = 'var pad = 1;'
local token_at_boundary = split_prefix .. '/*' .. string.rep('x', 256 - #split_prefix - 4) .. '*/Promise'
local scan_boundary, scan_boundary_err = VM.scan_source(function(offset, len)
  return token_at_boundary:sub(offset + 1, offset + len)
end, #token_at_boundary, { chunk = 256 })
check(scan_boundary ~= nil, 'scan boundary token ' .. tostring(scan_boundary_err))
check(scan_boundary.extra == true, 'extra token crossing chunk boundary detected')

local false_prefix = 'var pad = 1;/*' .. string.rep('x', 256 - #split_prefix - 4) .. '*/Promisex'
local scan_false = assert(VM.scan_source(function(offset, len)
  return false_prefix:sub(offset + 1, offset + len)
end, #false_prefix, { chunk = 256 }))
check(scan_false.extra == false, 'word crossing chunk boundary does not false-positive')

local trimmed = '  \n\t var x = 1; \n'
local scan_trim = assert(VM.scan_source(function(offset, len)
  return trimmed:sub(offset + 1, offset + len)
end, #trimmed, { chunk = 256 }))
eq(scan_trim.first, 6, 'scan leading trim position')
eq(scan_trim.last, #trimmed - 2, 'scan trailing trim position')

local spaces = ' \n\t\r\v\f '
local scan_spaces = assert(VM.scan_source(function(offset, len)
  return spaces:sub(offset + 1, offset + len)
end, #spaces, { chunk = 256 }))
check(scan_spaces.first == nil and scan_spaces.last == nil, 'whitespace-only scan has no bounds')
check(scan_spaces.extra == false, 'whitespace-only scan has no extra flag')

local range_source = '  var q = 5; result = q;  '
local range_chunk = assert(stream_compile(range_source, { chunk = 256, first = 3, last = #range_source - 2 }))
eq(run_chunk(range_chunk), '5', 'lexer range compiles trimmed view')
