"""Four whole-cast sanity checks on the default race packs, all cheap (seconds).

    python -m tools.rigkit.pack_check            every check; exit 1 on any FAIL
    python -m tools.rigkit.pack_check held       only the held-item proportion check
    python -m tools.rigkit.pack_check seam       only the head-seam check
    python -m tools.rigkit.pack_check fix        only the stored-label-fix check
    python -m tools.rigkit.pack_check paint      only the stored-paint check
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
which keeps the face, snout and beard out) and through paint nearer the pack's skin than its hair
(skin_side: a soft lock tip on the shoulder is not a seam), and divides by the head frame's area:

    seam = grown px / (pi x head.lx ** 2)

HEAD had dwarf_male 0.127 and dwarf_female 0.043 (0.115 and 0.043 with skin_side); the rest of
the cast is at most 0.028 apart from the reviewed KNOWN rows. FAIL above SEAM_MAX. skin_side
(2026-12-09) also lowered other packs' readings, so they have more margin than before: halfling_female
0.021 -> 0.000, half_elf_female 0.003 -> 0.000, elf 0.009 -> 0.005, quadrelf_male 0.008 -> 0.006,
gnome_male 0.022 -> 0.021. Not caught by the seam measure (both are guarded by FIX below instead):
  - orc_female before her labels_fix.png: 307 px of shoulder skin between the mane's lock tips and
    along its rim, too small to register (0.100 under the old measure, which was her lock tips, not
    the fault; 0.001 with skin_side);
  - half_orc_female before hers: skin the FACE label took below the ears, inboard of SEAM_SIDE
    (0.020; a smaller SEAM_SIDE does not separate it from snouts and cheeks).

FIX (stored label fixes still applied, 2026-12-09). A pack's labels_fix.png holds the reviewed
corrections to its label map (install_plan.label_patch). Every opaque fix pixel (fix alpha >= 128)
on painted body (body.png alpha >= 128, the mask install_plan applies the fix under) must have that
label in labels.png. FAIL on any pixel that does not: a re-install, a labels.png edit or a repaint
dropped a reviewed fix. This is what guards the dwarves, orc_female and half_orc_female.

PAINT (stored paint still applied, and on the right layer, 2026-12-11). A pack's under_fill.png and
over_patch.png (build_race.stored_paint; naga_male: the tail behind the arms and the coil's loop
opening) are source files that build_race lays into the pack's overlays. Two rows per pack:
  under  every opaque under_fill pixel (alpha >= 128) is opaque in trunk.png, and where the fill is
         solid and nothing lies over it (no over_patch near, not a trunk-labelled pixel) trunk.png
         has the fill's colour.
  patch  every opaque over_patch pixel is opaque in trunk.png, with the patch's colour where the
         patch is solid, and over.png is EMPTY in the patch's whole footprint: the patch belongs
         under the shoulder band (z 5), and left in over.png (z 10) it covers a lifted arm's armpit.
FAIL on any pixel: a rebuild ignored the files, or someone composited the patch into over.png again.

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
from .build_race import OVER_PATCH, OVER_PATCH_RING, UNDER_FILL
from .install_plan import LABEL_FIX, measures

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
SKIN_SIDE_MIN = 50   # px of hair and of trunk label (in the head's neighbourhood) for skin_side to apply
# reviewed 2026-12-08 on label overlays and dressed close-ups (leather_armor, peasants_stained_shirt):
#   goatmen_male   the ear lobes: furred like the collar they lie on, so no contour; they are head
#   goluna_male    feathered cheeks running into the feathered shoulders
# (orc_female was a row, 0.100, until 2026-12-09: the growth ran up her mane's lock tips; skin_side
# keeps it out and her real fault, shoulder skin between the lock tips, is fixed by labels_fix.png)
SEAM_KNOWN = {"goatmen_male": 0.117, "goluna_male": 0.050}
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


def skin_side(body, lab):
    """Pixels whose paint is nearer the pack's skin (median of the trunk label) than its hair
    (median of the hair label), in Lab; all True when the pack has no hair label to speak of.
    Keeps the seam's growth out of hair: a soft-edged lock tip lying on the shoulder blends into
    the skin in small steps, and the growth then ran up the lock into the mane (orc_female read
    0.100 on her lock tips, 2026-12-09). The dwarves' mislabelled shoulder skin is skin, so it
    stays in (ginger hair on ruddy skin: HEAD~ dwarf_male 0.127 -> 0.115, dwarf_female 0.043)."""
    alpha = body[:, :, 3] >= 128
    hair = (lab == np.array(PALETTE["hair"])).all(axis=2) & alpha
    skin = (lab == np.array(PALETTE["body"])).all(axis=2) & alpha
    if hair.sum() < SKIN_SIDE_MIN or skin.sum() < SKIN_SIDE_MIN:
        return np.ones(alpha.shape, bool)
    L = cv2.cvtColor(body[:, :, :3], cv2.COLOR_RGB2LAB).astype(np.float32)
    hs, ss = np.median(L[hair], axis=0), np.median(L[skin], axis=0)
    return np.linalg.norm(L - ss, axis=2) < np.linalg.norm(L - hs, axis=2)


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
    allowed = head & ok & side & skin_side(body, lab)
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


def label_fix_mismatch(race, variant="default"):
    """(fix px applied to painted body, px where labels.png disagrees with the fix), or None when
    the pack has no labels_fix.png."""
    folder = core.race_dir(race, variant)
    path = os.path.join(folder, LABEL_FIX)
    if not os.path.exists(path):
        return None
    fix = np.array(Image.open(path).convert("RGBA"))
    lab = np.array(Image.open(os.path.join(folder, "labels.png")).convert("RGB"))
    body = np.array(Image.open(os.path.join(folder, "body.png")).convert("RGBA"))
    if fix.shape[:2] != lab.shape[:2] or body.shape[:2] != lab.shape[:2]:
        return (int((fix[:, :, 3] >= 128).sum()), -1)       # canvas changed: the fix cannot apply
    sel = (fix[:, :, 3] >= 128) & (body[:, :, 3] >= 128)
    bad = sel & (lab != fix[:, :, :3]).any(axis=2)
    return int(sel.sum()), int(bad.sum())


PAINT_TOL = 2          # 8-bit colour steps a stored-paint pixel may differ by in the overlay


def _overlay_full(folder, rj, name, shape):
    """A pack overlay on the pack's canvas (RGBA uint8; all zero when the pack has none)."""
    full = np.zeros(shape + (4,), np.uint8)
    ov = rj.get("overlays", {}).get(name)
    if ov is None:
        return full
    im = np.array(Image.open(os.path.join(folder, ov["file"])).convert("RGBA"))
    x, y = ov["offset"]
    full[y:y + im.shape[0], x:x + im.shape[1]] = im
    return full


