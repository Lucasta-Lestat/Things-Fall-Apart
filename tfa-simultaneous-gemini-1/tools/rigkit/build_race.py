"""Re-derive a race pack's frames from its own label map.

    python -m tools.rigkit.build_race [race[/variant] ...]      (default: all)
    python -m tools.rigkit.build_race --face [race[/variant] ...]            only re-measure the eye line
    python -m tools.rigkit.build_race --eye <race>[/<variant>]=<v|auto>      pin it by hand, then build
    python -m tools.rigkit.build_race --hair [race ...]            write only the `hair` and `bare` overlays
    python -m tools.rigkit.build_race --skull <race>[/<variant>]=<r>[,<fwd>]|head|auto   pin the skull, then build

Run after editing labels.png, or after dropping a new variant folder in
Rigs/races/<race>/. A variant folder needs only:

    race.json   {"inherits": "default"}            re-skin: same silhouette, new body.png
    race.json   {"inherits": "default", "labels": "labels.png"}   new build: own labels too

Frames listed in "pinned" are hand-set and are left alone.
"""
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import anim_parts, core, skin
from .skin import loose_hair, shoulder_capsule
from .derive import EYE_MIN_CONF, PALETTE, LabelError, _radius, derive_frames, eye_line, hand_parts, label_masks, skin_ramp, skull_frame


OVERLAY_FEATHER = 0.9    # px (sigma) the head / over-garment overlays' label edge is feathered by
BARE_GROW = 3            # px the head label is grown by, so the head's painted contour goes with it
BARE_PAD = 2             # px of untouched painting kept round the box
HAIR_CLOSE = 0.22        # `hair` overlay: gaps in the hair narrower than twice this many head radii are filled
FEET_REACH = (2.0, 3.5)  # trunk-over-feet region, in foot half-widths either side / half-lengths north


SHOULDER_OFF = 0.85      # upper-arm half-thicknesses the shoulder joint may lie off the arm's midline
CAPSULE_OPEN = 9        # px: hidden shoulder skin narrower than this is not painted (bare_patch)
SHOULDER_FIT = (0.35, 0.95)  # the stretch of the upper arm (shares of its length) the midline is read on
SLEEVE_FIT = 1.15       # front reach of the arm's root, in sleeve-side scales, a sleeve is cut for (sleeve_reach)
# race.json "shoulder_joint" (a hand decision, packs with an "install" block only; default "midline"):
#   midline  shoulders_on_midline may move the joint into the arm's middle (the head hides the back
#            of the root). At rest the sleeve's cap then sits where the arm's middle is.
#   seam     the joint stays where derive.py found it, on the arm / trunk seam, and the sleeve is
#            widened BEHIND the axis instead (sleeve_reach, back=True) so it still covers the whole
#            root. For a pack whose arm root lies out in the open beside a mane, not under the head:
#            with the joint in the arm's middle the hanging arm's sleeve cap stands beside the horn,
#            cut off from the garment's body by the mane and the forearm (mephistkin_female).
SHOULDER_MODES = ("midline", "seam")


def arm_midline(up, shoulder, elbow):
    """The point on the upper arm's painted midline at the shoulder's own distance along the arm:
    the midline is the straight line through the middles of the label `up` across the arm, read
    on the outer stretch of the arm (SHOULDER_FIT), where no head or trunk hides part of it."""
    sh = np.asarray(shoulder, float).copy()
    el = np.asarray(elbow, float)
    ys, xs = np.nonzero(up)
    p = np.stack([xs + 0.5, ys + 0.5], axis=1)
    for _ in range(4):
        length = float(np.hypot(*(el - sh)))
        ax = (el - sh) / length
        perp = np.array([-ax[1], ax[0]])
        t, v = (p - sh) @ ax, (p - sh) @ perp
        sel = (t > SHOULDER_FIT[0] * length) & (t < SHOULDER_FIT[1] * length)
        bins = np.round(t[sel]).astype(int)
        vs = v[sel]
        ts = np.unique(bins)
        if len(ts) < 8:
            return None
        mids = [(vs[bins == b].min() + vs[bins == b].max()) / 2.0 for b in ts]
        sh = sh + perp * float(np.polyfit(ts, mids, 1)[1])
    return sh


def shoulders_on_midline(frames, masks, notes):
    """derive.py puts the shoulder joint where the upper arm's label meets the TRUNK's. On a pack
    whose head hides the back of the arm's root (a big skull, a mushroom cap, a mane: the arm then
    meets the visible trunk only along its front), that point lies well in front of the arm: the
    joint is beside the arm instead of in it. Every sleeve is hung on that joint, so the cloth
    sat in front of the arm, left the back of the shoulder bare, and the bare strip turned into a
    skin tip beside the robe as soon as the arm was lowered (cerebrals_male, gnome_female,
    mephistkin_female in dark_robes).

    A joint further than SHOULDER_OFF upper-arm half-thicknesses from the arm's painted midline
    (arm_midline) is moved onto it; the frame's axis, length and thickness are measured again from
    there. The torso frame is left where it is. Packs whose joint is nearer are not touched, and
    a hand-pinned upper-arm frame wins (pins are applied after this). build() applies it only to
    packs installed from a top-down painting (race.json "install"). Returns the moved sides."""
    moved = []
    for s in ("l", "r"):
        fu, ff, up = frames.get("upperarm_" + s), frames.get("forearm_" + s), masks.get("upperarm_" + s)
        if fu is None or ff is None or up is None:
            continue
        o, el = np.asarray(fu["o"], float), np.asarray(ff["o"], float)
        sh = arm_midline(up, o, el)
        if sh is None:
            continue
        off = float(np.hypot(*(sh - o))) / float(fu["ly"])
        if off <= SHOULDER_OFF:
            continue
        frames["upperarm_" + s] = core.make_frame(sh, el, np.hypot(*(el - sh)), _radius(up, sh, el))
        moved.append(s)
        notes.append("shoulder %s: the joint lay %.2f upper-arm half-thicknesses off the arm's midline "
                     "(the head hides the back of the arm's root); moved onto it, %.1f px" % (s, off, float(np.hypot(*(sh - o)))))
    return moved


