"""Shared fixtures, generated images and fake pages for screenshot/GIF recording."""
import html
import io
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
TMP = '/tmp/opencode' if Path('/tmp/opencode').is_dir() else None

HOME = 'https://m.wikipedia.com/'
PORTAL = 'https://www.wikipedia.org/'
SEARCH = 'https://www.wikipedia.org/search-redirect.php'
ARTICLE = 'https://en.wikipedia.org/wiki/Web_browser'
LOGO = 'https://www.wikipedia.org/portal/logo.png'
SAFARI = 'https://upload.example.org/safari.jpg'
ACID3 = 'https://acid3.acidtests.org/'
HN = 'https://news.ycombinator.com/'
DDG = 'https://lite.duckduckgo.com/lite/'
DDG_QUERY = DDG + '?q=web+browser'
JS_DEMO = 'https://demo.example/js'
JS_DEMO_SCRIPT = 'https://demo.example/demo.js'


def fixture(name):
    return (ROOT / 'fixtures' / name).read_bytes()


def workdir(prefix='ink-demo-'):
    return Path(tempfile.mkdtemp(dir=TMP, prefix=prefix))


def logo_png(w=200, h=183):
    im = Image.new('L', (w, h), 255)
    d = ImageDraw.Draw(im)
    cx, cy, r = w // 2, h // 2 - 2, 65
    d.ellipse((cx - r, cy - r, cx + r, cy + r), outline=0, width=4)
    for k in (0.35, 0.68):
        rx = int(r * k)
        d.ellipse((cx - rx, cy - r, cx + rx, cy + r), outline=0, width=2)
    for k in (-0.62, -0.3, 0, 0.3, 0.62):
        y = cy + int(r * k)
        half = int((r * r - (r * k) ** 2) ** 0.5)
        d.line((cx - half, y, cx + half, y), fill=0, width=2)
    d.line((cx, cy - r, cx, cy + r), fill=0, width=2)
    for box in ((-30, -42, 2, -18), (14, -26, 46, -6), (-8, 6, 30, 34), (-44, 2, -22, 24), (22, 30, 42, 50)):
        x0, y0, x1, y1 = box
        d.ellipse((cx + x0, cy + y0, cx + x1, cy + y1), fill=0)
    d.arc((cx - 24, cy + r - 8, cx + 24, cy + r + 18), 0, 180, fill=0, width=4)
    buf = io.BytesIO()
    im.save(buf, 'PNG')
    return buf.getvalue()


def browser_jpeg(w=250, h=163):
    im = Image.new('L', (w, h), 255)
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((10, 12, w - 10, h - 12), radius=8, outline=0, width=4)
    d.line((12, 38, w - 12, 38), fill=0, width=3)
    for x in (24, 38, 52):
        d.ellipse((x - 4, 21, x + 4, 29), fill=0)
    d.rectangle((24, 52, w - 24, 72), fill=210)
    for x0, x1 in ((32, w - 32), (32, w - 72), (32, w - 44), (32, w - 90)):
        d.rectangle((x0, 60, x1, 63), fill=0)
    gx, gy, gr = w - 82, 118, 30
    d.ellipse((gx - gr, gy - gr, gx + gr, gy + gr), outline=0, width=3)
    d.ellipse((gx - 12, gy - gr, gx + 12, gy + gr), outline=0, width=2)
    d.line((gx - gr, gy, gx + gr, gy), fill=0, width=2)
    d.line((gx - 26, gy - 14, gx + 26, gy - 14), fill=0, width=2)
    d.line((gx - 26, gy + 14, gx + 26, gy + 14), fill=0, width=2)
    for k, width in ((0, w - 180), (1, w - 160), (2, w - 190), (3, w - 150)):
        d.rectangle((30, 98 + k * 14, 30 + width, 101 + k * 14), fill=0)
    buf = io.BytesIO()
    im.save(buf, 'JPEG', quality=88)
    return buf.getvalue()


def simple_page(title, body):
    return (
        f'<html><head><title>{html.escape(title)}</title></head>'
        f'<body><main><h1>{html.escape(title)}</h1><p>{html.escape(body)}</p></main></body></html>'
    ).encode()


