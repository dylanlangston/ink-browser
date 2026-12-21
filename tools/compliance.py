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


def make_host(html, routes=None):
    page = html.encode() if isinstance(html, str) else html
    table = {HOME: (200, page, {'content-type': 'text/html'})}
    table.update(routes or {})
    work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-compliance-'))
    return Host(ROOT, work, net=router(table))


def pump(host, ms):
    for _ in range(max(1, ms // 100)):
        host.advance(100)


def run_page(html, routes=None, ms=1200):
    host = make_host(html, routes)
    pump(host, ms)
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


def check_render(html, needle, routes=None, ms=1200):
    return has(run_page(html, routes, ms).texts(), needle)


def check_page_js(body, expr, expected='true'):
    page = (
        '<!doctype html><html><head><title>check</title></head><body><main>'
        f'{body}<p id="out">no</p></main>'
        f'<script>try {{ document.getElementById("out").textContent = String({expr}); }}'
        ' catch (e) { document.getElementById("out").textContent = "error"; }</script>'
        '</body></html>'
    )
    return has(run_page(page).texts(), expected)


def check_response(page, needle, headers):
    return has(run_page('', {HOME: (200, page, headers)}).texts(), needle)


def check_storage_isolation():
    first = (
        '<!doctype html><html><head><title>one</title></head><body><main>'
        '<p><a href="https://other.example/">next</a></p>'
        '<script>try{localStorage.setItem("origin","a");sessionStorage.setItem("origin","a");}catch(e){}</script>'
        '</main></body></html>'
    )
    second = (
        '<!doctype html><html><head><title>two</title></head><body><main><p id="out">no</p></main>'
        '<script>try{var ok=localStorage.getItem("origin")===null&&sessionStorage.getItem("origin")===null;'
        'localStorage.setItem("origin","b");document.getElementById("out").textContent=ok?"isolated":"shared";}'
        'catch(e){document.getElementById("out").textContent="error";}</script></body></html>'
    )
    host = make_host(first, {'https://other.example/': (200, second.encode(), {'content-type': 'text/html'})})
    pump(host, 1200)
    host.draw()
    if host.find_text('next') is None:
        return False
    host.tap_label('next')
    pump(host, 2000)
    return has(host.texts(), 'isolated')


def check_storage_persistence():
    first = (
        '<!doctype html><html><head><title>one</title></head><body><main>'
        '<p><a href="/second">second</a></p>'
        '<script>try{localStorage.setItem("persist","1");}catch(e){}</script>'
        '</main></body></html>'
    )
    second = (
        '<!doctype html><html><head><title>two</title></head><body><main><p id="out">no</p></main>'
        '<script>try{document.getElementById("out").textContent=localStorage.getItem("persist")==="1"?"persisted":"missing";}'
        'catch(e){document.getElementById("out").textContent="error";}</script></body></html>'
    )
    routes = {HOME + 'second': (200, second.encode(), {'content-type': 'text/html'})}
    host = make_host(first, routes)
    pump(host, 1200)
    host.draw()
    if host.find_text('second') is None:
        return False
    host.tap_label('second')
    pump(host, 2000)
    return has(host.texts(), 'persisted')


def check_fetch_get():
    page = (
        '<!doctype html><html><head><title>fetch</title></head><body><main><p id="out">no</p></main>'
        '<script>try{fetch("/data.txt").then(function(r){return r.text().then(function(t){return [r.ok,r.status,t];});})'
        '.then(function(res){document.getElementById("out").textContent='
        '(res[0]===true&&res[1]===200&&res[2].indexOf("fetched-data")>=0)?"fetched":"bad";})'
        '.catch(function(){document.getElementById("out").textContent="error";});}'
        'catch(e){document.getElementById("out").textContent="error";}</script></body></html>'
    )
    routes = {HOME + 'data.txt': (200, b'fetched-data', {'content-type': 'text/plain'})}
    return has(run_page(page, routes, ms=2500).texts(), 'fetched')


def check_xhr_get():
    page = (
        '<!doctype html><html><head><title>xhr</title></head><body><main><p id="out">no</p></main>'
        '<script>try{var xhr=new XMLHttpRequest();xhr.open("GET","/data.txt");'
        'xhr.onload=function(){document.getElementById("out").textContent='
        '(xhr.status===200&&xhr.responseText.indexOf("fetched-data")>=0)?"xhr":"bad";};'
        'xhr.onerror=function(){document.getElementById("out").textContent="error";};xhr.send();}'
        'catch(e){document.getElementById("out").textContent="error";}</script></body></html>'
    )
    routes = {HOME + 'data.txt': (200, b'fetched-data', {'content-type': 'text/plain'})}
    return has(run_page(page, routes, ms=2500).texts(), 'xhr')


def check_http_cache():
    seen = []
    url = 'https://img.example/cache.png'

    def image(url_, headers, method='GET', payload=None):
        seen.append(url_)
        return 200, _png(), {'content-type': 'image/png', 'cache-control': 'max-age=3600'}

    page = (
        '<!doctype html><html><head><title>cache</title></head><body><main><p>pictures</p>'
        f'<img src="{url}" width="80" height="60" alt="A">'
        f'<img src="{url}" width="80" height="60" alt="B">'
        '</main></body></html>'
    )
    run_page(page, {url: image}, ms=3000)
    return seen.count(url) == 1


def check_absent(html, needle):
    return not has(run_page(html).texts(), needle)


def check_image(html, routes):
    host = run_page(html, routes, ms=2000)
    host.draw()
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
        '(function(){var e=document.getElementById("out");var st=document.createElement("style");'
        'st.textContent="#out{width:120px;padding:4px}";document.head.appendChild(st);'
        'var s=document.defaultView.getComputedStyle(e,"");return s.width === "120px" && s.padding === "4px";})()',
        'true'
    )),
    ('css.float_layout', 'CSS', lambda: check_js(
        '(function(){var e=document.getElementById("out");var st=document.createElement("style");'
        'st.textContent="#out{float:left}";document.head.appendChild(st);'
        'var s=document.defaultView.getComputedStyle(e,"");return s.cssFloat === "left";})()',
        'true'
    )),
    ('css.position_absolute', 'CSS', lambda: check_js(
        '(function(){var e=document.getElementById("out");var st=document.createElement("style");'
        'st.textContent="#out{position:absolute}";document.head.appendChild(st);'
        'var s=document.defaultView.getComputedStyle(e,"");return s.position === "absolute";})()',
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
    ('jsmodern.arrow_function', 'JSModern', lambda: check_js(
        '(function(){ var o = { v: 4, f: function(){ return (x => x + this.v)(3); } };'
        ' return o.f() === 7 && ((a,b) => a*b)(2,3) === 6; })()',
        'true'
    )),
    ('jsmodern.let_const', 'JSModern', lambda: check_js(
        '(function(){ let a = 1; const b = 2; { let a = 3; if (a !== 3) { return false; } }'
        ' return a + b === 3; })()',
        'true'
    )),
    ('jsmodern.template_literal', 'JSModern', lambda: check_js('`a${1 + 2}b` === "a3b"', 'true')),
    ('jsmodern.spread_rest', 'JSModern', lambda: check_js(
        '(function(){ var f = function(a, ...rest){ return a + rest.length; };'
        ' var xs = [1,2]; return f(1, ...xs) === 3; })()',
        'true'
    )),
    ('jsmodern.class_syntax', 'JSModern', lambda: check_js(
        '(function(){ class Base { constructor(v){ this.v = v; } get(){ return this.v; } }'
        ' class Sub extends Base { constructor(){ super(5); } get(){ return super.get() + 1; } }'
        ' return new Sub().get() === 6 && new Sub() instanceof Base; })()',
        'true'
    )),
    ('jsmodern.optional_chaining', 'JSModern', lambda: check_js(
        '(function(){ var o = { a: { b: function(){ return 3; } } }; var n = null;'
        ' return o?.a?.b() === 3 && n?.a === undefined && o.missing?.x === undefined; })()',
        'true'
    )),
    ('jsmodern.nullish_coalescing', 'JSModern', lambda: check_js(
        '(function(){ var z = null; var u; return (z ?? 5) === 5 && (u ?? 6) === 6'
        ' && (0 ?? 7) === 0 && (false ?? 8) === false; })()',
        'true'
    )),
    ('jsmodern.map_set', 'JSModern', lambda: check_js(
        '(function(){ var m = new Map(); m.set("a",1); m.set("b",2);'
        ' var s = new Set(); s.add(1); s.add(2); s.add(2);'
        ' var ok = m.get("a") === 1 && m.size === 2 && m.has("b") && s.size === 2 && s.has(2);'
        ' m.delete("a"); s.delete(1);'
        ' return ok && !m.has("a") && m.size === 1 && !s.has(1) && s.size === 1; })()',
        'true'
    )),
    ('jsmodern.promise_microtask', 'JSModern', lambda: check_render(
        '<!doctype html><html><head><title>promise</title></head><body><main><p id="out">no</p></main>'
        '<script>try { var seq = []; seq.push("sync");'
        ' setTimeout(function () { seq.push("timer"); document.getElementById("out").textContent ='
        ' seq.join(",") === "sync,micro,timer" ? "true" : "false"; }, 0);'
        ' Promise.resolve().then(function () { seq.push("micro"); });'
        '} catch (e) { document.getElementById("out").textContent = "error"; }</script></body></html>',
        'true'
    )),
    ('jsmodern.regexp_basics', 'JSModern', lambda: check_js(
        r'(function(){ var r = new RegExp("^a(\\d+)$", "i"); var m = r.exec("A12");'
        r' return r.test("a7") === true && m !== null && m[1] === "12"'
        r' && "a-b".replace(/-/g, "+") === "a+b"; })()',
        'true'
    )),
    ('domapi.class_list', 'DOMAPI', lambda: check_js(
        '(function(){ var e=document.getElementById("out"); e.classList.add("a","b");'
        ' var ok=e.classList.contains("a")&&e.classList.contains("b")&&e.classList.length===2;'
        ' e.classList.remove("a"); ok=ok&&!e.classList.contains("a");'
        ' var r=e.classList.toggle("c"); ok=ok&&r===true&&e.classList.contains("c");'
        ' e.classList.toggle("c"); ok=ok&&!e.classList.contains("c");'
        ' e.className="x y"; ok=ok&&e.classList.contains("y")&&e.classList.length===2; return ok; })()',
        'true'
    )),
    ('domapi.dataset', 'DOMAPI', lambda: check_js(
        '(function(){ var e=document.getElementById("out"); e.dataset.userName="Ada";'
        ' var ok=e.getAttribute("data-user-name")==="Ada" && e.dataset.userName==="Ada";'
        ' e.setAttribute("data-role","admin"); ok=ok&&e.dataset.role==="admin";'
        ' delete e.dataset.role; return ok&&e.getAttribute("data-role")===null && e.dataset.role===undefined; })()',
        'true'
    )),
    ('domapi.matches', 'DOMAPI', lambda: check_page_js(
        '<div id="wrap" class="outer"><span id="item" class="alpha beta">item</span></div>',
        '(function(){var e=document.getElementById("item");return e.matches("span") && e.matches("#item")'
        ' && e.matches(".alpha") && e.matches("span.beta") && !e.matches(".gamma");})()'
    )),
    ('domapi.closest', 'DOMAPI', lambda: check_page_js(
        '<div id="wrap" class="outer"><span id="item" class="alpha beta">item</span></div>',
        '(function(){var e=document.getElementById("item"); return e.closest(".outer") === document.getElementById("wrap")'
        ' && e.closest("span") === e && e.closest(".missing") === null;})()'
    )),
    ('domapi.append_prepend', 'DOMAPI', lambda: check_js(
        '(function(){ var p=document.getElementById("out"); p.textContent=""; var a=document.createElement("i");'
        ' a.textContent="A"; p.append("x", a, "y"); var b=document.createElement("b"); b.textContent="B";'
        ' p.prepend(b); return p.textContent==="BxAy" && p.firstChild===b; })()',
        'true'
    )),
    ('domapi.clone_node', 'DOMAPI', lambda: check_js(
        '(function(){ var e=document.createElement("div"); e.setAttribute("data-x","1");'
        ' var c=document.createElement("span"); c.textContent="hi"; e.appendChild(c);'
        ' var deep=e.cloneNode(true), shallow=e.cloneNode(false);'
        ' return deep.getAttribute("data-x")==="1" && deep.children.length===1 && deep.firstChild.textContent==="hi"'
        ' && shallow.getAttribute("data-x")==="1" && shallow.children.length===0 && deep!==e && deep.firstChild!==e.firstChild; })()',
        'true'
    )),
    ('domapi.tree_walker', 'DOMAPI', lambda: check_page_js(
        '<div id="tree"><span>a</span><em>b</em></div>',
        '(function(){ var root=document.getElementById("tree"); var w=document.createTreeWalker(root, 1);'
        ' var seen=[]; while(w.nextNode()){ seen.push(w.currentNode.tagName); } return seen.join(",")==="SPAN,EM"; })()'
    )),
    ('domapi.node_iterator', 'DOMAPI', lambda: check_page_js(
        '<div id="tree"><span>a</span><em>b</em></div>',
        '(function(){ var root=document.getElementById("tree"); var it=document.createNodeIterator(root, 1);'
        ' var tags=[]; var n; while((n=it.nextNode())){ if(n.nodeType===1) tags.push(n.tagName); }'
        ' return tags.indexOf("SPAN")>=0 && tags.indexOf("EM")>=0; })()'
    )),
    ('domapi.range', 'DOMAPI', lambda: check_page_js(
        '<p id="text">hello world</p>',
        '(function(){ var root=document.getElementById("text"); var t=root.firstChild;'
        ' var r=document.createRange(); r.setStart(t, 0); r.setEnd(t, 5);'
        ' return r.toString()==="hello" && r.commonAncestorContainer===t; })()'
    )),
    ('domapi.event_dispatch', 'DOMAPI', lambda: check_js(
        '(function(){ var e=document.getElementById("out"); var seen=false;'
        ' e.addEventListener("custom", function(ev){ seen = ev.type==="custom" && ev.target===e && ev.bubbles===true; ev.preventDefault(); }, false);'
        ' var ev=new Event("custom", {bubbles:true, cancelable:true}); var ret=e.dispatchEvent(ev);'
        ' return seen && ev.defaultPrevented===true && ret===false; })()',
        'true'
    )),
    ('domapi.event_bubbling', 'DOMAPI', lambda: check_js(
        '(function(){ var p=document.getElementById("out"); p.innerHTML="<span id=\\"c\\"></span>"; var c=p.firstChild;'
        ' var order=[]; p.addEventListener("ping", function(){ order.push("p"); }, false);'
        ' c.addEventListener("ping", function(){ order.push("c"); }, false);'
        ' var ev=document.createEvent("Event"); ev.initEvent("ping", true, false); c.dispatchEvent(ev);'
        ' var ok=order.join(",")==="c,p"; var order2=[];'
        ' p.addEventListener("pong", function(){ order2.push("p"); }, false);'
        ' c.addEventListener("pong", function(ev2){ order2.push("c"); ev2.stopPropagation(); }, false);'
        ' var ev2=document.createEvent("Event"); ev2.initEvent("pong", true, false); c.dispatchEvent(ev2);'
        ' return ok && order2.join(",")==="c"; })()',
        'true'
    )),
    ('domapi.custom_event', 'DOMAPI', lambda: check_js(
        '(function(){ if (typeof CustomEvent !== "function") return false; var e=document.getElementById("out");'
        ' var got=null; e.addEventListener("ping", function(ev){ got=ev.detail; });'
        ' var ev=new CustomEvent("ping",{detail:42,bubbles:true}); e.dispatchEvent(ev);'
        ' return got===42 && ev.bubbles===true; })()',
        'true'
    )),
    ('formapi.form_elements', 'FormAPI', lambda: check_page_js(
        '<form id="f"><input name="a" value="1"><input name="b" value="2"></form>',
        '(function(){var f=document.getElementById("f");var e=f.elements;'
        'return e.length===2&&e[0].name==="a"&&e["b"].value==="2"&&e.item(1)===e["b"]'
        '&&e.namedItem("a")===e[0]&&e[0].form===f&&f.length===2;})()'
    )),
    ('formapi.check_validity', 'FormAPI', lambda: check_page_js(
        '<form id="f"><input name="n" required pattern="[0-9]+"></form>',
        '(function(){var f=document.getElementById("f");var i=f.elements[0];'
        'var ok=f.checkValidity()===false&&i.validity&&i.validity.valueMissing===true&&i.validity.valid===false;'
        ' i.value="abc"; ok = ok && i.checkValidity()===false && i.validity.patternMismatch===true;'
        ' i.value="123"; return ok&&i.checkValidity()===true&&i.validity.valid===true&&f.checkValidity()===true;})()'
    )),
    ('formapi.custom_validity', 'FormAPI', lambda: check_page_js(
        '<form id="f"><input name="n"></form>',
        '(function(){var i=document.getElementById("f").elements[0]; i.setCustomValidity("bad value");'
        ' var ok=i.checkValidity()===false&&i.validity.customError===true&&i.validationMessage==="bad value";'
        ' i.setCustomValidity(""); return ok&&i.checkValidity()===true&&i.validity.customError===false;})()'
    )),
    ('formapi.form_data', 'FormAPI', lambda: check_page_js(
        '<form id="f"><input name="a" value="1"><input name="b" value="2"></form>',
        '(function(){if(typeof FormData!=="function")return false;var f=document.getElementById("f");'
        'var fd=new FormData(f);var ok=fd.get("a")==="1"&&fd.get("b")==="2"&&fd.has("a");'
        'fd.append("c","3");fd.set("a","9");fd.delete("b");'
        'return ok&&fd.get("a")==="9"&&fd.get("c")==="3"&&!fd.has("b");})()'
    )),
    ('tables.rows_cells', 'Tables', lambda: check_page_js(
        '<table id="t"><caption>Cap</caption><thead><tr><th>A</th><th>B</th></tr></thead>'
        '<tbody><tr><td>1</td><td>2</td></tr></tbody><tfoot><tr><td>F</td></tr></tfoot></table>',
        '(function(){ var t=document.getElementById("t"); return t.rows.length===3 && t.rows[0].cells.length===2'
        ' && t.rows[1].cells[0].cellIndex===0 && t.rows[1].cells[1].cellIndex===1 && t.rows[2].rowIndex===2'
        ' && t.tBodies.length===1 && t.tBodies[0].rows.length===1; })()'
    )),
    ('tables.insert_row', 'Tables', lambda: check_page_js(
        '<table id="t"><tbody><tr><td>1</td></tr></tbody></table>',
        '(function(){ var t=document.getElementById("t"); var before=t.rows.length;'
        ' var r=t.insertRow(-1); r.appendChild(document.createElement("td"));'
        ' var first=t.insertRow(0); first.appendChild(document.createElement("td"));'
        ' var ok=t.rows.length===before+2 && t.rows[0]===first && t.rows[before+1]===r && first.parentNode===t.tBodies[0];'
        ' t.deleteRow(0); return ok && t.rows.length===before+1 && t.rows[0]!==first; })()'
    )),
    ('tables.insert_cell', 'Tables', lambda: check_page_js(
        '<table id="t"><tbody><tr><td>1</td></tr></tbody></table>',
        '(function(){ var t=document.getElementById("t"); var row=t.rows[0];'
        ' var c=row.insertCell(-1); c.textContent="new"; var first=row.insertCell(0); first.textContent="first";'
        ' var ok=row.cells.length===3 && row.cells[0]===first && row.cells[1].cellIndex===1 && row.cells[2]===c;'
        ' row.deleteCell(1); return ok && row.cells.length===2 && row.cells[1]===c; })()'
    )),
    ('tables.caption', 'Tables', lambda: check_page_js(
        '<table id="t"><tbody><tr><td>1</td></tr></tbody></table>',
        '(function(){ var t=document.getElementById("t"); var c=t.createCaption(); c.textContent="Cap";'
        ' var ok=t.caption===c && t.caption.textContent==="Cap"; t.deleteCaption();'
        ' return ok && t.caption===null; })()'
    )),
    ('tables.table_head', 'Tables', lambda: check_page_js(
        '<table id="t"><tbody><tr><td>1</td></tr></tbody></table>',
        '(function(){ var t=document.getElementById("t"); var h=t.createTHead(); var r=h.insertRow();'
        ' var cell=document.createElement("th"); cell.textContent="H"; r.appendChild(cell);'
        ' var ok=t.tHead===h && t.tHead.rows.length===1 && t.tHead.rows[0].cells[0].textContent==="H";'
        ' var f=t.createTFoot(); f.insertRow().appendChild(document.createElement("td"));'
        ' return ok && t.tFoot===f && t.rows.length===3; })()'
    )),
    ('graphics.svg_namespace', 'Graphics', lambda: check_js(
        '(function(){ var ns="http://www.w3.org/2000/svg"; var svg=document.createElementNS(ns,"svg");'
        ' var r=document.createElementNS(ns,"rect"); r.setAttribute("width","10"); r.setAttribute("height","5");'
        ' svg.appendChild(r); return svg.namespaceURI===ns && svg.localName==="svg" && r.namespaceURI===ns'
        ' && r.tagName==="rect" && r.getAttribute("width")==="10" && svg.firstChild===r; })()',
        'true'
    )),
    ('graphics.svg_rect', 'Graphics', lambda: check_js(
        '(function(){var svg=document.createElementNS("http://www.w3.org/2000/svg","svg");'
        ' if(typeof svg.createSVGRect!=="function") return false; var r=svg.createSVGRect();'
        ' r.x=1; r.y=2; r.width=10; r.height=5; return r.x===1&&r.width===10&&r.height===5;})()',
        'true'
    )),
    ('graphics.canvas_element', 'Graphics', lambda: check_js(
        '(function(){ var c=document.createElement("canvas");'
        ' var ok=c.tagName==="CANVAS" && c.width===300 && c.height===150;'
        ' c.width=120; c.height=80; return ok && c.width===120 && c.height===80; })()',
        'true'
    )),
    ('graphics.canvas_context', 'Graphics', lambda: check_js(
        '(function(){var c=document.createElement("canvas"); if(typeof c.getContext!=="function") return false;'
        ' var g=c.getContext("2d"); return g!==null && typeof g.fillRect==="function"'
        ' && typeof g.clearRect==="function" && typeof g.measureText==="function" && c.getContext("2d")===g;})()',
        'true'
    )),
    ('http.charset_utf8', 'HTTP', lambda: check_response(
        '<html><body><main><p>café</p></main></body></html>'.encode(),
        'café',
        {'content-type': 'text/html; charset=utf-8'}
    )),
    ('http.charset_header', 'HTTP', lambda: check_response(
        b'<html><body><main><p>caf\xe9</p></main></body></html>',
        'café',
        {'content-type': 'text/html; charset=iso-8859-1'}
    )),
    ('http.charset_meta', 'HTTP', lambda: check_response(
        b'<html><head><meta charset="iso-8859-1"><title>cs</title></head>'
        b'<body><main><p>caf\xe9</p></main></body></html>',
        'café',
        {'content-type': 'text/html'}
    )),
    ('http.cache_reuse', 'HTTP', lambda: check_http_cache()),
    ('webapi.local_methods', 'WebAPI', lambda: check_js(
        '(function(){ localStorage.clear(); localStorage.setItem("a","1"); localStorage.setItem("b","2");'
        ' var ok=localStorage.length===2 && localStorage.getItem("a")==="1" && localStorage.getItem("missing")===null;'
        ' localStorage.removeItem("a"); ok=ok&&localStorage.length===1&&localStorage.getItem("a")===null&&localStorage.key(0)==="b";'
        ' localStorage.clear(); return ok&&localStorage.length===0&&localStorage.key(0)===null; })()',
        'true'
    )),
    ('webapi.session_methods', 'WebAPI', lambda: check_js(
        '(function(){ sessionStorage.clear(); localStorage.clear(); sessionStorage.setItem("k","s"); localStorage.setItem("k","l");'
        ' var ok=sessionStorage.getItem("k")==="s" && localStorage.getItem("k")==="l";'
        ' sessionStorage.removeItem("k"); ok=ok&&sessionStorage.getItem("k")===null&&localStorage.getItem("k")==="l";'
        ' sessionStorage.clear(); localStorage.clear(); return ok&&sessionStorage.length===0; })()',
        'true'
    )),
    ('webapi.storage_origin_isolation', 'WebAPI', lambda: check_storage_isolation()),
    ('webapi.storage_persistence', 'WebAPI', lambda: check_storage_persistence()),
    ('webapi.storage_quota', 'WebAPI', lambda: check_js(
        '(function(){ try { var chunk="x".repeat(4096); for (var i=0;i<64;i++){ localStorage.setItem("q"+i, chunk); }'
        ' return false; } catch(e) { var s=String(e && (e.name||e.message) || e);'
        ' return /quota/i.test(s) || (e && e.code===22); } })()',
        'true'
    )),
    ('webapi.storage_event', 'WebAPI', lambda: check_js(
        '(function(){ if (typeof StorageEvent !== "function") return false;'
        ' var ev=new StorageEvent("storage",{key:"k",oldValue:null,newValue:"v",url:"https://m.wikipedia.com/"});'
        ' return ev.type==="storage"&&ev.key==="k"&&ev.oldValue===null&&ev.newValue==="v"; })()',
        'true'
    )),
    ('webapi.cookie_roundtrip', 'WebAPI', lambda: check_js(
        '(function(){ document.cookie="a=1; path=/"; document.cookie="b=2; path=/";'
        ' var c=" "+document.cookie; if(c.indexOf("a=1")<0||c.indexOf("b=2")<0) return false;'
        ' document.cookie="a=3; path=/"; c=" "+document.cookie;'
        ' return c.indexOf("a=3")>=0 && c.indexOf("a=1")<0 && c.indexOf("b=2")>=0; })()',
        'true'
    )),
    ('webapi.cookie_attributes', 'WebAPI', lambda: check_js(
        '(function(){ document.cookie="gone=1; path=/"; var ok=(" "+document.cookie).indexOf("gone=1")>=0;'
        ' document.cookie="gone=; path=/; max-age=0"; return ok && (" "+document.cookie).indexOf("gone=")<0; })()',
        'true'
    )),
    ('webapi.fetch_get', 'WebAPI', lambda: check_fetch_get()),
    ('webapi.xhr_get', 'WebAPI', lambda: check_xhr_get()),
]


def _png():
    import io
    from PIL import Image
    buf = io.BytesIO()
    Image.new('L', (80, 60), 120).save(buf, 'PNG')
    return buf.getvalue()


def self_check():
    names = [name for name, _, _ in CHECKS]
    categories = {category for _, category, _ in CHECKS}
    required = {'JSModern', 'DOMAPI', 'FormAPI', 'Tables', 'Graphics', 'HTTP', 'WebAPI'}
    return (
        len(names) == len(set(names))
        and all(name and category and callable(fn) for name, category, fn in CHECKS)
        and required <= categories
    )


def main():
    if '--self-check' in sys.argv:
        ok = self_check()
        print(f'Compliance self-check: {"ok" if ok else "failed"}')
        return 0 if ok else 1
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
