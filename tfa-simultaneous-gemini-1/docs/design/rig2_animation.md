# Rig2 animation: implementation design

Status: design, 2026-12-06. Nothing here is built yet. This is the contract every work package codes against; where a package finds the code disagrees with this page, it fixes the page in the same change.

Background: `docs/rigging_rewrite.md` (sections 2, 3, 5, 6) and `docs/rig2_in_game_testing.md`.

Abbreviations: PC = `Characters/ProceduralCharacter.gd`, AA = `Weapons/attack_animator.gd`, GEN = `C:\dev\Procedural Character from Scratch` (external, read-only, never edited).

## 1. Goal and approach

**Goal.** New-rig characters idle, walk, attack, draw bows, cast, flinch and die in the real game, behind an opt-in flag that defaults off and saves nothing. Gameplay results stay the same: character melee is decided by `Global/MeleeReach.gd`, never by the picture.

**Approach: code-driven cut-outs.** No `Skeleton2D`, no `Bone2D`, no `AnimationPlayer`.

- `RigCharacter` already draws flat sibling `Polygon2D`/`Sprite2D` nodes in pack space. Animation is one `Transform2D` per named frame, computed in code each tick and assigned to every node bound to that frame.
- The transform for a frame is "posed frame times inverse bind frame", so vertices never change and the bind pose is the identity.
- Arm foreshortening is part of that affine. There are no rotation/scale/skew tracks, so the old rig's nested-`Bone2D` track bug, `_fix_bone_tracks` and the 4-degree key densification have nothing to act on.
- Plain node transforms can be read back in a headless test. Skinned vertices cannot. That is the main reason this approach was chosen over a skinned skeleton.

**Grafted from the other two designs.**

- One clip file with marks, eases and `mirror_of`, in units of the race's half shoulder span.
- Python is the reference sampler; GDScript is held to it by a fixture test with a minimum check count (the `rig2_parity_test` mechanism).
- IK lives in the pose maths, so offline renders show it.
- A numeric posed gate (`pose_check.py`) runs over all races before anyone looks at pictures, with a per-race data key for joint-cap size.
- The flag needs no `project.godot` edit.
- Skinning is kept as a later upgrade for one layer at a time, only where the offline sheets show rigid parts look bad. The pose maths does not change if that happens.

## 2. Part model

Every `default` pack already has the frames needed: `torso`, `back`, `head`, `head_full`, `upperarm_s`, `forearm_s`, `hand_s`, `grip_s`, `palm_s`, `wrist_s`, `foot_s` (s = `l`/`r`; image left/right; `_r` is the main hand; the art faces south, +Y). No pack has leg frames. No new art and no new labels are needed.

### 2.1 Posed frames

The sampler produces a transform for these 15 names:

| Posed frame | Follows | Notes |
|---|---|---|
| `torso` | root offset, yaw, breath scale | root of everything |
| `head` | torso, plus its own turn and dip | pivot = `head` frame origin |
| `upperarm_s` | torso at the shoulder | pivot = `upperarm_s` origin; foreshortened |
| `forearm_s` | upper arm at the elbow | pivot = `forearm_s` origin; foreshortened |
| `hand_s` | forearm at the wrist | pivot = `hand_s` origin; never foreshortened |
| `foot_s` | root offset plus its own slide | translate only; no yaw |
| `shoulder_s`, `elbow_s` | the joint | joint patches, see 2.3 |

Any other frame resolves to a posed frame by walking the `bones` table in `Rigs/skeleton.json` upward until a posed name is found: `grip_s`/`palm_s` to `hand_s`, `wrist_s` to `forearm_s`. Two aliases are fixed in code: `back` to `torso`, `head_full` to `head`.

### 2.2 Drawables and what they bind to

| Node | Bound to | Source |
|---|---|---|
| `Body` | `torso` | exists; in animated mode the arm parts are cut out too |
| `TrunkOverFeet`, `OverGarment` | `torso` | exist |
| `Head` sprite, head items | `head` | exist |
| `Bare` | `torso` | exists; shown in animated mode in place of `HeadBox`, so the head can turn with no stale head underneath |
| `HeadBox` | hidden in animated mode | exists |
| `Arm_upper_s`, `Arm_fore_s` | `upperarm_s`, `forearm_s` | NEW cut-outs of `body.png` from new `parts` run masks |
| `Joint_shoulder_s`, `Joint_elbow_s` | `shoulder_s`, `elbow_s` | NEW joint patches (2.3) |
| `Hand_s`, fist, glove hand/back | `hand_s` | exist |
| glove cuff | `forearm_s` (via `wrist_s`) | exists |
| `Foot_s`, boots | `foot_s` | exist |
| cape, pack | `torso` (via `back`) | exist |
| skinned garment (torso, legs slots) | split, see 2.4 | exists as one mesh today |

