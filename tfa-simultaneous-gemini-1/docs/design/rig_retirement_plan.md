# Old-rig retirement plan

Written 2026-12-11 on branch `claude/rigging-workflow-rewrite-bca442` at HEAD 1d09b3c0. This is an audit and a plan; no code was changed and Godot was not run.

## Summary for the user

**Where we are.** The new rig can draw every race the old rig draws (52 of 52 packs) and plays every clip the game uses. With `--rig2` on, weapons, hit areas and shot origins already follow the new rig. What is left is mostly plumbing: the new rig is still built on top of a hidden old rig, finds its pack through the old scene path, and falls back to the old picture for five wearable items. Nothing is merged to main, and two intro branches are still adding old-rig content.

**Stages, in order.**

0. Prep and baselines: record reference logs, add a pack key to races, new guard tests. Medium.
1. Merge the rig2 branch to main, flag still off. Small, plus your approval.
2. Turn the new rig on by default. Small.
3. Remove the fallback: five item packs or a rule change. Small code, some art.
4. Build the new rig without the old one. Large; the main risk.
5. Delete old code paths and the kill switch. Medium.
6. Delete `RigCharacters/` (374 MB) and the legacy body rig. Small, not reversible in practice.

**Decisions needed from you.**

- Approve animation rounds 1, 3 and 4, and a windowed look at the new rig.
- Accept the changed hit and shot numbers (G1 to G3).
- Merge order for the two intro branches.
- What packless worn items do.
- What happens if a new-rig pack fails to load.
- How long each soak lasts, and when the kill switch goes.

## How to read this

- Paths are relative to the project folder `tfa-simultaneous-gemini-1`. `PC` = `Characters/ProceduralCharacter.gd`, `BR` = `Characters/rig2/rig2_bridge.gd`.
- Line numbers are for HEAD 1d09b3c0. Intro-branch line numbers are for `claude/game-dialogue-editing-1ad3bb` at 9c22561d.
- Effort: S = under a day, M = 1 to 3 days, L = more.
- "Not verified" marks every claim that was carried from a survey or a doc without a check in code. Section 9 lists them together.

## 1. State of play

- **Gameplay mostly follows the new rig with the flag on.** Holders, hit areas, tips and shot origins ride rig2 hands (`PC:311-317`). Character melee never read a rig (`Global/MeleeReach.gd:97-173`, not re-checked in this pass). Three paths still go through the old node:
  - The attack clip-or-IK choice reads the old rig's `actions()` and returns early when `character_rig == null` (`PC:4656`, `PC:4665-4666`).
  - The cast IK gate tests `character_rig` (`PC:9546`).
  - `place_holders` returns 0 when the bridge is inactive or the character is dead (`BR:1376`, `BR:1383`), so holders of stand-by and dead characters follow the old grips (`PC:318-328`).
- **In game code on this branch, only `PC` touches the old rig node.** On the intro branch `Global/CutsceneDirector.gd:3515-3519` also does, and `PC` there scales and tints the old node for swim and flight (section 2, K15 and K16).
- **Content is at parity for what the game spawns.** `RigCharacters/` and `Rigs/races/` hold the same 52 folder names; each pack has `default` and `legacy`, and orc also has `ashen`. `Rigs/clips/clips.json` has 18 clips; the old rig plays 6 in game.
- **rig2 cannot exist without the old rig.**
  - The bridge is created only when `character_rig != null` (`PC:4492`) and is ordered after it (`PC:4518`).
  - Body setup is entered only when `body_sprite_data` or `rig_scene_path` is set (`PC:3404`), and rig2 attaches only after `_setup_character_rig()` succeeds (`PC:4193-4196`).
  - The pack id comes from the `RigCharacters/<pack>/` folder name in `rig_scene_path` (`BR:457-481`). For dictionary hosts the bridge reads `body.rig_scene` from `data/races.json` itself (`BR:160`, `BR:440-455`).
- **Five wearable items still switch a character to the old picture.** The bridge is always built when the race has a pack; `PC:4499-4509` forces `strict_items` off during creation. `strict_items` (`BR:130`) only decides which rig is shown, through `_ok()` (`BR:2079-2080`) in `_rig2_tick`. No template or faction spawns the five items.
- **The A/B tests keep no stored baseline.** `tests/rig2_ab_fight_test.gd` and `tests/rig2_ab_cull_test.gd` contain no `FileAccess` call; they compare a live flag-off run with a live flag-on run.
- **The flag is off by default and nothing is merged.** `project.godot` has no `rig2` entry. `docs/rigging_rewrite.md:3` says nothing is merged to main. HEAD is 35 commits ahead of the merge base; main is 18 ahead and has changed `PC` (+35/-1).
- **Animation rounds 1, 3 and 4 are marked "not yet approved by the user"** (`docs/rigging_rewrite.md:883, 893, 894`). The steer doc has no such line for round 2 (hit and death); its status is not stated.

### Corrections to earlier surveys (checked in code)

| Question | Finding | Evidence |
|---|---|---|
| Does a held weapon with no pack cause a fallback? | No. Only worn slots count as missing. | `BR:590-607` (not re-read in this pass; both critics confirmed) |
| Is the "hand follows the old grip" branch dead? | No. It still runs for flag off, for stand-by characters and for dead characters. It can go in Stage 5 at the earliest. | `PC:318-328`; `BR:1376`, `BR:1383` |
| Do the legs items have old-rig art? | Yes, on 34 of 52 scenes. | critic check; not re-counted |
| Can the bridge be stored in `character_rig`? | Partly. `actions`, `set_arm_ik`, `clear_arm_ik` are real; `play_action`, `set_moving` and the garment and equipment setters are no-ops. | `BR:2356-2373` |
| Does anything set `rig_pack` or `rig_variant`? | No. They are read only at `BR:475-476`. | `BR:475-476` |
| Does the bridge's node name collide with the rebuild teardown? | No in the game path. The bridge names itself `CharacterRig` in `_init` (`BR:312`), but `PC:4507` renames it `Rig2Bridge` before `add_child`, so the teardown list at `PC:3362` does not match it. Not run. | `BR:312`; `PC:4507`; `PC:3362` |
| Are the bow shot-origin numbers in the docs? | Yes: 13.1 px mean, 18.0 max. The steer doc still quotes the older 19.6. | `docs/rig2_in_game_testing.md:116, 118, 124`; `docs/rigging_rewrite.md:896` |

