"""Mesh skinning for the animated rig: the REFERENCE (docs/design/rig2_skinning.md).

    python -m tools.rigkit.skin --all                      bake every pack with its own labels.png
    python -m tools.rigkit.skin <race>[/<variant>] ...     only these
    python -m tools.rigkit.skin --check [targets]          verify, write nothing
    python -m tools.rigkit.skin export-fixture             tests/fixtures/rig2_skin_fixture.json

The arms, the shoulder bands of the trunk and every soft garment are drawn as meshes whose
vertices blend linearly between the posed frame transforms of pose.fk (torso, upperarm_s,
forearm_s, hand_s). This file is the arithmetic; Characters/rig2/rig_skin.gd is to be its twin.

Adds ONE key to a pack's race.json and touches nothing else in it:

    skinning  {"version", "labels_sha", "tune", "field", "mesh", "lift"}

    (The design page calls the block "skin". race.json already has a "skin" key, the skin
    colour ramp, so the block is stored as "skinning".)

    tune    {"b_in", "b_out", "b_el", "b_wr"}: band half-widths in limb half-thicknesses; the
            per-pack knob, kept across rebuilds (edit it in the file and re-run).
    field   the chain coordinate c (0 trunk, 1 upper arm, 2 forearm, 3 hand) on a FIELD_STEP
            grid: {"x0", "y0", "step", "nx", "ny", "data"}; data = base64 of nx*ny little-endian
            uint16, row-major, c * C_SCALE.
    mesh    the body's skin mesh: {"xs", "ys"} grid lines (pack px), "cells" [[i, j]] row-major
            (deforming cells M0 plus a rigid one-cell ring), "core" [[j, i0, i1]] = M0 as row
            runs, the rectangles cut out of Body and Bare in animated mode.
    lift    {side: {"upper": t, "fore": t}}: the two straight lines per arm (distance along the
            limb axis from its joint) where a mesh is split into draw tiers.
    low_hair  only on a pack that has any (see _low_hair): {"step", "runs"}, a cut-out in
            race.json "parts" form (pack px). The cells of the `head` overlay that hold hair
            lying loose beside an arm, apart from the head. In animated mode they leave the Head
            (and the Hair under a helm) and are drawn as "HairLow": on the torso, at the body's
            z straight after Body and Bare and BEFORE the trunk skin (anim_sheet.ORD_LOW_HAIR,
            RigCharacter.setup), so under the skin mesh, under every garment and under the arms.

SPACE   pack pixels, +Y down, as pose.py.
"""
import base64
import hashlib
import json
import math
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import anim_parts, core, pose
from .derive import PART_REACH, label_masks

KEY = "skinning"
VERSION = 1
SIDES = ("l", "r")
DEFAULT_TUNE = {"b_in": 0.45, "b_out": 1.10, "b_el": 0.60, "b_wr": 0.45}
SH_OUT_MAX = 0.45         # shoulder band, far side: at most this share of the upper arm's length
JOINT_MAX = 0.30          # elbow and wrist bands: at most this share of the limb they lie on
FIELD_STEP = 8
FIELD_MARGIN = 64
R_EXT = 1.5               # field outside the silhouette dies this many upper-arm ly from the arm
HARMONIC_PASSES = 400
C_SCALE = 10000
SKIN_STEP = 12
LINE_SNAP = 2.0           # a regular grid line this close to a forced line is dropped
ALPHA_MIN = 8
GARMENT_CELL = 18.0
GARMENT_K_MAX = 4
CLIP_EPS = 1e-4
MIN_RIGID = 4.0           # px of rigid zone a limb must keep between its two bands
SHOULDER_STEPS = 4        # deform(): the shoulder band turns through this many equal steps
SHOULDER_RHO_MIN = 0.5    # ... and shrinks toward its joint as linear blending would, but never below this
FIT_RIGID = 8.0           # bands on a short limb are narrowed until its rigid zone is this long
SHRINK_STEP = 0.85
SHRINK_TRIES = 16
FOREIGN = "over_garment"  # label that is neither trunk nor arm for the field and the mesh
# Labels that are not part of the arm chain OR of the trunk's skin: the head (hair, horns, ears,
# a hat: all drawn rigid by the Head sprite, the mesh under them draws bare.png) and over-garment
# anatomy (wings, tail coils, fins: drawn rigid by their own overlay). For the field they are
# OUTSIDE the silhouette: wherever one of them lies against an arm (long hair or a wing under
# the upper arm, an ear or a horn over the shoulder) the arm's value runs on into it and fades,
# instead of dropping to 0 on the label boundary. A drop inside one mesh cell smears that cell
# into a spike when the arm turns, and tears a sleeve whose hem lies over the hair.
RIGID_LABELS = ("face", "hair", FOREIGN)
FADE_MIN = 4.0 * SKIN_STEP    # px: the fade outside the silhouette never starts inside the first mesh cell
ANCHOR_CLEAR = 2.0 * SKIN_STEP    # px an anchored (hidden trunk) pixel keeps from the arm labels
WR_PAD = 4.0              # px: the wrist ramp is complete this far BEFORE the wrist seam (see _bands)
HAND_RIM = 3              # px of the hand cut-out, next to the forearm, that the body mesh keeps
WRIST_LOOK = 6            # px of forearm before the hand cut-out that give the wrist's width
SKIN_MODES = ("soft", "rigid", "pieces")
LOW_HAIR_STEP = 2         # px: the cell grid of the low_hair cut-out
LOW_HAIR_MIN = 400        # px: a loose lock smaller than this stays with the head
LOW_HAIR_TOUCH = 40       # px of the lock that must lie against an arm label (7 px dilation)
LOW_HAIR_GROW = 3         # px the lock is grown by, so the overlay's feathered edge goes with it


class SkinError(Exception):
    pass


CAPSULE_SPAN = (0.10, 0.50)   # the stretch of the upper arm (shares of its length) the shoulder's thickness is read on
CAPSULE_PCT = 90.0            # percentile of the arm's reach across its axis over that stretch


def shoulder_capsule(frames, masks, shape):
    """Bool mask (h, w): each upper arm as a capsule (a straight band with round ends) from the
    shoulder joint to the elbow. The band is as wide as the painted arm is near the shoulder: its
    back and front edges are the upper-arm label's reach across the frame's axis on the stretch
    CAPSULE_SPAN (the CAPSULE_PCT percentile of the per-column reach, each side on its own: the
    joint rarely lies on the arm's middle), never less than the frame's own half-thickness.

    Where hair, an ear or a horn lies over a shoulder the painting has no skin.
    build_race.bare_patch paints this capsule as skin there (the part of it the head labels
    hide), and _body_cells takes those pixels into the skin mesh, so a shoulder that turns out
    from under the head is skin, not a notch between the arm and whatever is worn on the trunk.
    Never on a loose lock (below): that hair is under the arm, not over it."""
    h, w = shape
    out = np.zeros((h, w), bool)
    yy, xx = np.mgrid[0:h, 0:w]
    for s in SIDES:
        f = frames.get("upperarm_" + s)
        if f is None:
            continue
        ox, oy, ax, ay = float(f["o"][0]), float(f["o"][1]), float(f["ax"][0]), float(f["ax"][1])
        lx, ly = float(f["lx"]), core.half(f)
        dx, dy = xx + 0.5 - ox, yy + 0.5 - oy
        t, v = dx * ax + dy * ay, dy * ax - dx * ay
        lo = hi = ly
        up = masks.get("upperarm_" + s)
        if up is not None:
            sel = up & (t > CAPSULE_SPAN[0] * lx) & (t < CAPSULE_SPAN[1] * lx)
            if sel.any():
                col = np.round(t[sel]).astype(int)
                vs = v[sel]
                cols = np.unique(col)
                lo = max(ly, float(np.percentile([-vs[col == c].min() for c in cols], CAPSULE_PCT)))
                hi = max(ly, float(np.percentile([vs[col == c].max() for c in cols], CAPSULE_PCT)))
        mid, r = (hi - lo) * 0.5, (hi + lo) * 0.5
        tc = np.clip(t, 0.0, lx)
        out |= np.hypot(t - tc, v - mid) <= r
    # A LOOSE lock (loose_hair: hair painted sideways under the T-posed arm) hides nothing. It is
    # drawn UNDER the skin mesh (HairLow), so skin painted on it would lie on top of the hair at
    # bind and swing out with the arm as a flat flap (mephistkin_female, whose capsule is as deep
    # in front as her armpit and so ran the whole length of the hair wing under the arm).
    return out & ~loose_hair(masks, frames, shape)