def sleeve_reach(frames, masks, notes, back=False):
    """A sleeve is fitted across the arm by the upper-arm frame's across scale, which derive.py
    sets to the label's MEAN half-thickness. A sleeve is cut for an arm whose root reaches about
    that far in front of the joint (the median pack: 0.99 of it; nine packs in ten: under 1.26;
    the sleeves of Rigs/items reach 1.05 to 1.16). Where the painted root is much deeper in front
    (an armpit web under a big head, a thick arm painted from above: 1.4 to 2.6 on
    cerebrals_male, gnome_female, goblin_female, mephistkin_female, quadrelf_female), the sleeve
    covers the back of the arm only, and the bare front of the root shows as a strip of skin
    under the sleeve as soon as the arm swings out from under the head.

    The front reach is the skin.shoulder_capsule measure (the CAPSULE_PCT percentile of the
    label's reach across the axis on CAPSULE_SPAN of the arm). When it is more than SLEEVE_FIT
    times the frame's across scale, the frame's FRONT side gets reach / SLEEVE_FIT (`ly` or
    `ly_neg`, whichever faces the trunk's front); the back side and everything that measures the
    limb itself (core.half: joint bands, cut-outs, gate reaches) keep the mean half-thickness.
    Only the garment fit reads the wider side. Returns the widened sides.

    `back` (a pack whose shoulder joint stays on the trunk seam, race.json "shoulder_joint":
    "seam"): the BACK side is measured the same way and widened by the same rule. There the
    joint lies on the arm's front edge and the whole root is behind it, so a sleeve cut to the
    mean half-thickness left the back of the shoulder bare (the skin tip beside a robe). If both
    sides are deeper than a sleeve is cut for, only the deeper one is widened: the other across
    scale must stay the limb's mean half-thickness, which core.half reads."""
    out = []
    front = core._perp(frames["torso"])
    for s in ("l", "r"):
        f, up = frames.get("upperarm_" + s), masks.get("upperarm_" + s)
        if f is None or up is None or not up.any():
            continue
        perp = core._perp(f)
        sign = 1.0 if float(perp @ front) >= 0 else -1.0
        ys, xs = np.nonzero(up)
        px, py = xs + 0.5 - float(f["o"][0]), ys + 0.5 - float(f["o"][1])
        t = px * float(f["ax"][0]) + py * float(f["ax"][1])
        v = (px * perp[0] + py * perp[1]) * sign
        sel = (t > skin.CAPSULE_SPAN[0] * float(f["lx"])) & (t < skin.CAPSULE_SPAN[1] * float(f["lx"]))
        if not sel.any():
            continue
        col = np.round(t[sel]).astype(int)
        vs = v[sel]
        reach = float(np.percentile([vs[col == c].max() for c in np.unique(col)], skin.CAPSULE_PCT))
        ly = core.half(f)
        behind = float(np.percentile([(-vs[col == c]).max() for c in np.unique(col)], skin.CAPSULE_PCT)) if back else 0.0
        if behind > SLEEVE_FIT * ly and behind > reach:
            wide = round(behind / SLEEVE_FIT, 3)
            if sign > 0:
                f["ly_neg"] = wide
            else:
                f["ly"], f["ly_neg"] = wide, round(ly, 3)
            out.append(s)
            notes.append("sleeve side %s: the arm's root reaches %.2f half-thicknesses behind its axis (the joint is on "
                         "the trunk seam); the frame's back scale is %.1f px (mean half-thickness %.1f)" % (s, behind / ly, wide, ly))
            continue
        if reach <= SLEEVE_FIT * ly:
            continue
        wide = round(reach / SLEEVE_FIT, 3)
        if sign > 0:
            f["ly"], f["ly_neg"] = wide, round(ly, 3)
        else:
            f["ly_neg"] = wide
        out.append(s)
        notes.append("sleeve side %s: the arm's root reaches %.2f half-thicknesses in front of its axis; "
                     "the frame's front scale is %.1f px (mean half-thickness %.1f)" % (s, reach / ly, wide, ly))
    return out


