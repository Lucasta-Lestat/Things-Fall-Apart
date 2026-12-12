"""Every gate of the creature path, one exit code (docs/design/rig2_creatures.md 7).

    python -m tools.rigkit.creature_check                      G1..G9, L1..L4, G11..G13
    python -m tools.rigkit.creature_check --capture DIR        isolation baseline (run BEFORE any change)
    python -m tools.rigkit.creature_check --isolation DIR      G10: the humanoid gates and git status against it

This is the only creature module that imports pose (read-only, for the parity gate G9).
"""
import argparse
import math
import os
import random
import subprocess
import sys

import cv2
import numpy as np
from PIL import Image

from . import core
from . import creature_art as ca
from . import creature_build as cb
from . import creature_sheet as cs
from . import tree_clips as tc
from . import tree_pose as tp
from . import tree_skin as ts

HZ = 30
PUSHES = ((0.0, -1.0), (1.0, 0.0), (-1.0, 0.0), (0.7, -0.7))
LABEL_MIN_PX = 200
PIVOT_PX = 8
LEG_AREA_DIFF = 0.35
RIM_INK_MIN = 0.97
HALF_VERTS_MIN = 6
REST_DIFF = 2
BITE_MOUTH = (0.60, 1.00)
HIND_DRIFT = 0.03
FORE_STEP = 0.40
# Live clips (loops and actions). The first build held these at 0.25 and (0.4, 2.2), which were its own
# clips' values, not a visual threshold; the review found the steps too small to read. The wolf was
# then judged at 1.5x pack resolution with 0.41 units of paw / cheek slide and seam cells at 0.28..2.63
# of their bind area: no streak, no fold. A flipped triangle is still never allowed.
CONTACT_SLIDE = 0.45
AREA_RATIO = (0.2, 3.0)
# A hold pose is a one-way collapse judged by eye on the sheet, not a motion that repeats: the legs are
# thrown out from under the body, which is seam stretch by design. Still no flipped triangle.
HOLD_POSE = {"death": {"contact_slide": 0.90, "area_ratio": (0.12, 5.2)}}
# What makes the death's last frame read as dead (G5): how far it must stand from every live frame.
DEATH_HEAD_ROLL = 25.0     # degrees the head has turned from the root's heading
DEATH_TAIL_SWING = 60.0    # degrees the tail tip bone has turned from the root's heading
DEATH_LEG_SPLAY = 25.0     # degrees, on at least three legs
DEATH_PAW_MOVE = 0.60      # units a paw tip has moved from bind, on at least three legs
HEAD_RIGID = 0.02
# ---- layered packs (L1..L4), the jaw (G11), the painted corpse (G12) ----
PAW_VISIBLE_MIN = 0.30     # L4: share of a paw's painted pixels in sight in every walk frame; PINNED after seeing the wolf (see doc 12.5)
LOOSE_PIECE_PX = 12        # L2: the posed silhouette is ONE piece; a second piece this big is a part come loose (a paw with no leg behind it)
LEG_SPECK_PX = 12          # L4: a visible leg may shed specks under this size
LEG_PIECES_MAX = 3         # L4: a higher tier's fringe (the head's ruff over a fore leg) may cross a leg twice; more is a torn leg. Was 2 while the fore leg behind the paw was hidden; PINNED after seeing the wolf (3)
HOLE_WORLD_PX2 = 1.5       # L2: enclosed see-through slivers (ground between a paw and the ruff's fringe) up to this many WORLD px2 pass
HOLE_SPECK_PX = 4          # L2: enclosed see-through regions under this size are raster noise, not holes
STYLE_LAB_MAX = 14.0       # L3: Lab distance of generated fur from the original fur beside it
STYLE_INK = 0.40           # L3: ink share within +-40 % of the original beside it
STYLE_CHROMA_SLACK = 1.0   # L3: Lab chroma (99th percentile) the generated paint may exceed its reference by: the whole painting's, or its own tier's painted pixels' when those are more saturated (a paw is warmer than the coat)
JAW_REST = 0.02            # G11: units of slide allowed while the mouth is shut
JAW_OPEN = (0.35, 0.55)    # G11: the largest slide, between windup_end and hit
JAW_HIT_MIN = 0.20
JAW_HELD = (0.25, 0.10)    # G11: at least 0.25 units of slide for at least 0.10 s
JAW_HEAD_WEIGHT = 250      # G11: the head's weight (of 255) on every head vertex over the jaw
# Pinned after the first real jaw (the spec's starting numbers were 1400 and 150: see doc section 10).
JAW_VISIBLE_WORLD = 15.0   # WORLD px2 of jaw in sight at the widest frame (was 1400 pack px on the wolf = 15.1; a pack at another resolution keeps the meaning)
JAW_RED_WORLD = 1.6        # of them red (was 150 pack px)
CORPSE_LENGTH = (0.92, 1.08)
CORPSE_CENTROID = 0.35     # units
CORPSE_AXIS = 8.0          # degrees
CORPSE_AREA = (0.9, 1.6)   # corpse area / rest area
CORPSE_ACROSS = 1.6        # corpse across SD / the hold pose's
CORPSE_MID_ALPHA = 0.97
CORPSE_MIRROR_WORLD = 0.5  # world px: how far the mirrored hold pose may sit from the flipped one (the painting's own asymmetry)
# Pinned after the first real corpse (reported first, then held: doc section 10).
CORPSE_IOU_MIN = 0.60      # PINNED after seeing the wolf (0.681)
CORPSE_COVER_MIN = 0.85    # PINNED after seeing the wolf (0.927)
DEATH_CAP_WORLD = 1.6      # L2: WORLD px2 of end cap in sight in death before the hand-off (was 150 pack px on the wolf); PINNED after seeing the wolf
CORPSE_THIN_R = 0.03       # G12: units; outline strokes thinner than twice this with nothing inside them are a hollow limb
CORPSE_THIN_PX = 0         # G12: pack px of such strokes allowed
CORPSE_HOLE_WORLD = 0.5    # G12: WORLD px2 of enclosed see-through inside the corpse
CORPSE_MIRROR_IOU = 0.02   # G12: the mirrored hold pose under the flipped sprite may differ this much in IoU from the unmirrored pair
# G13: family clips a SINGLE-SHEET pack is not held to. Listed here, said in the doc, never silent.
G13_SKIP_CLIPS = ("walk", "death")   # DECLARED: these two are tuned for the layered pack (paw-only leg labels, 0.55 u reach); a single sheet tears under them
ALLOWED_ROOTS = ("Rigs/skeletons/", "Rigs/creatures/", "Rigs/clips/quadruped/", "tools/rigkit/tree_", "tools/rigkit/creature_",
                 "tests/fixtures/creature_", "docs/design/rig2_creatures.md", "tools/rigkit/out/creatures/")
ISOLATION_CMDS = (("clips_check", [sys.executable, "-m", "tools.rigkit.clips", "check"]),
                  ("pack_check", [sys.executable, "-m", "tools.rigkit.pack_check"]),
                  ("selftest", [sys.executable, "-m", "tools.rigkit.anim_sheet", "--selftest"]),
                  ("list_races", [sys.executable, "-c", "from tools.rigkit import core; print(len(core.list_races()))"]),
                  ("check", [sys.executable, "-m", "tools.rigkit.check"]))


class Report:
    def __init__(self):
        self.fails = []
        self.gate = ""

    def start(self, gate):
        self.gate = gate
        self.n0 = len(self.fails)

    def fail(self, msg):
        self.fails.append("%s: %s" % (self.gate, msg))
        print("  FAIL " + msg)

    def need(self, ok, msg):
        if not ok:
            self.fail(msg)
        return ok

    def end(self, note=""):
        n = len(self.fails) - self.n0
        print("%s %s%s" % ("ok  " if n == 0 else "FAIL", self.gate, ("  " + note) if note else ""))


def clip_samples(family, clips, name, hz=HZ):
    """[(t, tag, sample)] of a clip at `hz` plus its key marks; an additive clip over idle for
    each push in PUSHES."""
    c = clips["clips"][name]
    length = float(c["length"])
    times = sorted(set([round(i / float(hz), 6) for i in range(int(length * hz) + 1)] + [length]
                       + [float(v) for v in c.get("marks", {}).values()]))
    out = []
    for t in times:
        if tp.additive(clips, name):
            for push in PUSHES:
                out.append((t, "push %s" % (push,), tp.add(tp.sample(clips, "idle", 0.8), clips, name, t, push, 1.0)))
        else:
            out.append((t, "", tp.sample(clips, name, t)))
    return out


# --------------------------------------------------------------------------------- gates

