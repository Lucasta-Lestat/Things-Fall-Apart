"""Rig2 animation clips: import (once, from the old generator), build, check.

    python -m tools.rigkit.clips import [--gen PATH] [--force]
    python -m tools.rigkit.clips build
    python -m tools.rigkit.clips check
    python -m tools.rigkit.clips dump NAME

Contract: docs/design/rig2_animation.md section 4.

  Rigs/clips/src/_rig.json     rest pose, policies, units          (hand-edited)
  Rigs/clips/src/<name>.json   one clip as authored, bind-relative (hand-edited)
  Rigs/clips/clips.json        BUILT: every clip resolved to absolute values

`import` is the only command that touches the external generator, and it only
reads it. `build` and `check` read nothing but Rigs/clips.

Conventions (all from the generator, unchanged):
  * rotations are degrees, signed per channel: the right arm's positive angle
    brings the hand to the front (+Y, the art faces south); the left arm's
    values are negative for the same picture. Arm rotations are local, measured
    from the T-pose bind. `torso` is the yaw, `head` is relative to the torso.
  * elevations are unsigned out-of-plane angles (0 = full length in the plane).
  * positions are in units of the race's torso.lx (half the shoulder span);
    +Y is the facing.
"""
import argparse
import json
import math
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.normpath(os.path.join(HERE, "..", ".."))
CLIPS_DIR = os.path.join(PROJECT, "Rigs", "clips")
SRC_DIR = os.path.join(CLIPS_DIR, "src")
RIG_PATH = os.path.join(SRC_DIR, "_rig.json")
BUILT_PATH = os.path.join(CLIPS_DIR, "clips.json")

DEFAULT_GEN = r"C:\dev\Procedural Character from Scratch"

VERSION = 1
SIDES = ("l", "r")
BONES = ("upperarm", "forearm", "hand")
ARM_CH = tuple(b + "_" + s for s in SIDES for b in BONES)
# hands are never foreshortened (design section 3, step 4): no elevation keys.
ELEV_CH = tuple(b + "_" + s for s in SIDES for b in ("upperarm", "forearm"))
ROT_CH = ARM_CH + ("head", "torso")
POS_CH = ("root", "head", "foot_l", "foot_r")
SCALE_CH = ("torso",)
TRACK_KEYS = ("rot", "elev", "pos", "scale")
# per-clip scalar tracks the animator reads by name (RigPose.aux_value): no flat-sample
# slot, never laid over a pose. bow_draw: reach (how much the off hand works the
# string), hand (draw depth 0..1), string (>= 0.5: the string is drawn to the fingers),
# twang (the released string's overshoot, in draw depths). shoot: aim (0..1, how much of the
# bullet's aim yaw the torso takes, RigAnimator.set_gun_yaw).
AUX_CHANNELS = ("reach", "hand", "string", "twang", "aim")
# "additive": the clip is a set of OFFSETS laid over whatever plays (hit_react, through
# RigPose.add_flinch_flat): rot / elev / pos kept exactly as written, no rest merge, no
# elevation fill; build marks the built clip "additive": true.
POLICIES = ("ends", "start", "relative", "absolute", "none", "additive")
MARKS = ("windup_end", "hit", "strike_end")
# clips the game plays as attacks: each one that is built must carry marks.
ATTACK_CLIPS = ("swing_right", "swing_left", "thrust", "thrust_left",
                "bow_draw", "cast", "cast_left", "cast_self", "swing_2h", "thrust_2h",
                "shoot", "shoot_left")
# the arm an attack clip attacks with, where the largest upper-arm sweep would not say
# it (bow_draw also keys the off arm, as a fallback for an archer with no string hand;
# cast's off arm sweeps further than the casting one, in to the chest and back)
ATTACK_SIDE = {"bow_draw": "r", "cast": "r", "cast_left": "l", "cast_self": "r",
               "shoot": "r", "shoot_left": "l"}
# one-handed firearm shots (docs/design/rig2_animation.md 4.3), phase-locked to ranged_bullet:
# windup_end is the shot (the projectile leaves at WINDUP -> STRIKE), hit the kick's peak
GUN_CLIPS = ("shoot", "shoot_left")
GUN_ITEM = "pistol"            # Rigs/items/<id>/item.json: its hold.angle turns the hand axis to the muzzle
GUN_MARKS = (0.20, 0.06, 0.20)    # ranged_bullet's WINDUP / STRIKE / RECOVERY seconds (AttackAnimator)
GUN_MARK_TOL = 0.01           # the marks split the clip in those proportions, within this share
GUN_PLATEAU = 0.75            # every channel holds still over [GUN_PLATEAU x windup_end, windup_end]
GUN_PLATEAU_MOVE = 0.02       # ... the hand moves less than this (torso.lx)
GUN_PLATEAU_TURN = 1.0        # ... and the muzzle turns less than this (degrees)
GUN_AIM_TOL = 3.0             # at windup_end the muzzle is within this of the facing (degrees)
GUN_AIM_ELEV_MAX = 5.0        # ... with the arm level
GUN_KICK_BACK = (0.5, 0.9)    # at hit the hand is this far behind its windup_end position (torso.lx)
GUN_KICK_TURN = (10.0, 20.0)  # ... and the muzzle this far outward (degrees)
# clips that must be the exact mirror of another (the left-hand twins)
MIRROR_PAIRS = (("swing_left", "swing_right"), ("thrust_left", "thrust"), ("shoot_left", "shoot"))
# spell casts (docs/design/rig2_animation.md 4.3): phase-locked to the AttackAnimator's
# CAST_* states through RigPose.cast_time, which retimes the windup by two more marks:
# charge (the gather is done) and push (the release starts, ahead of windup_end)
CAST_CLIPS = ("cast", "cast_left", "cast_self")
CAST_MARKS = ("charge", "push")
CAST_ROOT_MAX = 0.1           # |pos.root| at every key, torso.lx
CAST_SCALE = (1.0, 1.06)      # scale.torso (both axes) at every key
CAST_HIT_HEADING = (90.0, 15.0)   # cast: the casting hand's heading at hit, degrees (the facing) +- tolerance
CAST_HIT_ELEV_MAX = 5.0       # cast: the casting arm is level at hit
CAST_CHARGE_MID = 0.6         # at charge the casting hand is this close to the midline, torso.lx
# two-handed attacks start and end on this clip's pose (the stance layer's guard)
GUARD_2H = "guard_2h"
CLIPS_2H = ("swing_2h", "thrust_2h")
# bow_draw's stave rule: Rigs/items/shortbow/item.json hold.angle (the stave lies along
# the item axis, the string on its +x side); at windup_end and hit the stave lies across
# the aim line, string toward the archer: torso + upperarm_r + forearm_r + hand_r +
# BOW_HOLD_DEG = 180 within BOW_STAVE_TOL
BOW_HOLD_DEG = 120.0
BOW_STAVE_TOL = 10.0
BOW_REACH_MIN = 0.75      # share of the nominal arm chain the bow hand is ahead of the shoulders at full draw
# clips M1 must ship.
REQUIRED_CLIPS = ("idle", "walk", "swing_right", "swing_left", "thrust")
# the hit flinch (additive) and the death clips (absolute, hold_last); the engine reads
# them by these names (RigAnimator.HIT_REACT / DEATH / DEATH_MIRROR)
HIT_CLIP = "hit_react"
DEATH_CLIPS = ("death", "death_mirror")
# additive clip limits (docs/design/rig2_animation.md 4.3)
ADD_LEN = (0.3, 0.5)
ADD_ROT_MAX = 15.0
ADD_ELEV_MAX = 20.0
ADD_POS_MAX = 0.25
# death clip limits and the "lying" final pose, seen from directly above
DEATH_LEN = (0.8, 1.4)
LIE_ELEV_MAX = 10.0           # every arm elevation at the end, but
LIE_FOREARM_MAX = 25.0        # one forearm may stay this raised
LIE_ROOT_Y_MAX = -0.3         # the trunk has dropped back
LIE_SCALE_Y_END = (1.15, 1.3)     # the chest seen from above: longer along the fall
LIE_SCALE_Y_ALL = (0.9, 1.3)
LIE_HEAD_Y_MAX = -0.9         # head.y + root.y: the head lies past the shoulder line
LIE_FOOT_Y = (-0.1, 0.3)      # root.y + foot.y at every key: the feet stay put
LIE_ROOT_X_MAX = 0.1
# arm draw-tier rule: the elbow-behind-the-shoulder-line test (anim_sheet.ARM_BEHIND =
# RigSkin.ARM_BEHIND) on human/default at TIER_HZ; each arm may change tier at most once,
# and never inside TIER_QUIET (s): a pop of the arm under / over the garments mid-fall
ARM_BEHIND = -0.03
TIER_HZ = 30.0
TIER_RACE = "human"
TIER_QUIET = (0.15, 0.6)
ND = 4                    # decimals kept in every written number
EPS = 1e-6

# old generator position channel -> ours
POS_RENAME = {"__root__": "root", "head": "head", "foot_l": "foot_l",
              "foot_r": "foot_r", "leg_l": "foot_l", "leg_r": "foot_r"}


class ClipError(Exception):
    pass


def _num(v):
    """A number as it is written to JSON: rounded, ints stay ints, no -0."""
    v = round(float(v), ND)
    if v == 0:
        return 0
    return int(v) if v == int(v) else v


# --------------------------------------------------------------------------
# JSON in / out
# --------------------------------------------------------------------------

def _load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _dump_inline(v):
    return json.dumps(v, separators=(", ", ": "))


def _dump_tracks(d, pad):
    """{channel: keys} with one channel per line."""
    if not d:
        return "{}"
    rows = [pad + "  " + json.dumps(k) + ": " + _dump_inline(d[k]) for k in d]
    return "{\n" + ",\n".join(rows) + "\n" + pad + "}"


def _dump_clip(c, pad):
    rows = []
    for k, v in c.items():
        body = _dump_tracks(v, pad + "  ") if k in TRACK_KEYS or k == "aux" else _dump_inline(v)
        rows.append(pad + "  " + json.dumps(k) + ": " + body)
    return "{\n" + ",\n".join(rows) + "\n" + pad + "}"


