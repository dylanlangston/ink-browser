# Ink Browser

A small, text-first web browser for the Xteink X4 Pro e-reader, written in Lua
for the InkApp host. It is inspired by Lynx: pages are reflowed as readable
text with links, lightweight CSS and a few illustrations, and every part runs
inside the 1 MB InkApp heap.

The baseline target is `https://m.wikipedia.com/` (which redirects to the
Wikipedia portal) and Wikipedia article pages.

| Portal | Article | Search |
|---|---|---|
| <img src="screenshots/01-portal.png" width="160" alt="Wikipedia portal in Ink Browser"> | <img src="screenshots/02-article.png" width="160" alt="Web browser article"> | <img src="screenshots/04-search.png" width="160" alt="Search results"> |

<img src="screenshots/flows/00-demo.gif" width="320" alt="A tour: open the portal, follow a link, search, read and switch to dark mode">

Screenshots and GIFs are generated from real captured Wikipedia portal, search,
mobile article and desktop Monobook-skin pages plus the original Wikimedia logo
and Safari/Chromium images in `fixtures/wikipedia-*` (the smaller synthetic
fixtures remain for deterministic unit/UI edge-case tests).

## More screens

|  |  |  |
|---|---|---|
| <img src="screenshots/03-article-history.png" width="160" alt="Article features and links"><br>Long articles | <img src="screenshots/05-dark-mode.png" width="160" alt="Dark mode"><br>Dark mode | <img src="screenshots/06-acid3.png" width="160" alt="Acid3 test page running in Ink Browser"><br>Acid3 |
| <img src="screenshots/07-javascript.png" width="160" alt="A scripted page changed by inline and external JavaScript"><br>Scripted page | <img src="screenshots/08-menu.png" width="160" alt="Open browser menu with Home, Reload and JS modes"><br>Menu | <img src="screenshots/09-menu-step-js-on.png" width="160" alt="Menu with JS step enabled"><br>JS step enabled |
| <img src="screenshots/10-js-step.png" width="160" alt="JavaScript single-step overlay"><br>JS stepping | <img src="screenshots/11-hackernews.png" width="160" alt="Hacker News front page"><br>Hacker News | <img src="screenshots/12-duckduckgo.png" width="160" alt="DuckDuckGo Lite search results"><br>DuckDuckGo Lite |
| <img src="screenshots/13-settings.png" width="160" alt="Settings view with home page, adblock, theme, language and diagnostics"><br>Settings | <img src="screenshots/14-settings-engines.png" width="160" alt="Search engine submenu in Settings"><br>Search engine | <img src="screenshots/15-diagnostics.png" width="160" alt="Diagnostics view with log level, log path, HTTP cache, runtime images and performance rows"><br>Diagnostics |
| <img src="screenshots/16-settings-fr-dark.png" width="160" alt="French localized settings in the dark theme override"><br>Localized + dark override | <img src="screenshots/17-desktop-site.png" width="160" alt="Wikipedia desktop Monobook skin loaded at the wide desktop viewport in Desktop mode"><br>Desktop mode | <img src="screenshots/18-desktop-site-menu.png" width="160" alt="Menu showing Desktop mode enabled"><br>Desktop mode enabled |
| <img src="screenshots/14-acid1.png" width="160" alt="Acid1 CSS1 box, float and clear test rendered in monochrome"><br>Acid1 CSS1 test | <img src="screenshots/17-acid2.png" width="160" alt="Acid2 CSS2.1 smiley face test rendered in monochrome with Hello World text"><br>Acid2 CSS2.1 test | |

| Browse and read | Search |
|---|---|
| <img src="screenshots/flows/01-browse-and-read.gif" width="180" alt="Open the portal, follow a link, page through an article and go back"> | <img src="screenshots/flows/02-search.gif" width="180" alt="Search from the portal and open a result"> |

## What works

