"""The posed gate for the skinned rig: numbers for every race at seven key poses, before anyone
looks at pictures (docs/design/rig2_skinning.md section 10).

    python -m tools.rigkit.pose_check [--races a,b] [--variant default] [--outfits bare,shirt]

For every race x pose (rest, swing_right windup_end, swing_right hit, thrust windup_end, thrust
hit, and the corpse: death and death_mirror at their last frame) x outfit (bare, shirt = peasants_stained_shirt, robes = dark_robes, plate = breastplate;
each with a longsword, so the main hand is a fist) it draws the skinned pieces with
tools/rigkit/anim_sheet.PosedRig (pose.py and skin.py arithmetic, the design's draw order) and
writes one row to tools/rigkit/out/anim/pose_check.json (and .csv):

    flipped_tris          triangles of the body mesh and of soft garments whose winding turned
                          over: the mesh has folded through itself
    max_stretch           the largest edge length ratio posed / bind over those meshes
    hole_px               transparent pixels at the posed shoulders and elbows that the drawn
                          picture encloses and that are thinner than 5 px (within HOLE_REACH
                          limb half-thicknesses of the joint), minus the same count at bind: a
                          torn seam, a crack between the rigid core and the mesh, a pinhole.
                          Only pixels that are see-through in the finished picture count (a
                          gap that lies under the head is not seen).
                          PRESENT AT BIND (version 3 of this file): a gap pixel does not count
                          when the body's skin mesh covers it with a texel that is BACKGROUND IN
                          THE BIND PAINTING (body.png see-through there). Mesh cells straddle the
                          painted outline, so every arm carries a rim of the bind picture's own
                          background with it; where a hanging arm lies against the flank or a
                          forearm against the trunk, the sliver left between them is that rim:
                          the armpit of the T-pose folded shut, an opening the painting has,
                          not a torn surface. What still counts: a pixel no skin triangle covers
                          (a crack between pieces) and a pixel whose texel the painting HAD paint
                          on but the mesh's texture has not (the head's box of bare.png, where
                          nothing is painted under hair: unpainted skin coming out from under
                          the head). The limit HOLE_MAX is unchanged.
    hole_bind_bg_px       the gap pixels left out by that rule (reported, never gated)
    hole_all_px           hole_px as it was measured before the rule (minus its own bind count)
    slit_px               the same for slits and notches open to the outside that a 5 px closing
                          fills. Reported only: a sharp armpit or a folded elbow counts too.
    skin_through_px       visible skin-mesh pixels that a SOFT garment covered in the bind pose
                          (the garment's bind alpha, eroded 2 px): bare skin showing through
                          cloth at a joint. A pixel of skin drawn at trunk_over_feet's z after
                          TrunkOverFeet (SkinShoulder, an arm tier behind the shoulder) does not
                          count where TrunkOverFeet itself is opaque: those pieces lay under it
                          in the old draw order and the pixel showed its painted bind body (see
                          over_trunk)
    skin_through_bind_px  the same at bind (the measure's own noise; should be 0)
    flank_px              outfits with a sleeved torso garment: visible body pixels (trunk pieces
                          and skin mesh) that come from the race's OUTER CHEST band at bind
                          (check.flank_band: the sides of the chest under the armpits): bare skin
                          between the garment's body and its sleeve. Unlike skin_through_px it
                          counts skin the garment never covered, so a garment whose art is cut
                          too narrow under the sleeves (the dark robes before their side panels
                          were painted in: 10 % of the band at bind, every race) shows here at
                          every pose. 0 for the other outfits
    flank_share           flank_px over the band's size at bind
    flank_over            flank_share minus the `shirt` outfit's at the same pose on the same race
                          (0 for the shirt itself and when the shirt is not in the run). A pack
                          has its own share that no garment covers (a hip under every hem), and
                          an arm drawn away from the trunk opens the same band under any cloth;
                          the plain shirt is the reference for both
    heel_px               main-hand palm heel pixels of the skin mesh left visible outside the
                          fist (design 5.2)
    arm_over_head_px      arm, hand and sleeve pixels that lie under the head
    hand_outside          sides whose hand centre leaves the padded canvas
    head_uncovered_px     at bind: head-label pixels that the body, Bare and Head do not cover

Per race (not per row), the SHOULDER BAND pass (races[race]["shoulder_band"], and
shoulder_band.csv beside the .csv): the middle of each shoulder band of the body's skin mesh
(vertices with torso and upper-arm weight both over BAND_W) at every sampled frame of the
clips in BAND_CASES, which include the two-handed and bow clips whose off arm the second-hand
solve folds past 180 degrees. Its size is the summed distance of those vertices to the posed
shoulder joint over the same at bind; the lowest frame and side is kept. skin.deform's
shoulder chain keeps it at or above ~SHOULDER_RHO_MIN (0.45 at the worst frame); linear
blending of the torso and an upper arm turned ~180 degrees apart pulled it onto the joint
(0.11-0.18), which read as the arm torn off at the shoulder (dwarf_male guard_2h).

Exit code: non-zero on HARD failures only:
    a pack that cannot be skinned (no block, no labels, no hand cut-outs),
    a shoulder band smaller than BAND_MIN at any sampled frame of BAND_CASES,
    hole_px > HOLE_MAX,
    skin_through_px > SKIN_MAX at rest, swing hit or thrust hit,
    flank_over > FLANK_OVER at rest, swing hit or thrust hit,
    a head that the body, Bare and Head do not cover (HEAD_MAX_SHARE of the head label).
Everything else is reported. The two wind-up poses fold the arm hardest (elbow past 120
degrees); their see-through is a warning, not a failure.

flipped_tris is NOT a failure: linear blend skinning folds the front of the shoulder band over
itself whenever the upper arm hangs (rest: a 74 degree turn across the band), on every race.
It reads as the arm lying over the chest; the count is kept so a change in band widths can be
compared. A row is a warning when the body's count is over FLIP_WARN.
"""
import argparse
import csv
import json
import os
import sys
import time

