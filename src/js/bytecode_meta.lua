local Op = dofile('src/js/opcodes.lua')
local IO = dofile('src/js/bytecode_io.lua')

local Meta = {}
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

local function fail(msg)
  error(msg, 0)
end

local function flag(flags, bit)
  return math.floor(flags / bit) % 2 == 1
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

local function skip_number(r)
  local tag = r:byte()
  if tag == 0 then
    r:uvarint()
  elseif tag == 1 then
    r:skip(8)
  elseif tag == 2 then
    r:skip(4)
  else
    fail('invalid number tag')
  end
end

local read_func

local function read_const(r, src, depth)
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
    return read_func(r, src, depth + 1)
  end
  fail('invalid constant tag')
end

read_func = function(r, src, depth)
  if depth > MAX_DEPTH then
    fail('bytecode nesting too deep')
  end
  local flags = r:byte()
  local desc = {
    src = src,
    name = r:string(),
    params = read_strings(r),
    vars = read_strings(r),
    is_global = flag(flags, 1),
    is_module = flag(flags, 2),
    is_arrow = flag(flags, 4),
    is_class = flag(flags, 8),
    is_async = flag(flags, 16),
  }
  if flag(flags, 64) then
    desc.imports = read_strings(r)
  end
  desc.rest_name = read_opt_string(r)
  desc.rest_index = read_opt_number(r)
  desc.length = read_opt_number(r)
  local nconst = r:uvarint()
  if nconst > MAX_COUNT then
    fail('constant table too large')
  end
  local consts = {}
  for i = 1, nconst do
    consts[i] = read_const(r, src, depth)
  end
  desc.consts = consts
  local ninstr = r:uvarint()
  if ninstr > MAX_COUNT then
    fail('instruction stream too large')
  end
  desc.code_pos = r.pos
  for _ = 1, ninstr do
    local op = r:byte()
    if op < 1 or op > #Op.NAMES then
      fail('invalid opcode ' .. tostring(op))
    end
    local kind = OPERAND[Op.NAMES[op]]
    if kind == 'num' then
      skip_number(r)
    elseif kind == 'jump' then
      r:skip(4)
    elseif kind == 'index' or kind == 'signed' then
      r:uvarint()
    end
  end
  desc.code_len = r.pos - desc.code_pos
  return desc
end

function Meta.parse(src)
  if type(src) ~= 'string' then
    fail('bytecode string expected')
  end
  local r = IO.reader(src)
  if r:bytes(4) ~= IO.MAGIC then
    fail('bad bytecode magic')
  end
  local desc = read_func(r, src, 0)
  if not r:eof() then
    fail('trailing bytecode bytes')
  end
  return desc
end

return Meta