def dump_src_clip(c):
    return _dump_clip(c, "") + "\n"


def dump_rig(rig):
    rows = []
    for k, v in rig.items():
        body = _dump_tracks(v, "  ") if k in ("rest", "policy") else _dump_inline(v)
        rows.append("  " + json.dumps(k) + ": " + body)
    return "{\n" + ",\n".join(rows) + "\n}\n"


def dump_built(built):
    out = ["{", '  "version": %d,' % built["version"],
           '  "rest": ' + _dump_tracks(built["rest"], "  ") + ",",
           '  "clips": {']
    names = list(built["clips"])
    for i, n in enumerate(names):
        tail = "," if i < len(names) - 1 else ""
        out.append("    " + json.dumps(n) + ": "
                   + _dump_clip(built["clips"][n], "    ") + tail)
    out += ["  }", "}"]
    return "\n".join(out) + "\n"


def _write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


# --------------------------------------------------------------------------
# keys
# --------------------------------------------------------------------------

def _key(t, vals, ease=None):
    k = [_num(t)] + [_num(v) for v in vals]
    if ease:
        k.append(ease)
    return k


def _split(key, n):
    """[t, v.., ease?] -> (t, [v..], ease or None). n = number of values."""
    if not isinstance(key, list) or len(key) not in (n + 1, n + 2):
        raise ClipError("bad key %r (want t + %d value(s) + optional ease)" % (key, n))
    ease = None
    if len(key) == n + 2:
        ease = key[-1]
        if ease != "smooth":
            raise ClipError("bad ease %r in key %r" % (ease, key))
    for v in key[:n + 1]:
        if isinstance(v, bool) or not isinstance(v, (int, float)):
            raise ClipError("non-numeric value in key %r" % (key,))
    return float(key[0]), [float(v) for v in key[1:n + 1]], ease


def sample_keys(keys, t, n):
    """Value(s) of a key list at time t: linear, or smoothstep INTO a key that
    carries "smooth". Clamped outside the key range."""
    ks = [_split(k, n) for k in keys]
    if t <= ks[0][0]:
        return list(ks[0][1])
    for (t0, v0, _e0), (t1, v1, e1) in zip(ks, ks[1:]):
        if t <= t1:
            u = 0.0 if t1 <= t0 else (t - t0) / (t1 - t0)
            if e1 == "smooth":
                u = u * u * (3.0 - 2.0 * u)
            return [a + (b - a) * u for a, b in zip(v0, v1)]
    return list(ks[-1][1])


# --------------------------------------------------------------------------
# rest pose, mirror, policy
# --------------------------------------------------------------------------

def rest_block(rig):
    """The six-channel rest block: the right arm as written, the left arm with
    its rotations negated (elevations are unsigned and do not mirror)."""
    rot, elev = {}, {}
    for b in BONES:
        for s, sgn in (("r", 1.0), ("l", -1.0)):
            rot[b + "_" + s] = _num(sgn * rig["rest"]["rot"][b])
            elev[b + "_" + s] = _num(rig["rest"]["elev"][b])
    return {"rot": rot, "elev": elev}


def _swap(ch):
    if ch.endswith("_l"):
        return ch[:-2] + "_r"
    if ch.endswith("_r"):
        return ch[:-2] + "_l"
    return ch


def mirror_clip(c):
    """Swap _l/_r, negate every rotation, negate position x. Elevation, scale,
    timing and marks are unchanged."""
    out = {k: v for k, v in c.items() if k not in TRACK_KEYS}
    out["rot"] = {_swap(ch): [_key(k[0], [-k[1]], *k[2:]) for k in ks]
                  for ch, ks in c.get("rot", {}).items()}
    out["elev"] = {_swap(ch): [list(k) for k in ks]
                   for ch, ks in c.get("elev", {}).items()}
    out["pos"] = {_swap(ch): [_key(k[0], [-k[1], k[2]], *k[3:]) for k in ks]
                  for ch, ks in c.get("pos", {}).items()}
    out["scale"] = {ch: [list(k) for k in ks]
                    for ch, ks in c.get("scale", {}).items()}
    if "aux" in c:
        out["aux"] = {ch: [list(k) for k in ks] for ch, ks in c["aux"].items()}
    return out


def apply_policy(c, mode, rig):
    """Resolve a bind-relative clip's arm channels to absolute values. This is
    the generator's _apply_rest_policy (export_godot.py:338-378) plus its
    'undriven elevation' rule (export_mesh_godot.py:168: a driven arm bone
    with no elevation keys is in the plane, elevation 0)."""
    rot = {ch: [list(k) for k in ks] for ch, ks in c.get("rot", {}).items()}
    elev = {ch: [list(k) for k in ks] for ch, ks in c.get("elev", {}).items()}
    length = c["length"]
    if mode == "additive":
        # offsets: every track exactly as written, no rest merge, no elevation fill
        out = {k: v for k, v in c.items() if k not in TRACK_KEYS}
        for g in TRACK_KEYS:
            out[g] = {ch: [list(k) for k in ks] for ch, ks in c.get(g, {}).items()}
        if "aux" in c:
            out["aux"] = {ch: [list(k) for k in ks] for ch, ks in c["aux"].items()}
        return out
    for side, sgn in (("l", -1.0), ("r", 1.0)):
        for b in BONES:
            ch = b + "_" + side
            keys = rot.get(ch)
            if not keys:
                continue
            rest_r = sgn * rig["rest"]["rot"][b]
            rest_e = rig["rest"]["elev"][b]
            can_elev = ch in ELEV_CH
            if mode == "relative":
                rot[ch] = [_key(k[0], [rest_r + k[1]], *k[2:]) for k in keys]
                if can_elev and ch not in elev:
                    elev[ch] = [_key(keys[0][0], [rest_e]), _key(keys[-1][0], [rest_e])]
            elif mode in ("ends", "start"):
                ends = mode == "ends"
                keys[0] = _key(keys[0][0], [rest_r], *keys[0][2:])
                if ends:
                    keys[-1] = _key(keys[-1][0], [rest_r], *keys[-1][2:])
                if can_elev and ch not in elev:
                    # rest elevation at the rest keys, 0 across the interior
                    ek = [_key(keys[0][0], [rest_e])]
                    ek += [_key(k[0], [0.0]) for k in keys[1:-1]]
                    ek.append(_key(keys[-1][0], [rest_e if ends else 0.0]))
                    elev[ch] = ek
            # "absolute" and "none": rotations are used as written.
            if can_elev and ch not in elev:
                elev[ch] = [_key(0.0, [0.0]), _key(length, [0.0])]
    out = {k: v for k, v in c.items() if k not in TRACK_KEYS}
    out["rot"], out["elev"] = rot, elev
    out["pos"] = {ch: [list(k) for k in ks] for ch, ks in c.get("pos", {}).items()}
    out["scale"] = {ch: [list(k) for k in ks] for ch, ks in c.get("scale", {}).items()}
    if "aux" in c:
        out["aux"] = {ch: [list(k) for k in ks] for ch, ks in c["aux"].items()}
    return out


# --------------------------------------------------------------------------
# validation
# --------------------------------------------------------------------------

def _check_tracks(name, c, errs, built, additive=False):
    length = c.get("length")
    spec = (("rot", ROT_CH, 1), ("elev", ELEV_CH, 1), ("pos", POS_CH, 2),
            ("scale", SCALE_CH, 2))
    for group, allowed, n in spec:
        tracks = c.get(group, {})
        if not isinstance(tracks, dict):
            errs.append("%s: %s is not an object" % (name, group))
            continue
        for ch, keys in tracks.items():
            where = "%s.%s.%s" % (name, group, ch)
            if ch not in allowed:
                errs.append("%s: unknown channel" % where)
                continue
            if not isinstance(keys, list) or not keys:
                errs.append("%s: empty key list" % where)
                continue
            try:
                ts = [_split(k, n)[0] for k in keys]
            except ClipError as e:
                errs.append("%s: %s" % (where, e))
                continue
            if any(b <= a for a, b in zip(ts, ts[1:])):
                errs.append("%s: key times not strictly increasing" % where)
            if ts[0] < -EPS or ts[-1] > length + EPS:
                errs.append("%s: key time outside [0, %s]" % (where, length))
            if built and (abs(ts[0]) > EPS or abs(ts[-1] - length) > EPS):
                # a built channel spans the clip, so no sampler has to guess
                errs.append("%s: built keys must run from 0 to length" % where)
            if group == "elev" and not additive:
                # (an additive clip's elevations are offsets: signed)
                for k in keys:
                    if not 0.0 <= k[1] <= 90.0:
                        errs.append("%s: elevation %s outside 0..90" % (where, k[1]))


def validate_rig(rig, errs):
    missing = [k for k in ("version", "pos_unit", "import_span_px", "rest", "policy")
               if k not in rig]
    if missing:
        errs.append("_rig.json: missing %s" % missing)
        return
    if rig["version"] != VERSION:
        errs.append("_rig.json: version %r, want %d" % (rig["version"], VERSION))
    if rig["pos_unit"] != "torso.lx":
        errs.append("_rig.json: pos_unit must be torso.lx")
    for g in ("rot", "elev"):
        got = rig["rest"].get(g, {})
        if sorted(got) != sorted(BONES):
            errs.append("_rig.json: rest.%s must list exactly %s" % (g, list(BONES)))
    for n, mode in rig["policy"].items():
        if mode not in POLICIES:
            errs.append("_rig.json: policy %s = %r, want one of %s"
                        % (n, mode, list(POLICIES)))