### 2.3 Joints: cut-out plus patch

A rigid arm piece that is turned 60 degrees and squashed to 45 % of its length opens a wedge at the shoulder. The fix is a third small piece per joint.

- **Arm parts** (`upperarm_s`, `forearm_s` in `race.json` `parts`): the label's pixels, in the same run-mask format as `hand_s` and `foot_s`, made by the same nearest-label rule. One mask serves both as the draw mask for the arm piece and the cut mask for `Body`.
- **Joint patches** (`shoulder_s`, `elbow_s` in `parts`): a disc of `body.png` centred on the joint (the child frame's origin), radius `cap * child.ly`, clipped to the silhouette. It holds pixels from both sides of the seam.
- **Patch transform:** translated to the posed joint, rotated by the mean of the parent's and child's cumulative angle, never squashed. It draws under the two arm pieces and over the trunk, so it shows only where a gap would open.
- **Per-race tuning:** `race.json` top-level `anim` block: `{"version": 1, "labels_sha": "<sha1 of labels.png>", "cap": {"shoulder": 1.0, "elbow": 1.0}}`. `labels_sha` lets the check catch stale cut-outs after a relabel. `anim` joins `RigLibrary.DERIVED_KEYS`, so variants without their own `labels.png` inherit it with `parts`.

### 2.4 Skinned garments in animated mode

Fit happens once at `wear()`, in bind pose, as today. Then the fitted mesh is split into rigid pieces:

- `RigFit.skin_weights` already gives per-vertex weights over `RigFit.weight_names` (torso, upper arm and forearm per side).
- A cell goes to the frame with the largest mean weight over its four corners. A cell whose second-largest mean weight is above 0.25 also goes to that second frame (overlap, so seams do not open).
- One `Polygon2D` per non-empty frame, named `<item>__<frame>`, built through `_mesh_polygon`'s existing `keep` mask, bound to that frame.

There is no per-frame vertex work.

### 2.5 Static mode is untouched

`RigCharacter.set_animated(false)` (the default) builds exactly today's nodes. `tests/rig2_parity_test`, the showcase and `python -m tools.rigkit.check` keep passing unchanged. Everything in 2.2 to 2.4 and the z rules in section 7 apply only when `set_animated(true)` was called.

## 3. Pose maths

Pure functions, written twice and held in parity: `tools/rigkit/pose.py` (reference) and `Characters/rig2/rig_pose.gd` (`class_name RigPose`, static, no nodes, no autoloads).

**Space.** Pack pixels (the coordinates frames are stored in). Godot 2D convention: +Y down, positive rotation is clockwise on screen. `RigCharacter` converts to its own node space (it subtracts the torso origin).

**Sample.** What a clip yields at time t:

```
{
  "rot":  {channel: degrees},     # upperarm/forearm/hand _l/_r, head, torso (yaw)
  "elev": {channel: degrees},     # upperarm/forearm _l/_r; out-of-plane elevation
  "pos":  {channel: [x, y]},      # root, head, foot_l, foot_r; units of torso.lx
  "scale": {"torso": [sx, sy]}    # breath; default [1, 1]
}
```

Rotations are signed per channel exactly as the old source has them: the right arm's positive angle brings the hand toward the front; the left arm's values are already negative. Arm rotations are local (delta from the parent), measured from the T-pose bind.

**Forward kinematics.** With `R(a)` a rotation matrix, `J_x` the bind origin of frame x, `alpha_x` the angle of frame x's `ax`, `k_x = max(cos(elev_x), 0.15)`:

1. `root = pos.root * torso.lx`.
2. `Lt = R(rot.torso) * diag(scale.torso)`. Torso transform: `M_torso(p) = J_torso + root + Lt * (p - J_torso)`.
3. Per arm, cumulative angles `Th_u = rot.torso + rot.upperarm`, `Th_f = Th_u + rot.forearm`, `Th_h = Th_f + rot.hand`.
4. Linear parts: `L_u = R(Th_u) * A_u`, `L_f = R(Th_f) * A_f`, `L_h = R(Th_h)`, where `A_x = R(alpha_x) * diag(k_x, 1) * R(-alpha_x)`.
5. Posed joints: `P_u = M_torso(J_u)`, `P_f = P_u + L_u * (J_f - J_u)`, `P_h = P_f + L_f * (J_h - J_f)`.
6. Part transform: `M_x(p) = P_x + L_x * (p - J_x)`.
7. Joint patches: `M_shoulder(p) = P_u + R((rot.torso + Th_u) / 2) * (p - J_u)`; `M_elbow(p) = P_f + R((Th_u + Th_f) / 2) * (p - J_f)`.
8. Head: `M_head(p) = M_torso(J_head) + pos.head * torso.lx + R(rot.torso + rot.head) * (p - J_head)`.
9. Feet: `M_foot(p) = p + root + pos.foot * torso.lx`.

With every channel zero the result is the identity for every frame. This is the generator's `chain_srt` (GEN `tools/foreshorten.py:113-162`) without the decomposition into rotation, scale and skew.

**Blending.** Always in sample space (angles, elevations, offsets), never matrices: `RigPose.blend(a, b, w)`.

**IK.** `RigPose.ik_arm(frames, sample, side, target_pack, reach_k = 0.82)` returns the sample with that arm's three rotations replaced and its elevations set to 0. Analytic two-joint solve on the bind lengths `|J_f - J_u|` and `|J_h - J_f|` times `reach_k`, target clamped to the reachable ring, elbow bend sign `l = +1`, `r = -1` (as `CharacterRig.gd:220-277`). When IK is on, the arm is drawn at uniform scale `reach_k` instead of foreshortened: the solver sets an `"arm_scale": {side: reach_k}` entry that step 4 uses in place of `A_x`.

## 4. Clips

### 4.1 Files

```
Rigs/clips/src/_rig.json     rest pose, policies, units; hand-edited
Rigs/clips/src/<name>.json   one clip as authored (bind-relative); hand-edited
Rigs/clips/clips.json        BUILT: every clip resolved to absolute values; the only file the game reads
tools/rigkit/clips.py        import (once, from GEN), build, validate
```

`python -m tools.rigkit.clips import` reads GEN read-only (`tools/export_godot.py` `animations(None, ('l','r'))` and `godot/clips/*.json`) and writes `src/`. After that the repo never needs GEN. `build` applies the rest policy and mirrors, and writes `clips.json`. `check` validates the schema and the invariants in 4.4.

### 4.2 `_rig.json`

```json
{
  "version": 1,
  "pos_unit": "torso.lx",
  "import_span_px": 233.5,
  "rest": {"rot": {"upperarm": 60, "forearm": 35, "hand": 10},
           "elev": {"upperarm": 63, "forearm": 40, "hand": 0}},
  "policy": {"swing_right": "ends", "swing_left": "ends", "thrust": "ends",
             "bow_draw": "start", "idle": "absolute", "walk": "absolute"}
}
```

`rest` is given for the right arm; the left arm negates the rotations. Policies are the generator's (GEN `tools/export_godot.py:338-378`): `ends` replaces the first and last arm keys with the rest pose and ramps elevation rest, 0, rest; `start` replaces the first key only; `relative` adds the clip to the rest pose at constant rest elevation; `absolute` is used as written; a clip with no entry is bind-relative at full arm length. Old position tracks are divided by `import_span_px` (the generator's `ELF_SPAN` 467 / 2) on import.

