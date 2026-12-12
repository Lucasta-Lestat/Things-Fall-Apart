# Rigging rewrite

Started 2026-11-26 on branch `claude/rigging-workflow-rewrite-bca442`. Nothing here is merged to main. A phone-readable version of this doc: https://claude.ai/artifact/E77oPLp4MwtCFhpDqehJvY

**Status in one paragraph (2026-12-07).** The new system ("rig2") exists beside the old one: 52 race packs (each with a `default` repaint at the approved 15 degree standard and the old painting as `legacy`), 45 item packs of every kind (24 added by item batch 1 on 2026-12-07), an offline previewer, an automated fit gate, and a Godot runtime that builds a dressed character from data with no per-race baking. It is animated: idle, walk, `swing_right`, `swing_left` and `thrust`, with arms and soft garments mesh-skinned. The game runs on the old rig by default. Behind an opt-in flag (`-- --rig2`) the new rig is drawn instead, per character, and only the picture changes: gameplay still reads the old rig, which stays alive but hidden; with the flag off no rig2 script is even loaded. That the flag changes no gameplay result is proven by a scripted fight run off, on and off with the random number generator pinned (what that does and does not say: `docs/rig2_in_game_testing.md` 0.2). The engine picture has been captured in a real renderer. State described: HEAD a6429a5e (animation wave 5) plus the bridge pass of 2026-12-07. What is missing is listed in section 5 ("What is not done").

| For | Read |
|---|---|
| the flag, the game wiring, measurements, the showcase | `docs/rig2_in_game_testing.md` |
| clips, pose maths, animator, bridge | `docs/design/rig2_animation.md` |
| mesh skinning, the posed gate | `docs/design/rig2_skinning.md` |

## 1. Goals

1. **Drop-in items.** A new piece of art is equippable by every race without per-race tuning.
2. **Race variants.** A second body for an existing race is a folder and a small data file.
3. **Accurate fit.** Collars at the neck, sleeves along the arms, boots on the feet, weapons in the hand.
4. **Redoing art is allowed** where a consistent camera and anatomy convention needs it.

## 2. Audit of today's system

### 2.1 What exists

Three generations of character visuals are wired into `Characters/ProceduralCharacter.gd` (10,630 lines), tried in this order by `_setup_body_part_sprites`:

| Generation | Files | Who uses it |
|---|---|---|
| Mesh rig | `RigCharacters/CharacterRig.gd`, `RigCharacters/<race>/CharacterMesh.tscn` | 26 of 35 races, both genders (52 scenes) |
| SkeletalBodyRig | `Characters/skeletal_body_rig.gd`, `scripts/extract_body_parts.py`, `body_manifest.json` | Nobody. Only Male Elf and Male Orc have manifests and both have a mesh rig, so this path runs only if a rig scene fails to load |
| BodyPartSprites / Line2D body | `Characters/body_part_sprites.gd` | carapacians, centaur, wolf, bear, horse (sprites); pixie, bugaboo, troll, rat (lines only) |

The mesh rig is produced in a second repository, `C:\dev\Procedural Character from Scratch`:

```
race painting + label map
  -> rig_pipeline.py   (segment, detect_parts, slice_parts, export_godot)   joints, legacy cutout scene
  -> fit_equipment.py  (x9 garments)                                         one warped PNG per garment per race
  -> fit_part_equipment.py (x19 helmets, boots, gloves, packs, capes, pants) one PNG per piece per race
  -> export_mesh_godot.py (mesh_deform, foreshorten, godot_common)           CharacterMesh.tscn + CharacterRig.gd
  -> install_tfa.py                                                          copies into TFA, writes races.json rig_scale
```

At runtime the game does nothing but toggle visibility: `set_garment` shows `G_<id>_mesh`, `set_equipment` shows `EQ_<slot>_<id>_*`.

### 2.2 What is wrong with it

**Every item is baked into every race.** A garment is warped offline against each race's pixels and stored as its own texture and its own full copy of the body polygon and bone weights inside that race's scene. The result is 2,177 PNGs and 374 MB under `RigCharacters/`, with scenes of 1.4 to 6.5 MB each. Adding one item means editing a Python registry, re-running the fit for 52 races, eyeballing 52 results, reinstalling, and re-importing. Adding one race variant means rebuilding it against every item. This is the root of goals 1 and 2 being hard.

**The fit reads two disagreeing descriptions of the body.** Arm joints come from the label map. The neck, the root, the torso width and the shoulder line still come from silhouette column profiles written for the first elf. Garments are scaled by shoulder span times hand-tuned looseness constants (`WIDTH_LOOSE 1.62`, `HEIGHT_LOOSE 1.75`, `OVERSIZE 1.15`), then corrected by coverage-grow passes, tuck bands and a collar fill. The warp is axis-aligned, so a sleeve cannot follow an arm that slopes. This is the root of goal 3.

**Item identity is fuzzy.** The rig spells an item `venonan_vestament`, Items.json spells it `venonan_vestments`, and `ProceduralCharacter.RIG_WEARABLE_ALIASES` bridges them by hand. An item with no baked art is equipped, keeps its stats, and is silently invisible. Legs items are invisible on 18 rigs. Gloves are baked into every rig but the game has no hands slot.

**Ownership is split.** `CharacterRig.gd` is a string literal inside `godot_common.py` in the other repo. Any fix made in TFA is reverted by the next export unless it is mirrored by hand.

**Duplicated or dead.**

- The cutout rig (`slice_parts`, `export_godot`, `Character.tscn`, per-garment `__body` and `__sleeve` PNGs) is still built for every race and used by nothing.
- Slot tables are repeated in at least eight GDScript files; an item's slot is decided once from `equip_slot` and again from `type`.
- The rig's baked `W_*` weapons, `equip()`, the bowstring, and the `hit_react`, `death`, `drink` and `shield_guard` clips are never used by the game.
- 49 character templates carry bespoke `body_sprites` heads that are ignored whenever the race has a rig.
- The generator's README describes a rig that no longer exists. The repo holds about 35 `gen_*`, 14 `probe_*` and 4 `dbg_*` one-off scripts with hard-coded absolute paths.
- `rig_scale` is hand-tuned per race and gender (0.048 to 0.183) because race paintings share no common scale.

**In-flight work to be aware of.** The generator repo has uncommitted changes from another session (five Skaarsgaardian gear pieces fitted to four races only). I did not touch that repo.

### 2.3 Every caller of the rig, and what happens to it

`ProceduralCharacter.gd` is the only game file that talks to the rig. This is the full contract the new rig must honour or replace.

| Contract | Where | New rig |
|---|---|---|
| Root is a Node2D; game sets `scale`, `rotation = PI`, `position`; reads meta `center` | PC:4284-4331 | Keep. `RigCharacter` is a Node2D with the torso origin at (0,0), so `center` disappears |
| `set_moving(bool)` | PC:4339 | Keep (phase 2) |
| `actions()`, `play_action(name, duration)` with `swing_right`, `swing_left`, `thrust`, `bow_draw` | PC:4412-4442 | Keep (phase 2) |
| `set_arm_ik(side, world_pos)`, `clear_arm_ik()` | PC:4444, 9298, 9366 | Keep (phase 2) |
| `garments()`, `set_garment`, `equipment(slot)`, `set_equipment` | PC:7099-7139 | Replace with `wear(item_id)` / `remove(item_id)`; the alias table goes away |
| Hard-coded node path `Rig/Skeleton2D/root/upperarm_r/forearm_r/hand_r/grip_r`; holders copied from the grip's global transform each frame | PC:295-325 | Replace with `grip(side)`, which already returns position, rotation and scale |
| `rig.visible = false` on death | PC:8074 | Keep |
| Rig gates its clips on `get_tree().paused` | PC:4569 | Keep (phase 2) |
| `_ensure_clothed`, `clothe_if_bare` key off `body.rig_scene` | TopDownCharacterDatabase:221, 519 | Key off "race has a rig pack" instead |
| Hand reach is deliberately not read from the rig at runtime | Global/MeleeReach.gd `hand_reach_px` | Per-race gameplay number `races.json body.hand_reach` (2026-12-07; `HAND_REACH_PX` 48 = human and default), measured once off the art by `tools/rigkit/hand_reach.py`; the rig stays cosmetic for reach |
| `CrimeManager` reads worn-slot shapes for disguises | Global/CrimeManager.gd:1085 | Unchanged; it reads the inventory side, not the rig |
| Tests: `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check`, `RigProbe`, `RigSmoke` | tests/, EditorScripts/ | Ported in phase 3; they assert `G_`/`EQ_` node names today |

Unused by the game and dropped: signal `action_finished`, `face()`, `weapons()`, `equip()`, `set_foreshorten()`, meta `zoom`, `nock`, `BowString`.

The "New rig" column is the plan for the full switch (phases 3 to 5). Today's opt-in flag does less: `Rig2Bridge` is a sibling node that draws the new rig and reads the character's state itself, while every call in this table still goes to the old rig (`docs/design/rig2_animation.md` section 6).

## 3. The new architecture

### 3.1 One idea: named frames

A **frame** is the only geometric primitive:

```json
{"o": [x, y], "ax": [ux, uy], "lx": 120.5, "ly": 34.0, "ly_neg": 51.0}
```

An origin, a unit axis, a scale along the axis, a scale across it (and optionally a different scale on the negative side, for a torso whose back and front depths differ).

`Rigs/skeleton.json` lists the frame names every race shares: `torso`, `back`, `head`, `upperarm_l/r`, `forearm_l/r`, `hand_l/r`, `palm_l/r`, `wrist_l/r`, `grip_l/r`, `foot_l/r`, and optional `leg_l/r`.

- A **race pack** gives each frame's position on its own painting.
- An **item pack** gives the same-named frames on its own art: where the shoulders, the sleeve or the skull sit in the item's picture.
- **Fitting** maps each item pixel from the item's frame to the race's frame of the same name. Normalise in one, de-normalise in the other.

That is the whole fit. There are no looseness constants per race, no coverage passes and no per-race output. Because the frames have an axis, a sleeve rotates to follow a sloping arm, which the old axis-aligned warp could not do.

Slots choose how frames combine:

| Slot | Fit | Frames | Scale |
|---|---|---|---|
| torso | skinned: torso blends into upper arm and forearm across each joint | torso + arm chain | free (width and depth independently), 6 % ease across |
| legs | skinned along the legs | torso + legs | free |
| head | rigid; an open-faced item slides front-to-back to the wearer's eye line (section 3.7) | head | uniform, from skull radius, 12 % ease |
| feet | rigid, authored once and mirrored; `"encloses": true` hides the bare feet (section 3.7) | foot | free |
| hands | the showing hand recoloured, plus rigid cuff and back pieces (section 3.6) | wrist, palm | cuff uniform; back knuckle-to-knuckle |
| back | rigid, hangs from the trunk's rear edge | back | uniform, from shoulder span |
| main_hand, off_hand | rigid, under a closed fist (section 3.6) | grip | world: the item's authored world size x the race's `body_size_mod` (section 3.6, "Weapon scale") |

### 3.2 Races and variants are data

```
Rigs/races/<race>/<variant>/
  body.png      the painting, keyed, at most 1024 px on the long side
  labels.png    the colour label map (same palette as before)
  race.json     frames + world_scale + cut-outs (open hands, bare feet) + `face.eye` (the eye line, section 3.7); DERIVED from labels.png and body.png, never hand-written (one exception: a pinned eye line, `build_race --eye`)
  head.png      derived: head pixels redrawn above collars and capes (edge feathered)
  over.png      derived: crests, fins, tail coils redrawn above garments
  bare.png      derived: the head's box of the painting with the head painted out and the feet left out (section 3.7)
  trunk.png     derived, legless packs only: the trunk round the feet, redrawn above boots (section 3.7)
  labels_fix.png, under_fill.png, over_patch.png   optional SOURCE files: reviewed label corrections (install_plan), and stored paint that build_race lays under trunk.png (naga_male's tail behind the arms and its closed coil loop; section 5, 2026-12-11)
```

All anatomy is measured from the label map and nothing else (`tools/rigkit/derive.py`). Joints are the seams between labels. The skull is the largest circle that fits inside the head label, so ears, horns and beards cannot inflate a helmet.

A **variant** is a sibling folder:

- Re-skin (scars, skin tone, tattoos): `body.png` painted on the parent's canvas plus `{"inherits": "default"}`. Nothing else. `Rigs/races/orc/ashen/` is a working example (`python -m tools.rigkit.reskin orc ashen` makes it from the current default).
- New build (heavier, taller): its own `body.png` and `labels.png` plus `{"inherits": "default", "labels": "labels.png"}`.

Then `python -m tools.rigkit.build_race <race>/<variant>`.

What a variant inherits (`core.merge_variant`, mirrored by `RigLibrary.merge_variant`): a re-skin takes every missing key and frame from its parent. A new build takes identity and world scale only. Its frames, hand cut-outs, overlays, size and pins are measured from its own label map and never come from the parent, so a new build whose camera hides the legs has no leg frames. Before 2026-11-28 it kept the parent's.

**`legacy` variants.** When a repainted race is promoted (`python -m tools.rigkit.promote_race <race>`), the repaint becomes `<race>/default` and the old painting stays as the standalone variant `<race>/legacy`. Nothing is lost and before/after sheets stay possible. `gen_plan` and `install_plan` read head size, fingertip span and the skin swatch from `<race>/legacy` when it exists.

### 3.3 Items are data

```
Rigs/items/<id>/
  art.png
  item.json    slot, frames, mesh cells, layer, the Items.json ids it dresses
```

`python -m tools.rigkit.ingest <id> <art.png> --slot torso` measures the frames from the art's alpha: armpits from the column-thickness profile, sleeve axis and radius, hem and collar extent, or the bounding box for rigid pieces. It also stores the mesh as a cell list so the engine never scans pixels. Anything measured can be overridden in `item.json` and pinned so a re-ingest keeps it.

`item_ids` replaces the alias table: the pack says which Items.json ids it dresses.

### 3.4 Runtime

`Characters/rig2/`:

- `rig_fit.gd` (`RigFit`): the fit maths, a line-for-line mirror of `tools/rigkit/core.py`.
- `rig_library.gd` (`RigLibrary`): loads and caches skeleton, race packs with variant inheritance, item packs, and the game-id lookup.
- `rig_character.gd` (`RigCharacter`): `setup(race, variant)`, `wear(id)`, `remove(id)`, `cannot_wear(id)`, `grip(side)`. `wear` builds one textured `Polygon2D` per item side on the spot. `set_animated(true)` builds the poseable node set; `pose_flat`, `pose_xforms` and `apply_pose` pose it.
- `rig_pose.gd` (`RigPose`): clip sampling, blending, forward kinematics, arm IK. Mirror of `tools/rigkit/pose.py`.
- `rig_clips.gd` (`RigClips`): loads `Rigs/clips/clips.json`.
- `rig_skin.gd` (`RigSkin`): mesh skinning arithmetic. Mirror of `tools/rigkit/skin.py`.
- `rig_animator.gd` (`RigAnimator`, a `RefCounted`): idle / walk, the phase-locked attack layer, arm IK, for one `RigCharacter`.
- `rig2_bridge.gd` (`Rig2Bridge`, a `Node2D`): the adapter the game uses behind the flag.
- `rig_ramp.gdshader`: the colour ramp for fists and gloves.

An item that cannot be worn says why (`race naga_male has no leg_l`) instead of vanishing.

### 3.5 Decisions and why

**Rig ownership moves into TFA.** The cross-repo generator made every fix a two-place edit and tied the game's runtime script to a project with no TFA autoloads. The new runtime is ordinary hand-written GDScript in TFA, and the offline tools live in `tools/rigkit/`. The old repo becomes the art workshop and archive. It stays read-only from here.

**Fit at runtime, not at build time.** Baking was the cause of the item x race matrix. The fit is a few hundred vertices of arithmetic at equip time. Cost measured in the headless test: all 52 races dressed in six items in well under a second.

**Frames instead of mesh-to-mesh warping.** I weighed three options:

- Keep per-race baking but automate it better. Rejected: it cannot make variants or new items cheap, whatever the automation.
- Free-form silhouette matching (warp the item until it covers the body). Rejected: it is what the coverage-grow passes already approximate, it distorts art unpredictably, and it cannot be checked by a simple rule.
- Named frames (chosen). Every placement is explainable from two small dictionaries, the same arithmetic runs in Python and GDScript, and a bad fit shows up as a number.

**Held gear stays on the existing weapon system.** `WeaponShape` already sizes art from `total_length` and puts the grip on the holder. Weapons were never the baked problem. The new rig only has to expose `grip(side)`.

**`_l` and `_r` stay image-left and image-right.** All 52 label maps are painted that way. Every pack faces south, so `_r` is the main hand.

### 3.6 Hands

Added 2026-11-27 after the user asked for weapons that are "actually held in the hands rather than just sitting on top of them" and a better glove fit. Sheet: `tools/rigkit/out/hands/hands_sheet.jpg` (before and after, three races). Numbers: `python tools/rigkit/out/hands/compare_gate.py`.

**What was wrong.** The hand was only pixels of `body.png`. A held item was drawn above it, so it lay on the back of an open hand. A glove was one picture stretched onto the hand's bounding box, and one picture cannot match the finger layout of another painting (gauntlets squashed to x0.43, gloves left fingertips bare).

**The design in four rules.**

1. **A hand has a pose.** `open` is the hand the race painting already has. `grip` is a fist. Holding anything closes that hand; so does being the second hand of a two-handed item. More poses later are more entries, not more code.
2. **The fist is one shared greyscale painting** (`Rigs/hands/humanoid/grip.png`, made by the guide method, `tools/rigkit/gen_hands.py`). It is fitted to each race's palm frame and coloured through that race's skin ramp, so every race, variant and re-skin has a fist with no art of its own.
3. **The fist is drawn over the item, and the item crosses the fist at a hold angle** (below, "Hold angle"). The blade or spear head comes out on the front side of the fist and the pommel or spear butt on the other. No per-weapon mask is needed.
4. **A glove is the hand that is showing, drawn again in the glove's material,** plus rigid pieces cut from the glove's art (cuff on the wrist, back-of-hand plate on the palm). The fingers are the race's own fingers, or the shared fist, recoloured. That is why a glove covers any hand in either pose with nothing tuned per race.

**New frames** (measured by `derive.py` from the label map, like every other frame):

| Frame | What it is |
|---|---|
| `palm_l/r` | Origin at the wrist seam, forearm axis. `ly` = the hand's half-width (radius of the largest circle inside the hand label, the same trick as the skull); `lx` = distance to the knuckle line. Finger spread, finger count and claws do not move it |
| `wrist_l/r` | Wrist seam, forearm axis, `lx = ly` = half the wrist's width. Glove cuffs sit here |
| `grip_l/r` | Re-defined: the **front of the closed fist**. A held item's hold point lands here |

**New race data** (all written by `build_race`, nothing by hand): `skin` (four tone stops and four colours read off the hands: outline, shadow, mid, light) and `parts.hand_l/r` (the open hand as a list of 2 px cell runs of `body.png`). No new image files per race.

**Held items** (`ingest`, main_hand / off_hand). The item's `grip` frame now sits on its hold point, not on Items.json `grip_position`. On a sword `grip_position` is on the crossguard, so ingest finds the guard in the art's width profile and puts the hold point at its back edge: the guard rests against the knuckles on any size of hand. An item with no guard (spear) is held around its grip point. `item.json` gets a `hold` block: `at`, `handle`, `width`, `offset` (world px between hold point and gameplay grip point), `tail` (`under` | `over`), `layer` (`through` | `over` for shields), `hands` (1 | 2, from Items.json `grip_style`) and, for two-handed items, a `grip2` frame.

**Gloves** (`ingest --slot hands`). `item.json` gets a `hand` block: `ramp` (four colours), `cuts` (wrist and knuckle lines of the art) and `pieces` (`cuff`, `back`; each has its own frame and mesh; either may be absent). The old single-image `hand` frame is kept as the fallback.

**Hold angle** (added 2026-11-28, after the user saw the repainted crowd and said the weapons looked "cut off"). The first hold lined the item up with the forearm and drew everything behind the fist under the whole body, so a pommel or spear butt lay hidden under the forearm and the weapon seemed to start at the knuckles. Now (`core.hold_frame`, `RigFit.hold_frame`):