def validate_clip(name, c, errs, built=False, additive=False):
    """Schema of one clip (src or built). `additive`: the clip's policy is "additive" (a
    built clip says so itself, "additive": true)."""
    if not built and "mirror_of" in c:
        extra = sorted(set(c) - {"mirror_of", "draft", "marks", "notes"})
        if extra:
            errs.append("%s: a mirror_of clip may not also carry %s" % (name, extra))
        return
    allowed = {"length", "loop", "hold_last", "marks", "aux"} | set(TRACK_KEYS)
    if not built:
        allowed |= {"name", "draft", "notes"}
    else:
        allowed.add("additive")
        if "additive" in c and c["additive"] is not True:
            errs.append("%s: additive must be true when present" % name)
        additive = additive or c.get("additive") is True
    for k in c:
        if k not in allowed:
            errs.append("%s: unknown key %r" % (name, k))
    length = c.get("length")
    if isinstance(length, bool) or not isinstance(length, (int, float)) or length <= 0:
        errs.append("%s: length must be a positive number" % name)
        return
    for k in ("loop", "hold_last"):
        if not isinstance(c.get(k, False), bool):
            errs.append("%s: %s must be true/false" % (name, k))
    if built:
        for k in ("length", "loop", "hold_last", "marks") + TRACK_KEYS:
            if k not in c:
                errs.append("%s: built clip is missing %r" % (name, k))
    marks = c.get("marks", {})
    if marks:
        want = MARKS + CAST_MARKS if name in CAST_CLIPS else MARKS
        if sorted(marks) != sorted(want):
            errs.append("%s: marks must be exactly %s" % (name, list(want)))
        else:
            w, h, s = (marks[m] for m in MARKS)
            if not 0 <= w <= h <= s <= length:
                errs.append("%s: marks out of order: need 0 <= windup_end <= hit"
                            " <= strike_end <= length" % name)
    _check_tracks(name, c, errs, built, additive)
    _check_aux(name, c, errs, built)


def _check_aux(name, c, errs, built):
    aux = c.get("aux", {})
    if not isinstance(aux, dict):
        errs.append("%s: aux is not an object" % name)
        return
    length = c.get("length")
    for ch, keys in aux.items():
        where = "%s.aux.%s" % (name, ch)
        if ch not in AUX_CHANNELS:
            errs.append("%s: unknown aux channel (want one of %s)" % (where, list(AUX_CHANNELS)))
            continue
        if not isinstance(keys, list) or not keys:
            errs.append("%s: empty key list" % where)
            continue
        try:
            ts = [_split(k, 1)[0] for k in keys]
        except ClipError as e:
            errs.append("%s: %s" % (where, e))
            continue
        if any(b <= a for a, b in zip(ts, ts[1:])):
            errs.append("%s: key times not strictly increasing" % where)
        if ts[0] < -EPS or ts[-1] > length + EPS:
            errs.append("%s: key time outside [0, %s]" % (where, length))
        if built and (abs(ts[0]) > EPS or abs(ts[-1] - length) > EPS):
            errs.append("%s: built keys must run from 0 to length" % where)


# --------------------------------------------------------------------------
# build
# --------------------------------------------------------------------------

REST_REF = "rest"


def _rest_value(rig, group, ch):
    """The rest pose's value of an arm channel: rotations signed per side, elevations not."""
    b, side = ch.rsplit("_", 1)
    v = float(rig["rest"][group][b])
    return -v if group == "rot" and side == "l" else v


def resolve_rest_refs(rig, name, c):
    """Source keys may name the rest pose instead of repeating its numbers: a value
    "rest", "rest+N" or "rest-N" on an arm rot / elev channel is the channel's rest value
    (rotations already signed for the side: "rest" on upperarm_l is -rot.upperarm) plus N.
    The rest pose then lives in _rig.json alone; build resolves the references, so the
    built clips.json holds numbers only. Edits `c` in place."""
    for group, chans in (("rot", ARM_CH), ("elev", ELEV_CH)):
        tracks = c.get(group)
        if not isinstance(tracks, dict):
            continue
        for ch, keys in tracks.items():
            if not isinstance(keys, list):
                continue
            for k in keys:
                if not (isinstance(k, list) and len(k) >= 2 and isinstance(k[1], str)):
                    continue
                ref = k[1].replace(" ", "")
                where = "%s.%s.%s" % (name, group, ch)
                if ch not in chans or not ref.startswith(REST_REF):
                    raise ClipError("%s: bad value %r in key %r (a number, or \"rest\", \"rest+N\","
                                    " \"rest-N\" on an arm channel)" % (where, k[1], k))
                off = ref[len(REST_REF):]
                try:
                    d = float(off) if off else 0.0
                except ValueError:
                    raise ClipError("%s: bad rest reference %r in key %r" % (where, k[1], k))
                if off and off[0] not in "+-":
                    raise ClipError("%s: bad rest reference %r in key %r" % (where, k[1], k))
                try:
                    rv = _rest_value(rig, group, ch)
                except (KeyError, TypeError, ValueError):
                    raise ClipError("%s: rest reference %r, but _rig.json rest.%s has no usable %s"
                                    % (where, k[1], group, ch.rsplit("_", 1)[0]))
                k[1] = _num(rv + d)
    return c


def load_src():
    """(rig, {name: src clip}) from Rigs/clips/src, files in name order. Rest references
    ("rest", "rest+N") in the sources are resolved here (resolve_rest_refs)."""
    if not os.path.isfile(RIG_PATH):
        raise ClipError("missing %s (run `python -m tools.rigkit.clips import` once)"
                        % RIG_PATH)
    rig = _load(RIG_PATH)
    clips = {}
    for fn in sorted(os.listdir(SRC_DIR)):
        if not fn.endswith(".json") or fn.startswith("_"):
            continue
        name = fn[:-5]
        c = _load(os.path.join(SRC_DIR, fn))
        if c.get("name", name) != name:
            raise ClipError("%s: name %r does not match the file name"
                            % (fn, c.get("name")))
        clips[name] = resolve_rest_refs(rig, name, c) if isinstance(rig.get("rest"), dict) else c
    return rig, clips


def build_data(rig, src):
    """Resolve every non-draft source clip. Returns (built, skipped drafts)."""
    errs = []
    validate_rig(rig, errs)
    for name, c in src.items():
        policy = rig.get("policy", {}).get(name)
        if policy is None and isinstance(c.get("mirror_of"), str):
            policy = rig.get("policy", {}).get(c["mirror_of"])
        validate_clip(name, c, errs, additive=policy == "additive")
    if errs:
        raise ClipError("\n".join(errs))
    out, drafts = {}, []
    for name, c in src.items():
        if c.get("draft"):
            drafts.append(name)
            continue
        policy_name = name
        if "mirror_of" in c:
            base = c["mirror_of"]
            if base not in src or "mirror_of" in src[base]:
                raise ClipError("%s: mirror_of %r is not an authored clip" % (name, base))
            if src[base].get("draft"):
                raise ClipError("%s: mirror_of %r is a draft" % (name, base))
            body = mirror_clip(src[base])
            if "marks" in c:
                body["marks"] = c["marks"]
            if name not in rig["policy"]:
                policy_name = base
        else:
            body = c
        mode = rig["policy"].get(policy_name, "none")
        res = apply_policy(body, mode, rig)
        length = _num(res["length"])
        clip = {"length": length, "loop": bool(res.get("loop", False)),
                "hold_last": bool(res.get("hold_last", False)),
                "marks": ({m: _num(res["marks"][m]) for m in MARKS + CAST_MARKS if m in res["marks"]}
                          if res.get("marks") else {})}
        if mode == "additive":
            clip["additive"] = True
        for group, order, n in (("rot", ROT_CH, 1), ("elev", ELEV_CH, 1),
                                ("pos", POS_CH, 2), ("scale", SCALE_CH, 2)):
            tracks = {}
            for ch in order:
                keys = res[group].get(ch)
                if not keys:
                    continue
                ks = [_key(k[0], k[1:n + 1], *k[n + 1:]) for k in keys]
                # reach the clip's ends by holding the end values
                if ks[0][0] > EPS:
                    ks.insert(0, _key(0.0, ks[0][1:n + 1]))
                if ks[-1][0] < length - EPS:
                    ks.append(_key(length, ks[-1][1:n + 1]))
                tracks[ch] = ks
            clip[group] = tracks
        if res.get("aux"):
            aux = {}
            for ch in AUX_CHANNELS:
                keys = res["aux"].get(ch)
                if not keys:
                    continue
                ks = [_key(k[0], k[1:2], *k[2:]) for k in keys]
                if ks[0][0] > EPS:
                    ks.insert(0, _key(0.0, ks[0][1:2]))
                if ks[-1][0] < length - EPS:
                    ks.append(_key(length, ks[-1][1:2]))
                aux[ch] = ks
            clip["aux"] = aux
        out[name] = clip
    order = ([n for n in REQUIRED_CLIPS if n in out]
             + [n for n in out if n not in REQUIRED_CLIPS])
    built = {"version": VERSION, "rest": rest_block(rig),
             "clips": {n: out[n] for n in order}}
    return built, drafts


def _rel(path):
    return os.path.relpath(path, PROJECT).replace("\\", "/")


def cmd_build(_args):
    rig, src = load_src()
    built, drafts = build_data(rig, src)
    _write(BUILT_PATH, dump_built(built))
    print("built %s: %s" % (_rel(BUILT_PATH), ", ".join(built["clips"])))
    if drafts:
        print("skipped drafts (M2): %s" % ", ".join(drafts))
    return 0


# --------------------------------------------------------------------------
# check
# --------------------------------------------------------------------------

def rest_sample(built):
    s = {"rot": {ch: 0.0 for ch in ROT_CH}, "elev": {},
         "pos": {ch: [0.0, 0.0] for ch in POS_CH}, "scale": {"torso": [1.0, 1.0]}}
    for ch in ARM_CH:
        s["rot"][ch] = float(built["rest"]["rot"][ch])
        s["elev"][ch] = float(built["rest"]["elev"][ch])
    return s


def sample(built, name, t):
    """A section 3 sample of a built clip at time t: a missing arm channel
    takes the rest value, anything else zero (the check's own small sampler;
    tools/rigkit/pose.py is the game's reference)."""
    c = built["clips"][name]
    s = rest_sample(built)
    for ch, keys in c["rot"].items():
        s["rot"][ch] = sample_keys(keys, t, 1)[0]
    for ch, keys in c["elev"].items():
        s["elev"][ch] = sample_keys(keys, t, 1)[0]
    for ch, keys in c["pos"].items():
        s["pos"][ch] = sample_keys(keys, t, 2)
    for ch, keys in c["scale"].items():
        s["scale"][ch] = sample_keys(keys, t, 2)
    return s


