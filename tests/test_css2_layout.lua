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
      return #s * 7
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
  return DOM.build(ctx, 'page.html', base or 'https://example.org/', {
    max_nodes = 3500,
    max_text = 131072,
    keep_nbsp = true,
  })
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

local function by_class(doc, cls)
  return find_node(doc, function(n)
    return n.type == 'element' and n.attrs and n.attrs.class == cls
  end)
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
  for _, c in ipairs(box.positioned or {}) do
    local hit = find_box(c, pred)
    if hit then
      return hit
    end
  end
  return nil
end

local function box_class(box, cls)
  return find_box(box, function(b)
    return b.kind == 'element' and b.node and b.node.attrs and b.node.attrs.class == cls
  end)
end

local function box_id(box, id)
  return find_box(box, function(b)
    return b.node and b.node.attrs and b.node.attrs.id == id
  end)
end

local function box_tag(box, tag)
  return find_box(box, function(b)
    return b.kind == 'element' and b.node and b.node.tag == tag
  end)
end

local function bw(box)
  return box.b.left + box.p.left + box.w + box.p.right + box.b.right
end

local function bh(box)
  return box.b.top + box.p.top + box.h + box.p.bottom + box.b.bottom
end

local function near(a, b, eps, msg)
  eps = eps or 0.01
  check(
    type(a) == 'number' and math.abs(a - b) <= eps,
    (msg or 'near') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a)
  )
end

local acid2_html = fixture('acid2.html')
local acid2_doc = load_html(acid2_html, 'http://acid2.acidtests.org/')
local acid2_styles, acid2_pseudos = Style.compute_tree(acid2_doc)

local html_style = acid2_styles[by_tag(acid2_doc, 'html')]
local body_style = acid2_styles[by_tag(acid2_doc, 'body')]
local intro_style = acid2_styles[by_class(acid2_doc, 'intro')]
local top_style = acid2_styles[by_id(acid2_doc, 'top')]
local picture_style = acid2_styles[by_class(acid2_doc, 'picture')]
local picture_node = by_class(acid2_doc, 'picture')
local picp_node = find_node(picture_node, function(n)
  return n.type == 'element' and n.tag == 'p'
end)
local picp_style = acid2_styles[picp_node]
local pbad_node = by_class(acid2_doc, 'bad')
local pbad_style = acid2_styles[pbad_node]
local quote_node = by_tag(acid2_doc, 'blockquote')
local quote_style = acid2_styles[quote_node]
local address_node = by_tag(acid2_doc, 'address')
local address_style = acid2_styles[address_node]
local forehead_style = acid2_styles[by_class(acid2_doc, 'forehead')]
local eyes_style = acid2_styles[by_class(acid2_doc, 'eyes')]
local eyes_a_style = acid2_styles[by_id(acid2_doc, 'eyes-a')]
local eyes_b_style = acid2_styles[by_id(acid2_doc, 'eyes-b')]
local eyes_c_style = acid2_styles[by_id(acid2_doc, 'eyes-c')]
local nose_node = by_class(acid2_doc, 'nose')
local nose_style = acid2_styles[nose_node]
local empty_style = acid2_styles[by_class(acid2_doc, 'empty')]
local smile_style = acid2_styles[by_class(acid2_doc, 'smile')]
local chin_style = acid2_styles[by_class(acid2_doc, 'chin')]
local parser_node = by_class(acid2_doc, 'parser')
local parser_style = acid2_styles[parser_node]
local image_test_style = acid2_styles[by_class(acid2_doc, 'image-height-test')]
local ul_node = by_tag(acid2_doc, 'ul')
local ul_style = acid2_styles[ul_node]
local li1_style = acid2_styles[by_class(acid2_doc, 'first-part')]
local li2_style = acid2_styles[by_class(acid2_doc, 'second-part')]
local li3_style = acid2_styles[by_class(acid2_doc, 'third-part')]
local li4_style = acid2_styles[by_class(acid2_doc, 'fourth-part')]