## 2. Blockers

| # | Must be true before deletion | Evidence | Effort | Depends on |
|---|---|---|---|---|
| K1 | Races carry a pack key that does not name the old scene (`body.rig_pack` in `data/races.json`, set by `RaceDatabase`, field on `PC`). Every reader moves: the bridge's two paths, `hand_reach.py`, the showcase, the capture log line. | `BR:457-481`; `BR:160`, `BR:440-455`; `Global/RaceDatabase.gd:175-176`; `tools/rigkit/hand_reach.py:49, 82`; `tests/rig2_showcase.gd:353`; `tests/rig2_capture.gd:358` | S–M | — |
| K2 | Default clothing is keyed on "race has a pack", not `body.rig_scene`. The same gate serves spawn (`_ensure_clothed`) and NPC restore (`clothe_if_bare`). | `Characters/TopDownCharacterDatabase.gd:502-505, 519-522, 530-541`; `Game.gd:798` | S | K1 |
| K3 | rig2 builds without the old scene: body setup is entered for a race with `rig_pack`, rig2 is first choice, and it owns visibility and ordering. `rig_scene_path` stays populated until Stage 6, because blanking it early sends 16 rigged races to legacy part sprites. | `PC:3404`, `PC:3413-3415`, `PC:4193-4208`, `PC:4489-4521` | M | K1 |
| K4 | Side effects of `_setup_character_rig` move to the rig2 setup: facing south, hiding the Line2D body, `use_sprite_overlays`. | `PC:4341-4349`, `PC:4739-4747` | S | K3 |
| K5 | "Has a rig" stops meaning `character_rig != null` in `_process`, the paused branch, `_ready`, the cast gate and attack play. | `PC:1075`, `PC:4775`, `PC:4808`, `PC:9546`, `PC:4656` | S–M | K3 |
| K6 | Clip-or-IK choice and arm aim go straight to the bridge. Holders of dead characters get a rig2 source. | `PC:4656-4668`; `BR:2356-2364`; `BR:1383` | M | K3 |
| K7 | Wearables stop going to the old rig, and flat equipment icons stay hidden on rig2 characters. | `PC:7311-7340`, `PC:3416-3420` | S–M | K3 |
| K8 | No character is ever shown on the old picture: `_ok()` is always true, because the five worn items have packs or `strict_items` is false by decision. | `BR:130`, `BR:2079-2080`; `PC:4499-4509` | S code, or 5 × S–M art | G6 |
| K9 | A stored gameplay baseline exists (golden logs for the character and weapon channels, flag on), with a rule for re-recording after a clip retune. | no `FileAccess` in `tests/rig2_ab_fight_test.gd` or `rig2_ab_cull_test.gd` | M | G1–G3 |
| K10 | Wardrobe guards are ported to rig2: `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check`, `npc_race_persistence_check`. Three of them read `c.skeletal_rig`. The steer doc also asks for `RigProbe`'s invariants (IK lands on target, reach loss) to be ported. | `tests/spawn_clothing_check.gd:37`, `orc_rig_check.gd:28`, `npc_race_persistence_check.gd:28`; `docs/rigging_rewrite.md:865, 876` | M | K1, K3 |
| K11 | rig2 tests stop pinning coexistence. | `tests/rig2_ab_fight_test.gd:784-795` (asserts on `rig_scene_path`), `rig2_flag_off_test`, `rig2_bench`, `rig2_hit_area_test`, `rig2_cast_test.gd:945` | M | K1, K9 |
| K12 | You have approved animation rounds 1, 3 and 4, and looked at the new rig in a real renderer. | `docs/rigging_rewrite.md:883, 893, 894` | user time | G15 |
| K13 | Old-rig content on the two intro branches has rig2 packs before it merges, or those branches merge after Stage 4. Both branches add `gullmen_*` and `neurovore_*` folders (85 and 93 files each) and 11 to 13 files in each of `human`, `human_female`, `half_orc_female`, `half_orc_male`. `game-dialogue-editing` also adds six `northman_*` folders. | `git diff --name-only <merge-base> <branch> -- RigCharacters`; contents of the added files not inspected | 4 M + 6 S–M + 5 M + 1 L (survey estimate) | G9 |
| K14 | Nothing can re-create `RigCharacters/`: the external generator is archived (36 uncommitted paths there today; `tools/install_tfa.py` writes into TFA), and the in-repo `tools/scratch_races/*.py` on the intro branches is retired or re-pointed at `Rigs/races`. | `git status --short` in the generator repo; `git ls-tree` of `tools/scratch_races/` on both branches | S | G9 |
| K15 | The bridge has a real one-shot clip call, and cutscene emotes use it. Today `play_action` is a no-op, so an emote step's `anim` key would do nothing and raise no warning. No data row uses `anim` yet. | intro branch `Global/CutsceneDirector.gd:3515-3519`; `BR:2371-2372` | M | G9 |
| K16 | Swim and flight visuals act on the rig2 node. Today they set scale and tint on the hidden old node. | intro branch `PC:662, 789-790, 3245-3251` | S | G9 |
| K17 | `PC` no longer uses `SkeletalBodyRig` (51 references, typed field at `PC:211`) before `Characters/skeletal_body_rig.gd` is deleted. Otherwise `PC` does not parse. | `PC:211`, `PC:4206-4208`, `PC:8315-8316`; grep count | S–M | K3, G13 |
| K18 | A failed rig2 build has a defined result. Today a failed rig scene falls through to legacy part sprites or `SkeletalBodyRig`. 49 templates carry their own `body_sprites`, and 16 of the 26 rigged races have `body_sprites` in `data/races.json`. | `PC:4197-4208`; count over `data/TopDownCharacters.json` and `data/races.json` | S | G13 |
| K19 | The rig2 branch is merged to main with your approval. | `docs/rigging_rewrite.md:3`; `git rev-list --count` | S plus conflicts in `PC` | G12 |

