# Rig2 animation: how it is built

Status, 2026-12-07 (HEAD a6429a5e, animation wave 5, plus the bridge pass of the same day): **built, behind an opt-in flag that defaults off.** Idle, walk, `swing_right`, `swing_left` and `thrust` play on the new rig in the real game. The headless tests in section 9 pass. The engine picture has been captured in a real renderer (section 10). What is missing is listed in section 11.

This page describes the code as it is. Where code and page disagree, the code is right and the page gets fixed in the same change.

Related pages: `docs/design/rig2_skinning.md` (how arms and soft garments deform), `docs/rig2_in_game_testing.md` (the flag, the game wiring, measurements), `docs/rigging_rewrite.md` (the rig itself).

Abbreviations: PC = `Characters/ProceduralCharacter.gd`, AA = `Weapons/attack_animator.gd`.

## 1. Approach

- **A pose is one `Transform2D` per posed frame**, computed in code each frame from clip data. A transform is "posed frame times inverse bind frame", so the bind pose is the identity and no vertex is ever edited for a rigid part.
- **Rigid parts** (head, hands, fists, feet, held items, headwear, gloves, boots, back items, plate) are nodes bound to one posed frame: `transform = pose * bind`.
- **Arms, the shoulder bands of the trunk and soft garments** are meshes skinned between the torso and arm frames (`rig2_skinning.md`). The engine skins them: `Polygon2D` + one `Skeleton2D` with seven flat `Bone2D` nodes whose `transform` is assigned from code.
- **No `AnimationPlayer`, no tracks, no nested bones.** The old rig's nested-`Bone2D` track bug and `_fix_bone_tracks` have nothing to act on.
- **Python is the reference, GDScript the twin.** `tools/rigkit/pose.py` and `Characters/rig2/rig_pose.gd` are held together by a fixture test with a minimum check count.
- **Gameplay does not read the new rig.** Character melee is `Global/MeleeReach.gd`; weapon hit areas, tips and projectile origins keep following the old rig, which stays alive but hidden (section 8).

## 2. Part model

Every `default` pack has the frames needed: `torso`, `back`, `head`, `head_full`, `upperarm_s`, `forearm_s`, `hand_s`, `grip_s`, `palm_s`, `wrist_s`, `foot_s` (s = `l` / `r`, image left / right; `_r` is the main hand; the art faces south, +Y). No pack has leg frames.

### 2.1 Posed frames (`RigPose.POSED`)

| Posed frame | Follows | Notes |
|---|---|---|
| `torso` | root offset, yaw, breath scale | root of everything |
| `head` | torso, plus its own turn and offset | pivot = `head` frame origin |
| `upperarm_s` | torso at the shoulder | foreshortened |
| `forearm_s` | upper arm at the elbow | foreshortened |
| `hand_s` | forearm at the wrist | never foreshortened |
| `foot_s` | root offset plus its own slide | translate only; no yaw |
| `shoulder_s`, `elbow_s` | the joint | still computed by `fk`; nothing draws with them since mesh skinning replaced the joint patches |

Any other frame resolves to a posed frame through the `bones` table in `Rigs/skeleton.json` (`RigPose.resolve_frame`): `grip_s` / `palm_s` to `hand_s`, `wrist_s` to `forearm_s`. Two aliases are fixed in code: `back` to `torso`, `head_full` to `head`.

### 2.2 Drawables in animated mode

| Node | Driven by |
|---|---|
| `Body`, `Bare` (minus the deforming cells), `TrunkOverFeet`, `OverGarment`, `HairLow` | `torso` |
| `Head`, `Hair`, head items | `head` |
| `SkinTrunk`, `SkinShoulder`, `SkinUpper_s`, `SkinFore_s` and their `...Bare...` twins | skinned (`Skel`) |
| soft torso garment: `Item_<id>__t0`, `__t1_s`, `__t2_s` | skinned (`Skel`) |
| rigid torso garment, legs items, cape, pack | `torso` |
| `Hand_s`, fist, glove hand and back | `hand_s` |
| glove cuff | `forearm_s` (via `wrist_s`) |
| `Foot_s`, boots | `foot_s` |
| `HeadBox` | hidden; `Bare` is shown in its place so the head can turn |

`RigCharacter.set_animated(false)` (the default) builds exactly the static node set. `tests/rig2_parity_test`, the showcase and `python -m tools.rigkit.check` run in static mode.

## 3. Pose maths

Pure static functions, written twice: `tools/rigkit/pose.py` (reference) and `Characters/rig2/rig_pose.gd` (`class_name RigPose`, no nodes, no autoloads).

**Space.** Pack pixels. +Y is down and is the character's front; a positive angle turns clockwise on screen. `RigCharacter` works in its own node space (pack pixels minus the torso origin).

**Sample.** What a clip yields at time t:

```
{
  "rot":  {channel: degrees},     # upperarm/forearm/hand _l/_r, head, torso (yaw)
  "elev": {channel: degrees},     # upperarm/forearm _l/_r; out-of-plane elevation
  "pos":  {channel: [x, y]},      # root, head, foot_l, foot_r; units of torso.lx
  "scale": {"torso": [sx, sy]},   # breath; default [1, 1]
  "arm_scale": {side: k}          # optional; set by ik_arm
}
```

The right arm's positive angle brings the hand toward the front; the left arm uses the negative value. Arm rotations are local (delta from the parent), measured from the T-pose bind.

**Forward kinematics.** With `R(a)` a rotation, `J_x` the bind origin of frame x, `alpha_x` the angle of frame x's `ax`, `k_x = max(cos(elev_x), 0.15)`:

1. `root = pos.root * torso.lx`.
2. `Lt = R(rot.torso) * diag(scale.torso)`. `M_torso(p) = J_torso + root + Lt * (p - J_torso)`.
3. Per arm: `Th_u = rot.torso + rot.upperarm`, `Th_f = Th_u + rot.forearm`, `Th_h = Th_f + rot.hand`.
4. `L_u = R(Th_u) * A_u`, `L_f = R(Th_f) * A_f`, `L_h = R(Th_h)`, where `A_x = R(alpha_x) * diag(k_x, 1) * R(-alpha_x)`.
5. `P_u = M_torso(J_u)`, `P_f = P_u + L_u * (J_f - J_u)`, `P_h = P_f + L_f * (J_h - J_f)`.
6. `M_x(p) = P_x + L_x * (p - J_x)`.
7. Head: `M_head(p) = M_torso(J_head) + pos.head * torso.lx + R(rot.torso + rot.head) * (p - J_head)`.
8. Feet: `M_foot(p) = p + root + pos.foot * torso.lx`.

With every channel zero the result is the identity for every frame.

**Blending** is always in sample space (angles, elevations, offsets), never matrices: `RigPose.blend`, `blend_flat`.

**IK.** `RigPose.ik_arm(frames, sample, side, target_pack, reach_k = 0.82)` returns the sample with that arm's three rotations replaced and its elevations 0. Analytic two-joint solve on the bind lengths times `reach_k`, target clamped to the reachable ring, elbow bend sign `l = +1`, `r = -1`. An IK'd arm is drawn at uniform scale `reach_k` (the `arm_scale` entry) instead of foreshortened.

**The flat path (what the game runs every frame).** The dictionary sample above is what tools and tests read. Per frame the engine uses the same numbers with no dictionaries:

| Piece | What |
|---|---|
| flat sample | one `PackedFloat64Array` of 24 slots (`RigPose.F_ROT` ... `F_SIZE`). `flat_of` / `sample_of` convert; `flat_slots(group, channel)` names the slots of a channel |
| `RigPose.ClipPlan`, `RigClips.plan(name)`, `RigClips.sample_flat(name, t)` | a clip compiled once; sampling writes a flat sample |
| `RigPose.FkPlan`, `fk_plan(frames)`, `fk_into(plan, flat, out)` | FK's per-pack constants read once; `fk_into` fills an `Array[Transform2D]` indexed like `POSED` |
| `RigLibrary.fk_plan(race)`, `RigLibrary.fk_plan_node(race)` | the plan cached per pack; `fk_plan_node` is the same plan shifted by the torso origin, so its output is already in the character's node space |
| `RigCharacter.pose_flat(flat)` | FK plus apply in one call |
| `RigCharacter.fk_flat(flat)`, `pose_xforms(xs)`, `posed_xforms()` | FK without applying; apply transforms that are already in node space (a pose shared by every character of a pack) |
| `RigCharacter.pose_serial` | goes up on every applied pose and on `clear()`; the animator compares it to know the rig still shows what it last set |
| `RigCharacter.apply_pose(dict)`, `fk(sample)` | the dictionary path, kept for tools and tests |

`tests/rig2_animator_test` and the `check:` line of `tests/rig2_bench` hold the flat path to the dictionary path.

## 4. Clips

### 4.1 Files

```
Rigs/clips/src/_rig.json     rest pose, policies, units; hand-edited
Rigs/clips/src/<name>.json   one clip as authored (bind-relative); hand-edited
Rigs/clips/clips.json        BUILT: every clip resolved to absolute values; the only file the game reads
tools/rigkit/clips.py        build, check (and the one-time import)
```

Authoring rules, the rest policy and what each clip looks like: `Rigs/clips/README.md`. `Characters/rig2/rig_clips.gd` (`RigClips`, static) loads and caches `clips.json`: `has`, `names`, `length`, `loops`, `marks`, `sample`, `rest`, `plan`, `sample_flat`.

### 4.2 Built format