- **Real HTTP/HTTPS over the host network API**: redirects, saved-page
  streaming for pages larger than the 128 KB in-memory response cap (up to
  8 MB), cancellation, persistent HTTP cache with ETag/Last-Modified
  revalidation and `Cache-Control: max-age` freshness reuse (32 entries up to
  8 MB each / 32 MB total, with large bodies streamed from the card), cookies,
  and response charset decoding (`UTF-8`, header and `<meta>` charset
  sniffing).
- **A streaming HTML reader**: tags become a bounded, positioned line layout as
  they are tokenized. `<main>` is preferred when a page has one, with a
  full-body fallback. Long reads publish throttled partial layouts as
  `page: progress` debug markers, so the first lines paint before the full
  page has finished parsing. HTML `bgcolor` and CSS background colors shade
  headers/rows using contrast-aware halftone runs, with paper/ink backdrop
  plates behind text on halftone so glyphs stay legible, and submit inputs or
  `<button>` controls render as rounded buttons beside fields instead of
  underlined links. Pages with inline scripts use a bounded DOM bridge and
  serialize back to the same layout path (pages over 192 KB skip scripts and
  rich CSS so very large scripted pages still stream inside the heap);
  script and rich-layout failures release their page buffers and fall back to
  streaming layout instead of failing the page. On low-memory hosts the heap
  budget also skips scripts/rich CSS before loading lazy modules. Streaming
  layouts keep a bounded window (240 lines plus overscan), spill older/newer
  lines to a checkpointed temporary layout file and reload windows on scroll
  (with async next-window prefetch), so long articles scroll to EOF without a
  whole-page line cap; spill files are deleted on navigation/cancel/leave and
  a spill write failure retries in memory. Rich-layout complexity caps fall
  back to complete streaming text instead of truncating. Reloading clears the
  previous document before fetching and parsing so the old layout is not held
  alongside the new one.
- **A JavaScript subset and DOM**: a fast Lua bytecode compiler and resumable
  VM supports closures, prototypes, arrays, objects, strings, JSON, classes and
  inheritance, arrow functions, `let`/`const`, template literals, spread/rest,
  destructuring, `Map`/`Set`, `Promise` microtasks, RegExp construction and
  captures, optional chaining, nullish coalescing, errors, `try`/`catch` and a
  broad bounded DOM API (selectors, attributes, events, forms, tables,
  traversal/`Range`, `classList`, `dataset`, `StorageEvent`, canvas 2D context
  and video element methods), `async`/`await` in async functions and an ES
  module subset (`<script type="module">`, static default/named/namespace
  imports and default/named/re-export declarations with dependency loading
  from the page or saved files). Inline scripts and same-page external
  `<script src>` files are downloaded and run in order, with timers, event
  listeners, `fetch`/`XMLHttpRequest` and `document.write`; DOM changes
  re-render the page. Script size, instruction, timer and 256 re-render caps
  keep runaway scripts inside the heap and time budgets; heavy JS/DOM/web
  APIs, browser actions, downloads and image codecs live in on-demand lazy
  modules so non-scripted pages do not load them. Because the device `require`
  caches modules permanently, a heap budget (`ctx.gc:count()`, 960 KB) skips
  script/rich decoding and large images before loading those modules on
  constrained hosts and falls back to streaming text. The script-page
  DOM/runtime is released on navigation and settlement, and cached lazy
  modules republish their shared DOM/value keys so later lazy Web APIs keep
  working across pages.
