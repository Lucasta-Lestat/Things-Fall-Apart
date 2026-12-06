"""Rig2 pose maths: the REFERENCE sampler and forward kinematics
(docs/design/rig2_animation.md sections 2.1, 3, 4.3 and 5).

Characters/rig2/rig_pose.gd (RigPose) is a line-for-line twin of this file, the way
RigFit mirrors core.py. tests/rig2_pose_test holds the twin to the fixture written by

    python -m tools.rigkit.pose export-fixture

Change one file, change the other, re-export the fixture.

SPACE   pack pixels (the coordinates race.json frames are stored in). +Y is down and is
        the character's front; a positive angle turns clockwise on screen (Godot 2D).
SAMPLE  what a clip yields at a time t, and what blend / ik_arm / fk take:
            {"rot":   {channel: degrees}     ROT_CHANNELS
             "elev":  {channel: degrees}     ELEV_CHANNELS (out-of-plane arm elevation)
             "pos":   {channel: [x, y]}      POS_CHANNELS, in units of torso.lx
             "scale": {"torso": [sx, sy]}
             "arm_scale": {side: k}}         optional; set by ik_arm
        sample(), rest_sample() and zero_sample() always fill every channel.
AFFINE  a 6-tuple (xx, xy, yx, yy, ox, oy): Godot's Transform2D(x, y, origin). A point
        maps to (xx*px + yx*py + ox, xy*px + yy*py + oy).
"""
import json
import math
import os
import sys

from . import core

SIDES = ("l", "r")
ARM_PARTS = ("upperarm", "forearm", "hand")
ROT_CHANNELS = ("upperarm_l", "forearm_l", "hand_l", "upperarm_r", "forearm_r", "hand_r", "head", "torso")
ELEV_CHANNELS = ("upperarm_l", "forearm_l", "upperarm_r", "forearm_r")
POS_CHANNELS = ("root", "head", "foot_l", "foot_r")
# The 15 posed frames (design 2.1). Every other frame resolves to one of them.
POSED = ("torso", "head",
         "upperarm_l", "forearm_l", "hand_l", "shoulder_l", "elbow_l", "foot_l",
         "upperarm_r", "forearm_r", "hand_r", "shoulder_r", "elbow_r", "foot_r")
ALIASES = {"back": "torso", "head_full": "head"}

K_FLOOR = 0.15  # an arm seen end-on never thins below this share of its length
IK_REACH_K = 0.82  # an IK'd arm is drawn at this uniform scale instead of foreshortened
IK_BEND = {"l": 1.0, "r": -1.0}  # elbow bend sign per side (CharacterRig.gd _ik_bend)
IK_MARGIN = 0.01  # px the target is kept inside the reachable ring

# AttackAnimator.AttackState (Weapons/attack_animator.gd); phase_time takes these.
PHASE_IDLE = 0
PHASE_WINDUP = 1
PHASE_STRIKE = 2
PHASE_RECOVERY = 3
NO_PHASE = -1.0  # phase_time's answer for any other state: the action layer blends out


# --------------------------------------------------------------- 2x2 and affine helpers

def rot_m(deg):
    """R(a) as (xx, xy, yx, yy)."""
    a = math.radians(deg)
    c = math.cos(a)
    s = math.sin(a)
    return (c, s, -s, c)


def mul_m(a, b):
    """a * b for 2x2 matrices stored by columns."""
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


def identity():
    return (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)


def axis_angle(frame):
    """alpha_x in degrees: the direction of a frame's `ax`."""
    return math.degrees(math.atan2(frame["ax"][1], frame["ax"][0]))


