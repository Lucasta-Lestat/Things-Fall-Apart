"""Frames, the frame-to-frame fit, skin weights and the item mesh.

A FRAME is the only geometric primitive in the system:

    {"o": [x, y], "ax": [ux, uy], "lx": L, "ly": W, "ly_neg": W2 (optional)}

`o` is the origin in pixels, `ax` the unit axis, `lx` the scale along the axis
and `ly` the scale across it (`ly_neg` on the negative side, when the two sides
differ, e.g. a torso's back and front depth). The perpendicular is always
(-uy, ux), so for ax=(1,0) "across, positive" is image-down = the character's
front (every race pack faces south).

A race pack and an item both describe themselves as a set of NAMED frames
(torso, upperarm_l, head, foot_l, grip_r ...). Fitting an item to a race is
nothing more than mapping each point through the frame pair that shares a name:
normalise in the item's frame, de-normalise in the race's.

Characters/rig2/rig_fit.gd mirrors this file; tests/rig2_parity_test.tscn
checks that the two produce the same vertices.
"""
import json
import math
import os

import numpy as np

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
RIGS = os.path.join(ROOT, "Rigs")


def load_json(path):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def save_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, indent=1)
        f.write("\n")


def skeleton():
    return load_json(os.path.join(RIGS, "skeleton.json"))


def race_dir(race, variant="default"):
    return os.path.join(RIGS, "races", race, variant)


# Keys a pack measures from its OWN label map. A variant with its own labels (a new build) never
# takes these from its parent: a child whose camera hides the legs must not inherit leg frames.
DERIVED_KEYS = ("frames", "parts", "overlays", "notes", "size", "pinned", "auto_pinned", "face", "anim")


def merge_variant(base, own):
    """A variant's data over its parent's. A re-skin (no "labels" of its own) holds only art: every
    missing key, and every missing frame, falls through to the parent. A new build (own "labels")
    inherits identity and scale only; everything in DERIVED_KEYS is its own or absent.
    Mirrored by RigLibrary.merge_variant."""
    merged = dict(base)
    if "labels" in own:
        for k in DERIVED_KEYS:
            merged.pop(k, None)
        merged.update(own)
        merged["frames"] = dict(own.get("frames", {}))
    else:
        merged.update(own)
        merged["frames"] = dict(base.get("frames", {}), **own.get("frames", {}))
    return merged


def load_race(race, variant="default"):
    """A variant may hold only art: missing keys fall through to `inherits` (see merge_variant)."""
    d = race_dir(race, variant)
    data = load_json(os.path.join(d, "race.json"))
    data["_dir"] = d
    parent = data.get("inherits")
    if parent:
        base = load_race(race, parent)
        data = merge_variant(base, data)
        data["_parent_dir"] = base["_dir"]
    return data


def race_file(race_data, key):
    """Art files resolve in the variant's folder first, then its parent's."""
    name = race_data[key]
    p = os.path.join(race_data["_dir"], name)
    if not os.path.exists(p) and "_parent_dir" in race_data:
        p = os.path.join(race_data["_parent_dir"], name)
    return p


def list_races():
    base = os.path.join(RIGS, "races")
    out = []
    if not os.path.isdir(base):
        return out
    for r in sorted(os.listdir(base)):
        if not os.path.isdir(os.path.join(base, r)):
            continue
        for v in sorted(os.listdir(os.path.join(base, r))):
            if os.path.exists(os.path.join(base, r, v, "race.json")):
                out.append((r, v))
    return out


def load_item(item):
    d = os.path.join(RIGS, "items", item)
    data = load_json(os.path.join(d, "item.json"))
    data["_dir"] = d
    return data


def list_items():
    base = os.path.join(RIGS, "items")
    if not os.path.isdir(base):
        return []
    return [i for i in sorted(os.listdir(base))
            if os.path.exists(os.path.join(base, i, "item.json"))]


# ---------------------------------------------------------------- frames

def make_frame(o, toward=None, lx=1.0, ly=1.0, ly_neg=None, ax=None):
    if ax is None:
        d = np.asarray(toward, float) - np.asarray(o, float)
        n = float(np.hypot(d[0], d[1]))
        ax = (d / n) if n > 1e-9 else np.array([1.0, 0.0])
    f = {"o": [round(float(o[0]), 2), round(float(o[1]), 2)],
         "ax": [round(float(ax[0]), 5), round(float(ax[1]), 5)],
         "lx": round(max(float(lx), 0.5), 3), "ly": round(max(float(ly), 0.5), 3)}
    if ly_neg is not None:
        f["ly_neg"] = round(max(float(ly_neg), 0.5), 3)
    return f


def mirror_frame(f, width):
    """Reflect a frame about the vertical centre line of a `width`-px image.

    Reflection flips handedness, so the mirrored frame carries `flip` and its
    perpendicular is negated: 'across, positive' stays the same anatomical side.
    """
    g = dict(f)
    g["o"] = [width - f["o"][0], f["o"][1]]
    g["ax"] = [-f["ax"][0], f["ax"][1]]
    g["flip"] = not f.get("flip", False)
    return g


def _perp(f):
    ax = np.asarray(f["ax"], float)
    p = np.array([-ax[1], ax[0]])
    return -p if f.get("flip") else p


def half(f):
    """A limb frame's mean half-thickness: the smaller of its two across scales. `ly` and `ly_neg`
    are equal on most limbs; where build_race.sleeve_reach has widened the side a sleeve hangs on,
    everything that measures the LIMB (joint bands, cut-out radii, gate reaches) reads this, and
    only the garment fit reads the wider side."""
    ly = float(f["ly"])
    return min(ly, float(f.get("ly_neg", ly)))


