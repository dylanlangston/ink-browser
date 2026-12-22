local Svg = dofile('src/image/svg.lua')
local CssImage = dofile('src/css_image.lua')
local Image = dofile('src/image.lua')
local Async = dofile('src/async.lua')

local rect = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
  <rect x="2" y="2" width="6" height="6" fill="#000000"/>
</svg>
]],
  { max_w = 10, max_h = 10 }
)
check(rect ~= nil, 'svg rect decoded')
eq(rect.w, 10, 'svg width')
eq(rect.h, 10, 'svg height')
local function alpha(img, x, y)
  return img.pixels:byte((y * img.w + x) * 4 + 4)
end
local function red(img, x, y)
  return img.pixels:byte((y * img.w + x) * 4 + 1)
end
local function pixel(img, x, y)
  local p = (y * img.w + x) * 4
  return img.pixels:byte(p + 1), img.pixels:byte(p + 2), img.pixels:byte(p + 3), img.pixels:byte(p + 4)
end
local function bmp_matches(img, bmp)
  if type(bmp) ~= 'string' or bmp:sub(1, 2) ~= 'BM' then
    return false
  end
  local stride = math.floor((img.w + 3) / 4) * 4
  local offset = 54 + 1024
  if #bmp ~= offset + stride * img.h then
    return false
  end
  for y = 0, img.h - 1 do
    for x = 0, img.w - 1 do
      local p = (y * img.w + x) * 4
      local a = img.pixels:byte(p + 4) or 0
      local expect
      if a < 128 then
        expect = 255
      else
        expect = math.floor(
          0.299 * (img.pixels:byte(p + 1) or 0)
            + 0.587 * (img.pixels:byte(p + 2) or 0)
            + 0.114 * (img.pixels:byte(p + 3) or 0)
            + 0.5
        )
      end
      if bmp:byte(offset + (img.h - 1 - y) * stride + x + 1) ~= expect then
        return false
      end
    end
  end
  return true
end
eq(alpha(rect, 5, 5), 255, 'rect interior painted')
eq(red(rect, 5, 5), 0, 'rect black fill')
eq(alpha(rect, 0, 0), 0, 'rect outside transparent')

local circle = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">
  <circle cx="10" cy="10" r="6" fill="black"/>
  <line x1="0" y1="0" x2="19" y2="19" stroke="black" stroke-width="2"/>
</svg>
]],
  { max_w = 20, max_h = 20 }
)
check(circle ~= nil, 'svg circle and stroke decoded')
eq(alpha(circle, 10, 10), 255, 'circle center painted')
eq(alpha(circle, 1, 1), 255, 'stroke line painted')
eq(alpha(circle, 1, 18), 0, 'empty corner transparent')

local path = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
  <path d="M1 8 L5 2 L9 8 Z" fill="#000"/>
</svg>
]],
  { max_w = 10, max_h = 10 }
)
check(path ~= nil, 'svg path decoded')
eq(alpha(path, 5, 6), 255, 'path triangle painted')

check(type(CssImage.clear) == 'function', 'css image cache exposes clear')
local data = CssImage.decode_data_uri(
  'data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%20viewBox%3D%220%200%2010%2010%22%3E%3Crect%20width%3D%2210%22%20height%3D%2210%22%20fill%3D%22black%22%2F%3E%3C%2Fsvg%3E'
)
check(data ~= nil, 'css data uri svg decoded')
check(data and alpha(data, 5, 5) == 255, 'css data uri svg painted')

eq(Svg.decode('not svg'), nil, 'non-svg rejected')
eq(Svg.decode(string.rep('x', 262145)), nil, 'oversized svg rejected')

local arc = Svg.decode(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20"><path d="M2 10 A8 8 0 0 1 18 10 Z" fill="black"/></svg>',
  { max_w = 20, max_h = 20 }
)
check(arc ~= nil, 'svg elliptical arc path decoded')
eq(alpha(arc, 10, 5), 255, 'arc upper half painted')
eq(alpha(arc, 10, 15), 0, 'arc lower half stays clear')
eq(alpha(arc, 1, 10), 0, 'arc outside endpoint clear')
local arc_relative = Svg.decode(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20"><path d="M2 10 a8 8 0 0 0 16 0 Z" fill="black"/></svg>',
  { max_w = 20, max_h = 20 }
)
check(arc_relative ~= nil, 'relative elliptical arc decoded')
eq(alpha(arc_relative, 10, 15), 255, 'relative arc sweep paints lower half')
eq(alpha(arc_relative, 10, 5), 0, 'relative arc sweep leaves upper half clear')

