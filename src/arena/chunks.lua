local Chunks = {}
Chunks.__index = Chunks

local MAX_CHUNK = 65536
local DEFAULT_BYTES = 33554432
local DEFAULT_CHUNKS = 500

local function valid_prefix(prefix)
  return type(prefix) == 'string' and #prefix >= 1 and #prefix <= 48 and prefix:match('^[%w_%.%-]+$') ~= nil
end

function Chunks.open(platform, prefix, opts)
  opts = opts or {}
  if not valid_prefix(prefix) then
    return nil, 'invalid_prefix'
  end
  local chunk = math.floor(tonumber(opts.chunk) or MAX_CHUNK)
  if chunk < 256 or chunk > MAX_CHUNK then
    return nil, 'invalid_chunk'
  end
  local self = setmetatable({
    platform = platform,
    prefix = prefix,
    chunk = chunk,
    max_bytes = tonumber(opts.max_bytes) or DEFAULT_BYTES,
    max_chunks = math.floor(tonumber(opts.max_chunks) or DEFAULT_CHUNKS),
    sizes = {},
    used = 0,
    ops = { read = 0, write = 0, append = 0, remove = 0, list = 0, size = 0 },
  }, Chunks)
  local ok, err = self:_load(opts.fresh == true)
  if not ok then
    return nil, err
  end
  return self
end

function Chunks:_name(index)
  return string.format('%s.%04d', self.prefix, index - 1)
end

function Chunks:_escaped()
  return (self.prefix:gsub('([^%w])', '%%%1'))
end

function Chunks:_load(fresh)
  local p = self.platform
  self.ops.list = self.ops.list + 1
  local names = p:files_list()
  local pattern = '^' .. self:_escaped() .. '%.(%d+)$'
  local found = {}
  for _, name in ipairs(names) do
    if type(name) == 'string' then
      local digits = name:match(pattern)
      if digits then
        local index = tonumber(digits)
        if not index or index < 0 then
          return nil, 'corrupt_layout'
        end
        found[index] = name
      end
    end
  end
  local highest = -1
  for index in pairs(found) do
    if index > highest then
      highest = index
    end
  end
  if fresh or highest < 0 then
    for index, name in pairs(found) do
      p:files_remove(name)
      self.ops.remove = self.ops.remove + 1
      found[index] = nil
    end
    return true
  end
  for index = 0, highest do
    if not found[index] then
      return nil, 'corrupt_layout'
    end
    self.ops.size = self.ops.size + 1
    local size = p:files_size(found[index])
    if size <= 0 or size > self.chunk then
      return nil, 'corrupt_layout'
    end
    if index < highest and size ~= self.chunk then
      return nil, 'corrupt_layout'
    end
    self.sizes[index + 1] = size
    self.used = self.used + size
  end
  if #self.sizes > self.max_chunks or self.used > self.max_bytes then
    return nil, 'capacity'
  end
  return true
end

function Chunks:read_chunk(index)
  local size = self.sizes[index]
  if not size then
    return nil, 'out_of_range'
  end
  self.ops.read = self.ops.read + 1
  local data, err = self.platform:files_read(self:_name(index), 0, size)
  if not data then
    return nil, err or 'io_error'
  end
  if #data ~= size then
    return nil, 'short_read'
  end
  return data
end