def frame_local(f, pts):
    """pts (N,2) -> normalised (U, V) in frame f."""
    p = np.asarray(pts, float) - np.asarray(f["o"], float)
    u = p @ np.asarray(f["ax"], float)
    v = p @ _perp(f)
    ly = float(f["ly"])
    lyn = float(f.get("ly_neg", ly))
    return u / float(f["lx"]), np.where(v >= 0, v / ly, v / lyn)


def frame_world(f, U, V, ease_x=1.0, ease_y=1.0):
    ly = float(f["ly"])
    lyn = float(f.get("ly_neg", ly))
    u = U * float(f["lx"]) * ease_x
    v = np.where(V >= 0, V * ly, V * lyn) * ease_y
    return np.asarray(f["o"], float) + np.outer(u, np.asarray(f["ax"], float)) + np.outer(v, _perp(f))


FACE_SLIDE = (-0.3, 0.3)    # default limits of core.face_slide, head radii [back, forward]


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


# ---------------------------------------------------------------- the fit

# Limb chains a skinned slot may deform along, each listed from the body out.
CHAINS = {
    "torso": [["upperarm_l", "forearm_l"], ["upperarm_r", "forearm_r"]],
    "legs": [["leg_l"], ["leg_r"]],
}
BLEND_FRAC = 0.22        # joint blend half-width, as a fraction of the root frame's lx


def is_skinned(item, skel):
    return item.get("fit", skel["slots"][item["slot"]].get("fit", "rigid")) == "skinned"


def root_frame_name(item, skel):
    return item.get("root_frame", skel["slots"][item["slot"]]["frame"])


def skin_weights(item, skel, pts):
    """Per-point weights over the item's frames. Returns (names, W[N, len(names)]).

    Rigid items have one frame, so the weight is 1. Skinned items start at the
    slot's root frame and hand weight over to each limb frame with a smoothstep
    across the joint, measured along the LIMB's axis in item space.
    """
    frames = item["frames"]
    pts = np.asarray(pts, float)
    root = root_frame_name(item, skel)
    names = [root]
    W = [np.ones(len(pts))]
    if is_skinned(item, skel):
        fr = frames[root]
        beta = BLEND_FRAC * float(fr["lx"])
        ru, _ = frame_local(fr, pts)
        for chain in CHAINS.get(item["slot"], []):
            prev = 0                     # column this link takes its weight from
            for name in chain:
                if name not in frames:
                    break
                f = frames[name]
                t = (pts - np.asarray(f["o"], float)) @ np.asarray(f["ax"], float)
                take = smoothstep(-beta, beta, t)
                if prev == 0:            # only points on this limb's side of the body
                    side = (np.asarray(f["o"], float) - np.asarray(fr["o"], float)) @ np.asarray(fr["ax"], float)
                    take = take * ((ru * side) > 0)
                w = W[prev] * take
                W[prev] = W[prev] - w
                names.append(name)
                W.append(w)
                prev = len(W) - 1
    return names, np.stack(W, axis=1)


def ease_for(item, skel):
    return float(item.get("ease", skel["slots"][item["slot"]].get("ease", 1.0)))


def scale_mode(item, skel):
    return item.get("scale", skel["slots"][item["slot"]].get("scale", "free"))


HELM_HAIR = 1.15           # a helm covers at most this many skull radii of hair (head_fit)
SKULL_MIN = 0.50           # the smallest skull a helm is sized for, in half shoulder spans (torso.lx)
FIT_MODE = "clamp"         # sheets only (helm_size_sheet): "head" / "skull" redraw the two older fits


def head_fit(item, race):
    """The frame a head item is fitted to: a circle like the race's `head` frame.

    `head` is the largest circle inside the head label, hair included: on a race with a mane, a
    bob or a mop of curls it is up to twice the skull, and a helmet fitted to it is a dish wider
    than the shoulders. A pack whose hair is that big has a `skull` frame (derive.skull_frame: the
    skull under the hair, read off the face). A helmet fitted to the bare skull is lost in the
    hair, so rigid headwear takes the hair in up to a limit: its radius is the head frame's,
    clamped to [skull, HELM_HAIR x skull], and the skull is never taken smaller than SKULL_MIN
    half shoulder spans (hair over the cheeks narrows the reading; a pinned skull is taken as
    set). The helmet covers the hair on top of the head; longer hair shows round it. Its centre
    moves from the skull's to the head frame's with its radius, which keeps its front edge where
    the skull's is. An item pack with `"over_hair": true` (a hood: cloth goes over all the hair)
    keeps `head`. A pack without a `skull` frame has a head frame that is the skull, and nothing
    changes. Mirrored by RigFit.head_fit."""
    frames = race.get("frames", {})
    head = frames["head"]
    if item.get("slot") != "head" or item.get("over_hair") or "skull" not in frames or FIT_MODE == "head":
        return head
    sk = frames["skull"]
    if FIT_MODE == "skull":
        return sk
    R, r0 = float(head["lx"]), float(sk["lx"])
    if r0 >= R:
        return head
    lo = r0 if "skull" in race.get("pinned", []) else max(r0, SKULL_MIN * float(frames["torso"]["lx"]))
    r = min(R, HELM_HAIR * lo)
    t = (r - r0) / (R - r0)
    ho, so = head["o"], sk["o"]
    return dict(head, o=[float(so[0]) + t * (float(ho[0]) - float(so[0])), float(so[1]) + t * (float(ho[1]) - float(so[1]))],
                lx=r, ly=r)


def race_eye(race, frame=None):
    """The race's eye line in radii of `frame` (head_fit's; None = the `head` frame) in front of
    that frame's centre, or None. The pack stores it in head radii (`face.eye`). Mirrored by
    RigFit.race_eye."""
    fr = race.get("face")
    if not fr or fr.get("eye") is None:
        return None
    eye = float(fr["eye"])
    h = race["frames"]["head"]
    if frame is None or (frame["o"] == h["o"] and frame["lx"] == h["lx"]):
        return eye
    p = np.asarray(h["o"], float) + _perp(h) * (eye * float(h["lx"]))
    return float((p - np.asarray(frame["o"], float)) @ _perp(frame)) / float(frame["lx"])


