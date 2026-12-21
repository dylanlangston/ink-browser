-- Packed function-tree codec for the JS compiler chunks.
local Op = dofile('src/js/opcodes.lua')
local IO = dofile('src/js/bytecode_io.lua')

local Bytecode = {}
Bytecode.IO = IO

local MAX_DEPTH = 64
local MAX_COUNT = 1048576

local OPERAND = {
  PUSH_NUM = 'num',
  PUSH_STR = 'index',
  PUSH_REGEX = 'index',
  GET_VAR = 'index',
  SET_VAR = 'index',
  DECL_VAR = 'index',
  DELETE_VAR = 'index',
  TYPEOF_VAR = 'index',
  MAKE_FUNCTION = 'index',
  CALL = 'index',
  NEW = 'index',
  JFALSE = 'jump',
  JTRUE = 'jump',
  JUMP = 'jump',
  JNULLISH = 'jump',
  TRY = 'jump',
  CATCH_STORE = 'index',
  DECL_CONST = 'index',
  CALL_SUPER = 'signed',
  SET_PARENT_VAR = 'index',
}
Bytecode.OPERAND = OPERAND

local FLAG_GLOBAL, FLAG_MODULE, FLAG_ARROW, FLAG_CLASS = 1, 2, 4, 8
local FLAG_ASYNC, FLAG_EXTRA, FLAG_IMPORTS = 16, 32, 64

local function fail(msg)
  error(msg, 0)
end

local function flag(flags, bit)
  return math.floor(flags / bit) % 2 == 1
end