```json
{
  "version": 1,
  "rest": {"rot": {"upperarm_r": 74, "upperarm_l": -74}, "elev": {"upperarm_r": 60, "upperarm_l": 60}},
  "clips": {
    "thrust": {
      "length": 0.6, "loop": false, "hold_last": false,
      "marks": {"windup_end": 0.16, "hit": 0.3, "strike_end": 0.44},
      "rot": {"upperarm_r": [[0, 74], [0.16, -60]]},
      "elev": {}, "pos": {}, "scale": {}
    }
  }
}
```

(Abridged.) A key is `[t, value]` or `[t, value, "smooth"]`; position and scale keys are `[t, x, y]`. A channel missing from a clip takes the `rest` value (arms) or zero. `marks` are clip seconds, required on every attack clip, `0 <= windup_end <= hit <= strike_end <= length`. Rest pose today ("relaxed hang", 2026-12-08): rot 74 / 10 / -26, elev 60 / 50 (upper arm / forearm / hand); it was 78 / 12 / -32, elev 78 / 70. In the SOURCE clips an arm key may name the rest pose instead of a number (`"rest"`, `"rest+N"`, `"rest-N"`); `build` resolves it, so `clips.json` holds numbers only and `_rig.json` is the one place the rest pose is written.

### 4.3 Clip set

| Clip | Length | State |
|---|---|---|
| `idle` | 2.8 s loop | built |
| `walk` | 0.8 s loop | built; phase advances with distance |
| `swing_right` | 0.65 s, marks 0.15 / 0.32 / 0.48 | built |
| `swing_left` | mirror of `swing_right` | built |
| `thrust` | 0.6 s, marks 0.16 / 0.3 / 0.44 | built (right arm) |
| `guard_2h` | 0.1 s, one key, `hold_last` | built: the main arm's two-handed guard (the stance layer, section 5); right arm only, so walk keeps its own torso and feet |
| `swing_2h` | 0.65 s, marks 0.15 / 0.32 / 0.48 | built: a two-handed swing, right arm + torso + root, feet as `swing_right`; starts and ends on `guard_2h` |
| `thrust_2h` | 0.6 s, marks 0.16 / 0.30 / 0.44 | built: a two-handed thrust; starts and ends on `guard_2h` |
| `bow_draw` | 0.65 s, marks 0.35 / 0.375 / 0.40 | built ("ends" policy): WINDUP = the draw (0 to 0.35), STRIKE = the release (0.35 to 0.40), RECOVERY = back to rest. Right (bow) arm out with the stave across the aim line (stave rule: torso + upperarm_r + forearm_r + hand_r + 120 = 180 +/- 10 at windup_end and hit), torso 45 and head -30 at full draw; `_l` keys give a fallback pose (hand at the chin) for an archer with no string hand. Four **aux** tracks (below) |
| `hit_react` | 0.4 s, policy `additive`, peak at 0.06 | built: the hit flinch, OFFSETS laid over whatever plays (layer 4b, section 5). Authored for a blow from the front (push toward pack -Y): root and head back 0.16 / 0.12 `torso.lx`, the feet forward 0.11 (they stay planted while the trunk rocks), arms up and out (rot 14 / 12, elev -18), head 10 and torso 8 of twist, all peaking at 0.06 and easing back by 0.4 |
| `death` | 1.0 s, policy `absolute`, `hold_last` | built: the fall onto the back, seen from directly above. Root -0.66 `torso.lx` back with the chest lengthened (`scale.torso` y 1.22), head past the shoulder line, arms flung out to full length (elevation down to 0 to 10), feet planted. Holds its last frame as the corpse |
| `death_mirror` | mirror of `death` | built: the same fall with the arms' asymmetry swapped; the bridge plays it for a blow from the character's left |
| `shield_guard`, `drink`, `cheer`, `laugh` | | raw imports parked in `src/` with `"draft": true`; not in `clips.json` |
| `cast` | 0.9 s, marks charge 0.15 / push 0.38 / 0.45 / 0.5 / 0.6, policy `ends` | built (round 3): a spell cast, both arms, torso, head, root; no feet (the walk keeps them). The right (casting) hand gathers at the sternum with the left cupped over it (`charge`), holds there (`charge` to `push`), then the right arm drives out along the facing, level (elevation 0) at `hit`; the left arm drops to the flank at release and never goes behind the shoulder line; the torso loads back (-14) and turns into the push (+14). Phase-locked by `RigPose.cast_time` (section 5) |
| `cast_left` | mirror of `cast` | built: the same cast with the left hand (an off-hand cast, or a main hand that holds a weapon) |
| `cast_self` | 0.9 s, the same marks, policy `ends` | built: a cast on oneself (targeting `self`, or a target within 8 world px): both hands gather at the chest, then spread out level and symmetric at `hit` (widest there); the chest swells (`scale.torso` 1.05 at hit); root and head only |
| `thrust_left` | mirror of `thrust` | built (round 4): an off-hand piercing attack; policy `ends` (its own entry in `_rig.json`) |
| `shoot` | 0.46 s, marks 0.20 / 0.23 / 0.26, policy `ends` | built (round 4): a pistol shot, main arm + torso + head, no feet. WINDUP = the raise (0.07 tucked, 0.15 up and level on the facing), the plateau 0.15 to 0.20 (the shot leaves at `windup_end`, WINDUP -> STRIKE), `hit` = the KICK (hand back 0.80 `torso.lx`, muzzle 16 degrees out), `strike_end` the settle, RECOVERY lowers the arm to rest. Muzzle heading = torso + upperarm_r + forearm_r + hand_r + hold.angle (pistol -10). Aux `aim` (below) |
| `shoot_left` | mirror of `shoot` | built (round 4): a pistol in the off hand |

**Aux tracks** (`"aux"` in a clip: `bow_draw`, and `aim` on `shoot`): named scalar channels with no flat slot, keyed like any track (`[t, v]` / `[t, v, "smooth"]`), read with `RigPose.aux_value(plan, channel, t, fallback)` / `pose.aux_value`. `clips.py` validates the names and times, carries them through mirror and policy and adds the end holds.

| Channel | Meaning | bow_draw keys |
|---|---|---|
| `reach` | weight of the string hand's IK (0 = the clip's own `_l` pose) | 0 at 0, 1 at 0.12 (smooth), 1 to 0.40, 0 at 0.55 |
| `hand` | draw depth: the fingers sit at `mid - n * min(draw_px * hand, room)` (`room`: the anchor clamp, section 5) | 0 to 0.12, 1 at 0.32 (smooth) to 0.35, 1.12 at 0.40 (follow-through), 1.0 at 0.55 |
| `string` | 1 = the string runs through the fingers | 1 from 0.12 to 0.35, 0 from 0.3501 (the release) |
| `twang` | the released string's middle as a share of `draw_px` (negative = past straight) | 0 to 0.35, -0.06 at 0.3625, 0.03 at 0.375, 0 at 0.40 |
| `aim` | (`shoot` / `shoot_left`) the weight of the bullet's aim yaw on the torso (section 5 layer 4c, 6.6) | 0 at 0, 1 at 0.15 (smooth) to 0.26, 0 at 0.46 (smooth) |

## 5. Animator

`Characters/rig2/rig_animator.gd`: `class_name RigAnimator`, a **`RefCounted`**, not a node. It holds the clip state for one `RigCharacter`. The owner (the bridge, a test, the bench) feeds inputs and calls `update(delta)` once a frame. It has no `_process`, no timer and no autoload.

