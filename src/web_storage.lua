local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')

local Storage = {}

Storage.QUOTA = 65536
Storage.MAX_KEY = 256
Storage.MAX_VALUE = 65536
Storage.MAX_ITEMS = 256
Storage.MAX_FILE = 131072
Storage.MAX_ORIGINS = 8

local states = setmetatable({}, { __mode = 'k' })
local fallback_ctx = {}

local function state_for(ctx)
  if type(ctx) ~= 'table' then
    ctx = fallback_ctx
  end
  local state = states[ctx]
  if not state then
    state = { local_data = {}, loaded = {}, session = {}, order = {} }
    states[ctx] = state
  end
  return state
end

local function new_bucket()
  return { map = {}, order = {}, used = 0 }
end

local function touch(state, origin)
  local order = state.order
  for i = #order, 1, -1 do
    if order[i] == origin then
      table.remove(order, i)
    end
  end
  order[#order + 1] = origin
  while #order > Storage.MAX_ORIGINS do
    local old = table.remove(order, 1)
    state.local_data[old], state.loaded[old], state.session[old] = nil, nil, nil
  end
end

function Storage.origin(url)
  local origin = tostring(url or ''):match('^(%a[%w+.-]*://[^/?#]+)')
  if not origin then
    return ''
  end
  return origin:lower()
end

local function file_name(origin)
  local safe = origin:gsub('[^%w]', '_')
  if #safe > 48 then
    safe = safe:sub(1, 48)
  end
  return 'ls_' .. safe .. '_' .. Codec.hash(origin) .. '.dat'
end

local function put_raw(bucket, key, value)
  local old = bucket.map[key]
  local used = bucket.used
  if old ~= nil then
    used = used - #old
  else
    if #bucket.order >= Storage.MAX_ITEMS then
      return false
    end
    bucket.order[#bucket.order + 1] = key
    used = used + #key
  end
  used = used + #value
  if used > Storage.QUOTA then
    return false
  end
  bucket.map[key] = value
  bucket.used = used
  return true
end

local function decode_into(bucket, text)
  local pos = 1
  while pos <= #text do
    local a, b, klen, vlen = text:find('(%d+):(%d+):', pos)
    if not a or a ~= pos then
      break
    end
    klen, vlen = tonumber(klen), tonumber(vlen)
    if not klen or not vlen or klen > Storage.MAX_KEY or vlen > Storage.MAX_VALUE then
      break
    end
    local key_at = b + 1
    local val_at = key_at + klen
    if val_at + vlen - 1 > #text then
      break
    end
    local key = text:sub(key_at, val_at - 1)
    local value = text:sub(val_at, val_at + vlen - 1)
    put_raw(bucket, key, value)
    pos = val_at + vlen
  end
end

local function encode_bucket(bucket)
  local parts = {}
  for i = 1, #bucket.order do
    local key = bucket.order[i]
    local value = bucket.map[key]
    if value ~= nil then
      parts[#parts + 1] = tostring(#key) .. ':' .. tostring(#value) .. ':' .. key .. value
    end
  end
  return table.concat(parts)
end

local function persist(ctx, origin, bucket)
  if not (ctx and ctx.files) or origin == '' then
    return true
  end
  local name = file_name(origin)
  if #bucket.order == 0 then
    Files.remove(ctx, name)
    return true
  end
  local ok = Files.write(ctx, name, encode_bucket(bucket), Storage.MAX_FILE)
  return ok == true
end

local function local_bucket(ctx, state, origin)
  local bucket = state.local_data[origin]
  if bucket then
    return bucket
  end
  bucket = new_bucket()
  state.local_data[origin] = bucket
  if not state.loaded[origin] then
    state.loaded[origin] = true
    if ctx and ctx.files and origin ~= '' then
      local text = Files.read(ctx, file_name(origin), Storage.MAX_FILE)
      if type(text) == 'string' then
        decode_into(bucket, text)
      end
    end
  end
  return bucket
end

local function session_bucket(state, origin)
  local bucket = state.session[origin]
  if not bucket then
    bucket = new_bucket()
    state.session[origin] = bucket
  end
  return bucket
end

local function bucket_for(ctx, kind, origin)
  local state = state_for(ctx)
  local bucket = kind == 'session' and session_bucket(state, origin) or local_bucket(ctx, state, origin)
  touch(state, origin)
  return bucket
end

function Storage.get(ctx, kind, origin, key)
  local bucket = bucket_for(ctx, kind or 'local', origin or '')
  return bucket.map[key]
end

function Storage.length(ctx, kind, origin)
  local bucket = bucket_for(ctx, kind or 'local', origin or '')
  return #bucket.order
end

function Storage.key(ctx, kind, origin, index)
  local bucket = bucket_for(ctx, kind or 'local', origin or '')
  index = tonumber(index) or 0
  if index < 0 or index ~= math.floor(index) then
    return nil
  end
  return bucket.order[index + 1]
end

function Storage.set(ctx, kind, origin, key, value)
  kind, origin = kind or 'local', origin or ''
  if type(key) ~= 'string' or type(value) ~= 'string' then
    return nil, 'type'
  end
  if #key > Storage.MAX_KEY then
    return nil, 'key_too_long'
  end
  if #value > Storage.MAX_VALUE then
    return nil, 'value_too_long'
  end
  local bucket = bucket_for(ctx, kind, origin)
  local old = bucket.map[key]
  local used = bucket.used
  if old ~= nil then
    used = used - #old
  else
    if #bucket.order >= Storage.MAX_ITEMS then
      return nil, 'quota'
    end
    used = used + #key
  end
  if used + #value > Storage.QUOTA then
    return nil, 'quota'
  end
  if old == nil then
    bucket.order[#bucket.order + 1] = key
  end
  bucket.map[key] = value
  bucket.used = used + #value
  if kind == 'local' then
    persist(ctx, origin, bucket)
  end
  return true
end

function Storage.remove(ctx, kind, origin, key)
  kind, origin = kind or 'local', origin or ''
  local bucket = bucket_for(ctx, kind, origin)
  local old = bucket.map[key]
  if old == nil then
    return false
  end
  bucket.map[key] = nil
  bucket.used = bucket.used - #key - #old
  for i = 1, #bucket.order do
    if bucket.order[i] == key then
      table.remove(bucket.order, i)
      break
    end
  end
  if kind == 'local' then
    persist(ctx, origin, bucket)
  end
  return true
end

function Storage.clear(ctx, kind, origin)
  kind, origin = kind or 'local', origin or ''
  local state = state_for(ctx)
  local bucket
  if kind == 'session' then
    bucket = new_bucket()
    state.session[origin] = bucket
  else
    bucket = new_bucket()
    state.local_data[origin] = bucket
    state.loaded[origin] = true
    persist(ctx, origin, bucket)
  end
  touch(state, origin)
  return true
end

return Storage
