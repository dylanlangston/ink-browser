-- Compact little-endian cursor and varint primitives for packed JS bytecode.
local IO = {}

IO.pack = string['pack']
IO.unpack = string['unpack']
IO.MAGIC = 'IBC1'
local MAX_UINT = 2147483647
local MAX_READ = 65536

local function fail(msg)
  error(msg, 0)
end

function IO.write_uvarint(parts, n)
  if type(n) ~= 'number' or n ~= math.floor(n) or n < 0 or n > MAX_UINT then
    fail('invalid uvarint')
  end
  repeat
    local b = n % 128
    n = math.floor(n / 128)
    if n > 0 then
      b = b + 128
    end
    parts[#parts + 1] = string.char(b)
  until n == 0
end

function IO.write_svarint(parts, n)
  if type(n) ~= 'number' or n ~= math.floor(n) then
    fail('invalid svarint')
  end
  local z = n >= 0 and n * 2 or -n * 2 - 1
  IO.write_uvarint(parts, z)
end

function IO.write_string(parts, s)
  if type(s) ~= 'string' then
    fail('string expected')
  end
  IO.write_uvarint(parts, #s)
  parts[#parts + 1] = s
end

function IO.write_number(parts, n)
  if type(n) ~= 'number' then
    fail('number expected')
  end
  if n == n and n ~= math.huge and n ~= -math.huge and n == math.floor(n) then
    if n >= -8388608 and n <= 8388607 then
      parts[#parts + 1] = '\0'
      IO.write_uvarint(parts, n >= 0 and n * 2 or -n * 2 - 1)
      return
    elseif n >= -2147483648 and n <= 2147483647 then
      parts[#parts + 1] = '\2' .. IO.pack('<i4', n)
      return
    end
  end
  parts[#parts + 1] = '\1' .. IO.pack('<d', n)
end

local Reader = {}
Reader.__index = Reader

local function chunk_reader(read_fn, size, chunk)
  if type(read_fn) ~= 'function' or type(size) ~= 'number' or size < 0 then
    fail('invalid bytecode source')
  end
  chunk = math.min(math.max(256, math.floor(tonumber(chunk) or 32768)), MAX_READ)
  return setmetatable({
    kind = 'chunk',
    read_fn = read_fn,
    size = size,
    chunk = chunk,
    pos = 1,
    buf = '',
    buf_at = 0,
  }, Reader)
end

function IO.chunk_reader(read_fn, size, chunk)
  return chunk_reader(read_fn, size, chunk)
end

function IO.reader(src)
  if type(src) == 'string' then
    return setmetatable({ kind = 'string', data = src, size = #src, pos = 1 }, Reader)
  end
  return src
end

local function ensure(r)
  if r.pos < 1 or r.pos > r.size then
    fail('truncated bytecode')
  end
  if r.pos >= r.buf_at + 1 and r.pos <= r.buf_at + #r.buf then
    return
  end
  local off = math.floor((r.pos - 1) / r.chunk) * r.chunk
  local want = math.min(r.chunk, r.size - off)
  local ok, data = pcall(r.read_fn, off, want)
  if not ok or type(data) ~= 'string' or data == '' then
    fail('bytecode read failed')
  end
  r.buf_at, r.buf = off, data
  if r.pos > r.buf_at + #r.buf then
    fail('bytecode read short')
  end
end

function Reader:byte()
  if self.kind == 'string' then
    if self.pos > self.size then
      fail('truncated bytecode')
    end
    local b = self.data:byte(self.pos)
    self.pos = self.pos + 1
    return b
  end
  ensure(self)
  local b = self.buf:byte(self.pos - self.buf_at)
  self.pos = self.pos + 1
  return b
end

function Reader:bytes(n)
  if type(n) ~= 'number' or n ~= math.floor(n) or n < 0 then
    fail('invalid byte length')
  end
  if self.pos + n - 1 > self.size then
    fail('truncated bytecode')
  end
  if n == 0 then
    return ''
  end
  if self.kind == 'string' then
    local out = self.data:sub(self.pos, self.pos + n - 1)
    self.pos = self.pos + n
    return out
  end
  if self.pos >= self.buf_at + 1 and self.pos + n - 1 <= self.buf_at + #self.buf then
    local off = self.pos - self.buf_at
    local out = self.buf:sub(off, off + n - 1)
    self.pos = self.pos + n
    return out
  end
  local parts, want = {}, n
  while want > 0 do
    ensure(self)
    local off = self.pos - self.buf_at
    local take = math.min(want, #self.buf - off + 1)
    parts[#parts + 1] = self.buf:sub(off, off + take - 1)
    self.pos = self.pos + take
    want = want - take
  end
  return table.concat(parts)
end

function Reader:skip(n)
  if type(n) ~= 'number' or n ~= math.floor(n) or n < 0 then
    fail('invalid byte length')
  end
  if self.pos + n - 1 > self.size then
    fail('truncated bytecode')
  end
  self.pos = self.pos + n
end

function Reader:uvarint()
  local result, factor = 0, 1
  for i = 1, 5 do
    local b = self:byte()
    result = result + (b % 128) * factor
    if b < 128 then
      if result > MAX_UINT then
        fail('varint overflow')
      end
      return result
    end
    factor = factor * 128
  end
  fail('varint overflow')
end

function Reader:svarint()
  local z = self:uvarint()
  if z % 2 == 0 then
    return math.floor(z / 2)
  end
  return -math.floor((z + 1) / 2)
end

function Reader:number()
  local tag = self:byte()
  if tag == 0 then
    local z = self:uvarint()
    if z % 2 == 0 then
      return math.floor(z / 2)
    end
    return -math.floor((z + 1) / 2)
  elseif tag == 1 then
    return IO.unpack('<d', self:bytes(8))
  elseif tag == 2 then
    return IO.unpack('<i4', self:bytes(4))
  end
  fail('invalid number tag')
end

function Reader:string()
  local len = self:uvarint()
  return self:bytes(len)
end

function Reader:eof()
  return self.pos > self.size
end

return IO
