"""Deterministic art compositing for creature packs (docs/design/rig2_creatures.md 3): the
per-tier art layers, the jaw fit and the painted corpse. No art model is called here
(creature_paint.py is the only module that does); creature_build imports this one.

A LAYER is one PNG on the pack canvas per tier. It holds
  - the body's own pixels of that tier's bones (labels.png),
  - seam ink: ink pixels of the neighbouring tiers within `seam_ink` px, copied as they are
    (same pixel over same pixel: the rest render does not change, and an edge keeps its ink
    line when the neighbour moves away), plus a LAP_PX lap of the tiers above,
  - an overlap (tail, head): a feathered copy of the trunk pixels the part sits on,
  - under-paint (legs, trunk, jaw): NEW pixels, hidden at bind.
The COVER RULE: a pixel that differs from body.png may be opaque only where a higher tier's own
pixels are fully solid at bind (eroded 1 px). So the rest composite of the layers is body.png.
"""
import hashlib
import math
import os

import cv2
import numpy as np
from PIL import Image

from . import core
from . import tree_pose as tp
from . import tree_skin as ts

LAP_PX = 2
PAINT_DIR = "paint"
JAW_BACK = 30            # px behind the tip where the jaw's width is measured
JAW_WIDTH_MIN = 38
JAW_PULL_MAX = 12
CORPSE_MARGIN = 32
CORPSE_TONE = 0.6
CORE_OPEN = 0.45         # units: opening radius that strips legs and tail, leaving trunk + head
GROUND_STD_MAX = 4.0
RING = 40


class ArtError(Exception):
    pass


def _ellipse(r):
    return cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))


def sha16(data):
    return hashlib.sha256(data).hexdigest()[:16]


def load_rgba(path):
    return np.asarray(Image.open(path).convert("RGBA"))


def paint_path(folder, rel_):
    return os.path.join(folder, rel_.replace("/", os.sep))


def tier_z(family):
    return {t["name"]: int(t["z"]) for t in family["tiers"]}


def full_labels(rgba, lab):
    """labels.png stretched over every pixel that has any alpha (the soft edge)."""
    out = lab.copy()
    soft = (rgba[:, :, 3] > 0) & (lab == 0)
    if soft.any():
        out[soft] = ts.owner_map(lab)[soft]
    return out


def tier_map(family, lab):
    """Per pixel the tier z of its label, -1 where none."""
    tz = tier_z(family)
    out = np.full(lab.shape, -1, np.int16)
    for i, b in enumerate(family["bones"]):
        if b.get("tier"):
            out[lab == i + 1] = tz[b["tier"]]
    return out