def bare_patch(body_rgba, masks, frames):
    """The `bare` overlay (core.py, head enclosure): the head's box of the painting with the head
    removed. Under the head the trunk is plain skin, inpainted from the body around it; "under the
    head" is the torso frame's own footprint (a squarish ellipse), so ears and hair that hang past
    the trunk become nothing. Returns (RGBA crop, (x0, y0)) or None."""
    head = np.zeros(body_rgba.shape[:2], bool)
    for name in ("face", "hair"):
        if name in masks:
            head |= masks[name]
    if not head.any() or "torso" not in frames:
        return None
    h, w = head.shape
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * BARE_GROW + 1, 2 * BARE_GROW + 1))
    gone = cv2.dilate(head.astype(np.uint8), k) > 0
    ys, xs = np.nonzero(gone)
    x0, x1 = max(int(xs.min()) - BARE_PAD, 0), min(int(xs.max()) + 1 + BARE_PAD, w)
    y0, y1 = max(int(ys.min()) - BARE_PAD, 0), min(int(ys.max()) + 1 + BARE_PAD, h)
    m = 64                                              # context the fill is drawn from
    cx0, cy0, cx1, cy1 = max(x0 - m, 0), max(y0 - m, 0), min(x1 + m, w), min(y1 + m, h)
    crop = body_rgba[cy0:cy1, cx0:cx1]
    g = gone[cy0:cy1, cx0:cx1]
    # plain skin: the trunk's own colour away from its contour lines, spread smoothly under the head
    skin = masks["body"][cy0:cy1, cx0:cx1] & ~g & (crop[:, :, 3] > 200)
    skin = cv2.erode(skin.astype(np.uint8), cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (11, 11))) > 0
    if int(skin.sum()) < 30:
        skin = ~g & (crop[:, :, 3] > 200)
    if int(skin.sum()) < 30:
        return None
    sig = max(8.0, 0.10 * max(x1 - x0, y1 - y0))
    wt = cv2.GaussianBlur(skin.astype(np.float32), (0, 0), sig)
    mean = crop[:, :, :3][skin].astype(np.float32).mean(0)
    fill = np.zeros(crop.shape[:2] + (3,), np.float32)
    for c in range(3):
        num = cv2.GaussianBlur(np.where(skin, crop[:, :, c], 0).astype(np.float32), (0, 0), sig)
        fill[:, :, c] = np.where(wt > 0.02, num / np.maximum(wt, 1e-4), mean[c])
    yy, xx = np.mgrid[cy0:cy1, cx0:cx1]
    U, V = core.frame_local(frames["torso"], np.stack([xx.ravel(), yy.ravel()], 1).astype(float))
    under = ((np.abs(U) ** 3 + np.abs(V) ** 3) <= 1.0).reshape(g.shape)
    keep = g & under
    # ... and the shoulders: hair, an ear or a horn that lies over a shoulder hides skin of the
    # arm's root, which comes out from under the head as soon as the arm turns (the lowered
    # shoulder beside a rigid plate strap showed a notch there). The arm's own band, run on to
    # the joint, is skin (skin.shoulder_capsule; the skin mesh carries it with the arm).
    # Slivers are left out (an opening by CAPSULE_OPEN px): where a horn tip or a lock crosses the
    # band's edge the hidden piece is a few px wide, and the arm carried it along as a loose stroke.
    cap = g & shoulder_capsule(frames, masks, head.shape)[cy0:cy1, cx0:cx1] & ~keep
    ko = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (CAPSULE_OPEN, CAPSULE_OPEN))
    keep |= cap & (cv2.morphologyEx((cap | keep | (~g & (crop[:, :, 3] > 127))).astype(np.uint8), cv2.MORPH_OPEN, ko) > 0)
    # ... and a horn or an ear that crossed an arm, or lay between a shoulder and the hair: a gap
    # in what stays (the body without the head, and the hair, which is drawn under an enclosing
    # helm) narrower than twice HAIR_CLOSE head radii is skin too, never a notch
    if "head" in frames:
        hair = masks["hair"][cy0:cy1, cx0:cx1] if "hair" in masks else np.zeros(g.shape, bool)
        flesh = ~g & (crop[:, :, 3] > 127)
        stays = flesh | hair
        r = max(2, int(round(HAIR_CLOSE * float(frames["head"]["lx"]))))
        kk = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
        closed = cv2.morphologyEx(np.pad(stays, r).astype(np.uint8), cv2.MORPH_CLOSE, kk)[r:-r, r:-r] > 0
        # only beside the body: a gap between two locks of hair out over the background stays empty
        # (skin there would show as a coloured fringe round the hair)
        keep |= g & closed & ~hair & (cv2.dilate(flesh.astype(np.uint8), kk) > 0)
    # the patch's own contour, where it now borders nothing
    solid = keep | (~g & (crop[:, :, 3] > 127))
    dist = cv2.distanceTransform(solid.astype(np.uint8), cv2.DIST_L2, 3)
    line = np.clip(1.0 - (dist - 1.0) / 2.5, 0.0, 1.0)[:, :, None] * 0.62
    fill = fill * (1.0 - line)
    out = crop.copy()
    out[keep, :3] = np.clip(fill[keep] + 0.5, 0, 255).astype(np.uint8)
    out[keep, 3] = 255
    out[g & ~keep] = 0
    # A LOOSE lock (skin.loose_hair: hair lying beside an arm, apart from the head; drawn under
    # the arms in animated mode) gets no skin rim. The gap rule above would paint the 3 px round
    # it as skin with a contour line: a ring floating beside the arm, which the arm's skin mesh
    # then carries along as a stroke (seen on mephistkin_female's forearms and over her sleeves).
    # Round a loose lock a labelled body pixel keeps the painting, anything else is nothing.
    # Only packs with loose locks are touched (mephistkin_female, aedelf_female/legacy): every
    # other bare.png is byte-identical with or without this rule.
    loose = loose_hair(masks, frames, head.shape)
    if loose.any():
        d_lo = cv2.distanceTransform((~loose).astype(np.uint8), cv2.DIST_L2, 5)
        rest = head & ~loose
        d_re = cv2.distanceTransform((~rest).astype(np.uint8), cv2.DIST_L2, 5) if rest.any() else np.full(head.shape, 1e9, np.float32)
        labelled = np.zeros(head.shape, bool)
        for mk in masks.values():
            labelled |= mk
        rim = (gone & ~head & (d_lo < d_re))[cy0:cy1, cx0:cx1]
        lab_c = labelled[cy0:cy1, cx0:cx1]
        out[rim & lab_c] = crop[rim & lab_c]
        out[rim & ~lab_c] = 0
    return out[y0 - cy0:y1 - cy0, x0 - cx0:x1 - cx0], (x0, y0)


