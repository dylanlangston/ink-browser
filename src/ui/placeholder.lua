local Widgets = dofile('src/ui/widgets.lua')

local Placeholder = {}

local HASHD, HASH_COUNT = {}, 0
local LIMIT = 128

local function hash(text)
  local hit = HASHD[text]
  if hit then
    return hit
  end
  local h = 7
  for i = 1, #text do
    h = (h * 31 + text:byte(i)) % 1000003
  end
  if HASH_COUNT >= LIMIT then
    HASHD, HASH_COUNT = {}, 0
  end
  HASHD[text] = h
  HASH_COUNT = HASH_COUNT + 1
  return h
end

local function advance(state)
  state = (state * 1103515245 + 12345) % 2147483648
  return state, math.floor(state / 65536)
end

local function tiles(g, state, x, y, w, h)
  local n = w > 80 and 7 or (w > 60 and 5 or 4)
  local cell = math.min(math.floor(w / n), math.floor(h / n))
  if cell < 3 then
    return
  end
  local ox = x + math.floor((w - cell * n) / 2)
  local oy = y + math.floor((h - cell * n) / 2)
  local half = math.ceil(n / 2)
  local shaded = 0
  local r
  for col = 1, half do
    for row = 1, n do
      state, r = advance(state)
      local pick = r % 3
      if pick > 0 then
        shaded = shaded + (pick == 1 and 1 or 0)
        for pass = 1, 2 do
          local c = pass == 1 and col or (n - col + 1)
          local px, py = ox + (c - 1) * cell, oy + (row - 1) * cell
          if pick == 2 or not Widgets.can_pattern(g) then
            g:rect(px, py, cell - 1, cell - 1, { fill = true, color = 15 })
          else
            state, r = advance(state)
            g:pattern(px, py, cell - 1, cell - 1, { density = 6 + r % 12 })
          end
        end
      end
    end
  end
  if shaded == 0 then
    if Widgets.can_pattern(g) then
      g:pattern(ox, oy, cell - 1, cell - 1, { density = 16 })
    else
      g:rect(ox, oy, cell - 1, cell - 1, { fill = true, color = 15 })
    end
  end
end

function Placeholder.art(g, x, y, w, h, seed)
  local key = hash(tostring(seed or ''))
  g:rect(x, y, w, h, { radius = 3, fill = true, color = 0 })
  if w >= 16 and h >= 12 then
    tiles(g, key, x + 2, y + 2, w - 4, h - 4)
  end
end

function Placeholder.draw(g, x, y, w, h, seed)
  Placeholder.art(g, x, y, w, h, seed)
  g:rect(x, y, w, h, { radius = 4, line_width = 1 })
end

return Placeholder