# ------------------------------------------------------------------ the field (offline)

def _union(masks, names, shape):
    out = np.zeros(shape, bool)
    for n in names:
        if n in masks:
            out |= masks[n]
    return out


def _bands(frames, side, tune):
    """{joint: (b_in, b_out)} in pack px (design 4.2)."""
    fu, ff = frames["upperarm_" + side], frames["forearm_" + side]
    lxu, lyu, lxf, lyf = float(fu["lx"]), core.half(fu), float(ff["lx"]), core.half(ff)
    # The wrist band lies wholly on the forearm and is complete WR_PAD px before the seam: the
    # open hand is a rigid cut-out that starts on the seam, so every mesh vertex at or beyond the
    # cut must be exactly on the hand's transform or a slit opens between the two when the wrist
    # bends. (A band centred on the seam left the mesh under the hand half on the forearm.)
    wr = min(tune["b_wr"] * lyf, JOINT_MAX * lxf) + tune["b_wr"] * lyf
    return {"sh": (tune["b_in"] * lyu, min(tune["b_out"] * lyu, SH_OUT_MAX * lxu)),
            "el": (min(tune["b_el"] * lyf, JOINT_MAX * lxu), min(tune["b_el"] * lyf, JOINT_MAX * lxf)),
            "wr": (min(wr, 2.0 * JOINT_MAX * lxf) + WR_PAD, -WR_PAD)}


def _seams(masks, side, shape):
    """{joint: bool seam set}: far-label pixels that touch the near label (derive._seam's touch
    set, 7 px elliptical dilation)."""
    arm = ["upperarm_" + side, "forearm_" + side, "hand_" + side]
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
    out = {}
    # The shoulder's near label is the trunk alone: over-garment anatomy often lies along an arm
    # (a naga's tail coil under the upper arm) and is no seam.
    for joint, far, near in (("sh", arm, ["body"]), ("el", arm[1:], arm[:1]), ("wr", arm[2:], arm[1:2])):
        farm = _union(masks, far, shape)
        nearm = _union(masks, near, shape)
        seam = farm & (cv2.dilate(nearm.astype(np.uint8), k) > 0)
        if joint == "sh" and int(seam.sum()) < 3:
            # the arm does not touch the trunk at all (hair or a fin over the shoulder)
            other = _union(masks, [n for n in masks if n not in arm], shape)
            seam = farm & (cv2.dilate(other.astype(np.uint8), k) > 0)
        if int(seam.sum()) < 3:
            raise SkinError("no %s seam on side %s (labels do not touch)" % (joint, side))
        out[joint] = seam
    return out


def _lift(frames, side, seams, bands):
    """(t_upper, t_fore, rigid zone upper, rigid zone fore): design 4.6."""
    fu, ff, fh = frames["upperarm_" + side], frames["forearm_" + side], frames["hand_" + side]

    def along(seam, f, ax):
        ys, xs = np.nonzero(seam)
        return (xs + 0.5 - float(f["o"][0])) * float(ax[0]) + (ys + 0.5 - float(f["o"][1])) * float(ax[1])

    a = float(along(seams["sh"], fu, fu["ax"]).max()) + bands["sh"][1]
    b = float(fu["lx"]) - bands["el"][0] - float(np.abs(along(seams["el"], ff, fu["ax"])).max())
    a2 = float(along(seams["el"], ff, ff["ax"]).max()) + bands["el"][1]
    b2 = float(ff["lx"]) - bands["wr"][0] - float(np.abs(along(seams["wr"], fh, ff["ax"])).max())
    return (a + b) * 0.5, (a2 + b2) * 0.5, b - a, b2 - a2


