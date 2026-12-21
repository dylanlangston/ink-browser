import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host
from demo import ACID1, ACID2, ACID3, DDG_QUERY, HN, JS_DEMO, router, routes, workdir

SHOTS = ROOT / 'screenshots'
ADDRESS = (200, 32)
MENU = (456, 32)


def pump(host, ms=5000):
    for _ in range(max(1, ms // 100)):
        host.advance(100)


def swipe(host, dy=-450):
    host.fire('pointer', 'down', 240, 420)
    host.fire('pointer', 'up', 240, 420 + dy, 'swipe')
    host.draw()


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
    swipe(host, -380)
    shot(host, '03-article-history.png')

    search = Host(ROOT, workdir(), net=router(routes()))
    pump(search)
    for _ in range(8):
        search.draw()
        if search.find_text('search'):
            break
        swipe(search, -450)
    search.tap_label('search')
    search.type_text('web browser')
    pump(search)
    shot(search, '04-search.png')

    dark = Host(ROOT, workdir(), net=router(routes()), dark=True)
    pump(dark)
    dark.draw()
    dark.tap_label('English 7,275,000+ articles')
    pump(dark)
    shot(dark, '05-dark-mode.png')

    acid1 = Host(ROOT, workdir(), net=router(routes()))
    pump(acid1)
    acid1.tap(*ADDRESS)
    acid1.type_text(ACID1)
    pump(acid1)
    shot(acid1, '14-acid1.png')

    acid2 = Host(ROOT, workdir(), net=router(routes()))
    pump(acid2)
    acid2.tap(*ADDRESS)
    acid2.type_text(ACID2)
    pump(acid2)
    swipe(acid2, -2500)
    pos = acid2.find_text('Hello World!')
    if pos:
        delta = pos[1] - 106
        if abs(delta) > 1:
            swipe(acid2, -delta)
    shot(acid2, '17-acid2.png')

    acid = Host(ROOT, workdir(), net=router(routes()))
    pump(acid)
    acid.tap(*ADDRESS)
    acid.type_text('http://acid3.acidtests.org/')
    pump(acid, 8000)
    shot(acid, '06-acid3.png')

    scripted = Host(ROOT, workdir(), net=router(routes()))
    pump(scripted)
    scripted.tap(*ADDRESS)
    scripted.type_text(JS_DEMO)
    pump(scripted, 3000)
    shot(scripted, '07-javascript.png')

    menu = Host(ROOT, workdir(), net=router(routes()))
    pump(menu)
    menu.tap(*MENU)
    menu.draw()
    shot(menu, '08-menu.png')
    menu.tap_label('Step JS: off')
    menu.draw()
    menu.tap(*MENU)
    menu.draw()
    shot(menu, '09-menu-step-js-on.png')

    step = Host(ROOT, workdir(), net=router(routes()))
    pump(step)
    step.tap(*MENU)
    step.draw()
    step.tap_label('Step JS: off')
    step.draw()
    step.tap(*ADDRESS)
    step.type_text(JS_DEMO)
    step.advance(20)
    step.draw()
    shot(step, '10-js-step.png')

    hn = Host(ROOT, workdir(), net=router(routes()))
    pump(hn)
    hn.tap(*ADDRESS)
    hn.type_text(HN)
    pump(hn, 3000)
    shot(hn, '11-hackernews.png')

    ddg = Host(ROOT, workdir(), net=router(routes()))
    pump(ddg)
    ddg.tap(*ADDRESS)
    ddg.type_text(DDG_QUERY)
    pump(ddg, 3000)
    shot(ddg, '12-duckduckgo.png')

    settings = Host(ROOT, workdir(), net=router(routes()))
    pump(settings)
    settings.tap(*MENU)
    settings.draw()
    settings.tap_label('Settings')
    settings.draw()
    shot(settings, '13-settings.png')
    settings.tap_label('Search engine')
    settings.draw()
    shot(settings, '14-settings-engines.png')

    diag = Host(ROOT, workdir(), net=router(routes()))
    pump(diag)
    diag.tap(*MENU)
    diag.draw()
    diag.tap_label('Settings')
    diag.draw()
    diag.tap_label('Diagnostics')
    diag.draw()
    shot(diag, '15-diagnostics.png')

    desktop = Host(ROOT, workdir(), net=router(routes()))
    pump(desktop)
    desktop.draw()
    desktop.tap_label('English 7,275,000+ articles')
    pump(desktop, 8000)
    desktop.draw()
    desktop.tap(*MENU)
    desktop.draw()
    desktop.tap_label('Desktop site: off')
    pump(desktop, 8000)
    desktop.draw()
    shot(desktop, '17-desktop-site.png')
    desktop.tap(*MENU)
    desktop.draw()
    shot(desktop, '18-desktop-site-menu.png')

    localized = Host(ROOT, workdir(), net=router(routes()))
    pump(localized)
    localized.tap(*MENU)
    localized.draw()
    localized.tap_label('Settings')
    localized.draw()
    for _ in range(8):
        localized.tap(240, 372)
    for _ in range(2):
        localized.tap(240, 312)
    shot(localized, '16-settings-fr-dark.png')


if __name__ == '__main__':
    main()
