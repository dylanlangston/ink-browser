# Contributing

Thanks for helping with Ink Browser.

## Workflow

```sh
make setup
make check
make package
```

`make check` runs StyLua, Selene, the Lua unit tests on Lua 5.4, Lua 5.5 and
the 32-bit `LUA_32BITS` number model, and the host-stub UI suite. `make package`
repeats the UI suite against the minified bundle and writes
`dist/inkbrowser.xtapp`.

## Commits and scope

Use Conventional Commits (`feat:`, `fix:`, `docs:`, `test:`, `chore:`). Keep a
change focused and explain what you ran and what could not be verified on
hardware.

## Testing

- Lua modules are tested directly with `tests/test_*.lua` using the small
  `check`/`eq` helpers. Run one file with
  `.venv/bin/python tests/run_tests.py tests/test_html.lua`.
- User-visible strings live in `data/locale_*.txt` (`key<TAB>value`, one
  catalog per language); update every locale and the inline English fallback
  in `src/i18n_data/en.lua`. `make package` copies `data/` into the package
  DATA section, and the i18n parity test checks missing or extra keys.
- End-to-end UI behavior lives in `tests/test_ui.py` and uses
  `tools/harness.py`. Add a route to the fake network and assert on drawn text,
  requests, hits and image limits.
- Real firmware testing uses QEMU and the `x4pro-emu` network agent; see
  [docs/EMULATOR.md](docs/EMULATOR.md). Report clearly if a fix was only tested
  in the harness.

## Safety and limits

Never add dependencies on desktop-only Lua libraries or `io`/`os`/`package`.
Every host call that can fail should be `pcall`-guarded. Keep response bodies in
saved files when they can exceed 128 KB, read files in at most 64 KB chunks and
release runtime images when leaving a page.
