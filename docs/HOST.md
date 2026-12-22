# Host limits

Known InkApp host constraints (verified from the official API docs and the
XTOS Licorice emulator, carried over from the OPDS Browser project):

- **Heap is about 1 MB.** Keep raw HTML out of memory: write responses to a
  saved file and stream-parse it. Layout stores only compact positioned lines.
- **Code section:** up to 512 KB is loaded into RAM whole; larger encrypted code
  sections (up to the 1 MB streamed-file limit) are streamed from the card and
  decrypted per file. A 560 KB single-entry bundle, a 544 KB two-file streamed
  package and the current 1,047,920 B package (837,302 B streamed code in 22
  files: 224,443 B entry + 184,025 B lazy JS core + 131,777 B lazy CSS/SVG/rich
  draw + 56,331 B lazy codec + 28,749 B lazy UI/QR + 23,791 B lazy
  packed-bytecode cache + 23,290 B lazy JS extras + 22,681 B lazy DOM
  traversal + 20,076 B lazy script host + 19,793 B lazy DOM forms + 19,878 B
  lazy web APIs + 11,047 B lazy image loader/raster cache + 10,522 B lazy DOM
  selectors + 10,007 B lazy page store + 8,803 B lazy DOM events + 8,788 B
  lazy browser actions + 8,418 B lazy DOM document builder + 5,603 B lazy
  English fallback + 5,295 B lazy downloads + 4,519 B lazy adblock store +
  3,811 B lazy DOM tables + 3,351 B lazy DOM attrs, plus 208,275 B DATA)
  builds in the host harness; the current package also passed the QEMU local
  smoke with scripted/rich heap fallback, PNG + SVG raster loading, SVG
  raster-cache reuse and CSS/SVG deep-validation flows. The QEMU boot baseline
  triggers the 960 KB heap gate for script/rich CSS, so those paths remain
  covered by the host/package suites while streamed CSS fallback and SVG
  loading/cache run on firmware. The bundle still has to fit the Lua heap and
  per-file streamed limit. Keeping CSS/SVG, JS/DOM,
  codec, browser actions, downloads, image loading, page-store,
  packed-bytecode cache and UI code lazy, and deferring Web APIs, extra JS
  builtins and optional DOM libraries until used, keeps the entry chunk small.
  On XTOS Licorice `require` caches returned
  module tables permanently and `package` is unavailable, so `Lazy.clear`
  cannot unload host modules; it calls optional `release_memory` module hooks,
  drops the wrapper cache and shared
  `DOM_DOC`/`VALUES` keys (which `Lazy.doc`/`Lazy.js` republish from cached
  modules). `src/heap.lua` uses the host `ctx.gc:count()` to enforce a 960
  KB Lua heap budget: script, rich-CSS and mobile CSS enhancement paths are skipped before loading
  heavy modules/parsing sheets when their estimated reserve does not fit, and
  image decodes are skipped when headroom is low; those limits degrade to streaming text or
  image placeholders, never truncate the article. Streaming pages spill lines
  past the first window (`Layout.WINDOW_LINES` = 120 lines) to a compact
  checkpointed `w*.lay` file in `ctx.files` via the lazy `src/page_store.lua`
  module (checkpoints every 64 lines), keep a bounded visible window plus
  overscan, load adjacent windows on scroll, and prefetch the next window
  asynchronously. The measured QEMU baseline after startup is ~621 KB; a
  3,600-line linked page added ~605 KB before windowing and is now bounded by
  the window and scrolls to EOF without line caps or ellipsis truncation.
  Spill files are removed on navigation, cancellation and leave; a spill write
  failure retries the parse in memory so the page remains complete.
- **No `io`, `os`, `package`, `load`, `loadstring` or `collectgarbage`.** The
  host runs Lua 5.5 with `ctx.gc:collect()` and `ctx.gc:count()`; the sandbox
  global `require` only loads source modules and caches the returned table.
  The app targets XTOS Licorice 26121904 (API 2.43) only: there are no fallback
  branches for `ctx.data`, `ctx.longtask`/`ctx.watchdog`, `ctx.display`,
  Lua `package.loaded`, `debug.traceback` or a `dofile` module loader, while
  decode, file, network, heap, parse, CSS and JS failures remain `pcall`- and
  error-guarded.
