# Compliance baseline

`make compliance` runs a pinned, deterministic smoke suite through the same
host-stub harness as the UI tests. It is a WPT-style feature scorecard, not an
official HTML5test result (HTML5test itself stopped being maintained in 2016).

Current baseline: **24/47 (51%)**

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

Run it with:

```sh
make compliance
```

Use `python tools/compliance.py --strict` to make the command fail unless every
check passes. The suite is intentionally small and pinned to this repository so
scores stay comparable as CSS layout and DOM/media features land.
