local Data = {}

function Data.clone(src, n)
  local out = {}
  for r = 0, n - 1 do
    local row = {}
    local src_row = src[r]
    for c = 0, n - 1 do
      row[c] = src_row[c]
    end
    out[r] = row
  end
  return out
end

local function mask_bit(mask, i, j)
  if mask == 0 then
    return (i + j) % 2 == 0
  elseif mask == 1 then
    return i % 2 == 0
  elseif mask == 2 then
    return j % 3 == 0
  elseif mask == 3 then
    return (i + j) % 3 == 0
  elseif mask == 4 then
    return (math.floor(i / 2) + math.floor(j / 3)) % 2 == 0
  elseif mask == 5 then
    local p = i * j
    return (p % 2) + (p % 3) == 0
  elseif mask == 6 then
    local p = i * j
    return ((p % 2) + (p % 3)) % 2 == 0
  end
  local p = i * j
  return ((p % 3) + ((i + j) % 2)) % 2 == 0
end

function Data.map(m, n, data, mask)
  local inc, row = -1, n - 1
  local bit_index, byte_index = 7, 1
  local data_len = #data
  for col = n - 1, 1, -2 do
    local c0 = col
    if c0 <= 6 then
      c0 = c0 - 1
    end
    local cols = { c0, c0 - 1 }
    while true do
      for _, c in ipairs(cols) do
        if m[row][c] == nil then
          local dark = false
          if byte_index <= data_len then
            dark = math.floor(data[byte_index] / 2 ^ bit_index) % 2 == 1
          end
          if mask_bit(mask, row, c) then
            dark = not dark
          end
          m[row][c] = dark
          bit_index = bit_index - 1
          if bit_index < 0 then
            byte_index, bit_index = byte_index + 1, 7
          end
        end
      end
      row = row + inc
      if row < 0 or row >= n then
        row = row - inc
        inc = -inc
        break
      end
    end
  end
end

return Data