- **`ctx.files` is rooted at `/AppFiles/<app_id>`** (`/AppFiles/inkbrowser`).
  On XTOS Licorice 26121904 (API 2.43) package DATA files are exposed through
  `ctx.package:exists`, `ctx.package:size`, `ctx.package:read` and
  `ctx.package:open_text` (verified on QEMU; `ctx.data` is absent there).
  `ctx.storage` is the app's key/value storage (`exists`, `size`, `read`,
  `write`, `remove`, `list`, `usage`), not the package data section.
- **File reads cap at 64 KB per call**; larger reads return nil. Writes/append
  accept up to 256 KB per call. `ctx.files:folder(name)` only accepts the nine
  fixed public folders and does not affect this app (it stores pages and
  images in its app sandbox).
- **File downloads:** responses are fetched to a temp saved file and streamed
  to a sanitized filename in the `ctx.files` root (`/AppFiles/inkbrowser`) in
  32 KB chunks, capped at 8 MB to match the host saved-file limit. The public
  folders and host file-manager visibility of app files are not verified here.
- **User-Agent:** requests identify as a lightweight mobile Opera Mini/Presto
  browser so sites that still do user-agent negotiation serve simpler HTML.
  `Net.USER_AGENT` can be overridden per request with `opts.user_agent`, or per
  redirect host with `opts.user_agent_for`. Per-site display mode is
  **Mobile** (default), **Desktop**, or **Text only**. **Desktop** uses
  `Net.DESKTOP_USER_AGENT` for the host's page, image, script and download
  requests and lays the page out in a 1024px virtual desktop viewport (rich
  CSS overflow up to 2048px stays at full scale) with horizontal and vertical
  drag/swipe panning. **Text only** is a performance mode: linked stylesheets,
  scripts, CSS prescans/formatting, rich layout and images are skipped while
  headings, paragraphs, links, lists, forms and submit controls still render;
  it also avoids loading the lazy JS/DOM/Web modules.
- **One network request at a time.** `ctx.net:request` returns `job, err`;
  while another request is in flight or aborting it returns `nil, 'busy'`.
  Response tables carry `ok`, `err` (`timeout`, `io_error`, `limit_exceeded`,
  …) and `saved`. Kept response bodies cap at 131072 bytes; saved files can be
  up to 8 MB. Pages are fetched without gzip, so a Wikipedia article is ~420 KB
  and must use saved-file mode. The persistent HTTP cache keeps up to 32
  entries / 8 MB each / 32 MB total on disk; bodies over 128 KB stay in saved
  files and replay in chunks instead of being retained in RAM (in-memory bodies
  are capped at 256 KB total; Web Storage caches at most 8 origins in memory).
- **Redirects are returned as responses** (`3xx` with `Location`), not followed
  by the host. `Net.get` follows up to 8 hops and reports the final URL for
  relative-link resolution.
- **Runtime images:** at most 8 images (524288 bytes total) per session.
  Ink Browser releases all page images on every navigation and caps itself at
  6 loaded images per page.
- **Native image decoding** handles JPEG/PNG/BMP (the app passes inputs up to
  512 KB and decodes at the layout box size with `max_w`/`max_h`, capped at
  480 px). GIF and WebP are decoded by the bundled Lua codecs to BMP/PNG and
  then decoded natively; lossless WebP (VP8L) is not supported. Image requests
  advertise PNG/JPEG/BMP/SVG/GIF instead of WebP so Wikimedia-style servers
  return native-decodable thumbnails (stale WebP cache entries revalidate to a
  PNG response); VP8X-wrapped VP8 chunks are supported. Data-URI images
  are decoded locally through the same native path without network I/O. SVG
  images (network or data URI, up to 256 KB, detected after realistic XML
  comments/DOCTYPE prologs up to 64 KB) are rasterized by the bounded scanline
  painter in `src/image/svg.lua` into incremental grayscale BMP rows and then
  handed to the native decoder; parsing stores flat shape records capped at 128
  shapes, 2048 points and 256 subpaths, and rendering uses fixed row bands with
  `Async.checkpoint()` between rows so heap use stays bounded and the image
  task stays cancellable. Basic shapes, paths, transforms, fills/strokes,
  simple `<style>`/inline CSS, linear/radial gradients (objectBoundingBox,
  up to eight stops), uppercase 3x5 bitmap text and `feOffset`
  filter offsets are painted. Other filter primitives, gradient `href`
  inheritance/`gradientTransform`, external resources, full CSS selectors and
  text stroke/rotation are ignored; shape/point caps truncate oversized inputs
  and malformed/oversized/unsupported SVGs return nil so images degrade to the
  image placeholder.
