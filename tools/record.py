import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import FONT, HEIGHT, WIDTH, Host, paint
from demo import router, routes, workdir

OUT = ROOT / 'screenshots' / 'flows'


class Recorder:
    def __init__(self, host, scale=0.5, duration=650):
        self.host = host
        self.scale = scale
        self.duration = duration
        self.frames = []

    def snap(self):
        self.host.draw()
        im = paint(self.host, self.host.calls())
        size = (int(WIDTH * self.scale), int(HEIGHT * self.scale))
        self.frames.append(im.resize(size).convert('P', palette=Image.ADAPTIVE, colors=16))

    def save(self, name):
        OUT.mkdir(parents=True, exist_ok=True)
        path = OUT / name
        self.frames[0].save(
            path, save_all=True, append_images=self.frames[1:],
            duration=self.duration, loop=0, optimize=True,
        )
        print(f'{path.relative_to(ROOT)}  ({len(self.frames)} frames, {path.stat().st_size // 1024} KB)')


def pump(host, ms=5000):
    for _ in range(max(1, ms // 100)):
        host.advance(100)


def browse_flow():
    host = Host(ROOT, workdir(), net=router(routes()))
    pump(host)
    rec = Recorder(host)
    rec.snap()
    host.tap_label('English 7,275,000+ articles')
    pump(host)
    rec.snap()
    host.tap_label('Next')
    host.draw()
    rec.snap()
    host.tap_label('Prev')
    host.draw()
    rec.snap()
    host.key('back')
    pump(host)
    rec.snap()
    rec.save('01-browse-and-read.gif')


def search_flow():
    host = Host(ROOT, workdir(), net=router(routes()))
    pump(host)
    rec = Recorder(host)
    for _ in range(4):
        host.draw()
        if host.find_text('search'):
            break
        host.tap_label('Next')
        host.draw()
    rec.snap()
    host.tap_label('search')
    host.type_text('web browser')
    pump(host)
    rec.snap()
    host.tap_label('Web browser')
    pump(host)
    rec.snap()
    rec.save('02-search.gif')


def wrap_text(text, font, width):
    lines, line = [], ''
    for word in text.split():
        trial = (line + ' ' + word).strip()
        if line and font.getlength(trial) > width:
            lines.append(line)
            line = word
        else:
            line = trial
    if line:
        lines.append(line)
    return lines


def caption_card(title, body):
    im = Image.new('RGB', (240, 400), 'white')
    d = ImageDraw.Draw(im)
    ft = ImageFont.truetype(FONT, 24)
    fb = ImageFont.truetype(FONT, 14)
    y = 150
    for line in wrap_text(title, ft, 200):
        d.text((20, y), line, font=ft, fill=0)
        y += 30
    y += 6
    d.line((20, y, 220, y), fill=0, width=2)
    y += 12
    for line in wrap_text(body, fb, 200):
        d.text((20, y), line, font=fb, fill=0)
        y += 20
    return im


def build_demo(shots, name):
    palette = Image.new('P', (1, 1))
    palette.putpalette([v for i in range(256) for v in (i, i, i)])
    frames, durations = [], []

    def add(im, ms):
        frames.append(im.convert('L').quantize(palette=palette))
        durations.append(ms)

    for i, (title, body, im) in enumerate(shots):
        card = caption_card(title, body)
        if i:
            for t in (0.35, 0.7):
                add(Image.blend(shots[i - 1][2], card, t), 220)
        add(card, 1600)
        for t in (0.35, 0.7):
            add(Image.blend(card, im, t), 220)
        add(im, 3200)
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / name
    frames[0].save(
        path, save_all=True, append_images=frames[1:], duration=durations,
        loop=0, optimize=True,
    )
    print(f'{path.relative_to(ROOT)}  ({len(frames)} frames, {path.stat().st_size // 1024} KB)')


def demo_flow():
    host = Host(ROOT, workdir(), net=router(routes()))
    pump(host)
    shots = []

    def snap(title, body, h=None):
        h = h or host
        h.draw()
        shots.append((title, body, paint(h, h.calls()).resize((240, 400)).convert('RGB')))

    snap('A small web browser', 'Open m.wikipedia.com and read text-first pages on your e-reader.')
    host.tap_label('English 7,275,000+ articles')
    pump(host)
    snap('Follow links', 'Tap underlined links; the chevron or Back key takes you back.')
    host.tap_label('Next')
    host.draw()
    snap('Lightweight pages', 'Drag or tap Prev/Next to read comfortably on the e-ink screen.')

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
    snap('Search', 'Use the page search box, or type an address or words in the bar at the top.', search)
    search.tap_label('Web browser')
    pump(search)
    snap('Read the result', 'A tap opens the article; every page stays a stream of text and links.', search)

    dark = Host(ROOT, workdir(), net=router(routes()), dark=True)
    pump(dark)
    dark.tap_label('English 7,275,000+ articles')
    pump(dark)
    snap('Dark mode', 'Follows your reader at night, and keeps images in their original tones.', dark)
    build_demo(shots, '00-demo.gif')


def main():
    subprocess.run([sys.executable, str(ROOT / 'bundle.py')], check=True, capture_output=True)
    browse_flow()
    search_flow()
    demo_flow()


if __name__ == '__main__':
    main()