The rest numbers were tuned for the old straight-down art. They are expected to change after the first offline sheets; changing them is an edit to this file and a rebuild.

### 4.3 `clips.json` (built)

```json
{
  "version": 1,
  "rest": {"rot": {"upperarm_r": 60, "upperarm_l": -60}, "elev": {"upperarm_r": 63, "upperarm_l": 63}},
  "clips": {
    "swing_right": {
      "length": 0.65, "loop": false, "hold_last": false,
      "marks": {"windup_end": 0.15, "hit": 0.32, "strike_end": 0.48},
      "rot":  {"upperarm_r": [[0, 60], [0.15, -42], [0.32, 90], [0.48, 60], [0.65, 60]]},
      "elev": {"upperarm_r": [[0, 63], [0.15, 0], [0.32, 0], [0.48, 0], [0.65, 63]]},
      "pos":  {"root": [[0, 0, 0], [0.15, 0, -0.03], [0.32, 0, 0.086], [0.48, 0, 0.034], [0.65, 0, 0]]},
      "scale": {}
    }
  }
}
```

(The example is abridged: `rest` lists all six arm channels, and the clip lists every channel it drives.)

- A key is `[t, value]` or `[t, value, "smooth"]` (smoothstep into this key; default linear). Position and scale keys are `[t, x, y]`.
- A channel missing from a clip takes the `rest` value (arms) or zero (everything else).
- In `src/`, a clip may be just `{"mirror_of": "swing_right"}`: swap `_l`/`_r`, negate every rotation, negate position x. `build` expands it.
- `marks` are clip seconds, required on every attack clip, `0 <= windup_end <= hit <= strike_end <= length`.

