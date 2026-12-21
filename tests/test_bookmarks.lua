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
local ok_remove, remove_err = Bookmarks.remove(ctx, 'https://example.org/p10')
check(ok_remove, 'remove one bookmark')
eq(remove_err, nil, 'remove reports no error')
eq(#Bookmarks.entries(), Bookmarks.MAX_ENTRIES - 1, 'remove drops only that bookmark')
check(
  not store[Bookmarks.FILE]:find('https://example.org/p10\t', 1, true),
  'removed bookmark is absent from the SD file'
)
local ok_missing_remove, missing_remove_err = Bookmarks.remove(ctx, 'https://example.org/missing')
check(not ok_missing_remove and missing_remove_err == 'missing', 'removing an unknown bookmark is rejected')
while #Bookmarks.entries() > 0 do
  check(Bookmarks.remove(ctx, Bookmarks.entries()[1].url), 'remove remaining bookmark')
end
eq(#Bookmarks.entries(), 0, 'bookmarks removed one at a time reaches empty')
eq(store[Bookmarks.FILE], nil, 'removing the last bookmark removes the SD file')

store[Bookmarks.FILE] = 'https://example.org/keep\tKeep\nhttps://example.org/other\tOther\n'
Bookmarks.load({ files = files })
local real_write = files.write
files.write = function()
  return false
end
local ok_fail_remove, fail_remove_err = Bookmarks.remove(ctx, 'https://example.org/keep')
files.write = real_write
check(not ok_fail_remove and fail_remove_err == 'io_error', 'save failure rejects remove')
eq(#Bookmarks.entries(), 2, 'failed remove restores the in-memory bookmark')
check(store[Bookmarks.FILE]:find('https://example.org/keep', 1, true) ~= nil, 'failed remove keeps SD file')
