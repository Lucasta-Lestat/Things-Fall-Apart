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
# AttackAnimator.AttackState's cast states; cast_phase maps them onto WINDUP / STRIKE / RECOVERY
PHASE_CAST_WINDUP = 4
PHASE_CAST_RELEASE = 5
PHASE_CAST_RECOVERY = 6
CAST_CLIPS = ("cast", "cast_left", "cast_self")
KEEP_L = 1      # cast_keep bits: the arm channels of that side are kept (the other side's dropped)
KEEP_R = 2
KEEP_BOTH = 3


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


# ------------------------------------------------- foreshortened IK and the second hand
#
# A two-handed weapon (item.json hold.grip2) and a bow's string are worked by the OTHER
# hand, after the main arm is posed (docs/design/rig2_animation.md 5, layer 6):
#   main hand transform  ->  the second point in pack space  ->  IK of the off arm onto it.
# ik_arm_fs differs from ik_arm in how the arm shortens to reach a near point: not a
# uniform reach_k scale but ELEVATION (the arm comes out of the picture plane, k = cos),
# as the clips draw arms, so a solved arm meets a clip-posed one without a jump.

K_GOAL = 0.9            # the solved arm reaches its target at this share of its (foreshortened) length
SHARE_MIN_PX = 0.5      # pack px the off fist may miss its point by before the main hand helps
SHARE_RAMP_PX = 2.0     # the main hand's share ramps in over this much more miss (no pop)
SHARE_ITERS = 4         # at full share: main hand moves, off arm re-solved, at most this often
TWO_HAND_BEND = {"l": -1.0, "r": 1.0}   # elbow out, away from the body, reaching across to a weapon


def _fs_vec(frame, v, k):
    """foreshorten_m(frame, acos(k), 1) * v, written out (k >= K_FLOOR)."""
    al = math.radians(axis_angle(frame))
    c = math.cos(al)
    sn = math.sin(al)
    m00 = k * c * c + sn * sn
    m01 = (k - 1.0) * c * sn
    m11 = k * sn * sn + c * c
    return (m00 * v[0] + m01 * v[1], m01 * v[0] + m11 * v[1])