def _flat(s):
    out = {}
    for g in ("rot", "elev"):
        for ch, v in s[g].items():
            out[g + "." + ch] = [v]
    for g in ("pos", "scale"):
        for ch, v in s[g].items():
            out[g + "." + ch] = list(v)
    return out


def _diff(a, b, tol=1e-6):
    fa, fb = _flat(a), _flat(b)
    return [k for k in sorted(set(fa) | set(fb))
            if k not in fa or k not in fb
            or any(abs(x - y) > tol for x, y in zip(fa[k], fb[k]))]


# Nominal proportions in torso.lx units, used only to rank poses in the check
# (the orc pack: shoulder 1.0 from the torso origin, upper arm 1.0, forearm
# 0.87, hand centre 0.3 past the wrist). Real reach is tools/rigkit/pose.py's.
NOM_SHOULDER, NOM_UPPER, NOM_FORE, NOM_HAND = 1.0, 1.0, 0.87, 0.3


def hand_forward(s, side):
    """How far ahead (+Y, the facing) the hand of `side` is, in torso.lx,
    following the forward kinematics of design section 3 on nominal bones."""
    sgn = 1.0 if side == "r" else -1.0
    rad = math.radians
    yaw = s["rot"]["torso"]
    th_u = yaw + s["rot"]["upperarm_" + side]
    th_f = th_u + s["rot"]["forearm_" + side]
    th_h = th_f + s["rot"]["hand_" + side]
    k_u = max(math.cos(rad(s["elev"]["upperarm_" + side])), 0.15)
    k_f = max(math.cos(rad(s["elev"]["forearm_" + side])), 0.15)
    sx = s["scale"]["torso"][0]
    # a bind arm points along +X (right) / -X (left); turning the vector
    # (sgn * L, 0) by th (clockwise on screen, +Y down) gives y = sgn*L*sin(th)
    y = s["pos"]["root"][1]
    y += sgn * NOM_SHOULDER * sx * math.sin(rad(yaw))
    y += sgn * NOM_UPPER * k_u * math.sin(rad(th_u))
    y += sgn * NOM_FORE * k_f * math.sin(rad(th_f))
    y += sgn * NOM_HAND * math.sin(rad(th_h))
    return y


def attack_side(clip, name=None):
    """The arm an attack clip attacks with: ATTACK_SIDE[name], else the arm it drives
    hardest (largest upper-arm sweep)."""
    if name in ATTACK_SIDE:
        return ATTACK_SIDE[name]
    best, side = -1.0, "r"
    for s in SIDES:
        keys = clip["rot"].get("upperarm_" + s)
        if not keys:
            continue
        vals = [k[1] for k in keys]
        if max(vals) - min(vals) > best:
            best, side = max(vals) - min(vals), s
    return side


def key_times(clip):
    ts = set()
    for g in TRACK_KEYS:
        for keys in clip[g].values():
            ts.update(k[0] for k in keys)
    return sorted(ts)


# Shape invariants of the attack clips (second authoring pass, 2026-12-06). The
# first pass pinned swing_right's upper arm to the old generator's curve
# (60 / -42 / 90 / 60 / 60 degrees); that curve was rejected on sight (a pre-jab
# on the way to the wind-up, the blade already past the target at the hit mark,
# a recovery that held still), so the pin is replaced by what the eye asked for.
BLADE_HOLD_DEG = 60.0     # Rigs/skeleton.json hands.hold.angles sword: blade vs hand axis
HIT_BLADE_TOL = {"swing_right": 30.0, "swing_left": 30.0, "thrust": 12.0, "thrust_left": 12.0,
                 "swing_2h": 30.0, "thrust_2h": 12.0}
REST_HAND_MAX = 1.30      # torso.lx: the rest hand stays this close ahead of the shoulder (the
                          # "relaxed hang" rest of 2026-12-08 measures 1.29: the arms angle slightly
                          # forward so they show their length; was 1.25 for the 78/12/-32 rest)


def hand_heading(s, side):
    """Cumulative screen angle of the hand of `side`, degrees (0 = the bind
    direction of the RIGHT arm, +90 = the facing)."""
    return (s["rot"]["torso"] + s["rot"]["upperarm_" + side]
            + s["rot"]["forearm_" + side] + s["rot"]["hand_" + side])


def blade_off_facing(s, side):
    """Degrees between a sword held in `side` (60 degree hold) and the facing."""
    sgn = 1.0 if side == "r" else -1.0
    a = sgn * hand_heading(s, side) + BLADE_HOLD_DEG - 90.0
    return abs((a + 180.0) % 360.0 - 180.0)


def check_data(rig, src, built, errs):
    """Schema plus the section 4.4 invariants on a built clip set."""
    validate_rig(rig, errs)
    if built.get("version") != VERSION:
        errs.append("clips.json: version %r, want %d" % (built.get("version"), VERSION))
    for g in ("rot", "elev"):
        if sorted(built.get("rest", {}).get(g, {})) != sorted(ARM_CH):
            errs.append("clips.json: rest.%s must list all six arm channels" % g)
    clips = built.get("clips", {})
    for name, c in clips.items():
        validate_clip(name, c, errs, built=True)
    if errs:
        return
    if built["rest"] != rest_block(rig):
        errs.append("clips.json: rest block does not match _rig.json")
    for name in REQUIRED_CLIPS:
        if name not in clips:
            errs.append("missing required clip %r" % name)
    rest = rest_sample(built)
    for name, c in clips.items():
        is_attack = name in ATTACK_CLIPS
        if is_attack and not c["marks"]:
            errs.append("%s: attack clip has no marks" % name)
        if c["marks"] and not is_attack:
            errs.append("%s: has marks but is not in ATTACK_CLIPS" % name)
        # a loop's first and last keys match
        if c["loop"]:
            bad = _diff(sample(built, name, 0.0), sample(built, name, c["length"]))
            if bad:
                errs.append("%s: loop does not close on %s" % (name, bad))
            if c["hold_last"]:
                errs.append("%s: a loop cannot hold_last" % name)
        # an "ends" clip starts and finishes on the rest pose
        policy = rig["policy"].get(name)
        if policy is None and "mirror_of" in src.get(name, {}):
            policy = rig["policy"].get(src[name]["mirror_of"])
        if policy == "ends":
            for t in (0.0, c["length"]):
                bad = _diff(sample(built, name, t), rest)
                if bad:
                    errs.append("%s: 'ends' clip is off the rest pose at t=%s on %s"
                                % (name, t, bad))
        # hit = the key where the attacking hand is furthest forward
        if c["marks"]:
            side = attack_side(c, name)
            ts = key_times(c)
            hit = c["marks"]["hit"]
            for m in c["marks"]:
                if not any(abs(c["marks"][m] - t) < EPS for t in ts):
                    errs.append("%s: mark %s=%s is not on a key time"
                                % (name, m, c["marks"][m]))
            if name == "cast_self" or name in GUN_CLIPS:
                continue      # cast_self: _check_cast's widest-at-hit rule; a shot: _check_gun's
            fwd = {t: hand_forward(sample(built, name, t), side) for t in ts}
            best = max(fwd, key=lambda t: fwd[t])
            if abs(best - hit) > EPS:
                errs.append("%s: hit mark %s is not where hand_%s is furthest forward"
                            " (key %s: %.3f vs %.3f torso.lx)"
                            % (name, hit, side, best, fwd[best],
                               fwd.get(hit, float("nan"))))
    # the rest pose stands: hands beside the flanks, not out in front
    for side in SIDES:
        f = hand_forward(rest, side)
        if not 0.0 <= f <= REST_HAND_MAX:
            errs.append("rest: hand_%s is %.2f torso.lx ahead of the shoulder line,"
                        " want 0..%s (a standing figure's arms hang)" % (side, f, REST_HAND_MAX))
    guard = clips.get(GUARD_2H)
    for name, c in clips.items():
        if not c["marks"] or name not in HIT_BLADE_TOL:
            continue
        side = attack_side(c, name)
        m = c["marks"]
        at = lambda t: sample(built, name, t)
        # at the hit mark a held blade points along the facing (thrust) or is
        # crossing the target in front (swing), never already past it
        off = blade_off_facing(at(m["hit"]), side)
        if off > HIT_BLADE_TOL[name]:
            errs.append("%s: at the hit mark the blade is %.0f degrees off the facing"
                        " (limit %.0f)" % (name, off, HIT_BLADE_TOL[name]))
        # the wind-up draws the hand back, never forward of the rest pose,
        # and no sample on the way there jabs forward
        # a two-handed attack winds up from the guard, not from the hanging rest pose
        rest_f = hand_forward(sample(built, GUARD_2H, 0.0) if name in CLIPS_2H and guard else rest, side)
        n = 12
        for i in range(1, n + 1):
            t = m["windup_end"] * i / n
            f = hand_forward(at(t), side)
            if f > rest_f + 0.05:
                errs.append("%s: the hand goes %.2f torso.lx forward of rest at t=%.3f,"
                            " during the wind-up (a pre-jab)" % (name, f - rest_f, t))
                break
        # the recovery moves: strike_end is not already the rest pose
        if not _diff(at(m["strike_end"]), at(c["length"]), 1.0):
            errs.append("%s: the recovery holds still (strike_end equals the end pose)" % name)
    _check_2h(src, built, errs)
    _check_bow(built, errs)
    _check_cast(rig, built, errs)
    for name, c in clips.items():
        if c.get("additive"):
            _check_additive(name, c, errs)
        elif name == HIT_CLIP:
            errs.append("%s: must be built additive (policy \"additive\" in _rig.json)" % name)
    _check_death(built, errs)
    _check_gun(rig, built, errs)
    # the left-hand twins are the exact mirror (channel order is not compared)
    for left, right in MIRROR_PAIRS:
        cr, cl = clips.get(right), clips.get(left)
        if not (cr and cl):
            continue
        want = mirror_clip(cr)
        for g in TRACK_KEYS + ("aux",):
            if want.get(g, {}) != cl.get(g, {}):
                errs.append("%s: %s is not the exact mirror of %s" % (left, g, right))
        for k in ("length", "loop", "hold_last", "marks"):
            if want[k] != cl[k]:
                errs.append("%s: %s differs from %s" % (left, k, right))
    # a mirrored attack drives the other hand
    for name, c in src.items():
        base = c.get("mirror_of")
        if base and name in clips and base in clips and clips[name]["marks"]:
            if attack_side(clips[name], name) == attack_side(clips[base], base):
                errs.append("%s: mirror drives the same hand as %s" % (name, base))


