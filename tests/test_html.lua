local Layout = dofile('src/layout.lua')
local Parser = dofile('src/html/parser.lua')
local Entities = dofile('src/html/entities.lua')
local Adblock = dofile('src/adblock.lua')
local Rules = dofile('src/adblock/rules.lua')
local Fixture = dofile('tests/data_fixture.lua')
Adblock.set_builtin(Rules.load(Fixture.ctx()))

eq(Entities.decode('A &amp; B &lt;3'), 'A & B <3', 'named entities decoded')
eq(Entities.decode('&#65;&#x42;&#x1F600;'), 'AB\240\159\152\128', 'numeric entities decoded to utf-8')
eq(Entities.decode('&nbsp;&mdash;'), ' \226\128\148', 'nbsp maps to space, mdash decoded')
eq(Entities.decode('&unknown; & bare'), '&unknown; & bare', 'unknown entity left alone')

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

local function parse(html, base, opts)
  local ctx = {
    files = {
      size = function()
        return #html
      end,
      read = function(_, name, offset, len)
        return html:sub(offset + 1, offset + len)
      end,
      remove = function() end,
    },
  }
  return Parser.parse(
    ctx,
    'page.html',
    base or 'https://example.org/a/',
    Layout.new(fonts, { width = 480 }),
    opts or {}
  )
end

local function has_text(doc, needle)
  for _, l in ipairs(doc.lines) do
    if l.kind == 'text' and l.text:find(needle, 1, true) then
      return true
    end
  end
  return false
end

local function line_with(doc, needle)
  for _, l in ipairs(doc.lines) do
    if l.kind == 'text' and l.text:find(needle, 1, true) then
      return l
    end
  end
  return nil
end

local doc = parse([[
<html><head><title>Hello &amp; World</title>
<style>.no { display: none } .mid { text-align: center } #\ { color: transparent; color: hsla(0, 0, 0, 1) } .ink { color: black }</style></head>
<body><header>outside header</header>
<main><h1>Heading</h1><p class="mid">Visible text with <a href="next">link</a>.</p>
<div class="no">hidden text</div>
<div id=" ">transparent text</div>
<div id=" "><span class="ink">visible override</span></div>
<p hidden>hidden attribute</p></main></body></html>
]])
eq(doc.title, 'Hello & World', 'title decoded')
check(has_text(doc, 'Heading'), 'heading rendered')
check(has_text(doc, 'Visible text with link.'), 'paragraph and link rendered')
check(not has_text(doc, 'hidden text'), 'CSS display none skipped')
check(not has_text(doc, 'transparent text'), 'collapsed invalid color falls back to transparent')
check(has_text(doc, 'visible override'), 'opaque child overrides transparent ancestor')
check(not has_text(doc, 'hidden attribute'), 'hidden attribute skipped')
check(not has_text(doc, 'outside header'), 'main-only skips outside chrome')
local heading = line_with(doc, 'Heading')
eq(heading.font, 'large', 'h1 uses large font')
local mid = line_with(doc, 'Visible')
check(mid.x > 16, 'text-align center moves line')
local href
for _, l in ipairs(doc.lines) do
  if l.links and l.text:find('link', 1, true) then
    for _, link in ipairs(l.links) do
      href = link.href
    end
  end
end
eq(href, 'https://example.org/a/next', 'relative link resolved against base')

local full = parse(
  '<!doctype html><html><body><div>Before <span>inline</span> after</div><p>One</p><p>Two</p></body></html>'
)
check(has_text(full, 'Before inline after'), 'inline tags stay in one line')
local p1, p2 = line_with(full, 'One'), line_with(full, 'Two')
check(p1 and p2 and p2.y > p1.y, 'paragraphs stack vertically')

local form = parse([[
<form action="/search-redirect.php" method="get">
<input type="hidden" name="family" value="wikipedia">
<label>Search Wikipedia</label>
<input name="search" type="search">
<select name="language"><option value="af">Afrikaans</option><option value="en" selected=selected>English</option></select>
<input type="submit" name="go" value="Submit search">
<button>Search</button>
</form>
]])
local field
for _, l in ipairs(form.lines) do
  if l.kind == 'field' then
    field = l.field
  end