def _ik_fs(frames, s, side, target, k_goal, bend):
    """ik_arm_fs plus the solved cumulative forearm angle (degrees)."""
    out = copy_sample(s)
    if not has_arm(frames, side):
        return out, 0.0
    nu = "upperarm_" + side
    nf = "forearm_" + side
    nh = "hand_" + side
    ju = (float(frames[nu]["o"][0]), float(frames[nu]["o"][1]))
    jf = (float(frames[nf]["o"][0]), float(frames[nf]["o"][1]))
    jh = (float(frames[nh]["o"][0]), float(frames[nh]["o"][1]))
    bu = (jf[0] - ju[0], jf[1] - ju[1])
    bf = (jh[0] - jf[0], jh[1] - jf[1])
    full = math.hypot(bu[0], bu[1]) + math.hypot(bf[0], bf[1])
    if full <= 0.0:
        return out, 0.0
    origin = apply(torso_affine(frames, s), ju)
    to_t = (target[0] - origin[0], target[1] - origin[1])
    dist = math.hypot(to_t[0], to_t[1])
    k = min(max(dist / (k_goal * full), K_FLOOR), 1.0)
    vu = _fs_vec(frames[nu], bu, k)
    vf = _fs_vec(frames[nf], bf, k)
    l1 = math.hypot(vu[0], vu[1])
    l2 = math.hypot(vf[0], vf[1])
    a_up = math.atan2(vu[1], vu[0])
    a_fo = math.atan2(vf[1], vf[0])
    d = min(max(dist, abs(l1 - l2) + IK_MARGIN), l1 + l2 - IK_MARGIN)
    base = math.atan2(to_t[1], to_t[0]) if dist > 1e-9 else 0.0
    goal = (origin[0] + math.cos(base) * d, origin[1] + math.sin(base) * d)
    cos_sh = min(max((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0), 1.0)
    up_axis = base - bend * math.acos(cos_sh)
    elbow = (origin[0] + math.cos(up_axis) * l1, origin[1] + math.sin(up_axis) * l1)
    fo_axis = math.atan2(goal[1] - elbow[1], goal[0] - elbow[0])
    rt = float(s["rot"].get("torso", 0.0))
    was_u = rt + float(s["rot"].get(nu, 0.0))
    was_f = was_u + float(s["rot"].get(nf, 0.0))
    th_u = near_angle(math.degrees(up_axis - a_up), was_u)
    th_f = near_angle(math.degrees(fo_axis - a_fo), was_f)
    el = math.degrees(math.acos(k))
    out["rot"][nu] = th_u - rt
    out["rot"][nf] = th_f - th_u
    out["rot"][nh] = 0.0
    out["elev"][nu] = el
    out["elev"][nf] = el
    if side in out.get("arm_scale", {}):
        del out["arm_scale"][side]
        if not out["arm_scale"]:
            del out["arm_scale"]
    return out, th_f


def ik_arm_fs(frames, s, side, target, k_goal=K_GOAL, bend=None):
    """`s` with one arm solved so the wrist (hand origin) lands on `target` (pack px), the
    arm FORESHORTENED to reach: d = shoulder-to-target distance, k = clamp(d / (k_goal *
    bind chain length), K_FLOOR, 1), both elevations acos(k) (so FK draws each bone at
    k), the in-plane bone vectors those of fk at that elevation, then the analytic
    two-joint solve of ik_arm (same clamp, unwrap and margin) with elbow sign `bend`
    (default IK_BEND). Hand rotation 0; arm_scale of that side 1 (removed)."""
    return _ik_fs(frames, s, side, target, k_goal, IK_BEND[side] if bend is None else bend)[0]


def hand_onto(frames, s, side, point, heading_deg, centre_bind, dir_bind, bend):
    """`s` with the arm of `side` solved so that the rigid hand puts the bind point
    `centre_bind` (pack px) on `point` with the bind direction `dir_bind` turned to
    `heading_deg`: th_h = heading - angle(dir_bind); wrist = point - R(th_h) (centre_bind
    - J_hand); ik_arm_fs onto the wrist; hand rot = th_h - th_f, unwrapped next to the
    incoming hand rotation. Exact when the wrist is in reach."""
    nh = "hand_" + side
    if not has_arm(frames, side):
        return copy_sample(s)
    th_h = heading_deg - math.degrees(math.atan2(dir_bind[1], dir_bind[0]))
    jh = frames[nh]["o"]
    c = (float(centre_bind[0]) - float(jh[0]), float(centre_bind[1]) - float(jh[1]))
    rc = apply_m(rot_m(th_h), c)
    wrist = (point[0] - rc[0], point[1] - rc[1])
    out, th_f = _ik_fs(frames, s, side, wrist, K_GOAL, bend)
    out["rot"][nh] = near_angle(th_h - th_f, float(s["rot"].get(nh, 0.0)))
    return out


def _heading(aff, v):
    w = apply_m(aff, v)
    return math.degrees(math.atan2(w[1], w[0]))


def second_hand(frames, s, spec):
    """(sample, reached) for a second-hand spec (RigCharacter.two_hand_spec / bow_spec,
    core.two_hand_frames / string_frame; pack px, bind):
        {"main", "off": "l"/"r", "point", "heading": the second point and a bind
         direction carried by the MAIN hand, "off_centre", "off_dir": the off fist's
         centre and the bind direction it lines up with `heading`, "main_centre",
         "main_dir", "share": the main hand may move to help, "bend": the off elbow}
    1. Xm = the posed main hand; P = Xm * point; H = angle(Xm * heading).
    2. hand_onto(off, P, H).
    3. With `share`, when the off fist misses P by more than SHARE_MIN_PX, the main hand
       moves by the miss (hand_onto, same heading, IK_BEND) and the off arm is solved
       again. The move's weight ramps in over SHARE_RAMP_PX of miss (a sample-space blend,
       so the main arm does not jump from its clip pose to the solved one); at full
       weight the pair repeats, up to SHARE_ITERS times, while the miss is over
       SHARE_MIN_PX.
    `reached` = where the off fist centre ends up (pack px)."""
    main = spec["main"]
    off = spec["off"]
    xm = fk(frames, s)["hand_" + main]
    p = apply(xm, spec["point"])
    hd = _heading(xm, spec["heading"])
    out = hand_onto(frames, s, off, p, hd, spec["off_centre"], spec["off_dir"], spec["bend"])
    got = apply(fk(frames, out)["hand_" + off], spec["off_centre"])
    err = math.hypot(got[0] - p[0], got[1] - p[1])
    if spec.get("share") and err > SHARE_MIN_PX:
        w = min((err - SHARE_MIN_PX) / SHARE_RAMP_PX, 1.0)
        for _i in range(SHARE_ITERS if w >= 1.0 else 1):
            mc = apply(xm, spec["main_centre"])
            mh = _heading(xm, spec["main_dir"])
            moved = hand_onto(frames, out, main, (mc[0] + got[0] - p[0], mc[1] + got[1] - p[1]), mh,
                              spec["main_centre"], spec["main_dir"], IK_BEND[main])
            out = moved if w >= 1.0 else blend(out, moved, w)
            xm = fk(frames, out)["hand_" + main]
            p = apply(xm, spec["point"])
            hd = _heading(xm, spec["heading"])
            out = hand_onto(frames, out, off, p, hd, spec["off_centre"], spec["off_dir"], spec["bend"])
            got = apply(fk(frames, out)["hand_" + off], spec["off_centre"])
            if math.hypot(got[0] - p[0], got[1] - p[1]) <= SHARE_MIN_PX:
                break
    return out, got


# ------------------------------------------------------------- aux tracks, the layers

AUX_CHANNELS = ("reach", "hand", "string", "twang", "aim")
BOW_AIM_YAW_MAX = 30.0   # degrees the bow layer turns the torso toward the aim, at most
# the one-handed firearm shots (RigAnimator.GUN_CLIPS): their torso takes the bullet's aim yaw
# (gun_aim_target) by the clip's aux "aim"
GUN_CLIPS = ("shoot", "shoot_left")
GUN_AIM_MAX = 0.35       # rad: ProceduralCharacter._fire_ranged_async aims at the target only inside this


def gun_aim_target(facing_deg, tip, aim):
    """Degrees the bullet leaves off the facing (RigPose.gun_aim_target, the game's rule in
    ProceduralCharacter._fire_ranged_async): the angle of aim - tip minus the facing, wrapped
    to [-180, 180), when there is an aim point more than 1 px from the tip and that angle is
    under GUN_AIM_MAX rad; 0 (along the facing) otherwise. World space, degrees."""
    if aim is None:
        return 0.0
    dx, dy = float(aim[0]) - float(tip[0]), float(aim[1]) - float(tip[1])
    if math.hypot(dx, dy) <= 1.0:
        return 0.0
    a = wrap180(math.degrees(math.atan2(dy, dx)) - float(facing_deg))
    if abs(math.radians(a)) >= GUN_AIM_MAX:
        return 0.0
    return a


def aux_value(clips, name, channel, t, fallback=0.0):
    """A clip's aux track (clips.json "aux": reach / hand / string / twang) at clip time t;
    `fallback` when the clip or the channel is missing."""
    clip = clips.get("clips", {}).get(name)
    if clip is None:
        return fallback
    keys = clip.get("aux", {}).get(channel)
    if not keys:
        return fallback
    return key_value(keys, clip_time(clip, t), 1)[0]


def smooth(w):
    return w * w * (3.0 - 2.0 * w)


def side_kept(ch, keep):
    """False for an arm channel (upperarm_/forearm_/hand_ + l / r) of a side the `keep` bits
    (KEEP_L / KEEP_R) leave out; True for every other channel (torso, head, root, feet, scale)."""
    if keep is None or keep == KEEP_BOTH or not ch.startswith(("upperarm_", "forearm_", "hand_")):
        return True
    return bool(keep & (KEEP_L if ch.endswith("_l") else KEEP_R))


def kept_channels(clips, name, keep=None):
    """{group: [channels]} clip `name` drives, the arm channels of a side not in `keep` left
    out (RigAnimator.mask_slots_kept)."""
    clip = clips.get("clips", {}).get(name, {})
    return {g: [ch for ch in clip.get(g, {}) if side_kept(ch, keep)] for g in ("rot", "elev", "pos", "scale")}


def overlay(s, clips, name, t, w, keep=None):
    """`s` with clip `name` at time t laid over the channels it drives, by weight w (the
    animator's action and stance layers). `keep` (KEEP_L / KEEP_R bits, a cast's mask): the
    arm channels of a side not kept are left as they are in `s`."""
    out = copy_sample(s)
    clip = clips.get("clips", {}).get(name)
    if clip is None:
        return out
    o = sample(clips, name, t)
    ch_of = kept_channels(clips, name, keep)
    for g in ("rot", "elev"):
        for ch in ch_of[g]:
            out[g][ch] = out[g][ch] + (o[g][ch] - out[g][ch]) * w
    for g in ("pos", "scale"):
        for ch in ch_of[g]:
            a = out[g][ch]
            b = o[g][ch]
            out[g][ch] = [a[0] + (b[0] - a[0]) * w, a[1] + (b[1] - a[1]) * w]
    return out


def two_hand_spec(tf, main="r"):
    """A second_hand spec from core.two_hand_frames."""
    off = "l" if main == "r" else "r"
    return {"main": main, "off": off, "point": tf["g2"], "heading": tf["main_dir"],
            "off_centre": tf["off_centre"], "off_dir": tf["off_dir"],
            "main_centre": tf["main_centre"], "main_dir": tf["main_dir"],
            "share": True, "bend": TWO_HAND_BEND[off]}


def bow_spec(sf, tf, main="r"):
    """The bow's base spec from core.string_frame and core.two_hand_frames (the fists);
    bow_point() gives the point for a draw depth. share is on: on a short-armed race
    (orc, dwarf_male) the string hand alone cannot reach full draw, and the bow arm
    comes back toward the body by the miss (up to about 9 world px on dwarf_male)."""
    off = "l" if main == "r" else "r"
    n0, n1 = sf["nocks"]
    return {"main": main, "off": off, "point": sf["mid"], "heading": [n1[0] - n0[0], n1[1] - n0[1]],
            "off_centre": tf["off_centre"], "off_dir": tf["off_dir"],
            "main_centre": tf["main_centre"], "main_dir": tf["main_dir"],
            "share": True, "bend": TWO_HAND_BEND[off],
            "nocks": [list(n0), list(n1)], "mid": list(sf["mid"]), "n": list(sf["n"]),
            "draw_px": float(sf["draw_px"])}


def bow_point(bow, depth):
    """The string point the drawing fist holds at `depth` (0 = rest, 1 = full draw): the
    nocks' midpoint pulled back from the stave by depth x draw_px (bind, pack px)."""
    m = bow["mid"]
    n = bow["n"]
    return [m[0] - n[0] * bow["draw_px"] * depth, m[1] - n[1] * bow["draw_px"] * depth]


def head_point(frames, s):
    """The posed head joint (pack px): M_torso * J_head + pos.head x lx, fk step 8's pivot.
    None for a pack without a head frame."""
    fhd = frames.get("head")
    if fhd is None:
        return None
    lx = float(frames["torso"]["lx"])
    ph = apply(torso_affine(frames, s), (float(fhd["o"][0]), float(fhd["o"][1])))
    hp = s["pos"].get("head", [0.0, 0.0])
    return (ph[0] + float(hp[0]) * lx, ph[1] + float(hp[1]) * lx)


def bow_draw_point(frames, s, bow, depth):
    """bow_point() with the ANCHOR clamp (design 8): the string point never goes back past
    the head joint along the draw line. With the main hand posed as in `s`, room = how far
    the string's rest middle lies in front of the head joint along the posed n (toward the
    stave); the draw is min(depth x draw_px, room) px. A race whose arms are short against
    the bow (naga_male, goluna_male) anchors at the head instead of pulling the hand up
    behind it; every other race has room to spare and draws the full draw_px. Bind, pack
    px, carried by the main hand (second_hand's `point`). RigPose.bow_draw_point is the
    twin."""
    d = bow["draw_px"] * depth
    hd = head_point(frames, s) if d > 0.0 else None
    if hd is not None:
        xm = fk(frames, s)["hand_" + bow["main"]]
        mid = apply(xm, bow["mid"])
        a = apply_m(xm, bow["n"])
        room = (mid[0] - hd[0]) * a[0] + (mid[1] - hd[1]) * a[1]
        d = min(d, max(room, 0.0))
    m = bow["mid"]
    n = bow["n"]
    return [m[0] - n[0] * d, m[1] - n[1] * d]


def wrap180(deg):
    return (deg + 180.0) % 360.0 - 180.0


HIT_REACT = "hit_react"


def additive(clips, name):
    """True for a clip built with policy "additive" (RigClips.additive)."""
    return bool(clips.get("clips", {}).get(name, {}).get("additive", False))


def add_flinch(s, clips, t, push, k, guard, name=HIT_REACT):
    """The hit flinch laid over `s` (a copy is returned): clip `name` (additive, authored for
    a push toward pack -Y) at clip time t, its position offsets turned onto `push` (a pack
    direction; zero = straight back, (0, -1)), its twist (rot.torso, rot.head) scaled by
    the push's x share, everything by k. `guard` 0..1 (the animator: max of the action
    weight and the arm IK weights) holds back every channel on the hand chain: torso, arms,
    root and feet get (1 - guard) of their offset, and with guard 1 they are not touched at
    all (bit-identical). The head is never guarded. An arm elevation stays inside
    [min(base, 0), max(base, 90)]. RigPose.add_flinch_flat is the twin."""
    out = copy_sample(s)
    clip = clips.get("clips", {}).get(name)
    if clip is None:
        return out
    o = sample(clips, name, t)
    g = 1.0 - guard
    px, py = float(push[0]), float(push[1])
    n = math.sqrt(px * px + py * py)
    if n > 0.0:
        ux, uy = px / n, py / n
        side = ux
    else:
        ux, uy, side = 0.0, -1.0, 0.0
    th = math.atan2(uy, ux) + math.pi / 2.0
    c, sn = math.cos(th), math.sin(th)
    for ch in clip.get("rot", {}):
        v = float(o["rot"][ch])
        if ch == "head":
            out["rot"][ch] += v * k * side
        elif g > 0.0:
            out["rot"][ch] += v * k * side * g if ch == "torso" else v * k * g
    if g > 0.0:
        for ch in clip.get("elev", {}):
            b = float(out["elev"][ch])
            v = b + float(o["elev"][ch]) * k * g
            out["elev"][ch] = min(max(v, min(b, 0.0)), max(b, 90.0))
    for ch in clip.get("pos", {}):
        gg = 1.0 if ch == "head" else g
        if gg <= 0.0:
            continue
        ox, oy = float(o["pos"][ch][0]), float(o["pos"][ch][1])
        b = out["pos"][ch]
        out["pos"][ch] = [b[0] + (c * ox - sn * oy) * k * gg, b[1] + (sn * ox + c * oy) * k * gg]
    return out


def layered(frames, clips, base, base_t, action=None, act_t=0.0, act_w=1.0, hold=None,
            stance_w=1.0, bow=None, aim=None, ik_off_w=0.0, flinch=None, death=None, cast_keep=None,
            gun_yaw=None):
    """The animator's layered frame (rig_animator.gd _layered) without the arm IK layer:
    base loop clip, stance (guard_2h, when `hold`), action, bow aim yaw (`aim` = a pack
    point, bow_draw and the casts), the hit flinch (`flinch` = (t, push, k): add_flinch, guarded by
    the action weight and the off arm's IK weight), then the second hand: the two-handed
    grip (`hold`, a two_hand_spec) or the bow's string hand (`bow`, a bow_spec, during
    bow_draw). A cast (`action` in CAST_CLIPS) is laid over the arm channels of the sides
    `cast_keep` keeps only (KEEP_L / KEEP_R bits; None = both, RigAnimator.set_cast's keep), and
    lets go of the two-handed grip by its weight when it keeps the grip's off side (the
    off hand casts instead). `death` = (clip, t, w) or (clip, t, w, from_sample): the death clip at t
    blended by smooth(w) (w >= 1: the clip alone) over `from_sample`, the frame SHOWN at
    the kill and frozen there (RigAnimator._death_from), or, without one, over the
    layered frame the other arguments describe (pass the kill moment's state, so it IS
    that frozen frame), RigAnimator._update_death. `gun_yaw` (degrees, gun_aim_target): during a
    shot (`action` in GUN_CLIPS) the torso turns by it x the clip's aux "aim" x the action weight
    (RigAnimator.set_gun_yaw, after its rate limit)."""
    s = sample(clips, base, base_t)
    sw = smooth(stance_w) if hold is not None else 0.0
    if sw > 0.0:
        s = overlay(s, clips, "guard_2h", 0.0, sw)
    aw = smooth(act_w) if action else 0.0
    cast_on = action in CAST_CLIPS and aw > 0.0
    keep = (KEEP_BOTH if cast_keep is None else cast_keep) if action in CAST_CLIPS else None
    if action:
        s = overlay(s, clips, action, act_t, aw, keep)
    if ((bow is not None and action == "bow_draw") or cast_on) and aim is not None:
        jt = frames["torso"]["o"]
        a = math.degrees(math.atan2(aim[1] - float(jt[1]), aim[0] - float(jt[0])))
        s["rot"]["torso"] += min(max(wrap180(a - 90.0), -BOW_AIM_YAW_MAX), BOW_AIM_YAW_MAX) * aw
    if gun_yaw and action in GUN_CLIPS and aw > 0.0:
        s["rot"]["torso"] += float(gun_yaw) * aux_value(clips, action, "aim", act_t) * aw
    if flinch is not None:
        ft, fpush, fk = flinch
        s = add_flinch(s, clips, ft, fpush, fk, max(aw, smooth(ik_off_w)))
    ik_keep = 1.0 - smooth(ik_off_w)
    if hold is not None:
        w = sw * ik_keep
        if cast_on and keep & (KEEP_L if hold["off"] == "l" else KEEP_R):
            w *= 1.0 - aw
        if w > 0.0:
            solved, _got = second_hand(frames, s, hold)
            s = solved if w >= 1.0 else blend(s, solved, w)
    elif bow is not None and action == "bow_draw":
        w = aux_value(clips, action, "reach", act_t) * aw * ik_keep
        if w > 0.0:
            spec = dict(bow)
            spec["point"] = bow_draw_point(frames, s, bow, aux_value(clips, action, "hand", act_t))
            solved, _got = second_hand(frames, s, spec)
            s = solved if w >= 1.0 else blend(s, solved, w)
    if death is not None:
        dclip, dt, dw = death[0], death[1], death[2]
        if len(death) > 3 and death[3] is not None:
            s = death[3]
        d = sample(clips, dclip, dt)
        s = d if dw >= 1.0 else blend(s, d, smooth(dw))
    return s


def string_points(frames, clips, s, bow, act_t, act_w=1.0, ik_off_w=0.0):
    """The string as RigCharacter.set_bow_string draws it, pack px: [nock0, fingers,
    nock1] while nocked (aux string >= 0.5 and the hand's weight > 0.5); the twang's bent
    line just after release; [] (the straight painted string) otherwise."""
    reach = aux_value(clips, "bow_draw", "reach", act_t) * smooth(act_w) * (1.0 - smooth(ik_off_w))
    aff = fk(frames, s)
    xm = aff["hand_" + bow["main"]]
    n0 = apply(xm, bow["nocks"][0])
    n1 = apply(xm, bow["nocks"][1])
    if aux_value(clips, "bow_draw", "string", act_t) >= 0.5 and reach > 0.5:
        f = apply(aff["hand_" + bow["off"]], bow["off_centre"])
        return [list(n0), list(f), list(n1)]
    tw = aux_value(clips, "bow_draw", "twang", act_t) * smooth(act_w)
    if tw != 0.0:
        mid = apply(xm, bow["mid"])
        nv = apply_m(xm, bow["n"])
        return [list(n0), [mid[0] - nv[0] * bow["draw_px"] * tw, mid[1] - nv[1] * bow["draw_px"] * tw], list(n1)]
    return []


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


def cast_phase(state):
    """An AttackAnimator state as the phase a cast clip is driven by: CAST_WINDUP /
    CAST_RELEASE / CAST_RECOVERY (4 / 5 / 6) -> WINDUP / STRIKE / RECOVERY (1 / 2 / 3);
    anything else PHASE_IDLE."""
    if PHASE_CAST_WINDUP <= state <= PHASE_CAST_RECOVERY:
        return state - (PHASE_CAST_WINDUP - PHASE_WINDUP)
    return PHASE_IDLE


def cast_pick(self_cast, g, free_l, free_r):
    """(clip, keep) a cast plays (Rig2Bridge.cast_pick's table, RigAnimator.cast_pick):
    `self_cast` = the spell is on the caster (cast_self), else a cast at a target (cast for
    the right arm, cast_left for the left); `g` = "l" / "r", the side gameplay casts with
    (ProceduralCharacter pins current_hand to it); free_l / free_r = that hand holds nothing
    or a spell (a two-handed item or a bow leaves its main hand busy and the off hand free).
        g free                    -> g, keep both arms when the other is free too, else g's
        g busy, the other free    -> the other side (a sword in the main hand: the off hand
                                     casts; a two-handed item / a bow: its off hand), keep it
        neither free              -> g, keep g only (the item rides along)
    cast_self keeps every free side (both when none is)."""
    free = {"l": bool(free_l), "r": bool(free_r)}
    other = "l" if g == "r" else "r"
    bit = {"l": KEEP_L, "r": KEEP_R}
    if self_cast:
        keep = (KEEP_L if free["l"] else 0) | (KEEP_R if free["r"] else 0)
        return "cast_self", keep or KEEP_BOTH
    if free[g]:
        side, keep = g, (KEEP_BOTH if free[other] else bit[g])
    elif free[other]:
        side, keep = other, bit[other]
    else:
        side, keep = g, bit[g]
    return ("cast" if side == "r" else "cast_left"), keep


def cast_time(marks, length, state, progress, windup_s):
    """Clip seconds for a cast clip (design 5, the cast layer): phase_time, except that the
    WINDUP is retimed by the windup's length D = windup_s (the ability's cast_time) and the
    marks charge (c), push (q) and windup_end (W). With e = p x D, g = min(c, D/3) and
    r = min(W - q, D/3): the gather 0 -> c takes the first g seconds, the push q -> W the
    last r seconds (so the arm comes out as the effect spawns, whatever the cast time), and
    the hold c -> q stretches over what is between. Monotonic, continuous at g and D - r,
    W at p = 1. D <= 0 or a clip without the two marks: phase_time."""
    if state != PHASE_WINDUP or windup_s <= 0.0 or "charge" not in marks or "push" not in marks:
        return phase_time(marks, length, state, progress)
    p = min(max(progress, 0.0), 1.0)
    c = float(marks["charge"])
    q = float(marks["push"])
    w = float(marks.get("windup_end", q))
    d = float(windup_s)
    g = min(c, d / 3.0)
    r = min(w - q, d / 3.0)
    if g <= 0.0 or r <= 0.0:
        return phase_time(marks, length, state, progress)
    e = p * d
    if e < g:
        return c * e / g
    if e > d - r:
        return q + (w - q) * (e - (d - r)) / r
    return c + (q - c) * (e - g) / (d - g - r)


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
ATTACK_CLIPS = ("swing_right", "swing_left", "thrust", "swing_2h", "thrust_2h", "bow_draw",
                "cast", "cast_left", "cast_self", "thrust_left", "shoot", "shoot_left")
FIXTURE_CAST_WINDUPS = (0.3, 1.0, 2.0)
# (race, held item or None, clip, keep): a free main hand, the off hand next to a glaive (the
# grip let go), the string hand of a bow, a self cast with one hand busy
FIXTURE_CAST_LAYERS = (("human", None, "cast", KEEP_BOTH), ("orc", None, "cast_left", KEEP_L),
                       ("human", "glaive", "cast_left", KEEP_L), ("dwarf_male", "glaive", "cast_left", KEEP_L),
                       ("human", "shortbow", "cast_left", KEEP_L), ("naga_male", None, "cast_self", KEEP_BOTH),
                       ("orc", "glaive", "cast_self", KEEP_L), ("human", None, "cast", KEEP_R))
FIXTURE_CAST_TIMES = (0.15, 0.38, 0.45, 0.5, 0.75)
FIXTURE_2H_ITEMS = ("greatsword", "glaive", "maul")
FIXTURE_2H_RACES = ("human", "orc", "dwarf_male", "high_elf_female")
FIXTURE_BOW_RACES = ("human", "orc", "dwarf_male", "naga_male")  # naga_male: the anchor clamp bites
FIXTURE_BOW_TIMES = (0.12, 0.30, 0.35, 0.3625, 0.375)
FIXTURE_GUN_TIMES = (0.15, 0.20, 0.23, 0.26)
FIXTURE_GUN_YAWS = (0.0, 15.0, -15.0)


def _spec_out(spec):
    out = {}
    for k, v in spec.items():
        if isinstance(v, (list, tuple)) and v and isinstance(v[0], (list, tuple)):
            out[k] = [[_r(a, 6), _r(b, 6)] for a, b in v]
        elif isinstance(v, (list, tuple)):
            out[k] = [_r(v[0], 6), _r(v[1], 6)]
        elif isinstance(v, float):
            out[k] = _r(v, 6)
        else:
            out[k] = v
    return out


def _fist(frames, s, side, centre):
    p = apply(fk(frames, s)["hand_" + side], centre)
    return [_r(p[0], 5), _r(p[1], 5)]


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
          "sample": [], "fk": [], "pose": [], "blend": [], "ik": [], "phase": [], "resolve": [],
          "ik_fs": [], "two_hand": [], "bow": [], "aux": [], "flinch": [], "cast_time": [], "cast_phase": [],
          "cast_layer": [], "gun_layer": [], "gun_aim": []}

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

    # ik_arm_fs(): 6 races x 4 targets per side (near, mid, at the k_goal reach, beyond)
    for race in FIXTURE_RACES:
        frames = core.load_race(race)["frames"]
        base = sample(clips, "idle", 0.7)
        for side in SIDES:
            ju = frames["upperarm_" + side]["o"]
            origin = apply(torso_affine(frames, base), (float(ju[0]), float(ju[1])))
            full = chain_length(frames, side)
            for share, ang in ((0.3, 80.0), (0.6, 110.0), (0.9, 60.0), (1.4, 95.0)):
                tgt = [round((origin[0] + math.cos(math.radians(ang)) * full * share) * 8.0) / 8.0,
                       round((origin[1] + math.sin(math.radians(ang)) * full * share) * 8.0) / 8.0]
                bend = TWO_HAND_BEND[side]
                solved = ik_arm_fs(frames, base, side, tgt, K_GOAL, bend)
                hand = apply(fk(frames, solved)["hand_" + side], frames["hand_" + side]["o"])
                fx["ik_fs"].append({"race": race, "side": side, "target": tgt, "bend": bend,
                                    "sample": _sample_out(solved), "hand": [_r(hand[0], 5), _r(hand[1], 5)]})

    # second_hand(): two-handed packs x races, at the guard and through the 2H clips. "in"
    # is the frame before the second hand (idle + guard_2h, + the action), "spec" the
    # core.two_hand_frames constants (RigFit's are held to them by rig2_parity_test)
    for item_id in FIXTURE_2H_ITEMS:
        item = core.load_item(item_id)
        for race_id in FIXTURE_2H_RACES:
            race = core.load_race(race_id)
            frames = race["frames"]
            spec = two_hand_spec(core.two_hand_frames(item, skel, race, "r"))
            for action, t in ((None, 0.0), ("swing_2h", 0.15), ("swing_2h", 0.32), ("swing_2h", 0.48),
                              ("thrust_2h", 0.30)):
                s_in = overlay(sample(clips, "idle", 0.0), clips, "guard_2h", 0.0, 1.0)
                if action:
                    s_in = overlay(s_in, clips, action, t, 1.0)
                solved, got = second_hand(frames, s_in, spec)
                main_p = apply(fk(frames, solved)["hand_r"], spec["point"])
                fx["two_hand"].append({"item": item_id, "race": race_id, "action": action or "guard", "t": t,
                                       "spec": _spec_out(spec), "in": _sample_out(s_in),
                                       "sample": _sample_out(solved),
                                       "off_fist": [_r(got[0], 5), _r(got[1], 5)],
                                       "g2": [_r(main_p[0], 5), _r(main_p[1], 5)]})

    # the bow: shortbow x races through bow_draw; the point is bow_draw_point(aux hand), the
    # weight the aux reach; the string points as RigCharacter.set_bow_string gets them
    bow_item = core.load_item("shortbow")
    for race_id in FIXTURE_BOW_RACES:
        race = core.load_race(race_id)
        frames = race["frames"]
        bow = bow_spec(core.string_frame(bow_item, skel, race, "r"), core.two_hand_frames(bow_item, skel, race, "r"))
        for t in FIXTURE_BOW_TIMES:
            s_in = overlay(sample(clips, "idle", 0.0), clips, "bow_draw", t, 1.0)
            spec = dict(bow)
            spec["point"] = bow_draw_point(frames, s_in, bow, aux_value(clips, "bow_draw", "hand", t))
            w = aux_value(clips, "bow_draw", "reach", t)
            solved = s_in
            if w > 0.0:
                sh, _got = second_hand(frames, s_in, spec)
                solved = sh if w >= 1.0 else blend(s_in, sh, w)
            pts = string_points(frames, clips, solved, bow, t)
            fx["bow"].append({"race": race_id, "t": t, "w": _r(w, 9), "spec": _spec_out(spec),
                              "depth": _r(aux_value(clips, "bow_draw", "hand", t), 9),
                              "in": _sample_out(s_in), "sample": _sample_out(solved),
                              "string": [[_r(p[0], 5), _r(p[1], 5)] for p in pts]})

    # aux tracks: every aux clip and channel over its length, plus outside it
    for name in names:
        clip = clips["clips"][name]
        length = float(clip["length"])
        for ch in AUX_CHANNELS:
            if ch not in clip.get("aux", {}):
                continue
            for i in range(27):
                t = _r(-0.05 + (length + 0.1) * i / 26.0, 9)
                fx["aux"].append({"clip": name, "channel": ch, "t": t,
                                  "v": _r(aux_value(clips, name, ch, t), 9)})
    fx["aux"].append({"clip": "idle", "channel": "reach", "t": 0.2, "v": _r(aux_value(clips, "idle", "reach", 0.2, 0.75), 9),
                      "fallback": 0.75})

    # add_flinch(): hit_react over idle at its peak and on its way out, four pushes (ZERO =
    # straight back), two amplitudes, three guards; a base whose elevations are out of
    # [0, 90] (the clamp must not move them); swing_right's hit frame fully guarded
    if HIT_REACT in clips["clips"]:
        bases = [("idle", sample(clips, "idle", 0.0))]
        odd = sample(clips, "idle", 0.0)
        odd["elev"]["upperarm_r"] = 95.0
        odd["elev"]["upperarm_l"] = -4.0
        odd["elev"]["forearm_r"] = 3.0
        bases.append(("odd_elev", odd))
        for bname, base in bases:
            for ft in (0.06, 0.2):
                for push in ([0.0, -1.0], [1.0, 0.0], [-0.6, 0.8], [0.0, 0.0]):
                    for k in (1.0, 0.7):
                        for guard in (0.0, 0.5, 1.0):
                            fx["flinch"].append({"base": bname, "t": ft, "push": push, "k": k, "guard": guard,
                                                 "in": _sample_out(base),
                                                 "sample": _sample_out(add_flinch(base, clips, ft, push, k, guard))})
        hit = float(clips["clips"]["swing_right"]["marks"]["hit"])
        base = overlay(sample(clips, "idle", 0.0), clips, "swing_right", hit, 1.0)
        for push in ([1.0, 0.0], [-0.6, 0.8]):
            fx["flinch"].append({"base": "swing_right_hit", "t": 0.06, "push": push, "k": 1.3, "guard": 1.0,
                                 "in": _sample_out(base),
                                 "sample": _sample_out(add_flinch(base, clips, 0.06, push, 1.3, 1.0))})

    # cast_time(): the three windups at 0, inside the gather, at its end g, inside the hold,
    # at the hold's end D - r, inside the push and at D (and past it); STRIKE / RECOVERY;
    # the fallbacks (no windup length, a clip without charge / push)
    for name in ("cast", "cast_self"):
        if name not in clips["clips"]:
            continue
        clip = clips["clips"][name]
        mk = clip["marks"]
        length = float(clip["length"])
        for d in FIXTURE_CAST_WINDUPS:
            g = min(mk["charge"], d / 3.0)
            r = min(mk["windup_end"] - mk["push"], d / 3.0)
            for e in (0.0, g * 0.5, g, (g + d - r) * 0.5, d - r, d - r * 0.5, d, d * 1.2):
                p = _r(e / d, 9)
                fx["cast_time"].append({"clip": name, "state": PHASE_WINDUP, "progress": p, "windup_s": d,
                                        "t": _r(cast_time(mk, length, PHASE_WINDUP, p, d), 9)})
            for state in (PHASE_STRIKE, PHASE_RECOVERY, PHASE_IDLE):
                for p in (0.0, 0.25, 0.5, 0.75, 1.0):
                    fx["cast_time"].append({"clip": name, "state": state, "progress": p, "windup_s": d,
                                            "t": _r(cast_time(mk, length, state, p, d), 9)})
        for p in (0.0, 0.4, 1.0):
            fx["cast_time"].append({"clip": name, "state": PHASE_WINDUP, "progress": p, "windup_s": 0.0,
                                    "t": _r(cast_time(mk, length, PHASE_WINDUP, p, 0.0), 9)})
    sw = clips["clips"]["swing_right"]
    for p in (0.0, 0.5, 1.0):
        fx["cast_time"].append({"clip": "swing_right", "state": PHASE_WINDUP, "progress": p, "windup_s": 1.0,
                                "t": _r(cast_time(sw["marks"], float(sw["length"]), PHASE_WINDUP, p, 1.0), 9)})
    for state in range(-1, 9):
        fx["cast_phase"].append([state, cast_phase(state)])
    fx["cast_pick"] = []
    for self_cast in (False, True):
        for g in SIDES:
            for free_l in (False, True):
                for free_r in (False, True):
                    clip, keep = cast_pick(self_cast, g, free_l, free_r)
                    fx["cast_pick"].append([self_cast, g, free_l, free_r, clip, keep])

    # the cast layer (RigAnimator._layered with set_cast): idle at 0, the stance and the
    # grip with a glaive, the cast clip laid over the kept sides at half and full weight,
    # with and without an aim 35 degrees off the facing; the grip let go by the weight
    if "cast" in clips["clips"]:
        for race_id, item_id, name, keep in FIXTURE_CAST_LAYERS:
            race = core.load_race(race_id)
            frames = race["frames"]
            hold = None
            if item_id:
                tf = core.two_hand_frames(core.load_item(item_id), skel, race, "r")
                if tf["g2"] is not None and item_id != "shortbow":
                    hold = two_hand_spec(tf)
            jt = frames["torso"]["o"]
            for t in FIXTURE_CAST_TIMES:
                for act_w in (0.5, 1.0):
                    for aim_deg in (None, 35.0, -35.0):
                        aim = None
                        if aim_deg is not None:
                            a = math.radians(90.0 + aim_deg)
                            aim = [round((float(jt[0]) + math.cos(a) * 300.0) * 8.0) / 8.0,
                                   round((float(jt[1]) + math.sin(a) * 300.0) * 8.0) / 8.0]
                        s = layered(frames, clips, "idle", 0.0, action=name, act_t=t, act_w=act_w, hold=hold,
                                    aim=aim, cast_keep=keep)
                        fx["cast_layer"].append({"race": race_id, "item": item_id or "", "clip": name, "keep": keep,
                                                 "t": t, "w": act_w, "aim": aim,
                                                 "spec": _spec_out(hold) if hold else None,
                                                 "sample": _sample_out(s)})

    # the gun layer (RigAnimator._layered with set_gun_yaw): idle at 0 (and walk), shoot /
    # shoot_left at the plateau, the shot, the kick and strike_end, at half and full weight,
    # with the torso's aim yaw 0 / +-15 degrees x aux aim
    for name in GUN_CLIPS:
        if name not in clips["clips"]:
            continue
        for race_id in ("human", "orc"):      # (the layer is race-free: two races, two animators)
            for base, base_t in (("idle", 0.0), ("walk", 0.25)):
                for t in FIXTURE_GUN_TIMES:
                    for act_w in (0.5, 1.0):
                        for yaw in FIXTURE_GUN_YAWS:
                            if base == "walk" and (act_w != 1.0 or name != "shoot"):
                                continue
                            s = layered(None, clips, base, base_t, action=name, act_t=t, act_w=act_w, gun_yaw=yaw)
                            fx["gun_layer"].append({"race": race_id, "clip": name, "base": base, "base_t": base_t,
                                                    "t": t, "w": act_w, "yaw": yaw, "sample": _sample_out(s)})
    # gun_aim_target(): the bullet's rule around its 0.35 rad edge, both sides, near the tip, no aim
    for facing in (0.0, 90.0, -135.0, 179.0):
        for off in (0.0, 5.0, -12.0, 19.9, -19.9, 20.1, 30.0, -60.0, 180.0):
            for dist in (0.5, 300.0):
                a = math.radians(facing + off)
                tip = [10.0, -4.0]
                aim = [round((tip[0] + math.cos(a) * dist) * 8.0) / 8.0, round((tip[1] + math.sin(a) * dist) * 8.0) / 8.0]
                fx["gun_aim"].append({"facing": facing, "tip": tip, "aim": aim,
                                      "deg": _r(gun_aim_target(facing, tip, aim), 6)})
        fx["gun_aim"].append({"facing": facing, "tip": [0.0, 0.0], "aim": None, "deg": 0.0})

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
                            ", ".join("%s=%d" % (k, len(fx[k])) for k in ("sample", "fk", "pose", "blend", "ik", "phase", "resolve",
                                                          "ik_fs", "two_hand", "bow", "aux", "flinch",
                                                          "cast_time", "cast_phase", "cast_pick", "cast_layer",
                                                          "gun_layer", "gun_aim"))))
    return 0


def main(argv):
    if len(argv) >= 1 and argv[0] == "export-fixture":
        return export_fixture()
    print(__doc__)
    print("usage: python -m tools.rigkit.pose export-fixture")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
