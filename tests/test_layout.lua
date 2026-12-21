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
check(rawget(L.lines[1], 'text') == nil, 'text line uses compact array slots')
eq(L.lines[1].kind, 'text', 'compact text line reports kind')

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
check(rawget(line.links[1], 'href') == nil, 'link span uses compact array slots')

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

local function dfont(name, px, lh, per)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * per
    end,
  }
end

local function detailed_fonts()
  local roles = {
    small = dfont('small', 17, 20, 8),
    medium = dfont('medium', 20, 24, 10),
    large = dfont('large', 26, 30, 12),
  }
  local cache = {}
  function roles:size(px, sample)
    local face, lh, per = 'Latin', px + 4, 10
    for _, cp in utf8.codes(sample) do
      if
        (cp >= 0x2190 and cp <= 0x23FF)
        or (cp >= 0x25A0 and cp <= 0x27BF)
        or (cp >= 0x1F000 and cp <= 0x1FAFF)
      then
        face, lh, per = 'Symbols', px + 12, 6
      elseif (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF) then
        face, lh, per = 'CJK', px + 6, 14
      end
    end
    local key = face .. ':' .. px
    local resolved = cache[key]
    if not resolved then
      resolved = dfont(face, px, lh, per)
      cache[key] = resolved
    end
    return resolved
  end
  return roles
end

local DF = detailed_fonts()
local DM = Layout.new(DF, { width = 480 })
DM:begin_block('p', {}, 1)
DM:add_text('Hello中😀end')
DM:end_block()
local dm_line = DM.lines[1]
eq(dm_line.text, 'Hello中😀end', 'mixed token text kept')
eq(#dm_line.runs, 4, 'mixed token emits per-run fallback fonts')
eq(dm_line.runs[1].text, 'Hello', 'first run latin text')
eq(dm_line.runs[1].font.name, 'Latin', 'first run latin font')
eq(dm_line.runs[1].dx, 0, 'first run starts at line start')
eq(dm_line.runs[2].text, '中', 'second run cjk text')
eq(dm_line.runs[2].font.name, 'CJK', 'second run cjk font')
eq(dm_line.runs[2].dx, 50, 'second run follows measured latin width')
eq(dm_line.runs[3].text, '😀', 'third run emoji text')
eq(dm_line.runs[3].font.name, 'Symbols', 'third run symbol font')
eq(dm_line.runs[3].dx, 92, 'third run follows measured cjk width')
eq(dm_line.runs[4].text, 'end', 'fourth run latin text')
eq(dm_line.runs[4].font.name, 'Latin', 'fourth run latin font')
eq(dm_line.runs[4].dx, 116, 'fourth run follows measured symbol width')
eq(dm_line.w, 146, 'mixed line width sums run widths')
eq(dm_line.line_height, 32, 'line height grows to fallback font')
eq(dm_line.h, 38, 'line step includes fallback font gap')

local DW = Layout.new(detailed_fonts(), { width = 150 })
DW:begin_block('p', {}, 1)
DW:add_text('Hello中😀end')
DW:end_block()
eq(#DW.lines, 2, 'mixed token wraps at run widths')
eq(DW.lines[1].text .. DW.lines[2].text, 'Hello中😀end', 'wrap preserves mixed text')
check(DW.lines[1].w <= DW.inner, 'first wrapped mixed line fits')
check(DW.lines[2].w <= DW.inner, 'second wrapped mixed line fits')
eq(DW.lines[1].runs[1].font.name, 'Latin', 'wrapped line keeps per-run font start')
eq(DW.lines[2].runs, nil, 'single-run wrapped line omits runs table')
eq(DW.lines[2].font.name, 'Latin', 'wrapped trailing line keeps resolved font')

local DL = Layout.new(detailed_fonts(), { width = 480 })
DL:begin_block('p', {}, 1)
DL:add_text('中', 'https://example.org/a', nil, nil, false)
DL:end_block()
local dl_line = DL.lines[1]
eq(dl_line.links[1].x, 16, 'link span starts at margin')
eq(dl_line.links[1].w, 42, 'link span uses cjk run width')
eq(dl_line.links[1].underline, false, 'link underline flag preserved')
eq(dl_line.runs, nil, 'single-run link line omits runs table')
eq(dl_line.font.name, 'CJK', 'link run uses cjk font')

local DP = Layout.new(detailed_fonts(), { width = 480 })
DP:begin_block('pre', {}, 1)
DP:pre_line('  x中')
DP:end_block()
eq(DP.lines[1].text, '  x中', 'pre line preserves spaces')
eq(#DP.lines[1].runs, 2, 'pre line splits fallback runs')
eq(DP.lines[1].runs[1].text, '  x', 'pre latin run keeps spaces')
eq(DP.lines[1].runs[2].font.name, 'CJK', 'pre cjk run font')

local PB = Layout.new(fonts, { width = 480 })
PB:begin_block('p', {}, 1)
PB:add_text('plain')
PB:end_block()
eq(PB.lines[1].runs, nil, 'plain lines omit per-run tables')
eq(PB.lines[1].font, 'medium', 'plain line keeps its role font')

local fresh_roles = detailed_fonts()
fresh_roles.size = function(_, px)
  return dfont('Latin', px, px + 4, 10)
end
local FL = Layout.new(fresh_roles, { width = 480 })
FL:begin_block('p', {}, 1)
FL:add_text('Hello world')
FL:end_block()
eq(FL.lines[1].text, 'Hello world', 'multi-word line text preserved')
eq(FL.lines[1].runs, nil, 'equivalent host faces collapse into one line font')
eq(FL.lines[1].font.name, 'Latin', 'collapsed line keeps the canonical face')