eq(html_style.font_size, 12, 'html base font 12px')
near(html_style.line_height, 14.4, 0.001, 'html normal line-height')
eq(html_style.overflow, 'hidden', 'root overflow hidden parsed')
eq(body_style.margin_top, '0', 'body margin reset')
eq(intro_style.font_size, 24, 'intro 2em font size')
eq(intro_style.position, 'relative', 'intro positioned relative')
eq(intro_style.z_index, '2', 'intro stacking z-index')
eq(intro_style.margin_top, '3.5em', 'intro em margin preserved')
eq(intro_style.border.top.width, 'thin', 'intro thin border')
eq(top_style.font_size, 24, 'top heading 2em font size')
eq(top_style.line_height, 24, 'top heading 24px line height')
eq(top_style.white_space, 'pre', 'top heading preformatted')
eq(picture_style.background_color, nil, 'appendix data:text/css clears picture background')
eq(picture_style.background_image, nil, 'appendix data:text/css clears picture image')
eq(picture_style.border.top.width, '1em', 'picture transparent border width kept')
eq(picture_style.border.top.color, 'transparent', 'picture border transparent')
eq(picture_style.margin_bottom, '100em', 'picture deep bottom margin')
eq(picp_style.position, 'fixed', 'scalp bar fixed')
eq(picp_style.top, '9em', 'scalp top')
eq(picp_style.left, '11em', 'scalp left')
eq(picp_style.width, '140%', 'scalp percentage width')
eq(picp_style.max_width, '4em', 'scalp max width')
eq(picp_style.min_height, '1em', 'scalp min height')
eq(picp_style.max_height, '2mm', 'scalp max height')
eq(picp_style.border.bottom.width, '0.5em', 'scalp yellow border bottom')
eq(picp_style.border.bottom.color, 'yellow', 'scalp border yellow')
eq(picp_style.background_color.r, 0, 'scalp black background')
eq(pbad_style.margin_top, '3em', 'adjacent p + table + p rule matches bad paragraph')
eq(pbad_style.border.bottom.color, 'red', 'bad paragraph red border')
eq(pbad_style.z_index, 'auto', 'p + p rule does not match bad paragraph')
eq(pbad_style.background_color.r, 0, 'bad paragraph background stays black')
eq(quote_style.position, 'absolute', 'blockquote absolute')
eq(quote_style.margin_left, '60px', 'blockquote left margin')
eq(quote_style.border.left.width, '2em', 'blockquote left border')
eq(quote_style.border.right.style, 'solid', 'blockquote right border style')
eq(quote_style.border.top.style, 'none', 'blockquote top border removed')
eq(address_style.float, 'right', 'escaped attribute descendant selector matches address')
eq(address_style.width, '48px', 'address fixed width')
eq(address_style.height, '12px', 'address fixed height')
eq(address_style.background_color.g, 1, 'address yellow background')
eq(forehead_style.width, '8em', 'forehead width')
eq(forehead_style.background_color.r, 1, 'forehead red fallback color')
eq(forehead_style.background_image ~= nil, true, 'forehead data URI background image kept')
eq(forehead_style.background_image:find('^data:image/png;base64,'), 1, 'forehead background is PNG data URI')
eq(forehead_style.border.left.color, 'black', 'forehead black border')
eq(eyes_style.position, 'absolute', 'eyes absolute')
eq(eyes_style.top, '5em', 'eyes top')
eq(eyes_style.left, '3em', 'eyes left')
eq(eyes_a_style.height, '0', 'eyes-a zero height')
eq(eyes_a_style.line_height, 24, 'eyes-a 2em line height')
eq(eyes_b_style.float, 'left', 'eyes-b float')
eq(eyes_b_style.background_attachment, 'fixed', 'eyes-b fixed background attachment')
eq(eyes_b_style.border.left.color, 'black', 'eyes-b left black border')
eq(eyes_b_style.border.right.color, 'red', 'eyes-b right red border')
eq(eyes_c_style.border.left.width, '2em', 'eyes-c left border width')
eq(eyes_c_style.border.left.color, 'yellow', 'eyes-c yellow left border')
eq(nose_style.float, 'left', 'nose float')
eq(nose_style.margin_top, '-2em', 'nose negative top margin')
eq(nose_style.margin_bottom, '-1em', 'nose negative bottom margin')
eq(nose_style.max_height, '3em', 'nose max height')
eq(nose_style.min_height, '80%', 'nose percentage min height preserved')
eq(nose_style.border.top.style, 'none', 'nose top border removed')
eq(nose_style.border.right.color, 'black', 'nose right border color')
eq(empty_style.height, '10%', 'empty percentage height preserved')
eq(smile_style.clear, 'both', 'smile clears both')
eq(smile_style.margin_left, '3em', 'smile horizontal margin')
eq(chin_style.background_image ~= nil, true, 'chin fixed background image kept')
eq(chin_style.background_repeat, 'no-repeat', 'chin background no-repeat')
eq(chin_style.background_attachment, 'fixed', 'chin background fixed')
eq(chin_style.line_height, 12, 'chin line height')
eq(parser_style.height, '1em', 'stray semicolon swallows later parser height rule')
eq(parser_style.width, '2em', 'unitless width declaration rejected')
eq(parser_style.margin_left, '5em', 'escaped property name ignored')
eq(parser_style.background_color.g, 1, 'parser background yellow')
eq(parser_style.border.left.width, '2em', 'parser border width from universal descendant selector')
eq(parser_style.border.left.color, 'black', 'parser border color black')
eq(parser_style.border.top.width, '0', 'parser top border zero')
eq(parser_style.content, nil, 'parser empty rule parsed')
eq(parser_style.color.g, 0.6470588235294118, 'parser orange color kept')
eq(image_test_style.font_size, 240, 'image-height-test 20em font size')
eq(image_test_style.height, '10px', 'image-height-test fixed height')
eq(image_test_style.overflow, 'hidden', 'image-height-test clips overflow')
eq(ul_style.display, 'table', 'ul display table')
eq(ul_style.margin_top, '-1em', 'table negative top margin')
eq(li1_style.display, 'table-cell', 'first li table-cell')
eq(li2_style.display, 'table', 'second li nested table')
eq(li3_style.height, '0.5em', 'third li half-em height')
eq(li4_style.list_style, 'none', 'fourth li list-style none')