local tiny = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4" width="4" height="4">
  <rect x="1" y="1" width="2" height="2" fill="black"/>
</svg>
]],
  { max_w = 4, max_h = 4 }
)
check(tiny ~= nil, 'tiny svg decoded')
local tr, tg, tb, ta = pixel(tiny, 1, 1)
eq(tr, 0, 'tiny interior red')
eq(tg, 0, 'tiny interior green')
eq(tb, 0, 'tiny interior blue')
eq(ta, 255, 'tiny interior alpha')
eq(alpha(tiny, 0, 0), 0, 'tiny outside transparent')
local tiny_bmp, tiny_w, tiny_h = Svg.decode_bmp(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4" width="4" height="4">
  <rect x="1" y="1" width="2" height="2" fill="black"/>
</svg>
]],
  { max_w = 4, max_h = 4 }
)
eq(tiny_w, 4, 'bmp width')
eq(tiny_h, 4, 'bmp height')
check(bmp_matches(tiny, tiny_bmp), 'bmp rows match rgba pixels')
local bmp_offset = 54 + 1024
eq(tiny_bmp:byte(bmp_offset + 1), 255, 'bmp bottom row paper')
eq(tiny_bmp:byte(bmp_offset + 4 + 1), 255, 'bmp second row left paper')
eq(tiny_bmp:byte(bmp_offset + 4 + 2), 0, 'bmp second row interior ink')
eq(tiny_bmp:byte(bmp_offset + 4 + 3), 0, 'bmp second row interior ink right')
eq(tiny_bmp:byte(bmp_offset + 4 + 4), 255, 'bmp second row right paper')

local complex_svg = [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32" width="32" height="32">
  <ellipse cx="16" cy="16" rx="12" ry="7" fill="rgba(255,0,0,0.5)" stroke="#00f" stroke-width="2"/>
  <polygon points="2,30 10,20 18,30" fill="rgb(0,128,0)"/>
  <polyline points="1,1 10,1 10,10" fill="none" stroke="black" stroke-width="1.5"/>
  <g transform="translate(4 4) scale(1.1) rotate(8)">
    <rect x="0" y="0" width="8" height="6" fill="#222" fill-opacity="0.75"/>
    <path d="M1 1 h5 v5 H1 z" fill="#f00" opacity="0.6"/>
  </g>
</svg>
]]
local complex = Svg.decode(complex_svg, { max_w = 32, max_h = 32 })
local complex_bmp, complex_w, complex_h = Svg.decode_bmp(complex_svg, { max_w = 32, max_h = 32 })
check(complex ~= nil and complex_bmp ~= nil, 'complex svg decoded')
eq(complex_w, complex.w, 'complex bmp width')
eq(complex_h, complex.h, 'complex bmp height')
check(bmp_matches(complex, complex_bmp), 'complex bmp matches rgba pixels')
local chunks = {}
local chunk_max = 0
local stream_w, stream_h = Svg.bmp(complex_svg, { max_w = 32, max_h = 32 }, function(chunk)
  chunks[#chunks + 1] = chunk
  if #chunk > chunk_max then
    chunk_max = #chunk
  end
end)
eq(stream_w, complex.w, 'stream width')
eq(stream_h, complex.h, 'stream height')
eq(#chunks, complex.h + 1, 'stream emits header plus rows')
eq(table.concat(chunks), complex_bmp, 'stream chunks equal bmp bytes')
check(chunk_max <= 2048, 'stream chunk stays bounded')

local overlap = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 12 12" width="12" height="12">
  <rect x="1" y="1" width="8" height="8" fill="rgba(255,0,0,0.5)"/>
  <rect x="3" y="3" width="8" height="8" fill="rgba(0,0,255,0.5)"/>
</svg>
]],
  { max_w = 12, max_h = 12 }
)
local or_, og, ob, oa = pixel(overlap, 5, 5)
eq(or_, 85, 'alpha overlap red')
eq(og, 0, 'alpha overlap green')
eq(ob, 170, 'alpha overlap blue')
eq(oa, 192, 'alpha overlap alpha')