def foreshorten_m(frame, elev_deg, arm_scale):
    """A_x = arm_scale * R(alpha) * diag(k, 1) * R(-alpha), k = max(cos(elev), K_FLOOR).
    ik_arm sets elev 0 and arm_scale reach_k, which makes this reach_k * identity (design 3,
    IK); keeping both factors lets an IK ramp blend without a jump."""
    k = max(math.cos(math.radians(elev_deg)), K_FLOOR)
    al = axis_angle(frame)
    m = mul_m(mul_m(rot_m(al), (k, 0.0, 0.0, 1.0)), rot_m(-al))
    return (m[0] * arm_scale, m[1] * arm_scale, m[2] * arm_scale, m[3] * arm_scale)


def near_angle(deg, ref):
    """`deg` plus the whole turns that bring it closest to `ref`."""
    return deg - 360.0 * math.floor((deg - ref) / 360.0 + 0.5)


# --------------------------------------------------------------------------- samples

def zero_sample():
    """The bind pose: fk() of this is the identity for every frame."""
    return {"rot": {c: 0.0 for c in ROT_CHANNELS},
            "elev": {c: 0.0 for c in ELEV_CHANNELS},
            "pos": {c: [0.0, 0.0] for c in POS_CHANNELS},
            "scale": {"torso": [1.0, 1.0]}}


def rest_sample(clips):
    """Arms at clips.json `rest`, everything else zero."""
    out = zero_sample()
    rest = clips.get("rest", {})
    for c in ROT_CHANNELS:
        out["rot"][c] = float(rest.get("rot", {}).get(c, 0.0))
    for c in ELEV_CHANNELS:
        out["elev"][c] = float(rest.get("elev", {}).get(c, 0.0))
    return out


def copy_sample(s):
    out = {"rot": dict(s["rot"]), "elev": dict(s["elev"]),
           "pos": {c: [v[0], v[1]] for c, v in s["pos"].items()},
           "scale": {c: [v[0], v[1]] for c, v in s["scale"].items()}}
    if "arm_scale" in s:
        out["arm_scale"] = dict(s["arm_scale"])
    return out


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


def sample(clips, name, t):
    """The sample of clip `name` at `t` seconds. A channel the clip does not drive takes the
    rest value (arms) or zero (everything else). An unknown clip is the rest sample."""
    out = rest_sample(clips)
    clip = clips.get("clips", {}).get(name)
    if clip is None:
        return out
    tt = clip_time(clip, t)
    for c, keys in clip.get("rot", {}).items():
        out["rot"][c] = key_value(keys, tt, 1)[0]
    for c, keys in clip.get("elev", {}).items():
        out["elev"][c] = key_value(keys, tt, 1)[0]
    for c, keys in clip.get("pos", {}).items():
        out["pos"][c] = key_value(keys, tt, 2)
    for c, keys in clip.get("scale", {}).items():
        out["scale"][c] = key_value(keys, tt, 2)
    return out


def blend(a, b, w):
    """a toward b by w, per channel, in sample space (never matrices). A channel missing on one
    side counts as zero (scale and arm_scale: one)."""
    out = {"rot": {}, "elev": {}, "pos": {}, "scale": {}}
    for group in ("rot", "elev"):
        for c in list(a[group]) + [c for c in b[group] if c not in a[group]]:
            va = float(a[group].get(c, 0.0))
            vb = float(b[group].get(c, 0.0))
            out[group][c] = va + (vb - va) * w
    for group, default in (("pos", 0.0), ("scale", 1.0)):
        for c in list(a[group]) + [c for c in b[group] if c not in a[group]]:
            va = a[group].get(c, [default, default])
            vb = b[group].get(c, [default, default])
            out[group][c] = [va[0] + (vb[0] - va[0]) * w, va[1] + (vb[1] - va[1]) * w]
    sa = a.get("arm_scale", {})
    sb = b.get("arm_scale", {})
    if sa or sb:
        out["arm_scale"] = {}
        for side in SIDES:
            if side in sa or side in sb:
                va = float(sa.get(side, 1.0))
                vb = float(sb.get(side, 1.0))
                out["arm_scale"][side] = va + (vb - va) * w
    return out


# ------------------------------------------------------------------------------- fk