def _field(lab, frames, tune):
    """(grid dict, lift, info) for one pack."""
    masks = label_masks(lab)
    h, w = lab.shape[:2]
    idx, dist, names = anim_parts._nearest_label(masks)
    sil = dist <= PART_REACH
    # Over-garment anatomy (a tail coil lying along an arm) is rigid and drawn again by its own
    # overlay: for the field it is OUTSIDE the silhouette, so the arm's value runs on into it
    # instead of jumping to 0 inside one mesh cell (which smears the cell into a wedge).
    # The same holds for the head's labels (RIGID_LABELS).
    hidden = sil & np.isin(idx, [names.index(n) for n in RIGID_LABELS if n in names])
    sil = sil & ~hidden
    anchor = np.zeros((h, w), bool)
    tor = frames["torso"]
    yy, xx = np.mgrid[0:h, 0:w]
    right = ((xx + 0.5 - float(tor["o"][0])) * float(tor["ax"][0]) + (yy + 0.5 - float(tor["o"][1])) * float(tor["ax"][1])) >= 0
    c = np.zeros((h, w), np.float64)
    lift = {}
    info = {"overlap_px": 0, "rigid": {}, "seam_off": {}, "bands": {}, "shrink": {}}
    lyu = []
    for side in SIDES:
        if not pose.has_arm(frames, side):
            raise SkinError("pack has no arm frames on side %s" % side)
        arm = ["upperarm_" + side, "forearm_" + side, "hand_" + side]
        for n in arm:
            if n not in masks:
                raise SkinError("label map has no %r region" % n)
        bands = _bands(frames, side, tune)
        seams = _seams(masks, side, (h, w))
        # a short limb: narrow the two bands on it until a rigid zone is left for the lift line
        shrink = [1.0, 1.0]
        for _ in range(SHRINK_TRIES):
            _, _, zu, zf = _lift(frames, side, seams, bands)
            if zu >= FIT_RIGID and zf >= FIT_RIGID:
                break
            if zu < FIT_RIGID:
                shrink[0] *= SHRINK_STEP
                bands["sh"] = (bands["sh"][0], bands["sh"][1] * SHRINK_STEP)
                bands["el"] = (bands["el"][0] * SHRINK_STEP, bands["el"][1])
            if zf < FIT_RIGID:
                shrink[1] *= SHRINK_STEP
                bands["el"] = (bands["el"][0], bands["el"][1] * SHRINK_STEP)
                bands["wr"] = (bands["wr"][0] * SHRINK_STEP, bands["wr"][1])
        info["shrink"][side] = (round(shrink[0], 3), round(shrink[1], 3))
        g = {}
        for joint, far in (("sh", arm), ("el", arm[1:]), ("wr", arm[2:])):
            d = cv2.distanceTransform((~seams[joint]).astype(np.uint8), cv2.DIST_L2, 5).astype(np.float64)
            is_far = np.isin(idx, [names.index(n) for n in far if n in names])
            g[joint] = core.smoothstep(-bands[joint][0], bands[joint][1], np.where(is_far, d, -d))
        on_arm = np.isin(idx, [names.index(n) for n in arm if n in names])
        g["el"] = g["el"] * on_arm
        g["wr"] = g["wr"] * on_arm
        mine = sil & (right if side == "r" else ~right)
        info["overlap_px"] += int((mine & (((g["el"] > 0) & (g["sh"] < 1)) | ((g["wr"] > 0) & (g["el"] < 1)))).sum())
        c = np.where(mine, g["sh"] + g["el"] + g["wr"], c)
        # What a head hides inboard of the shoulder joint is trunk: those pixels are held at 0,
        # so a big head of hair (or a hat) over narrow shoulders does not hand the hidden chest
        # to the arms. "Inboard" = behind the plane through the joint across the arm, by the
        # band's trunk side. Hidden pixels outboard of it take the arm's value by extension.
        fu = frames["upperarm_" + side]
        along = (xx + 0.5 - float(fu["o"][0])) * float(fu["ax"][0]) + (yy + 0.5 - float(fu["o"][1])) * float(fu["ax"][1])
        # Not next to the arm itself, though: an arm label that reaches inboard over the joint
        # must not meet a 0 on its own edge (that is the drop this whole rule exists to avoid).
        far = cv2.distanceTransform((~_union(masks, arm, (h, w))).astype(np.uint8), cv2.DIST_L2, 5) > max(bands["sh"][0], ANCHOR_CLEAR)
        anchor |= hidden & (right if side == "r" else ~right) & (along <= -bands["sh"][0]) & far
        tu, tf, zu, zf = _lift(frames, side, seams, bands)
        lift[side] = {"upper": round(tu, 2), "fore": round(tf, 2)}
        info["rigid"][side] = (round(zu, 1), round(zf, 1))
        ys, xs = np.nonzero(seams["sh"])
        # how far the seam lies from the joint ALONG the arm (an arm that meets the trunk at its
        # elbow or its hand has the wrong seam). Across the arm it may lie anywhere: on a pack
        # whose head hides the back of the arm's root, the arm meets the visible trunk along its
        # front edge only, and build_race.shoulders_on_midline has put the joint in the arm's
        # middle, up to the arm's whole thickness from that seam.
        fj = frames["upperarm_" + side]
        ju = fj["o"]
        info["seam_off"][side] = abs((xs.mean() + 0.5 - ju[0]) * float(fj["ax"][0]) + (ys.mean() + 0.5 - ju[1]) * float(fj["ax"][1])) / core.half(fj)
        info["bands"][side] = {k: (round(v[0], 1), round(v[1], 1)) for k, v in bands.items()}
        lyu.append(core.half(frames["upperarm_" + side]))
    # the node grid
    x0 = y0 = -FIELD_MARGIN
    nx = int(math.ceil((w + 2 * FIELD_MARGIN) / float(FIELD_STEP))) + 1
    ny = int(math.ceil((h + 2 * FIELD_MARGIN) / float(FIELD_STEP))) + 1
    gx = x0 + FIELD_STEP * np.arange(nx)
    gy = y0 + FIELD_STEP * np.arange(ny)
    inx = (gx >= 0) & (gx <= w)
    iny = (gy >= 0) & (gy <= h)
    px = np.clip(gx, 0, w - 1)
    py = np.clip(gy, 0, h - 1)
    sil = sil | anchor
    node_sil = sil[np.ix_(py, px)] & iny[:, None] & inx[None, :]
    node_c = np.where(node_sil, c[np.ix_(py, px)], 0.0)
    if not node_sil.any():
        raise SkinError("empty silhouette")
    # harmonic extension: start from the nearest silhouette node, relax with those held fixed
    _, lab_near = cv2.distanceTransformWithLabels((~node_sil).astype(np.uint8), cv2.DIST_L2, 5,
                                                  labelType=cv2.DIST_LABEL_PIXEL)
    lut = np.zeros(int(lab_near.max()) + 1, np.float64)
    lut[lab_near[node_sil]] = node_c[node_sil]
    f = lut[lab_near]
    for _ in range(HARMONIC_PASSES):
        f = cv2.blur(f, (3, 3), borderType=cv2.BORDER_REPLICATE)
        f[node_sil] = node_c[node_sil]
    # fade away from the arm so nothing creeps along the trunk outline
    src = node_sil & (node_c > 0)
    d = cv2.distanceTransform((~src).astype(np.uint8), cv2.DIST_L2, 5).astype(np.float64) * FIELD_STEP
    r = max(R_EXT * float(np.mean(lyu)), FADE_MIN)
    # A sleeve side that build_race.sleeve_reach has widened hangs that much further from the
    # arm: the field must still be whole under its hem, or the hem's vertices stay on the trunk
    # while the cloth next to them turns with the arm (edges stretched 150-fold on goblin_female).
    wide = [max(float(f["ly"]), float(f.get("ly_neg", f["ly"]))) for f in (frames["upperarm_" + s] for s in SIDES)
            if float(f.get("ly_neg", f["ly"])) != float(f["ly"])]
    if wide:
        r = max(r, R_EXT * max(wide))
    f = np.where(node_sil, f, f * (1.0 - core.smoothstep(0.5 * r, r, d)))
    q = np.clip(np.round(f * C_SCALE), 0, 65535).astype("<u2")
    grid = {"x0": x0, "y0": y0, "step": FIELD_STEP, "nx": nx, "ny": ny,
            "data": base64.b64encode(q.tobytes()).decode("ascii")}
    return grid, lift, info


def _low_hair(lab, frames):
    """The low_hair cut-out, or None. The Head sprite is static art drawn over everything. Hair
    that the painter laid out sideways under the T-posed arms, as a blob of its own that does not
    touch the head (mephistkin_female's two hair wings), then lies ON TOP of the arm as soon as
    the arm swings over it, and a sleeve reads as cut off where it runs under the hair. Such a
    blob is hair on the back: head-label pixels in a connected piece that does not hold the head
    frame's centre, of at least LOW_HAIR_MIN px, with at least LOW_HAIR_TOUCH px against an arm
    label. Cells (LOW_HAIR_STEP px) that hold a pixel within LOW_HAIR_GROW px of such a blob and
    no nearer to the rest of the head."""
    masks = label_masks(lab)
    h, w = lab.shape[:2]
    low = loose_hair(masks, frames, (h, w))
    if not low.any():
        return None
    head = _union(masks, ("face", "hair"), (h, w))
    d_low = cv2.distanceTransform((~low).astype(np.uint8), cv2.DIST_L2, 5)
    rest = head & ~low
    d_rest = cv2.distanceTransform((~rest).astype(np.uint8), cv2.DIST_L2, 5) if rest.any() else np.full((h, w), 1e9, np.float32)
    reg = (d_low <= LOW_HAIR_GROW) & (d_low < d_rest)
    # never outside the `head` overlay's rectangle (the head label's box): nothing is painted there
    ys, xs = np.nonzero(head)
    box = np.zeros((h, w), bool)
    box[int(ys.min()):int(ys.max()) + 1, int(xs.min()):int(xs.max()) + 1] = True
    reg &= box
    st = LOW_HAIR_STEP
    ny, nx = -(-h // st), -(-w // st)
    pad = np.zeros((ny * st, nx * st), bool)
    pad[:h, :w] = reg
    return {"step": st, "runs": anim_parts._runs(pad.reshape(ny, st, nx, st).any(axis=(1, 3)))}


def loose_hair(masks, frames, shape):
    """Bool mask (h, w) of the loose locks (see _low_hair); all False when the pack has none."""
    h, w = shape
    low = np.zeros((h, w), bool)
    head = _union(masks, ("face", "hair"), (h, w))
    if not head.any() or "head" not in frames or "hair" not in masks:
        return low
    n, cc = cv2.connectedComponents(head.astype(np.uint8), connectivity=8)
    hx = int(min(max(round(float(frames["head"]["o"][0])), 0), w - 1))
    hy = int(min(max(round(float(frames["head"]["o"][1])), 0), h - 1))
    main = int(cc[hy, hx])
    if main == 0:
        main = 1 + int(np.argmax(np.bincount(cc.ravel())[1:]))
    arm = _union(masks, [m for m in masks if m.startswith(("upperarm_", "forearm_", "hand_"))], (h, w))
    near = cv2.dilate(arm.astype(np.uint8), cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))) > 0
    for i in range(1, n):
        blob = cc == i
        if i != main and int(blob.sum()) >= LOW_HAIR_MIN and int((blob & near).sum()) >= LOW_HAIR_TOUCH \
                and not (blob & masks.get("face", np.zeros((h, w), bool))).any():
            low |= blob
    return low


