# Rig2 animation clips

Contract: `docs/design/rig2_animation.md` section 4.

| File | What | Edit by hand? |
|---|---|---|
| `src/_rig.json` | rest pose, per-clip rest policy, units | yes |
| `src/<name>.json` | one clip as authored (bind-relative) | yes |
| `clips.json` | every built clip resolved to absolute values; the only file the game reads | no, it is built |

## Edit and rebuild

```
python -m tools.rigkit.clips build     # src/ -> clips.json
python -m tools.rigkit.clips check     # schema + invariants; prints the clip list
```

Run both from the project folder after any edit in `src/`. `check` fails if
`clips.json` does not match what `build` would write, so never edit
`clips.json` itself. Neither command needs anything outside `Rigs/clips`.

## A source clip

```json
{
  "name": "thrust", "length": 0.6, "loop": false, "hold_last": false,
  "rot":  {"upperarm_r": [[0, 0], [0.16, -60], [0.23, 15], [0.3, 84], [0.44, 80], [0.6, 0]],
           "hand_r":     [[0, 0], [0.16, -60], [0.23, -60], [0.3, -56], [0.44, -55], [0.6, 0]]},
  "elev": {"upperarm_r": [[0, 78], [0.16, 66], [0.23, 68], [0.3, 0], [0.44, 30], [0.6, 78]]},
  "pos":  {"root": [[0, 0, 0], [0.16, 0, -0.04], [0.3, 0, 0.13], [0.44, 0, 0.08], [0.6, 0, 0]]},
  "scale": {},
  "marks": {"windup_end": 0.16, "hit": 0.3, "strike_end": 0.44}
}
```

(Abridged: the real file also drives `forearm_r`, `torso` and the feet.)

- **Keys** are `[t, value]`, or `[t, x, y]` for `pos` and `scale`. Add `"smooth"`
  as a last element to ease into that key (smoothstep); the default is linear.
- **`rot`** (degrees): `upperarm_s`, `forearm_s`, `hand_s` (s = `l`/`r`), `head`,
  `torso` (yaw). Arm angles are local and measured from the T-pose bind. The
  right arm's positive angle brings the hand to the front; the left arm uses the
  negative value for the same picture. `_r` is the main hand.
- **`elev`** (degrees, 0 to 90): `upperarm_s`, `forearm_s`. 0 is full length in
  the plane; larger is shorter. Hands have no elevation.
- **`pos`**: `root`, `head`, `foot_l`, `foot_r`, in units of the race's
  `torso.lx` (half the shoulder span). +Y is the facing. Feet follow the root.
- **`scale`**: `torso` only (the breath).
- **`marks`** (seconds, each on a key time): required on attack clips. `hit`
  must be the key where the attacking hand is furthest forward.
- **Blade heading.** A sword sits 60 degrees off the hand's axis toward the
  front (`Rigs/skeleton.json` `hands.hold.angles`). Its screen heading is
  `torso + upperarm + forearm + hand + 60` for the right arm; 90 is the facing.
  So the blade points along the facing when the four rotations add up to 30.
- **`{"mirror_of": "swing_right"}`** is a whole clip: `_l`/`_r` swapped, every
  rotation negated, position x negated. It uses the source clip's policy unless
  `_rig.json` names its own.
- **`"draft": true`** keeps a clip out of `clips.json`. The M2 clips (bow_draw,
  death, hit_react and the others) are raw imports parked this way.

## Rest policy (`_rig.json` `policy`)

Clips are authored from the T-pose (0 = arms straight out). The policy says how
a clip's arm channels meet the hanging rest pose when built:

| Policy | Effect on each arm channel the clip drives |
|---|---|
| `ends` | first and last key become the rest pose; elevation goes rest, 0, rest |
| `start` | first key only; elevation rest, then 0 |
| `relative` | every key is added to the rest pose, at rest elevation |
| `absolute` | used as written (idle, walk: authored on the rest pose) |
| none listed | used as written at full arm length (elevation 0) |

An `elev` track written in the clip always wins over the policy's. An arm
channel a clip does not mention stays at rest when the clip plays.

`rest` is given for the right arm; the left arm negates the rotations. Changing
the rest numbers is an edit to `_rig.json` and a rebuild. Note that idle and
walk are `absolute`, so their arm keys must be edited to match.

## Second pass (2026-12-06): what the sources look like now and why

The first pass (the import below) was rejected on sight. `src/` was re-authored
by hand and by looking at `tools/rigkit/anim_sheet.py` renders; `check` now
enforces the shape, not the old curve.

- **Rest** (`_rig.json`): rot 78 / 12 / -32, elev 78 / 70. The upper arm is a
  short stub at the shoulder (cos 78 = 0.21), the forearm points along the
  facing (78 + 12 = 90) at a third of its length, and the wrist sits about half
  a `torso.lx` ahead of the shoulder: beside the flank, behind the foot line.
  The hand heading (58) is a compromise: an open hand would like 90 (fingers
  along the facing), a held sword would like about 30 (blade along the facing).
  At 58 the open hand splays 32 degrees outward and a sword points forward and
  28 degrees inward. `check`: the rest hand is 0 to 1.25 `torso.lx` ahead of
  the shoulder line.
- **idle**: the rest pose with a small breath (2 degrees of upper-arm rotation,
  2 to 3 of elevation), written on the rest numbers, so it must be re-typed if
  rest changes.
- **walk**: the arms swing by ELEVATION (a forward arm gets longer, a back arm
  shorter) plus 5 degrees of upper-arm rotation; the hand rotation cancels the
  torso yaw and that swing exactly (`hand = rest - 3 s - 5 s`), so a held blade
  keeps one heading. Feet: 0.30 `torso.lx` back (the foot tucks under the trunk)
  but only 0.13 forward: there are no legs, so a foot that slides further
  forward floats free of the body. Torso yaw 3 degrees.
- **swing_right**: tucked turn-out (0.075, still foreshortened: no pre-jab),
  wind-up behind the shoulder with the blade pointing back (0.15), full-length
  sweep round the outside (0.235), HIT with the arm ahead-right and the blade
  16 degrees inward of the facing (0.32), follow-through across the body with
  the blade pointing left (0.48), then a recovery that travels back to rest.
- **thrust**: elbow back beside the ribs with the forearm and blade already
  along the facing (0.16), the upper arm swings under the shoulder while
  foreshortened so the fist runs straight forward (0.23), HIT at full length,
  blade exactly along the facing (0.3). The right foot steps into it and the
  left stays planted.
- `check` invariants added: at `hit` the blade is within 12 degrees (thrust) or
  30 degrees (swing) of the facing; no sample of the wind-up puts the hand
  forward of rest; `strike_end` is not the end pose. The old pin on
  swing_right's upper arm (60 / -42 / 90 / 60 / 60) is gone.

## Where the sources came from

`python -m tools.rigkit.clips import` read the old generator once (read-only)
and applied the first authoring pass (marks, torso yaw, the walk foot slide,
the idle breath). It refuses to run again over existing files; `--force`
overwrites every hand edit in `src/` with that first, rejected state (and
`check` then fails), so do not use it. Old pixel offsets
were divided by `import_span_px` (233.5).
