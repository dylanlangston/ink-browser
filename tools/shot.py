import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host
from demo import ARTICLE, HOME, PORTAL, router, routes, workdir

SHOTS = ROOT / 'screenshots'


def pump(host, ms=5000):
    for _ in range(max(1, ms // 100)):
        host.advance(100)


def shot(host, name):
    path = host.screenshot(SHOTS / name)
    print('shot', path.relative_to(ROOT))


def main():
    subprocess.run([sys.executable, str(ROOT / 'bundle.py')], check=True)
    SHOTS.mkdir(exist_ok=True)

    host = Host(ROOT, workdir(), net=router(routes()))
    pump(host)
    shot(host, '01-portal.png')
    host.tap_label('English 7,275,000+ articles')
    pump(host)
    shot(host, '02-article.png')
    host.tap_label('Next')
    host.draw()
    shot(host, '03-article-history.png')

    search = Host(ROOT, workdir(), net=router(routes()))
    pump(search)
    for _ in range(4):
        search.draw()
        if search.find_text('search'):
            break
        search.tap_label('Next')
        search.draw()
    search.tap_label('search')
    search.type_text('web browser')
    pump(search)
    shot(search, '04-search.png')

    dark = Host(ROOT, workdir(), net=router(routes()), dark=True)
    pump(dark)
    dark.tap_label('English 7,275,000+ articles')
    pump(dark)
    shot(dark, '05-dark-mode.png')

    acid = Host(ROOT, workdir(), net=router(routes()))
    pump(acid)
    acid.tap(100, 30)
    acid.type_text('acid3.acidtests.org')
    pump(acid)
    shot(acid, '06-acid3.png')


if __name__ == '__main__':
    main()
