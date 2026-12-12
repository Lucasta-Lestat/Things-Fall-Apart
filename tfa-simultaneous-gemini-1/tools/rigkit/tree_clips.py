"""Creature clips: Rigs/clips/<family>/src/*.json -> Rigs/clips/<family>/clips.json
(docs/design/rig2_creatures.md 6).

    python -m tools.rigkit.tree_clips build --family quadruped
    python -m tools.rigkit.tree_clips check --family quadruped
    python -m tools.rigkit.tree_clips dump walk --family quadruped

Source format: the humanoid one minus `elev` and `aux`: name, length, loop, hold_last, rot,
pos, scale, marks, notes; keys [t, v] / [t, x, y] with an optional "smooth"; mirror_of. Rest
is all zeros. One source-only addition, expanded here into plain keys so the engine twin
reads only the built file: a `gait` block (walk cycles).

    "gait": {"keys": 16, "duty": 0.6,
             "phase": {"leg_rl": 0.0, ...},            share of the cycle the leg's stance starts at
             "reach": {"leg_r*": 0.20, ...},           units fore and aft of the stride centre
             "bias": {"leg_r*": -0.09},                the stride centre, units ahead of the bind paw
             "lift_scale": [along, across],            the leg's scale at mid swing
             "tuck": 0.03,                             units toward the midline at mid swing
             "waves": {"rot.hips": {"amp": 4, "lag": 0.25}, "pos.root.x": {...}}}
                                                       amp * sin(2 pi (t / length - lag))

Per leg, u = (t / length - phase) mod 1: stance (u < duty) pos.y runs linearly from +reach
to -reach (plus bias); swing smoothsteps back, tucks and lifts.
"""
import argparse
import fnmatch
import json
import math
import os
import sys

from . import core
from . import tree_pose as tp

ND = 4
POLICIES = ("absolute", "ends", "additive")
ADDITIVE_ROT_MAX = 15.0
ADDITIVE_POS_MAX = 0.25
ADDITIVE_LENGTH = (0.3, 0.5)
DEATH_LENGTH = (0.8, 1.4)


def src_dir(family):
    return os.path.join(core.RIGS, "clips", family, "src")


def load_src(family):
    d = src_dir(family)
    rig = core.load_json(os.path.join(d, "_rig.json"))
    clips = {}
    for fn in sorted(os.listdir(d)):
        if fn.endswith(".json") and not fn.startswith("_"):
            c = core.load_json(os.path.join(d, fn))
            clips[c["name"]] = c
    return rig, clips


def _r(v):
    v = round(float(v), ND)
    return 0.0 if v == 0 else v


def _key(k, n):
    out = [_r(k[0])] + [_r(k[1 + i]) for i in range(n)]
    if len(k) > n + 1:
        out.append(k[n + 1])
    return out


def _match(table, name, default=None):
    for pat, v in table.items():
        if fnmatch.fnmatchcase(name, pat):
            return v
    return default


def expand_gait(clip):
    """The plain rot / pos / scale tracks of a clip's gait block (keys + 1 keys a track)."""
    g = clip["gait"]
    n = int(g["keys"])
    length = float(clip["length"])
    duty = float(g["duty"])
    out = {"rot": {}, "pos": {}, "scale": {}}
    half = n // 2
    for leg, phase in g["phase"].items():
        shift = phase * n
        if abs(shift - round(shift)) > 1e-9:
            raise ValueError("gait phase of %s is not a multiple of 1/%d" % (leg, n))
        shift = int(round(shift))
        reach = float(_match(g["reach"], leg, 0.0))
        bias = float(_match(g.get("bias", {}), leg, 0.0))
        side = 1.0 if leg.endswith("l") else -1.0
        pos = []
        scale = []
        for i in range(n + 1):
            u = ((i - shift) % n) / float(n)
            if u < duty:
                y = reach * (1.0 - 2.0 * u / duty)
                x = 0.0
                sc = [1.0, 1.0]
            else:
                s = (u - duty) / (1.0 - duty)
                y = reach * (-1.0 + 2.0 * s * s * (3.0 - 2.0 * s))
                lift = math.sin(math.pi * s)
                x = side * float(g.get("tuck", 0.0)) * lift
                ls = g.get("lift_scale", [1.0, 1.0])
                sc = [1.0 + (float(ls[0]) - 1.0) * lift, 1.0 + (float(ls[1]) - 1.0) * lift]
            t = length * i / n
            pos.append([t, x, y + bias])
            scale.append([t, sc[0], sc[1]])
        out["pos"][leg] = pos
        out["scale"][leg] = scale
    for ch, w in g.get("waves", {}).items():
        parts = ch.split(".")
        group, bone = parts[0], parts[1]
        vals = []
        for i in range(n + 1):
            j = i % n
            # the second half is the exact negation of the first: the half-cycle mirror holds to the bit
            v = float(w["amp"]) * math.sin(2.0 * math.pi * ((j % half) / float(n) - float(w.get("lag", 0.0))))
            vals.append(-v if j >= half else v)
        if group == "rot":
            out["rot"][bone] = [[length * i / n, vals[i]] for i in range(n + 1)]
        elif group == "pos":
            axis = parts[2]
            out["pos"][bone] = [[length * i / n, vals[i] if axis == "x" else 0.0, vals[i] if axis == "y" else 0.0]
                                for i in range(n + 1)]
        else:
            raise ValueError("gait wave on %s: only rot and pos" % ch)
    return out


