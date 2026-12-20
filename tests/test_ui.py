import io
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host

FIXTURES = ROOT / 'fixtures'
TMP = '/tmp/opencode' if Path('/tmp/opencode').is_dir() else None

HOME = 'https://m.wikipedia.com/'
PORTAL = 'https://www.wikipedia.org/'
ARTICLE = 'https://en.wikipedia.org/'
LOGO = 'https://www.wikipedia.org/portal/logo.png'
SEARCH = 'https://www.wikipedia.org/search-redirect.php'
SAFARI = 'https://upload.example.org/safari.jpg'


def fixture(name):
    return (FIXTURES / name).read_bytes()


def png(w=40, h=40, value=120):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'PNG')
    return buf.getvalue()


def jpeg(w=250, h=163, value=160):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'JPEG')
    return buf.getvalue()


def webp(w=32, h=32, value=90):
    buf = io.BytesIO()
    Image.new('L', (w, h), value).save(buf, 'WEBP', lossless=False)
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


def boot(net, dark=False):
    work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-browser-'))
    host = Host(ROOT, work, net=net, dark=dark)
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


def tap_link(host, line_part, word=None):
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
        host.tap(x, y + 8)
        host.draw()
        return
    raise AssertionError((line_part, word, host.texts()))


class BrowserTest(unittest.TestCase):
    def test_startup_follows_redirects_and_renders_portal(self):
        requests = []
        host = boot(router(portal_routes(), requests))
        self.assertEqual(requests[0], HOME)
        self.assertIn('https://m.wikipedia.org/', requests)
        self.assertIn(PORTAL, requests)
        texts = host.texts()
        self.assertIn('Wikipedia', texts)
        self.assertIn('www.wikipedia.org', texts)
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
        self.assertIn('Web browser - Wikipedia', texts)
        self.assertTrue(any('web browser' in t and 'abbreviated' in t for t in texts) or 'Web browser' in texts)
        self.assertFalse(any('Hidden boilerplate' in t for t in texts), texts)
        # Follow the first paragraph link Safari.
        tap_link(host, 'A web browser', 'Safari')
        pump(host)
        self.assertTrue(any('Safari page' in t for t in host.texts()), host.texts())
        host.key('back')
        pump(host)
        self.assertIn('Web browser - Wikipedia', host.texts())
        # Back chevron in the header returns to the portal.
        host.tap(22, 30)
        pump(host)
        self.assertIn('Wikipedia', host.texts())
        self.assertTrue(any('English 7,275,000+' in t for t in host.texts()))

    def test_search_form_submits_hidden_and_selected_fields(self):
        requests = []
        host = boot(router(portal_routes(), requests))
        for _ in range(4):
            host.draw()
            if host.find_text('search'):
                break
            host.tap_label('Next')
            host.draw()
        host.tap_label('search')
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), '')
        host.type_text('test query')
        pump(host)
        self.assertTrue(any('family=wikipedia' in u and 'language=en' in u and 'search=test%20query' in u
                            for u in requests), requests)
        self.assertIn('Search done', host.texts())
        self.assertIn('Search results page', host.texts())

    def test_address_bar_edits_and_reloads(self):
        requests = []
        host = boot(router(portal_routes(article_routes()), requests))
        host.tap(100, 30)
        self.assertIsNotNone(host.pending_input)
        self.assertEqual(host.initial_text(), 'https://www.wikipedia.org/')
        host.type_text('en.wikipedia.org/wiki/Web_browser')
        pump(host)
        self.assertIn('Web browser - Wikipedia', host.texts())
        page_url = 'https://en.wikipedia.org/wiki/Web_browser'
        before = sum(1 for u in requests if u == page_url)
        host.tap_label('Reload')
        pump(host)
        after = sum(1 for u in requests if u == page_url)
        self.assertEqual(after, before + 1, 'reload requests the page again')

    def test_address_bar_plain_words_search(self):
        requests = []
        routes = portal_routes({
            'https://en.wikipedia.org/w/index.php?search=': (
                200, b'<html><head><title>Search web</title></head><body><p>Found page</p></body></html>',
                {'content-type': 'text/html'}),
        })
        host = boot(router(routes, requests))
        host.tap(100, 30)
        host.type_text('web browser')
        pump(host)
        self.assertTrue(any(u.startswith('https://en.wikipedia.org/w/index.php?search=web%20browser') for u in requests),
                        requests)
        self.assertIn('Found page', host.texts())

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
        self.assertIn('Gallery', host.texts())
        pump(host, 10000)
        images = kinds(host, 'image')
        self.assertEqual(len(images), 2, [str(c) for c in images])
        self.assertEqual(len(host.live_images), 2)
        # Navigating away releases the runtime images.
        host.tap(100, 30)
        host.type_text('https://example.org/other')
        pump(host)
        self.assertIn('Other page', host.texts())
        self.assertEqual(len(host.live_images), 0, 'old page images are released')
        self.assertEqual(len(kinds(host, 'image')), 0)

    def test_image_limit_bounds_work_per_page(self):
        imgs = ''.join(f'<img src="https://img.example.org/{i}.png" width="120" height="80" alt="Pic {i}">'
                       for i in range(10))
        page = f'<html><head><title>Many</title></head><body><main><p>Many pictures</p>{imgs}</main></body></html>'.encode()
        routes = {HOME: (200, page, {'content-type': 'text/html'})}
        for i in range(10):
            routes[f'https://img.example.org/{i}.png'] = (200, png(120, 80), {'content-type': 'image/png'})
        host = boot(router(routes))
        pump(host, 10000)
        requests_to_images = sum(1 for c in host.calls() if c[0] == b'image')
        self.assertLessEqual(requests_to_images, 6, 'only a few images render')
        self.assertLessEqual(len(host.live_images), 8, 'host runtime image budget respected')

    def test_scroll_by_pages_and_drag(self):
        paras = ''.join(f'<p>Paragraph number {i} with enough words to be visible.</p>' for i in range(80))
        page = f'<html><head><title>Long page</title></head><body><main>{paras}</main></body></html>'.encode()
        host = boot(router({HOME: (200, page, {'content-type': 'text/html'})}))
        text0 = host.texts()
        self.assertTrue(any('Paragraph number 0 ' in t for t in text0), text0)
        host.tap_label('Next')
        host.draw()
        text1 = host.texts()
        self.assertFalse(any('Paragraph number 0 ' in t for t in text1), text1)
        self.assertNotEqual(text0, text1)
        # Drag upward (finger moves up): content scrolls down.
        host.fire('pointer', 'down', 240, 500)
        host.fire('pointer', 'move', 240, 400)
        host.fire('pointer', 'up', 240, 400, 'tap')
        host.draw()
        text2 = host.texts()
        self.assertNotEqual(text1, text2, 'drag scrolls the document')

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
        self.assertIn('Recovered', host.texts())
        self.assertIn('Recovered page', host.texts())

    def test_non_html_content_explains_itself(self):
        host = boot(router({HOME: (200, jpeg(), {'content-type': 'image/jpeg'})}))
        self.assertTrue(any('not a readable web page' in t for t in host.texts()), host.texts())

    def test_dark_host_keeps_images_original(self):
        host = boot(router(portal_routes()), dark=True)
        images = kinds(host, 'image')
        self.assertTrue(images)
        self.assertTrue(images[0][4][b'invert'], 'image asks host not to invert in dark mode')
        path = Path(tempfile.mkdtemp(dir=TMP)) / 'dark.png'
        host.screenshot(path)
        self.assertEqual(Image.open(path).getpixel((4, 2)), 0, 'dark background follows host')

    def test_acid3_page_shows_no_scripting_fallback(self):
        host = boot(router({
            HOME: (301, b'', {'location': 'https://acid3.acidtests.org/'}),
            'https://acid3.acidtests.org/': (200, fixture('acid3.html'), {'content-type': 'text/html'}),
        }))
        texts = host.texts()
        self.assertIn('The Acid3 Test', texts)
        self.assertIn('Acid3', texts)
        self.assertTrue(any('Scripting must be enabled to use this test' in t for t in texts), texts)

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
        self.assertIn('Stress', texts)
        self.assertTrue(any('Visible bold italic tail & entity' in t for t in texts), texts)
        self.assertFalse(any('Hidden' in t or 'ignored' in t or 'fake' in t for t in texts), texts)


if __name__ == '__main__':
    unittest.main()