def trunk_patch(body_rgba, masks, frames):
    """The `trunk` overlay (core.py, trunk over feet): the trunk's pixels around the feet, for a
    pack whose legs are hidden. Returns (RGBA crop, (x0, y0)) or None."""
    if "leg_l" in frames or "leg_r" in frames or "body" not in masks:
        return None
    h, w = masks["body"].shape
    region = np.zeros((h, w), bool)
    for s in "lr":
        f = frames.get("foot_" + s)
        if f is None:
            continue
        ox, oy, half_len, half_w = f["o"][0], f["o"][1], f["lx"], f["ly"]
        xa, xb = int(max(ox - (1 + FEET_REACH[0]) * half_w, 0)), int(min(ox + (1 + FEET_REACH[0]) * half_w, w))
        ya, yb = int(max(oy - FEET_REACH[1] * half_len, 0)), int(min(oy + half_len + 2, h))
        region[ya:yb, xa:xb] = True
    m = masks["body"] & region
    if int(m.sum()) < 20:
        return None
    ys, xs = np.nonzero(m)
    x0, x1, y0, y1 = int(xs.min()), int(xs.max()) + 1, int(ys.min()), int(ys.max()) + 1
    cut = body_rgba[y0:y1, x0:x1].copy()
    cut[:, :, 3] = np.where(m[y0:y1, x0:x1], cut[:, :, 3], 0)
    return cut, (x0, y0)


def parts_mask(parts, shape):
    """The cells of stored cut-outs (race.json "parts") as one mask of `shape` (h, w)."""
    m = np.zeros(shape, np.uint8)
    for part in parts:
        for x0, y0, x1, y1 in core.part_quads(part, 0.0):
            cv2.rectangle(m, (int(x0), int(y0)), (min(int(x1), shape[1]) - 1, min(int(y1), shape[0]) - 1), 1, -1)
    return m > 0


def hair_overlay(folder, body_rgba, masks, frames=None):
    """Write the `hair` overlay: the hair label's pixels alone, feathered like `head`. It is drawn
    in the head's place while enclosing headwear hides the head (core.py), so the hair a helm does
    not cover spills out from under it and nothing unpainted is bared.

    Gaps are closed: where a horn or an ear (face label) lies between locks of hair and beyond the
    trunk, taking the face away leaves a notch with nothing painted in it. Such pixels (inside the
    hair's closing by HAIR_CLOSE head radii, outside the torso frame's footprint, where `bare`
    is empty too) are filled with the colour of the nearest hair. Returns the race.json entry, or
    None (and removes the file) when the pack has no hair label."""
    path = os.path.join(folder, "hair.png")
    m = masks.get("hair")
    if m is None or not m.any():
        if os.path.exists(path):
            os.remove(path)
        return None
    rgba = body_rgba
    face = masks.get("face")
    if frames is not None and face is not None and "head" in frames and "torso" in frames:
        r = max(2, int(round(HAIR_CLOSE * float(frames["head"]["lx"]))))
        k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
        closed = cv2.morphologyEx(np.pad(m, r).astype(np.uint8), cv2.MORPH_CLOSE, k)[r:-r, r:-r] > 0
        yy, xx = np.nonzero(closed & face)
        if len(yy):
            U, V = core.frame_local(frames["torso"], np.stack([xx, yy], 1).astype(float))
            keep = (np.abs(U) ** 3 + np.abs(V) ** 3) > 1.0          # beyond the trunk: `bare` has nothing there
            gap = np.zeros(m.shape, bool)
            gap[yy[keep], xx[keep]] = True
            if gap.any():
                # nearest hair pixel, taken a little inside the hair so its contour line is not smeared
                core_hair = cv2.erode(m.astype(np.uint8), cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))) > 0
                src = core_hair if core_hair.any() else m
                _, idx = cv2.distanceTransformWithLabels((~src).astype(np.uint8), cv2.DIST_L2, 5,
                                                         labelType=cv2.DIST_LABEL_PIXEL)
                sy, sx = np.nonzero(src)
                lut = np.zeros((int(idx.max()) + 1, 2), np.int64)
                lut[idx[sy, sx]] = np.stack([sy, sx], 1)
                near = lut[idx[gap]]
                rgba = body_rgba.copy()
                rgba[gap, :3] = body_rgba[near[:, 0], near[:, 1], :3]
                soft_rgb = cv2.GaussianBlur(rgba[:, :, :3], (0, 0), 1.5)
                rgba[gap, :3] = soft_rgb[gap]
                rgba[gap, 3] = 255
                m = m | gap
    ys, xs = np.nonzero(m)
    x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    cut = rgba[y0:y1, x0:x1].copy()
    soft = cv2.GaussianBlur(m.astype(np.float32), (0, 0), OVERLAY_FEATHER)[y0:y1, x0:x1]
    soft = np.clip((soft - 0.25) / 0.5, 0.0, 1.0)
    cut[:, :, 3] = np.round(cut[:, :, 3] * soft).astype(np.uint8)
    Image.fromarray(cut, "RGBA").save(path, optimize=True)
    return {"file": "hair.png", "offset": [int(x0), int(y0)]}


