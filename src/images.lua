-- Background image loader: bounded downloads, native/Lua decode, runtime-image cleanup.
local S = dofile('src/state.lua')
local Heap = dofile('src/heap.lua')
local Adblock = dofile('src/adblock.lua')
local URL = dofile('src/url.lua')
local Settings = dofile('src/settings.lua')
local NET = dofile('src/net.lua')
local Async = dofile('src/async.lua')
local Stream = dofile('src/stream.lua')
local Image = dofile('src/image.lua')
local BMPWrite = dofile('src/image/bmp_write.lua')
local RasterCache = dofile('src/image/raster_cache.lua')
local Lazy = dofile('src/lazy.lua')
local LOG = dofile('src/log.lua')

local Images = {}

Images.MAX_LOAD = 6
Images.MAX_BYTES = 1048576
Images.MAX_NATIVE_BYTES = 524288
Images.MAX_PIXELS = 262144
Images.ACCEPT = 'image/png,image/jpeg,image/bmp,image/svg+xml,image/gif,*/*;q=0.1'

local job, gen, counter = nil, 0, 0
local live = {}
local CACHE_MARGIN = 32768

local function cache_allows(reserve)
  local n = Heap.count(S.ctx)
  return n == nil or n + reserve <= Heap.MAX_BYTES + CACHE_MARGIN
end

local function ua_for(url)
  if Settings.desktop_for(S.settings, URL.host(url)) then
    return NET.DESKTOP_USER_AGENT
  end
  return NET.USER_AGENT
end

local function remove(name)
  if name then
    pcall(function()
      S.ctx.files:remove(name)
    end)
  end
end

local function invalidate()
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
end

