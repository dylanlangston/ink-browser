local Log = {}

Log.LEVELS = { 'off', 'error', 'warn', 'info', 'debug', 'verbose' }
Log.RANK = {}
for i, name in ipairs(Log.LEVELS) do
  Log.RANK[name] = i - 1
end
Log.MAX_LINES = 400
Log.MAX_BYTES = 32768
Log.FILE = 'browser.log'

local level = 'off'
local lines, bytes = {}, 0
local ctx

Log.init = function(c)
  ctx = c
end

Log.set_level = function(name)
  if Log.RANK[name] then
    level = name
  end
end

Log.level = function()
  return level
end

Log.enabled = function(name)
  local current = Log.RANK[level] or 0
  return current > 0 and (Log.RANK[name] or 0) <= current
end

local pending, pending_bytes = {}, 0
Log.FLUSH_LINES = 16
Log.FLUSH_BYTES = 4096

Log.path = function()
  local base = nil
  if ctx and ctx.files then
    pcall(function()
      base = ctx.files.path
    end)
  end
  if type(base) == 'string' and base ~= '' then
    return (base:gsub('/$', '')) .. '/' .. Log.FILE
  end
  return Log.FILE
end

Log.flush = function()
  if #pending == 0 or not ctx or not ctx.files then
    return false
  end
  local files = ctx.files
  local text = table.concat(pending, '\n') .. '\n'
  local ok, written = pcall(function()
    local exists = files:exists(Log.FILE)
    local size = exists and tonumber(files:size(Log.FILE)) or 0
    if not exists or (size or 0) >= Log.MAX_BYTES then
      return files:write(Log.FILE, text)
    end
    return files:append(Log.FILE, text)
  end)
  if ok and written ~= false then
    pending, pending_bytes = {}, 0
    return true
  end
  return false
end

local persist = function(line)
  pending[#pending + 1] = line
  pending_bytes = pending_bytes + #line + 1
  if #pending >= Log.FLUSH_LINES or pending_bytes >= Log.FLUSH_BYTES then
    Log.flush()
  end
end

local append = function(line)
  lines[#lines + 1] = line
  bytes = bytes + #line + 1
  while #lines > Log.MAX_LINES or bytes > Log.MAX_BYTES do
    local old = table.remove(lines, 1)
    bytes = bytes - #old - 1
  end
  persist(line)
end

Log.write = function(name, tag, msg)
  if not Log.enabled(name) then
    return
  end
  local ms = 0
  pcall(function()
    ms = ctx.clock:millis()
  end)
  append(string.format('%08d %-7s %s: %s', ms, name:upper(), tag, tostring(msg)))
end

for _, name in ipairs({ 'error', 'warn', 'info', 'debug', 'verbose' }) do
  Log[name] = function(tag, msg)
    Log.write(name, tag, msg)
  end
end

Log.lines = function()
  return lines
end

Log.clear = function()
  lines, bytes = {}, 0
  pending, pending_bytes = {}, 0
  if ctx and ctx.files then
    pcall(function()
      ctx.files:remove(Log.FILE)
    end)
  end
end

Log.export = function()
  if not (ctx and ctx.files) then
    return nil
  end
  local text = table.concat(lines, '\n')
  local files, chunk = ctx.files, 262144
  local ok, written = pcall(function()
    if files:write(Log.FILE, text:sub(1, math.min(#text, chunk))) == false then
      return false
    end
    local at = chunk
    while at < #text do
      local part = text:sub(at + 1, math.min(#text, at + chunk))
      if files:append(Log.FILE, part) == false then
        return false
      end
      at = at + #part
    end
    return true
  end)
  if ok and written ~= false then
    pending, pending_bytes = {}, 0
    return Log.FILE
  end
  return nil
end

Log.next_level = function()
  local at = 1
  for i, name in ipairs(Log.LEVELS) do
    if name == level then
      at = i
    end
  end
  return Log.LEVELS[at % #Log.LEVELS + 1]
end

return Log
