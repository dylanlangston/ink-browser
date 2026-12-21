local Font = {}
Font.ROWS = 5
Font.COLS = 3
Font.ADVANCE = 4

local ALPHA = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
local DATA =
  'AAA7R7S7QZVSRVKHE7XVJ6V5B5D7V7XVP6F67VKORR7RO7VR7FBOR57E7R7RIQP7E37QQ7G77B6ORO7FCOZW7F2SVJB7BPQPHYH7M73E3D4DZVTAQAQIAEEEAXABVCAKAYEDADA'
local PUNC = ".,-!?:/'"
local cache = {}

function Font.glyph(code)
  local idx
  if code >= 97 and code <= 122 then
    code = code - 32
  end
  if code >= 65 and code <= 90 then
    idx = 11 + code - 65
  elseif code >= 48 and code <= 57 then
    idx = 1 + code - 48
  else
    local hit = PUNC:find(string.char(code), 1, true)
    idx = hit and (36 + hit) or 41
  end
  local g = cache[idx]
  if not g then
    local b = idx * 3 + 1
    g = {
      ALPHA:find(DATA:sub(b, b), 1, true) - 1,
      ALPHA:find(DATA:sub(b + 1, b + 1), 1, true) - 1,
      ALPHA:find(DATA:sub(b + 2, b + 2), 1, true) - 1,
    }
    cache[idx] = g
  end
  return g
end

return Font
