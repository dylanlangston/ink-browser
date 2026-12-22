# Ink Browser (experimental branch)

**Status: a failed experiment.** This branch is shared for reference, not as a
working browser. It is unmaintained and not recommended for daily use.

## What this was

An attempt at a small, text-first web browser for the Xteink X4 Pro e-reader.
It was written in Lua for the InkApp environment and aimed to fit in the
device's 1 MB memory budget.

The idea was to load real web pages, show readable text and links, apply some
CSS, run a small subset of JavaScript, display images, and keep the usual
browser features such as history, bookmarks and settings.

## What happened

It worked well enough to be interesting, and got through a lot of automated
testing in the host harness and QEMU. On the real device it was still not
reliable: memory pressure caused crashes on longer browsing sessions, page
styling was unpredictable, and images often failed to load or display.

Rather than keep polishing a design that was not holding up on hardware, I
stopped here and left the code available in case parts of it are useful to
someone else experimenting with InkApp, Lua, e-ink layout or a tiny browser
engine.

## Screenshots

These were taken from the test setup, so they show the intended look and feel,
not a promise that the current branch behaves this way on hardware.

| Portal | Article | Search |
|---|---|---|
| <img src="screenshots/01-portal.png" width="160" alt="Wikipedia portal in Ink Browser"> | <img src="screenshots/02-article.png" width="160" alt="Article view"> | <img src="screenshots/04-search.png" width="160" alt="Search results"> |

## Running the tests

```sh
make setup
make check
make package
```

`make check` runs formatting, linting, Lua unit tests and the host UI tests.
`make package` builds `dist/inkbrowser.xtapp` and runs the UI tests against the
minified bundle.

The build tooling expects the pinned tools and Python environment described in
[docs/HOST.md](docs/HOST.md) and [docs/EMULATOR.md](docs/EMULATOR.md). These
commands test the code in a simulated host; they do not prove that it works
reliably on the physical e-reader.

## Where to look

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — how the browser and rendering
  pipeline were put together.
- [docs/HOST.md](docs/HOST.md) — InkApp host limits and package constraints.
- [docs/EMULATOR.md](docs/EMULATOR.md) — running the package in QEMU.
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md) — experiments and benchmark notes.
- [docs/COMPLIANCE.md](docs/COMPLIANCE.md) — the small web-feature test
  scorecard.
- `src/` and `tests/` — the implementation and its regression tests.

The older, long feature list was removed from this README because it described
what the experiment aimed to do, not what was reliable in practice.

## Credits and license

MIT. See [LICENSE](LICENSE) and [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
Some Lua image codecs and utility code came from the OPDS Browser project;
vendored packaging code keeps its own license.
