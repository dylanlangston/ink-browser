if package and package.loaded and package.loaded['src/js/values.lua'] then
  return package.loaded['src/js/values.lua']
end

-- JavaScript value model, conversions, operators and object helpers.
local V = {}
local raise = error

local UNDEF, NULL, NOTFOUND = {}, {}, {}
V.UNDEF, V.NULL, V.NOTFOUND = UNDEF, NULL, NOTFOUND
V.INF = math.huge
V.NAN = math.huge - math.huge

function V.is_object(v)
  return type(v) == 'table' and v.__js_obj == true
end

function V.is_function(v)
  return V.is_object(v) and v.class == 'Function'
end

function V.new_object(rt, proto, class)
  if proto == nil then
    proto = rt.Object_proto
  end
  return {
    __js_obj = true,
    props = {},
    order = {},
    proto = proto or nil,
    class = class or 'Object',
    extensible = true,
  }
end

function V.native(rt, fn, name, length)
  local f = V.new_object(rt, rt.Function_proto or rt.Object_proto, 'Function')
  f.native = fn
  f.props.name = name or ''
  f.props.length = length or 0
  f.order = { 'name', 'length' }
  return f
end

function V.new_function(rt, chunk, env)
  local f = V.new_object(rt, rt.Function_proto, 'Function')
  f.chunk = chunk
  f.closure_env = env
  f.is_arrow = chunk.is_arrow == true
  f.is_class = chunk.is_class == true
  f.is_async = chunk.is_async == true
  f.props.name = chunk.name or ''
  f.props.length = chunk.length or #(chunk.params or {})
  f.order = { 'name', 'length' }
  local proto = V.new_object(rt, rt.Object_proto, 'Object')
  proto.props.constructor = f
  proto.order = { 'constructor' }
  f.props.prototype = proto
  f.order[#f.order + 1] = 'prototype'
  return f
end

function V.new_host(rt, class, data, get, set)
  local obj = V.new_object(rt, rt.Object_proto, class)
  obj.props = {}
  obj.host = { data = data, get = get, set = set }
  return obj
end

function V.num_to_string(n)
  if n ~= n then
    return 'NaN'
  elseif n == V.INF then
    return 'Infinity'
  elseif n == -V.INF then
    return '-Infinity'
  elseif n == 0 then
    return '0'
  end
  if n == math.floor(n) and math.abs(n) < 1e15 then
    return string.format('%d', n)
  end
  local s = string.format('%.14g', n)
  return s
end

local function set_own(obj, key, val)
  local props = obj.props
  if props[key] == nil then
    obj.order[#obj.order + 1] = key
  end
  props[key] = val
end

local function array_index(key)
  if key == 'length' then
    return nil
  end
  if key:match('^%d+$') then
    local n = tonumber(key)
    if n and n >= 0 and n < 4294967295 then
      return n
    end
  end
  return nil
end

function V.new_array(rt, items)
  local arr = V.new_object(rt, rt.Array_proto, 'Array')
  arr.array_len = 0
  if items then
    for i = 1, #items do
      local key = tostring(i - 1)
      arr.props[key] = items[i]
      arr.order[#arr.order + 1] = key
    end
    arr.array_len = #items
  end
  return arr
end

local function array_set(arr, idx, val)
  local key = tostring(idx)
  if arr.props[key] == nil then
    arr.order[#arr.order + 1] = key
  end
  arr.props[key] = val
  if idx + 1 > arr.array_len then
    arr.array_len = idx + 1
  end
end

V.array_push = function(arr, val)
  array_set(arr, arr.array_len, val)
end

V.to_key = function(rt, key)
  local t = type(key)
  if t == 'string' then
    return key
  elseif t == 'number' then
    return V.num_to_string(key)
  elseif t == 'boolean' then
    return key and 'true' or 'false'
  elseif key == NULL then
    return 'null'
  elseif key == UNDEF then
    return 'undefined'
  elseif type(key) == 'table' and key.__js_symbol then
    return key.key
  elseif V.is_object(key) then
    return V.to_string(rt, key)
  end
  return tostring(key)
end

function V.to_string(rt, v)
  local t = type(v)
  if t == 'string' then
    return v
  elseif t == 'number' then
    return V.num_to_string(v)
  elseif t == 'boolean' then
    return v and 'true' or 'false'
  elseif v == UNDEF then
    return 'undefined'
  elseif v == NULL then
    return 'null'
  elseif type(v) == 'table' and v.__js_symbol then
    return 'Symbol(' .. tostring(v.description or '') .. ')'
  end
  if V.is_object(v) then
    if v.host and v.host.to_string then
      local ok, s = pcall(v.host.to_string, v.host.data)
      if ok then
        return tostring(s)
      end
    end
    if v.class == 'Array' then
      local parts = {}
      for i = 0, (v.array_len or 0) - 1 do
        local item = v.props[tostring(i)]
        if item ~= UNDEF and item ~= NULL then
          parts[#parts + 1] = V.to_string(rt, item)
        end
      end
      return table.concat(parts, ',')
    end
    if v.class == 'Function' then
      return 'function ' .. tostring(v.props.name or '') .. '() { [native code] }'
    end
    if v.class == 'Error' then
      local name = rawget(v.props, 'name') or 'Error'
      local msg = rawget(v.props, 'message')
      if msg == nil or msg == '' then
        return V.to_string(rt, name)
      end
      return V.to_string(rt, name) .. ': ' .. V.to_string(rt, msg)
    end
    local okfn, fn = pcall(V.get, rt, v, 'toString')
    if okfn and V.is_function(fn) and rt.invoke then
      local ok, res = pcall(rt.invoke, fn, v, {})
      if ok and not V.is_object(res) then
        return V.to_string(rt, res)
      end
    end
    return '[object ' .. tostring(v.class or 'Object') .. ']'
  end
  return tostring(v)
end

function V.to_primitive(rt, v, hint)
  if not V.is_object(v) then
    return v
  end
  if v.host and v.host.to_primitive then
    local ok, p = pcall(v.host.to_primitive, v.host.data, hint)
    if ok and not V.is_object(p) then
      return p
    end
  end
  if rt.invoke then
    local order = hint == 'string' and { 'toString', 'valueOf' } or { 'valueOf', 'toString' }
    for _, name in ipairs(order) do
      local fn = V.get(rt, v, name)
      if V.is_function(fn) then
        local ok, res = pcall(rt.invoke, fn, v, {})
        if ok and not V.is_object(res) then
          return res
        end
      end
    end
  end
  if v.class == 'Array' then
    return V.to_string(rt, v)
  end
  return '[object ' .. tostring(v.class or 'Object') .. ']'
end

function V.to_number(rt, v)
  local t = type(v)
  if t == 'number' then
    return v
  elseif t == 'boolean' then
    return v and 1 or 0
  elseif t == 'string' then
    local s = v:match('^%s*(.-)%s*$')
    if s == '' then
      return 0
    end
    if s:match('^[+-]?0[xX]%x+$') then
      local sign = s:sub(1, 1) == '-' and -1 or 1
      local body = s:gsub('^[+-]?0[xX]', '')
      return sign * (tonumber(body, 16) or 0)
    end
    if s == 'Infinity' or s == '+Infinity' then
      return V.INF
    elseif s == '-Infinity' then
      return -V.INF
    end
    local n = tonumber(s)
    if n == nil then
      return V.NAN
    end
    return n
  elseif v == NULL then
    return 0
  elseif v == UNDEF then
    return V.NAN
  elseif V.is_object(v) then
    local p = V.to_primitive(rt, v, 'number')
    if p == v then
      return V.NAN
    end
    return V.to_number(rt, p)
  end
  return V.NAN
end

function V.truthy(v)
  if v == nil or v == UNDEF or v == NULL or v == false then
    return false
  elseif type(v) == 'number' then
    return v ~= 0 and v == v
  elseif type(v) == 'string' then
    return #v > 0
  end
  return true
end

function V.typeof(v)
  local t = type(v)
  if v == UNDEF or v == nil then
    return 'undefined'
  elseif v == NULL then
    return 'object'
  elseif t == 'table' and v.__js_symbol then
    return 'symbol'
  elseif t == 'boolean' then
    return 'boolean'
  elseif t == 'number' then
    return 'number'
  elseif t == 'string' then
    return 'string'
  elseif V.is_object(v) then
    return v.class == 'Function' and 'function' or 'object'
  end
  return 'object'
end

function V.strict_eq(a, b)
  if a == b then
    return not (type(a) == 'number' and a ~= a)
  end
  return false
end

local function is_primitive(v)
  return not V.is_object(v)
end

function V.equals(rt, a, b, depth)
  depth = depth or 0
  if depth > 8 then
    return false
  end
  if a == b then
    return not (type(a) == 'number' and a ~= a)
  end
  if type(a) == 'number' and type(b) == 'number' then
    return false
  end
  if (a == NULL or a == UNDEF) and (b == NULL or b == UNDEF) then
    return true
  end
  if type(a) == 'boolean' then
    return V.equals(rt, a and 1 or 0, b, depth + 1)
  end
  if type(b) == 'boolean' then
    return V.equals(rt, a, b and 1 or 0, depth + 1)
  end
  local ta, tb = type(a), type(b)
  if ta == 'string' and tb == 'number' then
    return V.equals(rt, V.to_number(rt, a), b, depth + 1)
  end
  if ta == 'number' and tb == 'string' then
    return V.equals(rt, a, V.to_number(rt, b), depth + 1)
  end
  if ta == 'table' and is_primitive(b) and V.is_object(a) then
    return V.equals(rt, V.to_primitive(rt, a, 'number'), b, depth + 1)
  end
  if tb == 'table' and is_primitive(a) and V.is_object(b) then
    return V.equals(rt, a, V.to_primitive(rt, b, 'number'), depth + 1)
  end
  return false
end

function V.get(rt, obj, key, receiver)
  if obj == NULL or obj == UNDEF then
    V.throw(rt, V.type_error(rt, 'Cannot read properties of ' .. V.to_string(rt, obj)))
  end
  local root_global = obj == rt.global
  local t = type(obj)
  if t == 'string' then
    key = V.to_key(rt, key)
    if key == 'length' then
      return #obj
    end
    local n = tonumber(key)
    if n and n >= 0 and n == math.floor(n) then
      local at = utf8.offset(obj, n + 1)
      if at then
        local next_at = utf8.offset(obj, n + 2)
        return obj:sub(at, (next_at or (#obj + 1)) - 1)
      end
      return UNDEF
    end
    obj = rt.String_proto
  elseif t == 'number' then
    obj = rt.Number_proto
  elseif t == 'boolean' then
    obj = rt.Boolean_proto
  elseif t == 'table' and obj.__js_symbol then
    obj = rt.Symbol_proto or rt.Object_proto
  elseif not V.is_object(obj) then
    return UNDEF
  end
  key = V.to_key(rt, key)
  if obj.host and obj.host.get then
    local ok, val = pcall(obj.host.get, obj.host.data, key)
    if not ok then
      V.throw(rt, V.error_from(rt, val))
    end
    if val ~= NOTFOUND then
      return val
    end
  end
  if obj.class == 'Array' and key == 'length' then
    return obj.array_len or 0
  end
  receiver = receiver or obj
  local seen = 0
  local cur = obj
  while cur and seen < 32 do
    if cur.getters and rawget(cur.getters, key) ~= nil then
      local getter = cur.getters[key]
      if rt.invoke then
        return rt.invoke(getter, receiver, {})
      end
    end
    if cur.props and rawget(cur.props, key) ~= nil then
      return cur.props[key]
    end
    cur = cur.proto
    seen = seen + 1
  end
  if root_global and rt.lazy_global then
    local value = rt.lazy_global(key)
    if value ~= nil then
      return value
    end
  end
  return UNDEF
end

function V.set(rt, obj, key, val)
  if
    obj == NULL
    or obj == UNDEF
    or type(obj) == 'string'
    or type(obj) == 'number'
    or type(obj) == 'boolean'
  then
    return val
  end
  if not V.is_object(obj) then
    return val
  end
  key = V.to_key(rt, key)
  if obj.host and obj.host.set then
    local ok, handled = pcall(obj.host.set, obj.host.data, key, val)
    if not ok then
      V.throw(rt, V.error_from(rt, handled))
    end
    if handled then
      return val
    end
  end
  local cur = obj
  local seen = 0
  while cur and seen < 32 do
    if cur.setters and rawget(cur.setters, key) ~= nil then
      local setter = cur.setters[key]
      if rt.invoke then
        rt.invoke(setter, obj, { val })
        return val
      end
    elseif cur.getters and rawget(cur.getters, key) ~= nil then
      return val
    end
    cur = cur.proto
    seen = seen + 1
  end
  if obj.class == 'Array' then
    if key == 'length' then
      local n = math.max(0, math.floor(V.to_number(rt, val)))
      for i = n, (obj.array_len or 0) - 1 do
        local k = tostring(i)
        if obj.props[k] ~= nil then
          obj.props[k] = nil
          for j, ok_key in ipairs(obj.order) do
            if ok_key == k then
              table.remove(obj.order, j)
              break
            end
          end
        end
      end
      obj.array_len = n
      return val
    end
    local idx = array_index(key)
    if idx and idx < (obj.array_len or 0) then
      if obj.props[key] == nil then
        obj.order[#obj.order + 1] = key
      end
      obj.props[key] = val
      return val
    elseif idx then
      array_set(obj, idx, val)
      return val
    end
  end
  if obj.extensible ~= false and rawget(obj.props, key) == nil then
    obj.order[#obj.order + 1] = key
  end
  obj.props[key] = val
  return val
end

function V.del(rt, obj, key)
  if not V.is_object(obj) then
    return true
  end
  key = V.to_key(rt, key)
  if obj.host and obj.host.del then
    local ok, handled = pcall(obj.host.del, obj.host.data, key)
    if ok and handled then
      return true
    end
  end
  if rawget(obj.props, key) ~= nil then
    obj.props[key] = nil
    for i, k in ipairs(obj.order) do
      if k == key then
        table.remove(obj.order, i)
        break
      end
    end
  end
  return true
end

function V.keys(rt, obj)
  local out = {}
  if V.is_object(obj) then
    for _, k in ipairs(obj.order) do
      if rawget(obj.props, k) ~= nil then
        out[#out + 1] = k
      end
    end
  elseif type(obj) == 'string' then
    for i = 0, #obj - 1 do
      out[#out + 1] = tostring(i)
    end
  end
  return out
end

function V.values(rt, obj)
  local out = {}
  for _, k in ipairs(V.keys(rt, obj)) do
    out[#out + 1] = V.get(rt, obj, k)
  end
  return out
end

function V.has_own(obj, key)
  if not V.is_object(obj) then
    return false
  end
  return rawget(obj.props, key) ~= nil
    or (obj.getters and rawget(obj.getters, key) ~= nil)
    or (obj.setters and rawget(obj.setters, key) ~= nil)
end

function V.iter_values(rt, obj, max)
  max = max or 4096
  local out = {}
  if type(obj) == 'string' then
    local pos = 1
    while pos <= #obj and #out < max do
      local at = utf8.offset(obj, 2, pos)
      out[#out + 1] = obj:sub(pos, (at or (#obj + 1)) - 1)
      pos = at or (#obj + 1)
    end
    return out
  end
  if type(obj) ~= 'table' then
    return out
  end
  if obj._iter_list then
    local list = obj._iter_list
    local pos = obj._iter_pos or 1
    for i = pos, #list do
      if #out >= max then
        break
      end
      out[#out + 1] = list[i]
    end
    obj._iter_pos = #list + 1
    return out
  end
  if obj._map_entries then
    for i = 1, #obj._map_entries do
      if #out >= max then
        break
      end
      local e = obj._map_entries[i]
      out[#out + 1] = V.new_array(rt, { e[1], e[2] })
    end
    return out
  end
  if obj._set_entries then
    for i = 1, #obj._set_entries do
      if #out >= max then
        break
      end
      out[#out + 1] = obj._set_entries[i]
    end
    return out
  end
  if obj._search_pairs then
    for i = 1, #obj._search_pairs do
      if #out >= max then
        break
      end
      local p = obj._search_pairs[i]
      out[#out + 1] = V.new_array(rt, { p[1], p[2] })
    end
    return out
  end
  if V.is_object(obj) then
    local n = V.get(rt, obj, 'length')
    if type(n) == 'number' and n == n and n >= 0 then
      n = math.min(math.floor(n), max)
      for i = 0, n - 1 do
        out[#out + 1] = V.get(rt, obj, i)
      end
      return out
    end
  end
  local vals = V.values(rt, obj)
  for i = 1, math.min(#vals, max) do
    out[#out + 1] = vals[i]
  end
  return out
end

function V.make_error(rt, name, message)
  local proto = rt and rt.Error_protos and (rt.Error_protos[name] or rt.Error_protos.Error) or nil
  local err = V.new_object(rt, proto, 'Error')
  err.props.name = name or 'Error'
  err.props.message = message or ''
  err.order[#err.order + 1] = 'message'
  return err
end

function V.throw(rt, value)
  raise({ __js_error = true, value = value }, 0)
end

function V.error_from(rt, err)
  if type(err) == 'table' and err.__js_error then
    return err.value
  end
  return V.make_error(rt, 'Error', tostring(err))
end

function V.type_error(rt, msg)
  return V.make_error(rt, 'TypeError', msg)
end

function V.range_error(rt, msg)
  return V.make_error(rt, 'RangeError', msg)
end

function V.reference_error(rt, msg)
  return V.make_error(rt, 'ReferenceError', msg)
end

V.to_uint32 = function(n)
  n = V.to_number(nil, n)
  if n ~= n or n == 0 or n == V.INF or n == -V.INF then
    return 0
  end
  n = n % 4294967296
  if n < 0 then
    n = n + 4294967296
  end
  return math.floor(n)
end

V.to_int32 = function(n)
  local u = V.to_uint32(n)
  if u >= 2147483648 then
    return u - 4294967296
  end
  return u
end

local function bit16(a, b, op)
  local bit, res = 1, 0
  for _ = 1, 16 do
    local ai, bi = a % 2, b % 2
    if op(ai, bi) then
      res = res + bit
    end
    a, b, bit = math.floor(a / 2), math.floor(b / 2), bit * 2
  end
  return res
end

local function bit32(a, b, op)
  local alo, blo = a % 65536, b % 65536
  local ahi, bhi = math.floor(a / 65536) % 65536, math.floor(b / 65536) % 65536
  return bit16(alo, blo, op) + bit16(ahi, bhi, op) * 65536
end

V.band = function(a, b)
  return V.to_int32(bit32(V.to_uint32(a), V.to_uint32(b), function(x, y)
    return x >= 1 and y >= 1
  end))
end
V.bor = function(a, b)
  return V.to_int32(bit32(V.to_uint32(a), V.to_uint32(b), function(x, y)
    return x >= 1 or y >= 1
  end))
end
V.bxor = function(a, b)
  return V.to_int32(bit32(V.to_uint32(a), V.to_uint32(b), function(x, y)
    return (x >= 1) ~= (y >= 1)
  end))
end

V.relational = function(rt, a, b, op)
  local pa = V.to_primitive(rt, a, 'number')
  local pb = V.to_primitive(rt, b, 'number')
  if type(pa) == 'string' and type(pb) == 'string' then
    if op == 'lt' then
      return pa < pb
    elseif op == 'le' then
      return pa <= pb
    elseif op == 'gt' then
      return pa > pb
    end
    return pa >= pb
  end
  local na, nb = V.to_number(rt, pa), V.to_number(rt, pb)
  if na ~= na or nb ~= nb then
    return false
  end
  if op == 'lt' then
    return na < nb
  elseif op == 'le' then
    return na <= nb
  elseif op == 'gt' then
    return na > nb
  end
  return na >= nb
end

V.add = function(rt, a, b)
  local pa = V.to_primitive(rt, a, 'number')
  local pb = V.to_primitive(rt, b, 'number')
  if type(pa) == 'string' or type(pb) == 'string' then
    return V.to_string(rt, pa) .. V.to_string(rt, pb)
  end
  return V.to_number(rt, pa) + V.to_number(rt, pb)
end

if package and package.loaded then
  package.loaded['src/js/values.lua'] = V
end

return V
