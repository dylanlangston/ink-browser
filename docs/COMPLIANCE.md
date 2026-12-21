# Compliance baseline

`make compliance` runs a pinned, deterministic smoke suite through the same
host-stub harness as the UI tests. It is a WPT-style feature scorecard, not an
official HTML5test result (HTML5test itself stopped being maintained in 2016).

Current baseline: **96/96 (100%)**

The original 47 checks are kept alongside 49 newer checks covering the modern
JS, DOM, forms, tables, graphics, HTTP and Web API streams. Unimplemented
features fail cleanly under their own check name instead of stopping the runner.

| Area | Passed | Notes |
|---|---:|---|
| HTML parsing | 6/6 | entities, comments, raw text, doctype, document.write, external script |
| DOM | 10/10 | core elements, attributes, selectors, events, innerHTML, classList, dataset, NodeIterator, Range |
| JavaScript | 8/8 | closures, JSON, RegExp, arrows, classes, template literals, Promise |
| Forms | 5/5 | GET/POST, textarea, checkbox, constraint validation |
| CSS | 8/8 | display:none, visibility:hidden, flex parsing, descendant/attribute selectors in the text path, computed width/float/position with stylesheet matching |
| Media | 5/5 | raster image loading, data-URI images, canvas 2D context, SVG namespace, video element methods |
| Networking | 3/3 | redirects, cookies and fetch |
| Storage | 2/2 | localStorage and sessionStorage |
| JSModern | 10/10 | arrow functions, let/const block scope, template literals, spread/rest, classes/inheritance, optional chaining, nullish coalescing, Map/Set, Promise microtask order, RegExp constructor/captures |
| DOMAPI | 12/12 | classList, dataset, matches/closest, append/prepend, cloneNode, TreeWalker, NodeIterator, Range, Event/CustomEvent dispatch and bubbling |
| FormAPI | 4/4 | form.elements, checkValidity/validity, custom validity/validationMessage, FormData |
| Tables | 5/5 | rows/cells/rowIndex, insertRow/insertCell/deleteCell, caption, tHead/tFoot |
| Graphics | 4/4 | SVG namespace and rect, canvas element default dimensions and setters, canvas 2D context API |
| HTTP | 4/4 | UTF-8, charset header and meta transcoding, Cache-Control max-age freshness reuse |
| WebAPI | 10/10 | Web Storage methods/origin isolation/persistence/bounded quota probe/StorageEvent, cookie roundtrip/deletion, fetch GET and XHR GET |

Run it with:

```sh
make compliance
```

Use `python tools/compliance.py --strict` to make the command fail unless every
check passes; with the 96/96 baseline it is suitable for guarding regressions.
The suite is intentionally small and pinned to this repository so scores stay
comparable as CSS layout and DOM/media features land.

Use `python tools/compliance.py --self-check` to validate the check registry
(unique names and required categories). Web Storage persistence is exercised
across same-session navigation, and the quota probe is bounded to 64 x 4 KB
writes. Storage event delivery across documents is not feasible in the
single-window host stub, so WebAPI only checks the `StorageEvent` constructor
and properties.