def _check_2h(src, built, errs):
    """guard_2h is one pose (a single key time in src); every two-handed attack starts and
    ends on it, so the stance layer hands over to the attack and back with no jump."""
    clips = built["clips"]
    guard = clips.get(GUARD_2H)
    present = [n for n in CLIPS_2H if n in clips]
    if not present:
        return
    if guard is None:
        errs.append("%s needs %s (they start and end on it)" % (", ".join(present), GUARD_2H))
        return
    g_src = src.get(GUARD_2H, {})
    times = set()
    for g in TRACK_KEYS:
        for keys in g_src.get(g, {}).values():
            times.update(float(k[0]) for k in keys)
    if len(times) != 1:
        errs.append("%s: must be one pose (one key time in src), got %s" % (GUARD_2H, sorted(times)))
    if guard["marks"]:
        errs.append("%s: a stance carries no marks" % GUARD_2H)
    gs = sample(built, GUARD_2H, 0.0)
    for name in present:
        c = clips[name]
        for g in ("rot", "elev"):
            for ch in guard[g]:
                keys = c[g].get(ch)
                if not keys:
                    errs.append("%s: does not drive %s.%s (the guard does)" % (name, g, ch))
                    continue
                for k in (keys[0], keys[-1]):
                    if abs(float(k[1]) - gs[g][ch]) > 1e-6:
                        errs.append("%s: %s.%s key at t=%s is %s, the guard's is %s (start and end on %s)"
                                    % (name, g, ch, k[0], k[1], gs[g][ch], GUARD_2H))


def _peak(keys, n):
    """(time, |value|) of the key with the largest magnitude (n values per key)."""
    best_t, best_v = 0.0, -1.0
    for k in keys:
        v = math.sqrt(sum(float(x) ** 2 for x in k[1:n + 1]))
        if v > best_v + EPS:
            best_t, best_v = float(k[0]), v
    return best_t, best_v


def additive_peak(c):
    """The shared peak key time of an additive clip (every track's largest |value| sits
    there: _check_additive), the time RigAnimator reads as the flinch's peak."""
    for g, n in (("pos", 2), ("rot", 1), ("elev", 1)):
        for keys in c.get(g, {}).values():
            return _peak(keys, n)[0]
    return 0.0


def _check_additive(name, c, errs):
    """An additive clip (hit_react): a short one-shot of offsets that start and end at
    zero and all peak together, small enough to lay over any pose."""
    length = float(c["length"])
    if c["loop"] or c["hold_last"]:
        errs.append("%s: an additive clip neither loops nor holds its last key" % name)
    if c["marks"]:
        errs.append("%s: an additive clip carries no marks" % name)
    if c.get("aux"):
        errs.append("%s: an additive clip carries no aux tracks" % name)
    if c.get("scale"):
        errs.append("%s: an additive clip drives no scale" % name)
    if any(ch.startswith("hand_") for ch in c.get("rot", {})):
        errs.append("%s: an additive clip drives no hand_* channel (the fists hold weapons)" % name)
    if not ADD_LEN[0] - EPS <= length <= ADD_LEN[1] + EPS:
        errs.append("%s: length %s outside %s..%s s" % (name, length, ADD_LEN[0], ADD_LEN[1]))
    peaks = set()
    for g, n, lim in (("rot", 1, ADD_ROT_MAX), ("elev", 1, ADD_ELEV_MAX), ("pos", 2, ADD_POS_MAX)):
        for ch, keys in c.get(g, {}).items():
            where = "%s.%s.%s" % (name, g, ch)
            for t in (0.0, length):
                if any(abs(v) > EPS for v in sample_keys(keys, t, n)):
                    errs.append("%s: not 0 at t=%s (an offset starts and ends at nothing)" % (where, t))
            pt, pv = _peak(keys, n)
            peaks.add(round(pt, 6))
            if pv > lim + EPS:
                errs.append("%s: |value| %.3f over the limit %s" % (where, pv, lim))
    if len(peaks) > 1:
        errs.append("%s: the tracks peak at different key times %s (want one shared peak)" % (name, sorted(peaks)))


def _check_death(built, errs):
    """death / death_mirror: hold_last one-shots from the rest pose to a body LYING on its
    back, read from directly above; the mirror exact; no arm tier pop mid-fall."""
    clips = built["clips"]
    rest = rest_sample(built)
    for name in DEATH_CLIPS:
        c = clips.get(name)
        if c is None:
            continue
        length = float(c["length"])
        if not c["hold_last"] or c["loop"]:
            errs.append("%s: a death clip holds its last key (hold_last) and does not loop" % name)
        if c["marks"] or name in ATTACK_CLIPS:
            errs.append("%s: a death clip is no attack (no marks)" % name)
        if not DEATH_LEN[0] - EPS <= length <= DEATH_LEN[1] + EPS:
            errs.append("%s: length %s outside %s..%s s" % (name, length, DEATH_LEN[0], DEATH_LEN[1]))
        need = ([("rot", ch) for ch in ARM_CH] + [("elev", ch) for ch in ELEV_CH]
                + [("pos", ch) for ch in POS_CH] + [("scale", "torso")])
        miss = ["%s.%s" % gc for gc in need if gc[1] not in c[gc[0]]]
        if miss:
            errs.append("%s: does not drive %s" % (name, ", ".join(miss)))
            continue
        s0 = sample(built, name, 0.0)
        for g, chans in (("rot", ARM_CH), ("elev", ELEV_CH)):
            for ch in chans:
                if abs(s0[g][ch] - rest[g][ch]) > EPS:
                    errs.append("%s: %s.%s starts at %s, the rest pose's is %s" % (name, g, ch, s0[g][ch], rest[g][ch]))
        e = sample(built, name, length)
        high = [ch for ch in ELEV_CH if e["elev"][ch] > LIE_ELEV_MAX + EPS]
        if len(high) > 1 or (high and (not high[0].startswith("forearm") or e["elev"][high[0]] > LIE_FOREARM_MAX + EPS)):
            errs.append("%s: lying, every arm elevation <= %s except one forearm <= %s; got %s"
                        % (name, LIE_ELEV_MAX, LIE_FOREARM_MAX, {ch: e["elev"][ch] for ch in ELEV_CH}))
        ry = e["pos"]["root"][1]
        if ry > LIE_ROOT_Y_MAX + EPS:
            errs.append("%s: lying, root.y %.3f > %s (the trunk has not dropped back)" % (name, ry, LIE_ROOT_Y_MAX))
        if abs(e["pos"]["root"][0]) > LIE_ROOT_X_MAX + EPS:
            errs.append("%s: lying, |root.x| %.3f > %s" % (name, abs(e["pos"]["root"][0]), LIE_ROOT_X_MAX))
        sy = e["scale"]["torso"][1]
        if not LIE_SCALE_Y_END[0] - EPS <= sy <= LIE_SCALE_Y_END[1] + EPS:
            errs.append("%s: lying, scale.torso.y %.3f outside %s" % (name, sy, LIE_SCALE_Y_END))
        if e["pos"]["head"][1] + ry > LIE_HEAD_Y_MAX + EPS:
            errs.append("%s: lying, head.y + root.y %.3f > %s (the head is not past the shoulder line)"
                        % (name, e["pos"]["head"][1] + ry, LIE_HEAD_Y_MAX))
        for t in key_times(c):
            s = sample(built, name, t)
            if not LIE_SCALE_Y_ALL[0] - EPS <= s["scale"]["torso"][1] <= LIE_SCALE_Y_ALL[1] + EPS:
                errs.append("%s: scale.torso.y %.3f at t=%s outside %s" % (name, s["scale"]["torso"][1], t, LIE_SCALE_Y_ALL))
            for foot in ("foot_l", "foot_r"):
                fy = s["pos"]["root"][1] + s["pos"][foot][1]
                if not LIE_FOOT_Y[0] - EPS <= fy <= LIE_FOOT_Y[1] + EPS:
                    errs.append("%s: root.y + %s.y = %.3f at t=%s outside %s (the feet stay put)"
                                % (name, foot, fy, t, LIE_FOOT_Y))
        _check_arm_tiers(built, name, errs)
    d, m = clips.get("death"), clips.get("death_mirror")
    if d and m:
        want = mirror_clip(d)
        for g in TRACK_KEYS:
            if want[g] != m[g]:
                errs.append("death_mirror: %s is not the exact mirror of death" % g)
        for k in ("length", "loop", "hold_last", "marks"):
            if want[k] != m[k]:
                errs.append("death_mirror: %s differs from death" % k)


def arm_tiers(built, name, race=TIER_RACE):
    """[(t, {side: behind})] at TIER_HZ through a clip, on a race's frames (pose.fk and
    anim_sheet.PosedRig.arms_behind's test). Reads Rigs/races (the only check that does)."""
    from . import core, pose
    frames = core.load_race(race)["frames"]
    tor = frames["torso"]
    fx, fy = -float(tor["ax"][1]), float(tor["ax"][0])
    length = float(built["clips"][name]["length"])
    n = int(math.ceil(length * TIER_HZ - EPS))
    out = []
    for i in range(n + 1):
        t = min(i / TIER_HZ, length)
        aff = pose.fk(frames, pose.sample(built, name, t))
        a = aff["torso"]
        front = (a[0] * fx + a[2] * fy, a[1] * fx + a[3] * fy)
        row = {}
        for sn in SIDES:
            fu, ff = frames["upperarm_" + sn], frames["forearm_" + sn]
            pu = pose.apply(aff["upperarm_" + sn], fu["o"])
            pf = pose.apply(aff["forearm_" + sn], ff["o"])
            row[sn] = ((pf[0] - pu[0]) * front[0] + (pf[1] - pu[1]) * front[1]) / float(fu["lx"]) < ARM_BEHIND
        out.append((t, row))
    return out