def low_hair_mask(block, shape):
    """The low_hair cells as a bool mask of `shape` (h, w) pack px; all False without the key."""
    m = np.zeros(shape, bool)
    part = (block or {}).get("low_hair")
    if part:
        for x0, y0, x1, y1 in core.part_quads(part, 0.0):
            m[max(int(y0), 0):max(int(y1), 0), max(int(x0), 0):max(int(x1), 0)] = True
    return m


_FIELD_CACHE = {}


def field_array(block):
    """The stored field as a (ny, nx) float array of c."""
    f = block["field"]
    key = (f["nx"], f["ny"], hashlib.sha1(f["data"].encode("ascii")).hexdigest())
    if key not in _FIELD_CACHE:
        raw = np.frombuffer(base64.b64decode(f["data"]), dtype="<u2")
        _FIELD_CACHE[key] = raw.reshape(int(f["ny"]), int(f["nx"])).astype(np.float64) / C_SCALE
    return _FIELD_CACHE[key]


def sample_c(block, pts):
    """The chain coordinate at pack points (N, 2): bilinear, clamped to the grid (design 4.4)."""
    f = block["field"]
    arr = field_array(block)
    nx, ny = int(f["nx"]), int(f["ny"])
    pts = np.asarray(pts, float).reshape(-1, 2)
    fx = np.clip((pts[:, 0] - f["x0"]) / float(f["step"]), 0.0, nx - 1.0)
    fy = np.clip((pts[:, 1] - f["y0"]) / float(f["step"]), 0.0, ny - 1.0)
    i = np.minimum(np.floor(fx).astype(int), nx - 2)
    j = np.minimum(np.floor(fy).astype(int), ny - 2)
    tx, ty = fx - i, fy - j
    return ((arr[j, i] * (1 - tx) + arr[j, i + 1] * tx) * (1 - ty)
            + (arr[j + 1, i] * (1 - tx) + arr[j + 1, i + 1] * tx) * ty)


def side_of(frames, pts):
    """0 = l, 1 = r per point: which arm chain a vertex blends toward (design 4.1)."""
    tor = frames["torso"]
    pts = np.asarray(pts, float).reshape(-1, 2)
    d = (pts[:, 0] - float(tor["o"][0])) * float(tor["ax"][0]) + (pts[:, 1] - float(tor["o"][1])) * float(tor["ax"][1])
    return (d >= 0).astype(np.uint8)


def weights(frames, pts, c):
    """(side[N] 0/1, W[N, 4]) over (torso, upperarm_s, forearm_s, hand_s)."""
    c = np.asarray(c, float)
    g_sh = np.clip(c, 0.0, 1.0)
    g_el = np.clip(c - 1.0, 0.0, 1.0)
    g_wr = np.clip(c - 2.0, 0.0, 1.0)
    W = np.stack([1.0 - g_sh, g_sh * (1.0 - g_el), g_sh * g_el * (1.0 - g_wr), g_sh * g_el * g_wr], axis=1)
    return side_of(frames, pts), W


def joints(frames):
    """{side: (x, y)}: the bind shoulder joints (pack px) deform() turns the shoulder band
    about; a side without an upper arm is left out."""
    return {sn: (float(frames["upperarm_" + sn]["o"][0]), float(frames["upperarm_" + sn]["o"][1]))
            for sn in SIDES if ("upperarm_" + sn) in frames}


def _angle(a):
    return math.degrees(math.atan2(a[1], a[0]))


def shoulder_frames(affines, side, joint):
    """The SHOULDER_STEPS - 1 in-between frames of one side's shoulder band
    (docs/design/rig2_skinning.md 9.1): frame k (f = k / SHOULDER_STEPS) is turned f of the
    way from the torso to the upper arm about the shoulder joint, its stretch (the torso's
    scale, the arm's foreshortening) mixed linearly and scaled by rho = |(1 - f) + f e^(i phi)|,
    the shrink linear blending gives there, floored at SHOULDER_RHO_MIN: up to ~120 degrees
    (rest, the one-handed clips) the band moves as with linear blending (within ~1 game px);
    past that it no longer collapses onto the joint. The turn is read off pose.fk's "shoulder_<side>" frame (the torso turned by
    half the arm's turn), so an arm turned past 180 degrees (a two-handed grip folds the off
    arm across the chest by ~190) turns its band the way the arm went. None when the pose
    has no shoulder_<side> frame (the band then blends linearly, which is what
    RigSkin.bone_xforms' straight in-betweens give); a missing torso or upper arm is the
    identity."""
    sh = affines.get("shoulder_" + side)
    if sh is None or joint is None:
        return None
    t = affines.get("torso", pose.identity())
    up = affines.get("upperarm_" + side, pose.identity())
    th_t = _angle(t)
    half = (_angle(sh) - th_t + 180.0) % 360.0 - 180.0
    th_u = th_t + 2.0 * half
    st = pose.mul_m(pose.rot_m(-th_t), t[:4])
    su = pose.mul_m(pose.rot_m(-th_u), up[:4])
    p = pose.apply(t, joint)
    out = []
    phi = math.radians(2.0 * half)
    for k in range(1, SHOULDER_STEPS):
        f = k / float(SHOULDER_STEPS)
        rho = max(math.hypot((1.0 - f) + f * math.cos(phi), f * math.sin(phi)), SHOULDER_RHO_MIN)
        mix = tuple(rho * ((1.0 - f) * st[i] + f * su[i]) for i in range(4))
        out.append(pose.about(pose.mul_m(pose.rot_m(th_t + f * 2.0 * half), mix), joint, p))
    return out


def deform(affines, verts, side, W, joints=None):
    """Skinning: v' = sum_i W_i * M_i(v) over the four frames of the vertex's side (linear
    blend), except across the SHOULDER band: with `joints` (joints(frames), in the space of
    `verts`) a vertex between the torso and the upper arm (W_torso and W_upper both > 0)
    blends between the two of shoulder_frames' chain [torso, in-betweens, upper arm] its
    upper-arm weight falls between (w_u * SHOULDER_STEPS). Linear blending of two frames
    turned ~180 degrees apart collapses the band's middle onto the joint (the shoulder reads
    as torn off); the chain keeps every step under 1/SHOULDER_STEPS of the turn.
    `affines` = pose.fk output; a frame the pose lacks is the identity."""
    verts = np.asarray(verts, float)
    out = np.zeros_like(verts)
    for s, sn in enumerate(SIDES):
        sel = side == s
        if not sel.any():
            continue
        v = verts[sel]
        w = W[sel]
        acc = np.zeros_like(v)
        chain = shoulder_frames(affines, sn, (joints or {}).get(sn))
        both = (w[:, 0] > 0.0) & (w[:, 1] > 0.0) if chain is not None else np.zeros(len(v), bool)
        for k, name in enumerate(("torso", "upperarm_" + sn, "forearm_" + sn, "hand_" + sn)):
            wk = np.where(both, 0.0, w[:, k]) if k < 2 else w[:, k]
            acc += wk[:, None] * _apply(affines.get(name, pose.identity()), v)
        if both.any():
            chain = [affines.get("torso", pose.identity())] + chain + [affines.get("upperarm_" + sn, pose.identity())]
            u = w[:, 1] * SHOULDER_STEPS
            seg = np.clip(np.floor(u).astype(int), 0, SHOULDER_STEPS - 1)
            fr = u - seg
            for j in range(SHOULDER_STEPS):
                m = both & (seg == j)
                if m.any():
                    acc[m] += (1.0 - fr[m])[:, None] * _apply(chain[j], v[m]) + fr[m][:, None] * _apply(chain[j + 1], v[m])
        out[sel] = acc
    return out


def _apply(a, v):
    return np.stack([a[0] * v[:, 0] + a[2] * v[:, 1] + a[4], a[1] * v[:, 0] + a[3] * v[:, 1] + a[5]], axis=1)