### 4.4 Clip set and what each should look like from 15 degrees overhead

| Clip | Milestone | Picture |
|---|---|---|
| `idle` (2.8 s loop) | M1 | Arms hang as short foreshortened stubs with forearms and hands just ahead of the flanks. Breath: a few degrees of arm elevation and 1 to 2 % torso scale. Head drifts 2 degrees. Feet still. |
| `walk` (0.8 s loop at reference speed) | M1 | Feet slide in anti-phase along the facing by about 0.12 of `torso.lx`, vanishing under `TrunkOverFeet`. Arms counter-swing 6 degrees with an elevation change. Torso yaws about 4 degrees against the leading foot, head counter-turns. Phase advances with distance travelled, not time. |
| `swing_right`, `swing_left` | M1 | Old curves: wind back to -42 degrees, sweep to +90 across the front at full length. Add about 10 degrees of torso yaw into the swing and the root lunge. `swing_left` is `mirror_of`. |
| `thrust` | M1 | Elbow back beside the ribs, then the arm straight along the facing with a lunge. |
| `thrust_left` | M2 | `mirror_of` thrust (the old rig played the right-arm clip for both hands). |
| `bow_draw` | M2 | Bow arm straight ahead, string hand to the shoulder, hold to the hit mark, release snap. |
| `cast` | M2 | New. Casting arm forward at full length (IK aim on top), small tremble while winding up, push and recoil on release. |
| `hit` | M2 | New, additive, 0.25 to 0.35 s, directionless (`health_changed` carries no attacker): head dip, shoulder jolt, small recoil. |
| `death` | M2 | 0.8 to 1.0 s: arms open to full length, head drops, torso turns about 25 degrees and shrinks, then the existing corpse marker. |

`check` invariants: every attack clip has marks; `hit` is the key where the attacking hand is furthest forward; first and last sample of an `ends` clip equal the rest pose; a loop's first and last keys match; `swing_right` reproduces 60 / -42 / 90 / 60 / 60 degrees on `upperarm_r`.

## 5. Sampler and animator

**`Characters/rig2/rig_clips.gd`** (`class_name RigClips`, static): loads and caches `res://Rigs/clips/clips.json`; `has(name)`, `names()`, `length(name)`, `marks(name)`, `sample(name, t) -> Dictionary` (section 3 sample), `rest() -> Dictionary`.

**`Characters/rig2/rig_animator.gd`** (`class_name RigAnimator`, a `Node` child of the bridge). Each `_process`:

1. **Base layer.** `idle` or `walk`, 0.12 s cross-blend in sample space. Walk phase advances by `distance_moved / stride_world`, where `stride_world` is one walk cycle's ground travel (a tunable, initially the cycle's foot travel in world px), so feet do not skate. Idle may be sampled at 20 Hz.
2. **Action layer.** A one-shot clip blended over the base (0.08 s in, 0.12 s out).
   - **Phase-locked when the host has an `attack_animator`:** clip time is read from `current_state` and `attack_progress` (0 to 1 within the phase):
     - `WINDUP` p maps to `[0, windup_end]`.
     - `STRIKE` p in `[0, 0.5]` maps to `[windup_end, hit]`; p in `[0.5, 1]` maps to `[hit, strike_end]`. The melee hit frame is the strike midpoint, so the contact pose lands on it for every damage type. Ranged clips set `hit == windup_end`.
     - `RECOVERY` p maps to `[strike_end, length]`.
     - State `IDLE` or `attack_finished` (including interrupts) blends the action out.
   - **Otherwise** (tests, clips with no attack): plain time, stretched to the `duration` passed to `play_action`.
