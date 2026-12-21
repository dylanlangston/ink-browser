-- Streaming toolkit over ctx.files: chunked readers/writers, pull iterators,
-- cancellation tokens and progress callbacks. Never reads or writes more than
-- Stream.CHUNK at a time (the host caps one read at 64 KB).
local Stream = {}

Stream.CHUNK = 32768
Stream.MAX_READ = 65536

Stream.token = function()
  return { cancelled = false }
end

Stream.collect = function(ctx)
  if ctx and ctx.gc and ctx.gc.collect then
    pcall(ctx.gc.collect, ctx.gc)
  end
end

Stream.cancel = function(token)
  if token then
    token.cancelled = true
  end
end

Stream.Reader = {}
Stream.Reader.__index = Stream.Reader

Stream.reader = function(ctx, name, opts)
  opts = opts or {}
  local size = 0
  pcall(function()
    size = tonumber(ctx.files:size(name) or 0)
  end)
  local chunk = math.min(opts.chunk or Stream.CHUNK, Stream.MAX_READ)
  return setmetatable({
    ctx = ctx,
    name = name,
    size = size,
    pos = 0,
    chunk = chunk,
    buf = '',
    buf_at = 0,
    token = opts.token,
    on_progress = opts.on_progress,
    last_report = -1,
  }, Stream.Reader)
end

local function stopped(self)
  if self.token and self.token.cancelled then
    return true
  end
  return false
end

function Stream.Reader:seek(pos)
  self.pos = math.max(0, math.min(tonumber(pos) or 0, self.size))
  return self
end

function Stream.Reader:tell()
  return self.pos
end

function Stream.Reader:eof()
  return self.pos >= self.size
end