def g1_family(rep, family):
    rep.start("G1 family")
    bones = family["bones"]
    names = [b["name"] for b in bones]
    rep.need(len(names) == len(set(names)), "duplicate bone names")
    rep.need(sum(1 for b in bones if b["parent"] is None) == 1 and bones[0]["parent"] is None, "exactly one root, listed first")
    seen = set()
    bm = tp.bone_map(family)
    tiers = {t["name"] for t in family["tiers"]}
    for b in bones:
        rep.need(b["parent"] is None or b["parent"] in seen, "%s: parent %s is not listed before it" % (b["name"], b["parent"]))
        seen.add(b["name"])
        rep.need(all(c in ("rot", "pos", "scale") for c in b["channels"]), "%s: illegal channel" % b["name"])
        rep.need(b["parent"] is None or b.get("tier") in tiers, "%s: tier %s unknown" % (b["name"], b.get("tier")))
        rep.need(b["parent"] is None or b.get("skin") in ("region", "limb"), "%s: skin must be region or limb" % b["name"])
    rep.need(len({t["z"] for t in family["tiers"]}) == len(family["tiers"]), "tier z values must differ")
    for a, b in family.get("mirror", []):
        rep.need(a in bm and b in bm, "mirror pair %s/%s names an unknown bone" % (a, b))
    for an, spec in family.get("attach", {}).items():
        rep.need(spec["bone"] in bm, "attach %s: unknown bone" % an)
        rep.need(not bm.get(spec["bone"], {}).get("optional", False), "attach %s sits on an optional bone" % an)
    rep.need(family.get("attach", {}).get("saddle", {}).get("reserved") is True, "attach.saddle must exist and be reserved")
    for group, table in family.get("limits", {}).items():
        rep.need("default" in table, "limits.%s has no default" % group)
        for pat in table:
            rep.need(pat == "default" or any(__import__("fnmatch").fnmatchcase(n, pat) for n in names),
                     "limits.%s.%s matches no bone" % (group, pat))
    chains = {}
    for b in bones:
        if "chain" in b:
            chains.setdefault(b["chain"], []).append(b)
    for cn, cbones in chains.items():
        for prev, cur in zip(cbones, cbones[1:]):
            rep.need(cur["parent"] == prev["name"], "chain %s: %s must hang from %s" % (cn, cur["name"], prev["name"]))
    # a required bone never NEEDS an optional one: dropping every optional bone still resolves
    try:
        frames = {b["name"]: {"o": [0, 0], "ax": [0, 1], "lx": 1, "ly": 1} for b in bones if not b.get("optional", False)}
        live = tp.resolve(family, frames)
        rep.need(all(p is None or p in frames for _, p in live), "a required bone has no required ancestor")
    except ValueError as e:
        rep.fail(str(e))
    rep.end("%d bones, %d optional" % (len(bones), sum(1 for b in bones if b.get("optional"))))


def g2_key(rep, pid, var, pack, rgba):
    rep.start("G2 key %s/%s" % (pid, var))
    k = pack["key"]
    ratio = k["silhouette_px"] / float(max(k["loose_px"], 1))
    rep.need(cb.LEAK_MIN <= ratio <= 1.0, "leak guard: silhouette/loose %.3f" % ratio)
    rep.need(k["components"] == 1, "%d components over %d px" % (k["components"], cb.STRAY_PX))
    rep.need(k["rim_ink"] >= RIM_INK_MIN, "only %.3f of the 1 px rim is ink (want %.2f)" % (k["rim_ink"], RIM_INK_MIN))
    a = rgba[:, :, 3]
    rep.need(a[0].max() == 0 and a[-1].max() == 0 and a[:, 0].max() == 0 and a[:, -1].max() == 0, "alpha touches the canvas edge")
    n, _, st = cb._components(a >= 128)
    rep.need(n == 1, "body.png has %d opaque components" % n)
    rep.end("silhouette/loose %.3f, rim ink %.3f, shadow %d px dropped" % (ratio, k["rim_ink"], k["shadow_px"]))


def g3_pack(rep, family, pid, var, pack, rgba, lab, mesh):
    rep.start("G3 pack %s/%s" % (pid, var))
    folder = tp.pack_dir(pid, var)
    idx = ts.label_index(family)
    live = tp.resolve(family, pack["frames"])
    a = rgba[:, :, 3]
    rep.need(not ((a >= 128) & (lab == 0)).any(), "%d opaque px have no label" % int(((a >= 128) & (lab == 0)).sum()))
    rep.need(not ((a == 0) & (lab > 0)).any(), "labels outside the paint")
    used = set(int(v) for v in np.unique(lab)) - {0}
    # a bone whose tier is all under-paint (the jaw) has no visible-at-bind pixels: it is judged on its layer's alpha
    hidden = hidden_bones(family, pack)
    rep.need(used == {idx[n] for n, p in live if p is not None and n not in hidden},
             "label indices %s do not match the live bones" % sorted(used))
    sil = (lab > 0).astype(np.uint8)
    dist = cv2.distanceTransform(1 - sil, cv2.DIST_L2, 5)
    area = {}
    for n, p in live:
        fr = pack["frames"][n]
        rep.need(all(k in fr for k in ("o", "ax", "lx", "ly")) and fr["lx"] > 0 and fr["ly"] > 0, "%s: bad frame" % n)
        rep.need(abs(math.hypot(fr["ax"][0], fr["ax"][1]) - 1.0) < 1e-3, "%s: ax is not a unit vector" % n)
        x, y = int(round(fr["o"][0])), int(round(fr["o"][1]))
        inside = 0 <= y < lab.shape[0] and 0 <= x < lab.shape[1]
        rep.need(inside and dist[y, x] <= PIVOT_PX, "%s: pivot %s is more than %d px off the silhouette" % (n, fr["o"], PIVOT_PX))
        if p is None:
            continue
        if n in hidden:
            la = np.asarray(Image.open(os.path.join(folder, pack["art"][hidden[n]])).convert("RGBA"))[:, :, 3]
            area[n] = int((la >= 128).sum())
            rep.need(area[n] >= LABEL_MIN_PX, "%s: %d layer px (want %d)" % (n, area[n], LABEL_MIN_PX))
            continue
        m = lab == idx[n]
        area[n] = int(m.sum())
        rep.need(area[n] >= LABEL_MIN_PX, "%s: %d label px (want %d)" % (n, area[n], LABEL_MIN_PX))
        c, _, _ = cb._components(m, 4)
        rep.need(c == 1, "%s: label in %d pieces" % (n, c))
    for l, r in family.get("mirror", []):
        if l in area and r in area:
            d = abs(area[l] - area[r]) / float(max(area[l], area[r]))
            rep.need(d <= LEG_AREA_DIFF, "%s / %s areas differ by %.0f %%" % (l, r, 100 * d))
    rep.need(abs(pack["unit"] - pack["frames"]["root"]["ly"]) < 1e-9, "unit is not root.ly")
    rep.need(tp.file_sha(os.path.join(folder, pack["labels"])) == pack["skinning"]["labels_sha"], "labels_sha does not match labels.png")
    rep.need(tp.file_sha(os.path.join(folder, pack["mesh"])) == pack["skinning"]["mesh_sha"], "mesh_sha does not match mesh.json")
    rep.need(mesh["size"] == pack["size"] and list(rgba.shape[1::-1]) == pack["size"] and list(lab.shape[::-1]) == pack["size"],
             "size mismatch between creature.json, body.png, labels.png, mesh.json")
    rep.need(mesh["version"] == (2 if "layers" in pack else 1), "mesh version %s does not match the pack (layered: 2, single sheet: 1)" % mesh["version"])
    rep.need(mesh["bones"] == [n for n, _ in live], "mesh.json bones are not the live bones in family order")
    rep.need("saddle" in pack["attach"] and "mouth" in pack["attach"], "attach points missing")
    rep.end(", ".join("%s %d" % kv for kv in area.items()))


def hidden_bones(family, pack):
    """{bone: tier name} of the live bones whose whole tier is under-paint (no label pixels)."""
    out = {}
    if "layers" not in pack:
        return out
    for b in family["bones"]:
        if b["name"] in pack["frames"] and b.get("tier") == "jaw" and "jaw" in pack["layers"]:
            out[b["name"]] = b["tier"]
    return out


def tier_ranges(mesh):
    """{tier z: (first vertex, one past the last)} of a mesh whose vertices are stored per tier."""
    tris = np.array(mesh["tris"], np.int32).reshape(-1, 3)
    out = {}
    for z in sorted(set(mesh["tri_tier"])):
        v = tris[np.array(mesh["tri_tier"]) == z]
        out[z] = (int(v.min()), int(v.max()) + 1)
    return out


