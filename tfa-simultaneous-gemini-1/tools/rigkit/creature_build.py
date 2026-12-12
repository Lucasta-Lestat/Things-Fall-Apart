"""Creature pack builder (docs/design/rig2_creatures.md 3): keys a top-down painting on its
flat ground, labels it by bone, measures the frames, bakes the mesh and writes the pack.

    python -m tools.rigkit.creature_build wolf [--variant default] [--sheet-only]

Reads Rigs/creatures/<id>/<variant>/build.json (the only hand-edited file; stored paint
sources live in paint/) and writes creature.json, body.png, labels.png, mesh.json beside it,
plus the review sheet tools/rigkit/out/creatures/<id>/build.png. A cut or a leg given as
"auto" is measured and printed so it can be pinned. No art model is called.

With a `layers` block the pack is LAYERED: one PNG per tier (legs.png, trunk.png, tail.png,
jaw.png, head.png; creature_art.build_layers), a version 2 mesh, and the optional jaw bone
gets its frame from `layers.jaw.frame`. With a `corpse` block the painted corpse is keyed,
placed by its pinned similarity and written as corpse.png. Without either key the build is
the single sheet of M1a.
"""
import argparse
import hashlib
import math
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import core
from . import creature_art as ca
from . import tree_pose as tp
from . import tree_skin as ts

OUT = os.path.join(core.ROOT, "tools", "rigkit", "out", "creatures")
RING = 40
GROUND_STD_MAX = 4.0
GROUND_NEAR = 10
LEAK_MIN = 0.80
STRAY_PX = 200
POCKET_PX = 120
LEG_MIN_PX = 400
TRIM_SOFT = 35           # trim_ink also takes the ink line's soft shoulder (this much lighter than ink_lum)
PALETTE = ((0, 0, 0), (255, 255, 255), (230, 60, 60), (60, 120, 230), (240, 200, 40), (70, 200, 90),
           (240, 130, 30), (200, 90, 220), (120, 60, 180), (40, 200, 200), (250, 120, 170), (150, 220, 60),
           (160, 110, 60))


class BuildError(Exception):
    pass


# ----------------------------------------------------------------------------- keying

def _fill(mask):
    m = mask.astype(np.uint8)
    ff = cv2.copyMakeBorder(1 - m, 1, 1, 1, 1, cv2.BORDER_CONSTANT, value=1)
    cv2.floodFill(ff, np.zeros((ff.shape[0] + 2, ff.shape[1] + 2), np.uint8), (0, 0), 2)
    return ff[1:-1, 1:-1] != 2


def _components(mask, conn=8):
    n, lab, st, _ = cv2.connectedComponentsWithStats(mask.astype(np.uint8), conn)
    return n - 1, lab, st


def _largest(mask):
    n, lab, st = _components(mask)
    if n < 1:
        return mask.astype(bool)
    return lab == 1 + int(np.argmax(st[1:, 4]))


def _ellipse(r):
    return cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))


