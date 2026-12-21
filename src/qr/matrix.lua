local Pattern = dofile('src/qr/pattern.lua')
local Data = dofile('src/qr/data.lua')
local Penalty = dofile('src/qr/penalty.lua')

local Matrix = {}

function Matrix.build(version, codewords)
  local n = version * 4 + 17
  local base = Pattern.base(version, n)
  local best, best_mask, best_penalty
  for mask = 0, 7 do
    local m = Data.clone(base, n)
    Pattern.format(m, n, mask)
    Data.map(m, n, codewords, mask)
    local score = Penalty.score(m, n)
    if not best_penalty or score < best_penalty then
      best, best_mask, best_penalty = m, mask, score
    end
  end
  local rows = {}
  for r = 0, n - 1 do
    local parts = {}
    for c = 0, n - 1 do
      parts[c + 1] = best[r][c] and '1' or '0'
    end
    rows[r + 1] = table.concat(parts)
  end
  return { size = n, rows = rows, mask = best_mask, version = version }
end

return Matrix
