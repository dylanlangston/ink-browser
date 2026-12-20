# Architecture

Ink Browser keeps the MVVM shape of the OPDS Browser foundation but the
model is a single laid-out document rather than a feed.

## Pipeline

```
URL input / link
   │
   ▼
Browser.load ──► Net.get (redirects, busy retries, saved response)
   │
   ▼  p_<n>.tmp (up to 2 MB)
Parser.parse
   ├─ prescan: collect <style> blocks + detect <main>
   ├─ Tokenizer.run: streaming tokens in 32 KB buffers
   ├─ CSS.decls: small stylesheet cascade
   └─ Layout: wrap words into positioned lines, link spans, image boxes
   │
   ▼
S.doc ──► View.draw (content, then chrome overlay)
   │
   └─► Images.start: background downloads/decodes, bounded to 6 images
```

## Modules

- **`src/main.lua`** owns host callbacks (`on_load`, `on_draw`, `on_input`,
  `on_leave`) and pointer/key dispatch. Hits are tested topmost-first.
- **`src/state.lua`** is the single `S` table: current document, history, URL,
  loading/error state, scroll offset, hit regions.
- **`src/browser.lua`** handles navigation, redirect final URLs, history,
  address editing, GET form submission, scrolling and page-step math.
- **`src/net.lua`** wraps `ctx.net:request`: one in-flight request, `busy`
  retry timer, manual redirect handling, saved-file size checks, error mapping
  and cancellation.
- **`src/html/tokenizer.lua`** streams a saved HTML file and reports tag/text
  callbacks. It handles comments, raw-text elements (`script`, `style`,
  `title`, `svg`, `textarea`), quoted attributes and chunk boundaries. Only
  layout-relevant attributes are kept.
- **`src/css.lua`** parses the relevant CSS subset and caches simple-selector
  matches. `@media`/`@supports` blocks are skipped; later and more specific
  rules win.
- **`src/html/parser.lua`** turns tokens into layout calls. It prefers content
  inside `<main>` when present, skips hidden/skipped subtrees, resolves links
  and images, captures forms (`hidden`, text/search inputs, selected
  `<option>`) and special-cases `<pre>`, lists and tables.
- **`src/layout.lua`** does the word wrapping and stores only positioned lines
  and compact link spans. Long tokens are split at UTF-8 boundaries; images
  reserve fixed boxes so loading does not reflow text.
- **`src/images.lua`** downloads image URLs sequentially, decodes small
  JPEG/PNG/BMP with the host decoder and larger/WebP/GIF with the Lua codecs,
  tracks live images and releases them on navigation.
- **`src/view.lua`** draws content and chrome with the host canvas proxy and
  registers hit regions for links, form fields, images, buttons and scrolling.
- **Foundation modules**: `src/async.lua` (cooperative sliced tasks),
  `src/stream.lua` (64 KB-safe file I/O), `src/guard.lua`, `src/log.lua`,
  `src/ui/text.lua`, `src/ui/canvas.lua`, and `src/image/*` codecs.

## Document model

A document (`S.doc`) is:

```lua
{
  title = 'Page title',
  url = 'https://final.example/page',
  lines = { { kind='text', text='...', x=16, y=0, h=30, font='medium',
              links={ {x=16, w=40, href='https://...'} } }, ... },
  images = { { url='...', alt='...', w=250, h=163, href=...,
               box={x=..., y=..., w=..., h=...}, image=<host image> } },
  height = 1234,
}
```

Line records are flat and sorted by `y`; the view binary-searches for the
first visible line. Memory stays bounded by the layout cap and the fact that
raw HTML is never retained after parsing.

## Reader heuristics and limits

- If the document contains a `<main>` element, only that subtree is laid out
  (title/base/CSS still come from the full document). Otherwise the whole body
  is rendered.
- Images that are SVG, tiny placeholders or smaller than 48×48 icons are
  skipped so the 6-image per-page budget goes to content.
- CSS is evaluated in a prescan so styles that appear after `<main>` (common
  in server-rendered portals) still apply to elements earlier in the document.
- Linked stylesheets are not fetched yet. The Acid3 page intentionally renders
  its "Scripting must be enabled" fallback; there is no JS engine.
