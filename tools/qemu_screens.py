#!/usr/bin/env python3
"""Capture real-site screenshots from QEMU in mobile and desktop modes."""
import argparse
import shutil
import sys
import time
from pathlib import Path

from PIL import Image, ImageChops

from qemu_e2e import Emulator, ROOT, clean, find_word, text_has

TMP = ROOT.parent
OUT = ROOT / 'screenshots/qemu'


def save(env, key, rel):
    src = env.screenshot(key)
    dst = OUT / rel
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dst)
    print('  shot', dst.relative_to(ROOT), flush=True)
    return dst


def differ(a, b):
    ia = Image.open(a).convert('L')
    ib = Image.open(b).convert('L')
    return ImageChops.difference(ia, ib).getbbox() is not None


def image_loaded(env, timeout):
    line, _, _ = env.wait_log(lambda l: 'images: batch done' in l, timeout=timeout)
    return line


def capture_wikipedia_mobile(env):
    env.boot('https://m.wikipedia.com/', 'qemu-mobile-wikipedia')
    marker, settled, lines = env.wait_ready(0, timeout=180)
    assert marker and 'https://www.wikipedia.org/' in marker, marker
    assert settled, 'portal did not settle'
    clean(env, 'wikipedia-mobile', lines)
    loaded = image_loaded(env, 300)
    assert loaded and ' 0 loaded' not in loaded, loaded
    portal = save(env, 'portal', 'mobile/wikipedia-portal.png')
    words = env.words('portal')
    assert text_has(words, ['free', 'encyclopedia']), words
    english = find_word(words, 'english', y_min=115, min_conf=35)
    assert english, 'English link missing'
    start = len(env.read_log().splitlines())
    env.tap_word(english)
    marker2, settled2, lines2 = env.wait_ready(start, timeout=240)
    assert marker2 and 'en.wikipedia.org' in marker2, marker2
    clean(env, 'wikipedia-mobile', lines2)
    article = save(env, 'article', 'mobile/wikipedia-article.png')
    before = ' '.join(w['text'] for w in env.words('article'))
    env.side('right')
    env.side('right')
    scrolled = save(env, 'scrolled', 'mobile/wikipedia-article-scrolled.png')
    assert differ(article, scrolled) and before != ' '.join(w['text'] for w in env.words('scrolled'))
    clean(env, 'wikipedia-mobile', env.read_log().splitlines())
    print('  portal', portal.name, 'article', marker2.split(' page: ready ')[0], flush=True)


def capture_duckduckgo_mobile(env):
    env.boot('https://lite.duckduckgo.com/lite/?q=web+browser', 'qemu-mobile-duckduckgo')
    marker, settled, lines = env.wait_ready(0, timeout=120)
    assert marker and 'lite.duckduckgo.com' in marker, marker
    clean(env, 'duckduckgo-mobile', lines)
    loaded = image_loaded(env, 120)
    assert loaded and ' 0 loaded' not in loaded, loaded
    results = save(env, 'top', 'mobile/duckduckgo-results.png')
    words = env.words('top')
    assert text_has(words, ['web', 'browser']), words
    env.side('right')
    scrolled = save(env, 'scrolled', 'mobile/duckduckgo-results-scrolled.png')
    assert differ(results, scrolled)
    env.side('left')
    start = len(env.read_log().splitlines())
    nxt = find_word(words, 'next', y_max=300, min_conf=60)
    assert nxt, 'Next Page button not found'
    env.tap_word(nxt)
    marker2, settled2, lines2 = env.wait_ready(start, timeout=180)
    assert marker2 and marker2 != marker, marker2
    clean(env, 'duckduckgo-mobile', lines2)
    save(env, 'next-page', 'mobile/duckduckgo-next-page.png')
    clean(env, 'duckduckgo-mobile', env.read_log().splitlines())
    print('  next page ready', marker2.split(' page: ready ')[0], flush=True)


