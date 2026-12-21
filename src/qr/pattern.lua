local Tables = dofile('src/qr/tables.lua')

local Pattern = {}

local G15 = 1335
local G18 = 7973
local G15_MASK = 21522

local function bitlen(x)
  local n = 0
  while x > 0 do
    n = n + 1
    x = math.floor(x / 2)
  end
  return n
end

local function bxor(a, b)
  local res, bit = 0, 1
  while a > 0 or b > 0 do
    if a % 2 ~= b % 2 then
      res = res + bit
    end
    a, b = math.floor(a / 2), math.floor(b / 2)
    bit = bit * 2
  end
  return res
end

local function rem_poly(value, gen)
  local d = value
  local gbits = bitlen(gen)
  while bitlen(d) >= gbits do
    d = bxor(d, gen * 2 ^ (bitlen(d) - gbits))
  end
  return d
end

local function format_bits(mask)
  local data = 8 + mask
  return bxor(data * 1024 + rem_poly(data * 1024, G15), G15_MASK)
end

local function version_bits(version)
  return version * 4096 + rem_poly(version * 4096, G18)
end

local function setup_probe(m, n, row, col)
  for r = -1, 7 do
    local rr = row + r
    if rr >= 0 and rr < n then
      for c = -1, 7 do
        local cc = col + c
        if cc >= 0 and cc < n then
          m[rr][cc] = (r >= 0 and r <= 6 and (c == 0 or c == 6))
            or (c >= 0 and c <= 6 and (r == 0 or r == 6))
            or (r >= 2 and r <= 4 and c >= 2 and c <= 4)
        end
      end
    end
  end
end

local function setup_alignment(m, version)
  local pos = Tables.ALIGN[version] or {}
  for i = 1, #pos do
    for j = 1, #pos do
      local row, col = pos[i], pos[j]
      if m[row][col] == nil then
        for dr = -2, 2 do
          for dc = -2, 2 do
            m[row + dr][col + dc] = (dr == -2 or dr == 2 or dc == -2 or dc == 2 or (dr == 0 and dc == 0))
          end
        end
      end
    end
  end
end

local function setup_timing(m, n)
  for r = 8, n - 9 do
    if m[r][6] == nil then
      m[r][6] = r % 2 == 0
    end
  end
  for c = 8, n - 9 do
    if m[6][c] == nil then
      m[6][c] = c % 2 == 0
    end
  end
end

local function setup_version(m, n, version)
  local bits = version_bits(version)
  for i = 0, 17 do
    local mod = math.floor(bits / 2 ^ i) % 2 == 1
    m[math.floor(i / 3)][i % 3 + n - 11] = mod
  end
  for i = 0, 17 do
    local mod = math.floor(bits / 2 ^ i) % 2 == 1
    m[i % 3 + n - 11][math.floor(i / 3)] = mod
  end
end

function Pattern.format(m, n, mask)
  local bits = format_bits(mask)
  for i = 0, 14 do
    local mod = math.floor(bits / 2 ^ i) % 2 == 1
    if i < 6 then
      m[i][8] = mod
    elseif i < 8 then
      m[i + 1][8] = mod
    else
      m[n - 15 + i][8] = mod
    end
  end
  for i = 0, 14 do
    local mod = math.floor(bits / 2 ^ i) % 2 == 1
    if i < 8 then
      m[8][n - i - 1] = mod
    elseif i < 9 then
      m[8][15 - i] = mod
    else
      m[8][15 - i - 1] = mod
    end
  end
  m[n - 8][8] = true
end

function Pattern.base(version, n)
  local m = {}
  for r = 0, n - 1 do
    m[r] = {}
  end
  setup_probe(m, n, 0, 0)
  setup_probe(m, n, n - 7, 0)
  setup_probe(m, n, 0, n - 7)
  setup_alignment(m, version)
  setup_timing(m, n)
  if version >= 7 then
    setup_version(m, n, version)
  end
  return m
end

return Pattern
