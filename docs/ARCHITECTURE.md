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
   ▼  p_<n>.tmp (up to 8 MB; pages still cap at 2 MB after classification)
   │
   ├─ if attachment or non-renderable content type:
   │    Downloads.save ──► d_<n>.tmp copied in 32 KB chunks to a sanitized
   │    name in ctx.files; temp and partial destinations cleaned on error/cancel
   │
   ├─ if HTML <= 256 KB and contains <script>:
   │    DOM.build ──► JSVM (bytecode compile + sliced execution)
   │       ├─ inline scripts + adblock-filtered external scripts
   │       ├─ DOM APIs, events, document.write, timers
   │       └─ mutated DOM serialized back to HTML
   │
   ▼
Parser.parse
   ├─ prescan: collect <style> blocks + detect <main>
   ├─ Tokenizer.run: streaming tokens in 32 KB buffers
   ├─ Adblock.match / Adblock.hidden: skip ad images and ad containers
   ├─ CSS.decls: small stylesheet cascade
   └─ Layout: wrap words into positioned lines, link spans, image boxes
   │
   ▼
S.doc ──► View.draw (content, then minimal top bar / menu)
   │
   └─► Images.start: background downloads/decodes, bounded to 6 images
```

## Modules

- **`src/main.lua`** owns host callbacks (`on_load`, `on_draw`, `on_input`,
  `on_leave`) and pointer/key dispatch. Hits are tested topmost-first.
- **`src/state.lua`** is the single `S` table: current document, history, URL,
  loading/error state, scroll offset, hit regions.
- **`src/browser.lua`** handles navigation, forward/back history, redirect
  final URLs, address editing, GET form submission, scrolling, page loading,
  external script downloads, JS timers/stepping, DOM re-renders, per-site
  zoom/desktop toggles, link share actions, language/theme cycling and
  diagnostics actions.
- **`src/settings.lua`** loads/saves app settings (`home`, `engine`, `adblock`,
  `adblock_url`, bounded `adblock_blacklist`/`adblock_whitelist` entries,
  `lang`, `theme`, `log`) plus bounded per-host zoom and desktop-site
  preferences. **`src/zoom.lua`** builds bounded scaled font roles for
  100/125/150% zoom, with a guarded fallback to built-in fonts.
  **`src/ui/settings.lua`** renders Settings and its Search engine, Ad
  blocking and Diagnostics submenus with a fixed footer and scrollable rows;
  **`src/ui/icons.lua`** loads bounded 1-bpp glyph definitions from
  `data/icons.tsv` via `src/data.lua` and draws them as one-pixel line runs,
  falling back to no icons when the data file is unavailable.
- **`src/data.lua`** reads bounded package data files through `ctx.package:read`
  (with a `ctx.data:read_text` fallback for older host APIs) and optional
  `ctx.files` overrides; **`src/i18n.lua`** and `data/locale_*.txt` provide 24
  locale catalogs (with inline English fallback in `src/i18n_data/en.lua`),
  automatic locale detection via `ctx.i18n.locale`, explicit language override,
  interpolation and the Arabic RTL flag; **`src/theme.lua`** detects host dark
  mode and cycles auto/light/dark.
- **`src/net.lua`** wraps `ctx.net:request`: one in-flight request, `busy`
  retry timer, manual redirect handling, per-host User-Agent selection (mobile
  by default, desktop override), saved-file size checks, error mapping and
  cancellation.
- **`src/adblock.lua`**, **`src/adblock/pattern.lua`**,
  **`src/adblock/lists.lua`**, **`src/adblock/parse.lua`**,
  **`src/adblock/store.lua`** and **`src/adblock/rules.lua`** provide the
  blocker: bundled host/path/query/tag fallback rules, explicit
  blacklist/whitelist URL matching, bounded parsing of Adblock Plus/EasyList
  and hosts-file text (network/host/exception rules plus basic global
  cosmetic classes/ids), and the saved-file downloader/cache (`adblock.txt`)
  with temp cleanup and cancellation. `Adblock.match` runs before image and
  external-script fetches with whitelist/`@@` > blacklist > downloaded >
  bundled precedence and a same-host exemption for host rules;
  `Adblock.hidden` skips matching HTML subtrees during parsing. The explicit
  blacklist never filters page navigation. Rules and caches are bounded in
  code and memory to fit the 1 MB heap.
- **`src/downloads.lua`** runs explicit downloads (download-attribute links
  and Save page), streams the saved temp response to a final file in 32 KB
  chunks with cancellation cleanup, and owns download status state.
  **`src/download_name.lua`** parses Content-Disposition, classifies content
  types and validates/sanitizes filenames in pure Lua.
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
- **`src/js/*`** is the Lua JavaScript subset: `lexer.lua`, `compiler.lua`
  (single-pass bytecode compiler), `values.lua` (value/object/operator model),
  `builtins.lua`, `vm.lua` (resumable stack VM with call frames and catch
  handlers) and `dom.lua` (bounded DOM builder/serializer plus JS DOM bridge).
- **`src/view.lua`** draws the minimal top bar (back/forward chevrons, URL pill
  with stop/reload, menu dots), the menu/JS-step overlay, page
  content, links and forms, and registers hit regions. Page text uses
  `S.page_fonts` for zoom; link hit regions carry `link`/`href` for long-press
  actions. **`src/ui/settings.lua`** renders the scrollable settings panel with
  a fixed Done footer; **`src/ui/diag.lua`** renders Diagnostics with log level,
  export, clear, line count and Back. **`src/ui/share.lua`** and
  **`src/ui/link_menu.lua`** render the QR share alert (current page or link
  URL) and the link context menu. **`src/log.lua`** provides level-filtered
  ring-buffered logging with batched `browser.log` writes, export and clear.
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
- Pages with scripts use the DOM path only up to 256 KB; larger pages keep the
  fast streaming path. Script caps: 192 KB per script, 12 scripts and 200 KB
  total per page, 80k bytecode instructions compiled, 1M VM steps per script,
  400 timer callbacks and 20 DOM re-renders.
- External scripts are fetched with the normal saved-file network path and
  executed in document order, after adblock filtering; syntax/runtime errors
  are logged and skipped.
- The Acid3 suite executes and currently scores 60/100 in the host harness; the
  remaining DOM/CSSOM/SVG/Range/RegExp surface is documented in the README.