def _mirror_tracks(family, clip):
    swap = {}
    for a, b in family.get("mirror", []):
        swap[a] = b
        swap[b] = a
    out = {"rot": {}, "pos": {}, "scale": {}}
    for c, keys in clip.get("rot", {}).items():
        out["rot"][swap.get(c, c)] = [[k[0], -k[1]] + list(k[2:]) for k in keys]
    for c, keys in clip.get("pos", {}).items():
        out["pos"][swap.get(c, c)] = [[k[0], -k[1], k[2]] + list(k[3:]) for k in keys]
    for c, keys in clip.get("scale", {}).items():
        out["scale"][swap.get(c, c)] = [list(k) for k in keys]
    return out


def resolve_clip(family, rig, src, name):
    """One clip as the built file carries it."""
    c = src[name]
    base = c
    tracks = {"rot": dict(c.get("rot", {})), "pos": dict(c.get("pos", {})), "scale": dict(c.get("scale", {}))}
    if "mirror_of" in c:
        base = src[c["mirror_of"]]
        tracks = _mirror_tracks(family, resolve_clip(family, rig, src, c["mirror_of"]))
    if "gait" in c:
        g = expand_gait(c)
        for group in tracks:
            for bone, keys in g[group].items():
                if bone in tracks[group]:
                    raise ValueError("%s: %s.%s is keyed and in the gait block" % (name, group, bone))
                tracks[group][bone] = keys
    order = [b["name"] for b in family["bones"]]
    out = {"length": _r(base["length"]), "loop": bool(base.get("loop", False)), "hold_last": bool(base.get("hold_last", False))}
    for group, n in tp.GROUPS:
        out[group] = {b: [_key(k, n) for k in tracks[group][b]] for b in order if b in tracks[group]}
        extra = [b for b in tracks[group] if b not in order]
        for b in extra:
            out[group][b] = [_key(k, n) for k in tracks[group][b]]
    out["marks"] = {k: _r(v) for k, v in base.get("marks", {}).items()}
    if rig.get("policy", {}).get(name) == "additive":
        out["additive"] = True
    hints = c.get("hints", base.get("hints"))
    if hints:
        out["hints"] = hints
    return out


def build_data(family_name):
    family = tp.load_family(family_name)
    rig, src = load_src(family_name)
    names = [n for n in rig.get("policy", {}) if n in src] + sorted(n for n in src if n not in rig.get("policy", {}))
    return {"version": 1, "family": family_name, "pos_unit": rig["pos_unit"], "rest": {},
            "clips": {n: resolve_clip(family, rig, src, n) for n in names}}


def build_text(family_name):
    data = build_data(family_name)
    lines = ["{", ' "version": %d,' % data["version"], ' "family": "%s",' % data["family"],
             ' "pos_unit": "%s",' % data["pos_unit"], ' "rest": {},', ' "clips": {']
    names = list(data["clips"])
    for i, n in enumerate(names):
        c = data["clips"][n]
        lines.append('  "%s": {' % n)
        rows = []
        for k in c:
            if k in ("rot", "pos", "scale"):
                if not c[k]:
                    rows.append('   "%s": {}' % k)
                    continue
                tr = ['    "%s": %s' % (b, json.dumps(keys, separators=(",", ":"))) for b, keys in c[k].items()]
                rows.append('   "%s": {\n%s\n   }' % (k, ",\n".join(tr)))
            else:
                rows.append('   "%s": %s' % (k, json.dumps(c[k])))
        lines.append(",\n".join(rows))
        lines.append("  }" + ("," if i < len(names) - 1 else ""))
    lines += [" }", "}"]
    return "\n".join(lines) + "\n"


def _vals(k, n):
    return [float(k[1 + i]) for i in range(n)]


