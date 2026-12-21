local Stream = dofile('src/stream.lua')

local store = {}
local calls = { read = 0, max = 0, writes = 0, appends = 0 }
local files = {
  size = function(self, n)
    return store[n] and #store[n] or 0
  end,
  read = function(self, n, at, len)
    calls.read = calls.read + 1
    calls.max = math.max(calls.max, len)
    local d = store[n]
    if not d or len > 65536 then
      return nil
    end
    return d:sub(at + 1, at + len)
  end,
  write = function(self, n, d)
    calls.writes = calls.writes + 1
    store[n] = d
    return true
  end,
  append = function(self, n, d)
    calls.appends = calls.appends + 1
    store[n] = (store[n] or '') .. d
    return true
  end,
  exists = function(self, n)
    return store[n] ~= nil
  end,
}
local ctx = { files = files }

local big = string.rep('0123456789abcdef', 8192) -- 131072 bytes
store['big.bin'] = big

local r = Stream.reader(ctx, 'big.bin')
eq(r.size, 131072, 'reader sees the size')
local parts, seen = {}, {}
local chunks = r:chunks()
local total = Stream.iter(chunks, function(chunk)
  parts[#parts + 1] = chunk
  seen[#seen + 1] = #chunk
end)
eq(total, 131072, 'all bytes streamed')
eq(table.concat(parts), big, 'content matches')
check(calls.max <= 32768, 'never reads more than the 32 KB chunk')
check(#parts >= 4, 'read in several chunks')
for i = 1, #seen do
  check(seen[i] <= 32768, 'chunk ' .. i .. ' is bounded')
end

local capped = Stream.reader(ctx, 'big.bin', { chunk = 1048576 })
eq(capped.chunk, Stream.MAX_READ, 'chunk is clamped to the host read cap')

r:seek(100)
eq(r:read(10), big:sub(101, 110), 'seek then read')
eq(r:tell(), 110, 'tell moves')
eq(r:read(5), big:sub(111, 115), 'read from the cached buffer')
eq(r:read(0), nil, 'zero length yields nil')
r:seek(200000)
eq(r:read(1), nil, 'past the end yields nil')
check(r:eof(), 'eof is true after seeking past the end')

local progress = {}
local pr = Stream.reader(ctx, 'big.bin', {
  on_progress = function(f)
    progress[#progress + 1] = f
  end,
})
local more = true
while more do
  more = pr:read(8192) ~= nil
end
check(#progress >= 2, 'reader reports progress')
eq(progress[#progress], 1, 'progress ends at one')

local token = Stream.token()
local cancelled_parts = 0
local cr = Stream.reader(ctx, 'big.bin', { token = token })
cr:chunks()()
Stream.cancel(token)
local none = cr:read(10)
eq(none, nil, 'a cancelled reader returns nil')
eq(select(2, cr:read(10)), 'cancelled', 'and says cancelled')

local calls_before = calls.writes + calls.appends
local w = Stream.writer(ctx, 'out.bin', { chunk = 8192 })
eq(w:write('hello '), true, 'write buffers')
eq(calls.writes, calls_before, 'nothing written before the chunk fills')
w:close()
eq(store['out.bin'], 'hello ', 'close flushes')
eq(calls.writes, calls_before + 1, 'one write for a small file')

calls.writes, calls.appends = 0, 0
local n, err = Stream.file_to_file(ctx, 'big.bin', 'copy.bin', { chunk = 16384 })
eq(err, nil, 'copy succeeds')
eq(n, 131072, 'copy reports the byte count')
eq(store['copy.bin'], big, 'copied content matches')
eq(calls.writes, 1, 'first flush uses write')
check(calls.appends >= 7, 'later flushes append')
check(calls.max <= 32768, 'copy respects the read cap')

local ap = Stream.writer(ctx, 'copy.bin', { append = true, chunk = 4 })
ap:write('TAIL')
ap:close()
eq(store['copy.bin'], big .. 'TAIL', 'append writer adds to the end')

local limited = {}
local write_calls = 0
local limit_files = {
  size = function(_, name)
    return limited[name] and #limited[name] or 0
  end,
  write = function(_, name, d)
    write_calls = write_calls + 1
    if #d > 65536 then
      return false
    end
    limited[name] = d
    return true
  end,
  append = function(_, name, d)
    write_calls = write_calls + 1
    if #d > 65536 then
      return false
    end
    limited[name] = (limited[name] or '') .. d
    return true
  end,
  exists = function(_, name)
    return limited[name] ~= nil
  end,
  remove = function(_, name)
    limited[name] = nil
    return true
  end,
}
local lw = Stream.writer({ files = limit_files }, 'large.bin', { chunk = 32768 })
local wrote, werr = lw:write(big)
eq(wrote, true, 'single large write is sliced into bounded calls')
eq(werr, nil, 'large write has no error')
eq(lw:close(), true, 'close after large write')
check(limited['large.bin'] == big, 'large write content preserved')
check(write_calls >= 4, 'large write issues several bounded writes')

local sum = Stream.fold(Stream.reader(ctx, 'big.bin'):chunks(), 0, function(acc, chunk)
  return acc + #chunk
end)
eq(sum, 131072, 'fold sums chunk lengths')

local upper = Stream.map(Stream.reader(ctx, 'out.bin'):chunks(), string.upper)
eq(
  Stream.fold(upper, '', function(acc, chunk)
    return acc .. chunk
  end),
  'HELLO ',
  'map transforms chunks'
)

local stop_token = Stream.token()
local seen_bytes = 0
local rr = Stream.reader(ctx, 'big.bin', { token = stop_token })
local stopped = Stream.iter(rr:chunks(), function(chunk)
  seen_bytes = seen_bytes + #chunk
  if seen_bytes >= 65536 then
    return false
  end
end)
eq(seen_bytes, 65536, 'iter stops when the callback returns false')
check(stopped == 65536, 'iter returns the bytes consumed')

local wt = Stream.token()
local cw = Stream.writer(ctx, 'cancelled.bin', { token = wt, chunk = 4 })
Stream.cancel(wt)
local okc = cw:write('abcd')
eq(okc, nil, 'a cancelled writer refuses writes')
eq(select(2, cw:close()), 'cancelled', 'close reports cancellation')

local bytes = Stream.bytes(ctx, 'big.bin', { chunk = 1024 })
eq(bytes:size(), 131072, 'bytes reports the file size')
eq(bytes:byte(1), string.byte('0'), 'byte reads the first byte')
eq(bytes:byte(1025), string.byte('0'), 'byte reloads the next window')
eq(bytes:sub(1000, 1100), big:sub(1000, 1100), 'sub spans a window reload')
eq(bytes:sub(130000, 200000), big:sub(130000), 'sub clamps at the end')
eq(bytes:sub(10, 5), '', 'reversed range is empty')
eq(bytes:byte(0), nil, 'byte below range is nil')
eq(bytes:byte(200000), nil, 'byte past the end is nil')
eq(Stream.bytes(ctx, 'missing.bin'):sub(1, 4), '', 'missing file yields empty bytes')
eq(Stream.bytes(ctx, 'big.bin'):sub(5, 8), big:sub(5, 8), 'sub works before any byte call')

store['tiny.bin'] = 'abc'
local tiny = Stream.bytes(ctx, 'tiny.bin', { chunk = 2 })
eq(tiny:sub(1, 10), 'abc', 'short chunked sub returns available bytes')
eq(tiny:byte(3), string.byte('c'), 'short chunked byte')

local real_read = files.read
files.read = function()
  return nil
end
local broken = Stream.bytes(ctx, 'big.bin', { chunk = 512 })
eq(broken:byte(1), nil, 'failed read yields nil byte')
eq(broken:sub(1, 10), '', 'failed read yields empty sub')
files.read = real_read

local real_write = files.write
files.write = function()
  return nil, 'disk full'
end
local fail_writer = Stream.writer(ctx, 'fail.bin', { chunk = 1 })
local fwok, fwerr = fail_writer:write('abc')
eq(fwok, nil, 'writer propagates nil host write result')
eq(fwerr, 'write_failed', 'writer reports write_failed')
files.write = real_write

files.write = function()
  return false
end
local false_writer = Stream.writer(ctx, 'fail.bin', { chunk = 1 })
local ffok = false_writer:write('abc')
eq(ffok, nil, 'writer propagates false host write result')
files.write = real_write
