"""Per-race melee hand reach, measured off the rig2 art (docs/rig2_in_game_testing.md 0.6,
option 3, chosen by the user 2026-12-07).

Melee reach is   reach = (hand_reach + total_length * grip_position) * body_size_mod
(Global/MeleeReach.gd). `hand_reach` used to be one constant, 48.0, for every race. This
script measures how far each race's painted hand is from its body centre at the strike
apex and writes the per-race number into data/races.json body.hand_reach, scaled so the
human stays exactly 48.0 (human balance unchanged):

    hand_reach(race) = 48 * (hand_dist(race) / hand_dist(human)) / body_size_mod(race)

rounded to 0.5. Dividing by body_size_mod keeps the stored number per unit size, because
the formula still multiplies by body_size_mod (the holder scales the drawn weapon by it).

THE MEASUREMENT (the one tests/rig2_weapon_tip_test makes in the engine, here on the
reference pose maths of tools/rigkit/pose.py): the default pack's grip_r frame origin (the
front of the closed fist, RigCharacter.grip("r")), posed by forward kinematics at the hit
mark of each right-hand attack clip the game plays (swing_right for slashing / bludgeoning,
thrust for piercing: RigAnimator.action_for), as a distance from the torso joint (the
node's origin), in world px (pack px x the pack's world_scale). The two clips are averaged.

GENDERS. races.json is per race, the packs per race and gender (races.json body.rig_pack
names the pack the game draws; a row with only the old body.rig_scene is read by its scene
folder). A race's hand distance is the MEAN of its male and female
packs' distances (one gender alone when only one has a pack). The human reference is the
same mean of human and human_female, so the human's stored value is 48.0 by construction.
Races with no rig pack (rig_pack absent: quadrupeds, carapacians, pixie, bugaboo, troll)
get no key and read the default 48.0.

    python -m tools.rigkit.hand_reach            print the table
    python -m tools.rigkit.hand_reach --write    also write body.hand_reach into races.json
"""
import json
import math
import os
import sys

from . import core
from . import pose

DEFAULT_HAND_REACH = 48.0
REFERENCE_RACE = "human"
CLIPS = ("swing_right", "thrust")
SIDE = "r"
RACES_JSON = os.path.join(core.ROOT, "data", "races.json")
KEY = "hand_reach"


def _pack_of_scene(path):
    # res://RigCharacters/<pack>/CharacterMesh.tscn (Rig2Bridge._pack_of_scene)
    return os.path.basename(os.path.dirname(path)) if path else ""


def hand_dist(pack, clips):
    """Mean over CLIPS of the posed grip_r distance from the torso joint at the hit mark,
    world px. None when the pack has no right arm or grip frame."""
    race = core.load_race(pack)
    frames = race["frames"]
    if not pose.has_arm(frames, SIDE) or ("grip_" + SIDE) not in frames:
        return None
    skel = core.skeleton()
    anchor = pose.resolve_frame(skel, "grip_" + SIDE)
    origin = (float(frames["torso"]["o"][0]), float(frames["torso"]["o"][1]))
    g = frames["grip_" + SIDE]["o"]
    ws = float(race["world_scale"])
    out = []
    for name in CLIPS:
        clip = clips["clips"][name]
        s = pose.sample(clips, name, float(clip["marks"]["hit"]))
        aff = pose.fk(frames, s)[anchor]
        p = pose.apply(aff, (float(g[0]), float(g[1])))
        out.append(math.hypot(p[0] - origin[0], p[1] - origin[1]) * ws)
    return sum(out) / len(out)