| Input | Call |
|---|---|
| ground speed, world px/s | `set_speed(v)`; walk above `walk_speed_min` (6) |
| attack | `set_attack(clip, state, progress)` every frame while it lasts; `clear_action()` |
| spell cast | `set_cast(clip, phase, progress, windup_s, keep = KEEP_BOTH)` every frame while it lasts (`clip` one of `CASTS`: `cast`, `cast_left`, `cast_self`; `phase` = `RigPose.cast_phase(AA state)`; `keep` the arm sides the cast may move, `RigPose.KEEP_L` 1 / `KEEP_R` 2 / `KEEP_BOTH` 3); `casting()`, `action_keep()`. `ACTIONS` (the attack clips) does not list the casts |
| arm aim | `set_arm_ik(side, target_pack_or_null)`, `clear_arm_ik()` |
| two-handed grip | `set_hold(RigCharacter.two_hand_spec(item) or null)`; `stance_weight()` |
| bow | `set_bow(RigCharacter.bow_spec(item) or null)`; `set_aim(pack_point_or_null)` during `bow_draw`; `string_shown()` |
| gun aim (round 4) | `set_gun_yaw(deg, snap = false)` every frame of a gun clip (the bridge's staged target, 6.6); `gun_yaw()`; `gun_applied()` = what the last pose added to the torso; `action_aux(channel, t = -1)`. `set_attack` snaps the shown yaw to the target when a new attack starts |
| level of detail | `set_lod(n, phase)`: pose every n-th update, deltas summed; `due()` says whether the next update poses; `defer(delta)` lets time pass with no pose and no step counted (a character nobody can see); `resting()` is true while nothing but the idle clip shows (no walk, no idle <-> walk blend, no action driven or blending out, no arm aimed) |
| new rig | `setup(rig)`: forgets the last rig's grid step, pose serial and pack |
| hit | `flinch(push_pack, k)`: start (or retrigger) the hit flinch; `flinching()`, `flinch_time()`, `flinch_push()`, `flinch_amplitude()`, `flinch_peak()` |
| death | `set_dead(on, snap = false, mirror = false)`; `dead()`, `dying()` (the clip still running), `corpse_done()`, `death_clip()`, `death_time()`, `death_weight()`, `death_remaining()` |

Layers, in order:

1. **Locomotion.** `idle` or `walk`, cross-blended in sample space over 0.12 s. The walk clock advances by `speed * delta / stride_world` (`stride_world` 60 world px per cycle), so feet do not skate; idle advances by time.
2. **Action.** `swing_right` / `swing_left` / `thrust` / `thrust_left` / `shoot` / `shoot_left` (and the 2H and bow clips), laid over only the channels that clip drives (`mask`, `mask_slots`). Its clip time is never a clock of this class: `set_attack` maps the gameplay phase through `RigPose.phase_time` every frame.
   - `WINDUP` p maps to `[0, windup_end]`.
   - `STRIKE` p in `[0, 0.5]` maps to `[windup_end, hit]`, p in `[0.5, 1]` to `[hit, strike_end]`. The melee hit frame is the strike midpoint, so the contact pose lands on it.
   - `RECOVERY` p maps to `[strike_end, length]`.
   - Any other state releases the action: it blends out (0.12 s) holding its last clip time. Only the blend weight (0.08 s in) runs on delta.
2a. **Cast** (round 3). A cast is the action layer with two differences:
   - **Time.** `RigPose.cast_time(marks, length, phase, progress, windup_s)` (twin `pose.cast_time`) retimes the WINDUP, whose length `D` is the ability's cast time (0.3 to 2 s and more): the gather `0 -> charge` takes `g = min(charge, D/3)` s, the push `push -> windup_end` takes the last `r = min(windup_end - push, D/3)` s, and the hold `charge -> push` fills what is left; so a long cast holds the charge and the arm comes out just as the effect spawns, and a short one plays the clip at its own speed. RELEASE and RECOVERY map as STRIKE and RECOVERY above (the release midpoint is `hit`). It falls back to `phase_time` when `D <= 0` or the marks are missing. The AA states CAST_WINDUP / RELEASE / RECOVERY (4 / 5 / 6) map to phases 1 / 2 / 3 by `RigPose.cast_phase`.
   - **Mask.** `mask_slots_kept(clip, keep)` (cached per `clip|keep`): the clip's mask without the arm slots of a side `keep` leaves out, so a hand that holds a weapon keeps its idle, walk or guard pose bit for bit while the other hand casts. The torso, head and root still move.
   - **Second hand.** When the cast keeps the hold's off side (a glaive or bow wielder casting with the off hand) the second hand's weight is multiplied by `1 - action weight`: the off fist lets go of grip2 for the cast and takes it again as the cast blends out (layer 6).
   - **Aim.** The bow aim yaw (layer 4) applies to a cast too: `set_aim` turns the torso toward the target, so a cast at a target the body is not facing yet still goes at it.
3. **Stance.** With a two-handed hold `guard_2h` is laid over its channels (the main arm) at `smooth(stance_weight)`. The weight ramps over `STANCE_BLEND` (0.15 s) in and out; a hold set before the first update, or one grip swapped for another, snaps.
4. **Bow and cast aim.** During `bow_draw` or a cast with `set_aim`: `rot.torso += clamp(wrap(angle(aim - J_torso) - 90), +/-BOW_AIM_YAW_MAX) * smooth(action weight)`, `BOW_AIM_YAW_MAX` 30 degrees (the pack faces +y). The clip draws along the facing; this turns the archer toward a target the body is not facing yet.
4c. **Gun aim** (round 4). During `shoot` / `shoot_left`: `rot.torso += gun_yaw * aux_aim(t) * action weight`, after the bow and cast yaw. `gun_yaw` moves toward the target set by `set_gun_yaw` at `GUN_AIM_TURN` (360 degrees a second) and snaps on a new attack. The target is the bullet's own refinement (6.6), at most 0.35 rad (`RigPose.GUN_AIM_MAX`), so the drawn muzzle on the plateau points where the bullet flies. Python: `pose.layered(..., gun_yaw=)`.
4b. **Hit flinch** (`hit_react`, additive; `RigPose.add_flinch_flat`, twin `pose.add_flinch`). The clip's offsets at the flinch clock, times `k`, are ADDED to the frame built so far:
   - **Direction.** Position offsets are authored along pack -Y and turned onto `push` (a unit pack vector: the way the blow pushes; zero = straight back) by `atan2(push.y, push.x) + 90 deg`; the twist (`rot.torso`, `rot.head`) is scaled by `push.x`, so a blow from the side turns the trunk and a blow from the front only rocks it.
   - **Guard.** `g = max(action weight, smooth(off arm IK weight))`. Every slot on the hand chain (torso, arms, root, feet) gets `(1 - g)` of its offset and none at all at `g = 1`; the head is never guarded. So a swing or an aimed arm is not bent off its phase-locked pose (the weapon channel stays where it was) and only the head nods.
   - Elevation stays inside `[min(base, 0), max(base, 90)]`.
   - **Retrigger.** A new hit while flinching never jumps: the push target becomes `(old * e + new).normalized()` and the push turns toward it at `FLINCH_TURN` (8 rad/s); if `k` rises or the clock is past the peak, the clock is set back on the rising edge to the time where `k_new * |root offset|` equals what is shown now (an 18-step bisection), so the root moves at most about 10 % faster than one flinch would.
   - A flinch makes the frame non-plain (no cache row), costs one extra clip sample and ends at the clip's length; `resting()` is false while it runs.
5. **Arm IK.** Per arm, a pack-space target with a 0.12 s ramp in and out (`RigPose.ik_arm`). Unchanged; the archer no longer uses it (below).
6. **Second hand.** The off arm is solved onto a point carried by the MAIN hand, after everything above (`RigPose.second_hand_flat`, pack space):
   - `Xm` = the posed main hand (`arm_hand_xform`, a copy of `fk_into`'s steps for one arm); `P = Xm * point`; heading `H = angle(Xm * heading)`.
   - `hand_onto_flat(off, P, H)`: the rigid hand turned so its bind direction `off_dir` lies along `H`; wrist = `P - R(th_h) (off_centre - J_hand)`; the arm is solved onto the wrist by **`ik_arm_fs`**: the arm shortens by ELEVATION, as the clips draw arms, not by `ik_arm`'s uniform `reach_k`: `k = clamp(shoulder-to-wrist / (K_GOAL * bind chain), K_FLOOR, 1)`, `K_GOAL` 0.9, both elevations `acos(k)`, the bones those of `fk` at that elevation, then the two-joint solve with elbow sign `TWO_HAND_BEND` (`l` -1, `r` +1: elbow out). So the solved arm meets a clip-posed one without a jump.
   - **Reach share.** When the off fist still misses `P` by more than `SHARE_MIN_PX` (0.5 pack px) the main hand moves by the miss (same heading, `IK_BEND`) and the off arm is solved again; the move's weight ramps in over `SHARE_RAMP_PX` (2 px) as a sample-space blend; at full weight the pair repeats up to `SHARE_ITERS` (4) times. A short-armed race brings the weapon in toward the body instead of letting go.
   - **Two-handed** (`set_hold`): `point = grip2`, `heading = main_dir`; weight `smooth(stance) * (1 - smooth(off arm IK weight))`.
   - **Bow** (`set_bow`, during `bow_draw`): `point = RigPose.bow_draw_point(...) = mid - n * d` (the string pulled back from the stave), `heading = nock1 - nock0`; weight `aux reach * smooth(action weight) * (1 - smooth(off arm IK weight))`. The draw `d = min(draw_px * aux hand, room)`: the **anchor clamp**. `room` = how far the string's rest middle `Xm * mid` lies in front of the posed head joint (`RigPose.head_point_flat`, fk step 8's pivot) along the posed `n`, never below 0, with the main hand as the layers above left it. So the drawing fist never goes back past the head. Only races whose arms are short against the bow are clamped: naga_male (arm chain about 14 world px against a 20 px draw) and goluna_male anchor at the head; every other race has room to spare and draws the full `draw_px` (the `anchor` section of `rig2_two_hand_test` lists the clamped races). Twin: `pose.bow_draw_point`.
   - An off arm aimed with `set_arm_ik` (a cast) lets go of the weapon.
   - After the pose the string is handed to the rig (`RigCharacter.set_bow_string`, node space): `[Xm*nock0, posed off fist, Xm*nock1]` while aux `string` >= 0.5 and the reach weight > 0.5; just after the release the twang's bent line (`mid` moved by `n * draw_px * twang`); else hidden (the painted string).

7. **Death** (a full override, after everything above). `set_dead(true, snap, mirror)` clears the action, the IK, the flinch and any deferred time and hides the string; `death` (or `death_mirror`) then plays by time from where the body was, cross-faded in sample space over `DEATH_IN` (0.12 s), and holds its last frame. "Where the body was" is the frame last SHOWN, frozen by `set_dead` as `_death_from` (`_flat` after a layered frame, else the plain idle/walk grid step it posed, with the two-handed grip its pack row was posed with): the swing, the off fist on grip2, the string hand and a flinch's shove fade out with the fall instead of snapping to the bare base pose on the first frame, even though the bridge has already dropped the action, hold and bow before calling it (round-2 review: first-frame jumps of 279 to 565 pose units mid-swing, in the 2H stance and mid-draw, now 11 to 20; `rig2_hit_death_test` 9 bounds the first frame by 3x an idle fall's largest step). Blending from a frozen array also makes `DEATH_IN` cheaper than re-layering every frame. Python: `pose.layered(..., death=(clip, t, w, from_sample))`. Once the last frame is posed (`corpse_done()`), `update` returns false without sampling or writing anything while the rig's `pose_serial` is unchanged; `resting()` is true. `snap` poses the last frame at once (a corpse loaded from a save, a body that died out of view). `set_dead(false)` (a revival) goes back to idle.