def check_data(family_name, verbose=True):
    """Family-level clip gates (the pack-level ones are creature_check's). Returns failures."""
    family = tp.load_family(family_name)
    bones = tp.bone_map(family)
    fails = []
    try:
        rig, src = load_src(family_name)
        text = build_text(family_name)
    except Exception as e:  # a broken source is a failure, not a crash
        return ["build: %s" % e]
    path = tp.clips_path(family_name)
    if not os.path.exists(path):
        fails.append("clips.json missing: run build")
    else:
        with open(path, "r", encoding="utf-8", newline="") as f:
            if f.read() != text:
                fails.append("clips.json is not a fresh build of src/")
    data = build_data(family_name)
    for name, pol in rig.get("policy", {}).items():
        if pol not in POLICIES:
            fails.append("%s: unknown policy %s" % (name, pol))
        if name not in src:
            fails.append("%s: in the policy table but no source" % name)
    for name, c in data["clips"].items():
        pol = rig.get("policy", {}).get(name)
        if pol is None:
            fails.append("%s: no policy" % name)
        length = float(c["length"])
        key_times = set()
        for group, n in tp.GROUPS:
            for bone, keys in c[group].items():
                tag = "%s %s.%s" % (name, group, bone)
                if bone not in bones:
                    fails.append(tag + ": bone not in the family")
                    continue
                if group not in bones[bone]["channels"]:
                    fails.append(tag + ": the bone has no %s channel" % group)
                lim = tp.limit_for(family, group, bone)
                ts_ = [float(k[0]) for k in keys]
                if ts_ != sorted(ts_) or len(set(ts_)) != len(ts_):
                    fails.append(tag + ": key times not strictly rising")
                if ts_ and (ts_[0] < 0 or ts_[-1] > length + 1e-9):
                    fails.append(tag + ": key outside [0, length]")
                for k in keys:
                    key_times.add(round(float(k[0]), ND))
                    if len(k) > n + 1 and k[n + 1] != "smooth":
                        fails.append(tag + ": bad key flag %r" % (k[n + 1],))
                    for v in _vals(k, n):
                        if lim is not None and not (lim[0] - 1e-9 <= v <= lim[1] + 1e-9):
                            fails.append(tag + ": %s outside the family limit %s" % (v, lim))
                rest = 1.0 if group == "scale" else 0.0
                first, last = _vals(keys[0], n), _vals(keys[-1], n)
                if c["loop"] and (first != last or ts_[0] != 0.0 or abs(ts_[-1] - length) > 1e-9):
                    fails.append(tag + ": loop does not close (first key at 0 and last at length must be equal)")
                if pol in ("ends", "additive") and (any(v != rest for v in first) or any(v != rest for v in last)
                                                    or ts_[0] != 0.0 or abs(ts_[-1] - length) > 1e-9):
                    fails.append(tag + ": policy %s wants rest at 0 and at length" % pol)
                if pol == "additive":
                    for k in keys:
                        for v in _vals(k, n):
                            if group == "rot" and abs(v) > ADDITIVE_ROT_MAX:
                                fails.append(tag + ": additive rot %s over %s" % (v, ADDITIVE_ROT_MAX))
                            if group == "pos" and abs(v) > ADDITIVE_POS_MAX:
                                fails.append(tag + ": additive pos %s over %s" % (v, ADDITIVE_POS_MAX))
                if c["hold_last"] and len(keys) >= 2 and _vals(keys[-1], n) != _vals(keys[-2], n):
                    fails.append(tag + ": hold_last wants the last two keys equal (the pose settles)")
        marks = c.get("marks", {})
        order = [marks[m] for m in ("windup_end", "hit", "strike_end") if m in marks]
        if order != sorted(order) or any(not (0 <= v <= length) for v in marks.values()):
            fails.append("%s: marks out of order or outside the clip" % name)
        for m, v in marks.items():
            if round(float(v), ND) not in key_times:
                fails.append("%s: mark %s at %s is not on a key time" % (name, m, v))
        if pol == "additive" and not (ADDITIVE_LENGTH[0] <= length <= ADDITIVE_LENGTH[1]):
            fails.append("%s: additive length %s outside %s" % (name, length, ADDITIVE_LENGTH))
        if name == "death":
            if not c["hold_last"] or c["loop"]:
                fails.append("death: must be hold_last and not a loop")
            if not (DEATH_LENGTH[0] <= length <= DEATH_LENGTH[1]):
                fails.append("death: length %s outside %s" % (length, DEATH_LENGTH))
        if name == "bite" and not all(m in marks for m in ("windup_end", "hit", "strike_end")):
            fails.append("bite: needs windup_end, hit and strike_end marks")
    if verbose:
        for f in fails:
            print("FAIL " + f)
        print("%s tree_clips check --family %s: %d clips, %d failure(s)"
              % ("PASS" if not fails else "FAIL", family_name, len(data["clips"]), len(fails)))
    return fails


def main(argv=None):
    ap = argparse.ArgumentParser(description="creature clips: build, check, dump")
    ap.add_argument("cmd", choices=("build", "check", "dump"))
    ap.add_argument("clip", nargs="?")
    ap.add_argument("--family", default="quadruped")
    a = ap.parse_args(argv)
    if a.cmd == "build":
        text = build_text(a.family)
        tp.write_text(tp.clips_path(a.family), text)
        print("wrote %s: %s" % (tp.rel(tp.clips_path(a.family)), ", ".join(build_data(a.family)["clips"])))
        return 0
    if a.cmd == "check":
        return 1 if check_data(a.family) else 0
    print(json.dumps(build_data(a.family)["clips"][a.clip], indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
