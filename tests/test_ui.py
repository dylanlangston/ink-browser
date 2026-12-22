import io
import random
import re
import sys
import urllib.parse
import tempfile
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host, tget

FIXTURES = ROOT / 'fixtures'
TMP = '/tmp/opencode' if Path('/tmp/opencode').is_dir() else None

HOME = 'https://m.wikipedia.com/'
PORTAL = 'https://www.wikipedia.org/'
ARTICLE = 'https://en.wikipedia.org/'
LOGO = 'https://www.wikipedia.org/portal/logo.png'
SEARCH = 'https://www.wikipedia.org/search-redirect.php'
SAFARI = 'https://upload.example.org/safari.jpg'
BACK = (24, 32)
FORWARD = (72, 32)
ADDRESS = (200, 32)
RELOAD = (413, 32)
MENU = (456, 32)


def fixture(name):
    return (FIXTURES / name).read_bytes()


def png(w=40, h=40, value=120):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'PNG')
    return buf.getvalue()


def noise_png(w=500, h=400):
    buf = io.BytesIO()
    Image.frombytes('L', (w, h), random.Random(1).randbytes(w * h)).save(buf, 'PNG')
    return buf.getvalue()


def jpeg(w=250, h=163, value=160):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'JPEG')
    return buf.getvalue()


def webp(w=32, h=32, value=90):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'WEBP', lossless=False)
    return buf.getvalue()


def webp_lossless(w=32, h=32, value=90):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'WEBP', lossless=True)
    return buf.getvalue()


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


def header_router(routes, seen):
    keys = sorted(routes, key=len, reverse=True)

    def fetch(url, headers, method='GET', payload=None):
        seen.append((url, {str(k): str(v) for k, v in headers.items()}))
        for key in keys:
            if url == key or url.startswith(key):
                answer = routes[key]
                if callable(answer):
                    return answer(url, headers, method, payload)
                return answer
        return 404, b'not found', {}

    return fetch


def request_header(seen, url, name):
    value = None
    for seen_url, headers in seen:
        if seen_url == url:
            for key, header_value in headers.items():
                if key.lower() == name.lower():
                    value = header_value
    return value


def portal_routes(extra=None):
    routes = {
        HOME: (301, b'', {'location': 'https://m.wikipedia.org/'}),
        'https://m.wikipedia.org/': (301, b'', {'location': PORTAL}),
        PORTAL: (200, fixture('portal.html'), {'content-type': 'text/html'}),
        LOGO: (200, png(200, 183), {'content-type': 'image/png'}),
        SEARCH: (200, b'<html><head><title>Search done</title></head><body><p>Search results page</p></body></html>',
                 {'content-type': 'text/html'}),
    }
    routes.update(extra or {})
    return routes


def article_routes(extra=None):
    routes = {
        ARTICLE: (200, fixture('article.html'), {'content-type': 'text/html'}),
        SAFARI: (200, jpeg(), {'content-type': 'image/jpeg'}),
        'https://example.org/more': (200, b'<html><head><title>More</title></head><body><p>More page</p></body></html>',
                                     {'content-type': 'text/html'}),
        'https://en.wikipedia.org/wiki/Safari_(web_browser)': (
            200, b'<html><head><title>Safari</title></head><body><p>Safari page</p></body></html>',
            {'content-type': 'text/html'}),
    }
    routes.update(extra or {})
    return routes


def boot(net, dark=False, locale='en', settings=None, font_selector=None, fail_requires=None, cache_requires=False):
    work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-browser-'))
    if settings is not None:
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings)
    host = Host(
        ROOT,
        work,
        net=net,
        dark=dark,
        locale=locale,
        font_selector=font_selector,
        fail_requires=fail_requires,
        cache_requires=cache_requires,
    )
    pump(host)
    return host


