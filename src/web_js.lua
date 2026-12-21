local V = dofile('src/js/values.lua')
local Storage = dofile('src/web_storage.lua')
local Cookies = dofile('src/cookies.lua')
local Client = dofile('src/web_client.lua')
local XHR = dofile('src/web_xhr.lua')
local Fetch = dofile('src/web_fetch.lua')
local Window = dofile('src/web_window.lua')

local WebJS = {}

local function native(rt, fn, name, length)
  return V.native(rt, fn, name, length or 0)
end

local function put(rt, obj, name, value)
  V.set(rt, obj, name, value)
end

local function arg_str(rt, value)
  if value == nil then
    return 'undefined'
  end
  return V.to_string(rt, value)
end

local function quota_error(rt, reason)
  local err = V.make_error(rt, 'Error', 'QuotaExceededError')
  err.props.name = 'QuotaExceededError'
  err.props.code = 22
  err.reason = reason
  return err
end

local function storage_notify(window, doc, objects, kind, key, old_value, new_value)
  if not window then
    return
  end
  window.notify('storage', {
    key = key == nil and V.NULL or key,
    oldValue = old_value == nil and V.NULL or old_value,
    newValue = new_value == nil and V.NULL or new_value,
    url = doc.base or '',
    storageArea = objects[kind],
  })
end

local function storage_object(rt, kind, ctx, origin, methods, proto, objects, window, doc)
  local function current_origin()
    return origin
  end
  local function get(data, key)
    if methods[key] then
      return methods[key]
    end
    if key == 'length' then
      return Storage.length(data.ctx, data.kind, current_origin())
    end
    local value = Storage.get(data.ctx, data.kind, current_origin(), key)
    if value == nil then
      return V.UNDEF
    end
    return value
  end
  local function set(data, key, value)
    if methods[key] or key == 'length' then
      return false
    end
    local text = arg_str(rt, value)
    local old = Storage.get(data.ctx, data.kind, current_origin(), key)
    local ok, reason = Storage.set(data.ctx, data.kind, current_origin(), arg_str(rt, key), text)
    if not ok then
      V.throw(rt, quota_error(rt, reason))
    end
    if old ~= text then
      storage_notify(window, doc, objects, kind, key, old, text)
    end
    return true
  end
  local obj = V.new_host(rt, 'Storage', { ctx = ctx, kind = kind }, get, set)
  obj.proto = proto
  obj.host.del = function(data, key)
    if methods[key] or key == 'length' then
      return false
    end
    local old = Storage.get(data.ctx, data.kind, current_origin(), key)
    Storage.remove(data.ctx, data.kind, current_origin(), key)
    if old ~= nil then
      storage_notify(window, doc, objects, kind, key, old, nil)
    end
    return true
  end
  return obj
end

local function install_storage(rt, doc, ctx, window)
  local proto = V.new_object(rt, rt.Object_proto, 'Storage')
  local objects = {}
  local function make_methods(kind)
    return {
      getItem = native(rt, function(_, _, args)
        local value = Storage.get(ctx, kind, Storage.origin(doc.base or ''), arg_str(rt, args[1]))
        return value or V.NULL
      end, 1),
      setItem = native(rt, function(_, _, args)
        local key, value = arg_str(rt, args[1]), arg_str(rt, args[2])
        local old = Storage.get(ctx, kind, Storage.origin(doc.base or ''), key)
        local ok, reason = Storage.set(ctx, kind, Storage.origin(doc.base or ''), key, value)
        if not ok then
          V.throw(rt, quota_error(rt, reason))
        end
        if old ~= value then
          storage_notify(window, doc, objects, kind, key, old, value)
        end
        return V.UNDEF
      end, 2),
      removeItem = native(rt, function(_, _, args)
        local key = arg_str(rt, args[1])
        local old = Storage.get(ctx, kind, Storage.origin(doc.base or ''), key)
        Storage.remove(ctx, kind, Storage.origin(doc.base or ''), key)
        if old ~= nil then
          storage_notify(window, doc, objects, kind, key, old, nil)
        end
        return V.UNDEF
      end, 1),
      clear = native(rt, function()
        local had = Storage.length(ctx, kind, Storage.origin(doc.base or '')) > 0
        Storage.clear(ctx, kind, Storage.origin(doc.base or ''))
        if had then
          storage_notify(window, doc, objects, kind, nil, nil, nil)
        end
        return V.UNDEF
      end, 0),
      key = native(rt, function(_, _, args)
        local value =
          Storage.key(ctx, kind, Storage.origin(doc.base or ''), math.floor(V.to_number(rt, args[1] or 0)))
        return value or V.NULL
      end, 1),
    }
  end
  local local_methods = make_methods('local')
  local session_methods = make_methods('session')
  for name, fn in pairs(local_methods) do
    put(rt, proto, name, fn)
  end
  local ctor = native(rt, function()
    V.throw(rt, V.type_error(rt, 'Illegal constructor'))
  end, 'Storage', 0)
  put(rt, proto, 'constructor', ctor)
  put(rt, ctor, 'prototype', proto)
  put(rt, rt.global, 'Storage', ctor)
  local local_obj = storage_object(
    rt,
    'local',
    ctx,
    Storage.origin(doc.base or ''),
    local_methods,
    proto,
    objects,
    window,
    doc
  )
  objects['local'] = local_obj
  local session_obj = storage_object(
    rt,
    'session',
    ctx,
    Storage.origin(doc.base or ''),
    session_methods,
    proto,
    objects,
    window,
    doc
  )
  objects['session'] = session_obj
  put(rt, rt.global, 'localStorage', local_obj)
  put(rt, rt.global, 'sessionStorage', session_obj)
end

local function install_cookies(rt, doc, ctx)
  local docjs = rt.document_js
  if not docjs or not docjs.host then
    return
  end
  local old_get = docjs.host.get
  local old_set = docjs.host.set
  local function cookie_url()
    return doc.base or doc.url or ''
  end
  docjs.host.get = function(data, key)
    if key == 'cookie' and data.node and data.node.type == 'document' then
      return Cookies.get_document(ctx, cookie_url())
    end
    return old_get(data, key)
  end
  docjs.host.set = function(data, key, val)
    if key == 'cookie' and data.node and data.node.type == 'document' then
      Cookies.set_document(ctx, cookie_url(), arg_str(rt, val))
      return true
    end
    return old_set(data, key, val)
  end
end

function WebJS.install(rt, doc, ctx, opts)
  doc.ctx = ctx
  local window = Window.install(rt)
  install_storage(rt, doc, ctx, window)
  install_cookies(rt, doc, ctx)
  local page = opts and opts.page
  local client = Client.new(rt, doc, ctx, page)
  if page then
    page.web = client
  end
  XHR.install(rt, doc, ctx, client, page)
  Fetch.install(rt, doc, ctx, client)
  return true
end

return WebJS