- **CSS1/CSS2 layout for Acid1 and Acid2**: pages up to 512 KB whose
  `<style>` block (or `float`/`position` inline style) uses CSS box layout
  switch to a rich renderer: selectors (tag/class/id/attribute presence and
  values, descendant/child/adjacent/general-sibling, `:before`/`:after`),
  cascade/specificity/`!important`, shorthand expansion, `px`/`em`/`%`/
  absolute units, and CSS error recovery. The content-box model covers
  margins/padding/borders/backgrounds, fixed and percentage sizes, min/max
  overrides, auto and negative margins, margin collapsing, left/right floats
  with wrapping and BFC containment, `clear`, `display: table/row/cell` with
  anonymous cell wrapping, `position: relative/absolute/fixed` containing
  blocks, z-index painting order, border triangles from zero-content borders,
  data-URI PNG backgrounds and inline images/objects, `overflow: hidden`,
  `text-align`, `line-height`, `vertical-align`, `white-space`, links and
  monochrome radio controls. Both Acid1 (`http://acid1.acidtests.org/`) and
  Acid2 (`http://acid2.acidtests.org/`) render through this path, with the
  Acid2 smiley face verified by geometry/paint assertions and the UI scroll
  test (see [screenshots/14-acid1.png](screenshots/14-acid1.png) and
  [screenshots/17-acid2.png](screenshots/17-acid2.png)). Normal, large and
  scripted pages keep the fast streaming text renderer, whose CSS path now
  uses the same selector engine (tag/class/id, attribute and combinator
  selectors) and supports a bounded subset of layout/styling declarations
  (`display`, `visibility`, `font-size`, `text-align`, `white-space`,
  validated `color`, `text-decoration`). Linked stylesheets are fetched for
  pages up to 512 KB (up to 4 sheets, 128 KB each, 256 KB total) and applied
  in document order with viewport width/height/orientation/device-pixel-ratio
  media-query matching in both renderers; streaming layout also applies
  `display: block`, relative `pt`/`%` font sizes and selected `<option>`
  labels. The rich renderer also maps CSS colours by sRGB linear luminance and
  WCAG contrast (snapping 4-bit palette colours to 16-level halftone densities
  and lifting/darkening text backgrounds toward 4.5:1 contrast) and paints
  `border-radius` backgrounds, halftone corners and rounded outlines where
  the host radius supports it. The Acid2 appendix stylesheet continues to use
  an inline `data:text/css` URI.
- **Flex, grid and masonry layout**: the rich CSS renderer supports
  `display: flex`/`inline-flex` (row/column and reverse directions, wrap,
  `flex`/grow/shrink/basis, `order`, `gap`, justify/align items/content/self),
  `display: grid`/`inline-grid` (`fr`, fixed and auto tracks, `minmax()`,
  `repeat()`, explicit row/column placement and spans, auto rows and gaps) and
  `display: masonry` / masonry track templates (balanced placement into the
  shortest column). Track counts, placements and item counts are bounded and
  unsupported values fall back to normal block flow.
- **Web platform state**: origin-scoped `localStorage`/`sessionStorage` with
  persistence and `StorageEvent` notifications, `document.cookie` parsing and
  request headers, async `fetch`/`XMLHttpRequest` over the host network API,
  HTTP cache revalidation/freshness, and charset-aware response decoding.
- **Navigation**: one minimal top bar with back/forward chevrons, a rounded
  URL pill with an in-pill stop/reload control, and a menu with
  Home, History, Bookmarks, Add bookmark, Reload, Save page, Zoom, a segmented
  **Mobile / Desktop / Text only** display control, Share, Settings and a
  segmented **JS on / JS step / JS off** control, each with a menu icon; the
  active segment is shaded and outlined so the current mode is obvious, and
  the menu stays usable while single-stepping. Share opens an on-screen alert
  with the current URL and a scannable QR code. The address bar is an omnibar:
  it opens a valid URL directly and falls back to the configured search engine
  for ordinary words. Tap links to follow them, drag or swipe to scroll
  (horizontally too on desktop pages), use the side buttons to page up/down
  (left/up scrolls up, right/down scrolls down, including scrollable Settings
  submenus), and use the host's back key or chevron for history. While loading,
  the omnibar shows a progress track with a thickening fill that advances with
  network, stylesheet, script and parser stages and creeps toward 90% until
  ready; the loading screen animates its ellipsis (`Loading.` / `Loading..` /
  `Loading...`) and partial snapshots show a pulsing three-dot pill until the
  page is ready, fails or stops.
