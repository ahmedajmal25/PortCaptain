"""Puts the demo scenes from `make snapshots` together as docs/portcaptain-demo.gif. Needs Pillow: `make demo`"""
import sys
from PIL import Image, ImageDraw, ImageFont

folder, out = sys.argv[1:3]
scenes = [Image.open(f"{folder}/demo{n}-dark.png").convert("RGB") for n in range(1, 7)]
W, TOP, LEFT = 960, 100, 40
H = TOP + max(s.height for s in scenes) + 36
FONT = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", 38)
FONT.set_variation_by_name("Semibold")

def base(scene, caption):
    im = Image.new("RGB", (W, H), (52, 60, 84))
    d = ImageDraw.Draw(im)
    d.text((W / 2, TOP / 2), caption, font=FONT, fill=(240, 243, 250), anchor="mm")
    s = scenes[scene - 1]
    mask = Image.new("L", (s.width * 2, s.height * 2)); ImageDraw.Draw(mask).rounded_rectangle((0, 0, s.width * 2 - 1, s.height * 2 - 1), 44, fill=255)
    im.paste(s, (LEFT, TOP), mask.resize(s.size))
    return im

ARROW = [(0, 0), (0, 41), (9.5, 32), (16, 47), (23, 44), (16.5, 29.5), (30, 29.5)]
def pointer(im, at, click):
    """The arrow is drawn four times as large and scaled down, for smooth edges."""
    x, y, k = at[0] + LEFT, at[1] + TOP, 4
    layer = Image.new("RGBA", (140 * k, 140 * k)); d = ImageDraw.Draw(layer); o = 60
    if click:
        r = 26 + 14 * click
        d.ellipse([(o - r) * k, (o - r) * k, (o + r) * k, (o + r) * k], outline=(134, 180, 255, int(255 * min(1, 1.25 - click * 0.6))), width=8 * k)
    pts = [((o + a) * k, (o + b) * k) for a, b in ARROW]
    d.polygon(pts, fill=(15, 15, 18, 255)); d.line(pts + pts[:2], fill=(255, 255, 255, 255), width=3 * k, joint="curve")
    layer = layer.resize((140, 140), Image.LANCZOS)
    im = im.copy(); im.paste(layer, (round(x - o), round(y - o)), layer)
    return im

frames, times = [], []
def hold(scene, caption, at, ms): frames.append(pointer(base(scene, caption), at, 0)); times.append(ms)
def move(scene, caption, a, b, steps=14):
    still = base(scene, caption)
    for i in range(1, steps + 1):
        t = i / steps; t = t * t * (3 - 2 * t)
        frames.append(pointer(still, (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t), 0)); times.append(40)
def click(scene, caption, at):
    still = base(scene, caption)
    for c in (0.3, 0.65, 1): frames.append(pointer(still, at, c)); times.append(70)

START, STOP, KILL, PLAY = (430, 640), (765, 310), (797, 467), (762, 732)
busy, kill, free, again = "Port 3000 is busy. Who uses it?", "Stop it, together with nodemon", "Port 3000 is free", "Changed your mind? Start it again"
hold(1, busy, START, 1700); move(1, busy, START, STOP); hold(1, busy, STOP, 250); click(1, busy, STOP)
hold(2, kill, STOP, 1100); move(2, kill, STOP, KILL, 8); hold(2, kill, KILL, 500); click(2, kill, KILL)
hold(3, kill, KILL, 700); hold(4, free, KILL, 1700)
move(4, again, KILL, PLAY); hold(4, again, PLAY, 600); click(4, again, PLAY)
hold(5, again, PLAY, 900); done = "Same command, same folder, same settings"
move(6, done, PLAY, (440, 850), 8); hold(6, done, (440, 850), 2600)

# One palette for all frames, so nothing flickers.
sheet = Image.new("RGB", (W, H * 6))
for i in range(6): sheet.paste(base(i + 1, busy), (0, H * i))
palette = pointer(sheet, STOP, 0.3).quantize(256, method=Image.Quantize.MEDIANCUT)
small = [f.quantize(palette=palette, dither=Image.Dither.NONE) for f in frames]
small[0].save(out, save_all=True, append_images=small[1:], duration=times, loop=0, optimize=False, disposal=1)
print(f"{out}: {len(frames)} frames, {sum(times) / 1000:.1f} s")