end
check(field ~= nil, 'search input becomes a field')
eq(field.name, 'search', 'field name kept')
eq(field.form.action, 'https://example.org/search-redirect.php', 'form action resolved')
eq(#field.form.hidden, 1, 'hidden form input captured')
eq(field.form.hidden[1][1], 'family', 'hidden input name')
eq(field.form.hidden[1][2], 'wikipedia', 'hidden input value')
eq(field.form.defaults.language, 'en', 'selected option captured')
local submit_button, button_tag
for _, l in ipairs(form.lines) do
  if l.kind == 'button' and l.button.label == 'Submit search' then
    submit_button = l.button
  elseif l.kind == 'button' and l.button.label == 'Search' then
    button_tag = l.button
  end
end
check(submit_button ~= nil, 'submit input becomes a button')
check(submit_button.submit ~= nil, 'submit button keeps a tappable action')
eq(submit_button.submit.form, field.form, 'submit action keeps its form')
eq(submit_button.submit.name, 'go', 'submit button name kept')
eq(submit_button.submit.value, 'Submit search', 'submit button value kept')
check(button_tag ~= nil and button_tag.submit ~= nil, 'button element becomes a submit button')
eq(button_tag.submit.form, field.form, 'button element keeps its form')

local pair = parse([[
<main><form action="/s"><input name="q" value="web browser"><input type="submit" value="Search"></form></main>
]])
local pair_field, pair_button
for _, l in ipairs(pair.lines) do
  if l.kind == 'field' then
    pair_field = l
  elseif l.kind == 'button' then
    pair_button = l
  end
end
check(pair_field and pair_button, 'search field and button both render')
eq(pair_button.y, pair_field.y, 'search button shares the field row')
eq(pair_button.button.box.x, pair_field.field.box.x + pair_field.field.box.w + 10, 'save row gap')
check(pair_button.button.box.x + pair_button.button.box.w <= 464, 'button fits the content width')

local header_bg = parse([[
<table bgcolor="#f6f6ef">
<tr><td bgcolor="#ff6600"><span>Orange Header</span></td></tr>
<tr><td><span>Story row</span></td></tr>
</table>
]])
local hline, sline = line_with(header_bg, 'Orange Header'), line_with(header_bg, 'Story row')
check(hline ~= nil and hline.bg == 67, 'HTML bgcolor attribute sets header background')
check(sline ~= nil and sline.bg == 8, 'outer table background carries to content lines')
local css_bg = parse([[
<main><div style="background-color: #ff6600"><p>Background CSS</p></div></main>
]])
local bline = line_with(css_bg, 'Background CSS')
check(bline ~= nil and bline.bg == 67, 'streaming CSS background-color sets line background')

local text_only_doc = parse(
  [[
<style>.big { font-size: 32px; background-color: #ff6600 }</style>
<main><h1>Plain heading</h1>
<p class="big" style="font-size: 32px; background-color: #ff0000">Plain <a href="/next">link</a></p>
<img src="/pic.png"><input name="q" value="query"><input type="submit" value="Go">
</main><script>document.title = "ran"</script>
]],
  'https://example.org/a/',
  { text_only = true, max_images = 12 }
)
check(has_text(text_only_doc, 'Plain heading'), 'text-only keeps heading text')
eq(line_with(text_only_doc, 'Plain heading').font, 'large', 'text-only keeps basic heading sizing')
local text_only_plain = line_with(text_only_doc, 'Plain link')
check(text_only_plain ~= nil, 'text-only keeps paragraph text and links')
eq(text_only_plain.font, 'medium', 'text-only skips CSS font sizing')
check(text_only_plain.bg == nil, 'text-only skips CSS and inline backgrounds')
local text_only_href
for _, link in ipairs(text_only_plain.links or {}) do
  if link.href == 'https://example.org/next' then
    text_only_href = link.href
  end
end
eq(text_only_href, 'https://example.org/next', 'text-only keeps resolved links')
eq(#text_only_doc.images, 0, 'text-only skips images')
local text_only_field, text_only_button
for _, l in ipairs(text_only_doc.lines) do
  if l.kind == 'field' then
    text_only_field = l.field
  elseif l.kind == 'button' then
    text_only_button = l.button
  end
end
check(text_only_field ~= nil and text_only_field.name == 'q', 'text-only keeps text inputs')
check(text_only_button ~= nil and text_only_button.label == 'Go', 'text-only keeps submit buttons')

local svg_button = parse([[
<main><form action="/search">
<button type="button"><svg viewBox="0 0 24 24"><path d="M1 1L2 2"/><circle cx="1" cy="1" r="1"/></svg>Clear</button>
</form><p>After svg button</p></main>
]])
local svg_button_label
for _, l in ipairs(svg_button.lines) do
  if l.kind == 'button' then
    svg_button_label = l.button.label
  end
end
eq(svg_button_label, 'Clear', 'raw svg markup inside a button does not leak into its label')
check(has_text(svg_button, 'After svg button'), 'svg button does not hide following text')
check(not has_text(svg_button, '<path'), 'svg path markup never becomes text')

local ta = parse([[
<form action="/go" method="post">
<textarea name="q" aria-label="Search">default text</textarea>
</form>
]])
local ta_field
for _, l in ipairs(ta.lines) do
  if l.kind == 'field' then
    ta_field = l.field
  end
end
check(ta_field ~= nil, 'textarea becomes a field')
eq(ta_field.name, 'q', 'textarea name kept')
eq(ta_field.label, 'Search', 'textarea aria-label used')
eq(ta_field.form.method, 'POST', 'form method kept')
check(not has_text(ta, 'default text'), 'textarea content does not render as body text')

local imgs = parse([[
<main><p>Intro <a href="/book"><img src="//cdn.example.org/cover.jpg" width="250" height="163" alt="Cover"></a></p>
<img src="/i.svg" width="20" height="20" alt="svg">
<img src="/pixel.gif" width="1" height="1" alt="pixel">
<img src="/tiny.png" width="16" height="16" alt="tiny">
<img src="/photo.png" width="200" height="100" alt="Photo">
<img src="/spacer.gif" width="0" height="10" alt="">
<img src="/auto.png" alt="Auto">
</main>
]])
eq(#imgs.images, 3, 'svg, pixel, tiny icons and zero-width spacers skipped')
eq(imgs.images[1].url, 'https://cdn.example.org/cover.jpg', 'protocol-relative image resolved')
eq(imgs.images[1].href, 'https://example.org/book', 'image link kept')
eq(imgs.images[1].alt, 'Cover', 'image alt kept')
eq(imgs.images[1].loading, true, 'image starts in loading placeholder state')
eq(imgs.images[2].w, 200, 'normal image width kept')
eq(imgs.images[1].box.x >= 16, true, 'image box placed on page')

local quoted = parse(
  [[<main><p><a href="/ok" title="a > b &amp; c">Quoted link</a> <span title='it > s'>Tail</span></p></main>]]
)
check(has_text(quoted, 'Quoted link'), 'quoted attribute with > parses link')
check(has_text(quoted, 'Tail'), 'single-quoted attribute with > parses following text')
local quoted_link
for _, line in ipairs(quoted.lines) do
  for _, link in ipairs(line.links or {}) do
    quoted_link = link
  end
end
eq(quoted_link and quoted_link.href, 'https://example.org/ok', 'link after attribute quote kept')

local pre = parse('<main><pre>line one\n  line two &lt;x&gt;</pre></main>')
check(has_text(pre, 'line one'), 'pre line rendered')
local pre_line = line_with(pre, '  line two')
check(pre_line ~= nil, 'pre preserves leading spaces')
check(has_text(pre, 'line two <x>'), 'entities decoded in pre')

local lists = parse([[
<main><ul><li>First item</li><li>Second item<ul><li>Nested item</li></ul></li></ul>
<table><tr><th>Name</th><th>Year</th></tr><tr><td>Browser</td><td>1990</td></tr></table></main>
]])
check(has_text(lists, '• First item'), 'unordered bullet once')
check(has_text(lists, 'Nested item'), 'nested list item rendered')
check(has_text(lists, 'Name Year'), 'table cells separated with spacing')
check(has_text(lists, 'Browser 1990'), 'table row rendered')
check(not has_text(lists, ' | '), 'table cells do not render pipe separators')
local sparse = parse([[<main><table>
<tr><td>1.</td><td></td><td>Story title</td></tr>
<tr><td></td><td></td><td>Subtext only</td></tr>
</table></main>]])
check(has_text(sparse, '1. Story title'), 'empty table cells do not leave stray separators')
check(has_text(sparse, 'Subtext only'), 'row text after empty cells starts cleanly')

local sibling_css = parse([[
<style>.lead + span { display: none }</style>
<main><div><p class="lead">A</p><span>Hidden sibling one</span></div>
<div><p class="lead">B</p><span>Hidden sibling two</span></div>
<p>Shown sibling text</p></main>
]])
check(
  not has_text(sibling_css, 'Hidden sibling one'),
  'closed sibling children pruning keeps adjacent selector'
)
check(not has_text(sibling_css, 'Hidden sibling two'), 'closed nested sibling selector still matches')
check(has_text(sibling_css, 'Shown sibling text'), 'unmatched sibling text stays visible')

local after_style = parse([[
<html><body><main><div class="styled">Shown</div></main>
<style>.styled { display: none }</style>
<style>.styled { display: block }</style></body></html>
]])
check(has_text(after_style, 'Shown'), 'stylesheet rules after main apply to earlier elements')

local chunked = string.rep('x', 40000) .. '<main><p>' .. string.rep('word ', 7200) .. '</p></main>'
local big = parse(
  '<!doctype html><html><head><title>Big</title><style>.hide{display:none}</style></head><body>'
    .. chunked
    .. '</body></html>'
)
eq(big.title, 'Big', 'title parsed across a chunked document')
check(#big.lines > 0, 'large document produces lines')

local malformed = parse(
  '<main><p>open <b>bold <div>block</div> tail</p><p hidden><div>skipped<div>nested</div></div></p><p>after</p></main>'
)
check(has_text(malformed, 'open bold'), 'malformed nesting still renders text')
check(not has_text(malformed, 'skipped'), 'hidden subtree with nested tags stays hidden')
check(has_text(malformed, 'after'), 'tags recover after hidden subtree')

local base_tag = parse(
  '<html><head><base href="https://other.example.org/dir/"></head><body><main><a href="x">Link</a></main></body></html>'
)
local bl = base_tag.lines[1]
eq(bl.links[1].href, 'https://other.example.org/dir/x', 'base href changes relative resolution')

local adblocked = parse(
  [[
<main><p>Adblock test</p>
<img src="https://doubleclick.net/pixel.png" width="200" height="100" alt="Ad">
<img src="https://cdn.example.org/ads/banner.png" width="200" height="100" alt="Banner">
<img src="https://example.org/images/photo.png" width="200" height="100" alt="Photo">
<div class="ad-banner">Hidden ad text</div>
<div id="ads"><p>Nested hidden ad</p></div>
<div data-ad-slot="7">Attribute ad</div>
<div class="article-body">Visible body</div>
</main>
]],
  'https://example.org/article',
  { adblock = true }
)
eq(#adblocked.images, 1, 'blocked ad images skipped, normal image kept')
eq(adblocked.images[1].url, 'https://example.org/images/photo.png', 'normal image remains')
check(has_text(adblocked, 'Visible body'), 'normal content kept')
check(not has_text(adblocked, 'Hidden ad text'), 'ad class hidden')
check(not has_text(adblocked, 'Nested hidden ad'), 'ad id hides subtree')
check(not has_text(adblocked, 'Attribute ad'), 'data-ad-slot hides element')
local adblock_off = parse(
  [[
<main><p>Adblock off</p>
<img src="https://doubleclick.net/pixel.png" width="200" height="100" alt="Ad">
<div class="ad-banner">Shown ad text</div>
</main>
]],
  'https://example.org/article',
  { adblock = false }
)
eq(#adblock_off.images, 1, 'adblock off keeps ad image')
check(has_text(adblock_off, 'Shown ad text'), 'adblock off keeps ad class text')
local downloads = parse(
  '<main><p><a href="/file.pdf" download="Report.pdf">Get file</a> '
    .. '<a href="/plain">Plain</a> <a href="/bare" download>Bare</a></p></main>'
)
local dl_links = {}
for _, line in ipairs(downloads.lines) do
  for _, link in ipairs(line.links or {}) do
    dl_links[#dl_links + 1] = link
  end
end
eq(#dl_links, 3, 'download page links captured')
eq(dl_links[1].download, 'Report.pdf', 'link download attribute value kept')
eq(dl_links[2].download, nil, 'link without download attribute has none')
eq(dl_links[3].download, '', 'bare download attribute is preserved')

local dl_img = parse(
  '<main><a href="/book.pdf" download="Book.pdf"><img src="/cover.png" width="200" height="100" alt="Cover"></a></main>'
)
eq(dl_img.images[1].download, 'Book.pdf', 'image link keeps download attribute')

local localized = parse([[
<main>
<p>Localized fallbacks</p>
<iframe src="ad"></iframe>
<textarea></textarea>
<input type="text">
</main>
]])
local placeholder_rec, labels = nil, {}
for _, line in ipairs(localized.lines) do
  if line.kind == 'placeholder' then
    placeholder_rec = line.rec
  elseif line.kind == 'field' then
    labels[#labels + 1] = line.field.label_key
    eq(line.field.label, nil, 'unlabeled field has no literal label')
  end
end
check(placeholder_rec ~= nil, 'unsupported embed still has a placeholder')
eq(placeholder_rec.key, 'placeholder.iframe', 'placeholder stores catalog key')
eq(placeholder_rec.text, 'Embedded frame not supported', 'placeholder keeps english fallback')
eq(placeholder_rec.source, 'ad', 'placeholder keeps source')
eq(labels[1], 'form.text', 'textarea uses form.text fallback key')
eq(labels[2], 'form.search', 'text input uses form.search fallback key')

local css_sel = parse([[
<style>
.outer .inner { display: none }
[data-hidden] { display: none }
</style>
<main>
<p>Selector target</p>
<div class="outer"><span class="inner">hidden descendant</span></div>
<div data-hidden>hidden attribute</div>
</main>
]])
check(has_text(css_sel, 'Selector target'), 'visible selector text kept')
check(not has_text(css_sel, 'hidden descendant'), 'descendant selector hides text')
check(not has_text(css_sel, 'hidden attribute'), 'attribute selector hides text')

local external = parse(
  [[
<html><head>
<link rel="stylesheet" href="/site.css">
<link rel="stylesheet" href="/print.css" media="print">
</head><body><main>
<p class="hide">Hidden by external</p>
<p class="show">Shown external</p>
<span class="stack">Blocked span</span>
<a class="plain" href="/next">Plain link</a>
<form action="/search">
<select name="kl"><option value="">All Regions</option><option value="us" selected>United States</option></select>
<select name="df"><option>Any Time</option><option>Past Year</option></select>
<input type="submit" value="Go">
</form>
</main></body></html>
]],
  'https://example.org/page',
  {
    stylesheets = {
      ['https://example.org/site.css'] = '@media screen and (max-width: 700px) { .hide { display: none } .show { font-size: 11pt } a.plain { text-decoration: none } .stack { display: block } }',
      ['https://example.org/print.css'] = '.show { display: none }',
    },
    viewport_w = 480,
    viewport_h = 800,
  }
)
check(has_text(external, 'Shown external'), 'external stylesheet media rule renders matching content')
check(not has_text(external, 'Hidden by external'), 'external stylesheet hides content at matching width')
local blocked_line = line_with(external, 'Blocked span')
local plain_line = line_with(external, 'Plain link')
check(
  blocked_line and plain_line and blocked_line ~= plain_line,
  'display block from external CSS breaks the line'
)
local show_line = line_with(external, 'Shown external')
eq(show_line.font, 'medium', 'streaming CSS keeps default readable font size')
local plain_underline
for _, l in ipairs(external.lines) do
  if l.text and l.text:find('Plain link', 1, true) then
    for _, link in ipairs(l.links or {}) do
      if link.href == 'https://example.org/next' then
        plain_underline = link.underline
      end
    end
  end
end
eq(plain_underline, false, 'text-decoration none removes link underline')
check(has_text(external, 'United States'), 'selected option label renders')
check(has_text(external, 'Any Time'), 'first option label renders when none selected')
check(not has_text(external, 'All Regions'), 'unselected options do not render')
local external_submit
for _, l in ipairs(external.lines) do
  if l.kind == 'button' and l.button.label == 'Go' then
    external_submit = l.button
  end
end
check(external_submit ~= nil, 'submit control still works with external CSS')
eq(external_submit.submit.form.defaults.kl, 'us', 'selected option value stays in form defaults')

local cell_styles = parse([[
<style>td { font-size: 9pt } a.big { font-size: 32px }</style>
<main><table>
<tr><td>Cell text</td></tr>
<tr><td><a class="big" href="/big">Big link</a></td></tr>
</table></main>
]])
eq(line_with(cell_styles, 'Cell text').font, 'medium', 'table cell keeps default readable font')
eq(line_with(cell_styles, 'Big link').font, 'medium', 'inline CSS font keeps default readable font')

local frame_restore = parse([[
<style>#wrap { background-color: #ff0000 }</style>
<main><div id="wrap"><p>Inner red</p></div><p>Plain after</p>
<p>Base <span style="color: transparent">hidden span</span> still visible</p></main>
]])
eq(line_with(frame_restore, 'Inner red').bg, 80, 'parent background applies to inner block')
eq(line_with(frame_restore, 'Plain after').bg, nil, 'style frame restores background after close')
check(has_text(frame_restore, 'still visible'), 'style frame restores inherited color after inline close')
check(not has_text(frame_restore, 'hidden span'), 'inline transparent color still hides text')

local readable_doc = parse([[
<style>.tiny { font-size: 9px } .big { font-size: 42px; background-color: #ff6600 }</style>
<main><p class="tiny">Readable <span class="big" style="font-size: 8px">paragraph</span> text</p>
<h1 class="tiny">Readable heading</h1>
<div class="big"><p>Enhanced block</p></div></main>
]])
local readable_line = line_with(readable_doc, 'Readable')
check(readable_line ~= nil, 'readable paragraph rendered')
eq(readable_line.font, 'medium', 'CSS font-size does not shrink default readable paragraph text')
check(
  readable_line.runs == nil or readable_line.runs[1].font == fonts.medium,
  'no mixed CSS font sizes inside one paragraph line'
)
eq(line_with(readable_doc, 'Readable heading').font, 'large', 'heading keeps default large size')
eq(line_with(readable_doc, 'Enhanced block').bg, 67, 'CSS enhancement applies block backgrounds')

local budget_doc = parse(
  '<style>.budget { background-color: #ff6600; font-size: 32px }</style>'
    .. '<main><p class="budget">Budget text</p></main>',
  nil,
  { css_enabled = false }
)
local budget_line = line_with(budget_doc, 'Budget text')
check(budget_line ~= nil, 'low-heap CSS fallback keeps readable text')
eq(budget_line.font, 'medium', 'low-heap CSS fallback uses default text size')
eq(budget_line.bg, nil, 'low-heap CSS fallback skips enhancement backgrounds')

local spanned_style = '<style>/*'
  .. string.rep('x', 12000)
  .. '*/ .spanned { background-color: #ff6600 }</style>'
  .. '<main><p class="spanned">Spanned CSS</p></main>'
local spanned_doc = parse(spanned_style)
eq(line_with(spanned_doc, 'Spanned CSS').bg, 67, 'CSS rule after an 8 KB chunk boundary still applies')

local overflow_doc = parse(
  '<style>.styled { font-size: 32px; background-color: #ff6600 }'
    .. string.rep('.x { display: block }', 1025)
    .. '</style><main><p class="styled">Overflow text</p></main>'
)
check(has_text(overflow_doc, 'Overflow text'), 'CSS budget overflow keeps the article text')
local overflow_line = line_with(overflow_doc, 'Overflow text')
eq(overflow_line.font, 'medium', 'CSS budget overflow falls back unstyled')
eq(overflow_line.bg, nil, 'CSS budget overflow skips partial enhancement backgrounds')

local progress_counts = {}
local huge_text = string.rep('word ', 2400)
local progress_doc = parse('<main><p>' .. huge_text .. '</p></main>', nil, {
  on_progress = function(layout)
    progress_counts[#progress_counts + 1] = #layout.lines
  end,
})
check(#progress_counts >= 2, 'long single text node reports progress more than once')
check(progress_counts[1] < #progress_doc.lines, 'progress snapshots precede the final line count')
check(progress_counts[#progress_counts] <= #progress_doc.lines, 'progress line counts are monotonic')

local Tokenizer = dofile('src/html/tokenizer.lua')
local cross_prefix = '<html><body><p>text</p><!--'
local cross_html = cross_prefix
  .. string.rep('x', 32759 - #cross_prefix - 3)
  .. '--><script src="late.js"></script></body></html>'
local cross_ctx = {
  files = {
    size = function()
      return #cross_html
    end,
    read = function(_, name, offset, len)
      return cross_html:sub(offset + 1, offset + len)
    end,
  },
}
local cross_scripts = {}
Tokenizer.run(cross_ctx, 'page.html', {
  open = function(tag, attrs)
    if tag == 'script' then
      cross_scripts[#cross_scripts + 1] = attrs.src
    end
  end,
  close = function() end,
  text = function() end,
})
eq(#cross_scripts, 1, 'tag spanning the 32 KB chunk boundary opens once')
eq(cross_scripts[1], 'late.js', 'boundary-crossing script keeps its attributes')
