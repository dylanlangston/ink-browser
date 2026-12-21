# Style guide

The hardware sets the constraints: a 480x800 e-ink screen, a small heap, Lua
5.5, and a sandbox without `io`, `os`, `package`, `load` or `collectgarbage`.
Most rules below exist because of that.

## Architecture

- **Services** (`net.lua`, `url.lua`, `stream.lua`, `async.lua`, `html/*`,
  `css.lua`, `layout.lua`, `image/*`) are mostly tables of functions. Inputs
  are passed in and results returned; they know nothing about drawing.
- **State** lives in `state.lua` as one table `S`. `browser.lua` owns
  navigation and document lifetime; `images.lua` owns background image
  loading and the live-image budget.
- **Views** (`view.lua`, `ui/*`) only draw from `S` and register hit regions.
  They never fetch, parse or persist.
- **Entry point** (`main.lua`) bridges host callbacks and input dispatch.

Data goes one way: input → browser/viewmodel → state update and
`ctx.invalidate()` → `View.draw`.

## Functional and object-oriented, together

Use functions when there is no identity to keep. Use objects for things with
identity and configuration: the `Layout` instance, the tokenizer stream, the
host image record. Do not build class hierarchies for their own sake.

Prefer returning `nil, reason` over raising. Map host/network errors to short
messages in `view.lua`.

## Data-oriented design

The reader has little RAM and the network is untrusted, so data stays small
and flat:

- Stream HTML tokens from a saved file; never build a DOM or keep raw HTML in
  memory after parsing.
- Layout emits flat positioned line records plus compact link spans. Raw
  words/segments are discarded after wrapping.
- Use fixed caps for tag depth, images per page, CSS rules, style/preformatted
  text lengths, and file sizes.
- Read files in at most 64 KB chunks; use `stream.lua` or the saved-file path
  in `net.lua`.
- Release runtime images on every navigation and never hold more than the
  per-page cap; the host allows 8 per session.
- Guard every host call that can fail with `pcall`, and clean up temporary
  files on success, failure and cancellation.
- Slice long work (HTML parse, image decode) with `Async.checkpoint()` so the
  event loop and host budget can run.

## Files and naming

- One concern per file; split when a file stops fitting in your head.
- `snake_case` for functions and locals, `PascalCase` for module tables.
- Short names only in short scopes (`g`, `f`, `S`).
- Comments are the exception. The dense image codecs keep their short file
  headers; ordinary app code should explain itself with names and structure.
- Returns are explicit (`return true`).

## Testing

- Lua unit tests (`tests/test_*.lua`) cover URL resolution, networking, CSS
  matching, HTML parsing/layout and the image codecs.
- Host-stub UI tests (`tests/test_ui.py`) drive the real bundle through
  `tools/harness.py` with a fake network and assert on drawn text, requests,
  hits and image limits.
- Every behavior change gets a test. `make check` is the gate: StyLua, Selene,
  unit tests on Lua 5.4, Lua 5.5 and the 32-bit `LUA_32BITS` number model, and
  the UI suite.
- Fixtures are small deterministic HTML captures/constructs. Live network
  checks belong in manual emulator runs, not in the default test suite.

## Formatting and linting

StyLua formats; Selene lints against the Lua 5.1 standard library. Do not fight
the formatter — rename or restructure if output is ugly.
