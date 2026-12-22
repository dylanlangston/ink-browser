# Running in the QEMU emulator

Live network testing uses the `x4pro-emu` fork of the Xteink X4 Pro emulator
(`dylanlangston/x4pro-em` branch `x4pro-net`) and a network-patched copy of
your own XTOS Licorice 26121904 flash dump. Never commit flash dumps, card
images or credentials.

```sh
# 1. Build the package
cd /home/dylan/Source/inkbrowser
make package

# 2. Build an SD card image with the app installed in /XTApps/inkbrowser
export PATH="<mtools>/bin:/usr/sbin:/sbin:$PATH"
mkdir -p /tmp/card/XTApps/inkbrowser /tmp/card/AppFiles/inkbrowser
cp dist/inkbrowser.xtapp /tmp/card/XTApps/inkbrowser/app.xtapp
<emu>/tools/mksd.py /tmp/sd-inkbrowser.img --size 64M --src /tmp/card --force

# 3. Patch a scratch copy of the flash with the network agent
export X4EMU_XTENSA_GCC=/path/to/xtensa-esp32s3-elf-gcc
<emu>/tools/netpatch.py images/device/flash.bin -o /tmp/flash-net.bin

# 4. Boot, open drawer -> InkApp -> Ink Browser
cd <emu>
.venv/bin/python tools/x4emu --name inkbrowser run \
  --flash /tmp/flash-net.bin --sd /tmp/sd-inkbrowser.img \
  --net --boot-hold-power --icount shift=2,sleep=off --fast-epd \
  -- -L <emu>/qemu/pc-bios
```

Tap sequence for the emulator (landscape CLI coordinates map to portrait via
`to_gt911`): hamburger `(94, 33)`, InkApp row `(315, 149)`, first card
`(185, 385)`. After that, tap targets can be derived from a rotated-up
screenshot with CLI `(x, y) = (portrait_y, 479 - portrait_x)`.

`x4emu screenshot` returns an 800×480 landscape PNG; rotate it `-90°` (PIL
`rotate(-90, expand=True)`) to read portrait text.

## Waiting for page lifecycle

Tests should synchronize on `browser.log` under `/AppFiles/inkbrowser/` instead
of sleeping for a guessed interval. Set `log=debug` (or `log=info`) in
`settings.cfg`; lifecycle markers are flushed as soon as they are emitted:

- `page: open <url>`
- `page: ready <url> <n> ops|lines` — initial layout is ready
- `page: rerender <n> <lines> lines` — debug-level marker after a JS re-layout
- `page: settled <url> <n> rerenders` — no timers, in-flight requests or
  pending re-layouts remain
- `page: failed <url> <reason>`, `page: stopped <url>`, `page: task error ...`

Poll for the marker for the URL under test before taking a screenshot or
sending the next input. `page: ready` is the first painted layout;
`page: settled` is the quiescent state after asynchronous timers, fetches and
DOM changes. Pages with an endless timer never emit `settled`, so use `ready`
with a bounded timeout for those.

## Real-site screenshots

`tools/qemu_screens.py` drives the packaged app through live sites on the
emulator and saves portrait screenshots under `screenshots/qemu/{mobile,desktop}/`
(with `--sites wikipedia duckduckgo hackernews` and mode filters). Chrome
mobile-emulation reference screenshots (480×800 and 390×844) are kept under
`screenshots/chrome/mobile/` and side-by-side comparisons under
`screenshots/compare/`; these are visual references, while the deterministic
host-stub suite remains the regression gate.

## Live end-to-end browsing flows

`tools/qemu_e2e.py` drives the packaged app through real sites in the network
emulator and synchronizes on `browser.log` lifecycle markers instead of fixed
sleeps. It uses OCR (Tesseract) on portrait screenshots to tap real on-screen
links and writes screenshots, logs and OCR-visible state under
`<work>/output/<flow>/`.

Prerequisites: `make package`, the `x4pro-emu` checkout with a network-patched
Licorice 26121904 flash image, `mtools` in `PATH`/`MTOOLS_DIR` (or `/nix/store`),
and `tesseract`. Override defaults with `--emu`, `--flash`, `--work`, `--name`
or the `X4EMU_ROOT`, `INK_QEMU_FLASH`, `INK_QEMU_E2E_DIR`, `INK_QEMU_NAME`
environment variables.

```sh
python3 tools/qemu_e2e.py all
python3 tools/qemu_e2e.py wikipedia duckduckgo hackernews
```

Flows:

- **wikipedia**: opens the mobile Wikipedia portal, waits for the background
  image batch to finish, taps the English portal link, verifies the article
  renders and scrolls it with the side buttons.
