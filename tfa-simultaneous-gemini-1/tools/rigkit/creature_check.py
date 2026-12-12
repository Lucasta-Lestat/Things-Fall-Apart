"""Every gate of the creature path, one exit code (docs/design/rig2_creatures.md 8).

    python -m tools.rigkit.creature_check                      G1..G9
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
    rep.need(used == {idx[n] for n, p in live if p is not None}, "label indices %s do not match the live bones" % sorted(used))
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
    rep.need(mesh["bones"] == [n for n, _ in live], "mesh.json bones are not the live bones in family order")
    rep.need("saddle" in pack["attach"] and "mouth" in pack["attach"], "attach points missing")
    rep.end(", ".join("%s %d" % kv for kv in area.items()))


def g4_bind(rep, family, pid, var, pack, rgba, lab, mesh):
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
    allowed = ts.allowed_sets(family, pack["frames"], lab)
    own = ts.owner_map(lab)
    idx = ts.label_index(family)
    by_idx = {idx[n]: n for n in names}
    h, w = lab.shape
    bad = 0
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
    rig = cs.Rig(pid, var)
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
        for name in clips["clips"]:
            worst = {}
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


def g7_deform(rep, family, clips, packs):
    rep.start("G7 deform")
    notes = []
    for pid, var, pack, lab in packs:
        mesh = ts.load_mesh(pid, var)
        verts, tris, vb, vw = ts.arrays(mesh)
        p = verts[tris]
        a0 = (p[:, 1, 0] - p[:, 0, 0]) * (p[:, 2, 1] - p[:, 0, 1]) - (p[:, 2, 0] - p[:, 0, 0]) * (p[:, 1, 1] - p[:, 0, 1])
        hi = mesh["bones"].index("head")
        head_v = (vb[:, 0] == hi) & (vw[:, 0] == 255)
        lo_all, hi_all = 9.0, 0.0
        for name in clips["clips"]:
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
    rep.end("; ".join(notes))


def g8_fixtures(rep, family, packs):
    rep.start("G8 fixtures and determinism")
    for path, text in ((tp.FIXTURE, tp.fixture_text(tp.build_fixture(family["family"]))),
                       (ts.FIXTURE, ts.fixture_text(ts.build_fixture(family["family"])))):
        if not os.path.exists(path):
            rep.fail("%s missing: run export-fixture" % tp.rel(path))
            continue
        with open(path, "r", encoding="utf-8", newline="") as f:
            rep.need(f.read() == text, "%s is not a fresh export" % tp.rel(path))
    rep.need(tc.build_text(family["family"]) == tc.build_text(family["family"]), "two clip builds differ")
    for pid, var, pack, lab in packs:
        a, _ = cb.build(pid, var, write=False, verbose=False)
        b, _ = cb.build(pid, var, write=False, verbose=False)
        folder = tp.pack_dir(pid, var)
        for name in a:
            rep.need(a[name] == b[name], "%s/%s %s: two builds differ" % (pid, var, name))
            with open(os.path.join(folder, name), "rb") as f:
                rep.need(f.read() == a[name], "%s/%s %s on disk is not a fresh build of build.json" % (pid, var, name))
    rep.end()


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
    for pid, var in tp.list_packs():
        pack = tp.load_pack(pid, var)
        if pack["family"] != family["family"]:
            continue
        folder = tp.pack_dir(pid, var)
        rgba = np.asarray(Image.open(os.path.join(folder, pack["art"])).convert("RGBA"))
        lab = ts.load_labels(pid, var)
        mesh = ts.load_mesh(pid, var)
        g2_key(rep, pid, var, pack, rgba)
        g3_pack(rep, family, pid, var, pack, rgba, lab, mesh)
        g4_bind(rep, family, pid, var, pack, rgba, lab, mesh)
        packs.append((pid, var, pack, lab))
    rep.start("packs")
    rep.need(len(packs) >= 1, "no creature pack found")
    rep.end("%d pack(s)" % len(packs))
    g5_clips(rep, family, clips, packs)
    g6_gait(rep, family, clips)
    g7_deform(rep, family, clips, packs)
    g8_fixtures(rep, family, packs)
    g9_parity(rep)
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