3. **IK layer.** Per arm, a 0.12 s engage ramp, then `RigPose.ik_arm`. The world target is converted to pack space through the bridge's global transform, so it is independent of facing and scale.
4. **Additive layer** (M2): `hit`.
5. `RigPose.fk`, then `RigCharacter.apply_pose`, then the bridge updates the grip anchors.

**Pause.** Clocks and ramps advance only when `get_tree().paused` is false (the host is `PROCESS_MODE_ALWAYS`, and `PauseManager` sets `get_tree().paused` together with its own flag). Steps 3 and 5 still run while paused, so holders stay on the hands and IK still tracks. AA does not advance while paused, so phase-locked clips freeze with it by construction.

**Order.** The bridge is a child of the host, so it processes after the host's `_process` and before the host's deferred `_rig_sync_holders`. Holders therefore do not trail the hands.

**Throttling.** A hidden or off-screen character with no action and no IK skips steps 1 to 5.

## 6. Bridge

`Characters/rig2/rig2_bridge.gd`, `class_name Rig2Bridge`, a `Node2D` named `CharacterRig`, stored in the host's `character_rig`. It owns one `RigCharacter` (animated mode), one `RigAnimator` and two plain `Node2D` grip anchors.

### 6.1 Interface: old call to new behaviour

| Call from PC (duck-typed) | Old rig | Bridge |
|---|---|---|
| `set_moving(on)` | switches base clip idle/walk unless a one-shot is active | sets the base layer; the one-shot keeps playing over it |
| `actions() -> PackedStringArray` | all 12 clip names | attack clips that exist in `clips.json` (M1: `swing_right`, `swing_left`, `thrust`). A type with no clip falls to PC's IK path, as today |
| `play_action(name, duration)` | plays the clip stretched to `duration`; unknown name is a no-op | selects the action clip; phase-locked to AA when present, else stretched; unknown name is a no-op |
| `set_arm_ik(side, global_point_or_null)` | two-bone IK, 0.12 s ramp | same, through `RigPose.ik_arm`; `null` releases with a 0.12 s ramp out |
| `clear_arm_ik()` | drops both targets | same |
| `garments() -> Array` | names of baked garment layers | ids of worn skinned items, in the form `_rig_apply_wearables` passes back to `set_garment` |
| `set_garment(name, on)` | shows or hides a baked layer | `wear` / `remove` through `RigLibrary.item_for_game_id`; an item with no pack is ignored |
| `equipment(slot)`, `set_equipment(slot, id)` | swaps an `EQ_*` sprite | `wear` / `remove` for that slot; `""` clears the slot |
| grip nodes at a hard-coded bone path | `Rig/Skeleton2D/.../grip_s` | `grip_anchor(side) -> Node2D` (new) |
| `visible = false` on death | hides the rig | same (M1). M2 adds `begin_death()` |
| signal `action_finished` | emitted, no listener | emitted the same way |
| `face`, `weapons`, `equip`, `set_foreshorten`, `chain_reach` | unused by gameplay | not provided |

New methods: `static enabled() -> bool`, `static build(host: Node2D, pack_id: String) -> Rig2Bridge` (null if the pack is missing), `grip_anchor(side)`, `holder_z() -> int`, `rig() -> RigCharacter`.

**Self-wiring.** In `_ready` the bridge connects to the host's signals when they exist, so PC needs no extra calls: `weapon_changed` (closed fist on a hand that holds something), AA's `attack_finished` (blend out). M2 adds `health_changed`, `character_died`, `cast_started` / `cast_completed` / `cast_interrupted` / `cast_failed`.

**Hygiene.** `light_mask` stays 1 on every node; nothing is `top_level`; no `Area2D`; no TFA autoload is required by `rig_pose.gd`, `rig_clips.gd` or `rig_character.gd`.

### 6.2 Flag

`Rig2Bridge.enabled()` is true when any of these holds:

- `ProjectSettings.get_setting("rig2/enabled", false)` (set it in a git-excluded `override.cfg`; `project.godot` is not edited),
- `--rig2` is in `OS.get_cmdline_user_args()`,
- the static `Rig2Bridge.force_enabled` was set by a test.

Default off. Nothing about the rig is saved. A race with no pack, a creature template and a swarm visual fall back to the old rig.

### 6.3 PC touch points (one package, flag-guarded, about 40 lines)

Line numbers are today's and will drift; re-read the file first.

