local Bookmarks = dofile('src/bookmarks.lua')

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

Bookmarks.load(ctx)
eq(#Bookmarks.entries(), 0, 'bookmarks start empty')
check(Bookmarks.add(ctx, 'https://example.org/a', 'Title\tOne'), 'adds bookmark')
check(store[Bookmarks.FILE] ~= nil, 'bookmark writes SD file')
check(
  store[Bookmarks.FILE]:find('https://example.org/a\tTitle%09One', 1, true) ~= nil,
  'bookmark fields escaped'
)
local ok_dup, dup_err = Bookmarks.add(ctx, 'https://example.org/a', 'Other title')
check(not ok_dup and dup_err == 'exists', 'duplicate bookmark rejected')
Bookmarks.add(ctx, 'https://example.org/b', 'Second')
local entries = Bookmarks.entries()
eq(#entries, 2, 'two bookmarks kept')
eq(entries[1].url, 'https://example.org/b', 'newest bookmark first')
local ok_missing, missing_err = Bookmarks.add(ctx, '', 'Empty')
check(not ok_missing and missing_err == 'invalid', 'empty bookmark URL rejected')
for i = 3, Bookmarks.MAX_ENTRIES do
  check(Bookmarks.add(ctx, 'https://example.org/p' .. i, 'Page ' .. i), 'fill bookmarks')
end
local ok_limit, limit_err = Bookmarks.add(ctx, 'https://example.org/over', 'Over')
check(not ok_limit and limit_err == 'limit', 'bookmark limit enforced')
Bookmarks.load({ files = files })
eq(#Bookmarks.entries(), Bookmarks.MAX_ENTRIES, 'relaunch reloads bookmarks from SD')
Bookmarks.clear(ctx)
eq(#Bookmarks.entries(), 0, 'clear empties bookmarks')
eq(store[Bookmarks.FILE], nil, 'clear removes bookmarks file')
