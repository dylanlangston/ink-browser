local function log(line)
  pcall(function()
    ctx.files:append('probe.log', line .. '\n')
  end)
end

local function extend()
  pcall(function()
    ctx.budget:extend()
  end)
end

local function now_ms()
  return ctx.clock:millis()
end

local function timed(label, reps, fn)
  local t0 = now_ms()
  for i = 1, reps do
    fn(i)
  end
  local dt = now_ms() - t0
  log(string.format('%s reps=%d ms=%d', label, reps, dt))
  return dt
end

local SIZES = { 4096, 8192, 16384, 32768, 65536, 131072, 262144 }
local RD_SIZES = { 4096, 8192, 16384, 32768, 65536 }

local function run_probe()
  pcall(function()
    ctx.files:write('probe.log', 'probe start\n')
  end)
  log('clock_ms=' .. tostring(now_ms()))
  local gc0 = nil
  pcall(function()
    gc0 = ctx.gc:count()
  end)
  log('gc_before=' .. tostring(gc0))

  local payload = string.rep('W', 262144)
  for _, size in ipairs(SIZES) do
    local reps = math.max(2, math.floor(524288 / size))
    local data = payload:sub(1, size)
    pcall(function()
      ctx.files:write('probe_w.bin', data)
    end)
    extend()
    timed('write size=' .. size, reps, function()
      local ok = ctx.files:write('probe_w.bin', data)
      if not ok then
        error('write failed')
      end
    end)
  end
  pcall(function()
    ctx.files:remove('probe_w.bin')
  end)

  local read_data = string.rep('R', 262144)
  pcall(function()
    ctx.files:write('probe_r.bin', read_data)
    ctx.files:append('probe_r.bin', read_data)
  end)
  for _, size in ipairs(RD_SIZES) do
    local reps = math.floor(524288 / size)
    extend()
    local dt = timed('read size=' .. size, reps, function()
      local data = ctx.files:read('probe_r.bin', 0, size)
      if type(data) ~= 'string' or #data ~= size then
        error('read failed')
      end
    end)
    log(string.format('read_result size=%d bytes=%d ms=%d', size, reps * size, dt))
  end
  for _, size in ipairs(RD_SIZES) do
    extend()
    local t0 = now_ms()
    local at, total, calls = 0, 524288, 0
    while at < total do
      local want = math.min(size, total - at)
      local data = ctx.files:read('probe_r.bin', at, want)
      if type(data) ~= 'string' or #data ~= want then
        error('stream read failed at ' .. tostring(at))
      end
      at = at + #data
      calls = calls + 1
    end
    local dt = now_ms() - t0
    log(string.format('stream size=%d bytes=%d calls=%d ms=%d', size, total, calls, dt))
  end
  pcall(function()
    ctx.files:remove('probe_r.bin')
  end)

  local chunk32 = string.rep('A', 32768)
  for _, size in ipairs({ 4096, 8192, 16384, 32768, 65536 }) do
    local chunk = string.rep('B', size)
    pcall(function()
      ctx.files:write('probe_a.bin', '')
    end)
    local reps = math.floor(524288 / size)
    extend()
    local t0 = now_ms()
    for i = 1, reps do
      local ok = ctx.files:append('probe_a.bin', chunk)
      if ok == false or ok == nil then
        error('append failed')
      end
    end
    local dt = now_ms() - t0
    log(string.format('append size=%d reps=%d bytes=%d ms=%d', size, reps, reps * size, dt))
  end
  pcall(function()
    ctx.files:remove('probe_a.bin')
  end)

  local growing = ''
  local steps = 8
  extend()
  local t0 = now_ms()
  local written = 0
  for i = 1, steps do
    growing = growing .. chunk32
    local ok = ctx.files:write('probe_g.bin', growing)
    if not ok then
      error('rewrite failed')
    end
    written = written + #growing
  end
  local rewrite_ms = now_ms() - t0
  log(string.format('rewrite steps=%d chunk=%d bytes=%d ms=%d', steps, #chunk32, written, rewrite_ms))
  pcall(function()
    ctx.files:remove('probe_g.bin')
  end)

  pcall(function()
    ctx.files:write('probe_d.bin', string.rep('D', 131072))
  end)
  extend()
  local tdel = now_ms()
  pcall(function()
    ctx.files:remove('probe_d.bin')
  end)
  log(string.format('remove bytes=131072 ms=%d', now_ms() - tdel))

  for _, entry in ipairs({
    { 'p4k.txt', 4096 },
    { 'p16k.txt', 16384 },
    { 'p64k.txt', 65536 },
    { 'p128k.txt', 131072 },
  }) do
    local name = entry[1]
    local size = ctx.package:size(name)
    local reps = math.max(4, math.floor(524288 / math.max(1, size)))
    extend()
    local dt = timed('package name=' .. name .. ' size=' .. tostring(size), reps, function()
      local data = ctx.package:read(name)
      if type(data) ~= 'string' then
        error('package read failed')
      end
    end)
    log(string.format('package_result name=%s size=%s reps=%d bytes=%d ms=%d', name, tostring(size), reps, reps * size, dt))
  end

  local hash_blob = string.rep('H', 65536)
  extend()
  timed('sha256 size=65536', 8, function()
    local digest = ctx.hash:sha256(hash_blob)
    if type(digest) ~= 'string' or #digest ~= 32 then
      error('sha256 failed')
    end
  end)
  extend()
  timed('crc32 size=65536', 8, function()
    local n = ctx.hash:crc32(hash_blob)
    if type(n) ~= 'number' then
      error('crc32 failed')
    end
  end)
  local b64_text = ctx.base64:encode(hash_blob)
  log(string.format('base64 encoded_len=%d', #b64_text))
  extend()
  timed('base64_encode size=65536', 8, function()
    ctx.base64:encode(hash_blob)
  end)
  extend()
  timed('base64_decode size=87384', 8, function()
    local out = ctx.base64:decode(b64_text)
    if type(out) ~= 'string' or #out ~= 65536 then
      error('base64 decode failed')
    end
  end)
  local zlib_ok, zblob = pcall(function()
    return ctx.base64:decode(ctx.files:read('probe_z.b64', 0, 65536))
  end)
  if zlib_ok and type(zblob) == 'string' then
    extend()
    timed('zlib_decompress size=' .. #zblob, 8, function()
      local out = ctx.zlib:decompress(zblob)
      if type(out) ~= 'string' then
        error('zlib failed')
      end
    end)
  else
    log('zlib_skipped')
  end
  local gc1 = nil
  pcall(function()
    gc1 = ctx.gc:count()
  end)
  log('gc_after=' .. tostring(gc1))
  log('probe done')
end

function on_load(h)
  ctx = h
  local ok, err = pcall(run_probe)
  if not ok then
    log('probe_error=' .. tostring(err))
  end
end

function on_draw(ctx, g)
  g:clear(0)
  g:text(20, 40, 'probe done', {})
end
