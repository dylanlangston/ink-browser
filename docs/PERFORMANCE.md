# Performance review: Ink Browser / InkApps on XTOS Licorice 26121904 (API 2.43)

Research pass on the XTOS Licorice 26121904 firmware (flash dump patched for networking by
`tools/netpatch.py`) and Ink Browser at revision `cd91431` (bundle: 627,592-byte minified
`build/index.min.lua`). Measurements are emulator guest milliseconds with
`x4emu run --icount shift=2,sleep=off --fast-epd --net` on a local HTTP server through slirp
(`10.0.2.2`). Guest ms follows instruction count under `icount`; host wall time is not reported
as a performance number. All probes and prototypes are in `/tmp/opencode/perf-lab`; the optimized
VM prototype is committed alongside this report in `docs/perf/`.

## Implementation status (post-report)

The first three performance targets have been implemented after this research
pass: the batched range-dispatched JS VM and byte scanning lexer are in
`src/js/vm.lua` and `src/js/lexer.lua`, and native images now decode at the
layout box size with a 512 KB input cap (`src/images.lua`). In QEMU on the same
firmware, Acid3 `page: ready` guest time dropped from 23.4 s to 18.3 s and
`page: settled` dropped from 30.4 s to 24.9 s after those changes. Additional
web-platform streams landed alongside them (HTTP `max-age` freshness, complex
CSS selectors/computed styles, data-URI images, canvas/video DOM APIs), moving
the pinned compliance suite to 96/96. Lazy code-splitting, native QR/JSON
bridges and layer caching remain future work from the prioritized list.

## Executive summary

| # | Opportunity | Verified effect | Effort | Risk |
|---|---|---|---|---|
| 1 | Rewrite the Lua-hosted JS VM dispatch/state loop (no `pcall` per opcode, no per-op closure, range-dispatched numeric opcodes, hot-op fast paths) | **3.4–3.8x** faster execution on arithmetic/string loops, **2.3–2.5x** on recursive calls; prototype passes all four benchmark programs | Medium | Medium: error/unwind semantics and JS edge cases need the full `test_js.lua` suite |
| 2 | Rewrite the JS lexer/compiler hot loops | Current compile is **~70 µs/source byte**: 12,102 B / 300 functions = **867 ms** (lexer alone 564 ms for 4,810 tokens) | Medium | Low–Medium: pure parsing code; keep existing tests |
| 3 | Lazy code-split the app with `require` (grouped into ≤32 XTCO files) | Startup compile of 627 KB minified source is **~0.8 s guest** (~1.25 ms/KB: 653 KB required in 816 ms); **~65–70%** of source is JS/DOM, CSS, image codecs, QR and panels that are unused on many pages | Medium–High | Medium: module-system/bundler refactor; 32-file limit; source-only `require` |
| 4 | Run `JSON.parse`/`JSON.stringify` through `ctx.json` with a Lua↔JS conversion | Measured **2.7x** faster parse and **1.8x** faster stringify on 5.5 KB JSON (native decode itself is **~100x** faster than the Lua parser; conversion is the cost) | Low–Medium | Medium: empty table vs empty array, key order, `undefined`/holes |
| 5 | Image pipeline: decode at layout box size; raise 128 KB cap; lazy-load GIF/WebP codecs | Native decode is **2.8x** faster at 200×150 than 480-capped (65 ms vs 182 ms for a 400×300 PNG); native decoder accepts 281 KB files and caps output at 480 px | Low | Low: API quirks (`max_w`/`max_h` only; PNG/JPEG/BMP only) |
| 6 | Cache static UI/frame content in `ctx.layers` and blit via `g:image(layer, …)` | Blitting a 1000-command layer took **135 µs** vs **19.45 ms** drawing it directly (cmd 3 vs 1003, **144x**); layer build once 24 ms | Medium | Low–Medium: layer cap is still **1024 commands**; can only draw layers outside `on_draw` (`busy` otherwise) |
| 7 | Replace Lua QR with `ctx.qr:encode` + `g:image` | Native encode ~22 ms per URL; one image draw vs hundreds of `g:rect` runs; removes 12.8 KB Lua QR source | Low | Low: options/ECC layout differ; keep Lua fallback if desired |
| 8 | Use `ctx.hash`/`ctx.base64`/`ctx.hex`/`ctx.zlib` in app helpers | SHA-256 of 77 KB <1 ms; base64 77 KB ~5 ms; zlib 18 KB ~1.7 ms; CRC32 77 KB ~3.2 ms | Low | Low: verify exact output/error conventions |
| 9 | Native `g:polygon`/`g:arc`/`g:polyline`/`g:text_box` in rich CSS/text paint | Native fills/wrapping verified; polygon can replace Lua scanline quads for solid CSS borders; `text_box` wraps in C but returns no metrics | Medium | Medium: pattern fills are not supported by `g:polygon`; layout needs metrics |
| 10 | Use `ctx.perf:info()` for in-app frame metrics | Gives `draw_frame`, `cmd_count`, `draw_us`, `image_count`, asset hit/miss, `tick_us` | Low | Low |

## Verified environment and hidden API surface (26121904, API 2.43)

### Lua sandbox / ABI