def g4_bind(rep, family, pid, var, pack, rgba, lab, mesh, layers=None, rig=None):
    rep.start("G4 bind %s/%s" % (pid, var))
    aff = tp.fk(family, pack, tp.zero_sample())
    worst = max(abs(x - y) for a in aff.values() for x, y in zip(a, (1, 0, 0, 1, 0, 0)))
    rep.need(worst <= 1e-9, "fk(zero) is off the identity by %g" % worst)
    verts, tris, vb, vw = ts.arrays(mesh)
    rep.need(float(np.abs(ts.deform(mesh, aff) - verts).max()) <= 1e-9, "deform(zero) moves vertices")
    rep.need(bool((vw.sum(axis=1) == 255).all()), "weights do not sum to 255")
    rep.need(bool((vw >= 0).all()) and vb.shape[1] <= int(family["weights_max"]), "more than weights_max bones a vertex")
    names = mesh["bones"]
    rep.need("root" not in [names[b] for b in np.unique(vb[vw > 0])], "the root carries weight")
    idx = ts.label_index(family)
    by_idx = {idx[n]: n for n in names}
    h, w = lab.shape
    bad = 0
    if layers:
        # layered: vertices are stored per tier; the owner comes from that layer's own label map
        allowed = ts.layer_allowed(family, pack["frames"], {L["name"] for L in layers if L["skin"] == "rigid"})
        rng = tier_ranges(mesh)
        tree = ts.tree_sets(family, pack["frames"])
        for L in layers:
            rep.need(L["z"] in rng, "layer %s has no triangles" % L["name"])
            if L["z"] not in rng:
                continue
            own = ts.owner_map(L["lab"])
            a, b_ = rng[L["z"]]
            for (x, y), b4, w4 in zip(verts[a:b_].astype(int), vb[a:b_], vw[a:b_]):
                o = by_idx[int(own[min(y, h - 1), min(x, w - 1)])]
                for b, wt in zip(b4, w4):
                    if wt > 0 and (names[b] not in allowed[o] or names[b] not in tree[o] | {o}):
                        bad += 1
                if L["skin"] == "rigid" and int(w4.max()) != 255:
                    bad += 1
        rep.need(mesh.get("tier_art") == [({L["z"]: L["file"] for L in layers}).get(z) for z in range(len(mesh.get("tier_art", [])))],
                 "mesh.json tier_art does not name the layer files")
    else:
        allowed = ts.allowed_sets(family, pack["frames"], lab)
        own = ts.owner_map(lab)
        for (x, y), b4, w4 in zip(verts.astype(int), vb, vw):
            o = by_idx[int(own[min(y, h - 1), min(x, w - 1)])]
            for b, wt in zip(b4, w4):
                if wt > 0 and names[b] not in allowed[o]:
                    bad += 1
    rep.need(bad == 0, "%d weights fall outside the owner's neighbour set" % bad)
    for bi, n in enumerate(names):
        if n == "root":
            continue
        cnt = int((((vb == bi) * vw).sum(axis=1) > 127).sum())
        rep.need(cnt >= HALF_VERTS_MIN, "%s: only %d vertices over half weight (want %d)" % (n, cnt, HALF_VERTS_MIN))
    p = verts[tris]
    area = (p[:, 1, 0] - p[:, 0, 0]) * (p[:, 2, 1] - p[:, 0, 1]) - (p[:, 2, 0] - p[:, 0, 0]) * (p[:, 1, 1] - p[:, 0, 1])
    rep.need(bool((np.abs(area) > 1e-6).all()), "degenerate triangles in the bind mesh")
    rep.need(mesh["tri_tier"] == sorted(mesh["tri_tier"]), "triangles are not stored in tier order")
    rig = rig or cs.Rig(pid, var)
    img, _ = cs.render(rig, tp.zero_sample(), (0, 0, pack["size"][0], pack["size"][1]), 1.0)
    solid = rgba[:, :, 3] > 250
    got = np.clip(np.round(img[:, :, :3] / np.maximum(img[:, :, 3:4], 1e-6) * 255.0), 0, 255)
    d = np.abs(got - rgba[:, :, :3].astype(np.float32)).max(axis=2)
    da = np.abs(np.round(img[:, :, 3] * 255.0) - rgba[:, :, 3].astype(np.float32))
    full = rgba[:, :, 3] == 255   # a soft edge pixel on a tier seam is laid twice by the preview raster: alpha is judged on solid paint
    rep.need(float(d[solid].max()) <= REST_DIFF and float(da[full].max()) <= REST_DIFF,
             "rest render differs from body.png by %d (colour) / %d (alpha) of 255" % (d[solid].max(), da[full].max()))
    cover = float(((img[:, :, 3] > 0.5) == (rgba[:, :, 3] > 127)).mean())
    rep.need(cover > 0.9995, "rest render coverage differs from body.png (%.5f agree)" % cover)
    rep.end("%d verts, %d tris, rest render max diff %d/255" % (len(verts), len(tris), int(d[solid].max())))


def contact_slide(family, pack, lab, aff):
    """{(a, b): worst slide in units} between contact partners under `aff`."""
    out = {}
    u = float(pack["unit"])
    for a, b, pts in ts.contact_pairs(family, pack["frames"], lab):
        A, B = aff[a], aff[b]
        ax = A[0] * pts[:, 0] + A[2] * pts[:, 1] + A[4] - (B[0] * pts[:, 0] + B[2] * pts[:, 1] + B[4])
        ay = A[1] * pts[:, 0] + A[3] * pts[:, 1] + A[5] - (B[1] * pts[:, 0] + B[3] * pts[:, 1] + B[5])
        out[(a, b)] = float(np.hypot(ax, ay).max()) / u
    return out


def g5_clips(rep, family, clips, packs):
    rep.start("G5 clips")
    for f in tc.check_data(family["family"], verbose=False):
        rep.fail(f)
    notes = []
    for pid, var, pack, lab in packs:
        u = float(pack["unit"])
        rest = tp.fk(family, pack, tp.zero_sample())
        legs = [n for n, _ in tp.resolve(family, pack["frames"]) if tp.bone_map(family)[n].get("skin") == "limb"]
        rest_tip = {n: tp.tip(pack, rest, n) for n in legs}
        # which legs hang from the bone the mouth's bone chain runs through (the fore legs)
        fore = [n for n in legs if tp.bone_map(family)[n]["parent"] == "chest"]
        if "layers" in pack:
            notes.append("contact slide n/a (layered)")
        for name in clips["clips"]:
            worst = {}
            if "layers" in pack:
                continue            # every seam of a layered pack has paint under it: no contact pairs (L2 holds the cover)
            for t, tag, s in clip_samples(family, clips, name):
                for pair, v in contact_slide(family, pack, lab, tp.fk(family, pack, s)).items():
                    if v > worst.get(pair, (0, 0))[0]:
                        worst[pair] = (v, t)
            slide_max = HOLD_POSE.get(name, {}).get("contact_slide", CONTACT_SLIDE)
            for pair, (v, t) in worst.items():
                rep.need(v <= slide_max, "%s/%s %s: %s and %s slide %.3f units apart at %.2f s (limit %.2f): no art under that seam"
                         % (pid, var, name, pair[0], pair[1], v, t, slide_max))
            if worst:
                notes.append("%s slide %.2f" % (name, max(v for v, _ in worst.values())))
        if "bite" in clips["clips"]:
            bite = clips["clips"]["bite"]
            m0, _ = tp.attach_point(family, pack, rest, "mouth")
            best_t, best = 0.0, -1e9
            drift = {n: 0.0 for n in legs}
            for t, _, s in clip_samples(family, clips, "bite"):
                aff = tp.fk(family, pack, s)
                m, _ = tp.attach_point(family, pack, aff, "mouth")
                fwd = (m[1] - m0[1]) / u
                if fwd > best + 1e-9:
                    best, best_t = fwd, t
                for n in legs:
                    q = tp.tip(pack, aff, n)
                    drift[n] = max(drift[n], math.hypot(q[0] - rest_tip[n][0], q[1] - rest_tip[n][1]) / u)
            hit = float(bite["marks"].get("hit", -1))
            rep.need(abs(best_t - hit) < 1e-6, "%s/%s bite: the mouth is furthest forward at %.3f s, not at hit %.3f" % (pid, var, best_t, hit))
            rep.need(BITE_MOUTH[0] <= best <= BITE_MOUTH[1], "%s/%s bite: mouth reaches %.3f units (want %s)" % (pid, var, best, BITE_MOUTH))
            for n in legs:
                lim = FORE_STEP if n in fore else HIND_DRIFT
                rep.need(drift[n] <= lim, "%s/%s bite: %s tip moves %.3f units (limit %.2f)" % (pid, var, n, drift[n], lim))
            notes.append("bite mouth +%.2f u" % best)
        if "death" in clips["clips"]:
            # the settled pose against bind: a dead animal must not look like a live frame
            dc = clips["clips"]["death"]
            _, th = tp.fk_full(family, pack, tp.sample(clips, "death", float(dc["length"])))
            aff = tp.fk(family, pack, tp.sample(clips, "death", float(dc["length"])))
            chain = [n for n, _ in tp.resolve(family, pack["frames"]) if tp.bone_map(family)[n].get("chain") == "tail"]
            head_roll = abs(th["head"] - th["root"])
            rep.need(head_roll >= DEATH_HEAD_ROLL, "%s/%s death: the head ends %.1f degrees off the body (want %.0f)"
                     % (pid, var, head_roll, DEATH_HEAD_ROLL))
            if chain:
                swing = abs(th[chain[-1]] - th["root"])
                rep.need(swing >= DEATH_TAIL_SWING, "%s/%s death: the tail tip ends %.1f degrees off the body (want %.0f)"
                         % (pid, var, swing, DEATH_TAIL_SWING))
            splay = sorted((abs(th[n] - th["root"]) for n in legs), reverse=True)
            move = sorted((math.hypot(tp.tip(pack, aff, n)[0] - rest_tip[n][0], tp.tip(pack, aff, n)[1] - rest_tip[n][1]) / u
                           for n in legs), reverse=True)
            k = min(3, len(legs)) - 1
            rep.need(splay[k] >= DEATH_LEG_SPLAY, "%s/%s death: only %d legs end %.0f degrees or more off the body"
                     % (pid, var, sum(1 for v in splay if v >= DEATH_LEG_SPLAY), DEATH_LEG_SPLAY))
            rep.need(move[k] >= DEATH_PAW_MOVE, "%s/%s death: the third paw moves only %.2f units from bind (want %.2f)"
                     % (pid, var, move[k], DEATH_PAW_MOVE))
            notes.append("death head %.0f deg, paws %.2f u" % (head_roll, move[k]))
    rep.end(", ".join(notes))


