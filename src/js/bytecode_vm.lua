local Op = dofile('src/js/opcodes.lua')
local Meta = dofile('src/js/bytecode_meta.lua')
local IO = dofile('src/js/bytecode_io.lua')

local ByteVM = {}
local UNDEF, NULL = {}, {}
ByteVM.UNDEF, ByteVM.NULL = UNDEF, NULL

local function fail(msg)
  error(msg, 0)
end

local function uvarint_at(src, base, pc)
  local value, factor = 0, 1
  while true do
    local b = src:byte(base + pc)
    if not b then
      fail('truncated bytecode')
    end
    pc = pc + 1
    value = value + (b % 128) * factor
    if b < 128 then
      return value, pc
    end
    factor = factor * 128
    if factor > 268435456 then
      fail('varint overflow')
    end
  end
end

local function svarint_at(src, base, pc)
  local z, next_pc = uvarint_at(src, base, pc)
  if z % 2 == 0 then
    return math.floor(z / 2), next_pc
  end
  return -math.floor((z + 1) / 2), next_pc
end

local function number_at(src, base, pc)
  local tag = src:byte(base + pc)
  if tag == 0 then
    local z, next_pc = uvarint_at(src, base, pc + 1)
    if z % 2 == 0 then
      return math.floor(z / 2), next_pc
    end
    return -math.floor((z + 1) / 2), next_pc
  elseif tag == 1 then
    local raw = src:sub(base + pc + 1, base + pc + 8)
    if #raw ~= 8 then
      fail('truncated double')
    end
    return IO.unpack('<d', raw), pc + 9
  elseif tag == 2 then
    local raw = src:sub(base + pc + 1, base + pc + 4)
    if #raw ~= 4 then
      fail('truncated integer')
    end
    return IO.unpack('<i4', raw), pc + 5
  end
  fail('invalid number tag')
end

local function truthy(v)
  if v == nil or v == UNDEF or v == NULL or v == false then
    return false
  elseif type(v) == 'number' then
    return v ~= 0 and v == v
  elseif type(v) == 'string' then
    return #v > 0
  end
  return true
end

local function same(a, b)
  if type(a) == 'number' and a ~= a then
    return false
  end
  return a == b
end

local function lookup(env, name)
  local e = env
  while e do
    local v = rawget(e.vars, name)
    if v ~= nil then
      return v
    end
    e = e.parent
  end
  return UNDEF
end

local function assign(state, env, name, value)
  local e = env
  while e do
    if rawget(e.vars, name) ~= nil then
      e.vars[name] = value
      return value
    end
    e = e.parent
  end
  state.global_env.vars[name] = value
  return value
end