- `_VERSION = "Lua 5.5"`; `math.maxinteger = 2147483647`; `2^40` is a 32-bit float. The firmware Lua
  is built with the 32-bit number model (`LUA_32BITS`).
- Globals: `_G, _VERSION, assert, coroutine, ctx, error, getmetatable, ipairs, math, next,
  on_draw, on_load, pairs, pcall, rawequal, rawget, rawlen, rawset, require, select, setmetatable,
  string, table, tonumber, tostring, type, utf8, warn, xpcall`. No `load`, `loadstring`, `dofile`,
  `loadfile`, `collectgarbage`, `package`, `debug`, `os` or `io`. `string.pack/unpack` work.
- `ctx.after` and `ctx.set_tick` are **methods** (`ctx:after(ms, fn)`, `ctx:set_tick(ms)` takes a
  number in ms); `ctx.invalidate()`, `ctx.defer_full_refresh()`, `ctx.save_state()` are plain
  functions. `ctx.api` is `2.43`.
- `ctx` keys: `after, api, base64, budget, capabilities, clock, crypto, defer_full_refresh,
  device, dialog, files, fonts, frontlight, gc, hash, hex, i18n, image, input, invalidate, json,
  layers, log, net, nn, package, perf, qr, quit, random, save_state, screen, set_tick, state,
  storage, system, ui, url, widget, zlib`.
- There is **no `ctx.longtask` and no `ctx.watchdog`** on 26121904; the replacement is
  `ctx.budget = { extend }` (`ctx.budget:extend()` returns `true` and ignores its arguments). A
  5-second busy `on_load` loop completed both with and without calling `extend()` every 100
  iterations, so the older 2 s watchdog story does not reproduce in `on_load` on this build.
- `ctx.gc = { collect, count }`. `ctx.gc:count()` returned ~1.58 MB at app chunk start and
  ~1.41 MB after a collect for the current bundle, but allocating and holding 4 MB of strings
  did not raise the count beyond ~35 KB. Treat the counter as opaque; a hard 1 MB Lua heap cap
  did **not** bind on 26121904 (4 MB of live Lua strings succeeded).

### Package / `require`

- XTCO file limit is 32 files (format/tool refuses 33). A 655 KB, 4-file code section (streamed
  from SD) launched and each module compiled on demand:
  - 80,602 B → 100 ms
  - 162,602 B → 199 ms
  - 409,802 B → 517 ms
  - total 653,006 B → 816 ms (**~1.25 ms per KB** of source, guest).
- `require("name")` reads `name.lua` from the XTCO code section (dots become `/`), source only,
  caches the returned table, and supports lazy loading. `require` rejects binary chunks with
  `attempt to load a binary chunk (mode is 't')`; the entry loader rejects them too (see below).
- 32-file package works; a 1 KB entry with 31 tiny modules launched and `require("x1")` took 0 ms.
- Package assets are a separate XTAB section (see below); `ctx.package` reads DATA text files.

### `g` (drawing)

Exactly **12 methods** on 26121904 (verified from the DROM `luaL_Reg` table and runtime):

`arc, circle, clear, image, line, pattern, polygon, polyline, rect, size, text, text_box`

There is **no `measure`, `measure_text`, `round_rect`, `fill_pattern`, `pattern_rect`, or `layer`**
on `g`; those names from older 7.6.8 notes do not exist in the 26121904 binary (string search +
runtime table). Text measurement is on font objects, not `g`.

- `g:size()` → `480, 800`; `g:clear(color)`.
- `g:rect(x, y, w, h, opts?)`: options `fill` (boolean), `color` (number), `radius` (number),
  `line_width` (number). All verified accepted and rendered.
- `g:line(x1, y1, x2, y2, opts?)`: `line_width`, `color` (shared parser also type-checks
  `fill`/`radius`; not documented as meaningful for lines).
- `g:circle(x, y, r, opts?)`: `line_width`, `color`, `fill`; shared parser also accepts `radius`.
- `g:arc(x, y, r, start_deg, end_deg, opts?)`: numeric angles; options `line_width`, `color`,
  `fill`. A table as argument #4 is rejected (`number expected`).
- `g:polyline(points, opts?)` and `g:polygon(points, opts?)`: `points` is a **flat** array
  `{x1,y1,x2,y2,...}` (array-of-pairs returns `nil, "invalid_argument"`). `polygon` supports
  `line_width`, `color`, `fill` (boolean); it does **not** recognize `density` (silently ignored;
  wrong type does not error, so no pattern fill). `polyline` supports `line_width`, `color`,
  `fill` (boolean accepted).
- `g:pattern(x, y, w, h, opts?)`: `density` (number), `color` (number); draws a dither/pattern
  fill. Wrong types raise `option 'density': number expected, got string`.
- `g:text(x, y, s, opts?)`: `font` (font userdata), `color` (number), `wrap`
  (`"none"|"word"|"char"`), `line_gap` (number), `tabular` (boolean), `align`
  (`"left"|"center"|"right"`), `valign` (`"top"|"middle"|"bottom"`). Invalid enum values return
  `nil, "invalid_argument"`; wrong types error. `ellipsis`, `visible`, `middle`, `baseline` are
  silently accepted but their effect was not verified.
- `g:text_box(x, y, w, h, s, opts?)`: same options; wraps text into the box in C (verified
  visually) and returns **no values** (0 returns), so it cannot replace metric-producing layout
  wrap.