local function read_file(name, size)
  local reader = Stream.reader(S.ctx, name)
  local parts, at = {}, 0
  while at < size do
    Async.checkpoint()
    local chunk = reader:read(math.min(Stream.CHUNK, size - at))
    if not chunk or chunk == '' then
      break
    end
    parts[#parts + 1] = chunk
    at = at + #chunk
  end
  return table.concat(parts)
end

local function decode_native(bytes, w, h)
  if not bytes then
    return nil
  end
  local ok, img = pcall(S.ctx.image.decode, S.ctx.image, bytes, { max_w = w or 480, max_h = h or 480 })
  return ok and img or nil
end

local function target_size(rec)
  local box = rec.box
  local w = box and tonumber(box.w) or 0
  local h = box and tonumber(box.h) or 0
  if w <= 0 then
    w = 480
  end
  if h <= 0 then
    h = 480
  end
  return math.min(480, math.ceil(w)), math.min(480, math.ceil(h))
end

local function svg_reserve(w, h, size)
  local pixels = math.max(0, tonumber(w) or 0) * math.max(0, tonumber(h) or 0)
  return (tonumber(size) or 0) + math.min(262144, 131072 + pixels * 4)
end

local function svg_bmp(source, w, h)
  local web = Lazy.web()
  local Svg = web and web.svg
  if not Svg or not Svg.decode_bmp then
    return nil
  end
  local bmp, iw, ih = Svg.decode_bmp(source, { max_w = w or 256, max_h = h or 256 })
  if not bmp or not iw or not ih then
    return nil
  end
  return bmp, iw, ih
end

local function decode_lua(src, fmt)
  local Codec = Lazy.codec()
  if not Codec then
    return nil
  end
  local open = Codec.open(src, { max_pixels = Images.MAX_PIXELS })
  if not open then
    return nil
  end
  local rows = {}
  local ok = open:run(function(row, y)
    Async.checkpoint()
    rows[y + 1] = row
    return true
  end)
  if not ok then
    return nil
  end
  local bmp = BMPWrite.gray(open.width, open.height, rows)
  LOG.debug('images', 'decoded ' .. tostring(fmt) .. ' ' .. open.width .. 'x' .. open.height)
  return bmp
end

local B64 = {}
do
  local chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  for i = 1, #chars do
    B64[chars:byte(i)] = i - 1
  end
end

local function decode_data_uri(uri)
  if type(uri) ~= 'string' or uri:sub(1, 5):lower() ~= 'data:' then
    return nil
  end
  local comma = uri:find(',', 6, true)
  if not comma then
    return nil
  end
  local meta = uri:sub(6, comma - 1):lower()
  local payload = uri:sub(comma + 1)
  if #payload > 262144 then
    return nil
  end
  if not meta:find(';base64', 1, true) then
    return (payload:gsub('%%(%x%x)', function(h)
      return string.char(tonumber(h, 16))
    end))
  end
  payload = payload:gsub('%s+', '')
  local ok, native = pcall(function()
    return S.ctx.base64:decode(payload)
  end)
  if ok and type(native) == 'string' then
    return native
  end
  local out, n = {}, 0
  local i, len = 1, #payload
  while i <= len do
    local a = B64[payload:byte(i) or 0]
    local b = B64[payload:byte(i + 1) or 0]
    local c = payload:sub(i + 2, i + 2) ~= '=' and B64[payload:byte(i + 2) or 0] or nil
    local d = payload:sub(i + 3, i + 3) ~= '=' and B64[payload:byte(i + 3) or 0] or nil
    if not a or not b then
      break
    end
    local v = a * 262144 + b * 4096 + (c or 0) * 64 + (d or 0)
    n = n + 1
    out[n] = string.char(math.floor(v / 65536) % 256)
    if c then
      n = n + 1
      out[n] = string.char(math.floor(v / 256) % 256)
    end
    if d then
      n = n + 1
      out[n] = string.char(v % 256)
    end
    i = i + 4
  end
  return table.concat(out)
end

local function fetch_image(rec, temp)
  if
    Adblock.enabled(S.settings)
    and Adblock.match(rec.url, { page_url = S.base or S.url, settings = S.settings })
  then
    LOG.debug('adblock', 'blocked image ' .. rec.url)
    return { [2] = 'blocked' }
  end
  local result
  Async.await(function(resolve)
    return NET.get(S.ctx, rec.url, {
      headers = { ['Accept'] = Images.ACCEPT },
      user_agent = ua_for(rec.url),
      user_agent_for = ua_for,
      save = { to = 'files', name = temp, keep = true, max_bytes = Images.MAX_BYTES },
      timeout_ms = 20000,
    }, function(body, err, headers, nbytes, status, final_url)
      result = { body, err, headers, nbytes, status, final_url }
      resolve(result)
    end)
  end)
  return result
end

local function release_live()
  for i = #live, 1, -1 do
    local img = live[i]
    live[i] = nil
    if img and img.release then
      pcall(img.release, img)
    end
  end
end

local function clear_records()
  local doc = S.doc
  if doc and doc.images then
    for _, rec in ipairs(doc.images) do
      rec.image = nil
    end
  end
end

function Images.cancel()
  gen = gen + 1
  if job then
    Async.cancel(job)
    job = nil
  end
  release_live()
  clear_records()
end

Images.release_memory = Images.cancel

function Images.stats()
  return { count = #live, max = Images.MAX_LOAD }
end

function Images.start()
  local doc = S.doc
  if not doc or not doc.images or #doc.images == 0 then
    return
  end
  local mygen = gen
  counter = counter + 1
  local temp = 'i' .. tostring(counter % 1000) .. '.tmp'
  local task = Async.spawn(function()
    Async.on_cancel(function()
      remove(temp)
    end)
    local loaded = 0
    local ok = true
    for _, rec in ipairs(doc.images) do
      if not ok or loaded >= Images.MAX_LOAD then
        break
      end
      if Async.cancelled() or mygen ~= gen then
        return
      end
      local img = nil
      local tw, th = target_size(rec)
      local cache_key = RasterCache.key(rec.url, tw, th)
      local cache_reserve = math.min(196608, 2048 + tw * th)
      local function cached_raster()
        if not cache_key or not cache_allows(cache_reserve) then
          return nil
        end
        local got_ok, cached = pcall(RasterCache.get, S.ctx, cache_key)
        if got_ok and cached then
          local decoded = decode_native(cached, tw, th)
          if decoded then
            LOG.debug('images', 'cache hit ' .. rec.url)
            return decoded
          end
          pcall(RasterCache.remove, S.ctx, cache_key)
        end
        return nil
      end
      if rec.url:sub(1, 5):lower() == 'data:' then
        img = cached_raster()
        if not img then
          local bytes = decode_data_uri(rec.url)
          if bytes then
            local fmt = Image.format(bytes)
            if fmt == 'svg' then
              if Heap.allows(S.ctx, svg_reserve(tw, th, #bytes)) then
                local bmp = svg_bmp(bytes, tw, th)
                if bmp then
                  if cache_key then
                    pcall(RasterCache.put, S.ctx, cache_key, bmp)
                  end
                  img = decode_native(bmp, tw, th)
                end
              else
                LOG.debug('images', 'skip heap svg ' .. #bytes .. ' ' .. rec.url)
              end
            else
              img = decode_native(bytes, tw, th)
            end
          end
        end
      else
        img = cached_raster()
      end
      if not img and rec.url:sub(1, 5):lower() ~= 'data:' then
        local res = fetch_image(rec, temp)
        if Async.cancelled() or mygen ~= gen then
          remove(temp)
          return
        end
        local err = res and res[2]
        if not err then
          local files = S.ctx.files
          local size = 0
          pcall(function()
            size = tonumber(files:size(temp) or 0)
          end)
          if size > 0 then
            local head = files:read(temp, 0, Image.SNIFF_BYTES or 16384) or ''
            local fmt = Image.format(head)
            if (fmt == 'jpeg' or fmt == 'png' or fmt == 'bmp') and size <= Images.MAX_NATIVE_BYTES then
              if Heap.allows(S.ctx, size + 65536) then
                img = decode_native(read_file(temp, size), tw, th)
              else
                LOG.debug('images', 'skip heap ' .. fmt .. ' ' .. size .. ' ' .. rec.url)
              end
            elseif fmt == 'svg' and size <= 262144 then
              if Heap.allows(S.ctx, svg_reserve(tw, th, size)) then
                local bmp = svg_bmp(read_file(temp, size), tw, th)
                if bmp then
                  if cache_key then
                    pcall(RasterCache.put, S.ctx, cache_key, bmp)
                  end
                  img = decode_native(bmp, tw, th)
                end
              else
                LOG.debug('images', 'skip heap ' .. fmt .. ' ' .. size .. ' ' .. rec.url)
              end
            elseif fmt == 'webp' or fmt == 'gif' then
              if Heap.allows(S.ctx, 262144) then
                local src = Stream.bytes(S.ctx, temp)
                local bytes = decode_lua(src, fmt)
                if bytes then
                  img = decode_native(bytes, tw, th)
                end
              else
                LOG.debug('images', 'skip heap ' .. fmt .. ' ' .. size .. ' ' .. rec.url)
              end
            elseif fmt then
              LOG.debug('images', 'skip large ' .. fmt .. ' ' .. size .. ' ' .. rec.url)
            end
          end
        end
      end
      if Async.cancelled() or mygen ~= gen then
        if img and img.release then
          pcall(img.release, img)
        end
        remove(temp)
        return
      end
      rec.loading = false
      if img then
        rec.image = img
        rec.failed = false
        live[#live + 1] = img
        loaded = loaded + 1
        LOG.debug('images', 'ready ' .. rec.url)
      else
        rec.failed = true
      end
      invalidate()
      remove(temp)
      Async.checkpoint()
    end
    remove(temp)
    if mygen == gen then
      for _, rec in ipairs(doc.images) do
        if rec.loading then
          rec.loading = false
          rec.failed = true
        end
      end
      job = nil
      LOG.debug('images', 'batch done ' .. tostring(loaded) .. ' loaded')
      LOG.flush()
      invalidate()
    end
  end, {
    on_error = function(err)
      LOG.warn('images', 'task error ' .. tostring(err))
      LOG.flush()
      remove(temp)
      if mygen == gen then
        job = nil
      end
    end,
  })
  if not task.done then
    job = task
  end
end

return Images