def build_hair(race, variant):
    """Write only the head-enclosure overlays of a pack (`--hair`): `hair` with its race.json
    entry, and `bare` redrawn in place. Nothing else of the pack is touched."""
    d = core.race_dir(race, variant)
    path = os.path.join(d, "race.json")
    merged = core.load_race(race, variant)
    lab = np.array(Image.open(core.race_file(merged, "labels")).convert("RGB"))
    rgba = np.array(Image.open(core.race_file(merged, "art")).convert("RGBA"))
    if rgba.shape[:2] != lab.shape[:2]:
        raise LabelError("body.png and labels.png differ in size")
    own = core.load_json(path)
    if "overlays" not in own:
        return merged, "no overlays of its own: the parent's hair"
    masks = label_masks(lab)
    hair = hair_overlay(d, rgba, masks, merged.get("frames"))
    own["overlays"].pop("hair", None)
    if hair:
        own["overlays"]["hair"] = hair
    patch = bare_patch(rgba, masks, merged.get("frames", {})) if "bare" in own["overlays"] else None
    if patch is not None:
        # the same patch write_overlays makes (its box does not move: only its fill is redrawn)
        x0, y0 = patch[1]
        feet = [part for _, part in core.foot_parts(merged)]
        if feet:
            patch[0][parts_mask(feet, rgba.shape[:2])[y0:y0 + patch[0].shape[0], x0:x0 + patch[0].shape[1]]] = 0
        entry = {"file": "bare.png", "offset": [int(x0), int(y0)], "size": [int(patch[0].shape[1]), int(patch[0].shape[0])]}
        if entry != own["overlays"]["bare"]:
            raise LabelError("bare.png would move (%s -> %s): run a full build" % (own["overlays"]["bare"], entry))
        Image.fromarray(patch[0], "RGBA").save(os.path.join(d, "bare.png"), optimize=True)
    core.save_json(path, own)
    return core.load_race(race, variant), "hair: %s" % (hair,)


UNDER_FILL = "under_fill.png"
OVER_PATCH = "over_patch.png"
UNDER_TRIM = 4.0         # px of the over layer faded along its cut against the arm labels, where the fill is solid
UNDER_SEAM = 5.0         # px the over layer's other cut edges are feathered by where the fill carries on past them
OVER_PATCH_RING = 7      # px (ellipse) of the over layer copied down round the patch's footprint, so no seam opens
ARM_LABELS = ("upperarm_l", "upperarm_r", "forearm_l", "forearm_r", "hand_l", "hand_r")


def stored_paint(folder, name, shape):
    """A pack's stored extra paint (`under_fill.png` / `over_patch.png` in the pack's folder), or
    None: an RGBA picture (straight alpha) on the pack's canvas. Source files like labels_fix.png:
    a rebuild or a re-install applies them again (stored_paint_layers), `pack_check paint` guards it.

        under_fill.png   paint for places the painting leaves empty and a moved arm bares (naga_male:
                         the tail behind the T-posed arms). Laid UNDER the pixels of the `trunk`
                         overlay (trunk.png, body_layers.trunk_over_feet): over Body, under the
                         shoulder band, the arms and over.png, so it never hides the body.
        over_patch.png   a repaint of over-garment anatomy that replaces the over layer in its
                         footprint (naga_male: the coil's own loop opening closed). It is drawn at
                         the trunk overlay's level as well, on top of the fill, and over.png is
                         EMPTIED in its footprint: left in over.png (z 10) it draws above the
                         shoulder band (z 5), and a lifted arm's armpit skin went under tail scales."""
    path = os.path.join(folder, name)
    if not os.path.exists(path):
        return None
    px = np.array(Image.open(path).convert("RGBA"))
    if px.shape[:2] != tuple(shape):
        raise LabelError("%s is %s, the pack is %s: the painting or its crop changed, redo it"
                         % (name, px.shape[1::-1], tuple(shape)[::-1]))
    return px


def lay_over(top, bottom):
    """`top` composited over `bottom` (RGBA uint8, straight alpha)."""
    ta = top[:, :, 3:4].astype(np.float32) / 255
    ba = bottom[:, :, 3:4].astype(np.float32) / 255
    outa = ta + ba * (1 - ta)
    outc = (top[:, :, :3] * ta + bottom[:, :, :3] * ba * (1 - ta)) / np.maximum(outa, 1e-3)
    return np.dstack([outc, outa * 255]).round().clip(0, 255).astype(np.uint8)


def stored_paint_layers(over, lab, fill, patch):
    """(over layer, under layer), both pack-size RGBA: what a pack's stored paint makes of its over
    layer (`over`, pack-size RGBA or None) and what goes under the trunk overlay's own pixels.

    fill:  the over layer is faded UNDER_TRIM px along its cut against the arm labels where the fill
           is solid (the arm's contour line is baked into that edge; the fill shows through
           instead), and UNDER_SEAM px along its other cuts that the fill carries on past.
    patch: laid over the over layer's own pixels (its footprint and OVER_PATCH_RING px round it),
           that over the fill; the over layer is emptied in the patch's footprint."""
    h, w = lab.shape[:2]
    over = np.zeros((h, w, 4), np.uint8) if over is None else over.copy()
    under = np.zeros((h, w, 4), np.uint8)
    if fill is not None:
        arm = np.zeros((h, w), bool)
        for n in ARM_LABELS:
            arm |= (lab == np.array(PALETTE[n], np.uint8)).all(axis=2)
        fa = fill[:, :, 3]
        d = cv2.distanceTransform((~arm).astype(np.uint8), cv2.DIST_L2, 5)
        fade = np.where(fa >= 253, np.clip((d - 1.0) / UNDER_TRIM, 0, 1), 1.0)
        over[:, :, 3] = np.round(over[:, :, 3] * fade).astype(np.uint8)
        om = over[:, :, 3] > 128
        beyond = (fa > 250) & ~om
        near = cv2.dilate(beyond.astype(np.uint8), cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (13, 13))) > 0
        d2 = cv2.distanceTransform((~beyond).astype(np.uint8), cv2.DIST_L2, 5)
        fade2 = np.where(om & near & (fa > 250), np.clip((d2 - 0.5) / UNDER_SEAM, 0, 1), 1.0)
        over[:, :, 3] = np.round(over[:, :, 3] * fade2).astype(np.uint8)
        under = fill
    if patch is not None:
        foot = patch[:, :, 3] > 0
        k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * OVER_PATCH_RING + 1, 2 * OVER_PATCH_RING + 1))
        ring = cv2.dilate(foot.astype(np.uint8), k) > 0
        below = over.copy()
        below[~ring] = 0
        under = lay_over(lay_over(patch, below), under)
        over[foot, 3] = 0
    return over, under


