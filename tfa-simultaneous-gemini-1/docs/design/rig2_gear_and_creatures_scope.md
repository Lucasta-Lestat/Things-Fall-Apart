# Scoping note: Skaarsgaardian gear port and creature rigs (corrected)

Paths: **RIG** = `C:\dev\Things-Fall-Apart-Local\.claude\worktrees\rigging-workflow-rewrite-bca442\tfa-simultaneous-gemini-1`; **INTRO** = `C:\dev\Things-Fall-Apart-Local\.claude\worktrees\game-dialogue-editing-1ad3bb\tfa-simultaneous-gemini-1` (HEAD 9c22561d); **NPC** = `C:\dev\Things-Fall-Apart-Local\.claude\worktrees\npc-attack-rotation-98568e\tfa-simultaneous-gemini-1` (HEAD 8ffd931b; neither head is an ancestor of the other); **GEN** = `C:\dev\Procedural Character from Scratch`.

Everything here was read-only; no Godot or Gemini was run and no file was written. "Checked" means confirmed in the files in this adversarial pass.

## Contradictions resolved

| Claim in a survey | What the files say |
|---|---|
| "Fur kilt is blocked: no leg frames, nowhere to draw" | Overstated. 0 of 52 packs have a `leg_l` file (checked), and `leg_l`/`leg_r` are documented as optional frames "only on races whose legs show from above". But the `legs` slot binds to the **torso** frame, skinned, z 3 (`RIG\Rigs\skeleton.json:49`). The missing piece is a `gen_item` shell: `SHELLS` has torso, bucket, brim, open, hood, foot, back (`gen_item.py:806-807`). The torso shell's `skirt` knob (`gen_item.py:378`, "a robe's skirt") is the candidate. Whether z 3 under a torso garment at z 6 reads correctly is not verified. |
| "`gen_plan` still renders tilt 0" | `DEFAULT_TILT = 15`; tilt 0 is the retained pilot-3 mode (`gen_plan.py:12-14`). The humanoid standard is 15 degrees. |
| Strain packs "M each" vs "S–M each" | Both hold. A re-skin is a `body.png` plus `{"inherits": "default"}`, with `Rigs/races/orc/ashen` as the working example (`docs/rigging_rewrite.md:138`). A new build needs its own `body.png` and `labels.png` (`:139`). |
| `chain_shirt` "pack with no item row" | Confirmed: `Rigs/items/chain_shirt/item.json` has no `item_ids`, and there are 0 rows in RIG, INTRO, NPC and main `data/Items.json`. It is not unique: `great_helm`, `plate_sabaton`, `leather_glove` and `plate_gauntlet` packs also have no `item_ids`. |
| `battle_axe` | Confirmed: row in RIG (`sprite_path res://Items/battleaxe.png`, total_length 50), one template (`bandit_chief`), no pack. INTRO adds `skarsgaard_chieftain`. It is in the plan's "Held, no pack (13)" list. |
| NPC branch "should carry the five pieces" | **Corrected.** NPC `data/Items.json` has all five rows, the same grep counts as INTRO. NPC also has the four raider templates and the three `northman_*` race ids, but those ids point at the `human*` and `half_orc*` scenes (the bible's "zero-art first step"). The six `RigCharacters/northman_*` folders, `strains.py`, `strain_lib.py` and `strain_sheets.py` are in INTRO only. Both branches have `gullmen_*` and `neurovore_*`. |
| Horse "legs almost hidden" | Confirmed by viewing `RIG\Characters\Assets\Body Parts\Horse\horse contiguous.png` (1024², grey ground). Hind legs show as two hoof tips, forelegs flank the lowered head, mane and tail sweep to one side. |
| Rat drawing path | `body_type: quadruped`, `body_sprites` null (checked): boid swarm via `swarm_visual`, otherwise the procedural body. |
| GEN state | 36 uncommitted paths (checked: 9 modified, 27 untracked). The seven isolated originals are tracked, including `fur glove.png` and `capes/isolated/ermine.png`. `godot/wolf`, `bear` and `white_eagle` hold 105 tracked files. The wolf's bones are `root, head, tail, leg_fl, leg_fr, leg_rl, leg_rr`. |

New findings from this pass:

- **Uncommitted GEN kilt layers cover only 3 of 4 bodies.** `godot/human/parts` has no `eq_fur_kilt_c.png`. INTRO's test records why: "the human male has no leg labels from above, so no kilt" (`INTRO\tests\skarsgaard_roster_check.gd:84-94`, `S4A_NO_LAYER`).
- **Helm item art was never made in GEN.** The untracked `item art/` files are only `fur_boot.png`, `fur_cloak.png` and `fur_kilt.png`.
- **`carapacian_hermit` holds `quarterstaff`**, and no such id is in RIG `data/Items.json` (checked, 0 hits).
- **`rapture_beast` is a missed monster.** RIG has the template (faction `wildlife`, race `from_faction`, `unclothed`), an icon, and a quest that needs it dead (`data/Quests.json:140`). `wildlife.race_weights` is `{}`, so `_weighted_pick` returns `""` (`TopDownCharacterDatabase.gd:387-389`). What body it then gets is not verified.
- **Carapacians are a whole faction's body.** `tortellini.race_weights` is `{"carapacians": 100}`, so `tort_enforcer` rolls carapacian too. None of the tortellini templates is placed on a map.
- **The `skarsgaard` faction and `king_skarsgaard` already exist in RIG and main** (race weights human 80, half_orc 20). INTRO adds the four raider templates and the strain weights.

---

# Part 1: Skaarsgaardian gear port (G16, answered "port")

## Per-piece table

Worn packs go through `gen_item` at the tilt-15 camera, like the 20 existing tilt-15 packs. There are 22 worn packs in all; the two hands packs carry no `camera` key. The old art is a colour swatch only.

| Piece | Slot | State today | Swatch (GEN, tracked) | rig2 route | Gemini | Size |
|---|---|---|---|---|---|---|
| `nasal_helm` | head | INTRO and NPC row; raider (chance 0.4), shield maiden (0.5) | `helmets/isolated/nasal helm.png` | shell `open` + `nasal` (`gen_item.py:507`) | yes | S |
| `spangenhelm` | head | INTRO and NPC row; chieftain | `helmets/isolated/spangenhelm.png` | `open` + `nasal` + `cheek` (`:486`) | yes | S–M |
| `fur_boots` | feet | INTRO and NPC row; no wearer in templates or factions | `gloves and boots/isolated/fur boot.png` | shell `foot`, from `items_td/leather_boot.json` | yes | S |
| `fur_cloak` | back (`equip_slot` "Cape") | INTRO and NPC row; chieftain | `capes/isolated/fur.png` | shell `back`, `kind` cape, as `red_cape` | yes | M |
| `fur_kilt` | legs | INTRO and NPC row; no wearer; old rig has no layer on human male | `bottoms/isolated/fur kilt.png` | torso-shell `skirt` variant bound to slot `legs`; first legs pack, shared with `leather_pants` (plan Appendix A) | yes | M–L |
| `chain_shirt` | torso | pack exists, no row on any branch; bible 4.2 specifies the row ("Mail Shirt", ships in S1) | none needed | add Items row and `item_ids` | no | S |
| `battle_axe` | main hand | row, no pack | `Items/battleaxe.png` | `tools.rigkit.ingest` | no | S |
| S4b: `fur_vest`, `fur_cap`, `horned_helm`, `bear_pelt_cloak`, `wolf_pelt_mantle` | torso, head, back | bible only (`skarsgaard_bible.md:1597`); 0 rows on any branch | none in GEN; bible proposes `Items/fur_rug.png` and the wolf sheet for the pelts | `gen_item` (torso `sleeveless`; `hood` or `open`; `open` + `spikes`; `back` ×2) | yes | S to M each |
| King's ermine mantle | back | not an S4b piece and has no id; bible 6.2 lists the art as "the King's mantle" | `capes/isolated/ermine.png` | `back` shell; needs an item id first | yes | S–M |
| S1 held: `seax`, `bearded_axe`, `long_axe`, `tithe_taker`, `javelin`, `round_shield` + `_raven`, `_wolf`, `_bear`, `_sun` | hands | bible only (0 rows on any branch) | none | new upright sprite, then `ingest`; `long_axe` needs `--grip-style two_handed` (`ingest.py:540`); shield holds are hand-set, not measured | sprite art | S each after the sprite |
| `arm_ring` | none | bible only; `type` "item", loot and bounty proof | none | no pack needed; icon only | icon | n/a |
| Strain bodies `northman_{lupine,ursine,aquiline}_{male,female}` | race | INTRO old-rig folders; faction weights 16/10/12 (`INTRO\data\factions.json:755-757`), plus per-template weights | parent packs | re-skin of `human*` (lupine, aquiline) and `half_orc*` (ursine), or a new build | no for re-skin, yes for new build | S–M or M each |
| Optional `northman` base race (bible 6.5) | race | not built anywhere; art is GEN `human variety/human male 09 norseman.png`, `13 brawler`, `female 02 warrior` | those sheets | normal race pipeline | yes | M each |

The bible's default strain depth is "marks only" (R22): repainted skin, mane, hands and feet, with the head left alone. That fits a rig2 re-skin. The beast-headed tier is the bible's alternative. What the INTRO folders actually look like is not verified.

## Ordered steps

1. **Commit the GEN work.** Uncommitted there: `tools/make_fur_worn.py`, three `item art/fur_*.png`, 23 `eq_*` layers, and edits to `tools/fit_part_equipment.py` plus four `CharacterMesh.tscn` and four `part_equipment.json`. rig2 does not need them, but K14 archives that repo. This is the user's action or an explicitly approved task.
2. **Probe the Gemini key.** No spend before the guide gate.
3. **`nasal_helm` as the pilot.** Spec in `tools/rigkit/items_td/nasal_helm.json`, then `gen_item guide`, eyeball `guide.png`, `gen --n 4`, `check`, `install`, add `item_ids`, then `python -m tools.rigkit.check --items nasal_helm`. The IoU target is guidance ("0.95+ on the pilots", `items_td/README.md:125`); I found no coded threshold. The commands were not run.
4. **`fur_boots`, `spangenhelm`, `fur_cloak`** by the same loop.
5. **`chain_shirt` row and `battle_axe` pack.** Neither needs art. Take the `chain_shirt` values from bible 4.2 and add `no_random`.
6. **Legs route.** Build one legs spec that serves both `leather_pants` (G6) and `fur_kilt`.
7. **Strain packs.** Start with re-skins; they gate "raiders on rig2" more than the gear does.
8. **Port the roster test.** `INTRO\tests\skarsgaard_roster_check.gd` sections G and H move from `metadata/equip_*` to pack lookups. Delete the four S4a lines in `RIG_WEARABLE_ALIASES` (`INTRO\Characters\ProceduralCharacter.gd:7947-7965`) and `S4A_STAND_INS` (test `:99-102`), and retire `S4A_NO_LAYER`. Note the `fur_cloak` stand-in is `shadow_cloak`, which has no rig2 pack either (G6).
9. **S4b, then S1.** Both need new art on any rig.
10. **One batched off-screen capture** of the four raider templates (G15).

## Gemini art and user review

- **Gemini (estimates, not verified):** about 16 to 30 images for the four S4a packs, 4 to 8 for the kilt, about 20 to 35 for S4b, and more for the ermine mantle. S1 sprites are a separate batch through the item-art pipeline (10 held ids, counting five shields).
- **User reviews:**
  - each `guide.png` before paint (free);
  - the pick from each paint round;
  - one 52-race contact sheet per slot;
  - the strain look;
  - the final capture sheet.

## Position against the retirement stages

- **Not a blocker for Stages 0 to 6** (plan `:194`, `:353-358`). Packs are inert until an `item_ids` row matches, so steps 2 to 6 can run now. Avoid `Rigs/races/naga_*` (plan `:255`), which is in flight.
- **Stage 3:** `strict_items` is true today (`rig2_bridge.gd:130`), so a packless worn item flips the character to the old rig. After G6 sets it false, a packless item draws nothing. The Skaarsgaardian worn packs belong in the same landing as the G6 packs.
- **K13 / G9:** if INTRO or NPC merges before Stage 4, the five worn rows arrive as old-rig content, and with INTRO the six strain folders too. Having packs first turns that merge into data only.
- **K14 / Stage 6:** step 1 must happen before the generator is archived. INTRO's `tools/scratch_races/*.py` also writes `RigCharacters/` folders.

## Decisions for the user (Part 1)

1. **Scope:** S4a only, or also S4b and S1? Recommended: S4a now, S4b next, S1 with the intro weapons batch.
2. **Kilt:** build the legs route now (shared with `leather_pants`), or leave it inventory-only as G6 allows?
3. **Strains:** re-skin at the bible's "marks only" depth, or new beast-headed builds?
4. **Gemini budget:** is the spend above approved?
5. **GEN commit:** who does it?
6. **Fur glove:** make a hands pack from the unused `fur glove.png`? The bible has no item for it.
7. **Ermine mantle and `northman` base race:** in scope? Neither has an id yet.

---

# Part 2: Creature rigs

## Inventory

Checked in RIG `data/races.json` (35 races, 26 with a `rig_scene`), `data/TopDownCharacters.json` (100 templates) and `data/Maps.json`.

| Body | Plan | Drawn today | Source art | Used by | Path to rig2 | Size |
|---|---|---|---|---|---|---|
| `wolf` | quadruped, len 65 × 0.9 | head, torso and leg part sprites; tail drawing not verified | `Body Parts/Wolf/wolf contiguous.png` (1024², grey ground); GEN `godot/wolf` 7-bone mesh rig | `pit_hound` (5 map hits), `wild_wolf` (`Global/ConditionDatabase.gd:777`; default at `ProceduralCharacter.gd:2961`) | creature family, pilot | M after core |
| `horse` | quadruped, 75 × 1.2 | same | `Body Parts/Horse/horse contiguous.png`; no GEN rig | `stray_horse`; no map | second pack | S–M |
| `bear` | quadruped, 79 × 1.4 | same | `Body Parts/Bear/bear contiguous.png`; GEN `godot/bear` (27 + 16 files) | `wild_bear`; no map | third pack | S |
| `rat` | quadruped, 42 × 0.5 | boid swarm, else procedural | 9 variants in GEN `race variety/` | `rat_swarm` (summoned by `data/Abilities.json:15`) | optional single-rat pack | S |
| `centaur` | quadruped, 70 × 1.0, `has_arms` | horse torso and leg sprites + human head and arm sprites | GEN `exotic races/centaur *.png` | `centaur_druid` (glaive); no map | hybrid family, needs attach frames | L |
| `carapacians` | biped | legacy sprites (`Body Parts/Carapacian`) | GEN `exotic races/carapacian *.png` | `carapacian_hermit`; every `from_faction` tortellini spawn; no map | ordinary humanoid pack | M |
| `troll` (× 1.5), `pixie` (× 0.35) | biped | procedural (no `body_sprites`) | GEN `exotic races/` | no template | humanoid pack; pixie needs a wing overlay | M each |
| `bugaboo` | undecided | procedural | GEN `exotic races/bugaboo *.png` | no template | decide the plan first | L |
| `rapture_beast` | undefined | not verified (race resolves to `""`) | icon only | quest `rapture_of_the_maidens`; no map | needs a body decision | not sized |
| `white_eagle` | bird | not in game | GEN `race art/White Eagle.png`, `godot/white_eagle` flight rig | none | later family | not sized |
| `neurovore`, `gullmen` | humanoid | INTRO and NPC old rig | cloned folders | intro | K13 port; tentacle sway has no rig2 clip | M each |
| Bad race ids: `dryad` ("fey"), `siren`, `rodney_the_rat` ("rodentkin"), `pesto`/`tommy` ("carapacian") | n/a | not verified | GEN has three dryad paintings in `race variety/` | none on maps | data fix | S |

Facts that shape the design:

- Every body is a `ProceduralCharacter`; quadruped handling is in `ProceduralCharacter.gd` (`_create_quadruped_body :3476`, `_update_quadruped_legs :4929`) and `body_part_sprites.gd`.
- `is_creature` is read only at `TopDownCharacterDatabase.gd:305` (copied to the character) and `:495` (no default clothing); no other game script reads it (checked).
- No rigkit or rig2 file has a body-plan concept (checked; the only hits are comments).
- The humanoid shape is hard-coded: `skeleton.json` requires arm, hand, grip and head frames; `derive.py:225-227` raises without arm and hand labels and `:282` without face or hair; arm bone names appear throughout `pose.py`, `skin.py`, `clips.py`, `rig_pose.gd`, `rig_skin.gd` and `rig_character.gd`.
- `core.list_races` (`core.py:95-105`) sweeps every variant folder under `Rigs/races` that has a `race.json`.
- `pack_id` treats a host with an empty `rig_scene_path` as "no pack" (`rig2_bridge.gd:467-479`).
- No mount system was found (one grep, not exhaustive).
- The neurovore tentacles are baked `Tentacle0..3` sprites with sway tracks in the old-rig scenes (`INTRO\tools\scratch_races\neuro_tentacles.py`), not engine code.

## Recommended architecture: data-driven bone-tree "creature" path beside the humanoid path

- **Family files:** `Rigs/skeletons/quadruped.json` lists bones with parent, pivot frame, channels, draw tier and optional attach points (reserve `saddle` now, unused).
- **Packs:** `Rigs/creatures/<id>/<variant>/`, each naming its family. Kept out of `Rigs/races` so the race sweeps and Stage 0 golden logs are untouched.
- **New files only:** `tools/rigkit/tree_pose.py` with a `rig_tree.gd` twin and fixture; a generic nearest-bone skin bake; a `RigCreature` node; a `CreatureAnimator`; `Rigs/clips/quadruped/`.
- **Do not edit** `rig_pose.gd`, `pose.py`, `rig_skin.gd` or `Rigs/clips/clips.json` (18 clips today).
- **Port, do not import,** from GEN `tools/slice_quad.py` and `tools/quadruped_mesh.py` (both exist).
- **Camera:** declare plan view the creature standard, so the three existing paintings are used as they are. The horse painting has a lowered head and visible forelegs, so it is top-down but not a pure silhouette.

Reasons:

- The user said "animal and monster rigs", so the list will not stop at four legs.
- Each animal after the first costs about S.
- It keeps the "Python is the reference" rule and offline review sheets.
- It does not touch humanoid code during retirement.

Rejected alternatives:

- **Hard-coded quadruped twin of `RigPose`:** about one M cheaper, but every new body plan forks the machinery again.
- **One skinned sprite with GDScript sine gait:** no Python twin, no offline sheets, likely rewritten.
- **Installing GEN's mesh rigs as they are:** keeps the old generator alive against K14, has no horse, and is unverified on Godot 4.6.
- **Forcing animals into `Rigs/races`:** `derive.py` raises without arms and a face, and it would break the 52-pack gates.

## First milestone: wolf, then horse

**M1a, offline, can start now (M–L).** New files only.
- Deliverables:
  - family schema and `quadruped.json`;
  - `tree_pose.py` and the skin bake;
  - a creature pack builder with auto-labels (the keyer must handle grey wolf on grey ground, about RGB 139,138,140);
  - `Rigs/creatures/wolf/default`;
  - clips `idle`, `walk`, `bite`, `hit_react`, `death`;
  - a preview contact sheet and GIFs under `tools/rigkit/out/`.
- Tests: tree-pose and skin-weight fixtures; clip channels validated against the family; existing `pack_check` and `check` results unchanged.
- User gate: approve the wolf sheet.

**M1b, engine, after Stage 4 (M).**
- Deliverables:
  - `rig_tree.gd` twin with fixture parity;
  - `RigCreature` and `CreatureAnimator`;
  - bridge attach when `rig_pack` names a creature pack, with fallback to today's sprites;
  - `rig_pack` set for `wolf`.
- Tests:
  - headless spawn of `pit_hound` and `wild_wolf`;
  - fallback when the pack is missing;
  - flag-off unchanged;
  - bite on the attack phase;
  - death leaves a body per G7;
  - a bench at 5 hounds.
- One batched off-screen capture.

**M1c, horse (S–M).**
- Deliverables: `Rigs/creatures/horse/default` from the existing painting; tail bone; mane kept on the neck; `saddle` attach frame declared but unused.
- Tests: the same fixtures, spawn of `stray_horse`, and a scale check from `body_length × body_size_mod`.
- No riding.

**After M1:** bear (S), single rat (S), bad-race-id data fixes (S), `rapture_beast` body decision, biped exotics through the normal race pipeline (M each), centaur (L), riding as its own design.

**Rough total:** core plus wolf and horse is L. This is an estimate from reading, not from a spike.

## Decisions for the user (Part 2)

1. **Architecture:** confirm the bone-tree route.
2. **Camera:** accept plan view for creatures and keep the existing paintings, or repaint at 15 degrees?
3. **Timing:** start M1a now in parallel with Stage 0, or hold until Stage 4?
4. **Labels:** auto-derive with a review sheet, or hand-paint label maps?
5. **Horse:** wandering animal only, or is riding wanted?
6. **Animal gear:** any saddle, barding or collar?
7. **Corpses:** death clip and body, or keep the tombstone?
8. **v1 clips:** is idle, walk, bite, hit and death enough?
9. **Rats:** is the swarm final, or are single rats wanted?
10. **Exotics:** are troll, pixie and bugaboo still wanted (no template uses them), and what is the centaur and bugaboo body plan?
11. **Race ids:** which races should dryad, siren and Rodney be? GEN has dryad art.
12. **Rapture beast:** what is it (it has a quest and no body)?
13. **Unplaced bodies:** white eagle and adult neurovore: any planned use?

## Not verified

- Whether GEN's wolf and bear scenes load in Godot 4.6, and their visual quality; the bear's bone list.
- Whether the animal paintings key cleanly; the wolf and bear paintings were not viewed, only measured.
- The rat and exotic art against any camera standard.
- How the tail and mane are drawn today, and what body a bad or empty race id gets.
- Animal-specific AI behaviour.
- `Polygon2D` performance for whole-body creature meshes.
- The look of the six INTRO strain folders (marks versus ears and ruff).
- Documented behaviour of the `gen_item`, `check` and `ingest` commands (read, not run).
- The Gemini image counts and all effort sizes.
- Whether the naga rebuild in flight changes any pack count mid-pass.

---

## What I corrected

1. **NPC branch:** it carries all five worn rows, the four raider templates and three `northman_*` race ids aliased to base scenes, not just `nasal_helm`. Only the six strain folders and `strain*.py` are INTRO-only.
2. **GEN kilt:** `eq_fur_kilt_c.png` exists for 3 of 4 bodies (not `human`). No helm item art exists in `item art/`.
3. **GEN isolated originals:** seven are tracked, not six (`fur glove.png` is one of them).
4. **S4b list:** the ermine mantle is not S4b and has no id. The S4b five are `fur_vest`, `fur_cap`, `horned_helm`, `bear_pelt_cloak`, `wolf_pelt_mantle`.
5. **Missed S1 pieces:** four painted shield variants (`round_shield_raven`, `_wolf`, `_bear`, `_sun`). `arm_ring` is loot, not a held pack.
6. **Missed bible item:** the optional `northman` base race (6.5) with existing unrigged sheets.
7. **Missed creature:** `rapture_beast` (quest-critical, race resolves to empty).
8. **Carapacian usage:** it is the tortellini faction's only race, not just the hermit.
9. **Drawn today:** wolf, horse and bear have leg sprites, not Line2D legs. Centaur is 70 × 1.0.
10. **IoU 0.95:** it is README guidance; I found no coded gate.
11. **Worn pack count:** 22 worn packs, 20 at tilt 15. Four other packs besides `chain_shirt` lack `item_ids`.
12. **Stage 3 wording:** `strict_items` is true today, so the "draws nothing" behaviour applies only after G6 flips it.
13. **Tentacle script:** it exists (`INTRO\tools\scratch_races\neuro_tentacles.py`), so I removed it from the unverified list.
14. **Bible contents:** now read directly (sections 4.2, 6.2–6.6, S4), so no longer "taken from the survey".
15. **Line references:** `rig2_bridge.gd` is `:467-479` and `core.py` is `:95-105`; the sweep is over variant folders with a `race.json`.
16. **Existing data:** the `skarsgaard` faction and `king_skarsgaard` are already in RIG and main; dryad art exists in GEN.

Confirmed without change: `skeleton.json:49`, `SHELLS` at `gen_item.py:806-807`, `skirt :378`, `gen_plan.py:12-14`, the `nasal`/`cheek`/`spikes` knobs, `--grip-style`, 0 of 52 `leg_l`, 36 GEN paths, 105 GEN creature files, wolf bones, INTRO factions `:755-757`, `is_creature` readers, plan `:194` and `:353-358`, the horse painting, the pit_hound map count, and the bad race ids.

Still unverified: everything in the "Not verified" section above.
