"""Three-way sheet for the size of rigid headwear (docs/rigging_rewrite.md 3.7, "Helm size").

    python -m tools.rigkit.helm_size_sheet [--items kettle_helm,great_helm,golden_helm]
                                           [--races a,b] [--variant default] [--rows 18]
                                           [--k 1.15] [--floor 0.50] [--out FILE.jpg] [--table]

Every race pack of the variant, one row each; per item three tiles:

    ORIGINAL   the item fitted to the `head` frame (the largest circle inside face + hair) and,
               under an enclosing helm, the whole head hidden: the rig before the `skull` frame
    SKULL      the item fitted to the `skull` frame, the whole head hidden under an enclosing helm
               (commit e9df4949; rejected: helms lost in the hair, a void round the great helm).
               A pack whose skull was pinned since is drawn with the frame that commit had
    NEW        what the engine draws: core.head_fit (the hair counted in up to HELM_HAIR skull
               radii, the skull never under SKULL_MIN half shoulder spans) and the `hair` overlay
               kept under an enclosing helm

A tile is as wide as 3.6 half shoulder spans (the torso frame's lx), so the shoulders and whatever
is bared beside the helm are in the picture. The number on a tile is the item's drawn half-width
in half shoulder spans. The sheet is split into pages of `--rows` rows: helm_fit_v3.jpg,
helm_fit_v3_p2.jpg, ... `--k` / `--floor` try other constants without editing core.py. `--table`
prints the measurements only.
"""
import argparse
import json
import os
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw

from . import core
from .render import compose

HERE = os.path.dirname(os.path.abspath(__file__))
BG = (112, 116, 108)
TILE = (200, 190)
SPANS = 3.6               # tile width in half shoulder spans
LABEL_W = 150
ITEMS = "kettle_helm,great_helm,golden_helm"
SKULL_COMMIT = "e9df4949"   # the skull-fit commit: its skull frames are used for the SKULL tiles of packs pinned since
MODES = (("head", "ORIGINAL", (255, 190, 150)), ("skull", "SKULL e9df4949", (190, 190, 255)), ("clamp", "NEW", (170, 235, 170)))


_THEN = {}


def skull_then(race, variant):
    """The pack's `skull` frame as commit SKULL_COMMIT had it (None = it had none), for the packs
    whose skull was pinned since; "same" when the pack's own frame is that one, or git cannot say."""
    key = (race, variant)
    if key not in _THEN:
        _THEN[key] = "same"
        if "skull" in core.load_race(race, variant).get("pinned", []):
            rel = os.path.relpath(os.path.join(core.race_dir(race, variant), "race.json"), core.ROOT).replace(os.sep, "/")
            try:
                top = subprocess.run(["git", "rev-parse", "--show-prefix"], cwd=core.ROOT, capture_output=True, text=True, check=True).stdout.strip()
                txt = subprocess.run(["git", "show", "%s:%s%s" % (SKULL_COMMIT, top, rel)], cwd=core.ROOT, capture_output=True, text=True,
                                     check=True, encoding="utf-8").stdout
                _THEN[key] = json.loads(txt).get("frames", {}).get("skull")
            except (OSError, subprocess.CalledProcessError, ValueError):
                pass
    return _THEN[key]


def shot(race, variant, iid, mode, skel):
    """(image, canvas, the item's drawn half-width in half shoulder spans or None) in one fit mode."""
    old, real = core.FIT_MODE, core.load_race
    core.FIT_MODE = mode
    then = skull_then(race, variant) if mode == "skull" else "same"
    if then != "same":
        def load(r, v="default"):
            data = real(r, v)
            frames = {k: f for k, f in data["frames"].items() if k != "skull"}
            if then is not None:
                frames["skull"] = then
            return dict(data, frames=frames)
        core.load_race = load
    try:
        img, alphas, canvas = compose(race, [iid], variant, skel, background=BG)
    finally:
        core.FIT_MODE, core.load_race = old, real
    half = float(canvas.data["frames"]["torso"]["lx"])
    w = None
    if alphas.get(iid):
        xs = np.nonzero(np.any([m for _, m in alphas[iid]], axis=0).any(axis=0))[0]
        w = (xs.max() - xs.min() + 1) / 2.0 / half if len(xs) else None
    return img, canvas, w


