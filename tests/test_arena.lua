local Platform = dofile('src/platform.lua')
local Arena = dofile('src/arena.lua')

local function fake_files()
  local store = {}
  local counts = { read = 0, write = 0, append = 0, remove = 0, size = 0, list = 0 }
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
  return Platform.new({ files = files }), store, counts
end

local function list_names(store)
  local out = {}
  for name in pairs(store) do
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end

local platform, store, counts = fake_files()
local arena = assert(Arena.open(platform, 'exp', { chunk = 1024, fresh = true }))
eq(Arena.open(platform, 'bad prefix'), nil, 'invalid prefix rejected')
eq(Arena.open(platform, 'exp', { chunk = 100000 }), nil, 'oversized chunk rejected')
local r1 = string.rep('a', 200)
local r2 = string.rep('b', 3000)
local r3 = 'tail'
local h1 = assert(arena:put(r1))
local h2 = assert(arena:put(r2))
local h3 = assert(arena:put(r3))
eq(h1, 1, 'first handle')
eq(h2, 2, 'second handle')
eq(arena:get(h1), r1, 'first record round trip')
eq(arena:get(h2), r2, 'large record round trip across chunks')
eq(arena:get(h3), r3, 'third record round trip')
check(arena:get(99) == nil, 'missing handle returns nil')
local stats = arena:stats()
eq(stats.live_bytes, #r1 + #r2 + #r3, 'live bytes count payloads')
eq(stats.records, 3, 'record count')
eq(stats.dead_bytes, 0, 'no dead bytes initially')
check(stats.chunks >= 4, 'records span several chunk files')
check(stats.ops.read > 0 and stats.ops.write > 0 and stats.ops.append > 0, 'arena counts file ops')

local h4 = assert(arena:put(''))
eq(arena:get(h4), '', 'empty record round trips')
eq(arena:delete(h4), true, 'empty record deletes')
eq(arena:delete(h4), false, 'second delete is a no-op')
eq(arena:delete(h2), true, 'delete middle record')
check(arena:get(h2) == nil, 'deleted record is gone')
check(arena:stats().dead_bytes > 0, 'delete marks dead bytes')
assert(arena:scan())
check(arena:get(h2) == nil, 'scan keeps tombstones deleted')
eq(arena:get(h1), r1, 'scan preserves earlier record')
eq(arena:get(h3), r3, 'scan preserves later record')

local h5 = assert(arena:put('after-scan'))
eq(h5, 5, 'deleted handle is not reused')

local ok_compact = assert(arena:compact())
check(ok_compact, true)
stats = arena:stats()
eq(stats.dead_bytes, 0, 'compaction reclaims dead bytes')
eq(stats.records, 3, 'compaction keeps live records')
eq(arena:get(h1), r1, 'compaction keeps handle 1')
eq(arena:get(h3), r3, 'compaction keeps handle 3')
eq(arena:get(h5), 'after-scan', 'compaction keeps handle 5')
for name in pairs(store) do
  check(not name:find('_c', 1, true), 'compaction removes temporary chunk files')
end

local reopened = assert(Arena.open(platform, 'exp', { chunk = 1024 }))
eq(reopened:get(h1), r1, 'reopen scans live record 1')
eq(reopened:get(h3), r3, 'reopen scans live record 3')
eq(reopened:get(h5), 'after-scan', 'reopen scans live record 5')
eq(reopened:get(h2), nil, 'reopen keeps deleted record deleted')
eq(reopened:put('six'), 6, 'reopen continues stable handles')

local small = assert(Arena.open(platform, 'small', { chunk = 512, fresh = true }))
local s1 = assert(small:put(string.rep('x', 100)))
local rec1 = small.records[s1]
local s2 = assert(small:put(string.rep('y', 700)))
local rec2 = small.records[s2]
local s3 = assert(small:put('z'))
local rec3 = small.records[s3]
eq(small:truncate(rec2.frame_off + 5), nil, 'truncate inside a record is rejected')
eq(select(2, small:truncate(rec2.frame_off + 5)), 'partial_record', 'partial truncate reason')
eq(small:get(s2), string.rep('y', 700), 'rejected truncate leaves record intact')
assert(small:truncate(rec3.frame_off))
check(small:get(s3) == nil, 'truncate at record boundary drops tail record')
eq(small:get(s2), string.rep('y', 700), 'truncate keeps earlier records')
local size_after = small:stats().bytes
assert(small:truncate(rec2.frame_off))
eq(small:get(s2), nil, 'second truncate drops middle record')
eq(small:get(s1), string.rep('x', 100), 'truncate keeps head record')
check(small:stats().bytes < size_after, 'truncate shrinks storage')
assert(small:scan())
eq(small:get(s1), string.rep('x', 100), 'scan after truncate works')
eq(small:stats().chunks, 1, 'truncate removed extra chunk files')
assert(small:truncate(0))
eq(small:stats().bytes, 0, 'truncate to zero empties arena')
eq(small:stats().chunks, 0, 'truncate to zero removes chunks')
eq(#list_names(store) > 0, true, 'other arena files remain')

local capped =
  assert(Arena.open(platform, 'cap', { chunk = 256, max_chunks = 2, max_bytes = 600, fresh = true }))
local cap_handle = capped:put(string.rep('q', 200))
check(cap_handle ~= nil, 'capacity accepts first chunk')
local big_handle, cap_err = capped:put(string.rep('w', 600))
eq(big_handle, nil, 'capacity rejects oversized record')
eq(cap_err, 'too_large', 'oversized record reason')
local full_handle, full_err = capped:put(string.rep('e', 310))
eq(full_handle, nil, 'file cap rejects third chunk')
eq(full_err, 'too_many_files', 'third chunk reason')
eq(capped:get(cap_handle), string.rep('q', 200), 'failed puts leave existing records intact')
eq(capped:stats().bytes, 203, 'failed put does not write partial chunks')
assert(capped:scan())
eq(capped:stats().records, 1, 'failed put leaves scan consistent')

local wide, wide_store = fake_files()
local default_arena = assert(Arena.open(wide, 'wide', { fresh = true }))
local wide_data = string.rep('0123456789abcdef', 10240)
local wide_handle = assert(default_arena:put(wide_data))
eq(default_arena:get(wide_handle), wide_data, 'default 64 KB chunks round trip 160 KB record')
local wide_stats = default_arena:stats()
eq(wide_stats.chunks, 3, '160 KB record occupies three 64 KB chunks')
eq(wide_stats.ops.read, 3, '160 KB read uses three host reads')
for i = 1, 3 do
  local name = string.format('wide.%04d', i - 1)
  check(wide_store[name] ~= nil and #wide_store[name] <= 65536, 'chunk stays under read cap')
end

local fail_platform = Platform.new({})
eq(Arena.open(fail_platform, 'nofiles'):put('x'), nil, 'missing files rejects put')