- **Persistent history**: **Menu → History** opens a scrollable screen of
  recently visited pages, newest first, with a **Clear history** action and
  tap-to-reopen entries. History is saved on the SD card in
  `/AppFiles/inkbrowser/history.txt` (up to 100 entries / 32 KB, percent-escaped
  URL and title fields); duplicate URLs move back to the top and the file is
  reloaded on the next launch.
- **Bookmarks**: **Menu → Add bookmark** saves the current page URL and title
  to `/AppFiles/inkbrowser/bookmarks.txt` (100-entry / 32 KB cap, newest first,
  duplicate URLs rejected) with **Bookmark added**, **Already bookmarked** or
  **No page to bookmark** feedback. **Menu → Bookmarks** opens a scrollable
  screen where entries reopen on tap and each row has a **Remove** button to
  delete that bookmark individually; bookmarks are reloaded from the SD card
  on launch.
- **Per-site zoom and display mode**: the menu's **Zoom** item cycles the
  current host through 100% / 125% / 150%, reflows the page, and remembers the
  choice for that host. The display control chooses **Mobile** (480px reflow),
  **Desktop** (desktop User-Agent and 1024px virtual desktop viewport:
  streaming text wraps at desktop width, rich CSS content can extend to 2048px
  without shrink-to-fit scaling, and drag/swipe pans horizontally and
  vertically), or **Text only** (a performance mode that reloads the host with
  images, scripts, linked stylesheets, CSS formatting and rich layout disabled
  while keeping headings, paragraphs, links, lists and forms). Preferences are
  restored on later visits and stored per host in `settings.cfg` as `zoom=...`
  with `desktop=on` for Desktop or `mode=text` for Text only; legacy
  `desktop=on` entries still load as Desktop.
- **Link actions**: long-pressing a link opens a small Link menu without
  following it; **Share link as QR** opens the same alert/QR flow for that link
  URL instead of the current page. Cancel, back or tapping outside closes the
  menu; normal link taps and scrolling are unchanged.
- **Configurable ad/tracker blocking**: a bounded fallback set stored in the
  package DATA file `data/adblock.tsv` (73 host suffixes, 30 path patterns, 26
  query keys plus `utm_*`, 24 classes, 14 ids and 5 data attributes) blocks
  common ad/tracker hosts, paths, query parameters and elements before images
  or external scripts are fetched. The
  Wikimedia/Wikipedia image `utm_*` exemption is preserved. Settings adds a
  remote **Blocklist URL** that downloads standard Adblock Plus / EasyList or
  hosts-file text through the saved-file network path and caches it in
  `adblock.txt` for offline starts (256 KB cap; at most 512
  network/host/exception rules and 256 basic `##.class` / `###id` cosmetic
  rules). Comments (`!`/`#`), `[Adblock Plus …]` headers, `||domain^`,
  `@@||domain^` exceptions, `|url`, `/path/`, simple `*` wildcards, plain
  domains and `0.0.0.0 domain` hosts lines are parsed; unsupported `$` options
  and domain-scoped cosmetic selectors are skipped. Settings also stores
  explicit comma- or newline-separated **URL blacklist** and **URL whitelist**
  entries (up to 32 each, 512 characters each). A bare host matches that host
  and its subdomains, a URL ending in `*` matches a URL prefix, and other URLs
  match exactly (lowercase, fragment ignored). Whitelist and downloaded `@@`
  exceptions override the blacklist, downloaded rules and bundled rules;
  downloaded rules override bundled rules. The explicit blacklist filters
  subresources only, never page navigation, and same-host exemptions for
  listed hosts remain. Settings shows loaded rule counts/status and provides
  update and clear actions; **Adblock** stays on by default.