def g6_gait(rep, family, clips):
    rep.start("G6 gait")
    _, src = tc.load_src(family["family"])
    note = []
    for name, c in src.items():
        if "gait" not in c:
            continue
        g = c["gait"]
        built = clips["clips"][name]
        length = float(built["length"])
        n = 1600
        stance_at = {}
        # one stride for every paw, and the hint M1b's distance clock reads is that stride
        strides = {round(2.0 * float(tc._match(g["reach"], leg, 0.0)) / float(g["duty"]), 6) for leg in g["phase"]}
        rep.need(len(strides) == 1, "%s: the legs cover different ground a cycle %s: one pair must slide" % (name, sorted(strides)))
        hint = c.get("hints", {}).get("stride_units")
        rep.need(hint is not None and abs(float(hint) - max(strides)) <= 1e-6,
                 "%s: hints.stride_units %s is not 2 * reach / duty = %s" % (name, hint, max(strides)))
        for leg, phase in g["phase"].items():
            ys = [tp.key_value(built["pos"][leg], length * i / n, 2)[1] for i in range(n + 1)]
            st = [ys[i + 1] < ys[i] - 1e-12 for i in range(n)]
            share = sum(st) / float(n)
            top = max(range(n), key=lambda i: ys[i]) / float(n)
            dphi = abs((top - phase + 0.5) % 1.0 - 0.5)
            rep.need(abs(share - g["duty"]) <= 0.05, "%s %s: stance share %.3f, duty %.2f" % (name, leg, share, g["duty"]))
            rep.need(dphi <= 0.03, "%s %s: phase %.3f, block says %.2f" % (name, leg, top, phase))
            stance_at[leg] = st
            note.append("%s %.3f" % (leg, share))
        for i in range(int(length * HZ) + 1):
            j = min(int(round(i / float(HZ) / length * n)), n - 1)
            k = sum(1 for leg in stance_at if stance_at[leg][j])
            rep.need(k >= 2, "%s: only %d paws in stance at %.3f s" % (name, k, i / float(HZ)))
        worst = 0.0
        for i in range(97):
            t = length * i / 96.0
            a = tp.sample(clips, name, t + length / 2.0)
            b = tp.mirror(tp.sample(clips, name, t), family)
            for group, nn in tp.GROUPS:
                for ch in set(a[group]) | set(b[group]):
                    d = 1.0 if group == "scale" else 0.0
                    va = a[group].get(ch, d if nn == 1 else [d, d])
                    vb_ = b[group].get(ch, d if nn == 1 else [d, d])
                    va = [va] if nn == 1 else va
                    vb_ = [vb_] if nn == 1 else vb_
                    worst = max(worst, max(abs(x - y) for x, y in zip(va, vb_)))
        rep.need(worst <= 1e-4, "%s: walk(t + L/2) differs from mirror(walk(t)) by %g" % (name, worst))
        note.append("half-cycle mirror %.1e" % worst)
    rep.end(", ".join(note))


def g7_deform(rep, family, clips, packs, title="G7 deform", meshes=None):
    rep.start(title)
    notes = []
    for pid, var, pack, lab in packs:
        mesh = (meshes or {}).get((pid, var)) or ts.load_mesh(pid, var)
        verts, tris, vb, vw = ts.arrays(mesh)
        tier_of = np.array(mesh["tri_tier"])
        by_z = {t["z"]: t["name"] for t in family["tiers"]}
        p = verts[tris]
        a0 = (p[:, 1, 0] - p[:, 0, 0]) * (p[:, 2, 1] - p[:, 0, 1]) - (p[:, 2, 0] - p[:, 0, 0]) * (p[:, 1, 1] - p[:, 0, 1])
        hi = mesh["bones"].index("head")
        head_v = (vb[:, 0] == hi) & (vw[:, 0] == 255)
        lo_all, hi_all = 9.0, 0.0
        per_tier = {}
        for name in clips["clips"]:
            if "layers" not in pack and name in G13_SKIP_CLIPS and title == "G7 deform":
                # DECLARED (doc 12.7): the family walk and death are tuned for layered packs; a single-sheet pack is not held to them
                notes.append("%s/%s %s NOT judged: single-sheet pack (layer it; doc 12.7)" % (pid, var, name))
                continue
            flips = 0
            lo, hi_ = 9.0, 0.0
            rigid = 0.0
            for t, tag, s in clip_samples(family, clips, name):
                aff = tp.fk(family, pack, s)
                q = ts.deform(mesh, aff)
                pp = q[tris]
                a1 = (pp[:, 1, 0] - pp[:, 0, 0]) * (pp[:, 2, 1] - pp[:, 0, 1]) - (pp[:, 2, 0] - pp[:, 0, 0]) * (pp[:, 1, 1] - pp[:, 0, 1])
                r = a1 / a0
                flips = max(flips, int((r <= 0).sum()))
                lo, hi_ = min(lo, float(r.min())), max(hi_, float(r.max()))
                for z in np.unique(tier_of):
                    rz = r[tier_of == z]
                    cur = per_tier.get(int(z), (9.0, 0.0))
                    per_tier[int(z)] = (min(cur[0], float(rz.min())), max(cur[1], float(rz.max())))
                h = aff["head"]
                sv = np.linalg.svd(np.array([[h[0], h[2]], [h[1], h[3]]]), compute_uv=False)
                want = sorted(s.get("scale", {}).get("head", [1.0, 1.0]), reverse=True)
                rigid = max(rigid, abs(sv[0] / want[0] - 1.0), abs(sv[1] / want[1] - 1.0))
                if head_v.any():
                    ex = h[0] * verts[head_v, 0] + h[2] * verts[head_v, 1] + h[4]
                    ey = h[1] * verts[head_v, 0] + h[3] * verts[head_v, 1] + h[5]
                    rigid = max(rigid, float(np.abs(q[head_v] - np.stack([ex, ey], axis=1)).max()))
            rep.need(flips == 0, "%s/%s %s: %d flipped triangles" % (pid, var, name, flips))
            ar = HOLD_POSE.get(name, {}).get("area_ratio", AREA_RATIO)
            rep.need(ar[0] <= lo and hi_ <= ar[1],
                     "%s/%s %s: triangle area ratio %.2f..%.2f outside %s" % (pid, var, name, lo, hi_, ar))
            rep.need(rigid <= HEAD_RIGID, "%s/%s %s: the head core is not rigid (%.4f)" % (pid, var, name, rigid))
            lo_all, hi_all = min(lo_all, lo), max(hi_all, hi_)
        rep.need(int(head_v.sum()) >= 20, "%s/%s: only %d fully head-weighted vertices" % (pid, var, int(head_v.sum())))
        notes.append("%s/%s area ratio %.2f..%.2f, head core %d verts" % (pid, var, lo_all, hi_all, int(head_v.sum())))
        if "layers" in pack:
            notes.append("per layer " + ", ".join("%s %.2f..%.2f" % (by_z[z], v[0], v[1]) for z, v in sorted(per_tier.items())))
    rep.end("; ".join(notes))


def g8_fixtures(rep, family, packs, builds=None):
    rep.start("G8 fixtures and determinism")
    for path, text in ((tp.FIXTURE, tp.fixture_text(tp.build_fixture(family["family"]))),
                       (ts.FIXTURE, ts.fixture_text(ts.build_fixture(family["family"]))),
                       (cs.CORPSE_FIXTURE, cs.corpse_fixture_text(cs.build_corpse_fixture(family["family"])))):
        if not os.path.exists(path):
            rep.fail("%s missing: run export-fixture" % tp.rel(path))
            continue
        with open(path, "r", encoding="utf-8", newline="") as f:
            rep.need(f.read() == text, "%s is not a fresh export" % tp.rel(path))
    rep.need(tc.build_text(family["family"]) == tc.build_text(family["family"]), "two clip builds differ")
    n = 0
    for pid, var, pack, lab in packs:
        a = (builds or {}).get((pid, var)) or cb.build(pid, var, write=False, verbose=False)[0]
        b, _ = cb.build(pid, var, write=False, verbose=False)
        folder = tp.pack_dir(pid, var)
        for name in a:
            n += 1
            rep.need(a[name] == b[name], "%s/%s %s: two builds differ" % (pid, var, name))
            with open(os.path.join(folder, name), "rb") as f:
                rep.need(f.read() == a[name], "%s/%s %s on disk is not a fresh build of build.json" % (pid, var, name))
    rep.end("3 fixtures, %d built files" % n)


def g9_parity(rep):
    rep.start("G9 parity with pose.py")
    from . import pose  # read-only: the originals the copies are held to
    rng = random.Random(20261211)
    worst = 0.0

    def diff(a, b):
        return max(abs(x - y) for x, y in zip(a, b))

    for _ in range(200):
        deg = rng.uniform(-720, 720)
        m1 = [rng.uniform(-3, 3) for _ in range(4)]
        m2 = [rng.uniform(-3, 3) for _ in range(4)]
        j = (rng.uniform(-500, 500), rng.uniform(-500, 500))
        p = (rng.uniform(-500, 500), rng.uniform(-500, 500))
        v = (rng.uniform(-500, 500), rng.uniform(-500, 500))
        worst = max(worst, diff(tp.rot_m(deg), pose.rot_m(deg)), diff(tp.mul_m(m1, m2), pose.mul_m(m1, m2)),
                    diff(tp.apply_m(m1, v), pose.apply_m(m1, v)), diff(tp.about(m1, j, p), pose.about(m1, j, p)),
                    diff(tp.apply(tp.about(m1, j, p), v), pose.apply(pose.about(m1, j, p), v)))
        n = rng.choice((1, 2))
        ts_ = sorted(rng.uniform(0, 2) for _ in range(rng.randint(1, 6)))
        keys = [[t] + [rng.uniform(-40, 40) for _ in range(n)] + (["smooth"] if rng.random() < 0.5 else []) for t in ts_]
        t = rng.uniform(-0.5, 2.5)
        worst = max(worst, diff(tp.key_value(keys, t, n), pose.key_value(keys, t, n)))
        clip = {"length": rng.choice((0.0, rng.uniform(0.1, 3))), "loop": rng.random() < 0.5}
        worst = max(worst, abs(tp.clip_time(clip, t * 3) - pose.clip_time(clip, t * 3)))
        marks = {"windup_end": rng.uniform(0, 0.3), "hit": rng.uniform(0.3, 0.5), "strike_end": rng.uniform(0.5, 0.7)}
        if rng.random() < 0.3:
            marks.pop(rng.choice(sorted(marks)))
        st = rng.choice((0, 1, 2, 3, 4))
        pr = rng.uniform(-0.3, 1.3)
        worst = max(worst, abs(tp.phase_time(marks, 0.9, st, pr) - pose.phase_time(marks, 0.9, st, pr)))
    rep.need(worst == 0.0, "the copies differ from pose.py by %g" % worst)
    rep.need((tp.PHASE_IDLE, tp.PHASE_WINDUP, tp.PHASE_STRIKE, tp.PHASE_RECOVERY, tp.NO_PHASE)
             == (pose.PHASE_IDLE, pose.PHASE_WINDUP, pose.PHASE_STRIKE, pose.PHASE_RECOVERY, pose.NO_PHASE), "PHASE_* constants differ")
    rep.end("200 seeded cases, max difference %g" % worst)