function Chunks:append(data)
  if type(data) ~= 'string' then
    return nil, 'invalid_data'
  end
  if #data == 0 then
    return true
  end
  if self.used + #data > self.max_bytes then
    return nil, 'too_large'
  end
  local count0 = #self.sizes
  local free = count0 > 0 and self.chunk - self.sizes[count0] or self.chunk
  local total_chunks = count0 == 0 and 1 or count0
  if #data > free then
    total_chunks = total_chunks + math.ceil((#data - free) / self.chunk)
  end
  if total_chunks > self.max_chunks then
    return nil, 'too_many_files'
  end
  local at = 1
  while at <= #data do
    local count = #self.sizes
    if count == 0 then
      if self.max_chunks < 1 then
        return nil, 'too_many_files'
      end
      self.sizes[1] = 0
      count = 1
    end
    local last_size = self.sizes[count]
    if last_size >= self.chunk then
      if count >= self.max_chunks then
        return nil, 'too_many_files'
      end
      count = count + 1
      self.sizes[count] = 0
      last_size = 0
    end
    local take = math.min(self.chunk - last_size, #data - at + 1)
    local piece = data:sub(at, at + take - 1)
    local name = self:_name(count)
    local ok, res
    if last_size == 0 then
      self.ops.write = self.ops.write + 1
      ok, res = self.platform:files_write(name, piece, false)
    else
      self.ops.append = self.ops.append + 1
      ok, res = self.platform:files_write(name, piece, true)
    end
    if not ok then
      return nil, 'io_error'
    end
    self.sizes[count] = last_size + #piece
    self.used = self.used + #piece
    at = at + #piece
  end
  return true
end

function Chunks:read(offset, len)
  offset, len = tonumber(offset), tonumber(len)
  if not offset or not len or offset ~= math.floor(offset) or len ~= math.floor(len) then
    return nil, 'invalid_range'
  end
  if offset < 0 or len < 0 or offset + len > self.used then
    return nil, 'out_of_range'
  end
  if len == 0 then
    return ''
  end
  local parts, at, want = {}, offset, len
  while want > 0 do
    local ci = math.floor(at / self.chunk) + 1
    local within = at - (ci - 1) * self.chunk
    local avail = (self.sizes[ci] or 0) - within
    if avail <= 0 then
      return nil, 'corrupt_arena'
    end
    local take = math.min(want, avail, self.chunk - within)
    self.ops.read = self.ops.read + 1
    local data, err = self.platform:files_read(self:_name(ci), within, take)
    if not data then
      return nil, err or 'io_error'
    end
    if #data == 0 then
      return nil, 'short_read'
    end
    parts[#parts + 1] = data
    at = at + #data
    want = want - #data
  end
  return table.concat(parts)
end

function Chunks:truncate(new_size)
  new_size = tonumber(new_size)
  if not new_size or new_size ~= math.floor(new_size) or new_size < 0 or new_size > self.used then
    return nil, 'out_of_range'
  end
  if new_size == self.used then
    return true
  end
  if new_size == 0 then
    self:remove_all()
    return true
  end
  local keep = math.ceil(new_size / self.chunk)
  local last_size = new_size - (keep - 1) * self.chunk
  if self.sizes[keep] > last_size then
    self.ops.read = self.ops.read + 1
    local prefix, err = self.platform:files_read(self:_name(keep), 0, last_size)
    if not prefix then
      return nil, err or 'io_error'
    end
    self.ops.write = self.ops.write + 1
    local ok = self.platform:files_write(self:_name(keep), prefix, false)
    if not ok then
      return nil, 'io_error'
    end
    self.sizes[keep] = last_size
  end
  for ci = #self.sizes, keep + 1, -1 do
    self.ops.remove = self.ops.remove + 1
    self.platform:files_remove(self:_name(ci))
    self.sizes[ci] = nil
  end
  self.used = new_size
  return true
end

function Chunks:remove_all()
  for ci = 1, #self.sizes do
    self.ops.remove = self.ops.remove + 1
    self.platform:files_remove(self:_name(ci))
  end
  self.sizes = {}
  self.used = 0
  return true
end

function Chunks:replace_with(other)
  self:remove_all()
  for ci = 1, #other.sizes do
    local data, err = other:read_chunk(ci)
    if not data then
      self:remove_all()
      return nil, err or 'io_error'
    end
    self.ops.write = self.ops.write + 1
    local ok = self.platform:files_write(self:_name(ci), data, false)
    if not ok then
      self:remove_all()
      return nil, 'io_error'
    end
    self.sizes[ci] = #data
  end
  self.used = other.used
  return true
end

function Chunks:file_count()
  return #self.sizes
end

return Chunks