- `g:image(img, x, y, opts?)`: `img` is a native image/layer userdata (a string returns
  `nil,"invalid_argument"`; unlike older API notes, asset-name strings do not work on
  26121904). Options: `w`/`h` (numbers), `color` (number), `invert`/`flip_x`/`flip_y` (booleans),
  `rotate`/`pivot_x`/`pivot_y` (numbers). All are type-checked. Draws/scales/inverts/rotates
  layers and decoded images.
- **Command cap:** 1024 commands per frame, `g:clear` counts as one. The 1025th command returns
  `nil, "limit_exceeded"` (and later commands are dropped). This applies to **layers too**:
  1024 lines into a layer succeed, the 1025th fails; after `clear`, 1023 rects succeed and the
  1024th fails. The older claim that layers bypass the cap is false on 26121904.

### Fonts

`ctx.fonts = { small, medium, large, size }`; the three built-ins and `size(n)` results are
userdata with:

- `.name` (`"small"`, `"medium"`, `"large"`), `.line_height` (20 / 24 / 30), `.ascent`
  (18 / 21 / 26), `.measure(string [, opts])` → width in pixels.
- `.px` / `.size` / `.height` / `.descent` are `nil`. `font:measure("Hello")` is 47 / 56 / 70
  for small/medium/large. `measure` accepts a second table; `{tabular=true}` is recognized and
  changes digit metrics (e.g. `"11111"` → 75), other tested keys are ignored.
- `ctx.fonts:size(px [, sample])` accepts `px` in `8..96` inclusive; out-of-range values fail.
  With no custom face configured, sizes map to built-in buckets: `8..22` small (lh 20), `23..27`
  medium (lh 24), `28..96` large (lh 30), with `.px` nil. Stock 26121904 can load one device-global
  SD TTF/OTF via `/lfs/xtapp_font.txt`; `size(px, sample)` then returns that face (`.px≈px`, face
  `.name`, scaled `line_height`) when it covers the optional UTF-8 sample (≤256 bytes) and otherwise
  the built-in role; invalid samples such as Arabic return `nil,"invalid_argument"`. `.small/.medium/.large`
  remain fixed built-ins.
- The host exposes no weight/style/family selector; CSS text colour/tone stays 1-bit paper/ink or
  default ink. `src/fonts.lua` uses per-run script/emoji/symbol sampling with a bounded 64-entry
  per-page cache (cleared on navigation) and canonicalizes equivalent host faces to one object per
  role/px/face so layout lines share font references; the host stub mirrors the `size(px, sample)`
  contract and accepts an optional font selector.
- Cost: 1000 × `measure("Hello world")` = 65 ms (~65 µs/call); 200 × 200-byte string = 201 ms
  (~1 ms/call), so the app's width cache in `src/ui/text.lua` is important.

### Images, `ctx.image`, `ctx.package` assets

- `ctx.image:decode(data [, opts])` → image userdata or `nil, err`.
  - Supports **PNG, JPEG, BMP**. GIF and WebP fail with `invalid_argument` (tested with real
    samples).
  - Options honored: `max_w`, `max_h` (numbers). Default output is capped at 480 px on the long
    side (640×480 → 480×360). `w`, `h`, `width`, `height`, `scale`, `invert`, `flip_*`, `rotate`,
    `pivot_*`, `dither`, `threshold`, `mode`, `max_pixels` are silently ignored at decode; use
    `g:image` options to transform at draw.
  - Returned image is **1-bit packed** (`bytes = ceil(width/8) * height`), with `.width`,
    `.height`, `.bytes`, and `:release()` (returns true). No pixel accessor/mutator (`set_bits`
    is nil).
  - **8 live images max** per session: the 9th decode returns `nil, "limit_exceeded"` until an
    image is released.
  - Decode time scales with output size (320×240 noise PNG 119 ms; 400×300 PNG 182 ms full vs
    65 ms at `max_w=200,max_h=150` vs 33 ms at 100×100). The 128 KB input cap in
    `src/images.lua` is unnecessary: a 281 KB PNG decoded in 292 ms (480×360).
- `ctx.package:image(name)` → native image userdata or `nil, err`. It reads an XIC 1-bpp image
  from the package **assets** section (`XTAB`: 64-byte header, 40-byte entries
  name[24]/offset/length/u16 w/u16 h/u8 format, then blobs). A prototype packer produced an
  encrypted assets section (`feature_mask` bit `0x4`, manifest `iv_assets`/`hmac_assets`, same
  DEK/AES-CTR/HMAC scheme) with an XIC entry `xiclogo` prepared by `xtpack.build_xic_1bpp`:
  `ctx.package:image("xiclogo")` returned 40×30 / 150 B; `cache_stats()` =
  `{bytes=150, count=1, limit=320}`. Raw PNG entries in the assets table fail with `io_error`;
  `ctx.package:exists`/`size`/`read` operate on DATA, not assets.
- `ctx.package` DATA API: `exists`, `size`, `read`, `open_text` (reader userdata with
  `read_line`, `seek`, `tell`, `close`), `image`, `cache_stats`.

### QR, JSON, zlib, hash, base64/hex/url, crypto

