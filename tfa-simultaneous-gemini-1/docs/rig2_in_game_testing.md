# Testing the new rig in the engine

Written 2026-12-05. Companion to `docs/rigging_rewrite.md`.

**Short version.** The new rig (`Characters/rig2`, `Rigs/`) cannot be played yet. The game still draws every character with the old rig (`RigCharacters/CharacterRig.gd` through `Characters/ProceduralCharacter.gd`), and the new rig has no animation: it only exists in its bind pose, a T-pose facing south. What you can do today is look at it in the engine, at game size, in a standalone scene. Getting it walking around in the real game behind an opt-in flag is a separate piece of work, sized in section 3.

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
