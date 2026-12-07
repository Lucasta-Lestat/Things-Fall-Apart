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
| `SkinTrunk`, `SkinUpper_s`, `SkinFore_s` and their `...Bare...` twins | skinned (`Skel`) |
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
  "rest": {"rot": {"upperarm_r": 78, "upperarm_l": -78}, "elev": {"upperarm_r": 78, "upperarm_l": 78}},
  "clips": {
    "thrust": {
      "length": 0.6, "loop": false, "hold_last": false,
      "marks": {"windup_end": 0.16, "hit": 0.3, "strike_end": 0.44},
      "rot": {"upperarm_r": [[0, 78], [0.16, -60]]},
      "elev": {}, "pos": {}, "scale": {}
    }
  }
}
```

(Abridged.) A key is `[t, value]` or `[t, value, "smooth"]`; position and scale keys are `[t, x, y]`. A channel missing from a clip takes the `rest` value (arms) or zero. `marks` are clip seconds, required on every attack clip, `0 <= windup_end <= hit <= strike_end <= length`. Rest pose today: rot 78 / 12 / -32, elev 78 / 70 (upper arm / forearm / hand).

### 4.3 Clip set

| Clip | Length | State |
|---|---|---|
| `idle` | 2.8 s loop | built |
| `walk` | 0.8 s loop | built; phase advances with distance |
| `swing_right` | 0.65 s, marks 0.15 / 0.32 / 0.48 | built |
| `swing_left` | mirror of `swing_right` | built |
| `thrust` | 0.6 s, marks 0.16 / 0.3 / 0.44 | built (right arm; an off-hand piercing attack plays `swing_left`) |
| `bow_draw`, `death`, `hit_react`, `shield_guard`, `drink`, `cheer`, `laugh` | | raw imports parked in `src/` with `"draft": true`; not in `clips.json` |
| `cast`, `thrust_left` | | do not exist |

## 5. Animator

`Characters/rig2/rig_animator.gd`: `class_name RigAnimator`, a **`RefCounted`**, not a node. It holds the clip state for one `RigCharacter`. The owner (the bridge, a test, the bench) feeds inputs and calls `update(delta)` once a frame. It has no `_process`, no timer and no autoload.

| Input | Call |
|---|---|
| ground speed, world px/s | `set_speed(v)`; walk above `walk_speed_min` (6) |
| attack | `set_attack(clip, state, progress)` every frame while it lasts; `clear_action()` |
| arm aim | `set_arm_ik(side, target_pack_or_null)`, `clear_arm_ik()` |
| level of detail | `set_lod(n, phase)`: pose every n-th update, deltas summed; `due()` says whether the next update poses; `defer(delta)` lets time pass with no pose and no step counted (a character nobody can see); `resting()` is true while nothing but the idle clip shows (no walk, no idle <-> walk blend, no action driven or blending out, no arm aimed) |
| new rig | `setup(rig)`: forgets the last rig's grid step, pose serial and pack |

Layers, in order:

1. **Locomotion.** `idle` or `walk`, cross-blended in sample space over 0.12 s. The walk clock advances by `speed * delta / stride_world` (`stride_world` 60 world px per cycle), so feet do not skate; idle advances by time.
2. **Action.** `swing_right` / `swing_left` / `thrust`, laid over only the channels that clip drives (`mask`, `mask_slots`). Its clip time is never a clock of this class: `set_attack` maps the gameplay phase through `RigPose.phase_time` every frame.
   - `WINDUP` p maps to `[0, windup_end]`.
   - `STRIKE` p in `[0, 0.5]` maps to `[windup_end, hit]`, p in `[0.5, 1]` to `[hit, strike_end]`. The melee hit frame is the strike midpoint, so the contact pose lands on it.
   - `RECOVERY` p maps to `[strike_end, length]`.
   - Any other state releases the action: it blends out (0.12 s) holding its last clip time. Only the blend weight (0.08 s in) runs on delta.
3. **Arm IK.** Per arm, a pack-space target with a 0.12 s ramp in and out (`RigPose.ik_arm`).

`RigAnimator.action_for(damage_type, hand)` picks the clip: slashing and bludgeoning swing, piercing thrusts; `""` when there is no clip (ranged, spells).

**Cost model.**

- The two loop clips are sampled on a 60 Hz grid (`CACHE_HZ`). Those flat samples are cached and shared by every character.
- The pose of a plain idle or walk frame is cached per race pack too, already in node space (`_loop_poses`, filled through `RigCharacter.fk_flat`). A character that only stands or walks does no sampling and no FK: one array look-up and `pose_xforms`.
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
5. **Stand-by and corpses.** A stand-by bridge (the character wears an item with no pack, `strict_items`) and a dead character's bridge run no `_process` and pose nothing. `poll` is their only per-frame work.
6. **End of frame.** `PC._rig_sync_holders()` places the weapon holders on the old grips as always, then calls `draw_weapons(self)` (section 8).
7. **Arm IK** is forwarded by PC only when the new rig has no clip for the attack (`attack_clip(host) == ""`); a cast always aims.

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
| walking, the idle <-> walk blend (0.12 s each way), an attack and its blend-out, an aimed arm | posed every frame (`resting()` is false) |
| turning on the spot | needs no pose: the bridge is the character's child, so the body turns with it, and `draw_weapons` lays the weapon picture every frame from local values |
| camera zoomed out below `FAR_ZOOM` (canvas scale under 0.5; exactly 0.5 is not far) | every rate above is halved: standing 1 in 6, the rest 1 in 2 |
| outside the camera rectangle grown by `VIEW_MARGIN` (256 px), `view_cull` on | not posed, the weapon sprite is not moved, the clocks keep time (`RigAnimator.defer`). `in_view()` is false |
| out of view, and the owner calls `poll` every frame (the game) | `poll` still reads **death** every frame (the bridge hides and stops processing at once). The **equipment** signature waits. The view is tested every frame, so on the first frame back in view `poll` dresses the character and the bridge's `_process`, later in the same frame, poses it in full, before anything can draw it |
| out of view, a bridge that drives itself (nobody calls `poll`) | looks at the view every `UNSEEN_EVERY`-th frame (4); death is still asked every frame |
| hidden (not visible in the tree) | in view or not is settled first, so a hidden character that came back into view is not left counted as out of view; nothing is posed; posed in full the moment it is shown (6.1, step 4) |
| switched on again (`set_active(true)`), revived | the next `sync` poses whatever the rate |

`Rig2Bridge.view_cull` is static and applies to the viewport the character lives in. It is off by default in a headless run (the headless root viewport is 64 x 64). A tool that films the same world through a second viewport with its own camera must set it false, or characters outside the main camera stay frozen: `tests/rig2_capture.gd` game mode does. Culling has not been seen in a real renderer.

Tests: `tests/rig2_animator_test` sections 14 to 16 (a fake host driven the way PC drives a bridge: `poll`, the engine's `_process`, `draw_weapons`) and the rates block of `tests/rig2_bench` part 2 (60 real characters).

## 7. Z rules

The rig's z values are relative to the host and stay inside the old range (-4 to 23); fog, canopy and roof layers are ordered against it.

| z | Nodes |
|---|---|
| -4, -3 | back items |
| 0 | `Body`, `Bare`, `HairLow`, `SkinTrunk`, arm tiers of an arm that is behind the shoulder line, feet |
| 3 | legs items |
| 4 | feet items |
| 5 | `TrunkOverFeet` |
| 6-9 | torso garments by layer (a soft garment's trunk tier) |
| 10 | `OverGarment`, then the arm group in tree order (`rig2_skinning.md` section 7), then the open hands |
| 11-12 | cape mantle, pack straps |
| 15 | the game's weapon picture (holder z 18, weapon at -3 inside it) |
| 16 | fist |
| 17-19 | glove hand, back, cuff |
| 20 | head |
| 23 | head items |

The weapon layer is constant. The old rig's facing flip (21 front, -7 back) is not carried over: it existed because the old rest pose tucked the hands in front of the boots.

## 8. Weapons

Two transforms, on purpose (`docs/rig2_in_game_testing.md` section 0.2 has the full statement and the measurements):

- **Gameplay weapon.** The `WeaponShape` in its holder. The holder follows the old rig's grip, outward push and z exactly as with the flag off. Hit areas, the weapon tip and the projectile origin are therefore unchanged.
- **Drawn weapon.** The same weapon's own `Sprite2D`. `Rig2Bridge.draw_weapons(host)` gives it the transform it would have if its holder sat on `grip_anchor(side)`, at z 15. `release_weapons()` puts it back.

The grip anchor: `position = X_hand * (hold_point + blade_dir * hold_offset)`, `rotation = angle(X_hand's linear part * blade_dir)`, from `RigCharacter.hold_pose(side, item)`. The hand is never foreshortened, so the anchor is never sheared. The rig does not draw held item packs itself in the game. In the game (`auto_lod`) the two anchor NODES are not written on every pose: `draw_weapons` works out the one grip point it needs from the posed hand, and the nodes are written when somebody reads them, through `grip_anchor(side)` (which keeps both written on every pose from then on) or `drawn_holder_xform(side)`. So read an anchor through those calls, not by node path. A change of what is held moves the grip point at once, not at the next pose.

The drawn weapon and the hit area therefore disagree (14.6 px mean, 22.7 px max at hit frames in the test fight). This is the interim answer to the block "FLAGGED FOR PHASE 3" in `docs/rigging_rewrite.md` 3.6; the user's decision there is still open.

## 9. Tests (all headless)

Run with `Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --path . res://tests/<name>.tscn`. Every test prints `PASS <name> checks=<n>` or `FAIL ...` and exits non-zero on failure. Results of the 2026-12-07 run are in `docs/rig2_in_game_testing.md` section 0.4.

| Test | Proves |
|---|---|
| `python -m tools.rigkit.clips check` | schema, marks, policy and loop invariants; `clips.json` matches `src/` |
| `python -m tools.rigkit.pose_check` | the posed gate over 52 races (`rig2_skinning.md` section 10) |
| `tests/rig2_parity_test` | static mode: `RigFit` against `core.py`, every pack builds |
| `tests/rig2_pose_test` | `RigPose` against the Python fixture (`python -m tools.rigkit.pose export-fixture`); bind is identity; IK |
| `tests/rig2_skin_test` | `RigSkin` against the Python fixture |
| `tests/rig2_posed_test` | animated mode: node set, bindings, z and tree order, bones, skinned arrays against the fixture, `cpu` mode vertices, wear and remove mid-pose |
| `tests/rig2_animator_test` | the animator's layers and phase lock; the flat sample and pose paths against the dictionary path; `setup()` forgetting the last rig; the bridge on a fake host (weapon picture, stand-by, corpse, `attack_clip`, holder z 18 against the fist's z); the game's mode (6.3): death and equipment out of view, a hidden character shown, the pose rates standing / turning / walking / blending / attacking / zoomed out, a weapon swapped in while standing |
| `tests/rig2_ab_fight_test` | one scripted fight (six fighters: three in melee among 566 pegs, an archer, one who walks the whole fight and swings in mid-stride, one who fires a pistol at the walker with the arm aimed by IK) run flag off, on, off, twice over: with the global RNG re-seeded every frame, and with it seeded once per fight and every frame paced by a 17 ms sleep. The gameplay log must be identical in each trio. Then the wiring on one character |
| `tests/rig2_flag_off_test` | with the flag off a real character is built, armed, swings, is rebuilt, puts on a helm and dies with none of the scripts under `Characters/rig2` loaded and no bridge node; the control half turns the switch on and finds them all loaded |
| `tests/rig2_weapon_tip_test` | where the weapon is drawn at the hit frame against `MeleeReach`, per race and weapon; carries the orc rows as `KNOWN_GAPS` |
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

