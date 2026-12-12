"""Bone-tree posing for creature packs (docs/design/rig2_creatures.md). The maths reference:
M1b's rig_tree.gd is its twin and tests/fixtures/creature_tree_fixture.json is the contract.

A FAMILY (Rigs/skeletons/<family>.json) lists bones parent-first. A PACK
(Rigs/creatures/<id>/<variant>/creature.json) gives a frame {o, ax, lx, ly} per bone it has;
an optional bone with no frame is dropped and its children re-parent to the nearest live
ancestor. Conventions are pose.py's: pack px, +Y down, degrees, 2x2 matrices by columns,
rot_m(a) = (c, s, -s, c), affines (m0..m3, tx, ty). The helpers below are COPIES of pose.py's
(this module must not import pose, skin, clips, anim_sheet or render); creature_check's parity
gate holds the copies to the originals.

A sample is {"rot": {bone: deg}, "pos": {bone: [x, y]}, "scale": {bone: [along, across]}};
a missing entry is 0, [0, 0], [1, 1]. Bind is rest: fk(zero) is the identity for every bone.

    python -m tools.rigkit.tree_pose export-fixture
"""
import fnmatch
import hashlib
import json
import math
import os
import sys

from . import core

SKELETONS = os.path.join(core.RIGS, "skeletons")
CREATURES = os.path.join(core.RIGS, "creatures")
FIXTURE = os.path.join(core.ROOT, "tests", "fixtures", "creature_tree_fixture.json")

PHASE_IDLE = 0
PHASE_WINDUP = 1
PHASE_STRIKE = 2
PHASE_RECOVERY = 3
NO_PHASE = -1.0

GROUPS = (("rot", 1), ("pos", 2), ("scale", 2))
ADD_TWIST_MIN = 0.35   # the least share of an additive clip's twist any push gets (see add)


# --------------------------------------------------------------- copies of pose.py helpers

def rot_m(deg):
    a = math.radians(deg)
    c = math.cos(a)
    s = math.sin(a)
    return (c, s, -s, c)


def mul_m(a, b):
    return (a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1],
            a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3])


def apply_m(m, v):
    return (m[0] * v[0] + m[2] * v[1], m[1] * v[0] + m[3] * v[1])


def about(m, j, p):
    """The affine  q -> p + m * (q - j)."""
    mj = apply_m(m, j)
    return (m[0], m[1], m[2], m[3], p[0] - mj[0], p[1] - mj[1])


def apply(aff, v):
    return (aff[0] * v[0] + aff[2] * v[1] + aff[4], aff[1] * v[0] + aff[3] * v[1] + aff[5])


def clip_time(clip, t):
    """Loop clips wrap, the rest clamp to [0, length]."""
    length = float(clip["length"])
    if length <= 0.0:
        return 0.0
    if clip.get("loop", False):
        return t - math.floor(t / length) * length
    return min(max(t, 0.0), length)


def key_value(keys, t, n):
    """n values at time t from keys [t, v1..vn] or [t, v1..vn, "smooth"]. Linear between keys;
    "smooth" on a key is a smoothstep INTO it. Held before the first and after the last key."""
    if not keys:
        return [0.0] * n
    if t <= keys[0][0]:
        return [float(keys[0][1 + i]) for i in range(n)]
    last = keys[len(keys) - 1]
    if t >= last[0]:
        return [float(last[1 + i]) for i in range(n)]
    for i in range(1, len(keys)):
        k1 = keys[i]
        if t <= k1[0]:
            k0 = keys[i - 1]
            span = float(k1[0]) - float(k0[0])
            u = (t - float(k0[0])) / span if span > 0.0 else 1.0
            if len(k1) > n + 1 and k1[n + 1] == "smooth":
                u = u * u * (3.0 - 2.0 * u)
            return [float(k0[1 + j]) + (float(k1[1 + j]) - float(k0[1 + j])) * u for j in range(n)]
    return [float(last[1 + i]) for i in range(n)]