def face_slide(item, race):
    """How far an open-faced head item slides along the head's front-back line so that its eye
    line meets the wearer's, in radii of the frame it is fitted to (head_fit; + = toward the
    face). The item pack's `face` block says where its eye slots are (`eye`, in its own head
    frame's radii in front of the centre) and how far it may move (`slide` [back, forward]); the
    race pack's `face.eye` is where this painting's eyes are (build_race measures it). Either
    missing = 0: the item sits on the skull as before. Mirrored by RigFit.face_slide."""
    fi = item.get("face")
    eye = race_eye(race, head_fit(item, race))
    if not fi or fi.get("eye") is None or eye is None:
        return 0.0
    lim = fi.get("slide", FACE_SLIDE)
    return float(min(max(eye - float(fi["eye"]), float(lim[0])), float(lim[1])))


def target_frame(item, skel, race, name, side=None):
    """The race frame an item frame lands on, with the item's scale mode applied.

    `side` retargets a one-sided item ("foot", "hand", "grip") to "_l" or "_r".
    Returns (frame, ease_x, ease_y).
    """
    fi = item["frames"][name]
    tname = name + "_" + side if (side and name == root_frame_name(item, skel)) else name
    if tname not in race["frames"]:
        raise KeyError("race %s has no frame %r" % (race.get("id"), tname))
    # rigid headwear: the skull plus a limited share of the hair, not the whole mane (head_fit)
    fr = dict(head_fit(item, race) if tname == "head" else race["frames"][tname])
    if item.get("face") and name == root_frame_name(item, skel):
        sl = face_slide(item, race)                   # eye slots onto the wearer's eye line
        if sl:
            o = np.asarray(fr["o"], float) + _perp(fr) * (sl * float(fr["lx"]))
            fr["o"] = [float(o[0]), float(o[1])]
    if name == "grip" and side and is_held(item) and hand_rig_ok(race, side):
        fr = hold_frame(item, skel, race, side)       # the fist closes across the item (docs 3.6)
    ease = ease_for(item, skel)
    mode = scale_mode(item, skel)
    if mode == "uniform":
        # one scale for both axes, read off the frame's length: no distortion
        k = float(fr["lx"]) / float(fi["lx"])
        fr["ly"] = float(fi["ly"]) * k
        fr["ly_neg"] = float(fi.get("ly_neg", fi["ly"])) * k
        return fr, ease, ease
    if mode == "world":
        # held gear keeps its authored world size times the race's held scale (gameplay's
        # body_size_mod, see held_scale): lx is "rig px per world px". hold_frame has the
        # scale in already; a race side without the hand rig gets it here.
        if is_held(item) and not (name == "grip" and side and hand_rig_ok(race, side)):
            fr["lx"] = float(fr["lx"]) * held_scale(race)
        k = float(fr["lx"]) / float(fi["lx"])
        fr["ly"] = float(fi["ly"]) * k
        fr["ly_neg"] = float(fi.get("ly_neg", fi["ly"])) * k
        return fr, 1.0, 1.0
    if is_skinned(item, skel):
        return fr, 1.0, ease             # limbs keep their length, ease goes across
    return fr, ease, ease


def slot_sides(item, skel):
    """The sides an item is drawn on: [None] for centre items, else ["l","r"] or one side."""
    slot = skel["slots"][item["slot"]]
    if slot.get("sided"):
        return ["l", "r"]
    if slot.get("side"):
        return [slot["side"]]
    return [None]


def is_mirrored(item, skel, side):
    """Sided art is authored once (for `authored_side`) and mirrored onto the other
    side. Mirroring = negating V: every sided frame's axis runs along the limb, so
    'across' is the lateral direction."""
    return bool(skel["slots"][item["slot"]].get("sided")) and side != item.get("authored_side", "l")


def fit_points(item, skel, race, pts, side=None):
    """Map item-space points onto the race. Returns (xy[N,2], names, W)."""
    names, W = skin_weights(item, skel, pts)
    out = np.zeros((len(pts), 2))
    flip = is_mirrored(item, skel, side)
    for j, name in enumerate(names):
        fr, ex, ey = target_frame(item, skel, race, name, side)
        U, V = frame_local(item["frames"][name], pts)
        out += W[:, j:j + 1] * frame_world(fr, U, -V if flip else V, ex, ey)
    return out, names, W


def frame_stretch(item, skel, race, name, side=None):
    """(along, across) scale a frame pair applies. along/across is the distortion."""
    fi = item["frames"][name]
    fr, ex, ey = target_frame(item, skel, race, name, side)
    return float(fr["lx"]) * ex / float(fi["lx"]), float(fr["ly"]) * ey / float(fi["ly"])


# ---------------------------------------------------------------- the mesh

MESH_CELLS = 28


def mesh_cells(alpha, cells=MESH_CELLS):
    """The item's mesh as data: a grid origin, a cell size and the occupied cells.

    Stored in item.json by ingest so the engine never has to scan pixels, and so
    both sides build the identical mesh (same vertices in the same order).
    """
    ys, xs = np.nonzero(alpha > 8)
    x0, x1, y0, y1 = int(xs.min()), int(xs.max()) + 1, int(ys.min()), int(ys.max()) + 1
    step = round(max(4.0, max(x1 - x0, y1 - y0) / float(cells)), 3)
    nx = int(math.ceil((x1 - x0) / step))
    ny = int(math.ceil((y1 - y0) / step))
    h, w = alpha.shape
    occ = []
    for j in range(ny):
        for i in range(nx):
            cx0, cx1 = int(x0 + i * step), min(int(math.ceil(x0 + (i + 1) * step)), w)
            cy0, cy1 = int(y0 + j * step), min(int(math.ceil(y0 + (j + 1) * step)), h)
            if cx1 > cx0 and cy1 > cy0 and (alpha[cy0:cy1, cx0:cx1] > 8).any():
                occ.append([i, j])
    return {"x0": x0, "y0": y0, "step": step, "cells": occ}