- **Fonts:** `ctx.fonts.small/medium/large` have `measure(text)` and
  `line_height` (built-ins are 20/24/30 px high on XTOS Licorice 26121904, with
  `.px` nil). `ctx.fonts:size(px [, sample])` accepts `8..96` inclusive and
  fails outside that range; with no custom face it returns the built-in buckets
  `8..22` small, `23..27` medium, `28..96` large. The optional UTF-8 `sample`
  (at most 256 bytes) asks the host for a face covering that sample: on
  26121904 a stock-configured `/lfs/xtapp_font.txt` may point to one SD
  `/fonts/*.ttf|*.otf` face, `size(px, sample)` returns it (with `.px` and face
  `.name`) when covered and otherwise the built-in role; invalid samples such
  as Arabic return `nil,"invalid_argument"`. Custom glyphs remain 1-bit, with
  no colour-emoji support. CSS `font-weight`, `font-style` and `font-family`
  are computed but the host exposes no selector for them; Rich CSS `font-size` maps
  to the small/medium/large roles; streaming mobile CSS intentionally ignores
  `font-size` to keep readable default text sizing. `src/fonts.lua` splits page runs by
  script/emoji/symbol clusters, resolves sample-aware fallback through
  `size(px, sample)` with a bounded 64-entry cache, canonicalizes equivalent
  host faces to one object per role/px/face, and uses guarded base-role
  fallback; single-run lines omit per-run tables. `src/zoom.lua` binds
  100/125/150% target px metadata. Both text renderers
  measure and draw per-run fonts and floor line boxes to the selected font's
  `line_height`; UI chrome stays on `ctx.fonts.small/medium/large`. No custom
  image atlas is bundled: per-glyph 1-bpp XIC images are impractical for
  dynamic text under the 8-live-image and 1024-command limits, so missing
  glyphs fall back to the host built-in face (visible tofu).
- **Rich CSS layout:** selected for <= 512 KB pages with CSS box/float/table/
  position/background/flex/grid properties, except in Text-only mode and for
  pages with scripts over the 192 KB scripted-page cap (those stream without
  scripts or rich CSS); bounded at 192 rules, 96 declarations per block, 3500
  DOM nodes, 4096 boxes, 4096 lines, PNG data-URI decode at 8192 pixels /
  256 KB inflated and 8000 draw ops. When a rich layout hits a box/line/op
  complexity cap it sets `limited` and the browser falls back to the complete
  streaming text layout instead of truncating the document. Fixed content wider than 480 px is
  uniformly shrunk to fit on mobile pages; in desktop mode content up to
  2048 px keeps scale 1 and pans horizontally instead. Linked stylesheets are
  fetched for pages up to 512 KB when heap headroom allows (up to 4 sheets,
  64 KB each, 128 KB total)
  outside Text-only mode, and applied in document order with width/height/
  orientation/device-pixel-ratio media-query matching; the streaming CSS path
  also applies linked sheets, media rules, `display: block`,
  `text-decoration`, readable-default text (ignoring CSS `font-size`),
  block backgrounds and selected `<option>` labels, HTML/CSS row backgrounds as grouped halftone runs with contrasting
  text backdrop plates, and submit controls as rounded buttons. The streaming
  CSS engine keeps a flat parallel-array rule store (selectors, declarations
  and tag/id/class buckets) shared by the streaming and rich paths; the
  streaming style stack/frames keep the full previous-sibling chain when
  sibling selectors exist (the rich DOM matcher uses exact parent children)
  instead of per-node style tables; stylesheet
  budgets are 64 KB total, 256 rules, 1024 declarations, 2048 selector parts
  and 4096 class/attribute items; low-headroom pages skip mobile CSS and keep
  the readable default layout. Budget overflow or a CSS parse/match error
  aborts styling and renders the complete page with unstyled streaming layout
  instead of failing or truncating it. Script and
  rich-CSS detection scan saved files in bounded 8 KB chunks (64 KB script
  window, 128 KB rich-CSS window), and external stylesheet link scanning reads
  at most the first 32 KB of a page.
  Colours and decoded image pixels become paper/ink fills or ordered-dither
  patterns for the 1-bit display without consuming the 8 runtime-image host
  slots. Colours use linear sRGB/WCAG contrast, snap 4-bit palette colours to
  16 dither levels, and shift text-bearing backgrounds to at least 4.5:1
  contrast; `border-radius` paints rounded fills/outlines and bounded
  halftone corner strips where the host `rect` radius can be used. Flex layout
  supports row/column and reverse directions, wrap, grow/shrink/basis, order,
  gap and justify/align properties; grid supports fixed/auto/fr/minmax/repeat
  tracks and bounded explicit placement with spans; masonry packs items into
  the shortest column. The streaming text path shares the same selector engine
  for tag/class/id, attribute and combinator selectors; script DOM computed
  styles resolve inline and stylesheet values for width/height, float,
  position, flex/grid and other declarations, and expose bounded canvas
  2D/video element APIs. Streaming pages publish throttled partial layout
  snapshots (48 new lines or 250 ms between browser snapshots, parser callback
  cap 64 per page) through `Parser.parse`'s `on_progress` callback and
  `Layout:snapshot`, flushing the
  first `page: progress` debug marker so long pages paint before
  `page: ready` without OOM on large documents. Streaming text lines keep
  compact array slots plus hash fields only for links/backgrounds; lines past
  the in-memory window spill to the checkpointed `page_store` file and reload
  in windows on scroll, with no whole-page line cap or truncation marker.
  `S.load_progress` tracks
  staged completion (0..100, with network/stylesheets/scripts/parser stages)
  and the omnibar draws a progress track with a thickening fill while loading,
  advancing to 90 via the animation timer and 100 on ready. A 260 ms
  `ctx.after` timer cycles animated dots on the loading screen and a three-dot
  pill over partial snapshots, stopping on ready, failure, cancellation or
  leave. Reloading passes `reload=true` and clears the previous document
  before the response arrives and before parsing, so old layout records are
  not retained during the new page's script and layout work. On navigation,
  after a scripted page releases its DOM/runtime and whenever a scripted page
  settles (including after rerenders/timers), the wrapper cache is cleared and
  the browser's DOM/JSVM/JSV references plus published `DOM_DOC`/`VALUES`
  shared keys are dropped; `Lazy.doc`/`Lazy.js` republish those keys from
  cached host modules, and the script host/page store run as lazy modules. A
  host whose `require` caches modules (as Licorice does) therefore keeps later
  lazy Web APIs/extra builtins working after `Lazy.clear`; heavy modules are
  skipped by the heap budget when they cannot fit. Layout store files are
  removed on navigation, reload/cancel and leave. Multi-page host-stub tests
  cover both reloading `require` and cached-`require` hosts (scripted, static,
  dirty-rerender and Text-only pages) plus heap gating, cached shared-value
  republish, windowed scrolling to EOF, spill-failure fallback, and rich
  complexity fallback to streaming.
