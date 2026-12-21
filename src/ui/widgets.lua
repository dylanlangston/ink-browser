local Widgets = {}

Widgets.LINE = 2
Widgets.PRIMARY = 3
Widgets.CHEVRON = 3
Widgets.M = 16

local SHADES = {}

local function can_pattern(g)
  return g ~= nil
end

Widgets.can_pattern = can_pattern

Widgets.shade = function(g, x, y, w, h, density)
  if not can_pattern(g) then
    return false
  end
  local opts = SHADES[density]
  if not opts then
    opts = { density = density }
    SHADES[density] = opts
  end
  g:pattern(x, y, w, h, opts)
  return true
end

return Widgets
