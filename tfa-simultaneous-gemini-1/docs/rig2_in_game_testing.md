# Testing the new rig in the engine

Written 2026-12-05. Companion to `docs/rigging_rewrite.md`.

**Short version (updated 2026-12-07).** The new rig (`Characters/rig2`, `Rigs/`) can be switched on in the real game behind an opt-in flag. It is off by default and the game is unchanged with it off. With it on, every character whose race has a pack and whose worn items all have packs is drawn by the new rig, idling, walking, swinging and thrusting; everyone else keeps the old rig. **With the flag on only the picture differs.** Gameplay reads the same weapon transform it reads with the flag off (hit areas against doors, crates and items, weapon tip, projectile origin and direction, melee, timing), and a test that can see all of those channels gets the same log off, on and off again (section 0.4). The price is that the old rig keeps posing while hidden (section 0.3, cost). The lead has captured engine pictures in a real renderer (section 0.5): GPU bone skinning draws correctly and equals `cpu` mode. The weapon as the moved sprite has not been seen in a renderer yet.

Sections 2 and 3 below were written on 2026-12-05, before the animation work and the flag existed. They are kept for the reasoning only; where they say "missing", "cannot" or describe a bridge that replaces the grips, section 0 is the current state. How the animation is built: `docs/design/rig2_animation.md` and `docs/design/rig2_skinning.md`.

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

### 0.2 How it is wired: gameplay weapon and drawn weapon are separate

**The rule.** With the flag on, nothing gameplay reads may move. So there are two weapon transforms:

- **The gameplay weapon** is the `WeaponShape` in its holder, as always. The holder still follows the OLD rig's grip node and the old outward push (`_held_item_clearance`), at the old z, exactly as with the flag off. The blade's `Area2D`, `get_weapon_tip_world_position()`, the projectile origin, the blade-clash sample and anything else that asks the weapon where it is get the flag-off answer. For that to be true the old rig must keep moving, so it is **hidden but keeps advancing its clips and its arm IK**; it still receives every call it always did (`set_moving`, `play_action`, wearables, `set_arm_ik`).
- **The drawn weapon** is the same weapon's own `Sprite2D` (`WeaponShape.sprite`: a child with no collision and no script). At the end of every frame, after the holders are placed, `Rig2Bridge.draw_weapons(host)` gives that sprite the transform it would have if its holder sat on the new rig's hand (`grip_anchor(side)`, turned 90 degrees, same scale, no push), and a z that puts it at 15: holder z 18 minus the weapon's 3, over the body and under the fist at 16, at every facing. `release_weapons()` puts the sprite back exactly as the `WeaponShape` laid it.

Why the sprite itself and not a copy: a copy would have to mirror texture swaps, modulate flashes, materials and visibility every frame, and would need its own teardown. Moving the one sprite needs none of that, and what gameplay could read from it is nothing (checked: nothing outside `weapon_shape.gd` reads the sprite's transform). The weapon's light and its F12 debug lines stay with the gameplay weapon, which is where the debug lines should be: they show the real hit area.

**This is the interim answer to the block "FLAGGED FOR PHASE 3: weapon hitbox placement" in `docs/rigging_rewrite.md` 3.6.** That block asks where the hit area goes when the new rig holds the weapon somewhere else. For as long as the flag is an opt-in picture switch the answer is: the hit area does not move at all, the picture does. The picture and the hit area therefore disagree by the distance between the two hands (measured below: 15.6 px mean, 23.2 px max at the hit frame in the test fight). That is acceptable for looking at the new rig; it is not the final answer. The user's decision in that block (Option A or B, and what to do with the push) is still open and is needed before the old rig can be deleted, because then nothing is left for the gameplay weapon to follow.

`Characters/ProceduralCharacter.gd`: every rig2 line is behind `_rig2 != null` or `_rig2_on`, which stay `null` / `false` with the flag off.

1. **Build.** After the old rig is built as always, `_rig2_attach()` asks `Rig2Bridge.create(self)` for a bridge and puts it on stand-by. A race with no pack gets none. The old rig's grips are never replaced or cleared.
2. **Every frame.** `_rig2_tick()` calls `Rig2Bridge.poll(self)` (death and an equipment signature: a corpse costs one `is_alive()` call) and decides which rig is on screen. Switching is a visibility change plus `set_active(on)`. A stand-by bridge (the character wears an item with no pack) and a corpse's bridge do not run `_process`, pose nothing and hold no sprite. Arm IK is forwarded to the new rig only where it has no clip of its own for the attack (`Rig2Bridge.attack_clip`); a cast always aims.
3. **End of frame.** `_rig_sync_holders()` places the holders on the old grips as always, then calls `_rig2.draw_weapons(self)`.
4. **Weapon swap, death, rebuild.** `_on_active_weapon_changed` and `_hide_living_visuals` call `release_weapons()` first, so a weapon going back to the inventory or onto a corpse has its own sprite transform. `rebuild_visuals` drops the bridge and builds a new one.

Because the old rig never stops, an equipment change in the middle of an attack that flips the picture to the old rig shows it already mid-swing, and a flip the other way shows the new rig at the attack's phase (it is phase-locked to the game's attack timer). Nothing is deferred or replayed.

