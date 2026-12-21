local Log = dofile('src/log.lua')

local files_store = {}
local fail_writes = false
local files = {
  path = '/AppFiles/inkbrowser',
  exists = function(self, n)
    return files_store[n] ~= nil
  end,
  size = function(self, n)
    return files_store[n] and #files_store[n] or 0
  end,
  write = function(self, n, d)
    if fail_writes then
      return false
    end
    files_store[n] = d
    return true
  end,
  append = function(self, n, d)
    if fail_writes then
      return false
    end
    files_store[n] = (files_store[n] or '') .. d
    return true
  end,
  remove = function(self, n)
    files_store[n] = nil
    return true
  end,
}
Log.init({ files = files, clock = {
  millis = function()
    return 42
  end,
} })

eq(Log.level(), 'off', 'logging starts off before settings load')
Log.set_level('off')
Log.info('app', 'hidden')
eq(#Log.lines(), 0, 'off logs nothing')
eq(files_store[Log.FILE], nil, 'off writes nothing')

Log.set_level('info')
Log.info('app', 'hello')
eq(#Log.lines(), 1, 'info is kept')
check(
  Log.lines()[1]:find('INFO', 1, true) ~= nil and Log.lines()[1]:find('app: hello', 1, true) ~= nil,
  'line has level and tag'
)
eq(files_store[Log.FILE], nil, 'lines are batched, not written one by one')

Log.debug('app', 'detail')
eq(#Log.lines(), 1, 'debug hidden at info')

Log.set_level('debug')
Log.debug('app', 'detail')
eq(#Log.lines(), 2, 'debug kept at debug')
for i = 1, Log.FLUSH_LINES do
  Log.info('batch', 'line ' .. i)
end
check(files_store[Log.FILE] ~= nil, 'a batch reaches the file')
check(files_store[Log.FILE]:find('hello', 1, true) ~= nil, 'the batch starts with the oldest line')
check(files_store[Log.FILE]:find('detail', 1, true) ~= nil, 'debug line is in the batch')

eq(Log.FILE, 'browser.log', 'log file name stays short')
eq(Log.path(), '/AppFiles/inkbrowser/browser.log', 'log path includes the host file sandbox')
eq(Log.export(), Log.FILE, 'export returns the file name')
check(files_store[Log.FILE]:find('hello', 1, true) ~= nil, 'export contains the lines')
Log.info('pend', 'one')
Log.export()
Log.flush()
local count = 0
for _ in files_store[Log.FILE]:gmatch('pend: one') do
  count = count + 1
end
eq(count, 1, 'export clears pending lines so later flushes do not duplicate them')

for i = 1, Log.MAX_LINES + 10 do
  Log.info('loop', 'line ' .. i)
end
eq(#Log.lines(), Log.MAX_LINES, 'ring buffer capped')
check(Log.lines()[#Log.lines()]:find('line 410', 1, true) ~= nil, 'newest line kept')

Log.set_level('off')
eq(Log.next_level(), 'error', 'level cycles off to error')
Log.set_level('error')
eq(Log.next_level(), 'warn', 'level cycles error to warn')
Log.set_level('warn')
eq(Log.next_level(), 'info', 'level cycles warn to info')
Log.set_level('info')
eq(Log.next_level(), 'debug', 'level cycles info to debug')
Log.set_level('debug')
eq(Log.next_level(), 'verbose', 'level cycles debug to verbose')
Log.set_level('verbose')
eq(Log.next_level(), 'off', 'level cycles verbose to off')

fail_writes = true
Log.info('retry', 'kept pending')
eq(Log.flush(), false, 'failed flush is reported')
eq(Log.export(), nil, 'failed export is reported')
fail_writes = false
check(Log.flush(), 'retry flush succeeds')
check(
  files_store[Log.FILE]:find('retry: kept pending', 1, true) ~= nil,
  'pending lines survive a failed flush'
)

Log.clear()
eq(#Log.lines(), 0, 'clear empties the buffer')
eq(files_store[Log.FILE], nil, 'clear removes the file')

Log.set_level('off')
Log.clear()
eq(Log.export(), Log.FILE, 'empty log export still writes a diagnostic file')
check(
  files_store[Log.FILE] ~= nil and files_store[Log.FILE]:find('empty', 1, true) ~= nil,
  'empty export creates a visible marker instead of a missing file'
)
Log.clear()
eq(files_store[Log.FILE], nil, 'final clear removes the exported file')