**Not blockers:**

- **13 packless held weapons.** They get a generic fist hold.
- **9 unrigged races** (carapacians, centaur, pixie, bugaboo, troll, wolf, bear, horse, rat). They never touch `RigCharacters/`.
- **Saves.** The NPC snapshot stores `race_id` and gender (`Game.gd:885-889, 5961`); whether any save file is written was not verified.
- **Missing poses** (sit, block, prone and the rest). Neither rig has them.
- **`steel_pauldrons`.** `Shoulders` is not a slot the rigs draw (`PC:7313-7318`, `BR:107`).
- **Hands slot.** `leather_glove` and `plate_gauntlet` packs exist, but neither rig has a `hands` slot (`BR:107`; `PC:7313-7318`).

## 3. Staged plan

Every stage through 5 can be undone by a revert; the old assets stay on disk until Stage 6. Stages 2 to 4 can also be undone at run time with `--no-rig2`.

### Stage 0: Prep and baselines (M)

- **Entry:** none.
- **Work:**
  - K1, additively: add `rig_pack` beside `rig_scene`; move the bridge's two readers, `hand_reach.py` and the showcase to it.
  - K2.
  - K9: a recorder that writes the flag-on character and weapon channels of the fight and cull tests to `tests/fixtures/`. Re-record rule: a commit that changes a clip, a hold or `hand_reach` re-records the weapon channel in the same commit and states the delta; the character channel must not change.
  - A data sweep: every worn item on every template and faction resolves to a pack. It must include the `Cape` slot name as well as `Back`.
  - New tests that Stage 4 will need: spawn facing, flat icons (none on rig2 characters, restored on unrigged races), restored corpse after a warp, `clothe_if_bare` on restore.
  - Two small gameplay tests: door and crate hits; wall-adjacent and point-blank shots.
  - `rig2_weapon_tip_test` over all 52 packs.
  - One stored `rig2_bench` run and one `perrow_load_bench` run (it lives on main), each repeated three times on a quiet machine.
- **Gate:** the rig2 suite is green with the flag on and off; `spawn_clothing_check` is green; the sweep is green.
- **You see:** nothing.
- **Rollback:** revert.

#### Stage 0: what landed (2026-12-11, not committed)

Nothing here changes what the game does. Before and after logs of the whole list agree (the rig2 suite, `melee_geometry_check`, `melee_arc_check`, `melee_reach_check`, `spawn_clothing_check`, each also with `-- --rig2`, the showcase smoke and the three Python gates); `rig2_flag_off_test` still loads no rig2 script (28 checks, 8 scripts).

- **K1.** `data/races.json` has `body.rig_pack` (`{female, male}`, a `Rigs/races` folder name) beside `rig_scene` on all 26 rigged races. `RaceDatabase` copies it to the new field `ProceduralCharacter.rig_pack`. `Rig2Bridge.pack_id`, `tools/rigkit/hand_reach.py` and the showcase read it; a row that has only `rig_scene` is still read by its scene folder. The old rig does not read it. Guard: `tests/rig_pack_key_test` (the two keys agree on every race and gender, every `Rigs/races` folder is named, the bridge resolves the same pack by field, by scene and from data). The `hand_reach` table is identical before and after.
- **K2.** `TopDownCharacterDatabase._default_clothing_entry` asks "does the race name a rig pack" in place of "does it name a rig scene". Guard: `tests/default_clothing_gate_test`, a stored table of the default clothing of every template (100 lines, recorded before the change, identical after).
- **K9.** `rig2_ab_fight_test` and `rig2_ab_cull_test` now compare their flag-on run with stored logs in `tests/fixtures/rig2_golden/` (`-- --record-golden` writes them). The character channel is compared exactly. The weapon channel is compared with a tolerance, because it is not reproducible to the last digit between two processes: 0.25 px, and 2 px for the rows of a character that only stands in the cull test (stored apart in `cull_weapon_standing.txt`; measured up to 0.5 px). **Re-record rule:** a commit that changes a clip, a hold or `hand_reach` re-records the weapon channel in the same commit and states the delta; the character channel must not change.
- **Worn-item sweep, a hard gate (G6).** `tests/rig2_worn_item_sweep_test`: 22 worn items, 17 with a pack. The 5 without are listed in the test as known exceptions (`steel_greaves`, `shadow_cloak`, `leather_backpack`, `leather_pants`, `armored_leggings`); no template, faction or data file hands any of them out. The `Cape` slot is swept (`red_travel_cape`). A new packless item, or a known one that starts to be handed out, fails the test.
- **The four Stage 4 tests** are one file, `tests/rig_spawn_restore_baseline_test`, with a stored table of today's behaviour, flag off and on (`tests/fixtures/rig_spawn_restore_baseline.txt`). What it records that Stage 4 must decide on, not copy blindly:
  - A corpse restored after a warp wears nothing (`_enter_corpse_state` drops the worn marks before the snapshot), so with the flag on a corpse lies dressed before a warp and bare after it.
  - With the flag off, `rebuild_visuals` on a restored corpse shows the old rig beside the tombstone.
  - A rigged character wearing a packless item stands on the old rig with the flag on (the fallback Stage 3 removes).
- **Guard tests for G1 and G2:** `tests/rig2_object_shot_guard_test`, with a stored table (`tests/fixtures/rig2_object_shot_guard.txt`). It asserts what holds with both flags and prints the rest as `OPEN` lines. **The conditions on G1 and G2 are not all met with the flag on:**
  - Asserted and green: a door 12 or 24 px off the body is hit by every weapon; a 64 px wall is never shot through; a wall beside the line of fire does not stop a shot.
  - Point blank, flag on: a pistol shot at a body touching the shooter hits nothing for the human male (muzzle 67 px ahead of the centre) and for the orc at 0 and 8 px (muzzle 84 px). With the flag off every point-blank shot hits.
  - A 16 px wall right in front of the shooter is shot through in 5 cases with the flag off and 13 with it on (the muzzle is beyond the wall).
  - Crates: an orc with a dagger misses a crate straight ahead at all three distances with the flag on; with the flag off every crate is hit.
  - Doors touching the attacker: the flag-off human male misses with 5 of 6 weapons; with the flag on only the orc's longsword misses. Here the new rig is the better one.