- `ctx.qr:encode(text [, opts])` → image userdata (directly drawable via `g:image`, scale with
  `w`/`h`, invert with `invert`), or `nil, err`. Recognized options:
  - `ecc`: `"low"`, `"medium"`, `"quartile"`, `"high"`; single letters were rejected with
    `nil,"invalid_argument"` (`"H"`, `"L"`, `"M"`, `"Q"` tested), and a non-string value raised an
    argument error.
  - `size`: target pixel size (e.g. 300 → 297×297 for a URL whose default is 198×198; integer
    module scale chosen). Other tested keys (`scale`, `margin`, `quiet_zone`, `version`,
    `border`, `pixel_size`, `mask`, `level`) are ignored.
  - Example: `"https://example.com/"` default 198×198 / 4950 B; `ecc="high"` 185×185 / 4440 B;
    `"hi"` 174×174. Five URL encodes took 109 ms (~22 ms each).
- `ctx.json`: `{ decode, encode, null }`.
  - `decode(string)` → Lua table/scalar/`ctx.json.null` userdata, or `nil,"invalid_argument"`.
    JSON arrays become Lua tables with 1..n keys; `{}` and `[]` both become an empty table (no
    distinction); `null` is `ctx.json.null`.
  - `encode(value)` → JSON string, or `nil,"invalid_argument"`. Dense 1..n integer-key tables
    encode as arrays; empty table encodes as `[]`; mixed/fractional/hole keys in tables fail
    `invalid_argument`; string-keyed tables encode as objects with **sorted keys** (not
    insertion order); strings/numbers/booleans/null work.
  - Cost: 5.5 KB JSON decode ~0.6 ms native (50 decodes 193 ms); encode ~4.5 ms per call
    (20 calls 91 ms).
- `ctx.zlib:decompress(data)` → decompressed string or `nil,"invalid_argument"`; accepts both
  zlib and gzip streams. 18 KB payload × 50 = 87 ms (~1.7 ms each).
- `ctx.hash`: `sha256`/`sha1`/`md5` return raw binary digests; `hmac_sha256(key, data)` raw
  32 B; `crc32(data)` returns a number (standard CRC-32; `"abc"` = 891568578 = 0x352441c2).
  Cost: SHA-256 77 KB × 3 = 2 ms (<1 ms each); md5 × 3 = 36 ms; crc32 × 10 = 32 ms.
- `ctx.base64.encode/decode`, `ctx.hex.encode/decode`, `ctx.url.encode/decode/query(table)`:
  verified standard results; 77 KB base64 encode × 3 = 15 ms, decode 103 KB × 3 = 43 ms;
  hex encode/decode similar; 700-byte URL encode × 200 = 34 ms.
- `ctx.crypto`: AES-GCM encrypt/decrypt, X25519 keypair/public/secret, P-256
  keypair/public/ECDH, RSA sign/verify (not benchmarked; exposed).
- `ctx.random.bytes(n)`, `ctx.random:uuid()`.
- `ctx.layers:create(w, h)` → layer userdata with `.width`, `.height`, `:draw(fn)`,
  `:release()`. `:draw` returns true/err; called inside `on_draw` it returns `nil,"busy"`.
  The callback receives a canvas userdata with g-style methods (`size`, `rect`, `pattern`,
  `text`, `image` verified) and its own `size()`. Text/images/patterns render into layers on 26121904 (verified screenshot), layers
  can be blitted with `g:image(layer, x, y, opts?)`, and keep a 1024-command cap.
- `ctx.perf:info()` → `{asset_hit, asset_miss, cmd_count, draw_frame, draw_us, image_count,
  tick_us}`; useful after a frame completes (`draw_us` for a 1000-line frame was 19,451 µs;
  layer-blit frame 135 µs).

### Other API tables found (for completeness)

- `ctx.capabilities`: `ble=true, dialog=true, frontlight=true, identity=true,
  image_decode=true, image_transform=true, mic=false, nn=true, pattern=true, reader=true,
  ttf=false, ui=true`.
- `ctx.ui:create()` returns a Lua UI toolkit object (built-in `@public/ui.lua`) with
  `add, add_children, badge, begin_frame, button, button_text, column, editing, end_frame,
  field, fit_font, focus, focused, grid, handle_event, image, ink_fill, label, layout, list,
  note, pager, paint, paint_box, paint_compound, paint_progress, paint_skin, paint_switch,
  progress, radio, region, row, skin, stack, start_edit, stepper, stop_edit, switch, tabs,
  text_in` — Lua-level, not a native renderer.
- `ctx.widget`: `clear, options, publish, sizes` (home/lock widget sizes 1x1 212×212,
  2x1 440×212, 2x2 440×440).
- `ctx.system`: `act, can_open, clear_home, is_home, open, set_home` (home/lockscreen/system
  app integration).
- `ctx.nn`: `formats` (`fwnn-1`, `fwnn-2`, `fwnn-3`), `load`, `workspace` (fixed-function NN
  inference; not a general compute backend).
- `ctx.device`: strings `firmware="XT Licorice 26121904"`, `model="x4_pro"`, `name="Mini Eink"`,
  `region="overseas"`, `id_for_app`, `lock_timer`; methods `battery()` →
  `{percent, charging, temperature_c, voltage_mv}`, `display()` → `{dark}`,
  `radios()` → `{bluetooth_on, wifi_connected, wifi_on}`, `keep_awake(ms)`.
