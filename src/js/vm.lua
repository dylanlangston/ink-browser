-- Resumable stack VM for the Lua JavaScript subset.
local Compiler = dofile('src/js/compiler.lua')
local Lexer = dofile('src/js/lexer.lua')
local Op = dofile('src/js/opcodes.lua')
local V = dofile('src/js/values.lua')
local Builtins = dofile('src/js/builtins.lua')
local Lazy = dofile('src/lazy.lua')

local VM = {}
VM.V = V
local raise = error
local EXTRA_GLOBALS = {
  Map = true,
  Set = true,
  WeakMap = true,
  Symbol = true,
  Promise = true,
  URL = true,
  URLSearchParams = true,
}
local EXTRA_TOKENS = {
  'Promise',
  'Map',
  'Set',
  'WeakMap',
  'Symbol',
  'URL',
  'URLSearchParams',
  'async',
  'await',
  'fetch',
}

local function needs_extra(source)
  if type(source) ~= 'string' or source == '' then
    return false
  end
  for _, word in ipairs(EXTRA_TOKENS) do
    if source:find('%f[%w_]' .. word .. '%f[^%w_]') then
      return true
    end
  end
  return false
end

local function is_space_byte(b)
  return b == 32 or b == 9 or b == 10 or b == 11 or b == 12 or b == 13
end

local function scan_extra(buf, eof)
  for _, word in ipairs(EXTRA_TOKENS) do
    local pattern = '%f[%w_]' .. word .. '%f[^%w_]'
    local at = 1
    while true do
      local start_pos, end_pos = buf:find(pattern, at)
      if not start_pos then
        break
      end
      if end_pos < #buf or eof then
        return true
      end
      break
    end
  end
  return false
end

function VM.scan_source(read_fn, size, opts)
  opts = opts or {}
  size = math.floor(tonumber(size) or 0)
  local chunk = math.floor(tonumber(opts.chunk) or 32768)
  if chunk < 256 then
    chunk = 256
  elseif chunk > 65536 then
    chunk = 65536
  end
  local on_chunk = opts.on_chunk
  local first, last = nil, nil
  local tail = ''
  local extra = false
  local offset = 0
  while offset < size do
    local want = math.min(chunk, size - offset)
    local ok, data = pcall(read_fn, offset, want)
    if not ok or type(data) ~= 'string' or #data ~= want then
      return nil, 'read_failed'
    end
    if on_chunk then
      pcall(on_chunk, data)
    end
    if not first then
      local at = data:find('%S')
      if at then
        first = offset + at
      end
    end
    local i = #data
    while i >= 1 and is_space_byte(data:byte(i)) do
      i = i - 1
    end
    if i >= 1 then
      last = offset + i
    end
    if not extra then
      local eof = offset + #data >= size
      local buf = tail .. data
      if scan_extra(buf, eof) then
        extra = true
      elseif not eof then
        if #buf > 16 then
          tail = buf:sub(-16)
        else
          tail = buf
        end
      end
    end
    offset = offset + #data
  end
  return { first = first, last = last, extra = extra }
end

local function count_instructions(chunk)
  local count = 0
  local function walk(c)
    count = count + #(c.code or {})
    for _, v in ipairs(c.consts or {}) do
      if type(v) == 'table' and type(v.code) == 'table' then
        walk(v)
      end
    end
  end
  walk(chunk)
  return count
end

function VM.ensure_extra(rt)
  if rt.extra_installed then
    return true
  end
  local extra = Lazy.js_extra()
  if not extra or type(extra.install) ~= 'function' then
    return false
  end
  rt.extra_installed = true
  extra.install(rt)
  return true
