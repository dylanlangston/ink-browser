#!/usr/bin/env python3
"""Real-network QEMU end-to-end flows for DuckDuckGo Lite, Hacker News and Wikipedia.

Requires x4pro-emu, a network-patched Licorice 26121904 flash image, mtools and
tesseract for locating on-screen links. Uses the packaged dist/inkbrowser.xtapp.
"""
import argparse
import csv
import io
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
TMP = Path('/tmp/opencode') if Path('/tmp/opencode').is_dir() else Path('/tmp')


def tool_dir(name):
    explicit = os.environ.get('MTOOLS_DIR')
    candidates = ([Path(explicit)] if explicit else []) + [Path('/nix/store')]
    if explicit and (Path(explicit) / name).is_file():
        return Path(explicit)
    path = shutil.which(name)
    if path:
        return Path(path).parent
    for base in candidates:
        if base == Path('/nix/store') and base.is_dir():
            for d in sorted(base.glob('*mtools*/bin')):
                if (d / name).is_file():
                    return d
        elif (base / name).is_file():
            return base
    raise SystemExit(f'{name} not found; set MTOOLS_DIR or add mtools to PATH')


class Emulator:
    def __init__(self, a):
        self.emu = Path(a.emu).resolve()
        self.flash = Path(a.flash).resolve()
        self.work = Path(a.work).resolve()
        self.name = a.name
        self.mtools = tool_dir('mtype')
        self.mtype = str(self.mtools / 'mtype')
        self.mcopy = str(self.mtools / 'mcopy')
        self.cmd = [str(self.emu / '.venv/bin/python'), str(self.emu / 'tools/x4emu')]
        self.qemu_l = str(self.emu / 'qemu/pc-bios')
        self.sd = self.work / 'sd.img'
        self.card = self.work / 'card'
        self.flow_dir = self.work / 'output'
        if not self.flash.is_file():
            raise SystemExit(f'flash image not found: {self.flash}')
        pkg = ROOT / 'dist/inkbrowser.xtapp'
        if not pkg.is_file():
            raise SystemExit(f'{pkg} missing; run make package first')
        self.package = pkg

    def run(self, args, timeout=120, cwd=None, env=None, check=False):
        r = subprocess.run(args, cwd=cwd, env=env, text=True, capture_output=True, timeout=timeout)
        if check and r.returncode != 0:
            raise RuntimeError(f'{args}: {r.returncode}\n{r.stdout}\n{r.stderr}')
        return r

    def x4(self, *args, timeout=90):
        return self.run(self.cmd + ['--name', self.name] + list(args), timeout=timeout, cwd=str(self.emu))

    def stop(self):
        self.x4('stop', timeout=30)

    def wait_quiet(self, seconds=1, timeout=30):
        self.x4('wait-quiet', '--seconds', str(seconds), '--timeout', str(timeout), timeout=timeout + 15)

    def tap_raw(self, x, y, wait=15):
        self.x4('tap', str(x), str(y), '--quiet', '2', '--wait', str(wait), timeout=wait + 30)

    def tap(self, portrait_x, portrait_y, wait=15):
        cli_x = int(round(portrait_y))
        cli_y = int(round(479 - portrait_x))
        self.x4('tap', str(cli_x), str(cli_y), '--quiet', '2', '--wait', str(wait), timeout=wait + 30)

    def side(self, direction):
        self.x4('press', direction, '--ms', '120', '--quiet', '2', '--wait', '15', timeout=45)
        self.wait_quiet(1, 30)

    def swipe_up(self):
        self.x4('swipe', '700', '239', '200', '239', '--ms', '300', '--quiet', '2', '--wait', '15', timeout=45)
        self.wait_quiet(1, 30)

    def swipe_down(self):
        self.x4('swipe', '200', '239', '700', '239', '--ms', '300', '--quiet', '2', '--wait', '15', timeout=45)
        self.wait_quiet(1, 30)

    def swipe_portrait(self, x1, y1, x2, y2):
        cx1, cy1 = int(round(y1)), int(round(479 - x1))
        cx2, cy2 = int(round(y2)), int(round(479 - x2))
        self.x4('swipe', str(cx1), str(cy1), str(cx2), str(cy2), '--ms', '300', '--quiet', '2', '--wait', '15', timeout=45)
        self.wait_quiet(1, 30)

    def pan_right(self):
        self.swipe_portrait(420, 400, 60, 400)

    def pan_left(self):
        self.swipe_portrait(60, 400, 420, 400)

    def create_sd(self, home, flow, extra_settings=''):
        shutil.rmtree(self.card, ignore_errors=True)
        (self.card / 'XTApps/inkbrowser').mkdir(parents=True)
        (self.card / 'AppFiles/inkbrowser').mkdir(parents=True)
        shutil.copy(self.package, self.card / 'XTApps/inkbrowser/app.xtapp')
        settings = f'home={home}\nengine=ddg\nadblock=on\nlang=en\ntheme=auto\nlog=debug\n' + (extra_settings or '')
        (self.card / 'AppFiles/inkbrowser/settings.cfg').write_text(settings, encoding='utf-8')
        env = os.environ.copy()
        env['PATH'] = str(self.mtools) + ':/usr/sbin:/sbin:' + env.get('PATH', '')
        self.run(
            [str(self.emu / '.venv/bin/python'), str(self.emu / 'tools/mksd.py'), str(self.sd),
             '--size', '64M', '--src', str(self.card), '--force'],
            cwd=str(self.emu), env=env, check=True,
        )
        self.flow = flow
        (self.flow_dir / flow).mkdir(parents=True, exist_ok=True)

    def boot(self, home, flow, extra_settings=''):
        self.stop()
        self.create_sd(home, flow, extra_settings)
        r = self.x4('run', '--flash', str(self.flash), '--sd', str(self.sd), '--net',
                    '--boot-hold-power', '--icount', 'shift=2,sleep=off', '--fast-epd',
                    '--', '-L', self.qemu_l, timeout=60)
        if r.returncode != 0:
            raise RuntimeError(f'emulator failed to start: {r.stdout}\n{r.stderr}')
        time.sleep(1)
        try:
            self.x4('wait-guest-ms', '5000', '--timeout', '30', timeout=45)
        except Exception:
            pass
        self.wait_quiet(1, 30)
        self.tap_raw(94, 33)  # system drawer hamburger
        self.wait_quiet(1, 30)
        self.tap_raw(320, 149)
        self.wait_quiet(1, 30)
        self.tap_raw(215, 355, wait=30)  # first app card
        self.x4('wait-guest-ms', '1000', '--timeout', '15', timeout=25)
        try:
            self.wait_quiet(1, 30)
        except Exception:
            pass

    def read_log(self):
        r = self.run([self.mtype, '-i', f'{self.sd}@@1M', '::/AppFiles/inkbrowser/browser.log'], timeout=10)
        return r.stdout if r.returncode == 0 else ''

    def wait_log(self, pred, timeout=90, start_line=0):
        deadline = time.time() + timeout
        lines = []
        while time.time() < deadline:
            text = self.read_log()
            lines = text.splitlines()
            for i in range(max(0, start_line), len(lines)):
                if pred(lines[i]):
                    return lines[i], i, lines
            time.sleep(0.25)
        return None, None, lines

    def wait_ready(self, start_line=0, timeout=150, allow_failed=False):
        marker, idx, lines = self.wait_log(
            lambda line: any(x in line for x in ('page: ready ', 'page: failed ',
                                                 'page: stopped ', 'page: task error ')),
            timeout=timeout, start_line=start_line,
        )
        if not marker or 'page: ready ' not in marker:
            return None, None, lines
        settled, _, lines = self.wait_log(lambda line: 'page: settled ' in line, timeout=150, start_line=idx + 1)
        if settled:
            try:
                self.wait_quiet(1, 30)
            except Exception:
                pass
        return marker, settled, lines

    def screenshot(self, key, flow=None):
        flow = flow or self.flow
        suffix = f'{key}-portrait.png'
        target = self.flow_dir / flow / suffix
        raw = self.flow_dir / flow / f'{key}.png'
        r = self.x4('screenshot', str(raw), timeout=60)
        if r.returncode != 0:
            raise RuntimeError(r.stderr)
        Image.open(raw).rotate(-90, expand=True).save(target)
        return target

    def words(self, key, flow=None):
        png = self.screenshot(key, flow)
        r = self.run(['tesseract', str(png), 'stdout', '--psm', '6', 'tsv'], timeout=120)
        if r.returncode != 0:
            raise RuntimeError(r.stderr)
        words = []
        for row in csv.DictReader(io.StringIO(r.stdout), delimiter='\t'):
            text = (row.get('text') or '').strip()
            try:
                conf = float(row.get('conf') or 0)
            except ValueError:
                conf = 0
            if text and conf >= 40:
                left, top = int(row['left']), int(row['top'])
                width, height = int(row['width']), int(row['height'])
                words.append({'text': text, 'x': left + width / 2, 'y': top + height / 2,
                              'left': left, 'top': top, 'w': width, 'h': height, 'conf': conf})
        words.sort(key=lambda w: (w['top'], w['left']))
        return words

    def tap_word(self, word, wait=15):
        self.tap(word['x'], word['y'], wait=wait)

    def back(self, wait=15):
        self.tap(24, 32, wait=wait)

    def profile(self):
        try:
            self.wait_quiet(1, 30)
            self.tap(456, 32)
            self.wait_quiet(1, 30)
            self.tap(400, 471)  # Settings row (with Save page present)
            self.wait_quiet(1, 30)
            self.tap(240, 560)  # Diagnostics row
            self.wait_quiet(1, 30)
            words = self.words('profile')
            text = ' '.join(w['text'] for w in words)
            draw = re.search(r'Draw\s+(\d+)', text, re.I)
            frames = re.search(r'(\d+)\s+frames', text, re.I)
            if draw and frames:
                return f'Draw {draw.group(1)} us, {frames.group(1)} frames'
            return 'Draw stats not OCR-readable'
        except Exception as e:
            return f'profile unavailable: {e}'


