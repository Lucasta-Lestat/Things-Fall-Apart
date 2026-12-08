"""Offline motion review for the animated rig (docs/design/rig2_animation.md 2, 7, 11).

    python -m tools.rigkit.anim_sheet --race orc --clip walk [--variant V] [--outfit a,b]
                                      [--frames N] [--gif]
        an N-frame strip PNG (contact frame = marks.hit outlined) and, with --gif, a looping GIF
        at game scale x3 (race.json world_scale), into tools/rigkit/out/anim/
    python -m tools.rigkit.anim_sheet --overview CLIP T      every race at one pose, one sheet
    python -m tools.rigkit.anim_sheet --first-look           the first review batch (sheet + GIFs)
    python -m tools.rigkit.anim_sheet --selftest             all-zero sample == render.compose (orc)
    python -m tools.rigkit.anim_sheet --skin-look [RACE ..]  skin_look_<race>.jpg: 5 outfits x 14 poses
    python -m tools.rigkit.anim_sheet --skin-joints [RACE ..]  skin_joints_<race>.jpg close-ups
    python -m tools.rigkit.anim_sheet --skin-gifs [RACE ..]  <race>_<clip>_skin.gif, dressed
    add --cutout to any of these for wave 1's rigid arm pieces (the before picture)

MESH SKINNING is the default (docs/design/rig2_skinning.md, tools/rigkit/skin.py): the arms, the
shoulder bands of the trunk and soft garments are meshes whose vertices blend between the posed
frames. Draw order in that mode:

    z 0    Body, Bare (minus the deforming cells, hands, feet), [HairLow: hair lying loose beside
           an arm, skin.py low_hair], SkinTrunk (the trunk tier's triangles with no arm weight),
           Foot_s
    z 4    feet items
    z 5    TrunkOverFeet, SkinShoulder (the trunk tier's arm-weighted triangles: the shoulder
           band moves with the arm, so it draws over feet items), [arm tiers of a side whose
           elbow is behind the shoulder line: ORD_UNDER]
    z 6-9  each torso garment's trunk tier (item.json "skin": soft = skinned, rigid = on the torso)
    z 10   OverGarment; upper-arm tier: skin, then garments by layer; forearm tier: the same;
           open Hand_s
    z 14+  held, fist, glove, head, head items: rigid, as static mode

The rest of this text describes the cut-out mode (--cutout), kept one wave for comparison.

No Godot, no windows. The pose arithmetic is tools/rigkit/pose.py (never re-derived here); the
pieces are cut and layered the way RigCharacter's animated mode is specified to:

    z 0    Body (painting minus arm, hand and foot cut-outs and the head box), Bare, Foot_s
    z 5    TrunkOverFeet
    z 6-9  a skinned garment's torso piece
    z 10   OverGarment, Joint_shoulder_s, Joint_elbow_s, Arm_upper_s, Arm_fore_s,
           garment arm pieces by slot layer (upper before fore), open Hand_s   (tree order)
    z 14+  held tail, held item, fist, glove, head, head items: as static mode

A skinned garment is fitted once in bind pose, then split into rigid pieces: a mesh cell goes
to the frame with the largest mean weight over its four corners and also to the second frame
when that one's mean weight is above 0.25 (design 2.4). Every piece is drawn through the posed
affine of the frame it is bound to.

Offline only: a held item that has a rig pack is drawn bound to the hand (in M1 the game draws
its own WeaponShape instead), so the sheets can show whether the weapon stays in the fist.
"""
import argparse
import math
import os
import sys

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

from . import anim_parts, core, pose, skin
from .render import (RaceCanvas, _image, _item_art, _premul, compose, hair_layer, hand_layer, held_reach,
                     item_layers, overlay_layer, part_mask, warp_mesh)

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out", "anim")
BG = (86, 92, 84)
SIDES = ("l", "r")
ARM_PART_NAMES = ("upperarm_l", "upperarm_r", "forearm_l", "forearm_r")
JOINT_PART_NAMES = ("shoulder_l", "shoulder_r", "elbow_l", "elbow_r")
REQUIRED_PARTS = ARM_PART_NAMES + JOINT_PART_NAMES + ("hand_l", "hand_r")
SECOND_WEIGHT = 0.25      # design 2.4: a garment cell also goes to its second frame above this
GIF_SCALE = 3.0           # GIFs are written at game size times this
ARM_Z = 10                # the arm group's z (design 7)
# tree order inside the arm group
ORD_OVER, ORD_SHOULDER, ORD_ELBOW, ORD_UPPER, ORD_FORE, ORD_GARMENT, ORD_HAND = 0, 1, 2, 3, 4, 10, 90
# skinned mode (rig2_skinning.md 7): tier 1 (skin, then garments by layer), tier 2 (the same), hand
ORD_T1_SKIN, ORD_T1_GARMENT, ORD_T2_SKIN, ORD_T2_GARMENT = 10, 20, 50, 60
# An arm whose elbow is drawn back behind the shoulder line (a thrust's wind-up) is UNDER the
# shoulder seen from above: that side's arm tiers then draw straight after the shoulder skin
# (trunk_over_feet's z, so still over feet items), below every torso garment, instead of in the
# z 10 group. Without this the bare upper arm past a short
# sleeve lies on top of the sleeve's root and the shirt reads as torn open at the shoulder.
ARM_BEHIND = -0.03        # (elbow - shoulder) . front, in upper-arm lengths, below which the arm is "behind"
ORD_UNDER = 3             # at trunk_over_feet's z: after TrunkOverFeet and SkinShoulder, under every torso garment
ORD_SHOULDER_SKIN = 1     # at trunk_over_feet's z: SkinShoulder, after TrunkOverFeet (skin.body_tiers "lift")
ORD_LOW_HAIR = 1.5        # at the body's z: HairLow (skin.py low_hair), after Body and Bare, before SkinTrunk
HALF = 0.5                # see _draw_tris
SQUASHED = 10.0            # texture area per picture area above which a triangle is drawn centre-exact


class PoseRenderError(Exception):
    pass


class Piece:
    """One drawable: a premultiplied crop of the bind picture, bound to a posed frame."""
    __slots__ = ("z", "order", "frame", "name", "tag", "crop", "x0", "y0")

    def __init__(self, z, order, frame, name, tag, crop, x0, y0):
        self.z, self.order, self.frame, self.name, self.tag = z, order, frame, name, tag
        self.crop, self.x0, self.y0 = crop, x0, y0


class MeshPiece:
    """One skinned drawable: a textured triangle list whose vertices blend between posed frames
    (skin.deform). `verts` are bind positions in pack px, `uvs` texture px of `tex`
    (premultiplied float RGBA), triangles are drawn in order, later ones over earlier ones."""
    __slots__ = ("z", "order", "name", "tag", "tex", "verts", "uvs", "side", "W", "tris", "frame", "guards", "guard_of",
                 "arm_side", "soft", "joints")

    def __init__(self, z, order, name, tag, tex, verts, uvs, side, W, tris, guards=()):
        """`guards` = [(frame, line)]: triangles that touch a lift line they lie beyond are only
        drawn on the far side of that line as posed by `frame`. The offline rasteriser grows
        every triangle by half a pixel; without this an arm tier would bleed one pixel back over
        the line onto a garment's trunk tier (the GPU's fill rule has no such overlap)."""
        self.z, self.order, self.name, self.tag = z, order, name, tag
        self.tex, self.verts, self.uvs, self.side, self.W, self.tris = tex, verts, uvs, side, W, tris
        self.frame = None
        self.arm_side = None        # "l" / "r" for an arm-tier piece (see ORD_UNDER)
        self.soft = False           # a soft garment's piece (pose_check: skin must not show through it)
        self.guards = list(guards)
        self.joints = None          # {side: bind shoulder joint}: the shoulder band turns about it (skin.deform)
        self.guard_of = np.full(len(tris), -1, int)
        for gi, (_, (ox, oy, ax, ay, t)) in enumerate(self.guards):
            d = (verts[:, 0] - ox) * ax + (verts[:, 1] - oy) * ay - t
            dt = d[tris] if len(tris) else np.zeros((0, 3))
            self.guard_of[(dt.min(axis=1) < 1.5) & (dt.max(axis=1) > -1e-3) & (self.guard_of < 0)] = gi

    def posed(self, aff):
        return skin.deform(aff, self.verts, self.side, self.W, self.joints)


def tier_guards(frames, block, tier):
    """The guards of a tier-1 or tier-2 mesh piece: its near lift line on each side."""
    if tier == 0:
        return []
    lines = skin.lift_lines(frames, block)
    return [(("upperarm_" if tier == 1 else "forearm_") + s, lines[i][tier - 1]) for i, s in enumerate(SIDES)]


def draw_mesh(out, tex, uvs, dst, tris, tag=None, top=None, top_id=0, guard_of=None, guards=(), pad=0.0):
    """Composite a textured triangle list into `out` (premultiplied float RGBA), in order.
    Each triangle is grown by about half a pixel so neighbours leave no crack (render.warp_mesh).
    The mesh is first drawn into a layer of its own, where a later triangle REPLACES what an
    earlier one drew (an opaque pixel always; a soft edge pixel only when it is the more opaque
    one), so the grown overlap of two neighbours never thickens the painted outline; the layer
    then goes over `out` once. `tag`: uint8 map that takes the max alpha drawn; `top`: int map
    that takes `top_id` where the mesh drew an opaque pixel."""
    if not len(tris):
        return
    H, W = out.shape[:2]
    D = np.asarray(dst, np.float32)
    used = D[np.unique(np.asarray(tris).ravel())]
    bx0, by0 = max(int(math.floor(used[:, 0].min())) - 3, 0), max(int(math.floor(used[:, 1].min())) - 3, 0)
    bx1, by1 = min(int(math.ceil(used[:, 0].max())) + 4, W), min(int(math.ceil(used[:, 1].max())) + 4, H)
    if bx1 <= bx0 or by1 <= by0:
        return
    target, ox, oy = out, bx0, by0
    out = np.zeros((by1 - by0, bx1 - bx0, 4), np.float32)
    dst = D - np.float32([ox, oy])
    pad = pad - 0.0
    _draw_tris(out, tex, uvs, dst, tris, guard_of, guards, pad, ox, oy)
    region = target[by0:by1, bx0:bx1]
    a = out[:, :, 3]
    region *= 1.0 - a[:, :, None] / 255.0
    region += out
    if tag is not None:
        tr = tag[by0:by1, bx0:bx1]
        np.maximum(tr, np.clip(a, 0, 255).astype(np.uint8), out=tr)
    if top is not None:
        top[by0:by1, bx0:bx1][a >= 128] = top_id