def _crop_alpha(rgba):
    ys, xs = np.nonzero(rgba[:, :, 3] > 0)
    x0, x1, y0, y1 = int(xs.min()), int(xs.max()) + 1, int(ys.min()), int(ys.max()) + 1
    return rgba[y0:y1, x0:x1], (x0, y0)


def write_overlays(folder, body_rgba, lab, frames=None, feet=()):
    """Body pixels that must be drawn again ABOVE worn items: the head (over
    collars and capes) and any over-garment anatomy (crests, fins, tail coils).
    Cropped PNGs + their offset, so the engine needs no label map at runtime.
    `hair` is the hair alone (hair_overlay), drawn in the head's place under enclosing headwear.
    With `frames`, also `bare` (the head's box with the head removed, shown under
    enclosing headwear) and `trunk` (the trunk round the feet, drawn over boots). `feet` = the
    pack's foot cut-outs: `bare` is written without them, because the feet are drawn as their own
    pieces (core.py, enclosing footwear).
    A pack's stored paint (stored_paint: under_fill.png, over_patch.png) is laid under the `trunk`
    overlay's pixels and trims `over` (stored_paint_layers); any pack with these files gets them."""
    masks = label_masks(lab)
    out = {}
    fill = stored_paint(folder, UNDER_FILL, lab.shape[:2])
    patch = stored_paint(folder, OVER_PATCH, lab.shape[:2])
    under = None            # stored paint for under the trunk overlay's pixels (stored_paint_layers)
    groups = {"head": ("face", "hair"), "over": ("over_garment",)}
    for name, labels in groups.items():
        m = np.zeros(lab.shape[:2], bool)
        for l in labels:
            if l in masks:
                m |= masks[l]
        path = os.path.join(folder, name + ".png")
        stored = name == "over" and (fill is not None or patch is not None)
        if not m.any():
            if os.path.exists(path):
                os.remove(path)
            if stored:
                _, under = stored_paint_layers(None, lab, fill, patch)
            continue
        ys, xs = np.nonzero(m)
        x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
        cut = body_rgba[y0:y1, x0:x1].copy()
        # the label's edge is a hard staircase: feather it over about a pixel, so the head drawn
        # over a collar or a cape has a clean edge (under it the body shows the very same pixels)
        soft = cv2.GaussianBlur(m.astype(np.float32), (0, 0), OVERLAY_FEATHER)[y0:y1, x0:x1]
        soft = np.clip((soft - 0.25) / 0.5, 0.0, 1.0)
        cut[:, :, 3] = np.round(cut[:, :, 3] * soft).astype(np.uint8)
        if stored:
            whole = np.zeros(body_rgba.shape, np.uint8)
            whole[y0:y1, x0:x1] = cut
            whole, under = stored_paint_layers(whole, lab, fill, patch)
            if not (whole[:, :, 3] > 0).any():
                if os.path.exists(path):
                    os.remove(path)
                continue
            cut, (x0, y0) = _crop_alpha(whole)
        Image.fromarray(cut, "RGBA").save(path, optimize=True)
        out[name] = {"file": name + ".png", "offset": [int(x0), int(y0)]}
    hair = hair_overlay(folder, body_rgba, masks, frames)
    if fill is not None or patch is not None:
        if under is None:
            _, under = stored_paint_layers(None, lab, fill, patch)
        if not (under[:, :, 3] > 0).any():
            under = None
    if frames is not None or under is not None:
        for name, piece in (("bare", bare_patch(body_rgba, masks, frames) if frames is not None else None),
                            ("trunk", trunk_patch(body_rgba, masks, frames) if frames is not None else None)):
            path = os.path.join(folder, name + ".png")
            if name == "trunk" and under is not None:
                # the stored paint goes UNDER the trunk patch's own pixels; trunk.png grows to hold it
                whole = np.zeros(body_rgba.shape, np.uint8)
                if piece is not None:
                    px0, py0 = piece[1]
                    whole[py0:py0 + piece[0].shape[0], px0:px0 + piece[0].shape[1]] = piece[0]
                piece = _crop_alpha(lay_over(whole, under))
            if piece is None:
                if os.path.exists(path) and frames is not None:
                    os.remove(path)
                continue
            if name == "bare" and feet:
                x0, y0 = piece[1]
                gone = parts_mask(feet, body_rgba.shape[:2])[y0:y0 + piece[0].shape[0], x0:x0 + piece[0].shape[1]]
                piece[0][gone] = 0
            Image.fromarray(piece[0], "RGBA").save(path, optimize=True)
            out[name] = {"file": name + ".png", "offset": [int(piece[1][0]), int(piece[1][1])],
                         "size": [int(piece[0].shape[1]), int(piece[0].shape[0])]}
    if hair:
        out["hair"] = hair          # last: the order build_hair leaves, so a rebuild keeps the file's key order
    return out