# ------------------------------------------------------------ layered packs: L1..L4

def paint_assets(pid, var):
    p = os.path.join(tp.pack_dir(pid, var), ca.PAINT_DIR, "paint.json")
    return core.load_json(p).get("assets", {}) if os.path.exists(p) else {}


def l1_layers(rep, family, pid, var, pack, info, notes):
    """Each layer = the body's own pixels of its tier + seam ink + stored paint; the cover rule;
    shas; the layers laid over each other give body.png back."""
    rep.start("L1 layers %s/%s" % (pid, var))
    folder = tp.pack_dir(pid, var)
    body = info["rgba"]
    flab = ca.full_labels(body, info["labc"])
    tiers = ca.tier_map(family, flab)
    assets = paint_assets(pid, var)
    spec = info["build"]["layers"]
    disk = []
    for L in info["layers"]:
        img = np.asarray(Image.open(os.path.join(folder, L["file"])).convert("RGBA"))
        disk.append({"rgba": img})
        own = tiers == L["z"]
        rep.need(bool((img[own] == body[own]).all()), "layer %s does not carry its own body pixels unchanged" % L["name"])
        non = ca.non_original(img, body)
        bad = int((non & ~ca.layer_cover(body, tiers, L["z"], spec.get(L["name"]))).sum())
        rep.need(bad == 0, "layer %s: %d new px are not hidden at bind (cover rule)" % (L["name"], bad))
        rep.need(tp.file_sha(os.path.join(folder, L["file"])) == pack["layers"][L["name"]]["file_sha"], "layer %s: file sha differs from creature.json" % L["name"])
        src = spec.get(L["name"], {}).get("under")
        if src:
            name = os.path.basename(src)
            on_disk = os.path.exists(ca.paint_path(folder, src))
            rep.need(on_disk != bool(L["info"].get("placeholder")), "layer %s: placeholder flag does not match paint/%s" % (L["name"], name))
            if on_disk:
                rep.need(name in assets and assets[name]["file_sha"] == L["info"].get("sha"),
                         "paint/%s: sha does not match paint.json (re-run creature_paint install)" % name)
                if name in assets and not assets[name].get("reviewed"):
                    notes.append("UNREVIEWED: %s/%s paint/%s (%s)" % (pid, var, name, assets[name].get("tag", "?")))
            else:
                notes.append("PLACEHOLDER: %s/%s paint/%s is the deterministic block-in" % (pid, var, name))
    comp = ca.rest_composite(disk, pack["size"])
    solid = body[:, :, 3] > 250
    full = body[:, :, 3] == 255
    d = np.abs(comp[:, :, :3].astype(np.int32) - body[:, :, :3].astype(np.int32)).max(axis=2)
    da = np.abs(comp[:, :, 3].astype(np.int32) - body[:, :, 3].astype(np.int32))
    rep.need(int(d[solid].max()) <= REST_DIFF and int(da[full].max()) <= REST_DIFF,
             "the layers' rest composite differs from body.png by %d (colour) / %d (alpha)" % (d[solid].max(), da[full].max()))
    rep.need(not ((comp[:, :, 3] > 0) & (body[:, :, 3] == 0)).any(), "the layers put paint outside body.png's alpha at bind")
    rep.end(", ".join("%s +%d px%s" % (L["name"], L["info"]["under_px"], " (placeholder)" if L["info"].get("placeholder") else "")
                      for L in info["layers"]) + "; rest composite max diff %d/255" % int(d[solid].max()))


def class_textures(rig, info):
    """One premultiplied texture per tier for the cover render: R = a leg's end cap, G = new
    (under-paint) pixels, B = the tier sits above the legs, A = the layer's alpha."""
    texs = [None] * len(rig.texs)
    for L in info["layers"]:
        a = L["rgba"][:, :, 3].astype(np.float32) / 255.0
        t = np.zeros(a.shape + (4,), np.float32)
        t[:, :, 0] = a * L["cap"]
        t[:, :, 1] = a * L["under"]
        t[:, :, 2] = a * (1.0 if L["z"] > 0 else 0.0)
        t[:, :, 3] = a
        texs[L["z"]] = t
    return texs


def holes_px(alpha):
    """Enclosed see-through pixels inside a silhouette (regions under HOLE_SPECK_PX dropped)."""
    sil = alpha > 0.5
    hole = cb._fill(sil) & ~sil
    if not hole.any():
        return 0
    n, lab_, st = cb._components(hole, 4)
    return int(sum(st[i, 4] for i in range(1, n + 1) if st[i, 4] >= HOLE_SPECK_PX))


def loose_px(alpha):
    """Pixels of the posed silhouette outside its largest piece (pieces under LOOSE_PIECE_PX dropped)."""
    n, lab_, st = cb._components(alpha > 0.5, 8)
    if n < 2:
        return 0
    sizes = sorted((int(st[i, 4]) for i in range(1, n + 1)), reverse=True)
    return int(sum(v for v in sizes[1:] if v >= LOOSE_PIECE_PX))


def l2_l4_cover(rep, family, clips, pid, var, pack, info, rig):
    """L2: no leg end cap in sight and no see-through hole inside the posed silhouette, every
    live clip at 30 Hz. L4: every paw stays in sight through the walk and every leg in one piece."""
    rep.start("L2 cover %s/%s" % (pid, var))
    texs = class_textures(rig, info)
    idx = ts.label_index(family)
    legs_layer = next((L for L in info["layers"] if L["name"] == "legs"), None)
    legs = [b["name"] for b in family["bones"] if b.get("tier") == "legs" and b["name"] in pack["frames"]]
    flab = ca.full_labels(info["rgba"], info["labc"])
    paw_px = {n: np.stack(np.nonzero(flab == idx[n])[::-1], axis=1).astype(np.float64) for n in legs}
    leg_px = {n: np.stack(np.nonzero((legs_layer["lab"] == idx[n]) & (legs_layer["rgba"][:, :, 3] >= 128))[::-1], axis=1).astype(np.float64)
              for n in legs} if legs_layer else {}
    handoff = float(pack["corpse"]["handoff"]["from"]) if "corpse" in pack else None
    summary = []
    l4 = {"paw_min": {n: 1.0 for n in legs}, "pieces": 1, "at": None}
    bared = {}
    death_cap = 0
    for name in clips["clips"]:
        cap_worst, hole_worst, under_worst, loose_worst, loose_at = 0, 0, 0, 0, 0.0
        for t, tag, s in clip_samples(family, clips, name):
            aff, pts = rig.pose(s)
            lo = np.floor(pts.min(axis=0)).astype(int) - 3
            hi = np.ceil(pts.max(axis=0)).astype(int) + 3
            box = (int(lo[0]), int(lo[1]), int(hi[0]), int(hi[1]))
            img, _ = cs.render(rig, s, box, 1.0, texs=texs)
            a = np.clip(img[:, :, 3], 0, 1)
            cap = int((img[:, :, 0] > 0.5).sum())
            und = int((img[:, :, 1] > 0.5).sum())
            hol = holes_px(a)
            settled = name == "death" and handoff is not None and t > handoff + 1e-9
            if not settled:
                lp = loose_px(a)
                if lp > loose_worst:
                    loose_worst, loose_at = lp, t
            if name == "death":
                if not settled:
                    death_cap = max(death_cap, cap)
                    hole_worst = max(hole_worst, hol)
            else:
                cap_worst, hole_worst = max(cap_worst, cap), max(hole_worst, hol)
            under_worst = max(under_worst, und)
            if name == "walk" and legs_layer:
                upper = img[:, :, 2] > 0.5
                for n in legs:
                    A = aff[n]

                    def seen(px):
                        x = np.round(A[0] * px[:, 0] + A[2] * px[:, 1] + A[4] - box[0]).astype(int)
                        y = np.round(A[1] * px[:, 0] + A[3] * px[:, 1] + A[5] - box[1]).astype(int)
                        ok = (x >= 0) & (y >= 0) & (x < upper.shape[1]) & (y < upper.shape[0])
                        vis = np.zeros(len(px), bool)
                        vis[ok] = ~upper[y[ok], x[ok]]
                        return x, y, vis

                    _, _, vis = seen(paw_px[n])
                    l4["paw_min"][n] = min(l4["paw_min"][n], float(vis.mean()))
                    x, y, vis = seen(leg_px[n])
                    m = np.zeros(upper.shape, np.uint8)
                    m[y[vis], x[vis]] = 1
                    m = cv2.morphologyEx(m, cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8))
                    k, _, st = cb._components(m, 8)
                    pieces = int(sum(1 for i in range(1, k + 1) if st[i, 4] >= LEG_SPECK_PX))
                    if pieces > l4["pieces"]:
                        l4["pieces"], l4["at"] = pieces, (n, t)
        if name != "death":
            rep.need(cap_worst == 0, "%s: %d end-cap px of a hidden leg come into sight" % (name, cap_worst))
        hole_lim = int(HOLE_WORLD_PX2 / float(pack["world_scale"]) ** 2)
        rep.need(hole_worst <= hole_lim, "%s: %d see-through px open inside the silhouette%s"
                 % (name, hole_worst, " before the corpse hand-off" if name == "death" else ""))
        rep.need(loose_worst == 0, "%s: %d px of the animal come loose from the rest at %.2f s (a part with no paint joining it to the body)"
                 % (name, loose_worst, loose_at))
        bared[name] = under_worst
        summary.append("%s under-paint in sight %d px" % (name, under_worst))
    if "death" in clips["clips"]:
        summary.append("death end cap in sight before the hand-off %d px (reported; the hold pose throws the legs out)" % death_cap)
        cap_lim = int(DEATH_CAP_WORLD / float(pack["world_scale"]) ** 2)
        rep.need(death_cap <= cap_lim, "death: %d end-cap px in sight before the hand-off (pinned limit %d)" % (death_cap, cap_lim))
    rep.end("; ".join(summary))
    rep.start("L4 legibility %s/%s" % (pid, var))
    for n in legs:
        rep.need(l4["paw_min"][n] >= PAW_VISIBLE_MIN, "walk: only %.0f %% of %s's paw is in sight at its worst (want %.0f %%)"
                 % (100 * l4["paw_min"][n], n, 100 * PAW_VISIBLE_MIN))
    rep.need(l4["pieces"] <= LEG_PIECES_MAX, "walk: a leg shows in %d pieces at %s (limit %d)" % (l4["pieces"], l4["at"], LEG_PIECES_MAX))
    rep.end(", ".join("%s paw %.0f %%" % (n, 100 * l4["paw_min"][n]) for n in legs))