- **duckduckgo**: opens DuckDuckGo Lite search results, waits for the result
  icon image, scrolls, taps the **Next Page >** form submit button to load the
  next results page, then follows the back chevron to restore the first page.
- **hackernews**: opens the front page, scrolls, opens the first story's
  comments thread, scrolls several pages of the long thread, follows a
  **reply** link to the login page and returns, then opens an external story
  link, goes back (including while a slow link is still loading) and checks
  the HN list still renders and scrolls.

The script fails on logged `ERROR` lines or unexpected `page: failed` /
`page: task error` markers. Network-dependent sites can change markup or be
unreachable; the deterministic host-stub suite remains the regression gate.

Verified QEMU runs passed all three flows without logged errors: the
Wikipedia portal loaded 6 images and opened the 356-line English article
(29.7 s guest time from the portal), DuckDuckGo Lite opened the next results
page through its submit button and restored the first page with Back, and
Hacker News opened a 327-line comments thread, reached the reply login form and
returned, then followed an external story link slowly, backed out while it was
still loading, and scrolled the restored list. Diagnostics reported `Draw
71590 us, 130 frames` on the Hacker News run. Each flow also saves its
`browser.log` under `<work>/output/<flow>/`.

## Verified live run

On the Licorice 26121904 emulator with the network agent:

- `https://m.wikipedia.com/` redirected to `https://m.wikipedia.org/` and then
  `https://www.wikipedia.org/`; the portal rendered with its logo, top-ten
  language links, centered layout, search label/field and the host dark theme.
- The new minimal top bar (back/forward chevrons, URL pill with in-pill reload,
  menu dots) rendered on the device.
- The portal's external JavaScript files were downloaded via the saved-file
  path; an unsupported modern bundle syntax error was logged/skipped and the
  page still rendered. The JavaScript subset, DOM bridge, timers, external
  scripts, single-step mode and Acid3 (61/100 in the host harness) are covered
  by the host-stub UI and Lua tests.
- Acid1 fetched from a local HTTP server through slirp's `10.0.2.2` gateway
  renders its 74 rich CSS ops on the firmware (screenshot verified). Acid2
  renders 667 rich ops and the CSS2.1 smiley face on the firmware (scrolled
  screenshot verified). With the raised 256-re-render cap, Acid3 settles after
  41 DOM re-renders at **60/100** with no visible FAIL and no memory errors
  after guarded `ctx.gc:collect()` calls around serialization/re-renders (host
  harness 61/100).
- The page-lifecycle log markers (`page: open`, `page: ready`, `page: progress`,
  `page: settled`) are emitted and flushed to `browser.log`; the QEMU test
  driver polls those markers for synchronization instead of relying on fixed
  sleeps. The current 1,047,920 B package (837,302 B streamed code in 22 files:
  224,443 B entry + 184,025 B lazy JS core + 131,777 B lazy CSS/SVG/rich draw +
  56,331 B lazy codec + 28,749 B lazy UI/QR + 23,791 B lazy packed-bytecode
  cache + 23,290 B lazy JS extras + 22,681 B lazy DOM traversal + 20,076 B lazy
  script host + 19,793 B lazy DOM forms + 19,878 B lazy web APIs + 11,047 B lazy
  image loader/raster cache + 10,522 B lazy DOM selectors + 10,007 B lazy page
  store + 8,803 B lazy DOM events + 8,788 B lazy browser actions + 8,418 B lazy
  DOM document builder + 5,603 B lazy English fallback + 5,295 B lazy downloads
  + 4,519 B lazy adblock store + 3,811 B lazy DOM tables + 3,351 B lazy DOM
  attrs) adds bounded image/CSS/text memory retention fixes, native-format
  image requests, readable-first streaming CSS and scroll preservation across
  loading, and passed the host/package suites and benchmark gates on the same
  firmware.
  The failures from real-device logs were reproduced locally: a single-file
  precursor hit `not enough memory` on the captured 122 KB Wikipedia portal
  after its scripts ran, and a 391 KB desktop Wikipedia capture hit it while
  progressively laying out 1409 lines. Splitting lazy modules and capping
  progressive snapshots (48 lines / 250 ms, max 64 parser callbacks) fixed
  both pages; QEMU now lays out the desktop capture fully (1409 lines, 17
  progress updates) and the live portal (28 lines, 1 rerender) without errors.
  A persisted ETag cache + desktop-site settings reboot also revalidated via
  304 and replayed cleanly on QEMU; cache-replay read failures are unit-tested
  to drop the entry and retry the network instead of surfacing `io_error`.
