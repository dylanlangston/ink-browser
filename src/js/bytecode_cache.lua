local Bytecode = dofile('src/js/bytecode.lua')

local Cache = {}
Cache.__index = Cache

Cache.MAGIC = 'IJC1'
Cache.VERSION = 1
Cache.INDEX = 'jscache.idx'
Cache.INDEX_MAGIC = Cache.MAGIC .. '\t' .. tostring(Cache.VERSION)
Cache.FILE_PATTERN = '^jsc_[sm][hc]%x+%.bin$'
Cache.TEMP_PATTERN = '^jsc_[sm][hc]%x+%.bin%.tmp$'
Cache.INDEX_TEMP_PATTERN = '^jscache%.idx%.tmp$'
Cache.BLOCK = 32768
Cache.MAX_KEY = 72
Cache.MAX_ENTRIES = 8
Cache.MAX_TOTAL_BYTES = 524288
Cache.MAX_ENTRY_BYTES = 262144
Cache.MAX_INDEX = 8192
Cache.MAX_INSTRUCTIONS = 80000
Cache.READ_CHUNK = 65536

local function native_sha256(ctx, data)
  local hash = type(ctx) == 'table' and ctx.hash
  if type(hash) ~= 'table' or type(hash.sha256) ~= 'function' then
    return nil
  end
  local ok, digest = pcall(hash.sha256, hash, data)
  if ok and type(digest) == 'string' and #digest == 32 then
    return digest
  end
  return nil
end

local function checksum32(ctx, data)
  local hash = type(ctx) == 'table' and ctx.hash
  if type(hash) == 'table' then
    if type(hash.crc32) == 'function' then
      local ok, n = pcall(hash.crc32, hash, data)
      if
        ok
        and type(n) == 'number'
        and n == n
        and n == math.floor(n)
        and n >= -2147483648
        and n < 4294967296
      then
        local b0 = n % 256
        local q = (n - b0) / 256
        local b1 = q % 256
        q = (q - b1) / 256
        local b2 = q % 256
        q = (q - b2) / 256
        local b3 = q % 256
        return string.char(b3, b2, b1, b0)
      end
    end
    if type(hash.sha256) == 'function' then
      local digest = native_sha256(ctx, data)
      if digest then
        return digest:sub(1, 4)
      end
    end
  end
  local a, b = 1, 0
  local byte = string.byte
  for i = 1, #data do
    a = a + byte(data, i)
    if a >= 65521 then
      a = a - 65521
    end
    b = b + a
    if b >= 65521 then
      b = b - 65521
    end
  end
  return string.char(math.floor(b / 256) % 256, b % 256, math.floor(a / 256) % 256, a % 256)
end

local function files_size(ctx, name)
  if not (ctx and ctx.files and name) then
    return 0
  end
  local ok, size = pcall(function()
    return ctx.files:size(name)
  end)
  if not ok then
    return 0
  end
  return tonumber(size) or 0
end

local function files_list(ctx)
  if not (ctx and ctx.files) then
    return {}
  end
  local ok, names = pcall(function()
    return ctx.files:list()
  end)
  if not ok or type(names) ~= 'table' then
    return {}
  end
  return names
end

local function files_remove(ctx, name)
  if ctx and ctx.files and name then
    pcall(function()
      ctx.files:remove(name)
    end)
  end
end

local function files_read(ctx, name, offset, len)
  if not (ctx and ctx.files and name) then
    return nil, 'io_error'
  end
  local ok, data, err = pcall(function()
    return ctx.files:read(name, offset, len)
  end)
  if not ok then
    return nil, 'io_error'
  end
  if type(data) ~= 'string' then
    return nil, err or 'io_error'
  end
  return data
end

local function files_write(ctx, name, data, append)
  if not (ctx and ctx.files and name) then
    return false
  end
  local ok, res
  if append then
    ok, res = pcall(function()
      return ctx.files:append(name, data)
    end)
  else
    ok, res = pcall(function()
      return ctx.files:write(name, data)
    end)
  end
  return ok and res ~= false