- **G1 / G2 fixes (2026-12-11, after the user's "fix them"; not committed).** The three flag-on failures above are closed, and the guard test now asserts them over 11 bodies (the four above plus orc female, half-orc, saurian, sobruaro male and female, draconian, gnome) and the short one-handers (dagger, stilleto, rapier, sickle, shortsword). Flag off is unchanged: all 56 flag-off lines of the old table are in the new one verbatim.
  - **Shots (G2).** Cause: a shot started at the muzzle and nothing looked at the way from the body to the muzzle; the rig2 arm holds the muzzle 50 to 84 px ahead of the body centre. Fix: `Projectile.launch_swept` (`Abilities/Projectile.gd`) sweeps from the shooter's body centre out to the muzzle before the shot flies and reports whatever stands there as a normal `hit`; `Game.spawn_projectile` calls it only when rig2 draws the shooter (`_rig2_on`), so the old rig launches as before. `get_weapon_tip_world_position` is not changed (a clear shot still starts at the muzzle, 0 px travelled; asserted). Point-blank shots that hit nothing, flag on: 3 -> 0 (0 of 88 cells over the wider table). Shots through a 16 px wall, flag on: 13 -> 0 (0 of 66). Flag off keeps its own thin-wall cases (5 in the old table, 14 in the wider one); they go with the old rig, or the `if` is dropped at Stage 2. Side effect: a rig2 gun arm that pokes through a thin wall or a body standing AHEAD now hits that wall or body. A body that only covers the shooter's centre is left out of the sweep (review fix, same day): characters do not block each other, so an ally right behind, beside or on the very spot, or a deck walker a storey up (elevation more than 0.5 apart, the `get_separation_vector` rule), took the shot meant for the target ahead (30 of 30 review cells); "ahead" means more ahead along the shot than to the side. Such a body is an ordinary target again once the shot is in flight. Guard cells `bodies about` (behind 10 / 20, same spot, left / right 20, a storey up 12 px ahead), flag on asserted TARGET.
  - **Orc dagger at the crate (G1): the thrust lane.** Cause: the `thrust` clip stabs straight ahead along the shoulder's lane, 8 to 20 px to the weapon hand's side of the facing line (orc male 20.1 px; a 38 px crate's side is at 19), where the old rig's hand stabbed along the facing line. Not reach, not the dropped push (G3), not the hit window. A first fix crossed the clip 16 degrees inward; review showed it only just cleared the centred crate (86 of 280 narrow-object cells still worse than the old rig: 16 / 24 / 32 px boxes on the facing line, the crate 5 or 10 px to the off-hand side), and it changed an approved clip. **It was taken back: `thrust.json`, `clips.json` and both fixtures are as at HEAD, the thrust looks as approved.** The fix is in the hit area instead (`Rig2Bridge._sync_thrust_lane`, "THE THRUST LANE"): from the clip's `windup_end` mark on, the thrusting hand's weapon `hitbox` gets one more shape, the convex hull of the blade's rectangle and the same rectangle moved sideways onto the facing line. Nothing reaches further forward or further out than the drawn blade. Objects only (the hit area's mask has no characters); `thrust`, `thrust_left`, `thrust_2h`. Result, flag on: every thrusting blade strikes every crate cell and every NARROW cell (16 and 24 px boxes on the facing line, crate at -10 / +10 px, 0 and 12 px off the body) on all 11 bodies; the review's 86 worse cells -> 0, and the old rig itself misses 30 of the 296 NARROW cells with a thrusting blade. What the user should know: a thrust can now break a thing the drawn blade passes up to 20 px beside, as long as the thing reaches the strip between blade and facing line.
  - **Golden logs.** Character channel unchanged (fight 811 of 811, cull 7543 of 7543). Weapon channel re-recorded for the thrust lane: `fight_weapon.txt` 1003 -> 1102 lines (object hits 375 -> 474: B's spear 97 -> 190, C's dagger 12 -> 18, A's longsword 266 unchanged; flag off has 685), `cull_weapon.txt` 742 -> 798 (object hits 171 -> 227: L's spear 65 -> 118, H's dagger 5 -> 8); tips and shot lines as before (a few tip lines differ by 0.03 px of run noise); `cull_weapon_standing.txt` unchanged. `rig2_pose_fixture.json` and `rig2_skin_fixture.json` are as at HEAD.
  - **Still OPEN.** (1) Doors the attacker touches (the blade lies beyond the 12 px leaf): flag off 10 cells, flag on 2 (orc longsword, shortsword). (1b) **New, found by the NARROW cells, not yet put to the user:** 7 cells where a SLASHING blade with the flag on misses a narrow thing the old rig's struck (`NARROW_OPEN`): a 16 px box the attacker touches (human longsword; orc longsword, greatsword, sickle, shortsword: the touched-door class) and a dwarf's sickle 12 px off (16 px box, crate +10 px: the reach class below). (1c) A thing wholly on the off-hand side of the facing line is out of a thrust's lane: the orc male's spear misses a crate 30 px to that side where the old rig's long diagonal reached it (review cells, not in the guard table). (1d) Both flags, older than this work: a thrust strikes a crate standing behind an 8 px wall that touches the attacker (25 of 25 review pairs); a shot in flight has no elevation rule (a body a storey up that the muzzle itself is inside takes the shot). (2) **New, found by the wider table, not yet put to the user:** with the flag on a short SLASHING blade ends 0.4 to 3.9 px short of a door or crate 24 px off the body where the old rig's reached: sickle for human female, dwarf, gnome; shortsword for gnome; sobruaro male sickle at the crate (9 cells, `REACH_OPEN` in the test; any other flag-on miss fails). It is the `swing_right` clip's forward reach (the blade crosses the front 45 degrees off the facing, the old rig's 20), not the hand's lane; closing it means retuning the swing clip, which moves most of the weapon channel.
- **Tip test over all 52 packs:** `rig2_weapon_tip_test -- --all-packs` (a survey; the default run is unchanged). 144 rows measured, 31 outside the 12 px tolerance. Five races have a male / female gap above 12 px (G4): human 16.9, orc 18.3, goluna 29.1, cerebrals 23.4, dhampir 12.9. Goatmen and grimalkin are not measured: they spawn with a racial ability in the main hand and the harness cannot arm them.
- **Bench baseline:** `tests/fixtures/rig2_bench_baseline.txt`, three runs of `tests/rig2_bench` on a machine that was not quiet. Treat the spread between the runs as the noise.
- **Not done:** `perrow_load_bench` (it is on main, not on this branch; record it in Stage 1 after the merge).

### Stage 1: Merge to main (S plus conflicts)

- **Entry:** Stage 0; your approval to merge (G12).
- **Work:** merge main into the branch, resolve `PC`, re-run the suite, merge to main with the flag off.
- **Gate:** flag-off suite green on main; `rig2_flag_off_test` green.
- **You see:** nothing; the flag is off.
- **Rollback:** revert the merge.

### Stage 2: Default on (S)

- **Entry:** K12; decisions G1 to G3.
- **Work:**
  - Set `rig2/enabled = true` in `project.godot`; keep `--no-rig2`.
  - In `_rig2_tick`, log one line per character each time the shown rig changes to the old one: `RIG2-STANDBY <name> <race> <unsupported list>`.
  - Turn `rig2_flag_off_test` into a "kill switch works" test.
  - Re-baseline `perrow_load_bench`.
- **Gate:** golden logs match; `rig2_capture -- --game --dry` reports every character of `tg_hillside_lower` on rig2; a soak of the agreed length (G14) has no `RIG2-STANDBY` line other than for the five known items.
- **You see:** the new rig everywhere; corpses as bodies instead of tombstones; two-handed and cast clips; a hitch of 230 to 260 ms at the first character (doc figure, not re-measured).
- **Rollback:** flip the setting.

### Stage 3: No fallback (S code plus art)

- **Entry:** Stage 2 soak clean; decision G6.
- **Work:** land the worn packs (Appendix A) and, if G6 says so, set `strict_items = false`. The sweep becomes a hard failure. Remove the stand-by state from `_rig2_tick`.
- **Gate:** sweep green; `rig2_showcase --smoke` shows 0 refusals; the mid-swing backpack scenario in `rig2_ab_fight_test` is re-pointed; zero `RIG2-STANDBY` lines in a soak.
- **You see:** the five items drawn on rig2, or not drawn, per G6. No character flips to the old picture.
- **Rollback:** restore `strict_items`.

### Stage 4: rig2 builds alone (L)

- **Entry:** Stage 3; decision G13.
- **Work:**
  - K3 to K7, K17 and K18 in one change. `rig_scene_path` stays populated; the old scene is instantiated only under `--no-rig2`.
  - Death, corpse and rebuild stop naming the old node (`PC:8315-8321`, `PC:3362`, `PC:3413-3415`).
  - `_rig2_old_run` (`PC:4566-4583`) goes with the old node.
  - K10 test ports.
  - If the intro branches have merged: K15 and K16.
- **Gate:**
  - Golden logs identical on the character channel; weapon channel identical or re-recorded with a stated reason.
  - Ported K10 tests and the four Stage 0 tests green.
  - `rig2_bench` and `perrow_load_bench` medians no worse than the stored runs by more than 10 %.
  - A soak of the agreed length with no script error.
- **You see:** possibly faster spawns. The docs put `rebuild_visuals` at 330 to 400 ms per character with the flag off (`docs/rig2_in_game_testing.md:99`); how much of that is the old rig was never measured.
- **Rollback:** `--no-rig2` still runs the old path.

### Stage 5: Remove the old code paths and the flag (M)

- **Entry:** Stage 4 soak (G14); decision G8.
- **Work:**
  - K11.
  - Delete from `PC`: `character_rig`, `_rig_grip_*`, `_rig_finger_reach`, `_held_item_clearance`, `RIG_HOLDER_Z_*`, the old-grip branch at `PC:318-328`, the wearable block with `RIG_WEARABLE_ALIASES`, `_setup_character_rig`, `_sync_character_rig`, `rig_scale` and `RIG_DEFAULT_SCALE` (`PC:222, 350, 4330-4332`), and all `skeletal_rig` code.
  - Type the bridge and drop the lazy loader.
  - Delete `EditorScripts/probe_rig.gd`, `probe_rig_smoke.gd`, `probe_mixer.gd`, `RigProbe.tscn`, `RigSmoke.tscn`, `MixerProbe.tscn` and their `.uid` files. They use the `CharacterRig` class, so they must go before `RigCharacters/CharacterRig.gd`.
  - Delete `walk_cycle_shot`, `djargo_shot` and `melee_reach_check`.
- **Gate:** full suite, golden logs and wardrobe guards green. A grep for `character_rig`, `RigCharacters`, `CharacterRig` and `SkeletalBodyRig` over `*.gd`, `*.tscn` and `*.py` matches only this allow-list: `RigCharacters/` itself, `data/races.json`, `Characters/skeletal_body_rig.gd`, `scripts/`, comments in `BR`, `tools/rigkit/hand_reach.py`, `import_legacy.py`, `pack_check.py`, `pose.py`.
- **You see:** nothing.
- **Rollback:** revert; the assets are still present.

### Stage 6: Delete (S; not reversible in practice)

- **Entry:** Stage 5 green; K13 and K14 resolved; your go-ahead.
- **Work:**
  - Remove `rig_scene` and `rig_scale` from `data/races.json` and `Global/RaceDatabase.gd:175-176`. Adjust `tools/rigkit/pack_check.py:12, 69`; mark `import_legacy.py` dead (it raises without `rig_scale`, `:100`).
  - Delete `RigCharacters/` (4,512 tracked files, 374 MB, not in LFS).
  - Delete `Characters/skeletal_body_rig.gd`, the two `body_manifest.json` files, `scripts/extract_body_parts.py` with its config, `scripts/_preview_body.py`, `extract_male_elf_body_parts.py` and `process_male_elf_isolated.py` (sibling names from a critic; not re-listed).
  - Remove `body_sprites` from the 16 rigged races and the 49 templates, per G13.
  - One headless `--import` to rescan the class cache (`.godot/global_script_class_cache.cfg` holds `CharacterRig`) and drop the import cache.
  - Update the docs and memory notes.
- **Gate:** project parse check, full suite, `rig2_capture -- --game --dry`.
- **You see:** a smaller checkout. History and the remote do not shrink.

### Later (optional)

- Delete `Rigs/races/*/legacy` (40 MiB). Dependents to change first: `tools/rigkit/gen_plan.py` (headsize, `legacy_pack`), `draft_td.py:437, 531`, `gen_item.py:1477-1481`, `export_parity.py`, `skin.py`, `build_race.py` (line refs for the last three from a critic); and three tests with fixtures: `rig2_parity_test.gd:284`, `rig2_posed_test.gd:41-44`, `rig2_skin_test.gd:74-75, 296`.
- Prune `Characters/Assets/Body Parts/` art for rigged races and `body_part_sprites.gd` use for them (`docs/rigging_rewrite.md:867`). Needs a reachability audit.
- Rewrite history to reclaim the blobs.
- Move the nine unrigged races to rig2.
- Port the Skaarsgaardian gear (G16).

## 4. Content gaps

| Area | Total | On rig2 | Gap | Blocks deletion? |
|---|---|---|---|---|
| Worn items (Head 6, Torso 8, Back 2, Cape 2, Legs 2, Feet 2) | 22 | 17 | 5 | Yes (K8) |
| Held items | 36 | 23 | 13 | No |
| Rigged race folders | 52 | 52 | 0 | — |
| Races with no rig on either side | 9 of 35 | 0 | 9 | No |
| In-game clips the old rig plays | 6 | 6 (18 built) | 0 | — |
| Intro branches: new race folders / worn items | 10 / 5 | 0 / 0 | 15, plus tentacles and the files added to 4 existing folders | Yes at merge (K13) |
| Skaarsgaardian gear (uncommitted in the generator repo, `docs/rigging_rewrite.md:64`) | 5 pieces | 0 | 5 | Your call (G16) |

- **Capes and backpacks share one rig2 `back` slot.** Capes are `equip_slot: "Cape"` in `data/Items.json`.
- **Packs with no item row:** `chain_shirt`, `great_helm`, `plate_sabaton`, `leather_glove`, `plate_gauntlet` (survey; not re-checked).
- **Missing alias:** `venonan_vestments` is aliased at `PC:7311` but not in the bridge's alias table; it resolves through the pack's `item_ids` (critic confirmed).
- **Open art on default packs:** the naga_male tail cut and the curled relaxed hand (from the steer doc).

## 5. Decisions

| # | Decision | Facts | Recommendation |
|---|---|---|---|
| G1 | Accept the rig2 object-hit footprint | Peg test 685 → 392; cull test 256 → 184 (docs) | Accept, because the hit area now equals the drawn blade. Add the door and crate test first. |
| G2 | Accept moved shot origins | Bow 13.1 px mean, 18.0 max; pistol 15.0 mean, 18.0 max (`docs/rig2_in_game_testing.md:116, 124`; `docs/design/rig2_animation.md:339`) | Accept after the wall-adjacent and point-blank cases pass. |
| G3 | Drop the short-weapon outward push | Old rig: 5.6 to 8.9 px for daggers and pistols; rig2: 0 (docs) | Accept, and delete `_held_item_clearance` in Stage 5. |
| G4 | Per-gender `hand_reach` | Survey figures; not verified | Run the 52-pack tip test first; split by gender only where the measured gap exceeds 12 px. |
| G5 | Mephistkin `hand_reach` 55.5 → 56.0 | Survey figure; not verified | Approve. |
| G6 | Packless worn items | 5 items; none spawned | Make the three cheap packs (`steel_greaves`, `shadow_cloak`, `leather_backpack`), set `strict_items = false`, and make the sweep a hard gate. Legs items then draw nothing until a legs pack exists. |
| G7 | Corpse picture | rig2 body against a tombstone | Body everywhere; tombstone only for unrigged races. |
| G8 | Kill switch | Keeping `--no-rig2` keeps the old code and 374 MB | Keep through the Stage 4 soak; remove in Stage 5. |
| G9 | Intro branches | Two branches carry old-rig folders, a cutscene clip hook, swim and flight visuals, and an in-repo folder cloner | Stop adding old-rig content there now. Either merge them before Stage 4 and take K13, K15 and K16 as port items, or rebase them after Stage 4. |
| G10 | Timing authority | rig2 clips are phase-locked to `attack_animator` (docs) | Keep `Weapons/attack_animator.gd` as is. |
| G11 | Scope of "old rig" | Nine races use part sprites or Line2D bodies | Scope is `RigCharacters/` plus `SkeletalBodyRig`; the nine races come later. |
| G12 | Merge to main | 35 commits ahead, main 18 ahead, `PC` changed on both | Merge with the flag off as Stage 1, before the default flips. |
| G13 | Failed rig2 build | Today's fall-through draws legacy part sprites with a warning | Hard error in tests and a loud warning plus the Line2D body in game; delete the `body_sprites` of rigged races and templates in Stage 6. |
| G14 | Soak length | No measure exists | One play session of at least an hour on the launch map per soak, with the log checked afterwards. |
| G15 | Windowed look | `rig2_capture` needs a real renderer; you have asked for no popup windows | One batched, announced off-screen capture run; pass means you have looked at the sheets and named no blocker. |
| G16 | Skaarsgaardian gear | 5 pieces, 4 races, uncommitted in the generator repo | Decide whether it is ported to `Rigs/items` before the generator is archived. |

## 6. Risks

- **The baseline is lost if Stage 4 starts before K9.**
- **Golden logs go stale.** The weapon channel depends on clips by design, and rounds 1, 3 and 4, the naga tail and the relaxed hand are all still open. Without the re-record rule the gate is meaningless.
- **Naked or icon-covered NPCs.** K2 and K7 are small but regress every spawn and every restore if missed.
- **Invisible gear.** After Stage 3 a packless worn item draws nothing; only the sweep catches it.
- **Never seen on a GPU.** All perf numbers are headless, and the bench notes were taken on a shared machine (`docs/rig2_in_game_testing.md:114-116`).
- **Intro-branch drift.** Each new old-rig folder adds porting work. Both branches change `PC` and `data/races.json` by about 1,600 lines against the merge base, which will conflict with Stage 4.
- **Folder re-creation.** The generator repo and `tools/scratch_races/clone.py` can both write new `RigCharacters/` folders until K14 is done.
- **Disk.** C: has 30 GB free of 952 GB. Each worktree carries `RigCharacters/` (374 MB) and `Rigs/` (94 MB) plus both import caches until Stage 6.
- **Shared checkout.** Other sessions edit `Rigs/items` and naga art now; `PC` is the single collision point.
- **History does not shrink** unless it is rewritten.

## 7. Parallel work streams

| Stream | Files | Collides with |
|---|---|---|
| A. Core switch (K1–K7, K17, K18; Stages 1, 2, 4, 5) | `PC`, `BR`, `Global/RaceDatabase.gd`, `TopDownCharacterDatabase.gd`, `data/races.json`, `project.godot` | Single owner; serial. |
| B. Item packs | New folders under `Rigs/items/` | The robes work: leave `dark_robes` alone. |
| C. New tests and fixtures | New files under `tests/` and `tests/fixtures/` | None. |
| D. Tip test over 52 packs, then `hand_reach` | `tests/rig2_weapon_tip_test.gd` | `data/races.json` writes go through A. |
| E. Intro-branch port (K13, K15, K16) | Its own worktree; new `Rigs/races/` folders | The naga art: avoid `Rigs/races/naga_*`. |
| F. Wardrobe test ports (K10) | Four existing tests | Needs K1's field name. |
| G. Docs, memory, generator archive | `docs/*`, memory folder, external repo | None. |

## 8. Quick wins

1. Record the golden logs before anything else moves (K9).
2. Add `rig_pack` to `data/races.json` additively (K1).
3. Add `steel_greaves` to the `plate_sabaton` pack's `item_ids`.
4. Make `shadow_cloak` a recolour of `red_cape`.
5. Add the `venonan_vestments` alias to the bridge.
6. Tell the intro-branch sessions to stop cloning old-rig folders (K14).
7. Correct `docs/rigging_rewrite.md:896` (19.6 px is superseded by 13.1 and 15.0).

## 9. Not verified

- Whether any save file is written.
- Whether round 2 (hit and death) is approved.
- What the files added to `human`, `human_female`, `half_orc_female` and `half_orc_male` on the intro branches are.
- Whether the Terrain Generation gate references in `C:/dev/tg_gate_refs` include characters.
- The 230 to 260 ms first-character hitch, the attack-heavy scene cost, the import cache size, the git object count, and the guard weapon-roll share: all quoted from docs or surveys.
- G4 and G5 figures.
- The effort estimate for K13.
- Runtime behaviour of park and drop once no old rig exists (read, not run).
- A critic's claim that `rig2_ab_cull_test`, `rig2_weapon_tip_test`, `rig2_two_hand_test` and `rig2_animator_test` read old-rig `PC` internals was checked and not confirmed: a grep finds such reads only in `rig2_ab_fight_test`, `rig2_bench`, `rig2_flag_off_test`, `rig2_hit_area_test` and `rig2_cast_test.gd:945`.
- A critic's claim that only four rigged races have `body_sprites` was checked and is wrong: 16 do.

## Appendix A: Items

**Worn, no pack (5):**

| Item | Old-rig art | Cheapest route |
|---|---|---|
| `leather_backpack` | all 52 scenes | New back pack modelled on `adventurer_pack` (M) |
| `shadow_cloak` | all 52 | Recolour of `red_cape` (S–M) |
| `steel_greaves` | all 52 | Alias to `plate_sabaton` (S) |
| `leather_pants` | 34 of 52 | First legs pack (M) |
| `armored_leggings` | 34 of 52 | Recolour once pants exist (S) |

**Held, no pack (13):** `shortsword`, `flaming_sword`, `match_striker`, `ghost_buster_sword`, `battle_axe`, `frost_axe`, `holy_mace`, `warhammer`, `heartbreaker`, `chrome_smoker`, `halberd`, `longbow`, `light_crossbow`.

**Covered worn (17):**

- Head: `kettle_helm`, `fancy_metal_helmet`, `full_face_helmet`, `golden_crown_helm`, `dark_hood`, `purple_hood`.
- Torso: `venonan_vestments`, `breastplate_2`, `leather_armor`, `legionnaires_armor`, `dark_robes`, `padded_vest`, `peasant's_stained_shirt`, `noble's_blouse`.
- Back and Cape: `adventurer's_pack`, `red_travel_cape`.
- Feet: `leather_boots`.

**Covered held (23):** `longsword`, `pensword`, `winters_grip`, `prod_of_justice`, `handaxe`, `rapier`, `pike`, `sickle`, `staff`, `maul`, `great_axe`, `great_club`, `hammer`, `glaive`, `dagger`, `stilleto`, `spear`, `mace`, `shortbow`, `pistol`, `greatsword`, `buckler`, `iron_shield`.

**Intro branch worn (5, survey):** `nasal_helm`, `spangenhelm`, `fur_cloak`, `fur_boots`, `fur_kilt`.

**Old-rig baked layers with no pack:** `EQ_back_leather_backpack`, `EQ_back_shadow_cloak`, `EQ_feet_steel_greaves`, `EQ_head_sallet` (no item row), `EQ_legs_armored_leggings`, `EQ_legs_leather_pants` (critic count; not re-counted).

## Appendix B: Races and creatures

- **Rigged, full parity:** 52 folders, 26 of 35 races.
- **No rig on either side (9):** `wolf`, `bear`, `horse`, `centaur` (quadruped part sprites); `rat`; `carapacians` (legacy bipedal sprites); `pixie`, `bugaboo`, `troll` (Line2D body).
- **Rigged races that also carry `body_sprites` (16):** human, halfling, half_elf, quadrelf, dwarf, kobold, saurian, mephistkin, orc, draconian, goatmen, dhampir, high_elf, aedelf, grimalkin, human_undead.
- **Intro branches:** `gullmen_*` and `neurovore_*` on both; six `northman_*` folders on `game-dialogue-editing` only.

## Appendix C: Animations

| Clip or pose | Old rig in game | rig2 |
|---|---|---|
| `idle`, `walk`, `swing_right`, `swing_left`, `thrust`, `bow_draw` | yes | yes |
| `thrust_left`, `shoot`, `shoot_left`, `cast`, `cast_left`, `cast_self` | arm IK only | yes |
| `guard_2h`, `swing_2h`, `thrust_2h` | none | yes |
| `hit_react`, `death`, `death_mirror` | baked, never called | yes |
| `cheer`, `drink`, `laugh`, `shield_guard` | baked, never called on this branch; the intro-branch cutscene hook would call them | drafts, not built; no one-shot call on the bridge (K15) |
| Crossbow clip, face-down death, tentacle sway | none | none |
| Sit, sleep, prone, crouch, block, parry, dodge, mounted, carry, climb, reload, throw | none | none |

## Appendix D: Tests

| Fate | Tests |
|---|---|
| Convert to golden logs | `rig2_ab_fight_test` (also drop the `rig_scene_path` asserts at `:784-795`), `rig2_ab_cull_test` |
| Trim the flag-off half | `rig2_hit_area_test`, `rig2_weapon_tip_test`, `rig2_cast_test` |
| Re-point to `rig_pack` | `rig2_showcase` (`:353`), `rig2_capture` (`:358`), and the fake hosts in `rig2_animator_test`, `rig2_cast_test`, `rig2_hit_death_test`, `rig2_two_hand_test` |
| Rewrite part 2 | `rig2_bench` |
| Port to rig2 | `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check`, `npc_race_persistence_check`; `RigProbe` invariants |
| Turn into a kill-switch test, then retire in Stage 5 | `rig2_flag_off_test` |
| Retire | `melee_reach_check`, `walk_cycle_shot`, `djargo_shot`, `EditorScripts/probe_rig.gd`, `probe_rig_smoke.gd`, `probe_mixer.gd`, `RigProbe.tscn`, `RigSmoke.tscn`, `MixerProbe.tscn` |
| Keep until the legacy packs go | `rig2_parity_test`, `rig2_posed_test`, `rig2_skin_test` |
| Keep unchanged | `rig2_pose_test`, `rig2_gun_thrust_test`, `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check` |
| Re-run after Stage 4, not otherwise classified | `unique_items_check` (`:25`) and `wearable_qa_shot` (`:15`) call `rebuild_visuals`; `perrow_load_bench` on main |
| Not checked for holder-position sensitivity | `character_feedback_test`, `unseen_targets_r6_test`, `planning_port_test`, `integration_r6_test`, `dialogue_quest_feedback_test` |

## User decisions (2026-12-11)

The user agreed with every recommendation in the section 5 table (G1 to G16).
In particular: G12, merge rig2 to main with the flag off, is approved as
Stage 1 (after Stage 0 lands); G1 to G3, the changed hit and shot numbers,
are accepted once the named guard tests exist.

**Status of G1 to G3 after the fixes of 2026-12-11** ("Stage 0: what landed", the G1 / G2 fixes bullet):

- **G1** (object-hit footprint): the crate condition is met for every thrusting blade tested, by the thrust lane (the hit area reaches from the blade to the facing line; the clip is as approved); door 12 / 24 px, crate and NARROW cases are hard assertions with the flag on. Open: 9 short-slashing-blade cells at 24 px and 7 slashing-blade NARROW cells (both need the user's word), and the doors the attacker touches (2 flag on, 10 flag off).
- **G2** (moved shot origins): met. Point blank and the 16 px wall pass with the flag on for all 11 bodies, bow and pistol; the muzzle itself did not move.
- **G3** (dropped outward push): stands. The push was not the cause of the dagger miss and was not restored.

Two additions from the user:

- **G16 is answered: port the Skaarsgaardian gear** into the new system
  (item packs under `Rigs/items`), not just preserve it.
- **Animal and monster rigs** (wolf, horse and the like) should be brought
  onto the new system "at some point". This widens G11: the unrigged
  bodies are a later work stream of their own, not part of retiring the
  humanoid old rig, and do not block Stages 0 to 6.

### Follow-ups the user approved (2026-12-11)

- **Split `hand_reach` by gender** for human, orc, goluna, cerebrals and
  dhampir. The 52-pack tip survey measured gender gaps above the 12 px
  rule on those five (16.9, 18.3, 29.1, 23.4, 12.9 px). Not started.
  Goatmen and grimalkin were not measured.
- **Corpses restored after a warp are bare.** `_enter_corpse_state` drops
  the worn marks before the snapshot, so a corpse lies dressed before a
  warp and bare after it. Not started. For creatures, a restored corpse
  shows the painted sprite at once with no fade (`rig2_creatures.md` 12.6).

### Shot and hit fix: decisions still owed (2026-12-12)

- With the flag on, a body standing ahead-and-beside the shooter (within
  about 45 px ahead and 28 px to the side) takes the shot where the old
  rig shot past it: 34 of 90 cells in the reviewer's grid. It follows from
  sweeping body centre to muzzle. Sweeping along the shot line instead
  would remove the grazes.
- 16 slashing-blade cells miss with the flag on where the old rig hit
  (`REACH_OPEN` 9, `NARROW_OPEN` 7 in `rig2_object_shot_guard_test`). The
  cause is the `swing_right` clip's forward reach; fixing it means
  retuning that clip.
- A thrust now breaks objects up to about 20 px beside the drawn blade,
  between the blade and the facing line (objects only).