def hand_rig(own, merged, body_rgba, lab, relabelled):
    """The hand rig's race data (docs 3.6): the skin ramp of THIS body, and, when the
    pack has its own labels, the open-hand cut-outs. Returns the (grip_u, wrist_u) to
    derive with ((None, 1) when no hand set is installed: the pack then keeps the old
    grip only)."""
    hs = core.race_hand_set(merged, core.skeleton())
    if hs is None:
        return None, 1.0
    skin = skin_ramp(body_rgba, lab)
    if skin is not None:
        own["skin"] = skin
    if relabelled:
        own["parts"] = hand_parts(lab)
    return float(hs["poses"]["grip"]["grip_u"]), float(hs["poses"]["grip"].get("wrist_u", 1.0))


def face_block(old, body_rgba, lab, frames):
    """The pack's `face` block: where the painting's eyes are, for open-faced headwear
    (core.face_slide). Measured by derive.eye_line; `{"by": "pinned"}` (set with `--eye`) is a
    value read off the painting by a person and is kept. A doubtful measurement is recorded
    without an `eye`, so nothing slides."""
    if old and old.get("by") == "pinned" and old.get("eye") is not None:
        return {"eye": float(old["eye"]), "by": "pinned"}
    if "head" not in frames:
        return None
    v, conf = eye_line(body_rgba, label_masks(lab), frames["head"])
    if v is None:
        return None
    if conf < EYE_MIN_CONF:
        return {"by": "unsure", "guess": v, "conf": conf}
    return {"eye": v, "by": "auto", "conf": conf}


def pin_eye(race, variant, v):
    """Hand-set a pack's eye line (head radii in front of the head frame's centre); "auto" unpins."""
    path = os.path.join(core.race_dir(race, variant), "race.json")
    own = core.load_json(path)
    if v == "auto":
        own.pop("face", None)
    else:
        own["face"] = {"eye": round(float(v), 3), "by": "pinned"}
    tail_last(own)
    core.save_json(path, own)


def skull_block(own, frames, lab):
    """Set or drop `frames["skull"]`: the skull under the hair, which rigid headwear is fitted to
    (core.head_fit, derive.skull_frame). It is read off the face round the eye line, so it follows
    the pack's `face` block, pins included. A hand-set skull (`--skull`, listed in "pinned") is
    kept. Returns the frame or None (the head frame is the skull)."""
    if "skull" in own.get("pinned", []) and "skull" in own.get("frames", {}):
        frames["skull"] = own["frames"]["skull"]
        return frames["skull"]
    frames.pop("skull", None)
    sk = skull_frame(label_masks(lab), frames.get("head"), (own.get("face") or {}).get("eye"))
    if sk:
        frames["skull"] = sk
    return sk


def tail_last(own):
    """Keep `anim` and then the skinning block as the file's LAST keys (the order anim_parts.apply
    and skin.apply write, and what their --check compares bytes against). A key added after them
    (a first `pinned` or `face` from --skull / --eye) would otherwise sit behind them and every
    such pack read as "not byte-stable". Returns `own`."""
    for k in ("anim", skin.KEY):
        if k in own:
            own[k] = own.pop(k)
    return own


def pin_skull(race, variant, v):
    """Hand-set a pack's skull: "<r>[,<fwd>]", r = its radius in half shoulder spans (torso.lx),
    fwd = its centre in head radii in front of the head frame's centre (default: its front edge on
    the head frame's front edge); "head" pins the skull to the head frame itself; "auto" unpins.
    For heads whose face is hidden (a mushroom cap) or misread (hair over the cheeks, a wide face)."""
    path = os.path.join(core.race_dir(race, variant), "race.json")
    own = core.load_json(path)
    pins = [n for n in own.get("pinned", []) if n != "skull"]
    if v == "head":
        # the head frame IS the skull (thick cropped hair the reading takes for a mane): helms
        # are fitted to `head`, as on a pack without a skull frame
        own["frames"]["skull"] = dict(own["frames"]["head"])
        pins.append("skull")
    elif v != "auto":
        head, half = own["frames"]["head"], float(own["frames"]["torso"]["lx"])
        vals = [float(x) for x in v.split(",")]
        r = vals[0] * half
        fwd = vals[1] * float(head["lx"]) if len(vals) > 1 else float(head["lx"]) - r
        own["frames"]["skull"] = core.make_frame((head["o"][0], head["o"][1] + fwd), ax=(1.0, 0.0), lx=r, ly=r)
        pins.append("skull")
    if pins:
        own["pinned"] = pins                        # in place: the file's key order is kept
    else:
        own.pop("pinned", None)
    tail_last(own)
    core.save_json(path, own)


def build_face(race, variant):
    """Re-measure only the `face` block of a pack that has its own labels (`--face`)."""
    path = os.path.join(core.race_dir(race, variant), "race.json")
    own = core.load_json(path)
    if "labels" not in own:
        return core.load_race(race, variant), "re-skin: the parent's face"
    merged = core.load_race(race, variant)
    lab = np.array(Image.open(core.race_file(merged, "labels")).convert("RGB"))
    rgba = np.array(Image.open(core.race_file(merged, "art")).convert("RGBA"))
    face = face_block(own.get("face"), rgba, lab, own.get("frames", {}))
    own.pop("face", None)
    if face:
        own["face"] = face
    if "frames" in own:
        skull_block(own, own["frames"], lab)        # the skull is read off the face at the eye line
    core.save_json(path, own)
    return core.load_race(race, variant), "face: %s" % (face,)