def _check_arm_tiers(built, name, errs, max_flips=1):
    rows = arm_tiers(built, name)
    for sn in SIDES:
        flips = [t for (t0, r0), (t, r1) in zip(rows, rows[1:]) if r0[sn] != r1[sn]]
        if len(flips) > max_flips:
            errs.append("%s: arm %s changes draw tier %d times (at %s), at most %s"
                        % (name, sn, len(flips), ", ".join("%.3f" % t for t in flips),
                           "once" if max_flips == 1 else max_flips))
        for t in flips:
            if TIER_QUIET[0] < t < TIER_QUIET[1]:
                errs.append("%s: arm %s changes draw tier at %.3f s, inside %s s (a pop mid-fall)"
                            % (name, sn, t, TIER_QUIET))


def hand_lateral(s, side):
    """How far out to the side of the midline (pack x) the hand of `side` is, in torso.lx,
    on the nominal bones of hand_forward (positive: the right, +X)."""
    sgn = 1.0 if side == "r" else -1.0
    rad = math.radians
    yaw = s["rot"]["torso"]
    th_u = yaw + s["rot"]["upperarm_" + side]
    th_f = th_u + s["rot"]["forearm_" + side]
    th_h = th_f + s["rot"]["hand_" + side]
    k_u = max(math.cos(rad(s["elev"]["upperarm_" + side])), 0.15)
    k_f = max(math.cos(rad(s["elev"]["forearm_" + side])), 0.15)
    sx = s["scale"]["torso"][0]
    x = s["pos"]["root"][0]
    x += sgn * NOM_SHOULDER * sx * math.cos(rad(yaw))
    x += sgn * NOM_UPPER * k_u * math.cos(rad(th_u))
    x += sgn * NOM_FORE * k_f * math.cos(rad(th_f))
    x += sgn * NOM_HAND * math.cos(rad(th_h))
    return x


def _check_cast(rig, built, errs):
    """The spell casts (cast, cast_left, cast_self): their two extra marks in order on key
    times, policy ends, no foot tracks, a small root and a torso swell only; cast level
    and along the facing at hit, the hand gathered at the midline at charge; cast_self
    mirror-symmetric with the hands spread widest at hit; cast_left the exact mirror of
    cast; and no arm changes draw tier at all (the off arm never goes behind the body)."""
    clips = built["clips"]
    for name in CAST_CLIPS:
        c = clips.get(name)
        if c is None:
            continue
        m = c["marks"]
        if not all(k in m for k in MARKS + CAST_MARKS):
            errs.append("%s: a cast carries the marks %s" % (name, list(MARKS + CAST_MARKS)))
            continue
        length = float(c["length"])
        order = [0.0, m["charge"], m["push"], m["windup_end"], m["hit"], m["strike_end"], length]
        if any(b <= a + EPS for a, b in zip(order, order[1:])):
            errs.append("%s: marks out of order: need 0 < charge < push < windup_end < hit < strike_end < length"
                        % name)
        policy = rig["policy"].get(name)
        if policy is None and name == "cast_left":
            policy = rig["policy"].get("cast")
        if policy != "ends":
            errs.append("%s: policy %r, a cast is \"ends\" (it starts and finishes on the rest pose)" % (name, policy))
        feet = [ch for ch in c["pos"] if ch.startswith("foot_")]
        if feet:
            errs.append("%s: drives %s (a cast leaves the feet to the walk)" % (name, ", ".join(feet)))
        for k in c["pos"].get("root", []):
            if math.hypot(k[1], k[2]) > CAST_ROOT_MAX + EPS:
                errs.append("%s: pos.root key at t=%s is %.3f torso.lx from the stance, limit %s"
                            % (name, k[0], math.hypot(k[1], k[2]), CAST_ROOT_MAX))
        for ch, keys in c["scale"].items():
            if ch != "torso":
                errs.append("%s: scale.%s (a cast scales the torso only)" % (name, ch))
                continue
            for k in keys:
                if not (CAST_SCALE[0] - EPS <= k[1] <= CAST_SCALE[1] + EPS and CAST_SCALE[0] - EPS <= k[2] <= CAST_SCALE[1] + EPS):
                    errs.append("%s: scale.torso key at t=%s is (%s, %s), outside %s"
                                % (name, k[0], k[1], k[2], CAST_SCALE))
        side = attack_side(c, name)
        s_charge = sample(built, name, m["charge"])
        mid = abs(hand_lateral(s_charge, side))
        if mid > CAST_CHARGE_MID + EPS:
            errs.append("%s: at charge hand_%s is %.2f torso.lx off the midline, limit %s (gathered at the chest)"
                        % (name, side, mid, CAST_CHARGE_MID))
        s_hit = sample(built, name, m["hit"])
        if name in ("cast", "cast_left"):
            head = hand_heading(s_hit, side) + (0.0 if side == "r" else 180.0)   # a left bind arm points -X
            off = abs((head - CAST_HIT_HEADING[0] + 180.0) % 360.0 - 180.0)
            if off > CAST_HIT_HEADING[1] + EPS:
                errs.append("%s: at hit hand_%s heads %.1f degrees off the facing, limit %s"
                            % (name, side, off, CAST_HIT_HEADING[1]))
            for b in ("upperarm_", "forearm_"):
                e = s_hit["elev"][b + side]
                if e > CAST_HIT_ELEV_MAX + EPS:
                    errs.append("%s: at hit elev.%s%s is %s, limit %s (the arm is level)"
                                % (name, b, side, e, CAST_HIT_ELEV_MAX))
        else:
            for t in key_times(c):
                s = sample(built, name, t)
                for b in BONES:
                    if abs(s["rot"][b + "_l"] + s["rot"][b + "_r"]) > 1e-6:
                        errs.append("%s: not mirror-symmetric at t=%s: rot.%s_l %s vs rot.%s_r %s"
                                    % (name, t, b, s["rot"][b + "_l"], b, s["rot"][b + "_r"]))
                for b in ("upperarm", "forearm"):
                    if abs(s["elev"][b + "_l"] - s["elev"][b + "_r"]) > 1e-6:
                        errs.append("%s: not mirror-symmetric at t=%s: elev.%s_l %s vs elev.%s_r %s"
                                    % (name, t, b, s["elev"][b + "_l"], b, s["elev"][b + "_r"]))
                if abs(s["rot"]["torso"]) > EPS or abs(s["pos"]["root"][0]) > EPS:
                    errs.append("%s: turns or shifts sideways at t=%s (a self cast is symmetric)" % (name, t))
            spread = {t: hand_lateral(sample(built, name, t), "r") - hand_lateral(sample(built, name, t), "l")
                      for t in key_times(c)}
            best = max(spread, key=lambda t: spread[t])
            if abs(best - m["hit"]) > EPS:
                errs.append("%s: the hands are spread widest at t=%s (%.2f torso.lx), not at hit %s (%.2f)"
                            % (name, best, spread[best], m["hit"], spread.get(m["hit"], float("nan"))))
        _check_arm_tiers(built, name, errs, max_flips=0)
    c, cl = clips.get("cast"), clips.get("cast_left")
    if c and cl:
        want = mirror_clip(c)
        for g in TRACK_KEYS:
            if want[g] != cl[g]:
                errs.append("cast_left: %s is not the exact mirror of cast" % g)
        for k in ("length", "loop", "hold_last", "marks"):
            if want[k] != cl[k]:
                errs.append("cast_left: %s differs from cast" % k)


def _check_bow(built, errs):
    """bow_draw: the stave across the aim line at full draw and release, the string
    drawn through the wind-up and let go after it, a draw that only deepens, and the bow
    arm out toward the target."""
    c = built["clips"].get("bow_draw")
    if c is None:
        return
    m = c["marks"]
    aux = c.get("aux", {})
    for ch in ("reach", "hand", "string"):
        if ch not in aux:
            errs.append("bow_draw: aux.%s is missing" % ch)
    if errs:
        return
    av = lambda ch, t: sample_keys(aux[ch], t, 1)[0] if ch in aux else 0.0
    for mk in ("windup_end", "hit"):
        s = sample(built, "bow_draw", m[mk])
        off = abs((hand_heading(s, "r") + BOW_HOLD_DEG - 180.0 + 180.0) % 360.0 - 180.0)
        if off > BOW_STAVE_TOL:
            errs.append("bow_draw: at %s the stave is %.1f degrees off across the aim line (limit %.0f)"
                        % (mk, off, BOW_STAVE_TOL))
    w = m["windup_end"]
    if av("string", w) < 0.5 or abs(av("hand", w) - 1.0) > 1e-6 or av("reach", w) < 1.0 - 1e-6:
        errs.append("bow_draw: at windup_end the string must be drawn (string >= 0.5), at full depth"
                    " (hand 1) and held (reach 1): got %.2f / %.2f / %.2f"
                    % (av("string", w), av("hand", w), av("reach", w)))
    t0 = None
    for k in aux["string"]:
        if k[1] >= 0.5:
            t0 = k[0]
            break
    if t0 is not None:
        prev = -1.0
        for i in range(25):
            t = t0 + (w - t0) * i / 24.0
            h = av("hand", t)
            if h < prev - 1e-9:
                errs.append("bow_draw: the draw slackens at t=%.3f (hand %.3f after %.3f)" % (t, h, prev))
                break
            prev = h
    for i in range(1, 25):
        t = w + 0.001 + (c["length"] - w - 0.001) * i / 24.0
        if av("string", t) >= 0.5:
            errs.append("bow_draw: the string is still drawn at t=%.3f, after windup_end (the release)" % t)
            break
    s = sample(built, "bow_draw", w)
    sx = s["scale"]["torso"][0]
    shoulder = s["pos"]["root"][1] + NOM_SHOULDER * sx * math.sin(math.radians(s["rot"]["torso"]))
    ahead = hand_forward(s, "r") - shoulder
    if ahead < BOW_REACH_MIN * (NOM_UPPER + NOM_FORE):
        errs.append("bow_draw: at full draw the bow hand is %.2f torso.lx ahead of its shoulder, want >= %.2f"
                    % (ahead, BOW_REACH_MIN * (NOM_UPPER + NOM_FORE)))