def cover_mask(rgba, tiers, z):
    """Where a tier above z has fully solid own pixels at bind, eroded 1 px."""
    m = (tiers > z) & (rgba[:, :, 3] == 255)
    return cv2.erode(m.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0


def layer_cover(rgba, tiers, z, spec=None):
    """The cover rule's mask for one layer. A layer with `"seam": "paint"` (its stored paint
    runs right up to its own pixels: no seam ink is copied onto it) may also paint the solid
    higher-tier pixels that TOUCH its own pixels: they are covered at bind like any other, and
    without them a 1 px ring of the neighbour's outline would ride on the part's edge."""
    m = cover_mask(rgba, tiers, z)
    if (spec or {}).get("seam") == "paint":
        own = cv2.dilate((tiers == z).astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
        m = m | (own & (tiers > z) & (rgba[:, :, 3] == 255))
    return m


def under_over(dst, src):
    """`src` (RGBA uint8) laid UNDER `dst` in place: straight-alpha compositing."""
    da = dst[:, :, 3:4].astype(np.float32) / 255.0
    sa = src[:, :, 3:4].astype(np.float32) / 255.0
    oa = da + sa * (1.0 - da)
    rgb = (dst[:, :, :3].astype(np.float32) * da + src[:, :, :3].astype(np.float32) * sa * (1.0 - da)) / np.maximum(oa, 1e-6)
    out = np.dstack([np.clip(np.round(rgb), 0, 255), np.clip(np.round(oa * 255.0), 0, 255)]).astype(np.uint8)
    out[out[:, :, 3] == 0] = 0
    return out


def non_original(layer, body):
    """Pixels of a layer that are not body.png's own pixel at that place."""
    return (layer[:, :, 3] > 0) & ((body[:, :, 3] == 0) | (layer[:, :, :3] != body[:, :, :3]).any(axis=2))


# ------------------------------------------------------------------------ leg capsules

def leg_capsule(pack, lab_idx, lab, bone, hidden_px, lean_px=0.0, taper=1.0, paw_in_px=0.0):
    """The hidden upper leg of `bone` as geometry: a bar as wide as the painted leg at its
    widest. It runs along the painted part's own direction inside the paint, and from where the
    paint starts (the CUT) it heads `hidden_px` back and `lean_px` toward the midline: the hidden
    end sits under the trunk proper, so it stays covered however far the paw steps forward.
    Returns {o, ax, perp, s_cut, c, hw, E (hidden end), C (centre at the cut), P (end inside the
    paw), d (unit E -> C)} in pack px; s = projection on ax from the pivot."""
    fr = pack["frames"][bone]
    o = np.array(fr["o"], np.float64)
    ax = np.array(fr["ax"], np.float64)
    ys, xs = np.nonzero(lab == lab_idx)
    p = np.stack([xs, ys], axis=1) - o
    # a long painted part (a leg seen beside the body) shows the limb's own direction better than pivot -> paw does
    ev, vec = np.linalg.eigh(np.cov((p - p.mean(axis=0)).T))
    if ev[1] > 4.0 * ev[0]:
        long_ax = vec[:, 1] if vec[:, 1] @ ax > 0 else -vec[:, 1]
        ax = long_ax / np.hypot(long_ax[0], long_ax[1])
    perp = np.array([-ax[1], ax[0]])
    s = p @ ax
    c = p @ perp
    bins = np.floor((s - s.min()) / 4.0).astype(int)
    widths, mids = [], []
    for bi in range(bins.max() + 1):
        m = bins == bi
        if m.sum() >= 4:
            widths.append(float(c[m].max() - c[m].min() + 1))
            mids.append(float((c[m].max() + c[m].min()) / 2.0))
    widths = np.array(widths)
    mids = np.array(mids)
    wide = widths >= np.percentile(widths, 80)
    hw = float(np.percentile(widths, 95)) / 2.0 - 2.0
    cc = float(np.median(mids[wide]))
    s_cut = float(s.min())
    C = o + ax * s_cut + perp * cc
    P = o + ax * (float(s.max()) - 2.2 * hw) + perp * cc
    mid_x = float(pack["frames"]["root"]["o"][0])
    inward = np.array([1.0 if mid_x > C[0] else -1.0, 0.0])
    E = C - ax * hidden_px + inward * lean_px
    d = (C - E) / max(float(np.hypot(*(C - E))), 1e-9)
    return {"o": o, "ax": ax, "perp": perp, "s_cut": s_cut, "c": cc, "hw": hw, "E": E, "C": C, "P": P, "d": d,
            "hidden_px": float(hidden_px), "lean_px": float(lean_px), "inward": inward,
            "taper": float(taper), "paw_in_px": float(paw_in_px)}


def _seg_dist(xx, yy, a, b, param=False):
    v = b - a
    n = max(float(v @ v), 1e-9)
    t = np.clip(((xx - a[0]) * v[0] + (yy - a[1]) * v[1]) / n, 0.0, 1.0)
    d = np.hypot(xx - (a[0] + t * v[0]), yy - (a[1] + t * v[1]))
    return (d, t) if param else d


def capsule_mask(shape, cap, grow=0.0):
    """(mask, s, t): the bar E -> C -> P grown to its half width; s = projection on the leg axis
    from the pivot, t = distance along E -> C from the hidden end. `taper` is the bar's width at
    the hidden end as a multiple of its width at the cut (a leg is thicker toward the body);
    `paw_in_px` widens the part inside the painted paw toward the midline (the paw's hidden side)."""
    h, w = shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    d1, k1 = _seg_dist(xx, yy, cap["E"], cap["C"], True)
    tp_ = float(cap.get("taper", 1.0))
    m = d1 <= cap["hw"] * (tp_ + (1.0 - tp_) * k1) + grow
    m |= _seg_dist(xx, yy, cap["C"], cap["P"]) <= cap["hw"] + grow
    pin = float(cap.get("paw_in_px", 0.0))
    if pin > 0:
        sh = cap["inward"] * pin
        m |= _seg_dist(xx, yy, cap["C"], cap["P"] + sh) <= cap["hw"] + grow
    s = (xx - cap["o"][0]) * cap["ax"][0] + (yy - cap["o"][1]) * cap["ax"][1]
    t = (xx - cap["E"][0]) * cap["d"][0] + (yy - cap["E"][1]) * cap["d"][1]
    return m, s, t


def safe_mask(allowed, back_px, side_px=3, own=None):
    """Where under-paint stays covered while its leg slides up to `back_px` toward the tail
    (pack -y) and a little sideways: `allowed` eroded along that sweep. `own` (the legs' own
    painted pixels) counts as covered for the sweep only: paint that slides to where the foot
    itself was painted shows as part of that limb, which is what it is."""
    b = int(round(back_px))
    base = allowed if own is None else (allowed | own)
    m = base.astype(np.uint8)
    if b > 0:
        m = cv2.erode(m, np.ones((b + 1, 1), np.uint8), anchor=(0, b), borderType=cv2.BORDER_CONSTANT, borderValue=0)
    if side_px > 0:
        m = cv2.erode(m, np.ones((1, 2 * side_px + 1), np.uint8), borderType=cv2.BORDER_CONSTANT, borderValue=0)
    return (m > 0) & allowed


def leg_spec(spec, bone):
    """`layers.legs` for one bone: the block's own values, overridden by the first `per` pattern
    that matches the bone (a fore leg and a hind leg seldom want the same hidden length or lean)."""
    import fnmatch
    out = {k: v for k, v in spec.items() if k != "per"}
    for pat, over in spec.get("per", {}).items():
        if fnmatch.fnmatchcase(bone, pat):
            out.update(over)
            break
    return out


def leg_capsules(pack, family, lab, spec):
    """{bone: capsule} for every live leg of a `layers.legs` spec."""
    idx = ts.label_index(family)
    u = float(pack["unit"])
    out = {}
    for b in family["bones"]:
        if b.get("tier") == "legs" and b["name"] in pack["frames"]:
            sp = leg_spec(spec, b["name"])
            out[b["name"]] = leg_capsule(pack, idx[b["name"]], lab, b["name"], float(sp["hidden_len"]) * u, float(sp.get("lean", 0.0)) * u,
                                         float(sp.get("taper", 1.0)), float(sp.get("paw_in", 0.0)) * u)
    return out


def blockin_legs(pack, family, rgba, lab, allowed, spec, ink_lum):
    """The deterministic placeholder for legs_under.png: a flat fur-coloured bar with an ink
    edge per leg, a little darker toward its hidden end."""
    idx = ts.label_index(family)
    u = float(pack["unit"])
    out = np.zeros_like(rgba)
    lum = rgba[:, :, :3].astype(np.float32).mean(axis=2)
    allowed = safe_mask(allowed, float(spec.get("back", 0.0)) * u, own=np.isin(lab, [idx[n] for n in leg_capsules(pack, family, lab, spec)]))
    for n, cap in leg_capsules(pack, family, lab, spec).items():
        m, s, t = capsule_mask(lab.shape, cap)
        own = lab == idx[n]
        near = own & (s < cap["s_cut"] + 30)
        fur = rgba[near & (lum >= ink_lum)][:, :3].astype(np.float32)
        ink = rgba[own & (lum < ink_lum)][:, :3].astype(np.float32)
        fur_c = np.median(fur, axis=0) if len(fur) else np.array([120.0, 120.0, 120.0])
        ink_c = np.median(ink, axis=0) if len(ink) else np.array([30.0, 30.0, 30.0])
        shade = np.clip(0.75 + 0.25 * t / max(float(np.hypot(*(cap["C"] - cap["E"]))), 1.0), 0.7, 1.0)
        edge = m & ~capsule_mask(lab.shape, cap, -3.0)[0]
        col = fur_c[None, None, :] * shade[:, :, None]
        col[edge] = ink_c
        m &= allowed
        out[m, :3] = np.clip(np.round(col[m]), 0, 255).astype(np.uint8)
        out[m, 3] = 255
    return out


def blockin_trunk(pack, family, rgba, lab, tiers, allowed, spec):
    """The deterministic placeholder for trunk_under.png: the trunk's own fur reflected across
    the neck cut (the stub under the head) and across the tail base (the rump under the tail)."""
    u = float(pack["unit"])
    tz = tier_z(family)
    h, w = lab.shape
    out = np.zeros_like(rgba)
    trunk = tiers == tz["trunk"]
    mid = float(pack["frames"]["root"]["o"][0])
    cuts = pack["cuts"]
    crop_y = pack["crop"][1]
    yy, xx = np.mgrid[0:h, 0:w]
    for key, cut, sign in (("neck_stub", cuts["neck"] - crop_y, 1), ("rump", cuts["tail_base"] - crop_y, -1)):
        n = int(round(float(spec.get(key, 0.0)) * u))
        if n <= 0:
            continue
        rows = trunk[cut - 6:cut] if sign > 0 else trunk[cut:cut + 6]
        xs = np.nonzero(rows.any(axis=0))[0]
        half = (xs.max() - xs.min() + 1) / 2.0 if len(xs) else u
        for k in range(n):
            y = cut + k if sign > 0 else cut - 1 - k
            ys = cut - 1 - k if sign > 0 else cut + k
            if not (0 <= y < h and 0 <= ys < h):
                continue
            taper = half * (1.0 - 0.35 * k / float(n))
            m = allowed[y] & trunk[ys] & (np.abs(xx[y] - mid) <= taper)
            out[y, m] = rgba[ys, m]
            out[y, m, 3] = 255
    return out


def blockin_jaw():
    """A flat stand-in jaw (RGBA, tip down): dark chin outline, red mouth, pink tongue, teeth."""
    k = 8
    w, h = 60 * k, 110 * k
    img = np.zeros((h, w, 4), np.uint8)
    cx = w / 2.0

    def shape(half_top, half_tip, y0, y1, r):
        pts = [(cx - half_top, y0), (cx + half_top, y0), (cx + half_tip, y1 - r), (cx, y1), (cx - half_tip, y1 - r)]
        return np.array(pts, np.int32)

    cv2.fillPoly(img, [shape(26 * k, 9 * k, 4 * k, 104 * k, 12 * k)], (38, 36, 40, 255), cv2.LINE_AA)
    cv2.fillPoly(img, [shape(21 * k, 5 * k, 4 * k, 98 * k, 10 * k)], (122, 30, 38, 255), cv2.LINE_AA)
    cv2.ellipse(img, (int(cx), 60 * k), (9 * k, 34 * k), 0, 0, 360, (214, 108, 124, 255), -1, cv2.LINE_AA)
    for i in range(7):
        y = (20 + i * 11) * k
        half = (21 - (21 - 5) * (y / k - 4) / 94.0) * k
        for sgn in (-1, 1):
            x = cx + sgn * half
            t = np.array([(x, y - 4 * k), (x, y + 4 * k), (x - sgn * (6 if i < 5 else 9) * k, y)], np.int32)
            cv2.fillPoly(img, [t], (240, 236, 224, 255), cv2.LINE_AA)
    return cv2.resize(img, (w // 2, h // 2), interpolation=cv2.INTER_AREA)


# -------------------------------------------------------------------------------- jaw

def key_source(src, key=None):
    """(RGBA, stats) of a generated source. An RGBA input with real transparency is taken as
    already keyed; an RGB one is keyed on its flat ground with creature_build's ink fill
    (flattened first when the border ring is uneven)."""
    from . import creature_build as cb   # late: creature_build imports this module
    if src.shape[2] == 4 and (src[:, :, 3] < 255).any():
        return src.copy(), {"keyed": "alpha"}
    rgb = np.ascontiguousarray(src[:, :, :3])
    key = dict(key or {})
    mode = key.get("mode", "ink_fill")
    stats = {"keyed": mode, "flattened": False}
    a = rgb.astype(np.float32)
    h, w = a.shape[:2]
    ring = np.ones((h, w), bool)
    ring[RING:-RING, RING:-RING] = False
    std = float(a[ring].std(axis=0).max())
    stats["ring_std"] = round(std, 3)
    if std > GROUND_STD_MAX:
        rgb = flatten_ground(rgb)
        stats["flattened"] = True
        stats["ring_std_after"] = round(float(rgb.astype(np.float32)[ring].std(axis=0).max()), 3)
    k = key_ground(rgb, key) if mode == "ground" else cb.key_image(rgb, key)
    rgba = cb.keyed_rgba(rgb, k, float(key.get("ink_lum", 75)))
    if mode == "ground":
        stats["thin_px"] = int(k["thin_px"])
    stats.update({"silhouette_px": int(k["sil"].sum()), "ratio": round(k["ratio"], 4), "rim_ink": round(k["rim_ink"], 4),
                  "pockets_seen": len(k["pockets"]), "pockets_cleared_px": int(k["cleared_px"]),
                  "ground": k["ground"]})
    return rgba, stats


def key_ground(rgb, key):
    """Ground key for a generated source: everything the flat ground colour reaches from the
    canvas border is out, the rest is the piece, whatever its outline does. The ink-fill key
    needs a closed ink line; generated paint has pale parts (a paw, a belly) whose outline is
    thin or broken, and that key then drops the part and keeps its strokes: a hollow limb. Here
    the flood runs through ground-coloured pixels only (`ground_tol` from the border median) and
    cannot pass a gap narrower than 2 * `ground_gap` + 1 px. Same dict as creature_build.key_image."""
    from . import creature_build as cb
    a = rgb.astype(np.int32)
    h, w = a.shape[:2]
    ring = np.ones((h, w), bool)
    ring[RING:-RING, RING:-RING] = False
    ground = np.median(a[ring], axis=0)
    std = float(a[ring].std(axis=0).max())
    if std > GROUND_STD_MAX:
        raise ArtError("ground is not flat: border std %.2f > %.1f" % (std, GROUND_STD_MAX))
    tol = int(key.get("ground_tol", 12))
    gap = int(key.get("ground_gap", 2))
    d = np.abs(a - ground).max(axis=2)
    near = d < tol
    lum = a.mean(axis=2)
    ink_lum = float(key.get("ink_lum", 75))
    close = int(key.get("ink_close", 5))
    ink = cv2.morphologyEx((lum < ink_lum).astype(np.uint8), cv2.MORPH_CLOSE,
                           cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (close, close))) > 0
    # the flood's seed region: ground pixels at least `gap` px from any paint
    deep = cv2.erode(near.astype(np.uint8), _ellipse(gap)) > 0 if gap > 0 else near
    _, lab_ = cv2.connectedComponents(deep.astype(np.uint8), connectivity=4)
    edge = set(lab_[0, :]) | set(lab_[-1, :]) | set(lab_[:, 0]) | set(lab_[:, -1])
    edge.discard(0)
    out = np.isin(lab_, sorted(edge)) & deep
    if gap > 0:
        out = (cv2.dilate(out.astype(np.uint8), _ellipse(gap)) > 0) & near
    filled = cb._fill(~out)
    n, _, st = cb._components(filled)
    big = int((st[1:, 4] > cb.STRAY_PX).sum()) if n else 0
    sil = cb._largest(filled)
    # hair-thin spurs of ground-coloured noise on the rim go; a real fur tip is wider than 1 px
    sil = cv2.morphologyEx(sil.astype(np.uint8), cv2.MORPH_OPEN, np.ones((2, 2), np.uint8)) > 0
    sil = cb._largest(sil)
    loose = cb._fill(cb._largest(~(near & out)))
    ratio = float(sil.sum()) / max(float(loose.sum()), 1.0)
    if not (cb.LEAK_MIN <= ratio <= 1.0) or big != 1:
        raise ArtError("ground key leak guard: silhouette/loose %.3f (want %.2f..1.0), %d components over %d px"
                       % (ratio, cb.LEAK_MIN, big, cb.STRAY_PX))
    er = cv2.erode(sil.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
    rim = sil & ~er
    return {"ground": [int(round(float(v))) for v in ground], "ground_std": std, "lum": lum, "ink": ink, "sil": sil,
            "loose": loose, "shadow": loose & ~sil, "ratio": ratio, "components": big, "pockets": [],
            "cleared_px": 0, "rim_ink": float(ink[rim].mean()) if rim.any() else 0.0,
            "thin_px": thin_px(sil, 3)}


def thin_px(sil, r):
    """Pixels of a silhouette an opening of radius r removes and that hang together in a piece
    longer than 12 r: outline strokes with nothing inside them (a hollow limb), not fur tips."""
    op = cv2.morphologyEx(sil.astype(np.uint8), cv2.MORPH_OPEN, _ellipse(r)) > 0
    thin = sil & ~op
    n, lab_, st, _ = cv2.connectedComponentsWithStats(thin.astype(np.uint8), 8)
    tot = 0
    for i in range(1, n):
        if max(st[i, cv2.CC_STAT_WIDTH], st[i, cv2.CC_STAT_HEIGHT]) > 12 * r:
            tot += int(st[i, cv2.CC_STAT_AREA])
    return tot


def flatten_ground(rgb):
    """Removes a slow ground gradient: a quadratic surface fitted per channel to the pixels
    near the ground colour is subtracted and the ground re-centred on its median."""
    a = rgb.astype(np.float32)
    h, w = a.shape[:2]
    ring = np.ones((h, w), bool)
    ring[RING:-RING, RING:-RING] = False
    g = np.median(a[ring], axis=0)
    near = np.abs(a - g).max(axis=2) < 14
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    xn, yn = xx / w - 0.5, yy / h - 0.5
    basis = np.stack([np.ones_like(xn), xn, yn, xn * xn, yn * yn, xn * yn], axis=-1)
    out = a.copy()
    sel = near
    B = basis[sel][::7]
    for c in range(3):
        coef, _, _, _ = np.linalg.lstsq(B, a[:, :, c][sel][::7], rcond=None)
        out[:, :, c] = a[:, :, c] - basis @ coef + g[c]
    return np.clip(np.round(out), 0, 255).astype(np.uint8)


def _premul(rgba):
    f = rgba.astype(np.float32) / 255.0
    return np.dstack([f[:, :, :3] * f[:, :, 3:4], f[:, :, 3]])


def _unpremul(p):
    a = np.clip(p[:, :, 3], 0.0, 1.0)
    rgb = np.clip(p[:, :, :3] / np.maximum(a[:, :, None], 1e-6), 0.0, 1.0)
    out = np.dstack([np.round(rgb * 255.0), np.round(a * 255.0)]).astype(np.uint8)
    out[out[:, :, 3] == 0] = 0
    return out


def warp_rgba(rgba, m, size, interp=cv2.INTER_LANCZOS4):
    """A 2x3 affine warp of straight RGBA in premultiplied float; `size` = (w, h)."""
    p = cv2.warpAffine(_premul(rgba), np.asarray(m, np.float64), size, flags=interp, borderMode=cv2.BORDER_CONSTANT, borderValue=0)
    return _unpremul(p)


def jaw_profile(alpha):
    """Long axis of a keyed jaw piece by PCA; returns (centre, axis unit toward the TIP, the
    narrow end), plus (d, width) samples along it from the tip."""
    ys, xs = np.nonzero(alpha >= 128)
    p = np.stack([xs, ys], axis=1).astype(np.float64)
    c = p.mean(axis=0)
    w_, v = np.linalg.eigh(np.cov((p - c).T))
    ax = v[:, int(np.argmax(w_))]
    perp = np.array([-ax[1], ax[0]])
    s = (p - c) @ ax
    q = (p - c) @ perp
    lo, hi = s.min(), s.max()
    n = max(int(hi - lo) // 4, 8)

    def width_at(a, b):
        m = (s >= a) & (s < b)
        return float(q[m].max() - q[m].min() + 1) if m.sum() > 3 else 0.0

    span = (hi - lo) * 0.2
    if width_at(lo, lo + span) < width_at(hi - span, hi):   # the narrow end is the tip
        ax, perp, s, q = -ax, -perp, -s, -q
        lo, hi = s.min(), s.max()
    tip = c + ax * hi
    ds, ws, ms = [], [], []
    for i in range(n):
        a = hi - (i + 1) * (hi - lo) / n
        b = hi - i * (hi - lo) / n
        m = (s >= a) & (s < b)
        if m.sum() > 3:
            ds.append(hi - (a + b) / 2.0)
            ws.append(float(q[m].max() - q[m].min() + 1))
            ms.append(float((q[m].max() + q[m].min()) / 2.0))
    return {"centre": c, "ax": ax, "perp": perp, "tip": tip, "d": np.array(ds), "w": np.array(ws), "mid": np.array(ms),
            "length": float(hi - lo)}


def fit_jaw(src_rgba, spec, crop, size, allowed, head_fur=None, head_ink=None):
    """The jaw layer on the pack canvas: the keyed piece turned onto `ax`, scaled to `width_px`
    at JAW_BACK px behind its tip, its tip put on `tip`; then shrunk (to JAW_WIDTH_MIN) and
    pulled back (to JAW_PULL_MAX px) until every opaque pixel is inside `allowed` (the cover
    rule). Returns (RGBA layer, info). Raises ArtError when it cannot be hidden."""
    w, h = size
    pr = jaw_profile(src_rgba[:, :, 3])
    ax = np.array(spec["ax"], np.float64)
    ax /= np.hypot(ax[0], ax[1])
    tip0 = np.array([float(spec["tip"][0]) - crop[0], float(spec["tip"][1]) - crop[1]])
    ang = math.atan2(ax[1], ax[0]) - math.atan2(pr["ax"][1], pr["ax"][0])
    length_px = float(spec.get("length_px", 90))
    src = src_rgba
    if head_fur is not None:
        src = tone_jaw(src_rgba, head_fur, head_ink)
    last = None
    for width in range(int(spec["width_px"]), JAW_WIDTH_MIN - 1, -1):
        # scale s with s * w(JAW_BACK / s) = width (three fixed-point steps settle it)
        s = width / max(float(np.interp(JAW_BACK, pr["d"], pr["w"])), 1.0)
        for _ in range(6):
            s = width / max(float(np.interp(JAW_BACK / s, pr["d"], pr["w"])), 1.0)
        for pull in range(0, JAW_PULL_MAX + 1):
            tip = tip0 - ax * pull
            c, sn = math.cos(ang) * s, math.sin(ang) * s
            m = np.array([[c, -sn, 0.0], [sn, c, 0.0]])
            t = tip - m[:, :2] @ pr["tip"]
            m[:, 2] = t
            layer = warp_rgba(src, m, (w, h), cv2.INTER_AREA if s < 1.0 else cv2.INTER_LANCZOS4)
            # trim what lies further than length_px behind the tip (it never leaves the head)
            yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
            back = -((xx - tip[0]) * ax[0] + (yy - tip[1]) * ax[1])
            fade = np.clip((length_px - back) / 6.0, 0.0, 1.0)
            layer[:, :, 3] = np.round(layer[:, :, 3] * fade).astype(np.uint8)
            trim = int(spec.get("trim_thin", 0))
            if trim > 0:
                # stray outline strokes beside the piece (a doubled contour, whiskers): what an opening removes
                # and that is not within a pixel of the opened piece goes
                solid = layer[:, :, 3] >= 128
                core_ = cv2.morphologyEx(solid.astype(np.uint8), cv2.MORPH_OPEN, _ellipse(trim))
                n_, lab_, st_, _c = cv2.connectedComponentsWithStats(core_, 8)
                if n_ > 1:
                    core_ = (lab_ == 1 + int(np.argmax(st_[1:, cv2.CC_STAT_AREA]))).astype(np.uint8)
                keep = cv2.dilate(core_, _ellipse(2)) > 0
                layer[~keep] = 0
            layer[layer[:, :, 3] == 0] = 0
            bad = int(((layer[:, :, 3] > 0) & ~allowed).sum())
            last = (layer, {"width_px": width, "pull_px": pull, "scale": round(s, 5), "tip": [round(float(tip[0]), 2), round(float(tip[1]), 2)],
                            "bad_px": bad, "opaque_px": int((layer[:, :, 3] >= 128).sum())})
            if bad == 0:
                return last
    raise ArtError("jaw: %d px still outside the head's solid pixels at width %d, pull %d px (cover rule)"
                   % (last[1]["bad_px"], JAW_WIDTH_MIN, JAW_PULL_MAX))


def red_mask(rgb):
    r = rgb[:, :, 0].astype(np.int32)
    g = rgb[:, :, 1].astype(np.int32)
    return (r - g) > 40


def tone_jaw(rgba, fur_rgb, ink_rgb):
    """Ink and grey chin fur of the piece are moved onto the head's ink and muzzle fur tone;
    reds (tongue, gums) and near-whites (teeth) are left alone."""
    out = rgba.copy()
    rgb = rgba[:, :, :3].astype(np.float32)
    lum = rgb.mean(axis=2)
    chroma = rgb.max(axis=2) - rgb.min(axis=2)
    op = rgba[:, :, 3] > 0
    grey = op & (chroma < 28) & ~red_mask(rgba[:, :, :3])
    ink = grey & (lum < 75)
    fur = grey & (lum >= 75) & (lum < 200)
    if ink.sum() > 20 and ink_rgb is not None:
        rgb[ink] += (np.asarray(ink_rgb, np.float32) - np.median(rgb[ink], axis=0)) * 0.8
    if fur.sum() > 20 and fur_rgb is not None:
        rgb[fur] += (np.asarray(fur_rgb, np.float32) - np.median(rgb[fur], axis=0)) * 0.8
    out[:, :, :3] = np.clip(np.round(rgb), 0, 255).astype(np.uint8)
    return out


# ------------------------------------------------------------------------------ layers

def build_layers(b, family, pack, rgba, lab, folder):
    """[{name, z, file, rgba, lab, skin, under, cap, info}] in tier order for a build.json with
    a `layers` block. `lab` is labels.png (pack canvas). Raises ArtError on a cover-rule breach."""
    spec_all = b["layers"]
    seam = int(b.get("seam_ink", 3))
    ink_lum = float(b.get("key", {}).get("ink_lum", 75))
    u = float(pack["unit"])
    idx = ts.label_index(family)
    tz = tier_z(family)
    h, w = lab.shape
    flab = full_labels(rgba, lab)
    tiers = tier_map(family, flab)
    lum = rgba[:, :, :3].astype(np.float32).mean(axis=2)
    ink = (lum < ink_lum) & (rgba[:, :, 3] > 0)
    out = []
    for tname, z in sorted(tz.items(), key=lambda kv: kv[1]):
        spec = spec_all.get(tname)
        bones = [x["name"] for x in family["bones"] if x.get("tier") == tname and x["name"] in pack["frames"]]
        if spec is None and not bones:
            continue
        spec = spec or {}
        if tname == "jaw" and "tip" not in spec:
            continue
        own = tiers == z
        layer = np.zeros_like(rgba)
        layer[own] = rgba[own]
        llab = np.where(own, flab, 0).astype(np.uint8)
        copy = np.zeros((h, w), bool)
        if own.any():
            near = cv2.dilate(own.astype(np.uint8), _ellipse(seam)) > 0
            lap = cv2.dilate(own.astype(np.uint8), _ellipse(LAP_PX)) > 0
            copy = ((near & ink & (tiers >= 0)) | (lap & (tiers > z))) & ~own
            if spec.get("seam") != "paint":
                layer[copy] = rgba[copy]
        allowed = layer_cover(rgba, tiers, z, spec)
        info = {"under_px": 0, "placeholder": False}
        cap = np.zeros((h, w), bool)
        if "overlap" in spec and own.any():
            n = float(spec["overlap"]) * u
            f = max(float(spec.get("feather", 10)), 1.0)
            d = cv2.distanceTransform((~own).astype(np.uint8), cv2.DIST_L2, 5)
            a = np.clip((n - d) / f, 0.0, 1.0)
            a = a * a * (3.0 - 2.0 * a)
            m = (tiers == tz["trunk"]) & (a > 0) & ~(layer[:, :, 3] > 0)
            layer[m, :3] = rgba[m, :3]
            layer[m, 3] = np.round(rgba[m, 3] * a[m]).astype(np.uint8)
            layer[layer[:, :, 3] == 0] = 0
            info["overlap_px"] = int(round(n))
        under = None
        if "under" in spec and tname != "jaw":
            path = paint_path(folder, spec["under"])
            if os.path.exists(path):
                under = load_rgba(path)
                if under.shape[:2] != (h, w):
                    raise ArtError("%s is %dx%d, the pack canvas is %dx%d" % (spec["under"], under.shape[1], under.shape[0], w, h))
                with open(path, "rb") as f:
                    info["sha"] = sha16(f.read())
            else:
                info["placeholder"] = True
                if "hidden_len" in spec:
                    under = blockin_legs(pack, family, rgba, flab, allowed, spec, ink_lum)
                else:
                    under = blockin_trunk(pack, family, rgba, flab, tiers, allowed, spec)
                info["sha"] = sha16(under.tobytes())
            bad = int(((under[:, :, 3] > 0) & ~allowed).sum())
            if bad:
                raise ArtError("%s: %d under-paint px are not hidden by a higher tier's solid pixels at bind (cover rule)"
                               % (spec["under"], bad))
            layer = under_over(layer, under)
            if spec.get("seam") == "paint":
                # the neighbours' seam pixels only where the stored paint leaves a gap beside the part
                fill = copy & (layer[:, :, 3] == 0)
                layer[fill] = rgba[fill]
        if tname == "jaw":
            path = paint_path(folder, spec["under"]) if "under" in spec else ""
            if path and os.path.exists(path):
                src = load_rgba(path)
                with open(path, "rb") as f:
                    info["sha"] = sha16(f.read())
                src, kstats = key_source(src, spec.get("key"))
            else:
                info["placeholder"] = True
                src = blockin_jaw()
                info["sha"] = sha16(src.tobytes())
            head = flab == idx["head"]
            muzzle = head & (np.mgrid[0:h, 0:w][0] > float(spec["tip"][1]) - pack["crop"][1] - 90)
            fur = np.median(rgba[muzzle & ~ink][:, :3], axis=0) if (muzzle & ~ink).any() else None
            inkc = np.median(rgba[muzzle & ink][:, :3], axis=0) if (muzzle & ink).any() else None
            layer, jinfo = fit_jaw(src, spec, pack["crop"], (w, h), allowed, None if info["placeholder"] else fur, inkc)
            info["fit"] = jinfo
            llab = np.where(layer[:, :, 3] > 0, idx["jaw"], 0).astype(np.uint8)
        # labels over the whole layer: nearest of the layer's own labels
        rest = (layer[:, :, 3] > 0) & (llab == 0)
        if rest.any() and (llab > 0).any():
            llab[rest] = ts.owner_map(llab)[rest]
        non = non_original(layer, rgba)
        bad = int((non & ~allowed).sum())
        if bad:
            raise ArtError("layer %s: %d new px are not hidden at bind (cover rule)" % (tname, bad))
        info["under_px"] = int(non.sum())
        if "hidden_len" in spec:
            info["hidden_len_px"] = {n: round(cp["hidden_px"], 2) for n, cp in leg_capsules(pack, family, flab, spec).items()}
            info["end_cap_px"] = round(float(spec.get("end_cap", 0.1)) * u, 2)   # units, not a share of hidden_len: the zone must not shrink with the knob
            info["lean_px"] = round(float(spec.get("lean", 0.0)) * u, 2)
            info["back_px"] = round(float(spec.get("back", 0.0)) * u, 2)
            for n, cp in leg_capsules(pack, family, flab, spec).items():
                _, _, t = capsule_mask((h, w), cp)
                mine = non & (llab == idx[n])
                if mine.any():
                    cap |= mine & (t < float(t[mine].min()) + info["end_cap_px"])
        out.append({"name": tname, "z": z, "file": tname + ".png", "rgba": layer, "lab": llab,
                    "skin": spec.get("skin", "region"), "under": non, "cap": cap, "info": info})
    return out


def rest_composite(layers, size):
    """The layers laid over each other in tier order, straight alpha (uint8 RGBA)."""
    w, h = size
    acc = np.zeros((h, w, 4), np.float32)
    for L in layers:
        p = _premul(L["rgba"])
        acc = p + acc * (1.0 - p[:, :, 3:4])
    return _unpremul(acc)


# ------------------------------------------------------------------------------ corpse

def core_stats(alpha, unit):
    """Centroid, long axis (unit vector, pointing toward +y) and extents of a silhouette and
    of its CORE (an opening by CORE_OPEN units, which strips legs and tail)."""
    sil = alpha >= 128
    r = max(int(round(CORE_OPEN * unit)), 2)
    core_ = cv2.morphologyEx(sil.astype(np.uint8), cv2.MORPH_OPEN, _ellipse(r)) > 0
    n, lab_, st, _ = cv2.connectedComponentsWithStats(core_.astype(np.uint8), 8)
    if n > 1:
        core_ = lab_ == 1 + int(np.argmax(st[1:, 4]))
    ys, xs = np.nonzero(core_ if core_.any() else sil)
    p = np.stack([xs, ys], axis=1).astype(np.float64)
    c = p.mean(axis=0)
    w_, v = np.linalg.eigh(np.cov((p - c).T))
    ax = v[:, int(np.argmax(w_))]
    if ax[1] < 0:
        ax = -ax
    ys2, xs2 = np.nonzero(sil)
    q = np.stack([xs2, ys2], axis=1).astype(np.float64) - c
    along = q @ ax
    across = q @ np.array([-ax[1], ax[0]])
    return {"centroid": c, "ax": ax, "length": float(along.max() - along.min() + 1), "lo": float(along.min()), "hi": float(along.max()),
            "across_sd": float(across.std()), "area": int(sil.sum()), "core": core_}


def tone_match(rgba, body, strength=CORPSE_TONE):
    """Moves the corpse's Lab mean toward the body's by `strength` (its lightest decile, the
    belly, is left out of the measurement)."""
    op = rgba[:, :, 3] >= 128
    bop = body[:, :, 3] >= 128
    lab_c = cv2.cvtColor(rgba[:, :, :3], cv2.COLOR_RGB2LAB).astype(np.float32)
    lab_b = cv2.cvtColor(np.ascontiguousarray(body[:, :, :3]), cv2.COLOR_RGB2LAB).astype(np.float32)
    lc = lab_c[op]
    keep = lc[:, 0] <= np.percentile(lc[:, 0], 90)
    shift = (lab_b[bop].mean(axis=0) - lc[keep].mean(axis=0)) * min(float(strength), CORPSE_TONE)
    lab_c += shift[None, None, :]
    rgb = cv2.cvtColor(np.clip(lab_c, 0, 255).astype(np.uint8), cv2.COLOR_LAB2RGB)
    out = rgba.copy()
    out[op, :3] = rgb[op]
    return out, [round(float(v), 3) for v in shift]


def palette_match(rgba, body, strength=1.0, bins=64):
    """Moves the corpse onto the body's PALETTE: lightness by rank (the corpse's darkest tenth
    takes the body's darkest tenth, and so on), and at every lightness rank the body's own a, b
    there. A mean shift (tone_match) cannot do this: a model paints the pale parts cool and
    blue-white where the painting has them warm, and one shift for the whole animal leaves the
    legs the wrong colour. Returns (rgba, [mean Lab shift])."""
    op = rgba[:, :, 3] >= 128
    bop = body[:, :, 3] >= 128
    lc = cv2.cvtColor(np.ascontiguousarray(rgba[:, :, :3]), cv2.COLOR_RGB2LAB).astype(np.float32)
    lb = cv2.cvtColor(np.ascontiguousarray(body[:, :, :3]), cv2.COLOR_RGB2LAB).astype(np.float32)
    c, b = lc[op], lb[bop]
    qs = np.linspace(0.0, 100.0, bins + 1)
    cq = np.maximum.accumulate(np.percentile(c[:, 0], qs) + np.arange(bins + 1) * 1e-4)
    bq = np.percentile(b[:, 0], qs)
    mid = (qs[:-1] + qs[1:]) / 2.0
    rank = np.interp(lc[:, :, 0], cq, qs)
    out = lc.copy()
    k = float(min(max(strength, 0.0), 1.0))
    out[:, :, 0] += (np.interp(lc[:, :, 0], cq, bq) - lc[:, :, 0]) * k
    rb = np.interp(b[:, 0], np.maximum.accumulate(bq + np.arange(bins + 1) * 1e-4), qs)
    rc = np.interp(c[:, 0], cq, qs)
    bi = np.clip((rb / 100.0 * bins).astype(int), 0, bins - 1)
    ci = np.clip((rc / 100.0 * bins).astype(int), 0, bins - 1)
    for ch in (1, 2):
        mb = np.bincount(bi, b[:, ch], bins) / np.maximum(np.bincount(bi, None, bins), 1)
        mc = np.bincount(ci, c[:, ch], bins) / np.maximum(np.bincount(ci, None, bins), 1)
        d = cv2.GaussianBlur((mb - mc).reshape(-1, 1).astype(np.float32), (0, 0), 3).reshape(-1)
        out[:, :, ch] += np.interp(rank, mid, d) * k
    rgb = cv2.cvtColor(np.clip(np.round(out), 0, 255).astype(np.uint8), cv2.COLOR_LAB2RGB)
    res = rgba.copy()
    res[op, :3] = rgb[op]
    return res, [round(float(v), 3) for v in (out[op].mean(axis=0) - c.mean(axis=0))]


def ink_share(rgba, ink_lum=75):
    op = rgba[:, :, 3] >= 128
    lum = rgba[:, :, :3].astype(np.float32).mean(axis=2)
    return float(((lum < ink_lum) & op).sum()) / max(float(op.sum()), 1.0)


def corpse_source(folder, spec):
    """The stored corpse source turned upright (the guide is landscape, head right: a quarter
    turn clockwise puts the head at the bottom like the pack) and keyed."""
    path = paint_path(folder, spec["source"])
    src = np.asarray(Image.open(path).convert("RGB"))
    src = np.ascontiguousarray(np.rot90(src, k=-1))
    rgba, stats = key_source(src, spec.get("key"))
    with open(path, "rb") as f:
        stats["sha"] = sha16(f.read())
    return rgba, stats


def place_matrix(place, root_o):
    """Source px (upright) -> pack px: a similarity that puts `anchor_src` on the root origin."""
    s = float(place["scale"])
    a = math.radians(float(place["rot_deg"]))
    c, sn = math.cos(a) * s, math.sin(a) * s
    m = np.array([[c, -sn, 0.0], [sn, c, 0.0]])
    m[:, 2] = np.array(root_o, np.float64) - m[:, :2] @ np.array(place["anchor_src"], np.float64)
    return m


def build_corpse(b, pack, body, folder):
    """(corpse RGBA cropped, block for creature.json). The source is keyed, tone-matched to the
    body, placed by the pinned similarity and cropped with a margin. `anchor` is the pack's
    root origin in corpse.png px: the engine draws the sprite at root - anchor."""
    spec = b["corpse"]
    rgba, stats = corpse_source(folder, spec)
    tone = spec.get("tone", {})
    if tone.get("mode", "mean") == "palette":
        toned, shift = palette_match(rgba, body, float(tone.get("strength", 1.0)))
    else:
        toned, shift = tone_match(rgba, body, float(tone.get("strength", CORPSE_TONE)))
    dil = False
    if ink_share(toned) < 0.75 * ink_share(body):
        # a thin outline: grow the ink rim by 1 px
        a = toned[:, :, 3]
        grown = cv2.dilate(a, np.ones((3, 3), np.uint8))
        ring = (grown > 0) & (a < 128)
        ink_c = np.median(toned[(a >= 128) & (toned[:, :, :3].mean(axis=2) < 75)][:, :3], axis=0)
        toned[ring, :3] = np.round(ink_c).astype(np.uint8)
        toned[:, :, 3] = np.maximum(a, grown)
        dil = True
    root = pack["frames"]["root"]["o"]
    m = place_matrix(spec["place"], root)
    # the pack-space box the placed source lands in
    hs, ws = toned.shape[:2]
    ys, xs = np.nonzero(toned[:, :, 3] > 0)
    pts = np.stack([xs, ys, np.ones_like(xs)], axis=1).astype(np.float64) @ m.T
    x0 = int(math.floor(pts[:, 0].min())) - CORPSE_MARGIN
    y0 = int(math.floor(pts[:, 1].min())) - CORPSE_MARGIN
    x1 = int(math.ceil(pts[:, 0].max())) + 1 + CORPSE_MARGIN
    y1 = int(math.ceil(pts[:, 1].max())) + 1 + CORPSE_MARGIN
    m2 = m.copy()
    m2[:, 2] -= (x0, y0)
    s = float(spec["place"]["scale"])
    out = warp_rgba(toned, m2, (x1 - x0, y1 - y0), cv2.INTER_AREA if s < 0.999 else cv2.INTER_LANCZOS4)
    if s < 0.999:
        # INTER_AREA is not honoured by warpAffine: low-pass first, then Lanczos
        k = 1.0 / s
        blur = cv2.GaussianBlur(_premul(toned), (0, 0), max(0.5 * (k - 1.0) + 0.3, 0.3))
        out = _unpremul(cv2.warpAffine(blur, m2, (x1 - x0, y1 - y0), flags=cv2.INTER_LANCZOS4,
                                       borderMode=cv2.BORDER_CONSTANT, borderValue=0))
    # one piece: specks the key left beside the animal go
    n_, lab_, st_, _c = cv2.connectedComponentsWithStats((out[:, :, 3] >= 128).astype(np.uint8), 4)
    if n_ > 2:
        big = 1 + int(np.argmax(st_[1:, cv2.CC_STAT_AREA]))
        stray = cv2.dilate(((lab_ != big) & (lab_ > 0)).astype(np.uint8), np.ones((5, 5), np.uint8)) > 0
        keep = cv2.dilate((lab_ == big).astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
        out[stray & ~keep] = 0
        out[(lab_ != big) & (lab_ > 0)] = 0
    anchor = [round(float(root[0]) - x0, 2), round(float(root[1]) - y0, 2)]
    u = float(pack["unit"])
    cs_ = core_stats(out[:, :, 3], u)
    hull = cv2.convexHull(np.stack(np.nonzero(out[:, :, 3] >= 128)[::-1], axis=1).astype(np.int32))
    hull = cv2.approxPolyDP(hull, 3.0, True).reshape(-1, 2)
    rect = cv2.minAreaRect(np.stack(np.nonzero(out[:, :, 3] >= 128)[::-1], axis=1).astype(np.float32))
    block = {"art": "corpse.png", "size": [x1 - x0, y1 - y0], "anchor": anchor, "rot": 0, "fall": spec.get("fall", "left"),
             "mirror": "flip_x", "handoff": spec["handoff"],
             "key": {k_: v for k_, v in stats.items() if k_ != "sha"},
             "tone_shift_lab": shift, "rim_dilated": dil,
             "area_ratio": round(cs_["area"] / float(max(int((body[:, :, 3] >= 128).sum()), 1)), 4),
             "footprint": {"center": [round(float(rect[0][0]) - anchor[0], 2), round(float(rect[0][1]) - anchor[1], 2)],
                           "half": [round(float(rect[1][0]) / 2.0, 2), round(float(rect[1][1]) / 2.0, 2)],
                           "rot": round(float(rect[2]), 2),
                           "hull": [[int(p[0]) - int(round(anchor[0])), int(p[1]) - int(round(anchor[1]))] for p in hull]},
             "tint_hint": 0.5, "source_sha": stats["sha"]}
    return out, block
