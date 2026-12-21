if package and package.loaded and package.loaded['src/js/vm.lua'] then
  return package.loaded['src/js/vm.lua']
end

-- Resumable stack VM for the Lua JavaScript subset.
local Compiler = dofile('src/js/compiler.lua')
local Op = dofile('src/js/opcodes.lua')
local V = dofile('src/js/values.lua')
local Builtins = dofile('src/js/builtins.lua')

local VM = {}
VM.V = V
local raise = error

local function throw_error(rt, err)
  if type(err) == 'table' and err.__js_error then
    error(err, 0)
  end
  raise({ __js_error = true, value = V.make_error(rt, 'Error', tostring(err)) }, 0)
end

local function call_native(rt, fn, this, args)
  local ok, res = pcall(fn.native, rt, this, args)
  if not ok then
    throw_error(rt, res)
  end
  return res
end

local function make_arguments(rt, args)
  local arr = V.new_array(rt, args)
  return arr
end

local function make_frame(rt, fn, this, args, construct)
  if fn.is_global then
    local env = rt.global_env
    for _, name in ipairs(fn.vars or {}) do
      if rawget(env.vars, name) == nil then
        env.vars[name] = V.UNDEF
      end
    end
    return {
      chunk = fn,
      env = env,
      this = rt.global,
      construct = false,
      handlers = {},
      pc = 1,
    }
  end
  local env = { vars = {}, parent = fn.closure_env or rt.global_env }
  local chunk = fn.chunk
  for _, name in ipairs(chunk.vars or {}) do
    env.vars[name] = V.UNDEF
  end
  for i, p in ipairs(chunk.params or {}) do
    env.vars[p] = args[i] or V.UNDEF
  end
  if chunk.rest_name then
    local rest = {}
    for i = chunk.rest_index or (#chunk.params + 1), #args do
      rest[#rest + 1] = args[i]
    end
    env.vars[chunk.rest_name] = V.new_array(rt, rest)
  end
  if not chunk.is_arrow then
    env.vars.arguments = make_arguments(rt, args)
  end
  if chunk.name and chunk.name ~= '' then
    env.vars[chunk.name] = fn
    env.immutable = { [chunk.name] = true }
  end
  local frame_this = this
  if chunk.is_arrow then
    frame_this = fn.arrow_this
  elseif not construct and (frame_this == V.UNDEF or frame_this == V.NULL or frame_this == nil) then
    frame_this = rt.global
  end
  return {
    chunk = chunk,
    env = env,
    this = frame_this,
    construct = construct,
    handlers = {},
    pc = 1,
  }
end

local function perform_call(state, callee, this, args, construct, allow_class)
  local rt = state.rt
  if not V.is_function(callee) then
    V.throw(rt, V.type_error(rt, V.to_string(rt, callee) .. ' is not a function'))
  end
  if construct and callee.is_arrow then
    V.throw(rt, V.type_error(rt, 'Arrow function is not a constructor'))
  end
  if not construct and callee.is_class and not allow_class then
    V.throw(rt, V.type_error(rt, "Class constructor cannot be invoked without 'new'"))
  end
  if callee.native then
    if construct then
      local proto = rawget(callee.props, 'prototype')
      if not V.is_object(proto) then
        proto = rt.Object_proto
      end
      local instance = V.new_object(rt, proto, 'Object')
      local res = call_native(rt, callee, instance, args)
      return V.is_object(res) and res or instance
    end
    return call_native(rt, callee, this, args)
  end
  if construct then
    local proto = rawget(callee.props, 'prototype')
    if not V.is_object(proto) then
      proto = rt.Object_proto
    end
    local instance = V.new_object(rt, proto, 'Object')
    state.frames[#state.frames + 1] = make_frame(rt, callee, instance, args, true)
    return nil, true
  end
  state.frames[#state.frames + 1] = make_frame(rt, callee, this, args, false)
  return nil, true
end

local function invoke(rt, fn, this, args, construct)
  args = args or {}
  if not V.is_function(fn) then
    V.throw(rt, V.type_error(rt, V.to_string(rt, fn) .. ' is not a function'))
  end
  if fn.native then
    if construct then
      local proto = rawget(fn.props, 'prototype')
      if not V.is_object(proto) then
        proto = rt.Object_proto
      end
      local instance = V.new_object(rt, proto, 'Object')
      local res = call_native(rt, fn, instance, args)
      if V.is_object(res) then
        return res
      end
      return instance
    end
    return call_native(rt, fn, this, args)
  end
  local frame = make_frame(rt, fn, this, args, construct)
  local state = {
    rt = rt,
    stack = {},
    frames = { frame },
    pending = nil,
    done = false,
    result = nil,
    error = nil,
    steps = 0,
  }
  local limit = rt.invoke_limit or 200000
  while not state.done and state.steps < limit do
    VM.step(state, math.min(2000, limit - state.steps))
  end
  if state.error ~= nil then
    V.throw(rt, state.error)
  end
  if not state.done then
    V.throw(rt, V.make_error(rt, 'RangeError', 'Script execution limit exceeded'))
  end
  return state.result
end

local function lookup_var(rt, env, name, quiet)
  local e = env
  while e do
    local v = rawget(e.vars, name)
    if v ~= nil then
      return v
    end
    e = e.parent
  end
  if not quiet then
    V.throw(rt, V.reference_error(rt, name .. ' is not defined'))
  end
  return V.UNDEF
end

local function set_var(rt, env, name, val)
  local e = env
  while e do
    if rawget(e.vars, name) ~= nil or (e.is_global and rawget(e.vars, name) ~= nil) then
      if e.immutable and e.immutable[name] then
        if e.immutable[name] == 'const' then
          V.throw(rt, V.type_error(rt, 'Assignment to constant variable.'))
        end
        return val
      end
      e.vars[name] = val
      return val
    end
    e = e.parent
  end
  if rawget(rt.global.props, name) ~= nil then
    rt.global.props[name] = val
  else
    V.set(rt, rt.global, name, val)
  end
  return val
end

local function pop(stack)
  local n = #stack
  local v = stack[n]
  stack[n] = nil
  return v
end

local function push(stack, v)
  stack[#stack + 1] = v
end

local function to_num(rt, v)
  return V.to_number(rt, v)
end

local function shl(a, b)
  local k = V.to_uint32(b) % 32
  return V.to_int32(V.to_int32(a) * (2 ^ k))
end

local function shr(a, b)
  local k = V.to_uint32(b) % 32
  local n = V.to_int32(a)
  if k == 0 then
    return n
  end
  local q = math.floor(n / (2 ^ k))
  if n < 0 and q * (2 ^ k) ~= n then
    q = q
  end
  return q
end

local function ushr(a, b)
  local k = V.to_uint32(b) % 32
  local n = V.to_uint32(a)
  if k == 0 then
    return n
  end
  return math.floor(n / (2 ^ k))
end

local function execute(state, fr)
  local rt, stack = state.rt, state.stack
  local code = fr.chunk.code
  local consts = fr.chunk.consts
  local pc = fr.pc
  local op = code[pc]
  fr.pc = pc + 1
  local function operand()
    local v = code[fr.pc]
    fr.pc = fr.pc + 1
    return v
  end

  if op == Op.PUSH_UNDEF then
    push(stack, V.UNDEF)
  elseif op == Op.PUSH_NULL then
    push(stack, V.NULL)
  elseif op == Op.PUSH_TRUE then
    push(stack, true)
  elseif op == Op.PUSH_FALSE or op == Op.DELETE_VAR then
    push(stack, false)
  elseif op == Op.PUSH_NUM then
    push(stack, operand())
  elseif op == Op.PUSH_STR then
    push(stack, consts[operand()])
  elseif op == Op.PUSH_REGEX then
    local c = consts[operand()]
    push(stack, rt.make_regexp(c.pattern, c.flags))
  elseif op == Op.POP then
    pop(stack)
  elseif op == Op.DUP then
    local n = #stack
    push(stack, stack[n])
  elseif op == Op.SWAP then
    local n = #stack
    stack[n], stack[n - 1] = stack[n - 1], stack[n]
  elseif op == Op.ROT3 then
    local n = #stack
    stack[n], stack[n - 1], stack[n - 2] = stack[n - 1], stack[n - 2], stack[n]
  elseif op == Op.GET_VAR then
    push(stack, lookup_var(rt, fr.env, consts[operand()]))
  elseif op == Op.SET_VAR then
    local val = pop(stack)
    set_var(rt, fr.env, consts[operand()], val)
    push(stack, val)
  elseif op == Op.DECL_VAR or op == Op.DECL_CONST then
    local val = pop(stack)
    local name = consts[operand()]
    fr.env.vars[name] = val
    if op == Op.DECL_CONST then
      fr.env.immutable = fr.env.immutable or {}
      fr.env.immutable[name] = 'const'
    end
    push(stack, val)
  elseif op == Op.TYPEOF_VAR then
    local v = lookup_var(rt, fr.env, consts[operand()], true)
    push(stack, V.typeof(v))
  elseif op == Op.GET_PROP or op == Op.GET_ELEM then
    local key = pop(stack)
    local obj = pop(stack)
    push(stack, V.get(rt, obj, key))
  elseif op == Op.GET_PROP_RECEIVER then
    local receiver = pop(stack)
    local key = pop(stack)
    local obj = pop(stack)
    push(stack, V.get(rt, obj, key, receiver))
  elseif op == Op.SET_PARENT_VAR then
    local val = pop(stack)
    local name = consts[operand()]
    local parent = fr.env.parent or fr.env
    parent.vars[name] = val
  elseif op == Op.GET_METHOD then
    local key = pop(stack)
    local obj = pop(stack)
    push(stack, V.get(rt, obj, key))
    push(stack, obj)
  elseif op == Op.GET_PROP_KEEP or op == Op.GET_ELEM_KEEP then
    local key = stack[#stack]
    local obj = stack[#stack - 1]
    push(stack, V.get(rt, obj, key))
  elseif op == Op.SET_PROP or op == Op.SET_ELEM then
    local val = pop(stack)
    local key = pop(stack)
    local obj = pop(stack)
    V.set(rt, obj, key, val)
    push(stack, val)
  elseif op == Op.DEL_PROP then
    local key = pop(stack)
    local obj = pop(stack)
    push(stack, V.del(rt, obj, key))
  elseif op == Op.NEW_OBJECT then
    push(stack, V.new_object(rt, rt.Object_proto, 'Object'))
  elseif op == Op.NEW_ARRAY then
    push(stack, V.new_array(rt))
  elseif op == Op.INIT_PROP then
    local val = pop(stack)
    local key = pop(stack)
    local obj = pop(stack)
    V.set(rt, obj, key, val)
    push(stack, obj)
  elseif op == Op.ARRAY_PUSH then
    local val = pop(stack)
    local arr = pop(stack)
    V.array_push(arr, val)
    push(stack, arr)
  elseif op == Op.ARRAY_SPREAD then
    local iterable = pop(stack)
    local arr = pop(stack)
    local vals = V.iter_values(rt, iterable, 4096)
    for i = 1, #vals do
      V.array_push(arr, vals[i])
    end
    push(stack, arr)
  elseif op == Op.ARRAY_REST then
    local start = pop(stack)
    local src = pop(stack)
    local vals = V.iter_values(rt, src, 4096)
    local out = V.new_array(rt)
    for i = math.floor(V.to_number(rt, start)) + 1, #vals do
      V.array_push(out, vals[i])
    end
    push(stack, out)
  elseif op == Op.OBJECT_SPREAD then
    local src = pop(stack)
    local obj = pop(stack)
    if V.is_object(src) then
      for _, k in ipairs(V.keys(rt, src)) do
        V.set(rt, obj, k, V.get(rt, src, k))
      end
    end
    push(stack, obj)
  elseif op == Op.SET_PROTO then
    local proto = pop(stack)
    local obj = pop(stack)
    if V.is_object(obj) then
      if proto == V.NULL or proto == V.UNDEF then
        obj.proto = nil
      else
        obj.proto = proto
      end
    end
    push(stack, obj)
  elseif op == Op.INIT_GETTER or op == Op.INIT_SETTER then
    local fn = pop(stack)
    local key = V.to_key(rt, pop(stack))
    local obj = pop(stack)
    if V.is_object(obj) then
      if op == Op.INIT_GETTER then
        obj.getters = obj.getters or {}
        obj.getters[key] = fn
      else
        obj.setters = obj.setters or {}
        obj.setters[key] = fn
      end
    end
    push(stack, obj)
  elseif op == Op.GET_THIS then
    push(stack, fr.this)
  elseif op == Op.MAKE_FUNCTION then
    local chunk = consts[operand()]
    local fn = V.new_function(rt, chunk, fr.env)
    if chunk.is_arrow then
      fn.arrow_this = fr.this
    end
    push(stack, fn)
  elseif op == Op.CALL then
    local argc = operand()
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
    local res, pushed = perform_call(state, callee, this, args, false)
    if not pushed then
      push(stack, res)
    end
  elseif op == Op.CALL_SPREAD then
    local args_arr = pop(stack)
    local this = pop(stack)
    local callee = pop(stack)
    local args = V.iter_values(rt, args_arr, 4096)
    local res, pushed = perform_call(state, callee, this, args, false)
    if not pushed then
      push(stack, res)
    end
  elseif op == Op.CALL_SUPER then
    local argc = operand()
    local args
    local callee, this
    if argc < 0 then
      local args_arr = pop(stack)
      this = pop(stack)
      callee = pop(stack)
      args = V.iter_values(rt, args_arr, 4096)
    else
      local n = #stack
      callee = stack[n - argc - 1]
      this = stack[n - argc]
      args = {}
      for i = 1, argc do
        args[i] = stack[n - argc + i]
      end
      for i = n, n - argc - 1, -1 do
        stack[i] = nil
      end
    end
    local res, pushed = perform_call(state, callee, this, args, false, true)
    if not pushed then
      push(stack, res)
    end
  elseif op == Op.NEW then
    local argc = operand()
    local n = #stack
    local callee = stack[n - argc]
    local args = {}
    for i = 1, argc do
      args[i] = stack[n - argc + i]
    end
    for i = n, n - argc, -1 do
      stack[i] = nil
    end
    if not V.is_function(callee) then
      V.throw(rt, V.type_error(rt, V.to_string(rt, callee) .. ' is not a constructor'))
    end
    local res, pushed = perform_call(state, callee, nil, args, true)
    if not pushed then
      push(stack, res)
    end
  elseif op == Op.NEW_SPREAD then
    local args_arr = pop(stack)
    local callee = pop(stack)
    if not V.is_function(callee) then
      V.throw(rt, V.type_error(rt, V.to_string(rt, callee) .. ' is not a constructor'))
    end
    local args = V.iter_values(rt, args_arr, 4096)
    local res, pushed = perform_call(state, callee, nil, args, true)
    if not pushed then
      push(stack, res)
    end
  elseif op == Op.RETURN then
    local ret = pop(stack)
    local frame = state.frames[#state.frames]
    state.frames[#state.frames] = nil
    if frame.construct and not V.is_object(ret) then
      ret = frame.this
    end
    if #state.frames == 0 then
      state.done = true
      state.result = ret
    else
      push(stack, ret)
    end
  elseif op == Op.JFALSE then
    local target = operand()
    if not V.truthy(pop(stack)) then
      fr.pc = target
    end
  elseif op == Op.JTRUE then
    local target = operand()
    if V.truthy(pop(stack)) then
      fr.pc = target
    end
  elseif op == Op.JUMP then
    fr.pc = operand()
  elseif op == Op.JNULLISH then
    local target = operand()
    local v = pop(stack)
    if v == V.UNDEF or v == V.NULL then
      fr.pc = target
    end
  elseif op == Op.ADD then
    local b, a = pop(stack), pop(stack)
    push(stack, V.add(rt, a, b))
  elseif op == Op.SUB then
    local b, a = pop(stack), pop(stack)
    push(stack, to_num(rt, a) - to_num(rt, b))
  elseif op == Op.MUL then
    local b, a = pop(stack), pop(stack)
    push(stack, to_num(rt, a) * to_num(rt, b))
  elseif op == Op.DIV then
    local b, a = pop(stack), pop(stack)
    push(stack, to_num(rt, a) / to_num(rt, b))
  elseif op == Op.MOD then
    local b, a = pop(stack), pop(stack)
    push(stack, to_num(rt, a) % to_num(rt, b))
  elseif op == Op.POW then
    local b, a = pop(stack), pop(stack)
    push(stack, to_num(rt, a) ^ to_num(rt, b))
  elseif op == Op.EQ then
    local b, a = pop(stack), pop(stack)
    push(stack, V.equals(rt, a, b))
  elseif op == Op.NEQ then
    local b, a = pop(stack), pop(stack)
    push(stack, not V.equals(rt, a, b))
  elseif op == Op.SEQ then
    local b, a = pop(stack), pop(stack)
    push(stack, V.strict_eq(a, b))
  elseif op == Op.SNEQ then
    local b, a = pop(stack), pop(stack)
    push(stack, not V.strict_eq(a, b))
  elseif op == Op.LT then
    local b, a = pop(stack), pop(stack)
    push(stack, V.relational(rt, a, b, 'lt'))
  elseif op == Op.LE then
    local b, a = pop(stack), pop(stack)
    push(stack, V.relational(rt, a, b, 'le'))
  elseif op == Op.GT then
    local b, a = pop(stack), pop(stack)
    push(stack, V.relational(rt, a, b, 'gt'))
  elseif op == Op.GE then
    local b, a = pop(stack), pop(stack)
    push(stack, V.relational(rt, a, b, 'ge'))
  elseif op == Op.BAND then
    local b, a = pop(stack), pop(stack)
    push(stack, V.band(a, b))
  elseif op == Op.BOR then
    local b, a = pop(stack), pop(stack)
    push(stack, V.bor(a, b))
  elseif op == Op.BXOR then
    local b, a = pop(stack), pop(stack)
    push(stack, V.bxor(a, b))
  elseif op == Op.SHL then
    local b, a = pop(stack), pop(stack)
    push(stack, shl(a, b))
  elseif op == Op.SHR then
    local b, a = pop(stack), pop(stack)
    push(stack, shr(a, b))
  elseif op == Op.USHR then
    local b, a = pop(stack), pop(stack)
    push(stack, ushr(a, b))
  elseif op == Op.NEG then
    push(stack, -to_num(rt, pop(stack)))
  elseif op == Op.POS then
    push(stack, to_num(rt, pop(stack)))
  elseif op == Op.NOT then
    push(stack, not V.truthy(pop(stack)))
  elseif op == Op.BITNOT then
    push(stack, V.to_int32(4294967295 - V.to_uint32(pop(stack))))
  elseif op == Op.TYPEOF then
    push(stack, V.typeof(pop(stack)))
  elseif op == Op.VOID then
    pop(stack)
    push(stack, V.UNDEF)
  elseif op == Op.IN then
    local obj = pop(stack)
    local key = pop(stack)
    if not V.is_object(obj) then
      V.throw(rt, V.type_error(rt, "Cannot use 'in' operator"))
    end
    local k = V.to_key(rt, key)
    local cur = obj
    local found = false
    while cur do
      if rawget(cur.props, k) ~= nil then
        found = true
        break
      end
      cur = cur.proto
    end
    push(stack, found)
  elseif op == Op.INSTANCEOF then
    local ctor = pop(stack)
    local obj = pop(stack)
    local ok = false
    if V.is_function(ctor) then
      local target = rawget(ctor.props, 'prototype')
      local cur = V.is_object(obj) and obj.proto or nil
      while cur do
        if cur == target then
          ok = true
          break
        end
        cur = cur.proto
      end
    end
    push(stack, ok)
  elseif op == Op.THROW then
    V.throw(rt, pop(stack))
  elseif op == Op.TRY then
    local target = operand()
    fr.handlers[#fr.handlers + 1] = {
      catch_pc = target,
      depth = #stack,
      env = fr.env,
    }
  elseif op == Op.END_TRY then
    fr.handlers[#fr.handlers] = nil
  elseif op == Op.CATCH_STORE then
    local idx = operand()
    fr.env.vars[consts[idx]] = pop(stack)
  elseif op == Op.PUSH_SCOPE then
    fr.env = { vars = {}, parent = fr.env }
  elseif op == Op.POP_SCOPE then
    fr.env = fr.env.parent or fr.env
  elseif op == Op.ENUM_KEYS then
    local obj = pop(stack)
    push(stack, V.new_array(rt, V.keys(rt, obj)))
  elseif op == Op.ENUM_VALUES then
    local obj = pop(stack)
    push(stack, V.new_array(rt, V.iter_values(rt, obj, 4096)))
  else
    error('unknown opcode ' .. tostring(op))
  end
end

local function unwind(state)
  local rt = state.rt
  while #state.frames > 0 do
    local fr = state.frames[#state.frames]
    local h = fr.handlers[#fr.handlers]
    if h then
      fr.handlers[#fr.handlers] = nil
      for i = #state.stack, h.depth + 1, -1 do
        state.stack[i] = nil
      end
      fr.env = h.env
      fr.pc = h.catch_pc
      state.stack[#state.stack + 1] = state.pending
      state.pending = nil
      return true
    end
    state.frames[#state.frames] = nil
  end
  state.done = true
  state.error = state.pending
  state.pending = nil
  local _ = rt
  return false
end

function VM.step(state, limit)
  limit = limit or 1000
  local ran = 0
  while ran < limit and not state.done do
    if state.pending ~= nil then
      if not unwind(state) then
        return 'error', state.error
      end
    end
    if state.done then
      break
    end
    local fr = state.frames[#state.frames]
    local ok, err = pcall(execute, state, fr)
    ran = ran + 1
    state.steps = state.steps + 1
    if not ok then
      if type(err) == 'table' and err.__js_error then
        state.pending = err.value
      else
        state.pending = V.make_error(state.rt, 'Error', tostring(err))
      end
    end
    if state.done then
      break
    end
  end
  if state.done then
    if state.error ~= nil then
      return 'error', state.error
    end
    return 'done', state.result
  end
  return 'running'
end

function VM.start(rt, chunk, opts)
  opts = opts or {}
  local fn = opts.fn or chunk
  local state = {
    rt = rt,
    stack = {},
    frames = {},
    pending = nil,
    done = false,
    result = nil,
    error = nil,
    steps = 0,
  }
  if type(fn) == 'table' and fn.__js_obj then
    state.frames[1] = make_frame(rt, fn, opts.this, opts.args or {}, opts.construct == true)
  else
    state.frames[1] = make_frame(rt, fn, rt.global, {}, false)
  end
  return state
end

function VM.compile(source, opts)
  local ok, chunk = pcall(Compiler.compile, source)
  if not ok then
    return nil, tostring(chunk)
  end
  if opts and opts.max_instructions then
    local count = 0
    local function count_chunk(c)
      count = count + #(c.code or {})
      for _, v in ipairs(c.consts or {}) do
        if type(v) == 'table' and v.code then
          count_chunk(v)
        end
      end
    end
    count_chunk(chunk)
    if count > opts.max_instructions then
      return nil, 'Script too large (' .. count .. ' instructions)'
    end
  end
  return chunk
end

function VM.drain_microtasks(rt, limit)
  local q = rt.microtasks
  if not q then
    return 0
  end
  limit = limit or 2048
  local ran = 0
  if not q.tail then
    q.tail = #q.list
  end
  while ran < limit do
    if q.head > q.tail then
      q.list = {}
      q.head = 1
      q.tail = 0
      break
    end
    local job = q.list[q.head]
    q.list[q.head] = nil
    q.head = q.head + 1
    ran = ran + 1
    local ok, err = pcall(job)
    if not ok and rt.hooks and rt.hooks.console then
      pcall(rt.hooks.console, 'error', 'microtask error ' .. tostring(err))
    end
    if q.head > 256 and q.head > q.tail / 2 then
      local rest = {}
      local tail = 0
      for i = q.head, q.tail do
        if q.list[i] ~= nil then
          tail = tail + 1
          rest[tail] = q.list[i]
        end
      end
      q.list = rest
      q.head = 1
      q.tail = tail
    end
  end
  if q.head > q.tail then
    q.list = {}
    q.head = 1
    q.tail = 0
  end
  return ran
end

function VM.new(opts)
  opts = opts or {}
  local rt = {
    hooks = opts.hooks or {},
    now = opts.now or function()
      return 0
    end,
    max_steps = opts.max_steps or 100000,
    invoke_limit = opts.invoke_limit or 100000,
  }
  rt.schedule = opts.schedule or rt.hooks.schedule
  Builtins.install(rt)
  rt.global_env = { vars = rt.global.props, is_global = true }
  rt.call = function(fn, this, args, construct)
    return invoke(rt, fn, this, args, construct)
  end
  rt.invoke = function(fn, this, args)
    return invoke(rt, fn, this, args)
  end
  rt.eval_hook = function(source)
    local chunk, err = VM.compile('return (' .. source .. ');')
    local is_expr = chunk ~= nil
    if not chunk then
      chunk, err = VM.compile(source)
    end
    if not chunk then
      V.throw(rt, V.make_error(rt, 'SyntaxError', tostring(err)))
    end
    local state = VM.start(rt, chunk)
    local status, val = VM.step(state, rt.max_steps)
    if status == 'error' then
      V.throw(rt, val)
    elseif status ~= 'done' then
      V.throw(rt, V.make_error(rt, 'RangeError', 'eval execution limit exceeded'))
    end
    if is_expr then
      return val
    end
    return V.UNDEF
  end
  return rt
end

function VM.run(rt, chunk, opts)
  opts = opts or {}
  if type(chunk) == 'string' then
    local err
    chunk, err = VM.compile(chunk, opts)
    if not chunk then
      return nil, err
    end
  end
  local state = VM.start(rt, chunk, opts)
  local limit = opts.max_steps or rt.max_steps
  local status, val = VM.step(state, limit)
  if status == 'error' then
    return nil, V.to_string(rt, val), val
  elseif status ~= 'done' then
    return nil, 'Execution limit exceeded'
  end
  VM.drain_microtasks(rt)
  return val
end

function VM.run_source(rt, source, opts)
  return VM.run(rt, source, opts)
end

VM.call_native = call_native
VM.lookup_var = lookup_var

if package and package.loaded then
  package.loaded['src/js/vm.lua'] = VM
end

return VM
