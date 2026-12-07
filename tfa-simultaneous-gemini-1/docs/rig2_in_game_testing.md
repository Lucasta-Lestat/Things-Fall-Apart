# Testing the new rig in the engine

Written 2026-12-05. Companion to `docs/rigging_rewrite.md`.

**Short version (updated 2026-12-06).** The new rig (`Characters/rig2`, `Rigs/`) can now be switched on in the real game behind an opt-in flag. It is off by default and the game is unchanged with it off. With it on, every character whose race has a pack and whose worn items all have packs is drawn by the new rig, idling, walking, swinging and thrusting; everyone else keeps the old rig. Fights resolve identically either way (measured, section 0.4). **Nobody has seen it on screen yet**: all checks so far are headless, and headless Godot does not render. Section 0.5 has the one command that takes engine pictures.

Sections 2 and 3 below were written before the animation work and the flag existed. They are kept for the reasoning; where they say "missing" or "cannot", section 0 is the current state.

## 0. In the game, behind the flag

### 0.1 Turning it on

Either of these. Nothing is saved, so switching never touches a save file.

- **Command line**, for one run: add `-- --rig2` after everything else.
  `Godot_v4.6-stable_win64_console.exe --path . -- --rig2`
  (`--rig2=1` and `--rig2=0` also work; `-- --no-rig2` beats every other switch.)
- **`override.cfg`**, for every run from this folder: create `override.cfg` next to `project.godot` with

  ```
  [rig2]
  enabled=true
  ```

  The file is git-excluded (`.git/info/exclude`). `project.godot` is not edited. Delete the file, or pass `-- --no-rig2`, to go back.

For runs started from the editor, use `override.cfg`.

Two more switches exist for tests only: `Rig2Bridge.force_enabled = true`, and `Rig2Bridge.strict_items` (default `true`; see 0.3).

### 0.2 How it is wired

`Characters/ProceduralCharacter.gd` has 84 added lines, all behind the flag (`_rig2` stays `null` with it off):

1. **Build.** After the old rig is built as always, `_rig2_attach()` asks `Rig2Bridge.create(self)` for a bridge. A race with no pack gets none and nothing changes for that character.
2. **Every frame.** `_rig2_tick()` decides which rig is on screen. When the new rig can draw everything the character wears, the old rig is **hidden, not freed** (its clips are stopped), the bridge is shown, and the weapon holders follow the new rig's hands (`grip_anchor`), with holder z 18 so the fist closes over the weapon. Otherwise the old rig is shown exactly as before. The bridge reads movement, the attack phase, equipment and death from the character by itself.
3. **Death and rebuild.** `_hide_living_visuals` hides the bridge with the old rig; `rebuild_visuals` drops it and builds a new one.

The old rig still receives every call it always did (`set_moving`, `play_action`, wearables, arm IK), so switching back at run time is only a visibility change. Gameplay nodes, hit areas, held-item logic and signals are untouched.

### 0.3 What works, what does not

Works (headless-verified; see 0.4):

- Idle, walk, `swing_right`, `swing_left`, `thrust`, phase-locked to the game's attack timing, with the hit mark on the game's hit frame.
- Worn head, torso, back, legs and feet items that have a pack (21 packs; section 1 lists them).
- The game's own weapon picture and hit area (`WeaponShape`) riding the new hand. The rig draws no weapons itself in the game.
- Death (both rigs hidden, death marker drawn as before), equipment changes, rebuilding the visuals, the flag changing between rebuilds.
- Falling back per character and switching back when the offending item comes off.

Wired but not covered by any test: cast and firearm aiming (arm IK is forwarded to the new rig each frame), and revive.

Does not work, or is different:

