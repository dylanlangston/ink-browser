#!/usr/bin/env python3
"""Deterministic host-harness page benchmark and multi-page memory gate."""
import argparse
import json
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host

TMP = Path('/tmp/opencode') if Path('/tmp/opencode').is_dir() else None
HOME = 'https://m.wikipedia.com/'
SIMPLE = b'<html><head><title>Simple</title></head><body><main><p>Simple page text</p></main></body></html>'
FI = ROOT / 'fixtures'


def fixture(name):
    return (FI / name).read_bytes()


def router(routes):
    keys = sorted(routes, key=len, reverse=True)

    def fetch(url, headers, method='GET', payload=None):
        for key in keys:
            if url == key or url.startswith(key):
                return routes[key]
        return 404, b'not found', {}
    return fetch


def svg_fixture():
    shapes = []
    for i in range(96):
        x = (i * 13) % 220
        y = (i * 17) % 220
        shapes.append(
            f'<rect x="{x}" y="{y}" width="16" height="12" fill="#3366cc"/>'
        )
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">'
        + ''.join(shapes)
        + '</svg>'
    ).encode()


SVG_PAGE = (
    b'<html><head><title>SVG</title></head><body><main>'
    b'<p>SVG benchmark</p><img src="https://svg.example/icon.svg" width="128" height="128" alt="icon">'
    b'</main></body></html>'
)


def base_routes():
    return {
        HOME: (200, SIMPLE, {'content-type': 'text/html'}),
        'https://svg.example/': (200, SVG_PAGE, {'content-type': 'text/html'}),
        'https://svg.example/icon.svg': (200, svg_fixture(), {'content-type': 'image/svg+xml'}),
        'https://www.wikipedia.org/': (
            200,
            fixture('wikipedia-portal.html'),
            {'content-type': 'text/html'},
        ),
        'https://www.wikipedia.org/portal/wikipedia.org/assets/js/': (
            200,
            b'document.documentElement.className += " js";',
            {'content-type': 'application/javascript'},
        ),
        'https://en.wikipedia.org/wiki/Main_Page': (
            200,
            fixture('wikipedia-article.html'),
            {'content-type': 'text/html'},
        ),
        'https://news.ycombinator.com/': (
            200,
            fixture('hackernews.html'),
            {'content-type': 'text/html'},
        ),
        'https://news.ycombinator.com/hn.js': (
            200,
            b'document.addEventListener("click", function () {}); var m = new Map();',
            {'content-type': 'application/javascript'},
        ),
        'https://news.ycombinator.com/news.css': (200, b'', {'content-type': 'text/css'}),
        'https://lite.duckduckgo.com/lite/': (
            200,
            fixture('duckduckgo.html'),
            {'content-type': 'text/html'},
        ),
    }


def make_host(home, extra_settings=''):
    work = Path(tempfile.mkdtemp(dir=TMP, prefix='ink-bench-'))
    (work / 'app').mkdir(parents=True, exist_ok=True)
    (work / 'app' / 'settings.cfg').write_text(
        f'home={home}\nengine=ddg\nadblock=on\nlang=auto\ntheme=auto\nlog=debug\nstartup=home\n'
        + extra_settings,
        encoding='utf-8',
    )
    return Host(ROOT, work, net=router(base_routes()))


def pump(host, steps=60):
    for _ in range(steps):
        host.advance(100)


def log_text(host):
    return (host.sandbox / 'browser.log').read_text(encoding='utf-8', errors='replace')


def ready_lines(log):
    return [line for line in log.splitlines() if 'page: ready ' in line]


def warnings(log):
    return [
        line for line in log.splitlines()
        if any(token in line for token in ('not enough memory', 'parse failed', 'task error', 'page: failed', 'page: truncated'))
    ]


def measure_scenario(name, home, extra_settings='', steps=60):
    host = make_host(HOME, extra_settings)
    pump(host, 10)
    before = host.lua_gc()
    start = time.perf_counter()
    host.tap(200, 32)
    host.type_text(home)
    pump(host, steps)
    after = host.lua_gc()
    elapsed_ms = (time.perf_counter() - start) * 1000
    log = log_text(host)
    ready = ready_lines(log)
    bad = warnings(log)
    return {
        'name': name,
        'url': home,
        'heap_before': int(before),
        'heap_after': int(after),
        'heap_delta': int(after - before),
        'elapsed_ms': round(elapsed_ms, 1),
        'ready': ready[-1] if ready else None,
        'texts': len(host.texts()),
        'requires': list(host.requires),
        'warnings': bad,
        'lines': host.workdir.name,
    }, host