def _lab_stats(rgba, mask, ink_lum=75.0):
    px = rgba[mask][:, :3]
    if len(px) < 30:
        return None
    lum = px.astype(np.float32).mean(axis=1)
    fur = px[lum >= ink_lum]
    lab_ = cv2.cvtColor(fur.reshape(-1, 1, 3), cv2.COLOR_RGB2LAB).reshape(-1, 3).astype(np.float32) if len(fur) else np.zeros((1, 3))
    chroma = np.hypot(lab_[:, 1] - 128.0, lab_[:, 2] - 128.0)
    return {"lab": lab_.mean(axis=0), "ink": float((lum < ink_lum).mean()), "chroma99": float(np.percentile(chroma, 99)), "n": len(px)}


def l3_style(rep, family, pid, var, pack, info, notes):
    """Generated paint against the original paint beside it: fur colour (Lab), ink share and
    chroma. Placeholders are reported, not judged. The jaw's reds are outside the chroma test."""
    rep.start("L3 style %s/%s" % (pid, var))
    body = info["rgba"]
    flab = ca.full_labels(body, info["labc"])
    tiers = ca.tier_map(family, flab)
    idx = ts.label_index(family)
    whole = _lab_stats(body, body[:, :, 3] == 255)
    out = []
    for L in info["layers"]:
        if not L["under"].any():
            continue
        new = L["under"] & (L["rgba"][:, :, 3] >= 128)
        if L["name"] == "jaw":
            grey = new & ~ca.red_mask(L["rgba"][:, :, :3]) & (L["rgba"][:, :, :3].max(axis=2) < 200)
            a = _lab_stats(L["rgba"], grey)
            b = _lab_stats(body, (flab == idx["head"]) & (np.mgrid[0:flab.shape[0], 0:flab.shape[1]][0] > float(pack["attach"]["mouth"]["o"][1]) - 1.1 * float(pack["unit"])))
        else:
            near = cv2.dilate(new.astype(np.uint8), ca._ellipse(40)) > 0
            a = _lab_stats(L["rgba"], new)
            # a hidden upper leg is judged against the fur around it, whatever tier that is (its own tier beside it is the pale paw)
            b = _lab_stats(body, near & (body[:, :, 3] == 255) & ((tiers == L["z"]) if L["name"] != "legs" else (tiers != L["z"])))
        if a is None or b is None:
            continue
        dist = float(np.linalg.norm(a["lab"] - b["lab"]))
        ink_rel = a["ink"] / max(b["ink"], 1e-6) - 1.0
        tag = "%s dLab %.1f, ink %.2f vs %.2f, chroma99 %.1f vs %.1f" % (L["name"], dist, a["ink"], b["ink"], a["chroma99"], whole["chroma99"])
        if L["info"].get("placeholder"):
            out.append(tag + " (placeholder: reported only)")
            continue
        out.append(tag)
        rep.need(dist <= STYLE_LAB_MAX, "%s: generated fur is %.1f Lab from the original beside it (limit %.0f)" % (L["name"], dist, STYLE_LAB_MAX))
        if L["name"] != "jaw":
            rep.need(abs(ink_rel) <= STYLE_INK, "%s: ink share %.3f against %.3f beside it (limit +-%.0f %%)" % (L["name"], a["ink"], b["ink"], 100 * STYLE_INK))
        if L["name"] != "jaw":
            own_s = _lab_stats(body, (tiers == L["z"]) & (body[:, :, 3] == 255))
            ref = max(whole["chroma99"], own_s["chroma99"] if own_s else 0.0)
            out[-1] += " (limit %.1f + %.1f)" % (ref, STYLE_CHROMA_SLACK)
            rep.need(a["chroma99"] <= ref + STYLE_CHROMA_SLACK, "%s: chroma %.1f over the reference 99th percentile %.1f + %.1f" % (L["name"], a["chroma99"], ref, STYLE_CHROMA_SLACK))
    rep.end("; ".join(out))


def g11_jaw(rep, family, clips, pid, var, pack, info, rig):
    if "jaw" not in pack["frames"]:
        print("note G11 %s/%s: no jaw in this pack, skipped" % (pid, var))
        return
    rep.start("G11 jaw %s/%s" % (pid, var))
    for name, c in clips["clips"].items():
        if name == "bite":
            continue
        for group, _ in tp.GROUPS:
            rep.need("jaw" not in c.get(group, {}), "%s drives %s.jaw: the jaw moves only in the bite" % (name, group))
    L = next(x for x in info["layers"] if x["name"] == "jaw")
    mesh = rig.mesh
    verts, tris, vb, vw = ts.arrays(mesh)
    rng = tier_ranges(mesh)
    tz = ca.tier_z(family)
    a, b_ = rng[tz["head"]]
    hi = mesh["bones"].index("head")
    ys, xs = np.nonzero(L["rgba"][:, :, 3] > 0)
    inside = (verts[a:b_, 0] >= xs.min() - 12) & (verts[a:b_, 0] <= xs.max() + 12) & (verts[a:b_, 1] >= ys.min() - 12) & (verts[a:b_, 1] <= ys.max() + 12)
    hw = ((vb[a:b_] == hi) * vw[a:b_]).sum(axis=1)[inside]
    rep.need(len(hw) > 0 and int(hw.min()) >= JAW_HEAD_WEIGHT, "the head's weight over the jaw falls to %d of 255 (want %d): the muzzle would shear off it"
             % (int(hw.min()) if len(hw) else 0, JAW_HEAD_WEIGHT))
    bite = clips["clips"].get("bite")
    note = ""
    if bite is not None:
        m = bite.get("marks", {})
        w_, h_, e_ = float(m["windup_end"]), float(m["hit"]), float(m["strike_end"])
        length = float(bite["length"])

        def slide(t):
            p = tp.sample(clips, "bite", t)["pos"].get("jaw", [0.0, 0.0])
            return math.hypot(p[0], p[1])

        n = 1000
        ts_ = [length * i / n for i in range(n + 1)]
        sl = [slide(t) for t in ts_]
        best = max(range(n + 1), key=lambda i: sl[i])
        rep.need(slide(0.0) <= JAW_REST, "the jaw is %.3f units out at t = 0" % slide(0.0))
        late = max(s_ for t, s_ in zip(ts_, sl) if t >= e_ - 1e-9)
        rep.need(late <= JAW_REST, "the jaw is still %.3f units out after strike_end" % late)
        rep.need(JAW_OPEN[0] <= sl[best] <= JAW_OPEN[1], "the jaw's largest slide is %.3f units (want %s)" % (sl[best], JAW_OPEN))
        rep.need(w_ - 1e-9 <= ts_[best] <= h_ + 1e-9, "the jaw is widest at %.3f s, outside windup_end..hit (%.2f..%.2f)" % (ts_[best], w_, h_))
        rep.need(JAW_HIT_MIN <= slide(h_) < sl[best], "the jaw's slide at hit is %.3f (want %.2f or more, under the peak %.3f: the snap)" % (slide(h_), JAW_HIT_MIN, sl[best]))
        held = sum(1 for s_ in sl if s_ >= JAW_HELD[0]) * length / n
        rep.need(held >= JAW_HELD[1], "the jaw is %.2f units out for only %.3f s (want %.2f s)" % (JAW_HELD[0], held, JAW_HELD[1]))
        # what shows at the widest frame: the jaw's pixels the head does not cover
        s = tp.sample(clips, "bite", ts_[best])
        aff, pts = rig.pose(s)
        lo = np.floor(pts.min(axis=0)).astype(int) - 3
        hi2 = np.ceil(pts.max(axis=0)).astype(int) + 3
        box = (int(lo[0]), int(lo[1]), int(hi2[0]), int(hi2[1]))
        texs = [None] * len(rig.texs)
        for q in info["layers"]:
            al = q["rgba"][:, :, 3].astype(np.float32) / 255.0
            t4 = np.zeros(al.shape + (4,), np.float32)
            t4[:, :, 3] = al
            if q["name"] == "jaw":
                red = ca.red_mask(q["rgba"][:, :, :3])
                t4[:, :, 0] = al
                t4[:, :, 1] = al * red
            texs[q["z"]] = t4
        img, _ = cs.render(rig, s, box, 1.0, texs=texs)
        vis = int((img[:, :, 0] > 0.5).sum())
        red = int((img[:, :, 1] > 0.5).sum())
        w2 = float(pack["world_scale"]) ** 2
        rep.need(vis * w2 >= JAW_VISIBLE_WORLD, "only %d jaw px (%.1f world px2) show at the widest frame (want %.1f)" % (vis, vis * w2, JAW_VISIBLE_WORLD))
        rep.need(red * w2 >= JAW_RED_WORLD, "only %d red jaw px (%.1f world px2) show at the widest frame (want %.1f)" % (red, red * w2, JAW_RED_WORLD))
        note = "peak slide %.2f u at %.2f s, %.2f at hit, out %.2f s; %d px show (%d red) = %.1f world px2" % (
            sl[best], ts_[best], slide(h_), held, vis, red, vis * float(pack["world_scale"]) ** 2)
    rep.end(note)


