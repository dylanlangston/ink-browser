local Bytecode = dofile('src/js/bytecode.lua')

local Store = {}
Store.MAGIC = 'IBS1'
local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local B64_INDEX = {}
for i = 1, #B64 do
  B64_INDEX[B64:sub(i, i)] = i - 1
end

local function b64encode(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    local x = math.floor(n / 262144) % 64
    local y = math.floor(n / 4096) % 64
    local z = math.floor(n / 64) % 64
    local w = n % 64
    out[#out + 1] = B64:sub(x + 1, x + 1)
    out[#out + 1] = B64:sub(y + 1, y + 1)
    out[#out + 1] = b and B64:sub(z + 1, z + 1) or '='
    out[#out + 1] = c and B64:sub(w + 1, w + 1) or '='
  end
  return table.concat(out)
end

local function b64decode(s)
  if #s % 4 ~= 0 then
    return nil
  end
  local out = {}
  local i, n = 1, #s
  while i <= n do
    local a = B64_INDEX[s:sub(i, i)]
    local b = B64_INDEX[s:sub(i + 1, i + 1)]
    local cch = s:sub(i + 2, i + 2)
    local dch = s:sub(i + 3, i + 3)
    local c = cch ~= '=' and B64_INDEX[cch] or nil
    local d = dch ~= '=' and B64_INDEX[dch] or nil
    if a == nil or b == nil then
      return nil
    end
    if cch == '=' and dch ~= '=' then
      return nil
    end
    if c ~= nil and d == nil and dch ~= '=' then
      return nil
    end
    out[#out + 1] = string.char(a * 4 + math.floor(b / 16))
    if c then
      out[#out + 1] = string.char((b % 16) * 16 + math.floor(c / 4))
      if d then
        out[#out + 1] = string.char((c % 4) * 64 + d)
      end
    end
    i = i + 4
  end
  return table.concat(out)
end

Store.b64encode = b64encode
Store.b64decode = b64decode

local function digest_of(platform, payload)
  if not platform then
    return nil
  end
  local digest = platform:hash_sha256(payload)
  if type(digest) == 'string' and #digest == 32 then
    return digest
  end
  return nil
end

function Store.pack(platform, chunk, opts)
  opts = opts or {}
  local payload = Bytecode.encode(chunk)
  local digest = not opts.no_digest and digest_of(platform, payload) or nil
  local flags = digest and 1 or 0
  local raw = Store.MAGIC .. string.char(flags) .. (digest or '') .. payload
  if opts.base64 then
    local text
    if platform then
      text = platform:base64_encode(raw)
    end
    return text or b64encode(raw)
  end
  return raw
end

function Store.open(platform, blob)
  if type(blob) ~= 'string' or #blob < 5 then
    return nil, 'invalid_blob'
  end
  local raw = blob
  if raw:sub(1, 4) ~= Store.MAGIC then
    local decoded
    if platform then
      decoded = platform:base64_decode(raw)
    end
    if type(decoded) ~= 'string' then
      decoded = b64decode(raw)
    end
    if not decoded then
      return nil, 'decode_failed'
    end
    raw = decoded
  end
  if raw:sub(1, 4) ~= Store.MAGIC then
    return nil, 'bad_magic'
  end
  local flags = raw:byte(5)
  local pos = 6
  local payload
  if flags % 2 == 1 then
    local digest = raw:sub(pos, pos + 31)
    if #digest ~= 32 then
      return nil, 'truncated'
    end
    pos = pos + 32
    payload = raw:sub(pos)
    local actual = digest_of(platform, payload)
    if not actual then
      return nil, 'hash_unavailable'
    elseif actual ~= digest then
      return nil, 'checksum_mismatch'
    end
  else
    payload = raw:sub(pos)
  end
  local ok, chunk = pcall(Bytecode.decode, payload)
  if not ok then
    return nil, tostring(chunk)
  end
  return chunk
end

return Store
