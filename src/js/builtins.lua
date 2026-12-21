if package and package.loaded and package.loaded['src/js/builtins.lua'] then
  return package.loaded['src/js/builtins.lua']
end

-- Built-in JavaScript objects and methods for the Lua VM.
local V = dofile('src/js/values.lua')
local Regex = dofile('src/js/regex.lua')
local Extra = dofile('src/js/builtins_extra.lua')
local UNDEF, NULL = V.UNDEF, V.NULL

local Builtins = {}

function Builtins.install(rt)
  local function native(name, fn, length)
    return V.native(rt, fn, name, length or 0)
  end

  local function put(obj, name, val)
    V.set(rt, obj, name, val)
  end

  local function method(proto, name, fn, length)
    put(proto, name, native(name, fn, length))
  end

  local function ctor_with_proto(proto, fn, name, length)
    local c = native(name, fn, length)
    put(proto, 'constructor', c)
    put(c, 'prototype', proto)
    return c
  end

  rt.Object_proto = V.new_object(rt, false, 'Object')
  rt.Function_proto = V.native(rt, function()
    return V.UNDEF
  end, '', 0)
  rt.global = V.new_object(rt, rt.Object_proto, 'Global')
  rt.Array_proto = V.new_object(rt, rt.Object_proto, 'Array')
  rt.Array_proto.array_len = 0
  rt.String_proto = V.new_object(rt, rt.Object_proto, 'String')
  rt.Number_proto = V.new_object(rt, rt.Object_proto, 'Number')
  rt.Boolean_proto = V.new_object(rt, rt.Object_proto, 'Boolean')
  rt.RegExp_proto = V.new_object(rt, rt.Object_proto, 'RegExp')
  rt.Date_proto = V.new_object(rt, rt.Object_proto, 'Date')

  rt.Error_protos = {}
  rt.Error_protos.Error = V.new_object(rt, rt.Object_proto, 'Error')
  for _, name in ipairs({
    'TypeError',
    'RangeError',
    'ReferenceError',
    'SyntaxError',
    'URIError',
    'EvalError',
  }) do
    rt.Error_protos[name] = V.new_object(rt, rt.Error_protos.Error, 'Error')
  end

  local function make_regexp(pattern, flags)
    pattern = pattern or ''
    flags = flags or ''
    local compiled, cerr = Regex.compile(pattern, flags)
    if not compiled then
      V.throw(rt, V.make_error(rt, 'SyntaxError', tostring(cerr)))
    end
    local obj = V.new_object(rt, rt.RegExp_proto, 'RegExp')
    obj._pattern = pattern
    obj._flags = flags
    obj._compiled = compiled
    put(obj, 'source', pattern == '' and '(?:)' or pattern)
    put(obj, 'global', flags:find('g', 1, true) ~= nil)
    put(obj, 'ignoreCase', flags:find('i', 1, true) ~= nil)
    put(obj, 'multiline', flags:find('m', 1, true) ~= nil)
    put(obj, 'dotAll', flags:find('s', 1, true) ~= nil)
    put(obj, 'sticky', flags:find('y', 1, true) ~= nil)
    put(obj, 'unicode', flags:find('u', 1, true) ~= nil)
    put(obj, 'flags', flags)
    put(obj, 'lastIndex', 0)
    return obj
  end
  rt.make_regexp = make_regexp

  local function regex_flags(rx)
    return rx._compiled and rx._compiled.flags
      or {
        g = V.truthy(V.get(rt, rx, 'global')),
        i = V.truthy(V.get(rt, rx, 'ignoreCase')),
        m = V.truthy(V.get(rt, rx, 'multiline')),
        s = V.truthy(V.get(rt, rx, 'dotAll')),
        y = V.truthy(V.get(rt, rx, 'sticky')),
      }
  end

  local function regex_result_array(rx, m, s)
    local compiled = rx._compiled
    local items = { s:sub(m.a, m.b - 1) }
    for i = 1, compiled.groups do
      local c = m.caps[i]
      items[#items + 1] = c and s:sub(c[1], c[2] - 1) or UNDEF
    end
    local arr = V.new_array(rt, items)
    put(arr, 'index', m.a - 1)
    put(arr, 'input', s)
    if next(compiled.names) then
      local groups = V.new_object(rt, rt.Object_proto, 'Object')
      for name, idx in pairs(compiled.names) do
        local c = m.caps[idx]
        put(groups, name, c and s:sub(c[1], c[2] - 1) or UNDEF)
      end
      put(arr, 'groups', groups)
    end
    return arr
  end

  local function regexp_exec_match(rx, s, use_last)
    local flags = regex_flags(rx)
    local start = 1
    if use_last and (flags.g or flags.y) then
      start = math.max(0, math.floor(V.to_number(rt, V.get(rt, rx, 'lastIndex')))) + 1
    end
    local m = Regex.exec(rx._compiled, s, start)
    if not m then
      if flags.g or flags.y then
        V.set(rt, rx, 'lastIndex', 0)
      end
      return nil
    end
    if flags.g or flags.y then
      V.set(rt, rx, 'lastIndex', m.b - 1)
    end
    return m
  end

  local function expand_replacement(repl, s, m, compiled)
    local out = {}
    local i = 1
    while i <= #repl do
      local c = repl:sub(i, i)
      if c == '$' and i < #repl then
        local n = repl:sub(i + 1, i + 1)
        if n == '$' then
          out[#out + 1] = '$'
          i = i + 2
        elseif n == '&' then
          out[#out + 1] = s:sub(m.a, m.b - 1)
          i = i + 2
        elseif n == '`' then
          out[#out + 1] = s:sub(1, m.a - 1)
          i = i + 2
        elseif n == "'" then
          out[#out + 1] = s:sub(m.b)
          i = i + 2
        elseif n:match('%d') then
          local idx = tonumber(n)
          local j = i + 2
          if j <= #repl and repl:sub(j, j):match('%d') then
            local two = tonumber(repl:sub(i + 1, j))
            if two <= compiled.groups then
              idx = two
              i = i + 3
            else
              i = i + 2
            end
          else
            i = i + 2
          end
          if idx == 0 then
            out[#out + 1] = s:sub(m.a, m.b - 1)
          else
            local cap = m.caps[idx]
            if cap then
              out[#out + 1] = s:sub(cap[1], cap[2] - 1)
            end
          end
        elseif n == '<' then
          local close = repl:find('>', i + 2, true)
          if close then
            local name = repl:sub(i + 2, close - 1)
            local idx = compiled.names[name]
            local cap = idx and m.caps[idx]
            if cap then
              out[#out + 1] = s:sub(cap[1], cap[2] - 1)
            end
            i = close + 1
          else
            out[#out + 1] = c
            i = i + 1
          end
        else
          out[#out + 1] = c
          i = i + 1
        end
      else
        out[#out + 1] = c
        i = i + 1
      end
    end
    return table.concat(out)
  end

  -- Object
  local function Object_ctor(_, this, args)
    local v = args[1]
    if V.is_object(v) then
      return v
    end
    if v == NULL or v == UNDEF then
      return V.new_object(rt, rt.Object_proto, 'Object')
    end
    return V.new_object(rt, rt.Object_proto, 'Object')
  end
  local Object_fn = ctor_with_proto(rt.Object_proto, Object_ctor, 'Object', 1)
  put(rt.global, 'Object', Object_fn)
  put(
    Object_fn,
    'keys',
    native('keys', function(_, _, args)
      local keys = V.keys(rt, args[1])
      local out = V.new_array(rt)
      for i = 1, #keys do
        V.array_push(out, keys[i])
      end
      return out
    end, 1)
  )
  put(
    Object_fn,
    'values',
    native('values', function(_, _, args)
      local vals = V.values(rt, args[1])
      local out = V.new_array(rt)
      for i = 1, #vals do
        V.array_push(out, vals[i])
      end
      return out
    end, 1)
  )
  put(
    Object_fn,
    'create',
    native('create', function(_, _, args)
      local proto = args[1]
      if proto == NULL then
        proto = nil
      end
      return V.new_object(rt, proto or rt.Object_proto, 'Object')
    end, 1)
  )
  put(
    Object_fn,
    'getPrototypeOf',
    native('getPrototypeOf', function(_, _, args)
      local o = args[1]
      if V.is_object(o) and o.proto then
        return o.proto
      end
      return V.NULL
    end, 1)
  )
  put(
    Object_fn,
    'assign',
    native('assign', function(_, _, args)
      local target = args[1]
      for i = 2, #args do
        local src = args[i]
        if V.is_object(src) then
          for _, k in ipairs(V.keys(rt, src)) do
            V.set(rt, target, k, V.get(rt, src, k))
          end
        end
      end
      return target
    end, 2)
  )
  put(
    Object_fn,
    'defineProperty',
    native('defineProperty', function(_, _, args)
      local obj, key, desc = args[1], args[2], args[3]
      if V.is_object(obj) and V.is_object(desc) then
        local k = V.to_key(rt, key)
        local get = V.get(rt, desc, 'get')
        local set = V.get(rt, desc, 'set')
        if V.is_function(get) then
          obj.getters = obj.getters or {}
          obj.getters[k] = get
        end
        if V.is_function(set) then
          obj.setters = obj.setters or {}
          obj.setters[k] = set
        end
        if not V.is_function(get) and not V.is_function(set) then
          local ok, val = pcall(V.get, rt, desc, 'value')
          if ok and val ~= UNDEF then
            V.set(rt, obj, key, val)
          end
        end
      end
      return obj
    end, 3)
  )
  put(
    Object_fn,
    'entries',
    native('entries', function(_, _, args)
      local src = args[1]
      local out = V.new_array(rt)
      for _, k in ipairs(V.keys(rt, src)) do
        V.array_push(out, V.new_array(rt, { k, V.get(rt, src, k) }))
      end
      return out
    end, 1)
  )
  method(rt.Object_proto, 'hasOwnProperty', function(_, this, args)
    return V.has_own(this, V.to_key(rt, args[1]))
  end, 1)
  method(rt.Object_proto, 'toString', function(_, this)
    if this == UNDEF then
      return '[object Undefined]'
    elseif this == NULL then
      return '[object Null]'
    end
    if V.is_object(this) then
      return '[object ' .. tostring(this.class or 'Object') .. ']'
    end
    return '[object ' .. ({ string = 'String', number = 'Number', boolean = 'Boolean' })[type(this)] .. ']'
  end, 0)
  method(rt.Object_proto, 'valueOf', function(_, this)
    return this
  end, 0)

  -- Function
  local function Function_ctor()
    V.throw(rt, V.type_error(rt, 'Function constructor is not supported'))
  end
  local Function_fn = ctor_with_proto(rt.Function_proto, Function_ctor, 'Function', 1)
  rt.Function_proto.native = function()
    return V.UNDEF
  end
  put(rt.global, 'Function', Function_fn)
  method(rt.Function_proto, 'call', function(_, this, args)
    local fn = this
    local call_args = {}
    for i = 2, #args do
      call_args[#call_args + 1] = args[i]
    end
    if not rt.call then
      return V.UNDEF
    end
    return rt.call(fn, args[1], call_args)
  end, 1)
  method(rt.Function_proto, 'apply', function(_, this, args)
    local fn = this
    local call_args = {}
    local arr = args[2]
    if V.is_object(arr) then
      local n = math.floor(V.to_number(rt, V.get(rt, arr, 'length')))
      for i = 0, n - 1 do
        call_args[#call_args + 1] = V.get(rt, arr, i)
      end
    end
    if not rt.call then
      return V.UNDEF
    end
    return rt.call(fn, args[1], call_args)
  end, 2)
  method(rt.Function_proto, 'bind', function(_, this, args)
    local target, bound_this = this, args[1]
    local bound_args = {}
    for i = 2, #args do
      bound_args[#bound_args + 1] = args[i]
    end
    return native('bound', function(_, _, call_args)
      local all = {}
      for i = 1, #bound_args do
        all[#all + 1] = bound_args[i]
      end
      for i = 1, #call_args do
        all[#all + 1] = call_args[i]
      end
      if rt.call then
        return rt.call(target, bound_this, all)
      end
      return V.UNDEF
    end, 0)
  end, 1)

  -- Array
  local function array_len(this)
    return math.max(0, math.floor(V.to_number(rt, V.get(rt, this, 'length'))))
  end
  local function array_items(this)
    local items = {}
    local n = array_len(this)
    for i = 0, n - 1 do
      items[#items + 1] = V.get(rt, this, i)
    end
    return items, n
  end
  local function Array_ctor(_, this, args)
    if #args == 1 and type(args[1]) == 'number' then
      local arr = V.new_array(rt)
      arr.array_len = math.max(0, math.floor(args[1]))
      return arr
    end
    return V.new_array(rt, args)
  end
  local Array_fn = ctor_with_proto(rt.Array_proto, Array_ctor, 'Array', 1)
  put(rt.global, 'Array', Array_fn)
  put(
    Array_fn,
    'isArray',
    native('isArray', function(_, _, args)
      return V.is_object(args[1]) and args[1].class == 'Array'
    end, 1)
  )
  put(
    Array_fn,
    'from',
    native('from', function(_, _, args)
      local out = V.new_array(rt)
      local items = V.iter_values(rt, args[1], 4096)
      local mapfn = args[2]
      for i = 1, #items do
        local v = items[i]
        if V.is_function(mapfn) then
          v = rt.call(mapfn, args[3], { v, i - 1 })
        end
        V.array_push(out, v)
      end
      return out
    end, 1)
  )
  method(rt.Array_proto, 'push', function(_, this, args)
    local n = array_len(this)
    for i = 1, #args do
      V.set(rt, this, n + i - 1, args[i])
    end
    return n + #args
  end, 1)
  method(rt.Array_proto, 'pop', function(_, this)
    local n = array_len(this)
    if n == 0 then
      return V.UNDEF
    end
    local v = V.get(rt, this, n - 1)
    V.set(rt, this, 'length', n - 1)
    return v
  end, 0)
  method(rt.Array_proto, 'shift', function(_, this)
    local items, n = array_items(this)
    if n == 0 then
      return V.UNDEF
    end
    for i = 1, n - 1 do
      V.set(rt, this, i - 1, items[i + 1])
    end
    V.set(rt, this, 'length', n - 1)
    return items[1]
  end, 0)
  method(rt.Array_proto, 'unshift', function(_, this, args)
    local items, n = array_items(this)
    local out = V.new_array(rt)
    for i = 1, #args do
      V.array_push(out, args[i])
    end
    for i = 1, n do
      V.array_push(out, items[i])
    end
    V.set(rt, this, 'length', 0)
    for i = 0, out.array_len - 1 do
      V.set(rt, this, i, out.props[tostring(i)])
    end
    return out.array_len
  end, 1)
  local function join_array(this, sep)
    local items, n = array_items(this)
    local parts = {}
    for i = 1, n do
      local v = items[i]
      if v ~= UNDEF and v ~= NULL then
        parts[#parts + 1] = V.to_string(rt, v)
      end
    end
    return table.concat(parts, sep or ',')
  end
  method(rt.Array_proto, 'join', function(_, this, args)
    local sep = (args[1] == nil or args[1] == UNDEF) and ',' or V.to_string(rt, args[1])
    return join_array(this, sep)
  end, 1)
  method(rt.Array_proto, 'toString', function(_, this)
    return join_array(this, ',')
  end, 0)
  method(rt.Array_proto, 'slice', function(_, this, args)
    local items, n = array_items(this)
    local start = args[1] ~= nil and math.floor(V.to_number(rt, args[1])) or 0
    if start < 0 then
      start = math.max(0, n + start)
    end
    local stop = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or n
    if stop < 0 then
      stop = math.max(0, n + stop)
    end
    stop = math.min(stop, n)
    local out = V.new_array(rt)
    for i = start, stop - 1 do
      V.array_push(out, items[i + 1])
    end
    return out
  end, 2)
  method(rt.Array_proto, 'splice', function(_, this, args)
    local items, n = array_items(this)
    local start = args[1] ~= nil and math.floor(V.to_number(rt, args[1])) or 0
    if start < 0 then
      start = math.max(0, n + start)
    end
    local count = args[2] ~= nil and math.max(0, math.floor(V.to_number(rt, args[2]))) or (n - start)
    local removed = V.new_array(rt)
    for i = start + 1, math.min(n, start + count) do
      V.array_push(removed, items[i])
    end
    local out = {}
    for i = 1, start do
      out[#out + 1] = items[i]
    end
    for i = 3, #args do
      out[#out + 1] = args[i]
    end
    for i = start + count + 1, n do
      out[#out + 1] = items[i]
    end
    V.set(rt, this, 'length', 0)
    for i = 1, #out do
      V.set(rt, this, i - 1, out[i])
    end
    return removed
  end, 2)
  method(rt.Array_proto, 'indexOf', function(_, this, args)
    local items, n = array_items(this)
    local from = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or 0
    if from < 0 then
      from = math.max(0, n + from)
    end
    for i = from + 1, n do
      if V.strict_eq(items[i], args[1]) then
        return i - 1
      end
    end
    return -1
  end, 1)
  method(rt.Array_proto, 'lastIndexOf', function(_, this, args)
    local items, n = array_items(this)
    local from = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or (n - 1)
    if from < 0 then
      from = n + from
    end
    for i = math.min(from, n - 1), 0, -1 do
      if V.strict_eq(items[i + 1], args[1]) then
        return i
      end
    end
    return -1
  end, 1)
  local function array_iter(this, fn)
    local items, n = array_items(this)
    for i = 1, n do
      rt.call(fn, V.UNDEF, { items[i], i - 1, this })
    end
  end
  method(rt.Array_proto, 'forEach', function(_, this, args)
    array_iter(this, args[1])
    return V.UNDEF
  end, 1)
  method(rt.Array_proto, 'map', function(_, this, args)
    local items, n = array_items(this)
    local out = V.new_array(rt)
    for i = 1, n do
      V.array_push(out, rt.call(args[1], V.UNDEF, { items[i], i - 1, this }))
    end
    return out
  end, 1)
  method(rt.Array_proto, 'filter', function(_, this, args)
    local items, n = array_items(this)
    local out = V.new_array(rt)
    for i = 1, n do
      if V.truthy(rt.call(args[1], V.UNDEF, { items[i], i - 1, this })) then
        V.array_push(out, items[i])
      end
    end
    return out
  end, 1)
  method(rt.Array_proto, 'some', function(_, this, args)
    local items, n = array_items(this)
    for i = 1, n do
      if V.truthy(rt.call(args[1], V.UNDEF, { items[i], i - 1, this })) then
        return true
      end
    end
    return false
  end, 1)
  method(rt.Array_proto, 'every', function(_, this, args)
    local items, n = array_items(this)
    for i = 1, n do
      if not V.truthy(rt.call(args[1], V.UNDEF, { items[i], i - 1, this })) then
        return false
      end
    end
    return true
  end, 1)
  method(rt.Array_proto, 'reduce', function(_, this, args)
    local items, n = array_items(this)
    local start = 1
    local acc = args[2]
    if acc == nil then
      acc = items[1]
      start = 2
    end
    for i = start, n do
      acc = rt.call(args[1], V.UNDEF, { acc, items[i], i - 1, this })
    end
    return acc
  end, 1)
  method(rt.Array_proto, 'concat', function(_, this, args)
    local out = V.new_array(rt)
    local items, n = array_items(this)
    for i = 1, n do
      V.array_push(out, items[i])
    end
    for _, v in ipairs(args) do
      if V.is_object(v) and v.class == 'Array' then
        local sub = V.get(rt, v, 'length')
        for i = 0, sub - 1 do
          V.array_push(out, V.get(rt, v, i))
        end
      else
        V.array_push(out, v)
      end
    end
    return out
  end, 1)
  method(rt.Array_proto, 'reverse', function(_, this)
    local items, n = array_items(this)
    for i = 1, math.floor(n / 2) do
      V.set(rt, this, i - 1, items[n - i + 1])
      V.set(rt, this, n - i, items[i])
    end
    return this
  end, 0)
  method(rt.Array_proto, 'sort', function(_, this, args)
    local items, n = array_items(this)
    local cmp = args[1]
    table.sort(items, function(a, b)
      if V.is_function(cmp) then
        return V.to_number(rt, rt.call(cmp, V.UNDEF, { a, b })) < 0
      end
      return V.to_string(rt, a) < V.to_string(rt, b)
    end)
    for i = 1, n do
      V.set(rt, this, i - 1, items[i])
    end
    return this
  end, 1)
  method(rt.Array_proto, 'includes', function(_, this, args)
    local items, n = array_items(this)
    local from = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or 0
    if from < 0 then
      from = math.max(0, n + from)
    end
    for i = from + 1, n do
      if V.strict_eq(items[i], args[1]) or (items[i] ~= items[i] and args[1] ~= args[1]) then
        return true
      end
    end
    return false
  end, 1)
  method(rt.Array_proto, 'find', function(_, this, args)
    local items, n = array_items(this)
    for i = 1, n do
      if V.truthy(rt.call(args[1], args[2], { items[i], i - 1, this })) then
        return items[i]
      end
    end
    return V.UNDEF
  end, 1)
  method(rt.Array_proto, 'findIndex', function(_, this, args)
    local items, n = array_items(this)
    for i = 1, n do
      if V.truthy(rt.call(args[1], args[2], { items[i], i - 1, this })) then
        return i - 1
      end
    end
    return -1
  end, 1)

  -- String
  local function String_ctor(_, _, args)
    if #args == 0 then
      return ''
    end
    return V.to_string(rt, args[1])
  end
  local String_fn = ctor_with_proto(rt.String_proto, String_ctor, 'String', 1)
  put(rt.global, 'String', String_fn)
  put(
    String_fn,
    'fromCharCode',
    native('fromCharCode', function(_, _, args)
      local out = {}
      for _, v in ipairs(args) do
        out[#out + 1] = string.char(math.floor(V.to_number(rt, v)) % 256)
      end
      return table.concat(out)
    end, 1)
  )
  local function str_this(this)
    return V.to_string(rt, this)
  end
  method(rt.String_proto, 'charAt', function(_, this, args)
    local s = str_this(this)
    local i = math.floor(V.to_number(rt, args[1] or 0))
    if i < 0 or i >= #s then
      return ''
    end
    return s:sub(i + 1, i + 1)
  end, 1)
  method(rt.String_proto, 'charCodeAt', function(_, this, args)
    local s = str_this(this)
    local i = math.floor(V.to_number(rt, args[1] or 0))
    if i < 0 or i >= #s then
      return V.NAN
    end
    return s:byte(i + 1)
  end, 1)
  method(rt.String_proto, 'indexOf', function(_, this, args)
    local s = str_this(this)
    local needle = V.to_string(rt, args[1])
    local from = args[2] ~= nil and math.max(0, math.floor(V.to_number(rt, args[2]))) or 0
    local a, b = s:find(needle, from + 1, true)
    return a and (a - 1) or -1
  end, 1)
  method(rt.String_proto, 'lastIndexOf', function(_, this, args)
    local s = str_this(this)
    local needle = V.to_string(rt, args[1])
    local best = nil
    local at = 1
    while true do
      local a = s:find(needle, at, true)
      if not a then
        break
      end
      best = a
      at = a + 1
    end
    return best and (best - 1) or -1
  end, 1)
  method(rt.String_proto, 'slice', function(_, this, args)
    local s = str_this(this)
    local n = #s
    local a = args[1] ~= nil and math.floor(V.to_number(rt, args[1])) or 0
    local b = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or n
    if a < 0 then
      a = math.max(0, n + a)
    end
    if b < 0 then
      b = math.max(0, n + b)
    end
    if a >= b then
      return ''
    end
    return s:sub(a + 1, b)
  end, 2)
  method(rt.String_proto, 'substring', function(_, this, args)
    local s = str_this(this)
    local a = math.max(0, math.floor(V.to_number(rt, args[1] or 0)))
    local b = args[2] ~= nil and math.max(0, math.floor(V.to_number(rt, args[2]))) or #s
    if a > b then
      a, b = b, a
    end
    return s:sub(a + 1, math.min(b, #s))
  end, 2)
  method(rt.String_proto, 'substr', function(_, this, args)
    local s = str_this(this)
    local a = math.floor(V.to_number(rt, args[1] or 0))
    if a < 0 then
      a = math.max(0, #s + a)
    end
    local len = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or (#s - a)
    return s:sub(a + 1, a + math.max(0, len))
  end, 2)
  method(rt.String_proto, 'split', function(_, this, args)
    local s = str_this(this)
    local sep = args[1]
    local out = V.new_array(rt)
    if sep == nil or sep == UNDEF then
      V.array_push(out, s)
      return out
    end
    if V.is_object(sep) and sep.class == 'RegExp' then
      local compiled = sep._compiled
      local search, cursor, count = 1, 1, 0
      while search <= #s + 1 and count < 1024 do
        local m = Regex.exec(compiled, s, search)
        if not m then
          break
        end
        if m.a > #s + 1 then
          break
        end
        if m.b == m.a then
          if m.a >= #s + 1 then
            break
          end
          V.array_push(out, s:sub(cursor, m.a - 1))
          for i = 1, compiled.groups do
            local c = m.caps[i]
            V.array_push(out, c and s:sub(c[1], c[2] - 1) or UNDEF)
          end
          V.array_push(out, s:sub(m.a, m.a))
          cursor = m.a + 1
          search = m.a + 1
        else
          V.array_push(out, s:sub(cursor, m.a - 1))
          for i = 1, compiled.groups do
            local c = m.caps[i]
            V.array_push(out, c and s:sub(c[1], c[2] - 1) or UNDEF)
          end
          cursor = m.b
          search = m.b
        end
        count = count + 1
      end
      V.array_push(out, s:sub(cursor))
      return out
    end
    local plain = V.to_string(rt, sep)
    if plain == '' then
      for i = 1, #s do
        V.array_push(out, s:sub(i, i))
      end
      return out
    end
    local start = 1
    while true do
      local a, b = s:find(plain, start, true)
      if not a then
        V.array_push(out, s:sub(start))
        break
      end
      V.array_push(out, s:sub(start, a - 1))
      start = b + 1
    end
    return out
  end, 1)
  method(rt.String_proto, 'match', function(_, this, args)
    local s = str_this(this)
    local pat = args[1]
    local rx
    if V.is_object(pat) and pat.class == 'RegExp' then
      rx = pat
    else
      rx = make_regexp(V.to_string(rt, pat), '')
    end
    local flags = regex_flags(rx)
    if flags.g then
      local out = V.new_array(rt)
      local pos, count = 1, 0
      while pos <= #s + 1 and count < 1024 do
        local m = Regex.exec(rx._compiled, s, pos)
        if not m then
          break
        end
        V.array_push(out, s:sub(m.a, m.b - 1))
        count = count + 1
        if m.b == m.a then
          pos = m.a + 1
        else
          pos = m.b
        end
      end
      V.set(rt, rx, 'lastIndex', 0)
      if (out.array_len or 0) == 0 then
        return NULL
      end
      return out
    end
    local m = Regex.exec(rx._compiled, s, 1)
    if not m then
      return NULL
    end
    return regex_result_array(rx, m, s)
  end, 1)
  method(rt.String_proto, 'replace', function(_, this, args)
    local s = str_this(this)
    local pat = args[1]
    local repl = args[2]
    if V.is_object(pat) and pat.class == 'RegExp' then
      local compiled = pat._compiled
      local global = regex_flags(pat).g
      local parts = {}
      local search, cursor, count = 1, 1, 0
      while search <= #s + 1 and count < 2048 do
        local m = Regex.exec(compiled, s, search)
        if not m then
          break
        end
        parts[#parts + 1] = s:sub(cursor, m.a - 1)
        local matched = s:sub(m.a, m.b - 1)
        local rep
        if V.is_function(repl) then
          local call_args = { matched }
          for i = 1, compiled.groups do
            local c = m.caps[i]
            call_args[#call_args + 1] = c and s:sub(c[1], c[2] - 1) or UNDEF
          end
          call_args[#call_args + 1] = m.a - 1
          call_args[#call_args + 1] = s
          rep = V.to_string(rt, rt.call(repl, UNDEF, call_args))
        else
          rep = expand_replacement(V.to_string(rt, repl == nil and 'undefined' or repl), s, m, compiled)
        end
        parts[#parts + 1] = rep
        if not global then
          cursor = m.b
          break
        end
        if m.b == m.a then
          if m.a > #s then
            cursor = #s + 1
            break
          end
          parts[#parts + 1] = s:sub(m.a, m.a)
          cursor = m.a + 1
          search = m.a + 1
        else
          cursor = m.b
          search = m.b
        end
        count = count + 1
      end
      parts[#parts + 1] = s:sub(cursor)
      return table.concat(parts)
    end
    local plain = V.to_string(rt, pat)
    local a, b = s:find(plain, 1, true)
    if not a then
      return s
    end
    local matched = s:sub(a, b)
    local rep
    if V.is_function(repl) then
      rep = V.to_string(rt, rt.call(repl, UNDEF, { matched, a - 1, s }))
    else
      rep = V.to_string(rt, repl == nil and 'undefined' or repl)
    end
    return s:sub(1, a - 1) .. rep .. s:sub(b + 1)
  end, 2)
  method(rt.String_proto, 'toLowerCase', function(_, this)
    return str_this(this):lower()
  end, 0)
  method(rt.String_proto, 'toUpperCase', function(_, this)
    return str_this(this):upper()
  end, 0)
  method(rt.String_proto, 'trim', function(_, this)
    return (str_this(this):gsub('^%s+', ''):gsub('%s+$', ''))
  end, 0)
  method(rt.String_proto, 'startsWith', function(_, this, args)
    local s, p = str_this(this), V.to_string(rt, args[1])
    local at = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or 0
    return s:sub(at + 1, at + #p) == p
  end, 1)
  method(rt.String_proto, 'endsWith', function(_, this, args)
    local s, p = str_this(this), V.to_string(rt, args[1])
    return s:sub(-#p) == p
  end, 1)
  method(rt.String_proto, 'includes', function(_, this, args)
    return str_this(this):find(V.to_string(rt, args[1]), 1, true) ~= nil
  end, 1)
  method(rt.String_proto, 'concat', function(_, this, args)
    local out = { str_this(this) }
    for _, v in ipairs(args) do
      out[#out + 1] = V.to_string(rt, v)
    end
    return table.concat(out)
  end, 1)
  method(rt.String_proto, 'repeat', function(_, this, args)
    return string.rep(str_this(this), math.max(0, math.floor(V.to_number(rt, args[1]))))
  end, 1)

  -- Number
  local function Number_ctor(_, _, args)
    if #args == 0 then
      return 0
    end
    return V.to_number(rt, args[1])
  end
  local Number_fn = ctor_with_proto(rt.Number_proto, Number_ctor, 'Number', 1)
  put(rt.global, 'Number', Number_fn)
  put(
    Number_fn,
    'isNaN',
    native('isNaN', function(_, _, args)
      return type(args[1]) == 'number' and args[1] ~= args[1]
    end, 1)
  )
  put(
    Number_fn,
    'isFinite',
    native('isFinite', function(_, _, args)
      local n = args[1]
      return type(n) == 'number' and n == n and n ~= V.INF and n ~= -V.INF
    end, 1)
  )
  put(Number_fn, 'MAX_VALUE', 1.7976931348623157e308)
  put(Number_fn, 'MIN_VALUE', 5e-324)
  put(Number_fn, 'NaN', V.NAN)
  put(Number_fn, 'POSITIVE_INFINITY', V.INF)
  put(Number_fn, 'NEGATIVE_INFINITY', -V.INF)
  method(rt.Number_proto, 'toString', function(_, this, args)
    local n = V.to_number(rt, this)
    local radix = args[1] ~= nil and math.floor(V.to_number(rt, args[1])) or 10
    if radix == 10 then
      return V.num_to_string(n)
    end
    if radix < 2 or radix > 36 then
      V.throw(rt, V.range_error(rt, 'toString() radix argument must be between 2 and 36'))
    end
    if n == math.floor(n) and math.abs(n) < 2 ^ 31 then
      local digits = '0123456789abcdefghijklmnopqrstuvwxyz'
      local neg = n < 0
      n = math.abs(n)
      if n == 0 then
        return '0'
      end
      local out = {}
      while n > 0 do
        local d = n % radix
        table.insert(out, 1, digits:sub(d + 1, d + 1))
        n = math.floor(n / radix)
      end
      return (neg and '-' or '') .. table.concat(out)
    end
    return V.num_to_string(n)
  end, 1)
  method(rt.Number_proto, 'toFixed', function(_, this, args)
    local n = V.to_number(rt, this)
    if n == 0 then
      n = 0
    end
    local digits = args[1] ~= nil and args[1] ~= UNDEF and math.floor(V.to_number(rt, args[1])) or 0
    return string.format('%.' .. tostring(digits) .. 'f', n)
  end, 1)
  method(rt.Number_proto, 'toExponential', function(_, this, args)
    local n = V.to_number(rt, this)
    if n == 0 then
      n = 0
    end
    local str
    if args[1] == nil or args[1] == UNDEF then
      str = string.format('%e', n)
    else
      local digits = math.max(0, math.floor(V.to_number(rt, args[1])))
      str = string.format('%.' .. tostring(digits) .. 'e', n)
    end
    str = str:gsub('e([+-])0(%d)', 'e%1%2')
    return str
  end, 1)
  method(rt.Number_proto, 'toPrecision', function(_, this, args)
    local n = V.to_number(rt, this)
    if args[1] == nil or args[1] == UNDEF then
      return V.num_to_string(n)
    end
    local digits = math.floor(V.to_number(rt, args[1]))
    return string.format('%.' .. tostring(math.max(0, digits - 1)) .. 'e', n)
  end, 1)
  method(rt.Number_proto, 'valueOf', function(_, this)
    return V.to_number(rt, this)
  end, 0)

  -- Boolean
  local function Boolean_ctor(_, _, args)
    return V.truthy(args[1])
  end
  local Boolean_fn = ctor_with_proto(rt.Boolean_proto, Boolean_ctor, 'Boolean', 1)
  put(rt.global, 'Boolean', Boolean_fn)
  method(rt.Boolean_proto, 'toString', function(_, this)
    return V.truthy(this) and 'true' or 'false'
  end, 0)
  method(rt.Boolean_proto, 'valueOf', function(_, this)
    return V.truthy(this)
  end, 0)

  -- Math
  local math_obj = V.new_object(rt, rt.Object_proto, 'Math')
  put(rt.global, 'Math', math_obj)
  put(math_obj, 'PI', math.pi)
  put(math_obj, 'E', math.exp(1))
  local function unary_math(name, fn)
    put(
      math_obj,
      name,
      native(name, function(_, _, args)
        return fn(V.to_number(rt, args[1]))
      end, 1)
    )
  end
  unary_math('abs', math.abs)
  unary_math('floor', math.floor)
  unary_math('ceil', math.ceil)
  unary_math('round', function(x)
    return math.floor(x + 0.5)
  end)
  unary_math('sqrt', math.sqrt)
  unary_math('sin', math.sin)
  unary_math('cos', math.cos)
  unary_math('tan', math.tan)
  unary_math('log', math.log)
  unary_math('exp', math.exp)
  put(
    math_obj,
    'max',
    native('max', function(_, _, args)
      local m = -V.INF
      for _, v in ipairs(args) do
        local n = V.to_number(rt, v)
        if n ~= n then
          return V.NAN
        end
        if n > m then
          m = n
        end
      end
      return m
    end, 2)
  )
  put(
    math_obj,
    'min',
    native('min', function(_, _, args)
      local m = V.INF
      for _, v in ipairs(args) do
        local n = V.to_number(rt, v)
        if n ~= n then
          return V.NAN
        end
        if n < m then
          m = n
        end
      end
      return m
    end, 2)
  )
  put(
    math_obj,
    'pow',
    native('pow', function(_, _, args)
      return V.to_number(rt, args[1]) ^ V.to_number(rt, args[2])
    end, 2)
  )
  put(
    math_obj,
    'random',
    native('random', function()
      return math.random()
    end, 0)
  )
  put(
    math_obj,
    'trunc',
    native('trunc', function(_, _, args)
      local n = V.to_number(rt, args[1])
      return n >= 0 and math.floor(n) or math.ceil(n)
    end, 1)
  )

  -- JSON
  local json = V.new_object(rt, rt.Object_proto, 'JSON')
  put(rt.global, 'JSON', json)
  local function json_stringify(v, seen)
    if v == NULL then
      return 'null'
    elseif v == UNDEF then
      return nil
    elseif type(v) == 'boolean' then
      return v and 'true' or 'false'
    elseif type(v) == 'number' then
      if v ~= v or v == V.INF or v == -V.INF then
        return 'null'
      end
      return V.num_to_string(v)
    elseif type(v) == 'string' then
      local s = v:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
      return '"' .. s .. '"'
    elseif V.is_object(v) then
      if v.class == 'Function' then
        return nil
      end
      if seen[v] then
        V.throw(rt, V.type_error(rt, 'Converting circular structure to JSON'))
      end
      seen[v] = true
      local out = {}
      if v.class == 'Array' then
        local n = v.array_len or 0
        for i = 0, n - 1 do
          local item = json_stringify(V.get(rt, v, i), seen)
          out[#out + 1] = item or 'null'
        end
        seen[v] = nil
        return '[' .. table.concat(out, ',') .. ']'
      end
      for _, k in ipairs(V.keys(rt, v)) do
        local item = json_stringify(V.get(rt, v, k), seen)
        if item then
          local key = json_stringify(k, seen)
          out[#out + 1] = key .. ':' .. item
        end
      end
      seen[v] = nil
      return '{' .. table.concat(out, ',') .. '}'
    end
    return nil
  end
  put(
    json,
    'stringify',
    native('stringify', function(_, _, args)
      local s = json_stringify(args[1], {})
      return s == nil and V.UNDEF or s
    end, 1)
  )
  local function json_parse(s)
    local pos = 1
    local function skip()
      while s:sub(pos, pos):match('%s') do
        pos = pos + 1
      end
    end
    local parse_value
    local function parse_string()
      pos = pos + 1
      local out = {}
      while pos <= #s do
        local c = s:sub(pos, pos)
        if c == '"' then
          pos = pos + 1
          return table.concat(out)
        elseif c == '\\' then
          local e = s:sub(pos + 1, pos + 1)
          local map =
            { n = '\n', r = '\r', t = '\t', b = '\b', f = '\f', ['"'] = '"', ['\\'] = '\\', ['/'] = '/' }
          out[#out + 1] = map[e] or e
          pos = pos + 2
        else
          out[#out + 1] = c
          pos = pos + 1
        end
      end
      V.throw(rt, V.make_error(rt, 'SyntaxError', 'bad JSON string'))
    end
    function parse_value()
      skip()
      local c = s:sub(pos, pos)
      if c == '"' then
        return parse_string()
      elseif c == '{' then
        pos = pos + 1
        local obj = V.new_object(rt, rt.Object_proto, 'Object')
        skip()
        if s:sub(pos, pos) == '}' then
          pos = pos + 1
          return obj
        end
        while true do
          skip()
          local k = parse_string()
          skip()
          if s:sub(pos, pos) ~= ':' then
            V.throw(rt, V.make_error(rt, 'SyntaxError', 'bad JSON object'))
          end
          pos = pos + 1
          V.set(rt, obj, k, parse_value())
          skip()
          local sep = s:sub(pos, pos)
          pos = pos + 1
          if sep == '}' then
            return obj
          end
          if sep ~= ',' then
            V.throw(rt, V.make_error(rt, 'SyntaxError', 'bad JSON object'))
          end
        end
      elseif c == '[' then
        pos = pos + 1
        local arr = V.new_array(rt)
        skip()
        if s:sub(pos, pos) == ']' then
          pos = pos + 1
          return arr
        end
        while true do
          V.array_push(arr, parse_value())
          skip()
          local sep = s:sub(pos, pos)
          pos = pos + 1
          if sep == ']' then
            return arr
          end
          if sep ~= ',' then
            V.throw(rt, V.make_error(rt, 'SyntaxError', 'bad JSON array'))
          end
        end
      elseif s:sub(pos, pos + 3) == 'true' then
        pos = pos + 4
        return true
      elseif s:sub(pos, pos + 4) == 'false' then
        pos = pos + 5
        return false
      elseif s:sub(pos, pos + 3) == 'null' then
        pos = pos + 4
        return NULL
      end
      local num = s:match('^-?%d+%.?%d*[eE]?[+-]?%d*', pos)
      if num and num ~= '' and tonumber(num) then
        pos = pos + #num
        return tonumber(num)
      end
      V.throw(rt, V.make_error(rt, 'SyntaxError', 'bad JSON value'))
    end
    local val = parse_value()
    skip()
    if pos <= #s then
      V.throw(rt, V.make_error(rt, 'SyntaxError', 'trailing JSON data'))
    end
    return val
  end
  put(
    json,
    'parse',
    native('parse', function(_, _, args)
      return json_parse(V.to_string(rt, args[1]))
    end, 1)
  )

  -- RegExp
  local function RegExp_ctor(_, _, args)
    if V.is_object(args[1]) and args[1].class == 'RegExp' then
      local flags = args[2] == nil and args[1]._flags or V.to_string(rt, args[2])
      return make_regexp(args[1]._pattern, flags)
    end
    local pat = args[1] == nil and '' or V.to_string(rt, args[1])
    local flags = args[2] == nil and '' or V.to_string(rt, args[2])
    return make_regexp(pat, flags)
  end
  local RegExp_fn = ctor_with_proto(rt.RegExp_proto, RegExp_ctor, 'RegExp', 2)
  put(rt.global, 'RegExp', RegExp_fn)
  method(rt.RegExp_proto, 'test', function(_, this, args)
    return regexp_exec_match(this, V.to_string(rt, args[1]), true) ~= nil
  end, 1)
  method(rt.RegExp_proto, 'exec', function(_, this, args)
    local s = V.to_string(rt, args[1])
    local m = regexp_exec_match(this, s, true)
    if not m then
      return NULL
    end
    return regex_result_array(this, m, s)
  end, 1)
  method(rt.RegExp_proto, 'compile', function(_, this, args)
    local pat = args[1] == nil and '' or V.to_string(rt, args[1])
    local flags = args[2] == nil and '' or V.to_string(rt, args[2])
    local fresh = make_regexp(pat, flags)
    for k, v in pairs(fresh.props) do
      put(this, k, v)
    end
    this._pattern = fresh._pattern
    this._flags = fresh._flags
    this._compiled = fresh._compiled
    return this
  end, 2)
  method(rt.RegExp_proto, 'toString', function(_, this)
    return '/' .. tostring(this._pattern or '') .. '/' .. tostring(this._flags or '')
  end, 0)

  -- Date
  local function date_string(t)
    return 'Date(' .. V.num_to_string(t) .. ')'
  end
  local function days_from_civil(y, m, d)
    if m <= 2 then
      y = y - 1
    end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
  end
  local function year_from_time(ms)
    local z = math.floor(ms / 86400000) + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe =
      math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local m = mp + (mp < 10 and 3 or -9)
    if m <= 2 then
      y = y + 1
    end
    return y
  end
  local function make_date(y, mo, d)
    y = math.floor(y)
    mo = math.floor(mo)
    if y >= 0 and y <= 99 then
      y = 1900 + y
    end
    d = d or 1
    return days_from_civil(y, mo + 1, d) * 86400000, y
  end
  local function Date_ctor(_, this, args)
    local t, year
    if #args == 0 then
      t = rt.now and rt.now() or 0
    elseif #args >= 2 then
      t, year = make_date(
        V.to_number(rt, args[1]),
        V.to_number(rt, args[2]),
        args[3] ~= nil and V.to_number(rt, args[3]) or 1
      )
    elseif type(args[1]) == 'number' then
      t = args[1]
    else
      t = V.to_number(rt, args[1])
      if t ~= t then
        t = 0
      end
    end
    if V.is_object(this) and this ~= rt.global then
      put(this, '_time', t)
      if year then
        put(this, '_year', year)
      end
      return this
    end
    return date_string(t)
  end
  local Date_fn = ctor_with_proto(rt.Date_proto, Date_ctor, 'Date', 7)
  put(rt.global, 'Date', Date_fn)
  put(
    Date_fn,
    'now',
    native('now', function()
      return rt.now and rt.now() or 0
    end, 0)
  )
  put(
    Date_fn,
    'UTC',
    native('UTC', function(_, _, args)
      local t = make_date(
        V.to_number(rt, args[1]),
        V.to_number(rt, args[2] or 0),
        args[3] ~= nil and V.to_number(rt, args[3]) or 1
      )
      return t
    end, 7)
  )
  method(rt.Date_proto, 'getTime', function(_, this)
    local t = V.get(rt, this, '_time')
    return type(t) == 'number' and t or V.NAN
  end, 0)
  method(rt.Date_proto, 'valueOf', function(_, this)
    local t = V.get(rt, this, '_time')
    return type(t) == 'number' and t or V.NAN
  end, 0)
  local function this_year(this)
    local t = V.get(rt, this, '_time')
    local y = rawget(this.props or {}, '_year')
    if y ~= nil then
      return y
    end
    if type(t) ~= 'number' or t ~= t then
      return V.NAN
    end
    return year_from_time(t)
  end
  method(rt.Date_proto, 'getFullYear', function(_, this)
    return this_year(this)
  end, 0)
  method(rt.Date_proto, 'getUTCFullYear', function(_, this)
    return this_year(this)
  end, 0)
  method(rt.Date_proto, 'getDay', function(_, this)
    local t = V.get(rt, this, '_time')
    if type(t) ~= 'number' or t ~= t then
      return V.NAN
    end
    return math.floor(t / 86400000 + 4) % 7
  end, 0)
  method(rt.Date_proto, 'setMilliseconds', function(_, this, args)
    if args[1] == nil or args[1] == UNDEF then
      put(this, '_time', V.NAN)
      return V.NAN
    end
    local ms = V.to_number(rt, args[1])
    local cur = V.get(rt, this, '_time')
    local t = (type(cur) == 'number' and cur or 0)
    t = math.floor(t / 86400000) * 86400000 + math.floor(ms)
    put(this, '_time', t)
    return t
  end, 1)
  method(rt.Date_proto, 'toString', function(_, this)
    return date_string(V.get(rt, this, '_time') or 0)
  end, 0)

  -- Errors
  local constants = {
    INDEX_SIZE_ERR = 1,
    DOMSTRING_SIZE_ERR = 2,
    HIERARCHY_REQUEST_ERR = 3,
    WRONG_DOCUMENT_ERR = 4,
    INVALID_CHARACTER_ERR = 5,
    NO_DATA_ALLOWED_ERR = 6,
    NO_MODIFICATION_ALLOWED_ERR = 7,
    NOT_FOUND_ERR = 8,
    NOT_SUPPORTED_ERR = 9,
    INUSE_ATTRIBUTE_ERR = 10,
    INVALID_STATE_ERR = 11,
    SYNTAX_ERR = 12,
    INVALID_MODIFICATION_ERR = 13,
    NAMESPACE_ERR = 14,
    INVALID_ACCESS_ERR = 15,
  }
  for k, v in pairs(constants) do
    put(rt.Error_protos.Error, k, v)
  end
  for _, name in ipairs({
    'Error',
    'TypeError',
    'RangeError',
    'ReferenceError',
    'SyntaxError',
    'URIError',
    'EvalError',
  }) do
    local fn = ctor_with_proto(rt.Error_protos[name], function(_, _, args)
      return V.make_error(rt, name, args[1] ~= nil and V.to_string(rt, args[1]) or '')
    end, name, 1)
    put(rt.global, name, fn)
  end

  -- Global values and functions
  put(rt.global, 'undefined', UNDEF)
  put(rt.global, 'NaN', V.NAN)
  put(rt.global, 'Infinity', V.INF)
  put(rt.global, 'globalThis', rt.global)
  put(rt.global, 'window', rt.global)
  put(rt.global, 'self', rt.global)
  put(rt.global, 'console', V.new_object(rt, rt.Object_proto, 'Object'))
  for _, level in ipairs({ 'log', 'warn', 'error', 'info' }) do
    put(
      rt.global.props.console,
      level,
      native(level, function(_, _, args)
        local parts = {}
        for i = 1, #args do
          parts[i] = V.to_string(rt, args[i])
        end
        if rt.hooks and rt.hooks.console then
          pcall(rt.hooks.console, level, table.concat(parts, ' '))
        end
        return V.UNDEF
      end, 1)
    )
  end
  put(
    rt.global,
    'alert',
    native('alert', function(_, _, args)
      if rt.hooks and rt.hooks.console then
        pcall(rt.hooks.console, 'alert', V.to_string(rt, args[1] or ''))
      end
      return V.UNDEF
    end, 1)
  )
  put(
    rt.global,
    'isNaN',
    native('isNaN', function(_, _, args)
      local n = V.to_number(rt, args[1])
      return n ~= n
    end, 1)
  )
  put(
    rt.global,
    'isFinite',
    native('isFinite', function(_, _, args)
      local n = V.to_number(rt, args[1])
      return n == n and n ~= V.INF and n ~= -V.INF
    end, 1)
  )
  put(
    rt.global,
    'parseInt',
    native('parseInt', function(_, _, args)
      local s = V.to_string(rt, args[1]):match('^%s*(.-)%s*$')
      local radix = args[2] ~= nil and math.floor(V.to_number(rt, args[2])) or 0
      local sign = 1
      if s:sub(1, 1) == '-' then
        sign, s = -1, s:sub(2)
      elseif s:sub(1, 1) == '+' then
        s = s:sub(2)
      end
      if radix == 0 then
        if s:lower():sub(1, 2) == '0x' then
          radix, s = 16, s:sub(3)
        else
          radix = 10
        end
      elseif radix == 16 and s:lower():sub(1, 2) == '0x' then
        s = s:sub(3)
      end
      if radix < 2 or radix > 36 then
        return V.NAN
      end
      local digits = '0123456789abcdefghijklmnopqrstuvwxyz'
      local valid = digits:sub(1, radix)
      local lower = s:lower()
      local n = 0
      local any = false
      for i = 1, #lower do
        local d = valid:find(lower:sub(i, i), 1, true)
        if not d then
          break
        end
        any = true
        n = n * radix + (d - 1)
      end
      return any and sign * n or V.NAN
    end, 2)
  )
  put(
    rt.global,
    'parseFloat',
    native('parseFloat', function(_, _, args)
      local s = V.to_string(rt, args[1]):match('^%s*(.-)%s*$')
      local num = s:match('^[+-]?%d+%.?%d*[eE]?[+-]?%d*')
      if not num or num == '' then
        return V.NAN
      end
      return tonumber(num) or V.NAN
    end, 1)
  )
  put(
    rt.global,
    'encodeURIComponent',
    native('encodeURIComponent', function(_, _, args)
      local s = V.to_string(rt, args[1])
      return (
        s:gsub("[^%w%-%._~!%*'%(%)]", function(c)
          return string.format('%%%02X', c:byte())
        end)
      )
    end, 1)
  )
  put(
    rt.global,
    'decodeURIComponent',
    native('decodeURIComponent', function(_, _, args)
      local s = V.to_string(rt, args[1])
      return (s:gsub('%%(%x%x)', function(h)
        return string.char(tonumber(h, 16))
      end))
    end, 1)
  )
  put(
    rt.global,
    'encodeURI',
    native('encodeURI', function(_, _, args)
      local str = V.to_string(rt, args[1])
      return (
        str:gsub("[^%w%-%._~!%*'%(%)%;,%/?:@&=+%$#]", function(c)
          return string.format('%%%02X', c:byte())
        end)
      )
    end, 1)
  )
  put(
    rt.global,
    'decodeURI',
    native('decodeURI', function(_, _, args)
      local str = V.to_string(rt, args[1])
      return (str:gsub('%%(%x%x)', function(h)
        return string.char(tonumber(h, 16))
      end))
    end, 1)
  )
  put(
    rt.global,
    'eval',
    native('eval', function(_, _, args)
      if rt.eval_hook then
        return rt.eval_hook(V.to_string(rt, args[1]))
      end
      V.throw(rt, V.make_error(rt, 'EvalError', 'eval is disabled'))
    end, 1)
  )
  put(
    rt.global,
    'setTimeout',
    native('setTimeout', function(_, _, args)
      if rt.hooks and rt.hooks.set_timer then
        return rt.hooks.set_timer(args[1], math.max(0, V.to_number(rt, args[2] or 0)), false)
      end
      return 0
    end, 2)
  )
  put(
    rt.global,
    'setInterval',
    native('setInterval', function(_, _, args)
      if rt.hooks and rt.hooks.set_timer then
        return rt.hooks.set_timer(args[1], math.max(0, V.to_number(rt, args[2] or 0)), true)
      end
      return 0
    end, 2)
  )
  put(
    rt.global,
    'clearTimeout',
    native('clearTimeout', function(_, _, args)
      if rt.hooks and rt.hooks.clear_timer then
        rt.hooks.clear_timer(args[1])
      end
      return V.UNDEF
    end, 1)
  )
  put(rt.global, 'clearInterval', rt.global.props.clearTimeout)
  Extra.install(rt)
end

if package and package.loaded then
  package.loaded['src/js/builtins.lua'] = Builtins
end

return Builtins
