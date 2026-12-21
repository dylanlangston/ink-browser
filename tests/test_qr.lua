local QR = dofile('src/qr.lua')

local function checksum(rows)
  local h = 0
  for _, row in ipairs(rows) do
    for i = 1, #row do
      h = (h * 131 + row:byte(i)) % 65521
    end
  end
  return h
end

local REF_V1 = {
  '111111100111101111111',
  '100000100101001000001',
  '101110100100001011101',
  '101110101111001011101',
  '101110101011101011101',
  '100000100010101000001',
  '111111101010101111111',
  '000000000111100000000',
  '110001110100100011000',
  '010111001000110001110',
  '001101100111011100110',
  '011011000010010111100',
  '100101111110000000010',
  '000000001010101011101',
  '111111101100100100110',
  '100000101011001001101',
  '101110100011001111011',
  '101110100110011110100',
  '101110100010110111111',
  '100000101001010111100',
  '111111101010101101010',
}

local REF_V2 = {
  '1111111001000000101111111',
  '1000001011011011001000001',
  '1011101001110011001011101',
  '1011101011010111101011101',
  '1011101000101000101011101',
  '1000001010100011101000001',
  '1111111010101010101111111',
  '0000000000001001000000000',
  '1111101111101110010101010',
  '1101010111000100110100010',
  '0000001101011001111111011',
  '1001100011110010010100001',
  '0010011101011110011110111',
  '1110010100101000110101010',
  '1000011110100001111111011',
  '1001000011010011010110001',
  '1010011000111100111110100',
  '0000000010011101100011000',
  '1111111011100110101010111',
  '1000001000010000100011000',
  '1011101010001111111110100',
  '1011101010110100101011111',
  '1011101010001110000001101',
  '1000001010011010110111001',
  '1111111011000110000111111',
}

local short = QR.encode('https://x.co')
check(short, 'short URL encodes')
eq(short.version, 1, 'short URL uses version 1')
eq(short.ecc, 'L', 'uses level L error correction')
eq(short.size, 21, 'version 1 is 21 modules')
eq(short.mask, 5, 'reference mask selected')
eq(table.concat(short.rows, '\n'), table.concat(REF_V1, '\n'), 'version 1 matrix matches known vector')

local portal = QR.encode('https://www.wikipedia.org/')
check(portal, 'portal URL encodes')
eq(portal.version, 2, 'portal URL uses version 2')
eq(portal.size, 25, 'version 2 is 25 modules')
eq(portal.mask, 2, 'reference mask selected for version 2')
eq(table.concat(portal.rows, '\n'), table.concat(REF_V2, '\n'), 'version 2 matrix matches known vector')

eq(QR.encode(string.rep('a', 17)).version, 1, '17 bytes fit version 1-L')
eq(QR.encode(string.rep('a', 18)).version, 2, '18 bytes need version 2-L')
eq(QR.encode(string.rep('a', 230)).version, 9, '230 bytes fit version 9-L')
eq(QR.encode(string.rep('a', 231)).version, 10, '231 bytes need version 10-L')

local too_long, reason = QR.encode(string.rep('a', 521))
eq(too_long, nil, 'oversized URL rejected')
eq(reason, 'too_long', 'oversized URL reports too_long')
local empty, empty_reason = QR.encode('')
eq(empty, nil, 'empty URL rejected')
eq(empty_reason, 'empty', 'empty URL reports empty')

local vectors = {
  { 140, 7, 45, 51270 },
  { 250, 10, 57, 58956 },
  { 500, 15, 77, 55049 },
  { 520, 15, 77, 37449 },
}
for _, case in ipairs(vectors) do
  local url = 'https://example.org/' .. string.rep('a', case[1] - 20)
  local code = QR.encode(url)
  check(code, 'long URL encodes')
  eq(code.version, case[2], 'version selection at ' .. case[1] .. ' bytes')
  eq(code.size, case[3], 'matrix size for version ' .. case[2])
  eq(checksum(code.rows), case[4], 'full matrix checksum at ' .. case[1] .. ' bytes')
end

local v7 = QR.encode('https://example.org/' .. string.rep('a', 120))
local function dark(q, r, c)
  return q.rows[r + 1]:sub(c + 1, c + 1) == '1'
end
local function finder(q, r0, c0)
  for r = 0, 6 do
    for c = 0, 6 do
      local expected = r == 0 or r == 6 or c == 0 or c == 6 or (r >= 2 and r <= 4 and c >= 2 and c <= 4)
      if dark(q, r0 + r, c0 + c) ~= expected then
        return false
      end
    end
  end
  return true
end
check(finder(v7, 0, 0), 'top-left finder pattern')
check(finder(v7, 0, v7.size - 7), 'top-right finder pattern')
check(finder(v7, v7.size - 7, 0), 'bottom-left finder pattern')
check(dark(v7, v7.size - 8, 8), 'dark module present')
for c = 8, v7.size - 9 do
  eq(dark(v7, 6, c), c % 2 == 0, 'horizontal timing module at column ' .. c)
end
for r = 8, v7.size - 9 do
  eq(dark(v7, r, 6), r % 2 == 0, 'vertical timing module at row ' .. r)
end
check(dark(v7, 22, 22), 'alignment pattern centre')
check(dark(v7, 20, 22), 'alignment pattern outer ring')