import cv2
import numpy as np

from . import check, core, pose, skin
from .anim_sheet import OUT, MeshPiece, PosedRig, PoseRenderError, draw_mesh

OUTFITS = (("bare", ["longsword"]), ("shirt", ["peasants_stained_shirt", "longsword"]),
           ("robes", ["dark_robes", "longsword"]), ("plate", ["breastplate", "longsword"]))
HOLE_REACH = 1.6         # limb half-thicknesses round a posed joint that are searched
HOLE_KERNEL = 5          # px, the closing that finds slits
HOLE_MAX = 30            # hard failure: more new hole pixels than this at the joints of one row
FLIP_WARN = 160          # warning: more folded body triangles than this in one row
FLANK_OVER = 0.04        # hard failure: a sleeved garment bares this much more of the outer chest band than
                         # the shirt does in a gated pose (the robes before their side panels: 0.05-0.13
                         # at rest on 2 races in 3; after: under 0.01)
SKIN_MAX = 40            # hard failure: more see-through skin pixels than this in a gated pose
COVER_ERODE = 2          # px the bind coverage of a soft garment is shrunk by
HEAD_MAX_SHARE = 0.01    # hard failure: more of the head label than this is not covered
OPAQUE = 128
GATED = ("rest", "swing_right_hit", "thrust_hit")
BAND_MIN = 0.35          # hard failure: a shoulder band's middle shrunk below this share of its bind size
                         # (skin.SHOULDER_RHO_MIN keeps it at ~0.45; plain linear blending fell to 0.11)
BAND_W = 0.3             # a band vertex: torso and upper-arm weight both over this
BAND_FRAMES = 9
# (outfit, clips): the stance and the two-handed attacks with a glaive (hold.grip2), the bow's
# draw, and the one-handed set with a longsword
BAND_CASES = ((("leather_boot", "glaive"), ("idle", "walk", "guard_2h", "swing_2h", "thrust_2h")),
              (("leather_boot", "shortbow"), ("bow_draw",)),
              (("leather_boot", "longsword"), ("idle", "walk", "swing_right", "swing_left", "thrust", "thrust_left",
                                               "cast", "shoot", "hit_react", "death")))