So the all-attacking case goes over 2 ms under CPU load. Renderer cost is not in these numbers.

## 10. Looking at motion

**Offline, no windows.** `python -m tools.rigkit.anim_sheet` uses `pose.py` and `skin.py`, the same arithmetic as the engine, and writes to `tools/rigkit/out/anim/`:

- `--race orc --clip walk [--outfit a,b] [--frames N] [--gif]`: a strip with the contact frame outlined, and a GIF at game scale times 3.
- `--overview CLIP T`: all races at one pose.
- `--skin-look [RACE ..]`, `--skin-joints [RACE ..]`, `--skin-gifs [RACE ..]`: dressed review sheets, joint close-ups, dressed GIFs.
- `--selftest`: the all-zero sample equals `render.compose`.

**Engine capture (done).** `tests/rig2_capture.tscn` draws into a `SubViewport` and saves PNGs from a 64 px, borderless, unfocusable, off-screen, muted window. Only the lead runs it windowed. Pictures: `tools/rigkit/out/anim/engine/`.

- **Rig sheets** (`rig_<race>_<outfit>.png`, 15 files: human, orc, dwarf_male, half_elf_female, mephistkin_female in shirt, robes and breastplate; rest, two walk frames, swing wind-up / hit / end, thrust hit; `bones` on the top row, `cpu` on the bottom). GPU bone skinning draws correctly and equals `cpu` mode: over the three weapon-free columns of all 15 sheets, 1 pixel of 2.8 million differs by more than 8 of 255 between the two rows.
- **Game mode** (`game_0.png`, `game_1.png`): the real opening scene with the flag on. 10 characters, 7 on the new rig; 3 fell back for items with no pack (`full_face_helmet`; `purple_hood` + `venonan_vestments`; `fancy_metal_helmet`).
- The captures predate two later changes, so two things have not been seen in a renderer: the weapon as the moved sprite (section 8), and mephistkin_female's hair wings under her arms (`HairLow`).

## 11. What is not done

- **Bows have no clip.** An archer on the new rig stands in idle while shooting. The arrow leaves from the hidden old rig's bow tip.
- **Two-handed weapons** are held in one hand. The second hand is not brought to `grip2`.
- **Only 21 item packs exist**, so many characters fall back to the old rig (`strict_items`).
- **M2 clips**: `bow_draw`, `cast`, `hit` flinch, `death`, `thrust_left`. Drafts of some are parked in `Rigs/clips/src/`.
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
3. **Death clip** (M2): delaying the death marker by the clip's length needs one more host edit.