A held item without a `sprite` field (nothing today among weapons; the rule is duck-typed) is left where gameplay puts it.

### 0.3 What works, what does not

Works (headless-verified; see 0.4):

- Idle, walk, `swing_right`, `swing_left`, `thrust`, phase-locked to the game's attack timing, with the hit mark on the game's hit frame.
- Worn head, torso, back, legs and feet items that have a pack (21 packs; section 1 lists them).
- The game's own weapon picture drawn on the new hand; the weapon's hit area, tip and projectile origin where they are with the flag off.
- Death (both rigs hidden, death marker drawn as before, the bridge stops), equipment changes including mid-attack, weapon swaps, rebuilding the visuals, the flag changing between rebuilds.
- Falling back per character and switching back when the offending item comes off.
- Arm IK for casts forwarded to the new rig; not forwarded for an attack the new rig has a clip for.

Wired but not covered by any test: firearm aiming (same IK path as a cast), and revive (the game has no revive path today; the bridge supports one and the unit test covers it).

Does not work, or is different:

- **Any worn item without a pack sends that character back to the old rig** (`strict_items`). In the real opening scene, 10 characters: the lead's windowed capture had 7 on the new rig and 3 on the old (`full_face_helmet`; `purple_hood` + `venonan_vestments`; `fancy_metal_helmet`); headless runs gave 8, 7 and 6 on the new rig. The protagonist (`full_face_helmet`) and Jacana (`purple_hood`, `venonan_vestments`) always fall back; the rest depends on what the townsfolk and guards rolled. Setting `Rig2Bridge.strict_items = false` draws them on the new rig with that item invisible instead.
- **Bows.** There is no `bow_draw` clip; an archer on the new rig stands in its idle pose while shooting. The arrow leaves from the gameplay bow tip (the hidden old rig's `bow_draw`), which is not where the drawn bow is.
- **The drawn weapon is not where the hit area is.** By design (0.2). Measured at the hit frames of the test fight: mean 15.6 px, max 23.2 px. A blade can be drawn through a crate without breaking it, or break one it is drawn beside. Character melee never used the hit area (it is `MeleeReach`: centre, facing, reach, arc).
- **No death or hit-flinch clip** (planned as M2). No gloves or gauntlets (the game has no hands slot).
- **Two-handed weapons** are held in one hand.
- **The orc's drawn weapon reaches past its melee reach** (section 0.6). A documented gap waiting for a decision; the tip test reports it and does not fail on it.
- While a character is hidden (not visible in the tree) its new-rig arms are not posed, so its drawn weapon keeps the last pose until it is seen again. Its gameplay weapon is unaffected.
- **Cost (re-measured 2026-12-07 after the cost pass).** Command: `Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --fixed-fps 60 --path . res://tests/rig2_bench.tscn` (part 2 of the bench: 60 real `ProceduralCharacter`s built by the character database, human / orc / dwarf, leather armour and a longsword, all in view, flag switched with `force_enabled` + `rebuild_visuals`; wall time is the median of 240 frames, best of 2; add `-- --game-only` to skip part 1). Headless, so nothing is drawn: these are script and node-update costs only.

  | Per 60 characters, per frame | Before | After |
  |---|---|---|
  | Flag off, standing (wall) | 4.55 to 5.10 ms | 4.0 to 4.3 ms (unchanged code; machine noise) |
  | Flag on, standing (wall) | 10.10 to 10.73 ms | 6.5 to 6.9 ms |
  | **Flag overhead, standing (wall)** | **+5.56 ms** | **+1.75, +2.21, +2.29, +2.90 ms in four runs** |
  | Flag overhead, all attacking (wall) | +6.07 ms | +4.8 to +5.4 ms |
  | Bridge script time, standing in view | 2.81 ms (tick 0.72 + sync without the pose 1.38 + draw_weapons 0.72) | 1.25 to 1.49 ms (poll 0.25 + sync and pose 0.7 to 0.8 + draw_weapons 0.3 to 0.37) |
  | Bridge script time, standing out of view | same as in view | 0.17 to 0.23 ms |
  | Bridge script time, all attacking | not split | 3.7 to 5.1 ms |
  | New rig on a `rebuild_visuals` of the same race | 9.4 ms (dropped and rebuilt) | 0.30 to 0.34 ms (bridge kept, `refit`) |
  | First build of a dressed character | 9.4 ms | 8.7 to 9.1 ms (not cut) |

  The standing target was under 2.5 ms per 60. Three of four runs are under it, one is over; other work on the machine moves the wall numbers by 0.5 to 0.7 ms either way, so read it as "about 2.2 ms, at the target, not clearly under it". The script-time rows are steadier. What changed: the bridge reads its host through cached capability flags instead of duck-typed lookups each frame; a standing character is posed every third frame (`IDLE_LOD`; the most any frame end moves between two poses is 0.19 world px on the orc) and its frames in between take a short path; characters outside the camera rectangle plus 256 px are not posed and their weapon picture is not moved (`Rig2Bridge.view_cull`, checked every fourth frame, posed again within 5 frames of coming back); zoomed out below 0.5 the pose rate halves again (`FAR_ZOOM`; not tested); a rebuild keeps the bridge. `auto_lod` is set by `ProceduralCharacter` only; a bridge made directly (tests, showcase) poses every frame as before.

  Not improved: **an attacking character still costs about 62 to 86 us of bridge script a frame** (full sample, forward kinematics and about 18 node transforms every frame), so a screen where everyone swings at once pays about +5 ms per 60. **The hidden old rig still poses** (about 2.9 ms per 60 in this bench, paid with the flag off too, since it is the same rig): hiding it saves nothing headless (5.38 against 5.41 ms shown), and stopping its `AnimationPlayer` breaks the identity test, so no safe saving was found; a cheaper source for the gameplay weapon (grip tracks baked per race and clip, read by time, with the arm IK redone in code) is still the way to remove it; it was not built because it has to reproduce the old rig's blending, IK and bone-track repair exactly, with the identity test as its judge. Of the first-build cost, about 4.5 ms is `RigCharacter.setup`, 1.9 wearing items and 1.2 the grip, all node building in `rig_character.gd`. A race nobody else in the scene has costs 20 to 24 ms the first time (texture loads); `RigLibrary.keep_textures` pins the last 64 textures so the next one costs about 8 ms.

  `rebuild_visuals` itself takes about 330 to 340 ms per character **with the flag off as well** (old rig; not part of this work, flagged for the lead).

  View culling is off by default headless (the headless root viewport is 64 x 64) and the bench switches it on with a 1900 x 1080 root. Anything that films characters through a second viewport or camera must set `Rig2Bridge.view_cull = false`, or characters outside the main camera stay frozen. Culling has not been seen in a real renderer. While a character is out of view its equipment signature is not polled; a change shows when it is seen again.

  **Flag off does not load rig2.** `ProceduralCharacter` no longer names any rig2 class: it reads the flag itself (`_rig2_enabled()`: the same command-line arguments, project setting and `Rig2Bridge.force_enabled`, which is mirrored into `Engine` meta `rig2_force_enabled`) and loads `rig2_bridge.gd` by path only when the flag is on. Proof run: with a syntax error appended to `rig_clips.gd`, a flag-off character built and ran with 0 of 8 rig2 scripts loaded; with `-- --rig2` the same broken file gave one warning and the character kept the old rig. The file was restored byte for byte.
- Idle breathing keeps running during the tactical pause (the old rig's clips do the same).

### 0.4 What was measured (all headless; re-run 2026-12-07 with the same results)

| Check | Result |
|---|---|
| `tests/rig2_ab_fight_test` | One seeded fight run flag off, on, off: human longsword, orc spear, dwarf dagger and a human archer, 6 rounds, standing in a grid of 566 pegs (STRUCTURES and ITEMS bodies, 12 px apart). The log holds attack start / hit frame / finish with frame numbers, every melee hit (contact point, limb, damage, health), hit-area arm and disarm frames, **every real `WeaponShape` to `process_object_hit` call** (peg, contact point, velocity), **each bow shot's spawn origin and direction**, the weapon tip at every hit frame and every 10th frame, the blade-clash sample, positions, facing and health. One fighter puts on `full_face_helmet` in the middle of an attack and takes it off in the middle of a later one, so with the flag on the picture flips rigs mid-swing twice. Result: **884 lines, identical in all three runs** (15 melee hits, 650 object hits on 156 pegs: 340 structure and 310 item, 6 shots, 23 tips, 0 clash frames). Then the wiring on one character (gameplay holder on the old grip plus push at the old z in five situations, the sprite on the new hand at z 15 under the fist, stand-by and corpse bridges not processing, IK forwarding, weapon swap, rebuilds, flag off and on, death). `PASS checks=144` |
| same test, mutation 1 | The gameplay holder pinned back onto the rig2 anchor (the previous wiring): **FAIL**, 10 failures; the on run has 350 object hits on 102 pegs instead of 650 on 156, 17 clash frames instead of 0, 881 of 884 lines differ. |
| same test, mutation 2 | The hidden old rig's processing switched off: **FAIL**, 4 failures; 43 object hits instead of 650. |
| same test, notes | Object hits of one frame are sorted before they are compared: the physics server reports the bodies one blade entered in the same step in no fixed order (flag off twice differs in that order and in nothing else). Each fighter is spawned once and thrown away before the three runs: the first character of a race ever spawned starts its idle clip on another frame than later ones (a load-time effect that exists with the flag off). The clash sample fires on no frame in this fight, so that channel is compared at 0 = 0 = 0; the tip rows cover the weapon transform it reads. |
| `tests/rig2_animator_test` | `PASS checks=614`. New: the flat sample and pose paths the game runs every frame (`RigPose.sample_flat`, `RigCharacter.pose_flat`, `fk_flat` + `pose_xforms`) against the dictionary path, every clip at 7 times on a dressed orc (worst sample slot 4.5e-8, worst posed frame 1.3e-4 px, 0 nodes differ); `RigAnimator.setup()` forgetting the last rig's step, serial and pack (fails without the fix); the weapon picture, stand-by, corpse and `attack_clip` on a fake host; holder z pinned to the literal 18 and checked against the fist's z. |
| `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check` | `=== PASS ===` with the flag off and with `-- --rig2`. |
| `melee_reach_check` | A report with no PASS line. Exit 0 and no script error both ways; the report is identical with and without `-- --rig2`. |
| `rig2_parity_test`, `rig2_pose_test`, `rig2_posed_test`, `rig2_skin_test` | 3437 checks 0 failures; `PASS checks=13137`; `PASS checks=2562`; `PASS checks=429`. |
| `rig2_bench` | `check: ok`, exit 0. Part 1 (rig alone), 60 characters: direct about 1.45 ms, through the animator about 1.25 ms, all attacking about 1.8 ms on a quiet machine; the all-attacking case goes over 2 ms under CPU load (`docs/design/rig2_animation.md` section 9). Part 2 (new: the real bridge in 60 real `ProceduralCharacter`s, flag off against on): numbers in 0.3 Cost. It also asserts the pose rates (standing 1 in 3, attacking every frame, out of view none, back within 5 frames) and that a standing character's weapon picture stays on the new rig's hand (0.000 px). `-- --no-game` runs part 1 only. |
| `rig2_showcase -- --smoke` | 52 races, 2088 characters built, 0 failed, 0 item refusals. |
| `rig2_capture -- --dry`, `-- --game --dry` | `PASS checks=601` (210 figures on 15 sheets); game mode PASS, 10 characters. |
| `tests/rig2_weapon_tip_test` | Drawn tip at the hit frame against `MeleeReach` (below). `PASS checks=63 known_gaps=3`: human and dwarf inside the tolerance, the three orc rows reported as a documented gap (0.6). |

Weapon tip at the hit frame, flag on, world px: where the weapon is DRAWN. `dr` = distance of the drawn tip from the character's centre minus `MeleeReach.reach_px`; bearing = angle off the facing. Tolerance: `|dr| <= 12` and the bearing inside the weapon's half arc. `arm` = the painting's own reach, centre to grip point in the rest pose; `rule` = what `MeleeReach` gives the hand, 48 x `body_size_mod`. Nothing in gameplay was tuned to these numbers.

| Race | Weapon | Clip | Reach | Tip r | dr | Bearing | Old rig dr | arm | rule | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|
| human | longsword | swing_right | 85.5 | 86.6 | +1.1 | -6.2 | -5.2 | 64.3 | 48.0 | ok |
| human | spear | thrust | 119.3 | 117.1 | -2.2 | -8.4 | +1.8 | 64.3 | 48.0 | ok |
| human | dagger | thrust | 64.3 | 72.6 | +8.4 | -11.0 | +8.5 | 64.3 | 48.0 | ok |
| dwarf_male | longsword | swing_right | 59.8 | 63.3 | +3.5 | -12.9 | -7.1 | 52.4 | 33.6 | ok |
| dwarf_male | spear | thrust | 83.5 | 85.3 | +1.8 | -14.5 | +1.0 | 52.4 | 33.6 | ok |
| dwarf_male | dagger | thrust | 45.0 | 56.3 | +11.3 | -20.5 | +6.4 | 52.4 | 33.6 | ok |
| orc | longsword | swing_right | 85.5 | 104.6 | +19.1 | -12.3 | -9.4 | 89.2 | 48.0 | **known gap** |
| orc | spear | thrust | 119.3 | 134.8 | +15.6 | -12.6 | +1.7 | 89.2 | 48.0 | **known gap** |
| orc | dagger | thrust | 64.3 | 92.9 | +28.7 | -16.8 | +9.9 | 89.2 | 48.0 | **known gap** |

Run any of them with
`Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --path . res://tests/<name>.tscn`.
The fight and tip tests need steady frame timing and re-run themselves with `--fixed-fps 60`.

### 0.5 Engine pictures (needs a real renderer; only the lead runs it windowed)

`tests/rig2_capture.tscn` draws into a SubViewport and saves PNGs. Its window is 64x64, borderless, unfocusable and parked off-screen, audio is muted, and it quits by itself (hard timeout 90 s). The lead's captures are in `tools/rigkit/out/anim/engine/` (`rig_*.png`, `game_0.png`, `game_1.png`).

What they show:

- **GPU bone skinning draws correctly and equals `cpu` mode.** Each rig sheet has `bones` on the top row and `cpu` on the bottom; over the three weapon-free columns of all 15 sheets, 1 pixel of 2.8 million differs by more than 8 of 255 between the rows.
- **Game mode:** 10 characters, 7 on the new rig, 3 fell back for items with no pack (`full_face_helmet`; `purple_hood` + `venonan_vestments`; `fancy_metal_helmet`).

What they do not show, because they were taken before two later changes:

- **The weapon as the moved sprite.** In the captures the weapon rides the holder. The picture should be the same (the sprite is put exactly where that holder was: the tip test's flag-on numbers did not change by 0.1 px), but that is a calculation, not a look. One new capture is needed.
- **mephistkin_female's hair wings under her arms** (`HairLow`, `docs/design/rig2_skinning.md` 4.4). In the captures they still lie over the swung arm.

- **Rig sheets** (15 PNGs: human, orc, dwarf_male, half_elf_female, mephistkin_female in shirt, robes and breastplate; rest, two walk frames, swing windup / hit / end, thrust hit; `bones` skinning on the top row and `cpu` on the bottom), into `tools/rigkit/out/anim/engine/`:

  `Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn`
- **The real game with the flag on**, 3 seconds, two frames (`game_0.png`, `game_1.png`) plus a printed count of who drew the new rig:

  `Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn -- --game`

  The frames come from a second viewport that shares the game's 2D world with its own camera, so the game's UI layers are not in them, and whether fog and lights look the same through that viewport is unknown until it is run.
- `-- --out=<folder>` changes the folder; `-- --dry` (with `--headless`) walks the same code and saves nothing.

### 0.6 The orc's weapon is drawn past its reach: cause and options

**Cause, with numbers.** Not a hold error and not a pack-scale error. The orc is simply drawn bigger than a human at the same `body_size_mod`.

| | human | orc | dwarf_male |
|---|---|---|---|
| `body_size_mod` (races.json) | 1.0 | 1.0 | 0.7 |
| `body_width` (races.json) | 48 | 62 | 48 |
| pack `world_scale` | 0.1400 | 0.1920 | 0.1165 |
| painting width at game scale, world px | 143.3 | 196.6 | 119.3 |
| the same for the old art (`legacy` pack) | 143.5 | 197.6 | 122.9 |
| centre to shoulder, world px | 17.1 | 27.6 | 19.0 |
| shoulder to grip point, rest pose | 47.2 | 61.6 | 33.4 |
| centre to grip point, rest pose (`arm`) | 64.3 | 89.2 | 52.4 |
| the same for the old art | 57.6 | 80.8 | 49.3 |
| hand reach `MeleeReach` allows (48 x size mod) | 48.0 | 48.0 | 33.6 |

The orc pack's scale was matched to the old orc art by span (197.6 against 196.6 px), so the new orc is the size the game has always drawn orcs: 1.37 times a human across, which is also what `body_width` 62 against 48 says. Its painted hand is 24.9 px further from its centre than a human's, while `MeleeReach` gives both the same 48 px. The held item packs and hold offsets are the same for every race. The new clips stretch the arm toward the target at the hit mark, and they were tuned on the human, so the human lands on its reach and the orc overshoots by most of that 24.9 px (15.6 to 28.7 px by weapon). The old rig did not show it because its clips keep the hand near the body: old orc dr is -9.4 / +1.7 / +9.9, the human's -5.2 / +1.8 / +8.5. The dwarf has the same effect in small (+7.4 px of hand beyond 0.7 x the human's) and stays inside the tolerance, with the dagger row at +11.3 of 12.

Gameplay reach was not changed. The options, for the user:

1. **Fit the clips per race (picture only).** At the hit mark, bring the hand to the point the rule implies (centre + 48 x `body_size_mod` along the clip's line) with the arm IK the rig already has, blended in around the mark, so a long-armed race bends its elbow more instead of reaching further. No gameplay change, fixes every race at once (it would also pull the dwarf dagger in). Cost: a new pose step and its Python twin, new fixtures, a look at 52 races for elbows that fold badly.
2. **Give the orc its size in gameplay.** Raise the orc's `body_size_mod` toward 1.3. Reach, weapon size, AI ranges and leg animation all change with it (a balance change), and orcs would out-reach humans, which matches the picture.
3. **Make the hand reach a race number.** A per-race arm reach in races.json replacing the constant 48 in `MeleeReach`. The same balance change as 2 without touching weapon size.
4. **Draw the orc smaller.** Lower the pack's `world_scale` until its hand reach is the human's (about 0.72 of today). Orcs stop being bigger than humans on screen, and the old rig would no longer match.
5. **Accept it.** The orc's blade is drawn 16 to 29 px past where it can hit. The test keeps reporting it.

Until one is chosen, `tests/rig2_weapon_tip_test` carries the three rows in `KNOWN_GAPS` with their recorded numbers: it passes while they stay within 4 px of the record, fails if they move, and fails if they come inside the tolerance (so the table cannot go stale).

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

- **Nothing moves.** The showcase is static: it shows the bind pose (the T-pose) only. Motion is in the game behind the flag (section 0), in the offline sheets (`python -m tools.rigkit.anim_sheet`) and in the engine captures (0.5).
- **Not the game's lighting or surroundings.** No map, no 2D lights, no fog of war, no roof slices, no weather, no other characters' z-order around doors and canopies.
- **Not the game's facing rule.** `R` turns the whole figure by quarter turns, which is what the game does with the old rig, but in play facing is continuous and combined with animation.
- **Not gameplay.** No hit tests, no AI, no equipment screen. Outfits here are picked by pack id, not through the inventory.
- **Only 21 item packs exist.** Most Items.json wearables and all weapons except longsword, dagger and spear have no new-rig pack yet.
- The scene still loads the game's autoloads (they log to the console and start the tutorial quest in memory). That is harmless but it is not a clean room.

### How it was checked

Headless only: `godot --headless --audio-driver Dummy --path . res://tests/rig2_showcase.tscn -- --smoke` builds every race and variant in every outfit, every item alone, and the whole cast in every outfit, variant and facing with markers on, then exits. Result on 2026-12-05, after the fourth race pass promoted the last five races (every race now has just `default` and `legacy`, plus `orc/ashen`): 52 races, 3 variant names, 2,088 characters built, 0 failed, 0 items refused, no script errors or warnings from the scene. **Headless Godot does not render, so nobody has seen this scene on screen yet.** Layout problems (a label overlapping a spear, the button bar wrapping) are possible and would be quick to fix.

## 2. Why the new rig cannot simply be switched on (2026-12-05; superseded by section 0)

`ProceduralCharacter.gd` (10,630 lines) is the only game file that talks to a rig, and it expects these things from it (`rigging_rewrite.md` 2.3 has line numbers):

| Responsibility | Old rig | New rig on 2026-12-05 |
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

## 3. Minimum work for an opt-in in-game switch, in order (2026-12-05; stages 1 and 2 are built, differently: section 0)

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

Interim answer, 2026-12-06: section 0.2. The hit area stays where the old rig puts it; only the weapon's picture is moved onto the new hand. What follows is the original statement of the problem, which is still the question for phase 3.

Two separate things, both visible in the showcase with markers on (M) and a weapon in hand (6):

1. **The rig's hold point is not Items.json `grip_position`.** The new rig holds a sword with the back of its guard against the fist, and a spear round the middle of its grip, which is up to 4 world px from the grip point gameplay uses (`hold.offset` in each held item pack: longsword 3.17 and dagger 3.72 behind it, spear 4.0 ahead of it). The bridge's grip anchor adds the offset back, so the drawn weapon's grip point is the gameplay grip point under the new hand. The alternative, correcting `grip_position` in Items.json, changes melee reach and AI ranges and is your call.
2. **The new rig has no outward push.** The old rig slides short weapons out along the hand so the fist does not hide them (`_held_item_clearance`). The new rig closes a fist over the handle instead and does not need it. The gameplay weapon keeps the push (it follows the old rig); the drawn weapon has none.

Neither changes who gets hit. `MeleeReach` never reads the rig, and with the flag on the hit area against objects does not read the new rig either.