def measure():
    """[{id, body_size_mod, packs: {gender: (pack, dist)}, dist}] for every races.json race."""
    clips = pose.load_clips()
    data = core.load_json(RACES_JSON)
    rows = []
    for r in data["races"]:
        body = r.get("body", {})
        named = body.get("rig_pack")
        if named is None:
            scenes = body.get("rig_scene") or {}
            named = {g: _pack_of_scene(p) for g, p in scenes.items()} if isinstance(scenes, dict) else {}
        packs = {}
        if isinstance(named, dict):
            for gender in ("male", "female"):
                pack = named.get(gender, "")
                if pack and os.path.exists(os.path.join(core.race_dir(pack), "race.json")):
                    d = hand_dist(pack, clips)
                    if d is not None:
                        packs[gender] = (pack, d)
        dist = sum(v[1] for v in packs.values()) / len(packs) if packs else None
        rows.append({"id": r["id"], "body_size_mod": float(body.get("body_size_mod", 1.0)),
                     "packs": packs, "dist": dist})
    return rows


def round_half(v):
    return math.floor(v * 2.0 + 0.5) / 2.0


def compute(rows):
    ref = next(r for r in rows if r["id"] == REFERENCE_RACE)["dist"]
    for r in rows:
        r["hand_reach"] = None
        if r["dist"] is not None:
            r["hand_reach"] = round_half(DEFAULT_HAND_REACH * (r["dist"] / ref) / r["body_size_mod"])
    return ref


def table(rows, ref):
    lines = ["reference: %s hand at the strike apex %.2f world px (mean of %s)" % (
        REFERENCE_RACE, ref, ", ".join("%s %.2f" % (g, v[1]) for g, v in
                                        next(r for r in rows if r["id"] == REFERENCE_RACE)["packs"].items()))]
    lines.append("%-13s %5s | %-30s %7s | %10s %10s %10s %10s %7s" % (
        "race", "mod", "packs (hand px at apex)", "mean", "old reach", "hand_reach", "new reach",
        "change", "%"))
    for r in rows:
        mod = r["body_size_mod"]
        old = DEFAULT_HAND_REACH * mod
        hr = r["hand_reach"] if r["hand_reach"] is not None else DEFAULT_HAND_REACH
        new = hr * mod
        packs = " ".join("%s %.1f" % (v[0], v[1]) for v in r["packs"].values()) or "(no pack: default 48)"
        lines.append("%-13s %5.2f | %-30s %7s | %10.1f %10.1f %10.1f %+10.1f %+6.0f%%" % (
            r["id"], mod, packs, "%.1f" % r["dist"] if r["dist"] is not None else "-",
            old, hr, new, new - old, (new / old - 1.0) * 100.0))
    return "\n".join(lines)


def write(rows):
    """Set body.hand_reach on every measured race (text-level edit: the rest of the file,
    its key order and formatting, are left exactly as they are)."""
    with open(RACES_JSON, encoding="utf-8") as f:
        text = f.read()
    data = json.loads(text)
    by_id = {r["id"]: r for r in rows}
    out = []
    pos = 0
    # walk each race's "body": { ... "body_size_mod": X, line and insert / replace after it
    for race in data["races"]:
        rid = race["id"]
        row = by_id.get(rid)
        i = text.index('"id": "%s"' % rid, pos)
        j = text.index('"body_size_mod"', i)
        eol = text.index("\n", j)
        line_start = text.rindex("\n", 0, j) + 1
        indent = text[line_start:j]
        nxt = text[eol + 1:text.index("\n", eol + 1)]
        has_key = nxt.strip().startswith('"%s"' % KEY)
        out.append(text[pos:eol + 1])
        pos = eol + 1
        if has_key:
            pos = text.index("\n", eol + 1) + 1
        if row is not None and row["hand_reach"] is not None:
            out.append('%s"%s": %s,\n' % (indent, KEY, json.dumps(row["hand_reach"])))
    out.append(text[pos:])
    new_text = "".join(out)
    json.loads(new_text)  # still valid
    with open(RACES_JSON, "w", encoding="utf-8", newline="") as f:
        f.write(new_text)


def main(argv):
    rows = measure()
    ref = compute(rows)
    print(table(rows, ref))
    if "--write" in argv:
        write(rows)
        print("wrote body.%s for %d races into %s" % (
            KEY, sum(1 for r in rows if r["hand_reach"] is not None), os.path.relpath(RACES_JSON, core.ROOT)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
