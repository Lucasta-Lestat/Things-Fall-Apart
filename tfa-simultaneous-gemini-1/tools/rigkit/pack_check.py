"""Two whole-cast sanity checks on the default race packs, both numeric, both cheap (seconds).

    python -m tools.rigkit.pack_check            both checks; exit 1 on any FAIL
    python -m tools.rigkit.pack_check held       only the held-item proportion check
    python -m tools.rigkit.pack_check seam       only the head-seam check
    python -m tools.rigkit.pack_check --verbose  every row, not only the flagged ones

HELD (held-item proportion, 2026-12-08: "the axe looks enormous on that Naga"). A held item is
drawn at its authored size x held_scale (core.held_scale: body_size_mod), whatever the pack, so a
pack painted at the wrong world_scale holds weapons out of proportion. naga_male's pack had kept
the legacy rig's uncalibrated scale (races.json rig_scale.male 0.0594, the ProceduralCharacter
default) through every repaint: 0.42x every other adult, a 40 px handaxe on a body 19 px across
the shoulders. The measure:

    held = REF_ITEM total_length x held_scale / shoulders      (all in world px)
    shoulders = 2 x torso.lx x world_scale (install_plan.measures)

The cast runs 0.72 (orc) to 1.57 (elf); HEAD had naga_male at 2.09. FAIL above HELD_MAX.

SEAM (head label on the shoulder, 2026-12-08: "part of the dwarf's shoulder is being read as part
of his head"). The Head layer draws at z 20 over every torso garment, so painted shoulder skin
that the head label took shows as a bare patch in the clothes beside the ear. dwarf_male and
dwarf_female (installed with "hair": "guide") had it; fixed by their labels_fix.png. The colour of
the skin cannot tell shoulder from face (the diagnosis: ruddy skin, ginger hair), but the paint
can: where a head label borders the trunk or an upper arm through UNBROKEN paint (no contour, no
colour step: neighbouring Lab distance < SEAM_DE, lightness > SEAM_L) the label boundary cuts
through one painted surface. The measure grows the head-label pixels reached that way from such
a seam, through unbroken paint, beside the head only (|x - head.o.x| > SEAM_SIDE x head radius,
which keeps the face, snout and beard out), and divides by the head frame's area:

    seam = grown px / (pi x head.lx ** 2)

HEAD had dwarf_male 0.127 and dwarf_female 0.043; the rest of the cast is at most 0.028 apart
from the reviewed KNOWN rows. FAIL above SEAM_MAX.

KNOWN rows are reviewed findings: listed with the value recorded, a row must stay within the band
of it (so it cannot drift unnoticed), and is reported as "known". One that comes under the limit
is a FAIL that asks for the row to be taken out.
"""
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import core
from .derive import PALETTE
from .install_plan import measures

REF_ITEM = "handaxe"
HELD_MAX = 1.6
# goluna_male: the same legacy-size case as naga_male (races.json rig_scale.male 0.0679, span
# 67.7 world px against goluna_female's 138), left for the user's decision (2026-12-08)
HELD_KNOWN = {"goluna_male": 1.89}
HELD_BAND = 0.05

SEAM_DE = 6.0
SEAM_L = 90.0          # OpenCV 8-bit Lab lightness (0..255): darker is a contour
SEAM_SIDE = 0.9
SEAM_MAX = 0.035
# reviewed 2026-12-08 on label overlays and dressed close-ups (leather_armor, peasants_stained_shirt):
#   goatmen_male   the ear lobes: furred like the collar they lie on, so no contour; they are head
#   orc_female     the shoulder tops either side of the mane: the same kind of label, but mostly
#                  hidden by the mane; dressed, only a few green specks show above the neck line
#                  (a candidate for a labels_fix like the dwarves', not done)
#   goluna_male    feathered cheeks running into the feathered shoulders
SEAM_KNOWN = {"goatmen_male": 0.117, "orc_female": 0.100, "goluna_male": 0.050}
SEAM_BAND = 0.01


def default_packs():
    return [r for r, v in core.list_races() if v == "default"]


def held_ratio(race, variant="default", item=REF_ITEM):
    data = core.load_race(race, variant)
    frames = data["frames"]
    if "hand_r" not in frames or "torso" not in frames:
        return None
    ws = float(data["world_scale"])
    shoulders = measures(frames)["shoulders"] * ws
    it = core.load_item(item)
    length = float(it["total_length"]) * core.held_scale(data)
    return length / shoulders


