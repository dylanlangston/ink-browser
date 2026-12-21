local Box = dofile('src/css_box.lua')
local Paint = dofile('src/css_paint.lua')

local Layout = {}

function Layout.build(doc, fonts, width, height)
  local built = Box.build(doc, fonts, width, height, 1)
  local content_w = math.max(width, built.box_max_x or width)
  local scale = 1
  if content_w > width and width > 0 then
    scale = math.max(0.1, width / content_w)
  end
  if scale < 1 then
    built = Box.build(doc, fonts, width, height, scale)
  end
  local html = built.html
  local max_x = built.max_x or width
  local max_y = built.max_y or height
  local css_canvas_w = width / scale
  local css_canvas_h = math.max(max_y, height / scale)
  local ops = {}
  local html_style = html and html.style
  local canvas_bg = html_style and html_style.background_color or nil
  if canvas_bg then
    Paint.paint_canvas(ops, canvas_bg, css_canvas_w, css_canvas_h)
  end
  if html then
    Paint.paint_tree(html, ops, { skip_bg = canvas_bg ~= nil, viewport_w = width, viewport_h = height })
  end
  return {
    rich = true,
    ops = ops,
    scale = scale,
    width = width,
    height = math.ceil(max_y * scale),
    css_max_x = max_x,
    css_max_y = max_y,
    lines = {},
    images = {},
    title = built.title or '',
    url = '',
  }
end

return Layout
