"""Mesh, weights and linear-blend deform for creature packs (docs/design/rig2_creatures.md 3).
Two bakes. SINGLE SHEET (`bake`, mesh version 1): a square grid over the cropped painting,
every cell that holds paint, two triangles a cell on a fixed diagonal, ONE vertex array shared
by every tier (no cracks, no invented pixels). LAYERED (`bake_layers`, mesh version 2): one
such grid per art layer (creature_art), concatenated in tier order; vertices are not shared
across tiers, a `rigid` layer gives every vertex wholly to its owner bone, and `tier_art`
names the texture each tier draws. Weights come from blurred label masks; a limb bone ramps from 0 at its
hidden pivot to 1 along its axis, the rest going to its parent. Python is the reference;
tests/fixtures/creature_skin_fixture.json is the contract for M1b's twin.

    python -m tools.rigkit.tree_skin export-fixture
"""
import hashlib
import json
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import core
from . import tree_pose as tp

FIXTURE = os.path.join(core.ROOT, "tests", "fixtures", "creature_skin_fixture.json")
STEP = 12
ALPHA_MIN = 8
FIXTURE_POSES = (("idle", 0.8), ("walk", 0.15), ("walk", 0.55), ("bite", 0.23), ("bite", 0.26), ("hit_react", 0.06), ("death", 1.1))
FIXTURE_IDX = 64


def label_index(family):
    """{bone: label index}: family bone order + 1 (0 = none). Fixed by the family, not the pack."""
    return {b["name"]: i + 1 for i, b in enumerate(family["bones"])}


def build_grid(alpha, step=STEP):
    """(verts int32 [n, 2], cells [(v00, v10, v11, v01)]) of every step-cell holding paint."""
    h, w = alpha.shape
    ids = {}
    verts = []
    cells = []

    def vid(x, y):
        k = (min(x, w), min(y, h))
        if k not in ids:
            ids[k] = len(verts)
            verts.append(k)
        return ids[k]

    for y in range(0, h, step):
        for x in range(0, w, step):
            if alpha[y:y + step, x:x + step].max() >= ALPHA_MIN:
                cells.append((vid(x, y), vid(x + step, y), vid(x + step, y + step), vid(x, y + step)))
    return np.array(verts, np.int32), cells