end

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
  if type(fn) == 'table' and fn.code and not fn.__js_obj then
    local chunk = fn
    local env = { vars = {}, parent = chunk.closure_env or rt.global_env }
    for _, name in ipairs(chunk.vars or {}) do
      env.vars[name] = V.UNDEF
    end
    return {
      chunk = chunk,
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

local run_async

local function perform_call(state, callee, this, args, construct, allow_class)
  local rt = state.rt
  if not V.is_function(callee) then
    V.throw(rt, V.type_error(rt, V.to_string(rt, callee) .. ' is not a function'))
  end
  if construct and callee.is_arrow then
    V.throw(rt, V.type_error(rt, 'Arrow function is not a constructor'))
  end
  if construct and callee.is_async then
    V.throw(rt, V.type_error(rt, 'Async function is not a constructor'))
  end
  if not construct and callee.is_async then
    return run_async(rt, callee, this, args)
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
  if construct and fn.is_arrow then
    V.throw(rt, V.type_error(rt, 'Arrow function is not a constructor'))
  end
  if construct and fn.is_async then
    V.throw(rt, V.type_error(rt, 'Async function is not a constructor'))
  end
  if not construct and fn.is_async then
    return run_async(rt, fn, this, args)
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
  if rt.lazy_global then
    local v = rt.lazy_global(name)
    if v ~= nil then
      return v
    end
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

local function execute(state, limit)
  local rt, stack = state.rt, state.stack
  local UNDEF, NULL = V.UNDEF, V.NULL
  local fr, code, consts
  local function operand()
    local v = code[fr.pc]
    fr.pc = fr.pc + 1
    return v
  end
  local ran = 0
  while ran < limit and not state.done and state.pending == nil and state.awaiting == nil do
    fr = state.frames[#state.frames]
    if not fr then
      break
    end
    code = fr.chunk.code
    consts = fr.chunk.consts
    local op = code[fr.pc]
    fr.pc = fr.pc + 1

    if op == Op.AWAIT then
      local v = pop(stack)
      local pstate, pvalue
      if rt.promise_state then
        pstate, pvalue = rt.promise_state(v)
      end
      if pstate == 'fulfilled' then
        stack[#stack + 1] = pvalue
      elseif pstate == 'rejected' then
        V.throw(rt, pvalue)
      elseif pstate == 'pending' then
        state.awaiting = v
      else
        stack[#stack + 1] = v
      end
    elseif op >= 1 and op <= 86 then
      if op <= 43 then
        if op <= 22 then
          if op <= 11 then
            if op <= 6 then
              if op <= 3 then
                if op <= 2 then
                  if op <= 1 then
                    stack[#stack + 1] = UNDEF
                  else
                    stack[#stack + 1] = NULL
                  end
                else
                  stack[#stack + 1] = true
                end
              else
                if op <= 5 then
                  if op <= 4 then
                    stack[#stack + 1] = false
                  else
                    local v = code[fr.pc]
                    fr.pc = fr.pc + 1
                    stack[#stack + 1] = v
                  end
                else
                  local idx = code[fr.pc]
                  fr.pc = fr.pc + 1
                  stack[#stack + 1] = consts[idx]
                end
              end
            else
              if op <= 9 then
                if op <= 8 then
                  if op <= 7 then
                    local c = consts[operand()]
                    push(stack, rt.make_regexp(c.pattern, c.flags))
                  else
                    stack[#stack] = nil
                  end
                else
                  local n = #stack
                  push(stack, stack[n])
                end
              else
                if op <= 10 then
                  local n = #stack
                  stack[n], stack[n - 1] = stack[n - 1], stack[n]
                else
                  local n = #stack
                  stack[n], stack[n - 1], stack[n - 2] = stack[n - 1], stack[n - 2], stack[n]
                end
              end
            end
          else
            if op <= 17 then
              if op <= 14 then
                if op <= 13 then
                  if op <= 12 then
                    local name = consts[code[fr.pc]]
                    fr.pc = fr.pc + 1
                    local env = fr.env
                    local v = rawget(env.vars, name)
                    if v == nil then
                      v = lookup_var(rt, env, name)
                    end
                    stack[#stack + 1] = v
                  else
                    local n = #stack
                    local val = stack[n]
                    stack[n] = nil
                    local name = consts[code[fr.pc]]
                    fr.pc = fr.pc + 1
                    local env = fr.env
                    if rawget(env.vars, name) ~= nil and not (env.immutable and env.immutable[name]) then
                      env.vars[name] = val
                    else
                      set_var(rt, env, name, val)
                    end
                    stack[#stack + 1] = val
                  end
                else
                  local val = pop(stack)
                  local name = consts[operand()]
                  fr.env.vars[name] = val
                  if op == Op.DECL_CONST then
                    fr.env.immutable = fr.env.immutable or {}
                    fr.env.immutable[name] = 'const'
                  end
                  push(stack, val)
                end
              else
                if op <= 16 then
                  if op <= 15 then
                    push(stack, false)
                  else
                    local v = lookup_var(rt, fr.env, consts[operand()], true)
                    push(stack, V.typeof(v))
                  end
                else
                  local key = pop(stack)
                  local obj = pop(stack)
                  if
                    type(obj) == 'table'
                    and obj.__js_obj
                    and obj.host == nil
                    and obj.getters == nil
                    and not obj.__js_symbol
                  then
                    local p = obj.props
                    local v = p and rawget(p, key)
                    if v ~= nil then
                      stack[#stack + 1] = v
                    elseif obj.class == 'Array' and key == 'length' then
                      stack[#stack + 1] = obj.array_len or 0
                    else
                      stack[#stack + 1] = V.get(rt, obj, key)
                    end
                  else
                    stack[#stack + 1] = V.get(rt, obj, key)
                  end
                end
              end
            else
              if op <= 20 then
                if op <= 19 then
                  if op <= 18 then
                    local key = stack[#stack]
                    local obj = stack[#stack - 1]
                    if
                      type(obj) == 'table'
                      and obj.__js_obj
                      and obj.host == nil
                      and obj.getters == nil
                      and not obj.__js_symbol
                    then
                      local p = obj.props
                      local v = p and rawget(p, key)
                      if v ~= nil then
                        stack[#stack + 1] = v
                      elseif obj.class == 'Array' and key == 'length' then
                        stack[#stack + 1] = obj.array_len or 0
                      else
                        stack[#stack + 1] = V.get(rt, obj, key)
                      end
                    else
                      stack[#stack + 1] = V.get(rt, obj, key)
                    end
                  else
                    local val = pop(stack)
                    local key = pop(stack)
                    local obj = pop(stack)
                    if
                      type(obj) == 'table'
                      and obj.__js_obj
                      and obj.host == nil
                      and obj.setters == nil
                      and obj.getters == nil
                      and obj.extensible ~= false
                      and obj.class ~= 'Array'
                    then
                      local p = obj.props
                      if p ~= nil then
                        local old = rawget(p, key)
                        if old ~= nil then
                          p[key] = val
                        elseif obj.proto == nil or obj.proto == rt.Object_proto then
                          obj.order[#obj.order + 1] = key
                          p[key] = val
                        else
                          V.set(rt, obj, key, val)
                        end
                      else
                        V.set(rt, obj, key, val)
                      end
                    else
                      V.set(rt, obj, key, val)
                    end
                    stack[#stack + 1] = val
                  end
                else
                  local key = pop(stack)
                  local obj = pop(stack)
                  push(stack, V.del(rt, obj, key))
                end
              else
                if op <= 21 then
                  local key = pop(stack)
                  local obj = pop(stack)
                  if
                    type(obj) == 'table'
                    and obj.__js_obj
                    and obj.host == nil
                    and obj.getters == nil
                    and not obj.__js_symbol
                  then
                    local k = key
                    if type(k) == 'number' then
                      k = tostring(k)
                    end
                    local p = obj.props
                    local v = p and rawget(p, k)
                    if v ~= nil then
                      stack[#stack + 1] = v
                    elseif obj.class == 'Array' and k == 'length' then
                      stack[#stack + 1] = obj.array_len or 0
                    else
                      stack[#stack + 1] = V.get(rt, obj, key)
                    end
                  else
                    stack[#stack + 1] = V.get(rt, obj, key)
                  end
                else
                  local key = stack[#stack]
                  local obj = stack[#stack - 1]
                  push(stack, V.get(rt, obj, key))
                end
              end
            end
          end
        else
          if op <= 33 then
            if op <= 28 then
              if op <= 25 then
                if op <= 24 then
                  if op <= 23 then
                    local val = pop(stack)
                    local key = pop(stack)
                    local obj = pop(stack)
                    if
                      type(obj) == 'table'
                      and obj.__js_obj
                      and obj.host == nil
                      and obj.setters == nil
                      and obj.getters == nil
                      and obj.extensible ~= false
                      and obj.class ~= 'Array'
                    then
                      local k = type(key) == 'number' and tostring(key) or key
                      local p = obj.props
                      if p ~= nil then
                        local old = rawget(p, k)
                        if old ~= nil then
                          p[k] = val
                        elseif obj.proto == nil or obj.proto == rt.Object_proto then
                          obj.order[#obj.order + 1] = k
                          p[k] = val
                        else
                          V.set(rt, obj, key, val)
                        end
                      else
                        V.set(rt, obj, key, val)
                      end
                    else
                      V.set(rt, obj, key, val)
                    end
                    stack[#stack + 1] = val
                  else
                    error('unknown opcode ' .. tostring(op))
                  end
                else
                  push(stack, V.new_object(rt, rt.Object_proto, 'Object'))
                end
              else
                if op <= 27 then
                  if op <= 26 then
                    push(stack, V.new_array(rt))
                  else
                    local val = pop(stack)
                    local key = pop(stack)
                    local obj = pop(stack)
                    V.set(rt, obj, key, val)
                    push(stack, obj)
                  end
                else
                  local val = pop(stack)
                  local arr = pop(stack)
                  V.array_push(arr, val)
                  push(stack, arr)
                end
              end
            else
              if op <= 31 then
                if op <= 30 then
                  if op <= 29 then
                    push(stack, fr.this)
                  else
                    local chunk = consts[operand()]
                    local fn = V.new_function(rt, chunk, fr.env)
                    if chunk.is_arrow then
                      fn.arrow_this = fr.this
                    end
                    push(stack, fn)
                  end
                else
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
                end
              else
                if op <= 32 then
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
                else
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
                end
              end
            end
          else
            if op <= 38 then
              if op <= 36 then
                if op <= 35 then
                  if op <= 34 then
                    local target = code[fr.pc]
                    fr.pc = fr.pc + 1
                    local n = #stack
                    local v = stack[n]
                    stack[n] = nil
                    local tr
                    if v == nil or v == UNDEF or v == NULL or v == false then
                      tr = false
                    elseif type(v) == 'number' then
                      tr = (v ~= 0 and v == v)
                    elseif type(v) == 'string' then
                      tr = (#v > 0)
                    else
                      tr = true
                    end
                    if not tr then
                      fr.pc = target
                    end
                  else
                    local target = code[fr.pc]
                    fr.pc = fr.pc + 1
                    local n = #stack
                    local v = stack[n]
                    stack[n] = nil
                    local tr
                    if v == nil or v == UNDEF or v == NULL or v == false then
                      tr = false
                    elseif type(v) == 'number' then
                      tr = (v ~= 0 and v == v)
                    elseif type(v) == 'string' then
                      tr = (#v > 0)
                    else
                      tr = true
                    end
                    if tr then
                      fr.pc = target
                    end
                  end
                else
                  fr.pc = code[fr.pc]
                end
              else
                if op <= 37 then
                  local target = operand()
                  local v = pop(stack)
                  if v == V.UNDEF or v == V.NULL then
                    fr.pc = target
                  end
                else
                  local n = #stack
                  local b = stack[n]
                  local a = stack[n - 1]
                  stack[n] = nil
                  stack[n - 1] = nil
                  if type(a) == 'number' and type(b) == 'number' then
                    stack[#stack + 1] = a + b
                  else
                    stack[#stack + 1] = V.add(rt, a, b)
                  end
                end
              end
            else
              if op <= 41 then
                if op <= 40 then
                  if op <= 39 then
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    local na = type(a) == 'number' and a or V.to_number(rt, a)
                    local nb = type(b) == 'number' and b or V.to_number(rt, b)
                    stack[#stack + 1] = na - nb
                  else
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    local na = type(a) == 'number' and a or V.to_number(rt, a)
                    local nb = type(b) == 'number' and b or V.to_number(rt, b)
                    stack[#stack + 1] = na * nb
                  end
                else
                  local n = #stack
                  local b = stack[n]
                  local a = stack[n - 1]
                  stack[n] = nil
                  stack[n - 1] = nil
                  local na = type(a) == 'number' and a or V.to_number(rt, a)
                  local nb = type(b) == 'number' and b or V.to_number(rt, b)
                  stack[#stack + 1] = na / nb
                end
              else
                if op <= 42 then
                  local n = #stack
                  local b = stack[n]
                  local a = stack[n - 1]
                  stack[n] = nil
                  stack[n - 1] = nil
                  local na = type(a) == 'number' and a or V.to_number(rt, a)
                  local nb = type(b) == 'number' and b or V.to_number(rt, b)
                  stack[#stack + 1] = na % nb
                else
                  local n = #stack
                  local b = stack[n]
                  local a = stack[n - 1]
                  stack[n] = nil
                  stack[n - 1] = nil
                  local na = type(a) == 'number' and a or V.to_number(rt, a)
                  local nb = type(b) == 'number' and b or V.to_number(rt, b)
                  stack[#stack + 1] = na ^ nb
                end
              end
            end
          end
        end
      else
        if op <= 65 then
          if op <= 54 then
            if op <= 49 then
              if op <= 46 then
                if op <= 45 then
                  if op <= 44 then
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    local ta, tb = type(a), type(b)
                    if (a == b) or (ta == tb and (ta == 'number' or ta == 'string' or ta == 'boolean')) then
                      stack[#stack + 1] = (a == b) and not (ta == 'number' and a ~= a)
                    else
                      stack[#stack + 1] = V.equals(rt, a, b)
                    end
                  else
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    local ta, tb = type(a), type(b)
                    if (a == b) or (ta == tb and (ta == 'number' or ta == 'string' or ta == 'boolean')) then
                      stack[#stack + 1] = not ((a == b) and not (ta == 'number' and a ~= a))
                    else
                      stack[#stack + 1] = not V.equals(rt, a, b)
                    end
                  end
                else
                  local n = #stack
                  local b = stack[n]
                  local a = stack[n - 1]
                  stack[n] = nil
                  stack[n - 1] = nil
                  local eq = (a == b) and not (type(a) == 'number' and a ~= a)
                  stack[#stack + 1] = eq
                end
              else
                if op <= 48 then
                  if op <= 47 then
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    local eq = (a == b) and not (type(a) == 'number' and a ~= a)
                    stack[#stack + 1] = not eq
                  else
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    if type(a) == 'number' and type(b) == 'number' then
                      stack[#stack + 1] = a < b
                    else
                      stack[#stack + 1] = V.relational(rt, a, b, 'lt')
                    end
                  end
                else
                  local n = #stack
                  local b = stack[n]
                  local a = stack[n - 1]
                  stack[n] = nil
                  stack[n - 1] = nil
                  if type(a) == 'number' and type(b) == 'number' then
                    stack[#stack + 1] = a <= b
                  else
                    stack[#stack + 1] = V.relational(rt, a, b, 'le')
                  end
                end
              end
            else
              if op <= 52 then
                if op <= 51 then
                  if op <= 50 then
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    if type(a) == 'number' and type(b) == 'number' then
                      stack[#stack + 1] = a > b
                    else
                      stack[#stack + 1] = V.relational(rt, a, b, 'gt')
                    end
                  else
                    local n = #stack
                    local b = stack[n]
                    local a = stack[n - 1]
                    stack[n] = nil
                    stack[n - 1] = nil
                    if type(a) == 'number' and type(b) == 'number' then
                      stack[#stack + 1] = a >= b
                    else
                      stack[#stack + 1] = V.relational(rt, a, b, 'ge')
                    end
                  end
                else
                  local b, a = pop(stack), pop(stack)
                  push(stack, V.band(a, b))
                end
              else
                if op <= 53 then
                  local b, a = pop(stack), pop(stack)
                  push(stack, V.bor(a, b))
                else
                  local b, a = pop(stack), pop(stack)
                  push(stack, V.bxor(a, b))
                end
              end
            end
          else
            if op <= 60 then
              if op <= 57 then
                if op <= 56 then
                  if op <= 55 then
                    local b, a = pop(stack), pop(stack)
                    push(stack, shl(a, b))
                  else
                    local b, a = pop(stack), pop(stack)
                    push(stack, shr(a, b))
                  end
                else
                  local b, a = pop(stack), pop(stack)
                  push(stack, ushr(a, b))
                end
              else
                if op <= 59 then
                  if op <= 58 then
                    local v = stack[#stack]
                    stack[#stack] = nil
                    if type(v) == 'number' then
                      stack[#stack + 1] = -v
                    else
                      stack[#stack + 1] = -V.to_number(rt, v)
                    end
                  else
                    local v = stack[#stack]
                    stack[#stack] = nil
                    if type(v) == 'number' then
                      stack[#stack + 1] = v
                    else
                      stack[#stack + 1] = V.to_number(rt, v)
                    end
                  end
                else
                  local v = stack[#stack]
                  stack[#stack] = nil
                  local tr
                  if v == nil or v == UNDEF or v == NULL or v == false then
                    tr = false
                  elseif type(v) == 'number' then
                    tr = (v ~= 0 and v == v)
                  elseif type(v) == 'string' then
                    tr = (#v > 0)
                  else
                    tr = true
                  end
                  stack[#stack + 1] = not tr
                end
              end
            else
              if op <= 63 then
                if op <= 62 then
                  if op <= 61 then
                    push(stack, V.to_int32(4294967295 - V.to_uint32(pop(stack))))
                  else
                    push(stack, V.typeof(pop(stack)))
                  end
                else
                  pop(stack)
                  push(stack, V.UNDEF)
                end
              else
                if op <= 64 then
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
                else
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
                end
              end
            end
          end
        else
          if op <= 76 then
            if op <= 71 then
              if op <= 68 then
                if op <= 67 then
                  if op <= 66 then
                    V.throw(rt, pop(stack))
                  else
                    local target = operand()
                    fr.handlers[#fr.handlers + 1] = {
                      catch_pc = target,
                      depth = #stack,
                      env = fr.env,
                    }
                  end
                else
                  fr.handlers[#fr.handlers] = nil
                end
              else
                if op <= 70 then
                  if op <= 69 then
                    local idx = operand()
                    fr.env.vars[consts[idx]] = pop(stack)
                  else
                    local obj = pop(stack)
                    push(stack, V.new_array(rt, V.keys(rt, obj)))
                  end
                else
                  local obj = pop(stack)
                  push(stack, V.new_array(rt, V.iter_values(rt, obj, 4096)))
                end
              end
            else
              if op <= 74 then
                if op <= 73 then
                  if op <= 72 then
                    local key = pop(stack)
                    local obj = pop(stack)
                    local fn
                    if
                      type(obj) == 'table'
                      and obj.__js_obj
                      and obj.host == nil
                      and obj.getters == nil
                      and not obj.__js_symbol
                    then
                      local p = obj.props
                      if p ~= nil then
                        fn = rawget(p, key)
                      end
                    end
                    if fn == nil then
                      fn = V.get(rt, obj, key)
                    end
                    stack[#stack + 1] = fn
                    stack[#stack + 1] = obj
                  else
                    fr.env = { vars = {}, parent = fr.env }
                  end
                else
                  fr.env = fr.env.parent or fr.env
                end
              else
                if op <= 75 then
                  local val = pop(stack)
                  local name = consts[operand()]
                  fr.env.vars[name] = val
                  if op == Op.DECL_CONST then
                    fr.env.immutable = fr.env.immutable or {}
                    fr.env.immutable[name] = 'const'
                  end
                  push(stack, val)
                else
                  local iterable = pop(stack)
                  local arr = pop(stack)
                  local vals = V.iter_values(rt, iterable, 4096)
                  for i = 1, #vals do
                    V.array_push(arr, vals[i])
                  end
                  push(stack, arr)
                end
              end
            end
          else
            if op <= 81 then
              if op <= 79 then
                if op <= 78 then
                  if op <= 77 then
                    local args_arr = pop(stack)
                    local this = pop(stack)
                    local callee = pop(stack)
                    local args = V.iter_values(rt, args_arr, 4096)
                    local res, pushed = perform_call(state, callee, this, args, false)
                    if not pushed then
                      push(stack, res)
                    end
                  else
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
                  end
                else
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
                end
              else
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
              end
            else
              if op <= 84 then
                if op <= 83 then
                  if op <= 82 then
                    local start = pop(stack)
                    local src = pop(stack)
                    local vals = V.iter_values(rt, src, 4096)
                    local out = V.new_array(rt)
                    for i = math.floor(V.to_number(rt, start)) + 1, #vals do
                      V.array_push(out, vals[i])
                    end
                    push(stack, out)
                  else
                    local src = pop(stack)
                    local obj = pop(stack)
                    if V.is_object(src) then
                      for _, k in ipairs(V.keys(rt, src)) do
                        V.set(rt, obj, k, V.get(rt, src, k))
                      end
                    end
                    push(stack, obj)
                  end
                else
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
                end
              else
                if op <= 85 then
                  local receiver = pop(stack)
                  local key = pop(stack)
                  local obj = pop(stack)
                  push(stack, V.get(rt, obj, key, receiver))
                else
                  local val = pop(stack)
                  local name = consts[operand()]
                  local parent = fr.env.parent or fr.env
                  parent.vars[name] = val
                end
              end
            end
          end
        end
      end
    else
      error('unknown opcode ' .. tostring(op))
    end
    ran = ran + 1
    state.steps = state.steps + 1
  end
  return ran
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
  local total = 0
  while total < limit and not state.done do
    if state.pending ~= nil then
      if not unwind(state) then
        return 'error', state.error
      end
    end
    if state.done then
      break
    end
    local before = state.steps
    local ok, err = pcall(execute, state, limit - total)
    if not ok then
      local executed = state.steps - before
      total = total + executed + 1
      state.steps = state.steps + 1
      if type(err) == 'table' and err.__js_error then
        state.pending = err.value
      else
        state.pending = V.make_error(state.rt, 'Error', tostring(err))
      end
    else
      local n = state.steps - before
      total = total + n
      if state.awaiting ~= nil then
        return 'awaiting', state.awaiting
      end
      if n == 0 and state.pending == nil and not state.done then
        break
      end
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

local function drive_async(rt, state, promise)
  local budget = rt.invoke_limit or 200000
  while not state.done and state.steps < budget do
    local status, value = VM.step(state, math.min(2000, budget - state.steps))
    if status == 'awaiting' then
      local awaited = state.awaiting
      if rt.promise_is and rt.promise_is(awaited) then
        local function settle(v, failed)
          return V.native(rt, function(_, _, args)
            if state.done then
              return V.UNDEF
            end
            state.awaiting = nil
            if failed then
              state.pending = args[1]
            else
              state.stack[#state.stack + 1] = args[1]
            end
            drive_async(rt, state, promise)
            return V.UNDEF
          end, 1)
        end
        rt.promise_then(awaited, settle(nil, false), settle(nil, true))
      else
        state.awaiting = nil
        state.stack[#state.stack + 1] = awaited
      end
      return
    elseif status == 'done' then
      if rt.promise_resolve then
        rt.promise_resolve(promise, value)
      end
      return
    elseif status == 'error' then
      if rt.promise_reject then
        rt.promise_reject(promise, value)
      end
      return
    end
  end
  if not state.done then
    if rt.promise_reject then
      rt.promise_reject(promise, V.make_error(rt, 'RangeError', 'Async execution limit exceeded'))
    end
  end
end

run_async = function(rt, fn, this, args)
  if not rt.promise_new then
    V.throw(rt, V.type_error(rt, 'Promise is not available'))
  end
  local promise = rt.promise_new()
  local state = {
    rt = rt,
    stack = {},
    frames = { make_frame(rt, fn, this, args or {}, false) },
    pending = nil,
    done = false,
    result = nil,
    error = nil,
    steps = 0,
    awaiting = nil,
  }
  drive_async(rt, state, promise)
  return promise
end

function VM.start(rt, chunk, opts)
  opts = opts or {}
  if type(chunk) == 'table' and chunk.needs_extra then
    VM.ensure_extra(rt)
  end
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
  local ok, chunk = pcall(Compiler.compile, source, opts)
  if not ok then
    return nil, tostring(chunk)
  end
  if opts and opts.max_instructions then
    local count = count_instructions(chunk)
    if count > opts.max_instructions then
      return nil, 'Script too large (' .. count .. ' instructions)'
    end
  end
  if type(chunk) == 'table' then
    chunk.needs_extra = needs_extra(source)
  end
  return chunk
end

function VM.compile_lexer(lexer, opts)
  local ok, chunk = pcall(Compiler.compile_lexer, lexer, opts)
  if not ok then
    return nil, tostring(chunk)
  end
  if opts and opts.max_instructions then
    local count = count_instructions(chunk)
    if count > opts.max_instructions then
      return nil, 'Script too large (' .. count .. ' instructions)'
    end
  end
  if type(chunk) == 'table' then
    chunk.needs_extra = opts and opts.needs_extra == true or nil
  end
  return chunk
end

function VM.compile_stream(read_fn, size, opts)
  opts = opts or {}
  local lexer = Lexer.from_reader(read_fn, size, {
    first = opts.first,
    last = opts.last,
    chunk = opts.chunk,
  })
  return VM.compile_lexer(lexer, opts)
end

VM.EXTRA_TOKENS = EXTRA_TOKENS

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
  rt.extra_installed = false
  rt.ensure_extra = function()
    return VM.ensure_extra(rt)
  end
  rt.lazy_global = function(key)
    if EXTRA_GLOBALS[key] then
      VM.ensure_extra(rt)
      return rawget(rt.global.props, key)
    end
    return nil
  end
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

return VM
