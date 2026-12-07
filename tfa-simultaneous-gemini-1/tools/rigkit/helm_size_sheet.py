"""Before/after sheet for the size of rigid headwear (docs/rigging_rewrite.md 3.7, "Helm size").

    python -m tools.rigkit.helm_size_sheet [--n 12] [--first half_elf_female,mephistkin_female]
                                           [--items kettle_helm,great_helm,golden_helm,dark_hood]
                                           [--races a,b] [--variant default] [--before] [--out FILE.jpg]

"Before" fits every head item to the `head` frame (the largest circle inside face + hair), as the
rig did before the `skull` frame: the pack is loaded without it. "After" is what the engine
draws: rigid headwear on the skull (core.head_fit), `over_hair` items (the hood) on `head`, so
their two tiles are the same picture. Each tile is the character at game size (pack px x
world_scale) x3, with game size x1 inset in its corner. The table printed
first is the measurement: head frame, skull, and each item's drawn half-width, all in half
shoulder spans (the torso frame's lx), before and after, worst first. Rows on the sheet: `--first`,
then the largest head-frame : skull ratios. `--before` writes the "before" tiles only, at game size
x3 (helm_size_before.jpg).
"""
import argparse
import os
import sys

import numpy as np
from PIL import Image, ImageDraw

from . import core
from .derive import skull_radius
from .render import RaceCanvas, compose, item_layers

HERE = os.path.dirname(os.path.abspath(__file__))
BG = (112, 116, 108)
TILE = 210
ZOOM = 3.0                # tiles: game size x3
INSET = (64, 58)          # the corner inset: game size x1
LABEL_W = 170
ITEMS = "kettle_helm,great_helm,golden_helm,dark_hood"


def _without_skull(fn):
    """core.load_race with the `skull` frame taken out: the fit before the rule."""
    def load(race, variant="default"):
        data = fn(race, variant)
        data = dict(data, frames={k: v for k, v in data["frames"].items() if k != "skull"})
        return data
    return load


def _shots(race, variant, items, before):
    real = core.load_race
    if before:
        core.load_race = _without_skull(real)
    try:
        out = {}
        skel = core.skeleton()
        for iid in items:
            img, alphas, canvas = compose(race, [iid], variant, skel, background=BG)
            xs = np.nonzero(np.any([m for _, m in alphas.get(iid, [])], axis=0).any(axis=0))[0] if alphas.get(iid) else []
            half = float(canvas.data["frames"]["torso"]["lx"])
            out[iid] = (img, canvas, ((xs.max() - xs.min() + 1) / 2.0 / half) if len(xs) else None)
        return out
    finally:
        core.load_race = real


def measure(race, variant):
    """(head frame, skull the helms are fitted to, skull read off the face), in half shoulder spans."""
    c = RaceCanvas(race, variant)
    f = c.data["frames"]
    half = float(f["torso"]["lx"])
    R = float(f["head"]["lx"])
    est = skull_radius(c.masks, f["head"], core.race_eye(c.data))
    est = R if est is None else min(est, R)
    if "skull" in c.data.get("pinned", []):
        est = float(f["skull"]["lx"])                 # set by a person (build_race --skull)
    return R / half, float(f.get("skull", f["head"])["lx"]) / half, est / half