def mesh_from_cells(mesh):
    """(verts[N,2] in item px, tris[M,3]) from a stored cell list. Vertices are
    numbered in first-use order, walking the cells as stored, corners clockwise
    from top-left; two triangles per cell: (a,b,c) and (a,c,d)."""
    x0, y0, step = mesh["x0"], mesh["y0"], mesh["step"]
    index = {}
    verts = []
    tris = []

    def vid(i, j):
        if (i, j) not in index:
            index[(i, j)] = len(verts)
            verts.append((x0 + i * step, y0 + j * step))
        return index[(i, j)]

    for i, j in mesh["cells"]:
        a, b, c, d = vid(i, j), vid(i + 1, j), vid(i + 1, j + 1), vid(i, j + 1)
        tris.append((a, b, c))
        tris.append((a, c, d))
    return np.array(verts, float), np.array(tris, int)


# Item frame names that are not anchored to a race frame, so a race need not have them.
# grip2 (where a second hand closes on a two-handed item) belongs in hold.grip2; an
# older or hand-edited pack that still carries it as a frame must stay wearable.
ITEM_ONLY_FRAMES = ("grip2",)


def missing_frames(item, skel, race):
    """Race frames this item needs and the race does not have (empty = wearable)."""
    root = root_frame_name(item, skel)
    out = []
    for side in slot_sides(item, skel):
        for name in item["frames"]:
            if name in ITEM_ONLY_FRAMES:
                continue
            t = name + "_" + side if (side and name == root) else name
            if t not in race["frames"]:
                out.append(t)
    return out


# ---------------------------------------------------------------- hands (docs 3.6)
#
# A hand has a POSE. "open" is the hand in the race painting; "grip" is the shared
# fist of the race's hand set (Rigs/hands/<set>), fitted to the race's palm frame and
# coloured through the race's skin ramp. Holding anything closes that hand: the open
# hand's cells are hidden and the fist is drawn OVER the item, which crosses the fist
# at the hold angle (hold_frame), so its tip shows on one side of the fist and its
# pommel or butt (the "tail") on the other. A glove is the showing hand drawn again through the glove's own
# colour ramp, plus rigid cuff / back-of-hand pieces cut from the glove's art.

TAIL_BACK = 2.0          # world px behind the hold point where a held item's tail starts
PART_OVERLAP = 0.5       # px each cut-out quad is grown by, so neighbours leave no crack


def hand_set(name="humanoid"):
    """The hand set's data (with "_dir"), or None when it is not installed."""
    d = os.path.join(RIGS, "hands", name)
    p = os.path.join(d, "hand.json")
    if not os.path.exists(p):
        return None
    data = load_json(p)
    data["_dir"] = d
    return data


def race_hand_set(race, skel):
    return hand_set(race.get("hand_set", skel.get("hands", {}).get("default_set", "humanoid")))


def hand_rig_ok(race, side):
    """True when this race side can show hand poses (built with the hand rig)."""
    return ("palm_" + side in race["frames"] and "wrist_" + side in race["frames"]
            and "hand_" + side in race.get("parts", {}) and "skin" in race)


def fit_frame(fi, fr, pts, ease=1.0, flip=False, uniform=""):
    """Map points from frame fi onto frame fr. `uniform` = "lx" or "ly" uses ONE scale,
    read off that axis (no distortion); "" scales the two axes independently."""
    g = dict(fr)
    if uniform == "lx":
        k = float(fr["lx"]) / float(fi["lx"])
        g["ly"] = float(fi["ly"]) * k
        g["ly_neg"] = float(fi.get("ly_neg", fi["ly"])) * k
    elif uniform == "ly":
        k = float(fr["ly"]) / float(fi["ly"])
        g["lx"] = float(fi["lx"]) * k
        g["ly_neg"] = float(fi.get("ly_neg", fi["ly"])) * k
    U, V = frame_local(fi, pts)
    return frame_world(g, U, -V if flip else V, ease, ease)


def pose_palm(race, hs, side, pose):
    """The palm frame a pose shows on this race side. Open: the race's own. Grip: the
    same origin, axis and half-width, with the knuckle line where the fist's is."""
    f = dict(race["frames"]["palm_" + side])
    if pose == "grip" and hs is not None:
        fp = hs["poses"]["grip"]["frames"]["palm"]
        f["lx"] = float(fp["lx"]) * float(f["ly"]) / float(fp["ly"])
    return f


def fist_points(race, hs, side, pts):
    """The hand set's fist vertices on this race side (uniform, by the half-width)."""
    fp = hs["poses"]["grip"]["frames"]["palm"]
    return fit_frame(fp, race["frames"]["palm_" + side], pts, 1.0, side != hs.get("authored_side", "r"), "ly")


def glove_piece_points(piece, skel, race, hs, side, pose, pts, authored_side="r"):
    """A glove piece's vertices on this race side in this pose. The cuff rides the wrist
    frame at one scale; the back of the hand maps wrist to wrist, knuckles to knuckles
    and edge to edge on the pose's palm frame."""
    spec = skel["slots"]["hands"]["pieces"][piece["name"]]
    fi = piece["frames"][piece["frame"]]
    flip = side != authored_side
    if piece["frame"] == "wrist":
        return fit_frame(fi, race["frames"]["wrist_" + side], pts, float(spec.get("ease", 1.0)), flip, "lx")
    return fit_frame(fi, pose_palm(race, hs, side, pose), pts, float(spec.get("ease", 1.0)), flip, "")


