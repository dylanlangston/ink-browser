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

## More screens

|  |  |  |
|---|---|---|
| <img src="screenshots/03-article-history.png" width="160" alt="Article features and links"><br>Long articles | <img src="screenshots/05-dark-mode.png" width="160" alt="Dark mode"><br>Dark mode | <img src="screenshots/06-acid3.png" width="160" alt="Acid3 test page with its scripting fallback"><br>Acid3 fallback |

| Browse and read | Search |
|---|---|
| <img src="screenshots/flows/01-browse-and-read.gif" width="180" alt="Open the portal, follow a link, page through an article and go back"> | <img src="screenshots/flows/02-search.gif" width="180" alt="Search from the portal and open a result"> |

## What works

- **Real HTTP/HTTPS over the host network API**: redirects, saved-page
  streaming for pages larger than the 128 KB in-memory response cap, and
  cancellation.
- **A streaming HTML reader**: no DOM is built; tags become a bounded,
  positioned line layout as they are tokenized. `<main>` is preferred when a
  page has one, with a full-body fallback.
- **A small CSS subset**: compound selectors (`tag`, `.class`, `#id`) and
  `display`, `visibility`, `font-size`, `text-align` and `white-space` rules
  from inline styles and `<style>` blocks. Linked stylesheets and full CSS
  layout are not implemented.
- **Navigation**: tap links (underlined), drag or Prev/Next to scroll, a URL
  bar for addresses or Wikipedia search, reload, back chevron and the host's
  back key.
- **Lightweight forms**: single-line text/search inputs submit GET forms with
  hidden fields and selected `<select>` defaults — enough for the Wikipedia
  portal search.
- **Images**: JPEG/PNG/BMP through the host decoder when small; GIF/WebP via
  the Lua codecs. Images are loaded in the background, capped per page and
  released on navigation to stay inside the host's 8-image limit.
- **E-ink friendly**: follows the host light/dark display setting, uses large
  touch targets and keeps work sliced so the watchdog can run.

## Not in this baseline

- No JavaScript engine. Wikipedia's server-rendered pages are readable without
  it. Porting mquickjs to Lua is not practical inside the InkApp code/heap
  budgets; a JS VM alone would also not make Acid3 pass because it also needs a
  full DOM, CSSOM, SVG, canvas and event model. Loading the Acid3 page shows its
  "Scripting must be enabled" fallback ([see the screenshot](screenshots/06-acid3.png)),
  which is the honest result for this browser.
- No linked stylesheets, full CSS box model, flex/grid, tables-as-grid or SVG.
- No cookies/auth UI yet (the network layer supports basic auth headers).
- No tabbed browsing; history stores URLs and scroll positions and refetches a
  page when going back.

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
```

The UI tests drive the app through [tools/harness.py](tools/harness.py), a
host-stub sandbox that mimics the InkApp API. For live testing, see
[docs/EMULATOR.md](docs/EMULATOR.md) — the project boots the real XTOS Licorice
firmware under QEMU with the network agent from the `x4pro-emu` fork.

Code layout and limits are described in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
and [docs/HOST.md](docs/HOST.md). Style rules follow [docs/STYLE.md](docs/STYLE.md).

## License

MIT. The Lua image codecs and async/storage toolkit are carried over from the
OPDS Browser project; vendored packaging code keeps its own license in
`tools/vendor/LICENSE-xtpack`.