def _smoothstep(e0, e1, x):
    t = np.clip((x - e0) / max(e1 - e0, 1e-9), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


CONTACT_PX = 20


def tree_sets(family, frames):
    """{bone: set}: itself, its live parent, its live children and the siblings that share its
    pivot. Never the root."""
    live = tp.resolve(family, frames)
    parent = {n: p for n, p in live}
    out = {}
    for n, p in live:
        if p is None:
            continue
        s = {n}
        if parent[p] is not None:
            s.add(p)
        for m, q in live:
            if q == n:
                s.add(m)
            elif q == p and m != n and list(frames[m]["o"]) == list(frames[n]["o"]):
                s.add(m)
        out[n] = s
    return out


def contact_pairs(family, frames, labels):
    """[(a, b, points)]: bones that are NOT tree neighbours but whose labels touch in the
    painting (a fore paw painted beside the cheek). `points` are b's pixels within 2 px of a.
    These seams have no art underneath, so the two bones must not slide far apart (the
    contact-slide gate) and the bake blends them across the seam instead of tearing it."""
    idx = label_index(family)
    sets = tree_sets(family, frames)
    names = list(sets)
    out = []
    for i, a in enumerate(names):
        da = cv2.dilate((labels == idx[a]).astype(np.uint8), np.ones((5, 5), np.uint8)) > 0
        for b in names[i + 1:]:
            if b in sets[a] or a in sets[b]:
                continue
            ys, xs = np.nonzero(da & (labels == idx[b]))
            if len(xs) >= CONTACT_PX:
                out.append((a, b, np.stack([xs, ys], axis=1).astype(np.float64)))
    return out


def allowed_sets(family, frames, labels=None):
    """{bone: set of bones a vertex it owns may be weighted to}: its tree set plus, when the
    label map is given, its contact partners."""
    out = tree_sets(family, frames)
    if labels is not None:
        for a, b, _ in contact_pairs(family, frames, labels):
            out[a].add(b)
            out[b].add(a)
    return out


def region_fields(family, pack, labels):
    """{bone: float32 field} of raw weights on the pixel grid (step 1-3 of the bake)."""
    frames = pack["frames"]
    u = float(pack["unit"])
    tune = pack.get("skinning", {}).get("tune", {})
    idx = label_index(family)
    bones = tp.bone_map(family)
    live = tp.resolve(family, frames)
    h, w = labels.shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    fields = {n: np.zeros((h, w), np.float32) for n, p in live if p is not None}
    for n, p in live:
        if p is None:
            continue
        b = bones[n]
        t = tune.get(n, {})
        sigma = float(t.get("sigma", b.get("sigma", 0.1))) * u
        g = cv2.GaussianBlur((labels == idx[n]).astype(np.float32), (0, 0), sigma)
        if b.get("skin") == "limb":
            fr = frames[n]
            s = ((xx - float(fr["o"][0])) * float(fr["ax"][0]) + (yy - float(fr["o"][1])) * float(fr["ax"][1])) / float(fr["lx"])
            a = _smoothstep(0.0, float(t.get("ramp", b.get("ramp", 0.6))), s)
            fields[n] += g * a
            if p in fields:
                fields[p] += g * (1.0 - a)
        else:
            fields[n] += g
    return fields


def owner_map(labels):
    """Per pixel, the label of the nearest labelled pixel."""
    _, lab = cv2.distanceTransformWithLabels((labels == 0).astype(np.uint8), cv2.DIST_L2, 5,
                                             labelType=cv2.DIST_LABEL_PIXEL)
    ys, xs = np.nonzero(labels > 0)
    lut = np.zeros(lab.max() + 1, np.uint8)
    lut[lab[ys, xs]] = labels[ys, xs]
    return lut[lab]


def quantise(ws):
    """Float weights -> integers summing to exactly 255 (largest remainder, ties by position)."""
    tot = float(sum(ws))
    raw = [w * 255.0 / tot for w in ws]
    q = [int(np.floor(r)) for r in raw]
    order = sorted(range(len(ws)), key=lambda i: (-(raw[i] - q[i]), i))
    for i in order[:255 - sum(q)]:
        q[i] += 1
    return q


def bake(family, pack, alpha, labels, step=STEP):
    """The mesh dict of mesh.json from the pack's alpha and label maps."""
    frames = pack["frames"]
    h, w = alpha.shape
    verts, cells = build_grid(alpha, step)
    idx = label_index(family)
    names = [n for n, p in tp.resolve(family, frames)]
    by_idx = {idx[n]: n for n in names}
    fields = region_fields(family, pack, labels)
    allowed = allowed_sets(family, frames, labels)
    own = owner_map(labels)
    wmax = int(family.get("weights_max", 4))
    vb = []
    vw = []
    for x, y in verts.tolist():
        px, py = min(x, w - 1), min(y, h - 1)
        o = by_idx[int(own[py, px])]
        cand = sorted(((float(fields[n][py, px]), -names.index(n), n) for n in allowed[o]), reverse=True)[:wmax]
        cand = [(wt, n) for wt, _, n in cand if wt > 1e-6]
        if not cand:
            cand = [(1.0, o)]
        q = quantise([c[0] for c in cand])
        pairs = [(qq, names.index(n)) for qq, (_, n) in zip(q, cand) if qq > 0]
        pairs.sort(key=lambda p: (-p[0], p[1]))
        while len(pairs) < wmax:
            pairs.append((0, pairs[0][1]))
        vb.append([p[1] for p in pairs])
        vw.append([p[0] for p in pairs])
    vb = np.array(vb, np.int32)
    vw = np.array(vw, np.int32)
    tier_z = {t["name"]: t["z"] for t in family["tiers"]}
    bones = tp.bone_map(family)
    tris = []
    for a, b, c, d in cells:
        tris.append((a, b, c))
        tris.append((a, c, d))
    zs = []
    for tri in tris:
        acc = {}
        for v in tri:
            for bi, wt in zip(vb[v], vw[v]):
                acc[int(bi)] = acc.get(int(bi), 0) + int(wt)
        top = sorted(acc.items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
        zs.append(tier_z[bones[names[top]]["tier"]])
    order = sorted(range(len(tris)), key=lambda i: (zs[i], i))
    return {"version": 1, "size": [w, h], "step": step, "bones": names,
            "verts": [int(v) for v in verts.reshape(-1)],
            "tris": [int(v) for i in order for v in tris[i]],
            "tri_tier": [zs[i] for i in order],
            "vb": [int(v) for v in vb.reshape(-1)],
            "vw": [int(v) for v in vw.reshape(-1)]}


def layer_allowed(family, frames, rigid_tiers):
    """{bone: set} for a LAYERED pack: a vertex may be weighted to its owner and to the owner's
    tree neighbours (parent, children, same-pivot siblings, across tiers) that sit in the same
    or a LOWER tier and are not in a rigid layer. A part blends down onto what it sits on; the
    part underneath never follows the one above it, and nothing follows a rigid leg or jaw.
    No contact pairs: every seam has paint under it."""
    tz = {t["name"]: t["z"] for t in family["tiers"]}
    bones = tp.bone_map(family)
    out = {}
    for n, s in tree_sets(family, frames).items():
        z = tz[bones[n]["tier"]]
        if bones[n]["tier"] in rigid_tiers:
            out[n] = {n}
            continue
        out[n] = {m for m in s if m == n or (tz[bones[m]["tier"]] <= z and bones[m]["tier"] not in rigid_tiers)}
    return out


def mesh_rigid_tiers(family, mesh):
    """The tier names of a version 2 mesh whose layers are rigid (stored in `tier_skin`)."""
    by_z = {t["z"]: t["name"] for t in family["tiers"]}
    return {by_z[z] for z, sk in enumerate(mesh.get("tier_skin", [])) if sk == "rigid"}


def bake_layers(family, pack, layers, labels, step=STEP):
    """The version 2 mesh dict from creature_art.build_layers' list. `labels` is the label map
    stretched over the soft edge (the visible-at-bind partition): the region weights of every
    layer are sampled from ITS blurred masks, so a head layer's strip over the chest follows
    the chest exactly as the single sheet did."""
    frames = pack["frames"]
    u = float(pack["unit"])
    tune = pack.get("skinning", {}).get("tune", {})
    idx = label_index(family)
    bones = tp.bone_map(family)
    names = [n for n, p in tp.resolve(family, frames)]
    by_idx = {idx[n]: n for n in names}
    rigid = {L["name"] for L in layers if L["skin"] == "rigid"}
    allowed = layer_allowed(family, frames, rigid)
    fields = {}
    for n in names:
        b = bones[n]
        if b["parent"] is None or b["tier"] in rigid:
            continue
        sigma = float(tune.get(n, {}).get("sigma", b.get("sigma", 0.1))) * u
        fields[n] = cv2.GaussianBlur((labels == idx[n]).astype(np.float32), (0, 0), sigma)
    wmax = int(family.get("weights_max", 4))
    h, w = labels.shape
    all_v, all_vb, all_vw, tris, zs = [], [], [], [], []
    zmax = max(t["z"] for t in family["tiers"])
    tier_art = [None] * (zmax + 1)
    tier_skin = [None] * (zmax + 1)
    for L in layers:
        verts, cells = build_grid(L["rgba"][:, :, 3], step)
        own = owner_map(L["lab"])
        base = len(all_v)
        for x, y in verts.tolist():
            px, py = min(x, w - 1), min(y, h - 1)
            o = by_idx[int(own[py, px])]
            if L["skin"] == "rigid":
                pairs = [(255, names.index(o))]
            else:
                cand = sorted(((float(fields[n][py, px]), -names.index(n), n) for n in allowed[o]), reverse=True)[:wmax]
                cand = [(wt, n) for wt, _, n in cand if wt > 1e-6]
                if not cand:
                    cand = [(1.0, o)]
                q = quantise([c[0] for c in cand])
                pairs = [(qq, names.index(n)) for qq, (_, n) in zip(q, cand) if qq > 0]
                pairs.sort(key=lambda p: (-p[0], p[1]))
            while len(pairs) < wmax:
                pairs.append((0, pairs[0][1]))
            all_v.append((x, y))
            all_vb.append([p[1] for p in pairs])
            all_vw.append([p[0] for p in pairs])
        for a, b_, c, d in cells:
            tris.append((base + a, base + b_, base + c))
            tris.append((base + a, base + c, base + d))
            zs += [L["z"], L["z"]]
        tier_art[L["z"]] = L["file"]
        tier_skin[L["z"]] = L["skin"]
    return {"version": 2, "size": [w, h], "step": step, "bones": names,
            "tier_art": tier_art, "tier_skin": tier_skin,
            "verts": [int(v) for xy in all_v for v in xy],
            "tris": [int(v) for t in tris for v in t],
            "tri_tier": zs,
            "vb": [int(v) for r in all_vb for v in r],
            "vw": [int(v) for r in all_vw for v in r]}


def mesh_text(mesh):
    """One key per line, arrays compact."""
    keys = list(mesh)
    return "{\n" + ",\n".join(' "%s": %s' % (k, json.dumps(mesh[k], separators=(",", ":"))) for k in keys) + "\n}\n"


def text_sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]


def load_mesh(pack_id, variant="default"):
    pack = tp.load_pack(pack_id, variant)
    return core.load_json(os.path.join(tp.pack_dir(pack_id, variant), pack["mesh"]))


def arrays(mesh):
    """(verts float64 [n, 2], tris [m, 3], vb [n, 4], vw [n, 4])."""
    return (np.array(mesh["verts"], np.float64).reshape(-1, 2), np.array(mesh["tris"], np.int32).reshape(-1, 3),
            np.array(mesh["vb"], np.int32).reshape(-1, 4), np.array(mesh["vw"], np.int32).reshape(-1, 4))


def deform(mesh, affines):
    """Linear blend: v' = sum (w_i / 255) * A_i * v. `affines` is tree_pose.fk's dict."""
    verts, _, vb, vw = arrays(mesh)
    a = np.array([affines[n] for n in mesh["bones"]], np.float64)
    out = np.zeros_like(verts)
    for k in range(vb.shape[1]):
        m = a[vb[:, k]]
        w = vw[:, k:k + 1] / 255.0
        out[:, 0] += w[:, 0] * (m[:, 0] * verts[:, 0] + m[:, 2] * verts[:, 1] + m[:, 4])
        out[:, 1] += w[:, 0] * (m[:, 1] * verts[:, 0] + m[:, 3] * verts[:, 1] + m[:, 5])
    return out


def load_labels(pack_id, variant="default"):
    pack = tp.load_pack(pack_id, variant)
    return np.array(Image.open(os.path.join(tp.pack_dir(pack_id, variant), pack["labels"])))


def build_fixture(family_name="quadruped"):
    family = tp.load_family(family_name)
    clips = tp.load_clips(family_name)
    fx = {"version": 2, "key": "creature_skin", "tolerance_px": 0.02, "packs": {}}
    for pid, var in tp.list_packs():
        pack = tp.load_pack(pid, var)
        if pack["family"] != family_name:
            continue
        mesh = load_mesh(pid, var)
        verts, tris, vb, vw = arrays(mesh)
        n = len(verts)
        idx = sorted(set(int(round(i * (n - 1) / (FIXTURE_IDX - 1))) for i in range(FIXTURE_IDX)))
        poses = []
        for clip, t in FIXTURE_POSES:
            if clip not in clips["clips"]:
                continue
            s = tp.sample(clips, clip, t)
            if tp.additive(clips, clip):
                s = tp.add(tp.zero_sample(), clips, clip, t, [0.6, -0.8], 1.0)
            pts = deform(mesh, tp.fk(family, pack, s))[idx]
            poses.append({"clip": clip, "t": t, "pts": [[round(float(p[0]), 4), round(float(p[1]), 4)] for p in pts]})
        fx["packs"]["%s/%s" % (pid, var)] = {
            "mesh_sha": pack["skinning"]["mesh_sha"], "labels_sha": pack["skinning"]["labels_sha"],
            "mesh_version": mesh["version"], "tier_art": mesh.get("tier_art", []),
            "verts_n": n, "tris_n": len(tris), "idx": idx,
            "vb": [[int(x) for x in vb[i]] for i in idx], "vw": [[int(x) for x in vw[i]] for i in idx],
            "additive_push": [0.6, -0.8], "poses": poses}
    return fx


def fixture_text(fx):
    lines = ['{', ' "version": %d,' % fx["version"], ' "key": "%s",' % fx["key"],
             ' "tolerance_px": %s,' % json.dumps(fx["tolerance_px"]), ' "packs": {']
    packs = list(fx["packs"])
    for i, k in enumerate(packs):
        p = fx["packs"][k]
        lines.append('  "%s": {' % k)
        ks = [x for x in p if x != "poses"]
        for x in ks:
            lines.append('   "%s": %s,' % (x, json.dumps(p[x], separators=(",", ":"))))
        lines.append('   "poses": [')
        for j, po in enumerate(p["poses"]):
            lines.append("    " + json.dumps(po, separators=(",", ":")) + ("," if j < len(p["poses"]) - 1 else ""))
        lines.append("   ]")
        lines.append("  }" + ("," if i < len(packs) - 1 else ""))
    lines += [" }", "}"]
    return "\n".join(lines) + "\n"


def export_fixture():
    fx = build_fixture()
    tp.write_text(FIXTURE, fixture_text(fx))
    print("wrote %s: %s" % (tp.rel(FIXTURE), ", ".join("%s verts=%d poses=%d" % (k, v["verts_n"], len(v["poses"]))
                                                       for k, v in fx["packs"].items())))
    return 0


def main(argv):
    if len(argv) >= 1 and argv[0] == "export-fixture":
        return export_fixture()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
