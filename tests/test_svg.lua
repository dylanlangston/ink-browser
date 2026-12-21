local Svg = dofile('src/image/svg.lua')
local CssImage = dofile('src/css_image.lua')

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

local data = CssImage.decode_data_uri(
  'data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%20viewBox%3D%220%200%2010%2010%22%3E%3Crect%20width%3D%2210%22%20height%3D%2210%22%20fill%3D%22black%22%2F%3E%3C%2Fsvg%3E'
)
check(data ~= nil, 'css data uri svg decoded')
check(data and alpha(data, 5, 5) == 255, 'css data uri svg painted')

eq(Svg.decode('not svg'), nil, 'non-svg rejected')
eq(Svg.decode(string.rep('x', 262145)), nil, 'oversized svg rejected')