`RigAnimator.action_for(damage_type, hand, two_handed = false)` picks the clip: slashing and bludgeoning swing (`swing_2h` when `two_handed` and the main hand), piercing thrusts (`thrust_2h` when two-handed, `thrust_left` from the off hand, `swing_left` if that clip is missing), `ranged_arrow` plays `bow_draw` from the main hand (`""` from the off hand), `ranged_bullet` plays `shoot` / `shoot_left` by hand (`""` when two-handed: a long gun keeps the arm IK); `""` when there is no clip. Spells do not go through `action_for`: the bridge picks a cast clip (6.5). `Rig2Bridge` passes `two_handed` = the animator has a hold. `ProceduralCharacter` forwards `set_arm_ik` only while the attack has no clip, so an archer's and a pistol shooter's arm IK stops by itself once `bow_draw` / `shoot` plays (6.6).

**Specs.** `RigCharacter.two_hand_spec(item)` (null unless the item has `hold.grip2`, both arms, the hand rig on both sides, a fist to close and both grip frames) and `bow_spec(item)` (null without `hold.string`) return a `RigPose.HoldSpec` in **pack space**, built from `RigFit.two_hand_frames` / `string_frame` (twins of `core.py`, parity-tested) and cached in `RigLibrary` per pack, item and held scale. Whether the off hand is free is the bridge's call (`describe()`: `two_hand`, `bow`). `spec.key` = `"item|held_scale"`.

**Cost model.**

- The two loop clips are sampled on a 60 Hz grid (`CACHE_HZ`). Those flat samples are cached and shared by every character.
- The pose of a plain idle or walk frame is cached per race pack too, already in node space (`_loop_poses`, filled through `RigCharacter.fk_flat`). A character that only stands or walks does no sampling and no FK: one array look-up and `pose_xforms`.
- A two-handed fighter at full stance is a plain frame too: its cache row is `race/variant|item|held_scale`, each slot filled once with the guard and the second hand already solved. Standing or walking with a greatsword costs the same look-up (bench: 60 characters all idle 0.65 ms, all walking 0.50 ms, against 0.53 / 0.48 one-handed). A swing_2h solves the second hand every frame (60 characters all swinging 2.9 ms against 1.4 one-handed; archers all drawing 3.2 ms). Characters without a hold or a bow run exactly the code they ran before.
- If the grid step has not moved on and the rig's `pose_serial` is unchanged (a paused game, a frame rate above 60), nothing is written at all.
- Blends, actions and IK sample and solve afresh (the action always at its exact phase time, never on the grid) and go through `pose_flat`.
- `RigAnimator.clear_cache()` drops everything cached from `clips.json` and the packs.

**Pause.** The owner passes `delta = 0` while the tree is paused: the pose is still applied, nothing advances. AA does not advance while paused, so phase-locked clips stand still with it.

## 6. Bridge and flag

`Characters/rig2/rig2_bridge.gd`: `class_name Rig2Bridge`, a `Node2D`. One per character. It owns one `RigCharacter` in animated mode (child `Rig`), one `RigAnimator` and two plain `Node2D` grip anchors (`GripAnchor_r`, `GripAnchor_l`).

### 6.1 How the game uses it

The bridge is a **sibling of the old rig**, not a replacement for it.

1. **Build.** After the old rig is built as always, `PC._rig2_attach()` loads `rig2_bridge.gd` by path (PC names no rig2 class, so with the flag off none of these scripts is loaded) and calls its `create(self)`. `create` returns a bridge that is not yet in the tree, or null when the race has no pack. PC names it `Rig2Bridge`, adds it as a child straight after `character_rig`, hidden and on stand-by. On a `rebuild_visuals` the bridge is parked (hidden, not processing, no weapon sprite) and, if the rebuilt character needs the same pack, taken over again and re-dressed by `refit(host)` (about 0.3 ms against about 9 ms for a new one); otherwise it is freed and a new one built. A rebuild that ends with no old rig at all drops the parked bridge.
2. **Every frame.** `PC._rig2_tick()` calls `poll(self)` (death and an equipment signature). The answer decides which rig is on screen. Switching is a visibility change plus `set_active(on)`. For a character that is out of view `poll` does less (section 6.3).
3. **The old rig is hidden, never freed, and keeps posing.** `character_rig` still points at it and still receives every call it always did. Gameplay reads its grips.
4. **Posing.** An active bridge runs `_process`, which calls `sync(host, delta)`: speed from how far the host moved (and its `is_moving`), the attack phase from `host.attack_animator` (`attack_phase` rebuilds the progress from `attack_timer` and the phase duration; the clip is chosen when an attack begins and again if its damage type or hand changes), IK targets from world to pack space, then `RigAnimator.update`. How often it poses: section 6.3. A character that is not visible in the tree is not posed and its clocks keep time; the moment it is shown (`NOTIFICATION_VISIBILITY_CHANGED`, the bridge's own flag or an ancestor's) the bridge poses it in full and lays the weapon picture (`_shown`), so the first frame anybody sees is right whenever in the frame the owner showed it.
5. **Stand-by and corpses.** A stand-by bridge (the character wears an item with no pack, `strict_items`) runs no `_process` and poses nothing; `poll` is its only per-frame work. A dying character's bridge runs `_process` until the death clip has been posed to its end (section 6.4), then it too stops: a finished corpse costs `poll` and nothing else.
6. **End of frame.** `PC._rig_sync_holders()` places the weapon holders on the old grips as always, then calls `draw_weapons(self)` (section 8).
7. **Arm IK** is forwarded by PC only when the new rig has no clip for the attack (`attack_clip(host) == ""`). A timed cast the bridge animates (6.5) is not forwarded either: `_on_ability_cast_started` asks `cast_pick_for` and sets `_rig2_cast_owned`, and `_rig2_tick` skips the cast's IK while it is set (an item's free cast sets it too: it shows neither a clip nor IK). PC still sets and releases its own `_rig_ik_hand` as before; only the forwarding changes, and only with the flag on.

The old rig's duck-typed calls exist on the bridge (`set_moving`, `actions`, `play_action`, `garments`, `set_garment`, `equipment`, `set_equipment`) and are no-ops: `sync` reads everything from the host. `set_arm_ik` / `clear_arm_ik` work. Signal `action_finished` is emitted when an attack ends.

Other calls: `build(host)` (rebuild in place), `refit(host)` (keep the rig for another build of the same pack), `rig()`, `animator()`, `grip_anchor(side)`, `holder_z()` (18), `set_active`, `is_active`, `poll`, `sync`, `in_view()`, `attack_clip`, `draw_weapons`, `release_weapons`, `drawn_holder_xform`, `unsupported()`, `set_lod(n)`, `describe(host)`, `pack_id(host)`, `rig_item_id(item)`.

The host is duck-typed: a `ProceduralCharacter` or a `Dictionary` with the same keys (tests, bench).

### 6.2 Flag

`Rig2Bridge.enabled()`:

1. `-- --no-rig2` (or `--rig2=0`) on the command line: off, beats everything.
2. `Rig2Bridge.force_enabled` (tests): on.
3. `ProjectSettings` `rig2/enabled` (a git-excluded `override.cfg`; `project.godot` is not edited): on.
4. `-- --rig2` (or `--rig2=1`): on.

Default off. Nothing is saved. With the flag off no rig2 line in PC runs (`_rig2` stays null) and no script under `Characters/rig2` is loaded: PC reads the flag itself (`_rig2_enabled()`, the same rule; `force_enabled` is mirrored into `Engine` meta `rig2_force_enabled`) and names no rig2 class. `tests/rig2_flag_off_test` holds that.

`Rig2Bridge.strict_items` (default true): a worn item with no pack sends that character back to the old rig until it comes off. False draws the character on the new rig with that item invisible.

### 6.3 Pose rate and view culling (`auto_lod`)

`Rig2Bridge.auto_lod` is set by PC only (`_rig2_attach`). A bridge made directly (tests, showcase, bench part 1) poses on every `sync` at the animator's own `set_lod`.

| Situation | What the bridge does |
|---|---|
| standing, `RigAnimator.resting()` | posed every `IDLE_LOD`-th frame (3); the frames between take a short path (`_rest_skip`) |
| walking, the idle <-> walk blend (0.12 s each way), an attack or a cast (or a flick) and its blend-out, an aimed arm | posed every frame (`resting()` is false) |
| turning on the spot | needs no pose: the bridge is the character's child, so the body turns with it, and `draw_weapons` lays the weapon picture every frame from local values |
| camera zoomed out below `FAR_ZOOM` (canvas scale under 0.5; exactly 0.5 is not far) | every rate above is halved: standing 1 in 6, the rest 1 in 2 |
| outside the camera rectangle grown by `VIEW_MARGIN` (256 px), `view_cull` on, attacking or casting, `drives_holders` | posed every frame: the pose is gameplay (the hit area rides the hand) |
| outside the camera rectangle grown by `VIEW_MARGIN` (256 px), `view_cull` on, otherwise | not posed, the weapon sprite is not moved, the clocks keep time (`RigAnimator.defer`). `in_view()` is false |
| out of view, and the owner calls `poll` every frame (the game) | `poll` still reads **death** every frame (the fall starts at once and its last frame is posed when the clip would have ended, section 6.4; with `corpse_body` off the bridge hides and stops processing). The **equipment** signature waits. The view is tested every frame, so on the first frame back in view `poll` dresses the character and the bridge's `_process`, later in the same frame, poses it in full, before anything can draw it |
| out of view, a bridge that drives itself (nobody calls `poll`) | looks at the view every `UNSEEN_EVERY`-th frame (4); death is still asked every frame |
| hidden (not visible in the tree) | in view or not is settled first, so a hidden character that came back into view is not left counted as out of view; nothing is posed; posed in full the moment it is shown (6.1, step 4) |
| switched on again (`set_active(true)`), revived | the next `sync` poses whatever the rate |

