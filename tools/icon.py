"""Draw the app icon: a 1-bit browser window with a globe and a page."""
from PIL import Image, ImageDraw

SIZE = 96
SCALE = 4
W = SIZE * SCALE


def draw():
    im = Image.new('L', (W, W), 255)
    d = ImageDraw.Draw(im)

    def rect(x0, y0, x1, y1, width, radius=0):
        d.rounded_rectangle((x0 * SCALE, y0 * SCALE, x1 * SCALE, y1 * SCALE),
                            radius=radius * SCALE, outline=0, width=width * SCALE)

    def line(coords, width):
        d.line([(x * SCALE, y * SCALE) for x, y in coords], fill=0, width=width * SCALE)

    def ellipse(x0, y0, x1, y1, width):
        d.ellipse((x0 * SCALE, y0 * SCALE, x1 * SCALE, y1 * SCALE),
                  outline=0, width=width * SCALE)

    rect(8, 16, 88, 80, 4, radius=6)
    line([(8, 32), (88, 32)], 3)
    for x in (16, 24, 32):
        d.ellipse(((x - 2) * SCALE, 22 * SCALE, (x + 2) * SCALE, 26 * SCALE), fill=0)
    ellipse(30, 40, 66, 76, 3)
    ellipse(44, 40, 52, 76, 2)
    line([(31, 58), (65, 58)], 2)
    line([(36, 48), (60, 48)], 2)
    line([(36, 68), (60, 68)], 2)
    return im.resize((SIZE, SIZE), Image.LANCZOS).point(lambda v: 0 if v < 140 else 255).convert('1')


if __name__ == '__main__':
    draw().save('icon.png')
    print('wrote icon.png')
