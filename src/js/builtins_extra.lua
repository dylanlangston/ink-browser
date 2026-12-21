if package and package.loaded and package.loaded['src/js/builtins_extra.lua'] then
  return package.loaded['src/js/builtins_extra.lua']
end

local V = dofile('src/js/values.lua')
local UrlExtra = dofile('src/js/url_builtins.lua')
local UNDEF, NULL = V.UNDEF, V.NULL

local Extra = {}

local function same_key(a, b)
  if type(a) == 'number' and type(b) == 'number' and a ~= a and b ~= b then
    return true
  end
  return V.strict_eq(a, b)
end

function Extra.install(rt)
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
  local function getter(proto, name, fn)
    proto.getters = proto.getters or {}
    proto.getters[name] = native('get ' .. name, fn, 0)
  end
  local function setter(proto, name, fn)
    proto.setters = proto.setters or {}
    proto.setters[name] = native('set ' .. name, fn, 1)
  end
  local function make_object(proto, class)
    return V.new_object(rt, proto, class or 'Object')
  end

  local iter_proto = make_object(rt.Object_proto, 'Iterator')
  method(iter_proto, 'next', function(_, this)
    local list = this._iter_list or {}
    local pos = this._iter_pos or 1
    local out = make_object(rt.Object_proto, 'Object')
    if pos <= #list then
      put(out, 'value', list[pos])
      put(out, 'done', false)
      this._iter_pos = pos + 1
    else
      put(out, 'value', UNDEF)
      put(out, 'done', true)
    end
    return out
  end, 0)
  local function make_iterator(list)
    local it = make_object(iter_proto, 'Iterator')
    it._iter_list = list
    it._iter_pos = 1
    return it
  end

  local MAX_COLLECTION = 2048
  local function check_collection(this, field)
    local list = V.is_object(this) and this[field] or nil
    if not list then
      V.throw(rt, V.type_error(rt, 'Invalid collection receiver'))
    end
    return list
  end

  local map_proto = make_object(rt.Object_proto, 'Map')
  rt.Map_proto = map_proto
  local function Map_ctor(_, this, args)
    local obj = this
    if not V.is_object(obj) or obj == rt.global then
      obj = make_object(map_proto, 'Map')
    end
    obj.class = 'Map'
    obj._map_entries = {}
    local init = args[1]
    if init ~= nil and init ~= UNDEF then
      local items = V.iter_values(rt, init, MAX_COLLECTION)
      for i = 1, #items do
        local pair = items[i]
        local k = V.get(rt, pair, 0)
        local v = V.get(rt, pair, 1)
        local entries = obj._map_entries
        local found = nil
        for j = 1, #entries do
          if same_key(entries[j][1], k) then
            found = j
            break
          end
        end
        if found then
          entries[found][2] = v
        else
          if #entries >= MAX_COLLECTION then
            V.throw(rt, V.range_error(rt, 'Map size limit exceeded'))
          end
          entries[#entries + 1] = { k, v }
        end
      end
    end
    return obj
  end
  local Map_fn = ctor_with_proto(map_proto, Map_ctor, 'Map', 0)
  put(rt.global, 'Map', Map_fn)
  getter(map_proto, 'size', function(_, this)
    return #check_collection(this, '_map_entries')
  end)
  method(map_proto, 'get', function(_, this, args)
    local entries = check_collection(this, '_map_entries')
    for i = 1, #entries do
      if same_key(entries[i][1], args[1]) then
        return entries[i][2]
      end
    end
    return UNDEF
  end, 1)
  method(map_proto, 'has', function(_, this, args)
    local entries = check_collection(this, '_map_entries')
    for i = 1, #entries do
      if same_key(entries[i][1], args[1]) then
        return true
      end
    end
    return false
  end, 1)
  method(map_proto, 'set', function(_, this, args)
    local entries = check_collection(this, '_map_entries')
    for i = 1, #entries do
      if same_key(entries[i][1], args[1]) then
        entries[i][2] = args[2]
        return this
      end
    end
    if #entries >= MAX_COLLECTION then
      V.throw(rt, V.range_error(rt, 'Map size limit exceeded'))
    end
    entries[#entries + 1] = { args[1], args[2] }
    return this
  end, 2)
  method(map_proto, 'delete', function(_, this, args)
    local entries = check_collection(this, '_map_entries')
    for i = 1, #entries do
      if same_key(entries[i][1], args[1]) then
        table.remove(entries, i)
        return true
      end
    end
    return false
  end, 1)
  method(map_proto, 'clear', function(_, this)
    local entries = check_collection(this, '_map_entries')
    for i = #entries, 1, -1 do
      entries[i] = nil
    end
    return UNDEF
  end, 0)
  method(map_proto, 'forEach', function(_, this, args)
    local entries = check_collection(this, '_map_entries')
    for i = 1, #entries do
      rt.call(args[1], args[2], { entries[i][2], entries[i][1], this })
    end
    return UNDEF
  end, 1)
  method(map_proto, 'keys', function(_, this)
    local entries = check_collection(this, '_map_entries')
    local list = {}
    for i = 1, #entries do
      list[#list + 1] = entries[i][1]
    end
    return make_iterator(list)
  end, 0)
  method(map_proto, 'values', function(_, this)
    local entries = check_collection(this, '_map_entries')
    local list = {}
    for i = 1, #entries do
      list[#list + 1] = entries[i][2]
    end
    return make_iterator(list)
  end, 0)
  method(map_proto, 'entries', function(_, this)
    local entries = check_collection(this, '_map_entries')
    local list = {}
    for i = 1, #entries do
      list[#list + 1] = V.new_array(rt, { entries[i][1], entries[i][2] })
    end
    return make_iterator(list)
  end, 0)

  local set_proto = make_object(rt.Object_proto, 'Set')
  rt.Set_proto = set_proto
  local function Set_ctor(_, this, args)
    local obj = this
    if not V.is_object(obj) or obj == rt.global then
      obj = make_object(set_proto, 'Set')
    end
    obj.class = 'Set'
    obj._set_entries = {}
    local init = args[1]
    if init ~= nil and init ~= UNDEF then
      local items = V.iter_values(rt, init, MAX_COLLECTION)
      for i = 1, #items do
        local v = items[i]
        local entries = obj._set_entries
        local found = false
        for j = 1, #entries do
          if same_key(entries[j], v) then
            found = true
            break
          end
        end
        if not found then
          if #entries >= MAX_COLLECTION then
            V.throw(rt, V.range_error(rt, 'Set size limit exceeded'))
          end
          entries[#entries + 1] = v
        end
      end
    end
    return obj
  end
  local Set_fn = ctor_with_proto(set_proto, Set_ctor, 'Set', 0)
  put(rt.global, 'Set', Set_fn)
  getter(set_proto, 'size', function(_, this)
    return #check_collection(this, '_set_entries')
  end)
  method(set_proto, 'add', function(_, this, args)
    local entries = check_collection(this, '_set_entries')
    for i = 1, #entries do
      if same_key(entries[i], args[1]) then
        return this
      end
    end
    if #entries >= MAX_COLLECTION then
      V.throw(rt, V.range_error(rt, 'Set size limit exceeded'))
    end
    entries[#entries + 1] = args[1]
    return this
  end, 1)
  method(set_proto, 'has', function(_, this, args)
    local entries = check_collection(this, '_set_entries')
    for i = 1, #entries do
      if same_key(entries[i], args[1]) then
        return true
      end
    end
    return false
  end, 1)
  method(set_proto, 'delete', function(_, this, args)
    local entries = check_collection(this, '_set_entries')
    for i = 1, #entries do
      if same_key(entries[i], args[1]) then
        table.remove(entries, i)
        return true
      end
    end
    return false
  end, 1)
  method(set_proto, 'clear', function(_, this)
    local entries = check_collection(this, '_set_entries')
    for i = #entries, 1, -1 do
      entries[i] = nil
    end
    return UNDEF
  end, 0)
  method(set_proto, 'forEach', function(_, this, args)
    local entries = check_collection(this, '_set_entries')
    for i = 1, #entries do
      rt.call(args[1], args[2], { entries[i], entries[i], this })
    end
    return UNDEF
  end, 1)
  method(set_proto, 'values', function(_, this)
    local entries = check_collection(this, '_set_entries')
    local list = {}
    for i = 1, #entries do
      list[#list + 1] = entries[i]
    end
    return make_iterator(list)
  end, 0)
  put(set_proto, 'keys', set_proto.props.values)
  method(set_proto, 'entries', function(_, this)
    local entries = check_collection(this, '_set_entries')
    local list = {}
    for i = 1, #entries do
      list[#list + 1] = V.new_array(rt, { entries[i], entries[i] })
    end
    return make_iterator(list)
  end, 0)

  local weak_proto = make_object(rt.Object_proto, 'WeakMap')
  local WeakMap_fn = ctor_with_proto(weak_proto, function(_, this, args)
    local obj = this
    if not V.is_object(obj) or obj == rt.global then
      obj = make_object(weak_proto, 'WeakMap')
    end
    obj.class = 'WeakMap'
    obj._weak_entries = {}
    local init = args[1]
    if init ~= nil and init ~= UNDEF then
      local items = V.iter_values(rt, init, 256)
      for i = 1, #items do
        local pair = items[i]
        local k = V.get(rt, pair, 0)
        if V.is_object(k) then
          obj._weak_entries[#obj._weak_entries + 1] = { k, V.get(rt, pair, 1) }
        end
      end
    end
    return obj
  end, 'WeakMap', 0)
  put(rt.global, 'WeakMap', WeakMap_fn)
  method(weak_proto, 'get', function(_, this, args)
    local entries = check_collection(this, '_weak_entries')
    for i = 1, #entries do
      if entries[i][1] == args[1] then
        return entries[i][2]
      end
    end
    return UNDEF
  end, 1)
  method(weak_proto, 'has', function(_, this, args)
    local entries = check_collection(this, '_weak_entries')
    for i = 1, #entries do
      if entries[i][1] == args[1] then
        return true
      end
    end
    return false
  end, 1)
  method(weak_proto, 'set', function(_, this, args)
    local entries = check_collection(this, '_weak_entries')
    if not V.is_object(args[1]) then
      V.throw(rt, V.type_error(rt, 'Invalid value used as weak map key'))
    end
    for i = 1, #entries do
      if entries[i][1] == args[1] then
        entries[i][2] = args[2]
        return this
      end
    end
    if #entries >= 256 then
      V.throw(rt, V.range_error(rt, 'WeakMap size limit exceeded'))
    end
    entries[#entries + 1] = { args[1], args[2] }
    return this
  end, 2)
  method(weak_proto, 'delete', function(_, this, args)
    local entries = check_collection(this, '_weak_entries')
    for i = 1, #entries do
      if entries[i][1] == args[1] then
        table.remove(entries, i)
        return true
      end
    end
    return false
  end, 1)

  local symbol_proto = make_object(rt.Object_proto, 'Symbol')
  rt.Symbol_proto = symbol_proto
  local symbol_counter = 0
  local symbol_registry = {}
  local symbol_registry_count = 0
  local function new_symbol(desc, registry_key)
    symbol_counter = symbol_counter + 1
    return {
      __js_symbol = true,
      key = '@@symbol:' .. tostring(symbol_counter),
      description = desc,
      registry_key = registry_key,
    }
  end
  local Symbol_fn = native('Symbol', function(_, _, args)
    local desc = args[1]
    if desc ~= nil and desc ~= UNDEF then
      desc = V.to_string(rt, desc)
    else
      desc = nil
    end
    return new_symbol(desc)
  end, 0)
  put(symbol_proto, 'constructor', Symbol_fn)
  put(Symbol_fn, 'prototype', symbol_proto)
  put(rt.global, 'Symbol', Symbol_fn)
  method(symbol_proto, 'toString', function(_, this)
    if type(this) == 'table' and this.__js_symbol then
      return 'Symbol(' .. tostring(this.description or '') .. ')'
    end
    return 'Symbol()'
  end, 0)
  method(symbol_proto, 'valueOf', function(_, this)
    return this
  end, 0)
  getter(symbol_proto, 'description', function(_, this)
    if type(this) == 'table' and this.__js_symbol and this.description ~= nil then
      return this.description
    end
    return UNDEF
  end)
  put(Symbol_fn, 'iterator', new_symbol('Symbol.iterator'))
  put(Symbol_fn, 'asyncIterator', new_symbol('Symbol.asyncIterator'))
  put(Symbol_fn, 'toStringTag', new_symbol('Symbol.toStringTag'))
  put(Symbol_fn, 'hasInstance', new_symbol('Symbol.hasInstance'))
  put(Symbol_fn, 'toPrimitive', new_symbol('Symbol.toPrimitive'))
  put(
    Symbol_fn,
    'for',
    native('for', function(_, _, args)
      local key = V.to_string(rt, args[1])
      local sym = symbol_registry[key]
      if sym then
        return sym
      end
      if symbol_registry_count >= 64 then
        V.throw(rt, V.range_error(rt, 'Symbol registry limit exceeded'))
      end
      sym = new_symbol(key, key)
      symbol_registry[key] = sym
      symbol_registry_count = symbol_registry_count + 1
      return sym
    end, 1)
  )
  put(
    Symbol_fn,
    'keyFor',
    native('keyFor', function(_, _, args)
      local sym = args[1]
      if type(sym) == 'table' and sym.__js_symbol and sym.registry_key ~= nil then
        return sym.registry_key
      end
      return UNDEF
    end, 1)
  )

  rt.microtasks = { list = {}, head = 1, tail = 0 }
  rt.enqueue_microtask = function(job)
    local q = rt.microtasks
    if q.tail - q.head + 1 >= 1024 then
      return false
    end
    q.tail = q.tail + 1
    q.list[q.tail] = job
    return true
  end

  local promise_proto = make_object(rt.Object_proto, 'Promise')
  rt.Promise_proto = promise_proto
  local function is_promise(v)
    return V.is_object(v) and v.class == 'Promise'
  end
  local function new_promise_obj()
    local p = make_object(promise_proto, 'Promise')
    p._state = 'pending'
    p._value = UNDEF
    p._reactions = {}
    return p
  end
  local resolve_promise, reject_promise, schedule_reaction
  local function flush_reactions(p)
    if #p._reactions == 0 then
      return
    end
    local list = p._reactions
    p._reactions = {}
    for i = 1, #list do
      schedule_reaction(p, list[i])
    end
  end
  local function attach_forward(from, to)
    from._reactions[#from._reactions + 1] = { forward = to }
    if from._state ~= 'pending' then
      flush_reactions(from)
    end
  end
  function schedule_reaction(p, reaction)
    local function job()
      if reaction.forward then
        if p._state == 'fulfilled' then
          resolve_promise(rt, reaction.forward, p._value, 0)
        else
          reject_promise(rt, reaction.forward, p._value)
        end
        return
      end
      local handler = p._state == 'fulfilled' and reaction.fulfilled or reaction.rejected
      local target = reaction.promise
      if not V.is_function(handler) then
        if p._state == 'fulfilled' then
          resolve_promise(rt, target, p._value, 0)
        else
          reject_promise(rt, target, p._value)
        end
        return
      end
      local ok, res = pcall(function()
        return rt.call(handler, UNDEF, { p._value })
      end)
      if ok then
        resolve_promise(rt, target, res, 0)
      else
        reject_promise(rt, target, V.error_from(rt, res))
      end
    end
    rt.enqueue_microtask(job)
  end
  local function settle_promise(p, fulfilled, value)
    if p._state ~= 'pending' then
      return
    end
    p._state = fulfilled and 'fulfilled' or 'rejected'
    p._value = value
    flush_reactions(p)
  end
  function reject_promise(_, p, value)
    settle_promise(p, false, value)
  end
  function resolve_promise(_, p, value, depth)
    if p._state ~= 'pending' then
      return
    end
    depth = depth or 0
    if depth > 16 then
      settle_promise(p, false, V.range_error(rt, 'Promise resolution depth exceeded'))
      return
    end
    if value == p then
      settle_promise(p, false, V.type_error(rt, 'Chaining cycle detected for promise'))
      return
    end
    if is_promise(value) then
      if value._state == 'fulfilled' then
        resolve_promise(rt, p, value._value, depth + 1)
      elseif value._state == 'rejected' then
        reject_promise(rt, p, value._value)
      else
        attach_forward(value, p)
      end
      return
    end
    settle_promise(p, true, value)
  end
  local function promise_then(p, on_fulfilled, on_rejected)
    if not is_promise(p) then
      V.throw(rt, V.type_error(rt, 'Promise.prototype.then called on incompatible receiver'))
    end
    local derived = new_promise_obj()
    local reaction = { fulfilled = on_fulfilled, rejected = on_rejected, promise = derived }
    if p._state == 'pending' then
      p._reactions[#p._reactions + 1] = reaction
    else
      schedule_reaction(p, reaction)
    end
    return derived
  end
  method(promise_proto, 'then', function(_, this, args)
    return promise_then(this, args[1], args[2])
  end, 2)
  method(promise_proto, 'catch', function(_, this, args)
    return promise_then(this, UNDEF, args[1])
  end, 1)
  method(promise_proto, 'finally', function(_, this, args)
    local fn = args[1]
    local function run(u)
      if V.is_function(fn) then
        rt.call(fn, UNDEF, {})
      end
      return u
    end
    local ok = native('finally', function(_, _, a)
      run(a[1])
      return a[1]
    end, 1)
    local bad = native('finally', function(_, _, a)
      run(a[1])
      V.throw(rt, a[1])
    end, 1)
    return promise_then(this, ok, bad)
  end, 1)
  local function Promise_ctor(_, this, args)
    local p = this
    if not V.is_object(p) or p == rt.global then
      p = new_promise_obj()
    end
    p.class = 'Promise'
    p._state = 'pending'
    p._value = UNDEF
    p._reactions = {}
    if not V.is_function(args[1]) then
      V.throw(rt, V.type_error(rt, 'Promise resolver is not a function'))
    end
    local called = false
    local resolve_fn = native('resolve', function(_, _, a)
      if not called then
        called = true
        resolve_promise(rt, p, a[1], 0)
      end
      return UNDEF
    end, 1)
    local reject_fn = native('reject', function(_, _, a)
      if not called then
        called = true
        reject_promise(rt, p, a[1])
      end
      return UNDEF
    end, 1)
    local ok, err = pcall(function()
      rt.call(args[1], UNDEF, { resolve_fn, reject_fn })
    end)
    if not ok and not called then
      called = true
      reject_promise(rt, p, V.error_from(rt, err))
    end
    return p
  end
  local Promise_fn = ctor_with_proto(promise_proto, Promise_ctor, 'Promise', 1)
  put(rt.global, 'Promise', Promise_fn)
  local function promise_resolve_value(v)
    if is_promise(v) then
      return v
    end
    local p = new_promise_obj()
    resolve_promise(rt, p, v, 0)
    return p
  end
  put(
    Promise_fn,
    'resolve',
    native('resolve', function(_, _, args)
      return promise_resolve_value(args[1])
    end, 1)
  )
  put(
    Promise_fn,
    'reject',
    native('reject', function(_, _, args)
      local p = new_promise_obj()
      reject_promise(rt, p, args[1])
      return p
    end, 1)
  )
  put(
    Promise_fn,
    'all',
    native('all', function(_, _, args)
      local p = new_promise_obj()
      local items = V.iter_values(rt, args[1], 1024)
      if #items == 0 then
        resolve_promise(rt, p, V.new_array(rt), 0)
        return p
      end
      local results = {}
      local remaining = #items
      local done = false
      for i = 1, #items do
        local itemp = promise_resolve_value(items[i])
        local onf = native('onFulfilled', function(_, _, a)
          results[i] = a[1]
          remaining = remaining - 1
          if remaining == 0 and not done then
            done = true
            local arr = V.new_array(rt)
            for j = 1, #items do
              V.array_push(arr, results[j])
            end
            resolve_promise(rt, p, arr, 0)
          end
          return UNDEF
        end, 1)
        local onr = native('onRejected', function(_, _, a)
          if not done then
            done = true
            reject_promise(rt, p, a[1])
          end
          return UNDEF
        end, 1)
        promise_then(itemp, onf, onr)
      end
      return p
    end, 1)
  )
  put(
    Promise_fn,
    'race',
    native('race', function(_, _, args)
      local p = new_promise_obj()
      local items = V.iter_values(rt, args[1], 1024)
      local done = false
      for i = 1, #items do
        local itemp = promise_resolve_value(items[i])
        local onf = native('onFulfilled', function(_, _, a)
          if not done then
            done = true
            resolve_promise(rt, p, a[1], 0)
          end
          return UNDEF
        end, 1)
        local onr = native('onRejected', function(_, _, a)
          if not done then
            done = true
            reject_promise(rt, p, a[1])
          end
          return UNDEF
        end, 1)
        promise_then(itemp, onf, onr)
      end
      return p
    end, 1)
  )

  rt.promise_is = is_promise
  rt.promise_new = function()
    return new_promise_obj()
  end
  rt.promise_resolve = function(p, value)
    resolve_promise(rt, p, value, 0)
  end
  rt.promise_reject = function(p, value)
    reject_promise(rt, p, value)
  end
  rt.promise_then = function(p, on_fulfilled, on_rejected)
    return promise_then(p, on_fulfilled, on_rejected)
  end
  rt.promise_state = function(v)
    if not is_promise(v) then
      return nil
    end
    return v._state, v._value
  end
  UrlExtra.install(rt)
end

if package and package.loaded then
  package.loaded['src/js/builtins_extra.lua'] = Extra
end

return Extra