- **Budget:** long work is sliced through `Async` checkpoints
  (`ctx.after` scheduling, `ctx.budget:extend()`) so HTML parsing, image
  decoding and JS VM execution can yield. The JS layer adds
  explicit caps: scripted DOM pages up to 192 KB (larger scripted pages skip
  JS and rich CSS and stream), scripts up to 192 KB each, 12 scripts / 200 KB
  total per page, 80k compiled instructions, 1M VM steps per script, 400
  timer callbacks and 256 DOM re-renders. Settled scripted pages release their
  DOM/runtime and lazy-module cache so later pages start from the normal heap
  baseline. Timer-driven re-renders serialize the bounded DOM, write a
  temporary HTML file, and re-enter the normal parser synchronously from the
  timer callback. ES modules up to the same script
  limits support static default/named/namespace imports and default/named/
  re-export declarations; async functions use Promise-driven await and the
  raised 256-render cap leaves Acid3 at 41 renders. `fetch`/XHR responses are
  scheduled through the page task queue; Web Storage, cookies, HTTP cache and
  charset decoding share the same `ctx.files` sandbox.
- **Settings:** stored in `settings.cfg` (max 48 KB, read in one bounded call)
  under the app's `ctx.files` directory (`home`, `engine`, `adblock=on|off`,
  `lang=auto|<locale>`, `theme=auto|light|dark`,
  `log=off|error|warn|info|debug|verbose`, `startup=home|last`, optional
  `adblock_url=<http(s) URL>`,
  repeated `adblock_blacklist=<entry>` / `adblock_whitelist=<entry>` lines at
  most 32 entries and 512 bytes each, up to 8
  `custom_engine=<id>\t<name>\t<url-with-{query}-or-%s>` lines, and bounded
  per-host `site=<host> [zoom=<100|125|150>] [desktop=on|mode=text]` lines;
  legacy `desktop=on` entries load as Desktop and `mode=text` loads as Text
  only), loaded on start so
  changes survive a relaunch or cold boot. `startup=last` reopens the newest
  entry from `history.txt` (falling back to the home page when history is
  empty). The omnibar tries the input as an
  `http(s)` URL first and otherwise queries the configured engine (DuckDuckGo
  Lite by default, plus FrogFind, Wikipedia, Bing, Mojeek, Naver, Seznam and
  Yahoo Japan). The log level defaults to `info` to preserve
  the app's previous startup logging; `LOG.set_level` is applied from the saved
  setting during startup.
