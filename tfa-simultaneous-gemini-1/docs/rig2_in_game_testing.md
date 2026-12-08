# Testing the new rig in the engine

Written 2026-12-05. Companion to `docs/rigging_rewrite.md`.

**Short version (updated 2026-12-07).** The new rig (`Characters/rig2`, `Rigs/`) can be switched on in the real game behind an opt-in flag. It is off by default and the game is unchanged with it off. With it on, every character whose race has a pack and whose worn items all have packs is drawn by the new rig, idling, walking, swinging and thrusting; everyone else keeps the old rig. **With the flag on the weapon rides the new hand (Option A, 2026-12-07).** The weapon holders, and with them the hit areas, weapon tip and projectile origin, follow the new rig's hand at Items.json `grip_position` (section 0.2), so the drawn weapon is the gameplay weapon. Character melee (`MeleeReach`), damage, health and timing are identical with the flag off and on (asserted, section 0.4); what a blade strikes among doors, crates and items, and where a shot leaves from, differ and are reported. The hidden old rig is stopped while the new rig is the picture. The lead has captured engine pictures in a real renderer (section 0.5): GPU bone skinning draws correctly and equals `cpu` mode. The weapon as the moved sprite has not been seen in a renderer yet. State described: HEAD a6429a5e (animation wave 5) plus the bridge pass of 2026-12-07.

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

### 0.2 How it is wired: the gameplay weapon rides the new rig's hand (Option A, 2026-12-07)

**The rule (Option A, approved by the user; `docs/rigging_rewrite.md` 3.6).** With the flag on and the new rig on screen, the weapon HOLDERS ride the new rig's hands. The holder carries the `WeaponShape`, and with it the blade's `Area2D`, `get_weapon_tip_world_position()`, the projectile origin and the blade-clash sample, so **the drawn weapon is the gameplay weapon**: there is one weapon transform again.