- **File downloads**: links with a `download` attribute and navigation or
  form responses with `Content-Disposition: attachment` or a non-renderable
  binary type (PDF, ZIP, octet-stream, images, audio/video, etc.) are saved in
  the app files directory instead of showing an error. Filenames are taken from
  Content-Disposition, the `download` attribute or the URL and sanitized; copies
  stream in 32 KB chunks up to 8 MB, temp files are cleaned up, and a status
  banner reports progress, success, failure or cancellation. The menu's
  **Save page** action re-fetches the current page URL as HTML.
- **Settings**: a scrollable panel with a fixed **Done** footer keeps the home
  page, **Theme**, **Language**, **Search engine** submenu (DuckDuckGo Lite by
  default, plus FrogFind, Wikipedia, Bing, Mojeek, Naver, Seznam and
  Yahoo Japan), **Ad blocking** submenu, **On startup** (Home page or Last
  page; the last successfully opened history entry is restored, falling back
  to Home page when history is empty) and **Diagnostics** at the bottom of
  the list on the 480x800 screen. The Search engine submenu also has an
  **Add custom engine** flow (name, then an http(s) search URL containing
  `{query}` or `%s`, e.g. `https://search.example/?q={query}`), shows custom
  engines at the top, auto-selects the new engine, and offers **Clear custom
  engines** (up to 8 custom engines, stored as `custom_engine=` lines in
  `settings.cfg`). The Ad blocking submenu holds the **Adblock**
  toggle, **Blocklist URL**, **Filter list** status/update, **Clear filter
  list**, **URL blacklist** and **URL whitelist** fields; each Settings and
  Ad blocking row has a monochrome icon loaded from the package DATA file
  `data/icons.tsv`. Settings, including the blocklist URL, explicit lists,
  per-host zoom and display-mode preferences, are saved in
  `/AppFiles/inkbrowser/settings.cfg` and restored on the next launch; the
  downloaded filter cache lives in `adblock.txt`.
- **Localization and RTL**: all interface text comes from 24 locale catalogs
  shipped in the package DATA section (`data/locale_*.txt`, read via
  `ctx.package`) with per-key `ctx.files` overrides
  and an inline English fallback (interpolation, automatic locale from
  `ctx.i18n.locale` or an explicit **Language** setting).
  Arabic mirrors the menu, settings, diagnostics, center and notice layouts;
  changing the language rebuilds the active catalog and RTL state immediately.
- **Theme**: **Theme** cycles auto → light → dark (`auto` follows the host's
  light/dark display setting). Explicit light/dark overrides the host with the
  same canvas inversion used by OPDS Browser while images keep their original
  pixels. The choice is saved as `theme` in `settings.cfg`.
- **Diagnostics**: Settings → **Diagnostics** shows the current log level,
  line count, full log path (`/AppFiles/inkbrowser/browser.log`), HTTP cache
  entries/size (tap to clear), runtime image count, and host `ctx.perf:info()`
  draw/frame statistics. It cycles the log level
  (`off`/`error`/`warn`/`info`/`debug`/`verbose`, default `info`), exports the
  in-memory log to browser.log with an in-app notice and guard-host toast,
  reports export failure, and clears the log buffer and file. Export and
  ordinary flushes verify the written size, use a temp copy before replacing
  the log, and an empty export writes a visible marker line rather than
  silently producing no file. Lifecycle markers flush immediately; ordinary
  lines batch up to 16 lines/4 KB, and a failed flush keeps its pending text
  for retry.
- **Images and unsupported content**: images show a bordered placeholder with
  their alt text while loading (and an unavailable state if decoding or fetching
  fails). Data-URI images decode through the native image decoder without a
  network request. Unsupported markup embeds such as `iframe`, `object`,
  `embed`, `video`, `audio` and `canvas` render a labelled placeholder instead
  of silently vanishing; scripts still get bounded DOM canvas/video APIs.