end

local HEX = {}
for i = 0, 255 do
  HEX[i] = string.format('%02x', i)
end

local function to_hex(s)
  local out = {}
  for i = 1, #s do
    out[i] = HEX[s:byte(i)]
  end
  return table.concat(out)
end

local function text_digest(ctx, text, sha_ok)
  if type(text) ~= 'string' then
    return nil
  end
  if sha_ok then
    local digest = native_sha256(ctx, text)
    if digest then
      return to_hex(digest)
    end
  end
  local crc = checksum32(ctx, text)
  if type(crc) == 'string' and #crc == 4 then
    return to_hex(crc)
  end
  return nil
end

local function count_instructions(chunk)
  local count = 0
  local function walk(c)
    count = count + #(c.code or {})
    for _, v in ipairs(c.consts or {}) do
      if type(v) == 'table' and type(v.code) == 'table' then
        walk(v)
      end
    end
  end
  walk(chunk)
  return count
end

function Cache.new(ctx, opts)
  opts = opts or {}
  local max_entries = math.floor(tonumber(opts.max_entries) or Cache.MAX_ENTRIES)
  local max_entry = math.floor(tonumber(opts.max_entry_bytes) or Cache.MAX_ENTRY_BYTES)
  local max_total = math.floor(tonumber(opts.max_total_bytes) or Cache.MAX_TOTAL_BYTES)
  local max_index = math.floor(tonumber(opts.max_index) or Cache.MAX_INDEX)
  return setmetatable({
    ctx = ctx,
    max_entries = math.max(0, max_entries),
    max_total_bytes = math.max(0, max_total),
    max_entry_bytes = math.max(0, max_entry),
    max_index = math.max(0, max_index),
    max_instructions = math.floor(tonumber(opts.max_instructions) or Cache.MAX_INSTRUCTIONS),
    entries = {},
    count = 0,
    total = 0,
    seq = 0,
    loaded = false,
    sha_ok = nil,
    counters = { hits = 0, misses = 0, stores = 0, evictions = 0, corrupt = 0, errors = 0 },
  }, Cache)
end

