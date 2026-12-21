local V = dofile('src/js/values.lua')

local Promise = {}

local function error_value(rt, err)
  if type(err) == 'table' and err.__js_error then
    return err.value
  end
  return V.make_error(rt, 'Error', tostring(err))
end

function Promise.install(rt)
  local Promise_proto = V.new_object(rt, rt.Object_proto, 'Promise')
  local schedule_handler

  local function make_promise()
    local p = V.new_object(rt, Promise_proto, 'Promise')
    p._promise = { state = 'pending', value = nil, handlers = {} }
    return p
  end

  local settle
  local function adopt(p, value)
    local then_fn
    local ok = pcall(function()
      then_fn = V.get(rt, value, 'then')
    end)
    if not ok or not (value._promise or V.is_function(then_fn)) then
      return false
    end
    local called = false
    local function resolve(v)
      if called then
        return
      end
      called = true
      settle(p, 'fulfilled', v)
    end
    local function reject(e)
      if called then
        return
      end
      called = true
      settle(p, 'rejected', e)
    end
    local resolve_fn = V.native(rt, function(_, _, args)
      resolve(args[1])
      return V.UNDEF
    end, '', 1)
    local reject_fn = V.native(rt, function(_, _, args)
      reject(args[1])
      return V.UNDEF
    end, '', 1)
    local ran, err = pcall(function()
      rt.call(then_fn, value, { resolve_fn, reject_fn })
    end)
    if not ran then
      reject(error_value(rt, err))
    end
    return true
  end

  settle = function(p, state, value)
    local data = p._promise
    if data.state ~= 'pending' then
      return
    end
    if state == 'fulfilled' and V.is_object(value) and value ~= p then
      if adopt(p, value) then
        return
      end
    end
    data.state = state
    data.value = value
    local list = data.handlers
    data.handlers = {}
    for _, h in ipairs(list) do
      schedule_handler(h, state, value)
    end
  end

  schedule_handler = function(h, state, value)
    local fn = state == 'fulfilled' and h.on_fulfilled or h.on_rejected
    local function run()
      if V.is_function(fn) then
        local ok, res = pcall(function()
          return rt.call(fn, V.UNDEF, { value })
        end)
        if ok then
          settle(h.next, 'fulfilled', res)
        else
          settle(h.next, 'rejected', error_value(rt, res))
        end
      else
        settle(h.next, state, value)
      end
    end
    if rt.schedule then
      local ok = pcall(rt.schedule, run)
      if not ok then
        run()
      end
    else
      run()
    end
  end

  local function promise_then(_, this, args)
    if not this._promise then
      V.throw(rt, V.type_error(rt, 'Promise.prototype.then called on non-Promise'))
    end
    local next_p = make_promise()
    local h = { on_fulfilled = args[1], on_rejected = args[2], next = next_p }
    local data = this._promise
    if data.state == 'pending' then
      data.handlers[#data.handlers + 1] = h
    else
      schedule_handler(h, data.state, data.value)
    end
    return next_p
  end

  local then_fn = V.native(rt, promise_then, 'then', 2)
  V.set(rt, Promise_proto, 'then', then_fn)
  V.set(
    rt,
    Promise_proto,
    'catch',
    V.native(rt, function(_, this, args)
      return promise_then(rt, this, { V.UNDEF, args[1] })
    end, 'catch', 1)
  )
  V.set(
    rt,
    Promise_proto,
    'finally',
    V.native(rt, function(_, this, args)
      local cb = args[1]
      if not V.is_function(cb) then
        return promise_then(rt, this, { cb, cb })
      end
      local function handler(reraise)
        return V.native(rt, function(_, _, call_args)
          local ok, err = pcall(function()
            rt.call(cb, V.UNDEF, {})
          end)
          if not ok then
            V.throw(rt, error_value(rt, err))
          end
          if reraise then
            V.throw(rt, call_args[1])
          end
          return call_args[1]
        end, '', 1)
      end
      return promise_then(rt, this, { handler(false), handler(true) })
    end, 'finally', 1)
  )

  local function Promise_ctor(_, _, args)
    local executor = args[1]
    if not V.is_function(executor) then
      V.throw(rt, V.type_error(rt, 'Promise resolver is not a function'))
    end
    local p = make_promise()
    local settled = false
    local resolve_fn = V.native(rt, function(_, _, call_args)
      if settled then
        return V.UNDEF
      end
      settled = true
      settle(p, 'fulfilled', call_args[1])
      return V.UNDEF
    end, '', 1)
    local reject_fn = V.native(rt, function(_, _, call_args)
      if settled then
        return V.UNDEF
      end
      settled = true
      settle(p, 'rejected', call_args[1])
      return V.UNDEF
    end, '', 1)
    local ok, err = pcall(function()
      rt.call(executor, V.UNDEF, { resolve_fn, reject_fn })
    end)
    if not ok then
      if not settled then
        settled = true
        settle(p, 'rejected', error_value(rt, err))
      end
    end
    return p
  end
  local Promise_fn = V.native(rt, Promise_ctor, 'Promise', 1)
  V.set(rt, Promise_proto, 'constructor', Promise_fn)
  V.set(rt, Promise_fn, 'prototype', Promise_proto)
  V.set(
    rt,
    Promise_fn,
    'resolve',
    V.native(rt, function(_, _, args)
      local value = args[1]
      if V.is_object(value) and value._promise then
        return value
      end
      local p = make_promise()
      settle(p, 'fulfilled', value)
      return p
    end, 'resolve', 1)
  )
  V.set(
    rt,
    Promise_fn,
    'reject',
    V.native(rt, function(_, _, args)
      local p = make_promise()
      settle(p, 'rejected', args[1])
      return p
    end, 'reject', 1)
  )
  V.set(
    rt,
    Promise_fn,
    'all',
    V.native(rt, function(_, _, args)
      local items = args[1]
      local out = make_promise()
      if not V.is_object(items) then
        settle(out, 'rejected', V.type_error(rt, 'Promise.all expects an array'))
        return out
      end
      local n = math.floor(V.to_number(rt, V.get(rt, items, 'length')))
      if n < 0 or n > 64 then
        settle(out, 'rejected', V.range_error(rt, 'Promise.all input too large'))
        return out
      end
      if n == 0 then
        settle(out, 'fulfilled', V.new_array(rt))
        return out
      end
      local results = V.new_array(rt)
      results.array_len = n
      local remaining = n
      for i = 0, n - 1 do
        local value = V.get(rt, items, i)
        local item_p = make_promise()
        settle(item_p, 'fulfilled', value)
        local function make(index)
          return promise_then(rt, item_p, {
            V.native(rt, function(_, _, call_args)
              results.props[tostring(index)] = call_args[1]
              remaining = remaining - 1
              if remaining == 0 then
                settle(out, 'fulfilled', results)
              end
              return V.UNDEF
            end, '', 1),
            V.native(rt, function(_, _, call_args)
              if out._promise.state == 'pending' then
                settle(out, 'rejected', call_args[1])
              end
              return V.UNDEF
            end, '', 1),
          })
        end
        make(i)
      end
      return out
    end, 'all', 1)
  )
  V.set(rt, rt.global, 'Promise', Promise_fn)
  return Promise_fn
end

return Promise
