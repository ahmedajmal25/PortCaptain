"""Puts the demo scenes from `make snapshots` together as docs/groups-demo.gif. Needs Pillow: `make demo`"""
import sys
from PIL import Image, ImageDraw, ImageFont

folder, out = sys.argv[1:3]
scenes = [Image.open(f"{folder}/demo{n}-dark.png").convert("RGB") for n in range(1, 10)]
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

START, SWITCH, CONFIRM, ENV, FILE = (430, 700), (634, 364), (698, 482), (750, 492), (732, 290)
groups, ask, work, done, env, opened = ("Projects that belong together", "See what stops and what starts", "One click switches everything",
                                        "Ready to work", "Need an env file?", "It opens in VS Code")
hold(1, groups, START, 1700); move(1, groups, START, SWITCH); hold(1, groups, SWITCH, 300); click(1, groups, SWITCH)
hold(2, ask, SWITCH, 1500); move(2, ask, SWITCH, CONFIRM, 8); hold(2, ask, CONFIRM, 600); click(2, ask, CONFIRM)
hold(3, work, CONFIRM, 900); hold(4, work, CONFIRM, 700); hold(5, work, CONFIRM, 700); hold(6, work, CONFIRM, 700)
hold(7, done, CONFIRM, 1500); move(7, env, CONFIRM, ENV, 6); hold(7, env, ENV, 500); click(7, env, ENV)
hold(8, env, ENV, 900); move(8, env, ENV, FILE, 8); hold(8, env, FILE, 400); click(8, env, FILE)
hold(9, opened, FILE, 2600)

# One palette for all frames, so nothing flickers.
sheet = Image.new("RGB", (W, H * len(scenes)))
for i in range(len(scenes)): sheet.paste(base(i + 1, groups), (0, H * i))
palette = pointer(sheet, SWITCH, 0.3).quantize(256, method=Image.Quantize.MEDIANCUT)
small = [f.quantize(palette=palette, dither=Image.Dither.NONE) for f in frames]
small[0].save(out, save_all=True, append_images=small[1:], duration=times, loop=0, optimize=False, disposal=1)
print(f"{out}: {len(frames)} frames, {sum(times) / 1000:.1f} s")
