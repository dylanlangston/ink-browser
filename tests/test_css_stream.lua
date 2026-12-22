local CSS = dofile('src/css.lua')

local function el(tag, classes, id)
  local list = {}
  for c in (classes or ''):gmatch('%S+') do
    list[#list + 1] = c
  end
  return { tag = tag, id = id, classes = list }
end

local flat = CSS.new()
CSS.parse(flat, '.a, .b { display: none; color: red } div.a { text-align: center }')
eq(flat.count, 3, 'selector list expands rules in the flat store')
eq(flat.rules, nil, 'flat store has no per-rule records table')
eq(flat.dstart[1], flat.dstart[2], 'selector list shares one declaration block')
eq(flat.dn[1], 2, 'shared declaration block keeps both declarations')
eq(flat.decl_count, 3, 'declarations are stored once per block')
eq(flat.part_count, 3, 'selector parts live in parallel arrays')
eq(#flat.by_class.a, 1, 'class bucket stores rule ids')
eq(#flat.by_tag.div, 1, 'tag bucket stores rule ids')
check(not flat.uses_siblings, 'plain selectors skip sibling tracking')

local sheet = CSS.new()
CSS.parse(
  sheet,
  [[
  .outer .inner { display: none }
  [data-x] { visibility: hidden }
  div > p { font-size: 20px }
  .lead + span { color: transparent }
  .lead ~ em { text-align: right }
  .first:first-child { text-align: center }
  a:link { text-decoration: none }
  .bg { background: #ff6600 }
  #hero { font-size: 32px }
]]
)
check(sheet.uses_siblings, 'sibling combinators enable bounded sibling tracking')

local st = CSS.new_style(sheet)
CSS.match(st, sheet, 'html', {})
CSS.push(st, 'html', {})
local r = CSS.match(st, sheet, 'div', { class = 'outer' })
check(r.display == nil, 'outer div has no direct display rule')
CSS.push(st, 'div', { class = 'outer' })
r = CSS.match(st, sheet, 'span', { class = 'inner' })
eq(r.display, 'none', 'streaming descendant selector matches stack ancestors')
r = CSS.match(st, sheet, 'p', {})
eq(r['font-size'], '20px', 'streaming child selector matches parent stack frame')
r = CSS.match(st, sheet, 'span', {})
eq(r['font-size'], nil, 'child selector does not match a different tag')
r = CSS.match(st, sheet, 'div', { ['data-x'] = '' })
eq(r.visibility, 'hidden', 'attribute selector reads the current attrs')
CSS.pop(st)
CSS.pop(st)
CSS.pop(st)
eq(st.depth, 0, 'streaming style stack unwinds to empty')

local sib = CSS.new_style(sheet)
CSS.match(sib, sheet, 'div', {})
CSS.push(sib, 'div', {})
r = CSS.match(sib, sheet, 'p', { class = 'lead' })
CSS.push(sib, 'p', { class = 'lead' })
CSS.pop(sib)
r = CSS.match(sib, sheet, 'span', {})
eq(r.color, 'transparent', 'streaming adjacent sibling selector matches')
CSS.push(sib, 'span', {})
CSS.pop(sib)
r = CSS.match(sib, sheet, 'em', {})
eq(r['text-align'], 'right', 'streaming general sibling selector walks recent siblings')
CSS.pop(sib)
CSS.push(sib, 'div', {})
r = CSS.match(sib, sheet, 'p', { class = 'first' })
eq(r['text-align'], 'center', 'first-child matches the first child')
CSS.push(sib, 'p', { class = 'first' })
CSS.pop(sib)
r = CSS.match(sib, sheet, 'p', { class = 'first' })
eq(r['text-align'], nil, 'first-child does not match following children')
CSS.push(sib, 'p', { class = 'first' })
r = CSS.match(sib, sheet, 'a', { href = '/next' })
eq(r['text-decoration'], 'none', 'link pseudo-class matches anchors with href')
r = CSS.match(sib, sheet, 'a', {})
eq(r['text-decoration'], nil, 'link pseudo-class rejects anchors without href')
r = CSS.match(sib, sheet, 'div', { id = 'hero', style = 'font-size: 12px; color: blue' })
eq(r.color, 'blue', 'inline style overrides stylesheet declarations')
eq(r['font-size'], '12px', 'inline font-size overrides id rule')
r = CSS.match(sib, sheet, 'div', { bgcolor = '#ff6600' })
eq(r['background-color'], '#ff6600', 'bgcolor fallback fills missing background')
r = CSS.match(sib, sheet, 'div', { class = 'bg', style = 'background-color: #000' })
eq(r['background-color'], '#000', 'inline background overrides bgcolor and sheet')
check(CSS.match(sib, sheet, 'div', {}) == sib.res, 'streaming matcher reuses one result table')

local inline = CSS.new_style(CSS.new())
local inline_res = CSS.match(inline, CSS.new(), 'span', { style = 'color: red; font-size: 2em' })
eq(inline_res.color, 'red', 'inline CSS works without stylesheet rules')
eq(inline_res['font-size'], '2em', 'inline font size works without stylesheet rules')

local compact_sheet = CSS.new()
CSS.parse(compact_sheet, 'p[data-x] ~ span { color: red }')
local compact_style = CSS.new_style(compact_sheet)
CSS.match(compact_style, compact_sheet, 'div', {})
CSS.push(compact_style, 'div', {})
CSS.push(compact_style, 'p', { ['data-x'] = '1', ['data-blob'] = string.rep('x', 4096) })
local compact_desc = compact_style.last_sib[1]
check(compact_desc ~= nil and compact_desc.attrs ~= nil, 'selector attributes kept on sibling descriptor')
eq(compact_desc.attrs['data-x'], '1', 'needed sibling attribute retained')
eq(compact_desc.attrs['data-blob'], nil, 'unused sibling attributes dropped from memory')
CSS.pop(compact_style)
r = CSS.match(compact_style, compact_sheet, 'span', {})
eq(r.color, 'red', 'compacted sibling attribute still matches selector')
CSS.pop(compact_style)
CSS.pop(compact_style)

local plain_sheet = CSS.new()
CSS.parse(plain_sheet, '.lead + .next { color: red }')
local plain_style = CSS.new_style(plain_sheet)
CSS.match(plain_style, plain_sheet, 'div', {})
CSS.push(plain_style, 'div', {})
CSS.push(plain_style, 'p', { class = 'lead', style = 'font-size: 12px' })
local plain_desc = plain_style.last_sib[1]
check(
  plain_desc ~= nil and plain_desc.attrs == nil,
  'sibling descriptors skip attrs when no selector needs them'
)
CSS.pop(plain_style)
r = CSS.match(plain_style, plain_sheet, 'span', { class = 'next' })
eq(r.color, 'red', 'plain sibling selector still matches without stored attrs')
CSS.pop(plain_style)
CSS.pop(plain_style)

local deep = CSS.new()
CSS.parse(deep, '.lead ~ div p { display: none } .lead ~ p { color: red }')
local ds = CSS.new_style(deep)
CSS.match(ds, deep, 'body', {})
CSS.push(ds, 'body', {})
CSS.match(ds, deep, 'p', { class = 'lead' })
CSS.push(ds, 'p', { class = 'lead' })
CSS.pop(ds)
for _ = 2, 10 do
  CSS.match(ds, deep, 'p', {})
  CSS.push(ds, 'p', {})
  CSS.pop(ds)
end
CSS.match(ds, deep, 'div', {})
CSS.push(ds, 'div', {})
r = CSS.match(ds, deep, 'p', {})
eq(r.display, 'none', 'streaming sibling walk matches an ancestor beyond eight siblings')
CSS.push(ds, 'p', {})
CSS.pop(ds)
CSS.pop(ds)
r = CSS.match(ds, deep, 'p', {})
eq(r.color, 'red', 'streaming general sibling selector matches past eight siblings')
CSS.push(ds, 'p', {})
CSS.pop(ds)
CSS.pop(ds)
CSS.pop(ds)
eq(ds.depth, 0, 'deep sibling style stack unwinds')

local parent = { type = 'element', tag = 'div', attrs = {}, children = {} }
for i = 1, 12 do
  local child = { type = 'element', tag = 'p', attrs = i == 1 and { class = 'lead' } or {}, parent = parent }
  parent.children[i] = child
end
local last = parent.children[12]
local legacy_sheet = CSS.new()
CSS.parse(legacy_sheet, '.lead ~ p { display: none }')
eq(CSS.decls(legacy_sheet, last).display, 'none', 'DOM decl matcher walks all previous siblings')

local overflow = CSS.new()
overflow.count = CSS.MAX_RULES
CSS.parse(overflow, '.a { display: none }')
check(overflow.disabled and overflow.overflow, 'rule budget disables the stylesheet')
eq(overflow.reason, 'rules', 'rule overflow records its reason')
eq(overflow.count, 0, 'overflow clears retained rules')
eq(CSS.decls(overflow, el('div', 'a')), nil, 'aborted sheet matches nothing')

local bytes = CSS.new()
bytes.bytes = CSS.MAX_BYTES
CSS.parse(bytes, '.a { display: none }')
check(bytes.disabled and bytes.reason == 'bytes', 'stylesheet byte budget disables styling')

local decls = CSS.new()
decls.decl_count = CSS.MAX_DECLS
CSS.parse(decls, '.a { display: none }')
check(decls.disabled and decls.reason == 'decls', 'declaration budget disables styling')

local parts = CSS.new()
parts.part_count = CSS.MAX_PARTS
CSS.parse(parts, '.a { display: none }')
check(parts.disabled and parts.reason == 'parts', 'selector part budget disables styling')

local disabled_style = CSS.new_style(overflow)
CSS.match(disabled_style, overflow, 'div', { class = 'a', style = 'display: block' })
eq(disabled_style.res.display, nil, 'disabled sheet skips stylesheet and inline matching')
CSS.push(disabled_style, 'div', {})
eq(disabled_style.depth, 1, 'disabled sheet still tracks stack depth for cleanup')
CSS.pop(disabled_style)
eq(disabled_style.depth, 0, 'disabled sheet stack pop is safe')