# ------------------------------------------------------------------ lift lines and tiers

def lift_lines(frames, block):
    """[(upper line, fore line)] per side; a line is (ox, oy, ax, ay, t): beyond it means
    (p - o) . a > t."""
    out = []
    for s in SIDES:
        fu, ff = frames["upperarm_" + s], frames["forearm_" + s]
        lt = block["lift"][s]
        out.append(((float(fu["o"][0]), float(fu["o"][1]), float(fu["ax"][0]), float(fu["ax"][1]), float(lt["upper"])),
                    (float(ff["o"][0]), float(ff["o"][1]), float(ff["ax"][0]), float(ff["ax"][1]), float(lt["fore"]))))
    return out


def _clip(verts, uvs, c, tris, line, c_on_line):
    """Split triangles along one line (design 5.3). Returns (before, beyond) triangle lists;
    appends new vertices to the three lists in place."""
    ox, oy, ax, ay, t = line
    d = [(v[0] - ox) * ax + (v[1] - oy) * ay - t for v in verts]
    pos = [(x > 0.0) or (abs(x) < CLIP_EPS) for x in d]
    made = {}

    def cut(a, b):
        key = (a, b) if a < b else (b, a)
        if key not in made:
            k = d[a] / (d[a] - d[b])
            verts.append((verts[a][0] + (verts[b][0] - verts[a][0]) * k, verts[a][1] + (verts[b][1] - verts[a][1]) * k))
            uvs.append((uvs[a][0] + (uvs[b][0] - uvs[a][0]) * k, uvs[a][1] + (uvs[b][1] - uvs[a][1]) * k))
            c.append(c_on_line)
            d.append(0.0)
            pos.append(True)
            made[key] = len(verts) - 1
        return made[key]

    before, beyond = [], []
    for tri in tris:
        n = pos[tri[0]] + pos[tri[1]] + pos[tri[2]]
        if n == 3:
            beyond.append(tuple(tri))
        elif n == 0:
            before.append(tuple(tri))
        else:
            want = n == 1                       # the lone corner is the positive one
            i = [k for k in range(3) if pos[tri[k]] == want][0]
            a, b, e = tri[i], tri[(i + 1) % 3], tri[(i + 2) % 3]
            ab, ea = cut(a, b), cut(e, a)
            (beyond if want else before).append((a, ab, ea))
            rest = before if want else beyond
            rest.append((ab, b, e))
            rest.append((ab, e, ea))
    return before, beyond


def clip_tiers(verts, uvs, c, tris, lines):
    """Split a mesh into the three draw tiers along the lift lines of both sides.
    Returns (verts[N', 2], uvs[N', 2], c[N'], [tris0, tris1, tris2]). New vertices on an upper
    line get c = 1, on a fore line c = 2 (one frame, so the line stays straight). Each tier is
    ordered by ascending summed c of its corners (stable), so a shoulder cap draws over the chest
    and a forearm over the upper arm."""
    V = [tuple(map(float, v)) for v in np.asarray(verts, float)]
    U = [tuple(map(float, v)) for v in np.asarray(uvs, float)]
    C = [float(x) for x in np.asarray(c, float)]
    t0 = [tuple(int(k) for k in t) for t in tris]
    t1, t2 = [], []
    for upper, fore in lines:
        t0, beyond = _clip(V, U, C, t0, upper, 1.0)
        mid, far = _clip(V, U, C, beyond, fore, 2.0)
        t1 += mid
        t2 += far
    cq = [int(round(x * C_SCALE)) for x in C]
    tiers = []
    for ts in (t0, t1, t2):
        ts = sorted(ts, key=lambda t: cq[t[0]] + cq[t[1]] + cq[t[2]])
        tiers.append(np.array(ts, int).reshape(-1, 3))
    return np.array(V, float).reshape(-1, 2), np.array(U, float).reshape(-1, 2), np.array(C, float), tiers


# ------------------------------------------------------------------ the body mesh

def _lines(size, forced, wanted=()):
    """Grid lines 0..size: `forced` lines exactly (the head box), then `wanted` lines (the wrists)
    unless one lies within LINE_SNAP of a line already taken, then the regular SKIN_STEP lines
    that are not within LINE_SNAP of either."""
    reg = list(range(0, int(size) + 1, SKIN_STEP))
    forced = sorted(set(float(v) for v in forced if 0.0 <= v <= size) | {float(size)})
    for v in sorted(set(float(v) for v in wanted if 0.0 <= v <= size)):
        if all(abs(v - f) > LINE_SNAP for f in forced):
            forced.append(v)
    out = [float(v) for v in reg if all(abs(v - f) > LINE_SNAP for f in forced)] + forced
    return sorted(set(out))