1. `_setup_body_part_sprites` (4153): before the existing `_setup_character_rig()` line, `if rig_scene_path != "" and Rig2Bridge.enabled() and _setup_rig2(): return`.
2. New `_setup_rig2() -> bool`: pack id = the folder name inside `rig_scene_path`; free the older visuals as `_setup_character_rig` does; `Rig2Bridge.build`; add as child; `scale` = `rig().world_scale()`; `rotation = RIG_FACING_OFFSET`; spawn facing as the old path; `_rig_grip_r/_l = grip_anchor("r"/"l")`; `_rig_finger_reach = 0.0`; `rig().set_held_scale(body_size_mod)`; hide procedural geometry; `use_sprite_overlays = true`; `_rig_apply_wearables()`; `set_moving(is_moving)`.
3. `_rig_sync_holders` (307-308): after `hz` is computed, `if character_rig != null and character_rig.has_method("holder_z"): hz = character_rig.holder_z()`.
4. M2 only: `_hide_living_visuals` / `_show_death_marker` for the death clip (section 9).

Flag off, none of these lines runs.

## 7. Z rules

The rig's z values are relative to the host and must stay inside today's range (-4 to 23): fog, canopy and roof layers are ordered against it. So animated mode adds no new z numbers.

| z | Static mode (today) | Animated mode |
|---|---|---|
| -4, -3 | back items | same |
| 0 | body, open hands, feet, head box | body, feet, `Bare` |
| 3 | legs items | same (torso piece) |
| 4 | feet items | same |
| 5 | trunk over feet | same |
| 6-9 | torso garments by layer | the garment's torso piece |
| 10 | over-garment anatomy | over-garment anatomy, then the arm group (below) |
| 11-12 | cape mantle, pack straps | same |
| 14, 15 | held tail, held item | same; the game's `WeaponShape` lands at 15 |
| 16 | fist | same |
| 17-19 | glove hand, back, cuff | same |
| 20 | head | same |
| 21 | held `over_z` | same |
| 23 | head items | same |

**The arm group at z 10.** Same-z siblings draw in tree order, so `RigCharacter` keeps these nodes in this order with `move_child` whenever one is added: `OverGarment`, `Joint_shoulder_s`, `Joint_elbow_s`, `Arm_upper_s`, `Arm_fore_s`, garment arm pieces by slot layer (upper before fore), `Hand_s`. Arms therefore cross over the chest and its garments, and stay under a cape's mantle.

**Held weapon.** `holder_z()` returns a constant **18**. PC sets the weapon to z -3 inside its holder (PC:6719), so the weapon draws at 15: over the body and the arm group, under the fist at 16. The old facing flip (21 front, -7 back; PC:228-239) exists because the old rest pose tucked the hands in front of the boots at z 19; the new rig's boots are at z 4, so the flip is not carried over.

## 8. Weapon holder and hit area

**Rule.** Items.json `grip_position` is not changed. The grip anchor is placed so the `WeaponShape`'s gameplay grip point lands where the new hand holds the item:

- Bind hold pose for a side: for a held item with a rig pack, `RigCharacter.held_frame(item, side)` (hold point, blade direction, `hold_offset`); for any other weapon, `RigFit.hold_centre` with the default `sword` hold angle and `hold_offset` 0.
- `anchor.position = X_hand * (hold_point + blade_dir * hold_offset_pack)`, `anchor.rotation = angle(X_hand's linear part * blade_dir)`, where `X_hand` is the posed hand transform in the bridge's space. The hand is never foreshortened, so the anchor is never sheared. +X is the blade direction, as PC expects.
- No outward push: `_rig_finger_reach = 0` makes `_held_item_clearance` return 0. The closed fist replaces it.
- Holder scale stays `body_size_mod`, set by PC as today.
- In M1 the rig does not draw held items itself, even where a pack exists. The game's `WeaponShape` is the only weapon picture, so the picture and the hit area cannot disagree.

**What can and cannot change.**

- Character melee: cannot change. `Game.resolve_melee_swing` and `MeleeReach` never read the rig.
- The blade `Area2D` against doors, crates and structures, and the ranged muzzle point (`get_weapon_tip_world_position`): these follow the animated hand, so they can move by a few px. They are measured, not assumed (section 10, A/B checks).

## 9. Death and hit (M2)

- `character_died` is emitted (PC:8550) before `_enter_corpse_state` (8558), so the bridge sees the signal first. `restore_dead_state` does not emit it, so loaded corpses stay instant.
- `_hide_living_visuals` hides the holders and `_show_death_marker` runs straight after, so a death clip needs the marker and the hide delayed by the clip's length. That is one more small host edit (touch point 4) and a user decision.
- The hit flinch is additive and directionless.

