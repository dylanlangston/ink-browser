local Checksum = dofile('src/image/checksum.lua')

local Platform = {}
Platform.__index = Platform

local MAX_READ = 65536
local MAX_WRITE = 262144

local function method(group, name)
  return function(self, ...)
    local c = self.ctx
    local function call(...)
      local g = c[group]
      return g[name](g, ...)
    end
    local ok, res, err = pcall(call, ...)
    if not ok then
      return nil, 'error: ' .. tostring(res)
    end
    if res == nil and err ~= nil then
      return nil, err
    end
    return res
  end
end

function Platform.new(ctx)
  return setmetatable({ ctx = ctx or {} }, Platform)
end

Platform.json_decode = method('json', 'decode')
Platform.json_encode = method('json', 'encode')
Platform.base64_decode = method('base64', 'decode')
Platform.base64_encode = method('base64', 'encode')
Platform.hex_decode = method('hex', 'decode')
Platform.hex_encode = method('hex', 'encode')
Platform.url_decode = method('url', 'decode')
Platform.url_encode = method('url', 'encode')
Platform.url_query = method('url', 'query')
Platform.zlib_decompress = method('zlib', 'decompress')
Platform.hash_sha256 = method('hash', 'sha256')

function Platform:checksum(data)
  data = tostring(data or '')
  local c = self.ctx
  local ok, value = pcall(function()
    return c.hash:crc32(data)
  end)
  if ok and type(value) == 'number' and value == math.floor(value) then
    local low = value % 65536
    local high = math.floor(value / 65536) % 65536
    return string.char(math.floor(high / 256), high % 256, math.floor(low / 256), low % 256)
  end
  return Checksum.crc(data, '')
end

function Platform:gc_collect()
  local c = self.ctx
  local ok, res = pcall(function()
    return c.gc:collect()
  end)
  return ok and res == true
end

function Platform:gc_count()
  local c = self.ctx
  local ok, res = pcall(function()
    return c.gc:count()
  end)
  return ok and tonumber(res) or nil
end

function Platform:extend_budget()
  local c = self.ctx
  local ok, res = pcall(function()
    return c.budget:extend()
  end)
  return ok and res == true
end

function Platform:perf_info()
  local c = self.ctx
  local ok, res, err = pcall(function()
    return c.perf:info()
  end)
  if not ok then
    return nil, 'error: ' .. tostring(res)
  end
  if res == nil and err ~= nil then
    return nil, err
  end
  return res
end

function Platform:files_size(name)
  local c = self.ctx
  local ok, size = pcall(function()
    return c.files:size(name)
  end)
  return ok and tonumber(size) or 0
end

function Platform:files_exists(name)
  local c = self.ctx
  local ok, exists = pcall(function()
    return c.files:exists(name)
  end)
  return ok and exists == true
end

function Platform:files_list()
  local c = self.ctx
  local ok, names = pcall(function()
    return c.files:list()
  end)
  if not ok or type(names) ~= 'table' then
    return {}
  end
  return names
end

function Platform:files_remove(name)
  local c = self.ctx
  local ok, res = pcall(function()
    return c.files:remove(name)
  end)
  return ok and res ~= false
end

function Platform:files_read(name, offset, len)
  local c = self.ctx
  len = math.floor(tonumber(len) or 1)
  if len < 1 or len > MAX_READ then
    return nil, 'invalid_length'
  end
  local ok, data, err = pcall(function()
    return c.files:read(name, math.max(0, math.floor(tonumber(offset) or 0)), len)
  end)
  if not ok then
    return nil, 'io_error'
  end
  if type(data) ~= 'string' then
    return nil, err or 'io_error'
  end
  return data
end

function Platform:files_write(name, data, append)
  local c = self.ctx
  if type(name) ~= 'string' or type(data) ~= 'string' then
    return false, 'io_error'
  end
  if data == '' then
    if append then
      return true
    end
    local ok0, res0 = pcall(function()
      return c.files:write(name, '')
    end)
    return ok0 and res0 ~= false
  end
  local at, first = 1, not append
  while at <= #data do
    local part = data:sub(at, at + MAX_WRITE - 1)
    local ok, res = pcall(function()
      if first then
        return c.files:write(name, part)
      end
      return c.files:append(name, part)
    end)
    if not ok or res == false then
      return false, 'io_error'
    end
    first = false
    at = at + #part
  end
  return true
end

function Platform:package_read(name)
  if type(name) ~= 'string' then
    return nil, 'invalid_name'
  end
  local c = self.ctx
  local ok, text, err = pcall(function()
    return c.package:read(name)
  end)
  if not ok then
    return nil, 'error'
  end
  if text == nil then
    return nil, err or 'not_found'
  end
  return text
end

return Platform