def _body_cells(body_rgba, race, block_field, lab):
    """(xs, ys, cells M row-major, core runs of M0). A cell that holds only over-garment
    anatomy is never part of the mesh: it stays in the rigid body."""
    h, w = body_rgba.shape[:2]
    box = core.head_box(race)
    solid = body_rgba[:, :, 3] > ALPHA_MIN
    masks = label_masks(lab)
    # Only trunk and arm pixels make a mesh cell. What a RIGID_LABELS region covers (hair, horns,
    # ears, a wing) is drawn rigid by the Head sprite or its overlay, and the skin under it stays
    # in the rigid Bare: a cell of nothing else would only be smeared across the field's fade.
    idx, _, names = anim_parts._nearest_label(masks)
    solid &= ~np.isin(idx, [names.index(n) for n in RIGID_LABELS if n in names])
    # ... except the shoulder that bare.png paints under the head (shoulder_capsule): it belongs
    # to the arm and must turn with it, never stay behind in the rigid Bare.
    if box:
        under = np.zeros((h, w), bool)
        under[max(int(box[1]), 0):int(box[3]), max(int(box[0]), 0):int(box[2])] = True
        solid |= under & _union(masks, ("face", "hair"), (h, w)) & shoulder_capsule(race["frames"], masks, (h, w))
    parts = race.get("parts", {})
    cut = np.zeros((h, w), bool)
    hand = np.zeros((h, w), bool)
    for n, part in parts.items():
        if n.startswith("hand_") or n.startswith("foot_"):
            for x0, y0, x1, y1 in core.part_quads(part, 0.0):
                cut[int(y0):int(y1), int(x0):int(x1)] = True
                if n.startswith("hand_"):
                    hand[int(y0):int(y1), int(x0):int(x1)] = True
    # The mesh keeps a HAND_RIM px strip of each hand cut-out along the forearm's end, so it
    # always reaches under the rigid hand (which draws over it): where the cut ran along a grid
    # line the two used to meet edge to edge and a bent wrist opened a dark slit between them.
    # Grid lines run along the far edge of that strip and along the two sides of the wrist, so
    # no cell reaches further under the hand than the strip: whatever the mesh draws there shows
    # beside a fist (the palm heel, the root of the thumb).
    fx, fy = [], []
    free = solid & ~cut
    keep = np.zeros((h, w), bool)
    for s in SIDES:
        ff = race["frames"].get("forearm_" + s)
        hp = parts.get("hand_" + s)
        if ff is None or hp is None:
            continue
        mine = np.zeros((h, w), bool)
        for x0, y0, x1, y1 in core.part_quads(hp, 0.0):
            mine[int(y0):int(y1), int(x0):int(x1)] = True
        ax, ay = float(ff["ax"][0]), float(ff["ax"][1])
        flip = abs(ay) > abs(ax)                    # an arm painted along y: work transposed
        fr, mn, sgn = (free.T, mine.T, ay) if flip else (free, mine, ax)
        rim = mn & (cv2.dilate(fr.astype(np.uint8), np.ones((1, 2 * HAND_RIM + 1), np.uint8)) > 0)
        ry, rx = np.nonzero(rim)
        if not len(rx):
            continue
        if abs(sgn) < 0.9:                          # a diagonal arm: the strip, no lines
            keep |= rim.T if flip else rim
            continue
        edge = int(rx.max() + 1 if sgn > 0 else rx.min())
        lo, hi = (edge - HAND_RIM - WRIST_LOOK, edge) if sgn > 0 else (edge, edge + HAND_RIM + WRIST_LOOK)
        near = np.zeros_like(fr)
        near[int(ry.min()):int(ry.max()) + 1, max(lo, 0):max(hi, 0)] = True
        ny_, _ = np.nonzero(fr & near)
        along, across = [float(edge)], ([float(ny_.min()), float(ny_.max() + 1)] if len(ny_) else [])
        if len(ny_):
            rim[:int(ny_.min())] = False
            rim[int(ny_.max()) + 1:] = False
        keep |= rim.T if flip else rim
        fx += across if flip else along
        fy += along if flip else across
    solid &= ~cut | keep
    xs = _lines(w, [box[0], box[2]] if box else [], fx)
    ys = _lines(h, [box[1], box[3]] if box else [], fy)
    nxc, nyc = len(xs) - 1, len(ys) - 1
    occ = np.zeros((nyc, nxc), bool)
    for j in range(nyc):
        ya, yb = int(math.floor(ys[j])), int(math.ceil(ys[j + 1]))
        rows = solid[ya:yb]
        if not rows.any():
            continue
        for i in range(nxc):
            occ[j, i] = rows[:, int(math.floor(xs[i])):int(math.ceil(xs[i + 1]))].any()
    gx, gy = np.meshgrid(xs, ys)
    cn = sample_c({"field": block_field}, np.stack([gx.ravel(), gy.ravel()], axis=1)).reshape(gx.shape) > 0
    moving = occ & (cn[:-1, :-1] | cn[:-1, 1:] | cn[1:, :-1] | cn[1:, 1:])
    ring = cv2.dilate(moving.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
    M = occ & ring
    cells = [[int(i), int(j)] for j in range(nyc) for i in range(nxc) if M[j, i]]
    return xs, ys, cells, anim_parts._runs(moving)


def _box(race):
    return core.head_box(race) if race.get("overlays", {}).get("bare") else None


def body_mesh(race, block=None):
    """The body's skin mesh from a pack's stored block: dict(verts[N, 2] pack px, tris[M, 3]).
    Vertices in first-use order over mesh.cells, corners clockwise from top-left, triangles
    (a, b, c) and (a, c, d): core.mesh_from_cells' convention."""
    block = block or race[KEY]
    m = block["mesh"]
    xs, ys = m["xs"], m["ys"]
    index, verts, tris = {}, [], []

    def vid(i, j):
        if (i, j) not in index:
            index[(i, j)] = len(verts)
            verts.append((xs[i], ys[j]))
        return index[(i, j)]

    for i, j in m["cells"]:
        a, b, c, d = vid(i, j), vid(i + 1, j), vid(i + 1, j + 1), vid(i, j + 1)
        tris += [(a, b, c), (a, c, d)]
    return {"verts": np.array(verts, float), "tris": np.array(tris, int)}


def core_rects(block):
    """[(x0, y0, x1, y1)] pack px: the M0 cells, one rectangle per row run (the cut list)."""
    m = block["mesh"]
    return [(m["xs"][a], m["ys"][j], m["xs"][b], m["ys"][j + 1]) for j, a, b in m["core"]]


def body_tiers(race, block=None):
    """The body mesh weighted and split: dict(verts, uvs, c, side, W, tiers, bare, lift). uvs =
    pack positions. bare = per tier, bool per triangle: it lies in the head's box and is drawn
    from bare.png (the engine subtracts the overlay's offset from its UVs). Grid lines run along
    the box, so a triangle is wholly inside or outside it; its centroid decides. lift = per
    tier, bool per triangle: a corner carries arm weight (c * C_SCALE rounds above 0, the
    quantised c clip_tiers sorts by). The trunk tier's lifted
    triangles (the shoulder band) are drawn as "SkinShoulder" at body_layers.trunk_over_feet,
    over feet items, since they move with the arm: an arm swung across the legs must not take
    its shoulder skin under the boots. Its unlifted triangles (the rigid ring) stay at the
    body's z. Tiers 1 and 2 are always lifted (c >= 1). Each tier is sorted by summed c, so
    the unlifted triangles of the trunk tier come first and splitting it keeps its order."""
    block = block or race[KEY]
    bm = body_mesh(race, block)
    c = sample_c(block, bm["verts"])
    verts, uvs, c2, tiers = clip_tiers(bm["verts"], bm["verts"], c, bm["tris"], lift_lines(race["frames"], block))
    box = _box(race)
    flags = []
    for ts in tiers:
        if box is None or not len(ts):
            flags.append(np.zeros(len(ts), bool))
            continue
        cen = verts[ts].mean(axis=1)
        flags.append((cen[:, 0] > box[0]) & (cen[:, 0] < box[2]) & (cen[:, 1] > box[1]) & (cen[:, 1] < box[3]))
    side, W = weights(race["frames"], verts, c2)
    cq = np.array([int(round(float(x) * C_SCALE)) for x in c2], np.int64)
    lift = [(cq[ts].max(axis=1) > 0) if len(ts) else np.zeros(0, bool) for ts in tiers]
    return {"verts": verts, "uvs": uvs, "c": c2, "side": side, "W": W, "tiers": tiers, "bare": flags, "lift": lift}


# ------------------------------------------------------------------ garments

def skin_mode(item, skel):
    """"soft", "rigid" or "pieces" (design 6.1): item.json "skin", else the slot's default."""
    v = item.get("skin")
    if v is not None:
        if v not in SKIN_MODES:
            raise SkinError("%s: skin must be one of %s, is %r" % (item.get("id"), ", ".join(SKIN_MODES), v))
        return v
    return "soft" if item.get("slot") == "torso" and core.is_skinned(item, skel) else "rigid"


def subdivide(mesh, k, size=None):
    """A stored cell mesh with every cell split k x k (rows first inside a cell). Sub-cells whose
    top-left corner lies outside the art (`size` = [w, h]) are dropped."""
    k = int(k)
    step = float(mesh["step"]) / k
    cells = []
    for i, j in mesh["cells"]:
        for b in range(k):
            for a in range(k):
                ci, cj = i * k + a, j * k + b
                if size is not None and (mesh["x0"] + ci * step >= size[0] or mesh["y0"] + cj * step >= size[1]):
                    continue
                cells.append([ci, cj])
    return {"x0": mesh["x0"], "y0": mesh["y0"], "step": step, "cells": cells}


def garment_k(item, skel, race):
    root = core.root_frame_name(item, skel)
    along = core.frame_stretch(item, skel, race, root)[0]
    return int(min(max(math.ceil(float(item["mesh"]["step"]) * along / GARMENT_CELL), 1), GARMENT_K_MAX))


def garment(item, skel, race, block=None):
    """A torso garment for animated mode: dict(mode, verts (fitted, pack px), uvs (item px), c,
    side, W, tiers). "soft": weights from the body's field at the fitted positions. "rigid":
    every vertex on the torso; the tiers still split it along the upper lift lines, so the
    overhang past them can be drawn over the arm."""
    block = block or race[KEY]
    mode = skin_mode(item, skel)
    mesh = subdivide(item["mesh"], garment_k(item, skel, race), item.get("size")) if mode == "soft" else item["mesh"]
    src, tris = core.mesh_from_cells(mesh)
    dst, _, _ = core.fit_points(item, skel, race, src, None)
    lines = lift_lines(race["frames"], block)
    if mode != "soft":
        # rigid: one cut per side (the upper line); nothing is put on an arm frame
        V, U, C = [tuple(v) for v in dst], [tuple(v) for v in src], [0.0] * len(dst)
        t0 = [tuple(int(k) for k in t) for t in tris]
        t1 = []
        for upper, _ in lines:
            t0, beyond = _clip(V, U, C, t0, upper, 0.0)
            t1 += beyond
        verts, uvs, c = np.array(V, float), np.array(U, float), np.zeros(len(V))
        tiers = [np.array(t0, int).reshape(-1, 3), np.array(t1, int).reshape(-1, 3), np.zeros((0, 3), int)]
    else:
        verts, uvs, c, tiers = clip_tiers(dst, src, sample_c(block, dst), tris, lines)
    side, W = weights(race["frames"], verts, c)
    return {"mode": mode, "verts": verts, "uvs": uvs, "c": c, "side": side, "W": W, "tiers": tiers}


# ------------------------------------------------------------------ measures

def tri_stats(bind, posed, tris):
    """(flipped triangles, largest edge stretch, smallest edge stretch) of a deformed mesh."""
    if not len(tris):
        return 0, 1.0, 1.0
    a, b, c = bind[tris[:, 0]], bind[tris[:, 1]], bind[tris[:, 2]]
    pa, pb, pc = posed[tris[:, 0]], posed[tris[:, 1]], posed[tris[:, 2]]
    ar = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
    pr = (pb[:, 0] - pa[:, 0]) * (pc[:, 1] - pa[:, 1]) - (pb[:, 1] - pa[:, 1]) * (pc[:, 0] - pa[:, 0])
    ok = np.abs(ar) > 1e-6
    flipped = int((ok & (np.sign(ar) != np.sign(pr))).sum())
    hi, lo = 1.0, 1.0
    for p, q, pp, pq in ((a, b, pa, pb), (b, c, pb, pc), (c, a, pc, pa)):
        l0 = np.hypot(*(q - p).T)
        l1 = np.hypot(*(pq - pp).T)
        r = l1[l0 > 1.0] / l0[l0 > 1.0]
        if len(r):
            hi, lo = max(hi, float(r.max())), min(lo, float(r.min()))
    return flipped, hi, lo


# ------------------------------------------------------------------ race.json

def bake(lab, body_rgba, race, tune=None, sha=""):
    """(block, info) for one pack. `race` needs frames, parts and overlays (the merged pack)."""
    tune = dict(DEFAULT_TUNE, **(tune or {}))
    grid, lift, info = _field(lab, race["frames"], tune)
    xs, ys, cells, runs = _body_cells(body_rgba, race, grid, lab)
    block = {"version": VERSION, "labels_sha": sha, "tune": tune, "field": grid,
             "mesh": {"xs": xs, "ys": ys, "cells": cells, "core": runs}, "lift": lift}
    low = _low_hair(lab, race["frames"])
    if low:
        block["low_hair"] = low
    return block, info


def _load(race, variant):
    folder = core.race_dir(race, variant)
    path = os.path.join(folder, "race.json")
    own = core.load_json(path)
    lp = anim_parts.labels_path(folder, own)
    if lp is None:
        return path, own, None, None, None, None
    anim_parts._read_labels(lp)
    lab = np.array(Image.open(lp).convert("RGB"))
    merged = core.load_race(race, variant)
    body = np.array(Image.open(core.race_file(merged, "art")).convert("RGBA"))
    return path, own, lp, lab, body, merged


def apply(own, merged, lab, body_rgba, labels_file):
    """Add the block to a pack's own race.json data in place (as the last key). An existing
    skinning.tune is kept and used. Returns (own, info)."""
    tune = dict(DEFAULT_TUNE)
    for k, v in ((own.get(KEY) or {}).get("tune") or {}).items():
        tune[k] = float(v)
    block, info = bake(lab, body_rgba, merged, tune, anim_parts.labels_sha(labels_file))
    own.pop(KEY, None)
    own[KEY] = block
    return own, info


def _info_problems(info):
    bad = []
    if info["overlap_px"]:
        bad.append("joint bands overlap on %d px: lower skinning.tune" % info["overlap_px"])
    for s in SIDES:
        zu, zf = info["rigid"][s]
        if zu < MIN_RIGID:
            bad.append("no rigid zone on the upper arm (%s: %.1f px): lower skinning.tune b_out / b_el" % (s, zu))
        if zf < MIN_RIGID:
            bad.append("no rigid zone on the forearm (%s: %.1f px): lower skinning.tune b_el / b_wr" % (s, zf))
        if info["seam_off"][s] > 1.5:
            bad.append("shoulder seam is %.1f upper-arm ly along the arm from the %s shoulder joint (arm touches the trunk elsewhere?)"
                       % (info["seam_off"][s], s))
    return bad


def build(race, variant):
    path, own, lp, lab, body, merged = _load(race, variant)
    if lp is None:
        return None
    _, info = apply(own, merged, lab, body, lp)
    bad = _info_problems(info)
    core.save_json(path, own)
    m = own[KEY]["mesh"]
    msg = "field %dx%d, %d cells (%d moving), rigid zones %s%s" % (
        own[KEY]["field"]["nx"], own[KEY]["field"]["ny"], len(m["cells"]),
        sum(b - a for _, a, b in m["core"]), info["rigid"],
        "" if all(v == (1.0, 1.0) for v in info["shrink"].values()) else ", bands narrowed x%s" % info["shrink"])
    if bad:
        raise SkinError(msg + "; " + "; ".join(bad))
    return msg


def check(race, variant):
    path, own, lp, lab, body, merged = _load(race, variant)
    if lp is None:
        return None
    blk = own.get(KEY)
    if not isinstance(blk, dict):
        return ["no %s block (run tools.rigkit.skin)" % KEY]
    bad = []
    if blk.get("version") != VERSION:
        bad.append("%s.version is %r, expected %d" % (KEY, blk.get("version"), VERSION))
    if blk.get("labels_sha") != anim_parts.labels_sha(lp):
        bad.append("%s.labels_sha does not match labels.png: the field is stale" % KEY)
    with open(path, "rb") as fh:
        raw = fh.read()
    again, info = apply(core.load_json(path), merged, lab, body, lp)
    bad += _info_problems(info)
    if anim_parts._dump(again) != raw:
        bad.append("a re-run would change race.json (not byte-stable): run tools.rigkit.skin for this pack")
    fr = merged["frames"]
    c0 = float(sample_c(blk, [fr["torso"]["o"]])[0])
    if c0 != 0.0:
        bad.append("field at the torso origin is %.4f, expected 0" % c0)
    for s in SIDES:
        fu = fr["upperarm_" + s]
        t = blk["lift"][s]["upper"]
        cu = float(sample_c(blk, [[fu["o"][0] + fu["ax"][0] * t, fu["o"][1] + fu["ax"][1] * t]])[0])
        if abs(cu - 1.0) > 2e-3:
            bad.append("field on the %s upper lift line is %.4f, expected 1" % (s, cu))
        ff = fr["forearm_" + s]
        t = blk["lift"][s]["fore"]
        cf = float(sample_c(blk, [[ff["o"][0] + ff["ax"][0] * t, ff["o"][1] + ff["ax"][1] * t]])[0])
        if abs(cf - 2.0) > 2e-3:
            bad.append("field on the %s fore lift line is %.4f, expected 2" % (s, cf))
    if float(field_array(blk).max()) < 3.0 - 1e-3:
        bad.append("field never reaches 3 (no hand)")
    bt = body_tiers(merged, blk)
    if any(len(t) == 0 for t in bt["tiers"]):
        bad.append("a body tier is empty: %s" % [len(t) for t in bt["tiers"]])
    return bad


# ------------------------------------------------------------------ fixture

FIXTURE = os.path.join(core.ROOT, "tests", "fixtures", "rig2_skin_fixture.json")
# "race" is the default variant, "race/variant" another one (its key in the fixture's "races").
# mephistkin_female/legacy is the pack with the most loose hair (196 low_hair cells; no default
# pack has any since mephistkin_female's hair3_4 art): it keeps the engine's HairLow path under
# test (rig2_skin_test, rig2_posed_test). Appended last so the other races' random points are unchanged.
FIXTURE_RACES = ("human", "orc", "dwarf_male", "elf", "naga_male", "half_elf_female", "mephistkin_female",
                 "cerebrals_male", "mephistkin_female/legacy")
FIXTURE_ITEMS = ("peasants_stained_shirt", "dark_robes", "breastplate")
FIXTURE_ITEM_RACES = tuple(r for r in FIXTURE_RACES if "/" not in r)     # garments: the 8 default packs
FIXTURE_POINTS = 200


def _rl(a, nd=4):
    return [round(float(x), nd) for x in np.asarray(a, float).ravel()]


def fixture_poses(clips):
    sw = clips["clips"]["swing_right"]["marks"]
    th = clips["clips"]["thrust"]["marks"]
    wl = float(clips["clips"]["walk"]["length"])
    return [("zero", pose.zero_sample()), ("rest", pose.rest_sample(clips)),
            ("walk_a", pose.sample(clips, "walk", wl * 0.25)), ("walk_b", pose.sample(clips, "walk", wl * 0.75)),
            ("swing_windup", pose.sample(clips, "swing_right", float(sw["windup_end"]))),
            ("swing_hit", pose.sample(clips, "swing_right", float(sw["hit"]))),
            ("thrust_windup", pose.sample(clips, "thrust", float(th["windup_end"]))),
            ("thrust_hit", pose.sample(clips, "thrust", float(th["hit"])))] + _hit_death_poses(clips) + [
        ("arms_across", arms_across(clips))]


def arms_across(clips):
    """Rest with both upper arms turned past 180 degrees (no foreshortening): the fold a
    two-handed grip gives the off arm of a short-armed race (dwarf_male guard_2h: -191).
    Linear blending collapses the shoulder band there; deform's chain must not."""
    s = pose.rest_sample(clips)
    s["rot"]["upperarm_l"] = -191.0
    s["rot"]["upperarm_r"] = 186.0
    s["elev"]["upperarm_l"] = 0.0
    s["elev"]["upperarm_r"] = 0.0
    return s


def _hit_death_poses(clips):
    """The flinch at its peak over idle (pushed from the side) and the death clip's last
    pose, when those clips are built."""
    out = []
    if pose.HIT_REACT in clips["clips"]:
        out.append(("flinch_peak", pose.add_flinch(pose.sample(clips, "idle", 0.0), clips, 0.06, [0.6, -0.8], 1.0, 0.0)))
    if "death" in clips["clips"]:
        out.append(("death_end", pose.sample(clips, "death", float(clips["clips"]["death"]["length"]))))
    return out


def build_fixture():
    """The data tests/rig2_skin_test (the GDScript twin's gate) is checked against: per race the
    field at random points, the body mesh (vertices, c, side, weights, tiers, bare flags, core
    rectangles), its deformed vertices at every pose and which arms are behind the shoulder line
    there (anim_sheet's ORD_UNDER rule); per item and race the garment mesh and its deformed
    vertices at three poses."""
    import types
    from . import anim_sheet           # late: anim_sheet imports this module
    clips = pose.load_clips()
    skel = core.skeleton()
    poses = fixture_poses(clips)
    rng = np.random.RandomState(7)
    out = {"version": VERSION, "key": KEY, "tolerance_px": 0.02,
           "poses": [{"name": n, "sample": pose._sample_out(s)} for n, s in poses], "races": {}, "garments": []}
    for race in FIXTURE_RACES:
        race_id, _, variant = race.partition("/")
        data = core.load_race(race_id, variant or "default")
        blk = data[KEY]
        w, h = data["size"]
        pts = np.stack([rng.uniform(-80, w + 80, FIXTURE_POINTS), rng.uniform(-80, h + 80, FIXTURE_POINTS)], axis=1).round(2)
        bt = body_tiers(data, blk)
        entry = {"points": _rl(pts, 2), "c": _rl(sample_c(blk, pts), 6),
                 "verts": _rl(bt["verts"]), "c_verts": _rl(bt["c"], 6), "side": [int(x) for x in bt["side"]],
                 "W": _rl(bt["W"], 6), "tiers": [[int(x) for x in t.ravel()] for t in bt["tiers"]],
                 "bare": [[int(x) for x in f] for f in bt["bare"]],
                 "lift": [[int(x) for x in f] for f in bt["lift"]],
                 "core_rects": [[float(v) for v in r] for r in core_rects(blk)], "deform": {}, "behind": {},
                 # the low_hair cells as quads (x0, y0, x1, y1), [] on a pack without loose locks
                 "low_hair": [[float(v) for v in q] for q in (core.part_quads(blk["low_hair"], 0.0) if blk.get("low_hair") else [])]}
        rig = types.SimpleNamespace(frames=data["frames"])
        for name, s in poses:
            aff = pose.fk(data["frames"], s)
            entry["deform"][name] = _rl(deform(aff, bt["verts"], bt["side"], bt["W"], joints(data["frames"])))
            behind = anim_sheet.PosedRig.arms_behind(rig, aff)
            entry["behind"][name] = [int(bool(behind[sn])) for sn in SIDES]
        out["races"][race] = entry
    for iid in FIXTURE_ITEMS:
        item = core.load_item(iid)
        for race in FIXTURE_ITEM_RACES:
            data = core.load_race(race)
            g = garment(item, skel, data)
            e = {"item": iid, "race": race, "mode": g["mode"], "k": garment_k(item, skel, data),
                 "verts": _rl(g["verts"]), "uvs": _rl(g["uvs"]), "c": _rl(g["c"], 6),
                 "side": [int(x) for x in g["side"]], "tiers": [[int(x) for x in t.ravel()] for t in g["tiers"]],
                 "deform": {}}
            for name, s in poses:
                if name in ("rest", "swing_hit", "thrust_windup"):
                    e["deform"][name] = _rl(deform(pose.fk(data["frames"], s), g["verts"], g["side"], g["W"],
                                                    joints(data["frames"])))
            out["garments"].append(e)
    return out


def export_fixture():
    data = build_fixture()
    os.makedirs(os.path.dirname(FIXTURE), exist_ok=True)
    with open(FIXTURE, "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, separators=(",", ":"))
        f.write("\n")
    print("wrote %s (%d bytes): %d races, %d garments, %d poses" % (
        os.path.relpath(FIXTURE, core.ROOT).replace("\\", "/"), os.path.getsize(FIXTURE),
        len(data["races"]), len(data["garments"]), len(data["poses"])))
    return 0


# ------------------------------------------------------------------ cli

def main(argv=None):
    args = list(argv if argv is not None else sys.argv[1:])
    if args[:1] == ["export-fixture"]:
        return export_fixture()
    checking = "--check" in args
    everything = "--all" in args
    args = [a for a in args if a not in ("--check", "--all")]
    if [a for a in args if a.startswith("-")] or not (args or everything or checking):
        print(__doc__)
        return 2
    targets = [tuple(a.split("/")) if "/" in a else (a, None) for a in args]
    todo = [(r, v) for r, v in core.list_races() if not targets or (r, v) in targets or (r, None) in targets]
    if not todo:
        print("no pack matches %s" % " ".join(args))
        return 2
    done = skipped = failed = 0
    for r, v in todo:
        name = r + "/" + v
        try:
            res = (check if checking else build)(r, v)
        except (SkinError, anim_parts.AnimPartsError, FileNotFoundError, KeyError) as e:
            failed += 1
            print("[FAIL] %-34s %s" % (name, e))
            continue
        if res is None:
            skipped += 1
            continue
        if checking and res:
            failed += 1
            for line in res:
                print("[FAIL] %-34s %s" % (name, line))
            continue
        done += 1
        if not checking:
            print("[ok ] %-34s %s" % (name, res))
    print("skin %s: %d packs %s, %d skipped (no labels of their own), %d failed"
          % ("--check" if checking else "build", done, "ok" if checking else "written", skipped, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
