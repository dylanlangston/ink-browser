local Icons = dofile('src/ui/icons.lua')

local calls = {}
local g = {
  line = function(_, ...)
    calls[#calls + 1] = { ... }
  end,
}

Icons.refresh(g, 24, 24, false)
eq(#calls, 49, 'refresh glyph draws its pixel runs')
eq(calls[1][5].line_width, 1, 'one-pixel run strokes')
local min_x, max_x, min_y, max_y = 999, -999, 999, -999
for _, c in ipairs(calls) do
  min_x, max_x = math.min(min_x, c[1]), math.max(max_x, c[3])
  min_y, max_y = math.min(min_y, c[2]), math.max(max_y, c[4])
end
check(max_x - min_x >= 24 and max_x - min_x <= 30, 'glyph spans the icon width')
check(max_y - min_y >= 22 and max_y - min_y <= 28, 'glyph spans the icon height')
check(math.abs((min_x + max_x) / 2 - 24) <= 1, 'glyph is horizontally centred')
check(math.abs((min_y + max_y) / 2 - 24) <= 1, 'glyph is vertically centred')

calls = {}
Icons.refresh(g, 24, 24, true)
eq(#calls, 2, 'loading icon draws stop cross')
eq(calls[1][5].line_width, 3, 'stop cross stroke width')
