local Chunks = dofile('src/arena/chunks.lua')

local Arena = {}
Arena.__index = Arena

local function varint(n)
  local parts = {}
  repeat
    local b = n % 128
    n = math.floor(n / 128)
    if n > 0 then
      b = b + 128
    end
    parts[#parts + 1] = string.char(b)
  until n == 0
  return table.concat(parts)
end

local function frame_head(handle, len, tombstone)
  local tag = handle * 2 + (tombstone and 1 or 0)
  return varint(tag) .. varint(tombstone and 0 or len)
end

function Arena.open(platform, prefix, opts)
  opts = opts or {}
  if type(prefix) ~= 'string' or #prefix > 44 then
    return nil, 'invalid_prefix'
  end
  local chunk = math.floor(tonumber(opts.chunk) or 65536)
  local opts2 = {
    chunk = chunk,
    max_chunks = opts.max_chunks or 200,
    max_bytes = opts.max_bytes or chunk * (opts.max_chunks or 200),
    fresh = opts.fresh == true,
  }
  local chunks, err = Chunks.open(platform, prefix, opts2)
  if not chunks then
    return nil, err
  end
  local self =
    setmetatable({ chunks = chunks, records = {}, next_handle = 1, live_bytes = 0, frame_bytes = 0 }, Arena)
  if opts.scan ~= false then
    local ok, serr = self:scan()
    if not ok then
      return nil, serr
    end
  end
  return self
end

function Arena:_append_frame(handle, data, tombstone)
  local head = frame_head(handle, #data, tombstone)
  local start = self.chunks.used
  local ok, err = self.chunks:append(head .. (tombstone and '' or data))
  if not ok then
    return nil, err
  end
  return start, #head
end

function Arena:put(data)
  if type(data) ~= 'string' then
    return nil, 'invalid_data'
  end
  local handle = self.next_handle
  local start, head_len = self:_append_frame(handle, data, false)
  if not start then
    return nil, head_len
  end
  local rec = { offset = start + head_len, len = #data, frame_off = start, frame_len = head_len + #data }
  self.records[handle] = rec
  self.next_handle = handle + 1
  self.live_bytes = self.live_bytes + #data
  self.frame_bytes = self.frame_bytes + rec.frame_len
  return handle
end

function Arena:get(handle)
  local rec = self.records[handle]
  if not rec then
    return nil, 'not_found'
  end
  return self.chunks:read(rec.offset, rec.len)
end

function Arena:delete(handle)
  local rec = self.records[handle]
  if not rec then
    return false
  end
  local start, head_len = self:_append_frame(handle, '', true)
  if not start then
    return false, head_len
  end
  self.records[handle] = nil
  self.live_bytes = self.live_bytes - rec.len
  self.frame_bytes = self.frame_bytes - rec.frame_len
  return true
end

function Arena:scan()
  self.records = {}
  self.live_bytes, self.frame_bytes, self.next_handle = 0, 0, 1
  local chunks = self.chunks
  local used = chunks.used
  local pos, cache_index, cache = 0, nil, nil
  local function byte()
    if pos >= used then
      error('truncated frame', 0)
    end
    local ci = math.floor(pos / chunks.chunk) + 1
    if ci ~= cache_index then
      local data, err = chunks:read_chunk(ci)
      if not data then
        error(err or 'io_error', 0)
      end
      cache_index, cache = ci, data
    end
    local within = pos - (ci - 1) * chunks.chunk
    pos = pos + 1
    return cache:byte(within + 1)
  end
  local function uvarint()
    local value, factor = 0, 1
    for _ = 1, 5 do
      local b = byte()
      value = value + (b % 128) * factor
      if b < 128 then
        return value
      end
      factor = factor * 128
    end
    error('varint overflow', 0)
  end
  local ok, err = pcall(function()
    while pos < used do
      local start = pos
      local tag = uvarint()
      local len = uvarint()
      local handle = math.floor(tag / 2)
      local tombstone = tag % 2 == 1
      if handle < 1 or pos + len > used then
        error('corrupt frame', 0)
      end
      local payload = pos
      pos = pos + len
      if handle >= self.next_handle then
        self.next_handle = handle + 1
      end
      if tombstone then
        local old = self.records[handle]
        if old then
          self.live_bytes = self.live_bytes - old.len
          self.frame_bytes = self.frame_bytes - old.frame_len
          self.records[handle] = nil
        end
      else
        if self.records[handle] then
          error('duplicate handle', 0)
        end
        local rec = { offset = payload, len = len, frame_off = start, frame_len = pos - start }
        self.records[handle] = rec
        self.live_bytes = self.live_bytes + len
        self.frame_bytes = self.frame_bytes + rec.frame_len
        if handle >= self.next_handle then
          self.next_handle = handle + 1
        end
      end
    end
  end)
  if not ok then
    return nil, err
  end
  return true
end

function Arena:compact()
  local order = {}
  for handle, rec in pairs(self.records) do
    order[#order + 1] = { handle = handle, rec = rec }
  end
  table.sort(order, function(a, b)
    return a.rec.offset < b.rec.offset
  end)
  if #order == 0 then
    self.chunks:remove_all()
    self.records = {}
    self.live_bytes, self.frame_bytes = 0, 0
    return true
  end
  local chunks = self.chunks
  local temp, err = Chunks.open(self.chunks.platform, chunks.prefix .. '_c', {
    chunk = chunks.chunk,
    max_chunks = chunks.max_chunks,
    max_bytes = chunks.max_bytes,
    fresh = true,
  })
  if not temp then
    return nil, err
  end
  local updated = {}
  for _, item in ipairs(order) do
    local data, rerr = chunks:read(item.rec.offset, item.rec.len)
    if not data then
      temp:remove_all()
      return nil, rerr or 'io_error'
    end
    local handle = item.handle
    local head = frame_head(handle, #data, false)
    local start = temp.used
    local ok, aerr = temp:append(head .. data)
    if not ok then
      temp:remove_all()
      return nil, aerr or 'io_error'
    end
    updated[handle] = { offset = start + #head, len = #data, frame_off = start, frame_len = #head + #data }
  end
  local replaced, werr = chunks:replace_with(temp)
  temp:remove_all()
  if not replaced then
    return nil, werr or 'io_error'
  end
  self.records, self.live_bytes, self.frame_bytes = updated, 0, 0
  for _, rec in pairs(updated) do
    self.live_bytes = self.live_bytes + rec.len
    self.frame_bytes = self.frame_bytes + rec.frame_len
  end
  return true
end

function Arena:truncate(new_size)
  new_size = tonumber(new_size)
  if not new_size or new_size ~= math.floor(new_size) or new_size < 0 or new_size > self.chunks.used then
    return nil, 'out_of_range'
  end
  for _, rec in pairs(self.records) do
    if rec.frame_off < new_size and rec.frame_off + rec.frame_len > new_size then
      return nil, 'partial_record'
    end
  end
  local dropped = {}
  for handle, rec in pairs(self.records) do
    if rec.frame_off >= new_size then
      dropped[#dropped + 1] = handle
    end
  end
  local ok, err = self.chunks:truncate(new_size)
  if not ok then
    return nil, err
  end
  for _, handle in ipairs(dropped) do
    local rec = self.records[handle]
    self.live_bytes = self.live_bytes - rec.len
    self.frame_bytes = self.frame_bytes - rec.frame_len
    self.records[handle] = nil
  end
  return true
end

function Arena:stats()
  local records = 0
  for _ in pairs(self.records) do
    records = records + 1
  end
  return {
    bytes = self.chunks.used,
    live_bytes = self.live_bytes,
    frame_bytes = self.frame_bytes,
    dead_bytes = self.chunks.used - self.frame_bytes,
    records = records,
    chunks = #self.chunks.sizes,
    ops = self.chunks.ops,
  }
end

return Arena
