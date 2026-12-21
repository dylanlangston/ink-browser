local Cache = dofile('src/js/bytecode_cache.lua')
local Compiler = dofile('src/js/compiler.lua')
local VM = dofile('src/js/vm.lua')
local Bytecode = dofile('src/js/bytecode.lua')
local V = VM.V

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
  local counts = { read = 0, write = 0, append = 0, remove = 0, list = 0, size = 0 }
  local fail_write = false
  local files = {}
  function files:exists(name)
    return store[name] ~= nil
  end
  function files:size(name)
    counts.size = counts.size + 1
    return store[name] and #store[name] or 0
  end
  function files:read(name, offset, len)
    counts.read = counts.read + 1
    local data = store[name]
    if not data then
      return nil, 'not_found'
    end
    if len > 65536 then
      return nil, 'invalid_argument'
    end
    return data:sub(offset + 1, offset + len)
  end
  function files:write(name, data)
    counts.write = counts.write + 1
    if fail_write or #data > 262144 then
      return false
    end
    store[name] = data
    return true
  end
  function files:append(name, data)
    counts.append = counts.append + 1
    if fail_write or #data > 262144 then
      return false
    end
    store[name] = (store[name] or '') .. data
    return true
  end
  function files:remove(name)
    counts.remove = counts.remove + 1
    store[name] = nil
    return true
  end
  function files:list()
    counts.list = counts.list + 1
    local out = {}
    for name in pairs(store) do
      out[#out + 1] = name
    end
    table.sort(out)
    return out
  end
  return {
    files = files,
    store = store,
    counts = counts,
    set_fail = function(v)
      fail_write = v
    end,
  }
end

local function make_ctx(env, native)
  local hash = nil
  if native then
    hash = {
      sha256 = function(_, data)
        return fake_sha(data)
      end,
    }
  end
  return { files = env.files, hash = hash }
end

local function run_chunk(chunk)
  local rt = VM.new()
  local ok, err = pcall(VM.run, rt, chunk)
  if not ok then
    return nil, tostring(err)
  end
  return V.to_string(rt, rawget(rt.global.props, 'result'))
end

local function cache_files(env)
  local out = {}
  for name in pairs(env.store) do
    if name:match('^jsc_.*%.bin$') then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

local env = make_files()
local ctx = make_ctx(env, true)
local cache = Cache.new(ctx)
local source = 'var a = 2; result = a * 3;'
local chunk = assert(Compiler.compile(source))
local key = cache:source_key(source, false)
check(type(key) == 'string' and key:match('^sh%x+$') ~= nil, 'native sha256 source key format')
eq(#key, 2 + 64, 'native sha256 key length')
eq(key, cache:source_key(source, false), 'content key is deterministic')
ne(key, cache:source_key(source .. ' ', false), 'content key changes with content')
local module_key = cache:source_key(source, true)
check(module_key:match('^mh%x+$') ~= nil and module_key ~= key, 'module key is distinct')
local split = cache:stream_hasher(false)
assert(split:update(source:sub(1, 3)))
assert(split:update(source:sub(4, 9)))
assert(split:update(source:sub(10)))
eq(split:finish(), key, 'streaming hasher matches source hash across splits')

local ok_put = cache:put_key(key, chunk)
check(ok_put, 'cache stores compiled chunk')
check(env.store['jsc_' .. key .. '.bin'] ~= nil, 'entry file written')
eq(env.store['jscache.idx']:find(Cache.INDEX_MAGIC, 1, true), 1, 'index carries format marker')
local stats = cache:stats()
eq(stats.stores, 1, 'store count')
local reloaded = Cache.new(ctx)
local got = reloaded:get_key(key)
check(got ~= nil, 'new cache instance loads persisted entry')
eq(Bytecode.encode(got), Bytecode.encode(chunk), 'persisted bytecode round trips')
eq(run_chunk(got), '6', 'persisted chunk executes')
eq(reloaded:stats().hits, 1, 'cache hit counted')
check(cache:get(source) ~= nil, 'first instance still serves loaded entry')
local reloaded2 = Cache.new(ctx)
check(reloaded2:get(source) ~= nil, 'source lookup uses content hash')
eq(reloaded2:stats().hits, 1, 'source lookup hit counted')

local module_chunk = assert(Compiler.compile('export const x = 1;', { module = true }))
check(reloaded2:put_key(module_key, module_chunk), 'module chunk stored separately')
check(reloaded2:get_key(module_key) ~= nil, 'module chunk round trips')

local fallback_env = make_files()
local fallback_ctx = make_ctx(fallback_env, false)
local fallback = Cache.new(fallback_ctx)
local fallback_key = fallback:source_key(source, false)
check(type(fallback_key) == 'string' and fallback_key:match('^sc%x+$') ~= nil, 'fallback crc key format')
eq(fallback_key, fallback:source_key(source, false), 'fallback key deterministic')
local fh = fallback:stream_hasher(false)
assert(fh:update(source:sub(1, 4)))
assert(fh:update(source:sub(5)))
eq(fh:finish(), fallback_key, 'fallback streaming key matches source key')
check(fallback:put_key(fallback_key, chunk), 'fallback cache stores chunk')
check(fallback:get_key(fallback_key) ~= nil, 'fallback cache reads chunk')

local throwing_ctx = {
  files = make_files().files,
  hash = {
    sha256 = function()
      error('hash exploded')
    end,
  },
}
local throwing = Cache.new(throwing_ctx)
local throwing_key = throwing:source_key(source, false)
check(
  type(throwing_key) == 'string' and throwing_key:match('^sc%x+$') ~= nil,
  'throwing sha256 falls back to crc'
)

local corrupt_env = make_files()
local corrupt_ctx = make_ctx(corrupt_env, true)
local corrupt = Cache.new(corrupt_ctx)
assert(corrupt:put_key(key, chunk))
local file = 'jsc_' .. key .. '.bin'
local blob = corrupt_env.store[file]
corrupt_env.store[file] = blob:sub(1, #blob - 1) .. string.char(blob:byte(#blob) + 1)
local corrupt_reload = Cache.new(corrupt_ctx)
local bad_chunk, bad_reason = corrupt_reload:get_key(key)
eq(bad_chunk, nil, 'corrupted payload rejected')
eq(bad_reason, 'checksum_mismatch', 'corrupted payload reason')
check(corrupt_env.store[file] == nil, 'corrupted entry removed')
check(corrupt_env.store['jscache.idx'] == nil, 'empty index removed after corrupt drop')
check(corrupt_reload:stats().corrupt >= 1, 'corruption counted')
assert(corrupt_reload:put_key(key, chunk))
eq(corrupt_reload:get_key(key) ~= nil, true, 'entry can be rewritten after corruption')

local version_env = make_files()
local version_ctx = make_ctx(version_env, true)
local version_cache = Cache.new(version_ctx)
assert(version_cache:put_key(key, chunk))
local vfile = 'jsc_' .. key .. '.bin'
local vblob = version_env.store[vfile]
version_env.store[vfile] = vblob:sub(1, 4) .. string.char(99) .. vblob:sub(6)
local version_bad, version_reason = Cache.new(version_ctx):get_key(key)
eq(version_bad, nil, 'wrong format version rejected')
eq(version_reason, 'bad_version', 'wrong format version reason')
check(version_env.store[vfile] == nil, 'wrong version entry removed')

local mismatch_env = make_files()
local mismatch_ctx = make_ctx(mismatch_env, true)
local mismatch_cache = Cache.new(mismatch_ctx)
local key2 = mismatch_cache:source_key('var a = 2; result = a * 4;', false)
local chunk2 = assert(Compiler.compile('var a = 2; result = a * 4;'))
assert(mismatch_cache:put_key(key, chunk))
assert(mismatch_cache:put_key(key2, chunk2))
mismatch_env.store['jsc_' .. key .. '.bin'] = mismatch_env.store['jsc_' .. key2 .. '.bin']
local mismatch_bad, mismatch_reason = Cache.new(mismatch_ctx):get_key(key)
eq(mismatch_bad, nil, 'mismatched entry key rejected')
eq(mismatch_reason, 'key_mismatch', 'mismatched entry reason')

local index_env = make_files()
local index_ctx = make_ctx(index_env, true)
local index_cache = Cache.new(index_ctx)
assert(index_cache:put_key(key, chunk))
index_env.store['jscache.idx'] = 'garbage index\n'
index_env.store['jsc_shaaaaaaaa.bin.tmp'] = 'partial'
index_env.store['jscache.idx.tmp'] = 'partial'
local index_loaded = Cache.new(index_ctx)
eq(index_loaded:get_key(key), nil, 'corrupt index ignores entries')
eq(index_env.store['jscache.idx'], nil, 'corrupt index removed')
eq(index_env.store['jsc_shaaaaaaaa.bin.tmp'], nil, 'stale entry temp removed')
eq(index_env.store['jscache.idx.tmp'], nil, 'stale index temp removed')
check(index_env.store[file] == nil, 'orphan entry removed after index corruption')

local cap_env = make_files()
local cap_ctx = make_ctx(cap_env, true)
local capped = Cache.new(cap_ctx, { max_entries = 2, max_total_bytes = 2048, max_entry_bytes = 512 })
local s1, s2, s3 = 'result = 11;', 'result = 22;', 'result = 33;'
local c1, c2, c3 = assert(Compiler.compile(s1)), assert(Compiler.compile(s2)), assert(Compiler.compile(s3))
local k1, k2, k3 = capped:source_key(s1), capped:source_key(s2), capped:source_key(s3)
assert(capped:put_key(k1, c1))
assert(capped:put_key(k2, c2))
check(capped:get_key(k1) ~= nil, 'LRU hit before eviction')
assert(capped:put_key(k3, c3))
local cap_stats = capped:stats()
eq(cap_stats.entries, 2, 'entry cap enforced')
eq(cap_stats.evictions, 1, 'oldest entry evicted')
check(cap_stats.bytes <= 2048, 'byte cap enforced')
eq(#cache_files(cap_env), 2, 'cache file cap matches entries')
eq(capped:get_key(k2), nil, 'LRU-oldest entry evicted')
check(capped:get_key(k1) ~= nil and capped:get_key(k3) ~= nil, 'recent entries retained')
local cap_reload = Cache.new(cap_ctx, { max_entries = 2, max_total_bytes = 2048, max_entry_bytes = 512 })
check(cap_reload:get_key(k1) ~= nil and cap_reload:get_key(k3) ~= nil, 'capped entries survive reload')
eq(cap_reload:get_key(k2), nil, 'evicted entry stays absent after reload')

local single = Cache.new(cap_ctx, { max_entries = 1, max_total_bytes = 512, max_entry_bytes = 512 })
local single_key = 'sh' .. string.rep('a', 64)
local oversized = single:put_key(single_key, c1, { max_instructions = 1 })
eq(oversized, false, 'instruction cap rejects oversized chunk')
local small = Cache.new(cap_ctx, { max_entries = 2, max_total_bytes = 2048, max_entry_bytes = 16 })
local too_big = small:put_key(single_key, c1)
eq(too_big, false, 'entry byte cap rejects oversized record')
local zero = Cache.new(cap_ctx, { max_entries = 0 })
eq(zero:put_key(single_key, c1), false, 'zero entry cap rejects store')

local total_env = make_files()
local total_ctx = make_ctx(total_env, true)
local total_cache = Cache.new(total_ctx, { max_entries = 4, max_total_bytes = 1024, max_entry_bytes = 512 })
local tk1, tk2 = total_cache:source_key(s1), total_cache:source_key(s2)
assert(total_cache:put_key(tk1, c1))
local used = total_cache:stats().bytes
local tight = Cache.new(total_ctx, { max_entries = 4, max_total_bytes = used, max_entry_bytes = 512 })
check(tight:put_key(tk2, c2), 'same-size entry fits after total cap eviction')
eq(tight:stats().entries, 1, 'total byte cap evicts to fit')
eq(tight:stats().evictions, 1, 'total cap eviction counted')
check(tight:get_key(tk1) == nil, 'total cap evicted oldest')

local fail_env = make_files()
local fail_ctx = make_ctx(fail_env, true)
local fail_cache = Cache.new(fail_ctx)
assert(fail_cache:put_key(key, chunk))
fail_env.set_fail(true)
local fail_put = fail_cache:put_key(tk1, c2)
eq(fail_put, false, 'write failure skips store')
check(fail_env.store['jsc_' .. tk1 .. '.bin.tmp'] == nil, 'failed write cleans temp file')
check(fail_env.store['jsc_' .. tk1 .. '.bin'] == nil, 'failed write leaves no entry file')
fail_env.set_fail(false)
check(fail_cache:put_key(tk1, c2), 'cache recovers after write failure')

local meta_env = make_files()
local meta_ctx = make_ctx(meta_env, true)
local meta_cache = Cache.new(meta_ctx)
assert(meta_cache:put_key(key, chunk))
check(
  meta_cache:remember_url(key, 'https://example.org/app.js', false, 'e:"v1"|m:Mon', 321, 123),
  'url metadata remembers validator lookup'
)
local mkey, mlen = meta_cache:lookup_url('https://example.org/app.js', false, 'e:"v1"|m:Mon', 321)
eq(mkey, key, 'url metadata lookup returns cached key')
eq(mlen, 123, 'url metadata lookup returns trimmed source length')
eq(
  meta_cache:lookup_url('https://example.org/app.js', false, 'e:"v2"|m:Mon', 321),
  nil,
  'url metadata rejects changed validator'
)
eq(
  meta_cache:lookup_url('https://example.org/app.js', false, 'e:"v1"|m:Mon', 322),
  nil,
  'url metadata rejects changed raw size'
)
eq(
  meta_cache:lookup_url('https://example.org/app.js', true, 'e:"v1"|m:Mon', 321),
  nil,
  'url metadata separates modules'
)
local meta_reload = Cache.new(meta_ctx)
local rkey, rlen = meta_reload:lookup_url('https://example.org/app.js', false, 'e:"v1"|m:Mon', 321)
eq(rkey, key, 'url metadata persists across reload')
eq(rlen, 123, 'url metadata length persists across reload')
check(meta_env.store['jscache.idx']:find('\t', 1, true) ~= nil, 'index keeps metadata fields')

local missing = Cache.new({ files = nil, hash = nil })
check(type(missing:source_key(source)) == 'string', 'missing native hash still computes fallback key')
eq(select(2, missing:get_key(key)), 'miss', 'missing cache files degrade to miss')