def torso_affine(frames, s):
    """Steps 1-2: M_torso(p) = J_torso + root + R(rot.torso) * diag(scale.torso) * (p - J_torso)."""
    tor = frames["torso"]
    lx = float(tor["lx"])
    jt = (float(tor["o"][0]), float(tor["o"][1]))
    root = s["pos"].get("root", [0.0, 0.0])
    sc = s["scale"].get("torso", [1.0, 1.0])
    lt = mul_m(rot_m(float(s["rot"].get("torso", 0.0))), (float(sc[0]), 0.0, 0.0, float(sc[1])))
    return about(lt, jt, (jt[0] + root[0] * lx, jt[1] + root[1] * lx))


def has_arm(frames, side):
    return ("upperarm_" + side) in frames and ("forearm_" + side) in frames and ("hand_" + side) in frames


def fk(frames, s):
    """{posed frame name: affine} for the posed frames this pack has (design 3, steps 1-9).
    With zero_sample() every affine is the identity."""
    out = {}
    tor = frames["torso"]
    lx = float(tor["lx"])
    rot = s["rot"]
    elev = s["elev"]
    pos = s["pos"]
    rt = float(rot.get("torso", 0.0))
    root = pos.get("root", [0.0, 0.0])
    root_px = (root[0] * lx, root[1] * lx)
    m_torso = torso_affine(frames, s)
    out["torso"] = m_torso
    arm_scale = s.get("arm_scale", {})
    for side in SIDES:
        if not has_arm(frames, side):
            continue
        nu = "upperarm_" + side
        nf = "forearm_" + side
        nh = "hand_" + side
        fu = frames[nu]
        ff = frames[nf]
        fh = frames[nh]
        ju = (float(fu["o"][0]), float(fu["o"][1]))
        jf = (float(ff["o"][0]), float(ff["o"][1]))
        jh = (float(fh["o"][0]), float(fh["o"][1]))
        # 3. cumulative angles
        th_u = rt + float(rot.get(nu, 0.0))
        th_f = th_u + float(rot.get(nf, 0.0))
        th_h = th_f + float(rot.get(nh, 0.0))
        # 4. linear parts
        k_arm = float(arm_scale.get(side, 1.0))
        l_u = mul_m(rot_m(th_u), foreshorten_m(fu, float(elev.get(nu, 0.0)), k_arm))
        l_f = mul_m(rot_m(th_f), foreshorten_m(ff, float(elev.get(nf, 0.0)), k_arm))
        l_h = rot_m(th_h)
        # 5. posed joints
        p_u = apply(m_torso, ju)
        d_f = apply_m(l_u, (jf[0] - ju[0], jf[1] - ju[1]))
        p_f = (p_u[0] + d_f[0], p_u[1] + d_f[1])
        d_h = apply_m(l_f, (jh[0] - jf[0], jh[1] - jf[1]))
        p_h = (p_f[0] + d_h[0], p_f[1] + d_h[1])
        # 6. part transforms
        out[nu] = about(l_u, ju, p_u)
        out[nf] = about(l_f, jf, p_f)
        out[nh] = about(l_h, jh, p_h)
        # 7. joint patches: at the joint, turned by the mean angle, never squashed
        out["shoulder_" + side] = about(rot_m((rt + th_u) * 0.5), ju, p_u)
        out["elbow_" + side] = about(rot_m((th_u + th_f) * 0.5), jf, p_f)
    # 8. head
    if "head" in frames:
        fhd = frames["head"]
        jhd = (float(fhd["o"][0]), float(fhd["o"][1]))
        ph = apply(m_torso, jhd)
        hp = pos.get("head", [0.0, 0.0])
        out["head"] = about(rot_m(rt + float(rot.get("head", 0.0))), jhd,
                            (ph[0] + hp[0] * lx, ph[1] + hp[1] * lx))
    # 9. feet: translate only
    for side in SIDES:
        nft = "foot_" + side
        if nft in frames:
            fp = pos.get(nft, [0.0, 0.0])
            out[nft] = (1.0, 0.0, 0.0, 1.0, root_px[0] + fp[0] * lx, root_px[1] + fp[1] * lx)
    return out