local function scan_code(code)
  local ops, starts = {}, {}
  local i, n = 1, #code
  while i <= n do
    local op = code[i]
    if type(op) ~= 'number' or op ~= math.floor(op) or op < 1 or op > #Op.NAMES then
      fail('invalid opcode at ' .. tostring(i))
    end
    local kind = OPERAND[Op.NAMES[op]]
    starts[i] = #ops + 1
    if kind then
      if i + 1 > n then
        fail('missing operand at ' .. tostring(i))
      end
      ops[#ops + 1] = { op = op, kind = kind, arg = code[i + 1] }
      i = i + 2
    else
      ops[#ops + 1] = { op = op }
      i = i + 1
    end
  end
  return ops, starts
end

local function write_strings(parts, list)
  list = list or {}
  IO.write_uvarint(parts, #list)
  for i = 1, #list do
    IO.write_string(parts, list[i])
  end
end

local function write_opt_string(parts, value)
  if value == nil then
    parts[#parts + 1] = '\0'
  else
    parts[#parts + 1] = '\1'
    IO.write_string(parts, value)
  end
end

local function write_opt_number(parts, value)
  if value == nil then
    parts[#parts + 1] = '\0'
  else
    parts[#parts + 1] = '\1'
    IO.write_number(parts, value)
  end
end

local encode_function

local function encode_const(parts, value, depth)
  local t = type(value)
  if value == nil then
    parts[#parts + 1] = '\0'
  elseif t == 'boolean' then
    parts[#parts + 1] = value and '\1\1' or '\1\0'
  elseif t == 'number' then
    parts[#parts + 1] = '\2'
    IO.write_number(parts, value)
  elseif t == 'string' then
    parts[#parts + 1] = '\3'
    IO.write_string(parts, value)
  elseif t == 'table' and value.__regex == true then
    parts[#parts + 1] = '\4'
    IO.write_string(parts, tostring(value.pattern or ''))
    IO.write_string(parts, tostring(value.flags or ''))
  elseif t == 'table' and type(value.code) == 'table' then
    parts[#parts + 1] = '\5'
    encode_function(parts, value, depth + 1)
  else
    fail('unsupported constant type ' .. t)
  end
end

encode_function = function(parts, chunk, depth)
  if depth > MAX_DEPTH then
    fail('bytecode nesting too deep')
  end
  local ops, starts = scan_code(chunk.code or {})
  local flags = 0
  if chunk.is_global == true then
    flags = flags + FLAG_GLOBAL
  end
  if chunk.is_module == true then
    flags = flags + FLAG_MODULE
  end
  if chunk.is_arrow == true then
    flags = flags + FLAG_ARROW
  end
  if chunk.is_class == true then
    flags = flags + FLAG_CLASS
  end
  if chunk.is_async == true then
    flags = flags + FLAG_ASYNC
  end
  if chunk.needs_extra == true then
    flags = flags + FLAG_EXTRA
  end
  if chunk.imports ~= nil then
    flags = flags + FLAG_IMPORTS
  end
  parts[#parts + 1] = string.char(flags)
  IO.write_string(parts, chunk.name or '')
  write_strings(parts, chunk.params)
  write_strings(parts, chunk.vars)
  if chunk.imports ~= nil then
    write_strings(parts, chunk.imports)
  end
  write_opt_string(parts, chunk.rest_name)
  write_opt_number(parts, chunk.rest_index)
  write_opt_number(parts, chunk.length)
  local consts = chunk.consts or {}
  IO.write_uvarint(parts, #consts)
  for i = 1, #consts do
    encode_const(parts, consts[i], depth)
  end
  local inst_bytes, offsets = {}, {}
  local code_len = 0
  for i = 1, #ops do
    local inst = ops[i]
    local raw = { string.char(inst.op) }
    local kind = inst.kind
    if kind == 'num' then
      IO.write_number(raw, inst.arg)
    elseif kind == 'jump' then
      raw[#raw + 1] = '\0\0\0\0'
    elseif kind == 'signed' then
      IO.write_svarint(raw, inst.arg)
    elseif kind == 'index' then
      IO.write_uvarint(raw, inst.arg)
    end
    local bytes = table.concat(raw)
    inst_bytes[i] = bytes
    offsets[i] = code_len
    code_len = code_len + #bytes
  end
  for i = 1, #ops do
    local inst = ops[i]
    if inst.kind == 'jump' then
      local target = inst.arg
      local ordinal
      if target == #(chunk.code or {}) + 1 then
        ordinal = #ops + 1
      else
        ordinal = starts[target]
      end
      if not ordinal then
        fail('jump target is not an instruction')
      end
      local target_byte = ordinal == #ops + 1 and code_len or offsets[ordinal]
      local bytes = inst_bytes[i]
      inst_bytes[i] = bytes:sub(1, #bytes - 4) .. IO.pack('<I4', target_byte)
    end
  end
  IO.write_uvarint(parts, #ops)
  for i = 1, #ops do
    parts[#parts + 1] = inst_bytes[i]
  end
end

function Bytecode.encode(chunk)
  if type(chunk) ~= 'table' or type(chunk.code) ~= 'table' then
    fail('chunk expected')
  end
  local parts = { IO.MAGIC }
  encode_function(parts, chunk, 0)
  return table.concat(parts)
end

local function read_strings(r)
  local count = r:uvarint()
  if count > MAX_COUNT then
    fail('list too large')
  end
  local out = {}
  for i = 1, count do
    out[i] = r:string()
  end
  return out
end

local function read_opt_string(r)
  local tag = r:byte()
  if tag == 0 then
    return nil
  elseif tag == 1 then
    return r:string()
  end
  fail('invalid optional string')
end

local function read_opt_number(r)
  local tag = r:byte()
  if tag == 0 then
    return nil
  elseif tag == 1 then
    return r:number()
  end
  fail('invalid optional number')
end

local decode_function

local function decode_const(r, depth)
  local tag = r:byte()
  if tag == 0 then
    return nil
  elseif tag == 1 then
    local b = r:byte()
    if b ~= 0 and b ~= 1 then
      fail('invalid boolean')
    end
    return b == 1
  elseif tag == 2 then
    return r:number()
  elseif tag == 3 then
    return r:string()
  elseif tag == 4 then
    return { __regex = true, pattern = r:string(), flags = r:string() }
  elseif tag == 5 then
    return decode_function(r, depth + 1)
  end
  fail('invalid constant tag')
end

decode_function = function(r, depth)
  if depth > MAX_DEPTH then
    fail('bytecode nesting too deep')
  end
  local flags = r:byte()
  local name = r:string()
  local params = read_strings(r)
  local vars = read_strings(r)
  local imports = nil
  if flag(flags, FLAG_IMPORTS) then
    imports = read_strings(r)
  end
  local rest_name = read_opt_string(r)
  local rest_index = read_opt_number(r)
  local length = read_opt_number(r)
  local nconst = r:uvarint()
  if nconst > MAX_COUNT then
    fail('constant table too large')
  end
  local consts = {}
  for i = 1, nconst do
    consts[i] = decode_const(r, depth)
  end
  local ninstr = r:uvarint()
  if ninstr > MAX_COUNT then
    fail('instruction stream too large')
  end
  local code_start = r.pos
  local ops, starts, byte_to_instr, pc = {}, {}, {}, 1
  for i = 1, ninstr do
    byte_to_instr[r.pos - code_start] = i
    local op = r:byte()
    if op < 1 or op > #Op.NAMES then
      fail('invalid opcode ' .. tostring(op))
    end
    local kind = OPERAND[Op.NAMES[op]]
    local inst = { op = op, kind = kind }
    starts[i] = pc
    if kind == 'num' then
      inst.arg = r:number()
      pc = pc + 2
    elseif kind == 'jump' then
      inst.arg = IO.unpack('<I4', r:bytes(4))
      pc = pc + 2
    elseif kind == 'signed' then
      inst.arg = r:svarint()
      pc = pc + 2
    elseif kind == 'index' then
      inst.arg = r:uvarint()
      pc = pc + 2
    else
      pc = pc + 1
    end
    ops[i] = inst
  end
  local code_bytes = r.pos - code_start
  local flat_len = pc - 1
  local code = {}
  for i = 1, ninstr do
    local inst = ops[i]
    code[#code + 1] = inst.op
    local kind = inst.kind
    if kind == 'jump' then
      local target = inst.arg
      if target == code_bytes then
        code[#code + 1] = flat_len + 1
      else
        local ordinal = byte_to_instr[target]
        if not ordinal then
          fail('invalid jump target')
        end
        code[#code + 1] = starts[ordinal]
      end
    elseif kind then
      code[#code + 1] = inst.arg
    end
  end
  return {
    name = name,
    params = params,
    vars = vars,
    code = code,
    consts = consts,
    imports = imports,
    rest_name = rest_name,
    rest_index = rest_index,
    length = length,
    is_global = flag(flags, FLAG_GLOBAL) or nil,
    is_module = flag(flags, FLAG_MODULE) or nil,
    is_arrow = flag(flags, FLAG_ARROW) or nil,
    is_class = flag(flags, FLAG_CLASS) or nil,
    is_async = flag(flags, FLAG_ASYNC) or nil,
    needs_extra = flag(flags, FLAG_EXTRA) or nil,
  }
end

function Bytecode.decode(src)
  local r = IO.reader(src)
  local magic = r:bytes(4)
  if magic ~= IO.MAGIC then
    fail('bad bytecode magic')
  end
  local chunk = decode_function(r, 0)
  if not r:eof() then
    fail('trailing bytecode bytes')
  end
  return chunk
end

return Bytecode
