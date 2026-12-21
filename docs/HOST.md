# Host limits

Known InkApp host constraints (verified from the official API docs and the
XTOS Licorice emulator, carried over from the OPDS Browser project):

- **Heap is about 1 MB.** Keep raw HTML out of memory: write responses to a
  saved file and stream-parse it. Layout stores only compact positioned lines.
- **No `io`, `os`, `package`, `load`, `loadstring` or `collectgarbage`.** The
  host runs Lua 5.5 with `ctx.gc:collect()` if GC is ever needed.
- **`ctx.files` is rooted at `/AppFiles/<app_id>`** (`/AppFiles/inkbrowser`).
  `ctx.storage` is the package data directory (`/XTApps/inkbrowser/files`).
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
  redirect host with `opts.user_agent_for`. Per-site **Desktop site** uses
  `Net.DESKTOP_USER_AGENT` for the host's page, image, script and download
  requests.
- **One network request at a time.** `ctx.net:request` returns `job, err`;
  while another request is in flight or aborting it returns `nil, 'busy'`.
  Response tables carry `ok`, `err` (`timeout`, `io_error`, `limit_exceeded`,
  …) and `saved`. Kept response bodies cap at 131072 bytes; saved files can be
  up to 8 MB. Pages are fetched without gzip, so a Wikipedia article is ~420 KB
  and must use saved-file mode.
- **Redirects are returned as responses** (`3xx` with `Location`), not followed
  by the host. `Net.get` follows up to 8 hops and reports the final URL for
  relative-link resolution.
- **Runtime images:** at most 8 images (524288 bytes total) per session.
  Ink Browser releases all page images on every navigation and caps itself at
  6 loaded images per page.
- **Native image decoding** handles small JPEG/PNG/BMP (the app only hands it
  files up to 128 KB). GIF and WebP are decoded by the bundled Lua codecs to
  BMP/PNG and then decoded natively; lossless WebP (VP8L) is not supported.
- **Fonts:** `ctx.fonts.small/medium/large` have `measure(text)` and
  `line_height`. Layout measures words during parsing inside sliced async
  tasks; drawing is synchronous. Per-site zoom builds scaled font sizes through
  `ctx.fonts:size(px)` when available (the host stub provides it) and otherwise
  falls back to mapping the built-in font roles; the `size` factory has not been
  verified on device.
- **Watchdog/budget:** long work is sliced through `Async` checkpoints
  (`ctx.after` scheduling, `ctx.budget:extend()`, longtask feed/stop) so HTML
  parsing, image decoding and JS VM execution can yield. The JS layer adds
  explicit caps: DOM pages up to 256 KB, scripts up to 192 KB each, 12 scripts /
  200 KB total per page, 80k compiled instructions, 1M VM steps per script, 400
  timer callbacks and 20 DOM re-renders. Timer-driven re-renders serialize the
  bounded DOM, write a temporary HTML file, and re-enter the normal parser
  synchronously from the timer callback.
- **Settings:** stored in `settings.cfg` under the app's `ctx.files`
  directory (`home`, `engine`, `adblock=on|off`, `lang=auto|<locale>`,
  `theme=auto|light|dark`, `log=off|error|warn|info|debug|verbose`, and bounded
  per-host `site=<host> zoom=<100|125|150> desktop=on` lines), loaded on start
  so changes survive a relaunch or cold boot. The omnibar tries the input as an
  `http(s)` URL first and otherwise queries the configured engine (DuckDuckGo
  Lite, FrogFind or Wikipedia). The log level defaults to `info` to preserve
  the app's previous startup logging; `LOG.set_level` is applied from the saved
  setting during startup.
- **Localization and diagnostics:** locale catalogs live in `src/i18n_data/`
  and are selected from `ctx.i18n.locale` when the saved language is `auto`.
  Diagnostics can export the ring buffer to `browser.log` in `ctx.files` and
  calls `ctx.dialog:toast` (pcall-guarded) for export feedback when the host
  provides it; on-device toast behavior has not been verified. Settings and
  diagnostics rows fit 480x800 with a scrollable settings panel.
- **Ad blocking:** bundled static rule tables (bounded host suffixes, path and
  query patterns, and ad class/id/attribute names) are matched in-process
  with no downloads or caches. Images and external scripts are filtered
  before `ctx.net:request`; page loads, redirects, forms and ordinary
  first-party assets are not filtered.
- **Embedded content:** unsupported embeds (`iframe`, `object`, `embed`,
  `video`, `audio`, `canvas`, `math`) are skipped for layout but show a terse
  labelled placeholder; images show alt-text placeholders while loading and an
  unavailable state if fetching or decoding fails.
- **Dark mode:** `theme=auto` follows `ctx.device:display().dark` (with
  `ctx.screen.dark` / `ctx.display.dark` fallbacks). Explicit `light`/`dark`
  overrides the host via full-frame inversion and `Canvas.proxy`; images are
  drawn with `invert = true` through `Canvas.proxy` so they keep their original
  pixels while chrome/background follow the resolved theme.
