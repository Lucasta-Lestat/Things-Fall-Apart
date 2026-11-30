"""Review sheets for held weapons (docs/rigging_rewrite.md 3.6, "Hold angle").

    python -m tools.rigkit.weapons_sheet angles [--angles 45,60,75,90]
        out/hands/weapons_angle_sheet.jpg: every race x weapon, each candidate hold angle,
        bare / leather_glove / plate_gauntlet side by side.
    python -m tools.rigkit.weapons_sheet after
        out/hands/weapons_after.jpg: before (the hold along the forearm, tail under the body)
        against after (the default hold angles in skeleton.json), same cases.
    python -m tools.rigkit.weapons_sheet scaled
        out/hands/weapons_scaled.jpg: before (every race holds the same world size) against
        after (held items scaled by the race's races.json body_size_mod, docs 3.6 "Weapon
        scale"), bare and plate_gauntlet.

Each cell is the right arm at SHEET_PPW sheet px per world px, with the same arm at game size
(1 px per world px) in a corner the weapon leaves free. "Before" is rebuilt by switching the new hold off
(the race's grip frame used as-is, the tail drawn at z -1), so it is exactly the old render.
"""
import argparse
import contextlib
import os
import sys

import cv2
import numpy as np
from PIL import Image, ImageDraw

from . import core
from .render import compose

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out", "hands")
BG = (86, 92, 84)
RACES = [("orc", "default"), ("human_female", "default"), ("goblin_male", "default"),
         ("dwarf_male", "default"), ("grimalkin_male", "default")]
WEAPONS = ["longsword", "dagger", "spear"]
GLOVES = [None, "leather_glove", "plate_gauntlet"]
SHEET_PPW = 2.6
VIEW = (-30.0, 66.0, -34.0, 72.0)     # world px around the hold centre: x from, x to, y from, y to


@contextlib.contextmanager
def old_hold():
    """The hold before 2026-11-28: the item along the forearm on the race's grip frame,
    its tail at z -1 (under the whole body)."""
    keep = core.hold_frame
    core.hold_frame = lambda item, skel, race, side, angle=None: dict(race["frames"]["grip_" + side])
    try:
        yield
    finally:
        core.hold_frame = keep


@contextlib.contextmanager
def unscaled():
    """Held items at their authored world size on every race (before 2026-11-29)."""
    keep = core.held_scale
    core.held_scale = lambda race: 1.0
    try:
        yield
    finally:
        core.held_scale = keep


SCALED_RACES = [("orc", "default"), ("human", "default"), ("goblin_male", "default"), ("gnome_female", "default"),
                ("halfling_male", "default"), ("dwarf_male", "default"), ("grimalkin_male", "default")]
SCALED_GLOVES = [None, "plate_gauntlet"]


def _skel(old):
    skel = core.skeleton()
    if old:
        for s in core.HELD_SLOTS:
            skel["slots"][s]["tail_z"] = -1
    return skel


def render_arm(race, variant, weapon, glove, angle=None, old=False, ppw=SHEET_PPW):
    """(sheet view, game-size view) of the right arm holding `weapon`."""
    skel = _skel(old)
    if angle is not None:
        for style in list(skel["hands"]["hold"]["angles"]):
            skel["hands"]["hold"]["angles"][style] = float(angle)
    items = [weapon] + ([glove] if glove else [])
    if old:
        with old_hold():
            img, _, canvas = compose(race, items, variant, skel, background=BG)
    else:
        img, _, canvas = compose(race, items, variant, skel, background=BG)
    c = core.hold_centre(skel, canvas.data, "r") + canvas.pad
    ws = float(canvas.data["world_scale"])
    out = []
    for k in (ppw, 1.0):
        x0, x1, y0, y1 = VIEW
        w, h = int((x1 - x0) * k), int((y1 - y0) * k)
        s = k * ws                                         # sheet px per pack px
        m = np.float32([[s, 0, -(c[0] + x0 / ws) * s], [0, s, -(c[1] + y0 / ws) * s]])
        out.append(cv2.warpAffine(img[:, :, :3], m, (w, h), flags=cv2.INTER_AREA if s < 1 else cv2.INTER_CUBIC,
                                  borderValue=BG))
    big, game = out
    big = big.copy()
    gh, gw = game.shape[:2]
    H, W = big.shape[:2]
    if old:                                               # the old hold points east: inset bottom-left
        big[H - 2 - gh:H - 2, 2:2 + gw] = game
        cv2.rectangle(big, (1, H - 3 - gh), (gw + 2, H - 2), (40, 40, 40), 1)
    else:                                                 # tip goes south, butt north-west: inset top-right
        big[2:2 + gh, W - 2 - gw:W - 2] = game
        cv2.rectangle(big, (W - 3 - gw, 1), (W - 2, gh + 2), (40, 40, 40), 1)
    return big