def capture_hackernews_mobile(env):
    env.boot('https://news.ycombinator.com/', 'qemu-mobile-hackernews')
    marker, settled, lines = env.wait_ready(0, timeout=150)
    assert marker and 'news.ycombinator.com' in marker, marker
    clean(env, 'hackernews-mobile', lines)
    front = save(env, 'top', 'mobile/hackernews-front.png')
    words = env.words('top')
    assert text_has(words, ['hacker', 'news']), words
    env.side('right')
    scrolled = save(env, 'list-scroll', 'mobile/hackernews-front-scrolled.png')
    assert differ(front, scrolled)
    env.side('left')
    comments = find_word(words, 'comments', y_min=120, min_conf=50)
    assert comments, 'comments link missing'
    start = len(env.read_log().splitlines())
    env.tap_word(comments)
    item_marker, settled2, lines2 = env.wait_ready(start, timeout=300)
    assert item_marker and 'item?id=' in item_marker, item_marker
    clean(env, 'hackernews-mobile', lines2)
    thread = save(env, 'item-top', 'mobile/hackernews-thread.png')
    env.side('right')
    env.side('right')
    thread_scrolled = save(env, 'item-scroll-2', 'mobile/hackernews-thread-scrolled.png')
    assert differ(thread, thread_scrolled)
    clean(env, 'hackernews-mobile', env.read_log().splitlines())
    print('  thread ready', item_marker.split(' page: ready ')[0], flush=True)


def capture_wikipedia_desktop(env):
    extra = 'site=www.wikipedia.org desktop=on\nsite=m.wikipedia.com desktop=on\n'
    env.boot('https://www.wikipedia.org/', 'qemu-desktop-wikipedia-portal', extra)
    marker, settled, lines = env.wait_ready(0, timeout=180)
    assert marker and 'www.wikipedia.org' in marker, marker
    clean(env, 'wikipedia-desktop-portal', lines)
    loaded = image_loaded(env, 300)
    assert loaded and ' 0 loaded' not in loaded, loaded
    portal = save(env, 'portal', 'desktop/wikipedia-portal.png')
    assert env.words('portal'), 'desktop portal produced no text'
    env.pan_right()
    portal_pan = save(env, 'portal-pan', 'desktop/wikipedia-portal-panned.png')
    assert differ(portal, portal_pan), 'desktop portal did not pan horizontally'
    panned_words = env.words('portal-pan')
    assert text_has(panned_words, ['free', 'encyclopedia']), panned_words
    clean(env, 'wikipedia-desktop-portal', env.read_log().splitlines())

    extra_article = 'site=en.wikipedia.org desktop=on\n'
    env.boot('https://en.wikipedia.org/wiki/Main_Page', 'qemu-desktop-wikipedia-article', extra_article)
    marker2, settled2, lines2 = env.wait_ready(0, timeout=300)
    assert marker2 and 'en.wikipedia.org' in marker2, marker2
    clean(env, 'wikipedia-desktop-article', lines2)
    article = save(env, 'article', 'desktop/wikipedia-article.png')
    words2 = env.words('article')
    assert words2, 'desktop article produced no text'
    env.pan_right()
    article_pan = save(env, 'article-pan', 'desktop/wikipedia-article-panned.png')
    assert differ(article, article_pan), 'desktop article did not pan horizontally'
    panned_article = env.words('article-pan')
    after_pan = ' '.join(w['text'] for w in panned_article)
    assert any(term in after_pan.lower() for term in ('wikipedia', 'main', 'page')), after_pan
    env.pan_left()
    env.side('right')
    env.side('right')
    article_scrolled = save(env, 'article-scrolled', 'desktop/wikipedia-article-scrolled.png')
    assert differ(article, article_scrolled)
    clean(env, 'wikipedia-desktop-article', env.read_log().splitlines())
    print('  desktop article ready', marker2.split(' page: ready ')[0], 'panned text', len(after_pan), flush=True)