def key_image(rgb, key):
    """Ink-fill key. Returns a dict of masks and stats; raises BuildError on a leak."""
    a = rgb.astype(np.int32)
    h, w = a.shape[:2]
    ring = np.ones((h, w), bool)
    ring[RING:-RING, RING:-RING] = False
    ground = np.median(a[ring], axis=0)
    std = float(a[ring].std(axis=0).max())
    if std > GROUND_STD_MAX:
        raise BuildError("ground is not flat: border std %.2f > %.1f" % (std, GROUND_STD_MAX))
    lum = a.mean(axis=2)
    ink_lum = float(key.get("ink_lum", 75))
    close = int(key.get("ink_close", 5))
    ink = cv2.morphologyEx((lum < ink_lum).astype(np.uint8), cv2.MORPH_CLOSE,
                           cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (close, close))) > 0
    filled = _fill(ink)
    n, _, st = _components(filled)
    big = int((st[1:, 4] > STRAY_PX).sum()) if n else 0
    sil = _largest(filled)
    d = np.abs(a - ground).max(axis=2)
    near = (d < GROUND_NEAR).astype(np.uint8)
    _, lab = cv2.connectedComponents(near, connectivity=4)
    edge = set(lab[0, :]) | set(lab[-1, :]) | set(lab[:, 0]) | set(lab[:, -1])
    edge.discard(0)
    loose = _fill(_largest(~(np.isin(lab, sorted(edge)) & (near > 0))))
    ratio = float(sil.sum()) / max(float(loose.sum()), 1.0)
    if not (LEAK_MIN <= ratio <= 1.0) or big != 1:
        raise BuildError("key leak guard: silhouette/loose %.3f (want %.2f..1.0), %d components over %d px"
                         % (ratio, LEAK_MIN, big, STRAY_PX))
    # pockets: enclosed ground-like regions, numbered; opaque unless pinned "clear"
    inner = cv2.erode(sil.astype(np.uint8), _ellipse(3)) > 0
    pn, plab, pst = _components((d < GROUND_NEAR) & inner, 4)
    pockets = []
    for i in range(1, pn + 1):
        if pst[i, 4] >= POCKET_PX:
            pockets.append({"n": len(pockets) + 1, "px": int(pst[i, 4]),
                            "at": [int(pst[i, 0] + pst[i, 2] // 2), int(pst[i, 1] + pst[i, 3] // 2)], "mask": plab == i})
    cleared = 0
    for p in pockets:
        if key.get("pockets", {}).get(str(p["n"])) == "clear":
            sil = sil & ~p["mask"]
            cleared += int(p["px"])
    er = cv2.erode(sil.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
    rim = sil & ~er
    return {"ground": [int(round(float(v))) for v in ground], "ground_std": std, "lum": lum, "ink": ink, "sil": sil,
            "loose": loose, "shadow": loose & ~sil, "ratio": ratio, "components": big, "pockets": pockets,
            "cleared_px": cleared, "rim_ink": float(ink[rim].mean()) if rim.any() else 0.0}


def keyed_rgba(rgb, k, ink_lum):
    """RGBA of the keyed painting: alpha = blurred silhouette; the 2 px rim's non-ink pixels
    take the mean colour of the ink within 3 px (kills the grey antialias and shadow halo)."""
    sil = k["sil"]
    alpha = cv2.GaussianBlur(sil.astype(np.float32), (0, 0), 0.8)
    out = rgb.astype(np.float32).copy()
    band = (cv2.dilate(sil.astype(np.uint8), _ellipse(2)) > 0) & ~(cv2.erode(sil.astype(np.uint8), _ellipse(2)) > 0)
    pale = band & (k["lum"] >= ink_lum)
    inkf = (k["ink"] & (k["lum"] < ink_lum) & sil).astype(np.float32)
    done = np.zeros(sil.shape, bool)
    for r in (3, 6, 10):
        ker = _ellipse(r).astype(np.float32)
        cnt = cv2.filter2D(inkf, -1, ker, borderType=cv2.BORDER_CONSTANT)
        acc = cv2.filter2D(rgb.astype(np.float32) * inkf[:, :, None], -1, ker, borderType=cv2.BORDER_CONSTANT)
        m = pale & ~done & (cnt > 0.5)
        out[m] = acc[m] / cnt[m][:, None]
        done |= m
    rgba = np.dstack([np.clip(np.round(out), 0, 255), np.clip(np.round(alpha * 255.0), 0, 255)]).astype(np.uint8)
    rgba[rgba[:, :, 3] == 0] = 0
    return rgba


# ----------------------------------------------------------------------------- labels

def row_spans(sil):
    """Per row: (first x, last x) or (-1, -1)."""
    h = sil.shape[0]
    out = np.full((h, 2), -1, np.int32)
    for y in range(h):
        xs = np.nonzero(sil[y])[0]
        if len(xs):
            out[y] = (xs[0], xs[-1])
    return out


def auto_cuts(sil):
    """Guesses for tail_mid, tail_base, waist (neck has no reliable valley: a rough share)."""
    spans = row_spans(sil)
    ys = np.nonzero(spans[:, 0] >= 0)[0]
    top, bot = int(ys[0]), int(ys[-1])
    width = np.where(spans[:, 0] >= 0, spans[:, 1] - spans[:, 0] + 1, 0).astype(np.float32)
    sm = cv2.GaussianBlur(width.reshape(-1, 1), (0, 0), 6).reshape(-1)
    wmax = float(sm.max())
    base = top
    for y in range(top, bot):
        if sm[y] > 0.60 * wmax:
            base = y - 10
            break
    neck = int(round(bot - 0.25 * (bot - top)))
    lo = int(base + 0.30 * (neck - base))
    hi = int(base + 0.70 * (neck - base))
    waist = lo + int(np.argmin(sm[lo:hi + 1]))
    return {"tail_mid": int(round((top + base) / 2.0)), "tail_base": int(base), "waist": int(waist), "neck": neck}


def auto_legs(sil, cuts):
    """Leg boxes guessed from what an opening by 0.8 x trunk half-width leaves at the sides. A rough
    first guess (it finds paws that stick out, not a leg hidden under the body): pin from the sheet."""
    spans = row_spans(sil)
    rows = spans[cuts["tail_base"]:cuts["neck"]]
    rows = rows[rows[:, 0] >= 0]
    half = float((rows[:, 1] - rows[:, 0] + 1).mean()) / 2.0
    mid = float((rows[:, 0] + rows[:, 1]).mean()) / 2.0
    core_ = cv2.morphologyEx(sil.astype(np.uint8), cv2.MORPH_OPEN, _ellipse(int(0.8 * half))) > 0
    n, lab, st = _components(sil & ~core_)
    best = {}
    for i in range(1, n + 1):
        if not (150 <= st[i, 4] <= 9000):
            continue
        cx = st[i, 0] + st[i, 2] / 2.0
        cy = st[i, 1] + st[i, 3] / 2.0
        if cy < cuts["tail_base"] or abs(cx - mid) < 0.45 * half:   # the tail, or a snout / ear on the midline
            continue
        name = "leg_%s%s" % ("r" if cy < cuts["waist"] else "f", "l" if cx < mid else "r")
        if name not in best or st[i, 4] > best[name][4]:
            best[name] = st[i]
    out = {}
    for name, s in best.items():
        x0, y0, x1, y1 = int(s[0]) - 4, int(s[1]) - 4, int(s[0] + s[2]) + 4, int(s[1] + s[3]) + 4
        inner = x1 if name.endswith("l") else x0
        out[name] = {"box": [x0, y0, x1, y1], "pivot": [inner, y0 + 8]}
    return out


def leg_label(sil, lum, box, left, leg_ink_lum):
    """box & sil & (flood from the box's outermost pixels of every row through non-ink, inside the box),
    grown 2 px so the outline goes with the leg. Falls back to box & sil under LEG_MIN_PX."""
    x0, y0, x1, y1 = box
    region = np.zeros(sil.shape, bool)
    region[y0:y1, x0:x1] = True
    region &= sil
    ink = cv2.morphologyEx((lum < leg_ink_lum).astype(np.uint8), cv2.MORPH_CLOSE, _ellipse(1)) > 0
    free = region & ~ink
    ys, xs = np.nonzero(free)
    if len(xs) == 0:
        return region, True
    # seeds: per row, the free pixels within 6 px of that row's outermost free pixel
    big = sil.shape[1] + 10
    col = np.arange(sil.shape[1])[None, :] * np.ones((sil.shape[0], 1), np.int32)
    if left:
        first = np.where(free, col, big).min(axis=1, keepdims=True)
        seed = free & (col <= first + 6)
    else:
        first = np.where(free, col, -big).max(axis=1, keepdims=True)
        seed = free & (col >= first - 6)
    n, lab, _ = _components(free, 4)
    hit = np.unique(lab[seed])
    flood = np.isin(lab, hit[hit > 0])
    grown = (cv2.dilate(flood.astype(np.uint8), _ellipse(2)) > 0) & region
    if grown.sum() < LEG_MIN_PX:
        return region, True
    return grown, False


def one_component(labels, sil):
    """Every label one component: strays are given to the nearest remaining label."""
    out = labels.copy()
    for i in np.unique(labels):
        if i == 0:
            continue
        n, lab, st = _components(labels == i, 4)
        if n > 1:
            keep = 1 + int(np.argmax(st[1:, 4]))
            out[(lab > 0) & (lab != keep)] = 0
    hole = sil & (out == 0)
    if hole.any():
        out[hole] = ts.owner_map(out)[hole]
    return out


def trim_leg_ink(family, sil, lum, lab, n, ink_lum):
    """A leg polygon is traced ON the ink line where a higher part overlaps the leg, but that
    line is the overlapping part's outline, not the leg's: left on the leg it rides along as a
    black torn edge when the leg slides out. Ink pixels of a leg label within `n` px of another
    part's label go to that part (labels only: the painting does not change)."""
    idx = ts.label_index(family)
    ids = [idx[x["name"]] for x in family["bones"] if x.get("tier") == "legs"]
    leg = np.isin(lab, ids)
    other = (lab > 0) & ~leg
    near = cv2.dilate(other.astype(np.uint8), _ellipse(n)) > 0
    move = leg & near & (lum < ink_lum + TRIM_SOFT)
    if not move.any():
        return lab, 0
    out = lab.copy()
    out[move] = ts.owner_map(np.where(other, lab, 0).astype(lab.dtype))[move]
    return one_component(out, sil), int(move.sum())


def make_labels(family, sil, lum, build, cuts, legs):
    idx = ts.label_index(family)
    h, w = sil.shape
    lab = np.zeros((h, w), np.uint8)
    yy = np.arange(h)[:, None] * np.ones((1, w), np.int32)
    bands = (("tail_2", 0, cuts["tail_mid"]), ("tail_1", cuts["tail_mid"], cuts["tail_base"]),
             ("hips", cuts["tail_base"], cuts["waist"]), ("chest", cuts["waist"], cuts["neck"]), ("head", cuts["neck"], h))
    for name, y0, y1 in bands:
        lab[sil & (yy >= y0) & (yy < y1)] = idx[name]
    notes = []
    leg_ink = float(build.get("key", {}).get("leg_ink_lum", 40))
    for name, spec in legs.items():
        if "box" not in spec:
            if name not in build.get("polys", {}):
                raise BuildError("%s has neither a box nor a polys entry" % name)
            continue
        m, fell = leg_label(sil, lum, spec["box"], name.endswith("l"), leg_ink)
        if fell:
            notes.append("%s: flood under %d px, used box & silhouette" % (name, LEG_MIN_PX))
        lab[m] = idx[name]
    for name, poly in build.get("polys", {}).items():
        m = np.zeros((h, w), np.uint8)
        cv2.fillPoly(m, [np.array(poly, np.int32)], 1)
        lab[(m > 0) & sil] = idx[name]
    return one_component(lab, sil), notes


# ----------------------------------------------------------------------------- frames

def _unit(v):
    n = math.hypot(v[0], v[1])
    return (v[0] / n, v[1] / n) if n > 0 else (0.0, 1.0)


def measure_frames(family, sil, lab, cuts, legs):
    idx = ts.label_index(family)
    spans = row_spans(sil)

    def half(y0, y1):
        r = spans[y0:y1]
        r = r[r[:, 0] >= 0]
        return float((r[:, 1] - r[:, 0] + 1).mean()) / 2.0

    def centre(y):
        return (float(spans[y, 0]) + float(spans[y, 1]) + 1.0) / 2.0

    tb, wa, ne = cuts["tail_base"], cuts["waist"], cuts["neck"]
    trunk = spans[tb:ne]
    mid = float(((trunk[:, 0] + trunk[:, 1] + 1) / 2.0).mean())
    ys = np.nonzero(spans[:, 0] >= 0)[0]
    top, nose = int(ys[0]), int(ys[-1])
    fr = {"root": {"o": [mid, wa], "ax": [0, 1], "lx": (ne - tb) / 2.0, "ly": half(tb, ne)},
          "hips": {"o": [mid, wa], "ax": [0, -1], "lx": wa - tb, "ly": half(tb, wa)},
          "chest": {"o": [mid, wa], "ax": [0, 1], "lx": ne - wa, "ly": half(wa, ne)},
          "head": {"o": [mid, ne], "ax": [0, 1], "lx": nose - ne, "ly": half(ne, nose + 1)}}

    def chain(name, y_from, o):
        ys_, xs_ = np.nonzero(lab == idx[name])
        if len(xs_) == 0:
            return None
        far = ys_ <= np.percentile(ys_, 15)
        ax = _unit((float(xs_[far].mean()) - o[0], float(ys_[far].mean()) - o[1]))
        proj = (xs_ - o[0]) * ax[0] + (ys_ - o[1]) * ax[1]
        lx = float(proj.max())
        return {"o": [o[0], o[1]], "ax": [ax[0], ax[1]], "lx": lx, "ly": len(xs_) / (2.0 * lx)}

    t1 = chain("tail_1", tb, (centre(tb), float(tb)))
    if t1 is not None:
        tm = cuts["tail_mid"]
        o2 = (centre(tm), float(tm))
        t1["ax"] = list(_unit((o2[0] - t1["o"][0], o2[1] - t1["o"][1])))
        t1["lx"] = math.hypot(o2[0] - t1["o"][0], o2[1] - t1["o"][1])
        fr["tail_1"] = t1
        t2 = chain("tail_2", tm, o2)
        if t2 is not None:
            fr["tail_2"] = t2
    for name, spec in legs.items():
        ys_, xs_ = np.nonzero(lab == idx[name])
        o = (float(spec["pivot"][0]), float(spec["pivot"][1]))
        d0 = np.hypot(xs_ - o[0], ys_ - o[1])
        far = d0 >= np.percentile(d0, 60)
        ax = _unit((float(xs_[far].mean()) - o[0], float(ys_[far].mean()) - o[1]))
        proj = (xs_ - o[0]) * ax[0] + (ys_ - o[1]) * ax[1]
        lx = float(proj.max())
        fr[name] = {"o": [o[0], o[1]], "ax": [ax[0], ax[1]], "lx": lx, "ly": len(xs_) / (2.0 * lx)}
    return fr, {"nose_to_tail_base_px": nose - tb, "length_px": nose - top + 1,
                "width_px": int((spans[:, 1] - spans[:, 0] + 1).max())}


def to_pack_frames(frames, crop):
    out = {}
    for n, f in frames.items():
        out[n] = {"o": [round(f["o"][0] - crop[0], 2), round(f["o"][1] - crop[1], 2)],
                  "ax": [round(f["ax"][0], 5), round(f["ax"][1], 5)], "lx": round(f["lx"], 2), "ly": round(f["ly"], 2)}
    return out


# ------------------------------------------------------------------------------ build

def png_bytes(img):
    import io
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=False, compress_level=6)
    return buf.getvalue()


def labels_image(lab):
    im = Image.fromarray(lab, mode="P")
    pal = []
    for c in PALETTE:
        pal += list(c)
    im.putpalette(pal + [0] * (768 - len(pal)))
    return im


def build(pack_id, variant="default", write=True, verbose=True, strip=()):
    """Runs the whole build. Returns (files {name: bytes}, info) where info carries the masks
    for the review sheet. With write=False nothing is written (the determinism gate). `strip`
    names build.json keys to ignore (gate G13 builds the single sheet with layers and corpse
    stripped)."""
    folder = tp.pack_dir(pack_id, variant)
    b = core.load_json(os.path.join(folder, "build.json"))
    for k_ in strip:
        b.pop(k_, None)
    family = tp.load_family(b["family"])
    rgb = np.asarray(Image.open(os.path.join(core.ROOT, b["source"])).convert("RGB"))
    key = b.get("key", {})
    k = key_image(rgb, key)
    sil = k["sil"]
    pinned = []
    guess = None
    cuts = {}
    for name, v in b["cuts"].items():
        if v == "auto":
            guess = guess or auto_cuts(sil)
            cuts[name] = guess[name]
            if verbose:
                print("  auto cuts.%s = %d  (pin it in build.json)" % (name, cuts[name]))
        else:
            cuts[name] = int(v)
            pinned.append("cuts." + name)
    legs = {}
    lguess = None
    for name, v in b["legs"].items():
        if v == "auto":
            lguess = lguess or auto_legs(sil, cuts)
            if name not in lguess:
                raise BuildError("no auto guess for %s: pin a box and pivot" % name)
            legs[name] = lguess[name]
            if verbose:
                print("  auto legs.%s = %s  (pin it in build.json)" % (name, legs[name]))
        else:
            legs[name] = v
            pinned.append("legs." + name)
    pinned += ["polys." + n for n in b.get("polys", {})]
    lab, notes = make_labels(family, sil, k["lum"], b, cuts, legs)
    trim = int(b.get("layers", {}).get("legs", {}).get("trim_ink", 0))
    if trim > 0:
        lab, moved = trim_leg_ink(family, sil, k["lum"], lab, trim, float(key.get("ink_lum", 75)))
        notes.append("layers.legs.trim_ink %d: %d ink px on the legs' covered edges given to the part that covers them" % (trim, moved))
    frames_src, measure = measure_frames(family, sil, lab, cuts, legs)
    ys, xs = np.nonzero(sil)
    m = int(b.get("margin", 32))
    x0, y0 = max(int(xs.min()) - m, 0), max(int(ys.min()) - m, 0)
    x1, y1 = min(int(xs.max()) + 1 + m, sil.shape[1]), min(int(ys.max()) + 1 + m, sil.shape[0])
    rgba = keyed_rgba(rgb, k, float(key.get("ink_lum", 75)))[y0:y1, x0:x1]
    labc = np.ascontiguousarray(lab[y0:y1, x0:x1])
    soft = (rgba[:, :, 3] >= 128) & (labc == 0)   # the blurred edge reaches past the silhouette in notches
    if soft.any():
        labc[soft] = ts.owner_map(labc)[soft]
    layered = "layers" in b
    jaw = b.get("layers", {}).get("jaw") if layered else None
    if jaw and "frame" in jaw:
        jf = jaw["frame"]
        frames_src["jaw"] = {"o": [float(jf["o"][0]), float(jf["o"][1])], "ax": list(_unit(jaw.get("ax", [0, 1]))),
                             "lx": float(jf["lx"]), "ly": float(jf["ly"])}
        pinned.append("layers.jaw")
    frames = to_pack_frames(frames_src, (x0, y0))
    pack = {"id": pack_id, "variant": variant, "family": b["family"], "race": b.get("race", pack_id), "facing": family["facing"],
            "art": "body.png", "labels": "labels.png", "mesh": "mesh.json",
            "size": [x1 - x0, y1 - y0], "crop": [x0, y0], "source": b["source"],
            "key": {"method": "ink_fill", "ground_rgb": k["ground"], "ink_lum": key.get("ink_lum", 75),
                    "ink_close": key.get("ink_close", 5), "leg_ink_lum": key.get("leg_ink_lum", 40),
                    "silhouette_px": int(sil.sum()), "loose_px": int(k["loose"].sum()),
                    "shadow_px": int(k["shadow"].sum()), "components": k["components"],
                    "rim_ink": round(k["rim_ink"], 4), "pockets_seen": len(k["pockets"]), "pockets_cleared_px": k["cleared_px"]},
            "unit": frames["root"]["ly"], "measure": measure, "world_scale": b["world_scale"],
            "cuts": cuts, "frames": frames, "attach": {},
            "skinning": {"version": 1, "labels_sha": "", "mesh_sha": "", "step": ts.STEP, "tune": b.get("tune", {})},
            "pinned": pinned,
            "notes": ["world_scale provisional: body_length x body_size_mod (data/races.json) / nose_to_tail_base_px; M1b owns the rule"] + notes}
    for an in sorted(family.get("attach", {})):
        q = tp.attach_bind(family, pack, an)
        if q is not None:
            pack["attach"][an] = {"o": [round(q[0], 2), round(q[1], 2)], "heading_ax": [0, 1],
                                  "bone": family["attach"][an]["bone"]}
    files = {}
    layers = []
    try:
        if layered:
            layers = ca.build_layers(b, family, pack, rgba, labc, folder)
            mesh = ts.bake_layers(family, pack, layers, ca.full_labels(rgba, labc))
            pack["art"] = {"rest": "body.png"}
            pack["layers"] = {}
            pack["skinning"]["version"] = 2
            pack["skinning"]["seam_ink"] = int(b.get("seam_ink", 3))
            for L in layers:
                data = png_bytes(Image.fromarray(L["rgba"], "RGBA"))
                files[L["file"]] = data
                pack["art"][L["name"]] = L["file"]
                pack["layers"][L["name"]] = dict(L["info"], z=L["z"], skin=L["skin"], file_sha=ca.sha16(data))
        else:
            mesh = ts.bake(family, pack, rgba[:, :, 3], labc)
        corpse = None
        if "corpse" in b:
            corpse, block = ca.build_corpse(b, pack, rgba, folder)
            data = png_bytes(Image.fromarray(corpse, "RGBA"))
            block["sha"] = ca.sha16(data)
            pack["corpse"] = block
            files["corpse.png"] = data
    except ca.ArtError as e:
        raise BuildError(str(e))
    mtext = ts.mesh_text(mesh)
    lbytes = png_bytes(labels_image(labc))
    pack["skinning"]["labels_sha"] = hashlib.sha256(lbytes).hexdigest()[:16]
    pack["skinning"]["mesh_sha"] = ts.text_sha(mtext)
    files.update({"body.png": png_bytes(Image.fromarray(rgba, "RGBA")), "labels.png": lbytes, "mesh.json": mtext.encode("utf-8")})
    files["creature.json"] = tp.json_text(pack).encode("utf-8")
    if write:
        for name, data in files.items():
            with open(os.path.join(folder, name), "wb") as f:
                f.write(data)
        if verbose:
            print("built %s: %dx%d, %d verts, %d tris, silhouette %d px, shadow %d px dropped, silhouette/loose %.3f"
                  % (tp.rel(folder), x1 - x0, y1 - y0, len(mesh["verts"]) // 2, len(mesh["tris"]) // 3,
                     int(sil.sum()), int(k["shadow"].sum()), k["ratio"]))
            for n in notes:
                print("  note: " + n)
            for L in layers:
                print("  layer %-5s z%d %-6s new px %6d%s" % (L["name"], L["z"], L["skin"], L["info"]["under_px"],
                                                            "  PLACEHOLDER" if L["info"].get("placeholder") else ""))
            if "corpse" in pack:
                print("  corpse %dx%d anchor %s" % (pack["corpse"]["size"][0], pack["corpse"]["size"][1], pack["corpse"]["anchor"]))
    info = {"rgb": rgb, "key": k, "lab": lab, "crop": (x0, y0, x1, y1), "pack": pack, "mesh": mesh, "family": family,
            "rgba": rgba, "labc": labc, "legs": legs, "layers": layers, "build": b}
    return files, info


# ----------------------------------------------------------------------- review sheet

def _text(img, s, at, col=(255, 255, 255), scale=0.5):
    cv2.putText(img, s, at, cv2.FONT_HERSHEY_SIMPLEX, scale, (0, 0, 0), 3, cv2.LINE_AA)
    cv2.putText(img, s, at, cv2.FONT_HERSHEY_SIMPLEX, scale, col, 1, cv2.LINE_AA)


def review_sheet(pack_id, info, path):
    x0, y0, x1, y1 = info["crop"]
    k = info["key"]
    pack = info["pack"]
    family = info["family"]
    src = info["rgb"][y0:y1, x0:x1].copy()
    h, w = src.shape[:2]
    p1 = src.copy()
    _text(p1, "painting", (6, 18))
    p2 = src.copy()
    p2[~k["sil"][y0:y1, x0:x1]] = (255, 0, 255)
    p2[k["shadow"][y0:y1, x0:x1]] = (0, 255, 0)
    for p in k["pockets"]:
        _text(p2, str(p["n"]), (p["at"][0] - x0, p["at"][1] - y0), (255, 255, 0), 0.45)
    _text(p2, "key: magenta out, green shadow, pockets numbered", (6, 18), scale=0.4)
    p3 = src.astype(np.float32)
    col = np.array(PALETTE, np.float32)[info["labc"]]
    on = info["labc"] > 0
    p3[on] = p3[on] * 0.45 + col[on] * 0.55
    p3 = p3.astype(np.uint8)
    for name, f in pack["frames"].items():
        o = (int(round(f["o"][0])), int(round(f["o"][1])))
        e = (int(round(f["o"][0] + f["ax"][0] * f["lx"])), int(round(f["o"][1] + f["ax"][1] * f["lx"])))
        if name != "root":
            cv2.arrowedLine(p3, o, e, (255, 255, 255), 2, cv2.LINE_AA, tipLength=0.08)
            cv2.arrowedLine(p3, o, e, (0, 0, 0), 1, cv2.LINE_AA, tipLength=0.08)
        cv2.circle(p3, o, 5, (0, 0, 0), -1, cv2.LINE_AA)
        cv2.circle(p3, o, 3, (255, 255, 0), -1, cv2.LINE_AA)
        _text(p3, name, (o[0] + 6, o[1] - 4), scale=0.38)
    for an, a in pack["attach"].items():
        o = (int(round(a["o"][0])), int(round(a["o"][1])))
        cv2.circle(p3, o, 6, (0, 0, 0), -1, cv2.LINE_AA)
        cv2.circle(p3, o, 4, (0, 255, 255), -1, cv2.LINE_AA)
        _text(p3, an, (o[0] + 8, o[1] + 4), (0, 255, 255), 0.4)
    for name, spec in info["legs"].items():
        if "box" not in spec:
            continue
        bx = spec["box"]
        cv2.rectangle(p3, (bx[0] - x0, bx[1] - y0), (bx[2] - x0, bx[3] - y0), (255, 255, 255), 1)
    _text(p3, "labels, frames, pivots, attach", (6, 18), scale=0.4)
    # the mesh over the keyed art on green
    mesh = info["mesh"]
    rgba = info["rgba"].astype(np.float32)
    p4 = np.empty((h, w, 3), np.float32)
    p4[:] = (86, 125, 70)
    al = rgba[:, :, 3:4] / 255.0
    p4 = (p4 * (1 - al) + rgba[:, :, :3] * al).astype(np.uint8)
    v = np.array(mesh["verts"]).reshape(-1, 2)
    t = np.array(mesh["tris"]).reshape(-1, 3)
    tcol = ((60, 60, 60), (255, 255, 255), (240, 200, 40), (90, 220, 255), (250, 120, 170))
    for tri, z in zip(t, mesh["tri_tier"]):
        cv2.polylines(p4, [v[tri].astype(np.int32)], True, tcol[z % 5], 1, cv2.LINE_AA)
    _text(p4, "keyed art + mesh (tier colour)", (6, 18), scale=0.4)
    top = np.concatenate([p1, p2, p3, p4], axis=1)
    # weights
    vw = np.array(mesh["vw"]).reshape(-1, 4)
    vb = np.array(mesh["vb"]).reshape(-1, 4)
    panels = []
    sc = 0.5
    for bi, name in enumerate(mesh["bones"]):
        if name == "root":
            continue
        g = cv2.cvtColor(cv2.cvtColor(src, cv2.COLOR_RGB2GRAY), cv2.COLOR_GRAY2RGB) // 3
        wv = ((vb == bi) * vw).sum(axis=1)
        for (x, y), ww in zip(v, wv):
            if ww > 0:
                c = (int(ww), int(255 - abs(ww - 128) * 2) if ww < 255 else 60, int(255 - ww))
                cv2.circle(g, (int(x), int(y)), 4, c, -1)
        g = cv2.resize(g, (int(w * sc), int(h * sc)), interpolation=cv2.INTER_AREA)
        _text(g, name, (4, 14), scale=0.4)
        panels.append(g)
    row = np.concatenate(panels, axis=1)
    if row.shape[1] < top.shape[1]:
        row = np.pad(row, ((0, 0), (0, top.shape[1] - row.shape[1]), (0, 0)))
    else:
        top = np.pad(top, ((0, 0), (0, row.shape[1] - top.shape[1]), (0, 0)))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    Image.fromarray(np.concatenate([top, row], axis=0)).save(path)
    return path


def main(argv=None):
    ap = argparse.ArgumentParser(description="build a creature pack from its build.json")
    ap.add_argument("pack")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--sheet-only", action="store_true", help="write the review sheet only, not the pack")
    a = ap.parse_args(argv)
    try:
        _, info = build(a.pack, a.variant, write=not a.sheet_only)
    except BuildError as e:
        print("FAIL " + str(e))
        return 1
    print("sheet " + tp.rel(review_sheet(a.pack, info, os.path.join(OUT, a.pack, "build.png"))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