- Seen from above, palm down, a closed hand holds a handle *across* its fingers. The handle crosses the fist at the **hold centre**, `back` = 0.27 palm half-widths behind the front of the fist (a shaft with no guard sits deeper, `shaft_back` = 0.6, so the fingers close over it).
- It crosses at the **hold angle**, degrees from the forearm toward the character's front (image south), mirrored for the left hand. The fist round the centre is an ellipse (`back` along the forearm, `across` = 0.92 sideways); a guarded item's hold point (the back of its guard) lands where the handle line leaves it, so the guard rests against the side of the fist at any angle. At 0 degrees this is exactly the old hold.
- The angle is data: `item.json` `hold.angle` overrides; otherwise the default of `hold.style` in `skeleton.json` `hands.hold.angles`. Styles: `sword` 60, `dagger` 75, `spear` 60, `two_handed` 60, `shield` 0 (an item with no `style` gets one guessed from its hold block). Phase-2 animation can rotate it. `RigCharacter.held_frame(item, side)` gives the hold point and tip direction.
- The **tail** (everything behind the hold point) now draws at `tail_z` 14: under the item's front and the fist, over the body and sleeves. In the T-pose it lies beside the arm, so nothing hides it.
- Chosen by look on `tools/rigkit/out/hands/weapons_angle_sheet.jpg` (45/60/75/90 on five races, bare, gloved and gauntleted); before and after on `weapons_after.jpg` (`python -m tools.rigkit.weapons_sheet angles|after`). 60 reads as a held sword at game size and keeps the blade clear of the arm; 75 keeps a dagger compact and pointing forward; 45 and below starts to read as an arm extension again, 90 looks stiff. The crowd sheet's tiles were also clipping long weapons; `race_sheets crowd` now uses taller tiles and reports any clipping, and the renderer pads its canvas by the longest held item's reach.

- Gate, held items on all 104 hand-rig packs (`check --items longsword,dagger,spear`): before 312 FAIL (the tail 95-100 % hidden under the body); after 0 FAIL, 120 WARN. The tip shows on every row and the butt or pommel on every spear and on 95 of 104 longswords; the WARNs are the dagger's pommel inside the fist (62), the spear shaft wider than the fist (30), the handle only 58-75 % covered where it crosses the smallest fists (14 spear, 5 longsword) and the longsword pommel inside the 9 biggest fists.