- Progressive rendering was verified on the firmware with a 242-line local
  page: the first `page: progress` marker flushed before `page: ready`, the
  log recorded throttled progress snapshots (parser callback cap 64 per page,
  browser snapshots every 48 new lines or 250 ms), and the final page settled
  with no errors. Flex, grid and masonry
  layout rendered in the rich CSS path (94 paint ops) with the flex row, grid
  cells and masonry columns visible in the captured screenshot. A module +
  async/await + SVG page ran 2 scripts (353 bytes) without compile/runtime
  errors, painted both a network SVG and a `data:image/svg+xml` image through
  the Lua rasterizer, and showed `MODULE ASYNC 42 42` in the screenshot.
- Side buttons (`x4emu press left` / `press right`) scrolled the 242-line
  progressive page down and back to the top in captured screenshots; the left
  button maps to up and the right button to down on the firmware.
- Toggling **Desktop** in the Mobile / Desktop / Text only display control on
  the firmware reloaded the same progressive page at the 1024px virtual desktop
  viewport (162 lines instead of 242); the top screenshot showed wide clipped
  lines and a horizontal swipe panned to the right half of each line. The
  existing `17-desktop-site.png` and `18-desktop-site-menu.png` screenshots
  show the wide desktop layout; the menu now renders both the display and JS
  toggles as 3-position segmented controls with the active segment outlined.
  Text only mode, the omnibar progress track/fill and segmented toggle hit
  states are covered by the host-stub UI suite rather than a firmware run.
- Diagnostics on QEMU showed the log level, line count, full log path
  `/AppFiles/inkbrowser/browser.log`, HTTP cache count/size, runtime image
  count and live `ctx.perf:info()` draw/frame figures. Tapping Export logs
  wrote `browser.log` and displayed the in-app notice (plus the host toast);
  tapping Clear logs reset the buffer to zero lines and removed the file.
  Exporting after Clear recreated `browser.log` with the empty-log marker line,
  confirming a visible export file even with zero buffered lines.
- History on QEMU recorded `/AppFiles/inkbrowser/history.txt` with the captured
  portal URL and title; Menu → History rendered the History screen with the
  entry and Clear history action, and the entry reopened from the SD file.
- Bookmarks on QEMU recorded `/AppFiles/inkbrowser/bookmarks.txt` with the
  captured portal URL and title via Menu → Add bookmark, and Menu → Bookmarks
  rendered the Bookmarks screen listing the saved page.
- A delayed local server (8 s response) verified the loading animation on
  QEMU: screenshots showed `Loading...` → `Loading..` → `Loading.` cycling and
  then disappearing when the page became ready.
- Hacker News (`https://news.ycombinator.com/`) fetched live and rendered its
  table-based story list, links, points/comments and search form on the device.
  In the windowed-layout stress pass it loaded the live HN front page (117
  lines), reloaded it (117 lines), opened `item?id=50995718` (770 lines),
  scrolled it, reloaded that thread (901 lines) and went back to the 117-line
  list without OOM or task errors; streaming pages spilled past the 120-line window to a temporary layout store and reported no `page: truncated` marker.
  Large scripted pages over 192 KB and pages whose heap reserve does not fit
  the 960 KB budget skip scripts and rich CSS; navigation/settled pages release
  script DOM/runtime and the lazy module cache, and the reload path releases
  the previous document before fetching/parsing. DuckDuckGo Lite rendered
  106-line results and a 148-line Next Page submit flow with selected filter
  labels, reloaded the next page and went back to the 106-line results. Mobile
  captures also verify the Hacker News orange header band via HTML `bgcolor`
  halftone shading with paper backdrop plates behind its text and DuckDuckGo
  `Search`/`Next Page >` controls rendered as rounded buttons (Search beside
  the query field) rather than links. Mobile captures are in
  `screenshots/qemu/mobile/` with Chrome 480x800 comparisons in
  `screenshots/compare/`.
- The windowed-layout QEMU stress pass also covered Wikipedia Mobile (portal
  394 lines, reload 394, link to a 349-line article, reload, scroll,
  back/forward/back), Desktop (portal 391 lines, reload, horizontal pan, link
  to a 650-line article, reload, pan/scroll, back/forward), and Text-only
  (portal 441 lines, reload, 343-line article, reload, scroll, menu Desktop
  and Text mode switches persisted `site=en.wikipedia.org desktop=on` then
  `mode=text`, back to portal). All flows settled with no OOM, task-error,
  `page: failed` or `page: truncated` markers; large stylesheets logged
  expected `net: cache replay failed ... too_large` warnings. On the stress
  pages the 960 KB heap gate skipped scripts and rich CSS (measured baselines
  ~631-820 KB), so lazy scripted/rich/SVG paths remain covered by the
  deterministic host-stub and Lua suites plus the earlier pre-heap-gate QEMU
  probes.