def ramp_colour(lum, stops, ramp):
    """Luminance (0..1, any shape) -> RGB 0..1 through a four-stop ramp: `stops` are the
    source's outline/shadow/mid/light luminances, `ramp` the colours they become.
    Mirrored by Characters/rig2/rig_ramp.gdshader."""
    lum = np.asarray(lum, float)
    ramp = np.asarray(ramp, float)
    out = np.zeros(lum.shape + (3,))
    out[...] = ramp[0]
    for i in range(3):
        t = np.clip((lum - stops[i]) / max(stops[i + 1] - stops[i], 1e-4), 0.0, 1.0)
        seg = ramp[i] + (ramp[i + 1] - ramp[i]) * t[..., None]
        out = np.where((lum >= stops[i])[..., None], seg, out)
    return out


def part_quads(part, overlap=PART_OVERLAP):
    """A stored cut-out as quads [(x0, y0, x1, y1)], one per run, in pack px."""
    s = float(part["step"])
    return [(i0 * s - overlap, j * s - overlap, i1 * s + overlap, (j + 1) * s + overlap)
            for j, i0, i1 in part["runs"]]


def part_bbox(part):
    s = float(part["step"])
    runs = part["runs"]
    return (min(r[1] for r in runs) * s, min(r[0] for r in runs) * s,
            max(r[2] for r in runs) * s, (max(r[0] for r in runs) + 1) * s)


def rest_quads(size, parts, overlap=PART_OVERLAP):
    """The body with the given cut-outs removed, as quads. Whole-height slabs between
    the cut-outs' column ranges, slabs above and below each, and the gaps between the
    runs inside. Returns None when two cut-outs share columns (the body is then drawn
    whole and no hand can be hidden)."""
    w, h = float(size[0]), float(size[1])
    boxes = sorted((part_bbox(p), p) for p in parts)
    out = []
    x = 0.0
    for (bx0, by0, bx1, by1), p in boxes:
        if bx0 < x:
            return None
        if bx0 > x:
            out.append((x - overlap, -overlap, bx0 + overlap, h + overlap))
        bx1 = min(bx1, w)
        if by0 > 0:
            out.append((bx0 - overlap, -overlap, bx1 + overlap, by0 + overlap))
        if by1 < h:
            out.append((bx0 - overlap, by1 - overlap, bx1 + overlap, h + overlap))
        s = float(p["step"])
        rows = {}
        for j, i0, i1 in p["runs"]:
            rows.setdefault(j, []).append((i0, i1))
        j = int(round(by0 / s))
        while j * s < by1:
            cur = bx0
            for i0, i1 in sorted(rows.get(j, [])):
                if i0 * s > cur:
                    out.append((cur - overlap, j * s - overlap, i0 * s + overlap, (j + 1) * s + overlap))
                cur = i1 * s
            if cur < bx1:
                out.append((cur - overlap, j * s - overlap, bx1 + overlap, (j + 1) * s + overlap))
            j += 1
        x = bx1
    if x < w:
        out.append((x - overlap, -overlap, w + overlap, h + overlap))
    return out


HELD_SLOTS = ("main_hand", "off_hand")
RACES_JSON = os.path.join(ROOT, "data", "races.json")
_BODY_SIZE = {}


def body_size_mod(race_id):
    """Gameplay's body_size_mod for a races.json id (1.0 when the race or key is absent).
    The single source of truth is data/races.json body.body_size_mod: the game scales the
    weapon holder by exactly this (ProceduralCharacter._update_holder_scale) and melee
    reach by the same factor (MeleeReach.reach_px), so the rig reads it, never copies it.
    Mirrored by RigLibrary.body_size_mod."""
    if not _BODY_SIZE:
        for r in load_json(RACES_JSON).get("races", []):
            _BODY_SIZE[str(r.get("id", ""))] = float(r.get("body", {}).get("body_size_mod", 1.0))
    return _BODY_SIZE.get(str(race_id), 1.0)


def held_scale(race):
    """The factor held items are drawn at, on top of their authored world size: race
    data's "held_scale" when set (a runtime override, RigCharacter.set_held_scale, e.g.
    a character whose body_size_mod differs from its race's), else the races.json
    body_size_mod of the pack's "race". Mirrored by RigFit.held_scale."""
    if "held_scale" in race:
        return float(race["held_scale"])
    return body_size_mod(race.get("race", race.get("id", "")))


def is_held(item):
    return item.get("slot") in HELD_SLOTS


def hold_style(item):
    """The item's hold style: item.json hold.style, else guessed from the hold block
    (shield = layered over the hand, two_handed, spear = no guard, dagger = short)."""
    hold = item.get("hold", {})
    if hold.get("style"):
        return str(hold["style"])
    if hold.get("layer") == "over":
        return "shield"
    if int(hold.get("hands", 1)) == 2:
        return "two_handed"
    if not hold.get("guard", True):
        return "spear"
    if float(item.get("total_length", 0.0)) <= 30.0:
        return "dagger"
    return "sword"


def hold_angle(item, skel):
    """Degrees between the forearm and the item's tip direction in the palm frame;
    positive turns the tip toward the character's front. item.json hold.angle, else the
    style's default in skeleton.json hands.hold.angles."""
    hold = item.get("hold", {})
    if "angle" in hold:
        return float(hold["angle"])
    spec = skel.get("hands", {}).get("hold", {})
    return float(spec.get("angles", {}).get(hold_style(item), 0.0))


