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

local function file_size(files, name)
  local ok, size = pcall(function()
    return tonumber(files:size(name) or 0)
  end)
  if not ok then
    return nil
  end
  return size
end

local function file_exists(files, name)
  local ok, exists = pcall(function()
    return files:exists(name)
  end)
  return ok and exists == true
end

Log.flush = function()
  if #pending == 0 or not ctx or not ctx.files then
    return false
  end
  local files = ctx.files
  local text = table.concat(pending, '\n') .. '\n'
  local exists = file_exists(files, Log.FILE)
  local before = exists and file_size(files, Log.FILE) or 0
  if before == nil then
    return false
  end
  local replace = not exists or before >= Log.MAX_BYTES
  local ok = pcall(function()
    if replace then
      if files:write(Log.FILE, text) == false then
        error('write failed')
      end
    elseif files:append(Log.FILE, text) == false then
      error('append failed')
    end
  end)
  if not ok then
    return false
  end
  local after = file_size(files, Log.FILE)
  if after ~= (replace and #text or before + #text) then
    return false
  end
  pending, pending_bytes = {}, 0
  return true
end

local function put_chunks(files, name, text)
  local chunk = 32768
  local first, at = true, 1
  while at <= #text do
    local part = text:sub(at, at + chunk - 1)
    local ok, res
    if first then
      ok, res = pcall(function()
        return files:write(name, part)
      end)
    else
      ok, res = pcall(function()
        return files:append(name, part)
      end)
    end
    if not ok or res == false then
      return false
    end
    first = false
    at = at + #part
  end
  return true
end

local function write_file(files, name, text)
  local tmp = name .. '.tmp'
  pcall(function()
    files:remove(tmp)
  end)
  if not put_chunks(files, tmp, text) or file_size(files, tmp) ~= #text then
    pcall(function()
      files:remove(tmp)
    end)
    return false
  end
  pcall(function()
    files:remove(name)
  end)
  if not put_chunks(files, name, text) or file_size(files, name) ~= #text then
    pcall(function()
      files:remove(name)
      files:remove(tmp)
    end)
    return false
  end
  pcall(function()
    files:remove(tmp)
  end)
  return true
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
  if text == '' then
    text = 'Ink Browser log empty (level=' .. tostring(level) .. ')\n'
  end
  if not write_file(ctx.files, Log.FILE, text) then
    return nil
  end
  pending, pending_bytes = {}, 0
  return Log.FILE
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
