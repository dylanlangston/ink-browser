"""Captured pages, real Wikipedia assets and fixtures for screenshot/GIF recording."""
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TMP = '/tmp/opencode' if Path('/tmp/opencode').is_dir() else None

HOME = 'https://m.wikipedia.com/'
PORTAL = 'https://www.wikipedia.org/'
SEARCH = 'https://www.wikipedia.org/search-redirect.php'
ARTICLE = 'https://en.wikipedia.org/wiki/Web_browser'
LOGO = 'https://www.wikipedia.org/portal/wikipedia.org/assets/img/Wikipedia-logo-v2.png'
SAFARI = 'https://upload.example.org/safari.jpg'
ACID1 = 'http://acid1.acidtests.org/'
ACID2 = 'http://acid2.acidtests.org/'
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


def routes(query='web browser'):
    logo = fixture('wikipedia-logo.png')
    safari = fixture('wikipedia-safari.png')
    chromium = fixture('wikipedia-chromium.png')

    def search(url, headers, *args):
        q = query
        if 'search=' in url:
            from urllib.parse import parse_qs, urlsplit
            q = parse_qs(urlsplit(url).query).get('search', [query])[0]
        return 302, b'', {'location': 'https://en.wikipedia.org/w/index.php?search=' + q.replace(' ', '+') + '&fulltext=1'}

    def wikimedia(url, headers, *args):
        data = chromium if 'Chromium' in url else safari
        return 200, data, {'content-type': 'image/png'}

    def article(url, headers, *args):
        ua = ''
        for key, value in (headers or {}).items():
            if str(key).lower() == 'user-agent':
                ua = str(value)
                break
        if 'Opera Mini' in ua or ua == '':
            data = fixture('wikipedia-article.html')
        else:
            data = fixture('wikipedia-desktop.html')
        return 200, data, {'content-type': 'text/html; charset=utf-8'}

    return {
        HOME: (301, b'', {'location': 'https://m.wikipedia.org/'}),
        'https://m.wikipedia.org/': (301, b'', {'location': PORTAL}),
        PORTAL: (200, fixture('wikipedia-portal.html'), {'content-type': 'text/html; charset=utf-8'}),
        LOGO: (200, logo, {'content-type': 'image/png'}),
        SEARCH: search,
        'https://en.wikipedia.org/w/index.php': (
            200, fixture('wikipedia-search.html'), {'content-type': 'text/html; charset=utf-8'}),
        ARTICLE: article,
        'https://en.wikipedia.org/': (301, b'', {'location': ARTICLE}),
        'https://en.m.wikipedia.org/wiki/Web_browser': (301, b'', {'location': ARTICLE}),
        'https://en.wikipedia.org/wiki/Safari_(web_browser)': (
            302, b'', {'location': ARTICLE}),
        'https://en.wikipedia.org/wiki/1990': (
            302, b'', {'location': ARTICLE}),
        'https://thumb.wikimedia.org/': wikimedia,
        SAFARI: (302, b'', {'location': ARTICLE}),
        ACID1: (200, fixture('acid1.html'), {'content-type': 'text/html'}),
        ACID2: (200, fixture('acid2.html'), {'content-type': 'text/html'}),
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
