-- VP8 coefficient token decoder.
-- Luma blocks (0..15) and the Y2 block (16) land in a flat 17x16 table
-- reused for every macroblock; chroma tokens are parsed and discarded.

local Bool = dofile('src/image/vp8/bool.lua')
local Data = dofile('src/image/vp8/data.lua')

local Tokens = {}

local BANDS = Data.BANDS
local ZIGZAG = Data.ZIGZAG
local TREE = { -1, 2, -2, 4, -3, 6, 8, 12, -4, 10, -5, -6, 14, 16, -7, -8, 18, 20, -9, -10, -11, -12 }
local LEFT_CTX = { 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9 }
local ABOVE_CTX = { 1, 2, 3, 4, 1, 2, 3, 4, 1, 2, 3, 4, 1, 2, 3, 4, 5, 6, 5, 6, 7, 8, 7, 8, 9 }
local CAT_BASE = { 5, 7, 11, 19, 35, 67 }
local PCAT = { Data.PCAT1, Data.PCAT2, Data.PCAT3, Data.PCAT4, Data.PCAT5, Data.PCAT6 }
local get = Bool.get
local floor = math.floor
local NEXT = {}
for m = 0, 10 do
  local node = m + 1
  local i = 2 * m
  for bit = 0, 1 do
    local c = TREE[i + 1 + bit]
    if c > 0 then
      c = floor(c / 2) + 1
    end
    NEXT[node * 2 + bit] = c
  end
end
local BAND_BASE = {}
for kind = 0, 3 do
  local row = {}
  for c = 0, 15 do
    row[c + 1] = (kind * 8 + BANDS[c + 1]) * 33
  end
  BAND_BASE[kind] = row
end

local decode_block = function(bool, probs, kind, left, above, at, out, base, store)
  local t = left[LEFT_CTX[at + 1]] + above[ABOVE_CTX[at + 1]]
  local c = kind == 0 and 1 or 0
  local start = c
  local prev = false
  local hasval = false
  local bases = BAND_BASE[kind]
  while c < 16 do
    local pbase = bases[c + 1] + t * 11
    local node = prev and 2 or 1
    local token
    while true do
      local bit = get(bool, probs[pbase + node])
      node = NEXT[node * 2 + bit]
      if node <= 0 then
        token = -node
        break
      end
    end
    if token == 1 then
      break
    end
    if token ~= 2 then
      local value
      if token <= 6 then
        value = token - 2
      else
        local cat = token - 6
        local ps = PCAT[cat]
        local v = 0
        for j = 1, #ps do
          v = v * 2 + get(bool, ps[j])
        end
        value = CAT_BASE[cat] + v
      end
      if get(bool, 128) == 1 then
        value = -value
      end
      if store then
        out[base + ZIGZAG[c + 1] + 1] = value
        hasval = true
      end
    end
    if token == 2 then
      t, prev = 0, true
    elseif token == 3 then
      t, prev = 1, false
    else
      t, prev = 2, false
    end
    c = c + 1
  end
  return c ~= start, hasval
end

Tokens.mb = function(bool, mode, probs, left, above, coeffs, nz)
  coeffs = coeffs or {}
  for i = 1, 272 do
    coeffs[i] = 0
  end
  local i, stop, kind
  if mode ~= 4 then
    i, stop, kind = 24, 24, 1
  else
    i, stop, kind = 0, 16, 3
  end
  while true do
    local store = i < 16 or i == 24
    local base = i == 24 and 256 or i * 16
    local ctx_nz, hasval
    if store then
      ctx_nz, hasval = decode_block(bool, probs, kind, left, above, i, coeffs, base, true)
    else
      ctx_nz = decode_block(bool, probs, kind, left, above, i, coeffs, 0, false)
    end
    if nz then
      if i < 16 then
        nz[i + 1] = hasval
      elseif i == 24 then
        nz[17] = hasval
      end
    end
    local v = ctx_nz and 1 or 0
    local lc, ac = LEFT_CTX[i + 1], ABOVE_CTX[i + 1]
    left[lc], above[ac] = v, v
    i = i + 1
    if i == 25 then
      kind, i, stop = 0, 0, 16
    elseif i == 16 then
      kind, stop = 2, 24
    elseif i >= stop then
      return coeffs
    end
  end
end

Tokens.reset = function(left, above, mode)
  for i = 1, 8 do
    left[i], above[i] = 0, 0
  end
  if mode ~= 4 then
    left[9], above[9] = 0, 0
  end
end

return Tokens