def pump(host, ms=5000):
    for _ in range(max(1, ms // 100)):
        host.advance(100)


def kinds(host, kind):
    k = kind.encode()
    return [c for c in host.calls() if c[0] == k]


def text_calls(host):
    return [c for c in host.calls() if c[0] == b'text']


def sandbox_names(host):
    return sorted(p.name for p in host.sandbox.iterdir() if p.name not in ('browser.log', 'history.txt'))


def settings_cfg(theme='auto', lang='auto', log='info'):
    return f'home={HOME}\nengine=ddg\nadblock=on\nlang={lang}\ntheme={theme}\nlog={log}\n'


def detail_selector(n, sample):
    for ch in sample:
        cp = ord(ch)
        if 0x0600 <= cp <= 0x08FF:
            return None
        if (0x2190 <= cp <= 0x23FF) or (0x25A0 <= cp <= 0x27BF) or (0x1F000 <= cp <= 0x1FAFF):
            return ('Symbols', n + 12, 1.0, n)
        if (0x2E80 <= cp <= 0x9FFF) or (0xAC00 <= cp <= 0xD7AF):
            return ('CJK', n + 6, 1.0, n)
    return ('Latin', n + 4, 1.0, n)


def call_font(call):
    options = call[4] if len(call) > 4 else None
    return tget(options, 'font') if options is not None else None


def font_field(call, key):
    value = tget(call_font(call), key)
    return value.decode('utf-8', 'replace') if isinstance(value, bytes) else value


def find_text_call(host, label):
    host.draw()
    for call in text_calls(host):
        text = call[3].decode('utf-8', 'replace')
        if text == label or label in text:
            return call
    raise AssertionError((label, host.texts()))


def swipe(host, dy=-500):
    host.fire('pointer', 'down', 240, 400)
    host.fire('pointer', 'up', 240, 400 + dy, 'swipe')
    host.draw()


def scroll_until(host, label, tries=10):
    for _ in range(tries):
        host.draw()
        if host.find_text(label):
            return
        swipe(host, -500)
    raise AssertionError((label, host.texts()))


def icon_lines(host, side='left'):
    runs = []
    for c in kinds(host, 'line'):
        if tget(c[5], 'line_width', 0) != 1:
            continue
        x1, y1, x2, y2 = int(c[1]), int(c[2]), int(c[3]), int(c[4])
        if y1 != y2 or y1 < 64 or y1 >= host.height - 64:
            continue
        left, right = min(x1, x2), max(x1, x2)
        if right - left > 20:
            continue
        if side == 'left' and 16 <= left and right <= 40:
            runs.append(c)
        elif side == 'right' and host.width - 40 <= left and right <= host.width - 16:
            runs.append(c)
    return runs


def text_position(host, line_part, word=None):
    host.draw()
    for c in text_calls(host):
        s = c[3].decode('utf-8', 'replace')
        if word:
            if line_part not in s or word not in s:
                continue
            x, y = int(c[1]), int(c[2])
            font = host.font('medium', c[4][b'font'][b'px'] if c[4] and b'font' in c[4] else 20)
            x += int(font.getlength(s[:s.index(word)])) + 3
        elif line_part in s:
            x, y = int(c[1]) + 4, int(c[2])
        else:
            continue
        return x, y + 8
    raise AssertionError((line_part, word, host.texts()))


def tap_link(host, line_part, word=None):
    x, y = text_position(host, line_part, word)
    host.tap(x, y)
    host.draw()


def long_press_link(host, line_part, word=None):
    x, y = text_position(host, line_part, word)
    host.long_press(x, y)
    host.draw()


def text_font_px(host, label):
    host.draw()
    for c in text_calls(host):
        s = c[3].decode('utf-8', 'replace')
        if s == label or label in s:
            options = c[4]
            font = tget(options, 'font') if options is not None else None
            return int(tget(font, 'px', 20))
    raise AssertionError((label, host.texts()))


class BrowserTest(unittest.TestCase):
    def test_startup_follows_redirects_and_renders_portal(self):
        requests = []
        host = boot(router(portal_routes(), requests))
        self.assertEqual(requests[0], HOME)
        self.assertIn('https://m.wikipedia.org/', requests)
        self.assertIn(PORTAL, requests)
        texts = host.texts()
        self.assertIn('Wikipedia', texts)
        self.assertIn('https://www.wikipedia.org/', texts)
        self.assertTrue(any('English 7,275,000+' in t for t in texts), texts)
        self.assertFalse(any('outside main' in t or 'outside main'.upper() in t for t in texts), texts)
        self.assertFalse(any('Footer outside main' in t for t in texts), texts)
        self.assertFalse(any('must stay hidden' in t for t in texts), texts)
        self.assertIn(LOGO, requests)
        images = kinds(host, 'image')
        self.assertEqual(len(images), 1, 'portal logo is drawn once loaded')
        self.assertGreater(len(host.live_images), 0)

    def test_follow_link_then_back_and_forward_history(self):
        routes = portal_routes(article_routes())
        host = boot(router(routes))
        tap_link(host, 'English 7,275,000+ articles')
        pump(host)
        texts = host.texts()
        self.assertIn('Web browser', texts)
        self.assertIn('https://en.wikipedia.org/', texts)
        self.assertTrue(any('abbreviated' in t for t in texts), texts)
        self.assertFalse(any('Hidden boilerplate' in t for t in texts), texts)
        tap_link(host, 'A web browser', 'Safari')
        pump(host)
        self.assertTrue(any('Safari page' in t for t in host.texts()), host.texts())
        host.key('back')
        pump(host)
        self.assertIn('Web browser', host.texts())
        # Forward chevron returns to the Safari page.
        host.tap(*FORWARD)
        pump(host)
        self.assertTrue(any('Safari page' in t for t in host.texts()), host.texts())
        # Back chevron and host back key walk history to the portal.
        host.tap(*BACK)
        pump(host)
        self.assertIn('Web browser', host.texts())
        host.key('back')
        pump(host)
        self.assertTrue(any('English 7,275,000+' in t for t in host.texts()))

    def test_search_form_submits_hidden_and_selected_fields(self):
        requests = []
        host = boot(router(portal_routes(), requests))
        scroll_until(host, 'search')
        host.tap_label('search')
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), '')
        host.type_text('test query')
        pump(host)
        self.assertTrue(any('family=wikipedia' in u and 'language=en' in u and 'search=test%20query' in u
                            for u in requests), requests)
        self.assertIn('Search results page', host.texts())

    def test_form_get_action_query_encoding_and_empty_cancel(self):
        requests = []
        page = (b'<html><head><title>Form</title></head><body><main>'
                b'<form action="/find?site=1" method="get">'
                b'<input name="q" type="search" placeholder="Find"></form></main></body></html>')
        result = b'<html><head><title>Found</title></head><body><main><p>Find result page</p></main></body></html>'
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/find': (200, result, {'content-type': 'text/html'}),
        }
        host = boot(router(routes, requests))
        host.tap_label('Find')
        host.type_text('   ')
        pump(host)
        self.assertFalse(any('/find?' in u for u in requests), requests)
        self.assertTrue(any('Find' in t for t in host.texts()), host.texts())
        host.tap_label('Find')
        host.type_text('a&b=c')
        pump(host)
        self.assertIn('https://m.wikipedia.com/find?site=1&q=a%26b%3Dc', requests)
        self.assertIn('Find result page', host.texts())

    def test_form_input_value_displayed_and_used_as_initial_edit_text(self):
        requests = []
        page = (
            b'<html><head><title>Query</title></head><body><main>'
            b'<form action="/find" method="get">'
            b'<input name="q" value="web browser">'
            b'<input type="submit" value="Search">'
            b'</form></main></body></html>'
        )
        result = b'<html><head><title>Found</title></head><body><main><p>Updated query results</p></main></body></html>'
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/find': (200, result, {'content-type': 'text/html'}),
        }
        host = boot(router(routes, requests))
        texts = host.texts()
        self.assertIn('web browser', texts, 'input value is rendered in the field')
        host.tap_label('web browser')
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), 'web browser')
        host.type_text('next query')
        pump(host)
        self.assertIn('https://m.wikipedia.com/find?q=next%20query', requests)
        self.assertIn('Updated query results', host.texts())

    def test_form_post_and_textarea_search(self):
        posts = []
        page = (b'<html><head><title>Search</title></head><body><main>'
                b'<form action="/search" method="post">'
                b'<input type="hidden" name="hl" value="en">'
                b'<textarea name="q" aria-label="Search"></textarea>'
                b'<button type="submit">Go</button></form></main></body></html>')
        result = b'<html><head><title>Results</title></head><body><main><p>Posted search results</p></main></body></html>'

        def search(url, headers, method='GET', payload=None):
            body = payload.decode() if isinstance(payload, bytes) else payload
            posts.append((url, method, body))
            return 200, result, {'content-type': 'text/html'}

        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/search': search,
        }
        host = boot(router(routes))
        host.tap_label('Search')
        host.type_text('web browser')
        pump(host)
        self.assertEqual(posts, [('https://m.wikipedia.com/search', 'POST', 'hl=en&q=web%20browser')])
        self.assertIn('Posted search results', host.texts())

    def test_hackernews_style_table_story_and_search_form(self):
        requests = []
        page = b'''<html><head><title>Hacker News</title></head><body><center>
<table id="hnmain">
<tr><td><a href="news">Hacker News</a> <a href="login">login</a></td></tr>
<tr><td><span class="titleline"><a href="https://example.org/story">A story</a></span>
<span class="sitestr">example.org</span></td></tr>
<tr><td>123 points by someone 1 hour ago | <a href="item?id=1">45 comments</a></td></tr>
</table>
<form method="get" action="//hn.algolia.com/">Search: <input type="text" name="q"></form>
</center><script src="hn.js"></script></body></html>'''
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/item?id=1': (200, b'<html><body><main><p>Item page</p></main></body></html>',
                                                  {'content-type': 'text/html'}),
            'https://example.org/story': (200, b'<html><body><main><p>Story page</p></main></body></html>',
                                          {'content-type': 'text/html'}),
            'https://hn.algolia.com/': (200, b'<html><body><main><p>HN search results</p></main></body></html>',
                                        {'content-type': 'text/html'}),
        }
        host = boot(router(routes, requests))
        texts = host.texts()
        self.assertTrue(any('Hacker News' in t for t in texts), texts)
        self.assertTrue(any('A story' in t for t in texts), texts)
        self.assertTrue(any('123 points' in t for t in texts), texts)
        tap_link(host, 'comments')
        pump(host)
        self.assertIn('Item page', host.texts())
        host.key('back')
        pump(host)
        host.draw()
        host.tap_label('q')
        host.type_text('rust')
        pump(host)
        self.assertIn('https://hn.algolia.com/?q=rust', requests)
        self.assertIn('HN search results', host.texts())

    def test_hackernews_capture_renders(self):
        host = boot(router({
            HOME: (301, b'', {'location': 'https://news.ycombinator.com/'}),
            'https://news.ycombinator.com/': (200, fixture('hackernews.html'), {'content-type': 'text/html'}),
            'https://news.ycombinator.com/hn.js': (200, b'', {'content-type': 'application/javascript'}),
        }))
        texts = host.texts()
        self.assertTrue(any('Hacker News' in t for t in texts), texts)
        self.assertTrue(any('comments' in t for t in texts), texts)

    def test_linked_stylesheet_is_fetched_and_media_rules_apply(self):
        css = (
            b'@media only screen and (-webkit-min-device-pixel-ratio: 2),'
            b' only screen and (min-device-pixel-ratio: 2) { .retina { display: none } }'
            b'@media screen and (max-width: 700px) {'
            b' .hide { display: none } .head { font-size: 32px } a { text-decoration: none } }'
        )
        page = b'''<html><head><title>Linked CSS</title>
<link rel="stylesheet" href="/site.css"></head><body><main>
<p class="hide">Hidden by linked CSS</p>
<p class="retina">Retina text</p>
<p class="head">Linked heading</p>
<p><a href="/next">Linked link</a></p>
</main></body></html>'''
        requests = []
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/site.css': (200, css, {'content-type': 'text/css'}),
            'https://m.wikipedia.com/next': (
                200,
                b'<html><head><title>Next</title></head><body><p>Next page</p></body></html>',
                {'content-type': 'text/html'},
            ),
        }, requests))
        self.assertIn('https://m.wikipedia.com/site.css', requests)
        texts = host.texts()
        self.assertNotIn('Hidden by linked CSS', ' '.join(texts))
        self.assertTrue(any('Linked heading' in t for t in texts), texts)
        self.assertTrue(any('Retina text' in t for t in texts), texts)
        self.assertEqual(text_font_px(host, 'Linked heading'), 20, 'linked CSS keeps default readable font size')

    def test_duckduckgo_lite_capture_and_post_search(self):
        posts = []
        results = b'<html><head><title>DDG results</title></head><body><main><p>DDG new results</p></main></body></html>'

        def ddg(url, headers, method='GET', payload=None):
            body = payload.decode() if isinstance(payload, bytes) else payload
            posts.append((url, method, body))
            return 200, results, {'content-type': 'text/html; charset=utf-8'}

        host = boot(router({
            HOME: (301, b'', {'location': 'https://lite.duckduckgo.com/lite/?q=web+browser'}),
            'https://lite.duckduckgo.com/lite/?q=web+browser': (
                200, fixture('duckduckgo.html'), {'content-type': 'text/html; charset=utf-8'}),
            'https://lite.duckduckgo.com/lite/': ddg,
        }))
        texts = host.texts()
        self.assertTrue(any('DuckDuckGo' in t for t in texts), texts)
        self.assertTrue(any('web browser' in t for t in texts), 'query value prefilled in page field')
        host.tap_label('web browser')
        host.type_text('rust')
        pump(host)
        self.assertEqual(posts[0][0], 'https://lite.duckduckgo.com/lite/')
        self.assertEqual(posts[0][1], 'POST')
        self.assertIn('q=rust', posts[0][2] or '')
        self.assertIn('DDG new results', host.texts())

    def test_unsupported_embed_placeholders_and_image_failure(self):
        page = b'''<html><head><title>Embeds</title></head><body><main>
<img src="https://cdn.example.org/missing.jpg" width="200" height="100" alt="Cover">
<iframe src="ad"></iframe>
<video src="clip.mp4"></video>
<audio src="sound.mp3"></audio>
<canvas></canvas>
<object data="thing.swf"></object>
</main></body></html>'''
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host)
        texts = host.texts()
        self.assertTrue(any('Cover' in t for t in texts), texts)
        self.assertTrue(any('unavailable' in t for t in texts), texts)
        self.assertTrue(any('Embedded frame not supported' in t for t in texts), texts)
        self.assertTrue(any('Video not supported' in t for t in texts), texts)
        self.assertTrue(any('Audio not supported' in t for t in texts), texts)
        self.assertTrue(any('Canvas not supported' in t for t in texts), texts)
        self.assertTrue(any('Embedded object not supported' in t for t in texts), texts)
        self.assertTrue(kinds(host, 'pattern'), 'placeholders use halftone shading')

    def test_address_bar_edits_and_reloads(self):
        requests = []
        host = boot(router(portal_routes(article_routes()), requests))
        host.tap(*ADDRESS)
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), 'https://www.wikipedia.org/')
        host.type_text('en.wikipedia.org/wiki/Web_browser')
        pump(host)
        self.assertIn('Web browser', host.texts())
        page_url = 'https://en.wikipedia.org/wiki/Web_browser'
        before = sum(1 for u in requests if u == page_url)
        host.tap(*RELOAD)
        pump(host)
        after = sum(1 for u in requests if u == page_url)
        self.assertEqual(after, before + 1, 'reload requests the page again')

    def test_address_bar_plain_words_search(self):
        requests = []
        routes = portal_routes({
            'https://lite.duckduckgo.com/lite/': (
                200, b'<html><head><title>Search web</title></head><body><p>Found page</p></body></html>',
                {'content-type': 'text/html'}),
        })
        host = boot(router(routes, requests))
        host.tap(*ADDRESS)
        host.type_text('web browser')
        pump(host)
        self.assertTrue(any(u == 'https://lite.duckduckgo.com/lite/?q=web%20browser' for u in requests), requests)
        self.assertIn('Found page', host.texts())

    def test_address_bar_omnibar_prefers_urls_and_falls_back_to_search(self):
        requests = []
        routes = portal_routes({
            'https://example.com/path': (
                200, b'<html><head><title>Direct</title></head><body><p>Direct URL page</p></body></html>',
                {'content-type': 'text/html'}),
            'https://lite.duckduckgo.com/lite/': (
                200, b'<html><head><title>Search</title></head><body><p>Search fallback page</p></body></html>',
                {'content-type': 'text/html'}),
        })
        host = boot(router(routes, requests))
        host.tap(*ADDRESS)
        host.type_text('example.com/path')
        pump(host)
        self.assertIn('https://example.com/path', requests)
        self.assertIn('Direct URL page', host.texts())
        host.tap(*ADDRESS)
        host.type_text('what is a browser')
        pump(host)
        self.assertIn('https://lite.duckduckgo.com/lite/?q=what%20is%20a%20browser', requests)
        self.assertIn('Search fallback page', host.texts())

    def test_settings_search_engine_home_page_and_persistence(self):
        requests = []
        routes = portal_routes({
            'https://frogfind.com/': (
                200, b'<html><head><title>FrogFind</title></head><body><p>FrogFind results</p></body></html>',
                {'content-type': 'text/html'}),
            'https://example.org/': (
                200, b'<html><head><title>Custom home</title></head><body><p>Custom home page</p></body></html>',
                {'content-type': 'text/html'}),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-settings-'))
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Settings' in t for t in host.texts()), host.texts())
        host.tap_label('Settings')
        host.draw()
        texts = host.texts()
        self.assertTrue(any('Home page' in t for t in texts), texts)
        self.assertTrue(any('Search engine' in t for t in texts), texts)
        self.assertTrue(any('DuckDuckGo Lite' in t and 'Search engine' not in t for t in texts), texts)
        host.tap_label('Search engine')
        host.draw()
        texts = host.texts()
        self.assertTrue(any('FrogFind' in t for t in texts), texts)
        self.assertTrue(any('Mojeek' in t for t in texts), texts)
        self.assertFalse(any('Yandex' in t or 'Baidu' in t for t in texts), texts)
        host.tap_label('FrogFind')
        host.draw()
        self.assertTrue(any('FrogFind' in t and '•' in t for t in host.texts()), host.texts())
        host.tap_label('Back')
        host.draw()
        host.tap_label('https://m.wikipedia.com/')
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), 'https://m.wikipedia.com/')
        host.type_text('https://example.org/')
        pump(host)
        host.tap_label('Done')
        host.draw()
        self.assertIsNone(host.pending_input)
        host.tap(*ADDRESS)
        host.type_text('cats')
        pump(host)
        self.assertIn('https://frogfind.com/?q=cats', requests)
        self.assertIn('FrogFind results', host.texts())
        cfg = (host.sandbox / 'settings.cfg').read_text()
        self.assertIn('engine=frogfind', cfg)
        self.assertIn('home=https://example.org/', cfg)
        host.tap(*MENU)
        host.tap_label('Home')
        pump(host)
        self.assertIn('Custom home page', host.texts())
        host2 = Host(ROOT, work, net=router(routes, requests))
        pump(host2)
        self.assertIn('Custom home page', host2.texts())
        requests.clear()
        host2.tap(*ADDRESS)
        host2.type_text('dogs')
        pump(host2)
        self.assertIn('https://frogfind.com/?q=dogs', requests)
        self.assertIn('FrogFind results', host2.texts())

    def test_startup_page_setting_home_or_last_and_persistence(self):
        other = 'https://example.org/startup-last'
        routes = portal_routes({
            other: (
                200,
                b'<html><head><title>Last page</title></head><body><main>'
                b'<p>Last page content</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-startup-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        requests = []
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        self.assertIn(HOME, requests)
        host.tap(*ADDRESS)
        host.type_text(other)
        pump(host)
        self.assertIn('Last page content', host.texts())

        requests2 = []
        host2 = Host(ROOT, work, net=router(routes, requests2))
        pump(host2)
        self.assertEqual(requests2[0], HOME, 'default startup still opens the home page')
        self.assertFalse(any(url == other for url in requests2), 'last page is not opened by default')
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('Settings')
        host2.draw()
        self.assertTrue(any('On startup' in t for t in host2.texts()), host2.texts())
        self.assertTrue(any('Home page' in t for t in host2.texts()), host2.texts())
        host2.tap_label('On startup')
        host2.draw()
        self.assertTrue(any('Last page' in t for t in host2.texts()), host2.texts())
        self.assertIn('startup=last', (host2.sandbox / 'settings.cfg').read_text())
        host2.tap_label('On startup')
        host2.draw()
        self.assertIn('startup=home', (host2.sandbox / 'settings.cfg').read_text())
        host2.tap_label('On startup')
        host2.draw()
        self.assertIn('startup=last', (host2.sandbox / 'settings.cfg').read_text())
        host2.tap_label('Done')
        host2.draw()
        host2.tap(*ADDRESS)
        host2.type_text(other)
        pump(host2)
        self.assertIn('Last page content', host2.texts())

        requests3 = []
        host3 = Host(ROOT, work, net=router(routes, requests3))
        pump(host3)
        self.assertIn(other, requests3, 'startup=last reopens the last page')
        self.assertIn('Last page content', host3.texts())

        (host3.sandbox / 'history.txt').unlink()
        requests4 = []
        host4 = Host(ROOT, work, net=router(routes, requests4))
        pump(host4)
        self.assertEqual(requests4[0], HOME, 'missing history falls back to the home page')
        self.assertIn('The Free Encyclopedia', ' '.join(host4.texts()))

    def test_share_menu_shows_url_and_qr_alert(self):
        host = boot(router(portal_routes()))
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Share' == t for t in host.texts()), host.texts())
        host.tap_label('Share')
        host.draw()
        texts = host.texts()
        self.assertIn('Share', texts)
        self.assertIn('https://www.wikipedia.org/', texts)
        self.assertIn('Close', texts)
        self.assertTrue(any('Scan with a phone' in t for t in texts), texts)
        self.assertFalse(any('English 7,275,000+' in t for t in texts), texts)
        self.assertFalse(any(t in ('Home', 'Reload', 'Settings', 'JS on', 'Text only') for t in texts), texts)
        qr_rects = []
        for c in kinds(host, 'rect'):
            opts = c[5]
            if opts is not None and tget(opts, 'fill', False) and tget(opts, 'color') is None:
                qr_rects.append((int(c[1]), int(c[2]), int(c[3]), int(c[4])))
        self.assertGreater(len(qr_rects), 50)
        scale = min(h for _, _, _, h in qr_rects)
        min_x = min(x for x, _, _, _ in qr_rects)
        min_y = min(y for _, y, _, _ in qr_rects)
        max_x = max(x + w for x, _, w, _ in qr_rects)
        max_y = max(y + h for _, y, _, h in qr_rects)
        n = (max_x - min_x) // scale
        self.assertEqual(n, 25, 'portal URL QR is version 2')
        self.assertEqual(n * scale, max_x - min_x)
        self.assertEqual(n * scale, max_y - min_y)
        grid = [[False] * n for _ in range(n)]
        for x, y, w, h in qr_rects:
            self.assertEqual((x - min_x) % scale, 0)
            self.assertEqual((y - min_y) % scale, 0)
            for yy in range((y - min_y) // scale, (y - min_y + h) // scale):
                for xx in range((x - min_x) // scale, (x - min_x + w) // scale):
                    grid[yy][xx] = True

        def expect_finder(r0, c0):
            for r in range(7):
                for c in range(7):
                    expected = r in (0, 6) or c in (0, 6) or (2 <= r <= 4 and 2 <= c <= 4)
                    self.assertEqual(grid[r0 + r][c0 + c], expected, f'finder {r0},{c0} cell {r},{c}')

        expect_finder(0, 0)
        expect_finder(0, n - 7)
        expect_finder(n - 7, 0)
        self.assertTrue(grid[n - 8][8], 'dark module')
        for c in range(8, n - 8):
            self.assertEqual(grid[6][c], c % 2 == 0, f'timing column {c}')
        host.tap_label('Close')
        host.draw()
        self.assertIsNone(host.find_text('Close'))
        self.assertTrue(any('English 7,275,000+' in t for t in host.texts()), host.texts())
        host.tap(*MENU)
        host.tap_label('Share')
        host.draw()
        self.assertIsNotNone(host.find_text('Close'))
        host.key('back')
        host.draw()
        self.assertIsNone(host.find_text('Close'))
        self.assertTrue(any('English 7,275,000+' in t for t in host.texts()), host.texts())

    def test_share_alert_wraps_url_and_handles_too_long(self):
        long_url = 'https://example.org/' + 'a' * 140
        too_long = 'https://example.org/' + 'b' * 600
        page = b'<html><head><title>Wrapped</title></head><body><main><p>Wrapped page</p></main></body></html>'
        routes = {
            HOME: (200, b'<html><head><title>Home</title></head><body><main><p>Home page</p></main></body></html>',
                   {'content-type': 'text/html'}),
            long_url: (200, page, {'content-type': 'text/html'}),
            too_long: (200, page, {'content-type': 'text/html'}),
        }
        host = boot(router(routes))
        host.tap(*ADDRESS)
        host.type_text(long_url)
        pump(host)
        host.tap(*MENU)
        host.tap_label('Share')
        host.draw()
        texts = host.texts()
        caption = next(i for i, t in enumerate(texts) if t.startswith('Scan with a phone'))
        self.assertEqual(''.join(texts[1:caption]), long_url, 'alert shows the complete wrapped URL')
        host.tap_label('Close')
        host.draw()
        host.tap(*ADDRESS)
        host.type_text(too_long)
        pump(host)
        host.tap(*MENU)
        host.tap_label('Share')
        host.draw()
        texts = host.texts()
        self.assertTrue(any('too long to show as a QR code' in t for t in texts), texts)
        qr_rects = [
            c for c in kinds(host, 'rect')
            if c[5] is not None and tget(c[5], 'fill', False) and tget(c[5], 'color') is None
        ]
        self.assertEqual(qr_rects, [], 'no QR grid is drawn for an oversized URL')
        self.assertIn('Close', texts)

    def test_share_qr_keeps_dark_modules_on_light_paper_in_dark_mode(self):
        host = boot(router(portal_routes()), dark=True)
        host.tap(*MENU)
        host.tap_label('Share')
        host.draw()
        backing = [
            c for c in kinds(host, 'rect')
            if c[5] is not None and tget(c[5], 'fill', False) and tget(c[5], 'color') is None
        ]
        self.assertEqual(len(backing), 1, 'QR has one light backing square')
        x, y, w, h = (int(v) for v in backing[0][1:5])
        self.assertEqual(w, h)
        scale = w // 33
        self.assertEqual(scale * 33, w)
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'share-dark.png'
        host.screenshot(path)
        im = Image.open(path)
        self.assertEqual(im.getpixel((x + 4 * scale + scale // 2, y + 4 * scale + scale // 2)), 0,
                         'QR dark module stays black in dark mode')
        self.assertEqual(im.getpixel((x + scale, y + scale)), 255,
                         'QR quiet zone stays white in dark mode')

    def test_site_zoom_cycles_scales_and_persists_per_host(self):
        requests = []
        other = 'https://example.org/zoom'
        routes = portal_routes({
            other: (
                200,
                b'<html><head><title>Other</title></head><body><main><p>Other zoom page</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-zoom-'))
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        base_px = text_font_px(host, 'Wikipedia')
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Zoom: 100%' in t for t in host.texts()), host.texts())
        host.tap_label('Zoom: 100%')
        pump(host)
        zoomed_px = text_font_px(host, 'Wikipedia')
        self.assertGreater(zoomed_px, base_px, '125 percent zoom enlarges layout text')
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Zoom: 125%' in t for t in host.texts()), host.texts())
        host.tap_label('Zoom: 125%')
        pump(host)
        zoomed_150_px = text_font_px(host, 'Wikipedia')
        self.assertGreater(zoomed_150_px, zoomed_px, '150 percent zoom enlarges layout text further')
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Zoom: 150%' in t for t in host.texts()), host.texts())
        self.assertIn('site=www.wikipedia.org zoom=150', (host.sandbox / 'settings.cfg').read_text())
        host.tap(*MENU)
        host.tap(*ADDRESS)
        host.type_text(other)
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Zoom: 100%' in t for t in host.texts()), host.texts())
        host.tap(*MENU)
        host.tap(*ADDRESS)
        host.type_text(PORTAL)
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Zoom: 150%' in t for t in host.texts()), host.texts())
        host2 = Host(ROOT, work, net=router(routes, requests))
        pump(host2)
        host2.tap(*MENU)
        host2.draw()
        self.assertTrue(any('Zoom: 150%' in t for t in host2.texts()), host2.texts())
        self.assertGreater(text_font_px(host2, 'Wikipedia'), base_px)

    def test_detailed_fonts_sample_fallback_splits_runs(self):
        page = (
            b'<html><head><title>Fonts</title></head><body><main>'
            b'<p>Hello\xe4\xb8\xad\xf0\x9f\x98\x80\xe2\x9d\xa4\xef\xb8\x8fend</p>'
            b'</main></body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            font_selector=detail_selector,
        )
        hello = find_text_call(host, 'Hello')
        cjk = find_text_call(host, '\u4e2d')
        emoji = find_text_call(host, '\U0001f600')
        heart = find_text_call(host, '\u2764\ufe0f')
        tail = find_text_call(host, 'end')
        self.assertEqual(font_field(hello, 'name'), 'Latin')
        self.assertEqual(font_field(cjk, 'name'), 'CJK')
        self.assertEqual(font_field(emoji, 'name'), 'Symbols')
        self.assertEqual(font_field(heart, 'name'), 'Symbols')
        self.assertEqual(font_field(tail, 'name'), 'Latin')
        self.assertEqual(font_field(hello, 'px'), 20)
        self.assertEqual(font_field(heart, 'line_height'), 32)
        width_hello = host.measure('medium', 'Hello', 20)
        self.assertEqual(int(cjk[1]) - int(hello[1]), width_hello)
        self.assertGreater(int(emoji[1]), int(cjk[1]))
        self.assertEqual(heart[1], emoji[1])
        self.assertIn('\U0001f600', emoji[3].decode('utf-8'))
        self.assertIn('\u2764\ufe0f', heart[3].decode('utf-8'))
        self.assertGreater(int(tail[1]), int(heart[1]))
        self.assertEqual(int(hello[2]), int(cjk[2]))

    def test_detailed_fonts_missing_glyph_falls_back_to_base(self):
        page = (
            b'<html><head><title>Missing</title></head><body><main>'
            b'<p>Hi \xd8\xa8 there</p></main></body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            font_selector=detail_selector,
        )
        arabic = find_text_call(host, '\u0628')
        self.assertEqual(font_field(arabic, 'name'), 'medium')
        texts = host.texts()
        self.assertTrue(any('Hi' in t for t in texts), texts)
        self.assertTrue(any('there' in t for t in texts), texts)

    def test_detailed_fonts_zoom_uses_scaled_sample_px(self):
        page = (
            b'<html><head><title>Zoom Fonts</title></head><body><main>'
            b'<p>Hello\xe4\xb8\xad\xf0\x9f\x98\x80</p>'
            b'</main></body></html>'
        )
        settings = settings_cfg() + 'site=m.wikipedia.com zoom=125\n'
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            settings=settings,
            font_selector=detail_selector,
        )
        hello = find_text_call(host, 'Hello')
        cjk = find_text_call(host, '\u4e2d')
        emoji = find_text_call(host, '\U0001f600')
        self.assertEqual(font_field(hello, 'px'), 25)
        self.assertEqual(font_field(hello, 'name'), 'Latin')
        self.assertEqual(font_field(cjk, 'px'), 25)
        self.assertEqual(font_field(cjk, 'name'), 'CJK')
        self.assertEqual(font_field(emoji, 'px'), 25)
        self.assertEqual(font_field(emoji, 'name'), 'Symbols')

    def test_detailed_fonts_rich_css_style_props_do_not_fake_faces(self):
        page = (
            b'<html><head><style>html,body{margin:0;padding:0}'
            b'p{margin:0;font-size:16px;font-weight:bold;font-style:italic;font-family:monospace}'
            b'</style></head><body><p>Styled\xe4\xb8\xad\xf0\x9f\x98\x80</p></body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            font_selector=detail_selector,
        )
        styled = find_text_call(host, 'Styled')
        cjk = find_text_call(host, '\u4e2d')
        emoji = find_text_call(host, '\U0001f600')
        self.assertEqual(font_field(styled, 'name'), 'Latin')
        self.assertEqual(font_field(cjk, 'name'), 'CJK')
        self.assertEqual(font_field(emoji, 'name'), 'Symbols')
        self.assertEqual(font_field(styled, 'px'), 20)
        self.assertEqual(font_field(cjk, 'px'), 20)
        self.assertEqual(font_field(emoji, 'px'), 20)

    def test_desktop_site_toggle_uses_desktop_ua_per_host_and_persists(self):
        seen = []
        other = 'https://example.org/desktop'
        routes = portal_routes({
            other: (
                200,
                b'<html><head><title>Other</title></head><body><main><p>Other desktop page</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-desktop-'))
        host = Host(ROOT, work, net=header_router(routes, seen))
        pump(host)
        self.assertIn('Opera Mini', request_header(seen, PORTAL, 'User-Agent') or '')
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        self.assertTrue(any('Mobile' == t for t in texts), texts)
        self.assertTrue(any('Desktop' == t for t in texts), texts)
        self.assertTrue(any('Text only' == t for t in texts), texts)
        host.tap_label('Desktop')
        pump(host)
        ua = request_header(seen, PORTAL, 'User-Agent') or ''
        self.assertIn('Mozilla', ua)
        self.assertNotIn('Opera Mini', ua)
        self.assertIn('site=www.wikipedia.org desktop=on', (host.sandbox / 'settings.cfg').read_text())
        host.tap(*MENU)
        host.draw()
        self.assertIsNotNone(host.find_text('Text only'))
        host.tap(*MENU)
        host.tap(*ADDRESS)
        host.type_text(other)
        pump(host)
        self.assertIn('Opera Mini', request_header(seen, other, 'User-Agent') or '')
        host.tap(*MENU)
        host.draw()
        host.tap_label('Mobile')
        host.tap(*ADDRESS)
        host.type_text(PORTAL)
        pump(host)
        ua = request_header(seen, PORTAL, 'User-Agent') or ''
        self.assertIn('Mozilla', ua)
        self.assertNotIn('Opera Mini', ua)
        host2 = Host(ROOT, work, net=header_router(routes, seen))
        pump(host2)
        ua = request_header(seen, PORTAL, 'User-Agent') or ''
        self.assertIn('Mozilla', ua)
        self.assertNotIn('Opera Mini', ua)
        host2.tap(*MENU)
        host2.draw()
        self.assertTrue(all(host2.find_text(label) for label in ('Mobile', 'Desktop', 'Text only')))
        host2.tap_label('Mobile')
        pump(host2)
        ua = request_header(seen, PORTAL, 'User-Agent') or ''
        self.assertIn('Opera Mini', ua)
        self.assertNotIn('Mozilla', ua)
        self.assertNotIn('site=www.wikipedia.org', (host2.sandbox / 'settings.cfg').read_text())

    def test_desktop_site_renders_wide_viewport_and_scrolls_horizontally(self):
        page = ('<html><head><title>Wide desktop</title></head><body><main><p>'
                + ('word ' * 120)
                + '</p></main></body></html>').encode()
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        mobile_calls = text_calls(host)
        mobile_lines = [c[3].decode() for c in mobile_calls if c[3].decode().startswith('word ')]
        self.assertTrue(mobile_lines)
        self.assertLessEqual(max(len(line) for line in mobile_lines), 48)

        host.tap(*MENU)
        host.draw()
        host.tap_label('Desktop')
        pump(host)
        host.draw()
        desktop_calls = text_calls(host)
        desktop_lines = [c[3].decode() for c in desktop_calls if c[3].decode().startswith('word ')]
        self.assertTrue(desktop_lines)
        self.assertGreater(max(len(line) for line in desktop_lines), 70, 'desktop wraps at a wider viewport')

        content = next(c for c in desktop_calls if b'word word' in c[3])
        before_x = int(content[1])
        host.fire('pointer', 'down', 400, 400)
        host.fire('pointer', 'move', 200, 400)
        host.fire('pointer', 'up', 200, 400, 'tap')
        host.draw()
        dragged = next(c for c in text_calls(host) if b'word word' in c[3])
        self.assertLess(int(dragged[1]), before_x - 100, 'horizontal drag pans the desktop viewport')
        host.fire('pointer', 'down', 400, 400)
        host.fire('pointer', 'up', 100, 400, 'swipe')
        host.draw()
        swiped = next(c for c in text_calls(host) if b'word word' in c[3])
        self.assertLess(int(swiped[1]), int(dragged[1]) - 100, 'horizontal swipe pans too')

        rich_work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-desktop-rich-'))
        rich_page = (
            b'<html><head><title>Wide box</title><style>'
            b'body{margin:0} #wide{width:1200px;height:80px;background:black}'
            b'</style></head><body><div id="wide"></div><p>Wide box text</p></body></html>'
        )
        rich = Host(ROOT, rich_work, net=router({HOME: (200, rich_page, {'content-type': 'text/html'})}))
        pump(rich)
        fill = lambda h: next(
            c for c in kinds(h, 'rect')
            if c[5] is not None and tget(c[5], 'fill', False)
            and int(c[2]) >= 64 and int(c[3]) > 400
        )
        self.assertEqual(int(fill(rich)[3]), 480, 'mobile rich layout scales the 1200px box into 480px')
        rich.tap(*MENU)
        rich.draw()
        rich.tap_label('Desktop')
        pump(rich)
        rich.draw()
        self.assertEqual(int(fill(rich)[3]), 1200, 'desktop rich layout keeps the 1200px box at full width')
        rich.fire('pointer', 'down', 400, 300)
        rich.fire('pointer', 'move', 200, 300)
        rich.fire('pointer', 'up', 200, 300, 'tap')
        rich.draw()
        self.assertLess(int(fill(rich)[1]), 0, 'rich desktop ops pan horizontally')

    def test_long_press_link_opens_menu_and_shares_link_qr(self):
        target = 'https://example.org/target'
        seen = []
        page = (
            b'<html><head><title>Links</title></head><body><main>'
            b'<p>Plain page text stays.</p>'
            b'<p>Go <a href="https://example.org/target">Example target</a> now.</p>'
            b'</main></body></html>'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            target: (
                200,
                b'<html><head><title>Target</title></head><body><main><p>Target destination</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        }
        host = boot(router(routes, seen))
        host.long_press(*text_position(host, 'Plain page text stays.'))
        host.draw()
        self.assertIsNone(host.find_text('Share link as QR'))
        long_press_link(host, 'Example target', 'target')
        texts = host.texts()
        self.assertIn('Share link as QR', texts)
        self.assertIn('Cancel', texts)
        self.assertNotIn('Target destination', texts)
        self.assertEqual(seen, [HOME])
        host.key('back')
        host.draw()
        self.assertIsNone(host.find_text('Share link as QR'))
        self.assertTrue(any('Plain page text stays.' in t for t in host.texts()))
        long_press_link(host, 'Example target', 'target')
        host.tap_label('Cancel')
        host.draw()
        self.assertIsNone(host.find_text('Share link as QR'))
        self.assertTrue(any('Plain page text stays.' in t for t in host.texts()))
        long_press_link(host, 'Example target', 'target')
        host.tap_label('Share link as QR')
        host.draw()
        texts = host.texts()
        self.assertIn('Share link', texts)
        self.assertIn(target, texts)
        self.assertNotIn(HOME, texts)
        self.assertTrue(any('open this link' in t for t in texts), texts)
        self.assertIn('Close', texts)
        qr_rects = [
            c
            for c in kinds(host, 'rect')
            if c[5] is not None and tget(c[5], 'fill', False) and tget(c[5], 'color') is None
        ]
        self.assertGreater(len(qr_rects), 50)
        host.tap_label('Close')
        host.draw()
        self.assertTrue(any('Plain page text stays.' in t for t in host.texts()))
        self.assertEqual(seen, [HOME])
        tap_link(host, 'Example target', 'target')
        pump(host)
        self.assertIn('Target destination', host.texts())
        self.assertIn(target, seen)

    def test_article_images_load_including_lua_webp_and_release(self):
        webp_bytes = webp(32, 32, 90)
        page = (b'<html><head><title>Gallery</title></head><body><main>'
                b'<p>Pictures</p>'
                b'<img src="https://cdn.example.org/a.jpg" width="250" height="163" alt="First">'
                b'<img src="https://cdn.example.org/b.webp" width="64" height="64" alt="Second">'
                b'</main></body></html>')
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://cdn.example.org/a.jpg': (200, jpeg(), {'content-type': 'image/jpeg'}),
            'https://cdn.example.org/b.webp': (200, webp_bytes, {'content-type': 'image/webp'}),
            'https://example.org/other': (200, b'<html><body><p>Other page</p></body></html>', {'content-type': 'text/html'}),
        }
        host = boot(router(routes))
        pump(host, 10000)
        self.assertIn('Pictures', host.texts())
        images = kinds(host, 'image')
        self.assertEqual(len(images), 2, [str(c) for c in images])
        self.assertEqual(len(host.live_images), 2)
        host.tap(*ADDRESS)
        host.type_text('https://example.org/other')
        pump(host)
        self.assertIn('Other page', host.texts())
        self.assertEqual(len(host.live_images), 0, 'old page images are released')
        self.assertEqual(len(kinds(host, 'image')), 0)

    def test_article_images_request_native_formats_for_png_thumbnails(self):
        native_png = png(120, 90)
        lossless = webp_lossless(32, 32, 90)
        accepts = []

        def native_route(url, headers, method='GET', payload=None):
            accept = headers.get('Accept', '')
            accepts.append(accept)
            if 'image/webp' in accept.lower():
                return 200, lossless, {'content-type': 'image/webp'}
            return 200, native_png, {'content-type': 'image/png'}

        page = (
            b'<html><head><title>Image formats</title></head><body><main>'
            b'<p>Pictures</p>'
            b'<img src="https://cdn.example.org/native.png" width="120" height="90" alt="Native">'
            b'</main></body></html>'
        )
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://cdn.example.org/native.png': native_route,
        }))
        pump(host, 10000)
        host.draw()
        self.assertEqual(len(kinds(host, 'image')), 1, host.texts())
        self.assertEqual(len(host.live_images), 1)
        self.assertEqual(len(accepts), 1)
        self.assertNotIn('image/webp', accepts[0].lower())

    def test_image_decodes_at_layout_size_and_accepts_over_128kb(self):
        big = noise_png(500, 400)
        self.assertGreater(len(big), 131072)
        page = (b'<html><head><title>Sized</title></head><body><main>'
                b'<img src="https://cdn.example.org/big.png" width="160" height="120" alt="Big">'
                b'</main></body></html>')
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://cdn.example.org/big.png': (200, big, {'content-type': 'image/png'}),
        }))
        pump(host, 10000)
        self.assertEqual(len(host.live_images), 1)
        key = next(iter(host.live_images))
        self.assertEqual(host.images[key].size, (150, 120))

    def test_image_limit_bounds_work_per_page(self):
        imgs = ''.join(f'<img src="https://img.example.org/{i}.png" width="120" height="80" alt="Pic {i}">'
                       for i in range(10))
        page = f'<html><head><title>Many</title></head><body><main><p>Many pictures</p>{imgs}</main></body></html>'.encode()
        routes = {HOME: (200, page, {'content-type': 'text/html'})}
        for i in range(10):
            routes[f'https://img.example.org/{i}.png'] = (200, png(120, 80), {'content-type': 'image/png'})
        host = boot(router(routes))
        pump(host, 10000)
        shown = len(kinds(host, 'image'))
        self.assertLessEqual(shown, 6, 'only a few images render')
        self.assertLessEqual(len(host.live_images), 8, 'host runtime image budget respected')

    def test_scroll_during_page_load_persists_after_ready(self):
        paragraphs = ''.join(
            f'<p>Scroll load paragraph {i} with enough words to wrap across lines while loading.</p>'
            for i in range(420)
        )
        page = f'<html><head><title>Scroll load</title></head><body><main>{paragraphs}</main></body></html>'.encode()
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-scroll-load-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router({HOME: (200, page, {'content-type': 'text/html'})}))
        scrolled = None
        for _ in range(4000):
            loading = bool(host.L.eval('function() return rawget(_G,"_INK_SHARED").STATE.loading end')())
            total = int(host.L.eval(
                'function() local d=rawget(_G,"_INK_SHARED").STATE.doc; return (d and d.total_lines) or 0 end'
            )())
            if not loading:
                break
            if total >= 140 and scrolled is None:
                host.key('right')
                host.key('right')
                host.key('right')
                value = int(host.L.eval('function() return rawget(_G,"_INK_SHARED").STATE.scroll end')())
                if value > 0:
                    scrolled = value
            host.advance(10)
        self.assertIsNotNone(scrolled, 'partial loading window accepted user scroll')
        self.assertFalse(bool(host.L.eval('function() return rawget(_G,"_INK_SHARED").STATE.loading end')()))
        final_scroll = int(host.L.eval('function() return rawget(_G,"_INK_SHARED").STATE.scroll end')())
        self.assertEqual(final_scroll, scrolled, 'scroll position survives load completion')
        texts = host.texts()
        self.assertFalse(any(t.startswith('Scroll load paragraph 0 ') for t in texts), texts[:6])
        self.assertTrue(any(t.startswith('Scroll load paragraph ') for t in texts), texts[:6])

    def test_scroll_by_swipe_and_drag(self):
        paras = ''.join(f'<p>Paragraph number {i} with enough words to be visible.</p>' for i in range(80))
        page = f'<html><head><title>Long page</title></head><body><main>{paras}</main></body></html>'.encode()
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        text0 = host.texts()
        self.assertTrue(any('Paragraph number 0 ' in t for t in text0), text0)
        swipe(host, -500)
        text1 = host.texts()
        self.assertFalse(any('Paragraph number 0 ' in t for t in text1), text1)
        self.assertNotEqual(text0, text1)
        host.fire('pointer', 'down', 240, 500)
        host.fire('pointer', 'move', 240, 400)
        host.fire('pointer', 'up', 240, 400, 'tap')
        host.draw()
        text2 = host.texts()
        self.assertNotEqual(text1, text2, 'drag scrolls the document')

    def test_side_buttons_scroll_page_and_settings_panels(self):
        paras = ''.join(f'<p>Paragraph number {i} with enough words to be visible.</p>' for i in range(80))
        page = f'<html><head><title>Long page</title></head><body><main>{paras}</main></body></html>'.encode()
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        top = host.texts()
        self.assertTrue(any('Paragraph number 0 ' in t for t in top), top)
        host.fire('key', None, key='down', state='down')
        down = host.texts()
        self.assertNotEqual(down, top)
        self.assertFalse(any('Paragraph number 0 ' in t for t in down), down)
        host.fire('key', 'down', key='down', state='down')
        self.assertEqual(host.texts(), down, 'key phase down does not double-scroll')
        host.fire('key', 'up', key='down')
        self.assertNotEqual(host.texts(), down, 'key phase up scrolls on the harness shape')
        host.fire('key', None, key='up', state='down')
        host.fire('key', None, key='left', state='down')
        self.assertEqual(host.texts(), top, 'up/left side events scroll back to the top')

        small_work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-side-scroll-'))
        small = Host(ROOT, small_work, net=router(portal_routes()), height=500)
        pump(small)
        small.tap(*MENU)
        small.draw()
        small.tap_label('Settings')
        small.draw()
        small.tap_label('Ad blocking')
        small.draw()
        before = small.find_text('URL whitelist')[1]
        small.fire('key', None, key='down', state='down')
        small.draw()
        after = small.find_text('URL whitelist')[1]
        self.assertLess(after, before - 20, 'side button scrolls the adblock submenu')
        small.fire('key', None, key='up', state='down')
        small.draw()
        self.assertGreater(small.find_text('URL whitelist')[1], after + 20, 'side button scrolls back up')
        small.tap_label('Back')
        small.draw()
        small.tap_label('Done')
        small.draw()
        self.assertIsNone(small.pending_input)

    def test_history_menu_screen_persists_and_clears_on_sd(self):
        other = 'https://example.org/history-target'
        routes = portal_routes({
            other: (
                200,
                b'<html><head><title>Other saved page</title></head><body><main>'
                b'<p>Target body text</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-history-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        host.tap(*ADDRESS)
        host.type_text(other)
        pump(host)
        self.assertIn('Target body text', host.texts())
        history_file = host.sandbox / 'history.txt'
        self.assertTrue(history_file.exists(), 'history is persisted on the SD card')
        stored = history_file.read_text()
        self.assertIn('https://example.org/history-target\tOther saved page', stored)

        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('History' == t for t in host.texts()), host.texts())
        host.tap_label('History')
        host.draw()
        texts = host.texts()
        self.assertIn('Other saved page', texts)
        self.assertIn(other, texts)
        host.tap_label('Other saved page')
        pump(host)
        self.assertIn('Target body text', host.texts())

        host.leave()
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('History')
        host2.draw()
        self.assertIn('Other saved page', host2.texts(), 'history survives relaunch from SD card')
        host2.tap_label('Clear history')
        host2.draw()
        self.assertIn('No history yet', host2.texts())
        self.assertFalse(history_file.exists(), 'clear history removes the SD file')
        host2.tap_label('Back')
        host2.draw()
        self.assertIn('The Free Encyclopedia', host2.texts())

    def test_bookmarks_add_screen_persist_duplicate_and_clear(self):
        target = 'https://example.org/saved-target'
        routes = portal_routes({
            target: (
                200,
                b'<html><head><title>Saved target</title></head><body><main>'
                b'<p>Bookmarked target body</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-bookmarks-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Add bookmark' in t for t in host.texts()), host.texts())
        host.tap_label('Add bookmark')
        host.draw()
        self.assertTrue(any('Bookmark added' in t for t in host.toasts), host.toasts)
        bookmark_file = host.sandbox / 'bookmarks.txt'
        self.assertTrue(bookmark_file.exists(), 'bookmark persists on SD card')
        self.assertIn('https://www.wikipedia.org/\tWikipedia', bookmark_file.read_text())

        host.tap(*MENU)
        host.tap(*ADDRESS)
        host.type_text(target)
        pump(host)
        self.assertIn('Bookmarked target body', host.texts())
        host.tap(*MENU)
        host.draw()
        host.tap_label('Add bookmark')
        host.draw()
        self.assertTrue(any('Bookmark added' in t for t in host.toasts), host.toasts)
        self.assertIn('https://example.org/saved-target\tSaved target', bookmark_file.read_text())

        host.tap(*MENU)
        host.draw()
        host.tap_label('Bookmarks')
        host.draw()
        texts = host.texts()
        self.assertIn('Bookmarks', texts)
        self.assertIn('Saved target', texts)
        self.assertIn(target, texts)
        self.assertIn('Wikipedia', texts)
        self.assertNotIn('Clear bookmarks', texts, 'bookmarks screen has no clear-all action')
        self.assertIn('Remove', texts, 'bookmark rows have a remove control')
        host.tap_label('Saved target')
        pump(host)
        self.assertIn('Bookmarked target body', host.texts())

        host.tap(*MENU)
        host.draw()
        host.tap_label('Add bookmark')
        host.draw()
        self.assertTrue(any('Already bookmarked' in t for t in host.toasts), host.toasts)
        self.assertEqual(bookmark_file.read_text().count('saved-target'), 1, 'duplicate bookmark not stored twice')

        host.leave()
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('Bookmarks')
        host2.draw()
        self.assertIn('Saved target', host2.texts(), 'bookmarks survive relaunch from SD card')
        self.assertNotIn('Clear bookmarks', host2.texts(), 'no clear-all bookmarks option')
        host2.tap_label('Remove')
        host2.draw()
        self.assertTrue(any('Bookmark removed' in t for t in host2.toasts), host2.toasts)
        self.assertNotIn('Saved target', host2.texts(), 'removed bookmark disappears')
        self.assertIn('Wikipedia', host2.texts(), 'other bookmarks remain')
        self.assertIn('https://www.wikipedia.org/', bookmark_file.read_text())
        self.assertNotIn('saved-target', bookmark_file.read_text())
        host2.tap_label('Remove')
        host2.draw()
        self.assertIn('No bookmarks yet', host2.texts())
        self.assertFalse(bookmark_file.exists(), 'removing the last bookmark removes the SD file')
        host2.tap_label('Back')
        host2.draw()
        self.assertIn('The Free Encyclopedia', host2.texts())

        error_host = boot(router({HOME: (500, b'boom', {})}))
        error_host.tap(*MENU)
        error_host.draw()
        error_host.tap_label('Add bookmark')
        error_host.draw()
        self.assertTrue(any('No page to bookmark' in t for t in error_host.toasts), error_host.toasts)

    def test_large_scripted_page_rewrite_survives_bounded_writes(self):
        page = (
            b'<html><head><title>Big</title></head><body>'
            b'<main><p>Big page survives rewrite</p></main>'
            b'<script>document.title="Big ready";</script>'
            b'<style>/*' + b'a' * 210000 + b'*/</style></body></html>'
        )

        class BoundedWriteHost(Host):
            def storage_write(self, name, data):
                if len(data) > 65536:
                    key = name.decode() if isinstance(name, bytes) else name
                    self.sandbox_path(key).write_bytes(b'')
                    return False
                return super().storage_write(name, data)

            def storage_append(self, name, data):
                if len(data) > 65536:
                    return False
                return super().storage_append(name, data)

        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-big-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = BoundedWriteHost(ROOT, work, net=router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host, 5000)
        texts = host.texts()
        self.assertTrue(any('Big page survives rewrite' in t for t in texts), texts)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: ready', log)
        self.assertNotIn('page: failed', log)

    def test_pages_larger_than_two_megabytes_load(self):
        padding = b'<!-- ' + (b'x' * (2 * 1024 * 1024 + 2048)) + b' -->'
        page = (
            b'<html><head><title>Large bytes</title></head><body>'
            + padding
            + b'<main><p>Large byte page loaded</p></main></body></html>'
        )
        self.assertGreater(len(page), 2 * 1024 * 1024)
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-bigbytes-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host, 5000)
        texts = host.texts()
        self.assertTrue(any('Large byte page loaded' in t for t in texts), texts)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: ready', log)

    def test_loading_dots_animate_and_stop_after_page_ready(self):
        host = boot(router(portal_routes()))
        host.net_busy = 50
        host.tap(*ADDRESS)
        host.type_text(HOME)
        texts = host.texts()
        self.assertIn('Loading.', texts)
        host.advance(260)
        host.draw()
        self.assertIn('Loading..', host.texts())
        host.advance(260)
        host.draw()
        self.assertIn('Loading...', host.texts())
        host.net_busy = 0
        pump(host, 5000)
        texts = host.texts()
        self.assertFalse(any(t.startswith('Loading') for t in texts), texts)
        self.assertTrue(any('The Free Encyclopedia' in t for t in texts), texts)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: ready', log)
        self.assertIn('page: settled', log)

    def test_error_and_retry(self):
        state = {'fail': True}

        def home(url, headers, method='GET', payload=None):
            if state['fail']:
                return 500, b'boom', {}
            return 200, b'<html><head><title>Recovered</title></head><body><p>Recovered page</p></body></html>', {
                'content-type': 'text/html'
            }

        host = boot(router({HOME: home}))
        self.assertTrue(any('HTTP 500' in t for t in host.texts()), host.texts())
        state['fail'] = False
        host.tap_label('Retry')
        pump(host)
        self.assertIn('Recovered page', host.texts())

    def test_non_html_content_downloads_instead_of_error(self):
        data = jpeg()
        host = boot(router({HOME: (200, data, {'content-type': 'image/jpeg'})}))
        texts = host.texts()
        self.assertIn('Download saved', texts)
        self.assertIn('download.jpg', texts)
        self.assertEqual((host.sandbox / 'download.jpg').read_bytes(), data)
        self.assertEqual(sandbox_names(host), ['download.jpg'])

    def test_download_attribute_saves_file_and_banner_dismisses(self):
        requests = []
        pdf = b'%PDF-1.4\n' + b'download body\n' * 200
        page = (b'<html><head><title>Downloads</title></head><body><main>'
                b'<p>Download page</p>'
                b'<p><a href="/files/report.pdf" download="Q1 report.pdf">Get report</a></p>'
                b'</main></body></html>')
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/files/report.pdf': (
                200, pdf, {'content-type': 'application/pdf'}),
        }, requests))
        tap_link(host, 'Get report')
        pump(host)
        texts = host.texts()
        self.assertIn('Download page', texts)
        self.assertTrue(any('Saved Q1_report.pdf' in t for t in texts), texts)
        self.assertEqual((host.sandbox / 'Q1_report.pdf').read_bytes(), pdf)
        self.assertEqual(sandbox_names(host), ['Q1_report.pdf'])
        self.assertIn('https://m.wikipedia.com/files/report.pdf', requests)
        host.tap_label('Saved Q1_report.pdf')
        host.draw()
        self.assertFalse(any('Saved Q1_report.pdf' in t for t in host.texts()), host.texts())

    def test_navigation_attachment_and_binary_responses_save_instead_of_error(self):
        page = (b'<html><head><title>Start page</title></head><body><main>'
                b'<p>Start page content</p>'
                b'<p><a href="/attachment">Attachment page</a></p>'
                b'<p><a href="/archive">Zip archive</a></p>'
                b'</main></body></html>')
        attachment = b'<html><body><p>Downloaded markup</p></body></html>'
        archive = b'PK\x03\x04' + b'zip payload' * 100
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/attachment': (
                200, attachment,
                {'content-type': 'text/html', 'content-disposition': 'attachment; filename="../notes page.html"'}),
            'https://m.wikipedia.com/archive': (
                200, archive, {'content-type': 'application/zip'}),
        }))
        tap_link(host, 'Attachment page')
        pump(host)
        texts = host.texts()
        self.assertIn('Start page content', texts)
        self.assertFalse(any('Could not open' in t for t in texts), texts)
        self.assertFalse(any('Downloaded markup' in t for t in texts), texts)
        self.assertTrue(any('Saved notes_page.html' in t for t in texts), texts)
        self.assertEqual((host.sandbox / 'notes_page.html').read_bytes(), attachment)
        host.tap_label('Saved notes_page.html')
        host.draw()
        tap_link(host, 'Zip archive')
        pump(host)
        texts = host.texts()
        self.assertIn('Start page content', texts)
        self.assertTrue(any('Saved archive.zip' in t for t in texts), texts)
        self.assertEqual((host.sandbox / 'archive.zip').read_bytes(), archive)
        self.assertEqual(sandbox_names(host), ['archive.zip', 'notes_page.html'])

    def test_form_post_attachment_saves_response(self):
        posts = []
        page = (b'<html><head><title>Form page</title></head><body><main>'
                b'<p>Form page content</p>'
                b'<form action="/export" method="post">'
                b'<input name="q" placeholder="Query">'
                b'</form></main></body></html>')
        result = b'column,value\nalpha,1\n'

        def export(url, headers, method='GET', payload=None):
            posts.append((url, method, payload))
            return 200, result, {
                'content-type': 'text/csv',
                'content-disposition': 'attachment; filename="result.csv"',
            }

        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/export': export,
        }))
        host.tap_label('Query')
        host.type_text('alpha')
        pump(host)
        self.assertEqual(len(posts), 1)
        self.assertEqual(posts[0][0], 'https://m.wikipedia.com/export')
        self.assertEqual(posts[0][1], 'POST')
        self.assertIn(b'q=alpha', posts[0][2])
        texts = host.texts()
        self.assertIn('Form page content', texts)
        self.assertTrue(any('Saved result.csv' in t for t in texts), texts)
        self.assertEqual((host.sandbox / 'result.csv').read_bytes(), result)

    def test_download_url_filename_and_content_disposition_sanitized(self):
        page = (b'<html><head><title>Names</title></head><body><main>'
                b'<p><a href="/files/Guide%20One.pdf" download>Guide</a></p>'
                b'<p><a href="/evil">Evil</a></p>'
                b'</main></body></html>')
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/files/Guide%20One.pdf': (
                200, b'guide', {'content-type': 'application/pdf'}),
            'https://m.wikipedia.com/evil': (
                200, b'evil', {'content-type': 'application/zip',
                               'content-disposition': 'attachment; filename="../../evil name.zip"'}),
        }))
        tap_link(host, 'Guide')
        pump(host)
        self.assertTrue(any('Saved Guide_One.pdf' in t for t in host.texts()), host.texts())
        self.assertEqual((host.sandbox / 'Guide_One.pdf').read_bytes(), b'guide')
        host.tap_label('Saved Guide_One.pdf')
        host.draw()
        tap_link(host, 'Evil')
        pump(host)
        self.assertTrue(any('Saved evil_name.zip' in t for t in host.texts()), host.texts())
        self.assertEqual((host.sandbox / 'evil_name.zip').read_bytes(), b'evil')
        self.assertEqual(sandbox_names(host), ['Guide_One.pdf', 'evil_name.zip'])
        self.assertEqual(list(host.workdir.glob('*.zip')), [])

    def test_download_size_cap_reports_error_and_cleans_temp(self):
        page = (b'<html><head><title>Cap</title></head><body><main>'
                b'<p>Cap page</p>'
                b'<p><a href="/huge">Huge navigation</a></p>'
                b'<p><a href="/huge" download="huge.bin">Huge download</a></p>'
                b'</main></body></html>')
        huge = b'x' * (8 * 1024 * 1024 + 1)
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/huge': (
                200, huge, {'content-type': 'application/octet-stream'}),
        }))
        tap_link(host, 'Huge navigation')
        pump(host)
        texts = host.texts()
        self.assertIn('Cap page', texts)
        self.assertTrue(any('too large' in t for t in texts), texts)
        self.assertEqual(sandbox_names(host), [])
        host.tap_label('Download failed')
        host.draw()
        tap_link(host, 'Huge download')
        pump(host)
        texts = host.texts()
        self.assertIn('Cap page', texts)
        self.assertTrue(any('too large' in t for t in texts), texts)
        self.assertEqual(sandbox_names(host), [])

    def test_download_cancel_removes_partial_file_and_temp(self):
        page = (b'<html><head><title>Cancel</title></head><body><main>'
                b'<p>Cancel page</p>'
                b'<p><a href="/large.bin" download>Large file</a></p>'
                b'</main></body></html>')
        payload = b'a' * (3 * 1024 * 1024)
        host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/large.bin': (
                200, payload, {'content-type': 'application/octet-stream'}),
        }))
        tap_link(host, 'Large file')
        host.draw()
        self.assertTrue(any('Downloading' in t for t in host.texts()), host.texts())
        host.tap_label('Downloading')
        pump(host)
        self.assertTrue(any('Download cancelled' in t for t in host.texts()), host.texts())
        self.assertEqual(sandbox_names(host), [])

    def test_save_page_menu_action_saves_current_html(self):
        host = boot(router(portal_routes()))
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Save page' in t for t in host.texts()), host.texts())
        host.tap_label('Save page')
        pump(host)
        texts = host.texts()
        self.assertTrue(any('Saved Wikipedia.html' in t for t in texts), texts)
        self.assertIn('Wikipedia', texts)
        self.assertEqual((host.sandbox / 'Wikipedia.html').read_bytes(), fixture('portal.html'))

    def test_dark_host_keeps_images_original(self):
        host = boot(router(portal_routes()), dark=True)
        host.draw()
        images = kinds(host, 'image')
        self.assertTrue(images)
        self.assertTrue(images[0][4][b'invert'], 'image asks host not to invert in dark mode')
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'dark.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((4, 2)), 0, 'dark background follows host')

    def test_script_style_and_malformed_markup(self):
        page = b'''<!doctype html><html><head><title>Stress</title>
<style>.hidden{display:none} p{text-align:left}</style>
<script>if (a < b) { document.write("<main>fake</main>"); }</script>
</head><body><main><!-- comment <p>ignored</p> --><h1>Stress page</h1>
<div class="hidden">Hidden <div>nested</div></div>
<p>Visible <b>bold <i>italic</b> tail</i> &amp; entity</p>
<pre>  code
line</pre></main></body></html>'''
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        texts = host.texts()
        self.assertIn('Stress page', texts)
        self.assertTrue(any('Visible bold italic tail & entity' in t for t in texts), texts)
        self.assertFalse(any('Hidden' in t or 'ignored' in t or 'fake' in t for t in texts), texts)

    def test_inline_script_updates_dom_and_links(self):
        page = b'''<html><head><title>Before</title></head><body><main>
<h1 id="h">Original</h1><div id="out"></div><a id="link" href="#">Link</a></main>
<script>
document.title = 'After JS';
document.getElementById('h').textContent = 'Changed by JS';
var out = document.getElementById('out');
for (var i = 0; i < 3; i++) {
  var p = document.createElement('p');
  p.textContent = 'Item ' + i;
  out.appendChild(p);
}
document.getElementById('link').setAttribute('href', 'https://js.example/next');
</script></body></html>'''
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://js.example/next': (200, b'<html><body><p>Next page</p></body></html>', {'content-type': 'text/html'}),
        }
        host = boot(router(routes))
        texts = host.texts()
        self.assertIn('Changed by JS', texts)
        for i in range(3):
            self.assertIn(f'Item {i}', texts)
        self.assertNotIn('Original', texts)
        tap_link(host, 'Link')
        pump(host)
        self.assertIn('Next page', host.texts())

    def test_external_script_crossing_chunk_boundary_runs(self):
        prefix = b'<html><head><title>Boundary</title></head><body><main><p id="out">wait</p></main><!--'
        pad = b'x' * (32759 - len(prefix) - 3)
        page = (
            prefix + pad + b'--><script src="/late.js"></script></body></html>'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/late.js': (
                200,
                b'document.getElementById("out").textContent = "late script ran";',
                {'content-type': 'application/javascript'},
            ),
        }
        host = boot(router(routes))
        pump(host)
        self.assertIn('late script ran', host.texts())

    def test_script_after_scan_window_is_skipped(self):
        page = (
            b'<html><head><title>Late script</title></head><body><main>'
            b'<p id="out">static late content</p></main><!--'
            + b'x' * 70000
            + b'--><script>document.getElementById("out").textContent = "changed";</script></body></html>'
        )
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        self.assertIn('static late content', host.texts())
        self.assertNotIn('changed', host.texts())
        self.assertNotIn('lazy_js', host.requires)
        self.assertNotIn('lazy_doc', host.requires)

    def test_large_scripted_page_skips_js_and_rich_layout(self):
        page = (
            b'<html><head><title>Large scripted</title>'
            b'<style>#box{width:120px;height:40px;background:#36c;position:relative}</style>'
            b'</head><body><main><p id="out">static large</p>'
            b'<script>document.getElementById("out").textContent = "script ran";</script><!--'
            + b'x' * 204800
            + b'--><p>after filler</p></main></body></html>'
        )
        self.assertGreater(len(page), 196608)
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        self.assertIn('static large', host.texts())
        self.assertFalse(any('script ran' in t for t in host.texts()), host.texts())
        self.assertNotIn('lazy_doc', host.requires)
        self.assertNotIn('lazy_js', host.requires)
        self.assertNotIn('lazy_web', host.requires)

    def test_script_beyond_dom_node_cap_skips_js_runtime(self):
        page = (
            b'<html><head><title>Dense</title></head><body><main>'
            + b'<div></div>' * 3600
            + b'<p>dense page text</p><script>document.title = "late";</script>'
            b'</main></body></html>'
        )
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        self.assertIn('dense page text', host.texts())
        self.assertIn('lazy_doc', host.requires)
        self.assertNotIn('lazy_js', host.requires)

    def test_missing_js_module_falls_back_to_static_page(self):
        page = (
            b'<html><head><title>Fallback</title></head><body><main>'
            b'<p id="out">static fallback</p></main>'
            b'<script>document.getElementById("out").textContent = "js changed";</script>'
            b'</body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            settings=settings_cfg(log='debug'),
            fail_requires={'lazy_js'},
        )
        texts = host.texts()
        self.assertIn('static fallback', texts)
        self.assertNotIn('js changed', texts)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('script module unavailable', log)

    def test_streaming_css_flat_engine_bounded_peak_heap(self):
        rules = []
        for i in range(240):
            if i % 4 == 0:
                rules.append(f'.c{i} {{ color: #333; font-size: {12 + (i % 12)}px }}')
            elif i % 4 == 1:
                rules.append(f'.c{i} {{ text-align: {"left" if i % 8 == 1 else "right"}; display: inline }}')
            elif i % 4 == 2:
                rules.append(f'.wrap .c{i} {{ text-decoration: underline; color: #555 }}')
            else:
                rules.append(f'.wrap > span.c{i} {{ font-size: {14 + (i % 10)}px; color: #333 }}')
        paragraphs = ''.join(
            f'<p class="c{i % 240}">Row {i} with '
            f'<span class="c{(i + 1) % 240}">styled inline text</span> and words.</p>'
            for i in range(600)
        )
        page = (
            '<html><head><title>Flat CSS</title><style>'
            + ''.join(rules)
            + '</style></head><body><main><div class="wrap">'
            + paragraphs
            + '</div></main></body></html>'
        ).encode()
        blank = b'<html><body><main><p>blank</p></main></body></html>'
        settings = settings_cfg(log='debug')
        blank_work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-css-blank-'))
        (blank_work / 'app').mkdir(parents=True, exist_ok=True)
        (blank_work / 'app' / 'settings.cfg').write_text(settings)
        blank_host = Host(ROOT, blank_work, net=router({HOME: (200, blank, {'content-type': 'text/html'})}))
        pump(blank_host)
        base = blank_host.lua_gc()
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-css-flat-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings)
        host = Host(ROOT, work, net=router({HOME: (200, page, {'content-type': 'text/html'})}))
        peak = host.lua_gc()
        for _ in range(2000):
            host.advance(1)
            heap = host.lua_gc()
            if heap > peak:
                peak = heap
            if not host.L.eval(
                'function() return rawget(_G,"_INK_SHARED").STATE.loading end'
            )():
                break
        self.assertTrue(any('Row 0 ' in t for t in host.texts()))
        self.assertNotIn('lazy_web', host.requires, 'mobile CSS stays on the streaming path')
        self.assertNotIn('lazy_js', host.requires)
        self.assertIn('lazy_page_store', host.requires)
        self.assertLess(peak - base, 520 * 1024, 'streaming CSS peak heap stays bounded')
        info = host.L.eval(
            'function() local d=rawget(_G,"_INK_SHARED").STATE.doc; '
            'return table.concat({#d.lines, d.total_lines, d.store and 1 or 0}, ",") end'
        )()
        window, total, has_store = [int(x) for x in info.decode().split(',')]
        self.assertLessEqual(window, 240)
        self.assertGreaterEqual(total, 600)
        self.assertEqual(has_store, 1)
        for _ in range(80):
            if any('Row 599 ' in t for t in host.texts()):
                break
            host.key('right')
        self.assertTrue(any('Row 599 ' in t for t in host.texts()), host.texts())

    def test_streaming_css_keeps_default_readable_fonts(self):
        page = (
            b'<html><head><title>Readable CSS</title><style>'
            b'.tiny { font-size: 9px }'
            b'p { font-size: 10px }'
            b'</style></head><body><main>'
            b'<p class="tiny">Readable paragraph <span style="font-size: 8px">inline</span> text</p>'
            b'<h1 class="tiny">Readable heading</h1>'
            b'</main></body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            settings=settings_cfg(log='debug'),
        )
        texts = host.texts()
        self.assertTrue(any('Readable paragraph' in t for t in texts), texts)
        self.assertTrue(any('Readable heading' in t for t in texts), texts)
        self.assertEqual(text_font_px(host, 'Readable paragraph'), 20, 'paragraph keeps readable default size')
        self.assertEqual(text_font_px(host, 'inline'), 20, 'inline CSS font-size does not split paragraph')
        self.assertEqual(text_font_px(host, 'Readable heading'), 26, 'heading keeps default large size')
        self.assertNotIn('lazy_web', host.requires)

    def test_streaming_css_budget_overflow_falls_back_unstyled(self):
        overflow = '.styled { font-size: 32px }' + '.x { display: block }' * 1025
        body = ''.join(f'<p>Paragraph {i} survives CSS overflow.</p>' for i in range(6))
        page = (
            f'<html><head><title>Overflow</title><style>{overflow}</style></head>'
            f'<body><main><p class="styled">Styled text</p>{body}</main></body></html>'
        ).encode()
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            settings=settings_cfg(log='debug'),
        )
        texts = host.texts()
        self.assertIn('Styled text', texts)
        for i in range(6):
            self.assertTrue(any(f'Paragraph {i} survives CSS overflow.' in t for t in texts), texts)
        self.assertNotIn('lazy_web', host.requires)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('stylesheet budget exceeded, using unstyled streaming', log)
        self.assertIn('page: ready', log)

    def test_failed_rich_css_falls_back_to_streaming(self):
        page = (
            b'<html><head><style>html,body{margin:0;padding:0}'
            b'#box{width:120px;height:40px;background:#36c;color:#fff;position:relative}</style>'
            b'</head><body><div id="box">Stream fallback</div></body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            settings=settings_cfg(log='debug'),
            fail_requires={'lazy_web'},
        )
        self.assertIn('Stream fallback', host.texts())
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: ready', log)

    def test_multi_page_browsing_releases_lazy_modules_and_keeps_heap_bounded(self):
        simple = (
            b'<html><head><title>Simple</title></head><body><main>'
            b'<p>Simple page text</p></main></body></html>'
        )
        hn_script = (
            b'document.addEventListener("click", function () {});'
            b' var marker = new Map();'
        )
        dirty = (
            b'<html><body><main><p id="out">before text</p></main>'
            b'<script>document.getElementById("out").textContent = "after rerender";</script>'
            b'</body></html>'
        )
        host = boot(
            router({
                HOME: (200, simple, {'content-type': 'text/html'}),
                'https://news.ycombinator.com/': (
                    200,
                    fixture('hackernews.html'),
                    {'content-type': 'text/html'},
                ),
                'https://news.ycombinator.com/hn.js': (
                    200,
                    hn_script,
                    {'content-type': 'application/javascript'},
                ),
                'https://news.ycombinator.com/news.css': (200, b'', {'content-type': 'text/css'}),
                'https://dirty.example/': (200, dirty, {'content-type': 'text/html'}),
            })
        )

        def navigate(url):
            host.tap(*ADDRESS)
            host.type_text(url)
            pump(host)

        baseline = host.lua_gc()
        ceiling = baseline + 260 * 1024

        navigate('https://news.ycombinator.com/')
        self.assertTrue(any('Hacker News' in t for t in host.texts()))
        self.assertLess(host.lua_gc(), ceiling)
        self.assertEqual(host.requires.count('lazy_js'), 1)

        navigate(HOME)
        self.assertIn('Simple page text', host.texts())
        self.assertLess(host.lua_gc(), baseline + 200 * 1024)

        navigate('https://news.ycombinator.com/')
        self.assertTrue(any('Hacker News' in t for t in host.texts()))
        self.assertEqual(host.requires.count('lazy_js'), 2, 'lazy JS reloads after navigation')
        self.assertLess(host.lua_gc(), ceiling)

        host.tap(*RELOAD)
        pump(host)
        self.assertTrue(any('Hacker News' in t for t in host.texts()))
        self.assertEqual(host.requires.count('lazy_js'), 3)
        self.assertLess(host.lua_gc(), ceiling)

        navigate('https://dirty.example/')
        pump(host, 1000)
        self.assertIn('after rerender', host.texts())
        self.assertLess(host.lua_gc(), ceiling)

        navigate('https://news.ycombinator.com/')
        host.tap(*MENU)
        host.draw()
        host.tap_label('Text only')
        pump(host)
        self.assertIn('site=news.ycombinator.com mode=text', (host.sandbox / 'settings.cfg').read_text())
        self.assertTrue(any('Hacker News' in t for t in host.texts()))
        js_requires = host.requires.count('lazy_js')
        navigate(HOME)
        navigate('https://news.ycombinator.com/')
        self.assertTrue(any('Hacker News' in t for t in host.texts()))
        self.assertEqual(host.requires.count('lazy_js'), js_requires)
        self.assertLess(host.lua_gc(), ceiling)

    def test_cached_require_repeated_large_pages_release_spill_and_memory(self):
        paras = ''.join(
            f'<p>Cycle paragraph {i} with enough words to wrap over multiple lines and exercise spill storage.</p>'
            for i in range(520)
        )
        long_page = (
            '<html><head><title>Cycle long</title><style>.note{color:#333}</style></head><body><main>'
            f'<p class="note">Cycle header</p><img src="https://cdn.example.org/cycle.png" width="120" height="80" alt="Cycle">'
            f'{paras}</main></body></html>'
        ).encode()
        simple = b'<html><head><title>Simple</title></head><body><main><p>Simple cycle text</p></main></body></html>'
        routes = {
            HOME: (200, simple, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/long': (200, long_page, {'content-type': 'text/html'}),
            'https://cdn.example.org/cycle.png': (200, png(120, 80), {'content-type': 'image/png'}),
        }
        host = boot(router(routes), settings=settings_cfg(log='debug'), cache_requires=True)
        baseline = host.lua_gc()

        def navigate(url):
            host.tap(*ADDRESS)
            host.type_text(url)
            pump(host, 10000)

        navigate('https://m.wikipedia.com/long')
        first_ready = host.lua_gc()
        host.draw()
        self.assertTrue(kinds(host, 'image'), 'long page image decoded')
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: ready https://m.wikipedia.com/long', log)
        self.assertNotIn('parse failed', log)
        self.assertNotIn('not enough memory', log)
        self.assertEqual(len(list(host.sandbox.glob('*.lay'))), 1)
        for _ in range(2):
            navigate(HOME)
            navigate('https://m.wikipedia.com/long')
        self.assertLess(host.lua_gc(), first_ready + 96 * 1024, 'repeated cached-require loads stay bounded')
        navigate(HOME)
        self.assertEqual(list(host.sandbox.glob('*.lay')), [], 'spill file removed after navigation')
        self.assertLess(host.lua_gc(), baseline + 320 * 1024, 'page document released after navigation')
        log = (host.sandbox / 'browser.log').read_text()
        self.assertNotIn('parse failed', log)
        self.assertNotIn('task error', log)

    def test_heap_gate_skips_scripts_rich_and_large_images_then_allows_when_free(self):
        scripted = (
            b'<html><head><title>Script</title></head><body><main>'
            b'<p id="out">script placeholder</p></main><script>'
            b'document.getElementById("out").textContent = "script ran";'
            b'</script></body></html>'
        )
        rich = (
            b'<html><head><title>Rich</title><style>'
            b'#box{width:120px;height:40px;background:#36c;color:#fff;position:relative}'
            b'</style></head><body><main><div id="box">Rich box</div></main></body></html>'
        )
        image = (
            b'<html><head><title>Image</title></head><body><main>'
            b'<p>Photo below</p><img src="/pic.png" width="100" height="100" alt="Photo">'
            b'</main></body></html>'
        )
        host = boot(
            router({
                'https://m.wikipedia.com/script': (200, scripted, {'content-type': 'text/html'}),
                'https://m.wikipedia.com/rich': (200, rich, {'content-type': 'text/html'}),
                'https://m.wikipedia.com/image': (200, image, {'content-type': 'text/html'}),
                'https://m.wikipedia.com/pic.png': (200, png(100, 100), {'content-type': 'image/png'}),
            }),
            settings=settings_cfg(log='debug'),
        )
        navigate = lambda url: (host.tap(*ADDRESS), host.type_text(url), pump(host))
        host.heap_bytes = 620 * 1024
        navigate('https://m.wikipedia.com/script')
        self.assertIn('script placeholder', host.texts())
        self.assertNotIn('script ran', host.texts())
        self.assertNotIn('lazy_script', host.requires)
        self.assertNotIn('lazy_js', host.requires)
        self.assertIn('scripts skipped heap', (host.sandbox / 'browser.log').read_text())
        navigate('https://m.wikipedia.com/rich')
        self.assertIn('Rich box', host.texts())
        self.assertNotIn('lazy_web', host.requires)
        host.heap_bytes = 930 * 1024
        navigate('https://m.wikipedia.com/image')
        self.assertIn('Photo below', host.texts())
        self.assertFalse(any(c[0] == b'image' for c in host.calls()), host.texts())
        host.heap_bytes = 100 * 1024
        navigate('https://m.wikipedia.com/image')
        pump(host, 1000)
        host.draw()
        self.assertTrue(any(c[0] == b'image' for c in host.calls()), host.texts())
        navigate('https://m.wikipedia.com/script')
        self.assertIn('script ran', host.texts())
        self.assertIn('lazy_script', host.requires)
        self.assertIn('lazy_js', host.requires)
        navigate('https://m.wikipedia.com/rich')
        self.assertIn('Rich box', host.texts())
        self.assertIn('lazy_web', host.requires)

    def test_long_page_windowed_layout_scrolls_to_eof_with_bounded_window(self):
        parts = [b'<html><head><title>Long</title></head><body><main>']
        for i in range(320):
            parts.append(
                ('<p>Paragraph %d with enough words to wrap across the narrow screen and consume '
                 'layout lines. <a href="https://m.wikipedia.com/p%d">link %d</a></p>' % (i, i, i)).encode()
            )
        parts.append(b'</main></body></html>')
        host = boot(
            router({
                'https://m.wikipedia.com/long': (200, b''.join(parts), {'content-type': 'text/html'}),
                'https://m.wikipedia.com/p319': (
                    200,
                    b'<html><body><main><p>Tail page reached</p></main></body></html>',
                    {'content-type': 'text/html'},
                ),
            }),
            settings=settings_cfg(log='debug'),
        )
        host.tap(*ADDRESS)
        host.type_text('https://m.wikipedia.com/long')
        pump(host)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: ready https://m.wikipedia.com/long 960 lines', log)
        self.assertNotIn('page: truncated', log)
        info = host.L.eval(
            'function() local d=rawget(_G,"_INK_SHARED").STATE.doc; '
            'return table.concat({#d.lines, d.total_lines, d.window_stop, d.store and 1 or 0}, ",") end'
        )()
        window, total, stop, has_store = [int(x) for x in info.decode().split(',')]
        self.assertLessEqual(window, 120)
        self.assertEqual(total, 960)
        self.assertEqual(stop, 120)
        self.assertEqual(has_store, 1)
        store_name = sorted(p.name for p in host.sandbox.glob('*.lay'))
        self.assertEqual(len(store_name), 1)
        for _ in range(80):
            host.key('right')
            if any('Paragraph 319' in t for t in host.texts()):
                break
        self.assertTrue(any('Paragraph 319' in t for t in host.texts()), host.texts())
        self.assertTrue(any('link 319' in t for t in host.texts()), host.texts())
        for _ in range(80):
            host.key('left')
            if host.L.eval('function() return (rawget(_G,"_INK_SHARED").STATE.scroll or 0) <= 0 end')():
                break
        self.assertTrue(any('Paragraph 0 ' in t for t in host.texts()), host.texts())
        for _ in range(80):
            host.key('right')
        tap_link(host, 'layout lines. link 319', 'link 319')
        pump(host)
        self.assertTrue(any('Tail page reached' in t for t in host.texts()), host.texts())
        self.assertEqual(list(host.sandbox.glob('*.lay')), [], 'old layout spill removed on navigation')
        host.tap(*BACK)
        pump(host)
        self.assertTrue(any('Paragraph 319' in t for t in host.texts()), host.texts())
        self.assertTrue(list(host.sandbox.glob('*.lay')), 'restored long page recreates its spill store')
        navigate = lambda url: (host.tap(*ADDRESS), host.type_text(url), pump(host))
        navigate('https://m.wikipedia.com/')
        pump(host)
        self.assertEqual(list(host.sandbox.glob('*.lay')), [], 'layout spill removed after leaving page')

    def test_cached_require_multi_page_script_keeps_shared_values(self):
        first = (
            b'<html><head><title>First script</title></head><body><main>'
            b'<p id="out">wait</p></main><script>'
            b'document.getElementById("out").textContent = '
            b'"first " + document.getElementsByTagName("p").length;'
            b'</script></body></html>'
        )
        second = (
            b'<html><head><title>Second script</title></head><body><main>'
            b'<p id="out">wait</p></main><script>'
            b'localStorage.setItem("k", "v");'
            b'var m = new Map(); m.set("a", 1);'
            b'document.getElementById("out").textContent = '
            b'"stored " + localStorage.getItem("k") + " map " + m.get("a");'
            b'</script></body></html>'
        )
        static = (
            b'<html><head><title>Simple</title></head><body><main>'
            b'<p>Simple page text</p></main></body></html>'
        )
        host = boot(
            router({
                HOME: (200, first, {'content-type': 'text/html'}),
                'https://m.wikipedia.com/second': (200, second, {'content-type': 'text/html'}),
                'https://m.wikipedia.com/static': (200, static, {'content-type': 'text/html'}),
            }),
            cache_requires=True,
        )
        pump(host)
        self.assertIn('first 1', host.texts())
        self.assertEqual(host.requires.count('lazy_js'), 1)
        navigate = lambda url: (host.tap(*ADDRESS), host.type_text(url), pump(host))
        navigate('https://m.wikipedia.com/second')
        self.assertTrue(any('stored v map 1' in t for t in host.texts()), host.texts())
        self.assertEqual(host.requires.count('lazy_js'), 1, 'cached host require keeps lazy JS')
        self.assertEqual(host.requires.count('lazy_webjs'), 1)
        self.assertEqual(host.requires.count('lazy_js_extra'), 1)
        self.assertNotIn('runtime error', (host.sandbox / 'browser.log').read_text())
        navigate('https://m.wikipedia.com/static')
        self.assertIn('Simple page text', host.texts())
        navigate(HOME)
        self.assertIn('first 1', host.texts())
        self.assertEqual(host.requires.count('lazy_js'), 1)
        self.assertEqual(host.requires.count('lazy_webjs'), 1)

    def test_inline_data_uri_and_charset_scripts_stream_and_cleanup(self):
        big_comment = '/*' + ('x' * 66000) + '*/'
        page = (
            '<html><body><main>'
            '<p id="a">wait</p><p id="b">wait</p><p id="c">wait</p><p id="d">wait</p>'
            f'<script>{big_comment} document.getElementById("a").textContent = "inline stream";</script>'
            '<script src="data:text/javascript,document.getElementById(\'b\').textContent=\'data stream\';"></script>'
            '<script src="/latin.js"></script><script src="/bom.js"></script>'
            '</main></body></html>'
        ).encode()
        latin = (
            b'/*' + (b'\xe9' * 66000) + b'*/'
            b'document.getElementById("c").textContent = "caf\xe9";'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/latin.js': (
                200,
                latin,
                {'content-type': 'application/javascript; charset=windows-1252', 'etag': '"latin-1"'},
            ),
            'https://m.wikipedia.com/bom.js': (
                200,
                b'\xef\xbb\xbfdocument.getElementById("d").textContent = "bom stream";',
                {'content-type': 'application/javascript; charset=utf-8'},
            ),
        }
        host = boot(router(routes))
        pump(host)
        texts = host.texts()
        self.assertIn('inline stream', texts)
        self.assertIn('data stream', texts)
        self.assertIn('caf\u00e9', texts)
        self.assertIn('bom stream', texts)
        leftover = [name for name in sandbox_names(host) if name.endswith('.tmp')]
        self.assertEqual(leftover, [], leftover)

    def test_script_only_loads_needed_lazy_modules(self):
        page = (
            b'<html><head><title>Minimal JS</title></head><body><main>'
            b'<p id="out">wait</p></main><script>'
            b'var el = document.getElementById("out");'
            b'el.textContent = "ok " + document.getElementsByTagName("p").length;'
            b'document.addEventListener("click", function () {});'
            b'</script></body></html>'
        )
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host)
        self.assertIn('ok 1', host.texts())
        self.assertIn('lazy_doc', host.requires)
        self.assertIn('lazy_js', host.requires)
        self.assertIn('lazy_dom_events', host.requires)
        self.assertNotIn('lazy_dom_forms', host.requires)
        self.assertNotIn('lazy_dom_traversal', host.requires)
        self.assertNotIn('lazy_webjs', host.requires)
        self.assertNotIn('lazy_js_extra', host.requires)

    def test_rich_css_does_not_require_js_runtime(self):
        page = (
            b'<html><head><style>html,body{margin:0;padding:0}'
            b'#box{width:120px;height:40px;background:#36c;color:#fff;position:relative}</style>'
            b'</head><body><div id="box">Rich box</div></body></html>'
        )
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host)
        self.assertIn('Rich box', host.texts())
        self.assertIn('lazy_doc', host.requires)
        self.assertNotIn('lazy_js', host.requires)

    def test_script_cache_hits_across_hosts_without_recompiling(self):
        page = (
            b'<html><head><title>Cache</title></head><body><main>'
            b'<p id="a">wait</p><p id="b">wait</p></main>'
            b'<script>document.getElementById("a").textContent = "inline cached";</script>'
            b'<script src="/cache.js"></script></body></html>'
        )
        external = b'document.getElementById("b").textContent = "external cached";'
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/cache.js': (
                200,
                external,
                {'content-type': 'application/javascript', 'etag': '"cache-1"'},
            ),
        }
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-script-cache-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        texts = host.texts()
        self.assertIn('inline cached', texts)
        self.assertIn('external cached', texts)
        logfile = host.sandbox / 'browser.log'
        log1 = logfile.read_text()
        self.assertIn('script cache store', log1)
        self.assertIn('script cache store https://m.wikipedia.com/cache.js', log1)
        cache_files = sorted(p.name for p in host.sandbox.glob('jsc_*.bin'))
        self.assertGreaterEqual(len(cache_files), 2)
        self.assertTrue((host.sandbox / 'jscache.idx').exists())
        self.assertEqual(list(host.sandbox.glob('*.tmp')), [])
        index_before = (host.sandbox / 'jscache.idx').read_bytes()

        before = logfile.read_text()
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        texts2 = host2.texts()
        self.assertIn('inline cached', texts2)
        self.assertIn('external cached', texts2)
        tail = logfile.read_text()[len(before) :]
        self.assertEqual(tail.count('script cache hit'), 2, tail)
        self.assertIn('script cache meta hit https://m.wikipedia.com/cache.js', tail)
        self.assertNotIn('script cache miss', tail)
        self.assertNotIn('script cache store', tail)
        self.assertEqual(sorted(p.name for p in host2.sandbox.glob('jsc_*.bin')), cache_files)
        self.assertEqual((host2.sandbox / 'jscache.idx').read_bytes(), index_before)

    def test_corrupted_script_cache_falls_back_to_compile(self):
        page = (
            b'<html><head><title>Cache fallback</title></head><body><main>'
            b'<p id="out">wait</p></main><script>'
            b'document.getElementById("out").textContent = "cache fallback ok";'
            b'</script></body></html>'
        )
        routes = {HOME: (200, page, {'content-type': 'text/html'})}
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-script-badcache-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        self.assertIn('cache fallback ok', host.texts())
        entries = list(host.sandbox.glob('jsc_*.bin'))
        self.assertEqual(len(entries), 1)
        data = entries[0].read_bytes()
        entries[0].write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
        logfile = host.sandbox / 'browser.log'
        before = logfile.read_text()
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        self.assertIn('cache fallback ok', host2.texts())
        tail = logfile.read_text()[len(before) :]
        self.assertIn('script cache miss', tail)
        self.assertIn('script cache store', tail)
        self.assertNotIn('cache hit', tail)
        self.assertEqual(list(host2.sandbox.glob('*.tmp')), [])
        self.assertEqual(entries[0].read_bytes()[:4], b'IJC1')

        (host2.sandbox / 'jscache.idx').write_text('corrupt index\n')
        before = logfile.read_text()
        host3 = Host(ROOT, work, net=router(routes))
        pump(host3)
        self.assertIn('cache fallback ok', host3.texts())
        tail = logfile.read_text()[len(before) :]
        self.assertIn('script cache miss', tail)
        self.assertIn('script cache store', tail)
        self.assertTrue((host3.sandbox / 'jscache.idx').read_text().startswith('IJC1\t1'))
        self.assertEqual(len(list(host3.sandbox.glob('jsc_*.bin'))), 1)
        self.assertEqual(list(host3.sandbox.glob('*.tmp')), [])

    def test_script_cache_prunes_entries_over_cap(self):
        routes = {
            HOME: (
                200,
                b'<html><head><title>Home</title></head><body><main>'
                b'<p>Cache home</p></main></body></html>',
                {'content-type': 'text/html'},
            )
        }
        for i in range(10):
            url = f'https://cache.example/p{i}'
            html = (
                f'<html><head><title>Page {i}</title></head><body><main>'
                f'<p id="out">wait</p></main><script>'
                f'document.getElementById("out").textContent = "cache page {i}";'
                f'</script></body></html>'
            ).encode()
            routes[url] = (200, html, {'content-type': 'text/html'})
        host = boot(router(routes), settings=settings_cfg(log='debug'))
        logfile = host.sandbox / 'browser.log'

        def navigate(url):
            host.tap(*ADDRESS)
            host.type_text(url)
            pump(host)

        for i in range(10):
            navigate(f'https://cache.example/p{i}')
            self.assertTrue(any(f'cache page {i}' in t for t in host.texts()), host.texts())
        entries = list(host.sandbox.glob('jsc_*.bin'))
        self.assertLessEqual(len(entries), 8)
        index_lines = (host.sandbox / 'jscache.idx').read_text().splitlines()
        self.assertLessEqual(len(index_lines) - 1, 8)
        self.assertLessEqual(sum(p.stat().st_size for p in entries), 524288)
        self.assertEqual(list(host.sandbox.glob('*.tmp')), [])

        before = logfile.read_text()
        navigate('https://cache.example/p0')
        self.assertTrue(any('cache page 0' in t for t in host.texts()), host.texts())
        tail = logfile.read_text()[len(before) :]
        self.assertIn('script cache miss', tail)
        self.assertIn('script cache store', tail)

        before = logfile.read_text()
        navigate('https://cache.example/p9')
        self.assertTrue(any('cache page 9' in t for t in host.texts()), host.texts())
        tail = logfile.read_text()[len(before) :]
        self.assertIn('script cache hit', tail)
        self.assertNotIn('script cache miss', tail)
        self.assertNotIn('script cache store', tail)

    def test_missing_script_cache_module_falls_back_to_compile(self):
        page = (
            b'<html><head><title>No cache module</title></head><body><main>'
            b'<p id="out">wait</p></main><script>'
            b'document.getElementById("out").textContent = "compiled without cache";'
            b'</script></body></html>'
        )
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            fail_requires={'lazy_bytecode'},
        )
        pump(host)
        self.assertIn('compiled without cache', host.texts())
        self.assertIn('lazy_bytecode', host.requires)
        self.assertEqual(list(host.sandbox.glob('jsc_*.bin')), [])
        self.assertEqual(list(host.sandbox.glob('*.tmp')), [])

    def test_streamed_external_script_crosses_window_and_cache_hit(self):
        head = b'var pad = 1;/*'
        filler = b'x' * (65535 - len(head))
        long_string = b'a' * 70000
        script = (
            head
            + filler
            + b'*/ var s="'
            + long_string
            + b'"; document.getElementById("out").textContent = '
            + b'"streamed " + (s.length + pad);'
        )
        self.assertGreater(len(script), 65536)
        page = (
            b'<html><head><title>Streamed</title></head><body><main>'
            b'<p id="out">wait</p></main><script src="/big.js"></script></body></html>'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/big.js': (
                200,
                script,
                {'content-type': 'application/javascript'},
            ),
        }
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-script-stream-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        self.assertIn(f'streamed {len(long_string) + 1}', host.texts())
        self.assertEqual(list(host.sandbox.glob('*.tmp')), [])
        self.assertTrue(list(host.sandbox.glob('jsc_*.bin')))
        logfile = host.sandbox / 'browser.log'
        before = logfile.read_text()
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        self.assertIn(f'streamed {len(long_string) + 1}', host2.texts())
        tail = logfile.read_text()[len(before) :]
        self.assertIn('script cache hit', tail)
        self.assertNotIn('script cache store', tail)

    def test_external_script_over_192kb_is_skipped_without_temp(self):
        script = b'var x="' + (b'x' * (196608 + 16)) + b'";'
        page = (
            b'<html><head><title>Too big</title></head><body><main>'
            b'<p id="out">static cap</p></main><script src="/huge.js"></script></body></html>'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/huge.js': (
                200,
                script,
                {'content-type': 'application/javascript'},
            ),
        }
        host = boot(router(routes), settings=settings_cfg(log='debug'))
        pump(host)
        texts = host.texts()
        self.assertIn('static cap', texts)
        self.assertEqual(list(host.sandbox.glob('*.tmp')), [])
        self.assertEqual(list(host.sandbox.glob('jsc_*.bin')), [])
        self.assertEqual(list(host.sandbox.glob('jscache.idx')), [])

    def test_external_script_and_timer_update_dom(self):
        requests = []
        routes = {
            HOME: (200, b'<html><head><title>Ext</title></head><body><main><p id="x">wait</p></main>'
                        b'<script src="/s.js"></script></body></html>', {'content-type': 'text/html'}),
            'https://m.wikipedia.com/s.js': (
                200, b'var e = document.getElementById("x"); e.textContent = "from external";'
                     b'setTimeout(function () { e.textContent += " + timer"; }, 50);',
                {'content-type': 'application/javascript'}),
        }
        host = boot(router(routes, requests), dark=False)
        pump(host, 1000)
        self.assertIn('https://m.wikipedia.com/s.js', requests)
        self.assertIn('from external + timer', host.texts())

    def test_promise_microtasks_and_timer_update_dom(self):
        page = (
            b'<html><head><title>P</title></head><body><main><p id="out">before</p></main>'
            b'<script>'
            b'Promise.resolve(1).then(function (v) {'
            b'  document.getElementById("out").textContent = "micro " + v;'
            b'  setTimeout(function () {'
            b'    Promise.resolve(2).then(function (w) {'
            b'      document.getElementById("out").textContent = "timer " + w;'
            b'    });'
            b'  }, 50);'
            b'});'
            b'</script></body></html>'
        )
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host, 1000)
        self.assertIn('timer 2', host.texts())

    def test_script_error_does_not_break_page(self):
        page = (b'<html><body><main><p id="ok">Still here</p></main>'
                b'<script>document.getElementById("missing").textContent = "boom";</script></body></html>')
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        self.assertIn('Still here', host.texts())

    def test_js_stepping_option(self):
        routes = portal_routes({
            'https://js.example/step': (
                200, b'<html><body><main><p id="out">before</p></main>'
                     b'<script>document.getElementById("out").textContent = "stepped";</script></body></html>',
                {'content-type': 'text/html'}),
        })
        host = boot(router(routes))
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        for label in ('JS on', 'JS step', 'JS off'):
            self.assertIn(label, texts)
        host.tap_label('JS step')
        host.draw()
        host.tap(*ADDRESS)
        host.type_text('https://js.example/step')
        host.advance(20)
        host.draw()
        self.assertTrue(any('JS step' in t for t in host.texts()), host.texts())
        for _ in range(500):
            host.tap(240, 650)
            host.advance(5)
            host.draw()
            if host.find_text('stepped'):
                break
        self.assertIn('stepped', host.texts())

    def test_js_modes_cycle_and_js_off_skips_scripts(self):
        page = (
            b'<html><body><main><p id="out">static text</p></main>'
            b'<script>document.getElementById("out").textContent = "inline ran";</script>'
            b'<script src="/ext.js"></script></body></html>'
        )
        external = b'document.getElementById("out").textContent = "external ran";'
        requests = []
        routes = portal_routes({
            'https://js.example/off': (200, page, {'content-type': 'text/html'}),
            'https://js.example/ext.js': (200, external, {'content-type': 'application/javascript'}),
        })
        host = boot(router(routes, requests))
        pump(host, 500)
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        for label in ('JS on', 'JS step', 'JS off'):
            self.assertIn(label, texts)
        host.tap_label('JS off')
        pump(host, 1000)
        host.tap(*MENU)
        host.draw()
        self.assertIsNotNone(host.find_text('JS on'))
        host.tap(*MENU)
        host.tap(*ADDRESS)
        host.type_text('https://js.example/off')
        pump(host, 1000)
        texts = host.texts()
        self.assertIn('static text', texts)
        self.assertFalse(any('inline ran' in t or 'external ran' in t for t in texts), texts)
        self.assertFalse(any(url.endswith('/ext.js') for url in requests), 'JS off skips external scripts')
        host.tap(*MENU)
        host.draw()
        self.assertIsNotNone(host.find_text('JS off'))
        host.tap_label('JS on')
        pump(host, 1000)
        self.assertIn('external ran', host.texts(), 'toggling JS on reruns the current page')
        self.assertTrue(any(url.endswith('/ext.js') for url in requests), 'JS on fetches external scripts')

    def test_menu_works_while_single_stepping_and_toggles_live(self):
        page = (
            b'<html><body><main><p id="out">before</p></main>'
            b'<script>document.getElementById("out").textContent = "stepped";</script></body></html>'
        )
        routes = portal_routes({
            'https://js.example/live': (200, page, {'content-type': 'text/html'}),
        })
        host = boot(router(routes))
        host.tap(*MENU)
        host.draw()
        host.tap_label('JS step')
        host.draw()
        host.tap(*ADDRESS)
        host.type_text('https://js.example/live')
        pump(host, 1000)
        host.draw()
        step_label = next((t for t in host.texts() if 'JS step' in t), None)
        self.assertIsNotNone(step_label, host.texts())
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        self.assertTrue(all(x in texts for x in ('JS on', 'JS step', 'JS off')), 'hamburger opens the menu while stepping')
        self.assertIn(step_label, texts, 'opening the menu does not advance the JS step')
        host.tap_label('JS off')
        pump(host, 1000)
        self.assertIn('before', host.texts(), 'switching to JS off reloads without scripts')
        self.assertNotIn('stepped', host.texts())
        host.tap(*MENU)
        host.draw()
        self.assertIsNotNone(host.find_text('JS off'))
        host.tap_label('JS on')
        pump(host, 1000)
        self.assertIn('stepped', host.texts(), 'switching JS back on reloads and runs scripts')

    def test_menu_items_have_icons(self):
        host = boot(router(portal_routes()))
        host.tap(*MENU)
        host.draw()
        labels = (
            'Home',
            'History',
            'Bookmarks',
            'Add bookmark',
            'Reload',
            'Save page',
            'Zoom',
            'Mobile',
            'Share',
            'Settings',
            'JS on',
        )
        line_calls = kinds(host, 'line')
        for label in labels:
            pos = host.find_text(label)
            self.assertIsNotNone(pos, (label, host.texts()))
            tx, ty = pos
            icon_runs = [
                c
                for c in line_calls
                if int(c[2]) == int(c[4])
                and ty - 8 <= int(c[2]) <= ty + 24
                and abs(int(c[3]) - int(c[1])) <= 20
                and int(c[1]) < tx
                and int(c[3]) < tx
                and tget(c[5], 'line_width', 0) == 1
            ]
            self.assertTrue(icon_runs, f'{label} menu row has icon runs')

    def test_adblock_blocks_tracker_images_and_scripts(self):
        requests = []
        page = b'''<html><head><title>Adblock</title></head><body><main>
<p>Visible article</p>
<img src="https://doubleclick.net/pixel.png" width="200" height="100" alt="Ad pixel">
<img src="https://www.google-analytics.com/collect?e=view" width="200" height="100" alt="Tracker">
<img src="https://cdn.example.org/ads/banner.png" width="200" height="100" alt="Ad banner">
<img src="https://m.wikipedia.com/images/photo.png" width="200" height="100" alt="Photo">
<div class="ad-banner">Hidden advertisement text</div>
<div class="sponsored">Hidden sponsored text</div>
<p id="app">waiting</p>
</main>
<script src="https://googlesyndication.com/pagead/js/adsbygoogle.js"></script>
<script src="/app.js"></script>
</body></html>'''
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/images/photo.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://m.wikipedia.com/app.js': (
                200,
                b'document.getElementById("app").textContent = "app ran";',
                {'content-type': 'application/javascript'},
            ),
            'https://doubleclick.net/pixel.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://www.google-analytics.com/collect': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://cdn.example.org/ads/banner.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://googlesyndication.com/pagead/js/adsbygoogle.js': (
                200,
                b'document.getElementById("app").textContent = "ad script ran";',
                {'content-type': 'application/javascript'},
            ),
            'https://m.wikipedia.com/ads/landing': (
                200,
                b'<html><head><title>Landing</title></head><body><main><p>Landing page</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
        }
        host = boot(router(routes, requests))
        pump(host, 5000)
        texts = host.texts()
        self.assertIn('Visible article', texts)
        self.assertIn('app ran', texts)
        self.assertNotIn('Hidden advertisement text', texts)
        self.assertNotIn('Hidden sponsored text', texts)
        for blocked in (
            'https://doubleclick.net/pixel.png',
            'https://www.google-analytics.com/collect',
            'https://cdn.example.org/ads/banner.png',
            'https://googlesyndication.com/pagead/js/adsbygoogle.js',
        ):
            self.assertNotIn(blocked, requests)
        self.assertIn('https://m.wikipedia.com/images/photo.png', requests)
        self.assertIn('https://m.wikipedia.com/app.js', requests)
        images = kinds(host, 'image')
        self.assertEqual(len(images), 1, [str(c) for c in images])
        self.assertFalse(any('Ad pixel' in t or 'Ad banner' in t for t in texts), texts)
        host.tap(*ADDRESS)
        host.type_text('https://m.wikipedia.com/ads/landing')
        pump(host)
        self.assertIn('https://m.wikipedia.com/ads/landing', requests)
        self.assertIn('Landing page', host.texts())

    def test_adblock_setting_toggle_persists(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-adblock-'))
        page = b'''<html><head><title>Adblock toggle</title></head><body><main>
<p>Toggle page</p>
<img src="https://doubleclick.net/ad.png" width="200" height="100" alt="Ad image">
<div class="ad-banner">Ad class text</div>
<p id="script">no</p>
</main><script src="https://googlesyndication.com/ad.js"></script></body></html>'''
        requests = []
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://doubleclick.net/ad.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://googlesyndication.com/ad.js': (
                200,
                b'document.getElementById("script").textContent = "ad js ran";',
                {'content-type': 'application/javascript'},
            ),
        }
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        self.assertNotIn('https://doubleclick.net/ad.png', requests)
        self.assertNotIn('https://googlesyndication.com/ad.js', requests)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Ad blocking')
        host.draw()
        self.assertTrue(any('Adblock: on' in t for t in host.texts()), host.texts())
        host.tap_label('Adblock: on')
        host.draw()
        self.assertTrue(any('Adblock: off' in t for t in host.texts()), host.texts())
        cfg = (host.sandbox / 'settings.cfg').read_text()
        self.assertIn('adblock=off', cfg)
        host.tap_label('Back')
        host.draw()
        host.tap_label('Done')
        host.draw()
        requests.clear()
        host.tap(*ADDRESS)
        host.type_text(HOME)
        pump(host, 5000)
        self.assertIn('https://doubleclick.net/ad.png', requests)
        self.assertIn('https://googlesyndication.com/ad.js', requests)
        self.assertIn('Ad class text', host.texts())

        host2 = Host(ROOT, work, net=router(routes, requests))
        pump(host2)
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('Settings')
        host2.draw()
        host2.tap_label('Ad blocking')
        host2.draw()
        self.assertTrue(any('Adblock: off' in t for t in host2.texts()), host2.texts())
        host2.tap_label('Adblock: off')
        host2.draw()
        self.assertTrue(any('Adblock: on' in t for t in host2.texts()), host2.texts())
        cfg = (host2.sandbox / 'settings.cfg').read_text()
        self.assertIn('adblock=on', cfg)
        host2.tap_label('Back')
        host2.draw()
        host2.tap_label('Done')
        host2.draw()
        requests.clear()
        host2.tap(*ADDRESS)
        host2.type_text(HOME)
        pump(host2, 5000)
        self.assertNotIn('https://doubleclick.net/ad.png', requests)
        self.assertNotIn('https://googlesyndication.com/ad.js', requests)
        self.assertNotIn('Ad class text', host2.texts())

    def test_halftone_chrome_and_url_long_press_marquee(self):
        long_url = 'https://example.org/a/very/long/path/that/needs/scrolling/in/the/omnibar'
        routes = {
            HOME: (301, b'', {'location': long_url}),
            long_url: (200, b'<html><head><title>Long URL</title></head><body><main><p>Long URL page</p></main></body></html>',
                       {'content-type': 'text/html'}),
        }
        host = boot(router(routes))
        host.draw()
        patterns = kinds(host, 'pattern')
        self.assertTrue(any(tget(c[5], 'density', 0) == 8 for c in patterns), 'top bar uses halftone shading')
        def url_text():
            for c in text_calls(host):
                if int(c[2]) < 64 and int(c[1]) >= 100:
                    return c[3].decode('utf-8', 'replace')
            return ''
        before = url_text()
        self.assertTrue(before, host.texts())
        host.long_press(200, 32)
        host.advance(900)
        host.draw()
        after = url_text()
        self.assertNotEqual(before, after, 'long press scrolls the clipped URL')

    def test_form_submit_button_submits_form(self):
        form_page = (
            b'<html><head><title>Form page</title></head><body><main>'
            b'<form action="/results" method="get">'
            b'<input type="hidden" name="lang" value="en">'
            b'<input type="text" name="q">'
            b'<input type="submit" name="go" value="Next Page >">'
            b'</form></main></body></html>'
        )
        results = (
            b'<html><head><title>Results</title></head><body><main>'
            b'<p>Form results page</p></main></body></html>'
        )
        requests = []
        routes = {
            HOME: (200, form_page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/results': (200, results, {'content-type': 'text/html'}),
        }
        host = boot(router(routes, requests))
        self.assertIn('Next Page >', host.texts())
        host.tap_label('Next Page >')
        pump(host, 5000)
        self.assertIn(
            'https://m.wikipedia.com/results?lang=en&go=Next%20Page%20%3E',
            requests,
            'submit button includes hidden and named button fields',
        )
        self.assertIn('Form results page', host.texts())

    def test_settings_search_engine_submenu_and_field_order(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-settings-scroll-'))
        requests = []
        host = Host(ROOT, work, net=router(portal_routes(), requests))
        pump(host)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        texts = host.texts()
        for label in ('Home page', 'On startup', 'Theme', 'Language', 'Search engine', 'Ad blocking', 'Diagnostics'):
            self.assertTrue(any(label in t for t in texts), (label, texts))
        positions = {
            label: host.find_text(label)[1]
            for label in ('Home page', 'On startup', 'Theme', 'Language', 'Search engine', 'Ad blocking', 'Diagnostics')
        }
        self.assertLess(positions['Search engine'], positions['Ad blocking'], 'Search engine row is above Ad blocking')
        for label in ('Home page', 'On startup', 'Theme', 'Language', 'Search engine', 'Ad blocking'):
            self.assertLess(positions[label], positions['Diagnostics'], f'{label} row is above Diagnostics')
        self.assertLess(positions['Diagnostics'], host.height - 64, 'Diagnostics row sits above the Done footer')
        self.assertTrue(any('DuckDuckGo Lite' in t for t in texts), texts)
        host.tap_label('Search engine')
        host.draw()
        self.assertTrue(any('Yahoo Japan' in t for t in host.texts()), host.texts())
        host.tap_label('Yahoo Japan')
        host.draw()
        self.assertTrue(any('Yahoo Japan' in t and '•' in t for t in host.texts()), host.texts())
        self.assertIn('engine=yahoojp', (host.sandbox / 'settings.cfg').read_text())
        host.tap_label('Back')
        host.draw()
        self.assertTrue(any('Home page' in t for t in host.texts()), host.texts())
        host.tap_label('Done')
        host.draw()
        self.assertIsNone(host.pending_input)

    def test_custom_search_engine_add_use_persist_and_clear(self):
        requests = []
        routes = portal_routes({
            'https://search.example/': (
                200,
                b'<html><head><title>Custom search</title></head><body>'
                b'<p>Custom search results</p></body></html>',
                {'content-type': 'text/html'},
            ),
            'https://lite.duckduckgo.com/lite/': (
                200,
                b'<html><head><title>Fallback</title></head><body>'
                b'<p>Fallback search results</p></body></html>',
                {'content-type': 'text/html'},
            ),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-custom-engine-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Search engine')
        host.draw()
        self.assertTrue(any('Add custom engine' in t for t in host.texts()), host.texts())
        host.tap_label('Add custom engine')
        self.assertIsNotNone(host.pending_input)
        host.type_text('   ')
        host.draw()
        self.assertTrue(any('Enter an engine name' in t for t in host.toasts), host.toasts)
        host.tap_label('Add custom engine')
        self.assertIsNotNone(host.pending_input)
        host.type_text('Example Search')
        self.assertIsNotNone(host.pending_input, 'second prompt asks for the search URL')
        self.assertEqual(host.initial_text(), '')
        host.type_text('https://search.example/?q={query}')
        host.draw()
        texts = host.texts()
        self.assertTrue(any('• Example Search' in t for t in texts), texts)
        cfg = (host.sandbox / 'settings.cfg').read_text()
        self.assertIn('engine=custom_1', cfg)
        self.assertIn('custom_engine=custom_1\tExample Search\thttps://search.example/?q={query}', cfg)
        host.tap_label('Back')
        host.draw()
        host.tap_label('Done')
        host.draw()
        host.tap(*ADDRESS)
        host.type_text('cats & dogs')
        pump(host)
        self.assertIn('https://search.example/?q=cats%20%26%20dogs', requests)
        self.assertIn('Custom search results', host.texts())

        host2 = Host(ROOT, work, net=router(routes, requests))
        pump(host2)
        requests.clear()
        host2.tap(*ADDRESS)
        host2.type_text('birds')
        pump(host2)
        self.assertIn('https://search.example/?q=birds', requests)
        self.assertIn('Custom search results', host2.texts())
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('Settings')
        host2.draw()
        host2.tap_label('Search engine')
        host2.draw()
        self.assertTrue(any('Example Search' in t for t in host2.texts()), host2.texts())
        host2.tap_label('Add custom engine')
        host2.type_text('Example Search')
        host2.type_text('https://other.example/?q={query}')
        host2.draw()
        self.assertTrue(any('already exists' in t for t in host2.toasts), host2.toasts)
        host2.tap_label('Add custom engine')
        host2.type_text('Bad URL')
        host2.type_text('https://bad.example/no-query')
        host2.draw()
        self.assertTrue(any('http(s) URL' in t for t in host2.toasts), host2.toasts)
        host2.tap_label('Clear custom engines')
        host2.draw()
        texts = host2.texts()
        self.assertFalse(any('Example Search' in t for t in texts), texts)
        self.assertTrue(any('• DuckDuckGo Lite' in t for t in texts), texts)
        cfg2 = (host2.sandbox / 'settings.cfg').read_text()
        self.assertNotIn('custom_engine=', cfg2)
        self.assertIn('engine=ddg', cfg2)
        host2.tap_label('Back')
        host2.draw()
        host2.tap_label('Done')
        host2.draw()
        requests.clear()
        host2.tap(*ADDRESS)
        host2.type_text('dogs')
        pump(host2)
        self.assertIn('https://lite.duckduckgo.com/lite/?q=dogs', requests)
        self.assertIn('Fallback search results', host2.texts())

    def test_settings_icons_adblock_submenu_scroll_and_data_fallback(self):
        host = boot(router(portal_routes()))
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        for label in ('Home page', 'On startup', 'Theme', 'Language', 'Search engine', 'Ad blocking', 'Diagnostics'):
            _, y = host.find_text(label)
            band = [c for c in icon_lines(host) if y <= int(c[2]) <= y + 60]
            self.assertTrue(band, f'{label} row has icon runs')
        host.tap_label('Ad blocking')
        host.draw()
        for label in ('Adblock: on', 'Blocklist URL', 'Filter list', 'Clear filter list', 'URL blacklist', 'URL whitelist'):
            pos = host.find_text(label)
            self.assertIsNotNone(pos, (label, host.texts()))
            self.assertLess(pos[1], host.height - 64, f'{label} fits above the footer')
            band = [c for c in icon_lines(host) if pos[1] <= int(c[2]) <= pos[1] + 60]
            self.assertTrue(band, f'{label} submenu row has icon runs')
        self.assertIsNotNone(host.find_text('Back'))
        self.assertIsNone(host.find_text('Done'))
        host.tap_label('Back')
        host.draw()
        self.assertIsNotNone(host.find_text('Done'))
        host.tap_label('Ad blocking')
        host.draw()
        host.key('back')
        self.assertIsNotNone(host.find_text('Done'))

        small_work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-adblock-scroll-'))
        small = Host(ROOT, small_work, net=router(portal_routes()), height=500)
        pump(small)
        small.tap(*MENU)
        small.draw()
        small.tap_label('Settings')
        small.draw()
        small.tap_label('Ad blocking')
        small.draw()
        before = small.find_text('URL whitelist')[1]
        swipe(small, -500)
        small.draw()
        after = small.find_text('URL whitelist')[1]
        self.assertLess(after, before - 20, 'adblock submenu scrolls like Settings')

        custom_work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-icons-custom-'))
        custom_data = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-icons-data-'))
        (custom_data / 'icons.tsv').write_text('home\t####\n', encoding='utf-8')
        custom = Host(ROOT, custom_work, net=router(portal_routes()), data_dir=custom_data)
        pump(custom)
        custom.tap(*MENU)
        custom.draw()
        custom.tap_label('Settings')
        custom.draw()
        runs = icon_lines(custom)
        self.assertEqual(len(runs), 1, runs)
        self.assertEqual((int(runs[0][1]), int(runs[0][3])), (16, 19))

        missing_work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-icons-missing-'))
        missing_data = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-icons-data-'))
        (missing_data / 'locale_en.txt').write_text(
            (ROOT / 'data' / 'locale_en.txt').read_text(encoding='utf-8'), encoding='utf-8'
        )
        missing = Host(ROOT, missing_work, net=router(portal_routes()), data_dir=missing_data)
        pump(missing)
        missing.tap(*MENU)
        missing.draw()
        missing.tap_label('Settings')
        missing.draw()
        self.assertIsNotNone(missing.find_text('Home page'))
        self.assertEqual(icon_lines(missing), [])
        missing.tap_label('Ad blocking')
        missing.draw()
        self.assertTrue(any('Adblock: on' in t for t in missing.texts()), missing.texts())
        missing.tap_label('Adblock: on')
        missing.draw()
        self.assertTrue(any('Adblock: off' in t for t in missing.texts()), missing.texts())

    def test_theme_setting_cycles_persists_and_overrides_host(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-theme-'))
        routes = portal_routes()
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Theme')
        host.draw()
        self.assertTrue(any('Light' in t for t in host.texts()), host.texts())
        self.assertIn('theme=light', (host.sandbox / 'settings.cfg').read_text())
        host.tap_label('Theme')
        host.draw()
        self.assertTrue(any('Dark' in t for t in host.texts()), host.texts())
        self.assertIn('theme=dark', (host.sandbox / 'settings.cfg').read_text())
        fills = [
            c for c in kinds(host, 'rect')
            if c[5] is not None and tget(c[5], 'fill', False)
            and int(c[3]) >= host.width and int(c[4]) >= host.height
        ]
        self.assertTrue(any(int(tget(c[5], 'color', -1)) == 15 for c in fills), 'dark override inverts frame')
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'theme-dark.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((5, 5)), 0, 'dark theme on a light host paints dark')
        host.tap_label('Theme')
        host.draw()
        self.assertIn('theme=auto', (host.sandbox / 'settings.cfg').read_text())
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'theme-auto.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((5, 5)), 255, 'auto follows the light host')
        host.tap_label('Theme')
        host.draw()
        self.assertIn('theme=light', (host.sandbox / 'settings.cfg').read_text())
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'theme-light.png'
        host2.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((5, 5)), 255, 'saved light theme restored')

    def test_theme_override_light_on_dark_host_and_dark_on_light_host(self):
        host = boot(router(portal_routes()), settings=settings_cfg(theme='dark'))
        fills = [
            c for c in kinds(host, 'rect')
            if c[5] is not None and tget(c[5], 'fill', False)
            and int(c[3]) >= host.width and int(c[4]) >= host.height
        ]
        self.assertTrue(any(int(tget(c[5], 'color', -1)) == 15 for c in fills), 'dark paints explicit ink')
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'force-dark.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((5, 5)), 0, 'dark theme on a light host is black')
        host = boot(router(portal_routes()), dark=True, settings=settings_cfg(theme='light'))
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'force-light.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((5, 5)), 255, 'light theme wins over a dark host')
        images = kinds(host, 'image')
        self.assertTrue(images and images[0][4][b'invert'], 'images still ask the dark host not to invert')
        host = boot(router(portal_routes()), dark=True, settings=settings_cfg(theme='auto'))
        host.draw()
        images = kinds(host, 'image')
        self.assertTrue(images and images[0][4][b'invert'], 'auto dark images stay original')
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'auto-dark.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((5, 5)), 0, 'auto follows a dark host')

    def test_language_auto_locale_override_rtl_and_persistence(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-i18n-'))
        routes = portal_routes()
        host = Host(ROOT, work, net=router(routes), locale='ar')
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('الإعدادات' in t for t in host.texts()), host.texts())
        share_pos = host.find_text('مشاركة')
        self.assertIsNotNone(share_pos)
        self.assertLess(share_pos[0], host.width * 0.75, 'RTL menu sits on the left')
        menu_icon_runs = [
            c
            for c in kinds(host, 'line')
            if tget(c[5], 'line_width', 0) == 1
            and int(c[2]) == int(c[4])
            and share_pos[1] - 4 <= int(c[2]) <= share_pos[1] + 28
            and int(c[1]) > share_pos[0]
        ]
        self.assertTrue(menu_icon_runs, 'RTL menu icons sit to the right of the labels')
        host.tap_label('الإعدادات')
        host.draw()
        texts = host.texts()
        for label in ('اللغة', 'السمة', 'التشخيص', 'حظر الإعلانات', 'محرك البحث'):
            self.assertTrue(any(label in t for t in texts), (label, texts))
        title_pos = None
        for c in text_calls(host):
            if c[3].decode('utf-8') == 'الإعدادات':
                title_pos = (int(c[1]), int(c[2]))
                break
        self.assertIsNotNone(title_pos)
        self.assertGreater(title_pos[0], host.width / 2, 'RTL settings title is right aligned')
        self.assertTrue(icon_lines(host, 'right'), 'RTL settings icons sit on the right')
        host.tap_label('حظر الإعلانات')
        host.draw()
        texts = host.texts()
        for label in ('قائمة التصفية', 'عنوان URL لقائمة الحظر', 'مسح قائمة التصفية', 'رجوع'):
            self.assertTrue(any(label in t for t in texts), (label, texts))
        sub_title = None
        for c in text_calls(host):
            if c[3].decode('utf-8') == 'حظر الإعلانات':
                sub_title = (int(c[1]), int(c[2]))
                break
        self.assertIsNotNone(sub_title)
        self.assertGreater(sub_title[0], host.width / 2, 'RTL adblock title is right aligned')
        host.tap_label('رجوع')
        host.draw()
        self.assertTrue(any('الإعدادات' in t for t in host.texts()), host.texts())
        host.tap_label('اللغة')
        host.draw()
        texts = host.texts()
        self.assertIn('Settings', texts)
        self.assertFalse(any('الإعدادات' in t for t in texts), texts)
        self.assertIn('lang=en', (host.sandbox / 'settings.cfg').read_text())
        title_pos = host.find_text('Settings')
        self.assertIsNotNone(title_pos)
        self.assertLess(title_pos[0], 100, 'LTR title is left aligned after switching')
        host2 = Host(ROOT, work, net=router(routes), locale='ar')
        pump(host2)
        host2.tap(*MENU)
        host2.draw()
        self.assertTrue(any('Settings' in t for t in host2.texts()), host2.texts())
        self.assertFalse(any('الإعدادات' in t for t in host2.texts()), host2.texts())

    def test_turkish_locale_and_rtl_center_notice(self):
        host = boot(router(portal_routes()), locale='tr')
        host.tap(*MENU)
        host.draw()
        self.assertTrue(any('Ayarlar' in t for t in host.texts()), host.texts())
        host.tap_label('Ayarlar')
        host.draw()
        texts = host.texts()
        for label in ('Ayarlar', 'Dil', 'Tema', 'Reklam engelleme', 'Tanılama'):
            self.assertTrue(any(label in t for t in texts), (label, texts))
        host.tap_label('Reklam engelleme')
        host.draw()
        texts = host.texts()
        for label in (
            'Reklam engelleme',
            'Reklam engelleme: açık',
            "Engelleme listesi URL'si",
            'Filtre listesi',
            'Filtre listesini temizle',
            'URL kara listesi',
            'URL beyaz listesi',
            'Geri',
        ):
            self.assertTrue(any(label in t for t in texts), (label, texts))
        host.tap_label('Geri')
        host.draw()
        self.assertTrue(any('Ayarlar' in t for t in host.texts()), host.texts())
        host.tap_label('Tanılama')
        host.draw()
        self.assertTrue(any('Tanılama' in t for t in host.texts()), host.texts())
        self.assertTrue(any('Günlük düzeyi' in t for t in host.texts()), host.texts())
        host.tap_label('Geri')
        host.draw()
        self.assertTrue(any('Ayarlar' in t for t in host.texts()), host.texts())

        error_host = boot(router({HOME: (500, b'boom', {})}), locale='ar')
        width = error_host.width
        for c in text_calls(error_host):
            if c[3].decode('utf-8') == 'تعذر فتح الصفحة':
                self.assertGreater(int(c[1]), width / 3, 'RTL center title is right aligned')
                break
        else:
            raise AssertionError(error_host.texts())

        page = (b'<html><head><title>RTL notice</title></head><body><main>'
                b'<p><a href="/file.pdf" download>Get file</a></p></main></body></html>')
        notice_host = boot(router({
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/file.pdf': (200, b'%PDF-1.4 payload', {'content-type': 'application/pdf'}),
        }), locale='ar')
        tap_link(notice_host, 'Get file')
        pump(notice_host)
        for c in text_calls(notice_host):
            s = c[3].decode('utf-8')
            if s.startswith('تم حفظ file.pdf'):
                self.assertGreater(int(c[1]), notice_host.width / 3, 'RTL notice text is right aligned')
                break
        else:
            raise AssertionError(notice_host.texts())

    def test_locale_data_section_override_and_missing_fallback(self):
        missing = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-no-data-'))
        host = Host(ROOT, missing, net=router(portal_routes()), locale='tr', data_dir=missing / 'absent')
        pump(host)
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        self.assertTrue(any('Settings' in t for t in texts), texts)
        self.assertFalse(any('Ayarlar' in t for t in texts), texts)

        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-locale-override-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'locale_tr.txt').write_text(
            'app.title\tUygulama X\nhome.settings\tAyarlar X\nsettings.title\tAyarlar X\nsettings.theme\tTema X\n',
            encoding='utf-8',
        )
        host = Host(ROOT, work, net=router(portal_routes()), locale='tr')
        pump(host)
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        self.assertTrue(any('Ayarlar X' in t for t in texts), texts)
        host.tap_label('Ayarlar X')
        host.draw()
        texts = host.texts()
        self.assertIn('Ayarlar X', texts)
        self.assertTrue(any('Dil' in t for t in texts), texts)
        self.assertTrue(any('Tema X' in t for t in texts), texts)

    def test_diagnostics_log_cycle_export_clear_and_navigation(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-diag-'))
        routes = portal_routes()
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Diagnostics')
        host.draw()
        texts = host.texts()
        self.assertIn('Diagnostics', texts)
        self.assertIn('Log level', texts)
        self.assertIn('DEBUG', texts)
        self.assertIn('Log file', texts)
        self.assertIn('/AppFiles/inkbrowser/browser.log', texts)
        self.assertIn('HTTP cache', texts)
        self.assertIn('Runtime images', texts)
        self.assertIn('Performance', texts)
        self.assertIn('Draw 123 µs, 7 frames', texts)
        self.assertTrue(any(t.startswith('Lines: ') for t in texts), texts)
        line_label = next(t for t in texts if t.startswith('Lines: '))
        count = int(line_label.split(': ')[1])
        self.assertGreater(count, 0)
        for c in text_calls(host):
            s = c[3].decode('utf-8')
            self.assertGreaterEqual(int(c[1]), 0)
            if s in (
                'Log level', 'Export logs', 'Clear logs', 'DEBUG', 'Log file',
                'HTTP cache', 'Runtime images', 'Performance',
            ):
                self.assertLess(int(c[2]), host.height - 80, 'diagnostics rows fit above the footer')
        host.tap_label('Log level')
        host.draw()
        self.assertIn('VERBOSE', host.texts())
        self.assertIn('log=verbose', (host.sandbox / 'settings.cfg').read_text())
        host.tap_label('Log level')
        host.draw()
        self.assertIn('OFF', host.texts())
        self.assertIn('log=off', (host.sandbox / 'settings.cfg').read_text())
        host.tap_label('Export logs')
        host.draw()
        logfile = host.sandbox / 'browser.log'
        self.assertTrue(logfile.exists())
        log_text = logfile.read_text()
        self.assertIn('app: started', log_text)
        self.assertIn('page: open', log_text)
        self.assertTrue(any('Logs saved to browser.log' in t for t in host.toasts), host.toasts)
        self.assertIn('Logs saved to browser.log', host.texts())
        self.assertTrue(any(t.startswith('Lines: ') and not t.startswith('Lines: 0') for t in host.texts()), host.texts())
        host.tap_label('Clear logs')
        host.draw()
        self.assertFalse(logfile.exists())
        self.assertTrue(any('Lines: 0' in t for t in host.texts()), host.texts())
        self.assertIn('Logs cleared', host.texts())
        host.tap_label('Back')
        host.draw()
        self.assertTrue(any('Home page' in t for t in host.texts()), host.texts())
        host.tap_label('Diagnostics')
        host.draw()
        host.key('back')
        self.assertTrue(any('Home page' in t for t in host.texts()), host.texts())
        host.key('back')
        self.assertTrue(any('Wikipedia' in t for t in host.texts()), host.texts())

    def test_diagnostics_default_log_level_and_off_setting(self):
        host = boot(router(portal_routes()))
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Diagnostics')
        host.draw()
        self.assertIn('INFO', host.texts())
        self.assertTrue(any(t.startswith('Lines: ') and not t.startswith('Lines: 0') for t in host.texts()), host.texts())
        off = boot(router(portal_routes()), settings=settings_cfg(log='off'))
        off.tap(*MENU)
        off.draw()
        off.tap_label('Settings')
        off.draw()
        off.tap_label('Diagnostics')
        off.draw()
        self.assertIn('OFF', off.texts())
        self.assertTrue(any('Lines: 0' in t for t in off.texts()), off.texts())

    def test_diagnostics_http_cache_stats_and_clear(self):
        routes = portal_routes({
            PORTAL: (
                200,
                fixture('portal.html'),
                {'content-type': 'text/html', 'cache-control': 'max-age=3600'},
            ),
        })
        host = boot(router(routes))
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Diagnostics')
        host.draw()
        texts = host.texts()
        self.assertIn('HTTP cache', texts)
        self.assertTrue(any(t.startswith('1 pages, ') for t in texts), texts)
        self.assertTrue((host.sandbox / 'httpcache.idx').exists())
        host.tap_label('HTTP cache')
        host.draw()
        texts = host.texts()
        self.assertTrue(any(t.startswith('0 pages, ') for t in texts), texts)
        self.assertIn('HTTP cache cleared', texts)
        self.assertFalse((host.sandbox / 'httpcache.idx').exists())
        self.assertFalse(list(host.sandbox.glob('hc_*.dat')))

    def test_adblock_download_cache_offline_and_clear_settings(self):
        list_data = b'''! sample list
[Adblock Plus 2.0]
||tracker.example^
/banner/
0.0.0.0 hosts-ad.example
##.promo-ad
###promo-id
||skip.example^$third-party
'''
        page = b'''<html><head><title>Adblock Download Test</title></head><body><main>
<p>Filter page content</p>
<img src="https://tracker.example/x.png" width="200" height="100" alt="Tracker dl">
<img src="https://cdn.test/banner/x.png" width="200" height="100" alt="Banner dl">
<img src="https://hosts-ad.example/y.png" width="200" height="100" alt="Hosts dl">
<img src="https://doubleclick.net/ad.png" width="200" height="100" alt="Builtin ad">
<img src="https://example.test/photo.png" width="200" height="100" alt="Photo dl">
<div class="promo-ad">Downloaded class hidden</div>
<div id="promo-id">Downloaded id hidden</div>
</main></body></html>'''
        routes = portal_routes({
            'https://lists.example/abp.txt': (200, list_data, {'content-type': 'text/plain'}),
            'https://example.test/page': (200, page, {'content-type': 'text/html'}),
            'https://tracker.example/x.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://cdn.test/banner/x.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://hosts-ad.example/y.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://doubleclick.net/ad.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://example.test/photo.png': (200, png(200, 100), {'content-type': 'image/png'}),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-adblock-cache-'))
        requests = []
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Ad blocking')
        host.draw()
        scroll_until(host, 'Blocklist URL')
        host.tap_label('Blocklist URL')
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), '')
        host.type_text('https://lists.example/abp.txt')
        pump(host)
        cfg = (host.sandbox / 'settings.cfg').read_text()
        self.assertIn('adblock_url=https://lists.example/abp.txt', cfg)
        scroll_until(host, 'Filter list')
        self.assertTrue(any('Built-in rules only' in t for t in host.texts()), host.texts())
        host.tap_label('Filter list')
        pump(host)
        host.draw()
        self.assertIn('https://lists.example/abp.txt', requests)
        self.assertTrue(any('2 hosts, 1 network, 2 hidden' in t for t in host.texts()), host.texts())
        self.assertEqual((host.sandbox / 'adblock.txt').read_bytes(), list_data)
        self.assertEqual([p.name for p in host.sandbox.glob('*.tmp')], [])
        host.tap_label('Back')
        host.draw()
        host.tap_label('Done')
        host.draw()
        host.tap(*ADDRESS)
        host.type_text('https://example.test/page')
        pump(host, 10000)
        texts = host.texts()
        self.assertNotIn('https://tracker.example/x.png', requests)
        self.assertNotIn('https://cdn.test/banner/x.png', requests)
        self.assertNotIn('https://hosts-ad.example/y.png', requests)
        self.assertNotIn('https://doubleclick.net/ad.png', requests)
        self.assertIn('https://example.test/photo.png', requests)
        self.assertNotIn('Downloaded class hidden', texts)
        self.assertNotIn('Downloaded id hidden', texts)

        requests2 = []
        host2 = Host(ROOT, work, net=router(routes, requests2))
        pump(host2, 10000)
        self.assertNotIn('https://lists.example/abp.txt', requests2)
        host2.tap(*ADDRESS)
        host2.type_text('https://example.test/page')
        pump(host2, 10000)
        texts2 = host2.texts()
        self.assertNotIn('https://tracker.example/x.png', requests2)
        self.assertNotIn('https://cdn.test/banner/x.png', requests2)
        self.assertNotIn('https://hosts-ad.example/y.png', requests2)
        self.assertNotIn('https://doubleclick.net/ad.png', requests2)
        self.assertIn('https://example.test/photo.png', requests2)
        self.assertNotIn('Downloaded class hidden', texts2)
        self.assertNotIn('Downloaded id hidden', texts2)
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('Settings')
        host2.draw()
        host2.tap_label('Ad blocking')
        host2.draw()
        scroll_until(host2, 'Filter list')
        self.assertTrue(any('2 hosts, 1 network, 2 hidden' in t for t in host2.texts()), host2.texts())
        scroll_until(host2, 'Clear filter list')
        host2.tap_label('Clear filter list')
        host2.draw()
        self.assertFalse((host2.sandbox / 'adblock.txt').exists())
        self.assertTrue(any('Built-in rules only' in t for t in host2.texts()), host2.texts())
        host2.tap_label('Back')
        host2.draw()
        host2.tap_label('Done')
        host2.draw()
        requests2.clear()
        host2.tap(*ADDRESS)
        host2.type_text('https://example.test/page')
        pump(host2, 10000)
        texts3 = host2.texts()
        self.assertIn('https://tracker.example/x.png', requests2)
        self.assertIn('https://cdn.test/banner/x.png', requests2)
        self.assertIn('https://hosts-ad.example/y.png', requests2)
        self.assertNotIn('https://doubleclick.net/ad.png', requests2)
        joined3 = ' '.join(texts3)
        self.assertIn('Downloaded class hidden', joined3)
        self.assertIn('Downloaded id hidden', joined3)

    def test_adblock_blacklist_whitelist_ui_and_page_navigation(self):
        site_page = b'''<html><head><title>Blacklist page</title></head><body><main>
<p>Blacklist page content</p>
<img src="https://blocked.example/a.png" width="200" height="100" alt="Blocked image">
<img src="https://both.example/b.png" width="200" height="100" alt="Both image">
<img src="https://doubleclick.net/wl.png" width="200" height="100" alt="Whitelisted ad">
<img src="https://site.example/ads/x.png" width="200" height="100" alt="Builtin path">
<img src="https://site.example/photo.png" width="200" height="100" alt="Site photo">
</main></body></html>'''
        routes = portal_routes({
            'https://blocked.example/page': (
                200,
                b'<html><head><title>Blocked host</title></head><body><main><p>Blocked host page loaded</p></main></body></html>',
                {'content-type': 'text/html'},
            ),
            'https://site.example/page': (200, site_page, {'content-type': 'text/html'}),
            'https://blocked.example/a.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://both.example/b.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://doubleclick.net/wl.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://site.example/ads/x.png': (200, png(200, 100), {'content-type': 'image/png'}),
            'https://site.example/photo.png': (200, png(200, 100), {'content-type': 'image/png'}),
        })
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-adblock-lists-'))
        requests = []
        host = Host(ROOT, work, net=router(routes, requests))
        pump(host)
        host.tap(*MENU)
        host.draw()
        host.tap_label('Settings')
        host.draw()
        host.tap_label('Ad blocking')
        host.draw()
        scroll_until(host, 'URL blacklist')
        host.tap_label('URL blacklist')
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), '')
        host.type_text('blocked.example, both.example')
        pump(host)
        host.draw()
        cfg = (host.sandbox / 'settings.cfg').read_text()
        self.assertIn('adblock_blacklist=blocked.example', cfg)
        self.assertIn('adblock_blacklist=both.example', cfg)
        scroll_until(host, 'URL whitelist')
        host.tap_label('URL whitelist')
        host.type_text('both.example, doubleclick.net')
        pump(host)
        host.draw()
        cfg = (host.sandbox / 'settings.cfg').read_text()
        self.assertIn('adblock_whitelist=both.example', cfg)
        self.assertIn('adblock_whitelist=doubleclick.net', cfg)
        host.tap_label('Back')
        host.draw()
        host.tap_label('Done')
        host.draw()
        host.tap(*ADDRESS)
        host.type_text('https://blocked.example/page')
        pump(host)
        self.assertIn('https://blocked.example/page', requests)
        self.assertIn('Blocked host page loaded', host.texts())
        requests.clear()
        host.tap(*ADDRESS)
        host.type_text('https://site.example/page')
        pump(host, 10000)
        texts = host.texts()
        self.assertIn('Blacklist page content', texts)
        self.assertNotIn('https://blocked.example/a.png', requests)
        self.assertIn('https://both.example/b.png', requests)
        self.assertIn('https://doubleclick.net/wl.png', requests)
        self.assertNotIn('https://site.example/ads/x.png', requests)
        self.assertIn('https://site.example/photo.png', requests)
        host2 = Host(ROOT, work, net=router(routes, requests))
        pump(host2)
        requests.clear()
        host2.tap(*ADDRESS)
        host2.type_text('https://site.example/page')
        pump(host2, 10000)
        self.assertNotIn('https://blocked.example/a.png', requests)
        self.assertIn('https://both.example/b.png', requests)
        self.assertIn('https://doubleclick.net/wl.png', requests)
        self.assertNotIn('https://site.example/ads/x.png', requests)
        self.assertIn('https://site.example/photo.png', requests)
        host2.tap(*MENU)
        host2.draw()
        host2.tap_label('Settings')
        host2.draw()
        host2.tap_label('Ad blocking')
        host2.draw()
        scroll_until(host2, 'URL blacklist')
        self.assertTrue(any('blocked.example, both.example' in t for t in host2.texts()), host2.texts())
        scroll_until(host2, 'URL whitelist')
        self.assertTrue(any('both.example, doubleclick.net' in t for t in host2.texts()), host2.texts())
        host2.tap_label('URL whitelist')
        self.assertEqual(host2.initial_text(), 'both.example, doubleclick.net')
        host2.cancel_text()
        host2.draw()

    def test_rich_css_border_radius_and_contrast(self):
        page = b'''<html><head><title>Rounded</title><style>
body{margin:0}
#card{width:200px;height:40px;border-radius:20px;background:#808080;color:#fff}
#chip{width:96px;height:16px;border:2px solid #000;border-radius:8px}
</style></head><body><div id="card">High contrast</div><div id="chip">Chip</div></body></html>'''
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        rects = kinds(host, 'rect')
        self.assertTrue(
            any(tget(c[5], 'fill', False) and int(tget(c[5], 'radius', 0)) == 20 for c in rects),
            rects,
        )
        self.assertTrue(
            any(
                tget(c[5], 'line_width', 0) == 2 and int(tget(c[5], 'radius', 0)) == 8
                for c in rects
            ),
            rects,
        )
        patterns = kinds(host, 'pattern')
        self.assertTrue(
            any(int(tget(c[5], 'density', 0)) >= 82 and int(c[3]) <= 220 and int(c[4]) <= 120 for c in patterns),
            patterns,
        )
        self.assertTrue(any('High contrast' in t for t in host.texts()))

    def test_streaming_button_and_header_background(self):
        page = b'''<html><head><title>Streaming</title></head><body>
<table bgcolor="#ff6600"><tr><td><span>Header Bar</span></td></tr></table>
<form action="/go"><input name="q" value="web browser"><input type="submit" value="Search"></form>
</body></html>'''
        routes = {HOME: (200, page, {'content-type': 'text/html'})}
        host = boot(router(routes), dark=False)
        self.assertTrue(any('Header Bar' in t for t in host.texts()))
        self.assertTrue(any('Search' in t for t in host.texts()))
        patterns = kinds(host, 'pattern')
        self.assertTrue(
            any(int(c[1]) == 0 and int(c[3]) == 480 and int(tget(c[5], 'density', 0)) == 67 for c in patterns),
            patterns,
        )
        rects = kinds(host, 'rect')
        self.assertTrue(
            any(
                tget(c[5], 'fill', False)
                and int(tget(c[5], 'radius', 0)) == 8
                and int(c[3]) < 200
                for c in rects
            ),
            rects,
        )
        self.assertTrue(
            any(tget(c[5], 'fill', False) and int(tget(c[5], 'radius', 0)) == 3 for c in rects),
            'text on halftone gets a paper backdrop',
        )
        dark = Host(ROOT, Path(tempfile.mkdtemp(dir=TMP, prefix='ink-stream-dark-')), net=router(routes), dark=True)
        pump(dark)
        dark_patterns = kinds(dark, 'pattern')
        self.assertTrue(
            any(int(c[1]) == 0 and int(c[3]) == 480 and int(tget(c[5], 'density', 0)) == 16 for c in dark_patterns),
            dark_patterns,
        )

    def test_acid1_css_layout_renders_boxes_floats_and_links(self):
        requests = []
        routes = {
            HOME: (301, b'', {'location': 'http://acid1.acidtests.org/'}),
            'http://acid1.acidtests.org/': (200, fixture('acid1.html'), {'content-type': 'text/html'}),
            'http://acid1.acidtests.org/sec5526c.htm': (
                200,
                b'<html><head><title>CSS1 parent</title></head><body><p>CSS1 parent page</p></body></html>',
                {'content-type': 'text/html'},
            ),
        }
        host = boot(router(routes, requests), dark=False)
        pump(host)
        self.assertIn('http://acid1.acidtests.org/', requests)
        texts = host.texts()
        for needle in (
            'toggle',
            'the world ends',
            'bang',
            'whimper',
            'pluot?',
            'bar',
            'maids,',
            'sing to',
            'me,',
            'erbarme',
            'dich',
            'This is a nonsensical document',
            'reference rendering,',
            'parent page',
        ):
            self.assertTrue(any(needle in t for t in texts), (needle, texts))
        patterns = kinds(host, 'pattern')
        self.assertGreaterEqual(len(patterns), 4, [str(c) for c in patterns])
        self.assertEqual(int(patterns[0][1]), 0, 'html background spans canvas left')
        self.assertEqual(int(patterns[0][2]), 64, 'html background starts under top bar')
        self.assertEqual(int(patterns[0][3]), 480, 'shrunken html background spans screen width')
        self.assertGreaterEqual(int(patterns[0][4]), 800, 'html background covers visible height')
        radios = [c for c in kinds(host, 'circle') if int(c[2]) > 64]
        self.assertEqual(len(radios), 2, 'Acid1 radio buttons are drawn inside the page')
        self.assertGreater(len(kinds(host, 'rect')), 10, 'borders and backgrounds are drawn')
        tap_link(host, 'parent page')
        pump(host)
        self.assertIn('http://acid1.acidtests.org/sec5526c.htm', requests)
        self.assertTrue(any('CSS1 parent page' in t for t in host.texts()), host.texts())

    def test_acid2_css_layout_renders_face_and_links(self):
        requests = []
        routes = {
            HOME: (301, b'', {'location': 'http://acid2.acidtests.org/'}),
            'http://acid2.acidtests.org/': (200, fixture('acid2.html'), {'content-type': 'text/html'}),
            'http://acid2.acidtests.org/reference.html': (
                200,
                b'<html><head><title>Reference</title></head><body><p>Acid2 reference page</p></body></html>',
                {'content-type': 'text/html'},
            ),
        }
        host = boot(router(routes, requests), dark=False)
        pump(host)
        self.assertIn('http://acid2.acidtests.org/', requests)
        texts = host.texts()
        for needle in ('Standards compliant?', 'Take The Acid2 Test', 'the reference', 'rendering'):
            self.assertTrue(any(needle in t for t in texts), (needle, texts))
        self.assertFalse(any('ERROR' in t for t in texts), texts)
        swipe(host, -2500)
        pos = host.find_text('Hello World!')
        self.assertIsNotNone(pos, host.texts())
        delta = pos[1] - 106
        if abs(delta) > 1:
            swipe(host, -delta)
            pos = host.find_text('Hello World!')
        self.assertIsNotNone(pos, host.texts())
        self.assertLessEqual(abs(pos[1] - 106), 2, pos)
        calls = host.draw()
        patterns = [c for c in calls if c[0] == b'pattern']
        self.assertGreater(len(patterns), 10)
        face_rects = [
            c for c in calls
            if c[0] == b'rect' and 72 <= int(c[1]) <= 240 and 172 <= int(c[2]) <= 340
        ]
        self.assertGreater(len(face_rects), 20)
        fixed_bar = [
            c for c in calls
            if c[0] == b'rect' and int(c[1]) == 132 and int(c[2]) == 172
            and int(c[3]) == 48 and c[5] is not None
            and tget(c[5], 'fill', False) and int(tget(c[5], 'color', -1)) == 15
        ]
        self.assertTrue(fixed_bar, 'fixed scalp bar stays painted at viewport coordinates while scrolled')
        self.assertGreater(len(kinds(host, 'clear')), 0)
        swipe(host, 3000)
        host.draw()
        self.assertTrue(any('Standards compliant?' in t for t in host.texts()), host.texts())
        tap_link(host, 'the reference')
        pump(host)
        self.assertIn('http://acid2.acidtests.org/reference.html', requests)
        self.assertTrue(any('Acid2 reference page' in t for t in host.texts()), host.texts())

    def test_acid3_executes_scripts(self):
        host = boot(router({
            HOME: (301, b'', {'location': 'http://acid3.acidtests.org/'}),
            'http://acid3.acidtests.org/': (200, fixture('acid3.html'), {'content-type': 'text/html'}),
        }))
        texts = host.texts()
        self.assertIn('Acid3', texts)
        score = None
        for t in texts:
            m = re.search(r'(\d+)/100', t)
            if m:
                score = int(m.group(1))
                break
        self.assertIsNotNone(score, texts)
        self.assertGreaterEqual(score, 50, 'the Lua JS subset passes a solid chunk of Acid3')
        self.assertFalse(any('Scripting must be enabled' in t for t in texts), texts)
        self.assertFalse(any('FAIL' == t for t in texts), texts)

    def test_web_storage_local_session_origin_and_relaunch(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-webstorage-'))
        write_page = (b'<html><head><title>Storage Write</title></head><body><main>'
                      b'<p id="out">wait</p></main><script>'
                      b'localStorage.setItem("k", "v1");'
                      b'sessionStorage.setItem("s", "temp");'
                      b'document.getElementById("out").textContent = "stored " + localStorage.getItem("k") + "|" + sessionStorage.getItem("s");'
                      b'</script></body></html>')
        read_page = (b'<html><head><title>Storage Read</title></head><body><main>'
                     b'<p id="out">wait</p></main><script>'
                     b'var l = localStorage.getItem("k"); var s = sessionStorage.getItem("s");'
                     b'document.getElementById("out").textContent = "read " + l + "|" + String(s);'
                     b'</script></body></html>')
        other_page = (b'<html><head><title>Storage Other</title></head><body><main>'
                      b'<p id="out">wait</p></main><script>'
                      b'var v = localStorage.getItem("k"); localStorage.setItem("o", "two");'
                      b'document.getElementById("out").textContent = "other " + String(v);'
                      b'</script></body></html>')
        routes = {
            HOME: (200, write_page, {'content-type': 'text/html'}),
            'https://other.test/page': (200, other_page, {'content-type': 'text/html'}),
        }
        host = Host(ROOT, work, net=router(routes))
        pump(host)
        self.assertIn('stored v1|temp', host.texts())
        self.assertEqual([p.name for p in host.sandbox.glob('*.tmp')], [])
        self.assertTrue(list(host.sandbox.glob('ls_*_*.dat')), 'localStorage file created')
        routes[HOME] = (200, read_page, {'content-type': 'text/html'})
        host2 = Host(ROOT, work, net=router(routes))
        pump(host2)
        self.assertIn('read v1|null', host2.texts())
        self.assertTrue(list(host2.sandbox.glob('ls_*_*.dat')), 'localStorage file present after relaunch')
        host2.tap(*ADDRESS)
        host2.type_text('https://other.test/page')
        pump(host2)
        self.assertIn('other null', host2.texts())
        host2.tap(*ADDRESS)
        host2.type_text(HOME)
        pump(host2)
        self.assertIn('read v1|null', host2.texts())

    def test_web_cookies_document_and_request_headers_persist(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-cookies-'))
        set_page = (b'<html><head><title>Cookie Set</title></head><body><main>'
                    b'<p id="out">wait</p></main><script>'
                    b'document.cookie = "theme=dark; Path=/";'
                    b'document.cookie = "sid=abc; Path=/";'
                    b'document.getElementById("out").textContent = document.cookie;'
                    b'</script></body></html>')
        read_page = (b'<html><head><title>Cookie Read</title></head><body><main>'
                     b'<p id="out">wait</p></main><script>'
                     b'document.getElementById("out").textContent = document.cookie;'
                     b'</script></body></html>')
        routes = {HOME: (200, set_page, {'content-type': 'text/html'})}
        seen = []
        host = Host(ROOT, work, net=header_router(routes, seen))
        pump(host)
        texts = host.texts()
        self.assertTrue(any('theme=dark' in t and 'sid=abc' in t for t in texts), texts)
        self.assertIsNone(request_header(seen, HOME, 'Cookie'), 'first request has no cookies yet')
        self.assertTrue((host.sandbox / 'cookies.txt').exists(), 'cookie jar persisted')
        next_url = 'https://m.wikipedia.com/next'
        routes[next_url] = (200, read_page, {'content-type': 'text/html'})
        host.tap(*ADDRESS)
        host.type_text(next_url)
        pump(host)
        cookie = request_header(seen, next_url, 'Cookie') or ''
        self.assertIn('theme=dark', cookie)
        self.assertIn('sid=abc', cookie)
        self.assertTrue(any('theme=dark' in t and 'sid=abc' in t for t in host.texts()), host.texts())
        routes[HOME] = (200, read_page, {'content-type': 'text/html'})
        seen.clear()
        host2 = Host(ROOT, work, net=header_router(routes, seen))
        pump(host2)
        cookie = request_header(seen, HOME, 'Cookie') or ''
        self.assertIn('theme=dark', cookie)
        self.assertIn('sid=abc', cookie)
        self.assertTrue(any('theme=dark' in t and 'sid=abc' in t for t in host2.texts()), host2.texts())

    def test_web_cache_etag_304_and_windows1252_charset(self):
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-webcache-'))
        page = (b'<html><head><title>Cached</title></head><body><main>'
                b'<p>Caf\xe9 \x80 prices</p></main></body></html>')
        seen = []
        state = {'first': True}

        def home(url, headers, method='GET', payload=None):
            if headers.get('If-None-Match') == '"p1"' and not state['first']:
                return 304, b'', {'ETag': '"p1"', 'content-type': 'text/html; charset=windows-1252'}
            state['first'] = False
            return 200, page, {'ETag': '"p1"', 'content-type': 'text/html; charset=windows-1252'}

        routes = {HOME: home}
        host = Host(ROOT, work, net=header_router(routes, seen))
        pump(host)
        self.assertIn('Café € prices', host.texts())
        self.assertTrue((host.sandbox / 'httpcache.idx').exists(), 'cache index persisted')
        self.assertIsNone(request_header(seen, HOME, 'If-None-Match'))
        host.tap(*RELOAD)
        pump(host)
        self.assertEqual(request_header(seen, HOME, 'If-None-Match'), '"p1"')
        self.assertIn('Café € prices', host.texts())
        seen.clear()
        host2 = Host(ROOT, work, net=header_router(routes, seen))
        pump(host2)
        self.assertEqual(request_header(seen, HOME, 'If-None-Match'), '"p1"')
        self.assertIn('Café € prices', host2.texts())

    def test_web_xhr_and_fetch_async(self):
        page = (b'<html><head><title>Async Web</title></head><body><main>'
                b'<p id="x">wait</p><p id="f">wait</p><p id="e">wait</p></main><script>'
                b'var x = new XMLHttpRequest();'
                b'x.open("GET", "/data", true);'
                b'x.onload = function () { document.getElementById("x").textContent = "xhr " + x.status + " " + x.responseText + " " + x.getResponseHeader("X-Test"); };'
                b'x.send();'
                b'fetch("/json").then(function (r) { return r.text(); }).then(function (t) { document.getElementById("f").textContent = "fetch " + t; });'
                b'fetch("/missing").catch(function () { document.getElementById("e").textContent = "fetch err"; });'
                b'</script></body></html>')
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/data': (200, b'data-ok', {'content-type': 'text/plain', 'X-Test': 'yes'}),
            'https://m.wikipedia.com/json': (200, b'fetch-ok', {'content-type': 'text/plain'}),
            'https://m.wikipedia.com/missing': (404, b'not found', {'content-type': 'text/plain'}),
        }
        host = boot(router(routes))
        pump(host, 1000)
        texts = host.texts()
        self.assertTrue(any('xhr 200 data-ok yes' in t for t in texts), texts)
        self.assertTrue(any('fetch fetch-ok' in t for t in texts), texts)
        self.assertTrue(any('fetch err' in t for t in texts), texts)
        self.assertEqual(len([c for c in kinds(host, 'text') if b'wait' in c[3]]), 0, 'all async placeholders replaced')


    def test_data_uri_image_and_modern_dom_style_media(self):
        data_png = ('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
                    '+A8AAQUBAScY42YAAAAASUVORK5CYII=')
        page = (
            '<html><head><title>Modern</title><style>'
            '.outer .inner{display:none}[data-hidden]{display:none}'
            '#out{width:120px;float:left;position:absolute}'
            '</style></head><body><main>'
            '<p id="out">style</p>'
            '<div class="outer"><span class="inner">hidden descendant</span></div>'
            '<div data-hidden>hidden attribute</div>'
            f'<img src="data:image/png;base64,{data_png}" width="40" height="40" alt="Data">'
            '<script>'
            'var c=document.createElement("canvas");'
            'var ok=c.tagName==="CANVAS"&&c.width===300&&c.height===150;'
            'c.width=120;c.height=80;var g=c.getContext("2d");'
            'var v=document.createElement("video");'
            'var e=document.getElementById("out");'
            'var s=document.defaultView.getComputedStyle(e,"");'
            'e.textContent=[s.width,s.cssFloat,s.position,ok,c.width,c.height,'
            'typeof g.fillRect,typeof g.measureText,g===c.getContext("2d"),'
            'typeof v.play,typeof v.canPlayType,v.canPlayType("video/mp4")].join("|");'
            '</script></main></body></html>'
        ).encode()
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host, 1000)
        texts = host.texts()
        joined = ' '.join(texts)
        self.assertIn('120px|left|absolute|true|120|80', joined)
        self.assertIn('function|function|maybe', joined)
        self.assertFalse(any('hidden descendant' in t for t in texts), texts)
        self.assertFalse(any('hidden attribute' in t for t in texts), texts)
        self.assertTrue(kinds(host, 'image'), 'data URI image is decoded and drawn')

    def test_es_modules_import_export_and_inline_module(self):
        page = (
            b'<html><head><title>Modules</title></head><body><main>'
            b'<p id="out">wait</p><p id="inline">wait2</p>'
            b'<script type="module" src="/mod-main.js"></script>'
            b'<script type="module">import { add } from "./lib.js";'
            b'document.getElementById("inline").textContent = "inline " + add(10, 20);</script>'
            b'</main></body></html>'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/mod-main.js': (
                200,
                b'import { add } from "./lib.js";'
                b'import label from "/def.js";'
                b'document.getElementById("out").textContent = "mod " + add(2, 3) + " " + label;',
                {'content-type': 'application/javascript'},
            ),
            'https://m.wikipedia.com/lib.js': (
                200,
                b'export function add(a, b) { return a + b; } export const unused = 1;',
                {'content-type': 'application/javascript'},
            ),
            'https://m.wikipedia.com/def.js': (
                200,
                b'export default "ok";',
                {'content-type': 'application/javascript'},
            ),
        }
        host = boot(router(routes))
        pump(host, 1500)
        texts = host.texts()
        self.assertIn('mod 5 ok', texts)
        self.assertIn('inline 30', texts)

    def test_progressive_rendering_shows_partial_lines_before_ready(self):
        paragraphs = ''.join(
            f'<p>Paragraph {i} with enough words to wrap onto several lines for progressive layout testing.</p>'
            for i in range(60)
        )
        page = f'<html><head><title>Progressive</title></head><body><main>{paragraphs}</main></body></html>'.encode()
        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-progressive-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = Host(ROOT, work, net=router({HOME: (200, page, {'content-type': 'text/html'})}))
        early = host.texts()
        self.assertTrue(any('Paragraph 0 ' in t for t in early), early)
        self.assertFalse(any('Paragraph 59' in t for t in early), early)
        pill = [c for c in kinds(host, 'circle') if int(c[2]) > host.height - 60]
        self.assertEqual(len(pill), 3, 'partial snapshots show the animated loading dots')
        logfile = host.sandbox / 'browser.log'
        early_log = logfile.read_text()
        self.assertIn('page: progress', early_log)
        self.assertNotIn('page: ready', early_log)
        pump(host, 5000)
        log = logfile.read_text()
        self.assertIn('page: progress', log)
        self.assertLess(log.index('page: progress'), log.index('page: ready'))
        self.assertIn('page: ready https://m.wikipedia.com/ 180 lines', log)
        self.assertIn('page: settled', log)
        scroll_until(host, 'Paragraph 59', tries=16)
        host.draw()
        pill = [c for c in kinds(host, 'circle') if int(c[2]) > host.height - 60]
        self.assertEqual(pill, [], 'loading dots disappear after the page is ready')

    def test_reload_releases_previous_layout_before_response(self):
        paragraphs = ''.join(
            f'<p>Row {i} text content for reload memory measurement.</p>'
            for i in range(3000)
        )
        page = f'<html><head><title>Big reload</title></head><body><main>{paragraphs}</main></body></html>'.encode()
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html', 'cache-control': 'no-store'})}),
        )
        self.assertTrue(any('Row 0' in t for t in host.texts()))
        before = host.lua_gc()
        host.net_busy = 1
        host.tap(*RELOAD)
        during = host.lua_gc()
        self.assertLess(during, before - 64 * 1024, (before, during))
        self.assertEqual(list(host.sandbox.glob('*.lay')), [])
        pump(host, 5000)
        self.assertTrue(any('Row 0' in t for t in host.texts()))
        self.assertLessEqual(len(list(host.sandbox.glob('*.lay'))), 1)

    def test_layout_spill_write_failure_degrades_to_full_in_memory_page(self):
        parts = [b'<html><head><title>Spill fail</title></head><body><main>']
        for i in range(320):
            parts.append(
                ('<p>Paragraph %d with enough words to wrap across the screen and exercise fallback.</p>' % i).encode()
            )
        parts.append(b'</main></body></html>')
        page = b''.join(parts)

        class NoSpillHost(Host):
            def storage_write(self, name, data):
                if name.endswith(b'.lay'):
                    return False
                return super().storage_write(name, data)

            def storage_append(self, name, data):
                if name.endswith(b'.lay'):
                    return False
                return super().storage_append(name, data)

        work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-spillfail-'))
        (work / 'app').mkdir(parents=True, exist_ok=True)
        (work / 'app' / 'settings.cfg').write_text(settings_cfg(log='debug'))
        host = NoSpillHost(ROOT, work, net=router({HOME: (200, page, {'content-type': 'text/html'})}))
        pump(host)
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('layout spill failed; kept page in memory', log)
        self.assertIn('page: ready https://m.wikipedia.com/ 640 lines', log)
        self.assertEqual(list(host.sandbox.glob('*.lay')), [])
        for _ in range(80):
            host.key('right')
            if any('Paragraph 319' in t for t in host.texts()):
                break
        self.assertTrue(any('Paragraph 319' in t for t in host.texts()), host.texts())

    def test_rich_complexity_limit_falls_back_to_full_streaming_layout(self):
        boxes = ''.join(
            '<div style="border:1px solid #000;background:#ccc;padding:1px;margin:1px;position:relative">'
            'Box %d</div>' % i
            for i in range(1500)
        )
        page = ('<html><head><title>Rich cap</title></head><body><main>%s</main></body></html>' % boxes).encode()
        host = boot(
            router({HOME: (200, page, {'content-type': 'text/html'})}),
            settings=settings_cfg(log='debug'),
        )
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('rich layout limited, falling back to streaming', log)
        self.assertIn('page: ready https://m.wikipedia.com/ 1500 lines', log)
        self.assertFalse(any('Box' in t and 'page' in t for t in host.texts()[:5]))
        self.assertTrue(host.texts())

    def test_svg_raster_cache_avoids_refetch_and_survives_reload(self):
        svg = (
            b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">'
            b'<rect x="4" y="4" width="40" height="40" fill="black"/></svg>'
        )
        page = (
            b'<html><head><title>SVG cache</title></head><body><main>'
            b'<p>Logo below</p><img src="https://cdn.example/icon.svg" width="64" height="64" alt="Icon">'
            b'</main></body></html>'
        )
        requests = []
        routes = {
            'https://m.wikipedia.com/svg': (200, page, {'content-type': 'text/html'}),
            'https://cdn.example/icon.svg': (200, svg, {'content-type': 'image/svg+xml'}),
        }
        host = boot(router(routes, requests), settings=settings_cfg(log='debug'))
        navigate = lambda url: (host.tap(*ADDRESS), host.type_text(url), pump(host))
        navigate('https://m.wikipedia.com/svg')
        pump(host, 1000)
        host.draw()
        self.assertTrue(kinds(host, 'image'), host.texts())
        self.assertEqual(requests.count('https://cdn.example/icon.svg'), 1)
        self.assertTrue(list(host.sandbox.glob('ir_*_*.bmp')), 'SVG raster stored in persistent cache')
        host.heap_bytes = 960 * 1024 + 8000
        host.tap(*RELOAD)
        pump(host, 1000)
        host.draw()
        self.assertTrue(kinds(host, 'image'), host.texts())
        self.assertEqual(requests.count('https://cdn.example/icon.svg'), 1, 'reload uses raster cache near heap budget')
        navigate(HOME)
        navigate('https://m.wikipedia.com/svg')
        pump(host, 1000)
        host.draw()
        self.assertTrue(kinds(host, 'image'), host.texts())
        self.assertEqual(requests.count('https://cdn.example/icon.svg'), 1, 'revisit uses persistent raster cache')

    def test_data_uri_svg_image_and_network_svg_image(self):
        inline = (
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">'
            '<style>.label { fill: #ffffff }</style>'
            '<defs><linearGradient id="g"><stop offset="0" stop-color="#000"/>'
            '<stop offset="1" stop-color="#666"/></linearGradient></defs>'
            '<rect x="4" y="4" width="40" height="40" fill="url(#g)"/>'
            '<text class="label" x="8" y="28" font-size="12">Hi</text></svg>'
        )
        encoded = urllib.parse.quote(inline, safe='')
        page = (
            '<html><head><title>SVG</title></head><body><main><p>Pictures</p>'
            f'<img src="data:image/svg+xml,{encoded}" width="48" height="48" alt="Inline">'
            '<img src="https://cdn.example.org/icon.svg" width="64" height="64" alt="Network">'
            '</main></body></html>'
        ).encode()
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://cdn.example.org/icon.svg': (
                200,
                inline.encode(),
                {'content-type': 'image/svg+xml'},
            ),
        }
        host = boot(router(routes))
        pump(host, 1500)
        self.assertIn('Pictures', host.texts())
        self.assertEqual(len(kinds(host, 'image')), 2)
        self.assertEqual(len(host.live_images), 2)

    def test_svg_malformed_oversized_unsupported_and_prolog_images(self):
        prolog = (
            '<?xml version="1.0" encoding="UTF-8"?>\n<!--'
            + ('prolog padding ' * 120)
            + '-->\n<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" '
            '"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [<!ENTITY x "y">]>\n'
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">'
            '<rect x="4" y="4" width="24" height="24" fill="black"/></svg>'
        ).encode()
        malformed = (
            b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">'
            b'<rect x="4" y="4" width="24" height="24" fill="black"/>'
        )
        unsupported = (
            b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">'
            b'<metadata>Hello</metadata></svg>'
        )
        oversized = (
            b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><!--'
            + b'x' * 262200
            + b'--></svg>'
        )
        self.assertGreater(len(oversized), 262144)
        page = (
            b'<html><head><title>SVG fallback</title></head><body><main><p>SVG page</p>'
            b'<img src="https://cdn.example/prolog.svg" width="220" height="60" alt="Prolog">'
            b'<img src="https://cdn.example/bad.svg" width="220" height="60" alt="Malformed">'
            b'<img src="https://cdn.example/text.svg" width="220" height="60" alt="Unsupported">'
            b'<img src="https://cdn.example/junk.svg" width="220" height="60" alt="Junk">'
            b'<img src="https://cdn.example/huge.svg" width="220" height="60" alt="Huge">'
            b'</main></body></html>'
        )
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://cdn.example/prolog.svg': (200, prolog, {'content-type': 'image/svg+xml'}),
            'https://cdn.example/bad.svg': (200, malformed, {'content-type': 'image/svg+xml'}),
            'https://cdn.example/text.svg': (200, unsupported, {'content-type': 'image/svg+xml'}),
            'https://cdn.example/junk.svg': (200, b'not an svg image', {'content-type': 'image/svg+xml'}),
            'https://cdn.example/huge.svg': (200, oversized, {'content-type': 'image/svg+xml'}),
        }
        host = boot(router(routes), settings=settings_cfg(log='debug'))
        pump(host, 2000)
        host.draw()
        texts = host.texts()
        joined = ' | '.join(texts)
        self.assertIn('SVG page', joined)
        self.assertEqual(len(kinds(host, 'image')), 1, texts)
        for alt in ('Malformed', 'Unsupported', 'Junk', 'Huge'):
            self.assertIn(alt, joined)
        self.assertGreaterEqual(joined.count('unavailable'), 4, texts)
        self.assertNotIn('page: failed', (host.sandbox / 'browser.log').read_text())

    def test_svg_corrupt_raster_cache_recovers_without_failure(self):
        svg = (
            b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">'
            b'<rect x="4" y="4" width="40" height="40" fill="black"/></svg>'
        )
        page = (
            b'<html><head><title>SVG cache</title></head><body><main>'
            b'<p>Logo below</p><img src="https://cdn.example/icon.svg" width="64" height="64" alt="Icon">'
            b'</main></body></html>'
        )
        requests = []
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://cdn.example/icon.svg': (200, svg, {'content-type': 'image/svg+xml'}),
        }
        host = boot(router(routes, requests), settings=settings_cfg(log='debug'))
        pump(host, 1500)
        host.draw()
        self.assertTrue(kinds(host, 'image'), host.texts())
        self.assertEqual(requests.count('https://cdn.example/icon.svg'), 1)
        cache_files = list(host.sandbox.glob('ir_*_*.bmp'))
        self.assertTrue(cache_files)
        original = cache_files[0].read_bytes()
        self.assertTrue(original.startswith(b'BM'))
        cache_files[0].write_bytes(b'BM' + b'\0' * (len(original) - 2))
        host.tap(*RELOAD)
        pump(host, 1500)
        host.draw()
        self.assertTrue(kinds(host, 'image'), host.texts())
        self.assertEqual(requests.count('https://cdn.example/icon.svg'), 2)
        cache_files = list(host.sandbox.glob('ir_*_*.bmp'))
        self.assertTrue(cache_files)
        cache_files[0].write_bytes(b'BM')
        host.tap(*RELOAD)
        pump(host, 1500)
        host.draw()
        self.assertTrue(kinds(host, 'image'), host.texts())
        self.assertEqual(requests.count('https://cdn.example/icon.svg'), 3)

    def test_svg_raster_heap_stays_bounded_with_host_lua_gc(self):
        host = boot(
            router({
                HOME: (
                    200,
                    b'<html><head><title>Home</title></head><body><main><p>Home</p></main></body></html>',
                    {'content-type': 'text/html'},
                ),
            })
        )
        host.L.execute("__web = require('lazy_web')")
        setattr(host.g, '__gc_fn', host._gc)
        parts = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">']
        for i in range(1, 97):
            x = (i * 37) % 220
            y = (i * 53) % 220
            if i % 3 == 0:
                parts.append(
                    f'<rect x="{x}" y="{y}" width="30" height="24" '
                    f'fill="#{(i * 17) % 256:02x}{(i * 31) % 256:02x}{(i * 47) % 256:02x}"/>'
                )
            elif i % 3 == 1:
                parts.append(
                    f'<circle cx="{x + 10}" cy="{y + 10}" r="14" fill="black" '
                    'stroke="red" stroke-width="2"/>'
                )
            else:
                parts.append(
                    f'<path d="M{x} {y} L{x + 30} {y + 5} Q{x + 20} {y + 25} {x + 5} {y + 20} Z" '
                    'fill="#333" stroke="#fff" stroke-width="1"/>'
                )
        parts.append('</svg>')
        setattr(host.g, '__svg', ''.join(parts).encode())

        def measure(dim):
            host.L.execute("__chunks = 0; __peak = 0; __big = false; __dims = ''")
            base = host.lua_gc()
            host.L.execute(
                f'''
                local w, h = __web.svg.bmp(__svg, {{ max_w = {dim}, max_h = {dim} }}, function(chunk)
                  __chunks = __chunks + 1
                  if #chunk > 2048 then __big = true end
                  if __chunks % 16 == 1 then
                    __gc_fn('collect')
                    local m = __gc_fn('count') * 1024
                    if m > __peak then __peak = m end
                  end
                end)
                __dims = tostring(w) .. 'x' .. tostring(h)
                '''
            )
            dims = host.L.eval('__dims')
            if isinstance(dims, bytes):
                dims = dims.decode()
            return host.L.eval('__peak') - base, int(host.L.eval('__chunks')), dims, host.lua_gc() - base

        small_peak, small_chunks, small_dims, small_after = measure(32)
        large_peak, large_chunks, large_dims, large_after = measure(256)
        self.assertEqual(small_dims, '32x32')
        self.assertEqual(small_chunks, 33)
        self.assertEqual(large_dims, '256x256')
        self.assertEqual(large_chunks, 257)
        self.assertFalse(bool(host.L.eval('__big')))
        self.assertLess(large_peak, 320 * 1024)
        self.assertLess(large_peak - small_peak, 128 * 1024)
        self.assertLess(abs(small_after), 32 * 1024)
        self.assertLess(abs(large_after), 32 * 1024)

    def test_segmented_mode_and_js_toggles_show_active_option(self):
        host = boot(router(portal_routes()))
        host.tap(*MENU)
        host.draw()
        texts = host.texts()
        for label in ('Mobile', 'Desktop', 'Text only', 'JS on', 'JS step', 'JS off'):
            self.assertIn(label, texts)

        def outlined(label):
            tx, ty = host.find_text(label)
            for c in kinds(host, 'rect'):
                x, y, w, h = int(c[1]), int(c[2]), int(c[3]), int(c[4])
                if (
                    tget(c[5], 'line_width', 0) == 2
                    and w <= 160
                    and h <= 36
                    and x <= tx <= x + w
                    and y <= ty <= y + h
                ):
                    return True
            return False

        self.assertTrue(outlined('Mobile'))
        self.assertFalse(outlined('Desktop'))
        self.assertFalse(outlined('Text only'))
        self.assertTrue(outlined('JS on'))
        self.assertFalse(outlined('JS step'))
        self.assertFalse(outlined('JS off'))

        host.tap_label('JS step')
        host.draw()
        host.tap(*MENU)
        host.draw()
        self.assertTrue(outlined('JS step'))
        self.assertFalse(outlined('JS on'))

        host.tap_label('Desktop')
        pump(host)
        self.assertIn('site=www.wikipedia.org desktop=on', (host.sandbox / 'settings.cfg').read_text())
        host.tap(*MENU)
        host.draw()
        self.assertTrue(outlined('Desktop'))
        self.assertFalse(outlined('Mobile'))

        host.tap_label('Text only')
        pump(host)
        host.tap(*MENU)
        host.draw()
        self.assertTrue(outlined('Text only'))
        self.assertFalse(outlined('Desktop'))
        self.assertIn('site=www.wikipedia.org mode=text', (host.sandbox / 'settings.cfg').read_text())

    def test_text_only_mode_skips_images_css_and_scripts(self):
        page = (
            b'<html><head><title>Text mode</title><style>'
            b'.styled{background-color:#ff0000;font-size:32px}'
            b'</style></head><body><main>'
            b'<h1>Heading</h1>'
            b'<p id="out" class="styled" bgcolor="#ff6600">Static text <a href="/next">link</a></p>'
            b'<img src="/pic.png" width="100" height="100" alt="Photo">'
            b'<script>document.getElementById("out").textContent = "script ran";</script>'
            b'</main></body></html>'
        )
        requests = []
        routes = {
            HOME: (200, page, {'content-type': 'text/html'}),
            'https://m.wikipedia.com/pic.png': (200, png(100, 100), {'content-type': 'image/png'}),
        }
        host = boot(
            router(routes, requests),
            settings=settings_cfg() + 'site=m.wikipedia.com mode=text\n',
        )
        texts = host.texts()
        self.assertIn('Heading', texts)
        self.assertTrue(any('Static text' in t for t in texts), texts)
        self.assertTrue(any('link' in t for t in texts), texts)
        self.assertFalse(any('script ran' in t for t in texts), texts)
        self.assertFalse(any(u.endswith('/pic.png') for u in requests), requests)
        self.assertNotIn('lazy_js', host.requires)
        self.assertNotIn('lazy_web', host.requires)
        patterns = kinds(host, 'pattern')
        self.assertFalse(
            any(tget(c[5], 'density', 0) == 67 for c in patterns),
            patterns,
        )

    def test_omnibar_progress_bar_tracks_loading(self):
        host = boot(router(portal_routes()))
        host.net_busy = 80
        host.tap(*ADDRESS)
        host.type_text(HOME)
        host.advance(260)

        def progress_widths():
            host.draw()
            widths = []
            for c in kinds(host, 'line'):
                if (
                    int(c[2]) == int(c[4])
                    and 40 <= int(c[2]) <= 55
                    and tget(c[5], 'line_width', 0) == 3
                ):
                    widths.append(abs(int(c[3]) - int(c[1])))
            return widths

        first = max(progress_widths())
        self.assertGreater(first, 0)
        host.advance(260)
        second = max(progress_widths())
        self.assertGreaterEqual(second, first)
        host.net_busy = 0
        pump(host, 5000)
        self.assertEqual(progress_widths(), [])

    def test_browser_log_marks_page_lifecycle_for_test_sync(self):
        host = boot(router(portal_routes()))
        logfile = host.sandbox / 'browser.log'
        self.assertTrue(logfile.exists(), 'browser.log is flushed during page lifecycle')
        log = logfile.read_text()
        self.assertIn('page: open', log)
        self.assertIn('page: ready', log)
        self.assertIn('page: settled', log)

    def test_browser_log_settles_after_async_dom_update(self):
        page = (b'<html><head><title>Settle</title></head><body><main><p id="out">wait</p></main>'
                b'<script>'
                b'var x = new XMLHttpRequest(); x.open("GET", "/slow", true); x.send(); x.abort();'
                b'document.getElementById("out").textContent = "aborted";'
                b'setTimeout(function () { document.getElementById("out").textContent = "done"; }, 50);'
                b'</script></body></html>')
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}),
                    settings=settings_cfg(log='debug'))
        self.assertIn('done', host.texts())
        log = (host.sandbox / 'browser.log').read_text()
        self.assertIn('page: open', log)
        self.assertIn('page: ready', log)
        self.assertIn('page: rerender 1', log)
        self.assertIn('page: settled', log)
        self.assertLess(log.index('page: ready'), log.index('page: rerender 1'))
        self.assertLess(log.index('page: rerender 1'), log.index('page: settled'))


