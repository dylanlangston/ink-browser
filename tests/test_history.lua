local History = dofile('src/history.lua')

local store = {}
local files = {
  exists = function(_, n)
    return store[n] ~= nil
  end,
  size = function(_, n)
    return store[n] and #store[n] or 0
  end,
  read = function(_, n, offset, len)
    local v = store[n]
    if not v then
      return nil, 'not_found'
    end
    return v:sub((offset or 0) + 1, (offset or 0) + (len or #v))
  end,
  write = function(_, n, d)
    store[n] = d
    return true
  end,
  append = function(_, n, d)
    store[n] = (store[n] or '') .. d
    return true
  end,
  remove = function(_, n)
    store[n] = nil
    return true
  end,
}
local ctx = { files = files }

History.load(ctx)
eq(#History.entries(), 0, 'empty history starts empty')
check(History.record(ctx, 'https://example.org/a b', 'Title\tOne'), 'records history entry')
check(store[History.FILE] ~= nil, 'history writes to the SD file')
check(
  store[History.FILE]:find('https://example.org/a b\tTitle%09One', 1, true) ~= nil,
  'tabs are field-escaped'
)
History.record(ctx, 'https://example.org/b', 'Second')
History.record(ctx, 'https://example.org/a b', 'Title One')
local entries = History.entries()
eq(#entries, 2, 'duplicate URL replaces its earlier entry')
eq(entries[1].url, 'https://example.org/a b', 'newest entry first')
History.clear(ctx)
eq(#History.entries(), 0, 'clear empties memory')
eq(store[History.FILE], nil, 'clear removes the file')
for i = 1, History.MAX_ENTRIES + 5 do
  History.record(ctx, 'https://example.org/p' .. i, 'Page ' .. i)
end
eq(#History.entries(), History.MAX_ENTRIES, 'history capped on disk')
check(History.entries()[1].url == 'https://example.org/p105', 'newest capped entry kept')
History.load({ files = files })
eq(#History.entries(), History.MAX_ENTRIES, 'relaunch reloads stored history from SD')
