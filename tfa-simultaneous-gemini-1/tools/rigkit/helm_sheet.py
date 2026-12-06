"""Before/after sheet for the eye line of open-faced headwear (docs/rigging_rewrite.md 3.7).

    python -m tools.rigkit.helm_sheet [--item golden_helm] [--n 12] [--first dwarf_male,dwarf_female,human]
                                      [--races a,b] [--variant default] [--out FILE.jpg]

"Before" is the pack filed in tools/rigkit/out/items_td/<item>/before_eyes/ (the art and item.json
from before the repaint; its `eye_was` is where that art's face opening was), or, when there is
none, today's pack with its `face` block ignored (no slide). "After" is what the engine draws.
Each row: the head enlarged before and after, then the whole character at game size (pack px x
world_scale, shown x2). The yellow ticks mark the race's own eye line (`face.eye` of its pack);
the number is check.py's `eye_off`: how far the item's eye slots sit from it, in head radii
(+ = too far forward, toward the chin). Rows: `--first`, then the worst "before" values.
"""
import argparse
import os
import sys

from PIL import Image, ImageDraw

from . import core
from .check import eye_off
from .render import compose

HERE = os.path.dirname(os.path.abspath(__file__))
BG = (112, 116, 108)
CELL = (285, 270)
GAME = (220, 270)
GAME_ZOOM = 2.0
LABEL_W = 150


def before_pack(item_id):
    d = os.path.join(HERE, "out", "items_td", item_id, "before_eyes")
    if os.path.exists(os.path.join(d, "item.json")):
        data = core.load_json(os.path.join(d, "item.json"))
        data["_dir"] = d
        if "eye_was" in data:
            data["face"] = {"eye": data["eye_was"], "slide": [0.0, 0.0]}
        return data
    data = core.load_item(item_id)
    if data.get("face"):
        data["face"] = dict(data["face"], slide=[0.0, 0.0])
    return data


def _compose(race, variant, item):
    real = core.load_item
    core.load_item = lambda _id: item
    try:
        return compose(race, [item["id"]], variant, background=BG)
    finally:
        core.load_item = real


def head_tile(img, canvas, eye):
    f = canvas.data["frames"]["head"]
    p, r = canvas.pad, float(f["ly"])
    ox, oy = f["o"][0] + p, f["o"][1] + p
    box = (int(ox - 1.9 * r), int(oy - 1.75 * r), int(ox + 1.9 * r), int(oy + 1.85 * r))
    t = Image.fromarray(img).convert("RGB").crop(box).resize(CELL, Image.LANCZOS)
    if eye is not None:
        y = (1.75 + eye) * r * CELL[1] / (3.6 * r)
        d = ImageDraw.Draw(t)
        for x0, x1 in ((0, 16), (CELL[0] - 16, CELL[0])):
            d.line([(x0, y), (x1, y)], fill=(255, 235, 60), width=2)
    return t


def game_tile(img, canvas):
    p = canvas.pad
    h, w = canvas.body.shape[:2]
    body = Image.fromarray(img).convert("RGB").crop((p - 8, p - 8, p + w + 8, p + h + 8))
    k = float(canvas.data["world_scale"]) * GAME_ZOOM
    small = body.resize((max(1, int(round(body.width * k))), max(1, int(round(body.height * k)))), Image.LANCZOS)
    f = canvas.data["frames"]["head"]
    cx, cy = int((f["o"][0] + 8) * k), int((f["o"][1] + 8) * k)
    tile = Image.new("RGB", GAME, BG)
    tile.paste(small, (GAME[0] // 2 - cx, int(GAME[1] * 0.42) - cy))
    return tile


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--item", default="golden_helm")
    ap.add_argument("--n", type=int, default=12)
    ap.add_argument("--first", default="dwarf_male,dwarf_female,human")
    ap.add_argument("--races", default="")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--cols", type=int, default=2)
    ap.add_argument("--out", default="")
    a = ap.parse_args(argv)
    out = a.out or os.path.join(HERE, "out", "items_td", "%s_eyes_before_after.jpg" % a.item)
    skel = core.skeleton()
    old, new = before_pack(a.item), core.load_item(a.item)
    races = [r for r, v in core.list_races() if v == a.variant]
    if a.races:
        races = [r for r in races if r in a.races.split(",")]
    table = []
    for race in races:
        data = core.load_race(race, a.variant)
        if core.missing_frames(new, skel, data):
            continue
        b, c = eye_off(old, data), eye_off(new, data)
        table.append((abs(b) if b is not None else -1.0, race, b, c, (data.get("face") or {}).get("eye")))
    table.sort(reverse=True)
    fmt = lambda v: "  n/a" if v is None else "%+.2f" % v
    print("%-22s %6s  %6s  %s" % ("race", "before", "after", "race eye"))
    for _, race, b, c, eye in table:
        print("%-22s %6s  %6s  %s" % (race, fmt(b), fmt(c), "none" if eye is None else "%.2f" % eye))
    first = [t for name in a.first.split(",") for t in table if t[1] == name]
    rows = (first + [t for t in table if t not in first])[:a.n]
    head = 34
    rw = LABEL_W + 2 * CELL[0] + 2 * GAME[0]
    per = (len(rows) + a.cols - 1) // a.cols
    sheet = Image.new("RGB", (a.cols * rw, head + per * CELL[1]), (24, 26, 24))
    d = ImageDraw.Draw(sheet)
    for c in range(a.cols):
        x = c * rw + LABEL_W
        for k, (txt, col) in enumerate((("BEFORE", (255, 190, 150)), ("AFTER", (170, 235, 170)),
                                        ("game x%g BEFORE" % GAME_ZOOM, (255, 190, 150)),
                                        ("game x%g AFTER" % GAME_ZOOM, (170, 235, 170)))):
            d.text((x + 8, 10), ("%s  " % a.item if k < 2 else "") + txt, fill=col)
            x += CELL[0] if k < 2 else GAME[0]
    for j, (_, race, b, c, eye) in enumerate(rows):
        x0, y = (j // per) * rw, head + (j % per) * CELL[1]
        d.text((x0 + 8, y + 8), race, fill=(235, 235, 225))
        d.text((x0 + 8, y + 30), "eye_off\n  %s -> %s\nrace eye %s" % (fmt(b), fmt(c), "none" if eye is None else "%.2f" % eye),
               fill=(190, 190, 180))
        x = x0 + LABEL_W
        shots = [_compose(race, a.variant, it) for it in (old, new)]
        for img, _, canvas in shots:
            sheet.paste(head_tile(img, canvas, eye), (x, y))
            x += CELL[0]
        for img, _, canvas in shots:
            sheet.paste(game_tile(img, canvas), (x, y))
            x += GAME[0]
        d.line([(x0, y), (x0 + rw, y)], fill=(24, 26, 24), width=2)
        for xx in (LABEL_W, LABEL_W + CELL[0], LABEL_W + 2 * CELL[0], LABEL_W + 2 * CELL[0] + GAME[0]):
            d.line([(x0 + xx, y), (x0 + xx, y + CELL[1])], fill=(24, 26, 24), width=2)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    sheet.save(out, quality=90)
    print("wrote %s (%d rows)" % (os.path.relpath(out, core.ROOT), len(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
