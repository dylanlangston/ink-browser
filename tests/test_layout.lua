local Layout = dofile('src/layout.lua')

local function font(name, px, lh)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * 10
    end,
  }
end
local fonts =
  { small = font('small', 17, 20), medium = font('medium', 20, 24), large = font('large', 26, 30) }

local L = Layout.new(fonts, { width = 220 })
L:begin_block('p', {}, 1)
L:add_text('hello world foo bar baz qux')
L:end_block()
check(#L.lines >= 2, 'long paragraph wraps')
for _, line in ipairs(L.lines) do
  check(line.w <= L.inner, 'wrapped line fits inner width: ' .. line.w)
  check(line.x >= 16, 'line starts inside margin')
end
eq(L.lines[1].text, 'hello world foo', 'wrap breaks on spaces')
eq(L.lines[2].text, 'bar baz qux', 'second line has remaining words')

local A = Layout.new(fonts, { width = 480 })
A:begin_block('p', { align = 'center' }, 1)
A:add_text('centered')
A:end_block()
check(A.lines[1].x > 16, 'centered line is offset from margin')
eq(A.lines[1].text, 'centered', 'centered text kept')

local H = Layout.new(fonts, { width = 480 })
H:begin_block('p', {}, 1)
H:add_text('link', 'https://example.org/a')
H:add_text(' tail')
H:end_block()
eq(#H.lines, 1, 'inline link stays on one line')
local line = H.lines[1]
eq(line.text, 'link tail', 'link and tail text joined')
eq(#line.links, 1, 'one link span recorded')
eq(line.links[1].href, 'https://example.org/a', 'link href recorded')
eq(line.links[1].x, 16, 'link span starts at line x')
eq(line.links[1].w, 40, 'link span width measured')
check(line.links[1].download == nil, 'normal link has no download attribute')

local D = Layout.new(fonts, { width = 480 })
D:begin_block('p', {}, 1)
D:add_text('report', 'https://example.org/file.pdf', 'Report.pdf')
D:add_text('plain', 'https://example.org/file.pdf')
D:end_block()
eq(D.lines[1].links[1].download, 'Report.pdf', 'link span keeps download attribute')
check(D.lines[1].links[2].download == nil, 'adjacent download/normal links stay separate')

local B = Layout.new(fonts, { width = 480 })
B:begin_block('li', { bullet = '•' }, 1)
B:add_text('main page')
B:end_block()
eq(B.lines[1].text, '• main page', 'bullet added once at block start')

local N = Layout.new(fonts, { width = 220 })
N:begin_block('p', {}, 1)
N:add_text('x', 'https://example.org/long')
N:add_token(string.rep('a', 40), nil)
N:end_block()
check(#N.lines >= 3, 'long token is split across lines')
for _, l in ipairs(N.lines) do
  check(l.w <= N.inner, 'split token fits width')
end

local P = Layout.new(fonts, { width = 480 })
P:begin_block('pre', { font = 'small' }, 1)
P:pre_line('  two spaces')
P:pre_line('second')
P:end_block()
eq(P.lines[1].text, '  two spaces', 'preformatted line preserves spaces')
eq(P.lines[2].text, 'second', 'preformatted line keeps line break')

local I = Layout.new(fonts, { width = 480 })
I:begin_block('p', {}, 1)
I:image({ url = 'https://example.org/i.jpg', alt = 'Photo', w = 250, h = 163 })
I:end_block()
eq(#I.images, 1, 'image record added')
eq(I.images[1].index, 1, 'image indexed')
eq(I.images[1].box.w, 250, 'image hint width used')
eq(I.images[1].box.h, 163, 'image aspect ratio preserved')
eq(I.lines[1].kind, 'image', 'image line emitted')

local S = Layout.new(fonts, { width = 220 })
S:begin_block('p', {}, 1)
S:image({ url = 'https://example.org/big.jpg', alt = 'Big', w = 600, h = 400 })
S:end_block()
check(S.images[1].box.w <= S.inner, 'wide image scaled to fit')
check(S.images[1].box.h <= 280, 'tall image capped')
eq(S.lines[1].kind, 'image', 'scaled image line')

local F = Layout.new(fonts, { width = 480 })
F:begin_block('p', {}, 1)
F:field({ label = 'Search', name = 'search' })
F:end_block()
eq(F.lines[1].kind, 'field', 'form field line')
eq(F.lines[1].field.label, 'Search', 'field label stored')
check(F.lines[1].field.box.w > 0, 'field has a box')

local R = Layout.new(fonts, { width = 480 })
R:rule()
eq(R.lines[1].kind, 'rule', 'horizontal rule emitted')