def _draw_tris(out, tex, uvs, dst, tris, guard_of, guards, pad, ox, oy):
    H, W = out.shape[:2]
    th, tw = tex.shape[:2]
    S = np.asarray(uvs, np.float32)
    D = np.asarray(dst, np.float32)
    kern = np.ones((2, 2), np.uint8)
    for ti, t in enumerate(tris):
        s = S[t]
        d = D[t]
        if abs((d[1, 0] - d[0, 0]) * (d[2, 1] - d[0, 1]) - (d[1, 1] - d[0, 1]) * (d[2, 0] - d[0, 0])) < 1e-3:
            continue
        x0, y0 = int(math.floor(d[:, 0].min())) - 1, int(math.floor(d[:, 1].min())) - 1
        x1, y1 = int(math.ceil(d[:, 0].max())) + 2, int(math.ceil(d[:, 1].max())) + 2
        x0, y0, x1, y1 = max(x0, 0), max(y0, 0), min(x1, W), min(y1, H)
        if x1 <= x0 or y1 <= y0:
            continue
        sx0, sy0 = max(int(math.floor(s[:, 0].min())) - 2, 0), max(int(math.floor(s[:, 1].min())) - 2, 0)
        sx1, sy1 = min(int(math.ceil(s[:, 0].max())) + 3, tw), min(int(math.ceil(s[:, 1].max())) + 3, th)
        if sx1 <= sx0 or sy1 <= sy0:
            continue
        # cv2.warpAffine puts pixel CENTRES on whole numbers; the vertices are in corner
        # coordinates. render.warp_mesh ignores the half pixel (an error of 0.5 * (1 / scale - 1)
        # texture px: nothing at a garment's fit scale), and so does this for an ordinary
        # triangle, which keeps the bind picture identical to render.compose (--selftest). But a
        # triangle that the pose squashes several times over (a foreshortened upper arm) would
        # sample its texture up to a dozen pixels off, outside this crop: thin triangles along a
        # lift line then drew nothing and skin dotted through a sleeve (the "stippled hem"; a
        # rasteriser fault, the GPU never had it). Those get the exact mapping.
        area_d = abs(float((d[1, 0] - d[0, 0]) * (d[2, 1] - d[0, 1]) - (d[1, 1] - d[0, 1]) * (d[2, 0] - d[0, 0])))
        area_s = abs(float((s[1, 0] - s[0, 0]) * (s[2, 1] - s[0, 1]) - (s[1, 1] - s[0, 1]) * (s[2, 0] - s[0, 0])))
        hp = HALF if area_s > SQUASHED * area_d else 0.0
        m = cv2.getAffineTransform(s - np.float32([sx0 + hp, sy0 + hp]), d - np.float32([x0 + hp, y0 + hp]))
        patch = cv2.warpAffine(tex[sy0:sy1, sx0:sx1], m, (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR,
                               borderMode=cv2.BORDER_CONSTANT, borderValue=0)
        mask = np.zeros((y1 - y0, x1 - x0), np.uint8)
        cv2.fillConvexPoly(mask, np.round((d - np.float32([x0, y0])) * 16).astype(np.int32), 255,
                           lineType=cv2.LINE_AA, shift=4)
        sel = cv2.dilate(mask, kern) > 0
        if guard_of is not None and guard_of[ti] >= 0:
            a, (lx, ly, ax, ay, tt) = guards[guard_of[ti]]
            det = a[0] * a[3] - a[2] * a[1]
            yy, xx = np.mgrid[y0:y1, x0:x1]
            qx, qy = xx + ox + 0.5 - pad - a[4], yy + oy + 0.5 - pad - a[5]
            bx, by = (a[3] * qx - a[2] * qy) / det, (-a[1] * qx + a[0] * qy) / det
            sel &= ((bx - lx) * ax + (by - ly) * ay) > tt
        region = out[y0:y1, x0:x1]
        pa = patch[:, :, 3]
        take = sel & ((pa >= 250.0) | (pa > region[:, :, 3]))
        region[take] = patch[take]


def missing_parts(race_data):
    parts = race_data.get("parts", {})
    return [n for n in REQUIRED_PARTS if n not in parts or not parts[n].get("runs")]


def split_cells(names, weights, tris, skel):
    """{posed frame: bool per mesh cell} for a fitted skinned garment (design 2.4).
    `weights` are per vertex over `names` (core.skin_weights); cell i is tris 2i and 2i+1."""
    n_cells = len(tris) // 2
    corners = np.concatenate([tris[0::2], tris[1::2]], axis=1)          # 6 indices, 4 distinct
    mean = np.zeros((n_cells, len(names)))
    for i in range(n_cells):
        mean[i] = weights[np.unique(corners[i])].mean(axis=0)
    order = np.argsort(-mean, axis=1)
    out = {}
    for j, name in enumerate(names):
        keep = order[:, 0] == j
        if len(names) > 1:
            keep = keep | ((order[:, 1] == j) & (mean[np.arange(n_cells), order[:, 1]] > SECOND_WEIGHT))
        if keep.any():
            frame = pose.resolve_frame(skel, name)
            out[frame] = out.get(frame, np.zeros(n_cells, bool)) | keep
    return out


class PosedRig:
    """A race pack wearing an outfit, cut into the animated-mode pieces. render(sample) draws it
    at any pose; with pose.zero_sample() the picture is the bind picture."""

    def __init__(self, race, variant="default", item_ids=(), skel=None, cap=None, poses=None,
                 patch_source="painting", patch_z="group", mode="skin", block=None, item_skin=None):
        """`mode` "skin" (default) draws the arms, the shoulder bands and soft garments as skinned
        meshes (docs/design/rig2_skinning.md); "cutout" draws wave 1's rigid arm pieces and joint
        patches, kept for the before/after. `block` overrides the pack's stored skinning block
        (a what-if for band widths); a pack without one gets it baked in memory, with a note.
        `item_skin` = {item id: "soft" | "rigid" | "pieces"} overrides item.json "skin".
        The remaining arguments are cut-out mode's. `cap` = {"shoulder": k, "elbow": k} re-cuts the joint patches (pose_check's what-if);
        None uses the stored cut-outs. `patch_source` "painting" is the design (a disc of
        body.png); "bare" takes the patch from the painting with the head's box swapped for the
        `bare` overlay, so no head pixel (an ear, a beard) is copied into a shoulder patch.
        `patch_z` "group" is the design (patches lead the arm group at z 10, so they draw OVER
        torso garments); "body" is a what-if: patches at z 0 straight after Body and Bare, under
        every garment."""
        self.patch_z = patch_z
        self.mode = mode
        self.skel = skel or core.skeleton()
        self.race, self.variant = race, variant
        data = core.load_race(race, variant)
        self.notes = []
        miss = missing_parts(data) if mode == "cutout" else [n for n in ("hand_l", "hand_r") if n not in data.get("parts", {})]
        if miss:
            raise PoseRenderError("%s/%s has no cut-out for %s (run anim_parts)" % (race, variant, ", ".join(miss)))
        self.block = None
        if mode == "skin":
            self.block = block or data.get(skin.KEY)
            if self.block is None:
                lab = _image(core.race_file(data, "labels"))[:, :, :3]
                try:
                    self.block, _ = skin.bake(lab, _image(core.race_file(data, "art")), data)
                except skin.SkinError as e:
                    raise PoseRenderError("%s/%s cannot be skinned: %s" % (race, variant, e))
                self.notes.append("no stored %s block: baked in memory" % skin.KEY)
        self.frames = data["frames"]
        chain = max(pose.chain_length(self.frames, s) for s in SIDES if pose.has_arm(self.frames, s))
        hand = max(float(self.frames["hand_" + s]["lx"]) for s in SIDES)
        # an outfit token "id@l" is the item held in the OFF hand (slot off_hand): a dagger, a
        # pistol in the left hand next to whatever the main hand holds
        item_ids = list(item_ids)
        base_ids = [i[:-2] if i.endswith("@l") else i for i in item_ids]
        self.canvas = RaceCanvas(race, variant, held_reach(data, base_ids) + chain + hand)
        c = self.canvas
        self.pad = c.pad
        self.data = c.data
        self.world_scale = float(c.data.get("world_scale", 1.0))
        self.skipped = []
        items = []
        for iid in item_ids:
            off = iid.endswith("@l")
            if off:
                iid = iid[:-2]
            item = core.load_item(iid)
            if off:
                item = dict(item, slot="off_hand")
            if item_skin and iid in item_skin:
                item = dict(item, skin=item_skin[iid])
            miss = core.missing_frames(item, self.skel, c.data)
            if miss:
                self.skipped.append((iid, miss))
                continue
            items.append(item)
        self.items = items
        hp = core.hand_poses(items, self.skel, c.data)
        for side, p in (poses or {}).items():
            if core.hand_rig_ok(c.data, side):
                hp[side] = p
        self.hand_poses = hp
        self.pieces = []
        parts = dict(c.data["parts"])
        if cap is not None:
            full = dict(anim_parts.DEFAULT_CAP, **cap)
            parts.update({n: p for n, p in anim_parts.arm_parts(c.labels, self.frames, full).items()
                          if n in JOINT_PART_NAMES})
        self.parts = parts
        self._build_body(patch_source)
        self._build_items()
        joints = skin.joints(self.frames)
        for p in self.pieces:
            if isinstance(p, MeshPiece):
                p.joints = joints
        self.pieces.sort(key=lambda p: (p.z, p.order))
        # the second hand (docs/design/rig2_animation.md 5): a two-handed item (hold.grip2)
        # or a bow (hold.string) in the main hand with the off hand free, both hands rigged
        self.hold_spec = None
        self.bow = None
        self.bow_look = None
        # an additive clip (hit_react) is drawn laid over this: (base clip, its time or
        # None = idle at 0 / an attack at its hit mark), pushed toward flinch_push (pack)
        self.flinch_push = (0.0, -1.0)
        self.flinch_over = "idle"
        # a cast clip is laid over idle at 0 on the arms cast_keep keeps (pose.KEEP_* bits,
        # None = both), the torso turned toward cast_aim (a pack point, None = along the facing)
        self.cast_keep = None
        self.cast_aim = None
        # a shot (pose.GUN_CLIPS) turns the torso by this many degrees x its aux aim (the
        # bullet's aim yaw, RigAnimator.set_gun_yaw); None / 0 = along the facing
        self.gun_yaw = None
        held = {self.skel["slots"][it["slot"]]["side"]: it for it in items if it["slot"] in core.HELD_SLOTS}
        if ("r" in held and "l" not in held and all(core.hand_rig_ok(c.data, sd) and pose.has_arm(self.frames, sd)
                                                     for sd in SIDES)):
            it = held["r"]
            tf = core.two_hand_frames(it, self.skel, c.data, "r")
            if tf["g2"] is not None:
                self.hold_spec = pose.two_hand_spec(tf)
            sf = core.string_frame(it, self.skel, c.data, "r")
            if sf is not None:
                self.bow = pose.bow_spec(sf, tf)
                st = it["hold"]["string"]
                self.bow_look = (sf["edge_px"], sf["core_px"], tuple(st.get("edge", (20, 20, 20))),
                                 tuple(st.get("colour", (220, 220, 220))), core.under_z(it, self.skel))

    # ------------------------------------------------------------------ pieces

    def _mask(self, name):
        saved = self.canvas.data["parts"]
        self.canvas.data["parts"] = self.parts
        try:
            return part_mask(self.canvas, name)
        finally:
            self.canvas.data["parts"] = saved

    def _add(self, z, order, frame, name, tag, layer):
        a = layer[:, :, 3] > 0.5
        if not a.any():
            return
        ys, xs = np.nonzero(a)
        x0, x1, y0, y1 = int(xs.min()), int(xs.max()) + 1, int(ys.min()), int(ys.max()) + 1
        self.pieces.append(Piece(z, order, frame, name, tag, np.ascontiguousarray(layer[y0:y1, x0:x1]), x0, y0))

    def _add_tier(self, z, order, name, tag, tex, m, tier, soft):
        """One draw tier of a skinned mesh `m` (skin.body_tiers / skin.garment). The trunk tier is
        one piece; an arm tier is one piece per side, so a side can be drawn under the trunk's
        garments while its elbow is behind the shoulder (ORD_UNDER)."""
        tris = m["tiers"][tier]
        if not len(tris):
            return
        guards = tier_guards(self.frames, self.block, tier) if soft else ()
        if tier == 0 and tag == "skin":
            # the body's trunk tier: the arm-weighted triangles (the shoulder band) are lifted
            # over feet items (skin.body_tiers "lift"); the rest stay at the body's z
            lift = m["lift"][0]
            bl = self.skel["body_layers"]
            for zz, oo, nm, sel in ((z, order, name, ~lift),
                                    (bl["trunk_over_feet"], ORD_SHOULDER_SKIN, "SkinShoulder", lift)):
                if sel.any():
                    self.pieces.append(MeshPiece(zz, oo, nm, tag, tex, m["verts"], m["uvs"], m["side"], m["W"],
                                                 tris[sel], guards))
            return
        if tier == 0:
            self.pieces.append(MeshPiece(z, order, name, tag, tex, m["verts"], m["uvs"], m["side"], m["W"], tris, guards))
            self.pieces[-1].soft = bool(soft) and tag != "skin"
            return
        ts = m["side"][tris[:, 0]]
        for si, sn in enumerate(SIDES):
            if (ts == si).any():
                mp = MeshPiece(z, order, "%s_%s" % (name, sn), tag, tex, m["verts"], m["uvs"], m["side"], m["W"],
                               tris[ts == si], guards)
                mp.arm_side = sn if soft else None
                mp.soft = bool(soft) and tag != "arm"
                self.pieces.append(mp)

    def arms_behind(self, aff):
        """{side: True when the posed elbow is behind the shoulder line} (ORD_UNDER)."""
        tor = self.frames["torso"]
        a = aff["torso"]
        fx, fy = -float(tor["ax"][1]), float(tor["ax"][0])           # the trunk's front in bind space
        front = (a[0] * fx + a[2] * fy, a[1] * fx + a[3] * fy)
        out = {}
        for sn in SIDES:
            fu, ff = self.frames["upperarm_" + sn], self.frames["forearm_" + sn]
            pu = pose.apply(aff["upperarm_" + sn], fu["o"])
            pf = pose.apply(aff["forearm_" + sn], ff["o"])
            out[sn] = ((pf[0] - pu[0]) * front[0] + (pf[1] - pu[1]) * front[1]) / float(fu["lx"]) < ARM_BEHIND
        return out

    def _build_body(self, patch_source):
        c = self.canvas
        race = c.data
        bl = self.skel["body_layers"]
        painting = c.place(_premul(c.body))
        self.painting = painting
        cut = np.zeros(c.size, bool)
        feet = [n for n, _ in core.foot_parts(race)]
        skinned_mode = self.mode == "skin"
        for n in (() if skinned_mode else ARM_PART_NAMES) + ("hand_l", "hand_r") + tuple(feet):
            cut |= self._mask(n)
        if skinned_mode:
            # the deforming cells leave Body and Bare (rig2_skinning.md 5.1)
            for x0, y0, x1, y1 in skin.core_rects(self.block):
                cut[int(math.floor(y0)) + c.pad:int(math.ceil(y1)) + c.pad,
                    int(math.floor(x0)) + c.pad:int(math.ceil(x1)) + c.pad] = True
        self.cut = cut
        body = painting.copy()
        box = core.head_box(race)
        bare = overlay_layer(c, "bare")
        skinned = painting          # the painting with the head's box swapped for `bare`
        if box is not None and bare is not None:
            x0, y0, x1, y1 = [int(v) + c.pad for v in box]
            body[y0:y1, x0:x1] = 0
            bare_l = np.zeros_like(painting)
            bare_l[y0:y1, x0:x1] = bare[y0:y1, x0:x1]
            skinned = body + bare_l
            # the arm, hand and foot cut-outs leave Bare as they leave Body
            self._add(bl["body"], 1, "torso", "Bare", "bare", bare_l * (~cut)[:, :, None])
        else:
            self.notes.append("no bare overlay: the head box stays in Body")
        self._add(bl["body"], 0, "torso", "Body", "body", body * (~cut)[:, :, None])
        self.enclosed = core.head_hidden(self.items, c.data)   # a skull-fitted helm keeps the head (core.py)
        self.shod = core.encloses(self.items, "feet")
        if not self.shod:
            for n in feet:
                self._add(bl["body"], 5, n, "Foot_" + n[-1], "foot", painting * self._mask(n)[:, :, None])
        trunk = overlay_layer(c, "trunk")
        if trunk is not None:
            self._add(bl["trunk_over_feet"], 0, "torso", "TrunkOverFeet", "body", trunk)
        over = overlay_layer(c, "over")
        if over is None and c.mask("over_garment").any():
            over = painting * (c.mask("over_garment") & ~cut)[:, :, None]
        if over is not None:
            self._add(ARM_Z, ORD_OVER, "torso", "OverGarment", "body", over)
        src = skinned if patch_source == "bare" else painting
        if skinned_mode:
            h, w = c.body.shape[:2]
            tex = np.ascontiguousarray(skinned[c.pad:c.pad + h, c.pad:c.pad + w])
            bt = skin.body_tiers(race, self.block)
            self.body_skin = bt
            for tier, (z, order, name, tag) in enumerate(((bl["body"], 2, "SkinTrunk", "skin"),
                                                          (ARM_Z, ORD_T1_SKIN, "SkinUpper", "arm"),
                                                          (ARM_Z, ORD_T2_SKIN, "SkinFore", "arm"))):
                self._add_tier(z, order, name, tag, tex, bt, tier, True)
        for s in SIDES:
            if skinned_mode:
                break
            pz, po = (ARM_Z, 0) if self.patch_z == "group" else (bl["body"], 8)
            self._add(pz, po + ORD_SHOULDER, "shoulder_" + s, "Joint_shoulder_" + s, "patch",
                      src * self._mask("shoulder_" + s)[:, :, None])
            self._add(pz, po + ORD_ELBOW, "elbow_" + s, "Joint_elbow_" + s, "patch",
                      src * self._mask("elbow_" + s)[:, :, None])
            self._add(ARM_Z, ORD_UPPER, "upperarm_" + s, "Arm_upper_" + s, "arm_" + s,
                      painting * self._mask("upperarm_" + s)[:, :, None])
            self._add(ARM_Z, ORD_FORE, "forearm_" + s, "Arm_fore_" + s, "arm_" + s,
                      painting * self._mask("forearm_" + s)[:, :, None])
        for s in SIDES:
            if self.hand_poses.get(s, "open") == "open":
                self._add(ARM_Z, ORD_HAND, "hand_" + s, "Hand_" + s, "arm_" + s,
                          painting * self._mask("hand_" + s)[:, :, None])
            else:
                self._add(self.skel["hands"]["z_fist"], 0, "hand_" + s, "Fist_" + s, "arm_" + s,
                          hand_layer(c, self.skel, s, self.hand_poses[s]))
        # hair that lies loose beside an arm (skin.py, low_hair) leaves the head: it is drawn on
        # the torso after the trunk skin, under every garment and under the arms
        high = 1.0
        if skinned_mode and self.block.get("low_hair"):
            low = np.zeros(c.size, bool)
            h, w = c.body.shape[:2]
            low[c.pad:c.pad + h, c.pad:c.pad + w] = skin.low_hair_mask(self.block, (h, w))
            high = (~low)[:, :, None]
            src_head = overlay_layer(c, "head")
            if src_head is not None:
                self._add(bl["body"], ORD_LOW_HAIR, "torso", "HairLow", "hair_low", src_head * low[:, :, None])
        if not self.enclosed:
            head = overlay_layer(c, "head")
            if head is None:
                head = painting * c.mask("face", "hair")[:, :, None]
            self._add(bl["head"], 0, "head", "Head", "head", head * high)
        else:
            # enclosing headwear: the head is not drawn, its hair is (the `hair` overlay, in the
            # head's place and on the head's frame), exactly as render.compose and the engine do
            hair = hair_layer(c)
            if hair is not None:
                self._add(bl["head"], 0, "head", "Hair", "head", hair * high)

    def _build_items(self):
        c = self.canvas
        skel = self.skel
        hz = skel["hands"]
        for item in self.items:
            slot = item["slot"]
            if self.mode == "skin" and slot == "torso" and skin.skin_mode(item, skel) != "pieces":
                # soft: one cloth on the body's weight field; rigid: on the torso, the overhang
                # past the upper lift line drawn over the arm (rig2_skinning.md 6)
                g = skin.garment(item, skel, c.data, self.block)
                pm = _item_art(os.path.join(item["_dir"], item["art"]))
                z = core.item_z(item, skel)
                layer_no = int(item.get("layer", 1))
                for tier, (pz, order, tag) in enumerate(((z, 0, "garment"), (ARM_Z, ORD_T1_GARMENT + layer_no, "sleeve"),
                                                         (ARM_Z, ORD_T2_GARMENT + layer_no, "sleeve"))):
                    self._add_tier(pz, order, "%s__t%d" % (item["id"], tier), tag, pm, g, tier, g["mode"] == "soft")
                continue
            if core.is_skinned(item, skel):
                pm = _item_art(os.path.join(item["_dir"], item["art"]))
                verts, tris = core.mesh_from_cells(item["mesh"])
                dst, names, weights = core.fit_points(item, skel, c.data, verts, None)
                z = core.item_z(item, skel)
                layer_no = int(item.get("layer", 1))
                for frame, keep in split_cells(names, weights, tris, skel).items():
                    lay = warp_mesh(pm, verts, dst + c.pad, tris[np.repeat(keep, 2)], c.size)
                    name = "%s__%s" % (item["id"], frame)
                    if frame == "torso":
                        self._add(z, 0, frame, name, "garment", lay)
                    elif self.mode == "skin":
                        fore = frame.startswith("forearm")
                        self._add(ARM_Z, (ORD_T2_GARMENT if fore else ORD_T1_GARMENT) + layer_no, frame, name, "sleeve", lay)
                    else:
                        fore = 1 if frame.startswith("forearm") else 0
                        self._add(ARM_Z, ORD_GARMENT + layer_no * 2 + fore, frame, name, "sleeve_" + frame[-1], lay)
                continue
            for z, lay, side in item_layers(c, item, skel, self.hand_poses):
                if slot == "hands":
                    # the cuff rides the forearm (wrist frame); the glove hand and back the hand
                    frame = ("forearm_" if z == hz["z_cuff"] and core.glove_ok(item, c.data, side) else "hand_") + side
                elif slot in core.HELD_SLOTS:
                    frame = "hand_" + skel["slots"][slot]["side"]
                elif slot == "feet":
                    frame = "foot_" + side
                elif slot == "head":
                    frame = "head"
                else:
                    frame = pose.resolve_frame(skel, core.root_frame_name(item, skel))
                tag = "held" if slot in core.HELD_SLOTS else ("headgear" if slot == "head" else "item")
                under = slot in core.HELD_SLOTS and item.get("under") and z == core.under_z(item, skel)
                self._add(z, 0, frame, "%s@%s%s" % (item["id"], frame, "#under" if under else ""), tag, lay)

    # ------------------------------------------------------------------ drawing

    def _warp(self, piece, aff):
        """(premultiplied patch, x0, y0) of a piece drawn through a posed affine (pack space)."""
        if aff is None or max(abs(aff[0] - 1.0), abs(aff[1]), abs(aff[2]), abs(aff[3] - 1.0),
                              abs(aff[4]), abs(aff[5])) < 1e-9:
            return piece.crop, piece.x0, piece.y0
        H, W = self.canvas.size
        pad = float(self.pad)
        ch, cw = piece.crop.shape[:2]
        # canvas point c -> L * (c - pad) + o + pad
        ox = aff[4] + pad - (aff[0] * pad + aff[2] * pad)
        oy = aff[5] + pad - (aff[1] * pad + aff[3] * pad)
        cx = np.array([piece.x0, piece.x0 + cw, piece.x0 + cw, piece.x0], float)
        cy = np.array([piece.y0, piece.y0, piece.y0 + ch, piece.y0 + ch], float)
        dx = aff[0] * cx + aff[2] * cy + ox
        dy = aff[1] * cx + aff[3] * cy + oy
        x0, y0 = max(int(math.floor(dx.min())) - 1, 0), max(int(math.floor(dy.min())) - 1, 0)
        x1, y1 = min(int(math.ceil(dx.max())) + 2, W), min(int(math.ceil(dy.max())) + 2, H)
        if x1 <= x0 or y1 <= y0:
            return None, 0, 0
        m = np.float32([[aff[0], aff[2], aff[0] * piece.x0 + aff[2] * piece.y0 + ox - x0],
                        [aff[1], aff[3], aff[1] * piece.x0 + aff[3] * piece.y0 + oy - y0]])
        patch = cv2.warpAffine(piece.crop, m, (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR,
                               borderMode=cv2.BORDER_CONSTANT, borderValue=0)
        return patch, x0, y0

    def frame_sample(self, clips, clip_name, t):
        """The sample the game's animator shows for clip `clip_name` at clip time t on this
        outfit: the clip itself, or with a two-handed item / a bow the layered frame
        (pose.layered: loops under the guard_2h stance, attacks laid over idle at t=0, the
        second hand solved)."""
        clip = clips["clips"][clip_name]
        if clip.get("additive"):
            return self.flinch_sample(clips, clip_name, t)
        if clip_name in pose.CAST_CLIPS:
            # the cast layer (RigAnimator.set_cast): over idle, the masked sides keep the
            # stance and grip they had; no bow string (a bow is only held while casting)
            return pose.layered(self.frames, clips, "idle", 0.0, action=clip_name, act_t=t,
                                hold=self.hold_spec, aim=self.cast_aim, cast_keep=self.cast_keep)
        if clip_name in pose.GUN_CLIPS or clip_name == "thrust_left":
            # a shot or an off-hand thrust laid over idle at 0 (the other arm idles), the
            # shot's torso turned by gun_yaw x aux aim
            return pose.layered(self.frames, clips, "idle", 0.0, action=clip_name, act_t=t,
                                gun_yaw=self.gun_yaw if clip_name in pose.GUN_CLIPS else None)
        if self.hold_spec is None and self.bow is None:
            return pose.sample(clips, clip_name, t)
        if clip.get("loop"):
            return pose.layered(self.frames, clips, clip_name, t, hold=self.hold_spec)
        if clip.get("marks"):
            return pose.layered(self.frames, clips, "idle", 0.0, action=clip_name, act_t=t,
                                hold=self.hold_spec, bow=self.bow)
        return pose.sample(clips, clip_name, t)

    def flinch_sample(self, clips, clip_name, t):
        """An additive clip as the animator shows it (rig_animator.gd _layered, layer 2c):
        laid over `flinch_over` (idle at 0, or an attack held at its hit mark, where the
        action guards the hand chain and only the head flinches), at k 1."""
        over = self.flinch_over
        if over in clips["clips"] and clips["clips"][over].get("marks"):
            hit = float(clips["clips"][over]["marks"].get("hit", 0.0))
            return pose.layered(self.frames, clips, "idle", 0.0, action=over, act_t=hit,
                                hold=self.hold_spec, bow=self.bow, flinch=(t, self.flinch_push, 1.0))
        return pose.layered(self.frames, clips, over if over in clips["clips"] else "idle", 0.0,
                            hold=self.hold_spec, flinch=(t, self.flinch_push, 1.0))

    def frame_string(self, clips, clip_name, t, sample):
        """The drawn bow string at that frame (pose.string_points, pack px), or None for the
        straight painted one."""
        if self.bow is None or clip_name != "bow_draw":
            return None
        return pose.string_points(self.frames, clips, sample, self.bow, t) or None

    def _draw_string(self, out, pts):
        """The string polyline (RigCharacter.set_bow_string's two Line2Ds: edge, then core)
        composited into the premultiplied canvas."""
        edge_px, core_px, edge, colour, _z = self.bow_look
        H, W = out.shape[:2]
        sh = 4
        poly = np.array([[int(round((x + self.pad) * (1 << sh))), int(round((y + self.pad) * (1 << sh)))]
                         for x, y in pts], np.int32).reshape(-1, 1, 2)
        for width, col in ((edge_px, edge), (core_px, colour)):
            m = np.zeros((H, W), np.uint8)
            cv2.polylines(m, [poly], False, 255, max(int(round(width)), 1), cv2.LINE_AA, sh)
            a = m.astype(np.float32)[:, :, None] / 255.0
            lay = np.concatenate([np.array(col, np.float32)[None, None, :3] * a, a * 255.0], axis=2)
            out *= 1.0 - a
            out += lay

    def render(self, sample, want_tags=False, only=None, top=None, string=None):
        """RGBA uint8 on the padded canvas. `want_tags` also returns {tag: uint8 alpha} (what
        each group of pieces drew, before anything covered it). `only` = tags to draw. `top` =
        an int map (canvas size) that receives, per pixel, the index in self.pieces of the last
        piece that drew it opaque. `string` = drawn bow string points (frame_string): the
        under piece is left out and the polyline drawn at its z instead."""
        aff = pose.fk(self.frames, sample)
        H, W = self.canvas.size
        out = np.zeros((H, W, 4), np.float32)
        tags = {}
        pending = string is not None and self.bow_look is not None
        behind = self.arms_behind(aff) if (pending and self.mode == "skin") else {}
        for pi in self.draw_order(aff):
            p = self.pieces[pi]
            if pending:
                if p.name.endswith("#under"):
                    continue
                side = getattr(p, "arm_side", None)
                z = self.skel["body_layers"]["trunk_over_feet"] if (side and behind.get(side)) else p.z
                if z > self.bow_look[4]:
                    self._draw_string(out, string)
                    pending = False
            if only is not None and p.tag not in only:
                continue
            if isinstance(p, MeshPiece):
                t = tags.setdefault(p.tag, np.zeros((H, W), np.uint8)) if want_tags else None
                draw_mesh(out, p.tex, p.uvs, p.posed(aff) + self.pad, p.tris, t, top, pi, p.guard_of,
                          [(aff.get(fr, pose.identity()), ln) for fr, ln in p.guards], self.pad)
                continue
            patch, x0, y0 = self._warp(p, aff.get(p.frame))
            if patch is None:
                continue
            h, w = patch.shape[:2]
            region = out[y0:y0 + h, x0:x0 + w]
            region *= 1.0 - patch[:, :, 3:4] / 255.0
            region += patch
            if top is not None:
                top[y0:y0 + h, x0:x0 + w][patch[:, :, 3] >= 128] = pi
            if want_tags:
                t = tags.setdefault(p.tag, np.zeros((H, W), np.uint8))
                tr = t[y0:y0 + h, x0:x0 + w]
                np.maximum(tr, np.clip(patch[:, :, 3], 0, 255).astype(np.uint8), out=tr)
        if pending:
            self._draw_string(out, string)
        a = np.maximum(out[:, :, 3:4], 1e-3)
        rgb = np.clip(out[:, :, :3] * 255.0 / a, 0, 255)
        img = np.dstack([rgb, np.clip(out[:, :, 3], 0, 255)]).astype(np.uint8)
        if want_tags:
            return img, tags, aff
        return img

    def draw_order(self, aff):
        """Indices into self.pieces in the order they are drawn at this pose."""
        order = list(range(len(self.pieces)))
        if self.mode == "skin":
            behind = self.arms_behind(aff)
            under_z = self.skel["body_layers"]["trunk_over_feet"]
            order.sort(key=lambda i: ((under_z, ORD_UNDER) if getattr(self.pieces[i], "arm_side", None)
                                      and behind[self.pieces[i].arm_side] else (self.pieces[i].z, self.pieces[i].order)))
        return order

    def skin_pieces(self):
        return [i for i, p in enumerate(self.pieces) if isinstance(p, MeshPiece) and p.name.startswith("Skin")]

    def render_skin_attr(self, aff, attr):
        """The body's skin meshes drawn with another texture (`attr`: premultiplied float RGBA in
        pack px, same size as body.png) in the pose's draw order: what the visible skin pixel
        carries. pose_check uses it to ask where a posed skin pixel came from."""
        H, W = self.canvas.size
        out = np.zeros((H, W, 4), np.float32)
        sk = set(self.skin_pieces())
        for pi in self.draw_order(aff):
            if pi in sk:
                p = self.pieces[pi]
                draw_mesh(out, attr, p.uvs, p.posed(aff) + self.pad, p.tris, None, None, pi, p.guard_of,
                          [(aff.get(fr, pose.identity()), ln) for fr, ln in p.guards], self.pad)
        return out

    def to_canvas(self, pt):
        return (pt[0] + self.pad, pt[1] + self.pad)


# ---------------------------------------------------------------------- helpers

def flatten(rgba, bg=BG):
    a = rgba[:, :, 3:4].astype(np.float32) / 255.0
    return (rgba[:, :, :3].astype(np.float32) * a + np.array(bg, np.float32) * (1.0 - a) + 0.5).astype(np.uint8)


def alpha_bbox(rgbas, margin=6):
    """Union box (x0, y0, x1, y1) of everything drawn in a list of RGBA frames."""
    box = None
    for im in rgbas:
        ys, xs = np.nonzero(im[:, :, 3] > 8)
        if not len(xs):
            continue
        b = (int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1)
        box = b if box is None else (min(box[0], b[0]), min(box[1], b[1]), max(box[2], b[2]), max(box[3], b[3]))
    if box is None:
        return (0, 0, 8, 8)
    h, w = rgbas[0].shape[:2]
    return (max(box[0] - margin, 0), max(box[1] - margin, 0), min(box[2] + margin, w), min(box[3] + margin, h))


def scaled(img, k):
    h, w = img.shape[:2]
    size = (max(1, int(round(w * k))), max(1, int(round(h * k))))
    return cv2.resize(img, size, interpolation=cv2.INTER_AREA if k < 1.0 else cv2.INTER_LINEAR)


def _font(px):
    for name in ("arial.ttf", "segoeui.ttf", "DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(name, px)
        except OSError:
            continue
    return ImageFont.load_default()


def frame_times(clip, n):
    """([t], index of the contact frame or -1). Loops: n even steps of one cycle; one-shots:
    n steps from 0 to the length. The frame nearest marks.hit is moved exactly onto it."""
    length = float(clip["length"])
    if clip.get("loop", False):
        ts = [length * i / n for i in range(n)]
    else:
        ts = [length * i / max(n - 1, 1) for i in range(n)]
    hit = clip.get("marks", {}).get("hit")
    idx = -1
    if hit is not None:
        idx = min(range(len(ts)), key=lambda i: abs(ts[i] - float(hit)))
        ts[idx] = float(hit)
    return ts, idx


def outfit_name(item_ids):
    return "+".join(item_ids) if item_ids else "bare"


def file_stem(race, variant, clip, item_ids, dressed_tag=True):
    stem = race if variant == "default" else "%s-%s" % (race, variant)
    stem += "_" + clip
    if dressed_tag:
        stem += "_" + outfit_name(item_ids)     # "<race>_<clip>.gif" is the first-look batch's dressed GIF
    return stem


# ---------------------------------------------------------------------- strip + gif

def write_strip(rig, clips, clip_name, n, path, scale=None):
    """An n-frame strip of one clip. Returns the path."""
    clip = clips["clips"][clip_name]
    ts, hit = frame_times(clip, n)
    frames = []
    for t in ts:
        smp = rig.frame_sample(clips, clip_name, t)
        frames.append(rig.render(smp, string=rig.frame_string(clips, clip_name, t, smp)))
    box = alpha_bbox(frames)
    k = scale if scale is not None else rig.world_scale * GIF_SCALE
    tiles = [scaled(flatten(f[box[1]:box[3], box[0]:box[2]]), k) for f in frames]
    th, tw = tiles[0].shape[:2]
    head = 18
    sheet = Image.new("RGB", (tw * n, th + head * 2), (30, 32, 30))
    dr = ImageDraw.Draw(sheet)
    f = _font(12)
    dr.text((4, 2), "%s/%s  %s  %s   x%.1f game size" % (rig.race, rig.variant, clip_name,
                                                         outfit_name([i["id"] for i in rig.items]),
                                                         k / rig.world_scale), fill=(230, 230, 220), font=f)
    for i, t in enumerate(tiles):
        sheet.paste(Image.fromarray(t), (i * tw, head * 2))
        label = "%.2fs" % ts[i] + ("  HIT" if i == hit else "")
        dr.text((i * tw + 4, head + 2), label, fill=(255, 210, 90) if i == hit else (200, 200, 190), font=f)
        if i == hit:
            dr.rectangle((i * tw + 1, head * 2 + 1, (i + 1) * tw - 2, head * 2 + th - 2), outline=(255, 200, 60), width=3)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sheet.save(path)
    return path


def write_gif(rig, clips, clip_name, path, fps=None, scale=None, hold=0.45):
    """A looping GIF at game scale x GIF_SCALE. One-shot clips hold their last frame `hold` s."""
    clip = clips["clips"][clip_name]
    length = float(clip["length"])
    loop = bool(clip.get("loop", False))
    if fps is None:
        fps = 12.5 if length > 1.5 else 20.0
    n = max(2, int(round(length * fps)))
    ts = [length * i / n for i in range(n)] if loop else [length * i / (n - 1) for i in range(n)]
    frames = []
    for t in ts:
        smp = rig.frame_sample(clips, clip_name, t)
        frames.append(rig.render(smp, string=rig.frame_string(clips, clip_name, t, smp)))
    box = alpha_bbox(frames)
    k = scale if scale is not None else rig.world_scale * GIF_SCALE
    ims = [Image.fromarray(scaled(flatten(f[box[1]:box[3], box[0]:box[2]]), k)) for f in frames]
    dur = [int(round(1000.0 / fps))] * len(ims)
    if not loop:
        dur[-1] = int(hold * 1000)
        dur[0] = int(hold * 1000 * 0.6)
    pal = ims[len(ims) // 2].quantize(colors=255, method=Image.Quantize.MEDIANCUT)
    q = [im.quantize(palette=pal, dither=Image.Dither.NONE) for im in ims]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    q[0].save(path, save_all=True, append_images=q[1:], duration=dur, loop=0, optimize=False, disposal=1)
    return path


# ---------------------------------------------------------------------- overview

def write_overview(clips, clip_name, t, path, races=None, tile=(250, 190), cols=8, item_ids=()):
    """Every race (default variant) at one pose, each fitted into a tile. Each rig poses
    through frame_sample / frame_string like the strips, so a two-handed item or a bow gets
    its second hand (and the drawn string) here too."""
    races = races or [r for r, v in core.list_races() if v == "default"]
    skel = core.skeleton()
    known = clip_name in clips["clips"]
    rows = -(-len(races) // cols)
    head = 20
    sheet = Image.new("RGB", (tile[0] * cols, head + tile[1] * rows), (30, 32, 30))
    dr = ImageDraw.Draw(sheet)
    f = _font(12)
    dr.text((4, 3), "%s @ %.2fs, %s, every race (each fitted to its tile)" % (clip_name, t, outfit_name(list(item_ids))),
            fill=(230, 230, 220), font=f)
    problems = []
    for i, race in enumerate(races):
        x, y = (i % cols) * tile[0], head + (i // cols) * tile[1]
        try:
            rig = PosedRig(race, "default", item_ids, skel)
        except (PoseRenderError, KeyError, FileNotFoundError) as e:
            problems.append("%s: %s" % (race, e))
            dr.text((x + 4, y + 4), race + ": " + str(e)[:30], fill=(255, 120, 120), font=f)
            continue
        if known:
            s = rig.frame_sample(clips, clip_name, t)
            im = rig.render(s, string=rig.frame_string(clips, clip_name, t, s))
        else:
            im = rig.render(pose.rest_sample(clips))
        box = alpha_bbox([im], 4)
        crop = flatten(im[box[1]:box[3], box[0]:box[2]])
        k = min((tile[0] - 4) / crop.shape[1], (tile[1] - 18) / crop.shape[0])
        small = scaled(crop, k)
        cell = np.zeros((tile[1], tile[0], 3), np.uint8)
        cell[:] = BG
        oy, ox = 16 + (tile[1] - 16 - small.shape[0]) // 2, (tile[0] - small.shape[1]) // 2
        cell[oy:oy + small.shape[0], ox:ox + small.shape[1]] = small
        sheet.paste(Image.fromarray(cell), (x, y))
        dr.text((x + 4, y + 2), race, fill=(235, 235, 225), font=f)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sheet.save(path, quality=90)
    return path, problems


# ---------------------------------------------------------------------- cast sheet

CAST_RACES = ("human", "orc", "dwarf_male", "naga_male", "human_female", "half_elf_female")
# (label, items, free_l, free_r): what the hands hold decides the clip and its mask
# (pose.cast_pick with g = "r": the main hand pinned by the game when no spell is held)
CAST_OUTFITS = (("bare", [], True, True),
                ("robes", ["dark_robes"], True, True),
                ("longsword", ["longsword"], True, False),
                ("glaive 2H", ["glaive"], True, False),
                ("shortbow", ["shortbow"], True, False),
                ("sword+shield", ["longsword", "iron_shield"], False, False))
CAST_TIMES = (0.0, 0.15, 0.38, 0.45, 0.5, 0.6, 0.75, 0.9)
CAST_MARK_LABEL = {0.15: "charge", 0.38: "push", 0.45: "windup_end", 0.5: "HIT", 0.6: "strike_end"}
# extra rows: (race, label, items, free_l, free_r, self_cast, aim degrees off the facing or None)
CAST_EXTRA = (("human", "self, bare", [], True, True, True, None),
              ("orc", "self, glaive", ["glaive"], True, False, True, None),
              ("naga_male", "self, bare", [], True, True, True, None),
              ("dwarf_male", "self, sword+shield", ["longsword", "iron_shield"], False, False, True, None),
              ("human", "aim +35", [], True, True, False, 35.0),
              ("human", "aim -35", [], True, True, False, -35.0),
              ("orc", "aim +35, longsword", ["longsword"], True, False, False, 35.0),
              ("orc", "aim -35, longsword", ["longsword"], True, False, False, -35.0))


def cast_rows(races=CAST_RACES):
    """[(race, label, items, clip, keep, aim_deg)] of the cast sheet."""
    rows = []
    for race in races:
        for label, items, fl, fr in CAST_OUTFITS:
            clip, keep = pose.cast_pick(False, "r", fl, fr)
            rows.append((race, label, items, clip, keep, None))
    for race, label, items, fl, fr, self_cast, aim in CAST_EXTRA:
        clip, keep = pose.cast_pick(self_cast, "r", fl, fr)
        rows.append((race, label, items, clip, keep, aim))
    return rows


def cast_rig(race, items, clip, keep, aim_deg, skel=None):
    """A PosedRig set up to show a cast as the game does: the kept sides open their hands
    when they hold no pack (Rig2Bridge's open hand), the mask and the aim set."""
    rig = PosedRig(race, "default", items, skel)
    held = {skel_side: True for skel_side in [rig.skel["slots"][it["slot"]]["side"] for it in rig.items
                                               if it["slot"] in core.HELD_SLOTS]}
    poses = {}
    for side in SIDES:
        if keep & (pose.KEEP_L if side == "l" else pose.KEEP_R) and not held.get(side):
            poses[side] = "open"
    if poses and any(rig.hand_poses.get(s) != p for s, p in poses.items()):
        rig = PosedRig(race, "default", items, skel, poses=poses)
    rig.cast_keep = keep
    if aim_deg is not None:
        jt = rig.frames["torso"]["o"]
        a = math.radians(90.0 + aim_deg)
        rig.cast_aim = (float(jt[0]) + math.cos(a) * 300.0, float(jt[1]) + math.sin(a) * 300.0)
    return rig


def write_cast_sheet(clips, path, rows=None, zoom=3.0):
    """cast_sheet.jpg: per row a race, what it holds, the clip and mask the game picks, the
    clip at CAST_TIMES at `zoom` x game size, each tile with a 1x game-size band under it."""
    rows = rows or cast_rows()
    skel = core.skeleton()
    out = []
    for race, label, items, clip, keep, aim in rows:
        keep_s = {pose.KEEP_L: "l", pose.KEEP_R: "r", pose.KEEP_BOTH: "both"}[keep]
        title = "%s | %s | %s keep %s%s" % (race, label, clip, keep_s, "" if aim is None else " | aim %+d deg" % aim)
        out.append((title, cast_rig(race, items, clip, keep, aim, skel), clip))
    return write_clip_sheet(clips, path, out, CAST_TIMES, CAST_MARK_LABEL, zoom,
                            "cast clips (pose.layered over idle 0, the mask and second hand as RigAnimator.set_cast), "
                            "x%.1f game size, band = game size; columns = clip t" % zoom, hit=0.5)


def write_clip_sheet(clips, path, rows, times, labels, zoom=3.0, heading="", hit=None, panels=1):
    """A sheet of clip rows: `rows` = [(title, PosedRig, clip)], each drawn at `times` (clip s)
    through rig.frame_sample at `zoom` x game size, each tile with a 1x game-size band under it.
    `labels` = {t: mark name} heads the columns; the column at `hit` is framed. `panels` > 1
    lays the rows out in that many side-by-side panels (a long sheet stays under 8000 px)."""
    f = _font(13)
    head = 20
    blocks = []
    for title, rig, clip in rows:
        ims = [rig.render(rig.frame_sample(clips, clip, t)) for t in times]
        box = pack_bbox(rig, ims)
        k = rig.world_scale * zoom
        tiles = []
        for im in ims:
            crop = pack_crop(rig, im, box)
            big = scaled(crop, k)
            small = scaled(crop, rig.world_scale)
            sh, sw_ = small.shape[:2]
            band = np.zeros((sh + 6, big.shape[1], 3), np.uint8)
            band[:] = (58, 62, 57)
            band[3:3 + sh, 3:3 + sw_] = small
            tiles.append(np.vstack([big, band]))
        blocks.append((title, tiles))
    cw = max(t.shape[1] for _, ts in blocks for t in ts)
    pw = cw * len(times) + 12
    per = int(math.ceil(len(blocks) / float(max(panels, 1))))
    groups = [blocks[i:i + per] for i in range(0, len(blocks), per)]
    gh = [sum(head * 2 + max(t.shape[0] for t in ts) for _, ts in g) for g in groups]
    W = pw * len(groups)
    H = head + max(gh)
    sheet = Image.new("RGB", (W, H), (30, 32, 30))
    dr = ImageDraw.Draw(sheet)
    dr.text((6, 3), heading, fill=(240, 240, 230), font=f)
    for gi, g in enumerate(groups):
        y = head
        x0 = gi * pw
        for title, tiles in g:
            th = max(t.shape[0] for t in tiles)
            dr.text((x0 + 6, y + 3), title, fill=(235, 235, 225), font=f)
            for i, t in enumerate(tiles):
                x = x0 + i * cw
                lab = "%.3g %s" % (times[i], labels.get(times[i], ""))
                is_hit = hit is not None and abs(times[i] - hit) < 1e-9
                dr.text((x + 4, y + head + 2), lab, fill=(255, 210, 90) if is_hit else (200, 200, 190), font=f)
                sheet.paste(Image.fromarray(t), (x, y + head * 2))
                if is_hit:
                    dr.rectangle((x + 1, y + head * 2 + 1, x + t.shape[1] - 2, y + head * 2 + t.shape[0] - 2),
                                 outline=(255, 200, 60), width=2)
            y += head * 2 + th
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sheet.save(path, quality=88)
    return path


# ------------------------------------------------- off-hand thrust and gun sheets

CLIP_SHEET_RACES = ("human", "orc", "dwarf_male", "naga_male", "human_female", "halfling_female")
# (label, outfit tokens, clip): "id@l" = held in the off hand
THRUST_LEFT_OUTFITS = (("dagger@l + longsword", ["longsword", "dagger@l"], "thrust_left"),
                       ("stilleto@l + mace", ["mace", "stilleto@l"], "thrust_left"),
                       ("rapier@l", ["rapier@l"], "thrust_left"),
                       ("empty off hand", [], "thrust_left"),
                       ("longsword (main) thrust, for comparison", ["longsword"], "thrust"))
THRUST_LEFT_TIMES = (0.0, 0.08, 0.16, 0.23, 0.30, 0.37, 0.44, 0.52, 0.60)
THRUST_LEFT_LABELS = {0.16: "windup_end", 0.30: "HIT", 0.44: "strike_end"}
# (label, outfit tokens, clip, gun yaw degrees or None)
GUN_OUTFITS = (("pistol", ["pistol"], "shoot", None),
               ("pistol + iron_shield@l", ["pistol", "iron_shield"], "shoot", None),
               ("pistol@l + longsword", ["longsword", "pistol@l"], "shoot_left", None),
               ("pistol + pistol@l", ["pistol", "pistol@l"], "shoot", None))
GUN_EXTRA = (("human", "pistol, aim yaw +15", ["pistol"], "shoot", 15.0),
             ("human", "pistol, aim yaw -15", ["pistol"], "shoot", -15.0),
             ("orc", "pistol@l + longsword, aim yaw +15", ["longsword", "pistol@l"], "shoot_left", 15.0),
             ("orc", "pistol@l + longsword, aim yaw -15", ["longsword", "pistol@l"], "shoot_left", -15.0))
GUN_TIMES = (0.0, 0.07, 0.15, 0.20, 0.215, 0.23, 0.26, 0.30, 0.38, 0.46)
GUN_LABELS = {0.15: "aim", 0.20: "SHOT", 0.23: "KICK", 0.26: "strike_end"}


def clip_sheet_rows(kind, races=CLIP_SHEET_RACES, skel=None):
    """[(title, PosedRig, clip)] of the thrust_left or gun sheet."""
    skel = skel or core.skeleton()
    rows = []
    if kind == "thrust_left":
        for race in races:
            for label, items, clip in THRUST_LEFT_OUTFITS:
                rows.append(("%s | %s | %s" % (race, label, clip), PosedRig(race, "default", items, skel), clip))
        return rows
    for race in races:
        for label, items, clip, yaw in GUN_OUTFITS:
            rows.append(("%s | %s | %s" % (race, label, clip), PosedRig(race, "default", items, skel), clip))
    for race, label, items, clip, yaw in GUN_EXTRA:
        rig = PosedRig(race, "default", items, skel)
        rig.gun_yaw = yaw
        rows.append(("%s | %s | %s" % (race, label, clip), rig, clip))
    return rows


def write_kind_sheet(clips, kind, path, zoom=3.0, races=CLIP_SHEET_RACES):
    """thrust_left_sheet.jpg or gun_sheet.jpg (--sheet thrust_left|gun)."""
    rows = clip_sheet_rows(kind, races)
    if kind == "thrust_left":
        return write_clip_sheet(clips, path, rows, THRUST_LEFT_TIMES, THRUST_LEFT_LABELS, zoom,
                                "thrust_left (the mirror of thrust) over idle 0, x%.1f game size, band = game size; "
                                "columns = clip t; the last row of each race is the main-hand thrust" % zoom,
                                hit=0.30, panels=2)
    return write_clip_sheet(clips, path, rows, GUN_TIMES, GUN_LABELS, zoom,
                            "shoot / shoot_left over idle 0 (RigAnimator: aux aim x gun yaw on the torso), x%.1f game size, "
                            "band = game size; SHOT = windup_end (the projectile), KICK = hit" % zoom,
                            hit=0.20, panels=2)


def cast_timeline(clips, clip_name, windup_s, n, release_s=0.2, recovery_s=0.3):
    """[(game s, clip t)] at n even game times through a cast whose windup lasts windup_s
    (AbilityManager: the ability's cast_time, release 0.2 s, recovery 0.3 s), mapped as
    Rig2Bridge maps the AttackAnimator's CAST_* states (pose.cast_time)."""
    clip = clips["clips"][clip_name]
    total = windup_s + release_s + recovery_s
    out = []
    for i in range(n):
        gt = total * i / max(n - 1, 1)
        if gt < windup_s:
            st, p = pose.PHASE_WINDUP, gt / windup_s
        elif gt < windup_s + release_s:
            st, p = pose.PHASE_STRIKE, (gt - windup_s) / release_s
        else:
            st, p = pose.PHASE_RECOVERY, min((gt - windup_s - release_s) / recovery_s, 1.0)
        out.append((gt, pose.cast_time(clip["marks"], float(clip["length"]), st, p, windup_s)))
    return out


def write_cast_strip(rig, clips, clip_name, windup_s, n, path):
    """An n-frame strip of a cast over its gameplay timeline (cast_timeline)."""
    tl = cast_timeline(clips, clip_name, windup_s, n)
    frames = [rig.render(rig.frame_sample(clips, clip_name, t)) for _, t in tl]
    box = alpha_bbox(frames)
    k = rig.world_scale * GIF_SCALE
    tiles = [scaled(flatten(fr[box[1]:box[3], box[0]:box[2]]), k) for fr in frames]
    th, tw = tiles[0].shape[:2]
    head = 18
    sheet = Image.new("RGB", (tw * n, th + head * 2), (30, 32, 30))
    dr = ImageDraw.Draw(sheet)
    f = _font(12)
    dr.text((4, 2), "%s/%s  %s  %s  cast_time %.2f s (+0.2 release +0.3 recovery)" % (
        rig.race, rig.variant, clip_name, outfit_name([i["id"] for i in rig.items]), windup_s), fill=(230, 230, 220), font=f)
    for i, t in enumerate(tiles):
        sheet.paste(Image.fromarray(t), (i * tw, head * 2))
        dr.text((i * tw + 4, head + 2), "%.2fs t%.2f" % tl[i], fill=(200, 200, 190), font=f)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sheet.save(path)
    return path


# ---------------------------------------------------------------------- first look

FIRST_RACES = ("human", "orc", "dwarf_male", "elf", "naga_male")
FIRST_DRESSED = {"human": ["peasants_stained_shirt", "longsword"],
                 "orc": ["chain_shirt", "longsword"],
                 "dwarf_male": ["legionnaires_armor", "longsword"],
                 "elf": ["nobles_blouse", "longsword"],
                 "naga_male": ["padded_vest", "longsword"]}
FIRST_CLIPS = ("idle", "walk", "swing_right", "thrust")


def first_look_columns(clips):
    """[(label, clip, t, is_hit)]: rest, 4 walk frames, 5 swing frames, 4 thrust frames."""
    cols = [("rest (idle 0.0)", "idle", 0.0, False)]
    wl = float(clips["clips"]["walk"]["length"])
    for i in range(4):
        cols.append(("walk %.2f" % (wl * i / 4), "walk", wl * i / 4, False))
    sw = clips["clips"]["swing_right"]
    m = sw["marks"]
    for lab, t in (("swing 0.07", m["windup_end"] * 0.5), ("swing windup_end", m["windup_end"]),
                   ("swing mid-strike", (m["windup_end"] + m["hit"]) * 0.5), ("swing HIT", m["hit"]),
                   ("swing strike_end", m["strike_end"])):
        cols.append((lab, "swing_right", float(t), lab.endswith("HIT")))
    th = clips["clips"]["thrust"]
    m = th["marks"]
    for lab, t in (("thrust windup_end", m["windup_end"]), ("thrust mid-strike", (m["windup_end"] + m["hit"]) * 0.5),
                   ("thrust HIT", m["hit"]), ("thrust recover", (m["strike_end"] + float(th["length"])) * 0.5)):
        cols.append((lab, "thrust", float(t), lab.endswith("HIT")))
    return cols


FIRST_GROUPS = (("move", 0, 5), ("swing", 5, 10), ("thrust", 10, 14))
# page rows: [(group, outfit index)] laid side by side; outfit 0 = bare, 1 = dressed
FIRST_ROWS = ((("move", 0), ("move", 1)), (("swing", 0),), (("swing", 1),), (("thrust", 0), ("thrust", 1)))


def pack_bbox(rig, rgbas, margin=8):
    """alpha_bbox in PACK px (two rigs of one race pad their canvases differently)."""
    b = alpha_bbox(rgbas, margin)
    return (b[0] - rig.pad, b[1] - rig.pad, b[2] - rig.pad, b[3] - rig.pad)


def pack_crop(rig, rgba, box):
    """`box` (pack px) cut out of a frame, flattened; outside the canvas is background."""
    h, w = rgba.shape[:2]
    out = np.zeros((box[3] - box[1], box[2] - box[0], 3), np.uint8)
    out[:] = BG
    x0, y0, x1, y1 = [v + rig.pad for v in box]
    cx0, cy0, cx1, cy1 = max(x0, 0), max(y0, 0), min(x1, w), min(y1, h)
    if cx1 > cx0 and cy1 > cy0:
        out[cy0 - y0:cy1 - y0, cx0 - x0:cx1 - x0] = flatten(rgba[cy0:cy1, cx0:cx1])
    return out


def write_first_look(clips, path, races=FIRST_RACES, dressed=None, zoom=3.5, per_race=True):
    """The first-look sheet. Per race: rest + 4 walk frames, 5 swing_right frames and 4 thrust
    frames, bare and dressed, at `zoom` x game size, each tile with a 1x game-size inset. The
    contact frames (marks.hit) are outlined. Also one page per race when `per_race`."""
    dressed = dressed or FIRST_DRESSED
    cols = first_look_columns(clips)
    skel = core.skeleton()
    f = _font(13)
    head = 20
    pages = []
    for race in races:
        rigs = [PosedRig(race, "default", [], skel), PosedRig(race, "default", dressed[race], skel)]
        ims = [[rig.render(pose.sample(clips, c, t)) for _, c, t, _ in cols] for rig in rigs]
        k = rigs[0].world_scale * zoom
        k1 = rigs[0].world_scale
        boxes = {}
        for g, a, b in FIRST_GROUPS:
            bs = [pack_bbox(rigs[o], ims[o][a:b]) for o in (0, 1)]
            boxes[g] = (min(bs[0][0], bs[1][0]), min(bs[0][1], bs[1][1]), max(bs[0][2], bs[1][2]), max(bs[0][3], bs[1][3]))
        rows = []
        for row in FIRST_ROWS:
            tiles = []
            for g, o in row:
                a, b = [(x, y) for n, x, y in FIRST_GROUPS if n == g][0]
                for i in range(a, b):
                    crop = pack_crop(rigs[o], ims[o][i], boxes[g])
                    big = scaled(crop, k)
                    small = scaled(crop, k1)
                    sh, sw_ = small.shape[:2]
                    # the game-size inset sits in its own band under the tile, never on the figure
                    band = np.zeros((sh + 6, big.shape[1], 3), np.uint8)
                    band[:] = (58, 62, 57)
                    band[3:3 + sh, 3:3 + sw_] = small
                    big = np.vstack([big, band])
                    lab, _, _, hit = cols[i]
                    tiles.append((big, ("%s | " % ("bare" if o == 0 else "dressed") if i == a else "") + lab, hit))
            rows.append(tiles)
        W = max(sum(t[0].shape[1] for t in r) for r in rows)
        H = head + sum(r[0][0].shape[0] + head for r in rows)
        page = Image.new("RGB", (W, H), (30, 32, 30))
        dr = ImageDraw.Draw(page)
        dr.text((6, 3), "%s   x%.1f game size (band under each tile: game size)   yellow outline = contact frame (marks.hit)   "
                        "dressed = %s" % (race, zoom, outfit_name(dressed[race])),
                fill=(240, 240, 230), font=f)
        y = head
        for r in rows:
            x = 0
            th = r[0][0].shape[0]
            for big, lab, hit in r:
                tw = big.shape[1]
                page.paste(Image.fromarray(big), (x, y + head))
                dr.text((x + 4, y + 3), lab, fill=(255, 210, 90) if hit else (205, 205, 195), font=f)
                if hit:
                    dr.rectangle((x + 1, y + head + 1, x + tw - 2, y + head + th - 2), outline=(255, 200, 60), width=3)
                x += tw
            y += th + head
        pages.append(page)
        if per_race:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            page.save(os.path.join(os.path.dirname(path), "first_look_%s.jpg" % race), quality=90)
    W = max(p.size[0] for p in pages)
    H = sum(p.size[1] for p in pages)
    sheet = Image.new("RGB", (W, H), (30, 32, 30))
    y = 0
    for p in pages:
        sheet.paste(p, (0, y))
        y += p.size[1]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sheet.save(path, quality=88)
    return path


def write_first_gifs(clips, races=FIRST_RACES, dressed=None, clip_names=FIRST_CLIPS):
    dressed = dressed or FIRST_DRESSED
    skel = core.skeleton()
    out = []
    for race in races:
        rig = PosedRig(race, "default", dressed[race], skel)
        for c in clip_names:
            out.append(write_gif(rig, clips, c, os.path.join(OUT, "%s_%s.gif" % (race, c))))
    return out


# ---------------------------------------------------------------------- skinned look

SKIN_RACES = ("human", "orc", "dwarf_male", "elf", "naga_male", "half_elf_female")
SKIN_OUTFITS = (("bare", ["longsword"]),
                ("shirt", ["peasants_stained_shirt", "longsword"]),
                ("robes", ["dark_robes", "longsword"]),
                ("legionnaire", ["legionnaires_armor", "longsword"]),
                ("breastplate", ["breastplate", "longsword"]))
SKIN_GIF_DRESSED = {"human": ["peasants_stained_shirt", "longsword"],
                    "orc": ["chain_shirt", "longsword"],
                    "dwarf_male": ["dark_robes", "longsword"],
                    "elf": ["nobles_blouse", "longsword"],
                    "naga_male": ["padded_vest", "longsword"],
                    "half_elf_female": ["dark_robes", "longsword"]}
# close-ups: (label, outfit); open hands on the bare rows so the wrist seam to the rigid hand shows
JOINT_OUTFITS = (("bare, open hands", []), ("shirt", ["peasants_stained_shirt", "longsword"]),
                 ("robes", ["dark_robes", "longsword"]), ("breastplate", ["breastplate", "longsword"]))


def joint_columns(clips):
    sw = clips["clips"]["swing_right"]["marks"]
    th = clips["clips"]["thrust"]["marks"]
    wl = float(clips["clips"]["walk"]["length"])
    return [("rest", pose.rest_sample(clips)), ("walk %.2f" % (wl * 0.25), pose.sample(clips, "walk", wl * 0.25)),
            ("swing windup_end", pose.sample(clips, "swing_right", float(sw["windup_end"]))),
            ("swing HIT", pose.sample(clips, "swing_right", float(sw["hit"]))),
            ("swing strike_end (arm across)", pose.sample(clips, "swing_right", float(sw["strike_end"]))),
            ("thrust windup_end", pose.sample(clips, "thrust", float(th["windup_end"]))),
            ("thrust HIT", pose.sample(clips, "thrust", float(th["hit"])))]


def write_skin_look(clips, race, path, outfits=SKIN_OUTFITS, zoom=3.5, mode="skin"):
    """One page for one race: every outfit at rest, 4 walk frames, 5 swing frames and 4 thrust
    frames, `zoom` x game size with a game-size inset under each tile."""
    cols = first_look_columns(clips)
    skel = core.skeleton()
    f = _font(13)
    head = 20
    rigs = [PosedRig(race, "default", items, skel, mode=mode) for _, items in outfits]
    ims = [[rig.render(pose.sample(clips, c, t)) for _, c, t, _ in cols] for rig in rigs]
    k = rigs[0].world_scale * zoom
    k1 = rigs[0].world_scale
    boxes = {}
    for g, a, b in FIRST_GROUPS:
        bs = [pack_bbox(rigs[o], ims[o][a:b]) for o in range(len(rigs))]
        boxes[g] = (min(x[0] for x in bs), min(x[1] for x in bs), max(x[2] for x in bs), max(x[3] for x in bs))
    rows = []
    for o, (oname, items) in enumerate(outfits):
        for groups in (("move",), ("swing",), ("thrust",)):
            tiles = []
            for g in groups:
                a, b = [(x, y) for n, x, y in FIRST_GROUPS if n == g][0]
                for i in range(a, b):
                    crop = pack_crop(rigs[o], ims[o][i], boxes[g])
                    big = scaled(crop, k)
                    small = scaled(crop, k1)
                    sh, sw_ = small.shape[:2]
                    band = np.zeros((sh + 6, big.shape[1], 3), np.uint8)
                    band[:] = (58, 62, 57)
                    band[3:3 + sh, 3:3 + sw_] = small
                    lab, _, _, hit = cols[i]
                    tiles.append((np.vstack([big, band]), ("%s | " % oname if not tiles else "") + lab, hit))
            rows.append(tiles)
    W = max(sum(t[0].shape[1] for t in r) for r in rows)
    H = head + sum(max(t[0].shape[0] for t in r) + head for r in rows)
    page = Image.new("RGB", (W, H), (30, 32, 30))
    dr = ImageDraw.Draw(page)
    dr.text((6, 3), "%s   %s   x%.1f game size (band under each tile: game size)   yellow outline = contact frame"
            % (race, "mesh skinning" if mode == "skin" else "rigid cut-outs (wave 1)", zoom), fill=(240, 240, 230), font=f)
    y = head
    for r in rows:
        x = 0
        th = max(t[0].shape[0] for t in r)
        for big, lab, hit in r:
            tw = big.shape[1]
            page.paste(Image.fromarray(big), (x, y + head))
            dr.text((x + 4, y + 3), lab, fill=(255, 210, 90) if hit else (205, 205, 195), font=f)
            if hit:
                dr.rectangle((x + 1, y + head + 1, x + tw - 2, y + head + th - 2), outline=(255, 200, 60), width=3)
            x += tw
        y += th + head
    os.makedirs(os.path.dirname(path), exist_ok=True)
    page.save(path, quality=88)
    return path


def write_skin_joints(clips, race, path, outfits=JOINT_OUTFITS, scale=0.8, mode="skin"):
    """Close-ups of the trunk and arms (pack px x `scale`, about 5.7 x game size): one row per
    outfit, one column per key pose."""
    cols = joint_columns(clips)
    skel = core.skeleton()
    f = _font(13)
    head = 20
    rows = []
    for oname, items in outfits:
        rig = PosedRig(race, "default", items, skel, mode=mode)
        fr = rig.frames
        tiles = []
        for lab, s in cols:
            im, tags, aff = rig.render(s, want_tags=True)
            # the box of the body, arms and garments (not the weapon), in pack px
            m = np.zeros(im.shape[:2], bool)
            for t, a in tags.items():
                if t != "held":
                    m |= a > 8
            ys, xs = np.nonzero(m)
            box = (int(xs.min()) - rig.pad - 10, int(ys.min()) - rig.pad - 10, int(xs.max()) - rig.pad + 10, int(ys.max()) - rig.pad + 10)
            tiles.append((scaled(pack_crop(rig, im, box), scale), lab))
        rows.append((oname, tiles))
    th = max(t[0].shape[0] for _, r in rows for t in r)
    widths = [max(r[i][0].shape[1] for _, r in rows) for i in range(len(cols))]
    page = Image.new("RGB", (sum(widths), head + len(rows) * (th + head)), (30, 32, 30))
    dr = ImageDraw.Draw(page)
    dr.text((6, 3), "%s   joints close-up, %s, pack px x%.2f" % (race, "mesh skinning" if mode == "skin" else "rigid cut-outs (wave 1)", scale),
            fill=(240, 240, 230), font=f)
    y = head
    for oname, tiles in rows:
        x = 0
        for i, (t, lab) in enumerate(tiles):
            cell = np.zeros((th, widths[i], 3), np.uint8)
            cell[:] = BG
            cell[:t.shape[0], :t.shape[1]] = t
            page.paste(Image.fromarray(cell), (x, y + head))
            dr.text((x + 4, y + 3), ("%s | " % oname if i == 0 else "") + lab, fill=(205, 205, 195), font=f)
            x += widths[i]
        y += th + head
    os.makedirs(os.path.dirname(path), exist_ok=True)
    page.save(path, quality=92)
    return path


def write_skin_gifs(clips, race, dressed=None, clip_names=FIRST_CLIPS):
    rig = PosedRig(race, "default", (dressed or SKIN_GIF_DRESSED)[race], core.skeleton())
    return [write_gif(rig, clips, c, os.path.join(OUT, "%s_%s_skin.gif" % (race, c))) for c in clip_names]


# ---------------------------------------------------------------------- selftest

SELFTEST_OUTFITS = ([], ["peasants_stained_shirt", "leather_boot", "dagger"],
                    ["breastplate", "great_helm", "plate_sabaton", "plate_gauntlet", "longsword"],
                    ["chain_shirt", "red_cape", "adventurer_pack", "kettle_helm", "leather_glove", "spear"])
SELFTEST_DIFF = 24        # a channel difference above this counts as a differing pixel
SELFTEST_MAX_SHARE = 0.01     # of the drawn pixels, outside the arm group (the feathered Head edge over Bare)


def selftest(race="orc", verbose=True):
    """The all-zero sample must reproduce render.compose's bind picture. Animated mode moves the
    arms to z 10 (over torso garments), so pixels where an arm piece or a joint patch draws are
    left out of the comparison when an outfit is worn; bare, nothing is left out."""
    skel = core.skeleton()
    bad = 0
    for outfit in SELFTEST_OUTFITS:
        ref, _, canvas = compose(race, outfit, "default", skel)
        rig = PosedRig(race, "default", outfit, skel)
        img, tags, _ = rig.render(pose.zero_sample(), want_tags=True)
        # compose pads for the held item only; this renderer pads for a swung arm as well
        d = rig.pad - canvas.pad
        h, w = ref.shape[:2]
        mine = img[d:d + h, d:d + w].astype(np.int32)
        outside = img[:, :, 3].astype(np.int64).sum() - mine[:, :, 3].sum()
        refp = ref.astype(np.int32)
        # compare what is seen: colour weighted by alpha
        ma = mine[:, :, :3] * mine[:, :, 3:4] // 255
        ra = refp[:, :, :3] * refp[:, :, 3:4] // 255
        diff = (np.abs(ma - ra).max(axis=2) > SELFTEST_DIFF) | (np.abs(mine[:, :, 3] - refp[:, :, 3]) > SELFTEST_DIFF)
        drawn = (refp[:, :, 3] > 8) | (mine[:, :, 3] > 8)
        skip = np.zeros(diff.shape, bool)
        if outfit:
            for t in ("arm", "sleeve", "arm_l", "arm_r", "patch", "sleeve_l", "sleeve_r"):
                if t in tags:
                    skip |= tags[t][d:d + h, d:d + w] > 0
        n = int((diff & ~skip).sum())
        share = n / max(int(drawn.sum()), 1)
        in_arm = int((diff & skip).sum())
        ok = share <= SELFTEST_MAX_SHARE and outside == 0
        bad += 0 if ok else 1
        if verbose:
            print("%s selftest %s %-70s differing px outside the arm group: %d of %d drawn (%.4f %%), "
                  "inside the arm group: %d, drawn outside compose's canvas: %d"
                  % ("ok  " if ok else "FAIL", race, outfit_name(outfit)[:70], n, int(drawn.sum()),
                     100.0 * share, in_arm, int(outside)))
    print("%s anim_sheet selftest: %d outfits, %d failed (tolerance: channel diff > %d on at most %.2f %% of drawn px)"
          % ("PASS" if not bad else "FAIL", len(SELFTEST_OUTFITS), bad, SELFTEST_DIFF, 100.0 * SELFTEST_MAX_SHARE))
    bad += feet_order_selftest(verbose=verbose)
    return 1 if bad else 0


# (outfit, clips) the arm-over-feet rule is checked on: the bow's full draw and every attack that
# swings an arm across the legs
FEET_ORDER_CASES = ((("leather_boot", "shortbow"), ("bow_draw",)),
                    (("leather_boot", "longsword"), ("swing_right", "swing_left", "thrust", "walk", "hit_react")),
                    (("plate_sabaton", "greatsword"), ("swing_2h", "thrust_2h")))
FEET_ORDER_RACES = ("human", "dwarf_male", "orc")
ARM_FRAMES = ("upperarm_", "forearm_", "hand_", "grip", "palm_")


def arm_weighted(piece):
    """True when the piece moves with an arm: a mesh piece with a vertex weighted to an arm
    frame (skin.weights: W[:, 1:]), or a rigid piece bound to an arm frame (a hand, a fist, a
    held item)."""
    if isinstance(piece, MeshPiece):
        return bool(len(piece.tris)) and float(piece.W[np.unique(piece.tris)][:, 1:].max()) > 0.0
    return bool(piece.frame) and piece.frame.startswith(ARM_FRAMES)


def feet_order_selftest(races=FEET_ORDER_RACES, verbose=True):
    """No piece that moves with an arm (the shoulder band of the trunk skin included) is drawn
    before a feet item, at any sampled frame of the bow draw and the arm-swinging clips: an arm
    swung across the legs is never overdrawn by a boot. Checks the draw order at each frame
    (arms_behind moves the under tiers), so it holds for every pixel."""
    clips = pose.load_clips()
    bad = 0
    n = 0
    for race in races:
        for outfit, names in FEET_ORDER_CASES:
            rig = PosedRig(race, "default", outfit)
            feet = [i for i, p in enumerate(rig.pieces) if p.frame and p.frame.startswith("foot_") and p.tag == "item"]
            arms = [i for i, p in enumerate(rig.pieces) if arm_weighted(p)]
            if not feet or not arms:
                print("FAIL feet order %s %s: no feet items or no arm pieces" % (race, outfit_name(outfit)))
                bad += 1
                continue
            for name in names:
                clip = clips["clips"][name]
                for t in frame_times(clip, 9)[0] + [0.35] * (name == "bow_draw"):
                    order = rig.draw_order(pose.fk(rig.frames, rig.frame_sample(clips, name, t)))
                    at = {pi: k for k, pi in enumerate(order)}
                    last_foot = max(at[i] for i in feet)
                    under = [rig.pieces[i].name for i in arms if at[i] < last_foot]
                    n += 1
                    if under:
                        bad += 1
                        if verbose:
                            print("FAIL feet order %s %s %s t=%.3f: drawn before a feet item: %s"
                                  % (race, outfit_name(outfit), name, t, ", ".join(under)))
    print("%s anim_sheet feet order: %d frames, %d with an arm piece under a feet item"
          % ("PASS" if not bad else "FAIL", n, bad))
    return 1 if bad else 0


# ---------------------------------------------------------------------- cli

def main(argv=None):
    ap = argparse.ArgumentParser(description="posed strips, GIFs and overviews of the animated rig")
    ap.add_argument("--race")
    ap.add_argument("--clip")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--outfit", default="", help="comma separated item ids")
    ap.add_argument("--frames", type=int, default=10)
    ap.add_argument("--gif", action="store_true")
    ap.add_argument("--overview", nargs=2, metavar=("CLIP", "T"))
    ap.add_argument("--first-look", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--cutout", action="store_true", help="wave 1's rigid arm pieces instead of mesh skinning")
    ap.add_argument("--skin-look", nargs="*", metavar="RACE", help="skin_look_<race>.jpg (default: the six review races)")
    ap.add_argument("--skin-joints", nargs="*", metavar="RACE", help="skin_joints_<race>.jpg close-ups")
    ap.add_argument("--skin-gifs", nargs="*", metavar="RACE", help="<race>_<clip>_skin.gif, dressed")
    ap.add_argument("--push", default="0,-1", help="an additive clip's push, pack x,y (default 0,-1: straight back)")
    ap.add_argument("--over", default="idle", help="what an additive clip is laid over: idle, walk or an attack clip (held at its hit mark)")
    ap.add_argument("--cast-sheet", action="store_true", help="cast_sheet.jpg: the cast clips on six races and five outfits")
    ap.add_argument("--sheet", choices=("thrust_left", "gun"),
                    help="thrust_left_sheet.jpg / gun_sheet.jpg: the off-hand thrust or the shots on six races")
    ap.add_argument("--cast-time", type=float, default=None, metavar="S",
                    help="with --race/--clip (a cast clip): the strip over a gameplay cast of S s windup")
    ap.add_argument("--out", default=OUT)
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    clips = pose.load_clips()
    os.makedirs(a.out, exist_ok=True)
    if a.cast_sheet:
        p = write_cast_sheet(clips, os.path.join(a.out, "cast_sheet.jpg"))
        print("wrote %s (%d bytes)" % (p, os.path.getsize(p)))
        return 0
    if a.sheet:
        p = write_kind_sheet(clips, a.sheet, os.path.join(a.out, "%s_sheet.jpg" % a.sheet))
        im = Image.open(p)
        print("wrote %s (%d bytes, %dx%d)" % (p, os.path.getsize(p), im.size[0], im.size[1]))
        return 0
    outfit = [s for s in a.outfit.split(",") if s]
    mode = "cutout" if a.cutout else "skin"
    did = False
    for arg, fn, pat in ((a.skin_look, write_skin_look, "skin_look_%s.jpg"), (a.skin_joints, write_skin_joints, "skin_joints_%s.jpg")):
        if arg is None:
            continue
        did = True
        for race in (arg or SKIN_RACES):
            p = fn(clips, race, os.path.join(a.out, pat % race if mode == "skin" else pat.replace("skin_", "cutout_") % race), mode=mode)
            print("wrote %s (%d bytes)" % (p, os.path.getsize(p)))
            sys.stdout.flush()
    if a.skin_gifs is not None:
        did = True
        for race in (a.skin_gifs or SKIN_RACES):
            for g in write_skin_gifs(clips, race):
                print("wrote %s (%d bytes)" % (g, os.path.getsize(g)))
            sys.stdout.flush()
    if did:
        return 0
    if a.overview:
        name, t = a.overview[0], float(a.overview[1])
        if name not in clips["clips"]:
            print("no clip %r (have: %s)" % (name, ", ".join(clips["clips"])))
            return 2
        path, problems = write_overview(clips, name, t, os.path.join(a.out, "overview_%s_%s%s.jpg" % (
            name, ("%.2f" % t).replace(".", "p"), "_" + outfit_name(outfit) if outfit else "")), item_ids=outfit)
        for p in problems:
            print("[skip] " + p)
        print("wrote %s (%d bytes)" % (path, os.path.getsize(path)))
        return 0
    if a.first_look:
        p = write_first_look(clips, os.path.join(a.out, "first_look.jpg"))
        print("wrote %s (%d bytes)" % (p, os.path.getsize(p)))
        for g in write_first_gifs(clips):
            print("wrote %s (%d bytes)" % (g, os.path.getsize(g)))
        return 0
    if not a.race or not a.clip:
        ap.print_help()
        return 2
    if a.clip not in clips["clips"]:
        print("no clip %r (have: %s)" % (a.clip, ", ".join(clips["clips"])))
        return 2
    try:
        rig = PosedRig(a.race, a.variant, outfit, mode=mode)
    except PoseRenderError as e:
        print("FAIL " + str(e))
        return 1
    for iid, miss in rig.skipped:
        print("[skip] %s not worn (race has no %s)" % (iid, ", ".join(miss)))
    px, py = (float(v) for v in a.push.split(","))
    rig.flinch_push = (px, py)
    rig.flinch_over = a.over
    stem = os.path.join(a.out, file_stem(a.race, a.variant, a.clip, outfit))
    if a.cast_time is not None:
        if a.clip not in pose.CAST_CLIPS:
            print("--cast-time wants a cast clip (%s)" % ", ".join(pose.CAST_CLIPS))
            return 2
        p = write_cast_strip(rig, clips, a.clip, a.cast_time, a.frames, stem + "_cast%.2fs_strip.png" % a.cast_time)
        print("wrote %s (%d bytes)" % (p, os.path.getsize(p)))
        return 0
    if clips["clips"][a.clip].get("additive") and (a.push != "0,-1" or a.over != "idle"):
        stem += "_over_%s_push%s" % (a.over, a.push.replace(",", "_").replace("-", "m").replace(".", "p"))
    p = write_strip(rig, clips, a.clip, a.frames, stem + "_strip.png")
    print("wrote %s (%d bytes)" % (p, os.path.getsize(p)))
    if a.gif:
        g = write_gif(rig, clips, a.clip, stem + ".gif")
        print("wrote %s (%d bytes)" % (g, os.path.getsize(g)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