- **Any worn item without a pack sends that character back to the old rig** (`strict_items`). In the real opening scene, headless, two runs: 10 characters, 8 and 7 on the new rig, the rest fell back (the protagonist for `full_face_helmet`, Jacana for `purple_hood` and `venonan_vestments`, and whichever townsfolk rolled an item with no pack). Setting `Rig2Bridge.strict_items = false` draws them on the new rig with that item invisible instead.
- **Bows.** There is no `bow_draw` clip; an archer on the new rig stands in its idle pose while shooting.
- **No death or hit-flinch clip** (planned as M2). No gloves or gauntlets (the game has no hands slot).
- **Two-handed weapons** are held in one hand.
- **The weapon follows a different hand**, so anything that reads the weapon's position moves by some pixels: the blade's hit area against doors, crates and structures, and the muzzle point projectiles start from. Character melee does not read it (0.4).
- **The orc's drawn weapon reaches past its melee reach** (section 0.4, weapon tip). Race body size and the new orc painting disagree.
- While a character is hidden (not visible in the tree) its arms are not posed, so its weapon keeps the last pose until it is seen again.
- Cost: the hidden old rig still exists in memory for every character. Its animation is stopped.
- Idle breathing keeps running during the tactical pause (the old rig's clips do the same).

### 0.4 What was measured (2026-12-06, all headless)

| Check | Result |
|---|---|
| `tests/rig2_ab_fight_test` | One seeded fight (human longsword, orc spear, dwarf dagger; 6 rounds, 17 attacks, 15 hits, one death) run flag off, on, off. The gameplay log (attack start / hit frame / finish with frame numbers, every hit with contact point, limb, damage and health, hit-area arm and disarm frames, positions and facing to 0.01) is **identical** in all three runs: 178 lines. The same test then checks the wiring on one character: holder on the new hand's anchor (under 0.5 px) at z 18, fallback to the old rig on `full_face_helmet` and back when it comes off, one bridge after two rebuilds, flag off then on between rebuilds, death hiding both rigs. `PASS checks=73` |
| same test, rig-dependent part | Weapon tip at the hit frame, old rig against new: mean 13.95 px apart, max 19.88 px. The blade-clash sample (`Game.check_weapon_weapon_collision`, which nothing calls today) fires on 0 frames with the old rig and 42 with the new. Reported, not asserted. |
| `melee_geometry_check`, `melee_arc_check`, `melee_reach_check`, `melee_bands_check`, `melee_repeat_check` | Output lines identical before the edit, after it with the flag off, and with `-- --rig2`. |
| `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check` | Pass with the flag off (they assert old-rig node names; not run with it on). |
| `tests/rig2_weapon_tip_test` | Drawn tip at the hit frame against `MeleeReach` (below). **FAIL**: 3 orc rows over tolerance. |
| `tests/rig2_capture -- --game --dry` | The real game scene boots headless with the flag on, runs 3 s, no script error. |

Weapon tip at the hit frame, flag on, world px. `dr` = distance of the drawn tip from the character's centre minus `MeleeReach.reach_px`; bearing = angle off the facing. Tolerance: `|dr| <= 12` and the bearing inside the weapon's half arc. Nothing in gameplay was tuned to these numbers.

| Race | Weapon | Clip | Reach | Tip r | dr | Bearing | Old rig dr | Verdict |
|---|---|---|---|---|---|---|---|---|
| human | longsword | swing_right | 85.5 | 86.6 | +1.1 | -6.2 | -5.2 | ok |
| human | spear | thrust | 119.3 | 117.1 | -2.2 | -8.4 | +1.8 | ok |
| human | dagger | thrust | 64.3 | 72.6 | +8.4 | -11.0 | +8.5 | ok |
| dwarf_male | longsword | swing_right | 59.8 | 63.3 | +3.5 | -12.9 | -7.1 | ok |
| dwarf_male | spear | thrust | 83.5 | 85.3 | +1.8 | -14.5 | +1.0 | ok |
| dwarf_male | dagger | thrust | 45.0 | 56.3 | +11.3 | -20.5 | +6.4 | ok |
| orc | longsword | swing_right | 85.5 | 104.6 | +19.1 | -12.3 | -9.4 | **over** |
| orc | spear | thrust | 119.3 | 134.8 | +15.6 | -12.6 | +1.7 | **over** |
| orc | dagger | thrust | 64.3 | 92.9 | +28.7 | -16.8 | +9.9 | **over** |

The orc has the same melee reach as a human (same `body_size_mod`) but the new orc painting has longer arms, so its weapon is drawn 16 to 29 px past where it can hit. That needs a decision (clip, hold, pack scale or the race's size), not a quiet fix.

Run any of them with
`Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --path . res://tests/<name>.tscn`.
The two new tests need steady frame timing and re-run themselves with `--fixed-fps 60`.

### 0.5 Engine pictures (not run yet: needs a real renderer)

`tests/rig2_capture.tscn` draws into a SubViewport and saves PNGs. Its window is 64x64, borderless, unfocusable and parked off-screen, audio is muted, and it quits by itself (hard timeout 90 s). It has only been dry-run headless.

- **Rig sheets** (15 PNGs: human, orc, dwarf_male, half_elf_female, mephistkin_female in shirt, robes and breastplate; rest, two walk frames, swing windup / hit / end, thrust hit; `bones` skinning on the top row and `cpu` on the bottom), into `tools/rigkit/out/anim/engine/`:

  `Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn`
- **The real game with the flag on**, 3 seconds, two frames (`game_0.png`, `game_1.png`) plus a printed count of who drew the new rig:

  `Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn -- --game`

  The frames come from a second viewport that shares the game's 2D world with its own camera, so the game's UI layers are not in them, and whether fog and lights look the same through that viewport is unknown until it is run.
- `-- --out=<folder>` changes the folder; `-- --dry` (with `--headless`) walks the same code and saves nothing.

## 1. The showcase (available now)

Open `tests/rig2_showcase.tscn` in the Godot editor and press **F6** (Run Current Scene).

It builds real `RigCharacter` nodes, the same class the game will use, scaled by each pack's `world_scale()` so one screen pixel at zoom 1.00 is one game pixel. The ground is a flat tone with a 64 px tile grid for scale. It touches no gameplay code and reads everything from disk, so a new race pack, variant or item pack appears with no edit to the scene.

| Key | Button | Does |
|---|---|---|
| Left / Right | `< Race`, `Race >` | previous / next race (52) |
| Up / Down, V | `Variant` | variant: `default` (the repaint), `legacy` (the old painting), any others the race has |
| O | `Outfit` | whole outfits: bare, peasant, noble, traveller, mage, soldier, knight, gilded |
| 0 | `Strip` | back to bare |
| 1 | `Torso` | each torso item, plus mail under plate |
| 2 | `Helm` | each helm and hood, great helm included |
| 3, 4 | `Boots`, `Gloves` | each pair |
| 5 | `Back` | cape, pack |
| 6 | `Weapon` | longsword, dagger, spear, drawn at the race's `body_size_mod` |
| 7, 8 | | legs and off-hand items (no packs exist yet, so these do nothing today) |
| C or Tab | `Cast / single` | all 52 races at once in a grid, zoomed to fit |
| R | `Facing` | turn south, west, north, east |
| M | `Markers` | pink dot = where the rig holds the item; cyan dot and line = the game's grip point and blade length from Items.json; yellow ring = melee reach |
| G | `Ground` | ground tone (grey-green, stone, dark, light) |
| Wheel, + / - | | zoom |
| Z | `Zoom 1:1` | zoom 1.00, game scale |
| F | `Fit` | re-centre |
| W A S D, right-drag | | pan |
| H | | hide the key list |

Hold **Shift** with a key or button to step backwards. The top bar shows the race, variant, what is worn, facing, zoom and any item the race could not wear, with the reason.

Each character is labelled with its pack, how wide its painting is in game pixels and tiles, and the factor its weapons are drawn at.

### What the showcase proves

- The repainted art, on screen, in Godot's own renderer and texture filtering, at the size the game will draw it.
- That every item fits every race in the engine (the fit runs at equip time; nothing is pre-baked).
- Layering: head over collars and capes, fist over the weapon, glove over the fist, trunk over boots, enclosing helms hiding the head.
- Weapon size against body size per race (the big-fisted and small-handed races from `rigging_rewrite.md` 3.6).
- With markers on: how far the drawn weapon sits from where gameplay thinks it is (section 4).
- Default against legacy, by pressing V.

### What it does not prove

- **Nothing moves.** No walk, idle, swing, cast or death. The T-pose is the only pose that exists.
- **Not the game's lighting or surroundings.** No map, no 2D lights, no fog of war, no roof slices, no weather, no other characters' z-order around doors and canopies.
- **Not the game's facing rule.** `R` turns the whole figure by quarter turns, which is what the game does with the old rig, but in play facing is continuous and combined with animation.
- **Not gameplay.** No hit tests, no AI, no equipment screen. Outfits here are picked by pack id, not through the inventory.
- **Only 21 item packs exist.** Most Items.json wearables and all weapons except longsword, dagger and spear have no new-rig pack yet.
- The scene still loads the game's autoloads (they log to the console and start the tutorial quest in memory). That is harmless but it is not a clean room.

### How it was checked

Headless only: `godot --headless --audio-driver Dummy --path . res://tests/rig2_showcase.tscn -- --smoke` builds every race and variant in every outfit, every item alone, and the whole cast in every outfit, variant and facing with markers on, then exits. Result on 2026-12-05, after the fourth race pass promoted the last five races (every race now has just `default` and `legacy`, plus `orc/ashen`): 52 races, 3 variant names, 2,088 characters built, 0 failed, 0 items refused, no script errors or warnings from the scene. **Headless Godot does not render, so nobody has seen this scene on screen yet.** Layout problems (a label overlapping a spear, the button bar wrapping) are possible and would be quick to fix.

## 2. Why the new rig cannot simply be switched on

`ProceduralCharacter.gd` (10,630 lines) is the only game file that talks to a rig, and it expects these things from it (`rigging_rewrite.md` 2.3 has line numbers):

| Responsibility | Old rig | New rig today |
|---|---|---|
| Build and scale | instantiates `RigCharacters/<race>/CharacterMesh.tscn`, scales by `rig_scale`, centres by meta `center` | `setup(race, variant)`, scale by `world_scale()`, origin already at the torso. **Ready** |
| Facing | one `rotation = PI` on the rig; the body node carries live facing | same trick works. **Ready** |
| Worn items | `set_garment`, `set_equipment` toggle baked meshes; alias table for ids | `wear(id)`, `remove(id)`, `RigLibrary.item_for_game_id`. **Ready**, for the 21 packs that exist |
| Weapon in hand | a `WeaponShape` (the art and the blade `Area2D`) rides a `grip_r` / `grip_l` node on the hand bone, pushed outward by `_held_item_clearance` | `grip(side)`, `held_frame(item, side)` give position, angle, scale and `hold_offset`. **Ready as data**; nothing follows a moving hand because no hand moves |
| Walk and idle | `set_moving(bool)` plays baked clips | **Missing** (phase 2) |
| Attacks | `play_action("swing_right" / "swing_left" / "thrust" / "bow_draw", duration)` | **Missing** (phase 2) |
| Aiming and casting | `set_arm_ik(side, world_pos)`, `clear_arm_ik()` | **Missing** (phase 2) |
| Pause | clips freeze on `get_tree().paused` | **Missing** (phase 2) |
| Corpse | `rig.visible = false`, a death marker is drawn instead | works as is |

One fact makes an early switch much safer than it sounds: **melee against characters is not decided by the weapon's hitbox.** `Global/MeleeReach.gd` resolves it from the attacker's centre, facing, `total_length x grip_position` and `body_size_mod`. So a character whose arm never swings still hits and is hit correctly. The blade `Area2D` only matters for whatever else listens to it, and for the picture matching the result.

## 3. Minimum work for an opt-in in-game switch, in order

Each stage leaves the game playable and the old rig the default. Sizes are relative to this round's work (the showcase plus this document is "small").

### Stage 1: T-pose in the real game (small to medium, low risk)

Characters slide around the real maps in a T-pose, turning to face, wearing the right gear, holding weapons in closed fists, vanishing into the death marker when killed. Fights resolve normally. Enough to judge the art under real lighting, at real crowd density, next to old-rig characters.

1. **A flag.** A project setting `rig2/enabled` (default off) or a `--rig2` command-line argument. Nothing is saved, so flipping it never touches a save.
2. **A bridge node**, new file `Characters/rig2/rig2_bridge.gd` (about 200 lines). It owns one `RigCharacter` and answers the old rig's calls, so `ProceduralCharacter`'s existing duck-typed code keeps working:
   - `garments()`, `equipment(slot)`, `set_garment`, `set_equipment` mapped to `wear` / `remove` through `RigLibrary.item_for_game_id`.
   - `set_moving`, `actions()` (empty), `play_action`, `set_arm_ik`, `clear_arm_ik` as no-ops for now.
   - Two plain `Node2D` grip anchors placed from `held_frame()`: at the hold point plus `hold_offset` along the blade, at the hold angle. This is the hitbox fix from section 4, done in one place.
   - `set_hand_pose(side, "grip")` whenever that hand holds a weapon.
3. **`ProceduralCharacter.gd`**, about 60 lines in three places:
   - `_setup_body_part_sprites` (line 4156): when the flag is on and a pack exists, call a new `_setup_rig2()` instead of `_setup_character_rig()`. The pack id needs no new data: the folder names under `Rigs/races` are identical to those under `RigCharacters` (checked, all 52), so it is the folder name inside the race's `rig_scene` path.
   - `_setup_rig2()`: add the bridge, scale by `world_scale()`, `rotation = RIG_FACING_OFFSET`, set `_rig_grip_r` / `_rig_grip_l` to the bridge's anchors, `_rig_finger_reach = 0` (the new hold replaces the outward push), `set_held_scale(body_size_mod)`.
   - `_rig_sync_holders` (line 295): the weapon holder's z has to sit between the body and the fist (rig z + 15) instead of the fixed `RIG_HOLDER_Z_FRONT`, so the fist closes over the weapon. Tell the bridge which item is in each hand when it changes.
4. **Tests.** A headless check that spawns a few templates with the flag on (builds, right items worn, holders on the anchors, corpse hides the rig). The existing `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check` assert old-rig node names and keep running with the flag off.

Known gaps at this stage: no motion at all; items with no pack are worn but invisible (the showcase lists what exists); two-handed weapons are held in one hand; bows have no string or draw; the weapon is still the old `WeaponShape` sprite, so its tail is not tucked under the fist the way the rig's own held item is.

Risks: `ProceduralCharacter.gd` is huge and other sessions edit it; the three touch points are small but must be re-checked against whatever landed. Anything that reads the old rig's node tree directly (`RigProbe`, `RigSmoke`, any click or hover shape taken from rig bounds) has to be found and guarded. `RigCharacter` and `RigFit` are being edited in parallel; the bridge should use only their public calls, as the showcase does.

### Stage 1.5: fake motion (small, optional)

A walk bob and sway of the whole figure, and a short lunge of the whole figure on attack, done in the bridge with no skeleton. It does not look good, but it tells you whether a character is walking or striking while you test. Throwaway: stage 2 deletes it.

### Stage 2: real motion (large, the main risk)

This is phase 2 of the migration plan. The body is currently three flat polygons with no bones, so no limb can move until this exists. The smallest useful cut:

1. Build a `Skeleton2D` from the frames each pack already has (torso, head, upper arm, forearm, hand, foot, leg where present).
2. Skin the body polygon by the label map, and skin each worn item with the same blend weights the fit already computes across the shoulder and elbow. Parent fist, glove pieces and the grip anchors to the hand bones.
3. Drive bones from code by sampling clip data (the plan in `rigging_rewrite.md` section 5, which avoids the Godot nested-`Bone2D` track bug the old rig patches every frame in `_fix_bone_tracks`).
4. Retarget four of the old rig's twelve clips first: `idle`, `walk`, `swing_right`, `thrust`. Then `swing_left`, `bow_draw`, and the rest.
5. Two-bone arm IK for `set_arm_ik` (casts, firearms, thrown items) and for the second hand on two-handed weapons.
6. Pause gating, the facing-dependent weapon z flip, and arm foreshortening.

Risks: skinning quality at the shoulders on 52 different paintings (the old pipeline spent most of its effort here); clips authored for the old bone lengths looking wrong on the new 15-degree bodies, where only the feet show under the belly, so "walk" is mostly feet and arm swing; the Godot mixer bug if any part ends up on `AnimationPlayer` tracks after all; cost of re-skinning items at equip time in a crowd (the bind-pose fit is cheap; this has not been measured).

### Stage 3: finish the switch (medium)

Port the remaining item art into packs (19 part pieces, the Skaarsgaardian gear, every weapon the rig should draw itself), port the old-rig tests, flip the default, soak, then delete `RigCharacters/` (374 MB). Phases 3 to 5 of the migration plan.

### The choice

| | You get | Cost | Risk |
|---|---|---|---|
| Showcase only (now) | every race, outfit and weapon on screen at game size, static | done | none |
| Stage 1 next | the same art in real maps, lighting and crowds, playable, T-posed | small to medium | low: opt-in, three small edits to gameplay code |
| Stage 2 after that | characters that walk and swing | large | the real risk of the whole rewrite |

Stage 1 is worth doing before stage 2 only if you want to judge the art in real scenes before committing to the animation work. It is not wasted: the flag, the bridge and the grip anchors all carry over.

## 4. The hitbox issue (flagged)

Two separate things, both visible with markers on (M) and a weapon in hand (6):

1. **The rig's hold point is not Items.json `grip_position`.** The new rig holds a sword with the back of its guard against the fist, and a spear round the middle of its grip, which is up to 4 world px from the grip point gameplay uses (`hold.offset` in each held item pack: longsword 3.17 and dagger 3.72 behind it, spear 4.0 ahead of it). If the switch placed the `WeaponShape` at the hold point, the blade `Area2D` and the drawn blade would sit that far from where `MeleeReach` says the weapon reaches. Stage 1 adds the offset back when placing the anchor, so nothing about reach changes. The alternative, correcting `grip_position` in Items.json, changes melee reach and AI ranges and is your call.
2. **The new rig has no outward push.** The old rig slides short weapons out along the hand so the fist does not hide them (`_held_item_clearance`). The new rig closes a fist over the handle instead and does not need it, but that means short weapons sit a few px further in than they do today. Reach is unaffected (it is a formula, not a measurement of the picture).

Neither changes who gets hit. `MeleeReach` never reads the rig. What can change is how well the picture agrees with the result, by a few pixels.