def key_poses(clips):
    sw = clips["clips"]["swing_right"]["marks"]
    th = clips["clips"]["thrust"]["marks"]
    return (("rest", pose.rest_sample(clips)),
            ("swing_right_windup_end", pose.sample(clips, "swing_right", float(sw["windup_end"]))),
            ("swing_right_hit", pose.sample(clips, "swing_right", float(sw["hit"]))),
            ("thrust_windup_end", pose.sample(clips, "thrust", float(th["windup_end"]))),
            ("thrust_hit", pose.sample(clips, "thrust", float(th["hit"])))) + tuple(
        (n + "_end", pose.sample(clips, n, float(clips["clips"][n]["length"])))
        for n in ("death", "death_mirror") if n in clips["clips"]) + tuple(
        (name, pose.sample(clips, clip, float(clips["clips"][clip]["marks"][mark])))
        for name, clip, mark in (("cast_charge", "cast", "charge"), ("cast_hit", "cast", "hit"),
                                 ("cast_self_hit", "cast_self", "hit"))
        if clip in clips["clips"])


BODY_TAGS = ("body", "bare", "skin", "arm", "arm_l", "arm_r", "garment", "sleeve")
MESH_TAGS = ("skin", "arm", "sleeve")


def joint_holes(rig, tags, aff, img=None, masks=False):
    """(thin enclosed px, slit px) round the posed shoulders and elbows. The silhouette is the
    body and its garments only (a gap between an ear or a pommel and the arm is no tear), and a
    pixel only counts next to something a skinned mesh drew. With `img` (the finished picture)
    a pixel only counts where that picture is see-through: a gap between a hanging arm and a
    narrow trunk that lies wholly under the head is not seen."""
    H, W = rig.canvas.size
    sil = np.zeros((H, W), np.uint8)
    mesh = np.zeros((H, W), np.uint8)
    for t, a in tags.items():
        if t in BODY_TAGS:
            sil |= (a >= OPAQUE).astype(np.uint8)
        if t in MESH_TAGS:
            mesh |= (a >= OPAQUE).astype(np.uint8)
    by_mesh = cv2.dilate(mesh, np.ones((7, 7), np.uint8)) > 0
    # enclosed: not reachable from the canvas border
    ff = np.zeros((H + 2, W + 2), np.uint8)
    flood = sil.copy()
    cv2.floodFill(flood, ff, (0, 0), 2)
    enclosed = (flood == 0).astype(np.uint8)
    # only THIN enclosed gaps are cracks: a gap that survives a 5 px opening is a real opening
    # between an arm and the trunk (or under a pauldron), not a tear
    ko = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (HOLE_KERNEL, HOLE_KERNEL))
    enclosed = (enclosed > 0) & (cv2.morphologyEx(enclosed, cv2.MORPH_OPEN, ko) == 0)
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (HOLE_KERNEL, HOLE_KERNEL))
    slit = (cv2.morphologyEx(sil, cv2.MORPH_CLOSE, k) > 0) & (sil == 0)
    near = np.zeros((H, W), np.uint8)
    enclosed &= by_mesh
    slit &= by_mesh
    if img is not None:
        seen = img[:, :, 3] < OPAQUE
        enclosed &= seen
        slit &= seen
    for side in "lr":
        for child in ("upperarm_", "forearm_"):
            f = rig.frames[child + side]
            p = rig.to_canvas(pose.apply(aff[child + side], (float(f["o"][0]), float(f["o"][1]))))
            cv2.circle(near, (int(round(p[0])), int(round(p[1]))), int(round(HOLE_REACH * core.half(f))), 1, -1)
    if masks:
        return enclosed & (near > 0), slit & ~enclosed & (near > 0)
    return int((enclosed & (near > 0)).sum()), int((slit & ~enclosed & (near > 0)).sum())


def bind_bg_texture(rig):
    """The texture hole provenance is read from (see hole_px): opaque everywhere, R = 255 where
    body.png is see-through (the bind picture's own background), premultiplied, pack px."""
    a = rig.canvas.body[:, :, 3]
    tex = np.zeros(a.shape + (4,), np.float32)
    tex[:, :, 0] = np.where(a < OPAQUE, 255.0, 0.0)
    tex[:, :, 3] = 255.0
    return tex


