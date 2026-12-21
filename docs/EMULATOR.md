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

## Verified live run

On the Licorice 26121904 emulator with the network agent:

- `https://m.wikipedia.com/` redirected to `https://m.wikipedia.org/` and then
  `https://www.wikipedia.org/`; the portal rendered with its logo, top-ten
  language links, centered layout, search label/field and the host dark theme.
- The new minimal top bar (back/forward chevrons, URL pill with in-pill reload,
  menu dots) rendered on the device.
- The portal's external JavaScript files were downloaded via the saved-file
  path; modern bundle syntax failed to compile and was logged/skipped, and the
  page still rendered. The JavaScript subset, DOM bridge, timers, external
  scripts, single-step mode and Acid3 (60/100 in the host harness) are covered
  by the host-stub UI and Lua tests.
- Acid3 fetched from a local HTTP server through slirp's `10.0.2.2` gateway
  runs on the device firmware and settled at **43/100** with no visible FAIL.
  The timer-driven re-render race during initial layout was found and fixed on
  this run; `setTimeout` timers and DOM re-renders were also verified with a
  small local timer page.
- Hacker News (`https://news.ycombinator.com/`) fetched live and rendered its
  table-based story list, links, points/comments and search form on the device.
- The settings file in `/AppFiles/inkbrowser/settings.cfg` was loaded on boot
  to override the home page and search engine; the Settings view showed the
  persisted home page and selected FrogFind engine.
- On Licorice 26121904 (API 2.43) `ctx.data` is nil and package DATA files are
  exposed through `ctx.package` (`exists`, `size`, `read`, `open_text`); an API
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
- Google's current pages are JS-only (or an unsupported-browser page for old
  user agents) and old Reddit returned HTTP 403 from this network, so neither
  was validated as working.

The host's `ctx.input:text` keyboard has not been exercised through QEMU yet;
address/form editing is covered by the host-stub UI suite. The built-in
ad/tracker blocker and its Settings toggle, and file downloads (streamed
copies, status banner, cancellation and Save page), have been verified in the
Lua and host-stub suites but not separately on the QEMU firmware. Per-site
zoom (including the `ctx.fonts:size` path), per-site desktop User-Agent
switching, and the long-press link QR menu are also covered by Lua and
host-stub UI tests only, not yet verified on the QEMU firmware. Acid1 and Acid2
are rendered by the rich CSS layout path and verified in the Lua geometry/paint
tests, host-stub UI tests and `screenshots/14-acid1.png` /
`screenshots/17-acid2.png`; neither has been separately checked on the QEMU
firmware.

## Browser emulator / site

The OPDS Browser project also has an in-browser TypeScript emulator and GitHub
Pages site. Ink Browser has not been ported to that site yet; `tools/harness.py`
is the fast local host-stub target.
