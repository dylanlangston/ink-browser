local Events = {}

local MAX_LISTENERS = 64
local MAX_EVENT_PATH = 128
local MAX_INLINE = 4096
local MAX_DISPATCH_DEPTH = 16

function Events.install(env)
  local rt, V, wrap, native, fail_dom = env.rt, env.V, env.wrap, env.native, env.fail_dom
  local UNDEF, NULL = V.UNDEF, V.NULL
  local states = setmetatable({}, { __mode = 'k' })
  local lists = setmetatable({}, { __mode = 'k' })
  local depth = 0

  local Event_proto = V.new_object(rt, rt.Object_proto, 'Event')
  local CustomEvent_proto = V.new_object(rt, Event_proto, 'CustomEvent')
  local Event_fn, CustomEvent_fn

  local function state_of(ev)
    local st = states[ev]
    if not st then
      st = {
        canceled = false,
        stopped = false,
        immediate = false,
        initialized = false,
        dispatching = false,
        passive = false,
      }
      states[ev] = st
    end
    return st
  end

  local function event_prevent_default(ev)
    local st = state_of(ev)
    if state_of(ev) and V.truthy(V.get(rt, ev, 'cancelable')) and not st.passive then
      st.canceled = true
      V.set(rt, ev, 'defaultPrevented', true)
    end
    return UNDEF
  end

  local function event_stop_propagation(ev)
    state_of(ev).stopped = true
    return UNDEF
  end

  local function event_stop_immediate(ev)
    local st = state_of(ev)
    st.stopped = true
    st.immediate = true
    return UNDEF
  end

  local function attach_methods(ev)
    local function missing(name)
      local fn = V.get(rt, ev, name)
      return fn == nil or fn == UNDEF or fn == NULL
    end
    if missing('preventDefault') then
      V.set(
        rt,
        ev,
        'preventDefault',
        native('preventDefault', function(_, this)
          return event_prevent_default(this)
        end, 0)
      )
    end
    if missing('stopPropagation') then
      V.set(
        rt,
        ev,
        'stopPropagation',
        native('stopPropagation', function(_, this)
          return event_stop_propagation(this)
        end, 0)
      )
    end
    if missing('stopImmediatePropagation') then
      V.set(
        rt,
        ev,
        'stopImmediatePropagation',
        native('stopImmediatePropagation', function(_, this)
          return event_stop_immediate(this)
        end, 0)
      )
    end
  end

  local function init_event(ev, kind, bubbles, cancelable)
    local st = state_of(ev)
    st.canceled = false
    st.stopped = false
    st.immediate = false
    st.initialized = true
    V.set(rt, ev, 'type', tostring(kind or ''))
    V.set(rt, ev, 'bubbles', V.truthy(bubbles))
    V.set(rt, ev, 'cancelable', V.truthy(cancelable))
    V.set(rt, ev, 'defaultPrevented', false)
    V.set(rt, ev, 'target', NULL)
    V.set(rt, ev, 'currentTarget', NULL)
    V.set(rt, ev, 'eventPhase', 0)
    V.set(rt, ev, 'isTrusted', false)
    if V.get(rt, ev, 'timeStamp') == UNDEF then
      V.set(rt, ev, 'timeStamp', rt.now and rt.now() or 0)
    end
    return ev
  end

  local function base_event(proto, class)
    local obj = V.new_object(rt, proto, class)
    state_of(obj)
    V.set(rt, obj, 'target', NULL)
    V.set(rt, obj, 'currentTarget', NULL)
    V.set(rt, obj, 'eventPhase', 0)
    V.set(rt, obj, 'bubbles', false)
    V.set(rt, obj, 'cancelable', false)
    V.set(rt, obj, 'composed', false)
    V.set(rt, obj, 'defaultPrevented', false)
    V.set(rt, obj, 'type', '')
    V.set(rt, obj, 'isTrusted', false)
    V.set(rt, obj, 'timeStamp', rt.now and rt.now() or 0)
    attach_methods(obj)
    return obj
  end

  local function init_from_dict(ev, init)
    if init ~= nil and init ~= NULL and init ~= UNDEF and V.is_object(init) then
      V.set(rt, ev, 'bubbles', V.truthy(V.get(rt, init, 'bubbles')))
      V.set(rt, ev, 'cancelable', V.truthy(V.get(rt, init, 'cancelable')))
      local composed = V.get(rt, init, 'composed')
      if composed ~= UNDEF then
        V.set(rt, ev, 'composed', V.truthy(composed))
      end
      return init
    end
    return nil
  end

  V.set(
    rt,
    Event_proto,
    'preventDefault',
    native('preventDefault', function(_, this)
      return event_prevent_default(this)
    end, 0)
  )
  V.set(
    rt,
    Event_proto,
    'stopPropagation',
    native('stopPropagation', function(_, this)
      return event_stop_propagation(this)
    end, 0)
  )
  V.set(
    rt,
    Event_proto,
    'stopImmediatePropagation',
    native('stopImmediatePropagation', function(_, this)
      return event_stop_immediate(this)
    end, 0)
  )
  V.set(
    rt,
    Event_proto,
    'initEvent',
    native('initEvent', function(_, this, args)
      return init_event(this, V.to_string(rt, args[1] or ''), args[2], args[3])
    end, 3)
  )
  V.set(
    rt,
    Event_proto,
    'initUIEvent',
    native('initUIEvent', function(_, this, args)
      init_event(this, V.to_string(rt, args[1] or ''), args[2], args[3])
      V.set(rt, this, 'view', args[4] ~= nil and args[4] or NULL)
      V.set(rt, this, 'detail', args[5] ~= nil and args[5] or 0)
      return UNDEF
    end, 6)
  )
  V.set(rt, Event_proto, 'initMouseEvent', V.get(rt, Event_proto, 'initUIEvent'))
  V.set(
    rt,
    Event_proto,
    'initCustomEvent',
    native('initCustomEvent', function(_, this, args)
      init_event(this, V.to_string(rt, args[1] or ''), args[2], args[3])
      V.set(rt, this, 'detail', args[4] ~= nil and args[4] or NULL)
      return UNDEF
    end, 4)
  )
  V.set(
    rt,
    Event_proto,
    'composedPath',
    native('composedPath', function(_, this)
      local out = V.new_array(rt)
      local st = states[this]
      if st and st.path then
        for i = 1, #st.path do
          V.array_push(out, st.path[i])
        end
      end
      return out
    end, 0)
  )

  Event_fn = native('Event', function(_, this, args)
    local obj = base_event(Event_proto, 'Event')
    local ev = V.to_string(rt, args[1] ~= nil and args[1] or '')
    local init = init_from_dict(obj, args[2])
    local _ = init
    init_event(obj, ev, V.get(rt, obj, 'bubbles'), V.get(rt, obj, 'cancelable'))
    return obj
  end, 1)
  V.set(rt, Event_fn, 'prototype', Event_proto)
  V.set(rt, Event_proto, 'constructor', Event_fn)
  for name, value in pairs({ NONE = 0, CAPTURING_PHASE = 1, AT_TARGET = 2, BUBBLING_PHASE = 3 }) do
    V.set(rt, Event_fn, name, value)
    V.set(rt, Event_proto, name, value)
  end
  V.set(rt, rt.global, 'Event', Event_fn)

  CustomEvent_fn = native('CustomEvent', function(_, this, args)
    local obj = V.new_object(rt, CustomEvent_proto, 'CustomEvent')
    state_of(obj)
    local init = init_from_dict(obj, args[2])
    local detail = UNDEF
    if init then
      detail = V.get(rt, init, 'detail')
    end
    init_event(obj, args[1] ~= nil and args[1] or '', V.get(rt, obj, 'bubbles'), V.get(rt, obj, 'cancelable'))
    V.set(rt, obj, 'detail', detail ~= UNDEF and detail ~= nil and detail or NULL)
    attach_methods(obj)
    return obj
  end, 1)
  V.set(rt, CustomEvent_fn, 'prototype', CustomEvent_proto)
  V.set(rt, CustomEvent_proto, 'constructor', CustomEvent_fn)
  for name, value in pairs({ NONE = 0, CAPTURING_PHASE = 1, AT_TARGET = 2, BUBBLING_PHASE = 3 }) do
    V.set(rt, CustomEvent_fn, name, value)
  end
  V.set(rt, rt.global, 'CustomEvent', CustomEvent_fn)

  local api = {}

  function api.make_event(kind)
    local obj = base_event(Event_proto, 'Event')
    init_event(obj, kind or '', false, false)
    V.set(rt, obj, 'detail', 0)
    return obj
  end

  function api.create_interface(name)
    local lower = tostring(name or ''):lower()
    if lower == 'customevent' then
      local obj = base_event(CustomEvent_proto, 'CustomEvent')
      V.set(rt, obj, 'detail', NULL)
      return obj
    end
    local obj = base_event(Event_proto, 'Event')
    if lower == 'uievents' or lower == 'mouseevents' then
      V.set(rt, obj, 'detail', 0)
      V.set(rt, obj, 'view', NULL)
    end
    return obj
  end

  function api.ensure_event(ev)
    state_of(ev)
    attach_methods(ev)
    return ev
  end

  local function target_object(target)
    if V.is_object(target) then
      return target
    end
    return wrap(target)
  end

  local function ensure_list_table(target)
    local by_type = lists[target]
    if not by_type then
      by_type = {}
      lists[target] = by_type
    end
    return by_type
  end

  local function parse_options(opts)
    local capture, once, passive = false, false, false
    if opts ~= nil and opts ~= UNDEF and opts ~= NULL then
      if V.is_object(opts) then
        capture = V.truthy(V.get(rt, opts, 'capture'))
        once = V.truthy(V.get(rt, opts, 'once'))
        passive = V.truthy(V.get(rt, opts, 'passive'))
      else
        capture = V.truthy(opts)
      end
    end
    return capture, once, passive
  end

  function api.add_listener(target, kind, fn, opts)
    if not V.is_function(fn) then
      if not V.is_object(fn) or not V.is_function(V.get(rt, fn, 'handleEvent')) then
        return UNDEF
      end
    end
    local capture, once, passive = parse_options(opts)
    local by_type = ensure_list_table(target)
    local list = by_type[kind]
    if not list then
      list = {}
      by_type[kind] = list
    end
    local active = 0
    for i = 1, #list do
      local rec = list[i]
      if not rec.removed then
        if rec.fn == fn and rec.capture == capture then
          return UNDEF
        end
        active = active + 1
      end
    end
    if active >= MAX_LISTENERS then
      return UNDEF
    end
    list[#list + 1] = { fn = fn, capture = capture, once = once, passive = passive }
    return UNDEF
  end

  function api.remove_listener(target, kind, fn, opts)
    local capture = parse_options(opts)
    local by_type = lists[target]
    local list = by_type and by_type[kind]
    if not list then
      return UNDEF
    end
    for i = 1, #list do
      local rec = list[i]
      if not rec.removed and rec.fn == fn and rec.capture == capture then
        rec.removed = true
        table.remove(list, i)
        break
      end
    end
    return UNDEF
  end

  local function remove_record(list, rec)
    rec.removed = true
    for i = 1, #list do
      if list[i] == rec then
        table.remove(list, i)
        break
      end
    end
  end

  local function run_on_handler(target, ev, kind, st)
    local obj = target_object(target)
    local prop = V.get(rt, obj, 'on' .. kind)
    if V.is_function(prop) and not st.immediate then
      local res = rt.call(prop, obj, { ev })
      if res == false then
        event_prevent_default(ev)
      end
    end
    if not V.is_object(target) and target.type == 'element' and not st.immediate then
      local inline = target.attrs['on' .. kind]
      if type(inline) == 'string' and inline ~= '' and #inline <= MAX_INLINE and rt.eval_hook then
        local had = rawget(rt.global.props, 'event')
        local prev = had
        rawset(rt.global.props, 'event', ev)
        local ok, res = pcall(rt.eval_hook, inline)
        if had == nil then
          rawset(rt.global.props, 'event', nil)
        else
          rawset(rt.global.props, 'event', prev)
        end
        if ok and res == false then
          event_prevent_default(ev)
        end
      end
    end
  end

  local function invoke_listeners(target, ev, kind, capture, st)
    local by_type = lists[target]
    local list = by_type and by_type[kind]
    if list then
      local snapshot = {}
      for i = 1, #list do
        snapshot[i] = list[i]
      end
      for i = 1, #snapshot do
        local rec = snapshot[i]
        if not rec.removed and rec.capture == capture then
          if rec.once then
            remove_record(list, rec)
          end
          local old_passive = st.passive
          st.passive = rec.passive
          if V.is_function(rec.fn) then
            rt.call(rec.fn, target_object(target), { ev })
          elseif V.is_object(rec.fn) then
            local handle = V.get(rt, rec.fn, 'handleEvent')
            if V.is_function(handle) then
              rt.call(handle, rec.fn, { ev })
            end
          end
          st.passive = old_passive
          if st.immediate then
            break
          end
        end
      end
    end
  end

  function api.dispatch(target, ev, kind)
    if not V.is_object(ev) then
      ev = api.make_event(kind or '')
    end
    api.ensure_event(ev)
    local st = state_of(ev)
    if st.dispatching or depth >= MAX_DISPATCH_DEPTH then
      fail_dom('INVALID_STATE_ERR', 11, 'event is already being dispatched')
    end
    if kind == nil or kind == UNDEF then
      kind = V.to_string(rt, V.get(rt, ev, 'type'))
    end
    st.stopped = false
    st.immediate = false
    st.passive = false
    st.dispatching = true
    depth = depth + 1
    local target_obj = target_object(target)
    V.set(rt, ev, 'target', target_obj)
    V.set(rt, ev, 'srcElement', target_obj)
    V.set(rt, ev, 'currentTarget', NULL)
    V.set(rt, ev, 'eventPhase', 0)
    V.set(rt, ev, 'defaultPrevented', st.canceled)
    local path = { target }
    if not V.is_object(target) then
      local cur = target.parent
      local guard = 0
      while cur and guard < MAX_EVENT_PATH do
        path[#path + 1] = cur
        cur = cur.parent
        guard = guard + 1
      end
      if #path < MAX_EVENT_PATH then
        path[#path + 1] = rt.global
      end
    else
      path = { rt.global }
    end
    st.path = path
    local ok, err = pcall(function()
      for i = #path, 2, -1 do
        if st.stopped then
          break
        end
        V.set(rt, ev, 'currentTarget', target_object(path[i]))
        V.set(rt, ev, 'eventPhase', 1)
        invoke_listeners(path[i], ev, kind, true, st)
      end
      if not st.stopped then
        V.set(rt, ev, 'currentTarget', target_obj)
        V.set(rt, ev, 'eventPhase', 2)
        invoke_listeners(target, ev, kind, true, st)
        if not st.immediate then
          invoke_listeners(target, ev, kind, false, st)
        end
        if not st.immediate then
          run_on_handler(target, ev, kind, st)
        end
      end
      if V.truthy(V.get(rt, ev, 'bubbles')) and not st.stopped then
        for i = 2, #path do
          if st.stopped then
            break
          end
          V.set(rt, ev, 'currentTarget', target_object(path[i]))
          V.set(rt, ev, 'eventPhase', 3)
          invoke_listeners(path[i], ev, kind, false, st)
          if not st.immediate then
            run_on_handler(path[i], ev, kind, st)
          end
        end
      end
    end)
    st.dispatching = false
    depth = depth - 1
    V.set(rt, ev, 'currentTarget', NULL)
    V.set(rt, ev, 'eventPhase', 0)
    st.path = nil
    if not ok then
      error(err, 0)
    end
    return ev
  end

  local function global_listener(name)
    return native(name, function(_, _, args)
      api.add_listener(rt.global, V.to_string(rt, args[1]), args[2], args[3])
      return UNDEF
    end, 3)
  end
  V.set(rt, rt.global, 'addEventListener', global_listener('addEventListener'))
  V.set(
    rt,
    rt.global,
    'removeEventListener',
    native('removeEventListener', function(_, _, args)
      api.remove_listener(rt.global, V.to_string(rt, args[1]), args[2], args[3])
      return UNDEF
    end, 3)
  )
  V.set(
    rt,
    rt.global,
    'dispatchEvent',
    native('dispatchEvent', function(_, _, args)
      local ev = args[1]
      if not V.is_object(ev) then
        ev = api.make_event('')
      end
      local kind = V.to_string(rt, V.get(rt, ev, 'type'))
      api.dispatch(rt.global, ev, kind)
      return not V.truthy(V.get(rt, ev, 'defaultPrevented'))
    end, 1)
  )

  return api
end

return Events