def hole_numbers(rig, tags, aff, img, bg_tex):
    """(counted hole px, slit px, hole px left out as bind background, all hole px)."""
    enclosed, slit = joint_holes(rig, tags, aff, img, masks=True)
    b = rig.render_skin_attr(aff, bg_tex)
    carried = enclosed & (b[:, :, 3] >= OPAQUE) & (b[:, :, 0] >= OPAQUE)
    return int((enclosed & ~carried).sum()), int(slit.sum()), int(carried.sum()), int(enclosed.sum())


def attr_texture(rig):
    """(attr texture, has soft garment): R = covered by a soft garment at bind, G = main-hand
    cut-out (the palm heel), B = the outer chest band (check.flank_band; only with a sleeved
    torso garment on, also kept as rig.flank_band), A = the body's alpha; premultiplied, pack px."""
    c = rig.canvas
    h, w = c.body.shape[:2]
    H, W = c.size
    cover = np.zeros((H, W, 4), np.float32)
    zero = pose.fk(rig.frames, pose.zero_sample())
    soft = False
    for p in rig.pieces:
        if isinstance(p, MeshPiece) and p.soft:
            soft = True
            draw_mesh(cover, p.tex, p.uvs, p.posed(zero) + rig.pad, p.tris)
    cov = (cover[c.pad:c.pad + h, c.pad:c.pad + w, 3] >= OPAQUE).astype(np.uint8)
    if COVER_ERODE:
        cov = cv2.erode(cov, np.ones((2 * COVER_ERODE + 1, 2 * COVER_ERODE + 1), np.uint8))
    heel = np.zeros((h, w), np.uint8)
    for side, hp in rig.hand_poses.items():
        if hp != "open":
            for x0, y0, x1, y1 in core.part_quads(rig.data["parts"]["hand_" + side], 0.0):
                heel[int(y0):int(y1), int(x0):int(x1)] = 1
    a = c.body[:, :, 3].astype(np.float32)
    tex = np.zeros((h, w, 4), np.float32)
    tex[:, :, 0] = cov * a
    tex[:, :, 1] = heel * a
    rig.flank_band = None
    if any(check.flank_gated(it, rig.skel) for it in rig.items):
        rig.flank_band = check.flank_band(c)[c.pad:c.pad + h, c.pad:c.pad + w]
        tex[:, :, 2] = rig.flank_band * a
    tex[:, :, 3] = a
    return tex, soft


TRUNK_PIECES = ("Body", "Bare", "TrunkOverFeet", "OverGarment")


def flank_numbers(rig, aff, top, visible, a):
    """(px, share of the band) of the bind picture's outer chest band that shows as body at this
    pose: skin-mesh pixels carrying the band (attr B), and pixels of the rigid trunk pieces whose
    bind position (through the torso's posed affine, inverted) lies in the band."""
    band = getattr(rig, "flank_band", None)
    if band is None or not band.any():
        return 0, 0.0
    n = int((visible & (a[:, :, 2] >= OPAQUE)).sum())
    rigid = [i for i, p in enumerate(rig.pieces) if not isinstance(p, MeshPiece) and p.name in TRUNK_PIECES]
    ys, xs = np.nonzero(np.isin(top, rigid))
    if len(ys):
        t = aff["torso"]
        lin = np.array([[t[0], t[2]], [t[1], t[3]]], float)
        p = np.linalg.solve(lin, np.stack([xs - rig.pad - t[4], ys - rig.pad - t[5]]).astype(float))
        px, py = np.round(p[0]).astype(int), np.round(p[1]).astype(int)
        ok = (px >= 0) & (px < band.shape[1]) & (py >= 0) & (py < band.shape[0])
        n += int(band[py[ok], px[ok]].sum())
    return n, float(n) / float(band.sum())


def mesh_numbers(rig, aff, only_body=False):
    flipped = 0
    hi = 1.0
    seen = set()
    for p in rig.pieces:
        if not isinstance(p, MeshPiece) or (only_body and not p.name.startswith("Skin")):
            continue
        if not (p.name.startswith("Skin") or p.soft):
            continue
        fl, h, _ = skin.tri_stats(p.verts, p.posed(aff), p.tris)
        flipped += fl
        hi = max(hi, h)
        seen.add(id(p.verts))
    return flipped, hi