def capture_duckduckgo_desktop(env):
    extra = 'site=lite.duckduckgo.com desktop=on\n'
    env.boot('https://lite.duckduckgo.com/lite/?q=web+browser', 'qemu-desktop-duckduckgo', extra)
    marker, settled, lines = env.wait_ready(0, timeout=120)
    assert marker and 'lite.duckduckgo.com' in marker, marker
    clean(env, 'duckduckgo-desktop', lines)
    loaded = image_loaded(env, 120)
    assert loaded and ' 0 loaded' not in loaded, loaded
    results = save(env, 'top', 'desktop/duckduckgo-results.png')
    words = env.words('top')
    assert text_has(words, ['web', 'browser']), words
    env.pan_right()
    results_pan = save(env, 'panned', 'desktop/duckduckgo-results-panned.png')
    assert differ(results, results_pan), 'desktop results did not pan horizontally'
    env.pan_left()
    env.side('right')
    scrolled = save(env, 'scrolled', 'desktop/duckduckgo-results-scrolled.png')
    assert differ(results, scrolled)
    clean(env, 'duckduckgo-desktop', env.read_log().splitlines())
    print('  desktop results ready', marker.split(' page: ready ')[0], flush=True)


def capture_hackernews_desktop(env):
    extra = 'site=news.ycombinator.com desktop=on\n'
    env.boot('https://news.ycombinator.com/', 'qemu-desktop-hackernews', extra)
    marker, settled, lines = env.wait_ready(0, timeout=150)
    assert marker and 'news.ycombinator.com' in marker, marker
    clean(env, 'hackernews-desktop', lines)
    front = save(env, 'top', 'desktop/hackernews-front.png')
    assert text_has(env.words('top'), ['hacker', 'news'])
    env.pan_right()
    front_pan = save(env, 'panned', 'desktop/hackernews-front-panned.png')
    assert differ(front, front_pan), 'desktop HN did not pan horizontally'
    pan_words = env.words('panned')
    comments = find_word(pan_words, 'comments', y_min=110, min_conf=45)
    if comments:
        start = len(env.read_log().splitlines())
        env.tap_word(comments)
        item_marker, settled2, lines2 = env.wait_ready(start, timeout=300)
        assert item_marker and 'item?id=' in item_marker, item_marker
        clean(env, 'hackernews-desktop', lines2)
        thread = save(env, 'item-top', 'desktop/hackernews-thread.png')
        env.pan_right()
        thread_pan = save(env, 'item-panned', 'desktop/hackernews-thread-panned.png')
        assert differ(thread, thread_pan), 'desktop HN thread did not pan horizontally'
        print('  desktop HN thread ready', item_marker.split(' page: ready ')[0], flush=True)
    else:
        print('  desktop HN comments link not visible after pan; front captured', flush=True)
    clean(env, 'hackernews-desktop', env.read_log().splitlines())
    print('  desktop HN front ready', marker.split(' page: ready ')[0], flush=True)


FLOWS = {
    ('mobile', 'wikipedia'): capture_wikipedia_mobile,
    ('mobile', 'duckduckgo'): capture_duckduckgo_mobile,
    ('mobile', 'hackernews'): capture_hackernews_mobile,
    ('desktop', 'wikipedia'): capture_wikipedia_desktop,
    ('desktop', 'duckduckgo'): capture_duckduckgo_desktop,
    ('desktop', 'hackernews'): capture_hackernews_desktop,
}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('modes', nargs='*', choices=['mobile', 'desktop', 'all'], default=['all'])
    ap.add_argument('--sites', nargs='+', choices=['wikipedia', 'duckduckgo', 'hackernews'],
                    default=['wikipedia', 'duckduckgo', 'hackernews'])
    ap.add_argument('--emu', default='/home/dylan/x4pro-emu')
    ap.add_argument('--flash', default='/tmp/opencode/flash-net.bin')
    ap.add_argument('--work', default='/tmp/opencode/qemu-screens')
    ap.add_argument('--name', default='ink-screens')
    args = ap.parse_args()
    modes = ['mobile', 'desktop'] if 'all' in args.modes or not args.modes else args.modes
    env = Emulator(args)
    if not shutil.which('tesseract'):
        raise SystemExit('tesseract is required to locate real-site links in QEMU screenshots')
    failed = False
    try:
        for mode in modes:
            for site in args.sites:
                print(f'=== {mode}: {site}', flush=True)
                try:
                    FLOWS[(mode, site)](env)
                except Exception as e:
                    failed = True
                    print(f'  FAILED: {e}', flush=True)
                try:
                    (env.flow_dir / env.flow / 'browser.log').write_text(env.read_log(), encoding='utf-8')
                except Exception:
                    pass
    finally:
        try:
            env.stop()
        except Exception:
            pass
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