function Stream.Reader:read(n)
  if stopped(self) then
    return nil, 'cancelled'
  end
  n = tonumber(n) or self.chunk
  n = math.min(n, Stream.MAX_READ)
  if self.pos >= self.size or n < 1 then
    return nil
  end
  local first, out, nout = nil, nil, 0
  local want, got = n, 0
  while want > 0 do
    local at = self.pos
    if at < self.buf_at or at >= self.buf_at + #self.buf then
      local len = math.min(self.chunk, self.size - at)
      if len < 1 then
        break
      end
      local files = self.ctx.files
      local ok, data = pcall(files.read, files, self.name, at, len)
      if not ok or type(data) ~= 'string' or data == '' then
        break
      end
      self.buf, self.buf_at = data, at
    end
    local off = self.pos - self.buf_at + 1
    local take = math.min(want, #self.buf - off + 1)
    local piece = self.buf:sub(off, off + take - 1)
    if not first then
      first, got = piece, take
      self.pos = self.pos + take
      want = want - take
      if want == 0 then
        break
      end
    else
      if not out then
        out, nout = { first }, 1
      end
      nout = nout + 1
      out[nout] = piece
      self.pos = self.pos + take
      want = want - take
      got = got + take
    end
  end
  if got == 0 then
    return nil
  end
  if self.on_progress and self.size > 0 then
    local pct = math.floor(self.pos * 100 / self.size)
    if pct ~= self.last_report then
      self.last_report = pct
      pcall(self.on_progress, self.pos / self.size)
    end
  end
  if not out then
    return first
  end
  return table.concat(out, '', 1, nout)
end

function Stream.Reader:chunks()
  return function()
    return self:read(self.chunk)
  end
end

Stream.bytes = function(ctx, name, opts)
  opts = opts or {}
  local chunk = math.min(opts.chunk or Stream.CHUNK, Stream.MAX_READ)
  local size = 0
  pcall(function()
    size = tonumber(ctx.files:size(name) or 0)
  end)
  local obj = { ctx = ctx, name = name, length = size, chunk = chunk, win_start = 0, win = '' }
  function obj:size()
    return self.length
  end
  local function load(self, pos)
    if pos < 1 or pos > self.length then
      return
    end
    local start = math.floor((pos - 1) / self.chunk) * self.chunk + 1
    if start == self.win_start then
      return
    end
    local len = math.min(self.chunk, self.length - start + 1)
    local files = self.ctx.files
    local ok, data = pcall(files.read, files, self.name, start - 1, len)
    if not ok or type(data) ~= 'string' then
      data = ''
    end
    self.win_start, self.win = start, data
  end
  function obj:byte(pos)
    pos = tonumber(pos)
    if not pos or pos < 1 or pos > self.length then
      return nil
    end
    if pos < self.win_start or pos >= self.win_start + #self.win then
      load(self, pos)
    end
    return self.win:byte(pos - self.win_start + 1)
  end
  function obj:sub(a, b)
    a = math.max(1, tonumber(a) or 1)
    b = math.min(self.length, tonumber(b) or self.length)
    if b < a then
      return ''
    end
    if a >= self.win_start and b < self.win_start + #self.win then
      local off = a - self.win_start + 1
      return self.win:sub(off, off + b - a)
    end
    local parts, pos = {}, a
    while pos <= b do
      if pos < self.win_start or pos >= self.win_start + #self.win then
        load(self, pos)
      end
      local off = pos - self.win_start + 1
      local len = math.min(b - pos + 1, #self.win - off + 1)
      if len <= 0 then
        break
      end
      parts[#parts + 1] = self.win:sub(off, off + len - 1)
      pos = pos + len
    end
    return table.concat(parts)
  end
  return obj
end

Stream.Writer = {}
Stream.Writer.__index = Stream.Writer

Stream.writer = function(ctx, name, opts)
  opts = opts or {}
  local chunk = math.min(opts.chunk or Stream.CHUNK, Stream.MAX_READ)
  return setmetatable({
    ctx = ctx,
    name = name,
    chunk = chunk,
    parts = {},
    len = 0,
    written = 0,
    fresh = not opts.append,
    token = opts.token,
    on_progress = opts.on_progress,
  }, Stream.Writer)
end

function Stream.Writer:flush()
  if self.len == 0 then
    return true
  end
  local data = table.concat(self.parts)
  self.parts, self.len = {}, 0
  local files = self.ctx.files
  local ok, err
  if self.fresh then
    self.fresh = false
    ok, err = pcall(files.write, files, self.name, data)
  else
    ok, err = pcall(files.append, files, self.name, data)
  end
  if not ok or err == false or err == nil then
    return nil, 'write_failed'
  end
  self.written = self.written + #data
  if self.on_progress then
    pcall(self.on_progress, self.written)
  end
  return true
end

function Stream.Writer:write(data)
  if self.token and self.token.cancelled then
    return nil, 'cancelled'
  end
  if type(data) ~= 'string' then
    return nil, 'invalid'
  end
  if data == '' then
    return true
  end
  local at, len = 1, #data
  while at <= len do
    if self.token and self.token.cancelled then
      return nil, 'cancelled'
    end
    local take = math.min(self.chunk - self.len, len - at + 1)
    if take <= 0 then
      local ok, err = self:flush()
      if not ok then
        return nil, err
      end
      take = math.min(self.chunk, len - at + 1)
    end
    local part = data:sub(at, at + take - 1)
    self.parts[#self.parts + 1] = part
    self.len = self.len + #part
    at = at + #part
    if self.len >= self.chunk then
      local ok, err = self:flush()
      if not ok then
        return nil, err
      end
    end
  end
  return true
end

function Stream.Writer:close()
  if self.token and self.token.cancelled then
    return nil, 'cancelled'
  end
  return self:flush()
end

Stream.copy = function(reader, writer, opts)
  opts = opts or {}
  local token = opts.token or reader.token or writer.token
  local total, last = 0, -1
  if opts.on_progress and reader.size and reader.size > 0 then
    pcall(opts.on_progress, 0)
  end
  while true do
    if token and token.cancelled then
      return nil, 'cancelled', total
    end
    local data = reader:read(opts.chunk or Stream.CHUNK)
    if not data then
      break
    end
    local ok = writer:write(data)
    if not ok then
      return nil, 'write_failed', total
    end
    total = total + #data
    if opts.on_progress and reader.size and reader.size > 0 then
      local pct = math.floor(total * 100 / reader.size)
      if pct ~= last then
        last = pct
        pcall(opts.on_progress, total / reader.size)
      end
    end
  end
  local ok = writer:close()
  if not ok then
    return nil, 'write_failed', total
  end
  return total
end

Stream.file_to_file = function(ctx, src, dst, opts)
  opts = opts or {}
  local reader = Stream.reader(ctx, src, opts)
  local writer = Stream.writer(ctx, dst, opts)
  return Stream.copy(reader, writer, opts)
end

Stream.fold = function(chunks, init, fn, token)
  local acc = init
  local i = 0
  while true do
    if token and token.cancelled then
      return nil, 'cancelled'
    end
    local chunk = chunks()
    if not chunk then
      break
    end
    i = i + 1
    acc = fn(acc, chunk, i)
  end
  return acc, nil, i
end

Stream.iter = function(chunks, fn, token)
  local pos, i = 0, 0
  while true do
    if token and token.cancelled then
      return nil, 'cancelled'
    end
    local chunk = chunks()
    if not chunk then
      break
    end
    i = i + 1
    local at = pos
    pos = pos + #chunk
    if fn(chunk, i, at) == false then
      break
    end
  end
  return pos
end

Stream.map = function(chunks, fn)
  return function()
    local chunk = chunks()
    if chunk then
      return fn(chunk)
    end
    return nil
  end
end

return Stream