def over_trunk(rig, aff, top):
    """Bool map (canvas size): pixels whose top piece is skin drawn at trunk_over_feet's z AFTER
    TrunkOverFeet (SkinShoulder, and an arm tier whose elbow is behind the shoulder line) where
    TrunkOverFeet's own posed alpha is opaque. Those skin pieces were below TrunkOverFeet in the
    old order (body z), so such a pixel showed TrunkOverFeet's painted bind body, which this gate
    never counted as skin: it is the bind picture's own slit, not one the pose opened. They sit
    over TrunkOverFeet only so a moved shoulder is not cut by it (rig2_animation.md section 7)."""
    out = np.zeros(top.shape, bool)
    tof = [i for i, p in enumerate(rig.pieces) if p.name == "TrunkOverFeet"]
    if not tof or getattr(rig, "mode", "") != "skin":
        return out
    order = rig.draw_order(aff)
    z5 = rig.skel["body_layers"]["trunk_over_feet"]
    behind = rig.arms_behind(aff)
    sk = set(rig.skin_pieces())
    late = []
    for pi in order[order.index(tof[0]) + 1:]:
        p = rig.pieces[pi]
        side = getattr(p, "arm_side", None)
        z = z5 if (side and behind.get(side)) else p.z
        if pi in sk and z == z5:
            late.append(pi)
    if not late:
        return out
    p = rig.pieces[tof[0]]
    patch, x0, y0 = rig._warp(p, aff.get(p.frame))
    if patch is None:
        return out
    h, w = patch.shape[:2]
    H, W = top.shape
    xa, ya, xb, yb = max(x0, 0), max(y0, 0), min(x0 + w, W), min(y0 + h, H)
    if xa < xb and ya < yb:
        out[ya:yb, xa:xb] = patch[ya - y0:yb - y0, xa - x0:xb - x0, 3] >= OPAQUE
    return out & np.isin(top, late)


def measure(rig, sample, attr, base_holes, bg_tex):
    H, W = rig.canvas.size
    top = np.full((H, W), -1, np.int32)
    img, tags, aff = rig.render(sample, want_tags=True, top=top)
    opaque = img[:, :, 3] >= OPAQUE
    row = {}
    row["flipped_tris"], st = mesh_numbers(rig, aff)
    row["flipped_body_tris"], _ = mesh_numbers(rig, aff, only_body=True)
    row["max_stretch"] = round(st, 2)
    holes, slits, carried, every = hole_numbers(rig, tags, aff, img, bg_tex)
    row["hole_px"] = max(holes - base_holes[0], 0)
    row["slit_px"] = max(slits - base_holes[1], 0)
    row["hole_bind_bg_px"] = carried
    row["hole_all_px"] = max(every - base_holes[3], 0)
    a = rig.render_skin_attr(aff, attr)
    visible = np.isin(top, rig.skin_pieces()) & (a[:, :, 3] >= OPAQUE)
    seen = visible & ~over_trunk(rig, aff, top)
    row["skin_through_px"] = int((seen & (a[:, :, 0] >= OPAQUE)).sum())
    row["heel_px"] = int((visible & (a[:, :, 1] >= OPAQUE)).sum())
    fpx, fsh = flank_numbers(rig, aff, top, visible, a)
    row["flank_px"], row["flank_share"] = fpx, round(fsh, 4)
    arm = np.zeros(opaque.shape, bool)
    for t in ("arm", "arm_l", "arm_r", "sleeve"):
        if t in tags:
            arm |= tags[t] >= OPAQUE
    head = tags.get("head")
    row["arm_over_head_px"] = int((arm & (head >= OPAQUE)).sum()) if head is not None else 0
    outside = []
    for side in "lr":
        f = rig.frames["hand_" + side]
        centre = (f["o"][0] + f["ax"][0] * f["lx"] * 0.5, f["o"][1] + f["ax"][1] * f["lx"] * 0.5)
        x, y = rig.to_canvas(pose.apply(aff["hand_" + side], centre))
        if not (0 <= x < W and 0 <= y < H):
            outside.append(side)
    row["hand_outside"] = "".join(outside)
    return row