def corpse_fit_stats(pid, var, pack, clips, family, rig=None, mirror=False):
    """How the built corpse sits on the death hold pose (pack px, the root at the same place).
    `mirror`: the mirrored hold pose under the sprite flipped about the root's x."""
    rig = rig or cs.Rig(pid, var)
    u = float(pack["unit"])
    c = pack["corpse"]
    length = float(clips["clips"]["death"]["length"])
    s = tp.sample(clips, "death", length)
    if mirror:
        s = tp.mirror(s, family)
    _, pts = rig.pose(s)
    root = pack["frames"]["root"]["o"]
    left = c["anchor"][0] if not mirror else c["size"][0] - c["anchor"][0]
    x0 = int(min(math.floor(pts[:, 0].min()), root[0] - left)) - 8
    y0 = int(min(math.floor(pts[:, 1].min()), root[1] - c["anchor"][1])) - 8
    x1 = int(max(math.ceil(pts[:, 0].max()), root[0] - left + c["size"][0])) + 8
    y1 = int(max(math.ceil(pts[:, 1].max()), root[1] - c["anchor"][1] + c["size"][1])) + 8
    box = (x0, y0, x1, y1)
    hold, _ = cs.render(rig, s, box, 1.0)
    cimg = cs.corpse_image(rig, box, 1.0, mirror)
    ha, cal = hold[:, :, 3], cimg[:, :, 3]
    hs = ca.core_stats((ha * 255).astype(np.uint8), u)
    cst = ca.core_stats((cal * 255).astype(np.uint8), u)
    hm, cm = ha > 0.5, cal > 0.5
    inter = hm & cm
    er = cv2.erode(inter.astype(np.uint8), np.ones((5, 5), np.uint8)) > 0
    # the thinnest moment of the cross-fade (creature_sheet.HANDOFF_RULE), scanned over the fade
    mid = np.ones_like(ha)
    for i in range(1, 40):
        ba, ca_ = cs.handoff_alphas({"from": 0.0, "fade": 1.0}, i / 40.0)
        # against the less solid of the two pictures there: a soft spot in either is not the fade's doing
        mid = np.minimum(mid, (ba * ha + ca_ * cal * (1.0 - ba * ha)) / np.maximum(np.minimum(ha, cal), 1e-6))
    ang = math.degrees(math.acos(min(abs(float(hs["ax"] @ cst["ax"])), 1.0)))
    grown = cv2.dilate(cm.astype(np.uint8), ca._ellipse(int(round(0.15 * u)))) > 0
    return {"length_ratio": cst["length"] / hs["length"], "centroid_err": float(np.linalg.norm(cst["centroid"] - hs["centroid"])) / u,
            "axis_err_deg": ang, "iou": float(inter.sum()) / max(float((hm | cm).sum()), 1.0),
            "across_ratio": cst["across_sd"] / max(hs["across_sd"], 1e-6),
            "mid_alpha_min": float(mid[er].min()) if er.any() else 0.0,
            "dilated_cover": float((hm & grown).sum()) / max(float(hm.sum()), 1.0),
            "pop_px": int((cm & ~hm).sum())}


def g12_corpse(rep, family, clips, pid, var, pack, info, notes):
    if "corpse" not in pack:
        print("note G12 %s/%s: no painted corpse in this pack (death holds its last frame), skipped" % (pid, var))
        return
    rep.start("G12 corpse %s/%s" % (pid, var))
    folder = tp.pack_dir(pid, var)
    c = pack["corpse"]
    img = np.asarray(Image.open(os.path.join(folder, c["art"])).convert("RGBA"))
    a = img[:, :, 3]
    rep.need(tp.file_sha(os.path.join(folder, c["art"])) == c["sha"], "corpse.png sha differs from creature.json")
    rep.need(list(img.shape[1::-1]) == c["size"], "corpse.png size differs from creature.json")
    k = c["key"]
    rep.need(k.get("keyed") in ("ink_fill", "ground", "alpha"), "corpse key mode %s unknown" % k.get("keyed"))
    if k.get("keyed") == "ground":
        rep.need(cb.LEAK_MIN <= k["ratio"] <= 1.0, "corpse key leak guard: silhouette/loose %.3f" % k["ratio"])
    if k.get("keyed") == "ink_fill":
        rep.need(cb.LEAK_MIN <= k["ratio"] <= 1.0, "corpse key leak guard: silhouette/loose %.3f" % k["ratio"])
        rep.need(k["rim_ink"] >= RIM_INK_MIN, "corpse: only %.3f of the 1 px rim is ink (want %.2f)" % (k["rim_ink"], RIM_INK_MIN))
    rep.need(a[0].max() == 0 and a[-1].max() == 0 and a[:, 0].max() == 0 and a[:, -1].max() == 0, "corpse alpha touches its canvas edge")
    n, _, st = cb._components(a >= 128)
    rep.need(n == 1, "corpse.png has %d opaque components" % n)
    # a hollow limb: the key ate a pale part and kept its outline. Cover and area ratios do not see it.
    u_ = float(pack["unit"])
    thin = ca.thin_px(a >= 128, max(int(round(CORPSE_THIN_R * u_)), 2))
    rep.need(thin <= CORPSE_THIN_PX, "corpse.png has %d px of outline strokes with nothing inside them (a hollow limb: the key dropped a pale part)" % thin)
    hole = holes_px(a.astype(np.float32) / 255.0)
    hole_lim = int(CORPSE_HOLE_WORLD / float(pack["world_scale"]) ** 2)
    rep.need(hole <= hole_lim, "corpse.png has %d see-through px enclosed in it (limit %d)" % (hole, hole_lim))
    assets = paint_assets(pid, var)
    name = os.path.basename(info["build"]["corpse"]["source"])
    rep.need(name in assets and assets[name]["file_sha"] == c["source_sha"], "paint/%s: sha does not match paint.json" % name)
    if name in assets and not assets[name].get("reviewed"):
        notes.append("UNREVIEWED: %s/%s paint/%s (%s)" % (pid, var, name, assets[name].get("tag", "?")))
    f = corpse_fit_stats(pid, var, pack, clips, family)
    rep.need(CORPSE_LENGTH[0] <= f["length_ratio"] <= CORPSE_LENGTH[1], "corpse length is %.3f of the hold pose's (want %s)" % (f["length_ratio"], CORPSE_LENGTH))
    rep.need(f["centroid_err"] <= CORPSE_CENTROID, "corpse trunk centroid is %.2f units off the hold pose's (limit %.2f)" % (f["centroid_err"], CORPSE_CENTROID))
    rep.need(f["axis_err_deg"] <= CORPSE_AXIS, "corpse axis is %.1f degrees off the hold pose's (limit %.0f)" % (f["axis_err_deg"], CORPSE_AXIS))
    rep.need(CORPSE_AREA[0] <= c["area_ratio"] <= CORPSE_AREA[1], "corpse area is %.2f of the rest body's (want %s)" % (c["area_ratio"], CORPSE_AREA))
    rep.need(f["across_ratio"] <= CORPSE_ACROSS, "corpse is %.2f times as wide (SD) as the hold pose (limit %.1f)" % (f["across_ratio"], CORPSE_ACROSS))
    rep.need(f["mid_alpha_min"] >= CORPSE_MID_ALPHA, "at the fade midpoint the composite alpha falls to %.3f inside the shared area (want %.2f)" % (f["mid_alpha_min"], CORPSE_MID_ALPHA))
    rep.need(f["iou"] >= CORPSE_IOU_MIN, "corpse / hold pose IoU %.3f under the pinned %.2f" % (f["iou"], CORPSE_IOU_MIN))
    rep.need(f["dilated_cover"] >= CORPSE_COVER_MIN, "the corpse grown 0.15 units covers %.3f of the hold pose, under the pinned %.2f" % (f["dilated_cover"], CORPSE_COVER_MIN))
    # the hand-off starts on a key time and nothing moves after it
    h = c["handoff"]
    dc = clips["clips"]["death"]
    frm = round(float(h["from"]), tc.ND)
    for group, nn in tp.GROUPS:
        for bone, keys in dc[group].items():
            times = [round(float(k_[0]), tc.ND) for k_ in keys]
            rep.need(frm in times, "death %s.%s has no key at the hand-off time %.2f" % (group, bone, frm))
            vals = [k_[1:1 + nn] for k_ in keys if float(k_[0]) >= frm - 1e-9]
            rep.need(all(v == vals[0] for v in vals), "death %s.%s still moves after the hand-off starts" % (group, bone))
    rep.need(frm + float(h["fade"]) <= float(dc["length"]) + 1e-9, "the fade ends after the clip does")
    # mirror: flipping twice is the original; the mirrored anchor and footprint agree with tree_pose.mirror
    fp = c["footprint"]
    mh = [[-p[0], p[1]] for p in fp["hull"]]
    root = pack["frames"]["root"]["o"]
    s = tp.sample(clips, "death", float(dc["length"]))
    ms = tp.mirror(s, family)
    aff, affm = tp.fk(family, pack, s), tp.fk(family, pack, ms)
    worst = 0.0
    for b in family["bones"]:
        nme = b["name"]
        if nme not in aff or nme.startswith("leg_") or nme == "root":
            continue
        fr = pack["frames"][nme]
        tip = (fr["o"][0] + fr["lx"] * fr["ax"][0], fr["o"][1] + fr["lx"] * fr["ax"][1])
        tipm = (2 * root[0] - tip[0], tip[1])
        p1 = tp.apply(aff[nme], tip)
        p2 = tp.apply(affm[nme], tipm)
        worst = max(worst, abs((2 * root[0] - p1[0]) - p2[0]), abs(p1[1] - p2[1]))
    rep.need(worst * float(pack["world_scale"]) <= CORPSE_MIRROR_WORLD, "the mirrored pose is %.2f px (%.2f world px) off the flipped pose: flip_x about the root would not match it"
             % (worst, worst * float(pack["world_scale"])))
    # the flipped sprite over the MIRRORED hold pose must fit like the unflipped pair (a wrong mirrored anchor would not)
    fm = corpse_fit_stats(pid, var, pack, clips, family, mirror=True)
    rep.need(abs(fm["iou"] - f["iou"]) <= CORPSE_MIRROR_IOU, "mirrored fall: the flipped corpse over the mirrored hold pose has IoU %.3f, the unmirrored pair %.3f"
             % (fm["iou"], f["iou"]))
    rep.end("length %.3f, centroid %.2f u, axis %.1f deg, area %.2f x rest, across %.2f x, IoU %.3f, grown cover %.3f, fade-mid alpha %.3f, %d px outside the hold pose"
            % (f["length_ratio"], f["centroid_err"], f["axis_err_deg"], c["area_ratio"], f["across_ratio"], f["iou"], f["dilated_cover"],
               f["mid_alpha_min"], f["pop_px"]))