local function make_env(desc, parent, args, this, arrow_this)
  local env = { vars = {}, parent = parent }
  for _, name in ipairs(desc.vars) do
    env.vars[name] = UNDEF
  end
  for i, name in ipairs(desc.params) do
    env.vars[name] = args[i] ~= nil and args[i] or UNDEF
  end
  if desc.rest_name then
    local rest = {}
    for i = desc.rest_index or (#desc.params + 1), #args do
      rest[#rest + 1] = args[i]
    end
    env.vars[desc.rest_name] = rest
  end
  return env
end

local function execute(state, limit)
  local stack, src = state.stack, state.src
  local ran = 0
  while ran < limit and not state.done do
    local fr = state.frames[#state.frames]
    if not fr then
      break
    end
    local fn = fr.fn
    local base = fn.code_pos
    local op = src:byte(base + fr.pc)
    if not op then
      fail('pc out of range')
    end
    fr.pc = fr.pc + 1

    if op == Op.PUSH_UNDEF then
      stack[#stack + 1] = UNDEF
    elseif op == Op.PUSH_NULL then
      stack[#stack + 1] = NULL
    elseif op == Op.PUSH_TRUE then
      stack[#stack + 1] = true
    elseif op == Op.PUSH_FALSE then
      stack[#stack + 1] = false
    elseif op == Op.PUSH_NUM then
      local v
      v, fr.pc = number_at(src, base, fr.pc)
      stack[#stack + 1] = v
    elseif op == Op.PUSH_STR then
      local idx
      idx, fr.pc = uvarint_at(src, base, fr.pc)
      stack[#stack + 1] = fn.consts[idx]
    elseif op == Op.POP then
      stack[#stack] = nil
    elseif op == Op.DUP then
      stack[#stack + 1] = stack[#stack]
    elseif op == Op.SWAP then
      local n = #stack
      stack[n], stack[n - 1] = stack[n - 1], stack[n]
    elseif op == Op.ROT3 then
      local n = #stack
      stack[n], stack[n - 1], stack[n - 2] = stack[n - 1], stack[n - 2], stack[n]
    elseif op == Op.GET_VAR then
      local idx
      idx, fr.pc = uvarint_at(src, base, fr.pc)
      stack[#stack + 1] = lookup(fr.env, fn.consts[idx])
    elseif op == Op.SET_VAR then
      local idx
      idx, fr.pc = uvarint_at(src, base, fr.pc)
      local n = #stack
      local val = stack[n]
      stack[n] = nil
      stack[n] = assign(state, fr.env, fn.consts[idx], val)
    elseif op == Op.DECL_VAR or op == Op.DECL_CONST then
      local idx
      idx, fr.pc = uvarint_at(src, base, fr.pc)
      local n = #stack
      local val = stack[n]
      stack[n] = nil
      fr.env.vars[fn.consts[idx]] = val
      stack[#stack + 1] = val
    elseif op == Op.TYPEOF_VAR then
      local idx
      idx, fr.pc = uvarint_at(src, base, fr.pc)
      local v = lookup(fr.env, fn.consts[idx])
      stack[#stack + 1] = v == UNDEF and 'undefined' or type(v)
    elseif op == Op.MAKE_FUNCTION then
      local idx
      idx, fr.pc = uvarint_at(src, base, fr.pc)
      stack[#stack + 1] = { desc = fn.consts[idx], env = fr.env, arrow_this = fr.this }
    elseif op == Op.CALL then
      local argc
      argc, fr.pc = uvarint_at(src, base, fr.pc)
      local n = #stack
      local callee = stack[n - argc - 1]
      local this = stack[n - argc]
      local args = {}
      for i = 1, argc do
        args[i] = stack[n - argc + i]
      end
      for i = n, n - argc - 1, -1 do
        stack[i] = nil
      end
      if type(callee) ~= 'table' or not callee.desc then
        fail('not a function')
      end
      local desc = callee.desc
      if desc.is_async then
        fail('async not supported')
      end
      local parent = callee.env
      local frame_this = desc.is_arrow and callee.arrow_this or this
      if frame_this == UNDEF or frame_this == NULL or frame_this == nil then
        frame_this = state.global_env
      end
      local env = make_env(desc, parent, args, frame_this)
      if not desc.is_arrow then
        env.vars.arguments = args
      end
      state.frames[#state.frames + 1] = { fn = desc, env = env, pc = 0, this = frame_this }
    elseif op == Op.RETURN then
      local n = #stack
      local ret = stack[n]
      stack[n] = nil
      state.frames[#state.frames] = nil
      if #state.frames == 0 then
        state.done = true
        state.result = ret
      else
        stack[#stack + 1] = ret
      end
    elseif op == Op.JFALSE or op == Op.JTRUE then
      local target = IO.unpack('<I4', src:sub(base + fr.pc, base + fr.pc + 3))
      fr.pc = fr.pc + 4
      local n = #stack
      local cond = stack[n]
      stack[n] = nil
      local take = op == Op.JTRUE and truthy(cond) or op == Op.JFALSE and not truthy(cond)
      if take then
        fr.pc = target
      end
    elseif op == Op.JUMP then
      fr.pc = IO.unpack('<I4', src:sub(base + fr.pc, base + fr.pc + 3))
    elseif op == Op.JNULLISH then
      local target = IO.unpack('<I4', src:sub(base + fr.pc, base + fr.pc + 3))
      fr.pc = fr.pc + 4
      local n = #stack
      local v = stack[n]
      stack[n] = nil
      if v == UNDEF or v == NULL then
        fr.pc = target
      end
    elseif op == Op.ADD or op == Op.SUB or op == Op.MUL or op == Op.DIV or op == Op.MOD then
      local n = #stack
      local b, a = stack[n], stack[n - 1]
      stack[n], stack[n - 1] = nil, nil
      if type(a) ~= 'number' or type(b) ~= 'number' then
        if op == Op.ADD and (type(a) == 'string' or type(b) == 'string') then
          stack[#stack + 1] = tostring(a) .. tostring(b)
        else
          fail('numeric operands expected')
        end
      elseif op == Op.ADD then
        stack[#stack + 1] = a + b
      elseif op == Op.SUB then
        stack[#stack + 1] = a - b
      elseif op == Op.MUL then
        stack[#stack + 1] = a * b
      elseif op == Op.DIV then
        stack[#stack + 1] = a / b
      else
        stack[#stack + 1] = a % b
      end
    elseif op == Op.NEG or op == Op.POS then
      local n = #stack
      local v = stack[n]
      if type(v) ~= 'number' then
        fail('numeric operand expected')
      end
      stack[n] = op == Op.NEG and -v or v
    elseif op == Op.LT or op == Op.LE or op == Op.GT or op == Op.GE then
      local n = #stack
      local b, a = stack[n], stack[n - 1]
      stack[n], stack[n - 1] = nil, nil
      if op == Op.LT then
        stack[#stack + 1] = a < b
      elseif op == Op.LE then
        stack[#stack + 1] = a <= b
      elseif op == Op.GT then
        stack[#stack + 1] = a > b
      else
        stack[#stack + 1] = a >= b
      end
    elseif op == Op.EQ or op == Op.NEQ or op == Op.SEQ or op == Op.SNEQ then
      local n = #stack
      local b, a = stack[n], stack[n - 1]
      stack[n], stack[n - 1] = nil, nil
      local equal = same(a, b)
      if op == Op.NEQ or op == Op.SNEQ then
        equal = not equal
      end
      stack[#stack + 1] = equal
    elseif op == Op.NOT then
      local n = #stack
      stack[n] = not truthy(stack[n])
    elseif op == Op.VOID then
      local n = #stack
      stack[n] = UNDEF
    elseif op == Op.TYPEOF then
      local n = #stack
      local v = stack[n]
      stack[n] = v == UNDEF and 'undefined' or type(v)
    elseif op == Op.GET_THIS then
      stack[#stack + 1] = fr.this
    elseif op == Op.PUSH_SCOPE then
      fr.env = { vars = {}, parent = fr.env }
    elseif op == Op.POP_SCOPE then
      fr.env = fr.env.parent or fr.env
    elseif op == Op.THROW then
      fail('uncaught exception')
    else
      fail('unsupported opcode ' .. tostring(Op.NAMES[op] or op))
    end
    ran = ran + 1
    state.steps = state.steps + 1
  end
  return ran
end

function ByteVM.start(src, opts)
  opts = opts or {}
  local desc = Meta.parse(src)
  local global_env = { vars = {}, parent = nil }
  local env = global_env
  if not desc.is_global then
    env = make_env(desc, nil, {}, global_env)
  end
  local state = {
    src = src,
    global_env = global_env,
    stack = {},
    frames = { { fn = desc, env = env, pc = 0, this = global_env } },
    done = false,
    result = nil,
    steps = 0,
    max_steps = opts.max_steps or 1000000,
  }
  return state
end

function ByteVM.step(state, limit)
  limit = limit or state.max_steps or 100000
  local ok, res = pcall(execute, state, limit)
  if not ok then
    return 'error', tostring(res)
  end
  if state.done then
    return 'done', state.result
  end
  return 'running'
end

function ByteVM.run(src, opts)
  opts = opts or {}
  local ok, state = pcall(ByteVM.start, src, opts)
  if not ok then
    return nil, tostring(state)
  end
  local status, val = ByteVM.step(state, opts.max_steps or state.max_steps)
  if status == 'error' then
    return nil, val
  elseif status ~= 'done' then
    return nil, 'Execution limit exceeded'
  end
  return val, state
end

return ByteVM