def band_size(rig, piece, aff):
    """Lowest side's posed / bind size of the shoulder band's middle (BAND_W) on mesh piece
    `piece` (the body's skin) at the pose `aff`; None when the mesh has no band vertex."""
    V, W, sd = piece.verts, piece.W, piece.side
    P = piece.posed(aff)
    worst = None
    for si, sn in enumerate(("l", "r")):
        m = (sd == si) & (W[:, 0] > BAND_W) & (W[:, 1] > BAND_W)
        if not m.any():
            continue
        j = np.array(rig.frames["upperarm_" + sn]["o"], float)
        pj = np.array(pose.apply(aff["upperarm_" + sn], j))
        db = np.linalg.norm(V[m] - j, axis=1).sum()
        dp = np.linalg.norm(P[m] - pj, axis=1).sum()
        if db > 0.0:
            r = float(dp / db)
            worst = r if worst is None else min(worst, r)
    return worst


def band_numbers(race, variant, clips, skel):
    """(lowest band size, "outfit clip t side" where it is, frames measured) over BAND_CASES."""
    from .anim_sheet import frame_times
    worst, where, n = None, "", 0
    for items, names in BAND_CASES:
        rig = PosedRig(race, variant, list(items), skel)
        body = [p for p in rig.pieces if isinstance(p, MeshPiece) and p.name.startswith("Skin")
                and p.tag == "skin"]
        if not body:
            continue
        for name in names:
            if name not in clips["clips"]:
                continue
            for t in frame_times(clips["clips"][name], BAND_FRAMES)[0]:
                aff = pose.fk(rig.frames, rig.frame_sample(clips, name, t))
                r = band_size(rig, body[0], aff)
                n += 1
                if r is not None and (worst is None or r < worst):
                    worst, where = r, "%s %s t=%.3f" % (items[-1], name, t)
    return worst, where, n


def head_numbers(rig):
    """(uncovered px, head label px) at bind: body + Bare + Head against the painting."""
    label = rig.canvas.mask("face", "hair")
    img = rig.render(pose.zero_sample(), only=("body", "bare", "head", "hair_low", "skin", "arm", "arm_l", "arm_r"))
    paint = rig.painting[:, :, 3]
    inside = label & (paint >= OPAQUE)
    return int((inside & (img[:, :, 3] < OPAQUE)).sum()), int(label.sum())


