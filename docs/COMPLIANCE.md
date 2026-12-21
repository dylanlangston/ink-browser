# Compliance baseline

`make compliance` runs a pinned, deterministic smoke suite through the same
host-stub harness as the UI tests. It is a WPT-style feature scorecard, not an
official HTML5test result (HTML5test itself stopped being maintained in 2016).

Current baseline: **33/96 (34%)**

The original 47 checks and their scoring are unchanged. New checks cover the
next feature streams and include deliberate targets: an unimplemented feature
fails cleanly under its own check name instead of stopping the runner.

| Area | Passed | Notes |
|---|---:|---|
| HTML parsing | 6/6 | entities, comments, raw text, doctype, document.write, external script |
| DOM | 6/10 | core elements, attributes, simple querySelector, events, innerHTML; missing classList, dataset, NodeIterator, Range |
| JavaScript | 3/8 | closures, JSON, basic RegExp; missing arrow functions, classes, template literals, Promise, lookahead |
| Forms | 4/5 | GET/POST, textarea, checkbox; missing constraint validation |
| CSS | 3/8 | display:none, visibility:hidden, flex parsing; missing descendant/attribute selectors, box model, float/position computed styles |
| Media | 1/5 | raster image loading works; data-URI images, canvas, SVG and video do not |
| Networking | 1/3 | redirects work; cookies and fetch do not |
| Storage | 0/2 | localStorage/sessionStorage missing |
| JSModern | 0/10 | deliberate targets: arrow functions, let/const block scope, template literals, spread/rest, classes/inheritance, optional chaining, nullish coalescing, Map/Set, Promise microtask order, RegExp constructor/captures |
| DOMAPI | 3/12 | deliberate targets for classList, dataset, closest, append/prepend, TreeWalker, NodeIterator, Range, Event/CustomEvent dispatch; matches, cloneNode and bubbling pass |
| FormAPI | 1/4 | form.elements passes; checkValidity/validity states, custom validity/validationMessage and FormData are targets |
| Tables | 3/5 | rows/cells/rowIndex, caption and tHead/tFoot pass; insertRow(-1) placement and insertCell/deleteCell are targets |
| Graphics | 1/4 | SVG namespace DOM passes; SVG rect creation, canvas default dimensions and 2D context are targets |
| HTTP | 1/4 | UTF-8 rendering passes; charset header/meta transcoding and Cache-Control max-age reuse are targets |
| WebAPI | 0/10 | deliberate targets: Web Storage methods/origin isolation/persistence/bounded quota probe/StorageEvent constructor, cookie roundtrip/deletion, fetch GET and XHR GET |

Run it with:

```sh
make compliance
```

Use `python tools/compliance.py --strict` to make the command fail unless every
check passes. The default run exits 0 while the deliberate targets are still
failing. The suite is intentionally small and pinned to this repository so
scores stay comparable as CSS layout and DOM/media features land.

Use `python tools/compliance.py --self-check` to validate the check registry
(unique names and required categories). Web Storage persistence is exercised
across same-session navigation, and the quota probe is bounded to 64 x 4 KB
writes. Storage event delivery across documents is not feasible in the
single-window host stub, so WebAPI only checks the `StorageEvent` constructor
and properties.