def measure_multi_page(steps=60):
    host = make_host(HOME)
    pump(host, 20)
    baseline = host.lua_gc()
    samples = []

    def go(url, label, reload_page=False):
        start = time.perf_counter()
        if reload_page:
            host.tap(413, 32)
        else:
            host.tap(200, 32)
            host.type_text(url)
        pump(host, steps)
        heap = host.lua_gc()
        log = log_text(host)
        samples.append({
            'label': label,
            'heap': int(heap),
            'delta': int(heap - baseline),
            'elapsed_ms': round((time.perf_counter() - start) * 1000, 1),
            'ready': (ready_lines(log)[-1] if ready_lines(log) else None),
            'warnings': len(warnings(log)),
        })

    go('https://news.ycombinator.com/', 'hn-scripted')
    go(HOME, 'simple-after-hn')
    go('https://news.ycombinator.com/', 'hn-again')
    go('', 'hn-reload', reload_page=True)
    go('https://www.wikipedia.org/', 'wiki-portal-scripted')
    go('https://en.wikipedia.org/wiki/Main_Page', 'wiki-article-large')
    go(HOME, 'simple-after-wiki')
    log = log_text(host)
    ok = not warnings(log) and all(s['ready'] for s in samples)
    return {
        'name': 'multi-page-cycle',
        'baseline': int(baseline),
        'samples': samples,
        'final_delta': int(host.lua_gc() - baseline),
        'warnings': warnings(log),
        'ok': ok,
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--json-out', default='')
    ap.add_argument('--gate', action='store_true', help='fail on memory growth or log warnings')
    args = ap.parse_args()

    scenarios = [
        ('wikipedia-portal-mobile', 'https://www.wikipedia.org/', ''),
        (
            'wikipedia-portal-desktop',
            'https://www.wikipedia.org/',
            'site=www.wikipedia.org desktop=on\n',
        ),
        (
            'wikipedia-article-mobile',
            'https://en.wikipedia.org/wiki/Main_Page',
            '',
        ),
        (
            'wikipedia-article-text',
            'https://en.wikipedia.org/wiki/Main_Page',
            'site=en.wikipedia.org mode=text\n',
        ),
        ('hackernews-scripted', 'https://news.ycombinator.com/', ''),
        ('duckduckgo-lite', 'https://lite.duckduckgo.com/lite/', ''),
        ('svg-image-page', 'https://svg.example/', ''),
    ]

    results = []
    for name, home, extra in scenarios:
        result, _ = measure_scenario(name, home, extra)
        results.append(result)
        print(
            f"{name:24} delta={result['heap_delta']:8} B  ms={result['elapsed_ms']:7.1f}  "
            f"texts={result['texts']:4}  warnings={len(result['warnings'])}"
        )
        print(f"  ready: {result['ready']}")

    multi = measure_multi_page()
    print(f"multi-page-cycle        baseline={multi['baseline']} B  final_delta={multi['final_delta']} B  ok={multi['ok']}")
    for sample in multi['samples']:
        print(
            f"  {sample['label']:20} delta={sample['delta']:8} B  ms={sample['elapsed_ms']:7.1f}  "
            f"warnings={sample['warnings']}"
        )
    results.append(multi)

    if args.json_out:
        Path(args.json_out).write_text(json.dumps(results, indent=2) + '\n', encoding='utf-8')

    if args.gate:
        failures = []
        for result in results:
            if result.get('warnings'):
                failures.append(f"{result['name']} log warnings: {result['warnings'][-1]}")
        for sample in multi['samples']:
            if not sample['ready']:
                failures.append(f"multi-page {sample['label']} did not become ready")
            if sample['delta'] > 500 * 1024:
                failures.append(f"multi-page {sample['label']} peak {sample['delta']} B")
            if sample['label'].startswith('simple') and sample['delta'] > 280 * 1024:
                failures.append(f"multi-page {sample['label']} retained {sample['delta']} B")
        if multi['final_delta'] > 280 * 1024:
            failures.append(f"multi-page retained {multi['final_delta']} B")
        for result in results[:-1]:
            if result['heap_delta'] > 500 * 1024:
                failures.append(f"{result['name']} heap delta {result['heap_delta']} B")
        if failures:
            for failure in failures:
                print('BENCH GATE FAIL:', failure, file=sys.stderr)
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