TERMS = {
    'wiki_home': ['free', 'encyclopedia'],
    'wiki_article': ['wikipedia', 'main', 'page'],
    'ddg': ['web', 'browser'],
    'hn': ['hacker', 'news'],
}


def text_has(words, terms):
    blob = ' '.join(w['text'] for w in words).lower()
    return all(term.lower() in blob for term in terms)


def clean(env, flow, lines, allow_failed=False):
    bad = []
    for line in lines:
        if ' ERROR ' in line or 'images: task error' in line:
            bad.append(line)
        if not allow_failed and ('page: failed ' in line or 'page: stopped ' in line):
            bad.append(line)
    if bad:
        raise AssertionError(f'{flow}: error lines in browser.log:\n  ' + '\n  '.join(bad))


def find_word(words, needle, y_min=None, y_max=None, min_conf=50):
    needle = needle.lower()
    for w in words:
        if w['conf'] < min_conf or needle not in w['text'].lower():
            continue
        if y_min is not None and w['top'] < y_min:
            continue
        if y_max is not None and w['top'] > y_max:
            continue
        return w
    return None


def log_ms(line):
    m = re.match(r'^(\d+)', line or '')
    return int(m.group(1)) if m else 0


def flow_wikipedia(env):
    flow = 'wikipedia'
    env.boot('https://m.wikipedia.com/', flow)
    marker, settled, lines = env.wait_ready(0, timeout=180)
    if not marker:
        raise AssertionError('Wikipedia portal did not become ready:\n' + '\n'.join(lines[-15:]))
    if 'https://www.wikipedia.org/' not in marker:
        raise AssertionError(f'portal final URL mismatch: {marker}')
    if not settled:
        raise AssertionError('Wikipedia portal did not settle')
    clean(env, flow, lines)
    img = env.wait_log(lambda line: 'images: batch done' in line, timeout=300)
    if not img[0]:
        raise AssertionError('Wikipedia portal images did not finish loading')
    m = re.search(r'batch done (\d+) loaded', img[0])
    loaded = int(m.group(1)) if m else 0
    if loaded < 1:
        raise AssertionError('Wikipedia portal loaded no images: ' + img[0])
    words = env.words('top')
    if not text_has(words, TERMS['wiki_home']):
        raise AssertionError('Wikipedia portal text missing: ' + ' '.join(w['text'] for w in words))
    start = len(env.read_log().splitlines())
    english = find_word(words, 'english', y_min=115, min_conf=35)
    if not english:
        raise AssertionError('English portal link not found by OCR')
    env.tap_word(english)
    marker2, settled2, lines2 = env.wait_ready(start, timeout=180)
    if not marker2 or 'en.wikipedia.org' not in marker2:
        raise AssertionError(f'English Wikipedia did not open: {marker2}\n' + '\n'.join(lines2[-12:]))
    clean(env, flow, lines2)
    words2 = env.words('article')
    if not text_has(words2, ['wikipedia']):
        raise AssertionError('English Wikipedia page text missing: ' + ' '.join(w['text'] for w in words2))
    before = ' '.join(w['text'] for w in words2)
    env.side('right')
    env.side('right')
    after = ' '.join(w['text'] for w in env.words('scrolled'))
    if before == after:
        raise AssertionError('Wikipedia article did not scroll')
    env.side('left')
    env.side('left')
    clean(env, flow, env.read_log().splitlines())
    duration = log_ms(marker2) - log_ms(marker)
    print(
        f'  portal ready in {log_ms(marker)} ms with {loaded} images; '
        f'article ready in {duration} ms; scrolled with side buttons'
    )
    return marker, marker2