def search_page(query):
    q = html.escape(query)
    items = [
        ('Web browser', ARTICLE,
         'A software application for accessing information on the World Wide Web.'),
        ('Browser engine', 'https://en.wikipedia.org/wiki/Browser_engine',
         'The core software component of a web browser that renders pages.'),
        ('Web search engine', 'https://en.wikipedia.org/wiki/Web_search_engine',
         'A software system that finds web pages matching a query.'),
        ('History of the web browser', ARTICLE,
         'From the first browsers in 1990 to the modern browser market.'),
    ]
    parts = [
        '<html><head><title>Search results</title><style>'
        'h1{text-align:left} .result{display:block}'
        '</style></head><body><main>',
        f'<h1>Search results</h1><p>Results for <b>{q}</b></p>',
    ]
    for title, url, snippet in items:
        parts.append(
            f'<h2><a href="{html.escape(url)}">{html.escape(title)}</a></h2>'
            f'<p>{html.escape(snippet)}</p>'
        )
    parts.append('</main></body></html>')
    return ''.join(parts).encode()


def routes(query='web browser'):
    logo, browser = logo_png(), browser_jpeg()

    def search(url, headers, *args):
        q = query
        if 'search=' in url:
            from urllib.parse import parse_qs, urlsplit
            q = parse_qs(urlsplit(url).query).get('search', [query])[0]
        return 200, search_page(q), {'content-type': 'text/html'}

    return {
        HOME: (301, b'', {'location': 'https://m.wikipedia.org/'}),
        'https://m.wikipedia.org/': (301, b'', {'location': PORTAL}),
        PORTAL: (200, fixture('portal.html'), {'content-type': 'text/html'}),
        LOGO: (200, logo, {'content-type': 'image/png'}),
        SEARCH: search,
        ARTICLE: (200, fixture('article.html'), {'content-type': 'text/html'}),
        'https://en.wikipedia.org/': (301, b'', {'location': ARTICLE}),
        'https://en.wikipedia.org/wiki/Safari_(web_browser)': (
            200, simple_page('Safari (web browser)', 'Safari is a web browser developed by Apple.'), {'content-type': 'text/html'}),
        'https://en.wikipedia.org/wiki/1990': (
            200, simple_page('1990', 'The first web browser was created in 1990.'), {'content-type': 'text/html'}),
        'https://example.org/more': (
            200, simple_page('More', 'A linked page loaded from the article.'), {'content-type': 'text/html'}),
        SAFARI: (200, browser, {'content-type': 'image/jpeg'}),
        ACID3: (200, fixture('acid3.html'), {'content-type': 'text/html'}),
        HN: (200, fixture('hackernews.html'), {'content-type': 'text/html; charset=utf-8'}),
        HN + 'hn.js': (200, b'', {'content-type': 'application/javascript'}),
        DDG: (200, fixture('duckduckgo.html'), {'content-type': 'text/html; charset=utf-8'}),
        'https://acid3.acidtests.org': (200, fixture('acid3.html'), {'content-type': 'text/html'}),
        'http://acid3.acidtests.org/': (200, fixture('acid3.html'), {'content-type': 'text/html'}),
        JS_DEMO: (
            200,
            b'<html><head><title>Script demo</title></head><body><main>'
            b'<h1 id="title">Loading...</h1><ul id="list"></ul><p id="note"></p></main>'
            b'<script src="/demo.js"></script></body></html>',
            {'content-type': 'text/html'},
        ),
        JS_DEMO_SCRIPT: (
            200,
            b'var t = document.getElementById("title"); t.textContent = "Scripted page";'
            b'var list = document.getElementById("list");'
            b'var items = ["Inline DOM updates", "External script loaded", "Timers ran"];'
            b'for (var i = 0; i < items.length; i++) {'
            b'  var li = document.createElement("li"); li.textContent = items[i]; list.appendChild(li);'
            b'}'
            b'var note = document.getElementById("note");'
            b'setTimeout(function () { note.textContent = "The page changed itself."; }, 40);',
            {'content-type': 'application/javascript'},
        ),
    }


def router(routes, requests=None):
    keys = sorted(routes, key=len, reverse=True)

    def fetch(url, headers, method='GET', payload=None):
        if requests is not None:
            requests.append(url)
        for key in keys:
            if url == key or url.startswith(key):
                answer = routes[key]
                if callable(answer):
                    return answer(url, headers, method, payload)
                return answer
        return 404, b'not found', {}
    return fetch