## 10. Tests (all headless)

Run with `C:\Users\Nolan\Downloads\Godot_v4.6-stable_win64.exe\Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --path . res://tests/<name>.tscn`, piped to a file and grepped; allow 90 s. Every test prints `PASS <name> checks=<n>` or `FAIL ...` and exits non-zero on failure. GDScript warnings are errors: typed declarations, never `:=` with a Variant right side.

| Test | Proves |
|---|---|
| `python -m tools.rigkit.clips check` | schema, marks, policy and loop invariants (4.4) |
| `python -m tools.rigkit.anim_parts --check` | every race has the new arm parts and joint patches on both sides, `labels_sha` current, only `parts` and `anim` differ from git |
| `python -m tools.rigkit.pose_check` | per race and key pose: gap pixels at shoulder and elbow, arm-over-head overlap, `Bare` plus `Head` covering the head box; bare and with a chain shirt and plate |
| `tests/rig2_pose_test` | GDScript against the Python fixture within 0.01 px (minimum check count guarded); bind is identity; joints stay attached; IK within 1 px; hand frame unsheared; strike reach at least 0.92 of the chain |
| `tests/rig2_parity_test` (existing) | static mode unchanged |
| `tests/rig2_posed_test` | animated mode: node set, binding of every node, z group order, identity pose leaves every node's transform at bind, a known pose moves `Arm_fore_r` to the expected place, garment pieces cover every kept cell |
| `tests/rig2_bridge_test` | fake host: surface present; base and action layers; contact pose at the hit frame for all five damage types; interrupt blends out; pause freezes clocks but not IK; wear/remove mapping; anchors unsheared; free and rebuild |
| `tests/rig2_bench` | 60 bridged characters: ms per frame of script time, printed |
| `tests/rig2_ingame_check` | flag on: real templates spawn with the bridge, wear their gear, holders sit on the anchors, corpse hides the rig, `rebuild_visuals` twice, creature and swarm fall back |
| `tests/rig2_fight_ab_check` | one seeded fight, flag off and on: identical damage and event log |
| `tests/rig2_holder_ab_check` | weapon tip in character space at the hit frame, old rig against new, per race and clip: table printed, fails above 6 world px |
| existing `melee_*`, `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check` | flag off: unchanged. `melee_*` also run flag on |

## 11. Looking at motion without windows

- `python -m tools.rigkit.anim_sheet --race orc --clip walk [--outfit ...]` writes to `tools/rigkit/out/anim/`: a strip of 8 to 12 frames with the contact frame outlined, and a GIF at game scale times 3. `--overview <clip> <t>` writes one sheet of all 52 races at one key pose (the shoulder check).
- It uses `pose.py`, the same arithmetic as the engine, and composes parts in the engine's z order with `render.warp_mesh`. The fixture test is what makes the picture trustworthy.
- First batch: orc, human, halfling, naga and one broad race, on idle, walk, swing_right, thrust. The rest pose and the walk are tuned on these before the engine work is judged.
- **Engine truth, once, at the end of M1:** one announced, batched, muted run in an off-screen 64 px no-focus window that draws a small fight into a `SubViewport` and saves PNG frames (`tests/rig2_capture`). It covers what offline cannot: lighting, fog and invisibility alpha through `rig_ramp.gdshader`, feet under the trunk, the weapon under the fist.

## 12. Milestones

**M1: idle, walk, swing and thrust visible in the real game behind the flag.**
Packages A to I in section 13. Done when the headless tests in section 10 pass, the offline sheets for the five first races have been sent, and the one engine capture has been taken and sent.

**M2: the rest of the motion.**
`swing_left` polish, `thrust_left`, `bow_draw` (which hand holds the bow has to be read from the game first), `cast` clip over the IK aim, two-handed off-hand IK to `grip_target`, `hit`, `death` (touch point 4), bow string, walk speed tuning per race.

**M3: polish.**
Seam-band vertex blending on garments, per-race cap tuning, native skinning for one layer if the sheets demand it, the rig drawing its own held packs with the tail tucked under the fist, cape sway, performance levers, porting the old-rig tests to the new node names, then `docs/rigging_rewrite.md` and `docs/rig2_in_game_testing.md` updated.

## 13. M1 work packages