def hold_frame(item, skel, race, side, angle=None):
    """The race-side frame a held item's `grip` frame lands on (hand rig only).

    Seen from above, palm down, a closed hand holds a handle ACROSS its fingers. The
    handle passes through the hold centre, `back` palm half-widths behind the front of
    the fist (the race's grip frame), at `angle` degrees from the forearm toward the
    character's front. The fist round the centre is an ellipse: `back` along the
    forearm, `across` sideways. An item with a guard has its hold point at the back of
    the guard, so that lands where the handle line leaves the ellipse (the guard rests
    against the side of the fist); an item without one is held at the centre. The axis
    is the tip direction; lx = ly = the grip frame's pack px per world px times the race's
    held scale (held_scale): the item is drawn at its authored size x body_size_mod."""
    spec = skel.get("hands", {}).get("hold", {})
    back = float(spec.get("back", 0.27))
    across = float(spec.get("across", 0.92))
    palm = race["frames"]["palm_" + side]
    g = race["frames"]["grip_" + side]
    ly = float(palm["ly"])
    ax = np.asarray(palm["ax"], float)
    pp = _perp(palm) * (-1.0 if side == "l" else 1.0)    # toward the front on both sides
    a = math.radians(hold_angle(item, skel) if angle is None else float(angle))
    d = math.cos(a) * ax + math.sin(a) * pp
    guard = bool(item.get("hold", {}).get("guard", True))
    c = hold_centre(skel, race, side, guard)
    e = 0.0
    if guard:
        e = ly / math.sqrt((math.cos(a) / back) ** 2 + (math.sin(a) / across) ** 2)
    o = c + e * d
    s = held_scale(race)
    return {"o": [float(o[0]), float(o[1])], "ax": [float(d[0]), float(d[1])],
            "lx": float(g["lx"]) * s, "ly": float(g["ly"]) * s}


def hold_centre(skel, race, side, guard=True):
    """Where the handle crosses the fist (pack px): see hold_frame. A shaft (no guard) is
    held deeper, `shaft_back` palm half-widths behind the front, so the fingers close
    over it and it shows on both sides of the fist."""
    spec = skel.get("hands", {}).get("hold", {})
    back = float(spec.get("back", 0.27) if guard else spec.get("shaft_back", 0.6))
    palm = race["frames"]["palm_" + side]
    g = race["frames"]["grip_" + side]
    return np.asarray(g["o"], float) - back * float(palm["ly"]) * np.asarray(palm["ax"], float)


def grip2_point(item, skel, race, side):
    """Where the second hand closes on a two-handed item held in `side`'s hand, race pack
    px in bind (hold.grip2's origin, or a legacy frames.grip2, through fit_points). None
    when the item has no grip2. RigFit.grip2_point is the twin."""
    g2 = item.get("hold", {}).get("grip2", item.get("frames", {}).get("grip2"))
    if not isinstance(g2, dict):
        return None
    xy, _n, _w = fit_points(item, skel, race, np.asarray([g2["o"]], float), side)
    return [float(xy[0][0]), float(xy[0][1])]


def two_hand_frames(item, skel, race, main="r"):
    """The bind constants of a second hand on an item held in `main` (pack px, unit dirs):
        g2           grip2_point (None without a grip2)
        main_centre  the main fist's hold centre (the item's guard rule)
        main_dir     the item's direction in the main fist (hold_frame ax)
        off_centre   the off fist's centre (hold_centre, no guard: the deeper shaft hold)
        off_dir      the direction the off fist holds a handle at the item's hold angle
    The off fist closes round the second point with off_dir along the posed main_dir
    (pose.second_hand). Hand rig on both sides needed (hand_rig_ok)."""
    off = "l" if main == "r" else "r"
    guard = bool(item.get("hold", {}).get("guard", True))
    mc = hold_centre(skel, race, main, guard)
    oc = hold_centre(skel, race, off, False)
    return {"g2": grip2_point(item, skel, race, main),
            "main_centre": [float(mc[0]), float(mc[1])],
            "main_dir": [float(v) for v in hold_frame(item, skel, race, main)["ax"]],
            "off_centre": [float(oc[0]), float(oc[1])],
            "off_dir": [float(v) for v in hold_frame(item, skel, race, off)["ax"]]}


def string_frame(item, skel, race, side="r"):
    """A bow's string in race pack px, bind, held in `side` (item.json hold.string):
        nocks    the two nock points (hold.string.nocks through fit_points)
        mid      their midpoint, where the straight string's middle is
        n        unit normal of the nock line, toward the grip (the stave): a draw pulls
                 the string's middle along -n
        draw_px  full draw depth: hold.string.draw (world px) x the hold frame's pack px
                 per world px (held_scale in it), capped by hold.string.max_draw_ratio
                 (k > 1, optional): at full draw neither string half may be longer than
                 k x half the nock spacing, so draw_px <= half x sqrt(k^2 - 1)
        edge_px, core_px  the drawn string's full and core widths (item px x pack px per
                 item px)
    None when the item has no hold.string. RigFit.string_frame is the twin."""
    st = item.get("hold", {}).get("string")
    if not isinstance(st, dict):
        return None
    xy, _n, _w = fit_points(item, skel, race, np.asarray(st["nocks"], float), side)
    n0 = xy[0]
    n1 = xy[1]
    mid = (n0 + n1) * 0.5
    d = n1 - n0
    nv = np.array([-d[1], d[0]]) / max(float(np.hypot(d[0], d[1])), 1e-9)
    hf = hold_frame(item, skel, race, side)
    if float(np.dot(nv, np.asarray(hf["o"], float) - mid)) < 0.0:
        nv = -nv
    per_item = float(hf["lx"]) / float(item["frames"]["grip"]["lx"])
    w = float(st.get("width", 0.0)) * per_item
    draw_px = float(st.get("draw", 0.0)) * float(hf["lx"])
    k = float(st.get("max_draw_ratio", 0.0))
    if k > 1.0:
        draw_px = min(draw_px, float(np.hypot(d[0], d[1])) * 0.5 * math.sqrt(k * k - 1.0))
    return {"nocks": [[float(n0[0]), float(n0[1])], [float(n1[0]), float(n1[1])]],
            "mid": [float(mid[0]), float(mid[1])], "n": [float(nv[0]), float(nv[1])],
            "draw_px": draw_px,
            "edge_px": w, "core_px": w * float(st.get("core", 0.4))}