local nose_divs = {}
local function collect_divs(node)
  if node.type == 'element' and node.tag == 'div' then
    nose_divs[#nose_divs + 1] = node
  end
  for _, c in ipairs(node.children or {}) do
    collect_divs(c)
  end
end
for _, c in ipairs(nose_node.children or {}) do
  if c.type == 'element' then
    collect_divs(c)
  end
end
local inner_div = nose_divs[#nose_divs]
local inner_pseudos = acid2_pseudos[inner_div]
check(inner_pseudos and inner_pseudos.before and inner_pseudos.after, 'nose inner div has :before and :after')
eq(inner_pseudos.before.content, '', 'empty generated content becomes empty string')
eq(inner_pseudos.before.display, 'block', 'generated content block display')
eq(inner_pseudos.before.border.top.style, 'none', 'before triangle top border none')
eq(inner_pseudos.before.border.right.color, 'yellow', 'before right border yellow')
eq(inner_pseudos.before.border.bottom.color, 'black', 'before bottom border black')
eq(inner_pseudos.before.border.left.color, 'yellow', 'before left border yellow')
eq(inner_pseudos.after.border.top.style, 'solid', 'after top border solid')
eq(inner_pseudos.after.border.top.color, 'black', 'after top border black')
eq(inner_pseudos.after.border.right.color, 'yellow', 'after right border yellow')
eq(inner_pseudos.after.border.bottom.style, 'none', 'after bottom border none')
eq(inner_pseudos.before.height, '0', 'before zero content height')

local built = Box.build(acid2_doc, fonts, 480, 800, 1)
local pic_box = box_class(built.html, 'picture')
local px = pic_box.x + pic_box.b.left + pic_box.p.left
local py = pic_box.y + pic_box.b.top + pic_box.p.top
local function local_rect(box)
  return box.x - px, box.y - py, bw(box), bh(box)
end
local function check_rect(name, box, x, y, w, h)
  check(box ~= nil, (name or 'box') .. ' exists')
  local bx, by, ww, hh = local_rect(box)
  near(bx, x, 0.05, (name or 'box') .. ' x')
  near(by, y, 0.05, (name or 'box') .. ' y')
  near(ww, w, 0.05, (name or 'box') .. ' width')
  near(hh, h, 0.05, (name or 'box') .. ' height')
end
near(pic_box.x + pic_box.b.left + pic_box.p.left, 48, 0.01, 'picture content origin x')
check(pic_box.x == 36, 'picture border box left')
local forehead = box_class(built.html, 'forehead')
local forehead_div = forehead.children[1]
check_rect('forehead border box', forehead, 48, 48, 120, 12)
eq(forehead_div.w, 144, 'forehead inner div 12em width overflows content')
check_rect('eyes', box_class(built.html, 'eyes'), 36, 60, 144, 24)
local nose = box_class(built.html, 'nose')
check_rect('nose border box', nose, 24, 84, 168, 48)
eq(nose.h, 36, 'nose content height clamped to max-height 3em')
local nose_inner = nose.children[1]
near(nose_inner.w, 120, 0.01, 'nose child content width excludes padding')
near(bw(nose_inner), 144, 0.01, 'nose child border box fills nose content width')
near(bh(nose_inner), 48, 0.01, 'nose child padding creates overflow height')
local nose_square = nose_inner.children[1]
check_rect('nose centered square', nose_square, 96, 96, 24, 24)
local before_box = nose_square.children[1]
local after_box = nose_square.children[2]
check(before_box and before_box.kind == 'pseudo', 'before pseudo box built')
check(after_box and after_box.kind == 'pseudo', 'after pseudo box built')
check_rect('before triangle box', before_box, 96, 96, 24, 12)
check_rect('after triangle box', after_box, 96, 108, 24, 12)
check_rect('empty box', box_class(built.html, 'empty'), 75, 63, 270, 0)
local smile = box_class(built.html, 'smile')
check_rect('smile', smile, 36, 120, 348, 24)
local smile_div = smile.children[1]
check_rect('smile bar relative shift', smile_div, 36, 132, 144, 24)
local smile_box = smile_div.children[1]
check_rect('smile absolute box', smile_box, 48, 132, 120, 24)
local span = smile_box.children[1]
check_rect('smile span float', span, 60, 132, 96, 12)
local em = span.children[1]
check_rect('smile em float', em, 72, 132, 72, 24)
local strong = em.children[1]
check(strong ~= nil and strong.h == 0 and strong.w == 72, 'strong width 6em and zero height')
check_rect('chin', box_class(built.html, 'chin'), 48, 156, 120, 12)
local parser_box = box_class(built.html, 'parser')
check_rect('parser border box', parser_box, 60, 168, 96, 12)
near(parser_box.w, 24, 0.01, 'parser content width 2em')
near(parser_box.p.left, 12, 0.01, 'parser padding 1em')
near(parser_box.b.left, 24, 0.01, 'parser border 2em')
local ul_box = box_tag(built.html, 'ul')
check_rect('table ul', ul_box, 84, 180, 48, 12)
local cells = {}
for _, c in ipairs(ul_box.children or {}) do
  if c.kind == 'element' then
    cells[#cells + 1] = c
  end
end
eq(#cells, 4, 'table has four laid cells')
for i, c in ipairs(cells) do
  check_rect('table cell ' .. i, c, 84 + (i - 1) * 12, 180, 12, 12)
end
local image_test = box_class(built.html, 'image-height-test')
check_rect('image-height-test', image_test, 0, 192, 420, 10)

local fixed_p = nil
local bad_p = nil
for _, c in ipairs(pic_box.positioned or {}) do
  if c.node and c.node.tag == 'p' then
    if c.node.attrs.class == 'bad' then
      bad_p = c
    else
      fixed_p = c
    end
  end
end
check(fixed_p ~= nil and bad_p ~= nil, 'both fixed paragraphs collected')
eq(fixed_p.fixed, true, 'first paragraph marked fixed')
near(fixed_p.x, 132, 0.01, 'fixed scalp x')
near(fixed_p.y, 108, 0.01, 'fixed scalp y')
near(fixed_p.w, 48, 0.01, 'fixed scalp max-width clamps 140 percent width')
near(fixed_p.h, 12, 0.01, 'fixed scalp min-height overrides max-height')
near(bh(fixed_p), 18, 0.01, 'fixed scalp black height plus yellow border')
near(bad_p.y, 144, 0.01, 'bad paragraph margin-top 3em moves it down')
near(bad_p.h, 12, 0.01, 'bad paragraph content height')
near(bh(bad_p), 15, 0.01, 'bad paragraph border adds medium red bottom border')
local quote = find_box(built.html, function(b)
  return b.kind == 'element' and b.node and b.node.tag == 'blockquote'
end)
check_rect('absolute blockquote', quote, 60, 36, 96, 12)
local eyes_a = box_id(built.html, 'eyes-a')
local eyes_b = box_id(built.html, 'eyes-b')
local eyes_c = box_id(built.html, 'eyes-c')
check_rect('eyes-a', eyes_a, 36, 60, 144, 0)
check_rect('eyes-b', eyes_b, 36, 60, 144, 24)
check_rect('eyes-c', eyes_c, 36, 60, 144, 24)
local replaced_run = nil
for _, line in ipairs(eyes_a.lines or {}) do
  for _, run in ipairs(line.runs or {}) do
    if run.kind == 'replaced' then
      replaced_run = run
    end
  end
end
check(replaced_run ~= nil, 'inner object becomes inline replaced run')
eq(replaced_run.image.w, 96, 'eyes object PNG width')
eq(replaced_run.image.h, 24, 'eyes object PNG height')
near(replaced_run.metrics.border.right, 12, 0.01, 'inner object 1em right border')
near(replaced_run.metrics.pad.left, 11, 0.01, 'inner object left padding')
near(replaced_run.metrics.pad.right, 12, 0.01, 'inner object right padding')
near(replaced_run.w, 131, 0.01, 'inner object total inline width')
check(replaced_run.text == nil, 'fallback object text does not replace loaded object')

local rich = Layout.build(acid2_doc, fonts, 480, 800)
eq(rich.scale, 1, 'Acid2 page fits 480px viewport without scaling')
check(#rich.ops > 50, 'Acid2 emits paint ops')
check(#rich.ops < 1000, 'Acid2 op list stays bounded')
local function find_op_in(ops, pred)
  for i, op in ipairs(ops) do
    if pred(op) then
      return op, i
    end
  end
  return nil
end

local function find_op(pred)
  return find_op_in(rich.ops, pred)
end
local function count_ops(pred)
  local n = 0
  for _, op in ipairs(rich.ops) do
    if pred(op) then
      n = n + 1
    end
  end
  return n
end
local pfill, pfill_idx = find_op(function(op)
  return op.kind == 'fill'
    and op.color == 15
    and op.x == 132
    and op.y == 108
    and op.w == 48
    and op.fixed == true
end)
check(pfill ~= nil, 'fixed scalp black bar painted at viewport position')
local intro_bg, intro_idx = find_op(function(op)
  return op.kind == 'fill' and op.color == 0 and op.x == 48 and op.y == 84 and op.w == 384 and op.h > 50
end)
check(intro_bg ~= nil, 'intro white background painted')
check(pfill_idx < intro_idx, 'z-index 2 intro paints above fixed auto z-index bars')
local chin_tile = find_op(function(op)
  return op.kind == 'bgtile'
    and op.attachment == 'fixed'
    and op['repeat'] == 'no-repeat'
    and op.density
    and op.density > 70
    and op.tile_w == 64
    and op.tile_h == 64
end)
check(chin_tile ~= nil, 'chin fixed no-repeat background becomes a clipped bgtile op')
local red_patterns = count_ops(function(op)
  return op.kind == 'pattern' and op.density and op.density > 70 and op.density < 90
end)
local yellow_patterns = count_ops(function(op)
  return op.kind == 'pattern' and op.density and op.density <= 10
end)
check(red_patterns > 0, 'red maps to a dark dither pattern')
check(yellow_patterns > 0, 'yellow maps to a light dither pattern')
local table_cells = 0
for i = 1, 4 do
  local x = px + 84 + (i - 1) * 12
  local y = py + 180
  if
    find_op(function(op)
      return op.kind == 'fill' and op.color == 15 and op.x == x and op.y == y and op.w == 12 and op.h == 12
    end)
  then
    table_cells = table_cells + 1
  end
end
eq(table_cells, 4, 'table cells painted black across the row')
local diamond_ops = count_ops(function(op)
  return op.kind == 'fill'
    and op.color == 15
    and op.x >= px + 96
    and op.x + op.w <= px + 120
    and op.y >= py + 97
    and op.y < py + 120
end)
check(diamond_ops >= 10, 'zero-content borders rasterize the nose diamond triangles')
local eye_ops = count_ops(function(op)
  return (op.kind == 'pattern' or op.kind == 'fill')
    and op.x >= px + 60
    and op.x < px + 156
    and op.y >= py + 60
    and op.y < py + 84
    and (op.kind == 'pattern' or op.color == 0)
end)
check(eye_ops > 10, 'inline data-URI eyes object paints decoded pixels')
local image_test_ops = count_ops(function(op)
  return op.kind == 'fill' and op.color == 15 and op.y >= py + 192
end)
check(image_test_ops == 0, 'overflow hidden image-height-test does not paint large red image')

local triangle_html = [[
<html><head><style>
html,body{margin:0;padding:0}
#t{width:0;height:0;border-style:none solid solid;border-width:12px;border-color:red yellow black yellow}
</style></head><body><div id="t"></div></body></html>
]]
local triangle_doc = load_html(triangle_html)
local tri_styles = Style.compute_tree(triangle_doc)
local tstyle = tri_styles[by_id(triangle_doc, 't')]
eq(tstyle.border.top.style, 'none', 'triangle top border style none')
eq(tstyle.border.bottom.color, 'black', 'triangle bottom border black')
local tri_box = Box.build(triangle_doc, fonts, 480, 800, 1)
local tbox = box_id(tri_box.html, 't')
eq(tbox.w, 0, 'triangle content width zero')
near(bh(tbox), 12, 0.01, 'triangle border box height 12')
near(bw(tbox), 24, 0.01, 'triangle border box width 24')
local tri_rich = Layout.build(triangle_doc, fonts, 480, 800)
local widths = {}
local tblack = 0
for _, op in ipairs(tri_rich.ops) do
  if op.kind == 'fill' and op.color == 15 then
    tblack = tblack + 1
    widths[#widths + 1] = op.w
  end
end
check(tblack >= 8, 'triangle painted by scanline rows')
local max_w, min_w = 0, 999
for _, w in ipairs(widths) do
  if w > max_w then
    max_w = w
  end
  if w < min_w then
    min_w = w
  end
end
check(max_w >= 20 and max_w <= 24, 'triangle base spans up to 24px')
check(min_w <= 4, 'triangle apex narrows to a few pixels')

local one_px = acid2_html:match('url%(data:image/png;base64,([^%)]+)%)')
check(one_px ~= nil, 'found 1x1 background PNG in fixture')
local bg_html = [[
<html><head><style>
html,body{margin:0;padding:0}
#a{width:40px;height:20px;background:url(data:image/png;base64,]] .. one_px .. [[) no-repeat right bottom}
#b{width:50px;height:10px;background:url(data:image/png;base64,]] .. one_px .. [[) fixed 1px 0 no-repeat}
#c{width:30px;height:10px;background:url(data:image/png;base64,]] .. one_px .. [[)}
</style></head><body><div id="a"></div><div id="b"></div><div id="c"></div></body></html>
]]
local bg_doc = load_html(bg_html)
local bg_rich = Layout.build(bg_doc, fonts, 480, 800)
local tile_a = find_op_in(bg_rich.ops, function(op)
  return op.kind == 'bgtile' and op.x == 0 and op.y == 0 and op.w == 40 and op.h == 20
end)
check(tile_a ~= nil, 'no-repeat background emits bgtile clipped to box')
near(tile_a.pos_x, 39, 0.01, 'right background position')
near(tile_a.pos_y, 19, 0.01, 'bottom background position')
eq(tile_a.attachment, 'scroll', 'scroll attachment kept')
local tile_b = find_op_in(bg_rich.ops, function(op)
  return op.kind == 'bgtile' and op.x == 0 and op.y == 20 and op.w == 50 and op.h == 10
end)
check(tile_b ~= nil, 'fixed no-repeat background emits bgtile')
eq(tile_b.attachment, 'fixed', 'fixed attachment kept')
near(tile_b.pos_x, 1, 0.01, 'explicit 1px background x position')
near(tile_b.pos_y, 0, 0.01, 'default background y position')
local bg_c = find_op_in(bg_rich.ops, function(op)
  return op.kind == 'pattern' and op.x == 0 and op.y == 30 and op.w == 30 and op.h == 10 and op.density == 7
end)
check(bg_c ~= nil, 'repeated 1x1 PNG background paints as a pattern fill')

local parse_doc = load_html([[
<html><head><style>
.a{width:10px}
.b{height:1em; m\argin:2em;}; .c{height:3em}
.d{width:200}
.e{background:red pink}
.f{color:blue !important}
.g{color:red}
</style></head><body>
<div class="a"></div><div class="b"></div><div class="c"></div><div class="d"></div><div class="e"></div>
</body></html>
]])
local pstyles = Style.compute_tree(parse_doc)
local a_node = by_class(parse_doc, 'a')
local b_node = by_class(parse_doc, 'b')
local c_node = by_class(parse_doc, 'c')
local d_node = by_class(parse_doc, 'd')
local e_node = by_class(parse_doc, 'e')
local a_s, b_s, c_s, d_s, e_s =
  pstyles[a_node], pstyles[b_node], pstyles[c_node], pstyles[d_node], pstyles[e_node]
eq(a_s.width, '10px', 'valid rule before parser error applies')
eq(b_s.height, '1em', 'valid declaration before escaped property name applies')
eq(b_s.margin_left, '0', 'escaped property name m\\\\argin is ignored')
eq(c_s.height, 'auto', 'stray semicolon swallows the next rule selector')
eq(d_s.width, 'auto', 'unitless nonzero width rejected')
eq(e_s.background_color, nil, 'two-color background shorthand rejected')

local order_html = [[
<html><head><style>
html,body{margin:0;padding:0}
#box{position:relative;width:100px;height:20px;background:white}
#fixed{position:fixed;top:0;left:0;width:20px;height:20px;background:black}
#front{position:relative;z-index:2;width:30px;height:10px;background:white}
</style></head><body>
<div id="fixed"></div>
<div id="box"><div id="front"></div></div>
</body></html>
]]
local order_doc = load_html(order_html)
local order_rich = Layout.build(order_doc, fonts, 480, 800)
local fixed_i, front_i, box_i
for i, op in ipairs(order_rich.ops) do
  if op.kind == 'fill' and op.color == 15 and op.x == 0 and op.y == 0 and op.w == 20 and op.fixed then
    fixed_i = fixed_i or i
  end
  if op.kind == 'fill' and op.color == 0 and op.x == 0 and op.y == 0 and op.w == 100 and op.h == 20 then
    box_i = box_i or i
  end
  if op.kind == 'fill' and op.color == 0 and op.x == 0 and op.y == 0 and op.w == 30 and op.h == 10 then
    front_i = front_i or i
  end
end
check(fixed_i ~= nil and box_i ~= nil and front_i ~= nil, 'fixed, relative and z-index boxes painted')
check(fixed_i < box_i, 'positioned relative box comes after fixed auto box in tree order')
check(box_i < front_i, 'positive z-index child paints last')

local general_doc = load_html([[
<html><head><style>
html,body{margin:0;padding:0}
h1 ~ p { color: red }
h1 + p { font-size: 20px }
</style></head><body><h1>x</h1><p id="p1">one</p><p id="p2">two</p></body></html>
]])
local gstyles = Style.compute_tree(general_doc)
local gp1 = gstyles[by_id(general_doc, 'p1')]
local gp2 = gstyles[by_id(general_doc, 'p2')]
check(gp1.color.r > 0.99 and gp1.color.g == 0, 'general sibling selector matches following paragraph')
eq(gp1.text_align, 'left', 'unrelated property stays default')
eq(gp1.font_size, 20, 'adjacent sibling selector matches first paragraph')
eq(gp2.font_size, 16, 'adjacent sibling does not match second paragraph')
check(gp2.color.r > 0.99 and gp2.color.g == 0, 'general sibling matches all later paragraphs')

local obj_nodes = {}
local function collect_objects(node)
  if node.type == 'element' and node.tag == 'object' then
    obj_nodes[#obj_nodes + 1] = node
  end
  for _, c in ipairs(node.children or {}) do
    collect_objects(c)
  end
end
collect_objects(by_id(acid2_doc, 'eyes-a'))
eq(#obj_nodes, 3, 'three nested fallback objects in eyes-a')
eq(acid2_styles[obj_nodes[2]].width, '7.5em', 'object[type] matches the typed fallback object')
eq(acid2_styles[obj_nodes[1]].width, 'auto', 'object[type] does not match untyped outer object')
eq(acid2_styles[obj_nodes[3]].width, 'auto', 'object[type] does not match untyped inner image object')

local comment_doc = load_html([[
<html><head><style>
/* backslash before close does not escape it: \*/ .z { color: red }
</style></head><body><div class="z"></div></body></html>
]])
local comment_style = Style.compute_tree(comment_doc)[by_class(comment_doc, 'z')]
check(comment_style ~= nil and comment_style.color.r > 0.99, 'CSS comment ends at */ even with backslash')
