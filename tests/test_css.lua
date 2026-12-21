local CSS = dofile('src/css.lua')

local function el(tag, classes, id)
  local list, set = {}, {}
  for c in (classes or ''):gmatch('%S+') do
    list[#list + 1] = c
    set[c] = true
  end
  return { tag = tag, id = id, classes = list, set = set }
end

local empty = CSS.new()
eq(CSS.decls(empty, el('div', 'a', 'x')), nil, 'empty stylesheet matches nothing')
eq(empty.caches, 0, 'empty stylesheet skips selector traversal and caching')

local sheet = CSS.new()
CSS.parse(
  sheet,
  [[
  /* comment with .fake { display:none } */
  .a { display: none; color: red }
  div.a { text-align: center }
  #hero { display: block }
  p { font-size: 14px; visibility: visible }
  .x, .y { visibility: hidden }
  .one.two { display: none }
  @media screen and (max-width: 480px) { .a { display: none } .b { text-align: right } }
  @supports (display: grid) { .c { display: none } }
  a:hover { display: none }
  .a { display: block }
]]
)
local da = CSS.decls(sheet, el('div', 'a'))
eq(da.display, 'block', 'later rule wins for same specificity')
eq(da['text-align'], 'center', 'tag and class rule matches')
local dh = CSS.decls(sheet, el('div', '', 'hero'))
eq(dh.display, 'block', 'id rule matches')
eq(dh['text-align'], nil, 'unrelated tag-class rule does not match')
local dm = CSS.merge(da, CSS.inline('display:none; font-size: 2em; text-align:right'))
eq(dm.display, 'none', 'inline display overrides stylesheet')
eq(dm['text-align'], 'right', 'inline text-align overrides')
eq(dm['font-size'], '2em', 'inline font size kept')
local dxy = CSS.decls(sheet, el('span', 'x'))
eq(dxy.visibility, 'hidden', 'selector list matches')
eq(dxy.display, nil, 'media rule skipped')
local dc = CSS.decls(sheet, el('span', 'c'))
eq(dc, nil, 'supports block skipped')
local dtwo = CSS.decls(sheet, el('span', 'one two'))
eq(dtwo.display, 'none', 'compound class selector matches all classes')
local done = CSS.decls(sheet, el('span', 'one'))
eq(done, nil, 'compound class selector requires every class')
local dp = CSS.decls(sheet, el('p'))
eq(dp['font-size'], '14px', 'tag selector matches')
eq(dp.visibility, 'visible', 'visibility property kept')
local dlink = CSS.decls(sheet, el('a'))
eq(dlink, nil, 'pseudo-class selector skipped')

local spec = CSS.new()
CSS.parse(spec, '.a{display:block} #id{display:none} div{display:block}')
eq(CSS.decls(spec, el('div', 'a', 'id')).display, 'none', 'id beats class and tag')
local spec2 = CSS.new()
CSS.parse(spec2, 'div{display:block} .a{display:none}')
eq(CSS.decls(spec2, el('div', 'a')).display, 'none', 'class beats tag')

local order = CSS.new()
CSS.parse(order, '.a{display:block} .a{display:none}')
eq(CSS.decls(order, el('span', 'a')).display, 'none', 'source order breaks ties')
local escapes = CSS.new()
CSS.parse(escapes, [[#\ { color: transparent; color: hsla(0, 0, 0, 1) } #\20 { display: none }]])
local space_id = CSS.decls(escapes, el('div', nil, ' '))
eq(space_id.color, 'transparent', 'escaped id selector matches and invalid color keeps previous')
eq(space_id.display, 'none', 'escaped hex id selector matches')
local colors = CSS.new()
CSS.parse(colors, '.t{color:transparent} .u{color:rgba(0,0,0,0.5)} .v{color:hsl(0,0%,0%)}')
eq(CSS.decls(colors, el('p', 't')).color, 'transparent', 'transparent color kept')
eq(CSS.decls(colors, el('p', 'u')).color, 'rgba(0,0,0,0.5)', 'rgba color kept')
eq(CSS.decls(colors, el('p', 'v')).color, 'hsl(0,0%,0%)', 'hsl with percentages kept')
local inl = CSS.inline('color:red; visibility: hidden !important; unknown: x')
eq(inl.visibility, 'hidden', 'inline !important stripped')
eq(inl.unknown, nil, 'irrelevant property dropped')
eq(CSS.merge(nil, nil), nil, 'merge nil returns nil')

local media = CSS.new()
CSS.parse(
  media,
  '@media screen and (max-width: 700px) { .m { display: none } } @media print { .p { display: none } } @media only screen and (min-width: 300px) and (max-width: 389px) { .n { display: block } }',
  { width = 480, height = 800 }
)
eq(CSS.decls(media, el('div', 'm')).display, 'none', 'media max-width applies at 480')
eq(CSS.decls(media, el('div', 'p')), nil, 'print media skipped')
eq(CSS.decls(media, el('div', 'n')), nil, 'media range excludes 480')
local narrow = CSS.new()
CSS.parse(
  narrow,
  '@media only screen and (min-width: 300px) and (max-width: 389px) { .n { display: block } }',
  { width = 360, height = 800 }
)
eq(CSS.decls(narrow, el('div', 'n')).display, 'block', 'media range applies at 360')
local dark = CSS.new()
CSS.parse(dark, '@media (prefers-color-scheme: dark) { .d { display: none } }', { width = 480, height = 800 })
eq(CSS.decls(dark, el('div', 'd')), nil, 'dark color scheme media skipped by default')
local plain = CSS.new()
CSS.parse(plain, 'a { text-decoration: none }', { width = 480, height = 800 })
eq(CSS.decls(plain, el('a'))['text-decoration'], 'none', 'text-decoration kept')