def gun_hold_angle(item_id=GUN_ITEM):
    """hold.angle of a firearm's pack (Rigs/items/<id>/item.json): degrees from the hand axis to
    the muzzle, positive toward the front (core.hold_angle)."""
    path = os.path.join(PROJECT, "Rigs", "items", item_id, "item.json")
    item = _load(path)
    return float(item.get("hold", {}).get("angle", 0.0))


def muzzle_off_facing(s, side, hold_deg):
    """Signed degrees a gun held in `side` points away from the facing: + = outward (away
    from the body's midline: toward +X for the right hand, -X for the left)."""
    sgn = 1.0 if side == "r" else -1.0
    a = sgn * hand_heading(s, side) + hold_deg - 90.0
    return -((a + 180.0) % 360.0 - 180.0)


def hand_point(s, side):
    """(lateral, forward) of the hand of `side` on hand_forward's nominal bones, torso.lx."""
    return hand_lateral(s, side), hand_forward(s, side)


def _check_gun(rig, built, errs):
    """shoot (shoot_left is held to be its exact mirror): marks in ranged_bullet's proportions,
    a still aim plateau that ends on the shot with the muzzle on the facing and the arm level,
    the hand furthest forward there; at hit the kick (the hand back, the muzzle out), settling
    at strike_end; no feet, root or head pos; aux aim on through the shot; no arm tier flip."""
    c = built["clips"].get("shoot")
    if c is None:
        return
    name = "shoot"
    m = c["marks"]
    length = float(c["length"])
    if not all(k in m for k in MARKS):
        errs.append("%s: a shot carries the marks %s" % (name, list(MARKS)))
        return
    w, h, e = float(m["windup_end"]), float(m["hit"]), float(m["strike_end"])
    tot = sum(GUN_MARKS)
    for got, want, what in ((w / length, GUN_MARKS[0] / tot, "windup_end / length"),
                            ((e - w) / length, GUN_MARKS[1] / tot, "(strike_end - windup_end) / length"),
                            ((length - e) / length, GUN_MARKS[2] / tot, "(length - strike_end) / length")):
        if abs(got - want) > GUN_MARK_TOL + EPS:
            errs.append("%s: %s is %.3f, ranged_bullet's phases want %.3f (+- %s)" % (name, what, got, want, GUN_MARK_TOL))
    if abs(h - (w + e) * 0.5) > EPS:
        errs.append("%s: hit %s is not the middle of STRIKE (%s)" % (name, h, (w + e) * 0.5))
    policy = rig["policy"].get(name)
    if policy != "ends":
        errs.append("%s: policy %r, a shot is \"ends\" (it starts and finishes on the rest pose)" % (name, policy))
    for ch in c["pos"]:
        errs.append("%s: drives pos.%s (a shot leaves the root, the head and the feet to the walk)" % (name, ch))
    try:
        hold = gun_hold_angle()
    except (OSError, ValueError) as ex:
        errs.append("%s: cannot read the %s pack's hold.angle: %s" % (name, GUN_ITEM, ex))
        return
    side = "r"
    at = lambda t: sample(built, name, t)
    # the plateau: nothing moves over [GUN_PLATEAU x w, w]
    s_w = at(w)
    p_w = hand_point(s_w, side)
    mz_w = muzzle_off_facing(s_w, side, hold)
    n = 10
    for i in range(n + 1):
        t = w * (GUN_PLATEAU + (1.0 - GUN_PLATEAU) * i / n)
        s = at(t)
        p = hand_point(s, side)
        if math.hypot(p[0] - p_w[0], p[1] - p_w[1]) > GUN_PLATEAU_MOVE + EPS:
            errs.append("%s: the hand moves %.3f torso.lx at t=%.3f, inside the aim plateau [%.3f, %s] (limit %s)"
                        % (name, math.hypot(p[0] - p_w[0], p[1] - p_w[1]), t, GUN_PLATEAU * w, w, GUN_PLATEAU_MOVE))
            break
        if abs(muzzle_off_facing(s, side, hold) - mz_w) > GUN_PLATEAU_TURN + EPS:
            errs.append("%s: the muzzle turns %.2f degrees at t=%.3f, inside the aim plateau (limit %s)"
                        % (name, abs(muzzle_off_facing(s, side, hold) - mz_w), t, GUN_PLATEAU_TURN))
            break
    # the shot: muzzle on the facing, arm level, the hand furthest forward
    if abs(mz_w) > GUN_AIM_TOL + EPS:
        errs.append("%s: at windup_end (the shot) the muzzle is %.1f degrees off the facing, limit %s"
                    % (name, mz_w, GUN_AIM_TOL))
    for b in ("upperarm_", "forearm_"):
        ev = s_w["elev"][b + side]
        if ev > GUN_AIM_ELEV_MAX + EPS:
            errs.append("%s: at windup_end elev.%s%s is %s, limit %s (the arm is level)"
                        % (name, b, side, ev, GUN_AIM_ELEV_MAX))
    fwd = {t: hand_forward(at(t), side) for t in key_times(c)}
    best = max(fwd.values())
    if fwd.get(w, -1e9) < best - 1e-6:
        errs.append("%s: the hand is furthest forward at t=%s (%.3f torso.lx), not at the shot %s (%.3f)"
                    % (name, max(fwd, key=lambda t: fwd[t]), best, w, fwd.get(w, float("nan"))))
    # the kick
    s_h = at(h)
    back = hand_forward(s_w, side) - hand_forward(s_h, side)
    if not GUN_KICK_BACK[0] - EPS <= back <= GUN_KICK_BACK[1] + EPS:
        errs.append("%s: at hit the hand is %.3f torso.lx behind the shot, want %s" % (name, back, GUN_KICK_BACK))
    turn = muzzle_off_facing(s_h, side, hold)
    if not GUN_KICK_TURN[0] - EPS <= turn <= GUN_KICK_TURN[1] + EPS:
        errs.append("%s: at hit the muzzle is %.1f degrees outward, want %s" % (name, turn, GUN_KICK_TURN))
    f_e = hand_forward(at(e), side)
    if not hand_forward(s_h, side) - EPS <= f_e <= hand_forward(s_w, side) + EPS:
        errs.append("%s: at strike_end the hand (%.3f) is not between the kick (%.3f) and the shot (%.3f)"
                    % (name, f_e, hand_forward(s_h, side), hand_forward(s_w, side)))
    # aux aim: 0 at the ends, 1 from the shot through strike_end, never falling in the windup
    aux = c.get("aux", {}).get("aim")
    if not aux:
        errs.append("%s: aux.aim is missing" % name)
    else:
        av = lambda t: sample_keys(aux, t, 1)[0]
        if abs(av(0.0)) > EPS or abs(av(length)) > EPS:
            errs.append("%s: aux.aim must be 0 at the start and the end" % name)
        for i in range(11):
            t = w + (e - w) * i / 10.0
            if abs(av(t) - 1.0) > EPS:
                errs.append("%s: aux.aim is %.3f at t=%.3f, want 1 from the shot through strike_end" % (name, av(t), t))
                break
        prev = -1.0
        for i in range(25):
            t = w * i / 24.0
            if av(t) < prev - 1e-9:
                errs.append("%s: aux.aim falls during the windup at t=%.3f" % (name, t))
                break
            prev = av(t)
    _check_arm_tiers(built, name, errs, max_flips=0)


def cmd_dump(args):
    """Print one built clip as build writes it (fresh from src/, not from clips.json)."""
    rig, src = load_src()
    built, _drafts = build_data(rig, src)
    c = built["clips"].get(args.name)
    if c is None:
        print("no built clip %r (built: %s)" % (args.name, ", ".join(built["clips"])))
        return 1
    print(json.dumps(args.name) + ": " + _dump_clip(c, ""))
    return 0


def cmd_check(_args):
    errs = []
    try:
        rig, src = load_src()
        fresh, drafts = build_data(rig, src)
    except ClipError as e:
        print("FAIL clips check\n%s" % e)
        return 1
    if not os.path.isfile(BUILT_PATH):
        print("FAIL clips check\nmissing %s (run build)" % _rel(BUILT_PATH))
        return 1
    with open(BUILT_PATH, encoding="utf-8", newline="") as f:
        on_disk = f.read().replace("\r\n", "\n")
    try:
        built = json.loads(on_disk)
    except ValueError as e:
        print("FAIL clips check\nclips.json is not JSON: %s" % e)
        return 1
    if on_disk != dump_built(fresh):
        errs.append("clips.json is stale or hand-edited: run"
                    " `python -m tools.rigkit.clips build`")
    check_data(rig, src, built, errs)
    for name, c in built.get("clips", {}).items():
        marks = c.get("marks") or {}
        tail = ""
        if marks:
            tail = "  marks " + " ".join("%s=%s" % (m, marks.get(m)) for m in MARKS + CAST_MARKS if m in marks)
        src_c = src.get(name, {})
        kind = (("mirror_of " + src_c["mirror_of"]) if "mirror_of" in src_c
                else rig["policy"].get(name, "none"))
        if c.get("hold_last"):
            tail += "  hold_last"
        if c.get("additive"):
            tail += "  peak %s" % additive_peak(c)
        print("  %-12s %5.2fs %-5s %-22s%s"
              % (name, c.get("length", 0), "loop" if c.get("loop") else "once",
                 kind, tail))
    if drafts:
        print("  drafts, not built (M2): %s" % ", ".join(drafts))
    sr = built.get("clips", {}).get("swing_right", {}).get("rot", {}).get("upperarm_r", [])
    print("  swing_right upperarm_r: " + ", ".join("%s deg @ %ss" % (k[1], k[0]) for k in sr))
    if errs:
        print("FAIL clips check (%d)" % len(errs))
        for e in errs:
            print("  " + e)
        return 1
    print("PASS clips check: %d clips; %s are the exact mirrors of %s"
          % (len(built["clips"]), ", ".join(l for l, r in MIRROR_PAIRS if l in built["clips"]),
             ", ".join(r for l, r in MIRROR_PAIRS if l in built["clips"])))
    return 0