def phase_time(marks, length, state, progress):
    """Clip seconds for an AttackAnimator phase: WINDUP p -> [0, windup_end]; STRIKE p in
    [0, .5] -> [windup_end, hit], [.5, 1] -> [hit, strike_end]; RECOVERY p -> [strike_end,
    length]. Any other state: NO_PHASE."""
    p = min(max(progress, 0.0), 1.0)
    w = float(marks.get("windup_end", 0.0))
    h = float(marks.get("hit", w))
    e = float(marks.get("strike_end", h))
    if state == PHASE_WINDUP:
        return w * p
    if state == PHASE_STRIKE:
        if p <= 0.5:
            return w + (h - w) * (p * 2.0)
        return h + (e - h) * (p * 2.0 - 1.0)
    if state == PHASE_RECOVERY:
        return e + (length - e) * p
    return NO_PHASE


# ------------------------------------------------------------------------- loading

def family_path(name):
    return os.path.join(SKELETONS, name + ".json")


def load_family(name):
    return core.load_json(family_path(name))


def pack_dir(pack_id, variant="default"):
    return os.path.join(CREATURES, pack_id, variant)


def load_pack(pack_id, variant="default"):
    return core.load_json(os.path.join(pack_dir(pack_id, variant), "creature.json"))


def rest_art(pack):
    """The file name of a pack's keyed rest painting: `art` itself on a single-sheet pack,
    `art.rest` on a layered one (whose `art` maps tier names to layer files)."""
    a = pack["art"]
    return a["rest"] if isinstance(a, dict) else a


def list_packs():
    """[(id, variant)] of every built pack under Rigs/creatures."""
    out = []
    if not os.path.isdir(CREATURES):
        return out
    for pid in sorted(os.listdir(CREATURES)):
        d = os.path.join(CREATURES, pid)
        if not os.path.isdir(d):
            continue
        for var in sorted(os.listdir(d)):
            if os.path.exists(os.path.join(d, var, "creature.json")):
                out.append((pid, var))
    return out


def clips_path(family_name):
    return os.path.join(core.RIGS, "clips", family_name, "clips.json")


def load_clips(family_name):
    return core.load_json(clips_path(family_name))