- **Lightweight forms**: text/search inputs and `<textarea>` fields submit GET
  or POST forms with hidden fields and selected `<select>` defaults — enough
  for the Wikipedia portal search and simple HTML search engines. Real
  captured sites Hacker News and DuckDuckGo Lite are covered by UI tests and
  screenshots; Google's current JS-only SERP is not supported, and old Reddit
  returned HTTP 403 from this network.
- **Images**: JPEG/PNG/BMP through the host decoder up to 512 KB input,
  decoded at the layout box size (capped at 480 px); GIF/WebP via the Lua
  codecs. SVG images from network URLs or `data:image/svg+xml` are rasterized
  by a bounded Lua painter supporting basic shapes, paths, transforms,
  `fill`/`stroke`, opacity and viewBox scaling, linear/radial gradients
  (objectBoundingBox), simple `<style>` tag/class/id rules
  plus inline style, bitmap text (uppercase 3x5 glyphs, `font-size`,
  `text-anchor`, fill/gradient) and `feOffset` filters before native/BMP
  decoding. Other SVG filters, external resources, gradient `href` inheritance
  and full CSS selectors are not painted, and shape/point caps truncate
  oversized SVGs. Images are loaded in the background, capped per page and
  released on navigation to stay inside the host's 8-image limit.
- **E-ink friendly**: follows the host light/dark display setting by default
  with optional theme override, uses large touch targets and keeps work sliced
  so the event loop can run. Matching OPDS Browser conventions, the top bar and
  content placeholders use halftone patterns,
  regular controls use 2 px outlines with 3 px active/primary emphasis, and
  long-pressing a clipped URL scrolls it across the omnibar.

## Not in this baseline

- **JavaScript is a practical subset, not a complete browser engine.** It
  supports the modern syntax and DOM/Web APIs listed above, including
  `async`/`await` inside async functions and a static ES module subset
  (`<script type="module">`, imports/exports and dependency loading).
  Dynamic `import()` and top-level `await` are rejected, and some newer syntax
  still fails to compile (scripts are skipped and logged). SVG images are
  rasterized, but inline `<svg>` DOM nodes and canvas remain namespace/context
  APIs rather than live painted elements; external scripts are limited to
  192 KB each / 12 scripts / 200 KB total per page; DOM re-renders are capped
  at 256.
- **Acid3 runs** with the built-in suite and currently scores **61/100** in the
  host test harness and **60/100** on the XTOS 26121904 firmware under QEMU
  with the 256-re-render cap (41 re-renders; the screenshot in
  [screenshots/06-acid3.png](screenshots/06-acid3.png) is refreshed by the
  screenshot pipeline). It needs the remaining DOM/CSSOM/SVG/RegExp and layout
  features above to go higher; the score is shown honestly rather than hidden.
- **Rich CSS layout is a focused CSS1/CSS2.1 engine, not a full browser.**
  Linked stylesheets are fetched for pages up to 512 KB (up to 4 sheets,
  128 KB each / 256 KB total) with a bounded media-query subset; backgrounds
  are decoded from PNG data URIs, with repeated/transparent tiles approximated
  as monochrome fills/patterns and no external background downloads; table
  layout covers the row/cell/anonymous-cell cases used by Acid2 rather than
  full spanning and column-width algorithms; inline replaced objects support
  PNG data URIs. Flex, grid and masonry are bounded subsets (see above); there
  is no multi-column engine or full vertical-align/line-box model.
