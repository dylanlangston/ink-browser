local DOM = dofile('src/js/dom.lua')
local Style = dofile('src/css_style.lua')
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

local function load_html(html, base)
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
  return DOM.build(ctx, 'page.html', base or 'https://example.org/', { max_nodes = 3500, max_text = 131072 })
end

local function fixture(name)
  local f = assert(io.open('fixtures/' .. name, 'rb'))
  local s = f:read('*a')
  f:close()
  return s
end

local function find_node(node, pred)
  if pred(node) then
    return node
  end
  for _, c in ipairs(node.children or {}) do
    local hit = find_node(c, pred)
    if hit then
      return hit
    end
  end
  return nil
end

local function by_id(doc, id)
  return find_node(doc, function(n)
    return n.type == 'element' and n.attrs and n.attrs.id == id
  end)
end

local function by_tag(doc, tag)
  return find_node(doc, function(n)
    return n.type == 'element' and n.tag == tag
  end)
end

local function find_op(ops, pred)
  for _, op in ipairs(ops) do
    if pred(op) then
      return op
    end
  end
  return nil
end

local acid_html = fixture('acid1.html')
local acid_doc = load_html(acid_html, 'http://acid1.acidtests.org/')
local styles = Style.compute_tree(acid_doc)
local html_style = styles[by_tag(acid_doc, 'html')]
local body_style = styles[by_tag(acid_doc, 'body')]
local dt_style = styles[by_tag(acid_doc, 'dt')]
local dd_style = styles[by_tag(acid_doc, 'dd')]
local bar_style = styles[by_id(acid_doc, 'bar')]
local baz_style = styles[by_id(acid_doc, 'baz')]
local quote_style = styles[by_tag(acid_doc, 'blockquote')]
local address_style = styles[by_tag(acid_doc, 'address')]
local h1_style = styles[by_tag(acid_doc, 'h1')]
local form_style = styles[by_tag(acid_doc, 'form')]
local form_p = find_node(by_tag(acid_doc, 'form'), function(n)
  return n.type == 'element' and n.tag == 'p'
end)
local form_p_style = styles[form_p]

eq(html_style.font_size, 10, 'Acid1 html font shorthand size')
eq(html_style.line_height, 10, 'Acid1 html font shorthand line height')
eq(html_style.color.r, 1, 'Acid1 html white text')
eq(html_style.color.b, 1, 'Acid1 html blue background')
eq(body_style.margin_top, '1.5em', 'body margin shorthand kept')
eq(body_style.margin_left, '1.5em', 'body margin left kept')
eq(body_style.border.top.width, '.5em', 'body border width kept')
eq(body_style.border.top.style, 'solid', 'body border style kept')
eq(body_style.border.top.color, 'black', 'body border color kept')
eq(body_style.width, '48em', 'body fixed width kept')
eq(body_style.background_color.r, 1, 'body background white')
eq(body_style.background_color.g, 1, 'body background white green')
eq(dt_style.width, '10.638%', 'dt percentage width kept')
eq(dt_style.height, '28em', 'dt em height kept')
eq(dt_style.float, 'left', 'dt floats left')
eq(dt_style.background_color.r, 0.8, 'dt rgb background parsed')
eq(dt_style.background_color.g, 0, 'dt rgb background green is zero')
eq(dd_style.float, 'right', 'dd floats right')
eq(dd_style.margin_left, '1em', 'dd left margin kept')
eq(dd_style.margin_top, '0', 'dd top margin zero')
eq(dd_style.border.bottom.width, '1em', 'dd border width kept')
eq(bar_style.width, '41.17%', 'bar percentage width kept')
eq(bar_style.margin_left, '1em', 'bar horizontal margin kept')
eq(bar_style.border.top.style, 'none', 'bar border zero removes border')
eq(bar_style.background_color.r, 0, 'bar black background')
eq(bar_style.color.r, 1, 'bar white text')
eq(baz_style.margin_top, '1em', 'baz vertical margin kept')
eq(baz_style.margin_left, '0', 'baz horizontal margin zero')
eq(baz_style.border.top.width, '0', 'baz border zero width')
eq(quote_style.border.top.width, '1em', 'blockquote top border')
eq(quote_style.border.right.width, '1.5em', 'blockquote right border')
eq(quote_style.border.bottom.width, '2em', 'blockquote bottom border')
eq(quote_style.border.left.width, '.5em', 'blockquote left border')
eq(quote_style.border.left.style, 'solid', 'blockquote border style')
eq(quote_style.padding_left, '0', 'blockquote horizontal padding')
eq(quote_style.padding_top, '1em', 'blockquote vertical padding')
eq(quote_style.background_color.r, 1, 'blockquote yellow red channel')
eq(quote_style.background_color.g, 0.8, 'blockquote yellow green channel')
eq(address_style.font_style, 'normal', 'address italic override')
eq(h1_style.font_size, 10, 'h1 1em font size')
eq(h1_style.font_weight, 'normal', 'h1 normal weight override')
eq(form_style.display, 'inline', 'form inline display override')
eq(form_p_style.line_height, 19, 'form paragraph 1.9 line height')
eq(form_p_style.margin_top, '0', 'paragraph margin reset')