- `ctx.screen`: `width=480, height=800, gray_levels=2, gray_still=4, occlusion` zeros,
  `orientation="portrait"`, `set_orientation`.
- `ctx.files`: `path="/AppFiles/<app_id>"`, methods `append, exists, folder, list, path, read,
  remove, size, write`; `ctx.storage`: `exists, list, read, remove, size, usage, write` (no
  append). `ctx.input`: `edit, gamepad, gamepads, keyboard_h, keys, listen, pointer, text`
  (native text-edit dialog). `ctx.dialog`: `choose, confirm, toast`.
- `ctx.net`: `keep_wifi, request, ssh, websocket`.

## 1. Precompiled Lua 5.5 bytecode — NOT usable on 26121904

- `tools/bin/lua32` (Lua 5.5.1, `LUA_32BITS`) produced:
  - minified 627,592-byte source → **602,485 B** stripped bytecode, 808,184 B with debug info
    (64-bit bytecode: 602,721 B stripped).
  - full bundle 1,002,291 B → 609,577 B stripped 32-bit bytecode.
  - Bytecode header fields match the firmware's number model (`sizeof(int)=4`,
    `sizeof(Instruction)=4`, `sizeof(lua_Integer)=4`, `sizeof(lua_Number)=4`, little-endian,
    `LUAC_VERSION=0x55`).
- **But the host refuses binary chunks in both loader paths**:
  - Entry bytecode package launches to a toast: `App error, closed` / `attempt to load a
    binary chunk (mode is 't')`.
  - A source entry calling `require("mod")` where `mod.lua` is bytecode fails with the same
    error (`attempt to load a binary chunk (mode is 't')`).
  - Therefore the entry loader uses `luaL_loadbufferx(..., "t")` (not NULL/mixed as older docs
    inferred for 261013), and `require` is source-only. Header compatibility beyond the mode
    check could not be verified because the mode check happens first.
- Consequence: no Lua bytecode precompilation, no runtime `load`/`loadstring`, and no
  JS→Lua source/bytecode runtime compilation (there is no loader for DATA or files).