- A final smoke on the prior package wave loaded a local 635-line page through
  the scripted/rich skip path at a ~690 KB heap baseline: no
  `page: truncated` marker, the layout spill `w*.lay` existed while the page
  was open, scrolling changed the visible text, a PNG image loaded through the
  lazy image loader, network SVG rasterized through the scanline renderer and
  reused from the persistent raster cache on the next page (the cache reserve
  now uses the target pixel estimate with a bounded 32 KB safety allowance so
  cache reuse still succeeds near the 960 KB gate), the `Next page link`
  navigated to the next page and the spill file was removed on navigation.
- On the current 1,047,920 B package, local QEMU flows served the cached
  Fredonian Rebellion article (685 lines, 6.4 KB site stylesheet) and
  native-format PNG/JPEG thumbnails: four images loaded on the first pass and
  across three reloads with no WebP requests, no `images: skip heap`, no
  parse/OOM errors and spill cleanup intact. A 2,700-line local page accepted
  side-key scrolls during progressive parsing and kept the scrolled position
  after `page: ready` (OCR showed later markers instead of the top), then
  scrolled back to marker 0.
- Additional QEMU deep-validation flows on the same package rendered a local
  CSS page through the streaming fallback (rich path skipped by the heap gate),
  and a network SVG using simple `<style>` CSS, a linear gradient, bitmap
  `<text>` and `feOffset`, then reloaded it and reused the persistent SVG raster
  cache; no error/memory/page markers were logged. The three live-network
  `tools/qemu_e2e.py` flows also passed on this package wave (Wikipedia
  portal/article, DuckDuckGo Lite results/next/back, Hacker News
  list/thread/reply/login/external/back; one HN run hit a transient host
  `net: failed ... io_error` and passed on rerun). The QEMU boot baseline keeps
  script and rich-CSS execution behind the heap gate, so those lazy paths are
  covered by the host-stub/minified package suites plus the on-device SVG/CSS
  fallback flows.
- The settings file in `/AppFiles/inkbrowser/settings.cfg` was loaded on boot
  to override the home page and search engine; the Settings view showed the
  persisted home page and selected FrogFind engine.
- On Licorice 26121904 (API 2.43) package DATA files are exposed through
  `ctx.package` (`exists`, `size`, `read`, `open_text`; `ctx.data` is absent);
  an API
  probe read `locale_tr.txt` (5139 B) and `banks.tsv` from the packaged data
  section. A build with `lang=tr` in `settings.cfg` rendered `Yükleniyor…` from
  the packaged `data/locale_tr.txt`, and an optional
  `/AppFiles/inkbrowser/locale_tr.txt` override changed `home.settings` and
  `settings.title` to `Ayarlar X` while unoverridden keys came from the
  packaged catalog. The data section held 24 locale catalogs plus `banks.tsv`
  (128,736 B) while the code section dropped to ~346 KB.
- Streamed code sections were verified on the same firmware: a 544,537 B
  two-file package (532 KB second module) and a 560,121 B single-entry bundle
  with the 158,816 B DATA section both launched from InkApp. The larger bundle
  fetched live `https://www.wikipedia.org/`, ran its scripts and laid out the
  portal. This removes the old 512 KB in-RAM code-section packing ceiling; the
  host still streams each code file with a 1 MB limit and keeps the 1 MB heap.
- `https://adblock-tester.com/` loaded on the device (139 lines) and its log
  recorded blocked tracking scripts (for example Google AdSense/GTM, Yandex
  Metrika and Hotjar). Wikipedia, Hacker News and the adblock test site all
  emitted both `page: ready` and `page: settled` markers.
- Old Reddit (`https://old.reddit.com/`) redirected to a login URL
  (`login/?reason=lor2&...`, one line), and Google's current JS-only page did
  not validate as working; the latter also failed transiently with a host
  network error in one run.

The host's `ctx.input:text` keyboard has not been exercised through QEMU yet;
address/form editing and the custom search engine add flow are covered by the
host-stub UI suite. File downloads
(streamed copies, status banner, cancellation and Save page), per-site zoom
(including the `ctx.fonts:size` path), per-site desktop User-Agent switching
and the long-press link QR menu are covered by Lua and host-stub UI tests; the
adblock test site loaded on QEMU, while the Settings toggle itself was
exercised only through the host-stub suite.

## Browser emulator / site

The OPDS Browser project also has an in-browser TypeScript emulator and GitHub
Pages site. Ink Browser has not been ported to that site yet; `tools/harness.py`
is the fast local host-stub target.