class PackageDataTest(unittest.TestCase):
    def test_data_section_carries_all_locale_catalogs(self):
        import json
        import struct

        import xtpack

        files = xtpack.collect_data_files(ROOT)
        by_name = dict(files)
        self.assertIn('banks.tsv', by_name)
        locale_files = sorted(p.name for p in (ROOT / 'data').glob('*.txt'))
        self.assertEqual(len(locale_files), 24)
        rows = {line.split('\t')[0]: line.split('\t') for line in by_name['banks.tsv'].decode().splitlines()}
        for name in locale_files:
            raw = (ROOT / 'data' / name).read_bytes()
            self.assertEqual(by_name.get(name), raw)
            self.assertEqual(rows[name][2], '0', f'{name} must not be stride-reduced')
            self.assertEqual(int(rows[name][1]), len(raw.decode('utf-8').splitlines()))
        self.assertIn('icons.tsv', by_name)
        self.assertEqual(rows['icons.tsv'][2], '0', 'icons.tsv must not be stride-reduced')
        self.assertIn(b'search_engine', by_name['icons.tsv'])
        self.assertIn('adblock.tsv', by_name)
        self.assertEqual(rows['adblock.tsv'][2], '0', 'adblock.tsv must not be stride-reduced')
        self.assertIn(b'host\tdoubleclick.net', by_name['adblock.tsv'])
        blob = xtpack.build_xtdt(files)
        got = dict(xtpack.read_xtdt(blob))
        for name in locale_files + ['icons.tsv', 'adblock.tsv']:
            self.assertEqual(got[name], by_name[name])
        manifest = json.loads((ROOT / 'manifest.json').read_text())
        pkg, dek = xtpack.build_container(manifest, xtpack.device_pubkey(), [('index.lua', b'return 1')], files)
        sec = xtpack.xtapp.licorice_sections(pkg)
        self.assertTrue(sec['feature_mask'] & xtpack.FEATURE_DATA)
        self.assertGreater(sec['data'][1], 0)
        man_len = struct.unpack_from('<I', pkg, 0x14)[0]
        obj = json.loads(pkg[0x80:0x80 + man_len])
        self.assertIn('iv_data', obj)
        self.assertIn('hmac_data', obj)
        off, length = sec['data']
        plain = xtpack.xtapp.licorice_ctr(dek, bytes.fromhex(obj['iv_data']), pkg[off:off + length])
        unpacked = dict(xtpack.read_xtdt(plain))
        self.assertEqual(unpacked['locale_tr.txt'], by_name['locale_tr.txt'])
        self.assertEqual(unpacked['icons.tsv'], by_name['icons.tsv'])
        self.assertEqual(unpacked['adblock.tsv'], by_name['adblock.tsv'])

    def test_streamed_code_section_above_in_ram_limit(self):
        import json

        import xtpack

        manifest = json.loads((ROOT / 'manifest.json').read_text())
        big = [('index.lua', b'return 1\n'), ('module.lua', b'--' + b'x' * 530000 + b'\n')]
        plain = xtpack.xtapp.build_xtco(big)
        self.assertGreater(len(plain), xtpack.xtapp.LICORICE_INMEM_MAX)
        self.assertLessEqual(len(plain), xtpack.xtapp.LICORICE_FILE_MAX)
        pkg, _ = xtpack.build_container(manifest, xtpack.device_pubkey(), big, [])
        sec = xtpack.xtapp.licorice_sections(pkg)
        self.assertGreater(sec['code'][1], xtpack.xtapp.LICORICE_INMEM_MAX)


if __name__ == '__main__':
    unittest.main()