def held_tail(item, mesh):
    """Per mesh cell: True when the cell lies well behind the item's hold point (its
    `grip` frame origin: the back of the guard, or the middle of a shaft), i.e. on the
    pommel/butt side. When the item's hold says tail "under" those cells are drawn at the
    slot's tail_z: under the fist and the item's front, over the body and sleeves. The
    cut is TAIL_BACK world px behind the hold point, so it is hidden by the fist."""
    f = item["frames"]["grip"]
    x0, y0, step = mesh["x0"], mesh["y0"], mesh["step"]
    c = np.array([(x0 + (i + 0.5) * step, y0 + (j + 0.5) * step) for i, j in mesh["cells"]], float)
    return ((c - np.asarray(f["o"], float)) @ np.asarray(f["ax"], float)) < -TAIL_BACK * float(f["lx"])


def held_layers(item, skel, race, side):
    """How a held item is layered on this race side: (front z, tail z or None).
    tail z None = the item is drawn in one piece."""
    slot = skel["slots"][item["slot"]]
    hold = item.get("hold", {})
    if not hand_rig_ok(race, side):
        return slot["z"], None
    if hold.get("layer") == "over":
        return slot.get("over_z", slot["z"]), None
    if hold.get("tail", "under") == "under" and "hold" in item:
        return slot["z"], slot.get("tail_z", slot["z"])
    return slot["z"], None


def item_z(item, skel):
    """The draw layer of an item's art (held items: see held_layers): the slot's z, plus
    the item's `layer` - 1 in a slot that has `layers` (torso garments, back items)."""
    slot = skel["slots"][item["slot"]]
    return int(slot["z"]) + (int(item.get("layer", 1)) - 1 if "layers" in slot else 0)


def over_z(item, skel):
    """The draw layer of an item's `over` piece (docs 3.7, back items): a second picture
    on the same frames, the part of a cape or pack that lies ON the wearer (mantle,
    collar, straps). The item's art is drawn whole under the body at item_z; the over
    piece is drawn again at the slot's `over_z` (above torso garments, under the head),
    offset by `layer` like the art, so a pack's straps lie over a cape's mantle."""
    slot = skel["slots"][item["slot"]]
    return int(slot.get("over_z", slot["z"])) + (int(item.get("layer", 1)) - 1 if "layers" in slot else 0)


def under_z(item, skel):
    """The draw layer of a held item's `under` piece: a second picture on the same frames
    (item.json "under": {"art", "mesh"}), the part the bow arm passes OVER (a bow's string).
    It is drawn under the arms (the slot's `under_z`, else one below body_layers
    arms_over_garments), over the body and torso garments; the item's art stays at the
    slot's z. Twin: RigFit.under_z."""
    slot = skel["slots"][item["slot"]]
    return int(slot.get("under_z", int(skel["body_layers"]["arms_over_garments"]) - 1))


def hand_poses(items, skel, race):
    """{"l": pose, "r": pose} for a race wearing `items` (loaded item dicts): a hand is
    "grip" when a held item occupies it, or is the support hand of a two-handed item."""
    poses = {"l": "open", "r": "open"}
    for item in items:
        slot = skel["slots"][item["slot"]]
        if item["slot"] in ("main_hand", "off_hand"):
            poses[slot["side"]] = item.get("hold", {}).get("pose", "grip")
            if int(item.get("hold", {}).get("hands", 1)) == 2:
                poses["l" if slot["side"] == "r" else "r"] = "grip"
    return {s: (p if hand_rig_ok(race, s) else "open") for s, p in poses.items()}


def glove_cut(hs):
    """Art x (px) left of which a GLOVED fist is not drawn: just behind the wrist line."""
    fp = hs["poses"]["grip"]["frames"]["palm"]
    return float(fp["o"][0]) - 0.12 * float(fp["ly"])


def glove_ok(item, race, side):
    """True when a hands item can use the hand rig on this side (else the legacy
    one-image fit to the hand frame is used)."""
    return "hand" in item and hand_rig_ok(race, side)


# ---------------------------------------------------------------- head enclosure, trunk over feet
#
# ENCLOSING HEADWEAR. An item pack may say `"encloses": true` (a great helm, a deep hood): while
# it is worn the wearer's face is not drawn at all, so ears, jaw, tusks and long noses cannot
# stick out of it. build_race writes the overlay `bare` for that: the head's bounding box of the
# body painting with the head's pixels replaced by plain skin where the trunk is under the head
# and by nothing elsewhere. The body is drawn with that box cut out (`cut_rect`), and the box is
# drawn either from the painting (normal) or from `bare` (enclosed); the `head` overlay is hidden.
# The HAIR stays: build_race writes the overlay `hair` (the `head` overlay's hair-labelled pixels)
# and it is drawn in the head's place while the head is enclosed. A helm covers the hair on top of
# the head and the rest spills out from under it. Without it, a helm smaller than the mane bared
# what the painting never had: nothing was painted under hair that lies on shoulders and arms.
#
# TRUNK OVER FEET. On a pack whose legs are hidden the feet peek out from under the belly, and a
# boot is larger than the foot it covers. build_race writes the overlay `trunk`: the trunk's own
# pixels around the feet, drawn again above feet items (body_layers.trunk_over_feet) and below
# everything else that is worn, so the trunk hides the part of a boot that is under it.
#
# ENCLOSING FOOTWEAR. The same flag on a FEET item (boots, sabatons): while it is worn the wearer's
# bare feet are not drawn, so splayed toes, claws and webbing cannot stick out past a boot whose
# toe is narrower than the foot. The feet are cut-outs of the painting like the open hands:
# build_race stores `parts.foot_l` / `parts.foot_r` (the foot label's cells, its painted outline
# included). The body and the head's box are drawn with those cells cut out (`cut_part`), and the
# cells are drawn as their own pieces, hidden while enclosing footwear is worn. Only foot pixels
# go: the trunk, a tail or a muzzle beside the feet stay. `bare` is written without the feet, so
# the rule is the same under an enclosing helm. Footwear without the flag (a sandal) and a pack
# without foot cut-outs keep the feet.

