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
   ▼  p_<n>.tmp (up to 8 MB; pages cap at 8 MB after classification)
   │
   ├─ if attachment or non-renderable content type:
   │    Downloads.save ──► d_<n>.tmp copied in 32 KB chunks to a sanitized
   │    name in ctx.files; temp and partial destinations cleaned on error/cancel
   │
   ├─ if HTML <= 512 KB and host mode is not Text only:
   │    linked stylesheets: up to 4 fetched via saved-file network path
   │    (64 KB each / 128 KB total), media-matched to the page viewport
   │
   ├─ if HTML <= 192 KB, mode is not Text only, page contains <script>, and
   │    the heap budget allows the script/DOM/JS reserve:
   │    DOM.build ──► JSVM (bytecode compile + sliced execution)
   │       ├─ inline scripts, modules + adblock-filtered external scripts
   │       ├─ modern JS subset, async/await, modules + DOM APIs/events/forms
   │       ├─ WebState storage/cookies/cache/charset + fetch/XHR
   │       └─ mutated DOM serialized back to HTML
   │
   ├─ else if HTML <= 512 KB, mode is not Text only, no scripts ran/failed,
   │    not a scripted page over the 192 KB cap, the heap budget allows the
   │    rich/DOM/CSS reserve, and a <style> block uses CSS
   │    box/table/position/flex/grid rules:
   │    DOM.build ──► CSSLayout.build
   │       ├─ CSS style tree (cascade, shorthands, units, error recovery)
   │       ├─ CSS2 box/table/position/float + flex/grid/masonry layout
   │       └─ monochrome ops, shrink-to-fit scale, link/radio/object ops
   │
   ▼
Parser.parse (streaming fallback)
   ├─ prescan: collect <style> blocks, linked stylesheets + detect <main>
   │    (skipped with images and rich formatting in Text-only mode)
   ├─ Tokenizer.run: streaming tokens in 8 KB buffers
   ├─ Adblock.match / Adblock.hidden: skip ad images and ad containers
   ├─ CSS.match: flat streaming rule store, compact sibling descriptors, selector buckets and style stack
   ├─ Layout: wrap words into positioned lines, link spans, image boxes,
   │    bounded in memory to a window (120 lines) + overscan; older/newer lines spill to a
   │    checkpointed w*.lay store and reload in windows on scroll; total lines/height are tracked
   └─ on_progress: throttled partial snapshots while long pages parse
   │
   ▼
S.doc ──► View.draw (content, then minimal top bar / menu)
   │
   └─► Images.start: background downloads/decodes (incl. SVG), cap 6