| Id | Owns | Depends on |
|---|---|---|
| A clips | `Rigs/clips/**`, `tools/rigkit/clips.py` | none |
| B parts | `tools/rigkit/anim_parts.py`, `tools/rigkit/build_race.py`, `Rigs/races/**/race.json` | none |
| C pose maths | `tools/rigkit/pose.py`, `Characters/rig2/rig_pose.gd`, `Characters/rig2/rig_clips.gd`, `tests/rig2_pose_test.*`, `tests/fixtures/rig2_pose_fixture.json` | A |
| D offline review | `tools/rigkit/anim_sheet.py`, `tools/rigkit/pose_check.py`, `tools/rigkit/out/anim/**` | A, B, C |
| E poseable rig | `Characters/rig2/rig_character.gd`, `rig_fit.gd`, `rig_library.gd`, `tests/rig2_parity_test.gd`, `tests/rig2_posed_test.*` | B, C |
| F animator and bridge | `Characters/rig2/rig_animator.gd`, `rig2_bridge.gd`, `tests/rig2_bridge_test.*`, `tests/rig2_bench.*` | C, E |
| G host wiring | `Characters/ProceduralCharacter.gd` (three touch points), `tests/rig2_ingame_check.*` | F |
| H identity guards | `tests/rig2_fight_ab_check.*`, `tests/rig2_holder_ab_check.*` | G |
| I engine capture | `tests/rig2_capture.*` | G |

A and B start at once. F can be written against section 6 while E is in progress, but is only done when E has landed. Nobody outside G edits PC.

## 14. Risks

1. **Rigid shoulders may read as paper cut-outs.** At rest the upper arm is turned 60 degrees and squashed to about 45 %. The joint patch hides gaps, but painted shading across it will not line up, most visibly on broad races. Package D's gate and sheets judge this before the engine work depends on it; the fallback is skinning that layer (M3).
2. **Rigid sleeve pieces** will crease or double at shoulder and elbow on stiff items (plate, mail).
3. **The rest pose was tuned for other art.** On the 15-degree paintings hanging arms may hide behind the belly or cross the head. Expect to retune, possibly per body type.
4. **The arm chain is long** (orc about 69 world px per arm against `HAND_REACH_PX` 48). A fully extended swing can draw the weapon further out than `MeleeReach` says it reaches. Clips may need an extension cap.
5. **Not everything is picture-independent.** Blade hits on objects and the ranged muzzle point follow the hand. The A/B check gives a number, not a proof of zero.
6. **`Bare` plus the `Head` sprite must fully replace `HeadBox`.** Not yet verified for all 52 packs; package D's gate checks it.
7. **Inherited `modulate` alpha through `rig_ramp.gdshader`** (fists and gloves on invisible or fogged characters) is unverified until the capture.
8. **PC is edited by other sessions.** Three small touch points, one owner, done late; line numbers will have moved.
9. **`race.json` is rewritten for every race** by package B while art sessions may be editing packs. B adds keys only and proves it with a diff.
10. **The clip source is forked** from the external generator on import. Intended; old-rig and new-rig clips will drift.
11. **Two samplers** can drift apart. The fixture test with its minimum check count is the guard.
12. **Only 21 item packs exist.** Flag on, gear without a pack is worn but not drawn, so motion will be judged on partly dressed characters.
13. **Performance is an estimate** until `rig2_bench` runs: about 25 to 35 canvas items and as many transform writes per character, plus the `CanopyLayer` walk over more nodes.
14. **Old-rig tests assert old node names** and stay flag-off until M3.

## 15. Decisions for the user

Each has a default so work is not blocked.

1. **Hit area placement.** Default: keep Items.json `grip_position`; anchor at the hold point plus `hold_offset`; no outward push. The alternative (correcting `grip_position`) changes melee reach and AI ranges.
2. **One announced engine capture at the end of M1** (off-screen 64 px window, muted). Default: yes, once, announced first. Without it, the first look in the engine is you running the game with the flag.
3. **Vendor the clips into this repo** (`Rigs/clips/`), forking them from the external generator. Default: yes.
4. **Rigid cut-outs first, skinning only if the sheets look bad.** Default: yes.
5. **Constant weapon layer** (no front/back flip). Default: constant.
6. **Death clip (M2):** delay the death marker by about 0.9 s so the fall can play, at the cost of one more host edit. Default: delay; loaded corpses stay instant.
7. **Rewriting all `race.json` files** to add arm parts. Default: go ahead; keys are added, none changed.