def encloses(items, slot="head"):
    """True when any of the loaded item dicts of `slot` encloses its anatomy: "head" = the head
    is not drawn (its hair is: the `hair` overlay), "feet" = the bare feet are not drawn."""
    return any(bool(i.get("encloses")) and i.get("slot") == slot for i in items)


def head_hidden(items, race=None):
    """True when worn headwear takes the wearer's head off the picture: encloses(items, "head").
    The race's `hair` overlay is drawn in its place."""
    return encloses(items, "head")


def head_box(race):
    """(x0, y0, x1, y1) of the `bare` overlay in pack px, or None when the pack has none."""
    b = race.get("overlays", {}).get("bare")
    if not b:
        return None
    return (float(b["offset"][0]), float(b["offset"][1]),
            float(b["offset"][0] + b["size"][0]), float(b["offset"][1] + b["size"][1]))


FOOT_PARTS = ("foot_l", "foot_r")


def foot_parts(race):
    """[(name, part)] of the pack's foot cut-outs (race.json "parts"), empty when it has none."""
    parts = race.get("parts", {})
    return [(n, parts[n]) for n in FOOT_PARTS if n in parts and parts[n]["runs"]]


def cut_part(quads, part, overlap=PART_OVERLAP):
    """Quads with a stored cut-out's cells removed. A quad that overlaps the cut-out's box is
    split into: above, below, left, right of the box (as cut_rect), then, row by row of the
    cut-out's grid, the gaps between its runs (each grown by `overlap`, so rows leave no crack)."""
    bx0, by0, bx1, by1 = part_bbox(part)
    s = float(part["step"])
    rows = {}
    for j, i0, i1 in part["runs"]:
        rows.setdefault(int(j), []).append((float(i0) * s, float(i1) * s))
    out = []
    for x0, y0, x1, y1 in quads:
        if x1 <= bx0 or x0 >= bx1 or y1 <= by0 or y0 >= by1:
            out.append((x0, y0, x1, y1))
            continue
        if y0 < by0:
            out.append((x0, y0, x1, by0))
        if y1 > by1:
            out.append((x0, by1, x1, y1))
        ya, yb = max(y0, by0), min(y1, by1)
        if x0 < bx0:
            out.append((x0, ya, bx0, yb))
        if x1 > bx1:
            out.append((bx1, ya, x1, yb))
        xa, xb = max(x0, bx0), min(x1, bx1)
        j = int(math.floor(ya / s))
        while j * s < yb:
            ra, rb = max(j * s, ya), min((j + 1) * s, yb)
            cur = xa
            for a, b in sorted(rows.get(j, [])):
                if b <= cur or a >= xb:
                    continue
                if a > cur:
                    out.append((cur - overlap, ra - overlap, a + overlap, rb + overlap))
                cur = b
            if cur < xb:
                out.append((cur - overlap, ra - overlap, xb + overlap, rb + overlap))
            j += 1
    return out


def head_box_quads(race, overlap=PART_OVERLAP):
    """The quads the head's box is drawn with: the box grown by `overlap`, minus the foot
    cut-outs (feet that lie inside the head's box are drawn by their own pieces). [] = no box."""
    box = head_box(race)
    if box is None:
        return []
    quads = [(box[0] - overlap, box[1] - overlap, box[2] + overlap, box[3] + overlap)]
    for _, part in foot_parts(race):
        quads = cut_part(quads, part, overlap)
    return quads


def cut_rect(quads, box):
    """Quads with the rectangle `box` removed. A quad that overlaps it is split into up to four,
    in this order: above, below, left, right."""
    bx0, by0, bx1, by1 = box
    out = []
    for x0, y0, x1, y1 in quads:
        if x1 <= bx0 or x0 >= bx1 or y1 <= by0 or y0 >= by1:
            out.append((x0, y0, x1, y1))
            continue
        if y0 < by0:
            out.append((x0, y0, x1, by0))
        if y1 > by1:
            out.append((x0, by1, x1, y1))
        ya, yb = max(y0, by0), min(y1, by1)
        if x0 < bx0:
            out.append((x0, ya, bx0, yb))
        if x1 > bx1:
            out.append((bx1, ya, x1, yb))
    return out


def body_quads(race, skel):
    """The quads the body polygon is drawn with: the painting minus the open hands (hand rig),
    minus the head box (enclosing headwear) and minus the foot cut-outs (enclosing footwear), cut
    in that order. None = nothing to cut, the body is one sprite."""
    w, h = float(race["size"][0]), float(race["size"][1])
    rest = None
    if race_hand_set(race, skel) is not None and all(hand_rig_ok(race, s) for s in "lr"):
        rest = rest_quads(race["size"], [race["parts"]["hand_l"], race["parts"]["hand_r"]])
    box = head_box(race)
    feet = foot_parts(race)
    if rest is None and box is None and not feet:
        return None
    if rest is None:
        rest = [(0.0, 0.0, w, h)]
    if box is not None:
        rest = cut_rect(rest, box)
    for _, part in feet:
        rest = cut_part(rest, part)
    return rest