def chain_length(frames, side):
    """Bind length shoulder -> elbow -> wrist, pack px."""
    ju = frames["upperarm_" + side]["o"]
    jf = frames["forearm_" + side]["o"]
    jh = frames["hand_" + side]["o"]
    return math.hypot(jf[0] - ju[0], jf[1] - ju[1]) + math.hypot(jh[0] - jf[0], jh[1] - jf[1])


# ------------------------------------------------------------------------------- ik

def ik_arm(frames, s, side, target, reach_k=IK_REACH_K):
    """`s` with one arm's three rotations replaced so the wrist (hand origin) lands on `target`
    (pack px), its elevations 0 and arm_scale[side] = reach_k. Analytic two-joint solve on the
    bind lengths times reach_k; a target outside the reachable ring is pulled onto it. The hand
    continues the forearm (rot 0). Angles are unwrapped next to the incoming pose, so blending
    from it takes the short way round."""
    out = copy_sample(s)
    if not has_arm(frames, side):
        return out
    nu = "upperarm_" + side
    nf = "forearm_" + side
    nh = "hand_" + side
    ju = (float(frames[nu]["o"][0]), float(frames[nu]["o"][1]))
    jf = (float(frames[nf]["o"][0]), float(frames[nf]["o"][1]))
    jh = (float(frames[nh]["o"][0]), float(frames[nh]["o"][1]))
    bu = (jf[0] - ju[0], jf[1] - ju[1])
    bf = (jh[0] - jf[0], jh[1] - jf[1])
    l1 = math.hypot(bu[0], bu[1]) * reach_k
    l2 = math.hypot(bf[0], bf[1]) * reach_k
    if l1 <= 0.0 or l2 <= 0.0:
        return out
    a_up = math.atan2(bu[1], bu[0])
    a_fo = math.atan2(bf[1], bf[0])
    origin = apply(torso_affine(frames, s), ju)
    to_t = (target[0] - origin[0], target[1] - origin[1])
    dist = math.hypot(to_t[0], to_t[1])
    d = min(max(dist, abs(l1 - l2) + IK_MARGIN), l1 + l2 - IK_MARGIN)
    base = math.atan2(to_t[1], to_t[0]) if dist > 1e-9 else 0.0
    goal = (origin[0] + math.cos(base) * d, origin[1] + math.sin(base) * d)
    cos_sh = min(max((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0), 1.0)
    up_axis = base - IK_BEND[side] * math.acos(cos_sh)
    elbow = (origin[0] + math.cos(up_axis) * l1, origin[1] + math.sin(up_axis) * l1)
    fo_axis = math.atan2(goal[1] - elbow[1], goal[0] - elbow[0])
    rt = float(s["rot"].get("torso", 0.0))
    was_u = rt + float(s["rot"].get(nu, 0.0))
    was_f = was_u + float(s["rot"].get(nf, 0.0))
    th_u = near_angle(math.degrees(up_axis - a_up), was_u)
    th_f = near_angle(math.degrees(fo_axis - a_fo), was_f)
    out["rot"][nu] = th_u - rt
    out["rot"][nf] = th_f - th_u
    out["rot"][nh] = 0.0
    out["elev"][nu] = 0.0
    out["elev"][nf] = 0.0
    scales = dict(out.get("arm_scale", {}))
    scales[side] = reach_k
    out["arm_scale"] = scales
    return out


# -------------------------------------------------------------------- frames, phases

def resolve_frame(skeleton, name):
    """The posed frame a frame name moves with: itself, an alias (back -> torso, head_full ->
    head), or the first posed name up the skeleton's `bones` table. Anything else: torso."""
    bones = skeleton.get("bones", {})
    cur = name
    for _ in range(16):
        if cur in ALIASES:
            cur = ALIASES[cur]
        if cur in POSED:
            return cur
        parent = bones.get(cur)
        if parent is None:
            break
        cur = parent
    return "torso"


def phase_time(marks, length, state, progress):
    """Clip seconds for an AttackAnimator phase (design 5, phase-locked action layer).
    WINDUP p -> [0, windup_end]; STRIKE p in [0, .5] -> [windup_end, hit], [.5, 1] -> [hit,
    strike_end]; RECOVERY p -> [strike_end, length]. Any other state: NO_PHASE."""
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


# ---------------------------------------------------------------------------- clips

CLIPS_JSON = os.path.join(core.RIGS, "clips", "clips.json")


def load_clips():
    return core.load_json(CLIPS_JSON)


# -------------------------------------------------------------------------- fixture

FIXTURE = os.path.join(core.ROOT, "tests", "fixtures", "rig2_pose_fixture.json")
FIXTURE_RACES = ("orc", "human", "halfling_female", "naga_female", "dwarf_male", "kobold_female")
FIXTURE_TIMES = 9
# AttackAnimator._configure durations (windup, strike, recovery) for its five damage branches
PHASE_DURATIONS = ((0.18, 0.10, 0.22), (0.22, 0.06, 0.25), (0.28, 0.08, 0.30),
                   (0.35, 0.05, 0.25), (0.20, 0.06, 0.20))
ATTACK_CLIPS = ("swing_right", "swing_left", "thrust")


def _r(v, nd=6):
    return round(float(v), nd)


def _sample_out(s):
    out = {"rot": {c: _r(v) for c, v in s["rot"].items()},
           "elev": {c: _r(v) for c, v in s["elev"].items()},
           "pos": {c: [_r(v[0], 7), _r(v[1], 7)] for c, v in s["pos"].items()},
           "scale": {c: [_r(v[0], 7), _r(v[1], 7)] for c, v in s["scale"].items()}}
    if "arm_scale" in s:
        out["arm_scale"] = {c: _r(v, 7) for c, v in s["arm_scale"].items()}
    return out


def _affines_out(aff):
    return {n: [_r(a[0], 8), _r(a[1], 8), _r(a[2], 8), _r(a[3], 8), _r(a[4], 5), _r(a[5], 5)]
            for n, a in aff.items()}


def _synthetic_samples(clips):
    out = []
    s = rest_sample(clips)
    for c in ELEV_CHANNELS:
        s["elev"][c] = 88.0  # cos = 0.035: under the floor
    out.append(s)
    s = rest_sample(clips)
    s["elev"]["upperarm_r"] = 90.0
    s["elev"]["forearm_l"] = 81.5  # cos = 0.148, just under; upperarm_l 63 stays above
    s["pos"]["head"] = [0.125, -0.25]
    s["rot"]["head"] = 17.0
    out.append(s)
    s = zero_sample()
    s["rot"]["torso"] = 25.0
    s["scale"]["torso"] = [1.0625, 0.9375]
    s["pos"]["root"] = [-0.25, 0.375]
    s["pos"]["foot_l"] = [0.125, -0.5]
    s["pos"]["foot_r"] = [-0.0625, 0.25]
    out.append(s)
    s = sample(clips, "walk", 0.3)
    s["rot"].update({"upperarm_l": -170.0, "forearm_l": 95.0, "hand_l": -40.0,
                     "upperarm_r": 200.0, "forearm_r": -120.0, "hand_r": 55.0, "torso": -33.0, "head": 41.0})
    out.append(s)
    s = sample(clips, "idle", 1.4)
    s["arm_scale"] = {"l": 0.75, "r": 0.875}  # mid-ramp IK: uniform scale on top of elevation
    out.append(s)
    return out


def build_fixture():
    clips = load_clips()
    skel = core.skeleton()
    names = list(clips["clips"])
    fx = {"version": 1, "races": list(FIXTURE_RACES), "clips": names,
          "sample": [], "fk": [], "pose": [], "blend": [], "ik": [], "phase": [], "resolve": []}

    # sample(): every clip at 9 even times, plus wraps and clamps outside [0, length]
    for name in names:
        length = float(clips["clips"][name]["length"])
        times = [length * i / (FIXTURE_TIMES - 1) for i in range(FIXTURE_TIMES)]
        times += [-0.37 * length, 1.37 * length, 2.5 * length, 0.0123, length - 0.0123]
        for t in times:
            fx["sample"].append({"clip": name, "t": _r(t, 9), "sample": _sample_out(sample(clips, name, _r(t, 9)))})
    fx["sample"].append({"clip": "no_such_clip", "t": 0.5, "sample": _sample_out(sample(clips, "no_such_clip", 0.5))})

    # fk(): races x clips x 9 times
    for race in FIXTURE_RACES:
        frames = core.load_race(race)["frames"]
        for name in names:
            length = float(clips["clips"][name]["length"])
            for i in range(FIXTURE_TIMES):
                t = _r(length * i / (FIXTURE_TIMES - 1), 9)
                fx["fk"].append({"race": race, "clip": name, "t": t,
                                 "affines": _affines_out(fk(frames, sample(clips, name, t)))})

    # fk() on hand-made samples: what no M1 clip drives (the k floor, a head offset, an
    # uneven torso scale, large turns, arm_scale with elevation)
    for race in FIXTURE_RACES:
        frames = core.load_race(race)["frames"]
        for i, s in enumerate(_synthetic_samples(clips)):
            fx["pose"].append({"race": race, "n": i, "sample": _sample_out(s),
                               "affines": _affines_out(fk(frames, s))})

    # blend(): pairs of clip samples, the rest pose and an IK'd sample (arm_scale on one side)
    orc = core.load_race("orc")["frames"]
    pairs = [("idle", 0.7, "walk", 0.2), ("walk", 0.5, "swing_right", 0.32),
             ("swing_left", 0.15, "thrust", 0.3), ("idle", 2.1, "thrust", 0.16)]
    for ca, ta, cb, tb in pairs:
        for w in (0.0, 0.25, 0.5, 0.8, 1.0):
            fx["blend"].append({"a": [ca, ta], "b": [cb, tb], "ik": False, "w": w,
                                "sample": _sample_out(blend(sample(clips, ca, ta), sample(clips, cb, tb), w))})
    for w in (0.0, 0.3, 1.0):
        base = sample(clips, "idle", 0.7)
        aimed = ik_arm(orc, base, "r", [700.0, 300.0])
        fx["blend"].append({"a": ["idle", 0.7], "b": ["idle", 0.7], "ik": True, "ik_side": "r",
                            "ik_target": [700.0, 300.0], "w": w,
                            "sample": _sample_out(blend(base, aimed, w)),
                            "affines": _affines_out(fk(orc, blend(base, aimed, w)))})

    # ik_arm(): targets inside, at and beyond reach and closer than the inner ring, both sides
    for race in FIXTURE_RACES:
        frames = core.load_race(race)["frames"]
        for clip, t in (("idle", 0.7), ("walk", 0.2), ("swing_right", 0.32)):
            base = sample(clips, clip, t)
            for side in SIDES:
                ju = frames["upperarm_" + side]["o"]
                origin = apply(torso_affine(frames, base), (float(ju[0]), float(ju[1])))
                reach = chain_length(frames, side) * IK_REACH_K
                out_sign = -1.0 if side == "l" else 1.0
                for kind, share, ang in (("inside", 0.6, 90.0), ("inside", 0.85, 90.0 - out_sign * 50.0),
                                         ("inside", 0.45, 90.0 + out_sign * 35.0), ("inside", 0.7, -90.0),
                                         ("at", 1.0, 70.0), ("beyond", 1.5, 100.0), ("beyond", 4.0, 0.0),
                                         ("close", 0.02, 90.0)):
                    # eighths of a pixel: exact in the engine's 32-bit Vector2
                    tgt = [round((origin[0] + math.cos(math.radians(ang)) * reach * share) * 8.0) / 8.0,
                           round((origin[1] + math.sin(math.radians(ang)) * reach * share) * 8.0) / 8.0]
                    solved = ik_arm(frames, base, side, tgt)
                    aff = fk(frames, solved)
                    hand = apply(aff["hand_" + side], frames["hand_" + side]["o"])
                    fx["ik"].append({"race": race, "clip": clip, "t": t, "side": side, "kind": kind,
                                     "target": tgt, "reach": _r(reach, 4),
                                     "sample": _sample_out(solved),
                                     "hand": [_r(hand[0], 5), _r(hand[1], 5)],
                                     "affines": _affines_out({n: aff[n] for n in (
                                         "upperarm_" + side, "forearm_" + side, "hand_" + side,
                                         "shoulder_" + side, "elbow_" + side)})})

    # phase_time(): each attack clip walked through the three phases at 60 fps for the five
    # damage types' durations, as AttackAnimator reports them (progress = timer / duration)
    for name in ATTACK_CLIPS:
        clip = clips["clips"][name]
        for durs in PHASE_DURATIONS:
            for state, dur in zip((PHASE_WINDUP, PHASE_STRIKE, PHASE_RECOVERY), durs):
                steps = int(math.ceil(dur * 60.0))
                for i in range(steps + 1):
                    p = _r(min(i / 60.0 / dur, 1.0), 9)
                    fx["phase"].append({"clip": name, "state": state, "progress": p,
                                        "t": _r(phase_time(clip["marks"], float(clip["length"]), state, p), 9)})
        for state in (PHASE_IDLE, 4, 5, 6):
            fx["phase"].append({"clip": name, "state": state, "progress": 0.5,
                                "t": phase_time(clip["marks"], float(clip["length"]), state, 0.5)})
        for state, p in ((PHASE_WINDUP, -0.2), (PHASE_STRIKE, 0.5), (PHASE_RECOVERY, 1.7)):
            fx["phase"].append({"clip": name, "state": state, "progress": p,
                                "t": _r(phase_time(clip["marks"], float(clip["length"]), state, p), 9)})

    # resolve_frame(): every skeleton frame and bone name, the aliases, and unknowns
    seen = []
    for n in list(skel["frames"]) + list(skel["bones"]) + list(POSED) + ["back", "head_full", "tail", ""]:
        if n not in seen:
            seen.append(n)
            fx["resolve"].append([n, resolve_frame(skel, n)])
    return fx


def export_fixture():
    fx = build_fixture()
    os.makedirs(os.path.dirname(FIXTURE), exist_ok=True)
    with open(FIXTURE, "w", encoding="utf-8", newline="\n") as f:
        # one case per line: diffs stay readable and the file stays small
        f.write("{\n")
        keys = list(fx)
        for i, k in enumerate(keys):
            v = fx[k]
            tail = "," if i < len(keys) - 1 else ""
            if isinstance(v, list) and v and isinstance(v[0], (dict, list)):
                f.write(' "%s": [\n' % k)
                for j, case in enumerate(v):
                    f.write("  " + json.dumps(case, separators=(",", ":")) + ("," if j < len(v) - 1 else "") + "\n")
                f.write(" ]" + tail + "\n")
            else:
                f.write(' "%s": %s%s\n' % (k, json.dumps(v), tail))
        f.write("}\n")
    print("wrote %s: %s" % (os.path.relpath(FIXTURE, core.ROOT).replace("\\", "/"),
                            ", ".join("%s=%d" % (k, len(fx[k])) for k in ("sample", "fk", "pose", "blend", "ik", "phase", "resolve"))))
    return 0


def main(argv):
    if len(argv) >= 1 and argv[0] == "export-fixture":
        return export_fixture()
    print(__doc__)
    print("usage: python -m tools.rigkit.pose export-fixture")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
