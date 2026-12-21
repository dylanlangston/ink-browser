local V = dofile('src/js/values.lua')

local Window = {}

local function native(rt, fn, name, length)
  return V.native(rt, fn, name, length or 0)
end

local function str(rt, value)
  if value == nil then
    return ''
  end
  return V.to_string(rt, value)
end

function Window.install(rt)
  local listeners = {}
  local total = 0

  local function make_event(kind)
    local ev = V.new_object(rt, rt.Object_proto, 'Event')
    V.set(rt, ev, 'type', kind or '')
    V.set(rt, ev, 'bubbles', false)
    V.set(rt, ev, 'cancelable', false)
    V.set(rt, ev, 'defaultPrevented', false)
    V.set(rt, ev, 'target', rt.global)
    V.set(rt, ev, 'currentTarget', rt.global)
    return ev
  end

  local function call_listener(fn, ev)
    if V.is_function(fn) then
      pcall(function()
        rt.call(fn, rt.global, { ev })
      end)
    end
  end

  local function dispatch_event(ev)
    local kind = str(rt, V.get(rt, ev, 'type'))
    V.set(rt, ev, 'target', rt.global)
    V.set(rt, ev, 'currentTarget', rt.global)
    local prop = rawget(rt.global.props, 'on' .. kind)
    call_listener(prop, ev)
    local list = listeners[kind]
    if list then
      local copy = {}
      for i, fn in ipairs(list) do
        copy[i] = fn
      end
      for _, fn in ipairs(copy) do
        call_listener(fn, ev)
      end
    end
    return true
  end

  local function notify(kind, props)
    local ev = make_event(kind)
    for k, v in pairs(props or {}) do
      V.set(rt, ev, k, v)
    end
    dispatch_event(ev)
    return ev
  end

  V.set(
    rt,
    rt.global,
    'addEventListener',
    native(rt, function(_, _, args)
      local kind = str(rt, args[1])
      if kind == '' or total >= 64 then
        return V.UNDEF
      end
      listeners[kind] = listeners[kind] or {}
      if #listeners[kind] >= 16 then
        return V.UNDEF
      end
      listeners[kind][#listeners[kind] + 1] = args[2]
      total = total + 1
      return V.UNDEF
    end, 2)
  )
  V.set(
    rt,
    rt.global,
    'removeEventListener',
    native(rt, function(_, _, args)
      local kind = str(rt, args[1])
      local list = listeners[kind]
      if not list then
        return V.UNDEF
      end
      for i, fn in ipairs(list) do
        if fn == args[2] then
          table.remove(list, i)
          total = math.max(0, total - 1)
          break
        end
      end
      return V.UNDEF
    end, 2)
  )
  V.set(
    rt,
    rt.global,
    'dispatchEvent',
    native(rt, function(_, _, args)
      local ev = args[1]
      if not V.is_object(ev) then
        return false
      end
      return dispatch_event(ev)
    end, 1)
  )
  local ctor = native(rt, function(_, _, args)
    local ev = make_event(str(rt, args[1] or 'storage'))
    local init = args[2]
    if V.is_object(init) then
      for _, key in ipairs({ 'key', 'oldValue', 'newValue', 'url', 'storageArea' }) do
        local value = V.get(rt, init, key)
        if value ~= nil and value ~= V.UNDEF then
          V.set(rt, ev, key, value)
        end
      end
    end
    return ev
  end, 'StorageEvent', 2)
  V.set(rt, rt.global, 'StorageEvent', ctor)
  return { dispatch = dispatch_event, notify = notify, make_event = make_event }
end

return Window
