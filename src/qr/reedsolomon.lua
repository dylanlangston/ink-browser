local ReedSolomon = {}

local XOR4 = {}
for a = 0, 15 do
  local row = {}
  for b = 0, 15 do
    local x, y, bit, value = a, b, 1, 0
    for _ = 1, 4 do
      if x % 2 ~= y % 2 then
        value = value + bit
      end
      x, y, bit = math.floor(x / 2), math.floor(y / 2), bit * 2
    end
    row[b] = value
  end
  XOR4[a] = row
end

local function xor8(a, b)
  return XOR4[a % 16][b % 16] + XOR4[math.floor(a / 16)][math.floor(b / 16)] * 16
end

local EXP, LOG = {}, {}
for i = 0, 7 do
  EXP[i] = 2 ^ i
end
for i = 8, 254 do
  EXP[i] = xor8(xor8(EXP[i - 4], EXP[i - 5]), xor8(EXP[i - 6], EXP[i - 8]))
end
for i = 0, 254 do
  LOG[EXP[i]] = i
end
for i = 255, 510 do
  EXP[i] = EXP[i - 255]
end

local function gf_mul(a, b)
  if a == 0 or b == 0 then
    return 0
  end
  return EXP[LOG[a] + LOG[b]]
end

local GENERATORS = {}

local function generator(ec)
  local gen = GENERATORS[ec]
  if gen then
    return gen
  end
  gen = { 1 }
  for i = 0, ec - 1 do
    local next_gen = {}
    local factor = EXP[i]
    for j = 1, #gen + 1 do
      next_gen[j] = 0
    end
    for j = 1, #gen do
      next_gen[j] = xor8(next_gen[j], gen[j])
      next_gen[j + 1] = xor8(next_gen[j + 1], gf_mul(gen[j], factor))
    end
    gen = next_gen
  end
  GENERATORS[ec] = gen
  return gen
end

function ReedSolomon.ecc(data, ec)
  local gen = generator(ec)
  local rem = {}
  for j = 1, ec do
    rem[j] = 0
  end
  for i = 1, #data do
    local factor = xor8(data[i], rem[1])
    for j = 1, ec - 1 do
      rem[j] = rem[j + 1]
    end
    rem[ec] = 0
    if factor ~= 0 then
      for j = 1, ec do
        rem[j] = xor8(rem[j], gf_mul(gen[j + 1], factor))
      end
    end
  end
  return rem
end

return ReedSolomon