```

## Modules

- **`src/main.lua`** owns host callbacks (`on_load`, `on_draw`, `on_input`,
  `on_leave`) and pointer/key dispatch. Hits are tested topmost-first;
  side-button key events (`up`/`left` scroll up, `down`/`right` scroll down)
  page the document or scrollable Settings/Ad blocking submenus. Pointer drags
  and swipes pan vertically and, when the document has a wider virtual
  viewport, horizontally through the page scroll region.
- **`src/state.lua`** is the single `S` table: current document, history, URL,
  loading/error state, scroll offset, hit regions.
- **`src/browser.lua`** handles navigation, forward/back history, redirect
  final URLs, startup page selection (home or the newest history entry),
  address editing, GET form submission, scrolling, page loading
  (including progressive partial-layout publication), heap-budget gates for
  scripts/rich CSS, and the 260 ms loading-dot animation
  scheduling/stop, windowed layout scrolling/prefetch and spill-file
  lifetime. **`src/heap.lua`** reads `ctx.gc:count()` and enforces the
  960 KB budget for script/rich reserves and image decodes; `src/layout.lua`
  spills lines past its window to the lazy **`src/page_store.lua`** checkpoint
  file and reloads windows on demand. Script downloads, ES-module execution, async VM
  timers/stepping, DOM re-renders and script-page settlement live in the lazy
  **`src/script_host.lua`** module. Menu/settings/diagnostics/history/
  bookmarks/share/engine/adblock UI actions live in the lazy
  **`src/ui/actions.lua`** module; rich CSS op drawing lives in the lazy
  **`src/ui/rich.lua`** module. Per-site zoom and display-mode toggles (Mobile
  480px, Desktop with a 1024px virtual viewport capped at 2048px of rich CSS
  content before scaling, or Text only), persistent History/bookmark actions,
  link share actions, loading progress stages (omnibar track/fill in
  `S.load_progress`), language/theme/JS-mode (on, single-step, off) controls
  and diagnostics actions (log export/clear, HTTP cache clear and stats) are
  dispatched through `Browser` wrappers to those lazy modules. **`src/history.lua`** owns
  the bounded `history.txt` store in `ctx.files` (100 entries / 32 KB, newest
  first, deduplicated URLs, field escaping); **`src/ui/history.lua`** draws its
  scrollable screen. **`src/bookmarks.lua`** owns the matching bounded
  `bookmarks.txt` store (100 entries / 32 KB, duplicate URLs rejected,
  field-escaped URL/title); **`src/ui/bookmarks.lua`** draws the scrollable
  Bookmarks screen with per-entry Remove buttons.
- **`src/settings.lua`** loads/saves app settings (`home`, `engine`, bounded
  custom search engines with `{query}`/`%s` URL templates, `adblock`,
  `adblock_url`, bounded `adblock_blacklist`/`adblock_whitelist` entries,
  `lang`, `theme`, `log`, `startup`) plus bounded per-host zoom and display-mode
  preferences (`desktop=on` for Desktop, `mode=text` for Text only, with legacy
  `desktop=on` parsing). Custom engines are capped at 8, name-deduplicated, persisted
  as `custom_engine=<id>\t<name>\t<url>` and searched with percent-encoded
  queries; the Search engine screen scrolls when engine rows overflow. **`src/zoom.lua`** builds bounded scaled font roles for
  100/125/150% zoom, with a guarded fallback to built-in fonts and per-role
  target px metadata for **`src/fonts.lua`**. `src/fonts.lua` splits page text
  into script/emoji/symbol fallback runs, selects fonts with
  `ctx.fonts:size(px, sample)` over 8..96 px (bounded 64-entry cache, sanitized
  ≤256-byte samples, equivalent host faces canonicalized to one object per
  role/px/face, guarded fallback to the base role), and exposes resolved font
  objects to both layout paths; single-run streaming lines collapse to one
  `line.font` reference instead of a per-run table. CSS weight/italic/family
  have no host selector, and text colour remains 1-bit paper/ink.
  **`src/ui/settings.lua`** renders Settings and its Search engine, Ad
  blocking and Diagnostics submenus with a fixed footer and scrollable rows;
  **`src/ui/icons.lua`** loads bounded 1-bpp glyph definitions from
  `data/icons.tsv` via `src/data.lua` and draws them as one-pixel line runs,
  falling back to no icons when the data file is unavailable.
- **`src/data.lua`** reads bounded package data files through `ctx.package:read`
  and optional `ctx.files` overrides; **`src/i18n.lua`** and `data/locale_*.txt` provide 24
  locale catalogs (with inline English fallback in `src/i18n_data/en.lua`),
  automatic locale detection via `ctx.i18n.locale`, explicit language override,
  interpolation and the Arabic RTL flag; **`src/theme.lua`** detects host dark
  mode and cycles auto/light/dark.
- **`src/net.lua`** wraps `ctx.net:request`: one in-flight request, `busy`
  retry timer, manual redirect handling, per-host User-Agent selection (mobile
  by default, desktop override), saved-file size checks, response charset
  decoding, persistent HTTP cache (validators plus `Cache-Control: max-age`
  freshness), cookies, error mapping and cancellation. The disk cache keeps up
  to 32 entries / 8 MB each / 32 MB total; bodies larger than 128 KB are
  stored and replayed through saved files rather than held in RAM, and
  in-memory bodies are capped at 256 KB total. Web Storage caches at most
  8 origins in memory.
  **`src/http_cache*.lua`**, **`src/cookies*.lua`**, **`src/charset.lua`**,
  **`src/web_state*.lua`**, **`src/web_fetch.lua`**, **`src/web_xhr.lua`** and
  **`src/web_client.lua`** hold the cache index/body, cookie parser/store, text
  charset sniffing/transcoding, Web Storage, and async fetch/XHR bridge.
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
  chunks with cancellation cleanup, and owns download status state; it is
  loaded on demand as `lazy_download`. **`src/download_name.lua`** parses
  Content-Disposition, classifies content types and validates/sanitizes
  filenames in pure Lua; **`src/download_type.lua`** holds the small content
  type, disposition, `should_save` and size formatting core used before a
  download module is loaded.
- **`src/html/tokenizer.lua`** streams a saved HTML file and reports tag/text
  callbacks. It handles comments, raw-text elements (`script`, `style`,
  `title`, `svg`, `textarea`), quoted attributes and chunk boundaries. Tags
  that straddle the 32 KB buffer boundary are completed after the next read
  before the 64 KB tag-length cap can discard them. Only layout-relevant
  attributes are kept, large MediaWiki `data-mw*` payloads are skipped, and
  the streaming CSS matcher retains only attributes referenced by selectors.
- **`src/css_store.lua`**, **`src/css_match.lua`** and **`src/css.lua`**
  implement the shared flat CSS rule store and matcher used by both the
  streaming fallback path and the rich layout path. `css_store` parses the
  relevant CSS subset into parallel selector/declaration arrays, shared
  declaration blocks, generic rich declaration blocks and tag/id/class buckets,
  bounded at 64 KB CSS, 256 rules, 1024 declarations, 2048 selector parts and
  4096 class/attribute items (rich sheets use the 192-rule/64 KB limit).
  Simple tag/class/id selector lists flatten directly into the store without a
  transient parsed-selector tree; complex selectors still use the shared
  selector parser transiently. `css_match` applies rules through a compact
  streaming element/ancestor stack with reusable match results and no per-node
  style tables; sibling selectors keep the full previous-sibling chain while a
  parent is open instead of a fixed eight-sibling window. The rich path uses
  the same store buckets through a DOM matcher that computes exact
  first/last-child from parent children, keeping selector trees out of
  `css_style`; `parser.lua` keeps inherited style in flat per-depth frames.
  `@media`/`@supports` blocks are skipped and later/more specific rules win.
  Budget overflow or a parse/match/stack failure aborts the sheet and
  continues with unstyled streaming layout so the whole article renders.
- **`src/css_values.lua`**, **`src/css_selector.lua`** and
  **`src/css_style.lua`** implement the rich CSS pipeline: colour/length
  parsing, shorthand expansion, property validation and CSS error recovery,
  selector parsing/matching (including attribute presence/values, escaped
  attribute values, combinators and `:before`/`:after`), and the
  stylesheet/UA cascade into a computed style tree.
- **`src/css_image.lua`** is a bounded pure-Lua PNG/SVG decoder for data-URI
  images (PNG zlib inflate, filters, Adam7 interlace, tRNS alpha; SVG via
  `src/image/svg.lua`), used by background and inline `img`/`object`
  rendering without consuming host runtime-image slots.
- **`src/image/svg.lua`** rasterizes a bounded SVG subset (rect/circle/ellipse/
  line/polyline/polygon/path, transforms, viewBox, fill/stroke/opacity and
  nested inheritance) from compact flat shape records (128 shapes / 2048 points
  / 256 subpaths) using fixed row-band buffers instead of a per-pixel table.
  `src/image/svg/style.lua` reads `<style>` tag/class/id rules, inline style and
  presentation attributes; `gradient.lua` resolves bounded linear/radial
  gradients with up to eight stops in objectBoundingBox coordinates; `font.lua` supplies compact uppercase 3x5 glyphs for text
  rendering; `parse.lua` also applies `feOffset` filter offsets. It emits
  grayscale BMP header/rows incrementally (`Svg.bmp` / `Svg.decode_bmp`) for the
  native image path and streams RGBA rows for the CSS data-URI path, calling
  `Async.checkpoint()` between rows so large rasters stay cancellable.
  Remaining limits: other filter primitives, gradient `href` inheritance and
  `gradientTransform`, external SVG resources, full CSS selectors and text
  stroke/rotation are not painted, text is limited to trimmed uppercase 3x5
  glyphs, and the shape/point caps truncate oversized inputs by design;
  malformed/oversized/unsupported inputs return nil so images fall back to
  placeholders. **`src/image/raster_cache.lua`** keeps a bounded persistent LRU
  cache of the produced raster BMP bytes keyed by source URL and target
  dimensions so SVG fetches/rasterization are skipped on reloads and revisits;
  corrupt entries are dropped and refetched.
- **`src/css_inline.lua`**, **`src/css_box.lua`**, **`src/css_paint.lua`**
  and **`src/css_layout.lua`** build the box tree, calculate content-box
  margins, padding, borders and fixed/percentage dimensions, collapse margins
  and place left/right floats and `clear` in block formatting contexts, lay
  out table rows/cells and anonymous table cells, position relative,
  absolute and fixed boxes with z-index paint phases, wrap styled inline runs
  and replaced inline objects/images, and emit bounded draw ops (fills,
  ordered-dither patterns, border polygons, tiled backgrounds, text, link,
  control and fixed-position ops). **`src/css_flex.lua`** and
  **`src/css_grid.lua`** implement the flex, grid and masonry dispatch used by
  `css_box.lua`; **`src/css_style.lua`** defaults and **`src/css_values.lua`**
  validates/expands the supporting properties (`flex*`, `order`, `gap`,
  `grid-*`, alignment).
- **`src/html/parser.lua`** turns tokens into layout calls. It prefers content
  inside `<main>` when present, skips hidden/skipped subtrees, resolves links
  and images (including bounded data-URI images), captures forms (`hidden`,
  text/search inputs, selected `<option>`), keeps an ancestor stack for full
  selector matching and special-cases `<pre>`, lists and tables.
- **`src/layout.lua`** does the word wrapping and stores only positioned lines
  and compact link spans (with per-link underline state), row background
  densities and rounded button/field boxes. Long tokens are split at UTF-8
  boundaries; images reserve fixed boxes so loading does not reflow text.
  **`src/html/parser.lua`** prescans inline and linked stylesheets
  (`src/css_media.lua`) and `src/external_css.lua` scans bounded linked
  stylesheet references for the browser to fetch. Streaming `bgcolor`/CSS
  backgrounds carry a dither density through block lines (grouped into runs by
  `src/view.lua`), and submit inputs/`<button>` controls emit button records
  that share a row with a preceding field. Text on any halftone run/rich
  background gets a rounded paper/ink backdrop plate (matching the OPDS row
  pattern) so glyph strokes never sit directly on dither dots.
- **`src/images.lua`** downloads image URLs sequentially (or decodes data
  URIs locally), decodes JPEG/PNG/BMP up to 512 KB input natively at the layout
  box size (capped at 480 px), handles WebP/GIF with the Lua codecs and
  rasterizes SVG through `src/image/svg.lua` into incremental grayscale BMP
  bytes for the native decoder (with SVG format sniffing after XML prologs up to
  64 KB and cancellation cleanup for temp files; elliptical arcs are sampled
  into bounded polyline segments). Image requests advertise PNG/JPEG/BMP/SVG/GIF
  instead of WebP so Wikimedia-style thumbnails arrive native-decodable;
  VP8X containers with a VP8 chunk are unwrapped, while lossless WebP (VP8L)
  remains unsupported. It tracks live images, logs/flushes each batch and
  releases them on navigation.
- **`src/js/*`** is the Lua JavaScript subset: an optimized byte-scanning
  `lexer.lua`, `compiler.lua` (single-pass bytecode compiler), `values.lua`
  (value/object/operator model), `builtins.lua`/`builtins_extra.lua` (modern
  syntax/builtins, Promise, Map/Set, regex), `vm.lua` (batched resumable stack
  VM with call frames and catch handlers, async/await coroutine-like
  Promise driving and module import/export bytecode), `dom.lua` with
  `dom_selectors/attrs/events/forms/tables/traversal.lua` (bounded DOM
  builder/serializer and JS DOM bridge including computed styles and canvas/video
  APIs), plus `web_codec`/`web_storage`/`cookies`/`http_cache`/`charset` and the
  `web_client`/`web_xhr`/`web_fetch`/`web_window` bridge.
- **`src/view.lua`** draws the minimal top bar (back/forward chevrons, URL pill
  with stop/reload, menu dots), the menu/JS-step overlay, page
  content, links and forms, and registers hit regions. Page text uses
  `S.page_fonts` for zoom and draws per-run resolved fonts; link hit regions
  carry `link`/`href` for long-press actions. **`src/ui/settings.lua`** renders the scrollable settings panel with
  a fixed Done footer; **`src/ui/loading.lua`** provides animated ellipsis
  labels for the loading screen and a pulsing three-dot pill drawn over
  partial snapshots while `S.loading`; **`src/ui/diag.lua`** renders Diagnostics with log
  level, export/line count, clear, log file path, HTTP cache stats/clear,
  runtime image count, host performance stats, in-app export/clear notice and
  Back. **`src/ui/share.lua`** and **`src/ui/link_menu.lua`** render the QR
  share alert (current page or link URL) and the link context menu.
  **`src/log.lua`** provides level-filtered ring-buffered logging with batched
  `browser.log` writes, size-verified immediate lifecycle flushes, temp-copy
  export with an empty-log marker, pending-line retry after a failed flush,
  path reporting and clear.
- **Foundation modules**: `src/async.lua` (cooperative sliced tasks),
  `src/stream.lua` (64 KB-safe file I/O), `src/lazy.lua` (cached `require`
  loader for the rich CSS/SVG, JS/DOM and image-codec modules), `src/guard.lua`,
  `src/log.lua`, `src/ui/text.lua`, `src/ui/canvas.lua`, image sniffing and the
  small BMP writer.

## Lazy modules and bundle

`bundle.py` emits a compact entry chunk (`build/index.lua`, ~220 KB minified)
plus on-demand modules: `build/lazy_web.lua` containing the rich CSS pipeline
(`css_media`, `css_values`, `css_color`, `css_style`, `css_inline`, `css_flex`,
`css_grid`, `css_box`, `css_paint`, `css_layout`, SVG/PNG CSS image decoders and
`ui/rich` op drawing), `build/lazy_doc.lua` for the DOM tree builder/serializer,
`build/lazy_js.lua` for the JS compiler/VM, builtins and DOM bridge,
`build/lazy_js_extra.lua` for Map/Set/WeakMap/Symbol/Promise/URL builtins,
`build/lazy_webjs.lua` for storage/cookies/XHR/fetch/window, the small
`build/lazy_dom_{attrs,events,forms,selectors,tables,traversal}.lua` pieces,
`build/lazy_codec.lua` for the JPEG/PNG/GIF/WebP/BMP streaming decoders and PNG
encoder, `build/lazy_script.lua` for script execution/timers/rerenders,
`build/lazy_bytecode.lua` for packed JS bytecode and the persistent
compiled-script cache,
`build/lazy_actions.lua` for menu/settings/history/bookmarks/share actions,
`build/lazy_download.lua` for downloads and filename selection,
`build/lazy_images.lua` for the background image loader and persistent SVG
raster cache, `build/lazy_page_store.lua` for checkpointed line-window spills,
`build/lazy_store.lua` for the downloaded adblock cache, `build/lazy_en.lua`
for the English fallback catalog, and `build/lazy_ui.lua` containing
Settings/Diagnostics/History/Bookmarks/Engines panels, Share/Link-menu alerts
and QR encoding. The entry
exposes shared Text, URL, Async, tokenizer/entities, net, files/codec, cookies,
CSS selector, image sniffing/characters, state, browser settings/history/
bookmarks, heap helpers and UI widget/icon modules via `_INK_SHARED`;
`src/lazy.lua` calls the host `require` loader once per module and caches the
result. `Lazy.clear` calls each cached module's optional `release_memory` hook
(e.g. clearing the CSS data-URI image cache), drops the wrapper cache and
the published shared `DOM_DOC`/`VALUES` keys; `Lazy.doc`/`Lazy.js` republish those keys when the
host `require` returns a cached table (Licorice `require` caches modules
permanently and `package` is not exposed, so clearing the wrapper cache does
not unload host modules). `src/lazy.lua` loads modules through `require` only;
there is no `dofile`/`package.loaded` compatibility path. `Browser` releases
script-page DOM/runtime/web/timer state on navigation and after settled
rerenders/timers, then clears the wrapper cache. Before loading scripts, rich CSS or mobile CSS enhancement,
`src/heap.lua` checks `ctx.gc:count()` against its 960 KB budget with
page-size-aware reserves and skips the heavy path or stylesheet parsing
(streaming readable fallback) when it would not fit; image decodes use the
same headroom check. The host harness
provides `ctx.gc` with configurable heap bytes for these tests.
Rich CSS layout loads `lazy_doc` and `lazy_web` without the JS runtime;
scripted pages add `lazy_script`, then load `lazy_js` plus `lazy_dom_*` libs,
`lazy_webjs` or `lazy_js_extra` only when a script accesses those APIs. Script
detection scans only the first 64 KB, and if the DOM build finds no script
nodes (for example a script after the 3500-node cap), the JS runtime is not
installed. Script and rich-layout paths are `pcall`-guarded: allocation
failures or module errors release the page/DOM and fall back to the compact
streaming parser. DOM host get/set bridges and style helpers stay local to
each install, so a released page tree and JS runtime are collectable rather
than pinned by module globals. The package carries 21 Lua files in its streamed
code section; the host harness provides a sandboxed `require` bridge with
optional `cache_requires` and `gc` modes to reproduce the device cache and heap
budget during tests.

The bytecode/storage experiment (`docs/EXPERIMENT_BYTECODE_ARENA.md`) also
provides standalone, tested prototypes: packed JS bytecode encode/decode and
metadata/instruction-cursor VMs (`src/js/bytecode*.lua`), a chunked SD arena and
framed record store (`src/arena.lua`, `src/arena/chunks.lua`), and a
current-firmware-only native-helper seam (`src/platform.lua`). Measurements show
the packed format cuts cold bytecode storage from ~1.85 MB of Lua tables to
~168 KB but direct packed dispatch in Lua is slower than the existing table VM,
so the hot VM stays on flat tables. `src/js/bytecode_cache.lua` now wires the
packed codec into the app as a bounded persistent compiled-script cache loaded
lazily by `lazy_script` on scripted pages: entries are keyed by content hash
(native `ctx.hash:sha256` with CRC32/Adler32 runtime fallback), carry the `IJC1`
format/version marker and a payload checksum, are capped at 8 entries / 512 KB
total / 256 KB each with LRU eviction, and persist in `ctx.files` under
`jscache.idx` + `jsc_*.bin`. Cache hits decode packed bytecode back to the flat
table chunk and skip source compilation; corrupt, truncated, key-mismatched or
version-mismatched entries (and corrupt indexes or stale temp files) are
removed and fall back to source compilation. Cache temp writes are cleaned on
success and failure, and the cache instance is dropped from `script_host`
between pages while the files remain for reloads, back-navigation and relaunch.
The standalone arena/platform prototypes remain tested by `tests/` and
`make bench`; the app cache uses `ctx.files` directly so it does not pull the
arena/platform modules into the lazy script path.

External scripts and modules compile from a saved temp file through a bounded
64 KB window lexer (`Lexer.from_reader` / `VM.compile_stream`), with chunked
source hashing and `needs_extra`/trim scanning done in 64 KB reads rather than
reading the whole script string. windows-1252/iso-8859-1 and UTF-8-with-BOM
external scripts are stream-transcoded to a second temp file in bounded chunks
before compiling, so they never materialize a decoded source string; the
original temp is released after a successful transcode. Inline script text and
data-URI scripts still spill their DOM/decoded string to bounded temp files,
release inline DOM text after spilling, and all temp files are cleaned on
success/failure/cancel. `DOM.script_text` keeps its single-text-node fast path.
The lexer builds template chunks in runs and skips per-character string tables;
the compiler appends hoisted prologues in place and reuses its function table
as the final flat chunk instead of copying code/const tables. Cache entries can
store a hashed URL + ETag/Last-Modified + raw-size metadata record, so cache
hits with a matching HTTP validator skip reading/hashing the external temp file
entirely. Remaining streaming limits: inline/data-URI charset text still uses a
whole string before spilling, the compiler still materializes identifier/string
token values and the flat-table chunk (required by the hot VM), and cache hits
without an HTTP validator still scan/hash the source temp before decoding
packed bytecode.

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
first visible line. Text lines keep compact array slots for text/geometry/font
with links/runs/background hashes only when present, link spans keep only
x/w/href in the array plus optional download/submit/underline fields. For
streaming pages Browser passes its ctx and a temporary spill name to Layout;
after `Layout.WINDOW_LINES` (120) lines, Layout serialises compact line
records to the lazy PageStore file, keeps only the first window in memory,
and records checkpoints (line, byte offset, y) every 64 lines. The finished
document carries `total_lines`, `total` height, `window_start/window_stop`,
spill `store` metadata plus shared forms/font_refs/images. `Browser`/`main`
check the visible range before drawing, load the containing window on scroll
(with a small overscan), prefetch the next window asynchronously, and clean
the spill file on navigation/cancel/leave. There is no whole-page line cap or
ellipsis truncation; a spill write failure reparses the still-present source
in memory so the complete article remains readable. Raw HTML is never
retained after parsing.

Rich CSS documents keep the same `S.doc` shape with `rich = true`, `scale`,
`ops` (flat `fill`/`pattern`/`text`/`circle`/`outline`/`link`/`bgtile`
records, with `fixed` flags for viewport-positioned ops) and empty
`lines`/`images`. `View.draw` scales positions and hit regions, draws fixed
ops without scrolling, paints `bgtile` background tiles clipped to their
element and repeats offscreen ops. Horizontal panning shifts non-fixed ops,
links and image/control hit regions by `S.scroll_x`; fixed ops stay anchored.

## Rich CSS layout

The rich path is selected only for pages up to 512 KB whose `<style>` block
uses a CSS box/table/position/background property (or whose inline style uses
`float`/`position`), outside Text-only mode and excluding pages with scripts
over the 192 KB scripted-page cap or script paths that failed; normal, scripted
and large pages keep the streaming text renderer. Linked stylesheets are
fetched for pages up to 512 KB outside Text-only mode when the heap reserve
fits (up to 4 sheets, 64 KB each, 128 KB total) and applied in document order by both renderers;
width/height/orientation/device-pixel-ratio and optional
prefers-color-scheme media queries are evaluated against the current viewport.
Streaming CSS is additive on top of readable default text: it applies
`display: block`, `text-decoration`, validated colours/backgrounds, viewport
media rules, hiding and selected `<option>` labels, but ignores CSS
`font-size` so paragraphs and inline spans keep the default medium/large
roles without mixed-size jumps; the whole stylesheet is parsed and budgeted
before layout, and low-headroom or oversized pages skip CSS entirely. Text-only
skips all CSS prescan/parsing, inline backgrounds and images while retaining
headings, text, links, lists and forms.

- **Viewport and scaling:** layout starts from the 480 px device width (the
  content area is 480×736 below the 64 px top bar). If fixed content plus its
  margins is wider than the viewport, the document is re-laid with device text
  metrics divided by the shrink factor and drawn uniformly scaled: Acid1's
  520 px body (480 px content + 5 px borders + 15 px margins) gets scale
  `480/520 ≈ 0.923` and fills the 480 px width. Text is wrapped at the scaled
  width, hit regions and scroll height use the scaled document, and the html
  background is painted to the full scaled viewport. Line boxes are floored to
  the host font's `line_height` so glyphs cannot overlap; fallback runs with
  larger symbol/custom metrics expand their line step. CSS font-weight,
  font-style and font-family values are preserved in the computed style but
  the host API offers no variant selector, so all weights/styles/families use
  the coverage-selected host font. CSS text colour stays binary paper/ink or
  omitted default ink; `g:pattern` dithers fills only, never glyphs.
- **CSS2.1 coverage:** selectors and cascade include attribute presence/value
  selectors, class/id compounds, child/descendant/adjacent/general-sibling
  combinators, `!important`, escaped identifiers and CSS error recovery
  (including stray top-level semicolon recovery and HTML p/table auto-closing
  in the bounded DOM builder). Data-URI `data:text/css` appendix stylesheets
  are applied in document order. Layout covers floats, clear, auto and
  negative margins, sibling and empty-block margin collapsing, min/max
  overrides, table/row/cell boxes with anonymous cell wrapping, relative,
  absolute (static/offset/shrink-to-fit) and fixed positioning, z-index paint
  phases, zero-content border triangles via polygon scanlines, `overflow:
  hidden` clipping, generated `:before`/`:after` content, inline replaced
  PNG `object`/`img` fallbacks, and `vertical-align` bottom/top/middle for
  replaced inline boxes. Backgrounds decode PNG data-URI images: repeated
  tiles are monochrome-averaged when painted (matching the complementary
  Acid2 2×2 tiles as a solid yellow fill), while no-repeat/partial-repeat
  backgrounds become `bgtile` ops that respect repeat, fixed/scroll
  attachment and resolved position.
- **Flex, grid and masonry:** `display: flex/inline-flex` supports row/column
  and reverse directions, wrapping, `flex`/grow/shrink/basis, order, gaps and
  justify/align content/items/self. `display: grid/inline-grid` supports
  fixed/auto/fr/`minmax()`/`repeat()` column tracks, explicit row/column
  placement or spans (bounded to 16 columns/64 rows), auto rows and gaps.
  `display: masonry` or a masonry grid track template packs ordered items into
  the shortest column. Unsupported values fall back to block flow.
- **SVG images:** network and data-URI SVG images are rasterized by the
  bounded Lua painter (up to 128 shapes, 65,536 pixels, 384 px side; 256 KB
  input) with basic geometric elements, paths, transforms, inheritance,
  fill/stroke/opacity, simple CSS/inline style, linear/radial gradients,
  uppercase 3x5 bitmap text and `feOffset` filter offsets; alpha-composited
  RGBA pixels are luminance-mapped to monochrome. Other filters, gradient
  inheritance/transforms, external resources and text stroke/rotation are not
  painted, and shape/point caps truncate oversized documents by design. SVG
  elements in the DOM still act as namespace/context APIs.
- **Monochrome mapping:** `src/css_color.lua` converts sRGB colours to linear
  relative luminance (alpha composited over paper) and WCAG contrast ratios,
  then maps them to an ink density from 0 to 100. Colours on the 4-bit RGB
  grid (each channel on a 1/15 step) snap to the 16-level gray palette and a
  matching 16-step dither density; other colours use continuous half-toning.
  Text-bearing backgrounds are adjusted to keep at least 4.5:1 contrast
  against the inherited text colour (light text darkens mid-tone backgrounds,
  dark text keeps them light). Density ≤ 4 paints an explicit paper fill
  (`color=0`, needed for Acid1's white body over its blue canvas); density
  ≥ 96 paints solid ink (`color=15`); intermediate colours use `g:pattern`
  ordered dither at that density (Acid1 blue/red/yellow become dense/dark/
  light patterns). Image pixels are quantised to paper/ink/three dither
  levels so Acid2's green eyes, white highlights and outline remain legible;
  light text uses paper ink, dark text uses default ink. The canvas proxy and
  host dark mode invert paper/ink through the existing `color=0`/`color=15`
  conventions. Pixel colours, font rasterization and native form-widget art
  are therefore not matched literally.
- **Rounded edges:** `border-radius` and corner radius properties are parsed
  (px/em/rem/% lengths, clamped to half the border box). Uniform rounded
  backgrounds paint a rounded host `rect` with radius; patterned backgrounds
  use bounded horizontal corner strips over the rounded paper underlay;
  uniform rounded borders and inline form/button controls emit rounded
  outline ops. Non-uniform borders fall back to the existing quads.
- **Reference chrome difference:** the Acid1 reference image is a 531×501
  browser window with a 525×429 content area. Ink Browser has a 480×800
  screen minus its own top bar, so the Acid1 document is scaled to 480 px wide
  and leaves extra page background below/around the document; it is not
  padded or letterboxed to the reference window size. Acid2's reference face
  is a 168×168 crop of the test page; the host screenshot scrolls the page so
  the fixed scalp bar and document-positioned face align as in the reference,
  with the face rendered in monochrome dither rather than yellow/red RGB.

## Reader heuristics and limits

- If the document contains a `<main>` element, only that subtree is laid out
  (title/base/CSS still come from the full document). Otherwise the whole body
  is rendered.
- Network images smaller than 48×48 icons are skipped so the 6-image per-page
  budget goes to content; SVG network/data-URI images are kept when their
  decoded bounds are usable. Data-URI images bypass the network budget and
  skip only the 2 px placeholder filter.
- CSS is evaluated in a prescan so styles that appear after `<main>` (common
  in server-rendered portals) still apply to elements earlier in the document.
- Pages with scripts use the DOM path only up to 192 KB; larger pages keep the
  fast streaming path and skip rich CSS, so dense scripted pages do not hold
  DOM/runtime/layout allocations together. Script caps: 192 KB per script, 12
  scripts and 200 KB total per page, 80k bytecode instructions compiled, 1M VM
  steps per script, 400 timer callbacks and 256 DOM re-renders. DOM pages use
  the bounded builder (3500 nodes, 128 KB text) and support
  storage/cookies/cache/charset plus fetch/XHR through the same sliced task and
  re-render lifecycle. Text-only mode skips linked stylesheets, scripts, CSS
  parsing/formatting, rich layout and images, keeping basic text/links/forms.
  Streaming pages emit throttled `on_progress` snapshots (browser snapshots
  after 48 new lines or 250 ms, parser callback cap 64 per page) while parsing
  so `S.doc` paints partial content before `page: ready` without exhausting
  memory on long documents; `S.load_progress` drives the omnibar track/fill.
  Reloading drops `previous.doc` before fetching and parsing, so the old layout
  is collectable while the new page loads. Navigating releases the previous
  script page's DOM/runtime/web state and clears the lazy wrapper cache before
  the next load; settled scripted pages (including rerenders/timers) release
  those references too. Because host `require` caches modules on Licorice,
  `Lazy.doc`/`Lazy.js` republish shared keys and the heap budget prevents
  loading script/rich modules that cannot fit rather than relying on unload.
  Rich layout caps boxes/lines/ops and marks a limited result; Browser then
  falls back to the complete streaming text layout instead of truncating.
  Desktop-mode documents record `viewport_w` (1024px, or up to
  2048px for overflowed rich CSS) and are panned with `S.scroll_x`; rich layout
  keeps content at scale 1 up to the cap instead of shrinking to 480px.
- Rich CSS layout uses the bounded DOM builder (3500 nodes, 128 KB text) and
  caps stylesheets at 192 rules / 64 KB, declarations at 96 per block, boxes
  at 4096, floats and positioned boxes at 256, lines at 4096, PNG data-URI
  decode at 8192 pixels / 256 KB inflated and draw ops at 8000. It applies
  fetched linked stylesheets within the browser's sheet/count/size caps and the
  bounded media-query subset, but does not fetch external background images;
  tables cover the Acid2 row/cell/anonymous-cell cases rather than full
  column-spanning table algorithms; inline replaced images are PNG data URIs;
  flex/grid/masonry and SVG painting use the bounded subsets above; full CSS3
  selector coverage is not implemented. Progressive snapshots are capped by
  the same layout limits and only run on the streaming path.
- Acid1 (`http://acid1.acidtests.org/`, W3C test5526c) is covered by
  `fixtures/acid1.html`, geometry assertions in `tests/test_css_layout.lua`
  and the end-to-end test in `tests/test_ui.py`. Acid2
  (`http://acid2.acidtests.org/`) is covered by `fixtures/acid2.html`,
  style/geometry/paint assertions in `tests/test_css2_layout.lua`, the
  link/scroll UI test and `screenshots/17-acid2.png`.
- External scripts are fetched with the normal saved-file network path and
  executed in document order, after adblock filtering; syntax/runtime errors
  are logged and skipped. Compiled scripts are cached persistently by content
  hash (flat-table decode on hits; corrupt/mismatched entries fall back to
  source compilation); external/inline scripts share the content key, and
  validator-backed external cache hits skip rescanning the temp source. The
  windowed file lexer and chunked charset transcoder remove whole-source-string
  compile/decode peaks for external scripts and modules, while inline/data-URI
  sources remain string-backed until spilling (see the lazy-module section for
  the remaining streaming steps).
- The Acid3 suite executes and currently scores 61/100 in the host harness
  (60/100 on the XTOS 26121904 QEMU firmware with the raised 256-re-render cap,
  41 re-renders); the remaining DOM/CSSOM/SVG and layout surface is documented
  in the README.