- **Rich CSS layout is monochrome and fit-to-width**: CSS colour is mapped by
  sRGB linear luminance / WCAG contrast to 1-bit paper, ink or ordered-dither
  patterns, with 4-bit palette colours snapped to 16 density levels and
  text-bearing backgrounds adjusted toward 4.5:1 contrast; CSS text colour is
  only paper/ink/default ink (no gray or hue). Text runs are split by
  script/emoji/symbol and select host fonts through `ctx.fonts:size(px, sample)`
  (a stock-configured SD TTF/OTF is used when it covers the run, otherwise the
  built-in `small`/`medium`/`large` role); CSS font-weight,
  font-style and font-family have no host selector and share the selected
  face. Visible text line boxes are floored to the selected host font's
  `line_height` while exact CSS line-height drives empty/generated boxes. When fixed CSS content is wider than the
  480 px screen (Acid1's body is 520 px with margins), the whole document is
  uniformly scaled down to fit and text wraps using the scaled width. Acid2's
  yellow/red/green palette becomes light/dark/green-density dither patterns so
  the face stays legible on 1-bit e-ink screens. Pixel-exact browser chrome,
  font rasterization, reference 531x501 scaling and native form widgets are not
  attempted; see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#rich-css-layout).
- The **JS on / JS step / JS off** segmented control switches modes in real
  time: normal JS, single-step (pauses before each bytecode instruction and
  advances one per page tap, while the top bar and menu remain usable), and
  **JS off** (skips inline and external scripts). Crossing the JS-off boundary
  reloads the current page so the mode takes effect immediately. Single-step is
  meant for debugging small pages.
- No cookie/auth management UI yet (cookies and persisted Web Storage work in
  page scripts; the network layer supports basic auth headers).
- **Ad blocking is a bounded filter engine, not a full EasyList
  implementation.** It filters images and external scripts (not `fetch`/XHR
  subresources), parses basic global cosmetic class/id rules and bundled data
  attributes rather than a CSS selector engine, skips `$` options, regex
  filters and domain-scoped cosmetic rules, does not auto-update on a schedule,
  and caps downloaded lists at 256 KB, 512 network rules and 256 cosmetic rules
  to stay inside the heap.
- Downloads, history and bookmarks stay in the app file sandbox
  (`/AppFiles/inkbrowser`), with no public Downloads folder or progress bar;
  Save page re-fetches the URL rather than saving script-mutated DOM state.
- No tabbed browsing; back/forward history stores URLs and scroll positions and
  refetches a page when going back, while the persistent History screen stores
  URL and title only.

## Install

1. Build or download [`dist/inkbrowser.xtapp`](dist/inkbrowser.xtapp).
2. Copy it to the card root, open **All Files** with the **All** filter, tap the
   package and choose **Install**.
3. Open the side drawer → **InkApp** and tap **Ink Browser**.

## Development

```sh
make setup     # pinned StyLua, Selene, Lua 5.5/32-bit, Python test deps
make check     # format, lint, Lua unit tests on three number models, UI tests
make package   # dist/inkbrowser.xtapp
make shots     # refresh screenshots/ from the demo fixtures
make flows     # refresh animated GIF tours in screenshots/flows/
make compliance # run the pinned HTML/CSS/JS feature scorecard (96/96 baseline)
make bench     # packed bytecode, page-heap/multi-page gate and execution benchmarks
make audit-engines # live-audit every bundled search engine
```

The UI tests drive the app through [tools/harness.py](tools/harness.py), a
host-stub sandbox that mimics the InkApp API. For live testing, see
[docs/EMULATOR.md](docs/EMULATOR.md) — the project boots the real XTOS Licorice
firmware under QEMU with the network agent from the `x4pro-emu` fork.

The current compliance baseline is tracked in [docs/COMPLIANCE.md](docs/COMPLIANCE.md)
(96/96 WPT-style smoke checks). Code layout and limits are described in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
and [docs/HOST.md](docs/HOST.md). Style rules follow [docs/STYLE.md](docs/STYLE.md).
`fixtures/acid1.html` is the W3C CSS1 test5526c document captured from
`http://acid1.acidtests.org/` and `fixtures/acid2.html` is the Acid2 test
document captured from `http://acid2.acidtests.org/` for the automated layout
tests.

## License

MIT. The Lua image codecs and async/storage toolkit are carried over from the
OPDS Browser project; vendored packaging code keeps its own license in
`tools/vendor/LICENSE-xtpack`. The refresh icon geometry comes from MIT-licensed
Feather Icons; see [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