def flow_duckduckgo(env):
    flow = 'duckduckgo'
    url = 'https://lite.duckduckgo.com/lite/?q=web+browser'
    env.boot(url, flow)
    marker, settled, lines = env.wait_ready(0, timeout=120)
    if not marker or 'lite.duckduckgo.com' not in marker:
        raise AssertionError(f'DuckDuckGo Lite did not open: {marker}\n' + '\n'.join(lines[-12:]))
    clean(env, flow, lines)
    words = env.words('top')
    if not text_has(words, TERMS['ddg']):
        raise AssertionError('DuckDuckGo results missing: ' + ' '.join(w['text'] for w in words))
    img = env.wait_log(lambda line: 'images: batch done' in line, timeout=120)
    if not img[0]:
        raise AssertionError('DuckDuckGo result image did not finish loading')
    if ' 0 loaded' in img[0]:
        raise AssertionError('DuckDuckGo result image failed to load: ' + img[0])
    # Scroll and verify the page responds.
    before = ' '.join(w['text'] for w in words)
    env.side('right')
    scrolled = ' '.join(w['text'] for w in env.words('scrolled'))
    if scrolled == before:
        raise AssertionError('DuckDuckGo results did not scroll')
    env.side('left')
    # Follow Next Page and return with the chevron.
    start = len(env.read_log().splitlines())
    nxt = find_word(words, 'next', y_max=300, min_conf=60)
    if not nxt:
        raise AssertionError('DuckDuckGo Next link not found')
    env.tap_word(nxt)
    marker2, settled2, lines2 = env.wait_ready(start, timeout=120)
    if not marker2 or marker2 == marker:
        raise AssertionError(f'DuckDuckGo next page did not open: {marker2}')
    clean(env, flow, lines2)
    words2 = env.words('next-page')
    if ' '.join(w['text'] for w in words2) == before:
        raise AssertionError('DuckDuckGo next page content unchanged')
    start = len(env.read_log().splitlines())
    env.back()
    marker3, settled3, lines3 = env.wait_ready(start, timeout=120)
    if not marker3 or 'lite.duckduckgo.com' not in marker3:
        raise AssertionError(f'DuckDuckGo back navigation failed: {marker3}')
    clean(env, flow, lines3)
    restored = env.words('back')
    if not text_has(restored, TERMS['ddg']):
        raise AssertionError('DuckDuckGo results not restored after Back')
    print(f'  results ready in {log_ms(marker)} ms; next page in {log_ms(marker2) - log_ms(marker)} ms')
    return marker, marker2


