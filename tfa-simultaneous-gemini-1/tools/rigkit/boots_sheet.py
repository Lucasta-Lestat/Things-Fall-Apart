"""Before/after sheet for enclosing footwear (docs/rigging_rewrite.md 3.7): the races whose bare
feet showed most past their boots, both boots, with the rule off and on.

    python -m tools.rigkit.boots_sheet [--n 12] [--items leather_boot,plate_sabaton]
                                       [--races a,b] [--skip a,b] [--out FILE.jpg]

"Before" is the same pack and the same boot drawn as if the boot had no `"encloses": true`
(the bare foot stays under it); "after" is what the engine draws. Each row: the feet of the
race enlarged, before and after per boot, then the whole character at game size (pack px x
world_scale, shown x2) before and after in the first boot. The percentage is check.py's
`toe_peek`: the share of the bare foot still drawn outside the boot, worse side.
Rows are the `--n` default packs with the highest "before" share.
"""
import argparse
import os
import sys

import cv2
import numpy as np
from PIL import Image, ImageDraw

from . import core
from .check import toe_peek
from .render import RaceCanvas, compose, item_layers

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out", "items_td", "boots_toes_before_after.jpg")
BG = (112, 116, 108)
CELL = (300, 210)
GAME = (250, 210)
GAME_ZOOM = 2.0
LABEL_W = 170


def _compose(race, items, enclosing):
    """compose() with the feet rule forced on or off."""
    real = core.encloses
    core.encloses = lambda its, slot="head": (enclosing if slot == "feet" else real(its, slot))
    try:
        return compose(race, items, background=BG)
    finally:
        core.encloses = real


def peek(race, item_id, skel):
    """(before, after) toe_peek of one boot on one default pack, worse side; None = cannot wear."""
    item = core.load_item(item_id)
    canvas = RaceCanvas(race)
    if core.missing_frames(item, skel, canvas.data):
        return None
    out = [0.0, 0.0]
    for z, layer, side in item_layers(canvas, item, skel):
        mask = layer[:, :, 3] > 24
        for i, enc in enumerate((False, None)):
            v = toe_peek(canvas, item, side, mask, enc)
            out[i] = max(out[i], v or 0.0)
    return tuple(out)


def feet_crop(img, canvas):
    fr = canvas.data["frames"]
    p = canvas.pad
    l, r = fr["foot_l"], fr["foot_r"]
    x0, x1 = l["o"][0] - 2.0 * l["ly"], r["o"][0] + 2.0 * r["ly"]
    yb = max(l["o"][1] + l["lx"], r["o"][1] + r["lx"]) + 0.5 * l["lx"]
    h = (x1 - x0) * CELL[1] / CELL[0]
    box = (int(x0 + p), int(yb - h + p), int(x1 + p), int(yb + p))
    return Image.fromarray(img).convert("RGB").crop(box).resize(CELL, Image.LANCZOS)


def game_tile(img, canvas):
    """The whole character at game size x GAME_ZOOM, centred on a tile."""
    p = canvas.pad
    h, w = canvas.body.shape[:2]
    body = Image.fromarray(img).convert("RGB").crop((p - 8, p - 8, p + w + 8, p + h + 8))
    k = float(canvas.data["world_scale"]) * GAME_ZOOM
    small = body.resize((max(1, int(round(body.width * k))), max(1, int(round(body.height * k)))), Image.LANCZOS)
    tile = Image.new("RGB", GAME, BG)
    if small.width > GAME[0] or small.height > GAME[1]:
        small.thumbnail(GAME, Image.LANCZOS)
    tile.paste(small, ((GAME[0] - small.width) // 2, (GAME[1] - small.height) // 2))
    return tile


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--n", type=int, default=12)
    ap.add_argument("--items", default="leather_boot,plate_sabaton")
    ap.add_argument("--races", default="")
    ap.add_argument("--skip", default="")
    ap.add_argument("--out", default=OUT)
    a = ap.parse_args(argv)
    skel = core.skeleton()
    items = a.items.split(",")
    skip = set(a.skip.split(",")) if a.skip else set()
    races = [r for r, v in core.list_races() if v == "default" and r not in skip]
    if a.races:
        races = [r for r in races if r in a.races.split(",")]
    table = []
    for race in races:
        row = {i: peek(race, i, skel) for i in items}
        if any(v is None for v in row.values()):
            continue
        table.append((max(v[0] for v in row.values()), race, row))
    table.sort(reverse=True)
    print("%-22s %s" % ("race", "  ".join("%-26s" % i for i in items)))
    for worst, race, row in table:
        print("%-22s %s" % (race, "  ".join("before %4.1f%%  after %4.1f%% " % (100 * row[i][0], 100 * row[i][1]) for i in items)))
    rows = table[:a.n]
    head = 34
    width = LABEL_W + 2 * len(items) * CELL[0] + 2 * GAME[0]
    sheet = Image.new("RGB", (width, head + len(rows) * CELL[1]), (24, 26, 24))
    d = ImageDraw.Draw(sheet)
    x = LABEL_W
    for i in items:
        d.text((x + 8, 10), "%s  BEFORE" % i, fill=(255, 190, 150))
        d.text((x + CELL[0] + 8, 10), "%s  AFTER" % i, fill=(170, 235, 170))
        x += 2 * CELL[0]
    d.text((x + 8, 10), "game size x%g  BEFORE" % GAME_ZOOM, fill=(255, 190, 150))
    d.text((x + GAME[0] + 8, 10), "game size x%g  AFTER" % GAME_ZOOM, fill=(170, 235, 170))
    for j, (worst, race, row) in enumerate(rows):
        y = head + j * CELL[1]
        d.text((8, y + 8), race, fill=(235, 235, 225))
        x = LABEL_W
        for n, i in enumerate(items):
            d.text((8, y + 30 + 34 * n), "%s\n  %.1f%% -> %.1f%%" % (i, 100 * row[i][0], 100 * row[i][1]), fill=(190, 190, 180))
            for enc in (False, True):
                img, _, canvas = _compose(race, [i], enc)
                sheet.paste(feet_crop(img, canvas), (x, y))
                if i == items[0]:
                    sheet.paste(game_tile(img, canvas), (LABEL_W + 2 * len(items) * CELL[0] + (GAME[0] if enc else 0), y))
                x += CELL[0]
        d.line([(0, y), (width, y)], fill=(24, 26, 24), width=2)
    for k in range(1, 2 * len(items) + 2):
        xx = LABEL_W + min(k, 2 * len(items)) * CELL[0] + max(0, k - 2 * len(items)) * GAME[0]
        d.line([(xx, head), (xx, sheet.height)], fill=(24, 26, 24), width=2)
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    sheet.save(a.out, quality=90)
    print("wrote %s (%d rows)" % (os.path.relpath(a.out, core.ROOT), len(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