def file_sha(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()[:16]


def write_text(path, text):
    """Our own writer (LF, utf-8): the new modules never call core's writers."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def json_text(data):
    return json.dumps(data, indent=1) + "\n"


def rel(path):
    return os.path.relpath(path, core.ROOT).replace("\\", "/")


def bone_map(family):
    return {b["name"]: b for b in family["bones"]}


def limit_for(family, group, bone):
    """[lo, hi] of a channel: the first pattern in limits[group] that matches, else default."""
    table = family.get("limits", {}).get(group, {})
    for pat, v in table.items():
        if pat != "default" and fnmatch.fnmatchcase(bone, pat):
            return v
    return table.get("default")


def resolve(family, frames):
    """The live bones of a pack, in family order, as [[bone, parent used]]. A bone is live when
    the pack has a frame for it; only an optional bone may be missing. A live bone's parent is
    its nearest live ancestor (None for the root)."""
    bones = bone_map(family)
    out = []
    for b in family["bones"]:
        n = b["name"]
        if n not in frames:
            if not b.get("optional", False):
                raise ValueError("pack has no frame for required bone %s" % n)
            continue
        p = b["parent"]
        while p is not None and p not in frames:
            p = bones[p]["parent"]
        out.append([n, p])
    return out


# --------------------------------------------------------------------------- samples

def zero_sample():
    return {"rot": {}, "pos": {}, "scale": {}}


def copy_sample(s):
    return {"rot": dict(s.get("rot", {})),
            "pos": {c: [v[0], v[1]] for c, v in s.get("pos", {}).items()},
            "scale": {c: [v[0], v[1]] for c, v in s.get("scale", {}).items()}}


def sample(clips, name, t):
    """The sample of clip `name` at `t` seconds: only the channels the clip drives. An unknown
    clip is the zero sample."""
    out = zero_sample()
    clip = clips.get("clips", {}).get(name)
    if clip is None:
        return out
    tt = clip_time(clip, t)
    for c, keys in clip.get("rot", {}).items():
        out["rot"][c] = key_value(keys, tt, 1)[0]
    for c, keys in clip.get("pos", {}).items():
        out["pos"][c] = key_value(keys, tt, 2)
    for c, keys in clip.get("scale", {}).items():
        out["scale"][c] = key_value(keys, tt, 2)
    return out


def blend(a, b, w):
    """a toward b by w, per channel, in sample space. A channel missing on one side counts as
    zero (scale: one)."""
    out = zero_sample()
    ar, br = a.get("rot", {}), b.get("rot", {})
    for c in list(ar) + [c for c in br if c not in ar]:
        va = float(ar.get(c, 0.0))
        vb = float(br.get(c, 0.0))
        out["rot"][c] = va + (vb - va) * w
    for group, d in (("pos", 0.0), ("scale", 1.0)):
        ag, bg = a.get(group, {}), b.get(group, {})
        for c in list(ag) + [c for c in bg if c not in ag]:
            va = ag.get(c, [d, d])
            vb = bg.get(c, [d, d])
            out[group][c] = [va[0] + (vb[0] - va[0]) * w, va[1] + (vb[1] - va[1]) * w]
    return out


def additive(clips, name):
    return bool(clips.get("clips", {}).get(name, {}).get("additive", False))


def add(s, clips, name, t, push, k):
    """Additive clip `name` at clip time t laid over `s` (a copy is returned). The clip is
    authored for a push toward pack -Y. With the push's unit (ux, uy) (zero push: (0, -1)) and
    th = atan2(uy, ux) + 90 deg: every pos track is turned by th and scaled by k, every rot
    track is scaled by k * tw (the twist follows the push's side), every scale track multiplies
    as 1 + (v - 1) * k. tw = ux, but never smaller than ADD_TWIST_MIN in size: a push straight
    from the front or the back (|ux| < ADD_TWIST_MIN) still twists a little, toward +X when
    ux >= 0 and toward -X otherwise."""
    out = copy_sample(s)
    clip = clips.get("clips", {}).get(name)
    if clip is None:
        return out
    o = sample(clips, name, t)
    px, py = float(push[0]), float(push[1])
    n = math.sqrt(px * px + py * py)
    if n > 0.0:
        ux, uy = px / n, py / n
    else:
        ux, uy = 0.0, -1.0
    th = math.atan2(uy, ux) + math.pi / 2.0
    c, sn = math.cos(th), math.sin(th)
    tw = ux
    if abs(tw) < ADD_TWIST_MIN:
        tw = ADD_TWIST_MIN if ux >= 0.0 else -ADD_TWIST_MIN
    for ch, v in o["rot"].items():
        out["rot"][ch] = float(out["rot"].get(ch, 0.0)) + float(v) * k * tw
    for ch, v in o["pos"].items():
        b = out["pos"].get(ch, [0.0, 0.0])
        out["pos"][ch] = [b[0] + (c * v[0] - sn * v[1]) * k, b[1] + (sn * v[0] + c * v[1]) * k]
    for ch, v in o["scale"].items():
        b = out["scale"].get(ch, [1.0, 1.0])
        out["scale"][ch] = [b[0] * (1.0 + (v[0] - 1.0) * k), b[1] * (1.0 + (v[1] - 1.0) * k)]
    return out


def mirror(s, family):
    """The left-right mirror of a sample: the family's mirror pairs swap, every rot and every
    pos.x changes sign."""
    swap = {}
    for a, b in family.get("mirror", []):
        swap[a] = b
        swap[b] = a
    out = zero_sample()
    for c, v in s.get("rot", {}).items():
        out["rot"][swap.get(c, c)] = -float(v)
    for c, v in s.get("pos", {}).items():
        out["pos"][swap.get(c, c)] = [-float(v[0]), float(v[1])]
    for c, v in s.get("scale", {}).items():
        out["scale"][swap.get(c, c)] = [float(v[0]), float(v[1])]
    return out


# ------------------------------------------------------------------------------- fk

def axis_angle(frame):
    return math.degrees(math.atan2(frame["ax"][1], frame["ax"][0]))


def fk_full(family, pack, s):
    """({bone: affine}, {bone: theta degrees}) for the pack's live bones.

        theta_b = theta_p + rot_b
        S_b     = R(alpha_b) * diag(along_b, across_b) * R(-alpha_b)
        L_b     = R(theta_b) * S_b
        P_b     = P_p + L_p * (J_b - J_p) + R(theta_p) * (pos_b * U)      root: J_b + pos_b * U
        A_b     = about(L_b, J_b, P_b)

    Rotation inherits, scale does not, but a parent's scale moves its children's pivots. A
    track on a bone the pack does not have is ignored."""
    frames = pack["frames"]
    u = float(pack["unit"])
    rot = s.get("rot", {})
    pos = s.get("pos", {})
    scale = s.get("scale", {})
    theta = {}
    lin = {}
    at = {}
    aff = {}
    for name, parent in resolve(family, frames):
        fr = frames[name]
        j = (float(fr["o"][0]), float(fr["o"][1]))
        al = axis_angle(fr)
        sc = scale.get(name, [1.0, 1.0])
        sm = mul_m(mul_m(rot_m(al), (float(sc[0]), 0.0, 0.0, float(sc[1]))), rot_m(-al))
        ps = pos.get(name, [0.0, 0.0])
        if parent is None:
            th = float(rot.get(name, 0.0))
            p = (j[0] + float(ps[0]) * u, j[1] + float(ps[1]) * u)
        else:
            th = theta[parent] + float(rot.get(name, 0.0))
            jp = frames[parent]["o"]
            d = apply_m(lin[parent], (j[0] - float(jp[0]), j[1] - float(jp[1])))
            o = apply_m(rot_m(theta[parent]), (float(ps[0]) * u, float(ps[1]) * u))
            p = (at[parent][0] + d[0] + o[0], at[parent][1] + d[1] + o[1])
        m = mul_m(rot_m(th), sm)
        theta[name] = th
        lin[name] = m
        at[name] = p
        aff[name] = about(m, j, p)
    return aff, theta


def fk(family, pack, s):
    return fk_full(family, pack, s)[0]


def attach_bind(family, pack, name):
    """An attach point at bind, pack px: o + along * lx * ax + across * ly * perp of its bone's
    frame, perp = (-ax.y, ax.x). None when the bone is not in the pack."""
    spec = family["attach"][name]
    fr = pack["frames"].get(spec["bone"])
    if fr is None:
        return None
    ax = (float(fr["ax"][0]), float(fr["ax"][1]))
    a = float(spec["at"][0]) * float(fr["lx"])
    c = float(spec["at"][1]) * float(fr["ly"])
    return (float(fr["o"][0]) + a * ax[0] - c * ax[1], float(fr["o"][1]) + a * ax[1] + c * ax[0])


def attach_point(family, pack, affines, name):
    """(point, heading degrees) of a family attach point under `affines`. The heading is the
    bone's accumulated rotation, read back from its affine (the turn of the frame axis)."""
    spec = family["attach"][name]
    bone = spec["bone"]
    q = attach_bind(family, pack, name)
    if q is None or bone not in affines:
        return None, 0.0
    a = affines[bone]
    fr = pack["frames"][bone]
    v = apply_m(a, (float(fr["ax"][0]), float(fr["ax"][1])))
    heading = math.degrees(math.atan2(v[1], v[0])) - axis_angle(fr)
    heading = (heading + 180.0) % 360.0 - 180.0
    return apply(a, q), heading


def tip(pack, affines, bone):
    """The far end of a bone's frame (o + lx * ax) under `affines`."""
    fr = pack["frames"][bone]
    return apply(affines[bone], (float(fr["o"][0]) + float(fr["lx"]) * float(fr["ax"][0]),
                                 float(fr["o"][1]) + float(fr["lx"]) * float(fr["ax"][1])))


# ---------------------------------------------------------------------------- fixture

FIXTURE_TIMES = 9
SYNTH_FULL = {
    "unit": 40.0,
    "frames": {
        "root": {"o": [100, 200], "ax": [0, 1], "lx": 80, "ly": 40},
        "hips": {"o": [100, 200], "ax": [0, -1], "lx": 90, "ly": 42},
        "chest": {"o": [100, 200], "ax": [0, 1], "lx": 70, "ly": 44},
        "neck": {"o": [100, 270], "ax": [0, 1], "lx": 50, "ly": 20},
        "head": {"o": [102, 320], "ax": [0.6, 0.8], "lx": 60, "ly": 22},
        "jaw": {"o": [120, 344], "ax": [0.6, 0.8], "lx": 24, "ly": 8},
        "tail_1": {"o": [100, 110], "ax": [0, -1], "lx": 30, "ly": 10},
        "tail_2": {"o": [100, 80], "ax": [-0.6, -0.8], "lx": 30, "ly": 9},
        "tail_3": {"o": [82, 56], "ax": [-1, 0], "lx": 30, "ly": 8},
        "leg_fl": {"o": [70, 250], "ax": [-0.6, 0.8], "lx": 50, "ly": 8},
        "leg_fr": {"o": [130, 250], "ax": [0.6, 0.8], "lx": 50, "ly": 8},
        "leg_rl": {"o": [70, 130], "ax": [-0.8, 0.6], "lx": 55, "ly": 9},
        "leg_rr": {"o": [130, 130], "ax": [0.8, 0.6], "lx": 55, "ly": 9}}}
SYNTH_NO_TAIL = {"unit": 40.0, "frames": {k: v for k, v in SYNTH_FULL["frames"].items()
                                          if not k.startswith("tail") and k not in ("neck", "jaw")}}
SYNTH_SAMPLES = (
    {"rot": {"root": 20, "chest": -20, "neck": 20, "head": 30, "hips": 20, "tail_1": 40, "tail_2": 40, "tail_3": -40,
             "leg_fl": 40, "leg_rr": -40},
     "pos": {"root": [0.6, -0.6], "head": [0.25, 0.6], "leg_fl": [-0.6, 0.3], "leg_rr": [0.1, -0.6]},
     "scale": {"root": [1.1, 0.9], "chest": [1.4, 0.7], "hips": [0.7, 1.4], "neck": [1.2, 0.8],
               "head": [0.7, 1.4], "tail_1": [1.4, 1.4], "leg_fl": [0.7, 1.0], "leg_rr": [1.4, 0.7]}},
    {"rot": {"root": -13.5, "hips": 7.25, "tail_1": -11, "tail_2": 17, "tail_3": 23},
     "pos": {"root": [-0.2, 0.1]}, "scale": {"hips": [1.2, 1.0]}},
    {"rot": {"head": -30}, "pos": {"head": [0.0, 0.3]}, "scale": {"head": [1.06, 1.02], "chest": [1.05, 0.98]}},
    {"rot": {"head": 12, "jaw": -10}, "pos": {"jaw": [0.05, 0.48]}, "scale": {"jaw": [1.0, 1.12]}},
)


def _r(v, nd=6):
    v = round(float(v), nd)
    return 0.0 if v == 0 else v


def _sample_out(s):
    return {"rot": {c: _r(v) for c, v in s["rot"].items()},
            "pos": {c: [_r(v[0]), _r(v[1])] for c, v in s["pos"].items()},
            "scale": {c: [_r(v[0]), _r(v[1])] for c, v in s["scale"].items()}}


def _affines_out(aff):
    return {n: [_r(x) for x in a] for n, a in aff.items()}


def fixture_times(clip):
    """9 times: before 0, the clip in sevenths-ish steps, past the end."""
    length = float(clip["length"])
    return [-0.1] + [round(length * i / 6.0, 6) for i in range(7)] + [round(length + 0.13, 6)]


def build_fixture(family_name="quadruped"):
    family = load_family(family_name)
    clips = load_clips(family_name)
    packs = [(p, v) for p, v in list_packs() if load_pack(p, v)["family"] == family_name]
    names = sorted(clips["clips"])
    fx = {"version": 2, "key": "creature_tree", "tol": 1e-6, "family": family_name,
          "family_sha": file_sha(family_path(family_name)),
          "packs": ["%s/%s" % pv for pv in packs], "clips": names}
    synth = {"synth_full": SYNTH_FULL, "synth_no_tail": SYNTH_NO_TAIL}
    fx["synth"] = [{"pack": k, "unit": v["unit"], "frames": v["frames"]} for k, v in synth.items()]
    fx["resolve"] = [{"pack": "%s/%s" % pv, "bones": resolve(family, load_pack(*pv)["frames"])} for pv in packs]
    fx["resolve"] += [{"pack": k, "bones": resolve(family, v["frames"])} for k, v in synth.items()]
    keysets = ([[0, 0], [0.2, 10, "smooth"], [0.5, -4], [1.0, 2, "smooth"]],
               [[0.1, 1, 2], [0.4, -1, 0.5, "smooth"], [0.9, 0, 0]])
    fx["keys"] = []
    for keys in keysets:
        n = 1 if len(keys[0]) == 2 else 2
        for t in (-1.0, 0.0, 0.05, 0.1, 0.2, 0.33, 0.4, 0.5, 0.77, 0.9, 1.0, 3.0):
            fx["keys"].append({"keys": keys, "t": t, "n": n, "v": [_r(x) for x in key_value(keys, t, n)]})
    fx["sample"] = []
    fx["fk"] = []
    fx["attach"] = []
    for name in names:
        for t in fixture_times(clips["clips"][name]):
            s = sample(clips, name, t)
            fx["sample"].append({"clip": name, "t": t, "sample": _sample_out(s)})
            for pv in packs:
                pack = load_pack(*pv)
                aff = fk(family, pack, s)
                fx["fk"].append({"pack": "%s/%s" % pv, "clip": name, "t": t, "affines": _affines_out(aff)})
                for an in sorted(family.get("attach", {})):
                    pt, hd = attach_point(family, pack, aff, an)
                    if pt is not None:
                        fx["attach"].append({"pack": "%s/%s" % pv, "clip": name, "t": t, "name": an,
                                             "point": [_r(pt[0], 5), _r(pt[1], 5)], "heading": _r(hd)})
    fx["fk_synth"] = []
    for k, v in synth.items():
        for s in SYNTH_SAMPLES:
            fx["fk_synth"].append({"pack": k, "sample": s, "affines": _affines_out(fk(family, v, s))})
    fx["blend"] = []
    if "idle" in names and "walk" in names:
        for at, bt in ((0.8, 0.15), (2.1, 0.55)):
            for w in (0.0, 0.3, 1.0):
                fx["blend"].append({"a": "idle", "a_t": at, "b": "walk", "b_t": bt, "w": w,
                                    "sample": _sample_out(blend(sample(clips, "idle", at), sample(clips, "walk", bt), w))})
    fx["add_twist_min"] = ADD_TWIST_MIN
    fx["add"] = []
    for name in names:
        if not additive(clips, name):
            continue
        for base, bt in (("idle", 0.8), ("walk", 0.3)):
            if base not in names:
                continue
            for t in (0.06, 0.11, 0.3):
                for push in ([0.0, -1.0], [1.0, 0.0], [-0.6, 0.8], [0.0, 0.0]):
                    for k in (1.0, 0.5):
                        out = add(sample(clips, base, bt), clips, name, t, push, k)
                        fx["add"].append({"clip": name, "base": base, "base_t": bt, "t": t, "push": push, "k": k,
                                          "sample": _sample_out(out)})
    fx["mirror"] = []
    for s in list(SYNTH_SAMPLES) + ([sample(clips, "walk", 0.15)] if "walk" in names else []):
        s = _sample_out(copy_sample(s))
        fx["mirror"].append({"sample": s, "out": _sample_out(mirror(s, family))})
    fx["phase"] = []
    if "bite" in names:
        bite = clips["clips"]["bite"]
        for state in (PHASE_IDLE, PHASE_WINDUP, PHASE_STRIKE, PHASE_RECOVERY):
            for p in (-0.2, 0.0, 0.25, 0.5, 0.75, 1.0, 1.4):
                fx["phase"].append({"clip": "bite", "state": state, "progress": p,
                                    "t": _r(phase_time(bite.get("marks", {}), float(bite["length"]), state, p))})
    return fx


def fixture_text(fx):
    """One case per line: diffs stay readable."""
    lines = ["{"]
    keys = list(fx)
    for i, k in enumerate(keys):
        v = fx[k]
        tail = "," if i < len(keys) - 1 else ""
        if isinstance(v, list) and v and isinstance(v[0], (dict, list)):
            lines.append(' "%s": [' % k)
            for j, case in enumerate(v):
                lines.append("  " + json.dumps(case, separators=(",", ":")) + ("," if j < len(v) - 1 else ""))
            lines.append(" ]" + tail)
        else:
            lines.append(' "%s": %s%s' % (k, json.dumps(v), tail))
    lines.append("}")
    return "\n".join(lines) + "\n"


def export_fixture():
    fx = build_fixture()
    write_text(FIXTURE, fixture_text(fx))
    print("wrote %s: %s" % (rel(FIXTURE),
                            ", ".join("%s=%d" % (k, len(v)) for k, v in fx.items() if isinstance(v, list))))
    return 0


def main(argv):
    if len(argv) >= 1 and argv[0] == "export-fixture":
        return export_fixture()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
