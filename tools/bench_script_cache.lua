local Compiler = dofile('src/js/compiler.lua')
local VM = dofile('src/js/vm.lua')
local Bytecode = dofile('src/js/bytecode.lua')
local Cache = dofile('src/js/bytecode_cache.lua')

local function read_file(path)
  local f = io.open(path, 'rb')
  if not f then
    return ''
  end
  local data = f:read('a') or ''
  f:close()
  return data
end

local function extract_scripts(path)
  local html = read_file(path)
  local out = {}
  for body in html:gmatch('<[Ss][Cc][Rr][Ii][Pp][Tt][^>]*>(.-)</[Ss][Cc][Rr][Ii][Pp][Tt]>') do
    if body:match('%S') then
      out[#out + 1] = body
    end
  end
  return out
end

local function synthetic_source(n)
  local out = {}
  for i = 1, n do
    out[#out + 1] =
      string.format('function f%d(x){var s=0; for(var j=0;j<8;j++){s=s+x*j+%d;} return s;}', i, i)
  end
  out[#out + 1] = 'var total=0;'
  for i = 1, n do
    out[#out + 1] = string.format('total+=f%d(%d);', i, i)
  end
  out[#out + 1] = 'result=total;'
  return table.concat(out, '\n')
end

local function fake_sha(data)
  local h1, h2 = 1, 7
  for i = 1, #data do
    local b = data:byte(i)
    h1 = (h1 * 31 + b) % 65521
    h2 = (h2 * 17 + b) % 65519
  end
  return string.rep(string.format('%04x%04x', h1, h2), 4)
end

local function make_files()
  local store = {}
  local counts = { read = 0, write = 0, append = 0 }
  local files = {}
  function files:size(name)
    return store[name] and #store[name] or 0
  end
  function files:read(name, offset, len)
    counts.read = counts.read + 1
    if len > 65536 then
      return nil, 'invalid_argument'
    end
    local data = store[name]
    if not data then
      return nil, 'not_found'
    end
    return data:sub(offset + 1, offset + len)
  end
  function files:write(name, data)
    counts.write = counts.write + 1
    if #data > 262144 then
      return false
    end
    store[name] = data
    return true
  end
  function files:append(name, data)
    counts.append = counts.append + 1
    if #data > 262144 then
      return false
    end
    store[name] = (store[name] or '') .. data
    return true
  end
  function files:remove(name)
    store[name] = nil
    return true
  end
  function files:list()
    local out = {}
    for name in pairs(store) do
      out[#out + 1] = name
    end
    table.sort(out)
    return out
  end
  return files, store, counts
end

local function ms(start)
  return (os.clock() - start) * 1000
end

local function heap_bytes()
  collectgarbage('collect')
  collectgarbage('collect')
  return math.floor(collectgarbage('count') * 1024)
end

local sources = {}
for _, path in ipairs({
  'fixtures/acid3.html',
  'fixtures/wikipedia-portal.html',
  'fixtures/wikipedia-article.html',
  'fixtures/wikipedia-search.html',
  'fixtures/wikipedia-desktop.html',
}) do
  for _, body in ipairs(extract_scripts(path)) do
    sources[#sources + 1] = body
  end
end
sources[#sources + 1] = synthetic_source(120)

local base_heap = heap_bytes()
local t0 = os.clock()
local chunks, keys, key_sources, compiled = {}, {}, {}, 0
for i, source in ipairs(sources) do
  local ok, chunk = pcall(Compiler.compile, source)
  if ok then
    compiled = compiled + 1
    chunks[i] = chunk
  end
end
local compile_ms = ms(t0)
local table_heap = heap_bytes() - base_heap

local files = make_files()
local ctx = {
  files = files,
  hash = {
    sha256 = function(_, data)
      return fake_sha(data)
    end,
  },
}
local cache = Cache.new(ctx, { max_entries = 64, max_total_bytes = 2097152, max_entry_bytes = 262144 })
t0 = os.clock()
for i = 1, #sources do
  local chunk = chunks[i]
  if chunk then
    local ok, key = pcall(cache.source_key, cache, sources[i], false)
    if ok and key then
      keys[#keys + 1] = key
      key_sources[#key_sources + 1] = i
      cache:put_key(key, chunk)
    end
  end
end
local store_ms = ms(t0)
local cache_heap_total = heap_bytes() - base_heap
local packed_bytes = cache:stats().bytes

local count_keys = #keys

t0 = os.clock()
local decoded_key_ok = 0
for i = 1, #keys do
  if cache:get_key(keys[i]) then
    decoded_key_ok = decoded_key_ok + 1
  end
end
local hit_key_ms = ms(t0)

t0 = os.clock()
local decoded_full_ok = 0
for i = 1, #sources do
  local ok, chunk = pcall(cache.get, cache, sources[i], { module = false })
  if ok and chunk then
    decoded_full_ok = decoded_full_ok + 1
  end
end
local hit_full_ms = ms(t0)

local t_stream = os.clock()
local stream_compiled = 0
for _, source in ipairs(sources) do
  local read_fn = function(offset, len)
    return source:sub(offset + 1, offset + len)
  end
  local chunk, err =
    VM.compile_stream(read_fn, #source, { needs_extra = false, max_instructions = 80000, chunk = 4096 })
  if chunk then
    stream_compiled = stream_compiled + 1
  else
    assert(err, 'stream compile failed')
  end
end
local stream_small_ms = ms(t_stream)

local large_source = synthetic_source(950)
assert(#large_source > 65536 and #large_source <= 196608, 'large corpus size')
local t_large = os.clock()
local large_text = assert(Compiler.compile(large_source), 'large compile')
local large_text_ms = ms(t_large)
local large_reads, large_max_read = 0, 0
local t_large_stream = os.clock()
local large_stream, large_err = VM.compile_stream(function(offset, len)
  large_reads = large_reads + 1
  large_max_read = math.max(large_max_read, len)
  return large_source:sub(offset + 1, offset + len)
end, #large_source, { needs_extra = false, max_instructions = 80000, chunk = 65536 })
local large_stream_ms = ms(t_large_stream)
assert(large_stream, large_err or 'large stream compile')
assert(Bytecode.encode(large_stream) == Bytecode.encode(large_text), 'large roundtrip')

print(string.format('engine=%s', _VERSION))
print(
  string.format(
    'cache_corpus sources=%d compiled=%d keys=%d packed_bytes=%d table_heap=%d cache_heap=%d decoded_key_ok=%d decoded_full_ok=%d',
    #sources,
    compiled,
    count_keys,
    packed_bytes,
    table_heap,
    cache_heap_total,
    decoded_key_ok,
    decoded_full_ok
  )
)
print(
  string.format(
    'cache_time compile_ms=%.2f store_ms=%.2f hit_key_ms=%.2f hit_full_ms=%.2f stream_small_ms=%.2f stream_small_ok=%d/%d',
    compile_ms,
    store_ms,
    hit_key_ms,
    hit_full_ms,
    stream_small_ms,
    stream_compiled,
    compiled
  )
)
print(
  string.format(
    'stream_large bytes=%d text_ms=%.2f stream_ms=%.2f reads=%d max_read=%d roundtrip=ok',
    #large_source,
    large_text_ms,
    large_stream_ms,
    large_reads,
    large_max_read
  )
)
