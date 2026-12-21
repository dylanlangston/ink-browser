#!/usr/bin/env python3
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host

HOME = 'https://m.wikipedia.com/'
TMP = '/tmp/opencode' if Path('/tmp/opencode').is_dir() else None


def router(routes):
    keys = sorted(routes, key=len, reverse=True)

    def fetch(url, headers, method='GET', payload=None):
        for key in keys:
            if url == key or url.startswith(key):
                answer = routes[key]
                return answer(url, headers, method, payload) if callable(answer) else answer
        return 404, b'not found', {}

    return fetch


def run_page(html, routes=None, ms=1200):
    page = html.encode() if isinstance(html, str) else html
    table = {HOME: (200, page, {'content-type': 'text/html'})}
    table.update(routes or {})
    work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-compliance-'))
    host = Host(ROOT, work, net=router(table))
    for _ in range(max(1, ms // 100)):
        host.advance(100)
    return host


def has(texts, needle):
    return any(needle in t for t in texts)


def check_js(expr, expected, extra=''):
    page = (
        '<!doctype html><html><head><title>check</title></head><body><main><p id="out">no</p></main>'
        f'<script>{extra} try {{ document.getElementById("out").textContent = String({expr}); }}'
        ' catch (e) { document.getElementById("out").textContent = "error"; }</script>'
        '</body></html>'
    )
    host = run_page(page)
    return has(host.texts(), expected)


def check_render(html, needle, routes=None):
    return has(run_page(html, routes).texts(), needle)


def check_absent(html, needle):
    return not has(run_page(html).texts(), needle)


def check_image(html, routes):
    host = run_page(html, routes, ms=2000)
    return len([c for c in host.calls() if c[0] == b'image']) > 0


def run_form(method, field_html):
    seen = []
    result = {'text': 'no'}

    def root(url, headers, m='GET', payload=None):
        seen.append((url, m, payload))
        if url.startswith('https://m.wikipedia.com/search'):
            body = payload.decode() if isinstance(payload, bytes) else (payload or '')
            result['body'] = body
            return 200, b'<html><body><main><p>form ok</p></main></body></html>', {'content-type': 'text/html'}
        page = (
            f'<html><head><title>form</title></head><body><main>'
            f'<form action="/search" method="{method}">{field_html}</form></main></body></html>'
        )
        return 200, page.encode(), {'content-type': 'text/html'}

    work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-compliance-'))
    host = Host(ROOT, work, net=router({HOME: root}))
    for _ in range(8):
        host.advance(100)
    host.draw()
    host.tap_label('Query')
    if host.pending_input is None:
        return False, seen, result
    host.type_text('test')
    for _ in range(15):
        host.advance(100)
    return has(host.texts(), 'form ok'), seen, result


def check_form(method, method_expected):
    ok, seen, result = run_form(method, '<input type="search" name="q" placeholder="Query">')
    if not ok:
        return False
    url, m, payload = seen[-1]
    if m != method_expected:
        return False
    if method_expected == 'GET':
        return 'q=test' in url
    return 'q=test' in (result.get('body') or '')


CHECKS = [
    ('html.entities', 'HTML', lambda: check_render('<main><p>A &amp; B &lt; C</p></main>', 'A & B < C')),
    ('html.comments', 'HTML', lambda: check_absent('<main><!-- hidden --><p>shown</p></main>', 'hidden')),
    ('html.raw_text', 'HTML', lambda: check_absent('<main><script>var x="<p>bad</p>";</script><style>.x{}</style><p>ok</p></main>', 'bad')),
    ('html.doctype', 'HTML', lambda: check_js('document.firstChild && document.firstChild.nodeType == 10', 'true')),
    ('html.document_write', 'HTML', lambda: check_render(
        "<main><p id=\"out\">no</p></main><script>document.write('<span id=\"w\">written</span>');document.getElementById('out').textContent=document.getElementById('w')?'written':'no';</script>",
        'written'
    )),
    ('html.external_script', 'HTML', lambda: check_render(
        '<main><p id="out">no</p></main><script src="/s.js"></script>',
        'external',
        {HOME + 's.js': (200, b'document.getElementById("out").textContent="external";', {'content-type': 'application/javascript'})}
    )),
    ('dom.get_element_by_id', 'DOM', lambda: check_js('document.getElementById("out") != null', 'true')),
    ('dom.create_append_text', 'DOM', lambda: check_render(
        '<main><div id="out"></div></main><script>var p=document.createElement("p");p.textContent="created";document.getElementById("out").appendChild(p);</script>',
        'created'
    )),
    ('dom.attributes', 'DOM', lambda: check_js(
        '(function(){var e=document.getElementById("out");e.setAttribute("data-x","1");return e.getAttribute("data-x")=="1" && e.hasAttribute("data-x") && (e.removeAttribute("data-x"), !e.hasAttribute("data-x"));})()',
        'true'
    )),
    ('dom.query_selector', 'DOM', lambda: check_js(
        'document.querySelector("#out") != null && document.querySelectorAll("p").length >= 1',
        'true'
    )),
    ('dom.events', 'DOM', lambda: check_js(
        '(function(){var n=0;var e=document.getElementById("out");e.addEventListener("click",function(){n++;});e.click();return n==1;})()',
        'true'
    )),
    ('dom.inner_html', 'DOM', lambda: check_js(
        '(function(){var e=document.getElementById("out");e.innerHTML="<b>hi</b>";return e.textContent=="hi";})()',
        'true'
    )),
    ('dom.class_list', 'DOM', lambda: check_js(
        '(function(){var e=document.getElementById("out");e.classList.add("a");return e.classList.contains("a");})()',
        'true'
    )),
    ('dom.dataset', 'DOM', lambda: check_js(
        '(function(){var e=document.getElementById("out");e.dataset.x="1";return e.dataset.x=="1";})()',
        'true'
    )),
    ('dom.node_iterator', 'DOM', lambda: check_js('typeof document.createNodeIterator == "function"', 'true')),
    ('dom.range', 'DOM', lambda: check_js('typeof document.createRange == "function"', 'true')),
    ('js.closure', 'JS', lambda: check_js(
        '(function(){var x=1;return (function(){x++;return x;})()==2;})()',
        'true'
    )),
    ('js.arrow_function', 'JS', lambda: check_js('(x => x + 1)(1) == 2', 'true')),
    ('js.class_syntax', 'JS', lambda: check_js(
        '(function(){class A { constructor(){ this.v = 1; } } return new A().v == 1;})()',
        'true'
    )),
    ('js.template_literal', 'JS', lambda: check_js('`x${1}` == "x1"', 'true')),
    ('js.promise', 'JS', lambda: check_js('typeof Promise == "function"', 'true')),
    ('js.json', 'JS', lambda: check_js('JSON.parse(JSON.stringify({a:1})).a == 1', 'true')),
    ('js.regexp_basic', 'JS', lambda: check_js('(function(){ var r = /a+/i.test("BAA"); return r; })()', 'true')),
    ('js.regexp_lookahead', 'JS', lambda: check_js('/foo(?=bar)/.test("foobar")', 'true')),
    ('forms.get', 'Forms', lambda: check_form('get', 'GET')),
    ('forms.post', 'Forms', lambda: check_form('post', 'POST')),
    ('forms.textarea', 'Forms', lambda: check_render(
        '<main><form action="/search" method="post"><textarea name="q" aria-label="Query"></textarea></form></main>',
        'Query'
    )),
    ('forms.validation', 'Forms', lambda: check_js(
        '(function(){var i=document.createElement("input");i.required=true;i.value="";return i.checkValidity ? !i.checkValidity() : false;})()',
        'true'
    )),
    ('forms.checkbox', 'Forms', lambda: check_js(
        '(function(){var i=document.createElement("input");i.type="checkbox";i.checked=true;return i.checked===true;})()',
        'true'
    )),
    ('css.display_none', 'CSS', lambda: check_absent(
        '<style>.gone{display:none}</style><main><p>shown</p><div class="gone">hidden</div></main>',
        'hidden'
    )),
    ('css.visibility_hidden', 'CSS', lambda: check_absent(
        '<style>.gone{visibility:hidden}</style><main><div class="gone">hidden</div></main>',
        'hidden'
    )),
    ('css.descendant_selector', 'CSS', lambda: check_absent(
        '<style>.outer .inner{display:none}</style><main><div class="outer"><span class="inner">hidden</span></div></main>',
        'hidden'
    )),
    ('css.attribute_selector', 'CSS', lambda: check_absent(
        '<style>[data-hidden]{display:none}</style><main><div data-hidden>hidden</div></main>',
        'hidden'
    )),
    ('css.box_model', 'CSS', lambda: check_js(
        '(function(){var s=document.defaultView.getComputedStyle(document.getElementById("out"),"");return s.width !== undefined && s.width !== "";})()',
        'true'
    )),
    ('css.float_layout', 'CSS', lambda: check_js(
        '(function(){var s=document.defaultView.getComputedStyle(document.getElementById("out"),"");return s.cssFloat === "left";})()',
        'true'
    )),
    ('css.position_absolute', 'CSS', lambda: check_js(
        '(function(){var s=document.defaultView.getComputedStyle(document.getElementById("out"),"");return s.position === "absolute";})()',
        'true'
    )),
    ('css.flexbox', 'CSS', lambda: check_js(
        '(function(){var d=document.createElement("div");d.style.display="flex";return d.style.display === "flex";})()',
        'true'
    )),
    ('media.img_png', 'Media', lambda: check_image(
        '<main><img src="https://img.example/a.png" width="80" height="60" alt="Pic"></main>',
        {'https://img.example/a.png': (200, _png(), {'content-type': 'image/png'})}
    )),
    ('media.data_uri_image', 'Media', lambda: check_image(
        '<main><img src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" width="40" height="40" alt="Data"></main>',
        {}
    )),
    ('media.canvas', 'Media', lambda: check_js('typeof document.createElement("canvas").getContext == "function"', 'true')),
    ('media.svg', 'Media', lambda: check_js(
        'document.createElementNS("http://www.w3.org/2000/svg", "svg").createSVGRect != undefined',
        'true'
    )),
    ('media.video', 'Media', lambda: check_js(
        '(function(){var v=document.createElement("video");return typeof v.play == "function" && typeof v.canPlayType == "function";})()',
        'true'
    )),
    ('net.redirect', 'Net', lambda: check_render(
        '<main><p id="out">no</p></main>',
        'ok',
        {
            HOME: (301, b'', {'location': 'https://m.wikipedia.org/'}),
            'https://m.wikipedia.org/': (200, b'<html><body><main><p>ok</p></main></body></html>', {'content-type': 'text/html'}),
        }
    )),
    ('net.cookies', 'Net', lambda: check_js('typeof document.cookie == "string"', 'true')),
    ('net.fetch', 'Net', lambda: check_js('typeof fetch == "function"', 'true')),
    ('storage.local_storage', 'Storage', lambda: check_js(
        '(function(){localStorage.setItem("k","v");return localStorage.getItem("k")=="v";})()',
        'true'
    )),
    ('storage.session_storage', 'Storage', lambda: check_js('typeof sessionStorage == "object"', 'true')),
]


def _png():
    import io
    from PIL import Image
    buf = io.BytesIO()
    Image.new('L', (80, 60), 120).save(buf, 'PNG')
    return buf.getvalue()


def main():
    results = []
    for name, category, fn in CHECKS:
        try:
            ok = bool(fn())
        except Exception:
            ok = False
        results.append((category, name, ok))

    categories = []
    for category, _, _ in results:
        if category not in categories:
            categories.append(category)
    total = len(results)
    passed = sum(1 for _, _, ok in results if ok)
    for category in categories:
        group = [r for r in results if r[0] == category]
        p = sum(1 for _, _, ok in group if ok)
        print(f'{category:8s} {p:2d}/{len(group):2d}')
        for _, name, ok in group:
            print(f'  [{"PASS" if ok else "FAIL"}] {name}')
    print(f'\nCompliance baseline: {passed}/{total} ({passed * 100 // total}%)')
    if '--strict' in sys.argv:
        return 0 if passed == total else 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