def build(race, variant):
    d = core.race_dir(race, variant)
    path = os.path.join(d, "race.json")
    own = core.load_json(path)
    merged = core.load_race(race, variant)
    if "labels" not in own and own.get("inherits"):
        # pure re-skin: frames come from the parent, nothing to derive
        body = Image.open(core.race_file(merged, "art"))
        if list(body.size) != list(merged["size"]):
            raise LabelError("re-skin body.png is %s, parent is %s: paint it on the parent's canvas "
                             "or give the variant its own labels.png" % (body.size, merged["size"]))
        lab = np.array(Image.open(core.race_file(merged, "labels")).convert("RGB"))
        rgba = np.array(body.convert("RGBA"))
        own["overlays"] = write_overlays(d, rgba, lab, merged.get("frames"),
                                         [part for _, part in core.foot_parts(merged)])
        hand_rig(own, merged, rgba, lab, False)
        core.save_json(path, own)
        return core.load_race(race, variant), "re-skin of %s" % own["inherits"]
    lab = np.array(Image.open(core.race_file(merged, "labels")).convert("RGB"))
    body = Image.open(core.race_file(merged, "art"))
    if body.size != (lab.shape[1], lab.shape[0]):
        raise LabelError("body.png %s and labels.png %s differ in size" % (body.size, lab.shape[1::-1]))
    rgba = np.array(body.convert("RGBA"))
    grip_u, wrist_u = hand_rig(own, merged, rgba, lab, True)
    # the bare feet as cut-outs (core.py, enclosing footwear), beside the open hands
    parts = {k: v for k, v in own.get("parts", {}).items() if not k.startswith("foot_")}
    parts.update(hand_parts(lab, "foot_"))
    if parts:
        own["parts"] = parts
    frames, notes = derive_frames(lab, float(merged["world_scale"]), grip_u, wrist_u)
    if own.get("install"):
        # only packs made from a top-down painting (install_plan): on a legacy three-quarter
        # painting the arm's root is drawn beside the trunk, the sleeve belongs where derive
        # puts it, and moving the joint took the cloth off the armpit (fit gate: cover fell
        # from 0.95 to 0.77 on mephistkin_female/legacy)
        # ... unless the pack says its joint stays on the trunk seam (SHOULDER_MODES)
        mode = own.get("shoulder_joint", "midline")
        if mode not in SHOULDER_MODES:
            raise LabelError("race.json shoulder_joint is %r, not one of %s" % (mode, ", ".join(SHOULDER_MODES)))
        if mode == "midline":
            shoulders_on_midline(frames, label_masks(lab), notes)
        else:
            notes.append("shoulder joints kept on the trunk seam (race.json shoulder_joint: seam)")
        # ... and a sleeve is as deep in front as the arm's painted root (see sleeve_reach)
        sleeve_reach(frames, label_masks(lab), notes, back=mode == "seam")
    for name in own.get("pinned", []):
        frames[name] = own["frames"][name]
    own["overlays"] = write_overlays(d, rgba, lab, frames,
                                     [part for _, part in core.foot_parts(own)])
    own["size"] = [int(lab.shape[1]), int(lab.shape[0])]
    own["notes"] = notes
    own["frames"] = frames
    face = face_block(own.get("face"), rgba, lab, frames)
    own.pop("face", None)
    if face:
        own["face"] = face
    sk = skull_block(own, frames, lab)
    # the animated rig's arm cut-outs and joint patches (hand_rig above rewrote "parts")
    anim_parts.apply(own, lab, core.race_file(merged, "labels"))
    # the skinning block (weight field, skin mesh, lift lines) is measured from the new frames
    skin.apply(own, dict(merged, frames=frames, parts=own.get("parts", {}), overlays=own["overlays"]), lab, rgba,
               core.race_file(merged, "labels"))
    core.save_json(path, own)
    return core.load_race(race, variant), "derived %d frames%s" % (
        len(frames), "; skull %.2f of the head frame" % (sk["lx"] / frames["head"]["lx"]) if sk else "")


def main(argv=None):
    args = list(argv if argv is not None else sys.argv[1:])
    while "--eye" in args:                          # --eye <race>[/<variant>]=<v|auto>
        i = args.index("--eye")
        target, v = args[i + 1].split("=")
        r, _, var = target.partition("/")
        pin_eye(r, var or "default", v)
        args[i:i + 2] = [target]
    while "--skull" in args:                        # --skull <race>[/<variant>]=<r>[,<fwd>]|auto
        i = args.index("--skull")
        target, v = args[i + 1].split("=")
        r, _, var = target.partition("/")
        pin_skull(r, var or "default", v)
        args[i:i + 2] = [target]
    face_only = "--face" in args
    hair_only = "--hair" in args
    args = [a for a in args if a not in ("--face", "--hair")]
    targets = [tuple(a.split("/")) if "/" in a else (a, None) for a in args]
    todo = [(r, v) for r, v in core.list_races()
            if not targets or (r, v) in targets or (r, None) in targets]
    failed = 0
    for r, v in todo:
        try:
            _, msg = (build_hair if hair_only else build_face if face_only else build)(r, v)
            print("[ok ] %-28s %s" % (r + "/" + v, msg))
        except (LabelError, FileNotFoundError, KeyError) as e:
            failed += 1
            print("[FAIL] %-28s %s" % (r + "/" + v, e))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