`Rig2Bridge.view_cull` is static and applies to the viewport the character lives in. It is off by default in a headless run (the headless root viewport is 64 x 64). A tool that films the same world through a second viewport with its own camera must set it false, or characters outside the main camera stay frozen: `tests/rig2_capture.gd` game mode does. Culling has not been seen in a real renderer.

Tests: `tests/rig2_animator_test` sections 14 to 16 (a fake host driven the way PC drives a bridge: `poll`, the engine's `_process`, `draw_weapons`) and the rates block of `tests/rig2_bench` part 2 (60 real characters).

### 6.4 Hits and death

All of it is visual. Nothing here changes when a character can be hit, how much damage it takes, when it dies, becomes a corpse, drops loot or is removed; the corpse stays in `characters_in_scene` and on the CORPSES layer exactly as with the old rig. `rig2_ab_fight_test` holds the gameplay log identical flag off / on / off.

**Hits.** The bridge connects to the host's `damaged_by(attacker, world_hit, amount)` signal (`_connect_host`, on `_adopt`; disconnected when the rig is dropped or the host changes). Every hit records the push (the host's position minus the attacker's, or minus `world_hit` when there is no attacker node, turned into pack space with the rig's global transform; zero under 1 world px) and the frame it came in. It then flinches unless: the bridge is not active, the character is dead or not alive, the amount is 0 or less, the damage is a condition tick (`_condition_tick_damage`: DoT does not flinch), the character is out of view, or it is not visible in the tree. Strength `k = clamp(0.7 + 2 * amount / max_health, 0.7, 1.3)`. `Rig2Bridge.flinch_count` counts flinches (tests, the A/B INFO line). `hit(source_world, amount)` does the same by hand.

**Death.** With `Rig2Bridge.corpse_body` (static, default true) and a built `death` clip, the rig2 body plays the fall and stays as the corpse picture instead of the old tombstone:
- `_enter_corpse_state` in PC (flag on only) creates the death marker as always, then calls `_rig2_corpse()`: the bridge's `take_corpse(host)` starts the clip if `poll` has not already (`_die`), makes the bridge visible, and PC hides the marker. The marker node still exists; nothing that looks for it is changed. `restore_dead_state` (a save) and `_rig2_attach` on a character that is already dead go the same way and SNAP to the last frame.
- `_die`: drops the action, IK, weapon pictures, bow and hold; opens both hands; picks `death_mirror` when the last hit (this frame only) pushed toward pack +x by more than 0.3; turns the body by the push's angle from straight back, clamped to `DEATH_TWIST_MAX` (45 degrees), or by a small fixed angle from the instance id when there was no push (no RNG), eased in over the fall (smoothstep 0.10 to 0.55 of the clip). `Rig2Bridge.death_count` counts deaths.
- While dying `_process` runs (`_sync_dying`): in view the clip is posed every frame at LOD 1; out of view time is deferred and the last frame is posed once when the clip would have ended. When `corpse_done()` the bridge stops processing. `place_holders` does nothing for a dead bridge (no weapon is drawn on the corpse).
- `poll` on a dead host with `corpse_body` starts the fall on the same frame the host dies, not snapped if the died signal was seen or the character was seen alive before; a revival (`poll` sees the host alive again) clears the death, the twist and the hand poses.
- With `corpse_body` false (or no `death` clip) the old behaviour stands: the bridge hides at death and the marker shows.

**Corpse cost.** A finished corpse runs no `_process` and its animator writes nothing; it is about 25 static nodes (the body pieces and garments) in place of the marker's 1 sprite. Baking a finished corpse into one texture is a possible later pass. `rig2_ab_cull_test` checks the corpse under view culling on real characters: drawn, tombstone hidden, processing and posing only while the clip plays (out of view: the one landing pose), then never posed again and `resting()`.

### 6.5 Casts

All of it is visual: the cast's timing, its effect, its cost and its target are AbilityManager's and AttackAnimator's, unchanged. `rig2_cast_test` section 10 and `rig2_ab_fight_test` hold the gameplay log identical flag off / on.