def tile(img, canvas, size=TILE):
    """The picture round the head, SPANS half shoulder spans wide, the head's centre at the same
    place on every tile."""
    p = canvas.pad
    f = canvas.data["frames"]
    w = SPANS * float(f["torso"]["lx"])
    h = w * size[1] / size[0]
    cx, cy = f["torso"]["o"][0] + p, f["head"]["o"][1] + p
    box = (int(round(cx - w / 2)), int(round(cy - 0.45 * h)), int(round(cx + w / 2)), int(round(cy + 0.55 * h)))
    return Image.fromarray(img).convert("RGB").crop(box).resize(size, Image.LANCZOS)


def measure(race, variant):
    """(head frame, skull frame or None, radius a rigid helm is fitted to), half shoulder spans."""
    data = core.load_race(race, variant)
    f = data["frames"]
    half = float(f["torso"]["lx"])
    fit = core.head_fit({"slot": "head"}, data)
    return float(f["head"]["lx"]) / half, (float(f["skull"]["lx"]) / half if "skull" in f else None), float(fit["lx"]) / half


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--items", default=ITEMS)
    ap.add_argument("--races", default="")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--rows", type=int, default=18)
    ap.add_argument("--k", type=float)
    ap.add_argument("--floor", type=float)
    ap.add_argument("--table", action="store_true")
    ap.add_argument("--out", default="")
    a = ap.parse_args(argv)
    if a.k:
        core.HELM_HAIR = a.k
    if a.floor is not None:
        core.SKULL_MIN = a.floor
    items = a.items.split(",")
    out = a.out or os.path.join(HERE, "out", "items_td", "helm_fit_v3.jpg")
    races = [r for r, v in core.list_races() if v == a.variant]
    if a.races:
        races = [r for r in races if r in a.races.split(",")]
    skel = core.skeleton()
    print("K %.2f, floor %.2f half shoulder spans" % (core.HELM_HAIR, core.SKULL_MIN))
    print("%-22s %5s %5s %5s | %s" % ("race", "head", "skull", "fit", "  ".join("%s orig/skull/new" % i for i in items)))
    pages = [races[i:i + a.rows] for i in range(0, len(races), a.rows)]
    tw, th = TILE
    head = 30
    for n, rows in enumerate(pages):
        sheet = Image.new("RGB", (LABEL_W + 3 * len(items) * tw, head + len(rows) * th), (24, 26, 24))
        d = ImageDraw.Draw(sheet)
        for i, iid in enumerate(items):
            for b, (_, title, col) in enumerate(MODES):
                d.text((LABEL_W + (3 * i + b) * tw + 6, 9), "%s  %s" % (iid, title), fill=col)
        for j, race in enumerate(rows):
            y = head + j * th
            R, sk, fit = measure(race, a.variant)
            pin = "skull" in core.load_race(race, a.variant).get("pinned", [])
            d.text((6, y + 8), "%s\n\nhead frame %.2f\nskull %s%s\nhelm fit %.2f\n(x%.2f skull)\n\nhalf shoulder\nspans" % (
                race, R, "%.2f" % sk if sk else "= head", " PIN" if pin else "", fit, fit / (sk or R)), fill=(235, 235, 225))
            line = []
            for i, iid in enumerate(items):
                ws = []
                for b, (mode, _, _) in enumerate(MODES):
                    img, canvas, w = shot(race, a.variant, iid, mode, skel)
                    ws.append(w)
                    if not a.table:
                        x = LABEL_W + (3 * i + b) * tw
                        sheet.paste(tile(img, canvas, (tw - 2, th - 2)), (x, y))
                        d.text((x + 5, y + 4), "width %.2f" % w if w else "n/a", fill=(255, 235, 60))
                line.append("/".join("%.2f" % w if w else " n/a" for w in ws))
            print("%-22s %5.2f %5s %5.2f | %s" % (race, R, "%.2f" % sk if sk else "-", fit, "   ".join(line)))
        if not a.table:
            path = out if n == 0 else out.replace(".jpg", "_p%d.jpg" % (n + 1))
            os.makedirs(os.path.dirname(path), exist_ok=True)
            sheet.save(path, quality=90)
            print("wrote %s (%d rows)" % (os.path.relpath(path, core.ROOT), len(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