def game_tile(img, canvas, zoom, size):
    """The character at game size (pack px x world_scale) x `zoom`, the head's centre at the same
    place on every tile; what does not fit (the hands) is cut off."""
    p = canvas.pad
    f = canvas.data["frames"]
    k = float(canvas.data["world_scale"]) * zoom
    cx, cy = f["torso"]["o"][0] + p, f["head"]["o"][1] + p
    w, h = size[0] / k, size[1] / k
    box = (int(round(cx - w / 2)), int(round(cy - 0.42 * h)), int(round(cx + w / 2)), int(round(cy + 0.58 * h)))
    return Image.fromarray(img).convert("RGB").crop(box).resize(size, Image.LANCZOS)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--items", default=ITEMS)
    ap.add_argument("--n", type=int, default=12)
    ap.add_argument("--first", default="half_elf_female,mephistkin_female")
    ap.add_argument("--races", default="")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--before", action="store_true")
    ap.add_argument("--out", default="")
    a = ap.parse_args(argv)
    items = a.items.split(",")
    out = a.out or os.path.join(HERE, "out", "items_td", "helm_size_before.jpg" if a.before else "helm_size_before_after.jpg")
    races = [r for r, v in core.list_races() if v == a.variant]
    if a.races:
        races = [r for r in races if r in a.races.split(",")]
    table = []
    for race in races:
        R, fit, est = measure(race, a.variant)
        table.append((R / est, race, R, fit, est))
    table.sort(reverse=True)
    print("%-22s %6s %6s %6s %7s   (half shoulder spans; head:skull = head frame over the skull read off the face)"
          % ("race", "head", "skull", "fitted", "head:skull"))
    for k, race, R, fit, est in table:
        print("%-22s %6.2f %6.2f %6.2f %7.2f" % (race, R, est, fit, k))
    first = [t for name in a.first.split(",") for t in table if t[1] == name]
    rows = (first + [t for t in table if t not in first])[:a.n]
    head = 36
    if a.before:
        gw, gh = 250, 230
        sheet = Image.new("RGB", (LABEL_W + len(items) * gw, head + len(rows) * gh), (24, 26, 24))
        d = ImageDraw.Draw(sheet)
        for i, iid in enumerate(items):
            d.text((LABEL_W + i * gw + 8, 12), "%s  BEFORE, game x3" % iid, fill=(255, 190, 150))
        for j, (k, race, R, fit, est) in enumerate(rows):
            y = head + j * gh
            shots = _shots(race, a.variant, items, True)
            d.text((8, y + 8), "%s\n\nhead frame %.2f\nskull %.2f\nhead:skull x%.2f" % (race, R, est, k), fill=(235, 235, 225))
            for i, iid in enumerate(items):
                img, canvas, w = shots[iid]
                sheet.paste(game_tile(img, canvas, 3.0, (gw - 2, gh - 2)), (LABEL_W + i * gw, y))
                d.text((LABEL_W + i * gw + 6, y + gh - 18), "width %.2f" % w if w else "n/a", fill=(255, 235, 60))
    else:
        sheet = Image.new("RGB", (LABEL_W + 2 * len(items) * TILE, head + len(rows) * TILE), (24, 26, 24))
        d = ImageDraw.Draw(sheet)
        for i, iid in enumerate(items):
            d.text((LABEL_W + 2 * i * TILE + 8, 12), "%s  BEFORE" % iid, fill=(255, 190, 150))
            d.text((LABEL_W + (2 * i + 1) * TILE + 8, 12), "%s  AFTER" % iid, fill=(170, 235, 170))
        for j, (k, race, R, fit, est) in enumerate(rows):
            y = head + j * TILE
            d.text((8, y + 8), "%s\n\nhead frame %.2f\nskull %.2f\nfitted to %.2f\nhead:skull x%.2f\n\n(half shoulder\nspans)"
                   % (race, R, est, fit, k), fill=(235, 235, 225))
            both = [_shots(race, a.variant, items, True), _shots(race, a.variant, items, False)]
            for i, iid in enumerate(items):
                for b, shots in enumerate(both):
                    img, canvas, w = shots[iid]
                    x = LABEL_W + (2 * i + b) * TILE
                    sheet.paste(game_tile(img, canvas, ZOOM, (TILE - 2, TILE - 2)), (x, y))
                    inset = game_tile(img, canvas, 1.0, INSET)
                    sheet.paste(inset, (x + TILE - 2 - INSET[0], y + TILE - 2 - INSET[1]))
                    d.rectangle([x + TILE - 3 - INSET[0], y + TILE - 3 - INSET[1], x + TILE - 3, y + TILE - 3],
                                outline=(24, 26, 24))
                    d.text((x + 5, y + 4), "width %.2f" % w if w else "n/a", fill=(255, 235, 60))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    sheet.save(out, quality=90)
    print("wrote %s (%d rows)" % (os.path.relpath(out, core.ROOT), len(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