def flow_hackernews(env):
    flow = 'hackernews'
    env.boot('https://news.ycombinator.com/', flow)
    marker, settled, lines = env.wait_ready(0, timeout=150)
    if not marker or 'news.ycombinator.com' not in marker:
        raise AssertionError(f'Hacker News did not open: {marker}\n' + '\n'.join(lines[-12:]))
    clean(env, flow, lines)
    words = env.words('top')
    if not text_has(words, TERMS['hn']):
        raise AssertionError('Hacker News front page text missing: ' + ' '.join(w['text'] for w in words))
    before = ' '.join(w['text'] for w in words)
    env.side('right')
    scrolled = env.words('list-scroll')
    if ' '.join(w['text'] for w in scrolled) == before:
        raise AssertionError('Hacker News list did not scroll')
    env.side('left')
    # Open the first story's comments link.
    start = len(env.read_log().splitlines())
    comments = find_word(words, 'comments', y_min=120, min_conf=50)
    if not comments:
        raise AssertionError('Hacker News comments link not found')
    env.tap_word(comments)
    item_marker, item_settled, lines2 = env.wait_ready(start, timeout=300)
    if not item_marker or 'item?id=' not in item_marker:
        raise AssertionError(f'Hacker News item did not open: {item_marker}\n' + '\n'.join(lines2[-12:]))
    clean(env, flow, lines2)
    item_words = env.words('item-top')
    if not text_has(item_words, ['hacker', 'news']):
        raise AssertionError('Hacker News item page text missing')
    previous = ' '.join(w['text'] for w in item_words)
    for i in range(4):
        env.side('right')
        current_words = env.words(f'item-scroll-{i + 1}')
        current = ' '.join(w['text'] for w in current_words)
        if current == previous:
            raise AssertionError(f'Hacker News thread scroll {i + 1} did not move')
        previous = current
    clean(env, flow, env.read_log().splitlines())
    # Try the reply link if it is on screen; it should reach the login form.
    reply = find_word(current_words, 'reply', min_conf=50)
    if not reply:
        env.side('left')
        reply = find_word(env.words('item-reply-search'), 'reply', min_conf=50)
    reply_checked = False
    if reply:
        start = len(env.read_log().splitlines())
        env.tap_word(reply)
        reply_marker, reply_settled, reply_lines = env.wait_ready(start, timeout=120)
        if reply_marker and ('login' in reply_marker or '/reply?' in reply_marker):
            clean(env, flow, reply_lines)
            login_words = env.words('login')
            login_text = ' '.join(w['text'] for w in login_words).lower()
            if not any(term in login_text for term in ('login', 'logged in', 'username', 'password')):
                raise AssertionError('Hacker News reply page missing login prompt: ' + login_text)
            reply_checked = True
            start = len(env.read_log().splitlines())
            env.back()
            back_marker, back_settled, back_lines = env.wait_ready(start, timeout=300)
            if not back_marker or 'item?id=' not in back_marker:
                raise AssertionError(f'Back from reply failed: {back_marker}')
            clean(env, flow, back_lines)
        else:
            raise AssertionError(f'Reply link did not show login prompt: {reply_marker}')
    # Return to the list.
    start = len(env.read_log().splitlines())
    env.back()
    list_marker, list_settled, list_lines = env.wait_ready(start, timeout=150)
    if not list_marker or 'news.ycombinator.com' not in list_marker:
        raise AssertionError(f'Back to Hacker News list failed: {list_marker}')
    clean(env, flow, list_lines)
    list_words = env.words('list-return')
    if not text_has(list_words, TERMS['hn']):
        raise AssertionError('Hacker News list missing after Back')
    # Follow an external story link; whether it loads, fails or is still slow,
    # Back must restore a working HN list.
    story = next((w for w in list_words if w['top'] > 115 and w['left'] > 45 and w['conf'] >= 55), None)
    if not story:
        raise AssertionError('Hacker News story link not found')
    start = len(env.read_log().splitlines())
    env.tap_word(story)
    ext_marker, _, ext_lines = env.wait_log(
        lambda line: any(x in line for x in ('page: ready ', 'page: failed ', 'page: task error ')),
        timeout=20,
        start_line=start,
    )
    external_slow = ext_marker is None
    external_failed = external_slow or 'page: failed ' in ext_marker
    if ext_marker and 'page: ready ' in ext_marker:
        clean(env, flow, ext_lines)
        env.words('external')
    elif ext_marker:
        if 'page: task error' in ext_marker:
            raise AssertionError(f'External story task crashed: {ext_marker}')
        env.words('external-error')
    start = len(env.read_log().splitlines())
    env.back()
    return_marker, return_settled, return_lines = env.wait_ready(start, timeout=150)
    if not return_marker or 'news.ycombinator.com' not in return_marker:
        raise AssertionError(f'Back after external story failed: {return_marker}')
    clean(env, flow, return_lines, allow_failed=True)
    returned = env.words('list-after-external')
    if not text_has(returned, TERMS['hn']):
        raise AssertionError('Hacker News list not working after failed external link')
    env.side('right')
    if ' '.join(w['text'] for w in env.words('list-after-scroll')) == ' '.join(w['text'] for w in returned):
        raise AssertionError('Hacker News list stopped scrolling after returning from external link')
    print(
        f'  list ready in {log_ms(marker)} ms; item ready in {log_ms(item_marker) - log_ms(marker)} ms; '
        f'reply login checked={reply_checked}; external failed={external_failed} slow={external_slow}'
    )
    return item_marker, external_failed