- **Where.** At the end of every frame `ProceduralCharacter._rig_sync_holders()` asks `Rig2Bridge.place_holders(self)` first. For each hand that has a hold, the bridge puts the holder on its grip anchor: the pack's hold point under the posed hand, shifted along the blade by the pack's `hold_offset` (`item.json hold.offset x body_size_mod`), which is exactly Items.json `grip_position`; turned 90 degrees (the art points -Y, the grip's +X is the blade direction); at z 18 (`Rig2Bridge.HOLDER_Z`; the weapon sits at -3 inside it, so it draws at 15, over the body and under the fist at 16, at every facing). The holder's scale stays `body_size_mod` (`_update_holder_scale`; it equals `RigCharacter.held_frame().scale`). A hand the bridge did not place (no hold) follows the old rig as before. `grip_position`, `MeleeReach` and every reach and AI range are unchanged; character melee never read the hand and still does not.
- **The outward push is not applied** (`_held_item_clearance`, the decision asked for in 3.6). The new hand already places the item: the fist is drawn over the hilt, and the hold point puts `grip_position` under it, so pushing the holder out would put the hit area 5.6 to 8.9 px ahead of the drawn blade on daggers and pistols (the push the old rig would give, measured standing by `tests/rig2_hit_area_test`: human dagger 6.85, dwarf dagger / pistol 5.60, orc dagger / pistol 8.88, every longer weapon 0) unless the picture moved with it, and that would bring back the fingers over the blade that the push was invented for on the old rig. The push stays for the old rig (flag off, and flag on while the old rig is the picture).
- **The weapon's sprite is not moved any more.** `draw_weapons()` (the picture-only rule of the interim answer) is still there for a bridge with `drives_holders` off (tests, tools); in the game it only makes sure every sprite is as its `WeaponShape` lays it.
- **Gameplay must not depend on the camera.** While a character is attacking or an arm is aimed (`Rig2Bridge._busy`: the attack animator in windup, strike or recovery, or an arm IK target), its pose is gameplay, so the bridge poses it every frame whatever `auto_lod` would skip: out of view, hidden, zoomed out. Standing and walking characters keep the savings (their hit area is not armed). `RigAnimator._settle()` spends time held back by the pose rate on the clocks before an action or an aim ramps in, so the first frames of an attack do not depend on how often the character was posed before it. Checked: `rig2_ab_cull_test` gives the same object hits and shots with view culling on and off (184 = 184, 2 = 2).
- **The hidden old rig is stopped** (`ProceduralCharacter._rig2_old_run`): while the new rig is the picture and places both holders (`Rig2Bridge.holds_both()`) nothing reads the old rig's pose, so its `process_mode` is `DISABLED`. When the picture flips back to it (an item with no pack), it runs again, first advanced by the game time it stood still since its last clip began (`_rig_play_attack` resets the count), so a flip in mid-attack shows the old swing in phase (fight test, wiring: clip at 0.22 of its length, attack at 0.22 of its time). Readers checked (grep of every use of `character_rig`, `_rig_grip_r/l` and the weapon holders): `_rig_sync_holders` (only for a hand the bridge did not place), `_rig_finger_reach` (the rest pose, read once at build), `rig_aim` / `set_arm_ik` and `play_action` (written, not read), `actions()` (the clip list). Nothing outside `ProceduralCharacter.gd` touches `character_rig`; projectile origins, the aim correction, the blade-clash sample and `collision_visualizer` read the `WeaponShape`; AI, door passes and hitboxes read neither.

**What is identical with the flag on, and what is not.** The character channel of `rig2_ab_fight_test` and `rig2_ab_cull_test` (attacks, every melee resolution and hit, damage, health, hit-area arm and disarm frames, shot frames, positions, facing, the walker's every frame) is identical off / on / off, also with the global RNG seeded once and the frames paced: character melee is `MeleeReach`, and rig2 draws nothing from the global RNG. The weapon channel (object hits, shot origins and directions, weapon tips, blade clash) differs by design and is reported in 0.4. The identity is still proven with the RNG pinned; it is not a promise that two real sessions roll the same dice. The game's sound throttles go by the wall clock (`Global/SFXManager.gd` `throttle_ok` reads `Time.get_ticks_msec()`), and a sound that is let through draws from the global RNG (`randf_range` for its pitch, `randi` for its variant), which is the generator gameplay rolls from (bleed chance, saves). So two runs of the same input at different frame times can roll differently with the flag off, with it on, or one of each. The game was like this before rig2; it was found by a reviewer of this work and has **not** been changed.

`Characters/ProceduralCharacter.gd`: every rig2 line is behind `_rig2 != null` or `_rig2_on`, which stay `null` / `false` with the flag off (the one exception, `_rig2_old_still = 0.0` in `_rig_play_attack`, only writes a rig2 counter).

1. **Build.** After the old rig is built as always, `_rig2_attach()` asks `Rig2Bridge.create(self)` for a bridge, sets `auto_lod` and `drives_holders`, and puts it on stand-by. A race with no pack gets none. The old rig's grips are never replaced or cleared.
2. **Every frame.** `_rig2_tick()` calls `Rig2Bridge.poll(self)` (death and an equipment signature: a corpse costs one `is_alive()` call) and decides which rig is on screen. Switching is a visibility change plus `set_active(on)`. A stand-by bridge (the character wears an item with no pack) and a corpse's bridge do not run `_process`, pose nothing and hold no sprite. Arm IK is forwarded to the new rig only where it has no clip of its own for the attack (`Rig2Bridge.attack_clip`); a cast always aims. Then the old rig is stopped or run (`_rig2_old_run`). While the character is outside the camera rectangle and neither attacking nor aiming, the poll does less: death is still read every frame (the bridge hides and stops at once), the equipment signature waits, and the view is tested every frame, so on the first frame back in view the poll dresses the character and the bridge poses it in that same frame, before anything draws it.
3. **End of frame.** `_rig_sync_holders()` asks `place_holders(self)`, places on the old grips (plus push, old z) any holder the bridge did not place, then calls `draw_weapons(self)`.
4. **Weapon swap, death, rebuild.** `_on_active_weapon_changed` and `_hide_living_visuals` call `release_weapons()` first (a no-op in the game now: no sprite is moved). `rebuild_visuals` parks the bridge (hidden, not processing; the old rig is already freed at that point, so nothing is handed back to it); `_rig2_attach` then takes the same bridge over and re-dresses it if the rebuilt character needs the same pack (`Rig2Bridge.refit`), or frees it and builds a new one. A rebuild that ends with no old rig at all (the race's rig scene did not load) drops the parked bridge. Parking or dropping the bridge runs the old rig again.

A flip the other way (old rig to new rig) shows the new rig at the attack's phase: it is phase-locked to the game's attack timer.

A held item without a `sprite` field (nothing today among weapons; the rule is duck-typed) rides the holder like any other.

### 0.3 What works, what does not

Works (headless-verified; see 0.4):

- Idle, walk, `swing_right`, `swing_left`, `thrust`, phase-locked to the game's attack timing, with the hit mark on the game's hit frame.
- Worn head, torso, back, legs and feet items that have a pack (21 packs; section 1 lists them).
- The game's own weapon on the new hand: picture, hit area, tip and projectile origin together (Option A; `rig2_hit_area_test`: 0.000 px apart at every hit frame and shot).
- Death (both rigs hidden, death marker drawn as before, the bridge stops), equipment changes including mid-attack, weapon swaps, rebuilding the visuals, the flag changing between rebuilds.
- Falling back per character and switching back when the offending item comes off.
- A character that was hidden (not visible in the tree): while hidden its new-rig body is not posed and its clocks keep time; the moment it is shown the bridge poses it in full and lays the weapon picture on the posed hand, so the first visible frame is right. That holds if it was also out of view when it was hidden and came back into view still hidden.
- Out of view (outside the camera rectangle plus 256 px): not posed; death is still noticed at once; an equipment change is applied on the first frame back in view, before the pose.
- Pose rates: standing every third frame; walking, the walk-to-idle blend, attacking and aiming every frame; turning on the spot needs no pose (the body and the weapon picture turn with the character every frame); zoomed out below 0.5 every rate is halved.
- Arm IK for casts forwarded to the new rig; not forwarded for an attack the new rig has a clip for.

Wired but not covered by any test: firearm aiming (same IK path as a cast), and revive (the game has no revive path today; the bridge supports one and the unit test covers it).

Does not work, or is different:

- **Any worn item without a pack sends that character back to the old rig** (`strict_items`). Since item batch 1 (2026-12-07) the four items that did this in the opening scene have packs (`full_face_helmet`, `fancy_metal_helmet`, `purple_hood`, `venonan_vestament`), and the opening scene has **no fallbacks**: 3 headless `rig2_capture -- --game --dry` runs gave 10 of 10 on the new rig each time (before: 7, 8 and 6 of 10; the protagonist and Jacana always fell back). Worn items still without a pack: `steel_greaves`, `leather_pants`, `armored_leggings`, `shadow_cloak`, `leather_backpack`; nothing in the game spawns them today, and the tests now use `leather_backpack` as their "item with no pack". Setting `Rig2Bridge.strict_items = false` draws such a character on the new rig with that item invisible instead.
- **Bows.** There is no `bow_draw` clip; an archer on the new rig stands in its idle pose while shooting, and since Option A the arrow leaves from that drawn bow (the shortbow's origin moved 31 px against the flag-off game in `rig2_hit_area_test`).
- ~~**The drawn weapon is not where the hit area is.**~~ Resolved 2026-12-07 by Option A (0.2). It was 16.6 px mean, 30.8 px max at the hit frames of the test fight. In exchange, with the flag on the hit areas and shot origins are not where the flag-off game has them (0.4): object hits differ, character melee does not.
- **No death or hit-flinch clip** (planned as M2). No gloves or gauntlets (the game has no hands slot).
- **Two-handed weapons** are held in one hand.
- **Hand reach is now a race number** (section 0.6, decided 2026-12-07): the orc's drawn weapon no longer reaches past its melee reach (worst row now +9.2 px, was +28.7). With the flag OFF the old orc picture now falls 10 to 29 px short of its reach instead (the old clips keep the hand near the body).
- **Cost (2026-12-07).** Command: `Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --fixed-fps 60 --path . res://tests/rig2_bench.tscn` (part 2 of the bench: 60 real `ProceduralCharacter`s built by the character database, human / orc / dwarf, leather armour and a longsword, all in view, flag switched with `force_enabled` + `rebuild_visuals`; wall time is the median of 240 frames, best of 2; add `-- --game-only` to skip part 1). Headless, so nothing is drawn: these are script and node-update costs only. The machine was shared with other work during every run, which moves the wall numbers by 0.5 ms and the script numbers by about 10 %; ranges are given for that reason.

  | Per 60 characters, per frame | Before the cost pass | At HEAD a6429a5e (wave 5) | After the bridge pass |
  |---|---|---|---|
  | Flag off, standing (wall) | 4.55 to 5.10 ms | 4.0 to 5.4 ms (unchanged code; machine noise) | the same |
  | **Flag overhead, standing (wall)** | **+5.56 ms** | **about +2.1 ms** (1.8 to 3.0 over the lead's, the reviewer's and this pass's runs) | **about +2.0 ms** (+1.91, +1.93, +2.04, +2.24: no real change) |
  | **Flag overhead, all attacking (wall)** | +6.07 ms | **about +5.4 ms** (5.0 to 5.8) | **about +4.9 ms** (+4.50, +4.75, +4.93, +5.23) |
  | Bridge script time, standing in view | 2.81 ms | 1.22 to 1.48 ms (20 to 25 us per character: poll 4 to 5 + sync and pose 11 to 14 + draw_weapons 5 to 6) | 1.37 to 1.59 ms (no real change) |
  | Bridge script time, standing out of view | same as in view | 0.18 to 0.21 ms (3.0 to 3.6 us per character) | 0.28 to 0.30 ms (4.6 to 5.0 us: death and the view are now read every frame) |
  | Bridge script time, all attacking | not split | 3.75 to 4.88 ms (62 to 81 us per character) | 3.76 to 4.09 ms (63 to 68 us per character) |
  | New rig on a `rebuild_visuals` of the same race | 9.4 ms (dropped and rebuilt) | 0.30 to 0.39 ms (bridge kept, `refit`) | the same |

  **Building** (one-time costs, flag on; not cut): loading `rig2_bridge.gd` and the scripts and data it needs costs **230 to 260 ms once**, on the first flag-on character of a session (254, 260 and 261 ms in three runs of this pass). The first character of a race costs **28 to 49 ms** on top (its pack and textures; the very first of all, 53 to 55 ms, also reads `clips.json` and the skeleton). Every further dressed character costs **about 9 ms** (7 to 12; of it about 4.5 ms is `RigCharacter.setup`, 1.9 wearing items and 1.2 the grip, all node building in `rig_character.gd`). A race nobody else in the scene has costs 21 to 26 ms again once its textures were let go; `RigLibrary.keep_textures` pins the last 64 textures so that it costs about 8 ms.

  **Standing** was the target of the cost pass (under 2.5 ms per 60) and is at about 2 ms. What got it there: the bridge reads its host through cached capability flags instead of duck-typed lookups each frame; a standing character is posed every third frame (`IDLE_LOD`; the most any frame end moves between two poses is 0.19 world px on the orc) and its frames in between take a short path; characters outside the camera rectangle plus 256 px are not posed and their weapon picture is not moved (`Rig2Bridge.view_cull`); zoomed out below 0.5 the pose rate halves again (`FAR_ZOOM`); a rebuild keeps the bridge. `auto_lod` is set by `ProceduralCharacter` only; a bridge made directly (tests, showcase) poses every frame as before.

  **Attacking: what the bridge pass cut, and what it could not.** In a profile of 60 attacking stand-in hosts (about 50 us per character there, against 62 to 81 us on real characters) the time was: `RigAnimator.update` about 57 % (the layered sample, forward kinematics and about 18 node transforms in `RigCharacter.pose_flat`), the bridge's own `sync` about 20 % (of it the attack read and clip choice 11 %), the grip anchors 6 %, `draw_weapons` 9 %, the owner's `poll` 5 %. The pass cut only the bridge's own share: the clip is chosen once per attack instead of every frame; in the game the two anchor nodes are no longer written on every pose (`draw_weapons` works out the one grip point it needs; the nodes are written for whoever reads them); visibility, parent, tree and viewport are kept from notifications instead of being asked for every frame; the equipment signature makes no dynamic calls. Measured back to back on the same machine state (the old and the new bridge alternating, twice): **81.3 to 68.2 and 68.6 to 62.7 us per attacking character (16 % and 9 % less), flag overhead with everyone attacking +5.78 to +4.93 and +5.25 to +4.50 ms per 60.** Two later runs of the final code gave 66.0 and 67.6 us and +4.75 and +5.23 ms: the gain is real but about the size of the run-to-run noise. Anything larger has to come out of the animator and the rig's pose, which this pass did not touch. Gameplay identity held (0.4).

  **The hidden old rig is stopped (Option A, 2026-12-07).** Once the holders followed the new rig nothing read the old rig's pose any more (0.2 lists the readers), so `ProceduralCharacter._rig2_old_run` sets its `process_mode` to `DISABLED` while the new rig is the picture and places both holders, and runs it again (advanced to the phase of its clip) when the picture flips back. Measured with `rig2_bench -- --game-only` (60 characters, `--fixed-fps 60`) just before and just after, on a machine shared with other agents whose load changed in between (flag-off frames 8.4 to 9.0 ms before, 3.0 to 3.2 ms after), so compare the overheads, not the raw times. **Flag overhead per 60, standing: +4.00 ms before, -0.76 ms after; everyone attacking: +8.06 ms before, +1.47 ms after.** Before, the bench's own "old rig frozen" yardstick put the hidden old rig at 3.49 ms per 60; after, the new rig standing costs less than the old rig it replaces (the old rig is the one being paid for with the flag off). Bridge script time standing in view 2955 us before (on the loaded machine; `draw_weapons` alone 918 us) and 618 us after (`draw_weapons` 38 us: it now only checks that no sprite is moved; `place_holders` runs inside the owner's end-of-frame sync). The bench's pose-rate checks still hold (standing 1 in 3, attacking every frame, out of view none, back in view within 1 frame).

  `rebuild_visuals` itself takes about 330 to 400 ms per character **with the flag off as well** (old rig; not part of this work, flagged for the lead).

  **View culling** is off by default headless (the headless root viewport is 64 x 64) and the bench switches it on with a 1900 x 1080 root. Anything that films characters through a second viewport or camera must set `Rig2Bridge.view_cull = false`, or characters outside the main camera stay frozen; `tests/rig2_capture.gd` game mode does that. Culling and the zoomed-out rate have not been seen in a real renderer. While a character is out of view its death is still noticed at once (the bridge hides and stops processing); its equipment signature is not read, and a change is applied on the first frame it is back in view, before it is posed. The price of looking every frame is the out-of-view row above.

  **Flag off does not load rig2.** `ProceduralCharacter` no longer names any rig2 class: it reads the flag itself (`_rig2_enabled()`: the same command-line arguments, project setting and `Rig2Bridge.force_enabled`, which is mirrored into `Engine` meta `rig2_force_enabled`) and loads `rig2_bridge.gd` by path only when the flag is on. Proof run: with a syntax error appended to `rig_clips.gd`, a flag-off character built and ran with 0 of 8 rig2 scripts loaded; with `-- --rig2` the same broken file gave one warning and the character kept the old rig. The file was restored byte for byte.
- Idle breathing keeps running during the tactical pause (the old rig's clips do the same).

### 0.4 What was measured (all headless; 2026-12-07, after the bridge pass unless a row says otherwise)

**Two hands and the bow (round 1 of 4, integration run 2026-12-07; machine shared with a Terrain Generation export for most of it):** no new PNG needed importing (the shortbow's `game_strung.png` / `game_unstrung.png` were already imported). `python -m tools.rigkit.clips check` PASS, 9 clips (`bow_draw` marks 0.35 / 0.375 / 0.40; `guard_2h`, `swing_2h`, `thrust_2h` new); `anim_parts --check` and `skin --check` 104 packs ok, 1 skipped, 0 failed; `pose_check` PASS, 52 races, 1040 rows, 0 hard failures, 0 warnings. Headless, every one exit 0 with no script error: `rig2_parity_test` 6535 checks, 0 failures (630 second-hand rows, worst 0.0069); `rig2_pose_test` PASS checks=20150; `rig2_posed_test` PASS checks=3146; `rig2_skin_test` PASS checks=464; `rig2_animator_test` PASS checks=852; **`rig2_two_hand_test` (new) PASS checks=1623** (38 `GAP` INFO rows, section 11 of `docs/design/rig2_animation.md`); `rig2_weapon_tip_test` PASS checks=99 known_gaps=0; `rig2_hit_area_test` PASS checks=269; `rig2_flag_off_test` PASS checks=19 scripts=8; `rig2_ab_fight_test` PASS checks=306 (the archer now plays `bow_draw`; character channel 811 lines identical off / on / off, paced 814 identical; weapon channel off against on: object hits 685 -> 392 as before, shot origins moved 13.1 px mean, 18.0 max, was 19.6 / 30.8 before this round, since the arrow leaves from the holder on the bow arm at full draw); `rig2_ab_cull_test` PASS checks=634; `rig2_showcase -- --smoke` 52 races, 2088 characters, 0 failed, 0 item refusals; `rig2_capture -- --dry` PASS checks=601, `-- --game --dry` PASS (10 of 10 on the new rig); `melee_arc_check`, `melee_bands_check`, `melee_geometry_check`, `melee_repeat_check` `=== PASS ===` both ways; `melee_reach_check` report identical with and without `-- --rig2`. `rig2_bench` part 1 (`--fixed-fps 60 -- --no-game`, two runs after the other export ended): direct 1.34 to 1.35 ms, through the animator mixed 1.09 ms (one outlier run 2.20), all idle 0.63, all walking 0.61 to 0.67, all attacking (one-handed) 1.69, LOD 3 0.38 to 0.39, `check: ok`; so a character without a two-handed item or a bow costs what it did. New INFO line: greatsword in both hands all idle 0.83 to 0.87, all walking 0.67 to 0.69 (the cached guard rows), all `swing_2h` 3.70 to 3.90, mixed 1.88 to 1.99; 60 archers all drawing 5.79 to 5.88 ms (the second-hand IK runs every frame of an attack). Review sheets (offline, `pose.py` / `skin.py` arithmetic): `tools/rigkit/out/anim/bow_draw_sheet.jpg` (human, orc, elf, gnome_female, naga_male; rest, mid-draw, full draw, release, strike_end, recovery mid at 3x plus full draw at 1x; the drawing fist on the string to 0.0 px while drawn, the string a V to the fingers, straight after the twang) and `tools/rigkit/out/anim/two_hand_sheet.jpg` (greatsword, great_axe, maul, glaive on human, orc, dwarf_male, half_elf_female; idle, walk 0.2, swing windup_end / hit / strike_end, thrust hit; HEAD cfe73510's one-handed `swing_right` / `thrust` on the left, the guard + grip2 hand with `swing_2h` / `thrust_2h` on the right; off-fist miss 0.00 world px everywhere except the glaive follow-through, dwarf_male 0.90 and half_elf_female 1.40). Errors in the logs are the usual harness noise (`/root/TopDownCharacterScene` not found from `AttackAnimator`, leaked RIDs at exit, unknown ability ids in game mode).

**Two hands and the bow, review fix (same day):** the visual review found naga_male overdrawing (the fist past the face and behind the head). Cause: naga_male's arm chain is about 14 world px against the bow's fixed 20 px draw (goluna_male 17). Fix: the anchor clamp (`RigPose.bow_draw_point` / `pose.bow_draw_point`: the string point never goes back past the posed head joint along the draw line; clamps naga_male and goluna_male only) and a per-pack stretch cap `hold.string.max_draw_ratio` (1.9 on the shortbow, in `string_frame` of `RigFit` and `core.py`; no change today: every race's string half is 1.85 x straight at full draw, not 1.5 for human as the review measured). `--overview` now poses through the second hand and draws the string. Results: `clips check` PASS; fixtures re-exported (pose: naga_male added to the bow races, a `depth` per row; parity: unchanged numbers); `pose_check` PASS, 52 races, 1040 rows, 0 hard, 0 warnings; headless all exit 0: `rig2_pose_test` 20185, `rig2_posed_test` 3146, `rig2_skin_test` 464, `rig2_animator_test` 852, `rig2_parity_test` 6535 / 0 failures, `rig2_two_hand_test` 1835 (new section F `anchor`: 52 bow races, worst string half 1.888 x straight, clamped goluna_male and naga_male), `rig2_weapon_tip_test` 99, `rig2_hit_area_test` 269, `rig2_flag_off_test` 19, `rig2_ab_fight_test` 306 (shot origins moved 13.1 mean / 18.0 max, as before), `rig2_ab_cull_test` 634, `rig2_showcase -- --smoke` 2088 built 0 failed, `melee_arc_check` and `melee_geometry_check` PASS both ways. Sheets re-rendered.

**Second integration pass (2026-12-07, after the shortbow under-layer, the mephistkin_female eyes repaint, the HairLow test retarget and the `Rig2Bridge.holds_both(host)` hardening; one headless `--import` first, which imported `Rigs/items/shortbow/under.png`):** every test in this table was re-run and passes with the counts shown: `rig2_ab_fight_test` PASS checks=306, `rig2_ab_cull_test` PASS checks=634, `rig2_animator_test` PASS checks=704, `rig2_flag_off_test` PASS checks=19 scripts=8, `rig2_weapon_tip_test` PASS checks=99 known_gaps=0, `rig2_hit_area_test` PASS checks=269, and the rows below that name the pass. `rig2_bench` was not re-run.

| Check | Result |
|---|---|
| `tests/rig2_ab_fight_test` | One scripted fight run flag off, on, off, with the global RNG re-seeded every frame. Six fighters: human longsword, orc spear and dwarf dagger standing in a grid of 566 pegs (STRUCTURES and ITEMS bodies, 12 px apart), a human archer, **a walker** (walks back and forth the whole fight through the real `_update_movement` and `move_and_slide`, swings a longsword in mid-stride every round) and **a gunner** (a dwarf who fires a pistol at the walker every round, the arm aimed by IK). 6 rounds. One fighter puts on `leather_backpack` (no pack) in the middle of an attack and takes it off in the middle of a later one, so with the flag on the picture flips rigs mid-swing twice. Since Option A (2026-12-07) the log has two channels. **Character channel** (attack start / hit frame / finish, every melee resolution and hit with contact point, limb, damage and health, hit-area arm and disarm frames, shot frames, positions, facing, health, the walker's every frame, conditions): **811 lines, identical off / on / off** (16 melee hits, 12 shots). **Weapon channel** (every real `WeaponShape` to `process_object_hit` call, shot origins and directions, weapon tips, blade clash): identical off / off2 (1293 lines); off against on, reported: object hits **685 -> 392** (structures 355 -> 193, items 330 -> 199; per fighter: human longsword 227 -> 268, orc spear 441 -> 112, dwarf dagger 17 -> 12), attacker-peg pairs 159 -> 113 with 76 in both, **shot origins moved 19.6 px mean, 30.8 max**, weapon tips at the hit frames moved 15.2 px mean, 30.8 max, blade-clash frames 0 -> 21 (the clash sample is unwired in the game). Picture: the drawn tip is the gameplay tip, **0.000 px** at all 32 hit frames, and the pistol's on every frame. Wiring on one character: holder on the rig2 grip anchor (no push, z 18, scale `body_size_mod`, sprite at rest, weapon at z 15 under the fist) idle, facing away, mid-attack, after the new rig comes back, after a weapon swap, after rebuilds; the hidden old rig stopped and its grip still; on stand-by the holder back on the old grip + push at the old z with the old rig running; a flip to the old rig mid-attack shows its swing in phase (clip 0.22 of its length, attack 0.22 of its time); IK forwarding, rebuilds, flag off and on, death. `PASS checks=306` |
| same test, the paced fights | The same fight three more times (off, on, off) with the global RNG **seeded once per fight** and every frame paced by a 17 ms sleep, so one extra draw from the global RNG anywhere in rig2 would shift every later roll. **Character channel: 814 lines, identical off / on / off** (18 melee hits, 12 shots); weapon channel identical off / off2, off against on 687 -> 406 object hits (reported). About 40 s; `-- --no-paced` skips it, `-- --paced-only` runs it alone. |
| same test, mutation (Option A) | `drives_holders` set false in `ProceduralCharacter._rig2_attach` (the interim, picture-only wiring): `rig2_hit_area_test` **FAILS**, 139 of 269 checks. (The two mutation rows of the interim wiring are obsolete: holder on the rig2 anchor and the old rig stopped are now the design.) |
| same test, notes | Object hits of one frame are sorted before they are compared: the physics server reports the bodies one blade entered in the same step in no fixed order (flag off twice differs in that order and in nothing else). Each fighter is spawned once and thrown away before the runs: the first character of a race ever spawned starts its idle clip on another frame than later ones (a load-time effect that exists with the flag off). The clash sample fires on no frame in this fight, so that channel is compared at 0 = 0 = 0; the tip rows cover the weapon transform it reads. The two mutation rows were measured on the earlier, four-fighter version of the fight. |
| `tests/rig2_ab_cull_test` (new, 2026-12-07) | **View culling on real characters.** The fight test above runs with `Rig2Bridge.view_cull` off (headless) and no camera, so it never enters the out-of-view path. This test gives the root viewport 1900 x 1080, adds a `Camera2D`, forces `view_cull = true` and runs one scripted scenario with nine real `ProceduralCharacter`s flag off, on, off (RNG re-seeded every frame), once more flag on with `view_cull = false` (the picture reference), and off, on, off paced (RNG seeded once). The gameplay log has one line per character at the END of every frame (after the holders are placed): position, facing, health, alive, visible, in or out of the camera rectangle, moving, attack state and progress, weapon id, weapon tip, hit area (armed, position, rotation); plus every attack signal, melee hit, real `process_object_hit` call (797 pegs), shot and script step. Scenario: a character killed out of view while its own attack is under way; a pistol fired out of view; a weapon swapped out of view, then the character walks into view and attacks on its first in-view frame; hidden, attacks while hidden, shown mid-attack; hidden, weapon swapped, shown at the end of a frame (and swapped and shown in the same end-of-frame moment); hidden, turned, shown (and turned and shown at a frame's end); turning on the spot; `rebuild_visuals` out of view (then handed a weapon out of view), while hidden (shown later, and shown at the end of the same frame) and in view; hidden out of view, brought into view by the camera still hidden, shown; the camera panning over standing characters and a corpse; an attacker leaving and re-entering the view in mid-attack; zoom 0.4 with standing characters, a walker and a walker in mid-attack coming into view and the camera leaving and returning during an attack. Result: **6956 lines, identical off / on / off, and identical with culling off** (2 melee hits, 256 object hits, 2 shots); **paced: 6956 lines, identical off / on / off**. `PASS checks=622`, three runs out of three (about 2 minutes each). |
| `rig2_ab_cull_test`, Option A (2026-12-07) | The per-frame log is split like the fight test's. Character channel (6700 lines): **identical off / on / off, identical with culling off, and identical paced**. Weapon channel identical off / off2; off against on reported: object hits **256 -> 184**, shots 2 = 2. **Culled against never culled (both flag on): the same 184 object hits and 2 shots, contact points and shot origins within 0.001 px** (asserted at 0.05 px): an attacking or aiming character is posed every frame in or out of view, hidden, at any zoom, and `RigAnimator._settle` keeps the pose rate before an attack out of its first frames (without it the first culled run struck 2 pegs fewer, contact points up to 8 px off). Reported: weapon rows of attacking characters differ culled / not culled on 18 to 22 of 493 frames, up to 7.8 px (a walker's first frames back in view: its speed is measured afresh); rows of standing characters differ (not posed out of view; their hit area is not armed). Picture checks changed: out of view or hidden **and attacking** must be posed every frame (165 out-of-view attacking frames); a character shown in mid-attack was already posed while hidden, so it is not re-posed at the show. `PASS checks=634` |
| same test, the picture | With the flag on the test works out for itself, every frame and for every character, whether it is in the camera rectangle and where the weapon's sprite must be (the new rig's posed hand x the pack's hold pose, not the bridge's own numbers), and asserts: **dead**: bridge hidden, not processing, posing nothing, weapon sprite as its `WeaponShape` lays it (691 frames, 253 of them in view); **in view and visible**: the bridge says in view, the hand is a fist exactly when it holds something, the weapon sprite is on the rig2 hand within 0.05 px (2835 frames; worst seen 0.0003 px); **first frame in view / first visible frame / the frame of a rebuild** (10 + 11 zoomed out, 8, 1): the rig was posed in that frame, the animator's pose serial is the rig's, the weapon is on the hand, and the action clip and its clip time equal those of the run that never culls; each of the 8 shows is also checked at the moment of showing, before anything else runs; **out of view**: the bridge says so and poses nothing (3024 frames); **hidden**: poses nothing (47 frames); **turning on the spot**: the weapon stays on the hand on frames that pose nothing (34 of 54). Three things are allowed because that is how the bridge works: a blow lands after the victim's poll of that frame, so the bridge is hidden at once (by `_hide_living_visuals`) and stops processing one frame later; a standing character is looked at only on its pose frames, so the bridge learns that the camera left it up to 5 frames late (it poses nothing meanwhile); the frame of a `rebuild_visuals` poses once. Reported, not asserted: on a first in-view frame the weapon picture is up to 5.5 px from where the never-culled run draws it (a walker's first frame back is posed standing: its speed is measured afresh; it is 256 px off screen then). |
| same test, what it found | One real defect, fixed in `rig2_bridge.gd` `_shown()` (one line, `_polled_frame = -1`): a weapon swapped and the character shown in the same end-of-frame moment was drawn for that frame with the new weapon on the OLD weapon's grip point (8.1 px off, spear for longsword), because the equipment had already been polled that frame. Not fixed, outside culling: a swap or a `rebuild_visuals` that happens after the frame's `draw_weapons` on a character that stays visible leaves the weapon picture on the gameplay holder for that one frame (not measured here). The first paced version (a 17 ms sleep per frame, as in the fight test) failed its own flag-OFF control once: a bleed's one-second tick came 1.4 to 1.5 s apart in wall time, on the 1.5 s cooldown of its sound. The paced runs now start frame n at n x 18 ms by schedule; 5 runs out of 5 since, on a machine shared with other work (frames started up to 2.3 s behind schedule). If its control ever fails, `-- --no-paced`. |
| same test, mutations (in `rig2_bridge.gd`, restored by sha1 each time) | **Killed:** the `_shown()` re-poll removed (6 failures: S4b weapon 8.08 px off); death not read out of view in `poll`, `_process` and `sync` together (dead bridge still processing); `_force` not set by `poll` on return to view (zoomed out, standing characters not posed on their first frame); equipment not read on the first frame back (15 failures: fist open, weapon 4.9 to 5.4 px off); `_shown()` disabled (15); the view test in `sync` disabled (30: posed out of view); the hidden branch disabled (18); the weapon picture laid only every third frame while standing (54, turning on the spot among them: 0.11 px); a `randf()` in the out-of-view branch of `poll` (per-frame-seeded runs pass, **paced A/B fails**, 698 lines); the character's facing nudged by 0.002 rad on its first frame back (A/B fails, 31 lines); `_refresh_process()` dropped on death (2). **Survived, with the reason:** death not read in `poll` alone (the bridge's own `_process` asks too; both removed is killed above); `sync`'s own `_force` on return and its `_out_of_view` re-test (unreachable when an owner polls every frame; `rig2_animator_test` covers a bridge nobody polls); `refit()` without `_adopt`, and `set_active` without `_force`, each alone (either one poses the rebuilt character; both removed is killed). |
| `tests/rig2_animator_test` | `PASS checks=704`. The flat sample and pose paths the game runs every frame against the dictionary path; `RigAnimator.setup()` forgetting the last rig; the weapon picture, stand-by, corpse and `attack_clip` on a fake host; holder z pinned to the literal 18. New in the bridge pass, on a fake host driven the way the game drives a bridge (`poll`, the engine's `_process`, `draw_weapons`): **out of view**, death is noticed by the next poll (and within the frame by a bridge nobody polls), an equipment change waits and is applied on the first frame back, with the pose in that same frame; **hidden then shown** (hidden in view, and hidden out of view then brought back, each with and without an owner polling): posed at once in the attack it is making, weapon on the hand; **rates**: standing 1 in 3, walking every frame, every frame of the walk-to-idle blend, attacking every frame, turning on the spot with the body and the weapon picture following on every frame, zoomed out below 0.5 an attacker 1 in 2 and standing 1 in 6, exactly 0.5 not halved; a weapon swapped in while standing drawn at its own grip point at once. Against the bridge as it was at HEAD 22 of these checks fail; with the rest rule ignored 5 fail; without the zoom halving 2 fail. |
| `tests/rig2_flag_off_test` | `PASS checks=19 scripts=8`. With the flag off a real character is built by the character database, given a sword, idles, swings, has its visuals rebuilt, puts a helm on and dies; after every step none of the 8 scripts under `Characters/rig2` is loaded (`ResourceLoader.has_cached`) and the character has no `Rig2Bridge` child. The control half turns the switch on, builds a second character and finds the bridge and all 8 scripts loaded. The test names no rig2 class itself. |
| `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check` | `=== PASS ===` with the flag off and with `-- --rig2` (re-run in the second integration pass, 2026-12-07). |
| `melee_reach_check` | A report with no PASS line. Exit 0 and no script error both ways; the report is identical with and without `-- --rig2` (after Option A, and again in the second integration pass; only the startup weather roll differs between any two runs). |
| `rig2_parity_test`, `rig2_pose_test`, `rig2_posed_test`, `rig2_skin_test` | Second integration pass (2026-12-07, after the shortbow under-layer, the mephistkin_female eyes repaint and the HairLow test retarget; parity and skin fixtures re-exported after the final install): parity **5271 checks, 0 failures** (441 cases; the shortbow entry now checks its under layer's z and mesh size); `PASS checks=13137`; posed **`PASS checks=3146`** (engine arrays vs fixture worst 0.00053 px, cpu 0.00041 px); skin **`PASS checks=464`** (worst body 0.00025 px). The earlier posed FAIL 1 of 2609 and skin FAIL 1 of 429 are resolved: no default pack has loose hair any more, so the `HairLow` checks now run on mephistkin_female/legacy (196 loose-hair cells), added to `skin.py` `FIXTURE_RACES` (the fixture now has 9 races; the other 8 and the 24 garments are unchanged) and as a posed-test case next to mephistkin_female/default. |
| `rig2_bench` | `check: ok`, exit 0, twice. Part 1 (rig alone), 60 characters: direct 1.15 to 1.20 ms, through the animator 1.00 ms, all attacking 1.58 to 1.59 ms. Part 2 (the real bridge in 60 real `ProceduralCharacter`s, flag off against on): numbers in 0.3 Cost. It also asserts the pose rates (standing 1 in 3, attacking every frame, out of view none, back in view every character posed in the first frame, turning on the spot still 1 in 3 with the body and the weapon picture following every frame) and that a standing character's weapon picture stays on the new rig's hand (0.000 px). `-- --no-game` runs part 1 only. |
| `rig2_showcase -- --smoke` | 52 races, 2088 characters built, 0 failed, 0 item refusals (re-run in both integration passes; the first after the reach-ring change in `tests/rig2_showcase.gd`). |
| `rig2_capture -- --dry`, `-- --game --dry` | `PASS checks=601` (210 figures on 15 sheets); game mode PASS, 10 characters, 10 on the new rig (both integration passes, 2026-12-07; 7 before item batch 1). Game mode sets `Rig2Bridge.view_cull = false`: it films the game through a second viewport with its own camera. |
| `tests/rig2_weapon_tip_test` | Drawn tip at the hit frame against `MeleeReach` (below). `PASS checks=99 known_gaps=0` (2026-12-07, after Option A: the drawn tip IS the gameplay tip within 0.05 px and the weapon's sprite is at its own rest transform; the rows below did not change). |
| `tests/rig2_hit_area_test` (new, Option A) | Drawn tip (through the weapon's own `Sprite2D`), hit-area tip (the far end of the blade's real `CollisionShape2D`), gameplay tip and the tip worked out from the new rig's posed hand x the pack's hold pose, at every hit frame and shot, measured at the start of the next frame (what physics used). 17 cases: human, human female, dwarf, orc; longsword, spear, dagger, mace, rapier, handaxe; off hand (human longsword + handaxe, dwarf mace + dagger, orc handaxe + dagger, attacking with the off hand); pistol (dwarf, orc) and shortbow shots. Result: **0.000 px** worst on every row and every frame of the attacks (tolerance 2 px), sprite at rest, holder z 18, scale as with the flag off. Reported: the hit area moved against the flag-off game by 19.9 px mean, 46.6 max (orc longsword); the push the old rig would add (5.60 to 8.88 px on daggers and pistols, 0 otherwise; not applied); the hit-area rectangle overlaps the character's own body shape in 4 of 17 cases with the flag on (0 off). `PASS checks=269` |

Weapon tip at the hit frame, flag on, world px: where the weapon is DRAWN. `dr` = distance of the drawn tip from the character's centre minus `MeleeReach.reach_px`; bearing = angle off the facing. Tolerance: `|dr| <= 12` and the bearing inside the weapon's half arc. `arm` = the painting's own reach, centre to grip point in the rest pose; `rule` = what `MeleeReach` gives the hand, the race's `hand_reach` x `body_size_mod` (48 x mod before 0.6). Nothing in gameplay was tuned to these numbers.

| Race | Weapon | Clip | Reach | Tip r | dr | Bearing | Old rig dr | arm | rule | Verdict |
|---|---|---|---|---|---|---|---|---|---|---|
| human | longsword | swing_right | 85.5 | 86.6 | +1.1 | -6.2 | -5.2 | 64.3 | 48.0 | ok |
| human | spear | thrust | 119.3 | 117.1 | -2.2 | -8.4 | +1.8 | 64.3 | 48.0 | ok |
| human | dagger | thrust | 64.3 | 72.6 | +8.4 | -11.0 | +8.5 | 64.3 | 48.0 | ok |
| dwarf_male | longsword | swing_right | 70.7 | 63.3 | -7.4 | -12.9 | -18.0 | 52.4 | 44.4 | ok |
| dwarf_male | spear | thrust | 94.3 | 85.3 | -9.0 | -14.5 | -9.9 | 52.4 | 44.4 | ok |
| dwarf_male | dagger | thrust | 55.8 | 56.3 | +0.5 | -20.5 | -4.5 | 52.4 | 44.4 | ok |
| orc | longsword | swing_right | 105.0 | 104.6 | -0.4 | -12.3 | -28.9 | 89.2 | 67.5 | ok |
| orc | spear | thrust | 138.8 | 134.8 | -3.9 | -12.6 | -17.8 | 89.2 | 67.5 | ok |
| orc | dagger | thrust | 83.8 | 92.9 | +9.2 | -16.8 | -9.6 | 89.2 | 67.5 | ok |

(2026-12-07, after per-race hand reach, 0.6. Before it the dwarf rows read reach 59.8 / 83.5 / 45.0, dr +3.5 / +1.8 / +11.3, and the orc rows reach 85.5 / 119.3 / 64.3, dr +19.1 / +15.6 / +28.7, known gaps.)

Run any of them with
`Godot_v4.6-stable_win64_console.exe --headless --audio-driver Dummy --path . res://tests/<name>.tscn`.
The fight and tip tests need steady frame timing and re-run themselves with `--fixed-fps 60`. Run the bench with `--fixed-fps 60` yourself. Do not add `-- --rig2` to `rig2_flag_off_test`.

### 0.5 Engine pictures (needs a real renderer; only the lead runs it windowed)

`tests/rig2_capture.tscn` draws into a SubViewport and saves PNGs. Its window is 64x64, borderless, unfocusable and parked off-screen, audio is muted, and it quits by itself (hard timeout 90 s). The lead's captures are in `tools/rigkit/out/anim/engine/` (`rig_*.png`, `game_0.png`, `game_1.png`).

What they show:

- **GPU bone skinning draws correctly and equals `cpu` mode.** Each rig sheet has `bones` on the top row and `cpu` on the bottom; over the three weapon-free columns of all 15 sheets, 1 pixel of 2.8 million differs by more than 8 of 255 between the rows.
- **Game mode:** 10 characters, 7 on the new rig, 3 fell back for items with no pack (`full_face_helmet`; `purple_hood` + `venonan_vestments`; `fancy_metal_helmet`). Those four items got packs in item batch 1 (2026-12-07); the headless dry run now has 10 of 10 on the new rig, but no new windowed capture was taken.

What they do not show, because they were taken before two later changes:

- **The weapon as the moved sprite.** In the captures the weapon rides the holder. The picture should be the same (the sprite is put exactly where that holder was: the tip test's flag-on numbers did not change by 0.1 px), but that is a calculation, not a look. One new capture is needed.
- **mephistkin_female's hair wings under her arms** (`HairLow`, `docs/design/rig2_skinning.md` 4.4). In the captures they still lie over the swung arm. Her default pack was repainted after the captures (hair3_4, 2026-12-07): the wings are gone, the long hair is one mass joined to the head, and she has no `HairLow` any more, so this item now concerns only the `legacy` packs of mephistkin_female and aedelf_female.

- **Rig sheets** (15 PNGs: human, orc, dwarf_male, half_elf_female, mephistkin_female in shirt, robes and breastplate; rest, two walk frames, swing windup / hit / end, thrust hit; `bones` skinning on the top row and `cpu` on the bottom), into `tools/rigkit/out/anim/engine/`:

  `Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn`
- **The real game with the flag on**, 3 seconds, two frames (`game_0.png`, `game_1.png`) plus a printed count of who drew the new rig:

  `Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn -- --game`

  The frames come from a second viewport that shares the game's 2D world with its own camera, so the game's UI layers are not in them, and whether fog and lights look the same through that viewport is unknown until it is run. Because of that second viewport, game mode sets `Rig2Bridge.view_cull = false` (the bridge's view test is made against the viewport the character lives in, and the main camera would freeze whatever it does not show).
- `-- --out=<folder>` changes the folder; `-- --dry` (with `--headless`) walks the same code and saves nothing.

### 0.6 Hand reach is a race number (was: the orc's weapon is drawn past its reach)

**Decision (the user, 2026-12-07): option 3, "Make the hand reach a race number."** The user's note: this was always the intention, and every race was first filled in with the same value. This is a gameplay change: melee reach, the AI's engagement ranges and who out-reaches whom changed for every rigged race except the human.

**What changed.** `MeleeReach.reach_px = (hand_reach + total_length x grip_position) x body_size_mod`, where `hand_reach` is the race's `data/races.json` `body.hand_reach` (`MeleeReach.hand_reach_px`, read through `ProceduralCharacter.hand_reach`, which looks the race up by `race_id` and caches it). `MeleeReach.HAND_REACH_PX` = 48 stays as the human's value and the default for a race without the key and for any attacker that is not a raced `ProceduralCharacter` (tests, dummies, plain nodes). Unarmed reach (`UNARMED_REACH_PX` 34) is unchanged. `ai.gd` had no hard-coded 48: its ranges go through `reach_px` / `max_center_dist`, so they follow.

**How the numbers were picked** (`python -m tools.rigkit.hand_reach`, `--write` puts them into races.json; re-run it, never hand-edit, if the art changes). For each race, the default pack(s) races.json `body.rig_scene` names: the `grip_r` frame origin (the front of the closed fist, `RigCharacter.grip("r")`), posed with `tools/rigkit/pose.py` at the hit mark of `swing_right` and of `thrust` (the two right-hand clips the game plays), distance from the torso joint in world px, the two clips averaged. **Genders are averaged** (races.json is per race); the human reference is the same mean (human 56.3, human_female 41.6, mean 48.92), so the human is exactly 48.0. Stored: `48 x (race mean / human mean) / body_size_mod`, rounded to 0.5 (per unit size, since the formula still multiplies by `body_size_mod`). Races with no rig pack (carapacians, centaur, pixie, bugaboo, troll, wolf, bear, horse, rat) have no key and read 48. Old reach = 48 x mod, new = hand_reach x mod, the hand term only (the weapon term is unchanged):

```
reference: human hand at the strike apex 48.92 world px (mean of male 56.26, female 41.57)
race            mod | packs (hand px at apex)           mean |  old reach hand_reach  new reach     change       %
human          1.00 | human 56.3 human_female 41.6      48.9 |       48.0       48.0       48.0       +0.0     +0%
halfling       0.70 | halfling_male 35.0 halfling_female 38.2    36.6 |       33.6       51.5       36.0       +2.5     +7%
gnome          0.70 | gnome_male 33.7 gnome_female 28.3    31.0 |       33.6       43.5       30.4       -3.1     -9%
half_elf       1.00 | half_elf_male 54.1 half_elf_female 50.2    52.1 |       48.0       51.0       51.0       +3.0     +6%
quadrelf       1.00 | quadrelf_male 54.4 quadrelf_female 49.8    52.1 |       48.0       51.0       51.0       +3.0     +6%
half_orc       1.00 | half_orc_male 57.3 half_orc_female 47.4    52.3 |       48.0       51.5       51.5       +3.5     +7%
dwarf          0.70 | dwarf_male 46.3 dwarf_female 44.6    45.4 |       33.6       63.5       44.4      +10.9    +32%
sahuagin       1.00 | sahuagin_male 55.4 sahuagin_female 59.7    57.5 |       48.0       56.5       56.5       +8.5    +18%
kobold         0.70 | kobold_male 40.9 kobold_female 41.9    41.4 |       33.6       58.0       40.6       +7.0    +21%
saurian        1.00 | saurian_male 65.7 saurian_female 56.9    61.3 |       48.0       60.0       60.0      +12.0    +25%
mephistkin     1.00 | mephistkin_male 50.9 mephistkin_female 62.6    56.7 |       48.0       55.5       55.5       +7.5    +16%
goluna         1.00 | goluna_male 27.1 goluna_female 56.7    41.9 |       48.0       41.0       41.0       -7.0    -15%
orc            1.00 | orc 77.8 orc_female 59.4          68.6 |       48.0       67.5       67.5      +19.5    +41%
draconian      1.00 | draconian_male 55.9 draconian_female 56.5    56.2 |       48.0       55.0       55.0       +7.0    +15%
goatmen        1.00 | goatmen_male 45.6 goatmen_female 41.2    43.4 |       48.0       42.5       42.5       -5.5    -11%
carapacians    1.00 | (no pack: default 48)                - |       48.0       48.0       48.0       +0.0     +0%
naga           1.00 | naga_male 23.1 naga_female 60.0    41.6 |       48.0       41.0       41.0       -7.0    -15%
newt           1.00 | newt_male 50.1 newt_female 40.6    45.4 |       48.0       44.5       44.5       -3.5     -7%
centaur        1.00 | (no pack: default 48)                - |       48.0       48.0       48.0       +0.0     +0%
cerebrals      1.00 | cerebrals_male 54.7 cerebrals_female 33.0    43.9 |       48.0       43.0       43.0       -5.0    -10%
pixie          0.35 | (no pack: default 48)                - |       16.8       48.0       16.8       +0.0     +0%
sobruaro       1.00 | sobruaro_male 63.0 sobruaro_female 69.9    66.5 |       48.0       65.0       65.0      +17.0    +35%
dhampir        1.00 | dhampir_male 56.3 dhampir_female 42.3    49.3 |       48.0       48.5       48.5       +0.5     +1%
bugaboo        1.00 | (no pack: default 48)                - |       48.0       48.0       48.0       +0.0     +0%
high_elf       1.00 | elf 37.2 high_elf_female 33.2     35.2 |       48.0       34.5       34.5      -13.5    -28%
aedelf         1.00 | aedelf_male 40.9 aedelf_female 32.5    36.7 |       48.0       36.0       36.0      -12.0    -25%
vampire        1.00 | vampire_male 53.9 vampire_female 42.6    48.2 |       48.0       47.5       47.5       -0.5     -1%
troll          1.50 | (no pack: default 48)                - |       72.0       48.0       72.0       +0.0     +0%
wolf           0.90 | (no pack: default 48)                - |       43.2       48.0       43.2       +0.0     +0%
bear           1.40 | (no pack: default 48)                - |       67.2       48.0       67.2       +0.0     +0%
horse          1.20 | (no pack: default 48)                - |       57.6       48.0       57.6       +0.0     +0%
rat            0.50 | (no pack: default 48)                - |       24.0       48.0       24.0       +0.0     +0%
grimalkin      0.90 | grimalkin_male 49.2 grimalkin_female 48.0    48.6 |       43.2       53.0       47.7       +4.5    +10%
goblin         0.70 | goblin_male 31.1 goblin_female 40.4    35.8 |       33.6       50.0       35.0       +1.4     +4%
human_undead   1.00 | human_undead_male 46.8 human_undead_female 50.5    48.6 |       48.0       47.5       47.5       -0.5     -1%
```

Big gender spreads inside one race (naga_male 23.1 against naga_female 60.0, goluna 27.1 / 56.7, cerebrals 54.7 / 33.0, human 56.3 / 41.6) are art-size differences between the two packs; the mean gives each such race one number that fits neither gender closely. Changing that (gendered `hand_reach`, or resizing a pack) is the user's call.

**Result, `tests/rig2_weapon_tip_test` (flag on, drawn tip at the hit frame minus reach, world px).** Before: orc longsword +19.1, spear +15.6, dagger +28.7 (documented gaps), dwarf_male +3.5 / +1.8 / +11.3, human +1.1 / -2.2 / +8.4. After: orc -0.4 / -3.9 / +9.2, dwarf_male -7.4 / -9.0 / +0.5, human unchanged. `PASS checks=99 known_gaps=0`; the `KNOWN_GAPS` table is empty. With the flag OFF the old rig's pictures did not move but the reach did, so the old orc tip now falls short: dr -28.9 / -17.8 / -9.6 (was -9.4 / +1.7 / +9.9), old dwarf -18.0 / -9.9 / -4.5.

**Cause, as measured before the change (kept for the record).** Not a hold error and not a pack-scale error. The orc is simply drawn bigger than a human at the same `body_size_mod`.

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
| hand reach `MeleeReach` allowed before (48 x size mod) | 48.0 | 48.0 | 33.6 |
| hand reach now (`hand_reach` x size mod) | 48.0 | 67.5 | 44.4 |

The orc pack's scale was matched to the old orc art by span, so the new orc is the size the game has always drawn orcs: 1.37 times a human across. The new clips stretch the arm toward the target at the hit mark (tuned on the human), so with one shared 48 the orc overshot by most of its extra 24.9 px of painted hand. The other options were: fit the clips per race (picture only), raise the orc's `body_size_mod` (also weapon size and legs), draw the orc smaller, or accept it.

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
| 6 | `Weapon` | every main-hand pack (21 since item batch 1), drawn at the race's `body_size_mod` |
| 7, 8 | | legs items (no packs exist yet, so key 7 does nothing today); off-hand items (`buckler`, `iron_shield`) |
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
- **Not every item has a pack.** 45 item packs exist since item batch 1 (2026-12-07). Without one: the legs items, `steel_greaves`, `shadow_cloak`, `leather_backpack` and 13 lower-use weapons.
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

Resolved 2026-12-07 by Option A (section 0.2; `docs/rigging_rewrite.md` 3.6): the weapon holder, and with it the hit area, follows the new hand at the hold point plus `hold_offset`, with no outward push. What follows is the original statement of the problem.

Two separate things, both visible in the showcase with markers on (M) and a weapon in hand (6):

1. **The rig's hold point is not Items.json `grip_position`.** The new rig holds a sword with the back of its guard against the fist, and a spear round the middle of its grip, which is up to 4 world px from the grip point gameplay uses (`hold.offset` in each held item pack: longsword 3.17 and dagger 3.72 behind it, spear 4.0 ahead of it). The bridge's grip anchor adds the offset back, so the drawn weapon's grip point is the gameplay grip point under the new hand. The alternative, correcting `grip_position` in Items.json, changes melee reach and AI ranges and is your call.
2. **The new rig has no outward push.** The old rig slides short weapons out along the hand so the fist does not hide them (`_held_item_clearance`). The new rig closes a fist over the handle instead and does not need it. The gameplay weapon keeps the push (it follows the old rig); the drawn weapon has none.

Neither changes which characters get hit: `MeleeReach` never reads the rig. Since Option A the hit area against objects does follow the new rig with the flag on (section 0.2).
