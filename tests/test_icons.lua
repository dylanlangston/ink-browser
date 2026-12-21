local Icons = dofile('src/ui/icons.lua')

local calls = {}
local g = {
  line = function(_, ...)
    calls[#calls + 1] = { ... }
  end,
}

Icons.refresh(g, 24, 24, false)
eq(#calls, 32, 'refresh glyph draws its pixel runs')
eq(calls[1][5].line_width, 1, 'one-pixel run strokes')
local min_x, max_x, min_y, max_y = 999, -999, 999, -999
for _, c in ipairs(calls) do
  min_x, max_x = math.min(min_x, c[1]), math.max(max_x, c[3])
  min_y, max_y = math.min(min_y, c[2]), math.max(max_y, c[4])
end
check(max_x - min_x >= 16 and max_x - min_x <= 19, 'refresh glyph matches the stop icon width')
check(max_y - min_y >= 15 and max_y - min_y <= 17, 'refresh glyph matches the stop icon height')
check(math.abs((min_x + max_x) / 2 - 24) <= 1, 'glyph is horizontally centred')
check(math.abs((min_y + max_y) / 2 - 24) <= 1, 'glyph is vertically centred')

local refresh_height = max_y - min_y
calls = {}
Icons.refresh(g, 24, 24, true)
eq(#calls, 2, 'loading icon draws stop cross')
eq(calls[1][5].line_width, 3, 'stop cross stroke width')
local stop_min_y, stop_max_y = 999, -999
for _, c in ipairs(calls) do
  for _, y in ipairs({ c[2], c[4] }) do
    stop_min_y = math.min(stop_min_y, y)
    stop_max_y = math.max(stop_max_y, y)
  end
end
check(
  math.abs(refresh_height - (stop_max_y - stop_min_y)) <= 2,
  'refresh glyph height matches stop cross height'
)

local parsed = Icons.parse(table.concat({
  'home\t#.#/###/.##',
  'broken\t##/#.#',
  'badchar\t##/#x',
  'UPPER\t#',
  'bad-name\t#',
  'empty\t',
  'search_engine\t###',
}, '\n'))
check(parsed.home ~= nil, 'parses icon glyph rows')
eq(parsed.home.w, 3, 'parsed icon width')
eq(parsed.home.h, 3, 'parsed icon height')
eq(#parsed.home.runs, 4, 'parsed icon pixel runs')
eq(parsed.home.runs[1].x, 0, 'first run starts at column zero')
eq(parsed.home.runs[1].y, 0, 'first run on first row')
eq(parsed.home.runs[1].w, 1, 'single pixel run width')
eq(parsed.home.runs[2].x, 2, 'second run column')
eq(parsed.home.runs[3].w, 3, 'full row run width')
check(parsed.search_engine ~= nil, 'parses underscored icon name')
eq(parsed.broken, nil, 'rejects mismatched glyph row width')
eq(parsed.badchar, nil, 'rejects non-glyph characters')
eq(parsed.UPPER, nil, 'rejects upper-case icon name')
eq(parsed['bad-name'], nil, 'rejects hyphenated icon name')
eq(parsed.empty, nil, 'rejects empty glyph')
eq(next(Icons.parse('')), nil, 'empty icon data has no icons')
eq(next(Icons.parse(string.rep('x', Icons.MAX_BYTES + 1))), nil, 'oversized icon data ignored')

local icon_text = 'home\t##/#.'
local package_ctx = {
  package = {
    read = function(_, name)
      if name == Icons.FILE then
        return icon_text
      end
      return nil, 'not_found'
    end,
  },
}
local loaded = Icons.load(package_ctx)
check(loaded.home ~= nil, 'loads icons through ctx.package')
eq(loaded.home.w, 2, 'loaded icon width')
eq(loaded.home.h, 2, 'loaded icon height')
local legacy = Icons.load({
  data = {
    read_text = function(_, name)
      return name == Icons.FILE and icon_text or nil
    end,
  },
})
check(legacy.home ~= nil, 'falls back to ctx.data read_text')
local missing = Icons.load({
  package = {
    read = function()
      return nil, 'not_found'
    end,
  },
})
eq(next(missing), nil, 'missing icon data returns empty map')
local broken = Icons.load({
  package = {
    read = function()
      error('boom')
    end,
  },
})
eq(next(broken), nil, 'throwing icon read returns empty map')
local oversized = Icons.load({
  package = {
    read = function()
      return string.rep('x', Icons.MAX_BYTES + 1)
    end,
  },
})
eq(next(oversized), nil, 'too large icon data returns empty map')

calls = {}
local draw_g = {
  line = function(_, x1, y1, x2, y2, opts)
    calls[#calls + 1] = { x1, y1, x2, y2, opts }
  end,
}
check(Icons.draw(draw_g, loaded.home, 10, 20), 'draws parsed icon')
eq(#calls, 2, 'draws one line per pixel run')
eq(calls[1][1], 10, 'icon run x offset')
eq(calls[1][2], 20, 'icon run y offset')
eq(calls[1][3], 11, 'icon run end x')
eq(calls[1][5].line_width, 1, 'icon run line weight')
eq(calls[2][2], 21, 'second run row offset')
check(not Icons.draw(draw_g, nil, 0, 0), 'missing icon does not draw')

local file = assert(io.open('data/icons.tsv', 'rb'))
local raw = file:read('*a')
file:close()
local shipped = Icons.parse(raw)
for _, name in ipairs({
  'home',
  'theme',
  'language',
  'search_engine',
  'adblock',
  'diagnostics',
  'toggle',
  'filter',
  'clear',
  'blacklist',
  'whitelist',
  'link',
  'startup',
  'history',
  'bookmarks',
  'bookmark_add',
  'reload',
  'save',
  'zoom',
  'desktop',
  'share',
  'settings',
  'js',
}) do
  local icon = shipped[name]
  check(icon ~= nil, 'shipped icons include ' .. name)
  if icon then
    eq(icon.w, Icons.SIZE, name .. ' width')
    eq(icon.h, Icons.SIZE, name .. ' height')
    check(#icon.runs > 0, name .. ' has ink runs')
  end
end