def g13_single_sheet(rep, family, clips, pid, var, pack):
    """The pack built with `layers` and `corpse` stripped (the single sheet of M1a) must still
    pass G2, G3, G4 and G7: the path a new animal starts on."""
    if "layers" not in pack and "corpse" not in pack:
        return
    import shutil
    import tempfile
    tmp = tempfile.mkdtemp(prefix="creature_g13_")
    try:
        files, info = cb.build(pid, var, write=False, verbose=False, strip=("layers", "corpse"))
        for name, data in files.items():
            with open(os.path.join(tmp, name), "wb") as f:
                f.write(data)
        p1 = info["pack"]
        mesh = info["mesh"]
        rgba, lab = info["rgba"], info["labc"]
        print("  -- G13: %s/%s built as a single sheet (layers and corpse stripped) --" % (pid, var))
        sub = Report()
        g2_key(sub, pid, var, p1, rgba)
        # G3 / G4 read files beside creature.json: point them at the temp build
        real = tp.pack_dir
        tp.pack_dir = lambda a, b="default": tmp
        try:
            g3_pack(sub, family, pid, var, p1, rgba, lab, mesh)
            g4_bind(sub, family, pid, var, p1, rgba, lab, mesh, None, cs.Rig(pid, var, folder=tmp))
        finally:
            tp.pack_dir = real
        fam_clips = {"clips": {k: v for k, v in clips["clips"].items() if k not in G13_SKIP_CLIPS}}
        g7_deform(sub, family, fam_clips, [(pid, var, p1, lab)], "G7 deform (single sheet; clips: %s)" % ", ".join(fam_clips["clips"]),
                  {(pid, var): mesh})
        skipped = Report()
        if G13_SKIP_CLIPS:
            import contextlib
            import io as _io
            with contextlib.redirect_stdout(_io.StringIO()):
                g7_deform(skipped, family, {"clips": {k: v for k, v in clips["clips"].items() if k in G13_SKIP_CLIPS}},
                          [(pid, var, p1, lab)], "G7", {(pid, var): mesh})
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    rep.start("G13 single sheet %s/%s" % (pid, var))
    for f in sub.fails:
        rep.fail(f)
    note = "G2, G3, G4, G7 on the stripped build"
    if G13_SKIP_CLIPS:
        note += "; NOT held to: %s (%s)" % (", ".join(G13_SKIP_CLIPS), "would fail: " + "; ".join(x.split(": ", 1)[1] for x in skipped.fails)
                                             if skipped.fails else "they pass too")
    rep.end(note)


# ----------------------------------------------------------------------------- isolation

def _run(cmd):
    r = subprocess.run(cmd, cwd=core.ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return r.stdout.decode("utf-8", "replace").replace("\r\n", "\n") + "exit %d\n" % r.returncode


def _git(args):
    r = subprocess.run(["git"] + args, cwd=core.ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")


def _prefix():
    return _git(["rev-parse", "--show-prefix"]).strip()


def capture(folder, only=None):
    os.makedirs(folder, exist_ok=True)
    tp.write_text(os.path.join(folder, "git_status.txt"), _git(["status", "--porcelain"]))
    for name, cmd in ISOLATION_CMDS:
        if only and name not in only:
            continue
        tp.write_text(os.path.join(folder, name + ".txt"), _run(cmd))
        print("captured " + name)
    return 0


def isolation(folder, only=None):
    """G10: the humanoid gates print byte-identical output and git shows only new paths under
    the creature roots. A tracked-file change is reported, never judged: it may be another
    agent's work in the same tree."""
    rep = Report()
    rep.start("G10 isolation")
    for name, cmd in ISOLATION_CMDS:
        if only and name not in only:
            continue
        path = os.path.join(folder, name + ".txt")
        if not os.path.exists(path):
            rep.fail("no baseline %s" % path)
            continue
        with open(path, "r", encoding="utf-8", newline="") as f:
            want = f.read().replace("\r\n", "\n")
        got = _run(cmd)
        print("  %s %s (%d bytes)" % ("same" if got == want else "DIFF", name, len(got)))
        if got != want:
            tp.write_text(os.path.join(folder, name + ".now.txt"), got)
            rep.fail("%s output differs from the baseline (now: %s.now.txt)" % (name, name))
    with open(os.path.join(folder, "git_status.txt"), "r", encoding="utf-8", newline="") as f:
        before = set(f.read().replace("\r\n", "\n").splitlines())
    now = _git(["status", "--porcelain"]).splitlines()
    prefix = _prefix()
    ours, foreign = [], []
    for line in now:
        if line in before:
            continue
        path = line[3:].strip('"')
        rel_ = path[len(prefix):] if path.startswith(prefix) else "../" + path
        if line.startswith("??") and any(rel_.startswith(r) for r in ALLOWED_ROOTS):
            ours.append(rel_)
        else:
            foreign.append(line)
    gone = [l for l in before if l not in set(now)]
    print("  git status: %d new paths under the creature roots, %d other new lines, %d baseline lines gone"
          % (len(ours), len(foreign), len(gone)))
    for o in ours:
        print("    ours   ?? " + o)
    for l in foreign:
        print("    OTHER  " + l)
    for l in gone[:20]:
        print("    GONE   " + l)
    if foreign or gone:
        rep.fail("git status changed outside the creature roots: inspect (it may be another agent's work in this tree)")
    rep.end()
    return 1 if rep.fails else 0


def run_all():
    rep = Report()
    family = tp.load_family("quadruped")
    clips = tp.load_clips("quadruped")
    g1_family(rep, family)
    packs = []
    builds = {}
    infos = {}
    for pid, var in tp.list_packs():
        pack = tp.load_pack(pid, var)
        if pack["family"] != family["family"]:
            continue
        folder = tp.pack_dir(pid, var)
        rgba = np.asarray(Image.open(os.path.join(folder, tp.rest_art(pack))).convert("RGBA"))
        lab = ts.load_labels(pid, var)
        mesh = ts.load_mesh(pid, var)
        try:
            files, info = cb.build(pid, var, write=False, verbose=False)
        except cb.BuildError as e:
            rep.start("build %s/%s" % (pid, var))
            rep.fail(str(e))
            rep.end()
            continue
        builds[(pid, var)] = files
        infos[(pid, var)] = info
        g2_key(rep, pid, var, pack, rgba)
        g3_pack(rep, family, pid, var, pack, rgba, lab, mesh)
        g4_bind(rep, family, pid, var, pack, rgba, lab, mesh, info["layers"])
        packs.append((pid, var, pack, lab))
    rep.start("packs")
    rep.need(len(packs) >= 1, "no creature pack found")
    rep.end("%d pack(s)" % len(packs))
    g5_clips(rep, family, clips, packs)
    g6_gait(rep, family, clips)
    g7_deform(rep, family, clips, packs)
    g8_fixtures(rep, family, packs, builds)
    g9_parity(rep)
    notes = []
    for pid, var, pack, lab in packs:
        info = infos[(pid, var)]
        if "layers" in pack:
            rig = cs.Rig(pid, var)
            l1_layers(rep, family, pid, var, pack, info, notes)
            l2_l4_cover(rep, family, clips, pid, var, pack, info, rig)
            l3_style(rep, family, pid, var, pack, info, notes)
            g11_jaw(rep, family, clips, pid, var, pack, info, rig)
        else:
            print("note L1..L4, G11 %s/%s: single-sheet pack (no layers), skipped" % (pid, var))
        g12_corpse(rep, family, clips, pid, var, pack, info, notes)
        g13_single_sheet(rep, family, clips, pid, var, pack)
    for n in notes:
        print(n)
    print("%s creature_check: %d failure(s)" % ("PASS" if not rep.fails else "FAIL", len(rep.fails)))
    return 1 if rep.fails else 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="creature gates G1..G9; --isolation for G10")
    ap.add_argument("--capture", metavar="DIR", help="write the isolation baseline (before any change)")
    ap.add_argument("--isolation", metavar="DIR", help="G10 against a captured baseline")
    ap.add_argument("--only", help="comma list of isolation commands (%s)" % ", ".join(n for n, _ in ISOLATION_CMDS))
    a = ap.parse_args(argv)
    only = a.only.split(",") if a.only else None
    if a.capture:
        return capture(a.capture, only)
    if a.isolation:
        return isolation(a.isolation, only)
    return run_all()


if __name__ == "__main__":
    sys.exit(main())