FLOWS = {
    'wikipedia': flow_wikipedia,
    'duckduckgo': flow_duckduckgo,
    'hackernews': flow_hackernews,
}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('flows', nargs='*', choices=['wikipedia', 'duckduckgo', 'hackernews', 'all'], default=['all'])
    ap.add_argument('--emu', default=os.environ.get('X4EMU_ROOT', '/home/dylan/x4pro-emu'))
    ap.add_argument('--flash', default=os.environ.get('INK_QEMU_FLASH', str(TMP / 'flash-net.bin')))
    ap.add_argument('--work', default=os.environ.get('INK_QEMU_E2E_DIR', str(TMP / 'qemu-e2e')))
    ap.add_argument('--name', default=os.environ.get('INK_QEMU_NAME', 'ink-e2e'))
    a = ap.parse_args()
    names = list(FLOWS) if 'all' in a.flows or not a.flows else a.flows
    env = Emulator(a)
    if not shutil.which('tesseract'):
        raise SystemExit('tesseract is required to locate real-site links in QEMU screenshots')
    results = {}
    try:
        for name in names:
            print(f'=== QEMU E2E: {name}', flush=True)
            try:
                res = FLOWS[name](env)
                profile = env.profile()
                print(f'  profile: {profile}', flush=True)
                results[name] = (True, profile)
            except Exception as e:
                print(f'  FAILED: {e}', flush=True)
                results[name] = (False, str(e))
            try:
                (env.flow_dir / env.flow / 'browser.log').write_text(env.read_log(), encoding='utf-8')
            except Exception:
                pass
    finally:
        try:
            env.stop()
        except Exception:
            pass
    print('\n=== summary')
    ok = True
    for name in names:
        passed, detail = results[name]
        ok = ok and passed
        print(f'  {name}: {"PASS" if passed else "FAIL"}  {detail}')
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