# --------------------------------------------------------------------------
# import (the only code that reads the external generator; read-only)
# --------------------------------------------------------------------------

GEN_SNIPPET = (
    "import json, sys, export_godot as E\n"
    "A = E.animations(None, ('l', 'r'))\n"
    "out = {n: {'length': A[n]['length'], 'loop': A[n]['loop'],\n"
    "           'tracks': A[n].get('tracks', {}),\n"
    "           'pos_tracks': A[n].get('pos_tracks', {}),\n"
    "           'elev': A[n].get('elev', {})} for n in ('idle', 'walk')}\n"
    "sys.stdout.write('CLIPS_JSON ' + json.dumps(out))\n"
)

# the generator's REST_POLICY (export_godot.py:338-344) plus the two clips it
# authors directly on the rest pose
IMPORT_POLICY = {
    "swing_right": "ends", "swing_left": "ends", "thrust": "ends",
    "bow_draw": "start", "idle": "absolute", "walk": "absolute",
    "drink": "ends", "shield_guard": "start",
    "laugh": "relative", "cheer": "relative", "hit_react": "relative",
}
IMPORT_SPAN_PX = 233.5          # the generator's ELF_SPAN (467) / 2
IMPORT_REST = {"rot": {"upperarm": 60, "forearm": 35, "hand": 10},
               "elev": {"upperarm": 63, "forearm": 40, "hand": 0}}
M1_CLIPS = ("idle", "walk", "swing_right", "swing_left", "thrust")
HOLD_LAST = ("death", "bow_draw", "shield_guard")


def _convert(name, old, span):
    """An old-format clip (tracks / pos_tracks / elev, pixels) -> a src clip."""
    c = {"name": name, "length": _num(old["length"]),
         "loop": bool(old.get("loop", False)), "hold_last": name in HOLD_LAST}
    rot, elev, pos = {}, {}, {}
    for ch, keys in old.get("tracks", {}).items():
        if ch not in ROT_CH:
            raise ClipError("%s: rotation channel %r has no rig2 frame" % (name, ch))
        rot[ch] = [_key(t, [v]) for t, v in keys]
    for ch, keys in old.get("elev", {}).items():
        if ch not in ELEV_CH:
            continue                   # hands are never foreshortened
        elev[ch] = [_key(t, [v]) for t, v in keys]
    for ch, keys in old.get("pos_tracks", {}).items():
        if ch not in POS_RENAME:
            raise ClipError("%s: position channel %r has no rig2 frame" % (name, ch))
        pos[POS_RENAME[ch]] = [_key(t, [x / span, y / span]) for t, x, y in keys]
    c["rot"] = {ch: rot[ch] for ch in ROT_CH if ch in rot}
    c["elev"] = {ch: elev[ch] for ch in ELEV_CH if ch in elev}
    c["pos"] = {ch: pos[ch] for ch in POS_CH if ch in pos}
    c["scale"] = {}
    return c


def _sine_keys(length, n, fn):
    """n + 1 keys over one loop; fn(sin(phase)) -> value list."""
    return [_key(length * i / n, fn(math.sin(2.0 * math.pi * i / n)))
            for i in range(n + 1)]


def author_m1(clips):
    """The M1 authoring pass on top of the raw import (package M1-A). It runs
    as part of `import`, so `import --force` reproduces the FIRST committed
    sources. Those were rejected on sight and re-authored by hand (rest pose,
    idle, walk, swing_right, thrust: Rigs/clips/README.md "Second pass"); the
    current sources live only in Rigs/clips/src and `check` no longer accepts
    what this function writes. Do not run `import --force`."""
    # swings: contact marks, about 10 degrees of torso yaw into the swing
    sr = clips["swing_right"]
    sr["marks"] = {"windup_end": 0.15, "hit": 0.32, "strike_end": 0.48}
    sr["rot"]["torso"] = [[0, 0], [0.15, -5], [0.32, 10], [0.48, 6], [0.65, 0]]
    old_left = clips.get("swing_left", {})
    new_left = mirror_clip(sr)
    for ch in ("upperarm_l", "forearm_l", "hand_l"):
        if old_left.get("rot", {}).get(ch) != new_left["rot"].get(ch):
            print("  note: the generator's swing_left.%s is not the mirror of"
                  " swing_right; mirror_of replaces it" % ch)
    clips["swing_left"] = {"mirror_of": "swing_right"}
    # thrust: hit = the key where the hand is furthest forward (0.30: the same
    # arm pose as 0.44 but the deeper lunge)
    clips["thrust"]["marks"] = {"windup_end": 0.16, "hit": 0.3, "strike_end": 0.44}
    # walk: feet slide 0.12 torso.lx in anti-phase (the import's 15 px is
    # 0.064); the outward splay keeps its imported size. The torso yaws 4
    # degrees against the leading foot (foot_l leads when sin > 0: the right
    # shoulder comes forward, a positive yaw) and the head turns back by the
    # same amount, so it keeps facing the way the character walks.
    w = clips["walk"]
    length = w["length"]
    splay = max(abs(k[1]) for k in w["pos"]["foot_l"])
    w["pos"]["foot_l"] = _sine_keys(length, 8, lambda s: [-splay * max(0.0, s), 0.12 * s])
    w["pos"]["foot_r"] = _sine_keys(length, 8, lambda s: [splay * max(0.0, -s), -0.12 * s])
    w["rot"]["torso"] = _sine_keys(length, 8, lambda s: [4.0 * s])
    w["rot"]["head"] = _sine_keys(length, 8, lambda s: [-4.0 * s])
    w["rot"] = {ch: w["rot"][ch] for ch in ROT_CH if ch in w["rot"]}
    # idle: 1.5 % torso breath, 2 degrees of head drift, feet planted (feet
    # follow the root, so they carry the exact opposite of the root sway)
    i = clips["idle"]
    i["scale"] = {"torso": [[0, 1, 1], [1.4, 1.015, 1.015, "smooth"],
                            [2.8, 1, 1, "smooth"]]}
    i["rot"]["head"] = [[0, 0], [0.7, 2, "smooth"], [2.1, -2, "smooth"],
                        [2.8, 0, "smooth"]]
    i["rot"] = {ch: i["rot"][ch] for ch in ROT_CH if ch in i["rot"]}
    for foot in ("foot_l", "foot_r"):
        i["pos"][foot] = [_key(k[0], [-k[1], -k[2]]) for k in i["pos"]["root"]]


def cmd_import(args):
    gen = args.gen
    tools = os.path.join(gen, "tools")
    clip_dir = os.path.join(gen, "godot", "clips")
    if not os.path.isfile(os.path.join(tools, "export_godot.py")) or not os.path.isdir(clip_dir):
        print("FAIL import: no generator at %s" % gen)
        return 1
    existing = [f for f in (os.listdir(SRC_DIR) if os.path.isdir(SRC_DIR) else [])
                if f.endswith(".json")]
    if existing and not args.force:
        print("FAIL import: %s already holds %d file(s). They are hand-edited; pass"
              " --force to overwrite them with a fresh import." % (_rel(SRC_DIR), len(existing)))
        return 1
    # idle and walk: the generator's computed curves. -B: write no .pyc there.
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", PYTHONIOENCODING="utf-8")
    p = subprocess.run([sys.executable, "-B", "-c", GEN_SNIPPET], cwd=tools, env=env,
                       capture_output=True, text=True)
    if p.returncode != 0 or "CLIPS_JSON " not in p.stdout:
        print("FAIL import: the generator did not run\n%s\n%s"
              % (p.stdout[-2000:], p.stderr[-2000:]))
        return 1
    computed = json.loads(p.stdout.split("CLIPS_JSON ", 1)[1])
    clips = {n: _convert(n, computed[n], IMPORT_SPAN_PX) for n in ("idle", "walk")}
    # everything else: the authored, bind-relative JSON files, read as data
    for fn in sorted(os.listdir(clip_dir)):
        if not fn.endswith(".json"):
            continue
        old = _load(os.path.join(clip_dir, fn))
        name = old.get("name") or fn[:-5]
        if name in clips:
            continue
        clips[name] = _convert(name, old, IMPORT_SPAN_PX)
    author_m1(clips)
    for name, c in clips.items():
        if name not in M1_CLIPS:
            c["draft"] = True          # raw import, kept for M2, not built
    rig = {"version": VERSION, "pos_unit": "torso.lx", "import_span_px": IMPORT_SPAN_PX,
           "rest": IMPORT_REST,
           "policy": {n: m for n, m in IMPORT_POLICY.items() if n in clips}}
    for f in existing:
        if f[:-5] not in clips and f != "_rig.json":
            print("  note: %s is not in the generator; left as it is" % f)
    _write(RIG_PATH, dump_rig(rig))
    for name, c in clips.items():
        _write(os.path.join(SRC_DIR, name + ".json"), dump_src_clip(c))
    print("imported %d clips into %s: %s"
          % (len(clips), _rel(SRC_DIR), ", ".join(sorted(clips))))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    pi = sub.add_parser("import", help="one-off: read the old generator (read-only) into src/")
    pi.add_argument("--gen", default=os.environ.get("RIGKIT_GEN", DEFAULT_GEN))
    pi.add_argument("--force", action="store_true", help="overwrite hand-edited src files")
    sub.add_parser("build", help="src/ -> clips.json")
    sub.add_parser("check", help="validate src/ and clips.json")
    pd = sub.add_parser("dump", help="print one clip as build resolves it")
    pd.add_argument("name")
    args = ap.parse_args(argv)
    try:
        return {"import": cmd_import, "build": cmd_build, "check": cmd_check, "dump": cmd_dump}[args.cmd](args)
    except ClipError as e:
        print("FAIL clips %s\n%s" % (args.cmd, e))
        return 1


if __name__ == "__main__":
    sys.exit(main())
