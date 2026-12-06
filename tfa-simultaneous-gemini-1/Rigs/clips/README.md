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
  "name": "swing_right", "length": 0.65, "loop": false, "hold_last": false,
  "marks": {"windup_end": 0.15, "hit": 0.32, "strike_end": 0.48},
  "rot":  {"upperarm_r": [[0, 0], [0.15, -42], [0.32, 90], [0.48, 60], [0.65, 0]]},
  "elev": {},
  "pos":  {"root": [[0, 0, 0], [0.15, 0, -0.03], [0.32, 0, 0.0857]]},
  "scale": {}
}
```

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

## Where the sources came from

`python -m tools.rigkit.clips import` read the old generator once (read-only)
and applied the first authoring pass (marks, torso yaw, the walk foot slide,
the idle breath). It refuses to run again over existing files; `--force`
overwrites every hand edit in `src/` with that first state. Old pixel offsets
were divided by `import_span_px` (233.5).