def stored_paint_mismatch(race, variant="default"):
    """{"under": (px, bad), "patch": (px, bad)} for the stored-paint files the pack has (PAINT in the
    module text); bad = -1 when the file is not on the pack's canvas. {} when it has neither."""
    folder = core.race_dir(race, variant)
    paths = {k: os.path.join(folder, f) for k, f in (("under", UNDER_FILL), ("patch", OVER_PATCH))}
    if not any(os.path.exists(p) for p in paths.values()):
        return {}
    rj = core.load_json(os.path.join(folder, "race.json"))
    lab = np.array(Image.open(os.path.join(folder, "labels.png")).convert("RGB"))
    shape = lab.shape[:2]
    src = {k: np.array(Image.open(p).convert("RGBA")) if os.path.exists(p) else None for k, p in paths.items()}
    out = {}
    for k, px in src.items():
        if px is not None and px.shape[:2] != shape:
            out[k] = (int((px[:, :, 3] >= 128).sum()), -1)
            src[k] = None
    trunk = _overlay_full(folder, rj, "trunk", shape)
    over = _overlay_full(folder, rj, "over", shape)

    def off(px):        # colour differs from trunk.png by more than PAINT_TOL
        return (np.abs(trunk[:, :, :3].astype(np.int32) - px[:, :, :3].astype(np.int32)) > PAINT_TOL).any(axis=2)

    patch = src["patch"]
    near_patch = np.zeros(shape, bool)
    if patch is not None:
        k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * OVER_PATCH_RING + 1, 2 * OVER_PATCH_RING + 1))
        near_patch = cv2.dilate((patch[:, :, 3] > 0).astype(np.uint8), k) > 0
    trunk_lab = (lab == np.array(PALETTE["body"])).all(axis=2)
    if src["under"] is not None:
        fill = src["under"]
        sel = fill[:, :, 3] >= 128
        bad = sel & (trunk[:, :, 3] < 128)
        bad |= (fill[:, :, 3] == 255) & ~near_patch & ~trunk_lab & ((trunk[:, :, 3] < 255) | off(fill))
        out["under"] = (int(sel.sum()), int(bad.sum()))
    if patch is not None:
        sel = patch[:, :, 3] >= 128
        bad = sel & (trunk[:, :, 3] < 128)
        bad |= (patch[:, :, 3] == 255) & ~trunk_lab & ((trunk[:, :, 3] < 255) | off(patch))
        bad |= (patch[:, :, 3] > 0) & (over[:, :, 3] > 0)
        out["patch"] = (int(sel.sum()), int(bad.sum()))
    return out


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


