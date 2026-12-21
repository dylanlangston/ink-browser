#!/usr/bin/env python3
"""Audit bundled search engines against the real network through the host harness."""
import argparse
import re
import sys
import tempfile
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host

CANDIDATES = [
    ('mojeek', 'Mojeek', 'https://www.mojeek.com/search?q={query}'),
    ('marginalia', 'Marginalia', 'https://search.marginalia.nu/search?query={query}'),
    ('brave', 'Brave Search', 'https://search.brave.com/search?q={query}'),
    ('startpage', 'Startpage', 'https://www.startpage.com/sp/search?query={query}'),
    ('ecosia', 'Ecosia', 'https://www.ecosia.org/search?q={query}'),
    ('searx', 'SearX', 'https://searx.be/search?q={query}'),
]

BLOCK_TERMS = (
    'captcha',
    'verification',
    'verify you are human',
    'are you a robot',
    'unusual traffic',
    'security check',
    'checking your browser',
    'showcaptcha',
    'wait a moment',
    'bot activity',
    'starting verification',
    'redirecting to',
    '安全验证',
)


def bundled_engines():
    src = (ROOT / 'src' / 'settings.lua').read_text(encoding='utf-8')
    block = src.split('Settings.ENGINES = {', 1)[1].split('\n}', 1)[0]
    engines = []
    for m in re.finditer(
        r"\{\s*id\s*=\s*'([^']+)',\s*label\s*=\s*'([^']+)',\s*prefix\s*=\s*'([^']+)'\s*\}",
        block,
    ):
        engines.append((m.group(1), m.group(2), m.group(3)))
    return engines


def search_url(prefix, query):
    encoded = urllib.parse.quote_plus(query)
    if '{query}' in prefix:
        return prefix.replace('{query}', encoded)
    if '%s' in prefix:
        return prefix.replace('%s', encoded)
    return prefix + encoded


def audit(engine_id, label, prefix, query):
    url = search_url(prefix, query)
    work = Path(tempfile.mkdtemp(dir='/tmp/opencode' if Path('/tmp/opencode').is_dir() else None, prefix='ink-engine-'))
    (work / 'app').mkdir(parents=True, exist_ok=True)
    (work / 'app' / 'settings.cfg').write_text(
        f'home={url}\nengine=ddg\nadblock=on\nlang=auto\ntheme=auto\nlog=debug\nstartup=home\n',
        encoding='utf-8',
    )
    host = Host(ROOT, work)
    for _ in range(120):
        host.advance(100)
    texts = list(host.texts())
    for _ in range(4):
        host.fire('pointer', 'down', 240, 600)
        host.fire('pointer', 'up', 240, 200, 'swipe')
        host.advance(100)
        for line in host.texts():
            if line not in texts:
                texts.append(line)
    log = (host.sandbox / 'browser.log').read_text(encoding='utf-8', errors='replace')
    joined = ' '.join(texts)
    lower = joined.lower()
    ready = [line for line in log.splitlines() if 'page: ready ' in line]
    failed = [line for line in log.splitlines() if 'page: failed ' in line or 'page: task error ' in line]
    blocked = any(term in lower for term in BLOCK_TERMS)
    ok = bool(ready) and not failed and len(texts) > 8 and not blocked
    reason = 'ok'
    if blocked:
        reason = 'blocked/verification'
    elif failed:
        reason = failed[-1]
    elif not ready:
        reason = 'not ready'
    elif len(texts) <= 8:
        reason = 'no rendered content'
    return {
        'id': engine_id,
        'label': label,
        'url': url,
        'ok': ok,
        'reason': reason,
        'lines': len(texts),
        'sample': ' | '.join(texts[:10])[:400],
        'requires': list(host.requires),
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--query', default='web browser')
    ap.add_argument('--candidates', action='store_true')
    ap.add_argument('--only', action='append', default=[])
    args = ap.parse_args()
    engines = bundled_engines()
    if args.candidates:
        engines = list(CANDIDATES)
    if args.only:
        wanted = set(args.only)
        engines = [e for e in engines if e[0] in wanted]
    results = []
    for engine_id, label, prefix in engines:
        result = audit(engine_id, label, prefix, args.query)
        results.append(result)
        status = 'PASS' if result['ok'] else 'FAIL'
        print(f"{status:4} {engine_id:10} {result['lines']:4} lines  {result['reason']}")
        print(f"     {result['sample']}")
    return 0 if all(r['ok'] for r in results) else 1


if __name__ == '__main__':
    sys.exit(main())