def seam_mask(folder):
    """The grown head-label pixels (bool, pack canvas) and the head radius (pack px)."""
    body = np.array(Image.open(os.path.join(folder, "body.png")).convert("RGBA"))
    lab = np.array(Image.open(os.path.join(folder, "labels.png")).convert("RGB"))
    rj = core.load_json(os.path.join(folder, "race.json"))
    hf = rj["frames"]["head"]
    hx, hy = hf["o"]
    hr = float(hf["lx"])
    H, W = lab.shape[:2]
    # work on the head's neighbourhood only
    x0, x1 = max(0, int(hx - 3 * hr)), min(W, int(hx + 3 * hr) + 1)
    y0, y1 = max(0, int(hy - 3 * hr)), min(H, int(hy + 3 * hr) + 1)
    body, lab = body[y0:y1, x0:x1], lab[y0:y1, x0:x1]

    def eq(c):
        return (lab == np.array(c)).all(axis=2)

    head = eq(PALETTE["hair"]) | eq(PALETTE["face"])
    tgt = eq(PALETTE["body"]) | eq(PALETTE["upperarm_l"]) | eq(PALETTE["upperarm_r"])
    L = cv2.GaussianBlur(cv2.cvtColor(body[:, :, :3], cv2.COLOR_RGB2LAB).astype(np.float32), (3, 3), 0)
    ok = (body[:, :, 3] >= 128) & (L[:, :, 0] > SEAM_L)
    xx = np.arange(x0, x1)[None, :].repeat(y1 - y0, 0)
    side = np.abs(xx - hx) > SEAM_SIDE * hr

    def shift(a, dy, dx):
        return np.roll(np.roll(a, dy, 0), dx, 1)

    links = []      # (dy, dx, smooth[p] = p and p+(dy,dx) are one unbroken surface)
    for dy, dx in ((0, 1), (1, 0)):
        links.append((dy, dx, np.linalg.norm(L - shift(L, -dy, -dx), axis=2) < SEAM_DE))
    seed = np.zeros(ok.shape, bool)
    for dy, dx, sm in links:
        okn = shift(ok, -dy, -dx)
        seed |= head & shift(tgt, -dy, -dx) & sm & ok & okn                  # head p, trunk p+d
        seed |= shift(tgt & shift(head, -dy, -dx) & sm & ok & okn, dy, dx)   # trunk p, head p+d
    allowed = head & ok & side
    reg = seed & allowed
    while True:
        g = reg.copy()
        for dy, dx, sm in links:
            g |= shift(reg & sm, dy, dx) & allowed
            g |= shift(reg, -dy, -dx) & sm & allowed
        if (g == reg).all():
            break
        reg = g
    full = np.zeros((H, W), bool)
    full[y0:y1, x0:x1] = reg
    return full, hr


def seam_ratio(race, variant="default"):
    folder = core.race_dir(race, variant)
    if not os.path.exists(os.path.join(folder, "labels.png")):
        return None
    rj = core.load_json(os.path.join(folder, "race.json"))
    if "head" not in rj.get("frames", {}):
        return None
    m, hr = seam_mask(folder)
    return float(m.sum()) / (np.pi * hr * hr)


def judge(value, limit, known, band):
    if value is None:
        return "n/a", False
    if known is not None:
        if value <= limit:
            return "FAIL (known %.3f is under the limit now: take the row out)" % known, True
        if abs(value - known) > band:
            return "FAIL (known %.3f drifted to %.3f)" % (known, value), True
        return "known", False
    return ("FAIL" if value > limit else "ok"), value > limit


def run(which=("held", "seam"), verbose=False, out=sys.stdout):
    failures = 0
    packs = default_packs()
    if "held" in which:
        out.write("=== held-item proportion: %s total_length x held_scale / shoulders (FAIL > %.2f) ===\n"
                  % (REF_ITEM, HELD_MAX))
        rows = [(r, held_ratio(r)) for r in packs]
        for r, v in sorted(rows, key=lambda x: -(x[1] or 0)):
            verdict, bad = judge(v, HELD_MAX, HELD_KNOWN.get(r), HELD_BAND)
            failures += bad
            if verbose or verdict != "ok":
                out.write("  %-22s %s  %s\n" % (r, "  -  " if v is None else "%.3f" % v, verdict))
        out.write("  %d packs, max %.3f\n" % (len(rows), max(v for _, v in rows if v is not None)))
    if "seam" in which:
        out.write("=== head seam beside the head: unbroken paint the head label took / head area (FAIL > %.3f) ===\n"
                  % SEAM_MAX)
        rows = [(r, seam_ratio(r)) for r in packs]
        for r, v in sorted(rows, key=lambda x: -(x[1] or 0)):
            verdict, bad = judge(v, SEAM_MAX, SEAM_KNOWN.get(r), SEAM_BAND)
            failures += bad
            if verbose or verdict != "ok":
                out.write("  %-22s %s  %s\n" % (r, "  -  " if v is None else "%.3f" % v, verdict))
        out.write("  %d packs\n" % len(rows))
    out.write("pack_check: %d failure(s)\n" % failures)
    return failures


def main(argv=None):
    args = list(argv if argv is not None else sys.argv[1:])
    verbose = "--verbose" in args
    which = tuple(a for a in args if a in ("held", "seam")) or ("held", "seam")
    return 1 if run(which, verbose) else 0


if __name__ == "__main__":
    sys.exit(main())
