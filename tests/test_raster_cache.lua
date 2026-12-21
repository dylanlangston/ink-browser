local RasterCache = dofile('src/image/raster_cache.lua')

local function files_for(store)
  local files = {}
  function files:exists(name)
    return store[name] ~= nil
  end
  function files:size(name)
    return store[name] and #store[name] or 0
  end
  function files:read(name, at, len)
    local data = store[name]
    if not data then
      return nil, 'not_found'
    end
    return data:sub(at + 1, at + len)
  end
  function files:write(name, data)
    store[name] = data
    return true
  end
  function files:append(name, data)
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
  return files
end

local store = {}
local ctx = { files = files_for(store) }
local key = RasterCache.key('https://cdn.example/icon.svg', 64, 64)
eq(key, 'https://cdn.example/icon.svg|64x64', 'raster key includes source and dimensions')
eq(RasterCache.key('', 64, 64), nil, 'empty source has no raster key')
eq(RasterCache.key('https://x/a.svg', 0, 64), nil, 'zero dimension has no raster key')
check(RasterCache.key(string.rep('x', 2000), 1, 1) == nil, 'oversized key rejected')

local bmp = 'BM' .. string.rep('a', 30)
check(RasterCache.put(ctx, key, bmp), 'raster cache stores bmp bytes')
eq(RasterCache.get(ctx, key), bmp, 'raster cache round trips bmp')
eq(RasterCache.stats(ctx).count, 1, 'raster cache counts entries')
eq(RasterCache.stats(ctx).total, #bmp, 'raster cache counts bytes')
check(not RasterCache.put(ctx, key, 'not bmp'), 'non-bmp data rejected')
check(
  not RasterCache.put(ctx, key, 'BM' .. string.rep('x', RasterCache.MAX_ENTRY_BYTES)),
  'oversized entry rejected'
)

local cache_file
for name in pairs(store) do
  if name:match('^ir_') then
    cache_file = name
  end
end
check(cache_file ~= nil, 'raster cache writes a cache file')
store[cache_file] = 'BAD'
eq(RasterCache.get(ctx, key), nil, 'corrupted cache file is ignored')
check(store[cache_file] == nil, 'corrupted cache file is removed')
eq(RasterCache.stats(ctx).count, 0, 'corrupted entry removed from index')

local ctx2 = { files = files_for(store) }
check(RasterCache.put(ctx2, key, bmp), 'seed persistent cache')
local ctx3 = { files = files_for(store) }
eq(RasterCache.get(ctx3, key), bmp, 'raster cache persists across contexts')

local saved_entries, saved_total = RasterCache.MAX_ENTRIES, RasterCache.MAX_TOTAL_BYTES
RasterCache.MAX_ENTRIES = 2
RasterCache.MAX_TOTAL_BYTES = 1024
local lru_store = {}
local lru_ctx = { files = files_for(lru_store) }
local k1 = RasterCache.key('https://x/1.svg', 1, 1)
local k2 = RasterCache.key('https://x/2.svg', 1, 1)
local k3 = RasterCache.key('https://x/3.svg', 1, 1)
check(RasterCache.put(lru_ctx, k1, bmp), 'lru first entry stored')
check(RasterCache.put(lru_ctx, k2, bmp), 'lru second entry stored')
eq(RasterCache.get(lru_ctx, k1), bmp, 'lru first entry hit updates recency')
check(RasterCache.put(lru_ctx, k3, bmp), 'lru third entry evicts oldest')
eq(RasterCache.get(lru_ctx, k1), bmp, 'recently used entry survives eviction')
eq(RasterCache.get(lru_ctx, k2), nil, 'oldest entry evicted')
eq(RasterCache.get(lru_ctx, k3), bmp, 'new entry present')
RasterCache.MAX_ENTRIES, RasterCache.MAX_TOTAL_BYTES = saved_entries, saved_total

check(RasterCache.remove(lru_ctx, k1), 'raster cache removes an entry')
eq(RasterCache.get(lru_ctx, k1), nil, 'removed entry is gone')
check(RasterCache.clear(lru_ctx), 'raster cache clears all entries')
eq(RasterCache.stats(lru_ctx).count, 0, 'clear resets entry count')
eq(RasterCache.stats(lru_ctx).total, 0, 'clear resets total bytes')