- **Localization and diagnostics:** locale catalogs live in `data/locale_*.txt`
  and are packed into the `.xtapp` DATA section (XTDT, read through
  `ctx.package:read` on 26121904), keeping ~106 KB of minified code out of the
  code section. An optional
  `locale_<code>.txt` in `ctx.files` (`/AppFiles/inkbrowser/`) overrides
  packaged keys per-key before falling back to the packaged catalog and the
  inline English catalog in `src/i18n_data/en.lua`. Catalogs are selected from
  `ctx.i18n.locale` when the saved language is `auto`; reads are pcall-guarded
  and capped at 32 KB. Settings row icons are loaded from bounded
  `data/icons.tsv` package data (`Icons.MAX_BYTES` 32 KB, 32 icons, 32×32
  glyphs) with an empty-map fallback when unavailable.
  Diagnostics shows the log level, line count, the full log path
  (`ctx.files.path .. '/browser.log'`, `/AppFiles/inkbrowser/browser.log` on
  device), HTTP cache entries/size with tap-to-clear, runtime image count and
  `ctx.perf:info()` draw/frame statistics. It exports the ring buffer to
  `browser.log` in `ctx.files` with an in-app notice plus a pcall-guarded
  `ctx.dialog:toast`, reports export failure, and clears the
  log buffer and file. Flushes verify the resulting file size; exports write a
  temp copy, verify its size, replace the target, and write a visible marker
  line when the ring buffer is empty. Lifecycle markers flush immediately;
  ordinary lines batch up to 16 lines/4 KB, and a failed flush/export retains
  pending text for retry. Image batches flush their debug summary when done.
  Verified on QEMU: Diagnostics rendered the path, cache/images/perf rows,
  export wrote `browser.log`, the in-app notice appeared, clear removed the
  file, and exporting after clear recreated `browser.log` with the empty-log
  marker. **History** uses the same temp-verified write path for
  `/AppFiles/inkbrowser/history.txt` (100 entries / 32 KB cap), and QEMU
  verified the History screen and persisted file across a page visit.
  **Bookmarks** persists `/AppFiles/inkbrowser/bookmarks.txt` with the same
  bounds and temp-verified write path; QEMU verified adding a bookmark on the
  captured portal and rendering it in the Bookmarks screen.
  Settings, Ad blocking, Search engine and diagnostics rows fit 480x800 with
  scrollable panels; Diagnostics sits at the bottom of the main Settings list.
- **Ad blocking:** the bundled fallback rules live in package DATA
  `data/adblock.tsv` (73 host suffixes, 30 path patterns, 26 query keys plus
  `utm_*`, 24 classes, 14 ids and 5 data attributes) and are loaded through
  `Data.read` with an empty fallback when the file is unavailable. Settings can
  download a standard
  Adblock Plus / EasyList / hosts-file list through `NET.get` saved-file mode
  and cache its raw text in `ctx.files` as `adblock.txt` (256 KB cap, 512
  network/host/exception rules and 256 basic cosmetic rules) so later starts
  work offline; temp files are removed on success, failure and cancellation.
  Explicit URL blacklist/whitelist entries (32 each) are applied in-process
  with precedence whitelist/`@@` exception > explicit blacklist > downloaded
  rules > bundled rules. The explicit blacklist filters subresources only,
  never page navigation. Images and external scripts are filtered before
  `ctx.net:request`; forms and ordinary first-party assets are not filtered.
- **Embedded content:** unsupported embeds (`iframe`, `object`, `embed`,
  `video`, `audio`, `canvas`, `math`) are skipped for layout but show a terse
  labelled placeholder; images show alt-text placeholders while loading and an
  unavailable state if fetching or decoding fails.
- **Dark mode:** `theme=auto` follows `ctx.device:display().dark`. Explicit
  `light`/`dark` overrides the host via full-frame inversion and
  `Canvas.proxy`; images are
  drawn with `invert = true` through `Canvas.proxy` so they keep their original
  pixels while chrome/background follow the resolved theme.