def main(argv=None):
    ap = argparse.ArgumentParser(description="posed gate over every race (skinned renderer)")
    ap.add_argument("--races", default="", help="comma separated; default every race with labels")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--outfits", default="", help="comma separated subset of: " + ", ".join(n for n, _ in OUTFITS))
    ap.add_argument("--out", default=os.path.join(OUT, "pose_check.json"))
    a = ap.parse_args(argv)
    clips = pose.load_clips()
    skel = core.skeleton()
    poses = key_poses(clips)
    want = [r for r in a.races.split(",") if r]
    want_o = [o for o in a.outfits.split(",") if o]
    outfits = [(n, i) for n, i in OUTFITS if not want_o or n in want_o]
    races = [r for r, v in core.list_races() if v == a.variant and (not want or r in want)]
    if not races or not outfits:
        print("no race or outfit matches")
        return 2
    rows = []
    band_rows = []
    per_race = {}
    hard = []
    reclass = []            # rows the present-at-bind rule takes out of the hard failures
    warn = 0
    t0 = time.time()
    for race in races:
        info = {"hard": [], "warn": [], "skipped_items": []}
        per_race[race] = info
        data = core.load_race(race, a.variant)
        if not data.get("labels"):
            info["hard"].append("no labels")
            hard.append("%s: no labels.png" % race)
            continue
        if skin.KEY not in data:
            info["hard"].append("no %s block" % skin.KEY)
            hard.append("%s: no %s block (run tools.rigkit.skin)" % (race, skin.KEY))
            continue
        line = []
        try:
            bmin, bwhere, bn = band_numbers(race, a.variant, clips, skel)
        except (PoseRenderError, KeyError, FileNotFoundError) as e:
            bmin, bwhere, bn = None, "not measured: %s" % e, 0
        info["shoulder_band"] = {"min": None if bmin is None else round(bmin, 3), "at": bwhere, "frames": bn}
        band_rows.append({"race": race, "variant": a.variant, "band_min": "" if bmin is None else round(bmin, 3),
                          "at": bwhere, "frames": bn})
        if bmin is not None and bmin < BAND_MIN:
            msg = "shoulder band collapses to %.2f of its bind size (%s): the arm reads as torn off" % (bmin, bwhere)
            info["hard"].append(msg)
            hard.append("%s: %s" % (race, msg))
        line.append("band %.2f" % bmin if bmin is not None else "band -")
        flank_ref = {}          # pose -> the shirt outfit's flank_share
        for oname, items in outfits:
            try:
                rig = PosedRig(race, a.variant, items, skel)
            except (PoseRenderError, KeyError, FileNotFoundError) as e:
                info["hard"].append(str(e))
                hard.append("%s: %s" % (race, e))
                break
            for iid, miss in rig.skipped:
                info["skipped_items"].append("%s (no %s)" % (iid, ", ".join(miss)))
            if oname == outfits[0][0]:
                unc, n_head = head_numbers(rig)
                info.update(head_uncovered_px=unc, head_label_px=n_head, notes=list(rig.notes))
                if unc > HEAD_MAX_SHARE * max(n_head, 1):
                    msg = "head not covered by body + Bare + Head: %d of %d head px" % (unc, n_head)
                    info["hard"].append(msg)
                    hard.append("%s: %s" % (race, msg))
            attr, soft = attr_texture(rig)
            zero = pose.zero_sample()
            ztop = np.full(rig.canvas.size, -1, np.int32)
            zimg, ztags, zaff = rig.render(zero, want_tags=True, top=ztop)
            bg_tex = bind_bg_texture(rig)
            base_holes = hole_numbers(rig, ztags, zaff, zimg, bg_tex)
            za = rig.render_skin_attr(zaff, attr)
            through0 = int((np.isin(ztop, rig.skin_pieces()) & ~over_trunk(rig, zaff, ztop)
                            & (za[:, :, 3] >= OPAQUE) & (za[:, :, 0] >= OPAQUE)).sum())
            mine = []
            for pname, s in poses:
                row = {"race": race, "variant": a.variant, "pose": pname, "outfit": oname,
                       "items": "+".join(i["id"] for i in rig.items)}
                row.update(measure(rig, s, attr, base_holes, bg_tex))
                row["skin_through_bind_px"] = through0
                if oname == "shirt":
                    flank_ref[pname] = row["flank_share"]
                    row["flank_over"] = 0.0
                else:
                    has = rig.flank_band is not None and pname in flank_ref
                    row["flank_over"] = round(row["flank_share"] - flank_ref[pname], 4) if has else 0.0
                row["head_uncovered_px"] = info.get("head_uncovered_px", 0)
                rows.append(row)
                mine.append(row)
                gated = pname in GATED
                probs = []
                if row["hole_px"] > HOLE_MAX:
                    probs.append((True, "%d hole px at the joints" % row["hole_px"]))
                elif row["hole_all_px"] > HOLE_MAX:
                    reclass.append("%s: %s/%s: %d hole px, of which %d are the bind picture's own background "
                                   "(present at bind), %d count" % (race, oname, pname, row["hole_all_px"],
                                                                    row["hole_all_px"] - row["hole_px"], row["hole_px"]))
                if row["skin_through_px"] > SKIN_MAX:
                    probs.append((gated, "%d skin px through a soft garment" % row["skin_through_px"]))
                if row["flank_over"] > FLANK_OVER:
                    probs.append((gated, "%.1f%% of the outer chest band bare beside the garment (%.1f%% more than the shirt)"
                                  % (100 * row["flank_share"], 100 * row["flank_over"])))
                if row["flipped_body_tris"] > FLIP_WARN:
                    probs.append((False, "%d body triangles folded" % row["flipped_body_tris"]))
                for is_hard, msg in probs:
                    msg = "%s/%s: %s" % (oname, pname, msg)
                    if is_hard:
                        info["hard"].append(msg)
                        hard.append("%s: %s" % (race, msg))
                    else:
                        info["warn"].append(msg)
                        warn += 1
            line.append("%s hole %d slit %d thru %d flank %.3f fold %d/%d heel %d str %.1f" % (
                oname, max(r["hole_px"] for r in mine), max(r["slit_px"] for r in mine), max(r["skin_through_px"] for r in mine),
                max(r["flank_share"] for r in mine),
                max(r["flipped_body_tris"] for r in mine), max(r["flipped_tris"] for r in mine),
                max(r["heel_px"] for r in mine), max(r["max_stretch"] for r in mine)))
        tag = "HARD" if info["hard"] else ("warn" if info["warn"] else " ok ")
        print("[%s] %-22s %s | head uncovered %d" % (tag, race, " | ".join(line), info.get("head_uncovered_px", 0)))
        for m in info["hard"]:
            print("        HARD %s" % m)
        sys.stdout.flush()
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    summary = {"races": len(races), "rows": len(rows), "hard_failures": len(hard), "warnings": warn,
               "rows_with_holes": sum(1 for r in rows if r["hole_px"] > 0),
               "rows_with_skin_through": sum(1 for r in rows if r["skin_through_px"] > SKIN_MAX),
               "rows_with_flipped_body_tris": sum(1 for r in rows if r["flipped_body_tris"] > 0),
               "rows_with_flipped_garment_tris": sum(1 for r in rows if r["flipped_tris"] > r["flipped_body_tris"]),
               "rows_with_flank_over": sum(1 for r in rows if r["flank_over"] > FLANK_OVER),
               "max_flank_over": max([r["flank_over"] for r in rows] or [0.0]),
               "rows_with_heel": sum(1 for r in rows if r["heel_px"] > 0),
               "rows_with_arm_over_head": sum(1 for r in rows if r["arm_over_head_px"] > 0),
               "rows_with_hand_outside": sum(1 for r in rows if r["hand_outside"]),
               "max_stretch": max([r["max_stretch"] for r in rows] or [1.0]),
               "shoulder_band_min": min([r["band_min"] for r in band_rows if r["band_min"] != ""] or [1.0])}
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        json.dump({"version": 4, "renderer": "skin", "poses": [p for p, _ in poses], "outfits": {n: i for n, i in outfits},
                   "thresholds": {"hole_max": HOLE_MAX, "skin_max": SKIN_MAX, "flank_over": FLANK_OVER,
                                  "flank_band": list(check.FLANK_BAND), "flip_warn": FLIP_WARN, "hole_reach": HOLE_REACH,
                                  "hole_kernel": HOLE_KERNEL, "cover_erode": COVER_ERODE,
                                  "head_max_share": HEAD_MAX_SHARE, "gated_poses": list(GATED),
                                  "band_min": BAND_MIN, "band_w": BAND_W, "band_frames": BAND_FRAMES,
                                  "band_cases": [["+".join(i), list(n)] for i, n in BAND_CASES]},
                   "summary": summary, "hard": hard, "present_at_bind": reclass, "races": per_race, "rows": rows}, f, indent=1)
        f.write("\n")
    if rows:
        with open(os.path.splitext(a.out)[0] + ".csv", "w", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader()
            w.writerows(rows)
    if band_rows:
        with open(os.path.join(os.path.dirname(a.out), "shoulder_band.csv"), "w", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(band_rows[0]))
            w.writeheader()
            w.writerows(band_rows)
    for line in reclass:
        print("present at bind (not a failure): " + line)
    print("pose_check: %s" % json.dumps(summary))
    print("%s pose_check: %d races, %d rows, %d hard failures, %d warnings, %.0f s; wrote %s" % (
        "FAIL" if hard else "PASS", len(races), len(rows), len(hard), warn, time.time() - t0,
        os.path.relpath(a.out, core.ROOT).replace("\\", "/")))
    return 1 if hard else 0


if __name__ == "__main__":
    sys.exit(main())