- What still helps startup is reducing **source size/lazy compiling** with text modules (see #3).

## 2. Native fast paths — verified primitives and benchmarks

See the API section above for exact signatures; key benchmark results (guest ms):

| Operation | Result |
|---|---|
| `ctx.image:decode` 400×300 PNG 110 KB | 182 ms full / 65 ms at max 200×150 / 33 ms at 100×100 |
| `ctx.image:decode` 640×480 PNG 281 KB | 292 ms → 480×360; 164 ms at max 320×240 |
| `ctx.image:decode` 400×300 JPEG 66 KB | 146 ms full / 96 ms at max 200×150 |
| `ctx.json:decode` 5.5 KB × 50 | 193 ms (~3.9 ms each) |
| `ctx.json:encode` 5.5 KB-ish tree × 20 | 91 ms (~4.5 ms each) |
| `ctx.hash:sha256` 77 KB × 3 | 2 ms |
| `ctx.hash:md5` 77 KB × 3 | 36 ms |
| `ctx.hash:crc32` 77 KB × 10 | 32 ms |
| `ctx.base64:encode` 77 KB × 3 / decode 103 KB × 3 | 15 ms / 43 ms |
| `ctx.zlib:decompress` 18 KB × 50 | 87 ms (~1.7 ms each; zlib and gzip accepted) |
| `ctx.qr:encode("https://example.com/")` × 5 | 109 ms (~22 ms each; 198×198 image) |
| `font:measure("Hello world")` × 1000 | 65 ms |
| Layer build 480×400 with 1000 lines + rect | 24 ms |
| Frame drawing 1000 lines + rect + text | `draw_us=19451`, `cmd_count=1003` |
| Frame blitting cached layer | `draw_us=135`, `cmd_count=3` |

What the app does **not** use yet, or uses suboptimally:

- Native image decode is already wired in `src/images.lua` for PNG/JPEG/BMP, but it always
  decodes to `480×480` regardless of the layout box. Passing `rec.box` dimensions would cut
  decode time roughly with output size (measured 2.8x smaller/faster for a 200×150 target).
  `MAX_NATIVE_BYTES=131072` skips images the native decoder handles fine (281 KB tested);
  decode cost at the 480 cap is ~0.3 s, so raising the cap should be paired with target-size
  decode and/or keeping the Async slice in mind (native decode blocks the coroutine).
- GIF/WebP still use Lua codecs (`src/image/codec.lua` imports JPEG, GIF, BMP, VP8, PNG at
  startup). Only GIF/WebP need Lua decode at runtime (`Codec.open` returns `native` for PNG,
  and `images.lua` handles JPEG/PNG/BMP before calling it); JPEG/BMP/PNG modules can be dropped
  from this path and `codec.lua` can be lazy-required only when a GIF/WebP arrives.
- `css_image.lua` has a 723-line Lua zlib/PNG decoder for data URIs. `ctx.zlib:decompress`
  can replace the inflate half immediately; native `ctx.image:decode` can replace the whole
  path if rich paint gains an `image` op (or at minimum lazy-load it).
- Native QR replaces all of `src/qr/*` (12.8 KB source) and the `draw_grid` per-run `g:rect`
  loop in `src/ui/share.lua` (could approach the 1024-command cap on large QR codes) with one
  `g:image` call. Its `ecc`/`size` options and quiet zone should be tested against share
  layout/goldens; `ctx.qr:encode` images are 1-bpp and draw/invert via `g:image`.
- `ctx.package:image` + XTAB assets can serve prebuilt 1-bpp icons (the app currently parses
  `data/icons.tsv` and draws icon glyphs as many `g:line` runs). The asset path was verified
  end-to-end with a prototype encrypted XTAB section; `cache_stats().limit` is 320 and
  `package.exists` does not search assets.
- `ctx.layers` does **not** lift the command cap, but caching a static screen/menu/toolbar
  (≤1024 commands) and blitting it costs ~0.14 ms instead of ~20 ms of command recording.
  Build layers in `on_load`/`on_input`/callbacks (not inside `on_draw`, which returns `busy`).
- `g:polygon` can draw solid polygons natively (flat point list, `fill=true,color=…`), and
  `g:arc`/`polyline`/`text_box` are native; `density`/pattern fill is only on `g:pattern`/`rect`.
  CSS border quads in `src/css_paint.lua` currently rasterize scanlines in Lua; solid-color
  quads could become one `g:polygon` command. `g:text_box` wraps in C but returns no metrics,
  so it can accelerate drawing static multiline strings, not layout.
- `ctx.hash` is a drop-in for `web_codec.Codec.hash` (used for cache/storage filenames, pure
  Lua per-byte loop) and checksum helpers; SHA-256 is surprisingly fast (<1 ms/77 KB). Note
  changing filenames invalidates existing cache files unless migrated/versioned.
- `ctx.base64` can replace `decode_base64` in `src/browser.lua` and the base64 decoder in
  `css_image.lua`; `ctx.zlib` replaces inflate; `ctx.url`/`ctx.hex` can simplify codecs.

## 3. JavaScript execution

### Baseline problems and prototype result

`src/js/vm.lua` currently:

- wraps **every single VM instruction** in `pcall(execute, state, fr)` inside `VM.step`;
- creates an `operand` closure on **every executed instruction**;
- dispatches through an `if/elseif op == Op.NAME` chain (~86 branches, each `Op.NAME` is a
  table lookup).

Prototype `docs/perf/vm_fast4.lua` (generated by `docs/perf/mkvmfast.py` from the current VM):

- batches instructions in `execute(state, limit)` with one `pcall` per `VM.step` call;
- hoists `operand`/constants and inlines hot opcode paths (vars, numbers, comparisons, jumps,
  truthiness, push/pop, property fast paths);
- turns the opcode chain into a balanced numeric range dispatch tree.

Measured on the same JS benchmark app (VM.new ~16–20 ms per runtime):

| Script | Baseline | Fast prototype | Speedup |
|---|---:|---:|---:|
| arithmetic loop (25,015 steps) | 1038 ms | 277 ms | **3.7x** |
| recursive `fib(13)` (9,418 steps) | 458 ms | 186 ms | **2.5x** |
| string loop (23,020 steps) | 1015 ms | 301 ms | **3.4x** |
| object property loop (190,024 steps) | not completed in probe window (est. ~7.9 s from per-step rate) | 2231 ms | ~3.5x est. |
| `VM.new` (builtins install) | 16–21 ms | same | — |

The prototype returns the same results on all benchmark scripts; it has **not** yet been run
through the full `tests/test_js.lua` suite (needs error/unwind edge coverage before
production). The property fast path in `vm_fast4` only improved the object loop slightly
(2328 → 2231 ms) because per-op dispatch/Lua overhead dominates.

### Compiler/lexer is an even larger JS bottleneck

Measured on a 12,102-byte script (300 generated functions, 4,810 tokens):

- `Lexer:next()` alone: **564 ms** (~117 µs/token)
- Full `Compiler.compile`: **867 ms** (`VM.compile` 884 ms) → **~72 µs/source byte**
- Small scripts: compile 7–12 ms each.

`src/js/lexer.lua` scans one character at a time with `s:sub(i,i)` allocations, helper function
calls in `is_space`/`is_ident_*`, `ipairs` over punctuation tables per token, and a closure
`finish` created on every `Lexer:next()`. `MAX_SCRIPT_BYTES = 196608` therefore implies a
worst-case compile time of many minutes at current speed; real pages with even 10–20 KB of JS
pay ~0.7–1.5 s of compile before execution. Optimizing the lexer to use `string.byte`/
`string.find` runs and avoiding per-char allocations/closures is a high-leverage change
(expected 5–10x lexer improvement; lexer is 65% of compile time), followed by compiler table
allocation/snapshot churn.

### JSON bridge

Measured on a 5.5 KB JSON document (5 calls each) in the same VM bundle:

| Path | Time (5 calls) | Per call |
|---|---:|---:|
| baseline JS `JSON.parse` | 346 ms | 69 ms |
| `ctx.json:decode` + Lua→JS conversion | 129 ms (+3 ms raw decode) | 26 ms |
| baseline JS `JSON.stringify` | 241 ms | 48 ms |
| JS→Lua conversion + `ctx.json:encode` | 135 ms | 27 ms |

Native decode raw is ~0.6 ms vs 69 ms for the Lua parser; conversion to the current
`V.new_object`/`V.new_array` model costs ~25 ms. So the bridge gives **2.7x** parse and
**1.8x** stringify today and can be improved further by faster conversion / a leaner value
model. Semantics caveats: `ctx.json` cannot distinguish `{}` from `[]`, arrays must be dense,
objects encode with sorted keys (JS preserves insertion order), `undefined`/holes need
handling, and `null` is `ctx.json.null`. These need tests before replacing the JS builtins.

### Build-time JS→Lua / WebAssembly / precompiled JS bytecode

- **No runtime Lua loader:** no `load`/`loadstring`, `require` is source-only in the code
  section, and binary chunks are rejected. Generating Lua source at runtime cannot execute.
  Build-time JS→Lua only helps scripts known at build time; the app has no bundled JS pages
  (page scripts arrive at runtime), so this is not applicable for general web JS.
- **No Wasm/native runtime:** string search of the 26121904 image finds no WebAssembly, QuickJS,
  Duktape, JerryScript, LuaJIT, `luaopen_`, `loadlib`, `dlopen`/libffi. `ctx.nn` is a fixed
  `fwnn-1/2/3` neural inference API, not general compute. There is no C execution/FFI API.
- **Precompiled JS bytecode in DATA:** technically possible only with our own serializer for
  the Lua-table `chunk` structure (opcode arrays/constants/protos) stored in DATA or app files
  and a Lua deserializer; it would skip the slow lexer/compiler on repeated loads of the
  *same* script (e.g. cached CDN script or reload), but web page scripts are mostly unique and
  runtime-fetched. It is not a substitute for lexer/compiler/VM speed; keep as a later cache
  optimization if revisits dominate.
- **Parallelism/yields:** Lua coroutines are cooperative on the single Lua state; the VM
  already slices via `Async.yield`/`VM.step` chunks. No threads/parallel API is exposed.
- Realistic radical wins for JS are therefore: **VM rewrite (3–4x measured)** + **lexer/compiler
  rewrite (5–10x likely on compile)** + **native `ctx.json` bridge (2–3x parse)**; the
  combination makes JS-heavy pages materially usable without firmware changes.

## 4. Architecture / package experiments

- **Streaming and per-file loading:** 655 KB XTCO section with 4 files works; per-file
  compile/read cost ~1.25 ms/KB guest. A tiny entry that `require`s the 627 KB app measured
  812 ms for the require; lazy modules are only read/compiled when `require`d. 32 files max;
  source-only and cached.
- **Lazy code-splitting** is the largest startup win available without firmware changes:
  source size is ~924 KB unminified (627 KB minified), of which JS (221 KB), DOM/web/cookies/
  cache (~273 KB), CSS (~145 KB), image codecs (~65 KB), QR (13 KB), UI panels (~37 KB) are
  mostly unnecessary at startup on simple pages. The app currently `dofile`s all of them at
  startup (browser.lua imports DOM/JSVM/CSSLayout/QR/Images; images.lua imports all codecs;
  View imports panels). Grouping them into lazy XTCO files (≤32 files, e.g. `core`, `dom`,
  `js`, `css`, `images`, `qr`, `panels`) can avoid ~50–65% of the ~0.8 s startup compile and
  retain less compiled heap; require source files when first needed (scripts present, rich
  layout, GIF/WebP, share open). Expect ~0.4–0.55 s guest startup saving on 26121904 and less
  GC pressure.
- **Layers:** cap 1024 commands; blit is one cheap command. Good for caching static chrome,
  menus, dialogs, or a rendered page viewport (invalidate/rebuild on scroll/state change).
  Build outside `on_draw`.
- **Image budget:** 8 live native images; app already bounds `MAX_LOAD=6` and releases on
  navigation, but raising native input/decoding limits should watch release paths.
- **`ctx.package` assets:** prototype packer (see `/tmp/opencode/perf-lab/packlab.py`) extends
  the app's container builder with an encrypted XTAB assets section; verified `package:image`
  and `g:image`; useful for prebuilt icons/static graphics, not dynamic page images.
- **Budget/GC:** `ctx.budget:extend()` exists and is harmless; 5 s busy `on_load` survived
  without it. No `longtask`/`watchdog` table on 26121904. `ctx.gc:count()` values are not a
  reliable byte gauge; 4 MB live string allocation succeeded. `ctx.perf:info()` is the reliable
  frame-cost measurement (`draw_us`, `cmd_count`, `image_count`, asset counters).

## 5. Prioritized recommendations

1. **Optimize JS VM dispatch/state loop** (prototype `docs/perf/vm_fast4.lua`, 3.4–3.8x on
   loop/string, 2.5x fib). Port carefully, run all `tests/test_js.lua` cases, then profile
   calls/property access; further gains from inlining `V.get`/call frames and reducing
   allocations. Expected impact: high for scripted pages.
2. **Optimize JS lexer (65% of compile) and compiler** (current 867 ms for 12 KB). Byte-based
   scanning, find-runs for identifiers/whitespace/strings/numbers, no per-token closure/table
   churn, cache token kinds; aim for 5–10x compile. Expected impact: high; unlocks real pages
   up to the existing 192 KB script cap.
3. **Lazy-split app source via the 32-file XTCO `require` mechanism** (text source only;
   `require` cached and works with streamed code). Defer DOM/Web/JS, CSS rich layout, image
   codecs for GIF/WebP, QR, and panels; keep startup core small. Expected: ~0.4–0.55 s less
   startup compile plus lower memory/GC; medium-high refactor risk.
4. **Use native JS JSON bridge** (`ctx.json` + fast conversion) for parse/stringify; keep
   fallback and fix empty-array/object/key-order/undefined semantics with tests. Expected 2–3x
   on JSON-heavy scripts (more with optimized conversion).
5. **Image pipeline**: decode at layout target size (`max_w/max_h` from `rec.box`, not 480×480)
   — measured 2.8x on a 400×300→200×150 decode; raise `MAX_NATIVE_BYTES` once target-sized
   (native handles 281 KB; cap output 480 side; PNG/JPEG/BMP only); lazy-require GIF/WebP
   codecs; drop unused JPEG/BMP/PNG imports from runtime codec path; consider `ctx.zlib` /
   native decode for `css_image.lua` data URIs. Low risk, measurable.
6. **Layer-cache static UI regions** (top bar/menus/dialogs/static viewport) with `ctx.layers`
   + `g:image` blit (135 µs vs 19.5 ms for 1000 commands), respecting the 1024-command layer
   cap and building outside `on_draw`. Also useful for reducing frame command counts near the
   1024 cap.
7. **Replace Lua QR with `ctx.qr:encode` + `g:image`** and prebuilt XIC assets for icons where
   appropriate; update share layout/goldens and keep a fallback if older builds matter.
8. **Swap app helpers to native primitives**: `ctx.hash.sha256`/`crc32` for cache/checksum
   keys (version cache filenames), `ctx.base64` for base64 decoders, `ctx.zlib.decompress` for
   inflate, `ctx.url` for URL percent codecs.
9. **Use native `g:polygon` for solid CSS quads/borders and `g:text_box` for static multiline
   labels**; skip pattern fills on polygon (unsupported) and do not try to get metrics from
   `text_box`.
10. **Instrument with `ctx.perf:info()`** in diagnostics/benchmarks; watch `draw_us`,
    `cmd_count`, `image_count`, and avoid exceeding 1024 commands (return value
    `nil,"limit_exceeded"` is currently ignored throughout the app).

### Firmware-level (requires firmware change, not app-only)

- Allow binary chunks in the entry/`require` loader (`luaL_loadbufferx(..., NULL)` or `"bt"`)
  would enable Lua 5.5 bytecode precompilation (32-bit ABI verified); current 26121904 rejects
  with mode `'t'`.
- Raising the 1024-command frame/layer cap or exposing native text layout metrics/patterned
  polygon fill would remove remaining app-side ceilings; `ctx.budget`/heap limits on this
  build did not reproduce older 1 MB/2 s constraints in our tests.

## Verified vs unverified

**Verified in QEMU on 26121904 / API 2.43:** API key/method discovery; g methods/options and
1024 cap (frame and layer); text/pattern/polygon/arc/image/layer rendering including text in
layers; layer blit timing; font metrics; image decode formats/options/1bpp/8-image limit/size
scaling; package XTAB XIC assets; QR options/behavior/image draw; JSON/zlib/hash/base64/hex/url
behavior and timings; JS VM baseline vs three prototypes and compile timings; JSON bridge
timings; XTCO 32-file limit, streamed 655 KB modules, lazy require/cache, binary rejection
mode `'t'` (entry + require) with toast; 5 s on_load loop and 4 MB live strings; perf counters;
no Wasm/LuaJIT/native loader strings.

**Unverified / hypotheses:** whether the 32-bit bytecode header would pass if mode were
changed (blocked before header check); actual device timing (all numbers are emulator guest
ms under `icount`); GIF/WebP native decode via undocumented options; clear (unencrypted)
assets section; `preload_assets` manifest behavior; exact `ctx.gc:count()` semantics; full JS
semantics of the fast VM prototype (benchmark scripts only); speedup of replacing CSS scanline
quads with `g:polygon` in the real app; memory/latency impact of layer caching on hardware
e-paper refresh (draw cost is not the dominant device refresh cost).

## Reproduction artifacts

All in `/tmp/opencode/perf-lab` unless copied to `docs/perf/`:

- `lab.py`, `packlab.py`: x4emu `perf-*` harness, SD card builder, extended container/assets
  packer; `tools/bin` mtools wrapper.
- `bc_test.py`, `split_test.py`, `startup_test.py`, `app_profile.py`: bytecode rejection,
  split/lazy require, real app page profiling.
- `probe*/`, `drawprobe`, `layerprobe`, `apiprobe*`: API/shape/option/benchmark probes.
- `jsbench/`, `mkjs.py`, `mkvmfast.py`, `vm_fast4.lua`, `jsonbench.lua`: JS VM/compiler/JSON
  benchmarks and fast VM prototype (copied into `docs/perf/`).
- `probe10` image decode timings; `probe11` layer blit; `probe12` streaming/32-file modules;
  `probe13` budget; probe logs `/tmp/opencode/perf-lab/**/*.log`.