- **Phase lock.** While `host.attack_animator.current_state` is CAST_WINDUP / CAST_RELEASE / CAST_RECOVERY the bridge drives `set_cast` with `cast_phase(state)`, the progress rebuilt from `attack_timer` and `cast_windup_duration` / `cast_release_duration` / `cast_recovery_duration`, and `windup_s = cast_windup_duration`. The clip's `windup_end` lands on the 4 -> 5 frame and `hit` at release 0.5. Pause freezes it; an interrupt (`cancel_cast`, the state back to IDLE) blends it out over 0.12 s holding its clip time. `attack_clip(host)` is `""` while `is_casting`.
- **The pick** (`Rig2Bridge.cast_pick_for(host, ability, target)`, latched at the cast's first frame from `ability_manager.current_cast`; twins `RigPose.cast_pick` / `pose.cast_pick`). A hand is free when it holds nothing or a spell (an `AbilityShape`). With `g` the casting hand (`current_hand`):
  - `g` free: `g` casts (`cast` for Main, `cast_left` for Off); both arms are kept when the other hand is free too, else only `g`'s.
  - `g` busy, the other free: the other hand casts alone (a sword fighter casts with the off hand; a glaive or bow wielder lets go with the off hand).
  - neither free (sword and shield): `g` casts alone (the sword arm swings out with the sword in it).
  - targeting `self`, or a target within `CAST_SELF_PX` (8 world px): `cast_self`, the free arms kept (both when none is free).
  - no clip at all (`{}`): an item's free cast (`free_cast` meta or key), a multi-step ability, or traits `physical`, `melee`, `natural_weapon`, `item_proc`, `martial` / `Martial`.
- **Hands.** A kept hand that holds no pack opens for the cast (`open`); the hand pose before the cast is put back after it.
- **Aim.** `set_aim` with the cast's target in pack space every frame (layer 4). AbilityManager's `cast_completed` releases the host's aim point at the windup's end (`_rig_ik_release`), while the clip still plays its release and recovery: the bridge holds the last world aim of the cast (`_cast_aim`) until the clip has blended out, so the torso turn goes out with the action weight instead of snapping back in one frame (up to 30 degrees on a self cast). Cleared by every `cast_committed`, a new cast and death.
- **Back to back** (review fix, same day). `current_cast` clears at the windup's end and ActionQueue's `USE_ABILITY` counts as done then, so the next cast can call `start_cast()` during the last one's CAST_RELEASE / RECOVERY: the animator goes back to CAST_WINDUP with no IDLE frame between. The bridge treats as a new cast (`_cast_new`: `_cast_end` then `_cast_begin`, a fresh pick, mask and open hands) a timed `cast_committed` since the pick (`_cast_gen`) or CAST_WINDUP after a later CAST_* state or with its progress gone back. `RigAnimator.set_cast` then blends from the frame on screen (`_shown_flat`) to the layers over `CAST_RESTART` (0.25 s) whenever a cast starts under an action still shown (another clip, side or mask, an attack, a flick, or the same clip gone back in time); the blend is applied after `_layered`, so `pose.layered` and the fixture are unchanged. Before the fix the second cast kept the first one's clip and side and its first frame jumped 35 to 58 px.
- **Instant spells.** An ability with `cast_time` 0 never enters the CAST states. AbilityManager's `cast_committed` signal (emitted before every cast) starts a **flick**: the same pick and clip, from `windup_end` through STRIKE (`FLICK_STRIKE` 0.2 s) and RECOVERY (`FLICK_RECOVERY` 0.3 s) by the bridge's own clock. A timed cast takes over from a flick. `Rig2Bridge.cast_count` / `flick_count` count them.
- **Busy.** A cast or a flick is `_busy` and gameplay time (`gp`): posed every frame in and out of view while `drives_holders`.
- **Death** drops the cast and the flick; the death clip blends from the frame shown.

### 6.6 Gun hook (round 4)

All of it is visual: the bullet's timing, origin rule, direction rule and damage are gameplay's, unchanged (`rig2_ab_fight_test` holds the CHARACTER log identical flag off / on with a pistol fighter in it; `rig2_flag_off_test` fires a pistol with the flag off and finds no rig2 script loaded).

- **Phase lock.** ranged_bullet runs WINDUP 0.20 / STRIKE 0.06 / RECOVERY 0.20 s, scaled by `speed_mult = (dex/100)/(weight/4)`. The projectile spawns at WINDUP -> STRIKE (`await_hit_frame_or_end` resumes the next frame), so the shot is `windup_end` and the clip holds still from 0.15 to 0.20: the muzzle is on the plateau whatever the speed. `rig2_gun_thrust_test` checks it at dex 25 / 50 / 100 on human, orc and dwarf_male.
- **The pick** (`Rig2Bridge.attack_pick(host)`): `attack_clip` now calls it. For ranged_bullet, `gun_hand(host, damage_type, hand)` draws the hand that HOLDS the gun when the attacking hand holds none and the other does (`_held_gun`: `primary_damage_type == "ranged_bullet"` on an item object or dictionary), so a sword in the main hand and a pistol in the off hand shows `shoot_left`, whatever `current_hand` says. Then `RigAnimator.action_for`.
- **IK.** PC's gate is `attack_clip(self) != ""`, so a shot with a clip does not forward the old arm IK (the ab_fight counter `f_new_ik` is 0). A two-handed gun (`action_for` returns `""`) keeps the IK.
- **Aim yaw** (`_sync_gun_aim`, every frame of a gun clip and the first frame of a new attack): facing = `Vector2.UP.rotated(host.global_rotation)`, tip = `host.get_weapon_tip_world_position()`, aim = `host.get_attack_aim_point()` (latched for the shot); `RigPose.gun_aim_target(facing_deg, tip, aim)` (twin `pose.gun_aim_target`) is gameplay's rule: the tip -> aim direction if it is within 0.35 rad of the facing, else 0. A Dictionary host gives `rotation`, `tip_point`, `aim_point`, `position`. The animator layers it (layer 4c).
- **Aim yaw stages (round-4 fix, 2026-12-08).** The live drawn tip moves with the raise, the kick and the torso yaw itself, so feeding it back every frame made the target flip between about +-20 and 0 at 1.3 to 1.7 tiles (the review probe: 6-degree steps changing sign frame to frame, and +10.6 degrees the wrong way during the raise). The target is now taken in three stages, each from a reference that does not move with the drawn arm: **raise** (the drawn tip not yet on the plateau): `Rig2Bridge.gun_settle` of this clip's tip from its last plateau (stored de-yawed, host-local), or of the host's centre on the first shot; **plateau** (the drawn tip shows a pose with aux `aim` 1): the live tip turned back by the yaw the last pose applied (`RigAnimator.gun_applied()`), then `gun_settle`, held; **shot** (the clip passed `windup_end`): the bullet's own angle, the rule on the tip of the pose it left from, latched to the clip's end. `gun_settle` solves f(y) = y (f = the rule on the tip turned by y about the host's centre) by bracketing on 32 samples over the cone and bisecting, the root nearest 0; plain iteration diverges close in, where the muzzle swings past the aim as the torso turns (f falls with slope under -1). So the torso turns at most twice per shot, never the wrong way. `rig2_gun_thrust_test` 10 CLOSE: 60 / 80 / 110 px at +-15 / +-19.5 degrees on 3 races, no sign reversal, nothing against the bullet, at most one back-and-forth (the old code: up to 15 and 6.2 degrees the wrong way). The bridge-only stages have no Python twin (the animator layering they feed is unchanged).
- **A gun with no item pack** (`Rig2Bridge.shot_action`, used by `attack_pick` and the object-host attack sync): `chrome_smoker` (the only other ranged_bullet item) has no `Rigs/items` pack, and its held orientation is about 70 degrees off the pistol's, so `shoot` would point its muzzle 60 degrees off the bullet. A gun whose hand holds a ranged_bullet item without a pack plays no clip (`""`): its arm keeps the old IK aim (`rig2_gun_thrust_test` 11 SMOKER). Give it a pack to put it on `shoot`.
- **A stale `current_hand`** (known, not a regression): gameplay's `get_weapon_tip_world_position` reads `current_hand`, so when it is stale (`"Off"` after an off-hand cast, the shield in the off hand, the pistol in the main hand) and the AI attacks `"Main"`, the bullet leaves from the shield's tip (probed 60.3 px from the drawn muzzle) while the bridge draws `shoot` with the right arm; the aim yaw follows that tip too. The arm IK it replaced aimed the right arm as well. Fixing the origin is a gameplay change; decision 12 item 6.
- **Option A.** The weapon holders ride the rig hands (`drives_holders`), so with the flag on the bullet leaves from the drawn muzzle: flag-on shot origins differ from flag-off by mean 15.0 / max 18.0 world px in ab_fight (re-recorded, `rig2_in_game_testing.md` 0.4). `rig2_gun_thrust_test` finds the origin on the drawn muzzle (0.000 px) and the muzzle within 3 degrees of the bullet's direction.
- **Back to back.** Each shot starts from rest (policy `ends`) and the arm lowers in RECOVERY; at the next shot's start the hand jumps at most as far as the largest step inside one shot (the raise speed, 13 world px a frame at dex 100), never a snap.
- **Interrupts.** A stagger or a dropped weapon ends the clip by the usual blend-out; death drops it.

## 7. Z rules

The rig's z values are relative to the host and stay inside the old range (-4 to 23); fog, canopy and roof layers are ordered against it.

| z | Nodes |
|---|---|
| -4, -3 | back items |
| 0 | `Body`, `Bare`, `HairLow`, `SkinTrunk` (the trunk skin tier's triangles with no arm weight), bare feet (`Foot_s`) |
| 3 | legs items |
| 4 | feet items |
| 5 | `TrunkOverFeet`, then `SkinShoulderBare` / `SkinShoulder` (the trunk skin tier's arm-weighted triangles: the shoulder band), then the soft arm tiers of an arm that is behind the shoulder line |
| 6-9 | torso garments by layer (a soft garment's trunk tier) |
| 9 | a held item's `under` piece (the bow's painted string) and, while drawn, `BowString` (two `Line2D`s, `Edge` and `Core`, from `RigCharacter.set_bow_string`; the `under` piece is hidden meanwhile): under the forearm, the fist (16) over it |
| 10 | `OverGarment`, then the arm group in tree order (`rig2_skinning.md` section 7), then the open hands |
| 11-12 | cape mantle, pack straps |
| 15 | the game's weapon picture (holder z 18, weapon at -3 inside it) |
| 16 | fist |
| 17-19 | glove hand, back, cuff |
| 20 | head |
| 23 | head items |

**Nothing that moves with an arm is at or under the feet items' z.** The trunk skin tier is split by `skin.body_tiers` / `RigSkin.body` "lift" flags: a triangle with a corner whose quantised c (`round(c * C_SCALE)`) is above 0 carries arm weight and is drawn by `SkinShoulder` at `trunk_over_feet`'s z, after `TrunkOverFeet` (same-z siblings: tree order), so an arm swung across the legs (`bow_draw`'s full draw, the swings, the thrusts) takes its shoulder skin over the boots and over the static trunk hem, and the static hem no longer paints the bind shoulder over a moved one. The tier is sorted by summed quantised c, so its unlifted triangles come first and the split keeps the order. The rest of the tier (the rigid one-cell ring, pure torso weight) stays at z 0, so the trunk away from the arms is still covered by boots exactly as in the static picture. An arm behind the shoulder line drops to the same z 5, after `SkinShoulder`: still over its shoulder skin and over the feet, still under every torso garment (6-9). Gates: `anim_sheet --selftest` (feet order, 219 frames, 3 races) and `rig2_two_hand_test` G. FEET.

The weapon layer is constant. The old rig's facing flip (21 front, -7 back) is not carried over: it existed because the old rest pose tucked the hands in front of the boots.

## 8. Weapons

Two transforms, on purpose (`docs/rig2_in_game_testing.md` section 0.2 has the full statement and the measurements):

- **Gameplay weapon.** The `WeaponShape` in its holder. The holder follows the old rig's grip, outward push and z exactly as with the flag off. Hit areas, the weapon tip and the projectile origin are therefore unchanged.
- **Drawn weapon.** The same weapon's own `Sprite2D`. `Rig2Bridge.draw_weapons(host)` gives it the transform it would have if its holder sat on `grip_anchor(side)`, at z 15. `release_weapons()` puts it back.

The grip anchor: `position = X_hand * (hold_point + blade_dir * hold_offset)`, `rotation = angle(X_hand's linear part * blade_dir)`, from `RigCharacter.hold_pose(side, item)`. The hand is never foreshortened, so the anchor is never sheared. The rig does not draw held item packs itself in the game. In the game (`auto_lod`) the two anchor NODES are not written on every pose: `draw_weapons` works out the one grip point it needs from the posed hand, and the nodes are written when somebody reads them, through `grip_anchor(side)` (which keeps both written on every pose from then on) or `drawn_holder_xform(side)`. So read an anchor through those calls, not by node path. A change of what is held moves the grip point at once, not at the next pose.

The drawn weapon and the hit area therefore disagree (14.6 px mean, 22.7 px max at hit frames in the test fight). This is the interim answer to the block "FLAGGED FOR PHASE 3" in `docs/rigging_rewrite.md` 3.6; the user's decision there is still open.

(Since then Option A was done: with `drives_holders` the game's holders themselves ride the rig2 hands, `Rig2Bridge.place_holders`; see the bridge's header and `docs/rigging_rewrite.md` 3.6. The two items below assume it.)

**Two hands.** A two-handed item moves the MAIN hand: the guard stance and the reach share (section 5) put the main fist, and so the holder, its hit area and its tip, somewhere else than a one-handed hold would. Gameplay timing and hit sets are not touched (the A/B fight's character channel is identical on and off), but the WEAPON channel of a two-handed fighter differs from the old rig's.

**Bows.** `Items/shortbow.png` is drawn sideways (stave across the weapon axis, the picture centred on the holder) while the pack stands the stave along the axis with the grip on it, so on the new rig the two pictures are 90 degrees apart. `python -m tools.rigkit.unstring shortbow` writes two textures laid out like the pack in the sprite's own space (`Rigs/items/shortbow/game_strung.png`: art + painted string; `game_unstrung.png`: the stave alone), named in `item.json` `hold.string` (`game_sprite`, `game_strung`, `game_unstrung`). While the new rig holds the bow, `Rig2Bridge` swaps ONLY the main weapon sprite's texture: `game_strung` at rest, `game_unstrung` while `RigAnimator.string_shown()` (the rig draws the string itself). Never the sprite's transform or z, the holder or the hit area. `release_weapons()`, `set_active(false)`, death, a change of weapon, `_drop_rig` and `_exit_tree` put the game's texture back. The nocks (`hold.string.nocks`, item px, measured on `art.png`), the draw depth (`draw`, 20 world px), the string's stretch cap (`max_draw_ratio`, 1.9: `string_frame` caps `draw_px` at half the nock spacing x `sqrt(k^2 - 1)`, so no drawn string half is longer than k x its straight length; at 1.9 the shortbow's 20 px draw stays whole, both halves 1.85 x straight at full draw), the line widths (`width`, `core`) and colours (`edge`, `colour`) are pack data (`RigFit.string_frame` / `core.string_frame`).

**The arrow's origin** is `ProceduralCharacter.get_weapon_tip_world_position()`: the WeaponShape tip, `total_length * grip_position` = 15 world px (times the holder's `body_size_mod`) along the weapon's -Y from the holder. With Option A the holder is placed after the frame's pose, so the arrow leaves from the tip as posed on the frame the shot fires (the end of WINDUP: full draw). The pack's weapon axis runs along the stave, and at full draw the stave lies across the aim line, so that point is the end of the bow's upper limb, about 15 x body_size_mod world px to the rig's `l` side of the bow grip; the grip itself is about 48 world px ahead of the torso origin on the human (orc 67, dwarf_male 40, elf 32). The projectile code is unchanged and so is its timing; only the weapon channel's SHOT positions move. Moving the origin to the nocking point (the grip) would need a game-side change and is left to the user.

## 9. Tests (all headless)

Run with `Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --path . res://tests/<name>.tscn`. Every test prints `PASS <name> checks=<n>` or `FAIL ...` and exits non-zero on failure. Results of the 2026-12-07 run are in `docs/rig2_in_game_testing.md` section 0.4.

| Test | Proves |
|---|---|
| `python -m tools.rigkit.clips check` | schema, marks, policy and loop invariants; `clips.json` matches `src/` |
| `python -m tools.rigkit.pose_check` | the posed gate over 52 races (`rig2_skinning.md` section 10) |
| `tests/rig2_parity_test` | static mode: `RigFit` against `core.py`, every pack builds |
| `tests/rig2_pose_test` | `RigPose` against the Python fixture (`python -m tools.rigkit.pose export-fixture`); bind is identity; IK; `ik_arm_fs`, `second_hand` (two-handed and bow), `bow_draw_point` (the anchor clamp; naga_male is a fixture race), the string points and the aux tracks |
| `tests/rig2_skin_test` | `RigSkin` against the Python fixture |
| `tests/rig2_two_hand_test` | the second hand on built characters: the off fist within 1 world px of grip2 for 10 races x 5 two-handed packs through idle, walk, `swing_2h`, `thrust_2h` (`KNOWN_GAPS`), the reach share under 20 world px, INFO rows for every pack; flat = dictionary path; the shared hold cache row; the bow's phase lock, string (on the fingers and nocks, z 9, painted string hidden), draw depth and aim yaw; on every race pack with a bow at windup_end, the twang and the hit: each string half at most `max_draw_ratio` + 0.05 x straight, the drawing fist never behind the head joint, naga_male clamped, human and orc not; the bridge's clip table and bow texture swap |
| `tests/rig2_posed_test` | animated mode: node set, bindings, z and tree order, bones, skinned arrays against the fixture, `cpu` mode vertices, wear and remove mid-pose |
| `tests/rig2_animator_test` | the animator's layers and phase lock; the flat sample and pose paths against the dictionary path; `setup()` forgetting the last rig; the bridge on a fake host (weapon picture, stand-by, corpse, `attack_clip`, holder z 18 against the fist's z); the game's mode (6.3): death and equipment out of view, a hidden character shown, the pose rates standing / turning / walking / blending / attacking / zoomed out, a weapon swapped in while standing |
| `tests/rig2_ab_fight_test` | (also: the real character's flinch on a hit, its death clip, the hidden marker, the corpse kept in the tree on the CORPSES layer, `rebuild_visuals` and `restore_dead_state` on a corpse) one scripted fight (six fighters: three in melee among 566 pegs, an archer, one who walks the whole fight and swings in mid-stride, one who fires a pistol at the walker with the arm aimed by IK) run flag off, on, off, twice over: with the global RNG re-seeded every frame, and with it seeded once per fight and every frame paced by a 17 ms sleep. The gameplay log must be identical in each trio. Then the wiring on one character |
| `tests/rig2_hit_death_test` | the hit flinch and death on a fake host and the bridge: the flinch against `pose.py` (fixture), its direction, guard, strength, end and retrigger (no jump: the root never moves faster than 10 % over one flinch), DoT ticks and unseen characters do not flinch; the fall and its mirror, the twist, no pop on the first death frame from idle, walking, mid-swing, the 2H stance, mid-draw or mid-flinch (at most 3x an idle fall's largest per-frame step), open hands, no weapon, `corpse_done` stopping all work (0 updates), the snap, out-of-view deaths, revival, `corpse_body` off; an arm-less pack's flinch and death poses are finite, orc/ashen through the bridge |
| `tests/rig2_cast_test` | the spell cast: the clips and marks; `RigAnimator._layered` with a cast against `pose.layered` (240 fixture rows: masks, a glaive's grip let go, the aim yaw; worst 0.003 degrees); kept arms bit-identical to idle / the 2H guard, the glaive's off fist off grip2 and back, walking feet unchanged, no string drawn; the pick table (19 cases and real abilities); the phase lock at windups 0.3 / 1.0 / 2.0 s; pause, interrupt; busy and posed out of view; the hand opening; a flinch mid-cast moves only the head; the instant flick (and none for physical / item_proc / timed); death mid-gather; back-to-back casts (a new cast from CAST_RELEASE / RECOVERY / the windup's end, or from a timed `cast_committed` alone: its own clip on its first frame, first frame <= 4 px, then no faster than a cast itself moves) and the aim held past the windup's end; then a real `ProceduralCharacter` flag off / on / off (oil_well, fireball, rain, a free cast, an interrupted cast, an instant spell, then rain cast from oil_well's `cast_completed`): identical gameplay log, the clip with no IK forwarded, no IK pop between a fireball's recovery and its impact, the free cast showing nothing, the chained rain on its own clip with no snap and the torso under 10 degrees a frame. Re-runs itself with `--fixed-fps 60` |
| `tests/rig2_flag_off_test` | with the flag off a real character is built, armed, swings, thrusts with an off-hand dagger, fires a pistol, casts a timed spell (`_rig2_cast_owned` stays false), is rebuilt, puts on a helm and dies with none of the scripts under `Characters/rig2` loaded and no bridge node; the control half turns the switch on and finds them all loaded |
| `tests/rig2_weapon_tip_test` | where the weapon is drawn at the hit frame against `MeleeReach`, per race and weapon (round 4: off-hand dagger and stilleto rows play `thrust_left`); carries the orc rows as `KNOWN_GAPS` |
| `tests/rig2_gun_thrust_test` | (round 4) the clip table; `_layered` against the `gun_layer` / `gun_aim` fixture rows; the layers (walking feet, the kick, flinch guard, death, pause, the yaw rate limiter, aux `aim` 0 at the end); the phase lock (3 races x dex 25/50/100 x aims +10/+30/-10: the drawn muzzle within 3 degrees of the bullet, the origin on it); the off hand and the gun-hand pick; the back-to-back cadence; stagger and dropped weapon; out of view; `thrust_left` on built characters against the main-hand thrust |
| `tests/rig2_bench` | part 1: script cost of 60 dressed characters, with a `check:` line comparing the flat path with the dictionary path. Part 2: the real bridge in 60 real `ProceduralCharacter`s, flag off against on (numbers in `docs/rig2_in_game_testing.md` 0.3), asserting the pose rates of 6.3 |
| `tests/rig2_showcase -- --smoke` | every race, variant, outfit and item builds |
| `tests/rig2_capture -- --dry` (and `-- --game --dry`) | the capture code path, without saving pictures |
| `melee_geometry_check`, `melee_arc_check`, `melee_reach_check`, `melee_bands_check`, `melee_repeat_check` | unchanged with and without `-- --rig2` |

There is no `rig2_bridge_test`, `rig2_ingame_check`, `rig2_fight_ab_check` or `rig2_holder_ab_check`; `rig2_animator_test`, `rig2_ab_fight_test`, `rig2_flag_off_test` and `rig2_weapon_tip_test` cover that ground.

**What the A/B identity does and does not say.** It is proven with the global RNG pinned. Real sessions at different frame times can roll differently, flag on or off, because the game's sound throttles go by the wall clock and a sound that plays draws from the global RNG; that is not rig2 and was not changed (`docs/rig2_in_game_testing.md` 0.2).

**Bench** (`tests/rig2_bench`, 60 dressed characters: 1650 nodes, 550 skinned polygons, 108,840 skinned vertices; script time per frame, headless, default `bones` mode; the 2 ms target is reported, not enforced):

| Line | Quiet machine | 2026-12-07, three runs on a busy machine (another Godot process; one run beside a fit gate) |
|---|---|---|
| direct: every character sampled at its exact clip time and posed (`sample_flat` + `pose_flat`) | about 1.45 ms | 1.68 to 1.80 ms |
| through `RigAnimator.update`: a third standing, a third walking, a third attacking | about 1.25 ms | 1.49 to 1.60 ms |
| through `RigAnimator.update`: everyone attacking | about 1.8 ms | 2.10 to 2.34 ms |
| everyone idle / everyone walking | | about 1.0 to 1.2 ms |
| mixed at LOD 3 | | 0.61 to 0.78 ms |
| the dictionary API, the same poses | | 4.6 ms |
| `cpu` skin mode (GDScript rewrites every vertex) | | about 10 ms |
| build, once per character | | 39 ms animated, 26 ms static |
| 60 standing and flinching, a new hit as each flinch ends (INFO, 2026-12-07 round 2) | | 1.70 to 2.12 ms (all idle 0.64 to 0.86 in the same runs) |
| 60 finished corpses (INFO; the bench fails if any is posed again) | | 0.12 to 0.14 ms, 0 updates over 260 frames |
| 60 all casting (`cast` / `cast_left` / `cast_self` by thirds, INFO, 2026-12-08 round 3) | | 1.91 ms (all attacking 1.69 in the same run); mixed 20 idle / 20 walking / 20 casting 1.08 ms |
| 60 shooting (`shoot` / `shoot_left`, aim yaw, INFO, 2026-12-08 round 4; `thrust_left` now in the attacking mix) | | 2.044 ms, -1.6 % of all attacking (2.076) in the same run |

So the all-attacking case goes over 2 ms under CPU load. Renderer cost is not in these numbers.

## 10. Looking at motion

**Offline, no windows.** `python -m tools.rigkit.anim_sheet` uses `pose.py` and `skin.py`, the same arithmetic as the engine, and writes to `tools/rigkit/out/anim/`:

- `--race orc --clip walk [--outfit a,b] [--frames N] [--gif]`: a strip with the contact frame outlined, and a GIF at game scale times 3.
- `--overview CLIP T [--outfit a,b]`: all races at one pose. Each race poses through the same `frame_sample` / `frame_string` as the strips, so a two-handed item or a bow gets its second hand and the drawn string.
- `--skin-look [RACE ..]`, `--skin-joints [RACE ..]`, `--skin-gifs [RACE ..]`: dressed review sheets, joint close-ups, dressed GIFs.
- `--selftest`: the all-zero sample equals `render.compose`.

**Engine capture (done).** `tests/rig2_capture.tscn` draws into a `SubViewport` and saves PNGs from a 64 px, borderless, unfocusable, off-screen, muted window. Only the lead runs it windowed. Pictures: `tools/rigkit/out/anim/engine/`.

- **Rig sheets** (`rig_<race>_<outfit>.png`, 15 files: human, orc, dwarf_male, half_elf_female, mephistkin_female in shirt, robes and breastplate; rest, two walk frames, swing wind-up / hit / end, thrust hit; `bones` on the top row, `cpu` on the bottom). GPU bone skinning draws correctly and equals `cpu` mode: over the three weapon-free columns of all 15 sheets, 1 pixel of 2.8 million differs by more than 8 of 255 between the two rows.
- **Game mode** (`game_0.png`, `game_1.png`): the real opening scene with the flag on. 10 characters, 7 on the new rig; 3 fell back for items with no pack (`full_face_helmet`; `purple_hood` + `venonan_vestments`; `fancy_metal_helmet`).
- The captures predate two later changes, so two things have not been seen in a renderer: the weapon as the moved sprite (section 8), and mephistkin_female's hair wings under her arms (`HairLow`).

## 11. What is not done

- **The off arm of dwarf_male and halfling** sits behind the shoulder line in the two-handed guard on some poses (`arm_under`), so the fists are partly under the head and beard; only human and orc are asserted in front.
- **The dwarf_male glaive** follow-through (swing_2h, end of STRIKE) misses grip2 by 0.9 world px, half_elf_female's by 1.4 (a `KNOWN_GAPS` row).
- **Shortened reach**: 38 of 260 race/pack rows still miss grip2 by more than 1 world px at the guard or the hit, all on long-hafted packs and long-bodied, short-armed races (aedelf_*, cerebrals_female, grimalkin_*, high_elf_female, human_female, human_undead_male, naga_male, goluna_male; `rig2_two_hand_test` prints them as `GAP`). The reach share moves the main hand up to about 21 world px (grimalkin_female) and stops there.
- **No left-handed bow and no mirrored two-handed clips**: a bow or a two-handed item in the off hand is held one-handed.
- **Two-handed holders move**, so a two-handed fighter's weapon channel (hit area, tip) differs from the old rig's (section 8); the gameplay channel does not.
- **The arrow leaves from the bow's limb tip**, not the nocking point (section 8): about 15 world px from the grip. Not seen in the sheets; worth a decision if arrows are seen leaving the tip.
- **The bow limbs never flex**: the nocks stay put and the string stretches (1.85 x straight per half at full draw, capped by `max_draw_ratio`). Invisible at game size on normal races. Later: move the nocks in a little while drawn.
- **Short-armed archers anchor short**: naga_male and goluna_male stop at the head (anchor clamp), short of the 20 px draw.
- **The two-handed guard is cramped**: `guard_2h` holds the hilt just under the chin; at game size on dwarf_male and half_elf_female the blade seems to grow out of the beard or chin. Pushing the hilt 4 to 6 world px forward and down (a `guard_2h` edit plus the first and last keys of `swing_2h` / `thrust_2h`) was left for a later pass.
- **Polearms are held at the butt**: both fists sit at the end of the haft (the `grip2` data and the guard pose), with no shaft behind the hands. A mid-haft lead hand would read more like a polearm.
- **Only 21 item packs exist**, so many characters fall back to the old rig (`strict_items`).
- **Guns, deferred** (round 4): no muzzle flash or smoke on the rig (the projectile's own VFX); no reload; no two-handed long-gun clip (it keeps the arm IK); no clip for both pistols firing at once (the gun hand fires, the other idles); no arm yaw past the torso's 0.35 rad (the bullet's own limit); naga_male's short arms hide much of the pistol at the kick.
- **Casts, deferred** (round 3): no glow or particle on the hand (the effect is the spell's own VFX); no `cast_armed` clip for a hand that keeps its weapon while casting (sword and shield swing the sword arm out); no both-palms push; the arm's own yaw toward the target past the torso's 30 degrees; the aim follows the cast's fixed `target_position`, not a moving anchor; an ability's `animation` field is unused (dead data before this round too). `shield_guard`, `drink`, `cheer`, `laugh` are drafts in `Rigs/clips/src/`.
- **Deaths only fall backward**: a blow from behind still falls onto the back (the twist turns it at most 45 degrees); no face-down fall.
- **A corpse is about 25 static nodes**, not 1 sprite; not baked to a texture yet. Looted gear is not taken off the corpse picture (it shows what it wore when it died) and no weapon is drawn beside it.
- **`legacy` packs are untuned**: no helm, eye-line or shoulder tuning by eye, and `pose_check` runs on `default` packs only.
- **The drawn weapon is not where the hit area is** (section 8). Needs the user's phase 3 decision.
- **The orc's drawn weapon reaches 16 to 29 px past its melee reach** (`rig2_in_game_testing.md` section 0.6). A known gap; five options wait for the user.
- **The hidden old rig keeps posing**: about 32 to 67 us per character per frame headless. No cheaper source for the gameplay weapon was built.
- **An attacking character costs about 63 to 68 us of bridge script a frame.** The bridge pass cut what the bridge itself spends (the clip choice per frame, the anchor node writes, tree walks for visibility and parent); most of what is left is `RigAnimator.update` and `RigCharacter.pose_flat` (the sample, the layering, forward kinematics and about 18 node transforms), which that pass did not touch (`docs/rig2_in_game_testing.md` 0.3).
- **While out of view a character's equipment is not read**; it is applied on the first frame back in view (6.3). Culling and the zoom rate have not been seen in a real renderer.
- **`pose_check` still has 9 hard rows** (elf and orc_female in plate; `rig2_skinning.md` section 10).
- No walk-speed tuning per race, no cape sway, no gloves in the game (it has no hands slot).
- Old-rig tests (`spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check`) still assert old node names and run flag-off only.

## 12. Decisions open for the user

1. **Weapon hit area** (phase 3): Option A or B in `docs/rigging_rewrite.md` 3.6, and what to do with the outward push. Needed before the old rig can be deleted.
2. **Orc overshoot**: one of the five options in `rig2_in_game_testing.md` 0.6.
3. **Hits and death** (round 2 of the 2026-12-07 plan; defaults in brackets): the corpse picture (the rig2 body replaces the tombstone, `corpse_body = true`); corpse z (the body keeps its z -4 to 23); looted gear (the corpse keeps showing what it wore at death); a weapon on the ground beside the corpse (none drawn); DoT ticks flinch (no); flinch strength (0.7 to 1.3 by damage share); face-down falls (none for now); renderer cost (about 25 static nodes per corpse instead of 1 sprite; baking finished corpses to a texture later).
4. **Two hands and the bow** (round 1 of the 2026-12-07 plan): the new `guard_2h` / `swing_2h` / `thrust_2h` clips (without them the off hand cannot reach grip2 on today's clips); the bow sprite's texture swap; the draw depth of 20 world px; the aim yaw clamp of 30 degrees; what to do about the dwarf and halfling off arm behind the shoulder line; whether the arrow should leave from the grip rather than the limb tip.
5. **Spell casts** (round 3; defaults in brackets): the instant flick for spells with no cast time (on); the casting hand opens only while it casts, a spell shape's fist comes back after (yes); an item's free cast shows no clip and no IK (yes); sword and shield: the sword arm casts with the sword in it (accepted for now; a `cast_armed` clip later); a glow on the casting hand (none; the spell's VFX); the cast_self spread and chest swell (as built).
6. **Guns and the off-hand thrust** (round 4; defaults in brackets): the arm lowers between back-to-back shots (yes); when `current_hand` and the gun hand disagree, draw the gun hand (gun hand; gameplay still fires from `current_hand`'s item, so a stale `"Off"` with a shield sends the bullet from the shield, 6.6: fix it game-side, or leave it); `chrome_smoker` has no pack and keeps the arm IK (add a pack, or leave it on the IK); the aim yaw follows the bullet's exact rule at up to 360 degrees a second (yes); the kick: hand back 0.5 to 0.9 `torso.lx`, muzzle 10 to 20 degrees out (yes, as built: 0.80 and 16).