function Cache:_read_all(name, max_bytes)
  local size = files_size(self.ctx, name)
  if size <= 0 or size > max_bytes then
    return nil, 'size'
  end
  local parts, at = {}, 0
  while at < size do
    local want = math.min(Cache.READ_CHUNK, size - at)
    local data, err = files_read(self.ctx, name, at, want)
    if type(data) ~= 'string' or data == '' then
      return nil, err or 'read_failed'
    end
    if #data > want then
      data = data:sub(1, want)
    end
    parts[#parts + 1] = data
    at = at + #data
  end
  local out = table.concat(parts)
  if #out ~= size then
    return nil, 'short_read'
  end
  return out
end

function Cache:_write_chunks(name, data, max_bytes)
  if type(data) ~= 'string' then
    return false, 'invalid_data'
  end
  if max_bytes and #data > max_bytes then
    return false, 'too_large'
  end
  local tmp = name .. '.tmp'
  files_remove(self.ctx, tmp)
  local at = 1
  while at <= #data do
    local part = data:sub(at, at + Cache.READ_CHUNK - 1)
    if not files_write(self.ctx, tmp, part, at > 1) then
      files_remove(self.ctx, tmp)
      return false, 'write_failed'
    end
    at = at + #part
  end
  if files_size(self.ctx, tmp) ~= #data then
    files_remove(self.ctx, tmp)
    return false, 'short_write'
  end
  files_remove(self.ctx, name)
  at = 1
  while at <= #data do
    local part = data:sub(at, at + Cache.READ_CHUNK - 1)
    if not files_write(self.ctx, name, part, at > 1) then
      files_remove(self.ctx, name)
      files_remove(self.ctx, tmp)
      return false, 'write_failed'
    end
    at = at + #part
  end
  if files_size(self.ctx, name) ~= #data then
    files_remove(self.ctx, name)
    files_remove(self.ctx, tmp)
    return false, 'short_write'
  end
  files_remove(self.ctx, tmp)
  return true
end

function Cache:_drop_entry(key, persist)
  local entry = self.entries[key]
  if not entry then
    return false
  end
  self.entries[key] = nil
  self.count = self.count - 1
  self.total = self.total - (entry.size or 0)
  files_remove(self.ctx, entry.file)
  if persist then
    self:_persist()
  end
  return true
end

function Cache:_persist()
  local list = {}
  for _, entry in pairs(self.entries) do
    list[#list + 1] = entry
  end
  table.sort(list, function(a, b)
    return (a.seq or 0) < (b.seq or 0)
  end)
  if #list == 0 then
    files_remove(self.ctx, Cache.INDEX)
    files_remove(self.ctx, Cache.INDEX .. '.tmp')
    return true
  end
  local lines = { Cache.INDEX_MAGIC }
  for _, entry in ipairs(list) do
    local fields = { entry.key, entry.file, tostring(entry.size), tostring(entry.seq or 0) }
    if entry.url_tag and entry.meta_tag and entry.source_len then
      fields[#fields + 1] = entry.url_tag
      fields[#fields + 1] = entry.meta_tag
      fields[#fields + 1] = tostring(entry.source_len)
    end
    lines[#lines + 1] = table.concat(fields, '\t')
  end
  local text = table.concat(lines, '\n') .. '\n'
  if #text > self.max_index then
    return false
  end
  local ok = self:_write_chunks(Cache.INDEX, text, self.max_index)
  return ok == true
end

function Cache:_load()
  local names = files_list(self.ctx)
  for _, name in ipairs(names) do
    if
      type(name) == 'string'
      and (name:match(Cache.TEMP_PATTERN) or name:match(Cache.INDEX_TEMP_PATTERN))
    then
      files_remove(self.ctx, name)
    end
  end
  local entries = {}
  local seq = 0
  local size = files_size(self.ctx, Cache.INDEX)
  if size > 0 and size <= self.max_index then
    local text = self:_read_all(Cache.INDEX, self.max_index)
    if type(text) == 'string' then
      local lines = {}
      for line in text:gmatch('[^\n]+') do
        lines[#lines + 1] = line
      end
      if lines[1] == Cache.INDEX_MAGIC then
        for i = 2, #lines do
          local key, file, esize, eseq, extra = lines[i]:match('^([^\t]+)\t([^\t]+)\t(%d+)\t(%d+)(.*)$')
          local n = tonumber(esize)
          local sq = tonumber(eseq) or 0
          local url_tag, meta_tag, source_len = nil, nil, nil
          if extra and extra ~= '' then
            local ut, mt, sl = extra:match('^\t(%x+)\t(%x+)\t(%d+)$')
            if ut and mt and sl then
              url_tag, meta_tag, source_len = ut, mt, tonumber(sl)
            end
          end
          if
            key
            and #key <= Cache.MAX_KEY
            and key:match('^[sm][hc]%x+$')
            and file == 'jsc_' .. key .. '.bin'
            and n
            and n > 0
            and n <= self.max_entry_bytes
            and files_size(self.ctx, file) == n
            and not entries[key]
            and (extra == '' or (url_tag and meta_tag and source_len))
          then
            entries[key] = {
              key = key,
              file = file,
              size = n,
              seq = sq,
              url_tag = url_tag,
              meta_tag = meta_tag,
              source_len = source_len,
            }
            if sq > seq then
              seq = sq
            end
          end
        end
      else
        files_remove(self.ctx, Cache.INDEX)
      end
    else
      files_remove(self.ctx, Cache.INDEX)
    end
  elseif size > self.max_index then
    files_remove(self.ctx, Cache.INDEX)
  end
  local list = {}
  for _, entry in pairs(entries) do
    list[#list + 1] = entry
  end
  table.sort(list, function(a, b)
    return (a.seq or 0) < (b.seq or 0)
  end)
  local kept, count, total = {}, 0, 0
  for i = #list, 1, -1 do
    local entry = list[i]
    if count < self.max_entries and total + entry.size <= self.max_total_bytes then
      kept[entry.key] = entry
      count = count + 1
      total = total + entry.size
    else
      files_remove(self.ctx, entry.file)
    end
  end
  self.entries, self.count, self.total, self.seq = kept, count, total, seq
  names = files_list(self.ctx)
  for _, name in ipairs(names) do
    if type(name) == 'string' and name:match(Cache.FILE_PATTERN) then
      local found = false
      for _, entry in pairs(kept) do
        if entry.file == name then
          found = true
          break
        end
      end
      if not found then
        files_remove(self.ctx, name)
      end
    end
  end
  return true
end

function Cache:_ensure()
  if self.loaded then
    return true
  end
  self.loaded = true
  self.sha_ok = native_sha256(self.ctx, '') ~= nil
  return self:_load()
end

function Cache:_hasher(module, block)
  local ctx = self.ctx
  local kind = module and 'm' or 's'
  local use_sha = self.sha_ok == true
  local parts = {}
  local pending = ''
  local size = 0
  local failed = false
  block = math.max(256, math.floor(tonumber(block) or Cache.BLOCK))
  local hasher = { failed = false }
  local function emit(data)
    if failed or data == '' then
      return true
    end
    if use_sha then
      local digest = native_sha256(ctx, data)
      if digest then
        parts[#parts + 1] = digest
        return true
      end
    else
      local crc = checksum32(ctx, data)
      if type(crc) == 'string' and #crc == 4 then
        parts[#parts + 1] = crc
        return true
      end
    end
    failed = true
    hasher.failed = true
    return false
  end
  hasher.update = function(_, data)
    if failed or type(data) ~= 'string' or data == '' then
      return not failed
    end
    size = size + #data
    local at, len = 1, #data
    while at <= len do
      if pending == '' and len - at + 1 >= block then
        if not emit(data:sub(at, at + block - 1)) then
          return false
        end
        at = at + block
      else
        local take = math.min(block - #pending, len - at + 1)
        pending = pending .. data:sub(at, at + take - 1)
        at = at + take
        if #pending >= block then
          if not emit(pending) then
            return false
          end
          pending = ''
        end
      end
    end
    return true
  end
  hasher.finish = function(_)
    if failed then
      return nil
    end
    if pending ~= '' then
      if not emit(pending) then
        return nil
      end
      pending = ''
    end
    if size <= 0 then
      return nil
    end
    local joined = table.concat(parts) .. '\0' .. string.format('%x', size)
    if use_sha then
      local digest = native_sha256(ctx, joined)
      if digest then
        return kind .. 'h' .. to_hex(digest)
      end
      return nil
    end
    local crc = checksum32(ctx, joined)
    if type(crc) == 'string' and #crc == 4 then
      return kind .. 'c' .. string.format('%x', size) .. to_hex(crc)
    end
    return nil
  end
  return hasher
end

function Cache:stream_hasher(module)
  self:_ensure()
  return self:_hasher(module == true)
end

function Cache:source_key(source, module)
  if type(source) ~= 'string' then
    return nil
  end
  self:_ensure()
  local hasher = self:_hasher(module == true)
  if not hasher:update(source) then
    return nil
  end
  return hasher:finish()
end

function Cache:_meta_tags(url, module, validator, raw_size)
  local url_tag = text_digest(self.ctx, url, self.sha_ok == true)
  if not url_tag then
    return nil, nil
  end
  local body = (module == true and 'm' or 's') .. '\0' .. tostring(raw_size) .. '\0' .. tostring(validator)
  local meta_tag = text_digest(self.ctx, body, self.sha_ok == true)
  return url_tag, meta_tag
end

function Cache:lookup_url(url, module, validator, raw_size)
  if type(url) ~= 'string' or url == '' or type(validator) ~= 'string' or validator == '' then
    return nil
  end
  raw_size = math.floor(tonumber(raw_size) or 0)
  if raw_size <= 0 then
    return nil
  end
  self:_ensure()
  local url_tag, meta_tag = self:_meta_tags(url, module, validator, raw_size)
  if not url_tag or not meta_tag then
    return nil
  end
  for key, entry in pairs(self.entries) do
    if entry.url_tag == url_tag and entry.meta_tag == meta_tag and type(entry.source_len) == 'number' then
      return key, entry.source_len
    end
  end
  return nil
end

function Cache:remember_url(key, url, module, validator, raw_size, source_len)
  if
    type(key) ~= 'string'
    or type(url) ~= 'string'
    or url == ''
    or type(validator) ~= 'string'
    or validator == ''
  then
    return false
  end
  raw_size = math.floor(tonumber(raw_size) or 0)
  source_len = math.floor(tonumber(source_len) or 0)
  if raw_size <= 0 or source_len <= 0 then
    return false
  end
  self:_ensure()
  local entry = self.entries[key]
  if not entry then
    return false
  end
  local url_tag, meta_tag = self:_meta_tags(url, module, validator, raw_size)
  if not url_tag or not meta_tag then
    return false
  end
  if entry.url_tag == url_tag and entry.meta_tag == meta_tag and entry.source_len == source_len then
    return true
  end
  entry.url_tag, entry.meta_tag, entry.source_len = url_tag, meta_tag, source_len
  self:_persist()
  return true
end

function Cache:_decode(blob, want_key, opts)
  if type(blob) ~= 'string' or #blob < 14 then
    return nil, 'truncated'
  end
  if blob:sub(1, 4) ~= Cache.MAGIC then
    return nil, 'bad_format'
  end
  if blob:byte(5) ~= Cache.VERSION then
    return nil, 'bad_version'
  end
  local z1 = blob:find('\0', 6, true)
  if not z1 or z1 - 6 > Cache.MAX_KEY then
    return nil, 'bad_header'
  end
  local key = blob:sub(6, z1 - 1)
  if key ~= want_key then
    return nil, 'key_mismatch'
  end
  local z2 = blob:find('\0', z1 + 1, true)
  if not z2 then
    return nil, 'bad_header'
  end
  local inst = tonumber(blob:sub(z1 + 1, z2 - 1))
  if not inst or inst < 0 or inst ~= math.floor(inst) then
    return nil, 'bad_header'
  end
  if z2 + 4 > #blob then
    return nil, 'truncated'
  end
  local stored_crc = blob:sub(z2 + 1, z2 + 4)
  local payload = blob:sub(z2 + 5)
  if #payload == 0 then
    return nil, 'empty'
  end
  local actual = checksum32(self.ctx, payload)
  if type(actual) ~= 'string' or #actual ~= 4 or actual ~= stored_crc then
    return nil, 'checksum_mismatch'
  end
  local limit = (opts and tonumber(opts.max_instructions)) or self.max_instructions
  if not limit or inst > limit then
    return nil, 'too_large'
  end
  local ok, chunk = pcall(Bytecode.decode, payload)
  if not ok or type(chunk) ~= 'table' or type(chunk.code) ~= 'table' then
    return nil, 'bad_bytecode'
  end
  if count_instructions(chunk) ~= inst then
    return nil, 'instruction_mismatch'
  end
  return chunk
end

function Cache:get_key(key, opts)
  if type(key) ~= 'string' or key == '' or #key > Cache.MAX_KEY then
    return nil, 'invalid_key'
  end
  self:_ensure()
  local entry = self.entries[key]
  if not entry then
    self.counters.misses = self.counters.misses + 1
    return nil, 'miss'
  end
  local blob, rerr = self:_read_all(entry.file, self.max_entry_bytes)
  if type(blob) ~= 'string' then
    self.counters.errors = self.counters.errors + 1
    self:_drop_entry(key, true)
    return nil, rerr or 'read_failed'
  end
  if #blob ~= entry.size then
    self.counters.corrupt = self.counters.corrupt + 1
    self:_drop_entry(key, true)
    return nil, 'size_mismatch'
  end
  local chunk, reason = self:_decode(blob, key, opts)
  if not chunk then
    self.counters.corrupt = self.counters.corrupt + 1
    self:_drop_entry(key, true)
    return nil, reason
  end
  self.seq = self.seq + 1
  entry.seq = self.seq
  self.counters.hits = self.counters.hits + 1
  return chunk
end

function Cache:_evict_for(need_count, need_bytes, keep_key)
  while self.count + need_count > self.max_entries or self.total + need_bytes > self.max_total_bytes do
    local oldest_key, oldest = nil, nil
    for key, entry in pairs(self.entries) do
      if key ~= keep_key and (not oldest or (entry.seq or 0) < (oldest.seq or 0)) then
        oldest_key, oldest = key, entry
      end
    end
    if not oldest then
      break
    end
    self:_drop_entry(oldest_key, false)
    self.counters.evictions = self.counters.evictions + 1
  end
  return self.count + need_count <= self.max_entries and self.total + need_bytes <= self.max_total_bytes
end

function Cache:put_key(key, chunk, opts)
  if type(key) ~= 'string' or key == '' or #key > Cache.MAX_KEY or type(chunk) ~= 'table' then
    return false, 'invalid'
  end
  self:_ensure()
  local inst = count_instructions(chunk)
  local limit = (opts and tonumber(opts.max_instructions)) or self.max_instructions
  if not limit or inst > limit then
    return false, 'too_large'
  end
  local ok, payload = pcall(Bytecode.encode, chunk)
  if not ok or type(payload) ~= 'string' or payload == '' then
    return false, 'encode_failed'
  end
  local head = Cache.MAGIC .. string.char(Cache.VERSION) .. key .. '\0' .. tostring(inst) .. '\0'
  local crc = checksum32(self.ctx, payload)
  if type(crc) ~= 'string' or #crc ~= 4 then
    return false, 'checksum_failed'
  end
  local record = head .. crc .. payload
  if #record > self.max_entry_bytes or #record > self.max_total_bytes then
    return false, 'too_large'
  end
  if self.entries[key] then
    self:_drop_entry(key, false)
  end
  if not self:_evict_for(1, #record, key) then
    return false, 'capacity'
  end
  local file = 'jsc_' .. key .. '.bin'
  local wrote, werr = self:_write_chunks(file, record, self.max_entry_bytes)
  if not wrote then
    self.counters.errors = self.counters.errors + 1
    files_remove(self.ctx, file)
    return false, werr or 'write_failed'
  end
  self.seq = self.seq + 1
  local entry = { key = key, file = file, size = #record, seq = self.seq }
  self.entries[key] = entry
  self.count = self.count + 1
  self.total = self.total + #record
  self.counters.stores = self.counters.stores + 1
  self:_persist()
  return true
end

function Cache:get(source, opts)
  local key = self:source_key(source, opts and opts.module)
  if not key then
    return nil, 'no_key'
  end
  return self:get_key(key, opts)
end

function Cache:put(source, opts, chunk)
  local key = self:source_key(source, opts and opts.module)
  if not key then
    return false, 'no_key'
  end
  return self:put_key(key, chunk, opts)
end

function Cache:stats()
  return {
    entries = self.count,
    bytes = self.total,
    seq = self.seq,
    hits = self.counters.hits,
    misses = self.counters.misses,
    stores = self.counters.stores,
    evictions = self.counters.evictions,
    corrupt = self.counters.corrupt,
    errors = self.counters.errors,
  }
end

return Cache
