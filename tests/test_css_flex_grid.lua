local DOM = dofile('src/js/dom.lua')
local Style = dofile('src/css_style.lua')
local Box = dofile('src/css_box.lua')
local Layout = dofile('src/css_layout.lua')

local function font(name, px, lh)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * 8
    end,
  }
end

local fonts = {
  small = font('small', 17, 20),
  medium = font('medium', 20, 24),
  large = font('large', 26, 30),
}

local function load_html(html)
  local ctx = {
    files = {
      size = function()
        return #html
      end,
      read = function(_, _, off, len)
        return html:sub(off + 1, off + len)
      end,
      remove = function() end,
    },
  }
  return DOM.build(ctx, 'page.html', 'https://example.org/', { max_nodes = 3500, max_text = 131072 })
end

local function find_box(box, pred)
  if pred(box) then
    return box
  end
  for _, c in ipairs(box.children or {}) do
    local hit = find_box(c, pred)
    if hit then
      return hit
    end
  end
  return nil
end

local function box_id(box, id)
  return find_box(box, function(b)
    return b.node and b.node.attrs and b.node.attrs.id == id
  end)
end

local function near(a, b, msg)
  check(
    type(a) == 'number' and math.abs(a - b) <= 0.5,
    (msg or 'near') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a)
  )
end

local flex_doc = load_html([[
<style>
body { margin: 0; }
#row { display: flex; width: 300px; gap: 10px; align-items: flex-start; }
#a { width: 50px; height: 20px; }
#b { flex: 1; height: 30px; }
#c { width: 50px; height: 40px; }
</style>
<div id="row"><div id="a"></div><div id="b"></div><div id="c"></div></div>
]])
local flex_built = Box.build(flex_doc, fonts, 480, 800, 1)
local row = box_id(flex_built.html, 'row')
local fa, fb, fc = box_id(row, 'a'), box_id(row, 'b'), box_id(row, 'c')
near(fa.x - row.x, 0, 'flex item a starts left')
near(fb.x - row.x, 60, 'flex gap pushes b')
near(fb.w, 180, 'flex grow consumes free space')
near(fc.x - row.x, 250, 'flex c after grown b')
near(row.h, 40, 'flex row height is tallest item')

local grid_doc = load_html([[
<style>
body { margin: 0; }
#grid { display: grid; width: 300px; grid-template-columns: 1fr 1fr; gap: 10px; }
#grid > div { height: 20px; }
</style>
<div id="grid"><div id="g1"></div><div id="g2"></div><div id="g3"></div></div>
]])
local grid_built = Box.build(grid_doc, fonts, 480, 800, 1)
local grid = box_id(grid_built.html, 'grid')
local g1, g2, g3 = box_id(grid, 'g1'), box_id(grid, 'g2'), box_id(grid, 'g3')
near(g1.w, 145, 'grid first column width')
near(g2.x - grid.x, 155, 'grid second column offset')
near(g3.x - grid.x, 0, 'grid wraps third item')
near(g3.y - grid.y, 30, 'grid second row offset')
near(grid.h, 50, 'grid row heights include gap')

local masonry_doc = load_html([[
<style>
body { margin: 0; }
#masonry { display: masonry; width: 300px; grid-template-columns: 1fr 1fr; gap: 10px; }
#m1 { height: 20px; }
#m2 { height: 40px; }
#m3 { height: 10px; }
</style>
<div id="masonry"><div id="m1"></div><div id="m2"></div><div id="m3"></div></div>
]])
local masonry_built = Box.build(masonry_doc, fonts, 480, 800, 1)
local masonry = box_id(masonry_built.html, 'masonry')
local m1, m2, m3 = box_id(masonry, 'm1'), box_id(masonry, 'm2'), box_id(masonry, 'm3')
near(m1.x - masonry.x, 0, 'masonry first column')
near(m2.x - masonry.x, 155, 'masonry second column')
near(m3.x - masonry.x, 0, 'masonry third item returns to shortest column')
near(m3.y - masonry.y, 30, 'masonry third item below first')
near(masonry.h, 40, 'masonry height follows tallest column')

local style_doc = load_html([[
<style>
#wrap { display: inline-flex; flex-flow: column wrap; justify-content: space-between; align-items: center; }
#item { flex: 0 0 25px; order: 2; grid-column: 1 / span 2; }
</style>
<div id="wrap"><div id="item"></div></div>
]])
local style_built = Style.compute_tree(style_doc)
local function dom_id(doc, id)
  return find_box(doc, function(n)
    return n.type == 'element' and n.attrs and n.attrs.id == id
  end)
end
local wrap_style = style_built[dom_id(style_doc, 'wrap')]
local item_style = style_built[dom_id(style_doc, 'item')]
eq(wrap_style.display, 'inline-flex', 'inline flex accepted')
eq(wrap_style.flex_direction, 'column', 'flex-flow direction expanded')
eq(wrap_style.flex_wrap, 'wrap', 'flex-flow wrap expanded')
eq(wrap_style.justify_content, 'space-between', 'justify-content kept')
eq(wrap_style.align_items, 'center', 'align-items kept')
eq(item_style.flex_grow, '0', 'flex grow expanded')
eq(item_style.flex_shrink, '0', 'flex shrink expanded')
eq(item_style.flex_basis, '25px', 'flex basis expanded')
eq(item_style.order, '2', 'order kept')
eq(item_style.grid_column, '1 / span 2', 'grid-column kept')

local overflow_doc = load_html([[
<style>
body { margin: 0; }
#wide { width: 1200px; height: 80px; background: black; }
</style>
<div id="wide"></div>
]])
local desktop_rich = Layout.build(overflow_doc, fonts, 1024, 800, { allow_overflow = true, max_width = 2048 })
eq(desktop_rich.scale, 1, 'desktop rich layout keeps content wider than the viewport at full scale')
eq(desktop_rich.viewport_w, 1200, 'desktop rich layout reports scrollable content width')
local mobile_rich = Layout.build(overflow_doc, fonts, 480, 800)
check(mobile_rich.scale < 1, 'mobile rich layout still scales overflow to fit')
eq(mobile_rich.viewport_w, 480, 'mobile rich layout has no horizontal viewport overflow')