def run(which=("held", "seam", "fix", "paint"), verbose=False, out=sys.stdout):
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
    if "fix" in which:
        out.write("=== stored label fixes: labels_fix.png pixels on painted body that labels.png does not carry ===\n")
        n = 0
        for r in packs:
            m = label_fix_mismatch(r)
            if m is None:
                continue
            n += 1
            px, bad = m
            if bad < 0:
                verdict = "FAIL (%s is not on the pack's canvas: redo the fix)" % LABEL_FIX
            elif bad:
                verdict = "FAIL (%d of %d fix px not in labels.png: the fix was dropped)" % (bad, px)
            else:
                verdict = "ok"
            failures += verdict != "ok"
            if verbose or verdict != "ok":
                out.write("  %-22s %6d px  %s\n" % (r, px, verdict))
        out.write("  %d packs with a fix\n" % n)
    if "paint" in which:
        out.write("=== stored paint: %s in trunk.png; %s in trunk.png and out of over.png ===\n" % (UNDER_FILL, OVER_PATCH))
        n = 0
        for r in packs:
            m = stored_paint_mismatch(r)
            n += bool(m)
            for row, fname in (("under", UNDER_FILL), ("patch", OVER_PATCH)):
                if row not in m:
                    continue
                px, bad = m[row]
                if bad < 0:
                    verdict = "FAIL (%s is not on the pack's canvas: redo it)" % fname
                elif bad:
                    verdict = "FAIL (%d px of %s not applied as built by build_race: rebuild the pack)" % (bad, fname)
                else:
                    verdict = "ok"
                failures += verdict != "ok"
                if verbose or verdict != "ok":
                    out.write("  %-22s %-6s %6d px  %s\n" % (r, row, px, verdict))
        out.write("  %d packs with stored paint\n" % n)
    out.write("pack_check: %d failure(s)\n" % failures)
    return failures


def main(argv=None):
    args = list(argv if argv is not None else sys.argv[1:])
    verbose = "--verbose" in args
    which = tuple(a for a in args if a in ("held", "seam", "fix", "paint")) or ("held", "seam", "fix", "paint")
    return 1 if run(which, verbose) else 0


if __name__ == "__main__":
    sys.exit(main())
