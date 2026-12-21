local Tables = dofile('src/qr/tables.lua')
local ReedSolomon = dofile('src/qr/reedsolomon.lua')

local Encode = {}

local function blocks_for(version)
  local spec = Tables.BLOCKS_L[version]
  local blocks = {}
  for i = 1, #spec, 3 do
    for _ = 1, spec[i] do
      blocks[#blocks + 1] = { total = spec[i + 1], data = spec[i + 2] }
    end
  end
  return blocks
end

local function data_capacity(version)
  local total = 0
  for _, block in ipairs(blocks_for(version)) do
    total = total + block.data
  end
  return total
end

Encode.data_capacity = data_capacity

function Encode.version_for(text)
  local len = #text
  for version = 1, Tables.MAX_VERSION do
    local count_bits = version < 10 and 8 or 16
    local needed = 4 + count_bits + len * 8
    if needed <= data_capacity(version) * 8 then
      return version
    end
  end
  return nil
end

local function put(buf, value, bits)
  for i = bits - 1, 0, -1 do
    local index = buf.nbits + 1
    local byte_index = math.floor((index - 1) / 8) + 1
    if not buf.bytes[byte_index] then
      buf.bytes[byte_index] = 0
    end
    if math.floor(value / 2 ^ i) % 2 == 1 then
      buf.bytes[byte_index] = buf.bytes[byte_index] + 2 ^ (7 - ((index - 1) % 8))
    end
    buf.nbits = index
  end
end

function Encode.codewords(text, version)
  local blocks = blocks_for(version)
  local capacity = data_capacity(version)
  local limit = capacity * 8
  local buf = { bytes = {}, nbits = 0 }
  put(buf, 4, 4)
  put(buf, #text, version < 10 and 8 or 16)
  for i = 1, #text do
    put(buf, string.byte(text, i), 8)
  end
  local term = math.min(4, limit - buf.nbits)
  if term > 0 then
    put(buf, 0, term)
  end
  local rem = buf.nbits % 8
  if rem ~= 0 then
    put(buf, 0, 8 - rem)
  end
  local fill = math.floor((limit - buf.nbits) / 8)
  for i = 0, fill - 1 do
    put(buf, i % 2 == 0 and 0xEC or 0x11, 8)
  end
  local dblocks, eblocks = {}, {}
  local max_d, max_e, offset = 0, 0, 1
  for i, block in ipairs(blocks) do
    local dc = {}
    for j = 1, block.data do
      dc[j] = buf.bytes[offset + j - 1]
    end
    offset = offset + block.data
    local ec_count = block.total - block.data
    local ec = ReedSolomon.ecc(dc, ec_count)
    dblocks[i], eblocks[i] = dc, ec
    max_d = math.max(max_d, #dc)
    max_e = math.max(max_e, #ec)
  end
  local out = {}
  for i = 1, max_d do
    for _, dc in ipairs(dblocks) do
      if i <= #dc then
        out[#out + 1] = dc[i]
      end
    end
  end
  for i = 1, max_e do
    for _, ec in ipairs(eblocks) do
      if i <= #ec then
        out[#out + 1] = ec[i]
      end
    end
  end
  return out
end

return Encode