local faded = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4" width="4" height="4">
  <rect width="4" height="4" fill="#000" fill-opacity="0.5"/>
</svg>
]],
  { max_w = 4, max_h = 4 }
)
eq(alpha(faded, 1, 1), 128, 'fill-opacity applies alpha')

local long_prolog = '<?xml version="1.0" encoding="UTF-8"?>\n'
  .. '<!--'
  .. string.rep('prolog padding ', 160)
  .. '-->\n<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" '
  .. '"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [<!ENTITY x "y">]>\n'
  .. '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
  .. '<rect x="2" y="2" width="6" height="6" fill="black"/></svg>'
check(#long_prolog > 2048, 'prolog test exceeds 1 KB')
eq(Image.format(long_prolog), 'svg', 'prolog svg detected by format')
check(Svg.is_svg(long_prolog), 'prolog svg detected by svg module')
local prolog_img = Svg.decode(long_prolog, { max_w = 10, max_h = 10 })
check(prolog_img ~= nil and alpha(prolog_img, 5, 5) == 255, 'prolog svg decoded')
local encoded = long_prolog:gsub('([^%w])', function(c)
  return string.format('%%%02X', c:byte())
end)
local css_prolog = CssImage.decode_data_uri('data:image/svg+xml,' .. encoded)
check(css_prolog ~= nil and alpha(css_prolog, 5, 5) == 255, 'css data uri prolog svg decoded')
local huge_prolog = '<?xml version="1.0"?><!--'
  .. string.rep('p', 20000)
  .. '--><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
  .. '<rect x="2" y="2" width="6" height="6" fill="black"/></svg>'
eq(Image.format(huge_prolog), 'svg', 'svg detected after a prolog larger than 16 KB')
local huge_prolog_img = Svg.decode(huge_prolog, { max_w = 10, max_h = 10 })
check(huge_prolog_img ~= nil and alpha(huge_prolog_img, 5, 5) == 255, 'large-prolog svg decoded')

local text_img = Svg.decode(
  '<svg viewBox="0 0 60 20"><text x="2" y="14" font-size="12" fill="#ff0000">Hi!</text></svg>',
  { max_w = 60, max_h = 20 }
)
check(text_img ~= nil, 'svg text element decoded')
local text_lit = 0
local text_red = false
for y = 0, text_img.h - 1 do
  for x = 0, text_img.w - 1 do
    local r, g, b, a = pixel(text_img, x, y)
    if a > 0 then
      text_lit = text_lit + 1
      if r > 240 and g < 10 and b < 10 then
        text_red = true
      end
    end
  end
end
check(text_lit > 20 and text_red, 'svg text paints bitmap glyph pixels')

local css_img = Svg.decode(
  [[
<svg viewBox="0 0 40 10">
  <style>.box { fill: #ff0000 } #b { fill: #00ff00 } .hide { display: none }</style>
  <rect x="0" width="10" height="10" class="box"/>
  <rect x="10" width="10" height="10" class="box" id="b"/>
  <rect x="20" width="10" height="10" style="fill: #0000ff"/>
  <rect class="hide" x="30" width="10" height="10" fill="#000000"/>
</svg>
]],
  { max_w = 40, max_h = 10 }
)
check(css_img ~= nil, 'svg css stylesheet decoded')
local cr, cg, cb, ca = pixel(css_img, 5, 5)
check(cr == 255 and cg == 0 and cb == 0 and ca == 255, 'svg css class rule applies fill')
cr, cg, cb, ca = pixel(css_img, 15, 5)
check(cr == 0 and cg == 255 and cb == 0 and ca == 255, 'svg css id rule beats class specificity')
cr, cg, cb, ca = pixel(css_img, 25, 5)
check(cr == 0 and cg == 0 and cb == 255 and ca == 255, 'svg inline style overrides css rules')
local hidden_lit = 0
for y = 0, 9 do
  for x = 30, 39 do
    if alpha(css_img, x, y) > 0 then
      hidden_lit = hidden_lit + 1
    end
  end
end
eq(hidden_lit, 0, 'svg display none hides styled shapes')

local grad_img = Svg.decode(
  [[
<svg viewBox="0 0 10 10">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#000000"/>
      <stop offset="1" stop-color="#ffffff"/>
    </linearGradient>
  </defs>
  <rect width="10" height="10" fill="url(#g)"/>
</svg>
]],
  { max_w = 10, max_h = 10 }
)
check(grad_img ~= nil, 'svg linear gradient decoded')
local left_r = red(grad_img, 1, 5)
local mid_r = red(grad_img, 5, 5)
local right_r = red(grad_img, 8, 5)
check(
  left_r < mid_r and mid_r < right_r and alpha(grad_img, 8, 5) == 255,
  'linear gradient interpolates stops'
)

local rad_img = Svg.decode(
  [[
<svg viewBox="0 0 10 10">
  <defs>
    <radialGradient id="r" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="#ffffff"/>
      <stop offset="1" stop-color="#000000"/>
    </radialGradient>
  </defs>
  <rect width="10" height="10" fill="url(#r)"/>
</svg>
]],
  { max_w = 10, max_h = 10 }
)
check(rad_img ~= nil, 'svg radial gradient decoded')
check(red(rad_img, 5, 5) > red(rad_img, 0, 0) + 150, 'radial gradient brightens toward center')
local grad_text = Svg.decode(
  '<svg viewBox="0 0 20 12"><text x="1" y="10" font-size="10" fill="url(#missing)">X</text></svg>',
  { max_w = 20, max_h = 12 }
)
check(grad_text ~= nil, 'svg missing gradient degrades without paint')

local many = {}
for p = 1, 3 do
  local pts = {}
  local x0 = (p - 1) * 10 + 1
  local corners = { { x0, 1 }, { x0 + 7, 1 }, { x0 + 3, 8 } }
  for edge = 0, 2 do
    local a, b = corners[edge + 1], corners[(edge + 1) % 3 + 1]
    for j = 0, 165 do
      local f = j / 166
      pts[#pts + 1] = string.format('%.2f,%.2f', a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f)
    end
  end
  many[#many + 1] = '<polygon points="' .. table.concat(pts, ' ') .. '" fill="black"/>'
end
local cap_img =
  Svg.decode('<svg viewBox="0 0 30 10">' .. table.concat(many) .. '</svg>', { max_w = 30, max_h = 10 })
check(cap_img ~= nil, 'multiple point-heavy polygons decode')
check(
  alpha(cap_img, 4, 3) > 0 and alpha(cap_img, 14, 3) > 0 and alpha(cap_img, 24, 3) > 0,
  'point budget counts each polygon once'
)

local bad = {
  'not svg',
  '<html><body><svg><rect width="5" height="5"/></svg></body></html>',
  '<svg viewBox="0 0 10 10"><rect width="5" height="5"/>',
  '<svg',
  '',
  string.rep('x', 262145),
}
for i, src in ipairs(bad) do
  eq(Svg.decode(src), nil, 'malformed svg rejected ' .. i)
  eq(Svg.decode_bmp(src), nil, 'malformed svg bmp rejected ' .. i)
end
local raw_text_svg = [[<svg viewBox="0 0 10 10"><text x="1" y="8" font-size="8">hi</text></svg>]]
local encoded_text = raw_text_svg:gsub('([^%w])', function(c)
  return string.format('%%%02X', c:byte())
end)
local css_text = CssImage.decode_data_uri('data:image/svg+xml,' .. encoded_text)
check(css_text ~= nil, 'css data uri svg text decoded')

local offset_img = Svg.decode(
  [[
<svg viewBox="0 0 10 10">
  <defs><filter id="shift"><feOffset dx="3" dy="0"/></filter></defs>
  <rect x="1" y="1" width="4" height="4" fill="black" filter="url(#shift)"/>
</svg>
]],
  { max_w = 10, max_h = 10 }
)
check(offset_img ~= nil, 'svg feOffset filter decoded')
check(alpha(offset_img, 5, 2) == 255 and alpha(offset_img, 1, 2) == 0, 'svg feOffset shifts filtered shape')

local huge = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="100000" height="100000">
  <rect width="10" height="10" fill="black"/>
</svg>
]],
  { max_w = 480, max_h = 480 }
)
check(huge ~= nil, 'huge dimension svg decoded')
check(huge.w <= 384 and huge.h <= 384 and huge.w * huge.h <= 65536, 'huge dimension svg capped')
local wide = Svg.decode(
  [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100000 10" width="100000" height="10">
  <rect width="100000" height="10" fill="black"/>
</svg>
]],
  { max_w = 480, max_h = 480 }
)
check(wide ~= nil, 'wide dimension svg decoded')
check(wide.w <= 384 and wide.h <= 384 and wide.w * wide.h <= 65536, 'wide dimension svg capped')
local many_path_points = 'M0 0 ' .. string.rep('L10 10 ', 3000)
local capped_path = Svg.decode(
  '<svg viewBox="0 0 10 10"><path d="' .. many_path_points .. '" fill="black"/></svg>',
  { max_w = 10, max_h = 10 }
)
check(capped_path ~= nil, 'path point cap degrades safely')
local many_shapes = string.rep('<rect x="1" y="1" width="2" height="2" fill="black"/>', 200)
local capped_shapes =
  Svg.decode('<svg viewBox="0 0 10 10">' .. many_shapes .. '</svg>', { max_w = 10, max_h = 10 })