**Weapon scale** (added 2026-11-29; the user: weapon size "should scale to race size"). A held item is drawn at its authored world size times the race's **held scale**, which is gameplay's `body_size_mod` from `data/races.json` (`body.body_size_mod` of the pack's `race`). The rig reads it at load time (`core.held_scale` / `RigFit.held_scale`, `RigLibrary.body_size_mod`); nothing is copied into `race.json`, so races.json stays the one source.

- *Why that number and not the hand.* The game already scales the drawn weapon by exactly `body_size_mod` (`ProceduralCharacter._update_holder_scale` sets both weapon holders' scale to it; `RaceDatabase` calls it after applying the race). Melee reach is `MeleeReach.reach_px = (hand_reach + total_length x grip_position) x body_size_mod` (`hand_reach` per race since 2026-12-07, `races.json body.hand_reach`, 48 for the human; `rig2_in_game_testing.md` 0.6), the AI's approach / attack / too-close ranges (`ai.gd _refresh_engagement_ranges`, `max_center_dist`) use the same function, and the weapon's hit areas (`WeaponShape`) hang off the scaled holder. Drawing by the hand instead would make the picture disagree with the hit test. The body art does NOT scale with it: the old rig sizes bodies by `rig_scale` (cosmetic), and the new rig keeps legacy head size and fingertip span.
- *Where.* `hold_frame` multiplies its `lx`/`ly` by the held scale (a race side without the hand rig gets it in `target_frame`). Hold centre, angle and guard placement are measured on the fist and do not change; the item shrinks or grows about its hold point. `render.held_reach` pads by it.
- *Runtime.* `RigCharacter.held_scale()`; `set_held_scale(s)` overrides it for one character (pass the live `body_size_mod` when a template or a save differs from the race; `s <= 0` returns to the race value) and rebuilds held items. `held_frame()` now also returns `scale` (phase 3 sets the `WeaponShape` holder's scale to it, as `_update_holder_scale` does) and `hold_offset` (`hold.offset x scale`, game px between the hold point and the gameplay grip point); its `px_per_world` stays pack px per game px, as in `grip()`.
- *What it changes today.* Every rigged race has `body_size_mod` <= 1.0: 1.0 for most, 0.9 grimalkin, 0.7 dwarf, gnome, goblin, halfling, kobold. So only those 24 packs (of 105) change, and their weapons get 10 or 30 % smaller. Gate over all 105 packs (`check --items longsword,dagger,spear`): before 0 FAIL / 125 WARN, after 0 FAIL / 130 WARN. Spear "shaft wider than the fist" 29 -> 20 WARN, handle under-gripped 18 -> 15, but "pommel all inside the fist" rises (dagger 65 -> 76, longsword 13 -> 19): the 0.7 races' fists are 0.8 to 1.06 x the human's while their weapons are 0.7 x. Sheet: `tools/rigkit/out/hands/weapons_scaled.jpg` (`python -m tools.rigkit.weapons_sheet scaled`).
- *Where body_size_mod and the painted hand disagree* (fist width relative to the human, divided by `body_size_mod`; 1.0 = the human's fit of hand to weapon): biggest orc 1.54, dwarf_male 1.52, saurian_male 1.49, dwarf_female 1.48, orc_female 1.46, goluna_female 1.44, sobruaro_male 1.41; smallest naga_male 0.50 (fixed 2026-12-08: the pack was at the wrong scale, see section 5), aedelf_female 0.53, cerebrals_female 0.58, high_elf_female 0.59, goluna_male 0.60. These are gameplay values or legacy art sizes; changing either is the user's call.

**Draw order at a hand:** body 0 < legs 3 < feet 4 < trunk over feet 5 < sleeves 6-9 < arms over garments 10 < held item tail 14 < held item 15 < fist 16 < gloved hand 17 < glove back 18 < glove cuff 19 < head 20 < items held `over` 21.

**Runtime.** `RigCharacter` draws the body as three polygons on one texture (`Body`, `Hand_l`, `Hand_r`). `wear()` of a held item closes the hand: the open-hand polygon is hidden and `Fist_<side>` shown. Gloves are rebuilt in the new pose. New calls: `hand_pose(side)`, `set_hand_pose(side, pose)` (an empty fist; `""` returns to the rule), `cannot_grip(side)`, `grip_target(item, side)`; `grip(side)` also returns `pose`. Colour goes through one small shader, `Characters/rig2/rig_ramp.gdshader`.

**Why this one.** Three designs were weighed.

| Option | Verdict |
|---|---|
| Squash each race's own painted hand into a fist (no art at all) | Rejected as the base. A prototype read as a fist but was lumpy on the orc, and plate fingers lose all detail. Its ideas kept: palm circle, item under the hand, handle measured from the art |
| A painted fist per race | Rejected as the default: about 50 races times 4 generations, and every new race or new-build variant needs one more. Kept as an override: a race can ship its own hand set (`"hand_set"` in `race.json`) |
| One shared fist coloured per race (chosen) | A new race needs nothing. A new glove needs one picture. The cost is that claws, fur and scales do not show on the closed hand |
| Stretching a glove picture to the hand's silhouette | Rejected: unpredictable, and it cannot be gated by a simple rule |
| Splitting fingers over and under the handle | Not needed: seen from above with the palm down, nothing of the hand is under the handle |

**Results** (gate over all 55 packs; glove cover is 1.00 by construction, because the glove is the hand recoloured, so spill and stretch are the informative columns):

| | Before | After, open | After, gripping |
|---|---|---|---|
| leather_glove cover (worst / median) | 0.74 / 0.87 | 1.00 / 1.00 | 1.00 / 1.00 |
| leather_glove spill (worst) | 0.23 | 0.00 | 0.00 |
| plate_gauntlet cover (worst / median) | 0.81 / 0.91 | 1.00 / 1.00 | 1.00 / 1.00 |
| plate_gauntlet stretch | 0.43 to 1.08 | 0.83 to 1.59 | 0.75 |
| plate_gauntlet WARN rows | 32 of 110 | 0 | 0 |
| Handle inside the hand (longsword / dagger / spear, median) | 0 | | 1.00 / 1.00 / 0.97 |

**Known limits.**

- **The second hand of a two-handed grip** was not placed at the time of writing; since 2026-12-07 (round 1) the animator's second-hand layer closes the off fist on `grip2` (`docs/design/rig2_animation.md` 5; section 5 below for the gaps).
- **The shader is not pixel-checked by a test.** Headless Godot does not render. The parity test checks geometry, layering, the pose rule and that the material is set; the colour maths is mirrored in `core.ramp_colour`. Fists drawn through it are in the engine captures (`tools/rigkit/out/anim/engine/`).
- **Race character is lost on the closed hand**: the shared fist is smooth skin in the race's colours. Scaled, furred and clawed races get a plain fist.
- **The fist is softer than the paintings** at 4x zoom (a 135 px greyscale picture, re-inked at the rim). At game size it reads cleanly.
- **Gauntlet fingers are recoloured fingers**, not articulated plates. The gauntlet's identity is its cuff and knuckle plate.
- **The glove's wrist and knuckle lines are pinned by eye** for the two existing gloves (`cuts` in `ingest.LEGACY`); the automatic measurement was off on both. That is per item, never per race.
- **The spear's shaft** was as wide as a small fist (7.1 world px). Fixed 2026-11-29 (the user: "the shaft just seems too thick"): `Items/spear.png` was repainted in place with Gemini (`gemini-3-pro-image`, 10 generations, the outlined cel register of `longsword.png`; refs: the old spear with its shaft cut down to 42 px as the shape and aspect guide, plus `longsword.png`). Same 1334 x 1333 canvas, same drawn extent (y 13 to 1293) and shaft centre, same head with straight swept-back lugs and a short collar, so the old rig (`WeaponShape` fits the texture's longest side to `total_length`) draws it at the same length and grip, and Items.json is untouched (spear has no `base_width`). The shaft is now 44 art px = 3.3 world px (46 % of before). Re-ingested: `hold.width` 7.06 -> 3.27, `at` 0.7075 -> 0.7079. Gate, spear on all 105 packs: WARN 31 -> 0 (shaft wider than the fist 20 -> 0, handle under-gripped 11 -> 0), gripped min / median 0.58 / 0.97 -> 0.96 / 1.00, tip and butt still show on every pack. Sheet: `tools/rigkit/out/hands/spear_new.jpg`. Note that git tracks the file twice, as `Items/spear.png` and `Items/Spear.png` (one file on Windows; both index entries change together).
- **Hold point and hitbox.** The hold point is 3 to 4 world px from Items.json `grip_position` (`hold.offset`). Resolved by Option A (the block below): the weapon holder is placed at the hold point plus `hold_offset`.
- **Big fists swallow short hilts.** Weapons scale by `body_size_mod` (above, "Weapon scale") while repainted races keep their legacy hand size, so on large hands (orc 13 world px across at 1.0; dwarves 9 px at 0.7) the longsword's 9 px behind the guard (6.6 px at 0.7), and on most races the dagger's 5 px, stay inside the fist: no pommel shows. The gate WARNs ("all inside the fist"). Longer hilt art, a smaller shared fist, or different `body_size_mod` values would fix it; that is the user's call.
- **The tail draws over the arm** where an angled weapon crosses it. This concerns the rig's own held item packs (showcase, offline sheets). In the game the weapon picture is the game's own `WeaponShape` sprite at z 15, over the arms and under the fist.
- The automatic gate cannot say whether a hand looks good. Look at the sheet.

> **RESOLVED: weapon hitbox placement (was "FLAGGED FOR PHASE 3"). Option A, approved by the user and done 2026-12-07.** Wiring and numbers: `docs/rig2_in_game_testing.md` 0.2 and 0.4.
>
> - **The question was.** The new rig holds an item at its hold point (a sword: the back of the guard), 3 to 4 world px from Items.json `grip_position` (`item.json` `hold.offset`; `RigCharacter.held_frame()` returns it as `hold_offset`), and it has no counterpart of the old rig's outward push for short weapons (`ProceduralCharacter._held_item_clearance`). Until now (the interim answer) the gameplay weapon (holder, `WeaponShape` hit area, tip, projectile origin) followed the hidden old rig and only the weapon's `Sprite2D` was moved onto the new hand, so the drawn weapon was 16.6 px mean, 30.8 px max from the hit area at the hit frames of the test fight.
> - **Option A (done).** With the flag on and the new rig on screen, `Rig2Bridge.place_holders` puts each weapon HOLDER on the new rig's grip anchor: the hold point under the posed hand shifted along the blade by `hold_offset`, i.e. Items.json `grip_position`; turned 90 degrees; z 18; scale `body_size_mod` as before (= `held_frame().scale`). The hit area, tip and projectile origin are therefore where the weapon is drawn: `tests/rig2_hit_area_test` (human, human female, dwarf, orc; longsword, spear, dagger, mace, rapier, handaxe; three off-hand cases; pistol and shortbow shots) finds drawn tip, hit-area tip, gameplay tip and the tip worked out from the new rig's posed hand within 0.000 px at every hit frame and shot (tolerance 2 px). `grip_position`, `MeleeReach`, the AI ranges and Items.json are unchanged; character melee (`MeleeReach`) gives the same hits with the flag on.
> - **The push: not applied with the new rig** (the old rig keeps it). The new fist is drawn over the hilt and the hold point already puts `grip_position` under it; pushing the holder would put the hit area 5.6 to 8.9 px ahead of the drawn dagger or pistol blade (the push the old rig would give: human dagger 6.85, dwarf dagger / pistol 5.60, orc dagger / pistol 8.88, every longer weapon 0). Effect on the own body: the hit-area rectangle overlaps the character's own collision shape in 4 of 17 cases with the flag on (human mace and dwarf handaxe standing, human off-hand handaxe and shortbow also when attacking) against 0 of 17 with the old rig; harmless for gameplay (a hit area masks objects only, characters are `MeleeReach`), and the picture there is unchanged (it is the same drawn weapon as before).
> - **What changes in gameplay with the flag on** (`tests/rig2_ab_fight_test`, `tests/rig2_ab_cull_test`, reported): object hits on doors, crates and other structures and items, shot origins and directions, weapon tips. Character melee, damage, health and timing stay identical (asserted). Gameplay does not depend on the camera: an attacking or aiming character is posed every frame in or out of view (object hits and shots equal with view culling on and off).
> - **The hidden old rig is stopped** while the new rig is the picture and places both holders (nothing reads its pose any more), and runs again, in phase, when the picture flips back to it.
> - Guard tests, all green flag off and with `-- --rig2`: `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check`, `melee_reach_check` (report identical both ways), plus `rig2_hit_area_test`, `rig2_weapon_tip_test`, `rig2_ab_fight_test`, `rig2_ab_cull_test`, `rig2_flag_off_test`, `rig2_animator_test`. The `# RIG2-PHASE3 FLAG` code markers are removed.

**Gameplay decisions left for the user** (weapon scale and spear, 2026-11-29; no gameplay code or value was changed, the melee guard tests pass headless):

1. **Big fists swallow hilts** where the painted fist is large for the race's `body_size_mod` (fit 1.41-1.54: orc, dwarf_male, saurian_male, dwarf_female, orc_female, goluna_female, sobruaro_male). Raise `body_size_mod` (also changes reach, AI ranges, leg animation), paint longer hilts, use a smaller fist on those races, or accept it.
2. **Small hands at 1.0** hold weapons big for them (fit 0.50-0.69: naga_male (fixed 2026-12-08, it was the pack's scale, not the hand), aedelf_female, cerebrals_female, high_elf_female, goluna_male, elf). Legacy art sizes; accept or change.
3. **The new spear** (3.3 world px shaft, 46 % of before, cooler silver head, longsword-weight contour) has not been seen by the user. Pike, glaive and halberd art was not looked at.
4. ~~**Phase 3 hitbox placement**~~ Decided 2026-12-07: Option A, the holder follows the new hand plus `hold_offset`, no push (the block above).
5. ~~**The orc's drawn weapon reaches 16 to 29 px past its melee reach**~~ Decided 2026-12-07: hand reach is a per-race number (`races.json body.hand_reach`, `tools/rigkit/hand_reach.py`); orc rows now -0.4 / -3.9 / +9.2 px. `docs/rig2_in_game_testing.md` section 0.6.

### 3.7 Enclosing headwear, enclosing footwear, eye line, helm size, trunk over feet, clean edges

Added 2026-11-27 with the item repaint tooling (enclosing footwear and the eye line: 2026-12-05). All five are data plus a few lines in `core.py` / `render.py` and their mirrors in `Characters/rig2`; the parity test covers them (section "BODY").

**Enclosing headwear.** An item pack may say `"encloses": true` (`great_helm` does; `dark_hood` was painted with its face opening keyed out instead, so it leaves the flag off). While such an item is worn the wearer's head is not drawn at all, so ears, jaw, tusks and long noses cannot stick out of it. Open helms and hats leave the flag off and the ears stay visible.

- `build_race` writes `bare.png`: the head label's bounding box of the body painting with the head removed. Where the trunk is under the head (the torso frame's own footprint) the head is replaced by plain skin, blurred from the trunk around it, with a contour where it now borders nothing; elsewhere it becomes transparent.
- The body polygon is drawn with that box cut out (`core.cut_rect` / `RigFit.cut_rect`). The box is a node of its own: `HeadBox` (the painting) normally, `Bare` (the patch) while enclosed. The `Head` overlay is hidden while enclosed. `RigCharacter.head_enclosed()` reports the state.
- The hair is not part of what is hidden: the overlay `hair` is drawn in the head's place (node `Hair`), see "Helm size" below.
- Limits: the patch is flat skin, so on a legacy three-quarter pack, where the face hangs over the chest, a paler patch can show below a hood. The rule is all or nothing per item: a hood that should show the nose but hide the ears is not expressible.

**Enclosing footwear (toes never show past a boot).** A boot is fitted to the foot label's bounding box, but its toe is rounded or pointed and a bare foot is not: splayed toes, claws and webbing filled the box's corners and showed beside and in front of the boot. Before the rule, 5 to 11 % of the bare foot was still visible on every repainted default pack (`check`'s `toe_peek`; worst: dwarf_female, halfling_male, dwarf_male, the gnomes, the goblins). Making the boot bigger would have ballooned it on every race to cover the widest one, so the boot is left alone and the bare foot is not drawn:

- A FEET item pack with `"encloses": true` (`leather_boot`, `plate_sabaton`; set in `tools/rigkit/items_td/<id>.json`, so a re-install keeps it) hides the wearer's bare feet while it is worn. `encloses` is read per slot (`core.encloses(items, slot)` / `RigFit.encloses`): a helm never hides feet and a boot never hides a head. Footwear that should show toes (a sandal) leaves the flag off.
- The feet are cut-outs of the painting, exactly like the open hands: `build_race` stores `parts.foot_l` / `parts.foot_r` in `race.json` (the foot label's cells on the 2 px grid, with the painted outline up to 6 px outside the label). Only foot pixels go. The trunk, a tail, a beard or a muzzle that lies beside or over the feet is untouched, which a box swap like the head's could not do: on 49 packs the head's box overlaps the feet.
- The body polygon and the head's box are drawn with those cells cut out (`core.cut_part` / `RigFit.cut_part`, `core.head_box_quads`), and the cells are their own nodes, `Foot_l` and `Foot_r`, on the body layer: visible barefoot, hidden while enclosing footwear is worn. `bare.png` is written without the feet, so the rule is the same under a great helm. `RigCharacter.feet_enclosed()` reports the state.
- A race with no foot label (nothing to wear a boot on) and a pack built before the rule have no foot cut-outs and are drawn as before.
- Gate: `check` adds `toe_peek` to every feet row, the share of the bare foot still drawn outside the boot. WARN above 2 %, FAIL above 5 %. Sheet: `python -m tools.rigkit.boots_sheet` writes `tools/rigkit/out/items_td/boots_toes_before_after.jpg` (the 12 worst races, both boots, rule off and on, and the whole character at game size).
- Limit: the boot itself is unchanged, so on a race with very wide feet (newt, saurian, draconian) the booted foot is narrower than the bare one. That is how a boot reads; nothing of the race shows through.

**Eye line of open-faced headwear (the golden helm).** The user, 2026-12-05: "The Golden Helmet sometimes looks a bit goofy. On the Dwarf the eyeholes seem to be over its beard. In several other races the eyeholes are a bit off in placement as well. Possibly a perspective issue with the art." It was the art's perspective, plus one thing no art can fix:

- *Cause 1, the art.* The helm's guide had a 3D face wall, and the painter drew that wall face-on: the dome squashed into the top half of the picture and a see-through face opening from 0.6 to 1.45 head radii in front of the head's centre, cheek plates down to 1.88. A camera 15 degrees off vertical sees a face guard as a strip about 0.5 radii deep. On every race the opening lay over the mouth, beard, neck or chest and the helm was half again as long as the head.
- *Cause 2, the faces.* The paintings do not agree on where the eyes are: measured on the 52 default packs, the eye line is 0.58 (dwarf_male, whose face is painted wide open) to 1.50 (saurian_female, a long head) radii in front of the head frame's centre, median 1.0. A rigid helm centred on the skull cannot meet all of them.
- *Fix 1, the art* (`gen_item`, `open` shell, new `visor` knob; `tools/rigkit/items_td/README.md`). The face guard is authored on the picture, not in 3D: brow band at 0.80 radii, front edge at 1.38, two cheek plates, a nasal bar, and between them two **eye slots that are opaque deep shadow, not holes**. A slot that shows whatever skin, hair or beard happens to be under it is what made the old helm look wrong; a dark slot reads as "eyes behind it" on any face, including the humans and elves whose eyes are hidden under a fringe. Repainted with Gemini (`gemini-3-pro-image`, 4 generations, picked `e1_4`, guide IoU 0.993; the same design: gold dome with ridge, nine crown spikes, spiked brow band with a centre diamond, nasal, cheek plates). The helm is now 2.73 radii long instead of 3.24 and ends 1.37 in front of the centre instead of 1.88. The old art and item.json are filed in `tools/rigkit/out/items_td/golden_helm/before_eyes/`.
- *Fix 2, the fit.* A race pack has `"face": {"eye": v}`: the eye line in head radii in front of the head frame's centre. `build_race` measures it from the painting (`derive.eye_line`: the topmost strong pair of dark marks mirrored across the head's centre line inside the face label; brows sit on the eyes, nostrils, mouths and tusks are further forward). A doubtful reading is stored as `{"by": "unsure"}` with no `eye`, and then nothing slides. A head item pack may have `"face": {"eye": v, "slide": [back, forward]}`: where its eye slots are on its own head frame and how far it may move. `core.face_slide` / `RigFit.face_slide` moves the item's target frame along the head's front-back line by `race eye - item eye`, clamped to `slide` (golden_helm: 0.92, `[-0.45, 0.15]`; forward is kept small because a helm pushed forward bares the back of the head). An item or a race without the block is fitted exactly as before.
- *Pins.* Every default pack's reading was looked at on a ruled sheet. The automatic one stands on 38 of the 52. On 13 it took the moustache, a horn base or a nose shadow for the eyes, was unsure, or the eyes are under hair, and those are pinned by eye (`python -m tools.rigkit.build_race --face --eye dwarf_male=0.58`; stored as `"by": "pinned"`, kept by `build_race`, dropped when a race is repainted, because the new painting has new eyes): dwarf_male 0.58, dwarf_female 0.85, draconian_female 0.70, draconian_male 0.70, goatmen_male 0.72, grimalkin_male 0.90, kobold_female 0.85, kobold_male 1.03, sahuagin_male 0.88, sobruaro_female 1.00, sobruaro_male 1.10, and the two whose eyes are under hair, human 1.15 and elf 1.20. `gnome_female` (mushroom cap over the whole face) has no eye line. The `legacy` packs carry the automatic value only (39 read, 8 unsure); four were checked by eye, the ones the gate flags. The five races promoted in the fourth race pass (goluna_male 0.87, half_orc_female 0.85, naga_male 0.85, orc_female 0.90, vampire_female 0.96) carry the automatic reading; each was checked on a `helm_sheet` of the five and the ticks sit on the eyes, `eye_off` +0.00.
- *Gate.* `check` adds `eye_off` to every head row whose item has `face.eye`: how far the slots end up from the eyes after the slide, in head radii (+ = toward the chin). WARN above 0.30, FAIL above 0.45. Full gate after the change (`tools/rigkit/out/check_after_helm.json`, against `check_after_boots.json`): only golden_helm rows changed status, 105 ok -> 100 ok / 3 WARN / 2 FAIL; every one of the 47 repainted default packs is ok except saurian_female (WARN, -0.43). The two FAILs and two of the WARNs are `legacy` packs (aedelf_female/legacy -0.55, dwarf_male/legacy +0.68, elf/legacy -0.44, human_female/legacy -0.31): on those three-quarter paintings the face hangs up to 1.6 radii in front of, or sits behind, the circle the helm is fitted to, and the readings are correct. No default pack uses them. Totals: FAIL 24 -> 26, WARN 177 -> 180.
- *Other headwear, checked and left alone.* `great_helm` encloses the head and its slit is painted, so nothing of the face can disagree with it. `kettle_helm` has no face opening. `dark_hood` has a see-through face notch from 0.99 radii forward; on the sheet it reads as a hood pulled low on every race looked at, and sliding cloth back to uncover the eyes would bare the nape, so it has no `face` block.
- *Sheet.* `python -m tools.rigkit.helm_sheet` writes `tools/rigkit/out/items_td/golden_helm_eyes_before_after.jpg`: dwarf_male, dwarf_female, human and the nine worst others, head enlarged and whole character at game size, before and after; yellow ticks mark the race's eye line.
- *Limits.* (The helm's size on big-haired races is set below, "Helm size".) On saurian_female the eyes are 1.5 radii forward and show just in front of the helm (WARN). The eye line is one number: a head painted turned or tilted would need more. Slots are 0.2 radii tall, about 3 px at game size.

**Helm size (helm fit v3: the skull, plus a limited share of the hair).** The user, 2026-12-06: "helmets show up as massively too large on a few races. Seems more common on females."

- *Cause, measured on the 52 default packs.* Head items are fitted to the `head` frame, the largest circle inside the face + hair labels. On a bald or cropped head that circle is the skull. Under a mane, a bob or a mop of curls it is the hair. In half shoulder spans (the torso frame's `lx`) the head frame runs from 0.39 (naga_male) to 1.15 (cerebrals_male, whose head really is that big); the cropped-hair males sit at 0.48 to 0.52 and their long-haired sisters at 0.58 to 0.93 on the same face width.
- *The skull reading.* The one part of the skull a painting always shows is the face. `derive.skull_radius` reads its width, cheek to cheek, over the rows from 0.15 head radii behind to 0.35 in front of the eye line, and multiplies by 1.42 (the ratio head frame : face width on the packs whose head frame is the skull). A reading below 0.55 of the head frame is treated as no reading. `build_race` writes a `skull` frame into `frames` when the reading is under 97 % of the head frame, the pack has a hair label (at least 20 % of the head) and an eye line.
- *The rule (the user's design).* A helmet covers the hair on top of the head, up to a limit; longer hair shows round it. `core.head_fit` / `RigFit.head_fit` returns the circle a head item is fitted to:
  - radius = the head frame's (**hair-inclusive**), clamped to `[skull, K x skull]`, **cap `K = HELM_HAIR = 1.15`**;
  - the skull is never taken smaller than the **floor `SKULL_MIN = 0.50` half shoulder spans** (hair over the cheeks narrows the reading); a pinned skull is taken as set;
  - the centre moves from the skull's to the head frame's with the radius, which keeps the helm's front edge where the skull's is; the eye-line slide and `eye_off` are computed in that circle's radii (`core.race_eye(race, frame)`);
  - an item pack with **`"over_hair": true`** keeps the hair-inclusive `head` frame: `dark_hood` (`gen_item` copies the flag from the item spec into `item.json`, like `encloses`);
  - a pack without a `skull` frame is fitted to `head`, as it always was.
- *Hair overlay under enclosing helms.* `build_race` writes the overlay `hair`: the `head` overlay's hair-labelled pixels alone. While enclosing headwear hides the head, `hair` is drawn in its place on the head layer (engine node `Hair`; `render.hair_layer`; `anim_sheet` draws it too). The face, ears, horns and tusks stay hidden; the hair a great helm does not cover spills out from under it, and nothing that was never painted comes into view. Two repairs go with it in `build_race` (`HAIR_CLOSE = 0.22` head radii): a notch a horn or an ear leaves in `hair` is filled with the colour of the nearest hair; and `bare` is filled with skin in any gap narrower than twice that reach between the body and the hair, beside the body only. `python -m tools.rigkit.build_race --hair` rewrites only these two overlays and the `overlays.hair` entry.
- *Pins* (`race.json` `pinned` contains `"skull"`). `python -m tools.rigkit.build_race --skull <race>[/<variant>]=<r>[,<fwd>]|head|auto` (r in half shoulder spans, fwd in head radii in front of the head centre; `head` = the head frame is the skull; `auto` unpins). Current pins:

  | Pack | Pin | Why |
  |---|---|---|
  | elf/default | the head frame (0.757) | set by eye on `tools/rigkit/out/items_td/helm_fit_v3_elf.jpg`; the helm is drawn at the head-frame size |
  | human/default | the head frame (0.792) | thick cropped hair read as a mane; the user was content with the original human |
  | gnome_female/default | 0.60 | a mushroom cap over the whole face, nothing can be read |
  | mephistkin_female/default | 0.60 | the reading (0.75) took her wide jaw and horn bases for the skull |
  | orc_female/default | 0.56 | no reading: the mop hides the cheeks; her head frame (0.70) is the hair |
  | gnome_female/legacy | 0.60 | the default pack's value |
  | mephistkin_female/legacy | 0.60 | the default pack's value |
  | human/legacy | 0.68 | set on a sheet |

- *Gate.* `check` measures the picture. `helm_w`: the helm's size as drawn, the drawn half-width over the art's own half-width per head radius, in half shoulder spans. Too big: above 0.70 WARN / 0.85 FAIL on a pack with a hair label (a bald head cannot be sized for hair). Too small: `helm_hair` = the same size over the head frame, below 0.70 WARN / 0.62 FAIL (lost in the hair), and under 0.36 / 0.30 half spans on any pack. For enclosing headwear, on the composite the engine draws: `void` (head art hidden, not covered, nothing painted under it) and `patch` (hidden hair that bares the `bare` overlay's plain-skin fill), both WARN above 1 %, FAIL above 3 %; `snout` is the fill bared under the hidden face, WARN above 15 %, never FAIL.
- *Result.* Full gate, 2026-12-07 (`tools/rigkit/out/check_after_helm_fit_v3.json`, 105 packs, 21 items, 3045 rows): **FAIL 18, WARN 210, ok 2817.** All 18 FAILs are `legacy` packs (human_undead_male distortion 8, back items above small heads 7, golden helm on aedelf_female/legacy and dwarf_male/legacy 2, human/legacy in leather_armor 1). Head items on the 52 default packs: 0 FAIL, 18 WARN (kettle 5, golden 6, great 7), `dark_hood` ok on all. `helm_w` of the kettle helm, in half shoulder spans: elf 0.76 and human 0.79 (pinned to the head frame; WARN too big, accepted), dwarf_female 0.75 (WARN too big), gnome_female 0.69 (WARN too small against her cap, x0.67), mephistkin_female 0.69, half_elf_female 0.65, orc_female 0.65, gnome_male 0.62, the cropped and clamped packs 0.58.
- *Sheet.* `python -m tools.rigkit.helm_size_sheet` writes `tools/rigkit/out/items_td/helm_fit_v3.jpg`, `_p2`, `_p3`: all 52 default packs, kettle, great and golden helm, three tiles each (head-frame fit, skull fit, the rule), with the drawn width. `--k` / `--floor` try other constants; `--table` prints the numbers only.
- *Limits.* The limit is one factor on one reading; a pack whose reading is wrong needs a pin. Packs without a skull frame keep the head-frame helm even where the head is large for the body (halfling_female, goluna_female, goblin_female, half_orc_female, cerebrals_male): those are heads, not hair. A hat painted as hair stays visible behind a great helm (gnome_male's red cone, gnome_female's mushroom). The `legacy` three-quarter packs were not tuned by eye.

**Trunk over feet.** Feet items used to draw over the lower edge of the belly. On a pack whose legs are hidden (`race.json` has no leg frames) `build_race` writes `trunk.png`, the trunk's own pixels around the feet, and the engine draws it again as `TrunkOverFeet` at `body_layers.trunk_over_feet` (z 5), above feet items and below everything else worn. The legs and feet slots moved down one step to make room: legs 3, feet 4. Packs with visible legs get no overlay: there a boot sits at the end of a leg and nothing of the trunk is in front of it.

**Clean edges.** `gen_item`'s key (`key(..., soft=True)`) now redraws every keyed edge, the collar hole's included: the outline is smoothed, the first pixel of paint beside the ground (where the key colour bleeds in) is cleared, alpha fades in over two pixels and the faded band takes its colour from clean paint further in. The `head` and `over` overlays' label edge is feathered by about a pixel. Together these remove the jagged green fringe that showed above the head through a collar hole.

## 4. Art spec

### 4.1 The spec

**Camera (approved by the user 2026-11-27).** Orthographic, tilted 15 degrees off vertical toward the character's front. The test: the scalp fills most of the head and the face is a foreshortened strip along its bottom edge (brow, nose tip, front of the jaw), the shoulders are the widest part, the top of the chest and a glimpse of upper belly show, and the legs are shortened so only the feet show under the trunk. Depth is 22-30% of the arm span.

**Method.** Race bodies are not painted from a text description of the camera. `tools/rigkit/gen_plan.py` renders a 3D proxy of the race at this camera and the painting is made over that guide, so every race shares one camera by construction. The guide also supplies the label map. A candidate must match the guide's outline (IoU 0.90 or better) and pass a look at the head.

**Pose.** T-pose, arms straight out, palms down, facing south (toes toward the bottom of the image). Left-right symmetric.

**Canvas.** 1024 px on the long side, body centred. Generated on flat mid-grey, which is keyed out on install.

**Label map.** Same size as the painting, flat colours on black: body, face, hair, upper arm, forearm and hand per side, foot per side, optional leg per side, white for anatomy that sits over clothing. The colours are in `tools/rigkit/derive.py`.

**Items.**

| Slot | How it is painted |
|---|---|
| torso | Painted over an item guide rendered at the race camera (`gen_item`, shell `torso`): the garment on a T-pose form, neck hole keyed out, sleeves level, a strip of the back above the collar and the front below it |
| head | Painted over an item guide at the race camera (shells `bucket`, `brim`, `open`, `hood`): mostly crown, the front as a foreshortened strip along the bottom. A helm that covers the face sets `"encloses": true` (section 3.7) |
| feet | Painted over an item guide at the race camera (shell `foot`): the image-left foot, toes toward the bottom, with a short ankle cuff whose open top is keyed out |
| hands | One open hand from above, fingers toward the right. Only the cuff and the back of the hand are used as art; the fingers give the colour (section 3.6) |
| back | Hanging from the top edge; only the part that shows past the shoulders matters |
| held | Upright, business end at the top (unchanged) |

Two registers stay as they are: painterly for worn gear, outlined cel shading for held gear.

**Worn gear (torso, head, feet) is never measured from its art.** Its frames are the guide proxy's own anatomy, so the painting must stay on the guide's outline (IoU 0.95 or better is the target; 0.85 was accepted once). To add a worn item:

```bash
# 1. write tools/rigkit/items_td/<id>.json (shell, knobs, prompt words; fields in items_td/README.md)
python -m tools.rigkit.gen_item guide   <id>              # look at guide.png before paying for paint
python -m tools.rigkit.gen_item gen     <id> --n 4 --tag r1
python -m tools.rigkit.gen_item install <id> tools/rigkit/out/items_td/<id>/r1_2.png --id <id>
python -m tools.rigkit.check --items <id>
godot --headless --path . --import
```

A brand-new item has no earlier art, so put any picture of its material at `tools/rigkit/out/items_td/<id>/original.png` for the swatch, and add `item_ids` (the Items.json ids it dresses) to the new `item.json` by hand. To repaint an existing pack, install beside it (`--id <id>_td`, the default), compare with `gen_item sheet <id>`, then `gen_item promote <id>`: the repaint takes over `Rigs/items/<id>/` with its id, layer and `item_ids`, and the old art is filed as `original.png`.

### 4.2 What fails the spec today

Updated 2026-11-29, after the painted third race pass (section 4.3, "Third race pass, painted").

**Races.** Of the 52 default packs:

- **All 52 are on the standard** (repainted, judged, promoted): 17 from the first pass, 27 from the second, 3 from the third (elf, gnome_male, naga_female), 5 from the fourth (goluna_male, half_orc_female, naga_male, orc_female, vampire_female; 2026-12-05). Their old paintings are the `legacy` variants. No `tilt15` variant is left.
- **No default pack shows legs any more.** The 52 `legacy` packs are the old three-quarter views, kept for comparison only.

The label maps give the objective signal: a race whose thighs are visible has a leg label, and thighs are only visible when the camera is well off vertical.

The practical damage from the three-quarter view is that the head sits in front of the chest rather than on top of the shoulders. Collars cannot close around a neck, helmets drawn from above sit on a face, and the two camera angles look wrong side by side in a crowd. Boots were the clearest case: the repainted boot and sabaton have an ankle cuff that drew as an empty ring over the thighs of a legged pack. With the fourth pass no default has legs, so the ring is only left on `legacy` packs (the five new defaults were looked at in boots on their `compare.jpg` and on `cast_after.jpg`: the cuff tucks under the trunk).

**Items.** All 14 worn items with a rig2 pack are painted for the race camera. Still open:

- `breastplate` is being redone separately.
- `steel_greaves`, `leather_pants` and `armored_leggings` have no rig2 pack (`venonan_vestament` got one in item batch 1, 2026-12-07).
- Body armour sits a little off the body on some repainted races (10 to 15 % "off the body" WARN rows for `legionnaires_armor` on 6 defaults, `breastplate` and `dark_robes` on goblin_female), most on big-headed races where the head covers the chest.
- Back items still stand a little above small heads on 3 defaults, all WARN (`adventurer_pack` on half_orc_male and naga_male, `red_cape` on saurian_male). The `adventurer_pack` FAIL on goluna_male went with its repaint; no default pack has a FAIL row.

### 4.3 Art redo proposal (needs your approval; nothing has been regenerated)

The Gemini key works again as of this run (it was out of credits on 2026-11-01).

**Batch A: races to the overhead camera.** Regenerate the 34 three-quarter races, image-to-image from their current painting, with the human male as the camera reference. Each needs a new label map (auto-draft plus a pass by eye) and then `build_race`. Order: orc and orc_female first, since they are the named problem and the most common enemy, then half_orc, goblin, human_female and the launch-map races, then the rest.

**Status 2026-12-05.** Batch A is done: 52 of 52 races promoted to the standard (17 + 27 + 3 + 5 over four passes; see "Fourth race pass" below). The paragraph that follows is the state before the fourth pass.

**Status 2026-11-29.** Batch A: 47 of 52 races promoted to the standard (17 in the first pass, 27 in the second, 3 in the third), 5 held with their repaint waiting as `tilt15`: goluna_male, half_orc_female, naga_male, orc_female, vampire_female (see "Third race pass, painted" below). Batch B and C: 13 of 14 worn items promoted; `leather_boot` and `plate_sabaton` were promoted with the races, `breastplate` is being redone. `venonan_vestament`, `steel_greaves` and the two pants have no rig2 pack yet and were not painted.

**Batch B: torso garments from above.** Regenerate the nine garments as true overhead views with a visible back panel: peasants_stained_shirt, nobles_blouse, dark_robes, padded_vest, leather_armor, chain_shirt, legionnaires_armor, breastplate, venonan_vestament.

**Batch C: rigid pieces.** great_helm, plate_sabaton, steel_greaves, and the two pants if legs stay visible on any race after batch A.

**Pilot 1 (2026-11-26, four generations, `tools/rigkit/gen_overhead.py`): rejected.** Both modes copied a reference painting's camera. The user's verdict: "almost the same perspective but with the legs cropped off". The root cause is that the human painting used as the camera reference is itself a high three-quarter view whose face is hidden by hair, so no amount of copying it gives a plan view.

**Pilot 2 (2026-11-27, method bake-off, 29 generations, `tools/rigkit/pilot/`, outputs and `orc_bakeoff_sheet.jpg` in `tools/rigkit/out/overhead2/`).** Four methods were tried on the orc and ranked by three judges (camera, style, rig use).

| Method | Camera result | Verdict |
|---|---|---|
| Wording only ("top-down token", drone, plan view; style swatches only) | Shallow and legless, but 0 of 8 true plan views | Dropped |
| Clay guide (numpy height-map render of a parametrised proxy, painted over) | Silhouette IoU 0.95-0.99 with the guide, depth/span 21-22% (old orc 38%) | Chosen base |
| Blender guide (headless orthographic render, painted over) | Same lock, 6 of 6 plan views | Fallback for odd bodies (tails, wings, four legs) |
| Flat block-out paint-over (PIL shapes) | Same lock; cleanest heads | Its head recipe is adopted |

What was learned:

- **Give the camera, do not ask for it.** A rendered guide that already is the plan view fixes silhouette, arm level, depth and hidden legs every time. A full-body reference painting always drags its own camera along.
- **The model paints a face wherever the guide leaves room for one.** The face goes away only when the guide's skull is a plain dome with at most nose-tip and tusk-tip bumps on its south rim, and the prompt never names brow, eyes or mouth.
- **Naming a feature grows it.** Asking for "five clear toes" grew whole feet and shins.
- **A small skin swatch** (a patch of upper arm from the old painting, never the face or whole body) carries colour and line style without carrying the camera.
- **The guide also yields the label map and silhouette mask for free**, so a repainted race needs no hand-made or segmented labels, and silhouette IoU against the guide is an automatic gate. IoU cannot see a painted-on face, so a zoomed head crop still needs a look.

Still open after pilot 2: finish is softer than the house style in the best-camera images; the head sits a little south of the shoulder line in the clay guide; feet vary between toe tips and stumps; each recipe has only one to four samples. Next step is one merged recipe (clay guide + block-out head + swatch), run several times, before any batch.

**Pilot 3 (2026-11-27, merged recipe, 22 generations, `tools/rigkit/gen_plan.py`, outputs in `tools/rigkit/out/plan/`).** One tool now renders the guide (clay, tint, mask, label map in `derive.py` colours, JSON), generates candidates, and checks them (IoU against the guide, depth/span, symmetry, ground colour, head-crop sheet). Races are entries in its `RACES` dict; orc, human and halfling guides render, only the orc has been painted.

| Set (4 images, one frozen recipe each) | Clean heads | Judges' pass counts (camera / style / rig) |
|---|---|---|
| `final_*`: guide with nose bump and tusks | 0 of 4 raw | 1 / 2 / 2 |
| `v2_*`: nose bump removed, tusks only | 4 of 4 | 2 / 2 / 3 |

- **Removing the nose bump is what removed the face**: a nose between two tusks is read as a face and completed. 8 of 8 noseless images have a plain dome.
- **Cost:** the head is now a ball identified as an orc only by ears and tusks, and the judges disagree on whether that is acceptable.
- **Still open:** toes copy the guide's pegs literally and read as stalks; the chest shelf can read as thighs; outline weight and gloss vary run to run; the crown highlight drifts 11-30 px north; the shoulder label cut sits inside the painted deltoid.
- **Decision needed from the user:** strict 90 degree plan view (ball head, no face) or a small forward tilt rendered into the guide (a sliver of brow and nose, slightly deeper chest). The guide is 3D, so tilt is a parameter.

**Pilot 4 (2026-11-27, 15 degree tilt, 20 generations).** The user rejected the strict plan-view set ("all 4 look kind of insane") and asked for the camera tilted 15 degrees. Two guide renderers were run, a set of four each.

| Renderer | Where | Result |
|---|---|---|
| `gen_plan.py` (numpy, analytic ray cast, `--tilt`, default 15) | `tools/rigkit/out/plan/orc/tilt15_final_*` | Reads as a living orc in 4 of 4; IoU 0.96-0.97, depth/span 27%; 2 of 4 clean, 2 have a pink nose or glossier highlights |
| Blender proxy (`tools/rigkit/pilot/blender_tilt_*.py`) | `tools/rigkit/out/plan_blender/orc/final_*` | Also natural, IoU 0.95-0.96, depth/span 28-29%, but a paunchy build and squat legs; one emerald-ear and one four-toe artefact |

- **An anatomical proxy fixes the odd look at the source.** With a brow, nose and jaw form, one chest mass and real feet in the guide, no image had a ball head, peg toes or a split chest.
- **A true 15 degree view of a full-height figure shows the whole legs** (33-36% depth, about what the old orc has). Both renderers shorten the legs so only the feet show under the belly. This is a stylisation, the same one the existing human painting uses.
- **The model enlarges the face** past the guide's strip (30-40% of the head against a 25-33% target), and nose colour, gloss and outline weight still vary between runs, so expect to pick the best of about four.
- `gen_plan.py` is the chosen renderer; tilt 0 still reproduces the strict plan guide.

**Pilot 5 (2026-11-27, standard approved; 4 generations).** The user approved the 15 degree `gen_plan` look as the standard for every race. Two follow-ups were run and independently reviewed.

*Orc installed in the new rig.* `tools/rigkit/install_plan.py` turns a painted candidate plus its guide into a race pack: it keys the grey ground, snaps the guide's labels to the painted outline, moves the shoulder seam to the armpit, and runs `build_race`. `tilt15_final_3` is installed as `orc/tilt15` (standalone pack, no leg frames; `orc/default` untouched). Sheet: `tools/rigkit/out/plan/orc/tilt15_rig_sheet.jpg`.

| | orc/default | orc/tilt15 |
|---|---|---|
| Fit gate, 25 rows | 22 ok, 3 WARN, 0 FAIL | 18 ok, 7 WARN, 0 FAIL |
| Godot parity test | | 1,210 checks, 0 failures |

Open after the install:

- **Size match needs a decision.** The pack is scaled so fingertip span equals the old orc's. The head then comes out about 27% smaller in game than the old one, because the old painting's head was oversized by its camera. Matching shoulders, arm length or head instead gives a different scale each.
- **Boots and sabatons draw over the lower edge of the belly**: feet items sit above the body layer. Needs the trunk redrawn over feet items or the feet slot clipped to the foot label.
- **Gauntlets squash (x0.43) and gloves leave fingertips bare** on the spread-finger hands. Fixed by the hand rig, section 3.6.
- **The upper-arm frame tilts about 5.6 degrees** because the armpit seam's centre sits below the arm's centre line.
- **Front-view item art is now the main visual problem** (batches B and C): `great_helm` leaves jaw, tusks and ears out; shirt, vest and robes stretch x1.7 to x1.9; the breastplate collar reads as a wide ring.
- **Variant inheritance leaks frames**: a new-build variant that uses `inherits` keeps the parent's leg frames (section 3.2 recipe). Fixed 2026-11-28 (`core.merge_variant`, section 3.2).
- The parity fixture has no vertex samples for `orc/tilt15` yet.

*Second race.* Human and halfling tilted guides now pass the depth band (0.257 and 0.276), and a goblin entry was added and painted (`tools/rigkit/out/plan/goblin/tilt15_pilot_*`, 4 of 4 pass the gate, IoU 0.94-0.99, depth/span 0.277 against the orc's 0.270). Camera matches the orc. Style holds in 2 of 4 (best `tilt15_pilot_1`). Open: the goblin came out muscular, not wiry; its big head and ears cover most of the chest and shoulder tops, so torso items will have little visible area; eye sockets are large dark hollows. The halfling's face strip is very thin under the fringe, so its first painting is a risk. Guides side by side: `tools/rigkit/out/plan/tilt15_guides_sheet.jpg`.

**Pilot 6 (2026-11-27, 28 generations; three tracks, each independently reviewed).** After seeing the installed orc the user said the head was too small, agreed that front-view item art is the main visual problem, and asked for the hands to be rigged properly (section 3.6).

*Head size.* `gen_plan.py` has a `head_scale` knob that scales the whole tilted head together, and a `headsize` command that reads the legacy pack's head frame. **Convention: a repainted race keeps its legacy in-game head size.** The orc was repainted with `head_scale=1.362` and installed as `orc/tilt15_head` (best of four: `tilt15_head_3`; one of four matched the house style). Head radius in world px: default 14.11, tilt15 10.34, tilt15_head 14.12. Fit gate same as `orc/tilt15`. Sheet: `tools/rigkit/out/plan/orc/tilt15_head_rig_sheet.jpg`. Cost: visible trunk area drops 19%, to about the old orc's; guide depth/span is 0.290 against a 0.30 ceiling. The tracked orc `guide_t15*` files are now the big-head guide; `orc/tilt15` is reproducible from its `tilt15_final.guide*` snapshot.

*Top-down item art.* `tools/rigkit/gen_item.py` renders an item shell on the same proxy and camera as the races (torso garment: trunk plus upper arms with a keyed neck hole; helm: shell round the head), paints over it on a blue ground, and takes the item's frames from the proxy's own anatomy, not from the art. Three items were piloted as new packs beside the originals: `peasants_stained_shirt_td`, `breastplate_td`, `great_helm_td`. Sheet: `tools/rigkit/out/items_td/pilot_sheet.jpg`.

| Across all 55 packs | Old (ok / WARN / FAIL) | `_td` |
|---|---|---|
| Shirt | 18 / 34 / 3, median stretch 1.87 | 52 / 2 / 1, median stretch 1.07 |
| Breastplate | 42 / 12 / 1 | 50 / 4 / 1 |
| Great helm | 55 / 0 / 0 | 55 / 0 / 0 |

Open: ears stick out of the great helm on big-eared races (needs a rig rule: a full helm hides head pixels outside it); the `_td` breastplate came out bluer and brighter than the original and reads as a muscle cuirass with shoulder caps, so it is a different-looking item; plate needed a corrective round (1 of 4 clean); the shell copies the orc proxy's build; robes, long sleeves and layering are untested; `human/default` has an abnormal torso frame that loses cover. The items table in 4.1 changes for worn gear: painted over the item guide at the race camera, not "from straight above".

*Hands.* See section 3.6. Sheets: `tools/rigkit/out/hands/hands_sheet*.jpg`. Glove and gauntlet spill fell from 0.23 / 0.17 worst case to 0.00 / 0.01, gauntlet WARN rows from 32 of 110 to 0, and held handles sit inside the fist (median share 1.00 sword and dagger, 0.97 spear). The reviewer found and fixed a shader bug that would have drawn fists and gloves 35-50% too dark in engine. Not yet seen in engine: a full character render with the new hand path.

**Item repaint tooling (2026-11-27, no generations).** The user accepted `peasants_stained_shirt_td` and `great_helm_td`, rejected `breastplate_td` (bluer and brighter than the original, a muscle cuirass with shoulder caps: a different item) and approved repainting all worn item art for the race camera, items first, then races. Rule for every repaint: recognisably the same item as the original (materials, colours, trim, design), only seen from the new camera.

- **Specs are files.** Each item is `tools/rigkit/items_td/<item>.json` (shell type and knobs, swatch crop of the original art, prompt words); `gen_item.py` holds no per-item data. Fields: `tools/rigkit/items_td/README.md`. Fourteen specs exist: the two accepted pilots (guides byte-identical to the ones they were painted from) and twelve to paint.
- **Shell types:** `torso` (sleeveless / short / long sleeves, loose or belled sleeves, an optional robe skirt down to the floor), `bucket`, `brim` (kettle hat), `open` (crown helm: dome, spikes, cheek guards, face left open), `hood`, `foot` (one boot or sabaton on the image-left foot, cuff top keyed out).
- **Neutral build.** New torso specs build the shell on a tailor's form of the proxy's proportions: one smooth chest swell instead of two pectoral lobes, no deltoid caps. Extents are unchanged, so the proxy's frames, and with them the fit to every race, are unchanged. This is what made the pilot breastplate a muscle cuirass and gave the pilot shirt a pec fold. The accepted shirt keeps `"build": "proxy"` so its guide stays as painted.
- **Key colour per item.** `"ground": "auto"` picks the key hue (blue, green, magenta) farthest from the swatch's hues, green for a colourless swatch. Steel no longer sits on blue. `"tone_match"` (breastplate: 0.7) pulls a keyed painting's mean colour and contrast toward the swatch of the original at install; run on the rejected breastplate painting it brought the steel back to the original's darkness, so colour drift can be corrected without repainting, design drift cannot.
- **`gen_item sheet <item>`** writes `tools/rigkit/out/items_td/<item>/compare.jpg`: original against `_td` on five packs, whole body and zoomed.
- **Checked by installing each guide as if it were a painting** (packs since deleted): all twelve install, fit and layer on `orc/tilt15_head`, `orc/default`, `human/default`, `halfling_male/default` and `goblin_male/default`.

Known weak spots going into the batch: on legacy packs with visible legs a `_td` boot's cuff lands on the shin or thigh as a ring, because the foot frame there is the whole foot and on the race camera only the front of the foot (fixed by repainting the race, or set `"cuff": 0`); a robe's skirt ends mid-thigh on those packs for the same reason; the kettle hat's brim reaches the shoulders on big-headed races; the hood hides the whole face (section 3.7); long sleeves render but have never been painted; `padded_vest` is specced sleeveless with shoulder caps although the original has short cap sleeves.

**Pilot 7 / item batch (2026-11-27, 100 generations).** Twelve items were painted in parallel, one painter each, at most three sets of four. Sheets, all in `tools/rigkit/out/items_td/`: `batch_sheet.jpg` (before and after, all 14), `batch_sheet_torso.jpg`, `_head.jpg`, `_feet.jpg`, `_feet_zoom.jpg`, and `outfits_after.jpg` (five layered outfits on orc/tilt15_head, human, goblin_male).

Gate columns are ok / WARN / FAIL over all 55 race packs (feet: 110 rows, one per foot).

| Item | Generations | Gate, old | Gate, new | Promoted |
|---|---|---|---|---|
| peasants_stained_shirt | pilot 6 | 18 / 34 / 3 | 51 / 3 / 1 | yes |
| nobles_blouse | 8 | 46 / 8 / 1 | 51 / 3 / 1 | yes |
| padded_vest | 4 | 8 / 42 / 5 | 51 / 3 / 1 | yes |
| leather_armor | 8 | 53 / 1 / 1 | 49 / 4 / 2 | yes |
| chain_shirt | 8 | 50 / 4 / 1 | 49 / 5 / 1 | yes |
| legionnaires_armor | 12 | 34 / 20 / 1 | 39 / 15 / 1 | yes |
| dark_robes | 12 | 6 / 40 / 9 | 40 / 14 / 1 | yes |
| breastplate | 12 | 42 / 12 / 1 | 30 / 21 / 4 | no: `breastplate_td` |
| great_helm | pilot 6 | 55 / 0 / 0 | 55 / 0 / 0 | yes |
| kettle_helm | 8 | 55 / 0 / 0 | 55 / 0 / 0 | yes |
| golden_helm | 4 | 55 / 0 / 0 | 55 / 0 / 0 | yes |
| dark_hood | 12 | 55 / 0 / 0 | 55 / 0 / 0 | yes |
| leather_boot | 8 | 96 / 14 / 0 | 108 / 2 / 0 | no: `leather_boot_td` |
| plate_sabaton | 4 | 3 / 67 / 40 | 108 / 2 / 0 | no: `plate_sabaton_td` |

Whole gate, the 21 standing item ids on 55 packs: 1,273 ok / 260 WARN / 62 FAIL before, 1,388 / 158 / 49 after. With the three waiting packs counted as well: 1,634 / 183 / 53. Parity test: 1,602 checks, 0 failures.

Why three are not promoted:

- **breastplate.** Colour and plain design now match the original (mean RGB 79, 86, 89 against 72, 78, 81; the rejected pilot was 98, 109, 119). But the square-cut shell without shoulder caps is narrow on legacy packs: it covers 47% of `human/default` and fails four packs. It is ok on both tilt packs. It also lacks the original's small shoulder flanges and stepped lower rim. Needs the user's eye, and either a wider guide (`clip_half` about 1.0, `cap_x` about 0.8) with a fresh set, or promotion once the races are repainted.
- **leather_boot, plate_sabaton.** Both are right on `orc/tilt15_head` and on packs with hidden legs. On the 34 legacy packs with visible legs the ankle cuff draws as an empty ring over the thighs or belly when nothing is worn over it, which looks worse than the old art. Promote them (`gen_item promote leather_boot`, `... plate_sabaton`) when batch A removes the leg frames; that also removes 40 of the 49 remaining FAILs.

Open problems:

- **`human/default` loses cover with every torso repaint** (66 to 78%; `leather_armor` now FAILs there at 66%, was WARN at 70%). Its head hangs in front of the chest, so the new collar sits behind the hair and the belly shows. `sahuagin`, `saurian_male` and `goluna_male` WARN on cover as well. Expected to go when those races are repainted.
- **`human_undead_male` fails every torso item** (x3.08 distortion), as before: the pack's torso depth is wrong (section 7).
- **Outline lock varies by item.** `legionnaires_armor` is at IoU 0.85 (the red hem and strap tips run past the guide; on the tilt orc it covers most of the feet) and `dark_robes` at 0.915 (cowl stands above the guide). `nobles_blouse` held the guide in 1 of 8 generations.
- **Design details lost:** chain shirt's dark hem band; the blouse's puffed sleeves and cuff scrollwork; the leather armour's open scoop front (now closed leather with the rim painted on); the robe's thrown-back hood (now a thick cowl ring); the golden helm's tall standing crown (spikes now radiate round the rim).
- **Pale collar arc behind the head** on legacy three-quarter packs for sleeveless armour, because those heads sit forward of the neck hole.
- **Hood:** `dark_hood` is not enclosing, so ears and the lower face show; it sits lower over the face than the old one. Only five packs were looked at.
- **Kettle helm and great helm are oversized on thick-haired packs** (`human/default`: the brim covers the shoulders), an old head-frame problem (section 7).
- **Trunk-over-feet patch is a little small on `human/default`:** two specks of a `_td` boot cuff show on the chest.
- **Words that broke the camera:** a swatch that shows the whole item in its old view, and "long", "puffed", "ruffled", "hangs down". Describe the foreshortened shape instead. A `--note` naming an edge grew that edge.
- `padded_vest` had 18 key-colour specks in the lacing recoloured by hand after install; a re-install from `r1_3.png` brings them back.
- `gen_item sheet` and `compare` need both an original and a `_td` pack, so they only work for the three waiting items now. `pilot_sheet.jpg` and each item's `compare.jpg` are records from before promotion.

**Back items (2026-11-28, 12 + 8 generations).** The user saw the repainted human_female in `red_cape` and said the back of the collar stood above the head: `red_cape` and `adventurer_pack` were still front-view art. At the race camera a back item hangs *behind* the trunk, and depth (y) projects almost fully up-screen while height only at sin 15: a cape's body is a narrow arched band behind the shoulders, its mantle lies on the shoulders, a pack shows its top behind the head and its straps on the chest. `gen_item` shell `back` (kinds `cape`, `pack`; knobs in `items_td/README.md`) renders the shell with the proxy's trunk and arms as occluders and installs two pictures on the same `back` frame: `art.png` (whole item, the trunk-hidden part filled, drawn under the body at z -4 + layer - 1) and `over.png` (the part lying on the body, drawn at the slot's `over_z` 11 + layer - 1: over torso garments and over-garment anatomy, under the head). Cape = layer 1, pack = layer 2, so straps lie over the mantle. Code: `core.item_z/over_z`, `render.item_layers`, `RigCharacter._build_item` (node part `over`), `skeleton.json` back slot `layers` 2 / `over_z` 11; parity test checks plate < mantle < head (mutation: over piece at the slot z gives a z-order FAIL on every pack). Gate `check_back`: `rise` (head radii above the head beyond the item's own `rise`), `low` (hanging part showing beside the trunk below the shoulders), `shown`.

| ok / WARN / FAIL | 17 repainted defaults | 35 legacy-art defaults | 35 other variants |
|---|---|---|---|
| red_cape old -> new | 2/15/0 -> 17/0/0 | 0/25/10 -> 24/8/3 | 2/30/3 -> 32/3/0 |
| adventurer_pack old -> new | 7/10/0 -> 16/1/0 | 12/14/9 -> 25/6/4 | 11/22/2 -> 31/4/0 |

Median on repainted defaults: cape rise 0.18 -> 0.00 head radii, hanging part beside the trunk 81 % -> 6 %. Both promoted (`r3_1`, IoU 0.98; `r2_4`, IoU 0.96). Sheets: `tools/rigkit/out/items_td/<item>/compare.jpg`; numbers `gate_back_before_after.txt`, `gate_back_after.json`. Open: the remaining WARN/FAIL rows are `rise` on legacy-camera packs with small heads (newt, saurian, sahuagin, sobruaro; the pack's box and the cape's back band stand above those heads); the cape is scaled by shoulder span only, so on shallow-chested races (human_female) the mantle's front lobes reach lower down the chest than on the orc, and its ends cover the upper arms like short sleeves; at this camera a cape reads as a mantle plus a band behind the shoulders, little of the drape shows.

**Race batch (2026-11-28, about 245 generations).** Every race was given a spec (`tools/rigkit/races_td/<race>.json`), a guide, up to three sets of four paintings and an independent judge, with one corrective pass. The Gemini credits ran out part-way, so 18 races were never painted and several got fewer sets than planned.

| | Races |
|---|---|
| Promoted to `default` (old painting kept as `legacy`) | 17 |
| Hold: judge still unhappy, `tilt15` pack waits beside the legacy default | 3 |
| Rejected: `tilt15` pack installed but not good enough, legacy stays default | 14 |
| Not painted (no credits) | 18 |

Sheets: `tools/rigkit/out/plan/races_before_after_1..4.jpg` (legacy against repaint, same world scale, all 34 painted races) and `races_crowd_after.jpg` (the 17 promoted races dressed, one world scale). Each race's own record is `tools/rigkit/out/plan/<race>/compare.jpg`. The verdicts are in `tools/rigkit/out/plan/race_batch_status.json`.

Fit gate on the 52 default packs, 21 items, 1,508 rows (ok / WARN / FAIL). "Before" is the legacy defaults with the old boot and sabaton art (`tools/rigkit/out/plan/gate_before_races.txt`, which also lists the waiting packs).

| | Before | After |
|---|---|---|
| All 52 default packs | 1,321 / 138 / 49 | 1,420 / 79 / 9 |
| The 17 promoted races | 442 / 37 / 14 | 469 / 24 / 0 |
| The 35 others (only the boots changed) | 879 / 101 / 35 | 951 / 55 / 9 |
| Every pack incl. `legacy`, `tilt15`, `orc/ashen` (88 before, 87 after) | 2,575 / 271 / 58 | 2,384 / 129 / 10 |

The 9 remaining FAILs on default packs: 8 are `human_undead_male` (torso depth, section 7) and one is `leather_armor` on `human`. Parity test: 2,193 checks, 0 failures.

| Race | Generations | Final | Main open problem |
|---|---|---|---|
| orc | pilots 4-6 | promoted | Trunk area 19 % smaller than a small-head orc (head-size rule) |
| aedelf_female | 12 | promoted | Arms more muscular than the slim legacy; ears shorter and flatter |
| aedelf_male | 12 | promoted | Hair tidier and narrower; labels need `relabel_hair.py` after any reinstall |
| cerebrals_female | 8 | promoted | Shoulders broader; labels need `fix_head_ring.py` after any reinstall |
| dhampir_female | 8 | promoted | Contour partly synthetic (`prep_contour.py`); face fully shown; three-step install |
| draconian_female | 8 | promoted | Pale belly plate much larger than legacy; a few grey pixels in finger webs |
| draconian_male | 8 | promoted | Horns thicker and more upright; three cheek spines against two |
| dwarf_female | 12 | promoted | Head 6.5 % smaller than legacy; hair redder; beard shorter |
| dwarf_male | 8 | promoted | Beard much shorter; hair more orange; grey slivers in finger webs |
| goatmen_female | 4 | promoted | Five human fingers where legacy has three hoofed digits; horns greyer |
| goblin_male | 4 | promoted | Head hides most of the torso; reinstall needs `--no-head-snap` |
| grimalkin_female | 4 | promoted | Shoulders stockier than legacy; head 6.4 % larger |
| grimalkin_male | 8 | promoted | Hair more golden and centre-parted; depth/span 0.324 |
| half_elf_male | 7 | promoted | Pale band across the hair; ears splay outward; heavier build |
| half_orc_male | 8 | promoted | Skin slightly darker; stockier trunk; head 4.6 % larger |
| high_elf_female | 8 | promoted | Stern face; head 5 % larger; reinstall needs `relabel_hair.py` |
| human_female | 4 | promoted | Hair tidier; reinstall needs the `r1fix` guide |
| cerebrals_male | 8 | hold | Glossy, heavy outline, grey skin, human eyes; no corrective paint (credits) |
| dhampir_male | 12 | hold | Flared ears, bowl-cap hair, cold grey skin; corrective set not painted (credits) |
| half_elf_female | 4 | hold | Glossy wig-like hair in the wrong colour; new guide never painted (credits) |
| elf | 12 | rejected | Over-muscled; hair mass smaller and darker; face now shown |
| gnome_female | 8 | rejected | Reads male: flat pectorals and a stern face; cap shape drifted |
| gnome_male | 8 | rejected | Glossy cap, pink bulb nose; head 6.9 % larger |
| goatmen_male | 12 | rejected | Horn shape wrong; great helm breaks (horns lie over the shoulders) |
| goblin_female | 4 | rejected | Glossy scalp; nose and warts lost; `legionnaires_armor` FAIL |
| goluna_female | 12 | rejected | Feather crest and feathered arms lost; glossy; keying bite at the armpit |
| goluna_male | 12 | rejected | Feather coat lost on arms and chest; wings redesigned |
| half_orc_female | 8 | rejected | Reads male; glossy; one ear labelled trunk |
| halfling_female | 4 | rejected | Reads male; bowl cut where legacy has a parted fringe |
| halfling_male | 4 | rejected | Full face where the fringe hid it; red contour (credits ran out after one set) |
| human | 5 | rejected | Orange lozenges read as eye slits; hair straight where legacy is curled |
| human_undead_female | 2 | rejected | Doll face, decay lost; keying ate the fingers (2 images only) |
| human_undead_male | 5 | rejected | Frontal skull face; bald where legacy has hair |
| kobold_female | 2 | rejected | Too light and yellow; ear-like fins; cel finish (2 images only) |
| 18 others | 0 | not painted | kobold_male, mephistkin (both), naga (both), newt (both), orc_female, quadrelf (both), sahuagin (both), saurian (both), sobruaro (both), vampire (both): guide and spec tuned, every call returned HTTP 402 |

What else changed with the batch:

- **`leather_boot` and `plate_sabaton` promoted.** On the 17 repainted races they sit right: the cuff tucks under the trunk. On the 23 legacy packs with visible legs the ankle cuff still draws as an empty ring on the thighs or belly when nothing is worn over it. The gate does not see this. It goes as those races are repainted; until then the old art is at `tools/rigkit/out/items_td/<item>/original.png`.
- **`orc/tilt15_head` is `orc/default`**, the old orc is `orc/legacy`, the small-head `orc/tilt15` is deleted, and `orc/ashen` was made again from the new default (`python -m tools.rigkit.reskin orc ashen`).
- **Variant inheritance no longer leaks frames** (section 3.2); the parity test has a VARIANTS section for it.

Open problems from the batch:

- **Hand fix-ups outside the tools** (fixed 2026-11-28, see below). Six promoted packs carry label or contour fixes made by per-race scripts in `tools/rigkit/out/plan/<race>/` (see the table). Re-running `install_plan` alone on those paintings undoes them. `build_race` is safe: it only reads the installed `labels.png`.
- **Shared-code defects the painters worked around** (fixed 2026-11-28, see below): `install_plan.snap_head` leaves a ring of trunk label round a head that stands clear of the trunk (bald heads, hats, horns), which stretches the torso frame; it does not re-cut hair against face or bare shoulder when the painting differs from the guide; `install_plan.key` eats a contour of about 3 px or less on pale skin and leaves grey wedges between fingers; `fix_shoulders` misplaces the cut under a thick horn; `gen_plan gen` crashes in `contact_sheet` when every call fails.
- **The shared prompt asked for "highlights per muscle and one on the scalp"** (changed 2026-11-28), which is the gloss and over-muscling the judges rejected most often. Female and slim builds came out muscular in most sets.
- **Head size is within about 7 % of legacy, not exact** (skull frame x world scale, over 5 %: dwarf_female -6.7 %, grimalkin_female +6.4 %, aedelf_female +6.0 %, draconian_female +5.5 %; high_elf_female, aedelf_male, half_orc_male and grimalkin_male are 4.5 to 5.0 % off). Fingertip span is exact on all 17.
- **Face larger than a strip** on most haired races; accepted where it matched the approved orc.
- **Finger count is fixed at five** in the guide (goatmen, sobruaro, saurian and newt have three or four in legacy).
- Nothing was looked at in the running game: headless Godot does not render.

**Race tooling fixes before the second pass (2026-11-28, no generations).** The shared defects above are fixed in shared code, and the six fix-up scripts are folded into `install_plan` options recorded in each spec (`"install"` in `races_td/<race>.json`). `python -m tools.rigkit.install_plan --race <race>` alone now rebuilds each promoted pack; all 17 were re-installed that way and compared with the committed packs on magenta (hands, hair edges, head labels).

| Defect | Fix |
|---|---|
| Thin contours eaten on pale skin, dashed outlines, ragged hair edge | `key` keeps a drawn line that touches the figure (darker than its 2.5 px surroundings) and mattes each rim pixel against the paint it is a mix with (the line where there is one) |
| Grey wedges and slivers in finger webs | Ground swallowed by the closing and connected to the outside is cut again; small ground-toned patches at a web's open end are ground (`web_px` in the pack's `install.key`) |
| Grey claws and nails eaten as ground (dhampir_female) | At the hands a patch tinted by the paint (chroma 6-10 against the ground's 0-3) that sticks out of the figure is paint |
| Trunk-label ring round bald heads, hats, horns, hair; torso frame up to the top of the head (dhampir_female, draconian_female) | `snap_head` keeps the head's own rim, and `ring_to_head` gives any thin trunk label round the top of the head to the head |
| Shoulder seen through a horn's curl taken by the head; one-sided leak down the chest | Horn windows stay trunk; option `snap_symmetric` |
| Shoulder cut under a thick horn: arm without trunk (goatmen_male) | That side keeps the guide's cut (automatic); new guides also record `arm_inner_x` |
| Hair label not re-cut against face or shoulders | Option `"hair": "paint"` (graph cut on the painted hair, brows stay face) |
| Grey contour too faint (dhampir_female) | Option `"contour": "darken"` (was `prep_contour.py`) |
| `gen` crashed when every call failed | 402 / 429 / 5xx retried after 5, 20 and 60 s; then `[stop] ... no image credits` and exit code 3 |

Head frames grew 0 to 3 % with the re-install (the head's contour is now head label); grimalkin_female is now +7.6 % against legacy, draconian_female +6.6 %, high_elf_female +6.4 %.

Prompt and guide: the swatch sentence no longer asks for highlights per muscle and on the scalp and asks for a two-pixel contour; a `build` knob (slim / average / heavy, `gen_plan ears` drafts it from the legacy forearm width) shrinks the guide's deltoid caps and pectorals; `cap.strands` draws the hair's flow and a broken rim on hair caps (crown placed on the skull cap; a parting runs from the crown south to the front hairline), and haired races get a strand sentence; `gen_plan ears` compares ear reach with the legacy painting. Specs without `build` or `cap.strands` render the same guide as before (all 17 promoted guides checked pixel for pixel). Each of the 35 unfinished races has `tools/rigkit/out/plan/<race>/second_pass.md`; the sheet is `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Second race pass (2026-11-29, 205 generations).** The 35 unfinished races were painted again with the fixed tooling, one painter and one judge each, with one corrective pass. The credits ran out once more near the end (half_elf_female, gnome_male, naga_male, naga_female, orc_female were cut short). 27 passed and were promoted (`promote_race`; the old default is `legacy`), 8 are held: their repaint waits as `tilt15` and the legacy painting stays the default. Nothing failed outright. Verdicts: `tools/rigkit/out/plan/race_pass2_status.json` (and the merged `race_batch_status.json`).

Sheets: `tools/rigkit/out/plan/pass2_before_after_1..4.jpg` (legacy against repaint, bare, same world scale, all 35, labelled pass or hold), `cast_after.jpg` (all 44 repainted defaults dressed, cape, pack and held weapons included, one world scale, nothing clipped), `boot_cuff_after_pass2.jpg` (every default bare, in `leather_boot` and in `plate_sabaton`).

| Race | Gens | Final | Main open problem |
|---|---|---|---|
| cerebrals_male | 4 | promoted | Cranium rounder than the legacy egg dome |
| dhampir_male | 4 | promoted | Hair label spills onto forehead, chin rim and ears |
| goatmen_male | 8 | promoted | Face larger than a strip; install needs `head_snap: false` (in spec) |
| goblin_female | 4 | promoted | Closed scowl where legacy grins; lip/trunk label edge ragged |
| goluna_female | 4 | promoted | Glaring eyes; a few uncontoured feather tips |
| gnome_female | 12 | promoted | Small nipples the legacy lacks; head +5.2 % |
| half_elf_female | 4 | promoted | Sideways wave bands on the crown; grey specks in finger notches |
| halfling_female | 8 | promoted | Grey specks at finger edges and the ponytail root |
| halfling_male | 4 | promoted | Rounder, bushier hair; rosy nose |
| human | 8 | promoted | Shoulders about 10 % narrower; one ear shows |
| human_undead_female | 8 | promoted | Face larger than a strip; labels from a race-specific guide script (`p2bfix_make.py`) |
| human_undead_male | 8 | promoted | Mouth and cheeks labelled hair; less skull-like than legacy |
| kobold_female | 0 | promoted | Clean fingers need `out/plan/kobold_female/polish_pack.py` after any reinstall |
| kobold_male | 0 | promoted | Labels depend on the hand-edited `p2a_fix` guide; horns straighter and matte |
| mephistkin_female | 0 | promoted | Installed from a cleaned copy (`p2c_2_clean.png`); chest hair strands labelled trunk. **Repainted 2026-12-07** from `hair3_4_eyes.png` (hair3_4 with dark eye slits): the side mane wings are gone, the hair is one mass on the head; new `labels_fix.png` (1078 px of shoulder locks to hair); torso re-pinned (`ly_neg` 55.35), skull 0.60; head frame 17.75 world px (+7.8 % on legacy); no loose hair (`low_hair`) any more |
| mephistkin_male | 8 | promoted | Ears labelled trunk (a shirt hides them) |
| newt_female | 8 | promoted | Pale throat band the legacy lacks; thinner tail |
| newt_male | 8 | promoted | Four fingers plus a thumb (legacy: four webbed digits) |
| quadrelf_female | 4 | promoted | Face shows far more than the legacy's |
| quadrelf_male | 4 | promoted | Hair spikier than the legacy's smooth helmet |
| sahuagin_female | 8 | promoted | Back fin a straight spike |
| sahuagin_male | 8 | promoted | Shorter snout; head fins poke through hood and great helm |
| saurian_female | 8 | promoted | Eyes dark slits; crest shorter |
| saurian_male | 4 | promoted | Darker green; `red_cape` still WARN (rise 0.44) |
| sobruaro_female | 4 | promoted | Face larger and grimmer than legacy; fewer spines |
| sobruaro_male | 8 | promoted | Fewer spines; thinner hands |
| vampire_male | 4 | promoted | Ragged fingertip contours; ear tips show beside the hood |
| elf | 12 | hold | Hair a regular pinwheel of locks, not the legacy's shaggy mop |
| gnome_male | 4 | hold | Head +7.8 %, helms swallow the torso; ears removed by hand edit |
| goluna_male | 12 | hold | Back plumage 1.5-2x the legacy; huge mitten hands |
| half_orc_female | 8 | hold | Mop hides the face; reads meek and not female |
| naga_female | 4 | hold | Bust reads as a plastron; credits ran out |
| naga_male | 1 | hold | Wide pale belly crescent; tail coil lost; credits ran out |
| orc_female | 0 | hold | No bust, narrow dark hair; no credits for the repaint |
| vampire_female | 12 | hold | Reads male; face too big; label/head-size mismatch (hair=guide) |

Fit gate, 105 packs, 21 items, 3,045 rows (ok / WARN / FAIL); `gate_before_pass2.txt` and `gate_after_pass2.txt` in `tools/rigkit/out/plan/` (`.json` beside them).

| | Before promotion | After |
|---|---|---|
| All 52 default packs | 1,365 / 127 / 16 | 1,424 / 83 / 1 |
| The 27 promoted races | 687 / 81 / 15 | 746 / 37 / 0 |
| Every pack (same 105 packs) | 2,829 / 200 / 16 | 2,829 / 200 / 16 |

The 15 FAILs left on promoted races moved with their paintings to `legacy` (8 `human_undead_male` torso distortion, `human` in `leather_armor`, back items over the small legacy heads of newt_male, sahuagin_male, saurian_male, sobruaro_male). The one FAIL on a default is `adventurer_pack` on the held goluna_male. The default WARNs are now mostly held weapons (dagger 29, spear 24, longsword 9: pommel inside a big fist, spear shaft as wide as a small fist; section 3.6). Parity test: 2,660 checks, 0 failures. One headless `--import`: every PNG under `Rigs/` has a current `.import`, no orphans, only the two known addon errors.

Open after the second pass:

- **The boot cuff ring** remains only on the 6 legged held defaults (goluna_male, half_orc_female, naga both, orc_female, vampire_female). It goes when they are repainted.
- **Per-race fix-ups outside `install_plan` came back** on four promoted packs: `kobold_female` (`polish_pack.py`), `kobold_male` (hand-edited guide), `human_undead_female` (`p2bfix_make.py` guide), `mephistkin_female` (cleaned painting). `build_race` is safe; re-running `install_plan --race` alone on kobold_female brings the finger specks back.
- **Head size over 5 % from legacy** (skull frame x world scale, re-measured 2026-11-29 on every default against its `legacy`): grimalkin_female +7.6 %, draconian_female +6.6 %, high_elf_female +6.4 %, grimalkin_male +5.7 %, aedelf_female +5.4 %, human_female +5.4 %, gnome_female +5.2 %; held gnome_male `tilt15` +7.7 %. All others within 5 %; fingertip span is exact on all 52.
- **Hair labels** are loose on several packs (dhampir_male, human_undead_male, mephistkin_female/male, vampire_female held). `--hair paint` refuses where hair and skin are close in tone; a hue-independent re-cut is the shared fix.
- **Guide limits seen again:** five fingers only (newt_male, goatmen); the thumb hides under a wide palm (goluna_male worked round it); `plan_features.expand` cannot name rods on a forearm; the `strand_field` crown rays read as sideways bands on wide heads.
- `gen_plan compare`'s outfit list has no `red_cape` row, so most judges could not see the cape on their race. The cast sheet shows it on 8 repainted races; on all 8 the collar sits behind the head, not above it.
- Nothing was looked at in the running game.

**Third race pass (2026-11-29, 0 generations).** The 8 held races got reworked specs and guides (each race's `second_pass.md` lists the changes and the exact `gen_plan gen ... --tag` command to run), but every Gemini call returned HTTP 402 (prepaid credits depleted). No OpenAI fallback, by ruling. Nothing was painted or promoted then; the painted run that followed is "Third race pass, painted" below.

| Race | Gens | Final | Waiting on |
|---|---|---|---|
| elf | 0 | hold | p3a: hair re-guided as locks combed forward (no crown rosette) |
| gnome_male | 0 | hold | p4a (via `gen_flat_cap.py`): head_scale 1.59, thin temple wisps instead of curly tufts (tilt15 head is +7.7 %) |
| goluna_male | 0 | hold | p3a: pointed arm-feather rods, slim wrists, folded narrow wings |
| half_orc_female | 0 | hold | p3a: bare brow band, locks combed back, broad ears |
| naga_female | 0 | hold | p3a: two round bust forms, scaled torso |
| naga_male | 0 | hold | p3b: lavender belly plates; guide cannot build a V taper (rib cage = shoulder width) |
| orc_female | 0 | hold | p3c: bust below the chin, wider light mane, ears in front of the mane |
| vampire_female | 0 | hold | p3a: round bust, sloping shoulders, matte wavy hair |

Integration was run anyway: `build_race` (all packs) changed nothing under `Rigs/`; the fit gate before and after is byte-identical to `gate_after_pass2` (2,829 / 200 / 16 over 105 packs; `gate_before_pass3.txt`, `gate_after_pass3.txt`); parity 2,660 checks, 0 failures; one headless `--import` (526 PNGs under `Rigs/`, all `.import` current by source md5, no orphans, only the two known addon errors). Sheets: `pass3_before_after.jpg` and `cast_after.jpg` (both since remade by the painted pass), `boot_cuff_held_pass3.jpg` (the 8 held defaults bare, in `leather_boot`, in `plate_sabaton`): the cuff ring still floats on the same 6 legged defaults; elf and gnome_male tuck it under the trunk.

**Third race pass, painted (2026-11-29, 43 generations).** With the credits reloaded, the 8 re-guided races were painted (one painter and one judge each; naga_male got 0 generations because the credits ran out once more before its set). 3 passed and were promoted (`promote_race`; old default kept as `legacy`), 5 stay held with their repaint as `tilt15`. Verdicts: `race_pass3_status.json` (merged into `race_batch_status.json`: 47 pass, 5 hold).

| Race | Gens | Final | Main open problem |
|---|---|---|---|
| elf | 8 | promoted | Hair warmer honey blond and straighter (side part, fine strands) than the legacy's pale tousled waves; fringe hides more of the brow; faint pec line and navel. Head -3.7 % |
| gnome_male | 12 | promoted | Small ears beside the cap labelled trunk; leaner forearms; sparser temple fringe; skin tone from a post edit (`p4c_2e`, source `p4c_2`). Head -0.6 %. The cap tip pokes above `kettle_helm`, `dark_hood` and `golden_helm` |
| naga_female | 4 | promoted | Scalp of small overlapping scales (legacy: a few large plates), rounder dome and larger eyes; smooth, nearly scaleless hands. Head +0.4 % |
| goluna_male | 4 | hold | Plump dove-ball torso and slender arms where legacy is a burly bird-man; big round chick-like eyes; bare human-like hands with black nails |
| half_orc_female | 7 | hold | Huge pendant bust covering the feet, nipples on the lower rim; no belly or thighs; boots squashed to x0.54-0.57; full frontal face |
| naga_male | 0 | hold | Unpainted (HTTP 402); next: `gen --race naga_male --n 4 --tag p5b`. Installed `tilt15` still has the belly crescent |
| orc_female | 4 | hold | Bust reads as two low lobes above the feet (shirts end above them); male orc trapezius; cauliflower hair dome; ears point sideways |
| vampire_female | 4 | hold | Hair a symmetric fan of spiky petals (legacy: tousled wavy mane); near-frontal face. Now reads female; head +0.1 % |

Fingertip span is exact on the 3 promoted races (elf 96.6, gnome_male 85.2, naga_female 155.6 world px).

Integration: `build_race` (all packs) is clean and idempotent; fit gate over 105 packs, 21 items, 3,045 rows (ok / WARN / FAIL), before promotion `gate_before_pass3b.txt`, after `gate_after_pass3b.txt` (`.json` beside them):

| | Before promotion | After |
|---|---|---|
| All 52 default packs | 1,441 / 66 / 1 | 1,445 / 62 / 1 |
| The 3 promoted races | 81 / 6 / 0 | 85 / 2 / 0 |
| Every pack | 2,850 / 179 / 16 | 2,850 / 179 / 16 |

(Against `gate_after_pass3`, 2,829 / 200 / 16, the drop in WARNs is the new spear and the weapon scale, section 3.6: spear 0 WARN on every pack.) The one default FAIL is still `adventurer_pack` on held goluna_male. The 2 WARNs left on the promoted races are the dagger pommel inside the fist (gnome_male, naga_female). Parity: 3,045 checks, 0 failures. Gameplay guards headless: `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check` PASS; `melee_reach_check` unchanged (spear ai_range 119.3). One headless `--import`: 527 PNGs (every one under `Rigs/` plus `Items/spear.png`) have a `.import` current by source md5, no orphans, only the known `hex_world_editor` addon errors.

Sheets: `pass3_before_after.jpg` (the 8, legacy against repaint, labelled pass or hold), `cast_after.jpg` regenerated (all 47 repainted defaults dressed, race-scaled weapons with the new spear, nothing clipped), `boot_cuff_after_pass3b.jpg` (every default bare, in `leather_boot`, in `plate_sabaton`, feet region): the cuff ring floats only on the 5 legged held defaults (goluna_male, half_orc_female, naga_male, orc_female, vampire_female).

**Fourth race pass (2026-12-05, 49 generations).** With fresh Gemini credits (`gemini-3-pro-image`; no OpenAI call), the 5 held races were painted again, one painter and one judge each. All 5 are promoted (`promote_race`; old default kept as `legacy`), so every race is now on the standard. Verdicts: `race_pass4_status.json` (merged into `race_batch_status.json`: 52 pass). The verdicts for goluna_male, half_orc_female and naga_male are the judges'. **The judge rows for orc_female and vampire_female did not reach the integration step** (its input was cut short), so those two were promoted on the integrator's own look at `compare.jpg`, the before/after sheet and the painter notes (for orc_female the notes record that the judge kept the painting and asked for three local retouches, which were made). If either should have stayed held, the old painting is `<race>/legacy`.

| Race | Gens | Final | Picked | Head vs legacy | What fixed the hold | Still open |
|---|---|---|---|---|---|---|
| goluna_male | 8 | promoted | `r5_1` | +3.9 % | Guide lost the `chest_mass` blob (two pecs, narrower belly), thicker arm segments, heavy brow over small eyes, feathers to the knuckles | Eyes larger and angrier than legacy (solid black under a scowl); wings darker slate-teal; fingers a cooler pale blue-grey; round head with a small crest tuft; a keyed notch about 20 x 6 source px on the image-left forearm (about 1.4 px in game) |
| half_orc_female | 12 + 1 | promoted | `p6d_2` | +1.3 % | Moderate high bust instead of the pendant rod, belly band, `toe_y_tilt` 0.245 so the feet show, wider belly; boots no longer squashed | Ear rims pale cream and labelled hair (a hair tint would tint them); tighter curlier mop than the legacy mane; a wedge of foot label on each lower belly side; a sliver of flank beside `dark_robes` |
| naga_male | 4 + 4 | promoted | `p5c_3` | -2.0 % | The ribbed chest crescent survived six guide rounds, so the chest band alone was repainted by Gemini image edit (`out/plan/naga_male/chest_edit.py`) and pasted back inside the guide's trunk label | About 34 un-keyed grey px in the tail-coil hole; near-white foot claws; turtle-shell scalp plates; a future repaint needs the same two steps |
| orc_female | 8 | promoted | `p6c_1` (= `p6b_1` retouched) | +0.7 % | Wide shaggy mane, ears up and out, soft chest and belly, plain skin; retouch (`p6c_retouch.py`, 0 generations): nose tip to cheek green, pale toenails to skin, hair-tip flecks keyed | Full chest rather than a clear bust; large deltoids; mane smoother and duller than legacy with a hard centre parting |
| vampire_female | 12 | promoted | `p6c_1` | -0.6 % | The mirrored fan of pointed hair rods is gone: smooth cap with two rings of soft lumps, brow overhang so the face is a short strip | Straight-cut fringe with a small centre point (legacy: long V fringe); pale eyes under dark lids; hair wisps beside `dark_hood`; needs `--contour darken` and `relabel_hair_flicks.py` after any re-install |

Generations: 48 paintings plus 1 billed diagnostic (half_orc_female). Four more half_orc_female calls were refused by Gemini (`PROHIBITED_CONTENT`): the guide had nipple blobs. **A guide must not carry nipple blobs**; without them every call passed. The golden helm's 4 generations are counted in section 3.7.

Fingertip span is exact on all 5 (goluna_male 67.7, half_orc_female 122.8, naga_male 59.3, orc_female 150.0, vampire_female 111.2 world px).

Integration:

- An orphan `shod.png` (+ `.import`) left in four `tilt15` folders by an earlier build of the boots work was removed before promotion; no code or `race.json` names it.
- `build_race` (all 105 packs) is clean and the second run changes nothing under `Rigs/`.
- Fit gate over 105 packs, 21 items, 3,045 rows (ok / WARN / FAIL), before promotion `gate_before_pass4.txt`, after `gate_after_pass4.txt` (`.json` beside them). Row for row the two runs differ only by the rename (`tilt15` -> `default`, `default` -> `legacy`).

| | Before promotion | After |
|---|---|---|
| All 52 default packs | 1,444 / 63 / 1 | 1,450 / 58 / 0 |
| The 5 promoted races (default pack) | 134 / 10 / 1 | 140 / 5 / 0 |
| Every pack | 2,849 / 178 / 18 | 2,849 / 178 / 18 |

- **No default pack has a FAIL row.** All 18 FAILs are on `legacy` packs. The 5 WARNs left on the promoted races: dagger pommel inside the fist (half_orc_female, orc_female), longsword hilt inside the fist (orc_female; the big-fist case the user accepted), `adventurer_pack` 1.06 head radii above the head and 74 % of the longsword handle inside the small hand (naga_male).
- Boots (section 3.7): `toe_peek` is 0.00 on every default pack for both `leather_boot` and `plate_sabaton`, the 5 new ones included.
- Golden helm (section 3.7): `eye_off` is ok on every default pack except saurian_female (WARN, -0.43).
- Parity: `export_parity` refreshed the fixture; `rig2_parity_test` 3,182 checks, 0 failures, worst vertex error 0.0008 px. Showcase smoke (`tests/rig2_showcase.tscn -- --smoke`): 52 races, 3 variant names, 2,088 characters built, 0 failed, 0 item refusals.
- Gameplay guards headless: `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check` PASS; `melee_reach_check` unchanged (spear ai_range 119.3).
- One headless `--import`: 527 PNGs (every one under `Rigs/` plus `Items/spear.png`) have a `.import` whose path matches and whose source md5 is current, no orphan `.import`, no new PNG in the project root, only the known `hex_world_editor` addon errors.

Sheets: `pass4_before_after.jpg` (the 5, legacy against repaint at one world scale), `cast_after.jpg` regenerated (all 52 defaults dressed; boots on most, `golden_helm` on dwarf_male, grimalkin_female, human_female, newt_male, sobruaro_male; nothing clipped). Both were looked at: the five read as the same characters, the dwarf's eye slots sit above the beard, and no toes show past a boot.

Open after the fourth pass:

- **In-game look.** Nothing has been seen in a window. The game still draws the old rig; the standalone showcase (`docs/rig2_in_game_testing.md`) is the first thing to open.
- **Weapon hit area against the drawn weapon** (the hitbox flag): resolved by Option A, 2026-12-07 (section 3.6; `docs/rig2_in_game_testing.md` 0.2). Items.json and reach numbers unchanged.
- **Head size over 5 % from legacy on 7 earlier races** (unchanged, re-measured 2026-12-05): grimalkin_female +7.6 %, draconian_female +6.6 %, high_elf_female +6.4 %, grimalkin_male +5.7 %, aedelf_female +5.4 %, human_female +5.4 %, gnome_female +5.2 %. The other 45 are within 5 %; fingertip span is exact on all 52.
- orc_female and vampire_female were promoted without their judge rows (above).
- Per-race art notes in the table above; none blocks play.
- saurian_female's eyes show just in front of the golden helm (WARN). The helm is still a large object on small-bodied races.
- Back items stand a little above the head on half_orc_male, naga_male (`adventurer_pack`) and saurian_male (`red_cape`), all WARN.
- Per-race steps outside `install_plan`: naga_male (`chest_edit.py`), orc_female (`p6c_retouch.py`), vampire_female (`relabel_hair_flicks.py`), besides the four listed under the second pass.
- `breastplate` is still being redone; `steel_greaves` and the two pants have no rig2 pack (`venonan_vestament` got one in item batch 1, 2026-12-07).
- The per-pack contact sheets `out/outfits_*.jpg` and `frames_*.jpg` are from 2026-11-29 and still list the five as `tilt15`; they were not re-rendered (about 20 minutes).

**Add a new race** (or repaint one):

```bash
# 1. write tools/rigkit/races_td/<race>.json (fields: races_td/README.md)
python -m tools.rigkit.gen_plan guide --race <race>            # look at guide_t15_tint.png
python -m tools.rigkit.gen_plan headsize --race <race>         # repaint only: nudge head_scale until the ratio is 1.00
python -m tools.rigkit.gen_plan gen --race <race> --n 4 --tag r1
python -m tools.rigkit.install_plan tools/rigkit/out/plan/<race>/r1_2.png --race <race> --variant tilt15
python -m tools.rigkit.check --races <race>/tilt15
python -m tools.rigkit.gen_plan compare --race <race>          # legacy against the repaint
python -m tools.rigkit.promote_race <race>                     # tilt15 -> default, old default -> legacy
python -m tools.rigkit.export_parity
godot --headless --path . --import
```

A brand-new race has nothing to match, so install it straight as the default with a size: `install_plan <painting> --race <race> --variant default --world-scale 0.12`.

**Add a variant of an existing race:**

```bash
# re-skin (same outline): paint Rigs/races/<race>/<variant>/body.png on the default's canvas and write
#   race.json = {"inherits": "default", "variant": "<variant>", "art": "body.png"}
# or let the tool recolour the default:
python -m tools.rigkit.reskin <race> <variant> --tint 0.975,0.985,0.86
# new build (different outline): paint it from its own spec and install it beside the default
python -m tools.rigkit.install_plan <painting.png> --race <race> --variant <variant> --match <race>/default
# either kind, after any edit to its body.png or labels.png:
python -m tools.rigkit.build_race <race>/<variant>
python -m tools.rigkit.check --races <race>/<variant>
python -m tools.rigkit.export_parity
godot --headless --path . --import
```


## 5. Migration plan

The game keeps running at every step. The old rig stays the default until phase 4.

| Phase | What | State |
|---|---|---|
| 0 | Survey, design, format | Done |
| 1 | Skeleton, race packs, item packs, fit, previewer, gate, bind-pose runtime, parity test | Done (this branch) |
| 2 | Posing and animation on `RigCharacter`: pose maths, clips, arms and soft garments mesh-skinned (a `Skeleton2D` with seven flat bones set from code), animator, arm IK, foreshortening | Done for idle, walk, `swing_right`, `swing_left`, `thrust`, the two-handed clips, `bow_draw`, the hit flinch (`hit_react`, additive) and `death` / `death_mirror` (the rig2 body is the corpse picture with the flag on; purely visual), and the spell casts `cast` / `cast_left` / `cast_self` (round 3, 2026-12-08: phase-locked to the game's cast states with the windup retimed to the ability's cast time, the free hand picked per cast, an instant-spell flick; purely visual) (`docs/design/rig2_animation.md`, `rig2_skinning.md`). `thrust_left` is not built |
| 2.5 | Opt-in switch: `-- --rig2` or `rig2/enabled` in `override.cfg`. `Rig2Bridge` draws the new rig as a sibling of the old one; the weapon holders (hit areas, tips, projectile origins) ride the new rig's hands (Option A, 2026-12-07); the old rig is hidden and stopped while the new rig places both holders | Done (`docs/rig2_in_game_testing.md` section 0) |
| 3 | Real switch: wearables read the new rig alone, the old rig is no longer built; port `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check`, `RigProbe` | Not started (the hitbox decision is made and the holders already follow the new rig with the flag on) |
| 4 | Port the remaining items (19 part pieces, Skaarsgaardian gear), flip the default, soak | Not started |
| 5 | Delete `RigCharacters/` (374 MB), `skeletal_body_rig.gd`, `body_part_sprites.gd` for rigged races, `scripts/extract_body_parts.py`, the alias tables, and collapse the slot tables into `skeleton.json` | Not started |

**Phase 3 checklist.**

- [x] **Weapon hitbox placement** (was FLAGGED FOR PHASE 3): Option A, done 2026-12-07 (section 3.6). The holder and its hit area ride the new rig's hand at `grip_position` (hold point + `hold_offset`), no outward push; drawn tip = hit-area tip within 0.000 px (`rig2_hit_area_test`). Guard tests green flag off and on: `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check`, `melee_reach_check`, `rig2_ab_fight_test`, `rig2_ab_cull_test`, `rig2_flag_off_test`.
- [x] Flag: `rig2/enabled` in `override.cfg` or `-- --rig2` (no `project.godot` edit).
- [x] A source for the gameplay weapon that does not need the old rig: the new rig's grip anchors (`Rig2Bridge.place_holders`, 2026-12-07). A hand with no hold, and the old rig while it is the picture (an item with no pack), still use the old grips.
- [ ] Route wearables and holders to the new rig alone; stop building the old rig.
- [x] The `WeaponShape` holder's scale: stays `body_size_mod` from `_update_holder_scale`, which is what `held_frame().scale` returns (asserted by `rig2_hit_area_test` and the fight test's wiring).
- [ ] Port `spawn_clothing_check`, `wearable_strip_check`, `orc_rig_check`, `RigProbe`.
- [x] Orc weapon overshoot: option 3, hand reach per race (`rig2_in_game_testing.md` 0.6; 2026-12-07).

Bones are driven from code (clip data sampled directly, one `Transform2D` per frame), not through `AnimationPlayer` tracks, so the Godot mixer bug with nested `Bone2D` tracks that the old rig repairs every frame in `_fix_bone_tracks` cannot occur.

**What is not done.**

- **Two hands and the bow (round 1, 2026-12-07, not yet approved by the user).** A two-handed pack (`hold.grip2`) with the off hand free is held in both hands: `guard_2h` stance, `swing_2h` / `thrust_2h` attacks, the off hand solved onto grip2 every frame with a reach share from the main hand. Archers play `bow_draw` phase-locked to ranged_arrow, the string drawn from the nocks to the fingers (`docs/design/rig2_animation.md` 4.3, 5, 8). Remaining gaps:
  - the dwarf_male and halfling off arm goes behind the shoulder line on some two-handed poses (fists partly under the head and beard);
  - the dwarf_male glaive follow-through misses grip2 by 0.9 world px, half_elf_female's by 1.4;
  - shortened reach: 38 of 260 race/pack rows miss grip2 by more than 1 world px (long hafts on aedelf_*, cerebrals_female, grimalkin_*, high_elf_female, human_female, human_undead_male, naga_male, goluna_male);
  - no left-handed bow and no mirrored two-handed clips;
  - two-handed holders move (stance, reach share), so a two-handed fighter's weapon channel differs from the old rig's; the arrow leaves from the bow's limb tip, about 15 world px beside the grip;
  - a swing_2h or a bow draw solves the second hand every frame: about 48 / 53 us per character (bench INFO line), against about 24 for a one-handed swing;
  - the bow's limbs never flex (the string stretches instead, 1.85 x straight per half at full draw, capped by the pack's `max_draw_ratio` 1.9); naga_male and goluna_male, whose arms are short against the bow, anchor at the head (the anchor clamp) instead of drawing in full;
  - the `guard_2h` hilt sits just under the chin (cramped at game size on dwarf_male and half_elf_female), and polearms are held with both fists at the butt of the haft; both left for a later pass.
- **45 item packs exist** (item batch 1, 2026-12-07, added 24: the four worn items that caused every opening-scene fallback, `full_face_helmet`, `fancy_metal_helmet`, `purple_hood`, `venonan_vestament`; 18 main-hand weapons; the first two off-hand packs, `buckler` and `iron_shield`). In the opening scene all 10 characters are now on the new rig (3 of 3 headless `rig2_capture -- --game --dry` runs). Still without a pack: `steel_greaves`, `leather_pants`, `armored_leggings`, `shadow_cloak`, `leather_backpack` (worn, so any of them would still send its wearer back to the old rig; nothing in the game spawns them today), and 13 lower-use weapons (battle_axe, shortsword, halberd, light_crossbow, longbow, flaming_sword, match_striker, heartbreaker, chrome_smoker, frost_axe, warhammer, holy_mace, ghost_buster_sword). A held weapon without a pack never causes a fallback. **Batch-1 redo (2026-12-07):** `great_club`, `handaxe`, `hammer` and `prod_of_justice` hafts slimmed to fit the fist; `iron_shield` baked ground shadow trimmed (same scale and grip), then replaced the same day by a top-down repaint the user picked from eight candidates: **r3_6, edge-on** (kite shield worn on the enarmes, face outward, bottom swung out; art long axis along the forearm, 264x512, grip frame pinned at the rim band middle (14, 256), lx 16 = 32 world px, hold angle 30; previous art filed as `tools/rigkit/out/items_td/iron_shield_topdown/previous_art.png`; sheet `r3_candidates.jpg`; fit gate 105/105 ok; Items.json `grip_position` 0.7 no longer describes the art, the flag-off WeaponShape path is unchanged); `shortbow` first mirrored so the string lies past the fist, then (second redo, same day) put back in its original orientation with the middle of the string split into a separate `under` layer (`Rigs/items/shortbow/under.png`, item.json `under` block with its own mesh) drawn at `core.under_z` / `RigFit.under_z` (z 9: over the body and torso garments, under the forearm), so the forearm lies over the string; only an item with an `under` block takes that path, and `check.py` leaves the under piece out of the grip measures. Sheet `tools/rigkit/out/items_td/shortbow/fix_sheet.jpg` (HEAD~1 / HEAD / new; human, elf, gnome_female; idle, swing hit, thrust hit); `pistol` repainted as a thicker top-down flintlock (Gemini); `fancy_metal_helmet` repainted with a thin eye slit and its eye line recorded as none (`face.eye: null`, no face slide). Contact sheet `tools/rigkit/out/items_td/batch1_redo_sheet.jpg` (5 races, idle and swing hit, before and after). `ingest.LEGACY` now has entries for `great_club`, `hammer`, `handaxe` and `pistol` that reproduce the installed item.json exactly (new `frame_set` option for great_club's hand-set grip); `iron_shield` got one with its top-down repaint (below), `shortbow` has none, and the older `prod_of_justice`, `longsword` and `dagger` entries no longer match their installed packs (missing `art_from` / hold `style`). Two-handed packs keep the second-hand point in `hold.grip2`, not in `frames`, because `missing_frames` would demand a race frame of that name (see the batch notes in the packs' item.json).
- **Spell casts (round 3, 2026-12-08, not yet approved by the user).** `cast`, `cast_left` (mirror) and `cast_self`, played by the bridge while AttackAnimator is in CAST_WINDUP / RELEASE / RECOVERY (`RigPose.cast_time`: the gather and the push keep their speed, the charge is held over a long windup), the casting hand chosen per cast (a free hand; a weapon hand is masked out and keeps its pose; a two-handed wielder's off fist lets go of grip2), the torso turned toward the target, the hand opened; instant spells play a 0.5 s flick from AbilityManager's `cast_committed`. With the flag on PC stops forwarding the cast's arm IK for a cast the bridge animates (`_rig2_cast_owned`). Gameplay log identical flag off / on (`rig2_cast_test`, `rig2_ab_fight_test`, `rig2_ab_cull_test` S10). Open choices: `docs/design/rig2_animation.md` 12 item 5. Review fix (same day): a cast started during the last one's release or recovery (the game allows it) is picked afresh and blends from the frame shown over 0.25 s instead of keeping the old clip and snapping, and the torso holds the cast's aim past the windup's end instead of snapping back. Deferred: a hand glow, a `cast_armed` clip (sword and shield swing the sword arm out), a both-palms push, the arm's own yaw past the torso's 30 degrees, following a moving anchor.
- **Off-hand thrust and guns (round 4, 2026-12-08, not yet approved by the user).** `thrust_left` (the mirror of `thrust`) plays for an off-hand piercing attack (it was `swing_left`). `shoot` / `shoot_left` (0.46 s, marks 0.20 / 0.23 / 0.26) play for ranged_bullet, phase-locked so the arm is level on the facing over the last quarter of the windup and the bullet leaves at `windup_end`; `hit` is the kick (hand 0.8 `torso.lx` back, muzzle 16 degrees out). The torso takes the bullet's own aim yaw (gameplay's tip -> aim rule within 0.35 rad, `RigPose.gun_aim_target`), weighted by the clip's aux `aim` track and turned at most 360 degrees a second, so the drawn muzzle points where the bullet goes. `Rig2Bridge.attack_pick` draws the hand that holds the gun. With a clip the pistol's arm IK is no longer forwarded. Gameplay log identical flag off / on (`rig2_ab_fight_test`, `rig2_flag_off_test`, new `rig2_gun_thrust_test`); flag-on shot origins vs off re-recorded at 15.0 px mean / 18.0 max. Not in this round: muzzle flash, reload, long guns (keep the IK), both pistols at once. Review fix (same day): the aim-yaw target no longer jitters close in (it is taken in raise / plateau / shot stages, the plateau one solved as a fixed point, `rig2_animation.md` 6.6); `chrome_smoker` (no pack) keeps the arm IK instead of playing `shoot`; a stale `current_hand` still sends the bullet from the other hand (gameplay, recorded). Open choices: `docs/design/rig2_animation.md` 12 item 6. The M2 clip list is complete (the hit flinch, `death` and the casts were built earlier; the fall cross-fades from the frame shown at the kill; open choices in `docs/design/rig2_animation.md` 12 item 3).
- **`legacy` packs are untuned**: helm size, eye line and posed shoulders were tuned by eye on `default` packs only.
- ~~**The drawn weapon is not where the hit area is**~~ Resolved 2026-12-07 (Option A). With the flag on, object hits, shot origins and weapon tips now differ from the flag-off game (reported in `rig2_in_game_testing.md` 0.4: the test fight's object hits 685 -> 392, shot origins moved 19.6 px mean); character melee is unchanged.
- **Hand reach per race (done 2026-12-07)**: the orc's drawn weapon is now within 9.2 px of its reach (`rig2_in_game_testing.md` 0.6). With the flag off the OLD orc picture now falls up to 29 px short of the larger reach.
- **Cost with the flag on** (headless script and node cost, per 60 characters per frame; `rig2_in_game_testing.md` 0.3): before Option A standing about +2.1 ms and everyone attacking about +4.9 ms on a quiet machine. The hidden old rig is now stopped while the new rig is the picture (it cost about 2.9 to 3.5 ms per 60); the new bench numbers are in 0.3. What an attacking character still costs is mostly the animator's layered sample and the rig's pose, not the bridge.
- **Not seen in a real renderer:** view culling, the zoomed-out pose rate, the weapon as the moved sprite, the hair layer under the arms.
- **Found while testing, not rig2, not fixed:** gameplay rolls depend on real frame time. The sound throttles go by the wall clock and a sound that plays draws from the global RNG, so two sessions at different frame times can roll differently with the flag on or off (`rig2_in_game_testing.md` 0.2).
- ~~**`pose_check` has 9 hard rows**~~ 0 hard rows and 0 warnings on all 52 default races (integration pass 2026-12-07, and already in the committed `pose_check.json`).
- **Rest pose: relaxed hang (2026-12-08, the user's pick of four candidates, "A").** `_rig.json` rest rot 74 / 10 / -26, elev 60 / 50 (was 78 / 12 / -32, elev 78 / 70): the arms hang angled slightly forward so they show their length; hand heading and the held weapon's angle are unchanged (58 degrees). The clip sources now name the rest pose instead of repeating its numbers (`"rest"`, `"rest+N"`, `"rest-N"` key values, resolved by `clips.py build`; `Rigs/clips/README.md`): idle and walk are written on it, the attack / shot / cast clips' first and last elevation keys and death's first key point at it, so `_rig.json` is the one place to change the rest. Attack mid-keys (wind-ups, hits) are untouched, so hit areas and reach are the same; the death clip's 0.1 s elevation keys were re-derived from the new start. `check`'s rest-hand limit went from 1.25 to 1.30 `torso.lx` (the new rest measures 1.29).
- **naga_male held items out of proportion (fixed 2026-12-08).** The pack, not the item, was off scale: naga_male/default kept the legacy rig's uncalibrated size (races.json `rig_scale.male` 0.0594, the `ProceduralCharacter` default; `import_legacy` made it `world_scale`, and every repaint matched `naga_male/legacy` by span), 0.42x every other adult, so a 40 px handaxe sat on a body 19 px across the shoulders. The spec's install block now pins `"world_scale": 0.1401` (fingertip span = the human male's 140.4 world px); `race.json` rebuilt with `build_race` (not a re-install, which would undo `chest_edit.py`): only `world_scale` and the `grip_l`/`grip_r` frames changed (lx 16.90 -> 7.14). handaxe / shoulders 2.09 -> 0.88 (cast 0.72-1.57). Fit gate: the "handle wider than the fist" and "% of handle in the hand" WARNs went, short-grip items (dagger, pistol, rapier, stilleto) now WARN "behind the hold point, inside the fist" like the other big-fisted packs. `rig2_two_hand_test`'s bow clamp case moved to goluna_male (naga_male now draws in full). races.json naga `hand_reach` 41.0 -> 56.5 (naga_male's apex hand 23.1 -> 54.7 world px), approved by the user 2026-12-09, see below. The legacy rig's `rig_scale.male` 0.0594 is left alone (the user's direction 2026-12-09: the old rig is to be replaced, not tuned). goluna_male is the same case, milder (`rig_scale.male` 0.0679, span 67.7 world px, handaxe / shoulders 1.89), left as a reviewed exception in `pack_check`. `install_plan` now keeps `race` / `gender` from the old race.json when a fixed `world_scale` replaces `--match` (a re-install of naga_male would otherwise drop them, and `body_size_mod` would be looked up by the pack id).
- **Dwarf shoulder skin drawn as head (fixed 2026-12-08).** dwarf_male and dwarf_female were installed with `"hair": "guide"`, so the guide's hair shape took painted shoulder skin beside the ears (and dwarf_female's chest between the braids); the Head layer (z 20) drew it over every torso garment as a bare patch by the ear. `"hair": "paint"` cannot re-cut it (ginger hair against ruddy skin: "3 % unlike"). New `labels_fix.png` on both (dwarf_male 9738 px to trunk: 9522 px of skin plus the right shoulder's top contour, 216 px the guide gave to the hair, which the left side has as trunk; dwarf_female 10234 px to trunk): head-label pixels of unbroken skin paint that touch the trunk label, plus skin the head label encloses well below the head; the face, ears, beard and the braids' grey rings stay head. Re-installed with `install_plan --race` (the fix reproduces `labels.png` byte for byte), eye pins re-applied (`build_race --face --eye dwarf_male=0.58 --eye dwarf_female=0.85`: a re-install drops them), `anim_parts`, `skin`. Frames moved: dwarf_male head frame 108.2 -> 100.7 pack px (the shoulder skin had widened it); upperarm_r (674.9, 171.5) -13.4 deg -> (674.9, 167.9) -11.7 deg against upperarm_l (349.1, 168.9) -12.3 deg mirrored, torso axis 0.5 -> -0.2 deg (review fix: a first cut gave 67 px of that contour to upperarm_r and turned it 5 deg off the left arm); dwarf_female torso `ly` 124.7 -> 159.9 (the chest is trunk now). Helm size on dwarf_female 0.75 -> 0.74 half spans; `dark_robes` cover WARN on dwarf_female went. races.json dwarf `hand_reach` re-measures 63.5, as stored. The same kind of label, smaller and mostly hidden, is on orc_female (shoulder tops either side of the mane) and half_orc_female (beside the jaw); fixed 2026-12-09, below.
- **Robes bared the sides of the chest (fixed 2026-12-11).** `dark_robes` showed skin on both outer sides of the chest just under the armpits, between the robe's body and its sleeves, on every race and at every pose (the user's orc_female in game). Cause: the art's shape, nothing in the fit, the weights, the rest pose or the draw order. The accepted painting (`r2_1`, guide IoU 0.915) cinched the robe in under the sleeves, inside its own guide: two wedges of the guide's chest, about 5300 px each of the 1376 px painting, were left as ground, so even on the proxy race (orc, where the fit is the identity) 11.8 % of the outer chest band was bare at bind (orc_female 12.3 %, mean of the 52 defaults 10.9 %; shirt, chain shirt, leather armour and the vestament: 0 to 0.4 % on the orc). Fix: the two wedges painted in as side panels of the same cloth (a flat block-in out to the guide outline, a Gemini edit of that picture, `r4.prompt.txt`; ONLY the two panels composited back into `r2_1`, feathered 5 px into the old paint, contour line continued: `r4_1.png`), `gen_item install` + `promote --again`, pixels outside the two panel boxes restored from the old art byte for byte (the keyer of today re-keys a 47 px speck in the right sleeve otherwise). Guide IoU 0.915 -> 0.937; mesh +4 cells. Gates: `check` has a `flank` / `flank_x` measure for sleeved torso garments (bare share of the outer chest band at bind, and that share over the median of the race's other sleeved garments; WARN above 5 %, FAIL above 12 %: the old art fails on 38 of 105 packs and warns on 34 more, 26 and 15 of the 52 defaults; the new art on none, mean 10.9 % -> 0.4 % over the defaults); `pose_check` has `flank_px` / `flank_share` / `flank_over` (the same band as it shows at each pose, against the shirt outfit; hard above 4 % in the gated poses). Cost: 7 packs of slim build gained a 10 to 12 % "off the body" WARN (the panels stand a little proud of a narrow chest).
- **`pack_check` (2026-12-08)**: `python -m tools.rigkit.pack_check`, a few seconds. *held*: handaxe length x held_scale / shoulder span per default pack, FAIL above 1.6 (HEAD: naga_male 2.09). *seam*: head-label pixels reached through unbroken paint from the head/trunk seam beside the head, over the head frame's area, FAIL above 0.035 (HEAD: dwarf_male 0.127, dwarf_female 0.043; the next pack 0.028). Reviewed exceptions with recorded values: goluna_male (held 1.89; seam 0.050, feathered cheeks), goatmen_male (seam 0.117, furred ear lobes). orc_female (seam 0.100) was an exception until 2026-12-09 (fixed, below). *fix* (2026-12-09): every default pack with a `labels_fix.png` must carry each opaque fix pixel (on painted body) in its `labels.png`; FAIL otherwise, i.e. a re-install, labels edit or repaint dropped a reviewed fix. 7 packs carry one (dwarf_male, dwarf_female, gnome_female, goblin_female, mephistkin_female, orc_female, half_orc_female), all ok; the HEAD labels of orc_female and half_orc_female and the pre-fix dwarf_male labels each fail it on every fix pixel.
- **`rig2_ab_cull_test` failed with the relaxed-hang rest pose (fixed 2026-12-08).** Flag on, culled vs never culled: object hits 168 vs 169. Cause (latent, exposed by the new rest): out of view the bridge read no ground speed, so a walker that started an attack out of view (S7, Z2) had its attack laid over a standing pose that blended into the walk over the next frames (weapon up to 8.4 px from the never-culled one; one graze at vel 0.11 lost). Fix: `Rig2Bridge._unseen_speed` reads the speed every out-of-view frame (no pose), and `RigAnimator.set_speed` first spends the time held back by the LOD or `defer()` at the old speed (the walk-clock twin of `_settle`), so the clocks do not depend on the pose rate. Now 171 = 171, contact points within 0.001 px, attacking rows 0.0 px apart. Flag off untouched (bridge only).
- **Direction (the user, 2026-12-09): replace the old rig completely.** Push toward phases 3 to 5 (the new rig as the only rig, `RigCharacters/` deleted). No effort goes into the legacy rig's look (`RigCharacters`, `rig_scale` values, how the old rig draws a race); where the new rig needs a gameplay number changed, change it and re-record the flag-off expectations instead of keeping the old picture's numbers.
- **Naga melee reach (approved by the user 2026-12-09).** races.json naga `body.hand_reach` 41.0 -> 56.5, re-measured by `python -m tools.rigkit.hand_reach` after the naga_male rescale (race mean 41.6 -> 57.4 world px; `rig2_in_game_testing.md` 0.6). A gameplay change for both naga genders, flag on and off: a naga's melee reach grows by 15.5 px x `body_size_mod` 1.0 for every weapon. `--write` rewrites every race, so only the naga line was kept: mephistkin re-measures 55.5 -> 56.0 (not approved, left at 55.5).
- **orc_female and half_orc_female shoulder skin drawn as head (fixed 2026-12-09, uncommitted at time of writing).** A `labels_fix.png` each, as for the dwarves. orc_female: 307 px of shoulder skin between the mane's lock tips and along its rim, 248 to trunk and 59 to upperarm_l (the left shoulder's top contour; the left upper arm now mirrors the right, torso axis -0.82 -> 0 deg). half_orc_female: 2372 px of neck and shoulder skin below each ear that the face label had taken (drawn as flaps over every garment beside the jaw); head frame (512.47, 130.53) r 103.1 -> (511.8, 116.3) r 94.4, eye line re-measured 0.848 -> 1.098 (same place on the painting), helms about 8 % smaller on her. `pack_check` seam: the growth now passes only through paint closer to the pack's skin colour than its hair colour, so orc_female's old 0.100 (her lock tips, not the fault) is gone and she is out of the reviewed exceptions. **The seam measure does not catch either orc fault**: the HEAD orc_female labels read 0.001 under the new measure (307 px is too small to register) and half_orc_female's 0.020 is under the limit. Both are guarded by a new `pack_check` *fix* check instead (below). skin_side also lowered other packs' seam readings (halfling_female 0.021 -> 0.000, half_elf_female 0.003 -> 0.000, elf 0.009 -> 0.005, quadrelf_male 0.008 -> 0.006, gnome_male 0.022 -> 0.021, pre-fix dwarf_male 0.127 -> 0.115); everything that failed before still fails.
- **naga_male tail cut off when the arms move (diagnosed 2026-12-09; fixed 2026-12-11, next bullet).** The painting has no tail under the T-posed arms (the spec routes the coil's top arc behind the arm band, `out/plan/naga_male/tail_s_curve.py`); posed, the arms leave a flat cut on the left and a strand that starts from nothing on the right, visible since the rescale. Labels, skinning and crop are fine; naga_female has no tail. Fix proposed: a Gemini retouch of `p5c_3` under the arms only, stored as a pack-level `over_fill.png` laid under the over_garment pixels at install (needs a small `build_race` / `install_plan` hook); four candidates made, none installed.
- **naga_male tail behind the arms and the coil's loop: `tail_v3_3` installed (2026-12-11, the user's pick).** Two source files beside `labels.png`, like `labels_fix.png` (pack canvas, straight alpha), laid in by `build_race.write_overlays` for any pack that has them (`stored_paint`, `stored_paint_layers`): `under_fill.png` (the tail behind the T-posed arms, 20581 px) goes UNDER the pixels of `trunk.png` (TrunkOverFeet, z 5 order 0: over Body, under the shoulder band, the arms and `over.png`), and `over.png` is faded 4 px along its cut against the arm labels where the fill is solid and 5 px along its other cuts that the fill carries on past; `over_patch.png` (the coil's own loop opening closed, 5446 px) is laid over the over layer's own pixels and that over the fill, also in `trunk.png`, and `over.png` is EMPTIED in the patch's footprint. The candidate as picked had the patch in `over.png` (z 10), above the shoulder band (SkinShoulder, z 5 order 1): with the image-left arm lifted the scaly lobe covered up to 1297 px of armpit and shoulder skin (and a shirt's armpit) and ended in a straight cut. At trunk level nothing it paints can cover the shoulder band, an arm or a garment; bare, the picture is the candidate's (the tail's own paint is in Body underneath). No engine change: `trunk.png` is a plain sprite with an offset (now 556 x 222 at 181, 31). Rebuilt with `build_race naga_male` (not a re-install); `body.png`, `labels.png`, `head.png`, `bare.png` and every `race.json` key but `overlays.trunk` are unchanged, the three fixtures re-export byte for byte. `install_plan` removes neither file, notes them in `install.label_fixes`, and a scratch re-install gives the same `trunk.png` / `over.png`. Detector (scratchpad `tailinstall/detect.py`, 370 poses: bind + 18 clips x 12 or more times and marks, plus greatsword / shortbow / pistol stances; HEAD -> candidate -> installed, worst pose): enclosed see-through behind the shoulder 124 -> 0 -> 0 px, in the coil loop 1455 -> 0 -> 0 px, near-enclosed slivers 1486 -> 0 -> 0; shoulder-band / arm skin that HEAD shows and tail paint hides 0 -> 1297 -> 0 (cast_left 1297, thrust_left 1286, cast_self 1260, swing_left 1257, shoot_left 1154, death_mirror 1145, death 1129, bind 630, hit_react 583, bow_draw 434, all 0 now). `pack_check` has a *paint* check (2 rows per pack with stored paint): every opaque `under_fill.png` pixel opaque in `trunk.png` with the fill's colour where nothing lies over it; every opaque `over_patch.png` pixel in `trunk.png` and `over.png` empty in the patch's footprint. The HEAD pack with the two files beside it fails both rows (18520 and 5218 px), the candidate's pack fails the patch row (5446 px). Gates: full `pose_check` 2080 rows, 0 hard, 2 warnings (goblin_male, mephistkin_male, as committed); only naga_male's rows differ from the committed run, 38 of them, all down (`hole_px` at most 12 -> 0 on every row, `hole_all_px` at most 27 -> at most 2); the Python gates and the `rig2_*` engine tests pass (`rig2_ab_fight_test` and `rig2_ab_cull_test` are run WITHOUT `-- --rig2`: they switch the flag themselves and fail with it). Left as it is: (1) dressed, cloth of a torso garment's shoulder band now shows over the closed loop where the arm carries it there (as the skin does), and a wedge of shirt shows under the armpit at bind; (2) the fill is drawn over a cape's back layer (z -4) behind the image-left shoulder, as the painted tail already is elsewhere; (3) at full bow draw 217 px of the fill lie over stretched trunk skin (208 in the candidate); (4) the shoulder band's own skinning folds at the lifted armpit are as at HEAD. Sheet: scratchpad `naga_tail_installed.png`.
- **Open follow-up: curled relaxed-hand art variant** for the open hand at rest (user flagged 2026-12-08 as a possible follow-up; the full-size splayed open hand still reads oversized at rest).
- **Old-rig retirement, Stage 0 (2026-12-11, not committed, no behaviour change).** `races.json` `body.rig_pack` beside `rig_scene` (the new rig reads it; `tests/rig_pack_key_test`); default clothing keyed on it (`tests/default_clothing_gate_test`); stored flag-on logs for the fight and cull tests in `tests/fixtures/rig2_golden/` with a re-record rule; the worn-item sweep as a hard gate (`tests/rig2_worn_item_sweep_test`); baselines for spawn facing, flat icons, restored corpses and `clothe_if_bare` (`tests/rig_spawn_restore_baseline_test`); the G1 / G2 guards (`tests/rig2_object_shot_guard_test`), which show point-blank pistol shots that hit nothing and an orc dagger that misses crates with the flag on; `rig2_weapon_tip_test -- --all-packs`; a bench baseline. Details and open cases: `docs/design/rig_retirement_plan.md`, "Stage 0: what landed".
- **G1 / G2 guard fixes (2026-12-11, not committed).** With the flag on: (1) point-blank pistol shots hit nothing (3 cells) and a 16 px wall was shot through (13 cells) because nothing checked the way from the body to the muzzle: `Projectile.launch_swept` sweeps body centre -> muzzle first, called by `Game.spawn_projectile` only when rig2 draws the shooter; both counts are 0 now over 11 bodies, the muzzle and the flag-off path are untouched. (2) The orc male's dagger missed a crate straight ahead (the thrust runs along the shoulder's lane, up to 20.1 px off the facing line): from `windup_end` on a thrust's weapon hit area also covers the strip between the blade and the facing line (`Rig2Bridge._sync_thrust_lane`, objects only; `thrust`, `thrust_left`, `thrust_2h`). The clip itself is as approved (a 16 degree inward cross was tried and taken back after review: it left 86 narrow-object cells worse than the old rig). Every thrusting blade strikes every crate and narrow-object cell on 11 bodies. Review fix to (1): a body that covers the shooter's centre without standing ahead (behind, beside, on the spot, a storey up) is left out of the sweep. Weapon golden logs re-recorded (fight object hits 375 -> 474, cull 171 -> 227), character channel unchanged. `tests/rig2_object_shot_guard_test` asserts all of it (2164 checks, 523 table lines). Open: 9 cells where a sickle or a gnome's shortsword ends up to 3.9 px short at 24 px, 7 slashing-blade cells at narrow things (both swing-clip reach, new findings), and doors the attacker touches. Details: `docs/design/rig_retirement_plan.md`, "Stage 0: what landed".
- **`nasal_helm` installed (2026-12-12, not committed; the user's pick `r2_4`).** The 46th item pack: `gen_item install nasal_helm tools/rigkit/out/items_td/nasal_helm/r2_4.png --id nasal_helm` (spec `tools/rigkit/items_td/nasal_helm.json`: shell `open`, `visor` with a nasal bar to 1.56 radii and no eye slots; guide IoU 0.990, symmetry 0.999). Head slot, not enclosing, `"face": {"eye": null}` so it never slides, `item_ids: ["nasal_helm"]` added by hand like `kettle_helm`. **No Items.json row on this branch** (the row lives on the intro branches): `rig2_worn_item_sweep_test` walks Items.json rows, not pack folders, so a pack with no row is simply not swept (as `great_helm`); when the row arrives it resolves to this pack by folder name with no further edit. Gates: `check --items nasal_helm` 95 ok / 10 WARN / 0 FAIL, the same ten rows and numbers as `kettle_helm` (helm-size rule: too big on aedelf_female, dhampir_female, dwarf_female x2, elf, halfling_female, human x2; too small on gnome_female and naga_male); `pack_check` 0 failures; `export_parity` added 9 `nasal_helm` cases (441 -> 450, 585 lines added, none changed), pose and skin fixtures byte-identical. Known flaws, seen on a 12-body sheet: (1) the gate does not measure the nose guard. Measured by hand, its tip is 1.65 head radii in front of the head's centre and passes the front of the face label on 28 of the 52 default packs, worst human_female +0.32 radii (about 4 px at game size; the bar ends on the chest below the chin), then gnome_female, orc_female, sobruaro_female, aedelf_female; halfling_female +0.10, goblin_male -0.02; long muzzles (saurian, kobold, goatmen, draconian) have room to spare. (2) The brow band sits at 1.04 to 1.15 radii, on or in front of the eye line of almost every race (median 1.0), so the helm reads as pulled down over the eyes: on humans, elf, the dwarves and halfling_female only the nose tip, mouth or beard shows. (3) Hair: a fringe shows under the brow band on elf, a few locks beside the rim on human, spikes above the rim on mephistkin_male; horns come out from under the dome with their bases covered (goatmen, mephistkin, draconian). (4) gnome_female: a small helm sitting on the mushroom cap. A shorter nasal or a brow band further back needs a repaint from a new guide (`visor.nasal_to`, `visor.brow`), not a re-install.
- Phases 3 to 5.

Art batches A to C are independent of phases 2 to 5 and can run in parallel once approved, because a regenerated race is only a new `body.png` and `labels.png`.

## 6. Verification plan

**Fit gate** (`python -m tools.rigkit.check`). For every race and item it renders the fitted item alone and compares it with the label map.

| Measure | Meaning | Catches |
|---|---|---|
| cover | share of the anatomy the item should hide that it does hide | skin showing, cut-off or undersized items |
| spill | share of the item lying well outside its silhouette | floating, oversized |
| stretch | along-to-across distortion applied to the art | art that fails the spec |
| clipped | the item ran off the canvas | cut-off art |
| frames | the race has every frame the item needs | anchor coverage |
| gripped | share of a held item's handle, where it crosses the fist, hidden by the fist | a weapon lying on the hand |
| visible | share of a held item that still shows | a dagger swallowed by a big fist |
| tip, butt | share of the item ahead of / behind the fist that shows | a weapon "cut off" at either end |
| under | share of a held item's tail hidden under the body | the old hold's fault |

Gloves get one row per side per hand pose (open, grip).

It exits 1 on any FAIL. Thresholds are one table in `check.py`.

**Contact sheets** (`python -m tools.rigkit.sheet`). Every race by six outfits that between them use every slot, rendered with the same mesh and the same arithmetic as the engine. `--frames` draws each race's derived anatomy over its painting, which is the fastest way to spot a bad label map.

**Engine parity** (`tests/rig2_parity_test.tscn`, headless). `RigFit` must place every vertex where `core.py` placed it, every race pack must carry the required frames and art, and `RigCharacter` must build a dressed character for every race with the right node count and z order.

**Posed gate** (`python -m tools.rigkit.pose_check`). 52 default races x 5 key poses x 4 outfits, drawn with the skinning arithmetic: holes at the joints, skin through cloth, head coverage, folded triangles (`docs/design/rig2_skinning.md` section 10).

**Pack sanity** (`python -m tools.rigkit.pack_check`). Two whole-cast numbers per default pack: a held item's length against the shoulders (a pack at the wrong world scale) and painted shoulder skin the head label took (bare patches over clothes beside the ears). Exits 1 on any FAIL; reviewed exceptions are listed in the module with their recorded values.

**Posed sheets** (`python -m tools.rigkit.anim_sheet`): strips, GIFs and dressed review sheets from the same arithmetic as the engine.

**Engine tests, animated** (headless): `rig2_pose_test`, `rig2_skin_test`, `rig2_posed_test`, `rig2_animator_test`, `rig2_ab_fight_test`, `rig2_flag_off_test`, `rig2_weapon_tip_test`, `rig2_bench`, `rig2_showcase -- --smoke`, `rig2_capture -- --dry` (`docs/design/rig2_animation.md` section 9).

**Engine capture** (`tests/rig2_capture`, windowed and off-screen; only the lead runs it): pictures in `tools/rigkit/out/anim/engine/`. It showed GPU bone skinning equal to `cpu` mode.

## 7. What was verified on this branch

**Current state, 2026-12-07** (all headless; Godot 4.6):

| Check | Result |
|---|---|
| Fit gate after the shortbow under-layer and the mephistkin_female eyes repaint (second integration pass) | 5565 rows: **4972 ok, 571 WARN, 22 FAIL** (was 4867 / 676 / 22). Against `check_after_batch1_redo.json`: `shortbow` 0/105/0 -> 105/0/0 (all 105 rows WARN -> ok, grip 0.995-1.0); 6 mephistkin_female/default rows (dark_robes, full_face_helmet, legionnaires_armor, nobles_blouse, padded_vest, venonan_vestament) moved only in their measures (about 0.003 or less); no other row changed status, reason or measure. No row regressed, so this run is the new baseline `tools/rigkit/out/check_after_helm_fit_v3.json` |
| Fit gate after the batch-1 redo and the mephistkin_female repaint (integration pass) | 5565 rows: **4867 ok, 676 WARN, 22 FAIL** (was 4732 / 806 / 27). Per item, ok/WARN/FAIL before -> after: `great_club` 18/82/5 -> 101/4/0; `handaxe` 79/26/0 -> 104/1/0; `hammer` 82/23/0 -> 105/0/0; `prod_of_justice` 80/25/0 -> 105/0/0; `pistol` 1/104/0 -> 2/103/0; `iron_shield` 105/0/0 and `fancy_metal_helmet` 78/27/0 unchanged in status (helmet reasons moved by 0.1 on 9 rows); **`shortbow` 22/83/0 -> 0/105/0: 22 rows regressed ok -> WARN** ("69-70 % of the handle is inside the hand"; the mirrored art puts the string clear of the fist and `check.py` counts the string as handle). No row of any other item changed status or reason (mephistkin_female's rows moved only in their measures). Because of the 22 regressed rows the baseline `check_after_helm_fit_v3.json` was **not** regenerated; this run is `tools/rigkit/out/check_after_batch1_redo.json` (superseded as baseline by the row above) |
| Fit gate, 105 packs, 45 items (after item batch 1) | 5565 rows: 4732 ok, 806 WARN, 27 FAIL. The 3045 rows of the 21 older items are unchanged in status and reason (2819 ok, 208 WARN, 18 FAIL, all 18 on `legacy` packs; two rows moved a cover share by 0.001 to 0.004). The 24 new items add 9 FAIL: `full_face_helmet` eye slots on aedelf_female, dwarf_male and elf `legacy` (3), `great_club` handle grip on small fists (5), `venonan_vestament` on human_undead_male/legacy (the distortion every torso item has there). `tools/rigkit/out/check_after_helm_fit_v3.json` (regenerated) |
| `skin --check`, `anim_parts --check` | 104 packs ok each (1 re-skin skipped; second integration pass) |
| `clips check` | PASS, 5 clips (second integration pass) |
| Posed gate (`pose_check`), 52 default races | 1040 rows: 0 hard failures, 0 warnings (second integration pass, after the mephistkin_female eyes repaint: summary identical to the first pass, arm over head 161 rows; only mephistkin_female's 20 rows moved in their measures) |
| `rig2_parity_test` | 5271 checks, 0 failures (second integration pass; fixture re-exported after the final mephistkin_female install: 441 cases, every installed item pack, the shortbow entry now carrying its under layer's z and mesh size) |
| `rig2_pose_test` | PASS checks=13137 |
| `rig2_posed_test` | PASS checks=3146 (second integration pass): the HairLow checks now run on mephistkin_female/legacy (196 loose-hair cells), added as a case next to mephistkin_female/default; engine arrays vs fixture worst 0.00053 px |
| `rig2_skin_test` | PASS checks=464 (second integration pass): the skin fixture now carries 9 races, `mephistkin_female/legacy` added last in `skin.py` `FIXTURE_RACES` (the other 8 entries and 24 garments unchanged); the loose-locks check targets it; worst body 0.00025 px |
| `rig2_animator_test` | PASS checks=704 (after the bridge pass: death and equipment out of view, hidden then shown, the pose rates, the zoom rate) |
| `rig2_ab_fight_test` | PASS checks=306 (Option A, re-run in both integration passes): character channel identical off / on / off, 811 lines (paced: 814); weapon channel identical off / off2, off against on reported (object hits 685 -> 392; paced 687 -> 406) |
| `rig2_ab_cull_test` | PASS checks=634 (both integration passes): character channel 6700 lines identical off / on / off, with culling off and paced; object hits 256 -> 184 off against on, 184 = 184 culled against never culled, shots 2 = 2 |
| `rig2_hit_area_test` (new, Option A) | PASS checks=269 (re-run in the second integration pass, after the `holds_both(host)` hardening): drawn tip = hit-area tip = gameplay tip within 0.000 px, 17 cases |
| `rig2_flag_off_test` | PASS checks=19 scripts=8: flag off loads no rig2 script (second integration pass) |
| `rig2_weapon_tip_test` | PASS checks=99 known_gaps=0 (per-race hand reach; second integration pass) |
| `rig2_bench` | `check: ok`, exit 0, twice; part 2 asserts the game's pose rates (standing 1 in 3, attacking and walking every frame, out of view none, back in view posed in the first frame, turning on the spot with the body and weapon picture following every frame) |
| `rig2_showcase -- --smoke` | 52 races, 2088 characters built, 0 failed, 0 item refusals (second integration pass) |
| `rig2_capture -- --dry`, `-- --game --dry` | PASS (601 checks; game mode 10 characters, 10 on the new rig in 3 of 3 runs after item batch 1, and again in the second integration pass) |
| `melee_geometry_check`, `melee_arc_check`, `melee_bands_check`, `melee_repeat_check` | PASS with and without `-- --rig2` (second integration pass) |
| `melee_reach_check` | a report with no PASS line; exit 0 and an identical report both ways (second integration pass, weather line aside) |
| Engine capture (windowed, the lead) | GPU bone skinning equals `cpu` mode; the opening scene with the flag on: 10 characters, 7 on the new rig |

**First run, 2026-11-26:**

| Check | Result |
|---|---|
| Legacy import | 52 of 52 race packs built from their label maps, no failures |
| Fit gate, 53 packs x 21 items | 1,325 pairings: 1,002 ok, 261 WARN, 62 FAIL. Report: `tools/rigkit/out/fit_gate.txt`, `fit_report.json` |
| Fit gate re-run 2026-11-28 (after the weapon hold, back item and race install fixes), 87 packs x 21 items | 2,523 rows: 2,304 ok, 202 WARN, 17 FAIL. The FAILs are the known `human_undead_male` distortion (8), legacy-art races whose small heads sit under the back items (7: `rise` on red_cape / adventurer_pack for goluna_male, newt_male, sahuagin_male, saurian_male, sobruaro_male), goblin_female in legionnaires_armor and human in leather_armor; no held-weapon FAIL |
| Godot parity test (headless) | 1,196 checks, 0 failures; worst vertex error 0.0007 px over 150 pairings. Re-run 2026-11-28: 2,370 checks, 0 failures, worst 0.0007 px |
| Mutation check | Changing `BLEND_FRAC` in `rig_fit.gd` gives 36 failures, so the test does detect drift |
| Variant | `orc/ashen` builds and dresses from a `body.png` and a four-line `race.json` |
| Game | No existing file changed. A headless `--import` reported only the two known addon errors |

Where the 62 failures are: 40 are `plate_sabaton` (side-view art squashed onto a foot), 9 `dark_robes` (flared hem), 8 `human_undead_male`, 5 other.

Contact sheets for every pack are in `tools/rigkit/out/outfits_01..09.jpg` and `frames_01..07.jpg` (regenerated 2026-11-29 after the second race pass: 105 packs, promoted races listed with their `legacy` variant, held races with their `tilt15`).

**Known problems in the fit itself, not the art.**

- The torso's front depth is measured from the body label only. On hunched races the head label covers the chest, so the depth comes out shallow (`human_undead_male`: every garment is flagged as distorted). Measuring the trunk under the head as well should fix it.
- Long beards pull hoods down (dwarf_male). (Helmets too large under thick hair: fixed by the helm size rule, section 3.7.)
- Rigid sleeveless armour does not reach the upper back on overhead races (human in `legionnaires_armor` covers 71 %).
- Held gear whose art is wider than tall is not handled by ingest (the game auto-rotates it).
- Rendering a full set of sheets takes about 20 minutes; the renderer is not optimised.

## 8. Commands

```bash
python -m tools.rigkit.import_legacy            # one-time: old generator -> race packs
python -m tools.rigkit.build_race [race/variant] # re-derive frames after editing labels
python -m tools.rigkit.build_race --face [--eye <race>[/<variant>]=<v|auto>] [race/variant]   # only the eye line; --eye pins it (section 3.7)
python -m tools.rigkit.ingest <id> <art.png> --slot <slot>
python -m tools.rigkit.ingest --legacy          # the starter catalogue
python -m tools.rigkit.check [--races a,b] [--items x,y] [--list]
python -m tools.rigkit.sheet --out <dir> [--frames]
python -m tools.rigkit.gen_hands guide|gen|check|install   # the shared fist (section 3.6)
python -m tools.rigkit.hands_sheet              # hand cases, arm view and zoom, before/after
python -m tools.rigkit.weapons_sheet angles|after   # held weapons: candidate hold angles / before vs after (section 3.6)
python -m tools.rigkit.gen_item list|guide|prompt|gen|check|install|sheet|promote <item>   # worn item repaint (items_td/README.md)
python -m tools.rigkit.gen_plan guide|gen|check|compare|headsize --race <race>   # race repaint (section 4.3, "Race batch")
python -m tools.rigkit.install_plan <painting.png> --race <race> --variant tilt15
python -m tools.rigkit.promote_race <race>      # tilt15 -> default, old default -> legacy
python -m tools.rigkit.reskin <race> <variant>  # procedural re-skin variant (orc/ashen)
python -m tools.rigkit.race_sheets before_after|crowd   # review sheets of the race batch (before_after [races] --prefix NAME; crowd --out PATH)
python -m tools.rigkit.boots_sheet              # toes past boots, before/after enclosing footwear (section 3.7)
python -m tools.rigkit.helm_sheet [--item golden_helm]   # eye slots vs eye line, before/after (section 3.7)
python -m tools.rigkit.build_race --skull <race>[/<variant>]=<r>[,<fwd>]|head|auto   # pin the skull a helm is sized for (section 3.7)
python -m tools.rigkit.build_race --hair [race ...]   # only the `hair` and `bare` overlays
python -m tools.rigkit.helm_size_sheet [--table]      # helm size, three fits side by side (section 3.7)
python -m tools.rigkit.clips build|check        # Rigs/clips/src -> clips.json (Rigs/clips/README.md)
python -m tools.rigkit.skin --all | <race>[/<variant>] | --check   # bake / verify the skinning block
python -m tools.rigkit.anim_parts --all | --check                  # first-wave arm cut-outs (only anim_sheet --cutout reads them)
python -m tools.rigkit.anim_sheet --race <race> --clip <clip> [--outfit a,b] [--gif] | --skin-look | --skin-joints | --skin-gifs
python -m tools.rigkit.pose_check [--races a,b] [--outfits bare,shirt]   # posed gate, about 20 min for all
python -m tools.rigkit.pack_check [held|seam] [--verbose]   # held-item proportion + head-label-on-shoulder, all default packs, seconds
python -m tools.rigkit.export_parity            # refresh tests/fixtures/rig2_parity.json
python -m tools.rigkit.pose export-fixture      # refresh tests/fixtures/rig2_pose_fixture.json
python -m tools.rigkit.skin export-fixture      # refresh tests/fixtures/rig2_skin_fixture.json
godot --headless --audio-driver Dummy --path . res://tests/rig2_parity_test.tscn   # likewise rig2_pose_test, rig2_skin_test, rig2_posed_test, rig2_animator_test, rig2_ab_fight_test (add `-- --no-paced` to skip its paced fights, `-- --paced-only` for those alone), rig2_flag_off_test, rig2_weapon_tip_test, rig2_bench (with --fixed-fps 60)
```

Run them from `tfa-simultaneous-gemini-1/` with `PYTHONIOENCODING=utf-8`. Sheets default to `tools/rigkit/out/`, which Godot ignores. After changing a pack PNG run one `godot --headless --import` before the engine tests; a stale import gives a wrong texture size.