local rich = Layout.build(acid_doc, fonts, 480, 800)
check(rich.rich, 'Acid1 uses the rich layout document')
check(math.abs(rich.scale - 480 / 520) < 0.001, 'Acid1 fixed 520px page shrinks to fit 480px')
eq(rich.css_max_x, 520, 'Acid1 content extent includes body margins')
check(#rich.ops < 300, 'Acid1 op list stays bounded')
local canvas_bg = find_op(rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 0 and op.y == 0 and op.w == 520 and op.h > 800
end)
check(canvas_bg ~= nil, 'html blue background covers the scaled canvas')
check(canvas_bg.density and canvas_bg.density > 85, 'blue maps to a dense monochrome pattern')
local body_bg = find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 0 and op.x == 15 and op.y == 15 and op.w == 490
end)
check(body_bg ~= nil, 'body white background erases the canvas background')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 15 and op.y == 15 and op.w == 490 and op.h == 5
end) ~= nil, 'body top border is 5px')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 15 and op.y == 20 and op.w == 5 and op.h > 100
end) ~= nil, 'body left border width matches 5px')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 500 and op.y == 20 and op.w == 5
end) ~= nil, 'body right border sits at content-box edge')
local dt_bg = find_op(rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 25 and op.y == 25 and op.w == 80 and op.h == 310
end)
check(dt_bg ~= nil, 'dt percentage width and fixed height form an 80x310 border box')
check(dt_bg.density and dt_bg.density > 75 and dt_bg.density < 90, 'red dt maps to a dark monochrome pattern')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 25 and op.y == 25 and op.w == 80 and op.h == 5
end) ~= nil, 'dt top border geometry')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 100 and op.y == 30 and op.w == 5 and op.h == 300
end) ~= nil, 'dt right border sits inside content-box width')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 115 and op.y == 25 and op.w == 380 and op.h == 10
end) ~= nil, 'dd right float border box starts at x=115 with 10px border')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 485 and op.y == 35 and op.w == 10 and op.h == 290
end) ~= nil, 'dd right edge aligns with dl content right edge')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 115 and op.y == 325 and op.w == 380 and op.h == 10
end) ~= nil, 'dd content-box height and padding place bottom border at y=325')
local li_bg = find_op(rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 135 and op.y == 45 and op.w == 80 and op.h == 120
end)
check(li_bg ~= nil, 'first list item float border box geometry')
check(li_bg.density and li_bg.density > 30 and li_bg.density < 40, 'yellow maps to a light pattern')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 225 and op.y == 45 and op.w == 160 and op.h == 110
end) ~= nil, 'bar percentage width and zero border geometry')
check(find_op(rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 395 and op.y == 45 and op.w == 80 and op.h == 120
end) ~= nil, 'third list item sits beside the bar float')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 135 and op.y == 175 and op.w == 120 and op.h == 120
end) ~= nil, 'baz wraps below the float row with vertical margin')
local quote_bg = find_op(rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 275 and op.y == 175 and op.w == 70 and op.h == 140
end)
check(quote_bg ~= nil, 'blockquote float fits beside baz with asymmetric borders')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 330 and op.y == 185 and op.w == 15 and op.h == 110
end) ~= nil, 'blockquote 1.5em right border width')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 275 and op.y == 295 and op.w == 70 and op.h == 20
end) ~= nil, 'blockquote 2em bottom border width')
check(find_op(rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 355 and op.y == 175 and op.w == 120 and op.h == 120
end) ~= nil, 'h1 float sits beside blockquote')
local toggle = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text == 'toggle'
end)
check(toggle ~= nil and toggle.x == 40 and toggle.y == 40, 'dt text starts inside padding and border')
eq(toggle.color, 0, 'white dt text maps to paper ink')
local bar_text = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text == 'the world ends'
end)
check(bar_text ~= nil and bar_text.x == 235 and bar_text.y == 55, 'bar text starts in list item content box')
eq(bar_text.color, 0, 'white bar text maps to paper ink')
local black_text = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text == 'the'
end)
check(black_text ~= nil and black_text.x == 150 and black_text.y == 60, 'first list item text position')
eq(black_text.color, nil, 'black text uses default ink')
local pluot = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text == 'pluot?'
end)
check(pluot ~= nil and pluot.x == 145 and pluot.y == 185, 'baz text inside padding')
eq(pluot.color, 0, 'white baz text')
local quote_text = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text == 'bar'
end)
check(quote_text ~= nil and quote_text.x == 280 and quote_text.y == 195, 'blockquote text inside left border')
eq(quote_text.color, nil, 'black blockquote text')
local h1_text = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text == 'sing to me,'
end)
check(h1_text ~= nil and h1_text.x == 365 and h1_text.y == 185, 'h1 text inside padding')
eq(h1_text.color, 0, 'white h1 text')
local final_text = find_op(rich.ops, function(op)
  return op.kind == 'text' and op.text:find('This is a nonsensical', 1, true) ~= nil
end)
check(
  final_text ~= nil and final_text.x == 20 and final_text.y == 335,
  'clear both places final paragraph after floats'
)
eq(final_text.color, nil, 'final paragraph black text')
local radios = {}
for _, op in ipairs(rich.ops) do
  if op.kind == 'circle' then
    radios[#radios + 1] = op
  end
end
eq(#radios, 2, 'two monochrome radio controls rendered in bar')
eq(radios[1].color, 0, 'radio uses inherited white ink on black bar')
check(radios[1].r >= 5 and radios[1].y > 55 and radios[1].y < 145, 'radio fits inside bar content')
check(find_op(rich.ops, function(op)
  return op.kind == 'link' and op.href == 'http://acid1.acidtests.org/sec5526c.gif'
end) ~= nil, 'reference rendering link is clickable')
check(find_op(rich.ops, function(op)
  return op.kind == 'link' and op.href == 'http://acid1.acidtests.org/sec5526c.htm'
end) ~= nil, 'parent page link is clickable')
check(rich.height < 800, 'Acid1 document fits the device height')

local box_doc = load_html([[
<html><head><style>
html,body{margin:0;padding:0}
body{width:400px;font-size:10px;line-height:10px}
#wrap{width:200px;padding:10px;border:5px solid black;background-color:white}
#child{width:50%;padding:1em;border:1em solid black;height:2em;background-color:#FC0}
</style></head><body><div id="wrap"><div id="child"></div></div></body></html>
]])
local box_rich = Layout.build(box_doc, fonts, 480, 800)
eq(box_rich.scale, 1, 'page that fits viewport is not scaled')
check(find_op(box_rich.ops, function(op)
  return op.kind == 'fill' and op.color == 0 and op.x == 0 and op.y == 0 and op.w == 230 and op.h == 90
end) ~= nil, 'content-box padding and borders size wrapper 230x90')
check(find_op(box_rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 15 and op.y == 15 and op.w == 140 and op.h == 60
end) ~= nil, 'percentage width resolves against containing block content width')
check(find_op(box_rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.x == 15 and op.y == 25 and op.w == 10 and op.h == 40
end) ~= nil, 'em padding and border resolve from element font size')

local wrap_doc = load_html([[
<html><head><style>
html,body{margin:0;padding:0}
body{width:300px;font-size:10px;line-height:10px}
p{margin:0}
.l{float:left;width:100px;height:20px;background-color:red}
.f{float:right;width:80px;height:40px;background-color:blue}
</style></head><body><div class="l"></div><div class="f"></div>
<p>aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa aaaa</p>
</body></html>
]])
local wrap_rich = Layout.build(wrap_doc, fonts, 480, 800)
local lbox = find_op(wrap_rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 0 and op.y == 0 and op.w == 100 and op.h == 20
end)
check(lbox ~= nil, 'left float placed at containing block left')
local rbox = find_op(wrap_rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 220 and op.y == 0 and op.w == 80 and op.h == 40
end)
check(rbox ~= nil, 'right float placed at containing block right')
local first_line = find_op(wrap_rich.ops, function(op)
  return op.kind == 'text' and op.y == 0
end)
local second_line = find_op(wrap_rich.ops, function(op)
  return op.kind == 'text' and op.y == 20 and op.x == 0
end)
local third_line = find_op(wrap_rich.ops, function(op)
  return op.kind == 'text' and op.y == 40 and op.x == 0
end)
check(first_line ~= nil and first_line.x == 100, 'line box narrows beside left float')
check(first_line ~= nil and #first_line.text * 8 <= 120, 'first wrapped line fits between both floats')
check(second_line ~= nil and #second_line.text * 8 <= 220, 'second line widens below shorter float')
check(third_line ~= nil, 'lines return to full width below floats')

local clear_doc = load_html([[
<html><head><style>
html,body{margin:0;padding:0}
body{width:300px;font-size:10px;line-height:10px}
.l{float:left;width:100px;height:20px;background-color:red}
.f{float:right;width:80px;height:40px;background-color:blue}
#c{clear:both}
</style></head><body><div class="l"></div><div class="f"></div><div id="c">After</div></body></html>
]])
local clear_rich = Layout.build(clear_doc, fonts, 480, 800)
local after = find_op(clear_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'After'
end)
check(after ~= nil and after.x == 0 and after.y == 40, 'clear both starts below the tallest float')

local cascade_doc = load_html([[
<html><head><style>
html{font-size:10px;line-height:1;color:white}
body{margin:0;width:300px}
div{color:red;font-weight:bold}
#x{color:green}
p{font-size:20px;line-height:2;color:red !important}
#r{text-align:right}
</style></head><body><div id="x"><p id="p" style="color:blue !important; text-align:center">Hi <span id="sp">there</span></p><p id="r" style="font-size:10px">end</p></div></body></html>
]])
local cstyles = Style.compute_tree(cascade_doc)
local pstyle = cstyles[by_id(cascade_doc, 'p')]
local spstyle = cstyles[by_id(cascade_doc, 'sp')]
check(
  pstyle ~= nil and pstyle.color.b == 1 and pstyle.color.r == 0,
  'inline important color beats stylesheet important'
)
eq(pstyle.font_size, 20, 'font size in px')
eq(pstyle.line_height, 40, 'unitless line height multiplies font size')
eq(pstyle.text_align, 'center', 'inline text align')
eq(spstyle.font_size, 20, 'font size inherited by inline span')
eq(spstyle.line_height, 40, 'line height inherited by inline span')
eq(spstyle.text_align, 'center', 'text align inherited by inline span')
local c_rich = Layout.build(cascade_doc, fonts, 480, 800)
local hi = find_op(c_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'Hi'
end)
local there = find_op(c_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'there'
end)
check(hi ~= nil and there ~= nil and hi.y == there.y, 'inline styles stay on one line')
check(hi.x > 30 and there.x > hi.x, 'centered inline runs are offset together')
local end_op = find_op(c_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'end'
end)
check(end_op ~= nil and end_op.x == 276, 'right-aligned line ends at content edge')

local linked_doc = load_html(
  [[
<html><head>
<link rel="stylesheet" href="/base.css">
<link rel="stylesheet" href="/print.css" media="print">
</head><body><div id="box">Linked</div></body></html>
]],
  'https://example.org/page'
)
local linked_styles = Style.compute_tree(linked_doc, {
  width = 480,
  height = 800,
  stylesheets = {
    ['https://example.org/base.css'] = '#box { width: 100px; background-color: red } @media screen and (max-width: 700px) { #box { width: 200px } }',
    ['https://example.org/print.css'] = '#box { width: 50px }',
  },
})
eq(linked_styles[by_id(linked_doc, 'box')].width, '200px', 'linked stylesheet media rule applies')
check(linked_styles[by_id(linked_doc, 'box')].background_color.r == 1, 'linked stylesheet declarations apply')

local deep_sibling_html = [[
<html><head><style>
html,body{margin:0;padding:0}
.lead ~ p { color: red }
.lead + p { font-size: 20px }
p:last-child { text-align: right }
</style></head><body><div>
<p class="lead">lead</p><p id="s2">two</p><p>three</p><p>four</p><p>five</p><p>six</p>
<p>seven</p><p>eight</p><p>nine</p><p>ten</p><p id="tail">tail</p>
</div></body></html>
]]
local deep_doc = load_html(deep_sibling_html)
local deep_styles = Style.compute_tree(deep_doc)
local deep_s2 = deep_styles[by_id(deep_doc, 's2')]
local deep_tail = deep_styles[by_id(deep_doc, 'tail')]
local deep_third = deep_styles[find_node(deep_doc, function(n)
  return n.type == 'element' and n.tag == 'p' and n.attrs.id == nil and n.attrs.class == nil
end)]
check(
  deep_tail.color.r > 0.99 and deep_tail.color.g == 0,
  'rich sibling selector matches beyond eight siblings'
)
eq(deep_s2.font_size, 20, 'rich adjacent sibling selector matches first follower')
eq(deep_tail.font_size, 16, 'rich adjacent sibling does not match later siblings')
eq(deep_tail.text_align, 'right', 'rich :last-child matches the final sibling')
eq(deep_s2.text_align, 'left', 'rich :last-child does not match earlier siblings')
eq(deep_third.font_size, 16, 'rich third sibling keeps default font size')

local many = {}
for i = 1, 400 do
  many[i] = '.c' .. i .. '{color:red}'
end
local rules = {}
Style.parse_sheet(table.concat(many), rules, 0)
check(#rules <= 192, 'stylesheet rule count is capped')

local bad = load_html('<html><body><p style="color:notacolor;width:10px">x</p></body></html>')
local bad_styles = Style.compute_tree(bad)
local pbad = bad_styles[by_tag(bad, 'p')]
check(pbad ~= nil and pbad.color.r == 0 and pbad.color.g == 0, 'invalid color falls back to inherited black')
eq(pbad.width, '10px', 'valid layout declaration survives invalid color')

local radius_doc = load_html([[
<html><head><style>
html,body{margin:0;padding:0}
#pill{width:196px;height:36px;border-radius:20px;background-color:#36c;border:2px solid #fff;color:black}
#dot{width:20px;height:20px;border-radius:50%;background-color:black}
#mixed{width:80px;height:40px;border-radius:4px 8px 12px 16px}
</style></head><body><div id="pill">Go</div><div id="dot"></div><div id="mixed">Mix</div></body></html>
]])
local radius_styles = Style.compute_tree(radius_doc)
eq(radius_styles[by_id(radius_doc, 'mixed')].border_top_left_radius, '4px', 'radius shorthand top left')
eq(radius_styles[by_id(radius_doc, 'mixed')].border_top_right_radius, '8px', 'radius shorthand top right')
eq(
  radius_styles[by_id(radius_doc, 'mixed')].border_bottom_right_radius,
  '12px',
  'radius shorthand bottom right'
)
eq(
  radius_styles[by_id(radius_doc, 'mixed')].border_bottom_left_radius,
  '16px',
  'radius shorthand bottom left'
)
local radius_rich = Layout.build(radius_doc, fonts, 480, 800)
local pill_bg = find_op(radius_rich.ops, function(op)
  return op.kind == 'fill'
    and op.color == 0
    and op.x == 0
    and op.y == 0
    and op.w == 200
    and op.h == 40
    and op.radius == 20
end)
check(pill_bg ~= nil, 'rounded button background uses a rounded fill')
local pill_strip = find_op(radius_rich.ops, function(op)
  return op.kind == 'pattern' and op.x > 0 and op.y == 0 and op.w < 200 and op.density == 82
end)
check(pill_strip ~= nil, 'rounded patterned background clips corner strips')
local pill_border = find_op(radius_rich.ops, function(op)
  return op.kind == 'outline'
    and op.x == 0
    and op.y == 0
    and op.w == 200
    and op.h == 40
    and op.radius == 20
    and op.line_width == 2
end)
check(pill_border ~= nil, 'uniform rounded border painted as rounded outline')
check(pill_border.color == 0, 'white border maps to paper ink')
local dot_bg = find_op(radius_rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.w == 20 and op.h == 20 and op.radius == 10
end)
check(dot_bg ~= nil, 'percentage radius clamps to half the box size')

local backdrop_doc = load_html([[
<html><head><style>
html,body{margin:0;padding:0}
#band{width:200px;background-color:#ff6600;color:#000}
#blue{width:200px;background-color:#36c;color:#fff}
</style></head><body>
<div id="band"><p style="margin:0">Dark band text</p></div>
<div id="blue"><p style="margin:0">Light band text</p></div>
</body></html>
]])
local backdrop_rich = Layout.build(backdrop_doc, fonts, 480, 800)
check(find_op(backdrop_rich.ops, function(op)
  return op.kind == 'fill' and op.color == 0 and op.radius == 3
end) ~= nil, 'dark text on halftone gets a paper backdrop')
check(find_op(backdrop_rich.ops, function(op)
  return op.kind == 'fill' and op.color == 15 and op.radius == 3
end) ~= nil, 'light text on halftone gets an ink backdrop')

local function cfont(name, px, lh, per)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * per
    end,
  }
end

local function cdetailed_fonts()
  local roles = {
    small = cfont('small', 17, 20, 8),
    medium = cfont('medium', 20, 24, 10),
    large = cfont('large', 26, 30, 12),
  }
  local cache = {}
  function roles:size(px, sample)
    local face, lh, per = 'Latin', px + 4, 10
    for _, cp in utf8.codes(sample) do
      if cp >= 0x0600 and cp <= 0x08FF then
        return nil, 'invalid_argument'
      elseif
        (cp >= 0x2190 and cp <= 0x23FF)
        or (cp >= 0x25A0 and cp <= 0x27BF)
        or (cp >= 0x1F000 and cp <= 0x1FAFF)
      then
        face, lh, per = 'Symbols', px + 12, 6
      elseif (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF) then
        face, lh, per = 'CJK', px + 6, 12
      end
    end
    local key = face .. ':' .. px
    local resolved = cache[key]
    if not resolved then
      resolved = cfont(face, px, lh, per)
      cache[key] = resolved
    end
    return resolved
  end
  return roles
end

local cf = cdetailed_fonts()
local mixed_doc = load_html([[
<html><head><style>html,body{margin:0;padding:0}p{margin:0;font-size:16px;line-height:1}</style></head>
<body><p>Hello中😀<br>Next</p></body></html>
]])
local mixed_rich = Layout.build(mixed_doc, cf, 480, 800)
local m_hello = find_op(mixed_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'Hello'
end)
local m_cjk = find_op(mixed_rich.ops, function(op)
  return op.kind == 'text' and op.text == '中'
end)
local m_emoji = find_op(mixed_rich.ops, function(op)
  return op.kind == 'text' and op.text == '😀'
end)
local m_next = find_op(mixed_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'Next'
end)
check(m_hello and m_cjk and m_emoji and m_next, 'mixed script rich text emits per-run ops')
eq(m_hello.font.name, 'Latin', 'rich latin run font')
eq(m_cjk.font.name, 'CJK', 'rich cjk run font')
eq(m_emoji.font.name, 'Symbols', 'rich symbol run font')
eq(m_cjk.x - m_hello.x, 50, 'rich cjk op starts after latin width')
eq(m_emoji.x - m_cjk.x, 36, 'rich emoji op starts after cjk width')
check(m_next.y - m_hello.y >= 32, 'rich line height floors to fallback font height')

local style_doc = load_html([[
<html><head><style>html,body{margin:0;padding:0}p{margin:0;font-size:16px}</style></head>
<body><p><span style="font-weight:bold">Bold</span> <span style="font-style:italic">Italic</span> <span style="font-family:monospace">Mono</span></p></body></html>
]])
local style_rich = Layout.build(style_doc, cdetailed_fonts(), 480, 800)
local bold_op = find_op(style_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'Bold'
end)
local italic_op = find_op(style_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'Italic'
end)
local mono_op = find_op(style_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'Mono'
end)
check(bold_op and italic_op and mono_op, 'weight style and family spans still render')
eq(bold_op.font.name, 'Latin', 'bold span uses host coverage font')
eq(italic_op.font.name, 'Latin', 'italic span uses host coverage font')
eq(mono_op.font.name, 'Latin', 'monospace span uses host coverage font')
check(bold_op.font == mono_op.font, 'host exposes no weight style or family selection')

local arabic_doc = load_html([[
<html><head><style>html,body{margin:0;padding:0}p{margin:0;font-size:16px}</style></head>
<body><p>Hi ب</p></body></html>
]])
local arabic_rich = Layout.build(arabic_doc, cdetailed_fonts(), 480, 800)
local arabic_op = find_op(arabic_rich.ops, function(op)
  return op.kind == 'text' and op.text == 'ب'
end)
check(arabic_op ~= nil, 'arabic run still emits an op')
eq(arabic_op.font.name, 'medium', 'rejected sample falls back to base role font')