check(capped_shapes ~= nil and alpha(capped_shapes, 1, 1) == 255, 'shape cap degrades safely')

local clock = { ms = 0, timers = {} }
function clock:millis()
  return self.ms
end
function clock:after(delay, fn)
  self.timers[#self.timers + 1] = { at = self.ms + delay, fn = fn }
end
function clock:advance(to)
  local guard = 0
  while true do
    guard = guard + 1
    check(guard < 10000, 'svg clock advance progress')
    local best
    for i, t in ipairs(self.timers) do
      if t.at <= to and (not best or t.at < self.timers[best].at) then
        best = i
      end
    end
    if not best then
      break
    end
    local t = table.remove(self.timers, best)
    self.ms = t.at
    t.fn(self)
  end
  self.ms = to
end
clock.budget = {
  extend = function() end,
}
clock.clock = clock
Async.bind(clock)
local async_svg = [[
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="64" height="64">
  <rect x="1" y="1" width="62" height="62" fill="black"/>
</svg>
]]
local async_chunks = 0
local async_done = false
local async_task = Async.spawn(function()
  local w, h = Svg.bmp(async_svg, { max_w = 64, max_h = 64 }, function()
    async_chunks = async_chunks + 1
  end)
  async_done = w == 64 and h == 64
end)
check(not async_done, 'async bmp yields before finishing')
check(async_chunks > 0 and async_chunks < 65, 'async bmp emitted partial rows before yield')
clock:advance(1000)
check(async_done and async_task.done, 'async bmp completes across slices')
eq(async_chunks, 65, 'async bmp emits header and rows')
local cancel_chunks = 0
local cancel_done = false
local cancel_task = Async.spawn(function()
  local w = Svg.bmp(async_svg, { max_w = 64, max_h = 64 }, function()
    cancel_chunks = cancel_chunks + 1
  end)
  cancel_done = w == 64
end)
local before_cancel = cancel_chunks
check(before_cancel > 0 and before_cancel < 65, 'async bmp partially emitted before cancel')
check(not cancel_task.done, 'cancellable raster task still pending')
Async.cancel(cancel_task)
clock:advance(clock.ms + 100)
check(cancel_task.cancelled and cancel_task.done, 'cancelled raster task finishes')
check(cancel_chunks <= before_cancel + 1, 'cancelled raster stops emitting rows')
check(not cancel_done, 'cancelled raster does not complete')
eq(Async.pending(), 0, 'no raster tasks remain pending')