def _sheet(rows, cols, cell, path, title):
    """rows: [(label lines, [image per col])]; cols: [header]."""
    lw, head = 170, 40
    w, h = cell
    sheet = Image.new("RGB", (lw + len(cols) * w, head + len(rows) * h), (28, 30, 28))
    dr = ImageDraw.Draw(sheet)
    dr.text((6, 6), title, fill=(240, 240, 220))
    for j, c in enumerate(cols):
        dr.text((lw + j * w + 6, 24), c, fill=(240, 240, 220))
    for i, (labels, imgs) in enumerate(rows):
        y = head + i * h
        for n, t in enumerate(labels):
            dr.text((6, y + 6 + 16 * n), t, fill=(230, 230, 220) if n < 2 else (170, 170, 160))
        for j, im in enumerate(imgs):
            sheet.paste(Image.fromarray(im), (lw + j * w, y))
            dr.rectangle([lw + j * w, y, lw + (j + 1) * w - 1, y + h - 1], outline=(20, 20, 20))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sheet.save(path, quality=88)
    print("wrote", path, sheet.size)
    return path


def angles_sheet(angles, races=RACES, path=None):
    cols, rows = [], []
    for a in angles:
        for g in GLOVES:
            cols.append("%d deg  %s" % (a, g or "bare"))
    for race, variant in races:
        for wpn in WEAPONS:
            imgs = [render_arm(race, variant, wpn, g, a) for a in angles for g in GLOVES]
            rows.append((["%s/%s" % (race, variant), wpn], imgs))
    cell = (imgs[0].shape[1], imgs[0].shape[0])
    return _sheet(rows, cols, cell, path or os.path.join(OUT, "weapons_angle_sheet.jpg"),
                  "held weapons: candidate hold angles (degrees from the forearm toward the front); "
                  "inset = game size")


def after_sheet(races=RACES, path=None):
    skel = core.skeleton()
    cols = ["before  %s" % (g or "bare") for g in GLOVES] + ["after  %s" % (g or "bare") for g in GLOVES]
    rows = []
    for race, variant in races:
        for wpn in WEAPONS:
            item = core.load_item(wpn)
            imgs = [render_arm(race, variant, wpn, g, old=True) for g in GLOVES]
            imgs += [render_arm(race, variant, wpn, g) for g in GLOVES]
            rows.append((["%s/%s" % (race, variant), wpn,
                          "%s, %g deg" % (core.hold_style(item), core.hold_angle(item, skel))], imgs))
    cell = (imgs[0].shape[1], imgs[0].shape[0])
    return _sheet(rows, cols, cell, path or os.path.join(OUT, "weapons_after.jpg"),
                  "held weapons: before (along the forearm, tail under the body) vs after (default hold "
                  "angles); inset = game size")


def scaled_sheet(races=SCALED_RACES, path=None):
    cols = ["before  %s" % (g or "bare") for g in SCALED_GLOVES] + ["after  %s" % (g or "bare") for g in SCALED_GLOVES]
    human = core.load_race("human")
    human_fist = 2.0 * float(human["frames"]["palm_r"]["ly"]) * float(human["world_scale"])
    rows = []
    for race, variant in races:
        data = core.load_race(race, variant)
        sc = core.held_scale(data)
        fist = 2.0 * float(data["frames"]["palm_r"]["ly"]) * float(data["world_scale"])
        for wpn in WEAPONS:
            with unscaled():
                imgs = [render_arm(race, variant, wpn, g) for g in SCALED_GLOVES]
            imgs += [render_arm(race, variant, wpn, g) for g in SCALED_GLOVES]
            rows.append((["%s/%s" % (race, variant), wpn,
                          "body_size_mod %.2f" % sc,
                          "fist %.1f px = %.2f x human" % (fist, fist / human_fist)], imgs))
    cell = (imgs[0].shape[1], imgs[0].shape[0])
    return _sheet(rows, cols, cell, path or os.path.join(OUT, "weapons_scaled.jpg"),
                  "held weapons: before (one world size) vs after (x races.json body_size_mod, as the game's "
                  "weapon holder and melee reach); inset = game size")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("cmd", choices=["angles", "after", "scaled"])
    ap.add_argument("--angles", default="45,60,75,90")
    ap.add_argument("--races", default="")
    a = ap.parse_args(argv)
    races = [tuple(r.split("/")) if "/" in r else (r, "default") for r in a.races.split(",")] if a.races else RACES
    if a.cmd == "angles":
        angles_sheet([float(x) for x in a.angles.split(",")], races)
    elif a.cmd == "scaled":
        scaled_sheet(races if a.races else SCALED_RACES)
    else:
        after_sheet(races)
    return 0


if __name__ == "__main__":
    sys.exit(main())
