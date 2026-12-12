# Rig2 creatures: the bone-tree path (M1a, offline)

Status: **M1a built, offline only.** Python tools, data, clips, fixtures and preview sheets.
No GDScript, no engine node, no `data/races.json` edit: that is M1b, after retirement Stage 4.
Scope and decisions: `docs/design/rig2_gear_and_creatures_scope.md` Part 2 (bone-tree path
beside the humanoid path; existing plan-view paintings; clips idle, walk, bite, hit_react,
death; no riding, a reserved `saddle` attach point; wolf first, horse next).

Nothing here touches the humanoid rig: every file is new and no humanoid reader scans the new
folders (`core.list_races` reads `Rigs/races`, `clips.load_src` reads `Rigs/clips/src`,
`rig_library.gd` reads `races/` and `items/`).

## 1. Files

```
Rigs/skeletons/quadruped.json            the family: bones, tiers, mirror pairs, attach points, limits
Rigs/creatures/.gdignore                 hides the packs from Godot until M1b (M1b removes it)
Rigs/creatures/<id>/<variant>/
    build.json      hand-edited inputs and pins (the ONLY hand file)
    creature.json   built: frames, unit, key stats, attach points, shas
    body.png        built: keyed RGBA, cropped to the silhouette + margin
    labels.png      built: palette PNG, index = family bone order + 1, 0 = none
    mesh.json       built: grid mesh, triangles in tier order, 4 weights a vertex
Rigs/clips/quadruped/src/*.json          clip sources (+ _rig.json: the policy table)
Rigs/clips/quadruped/clips.json          built: plain numeric keys, the only file the engine reads
tools/rigkit/tree_pose.py                maths reference + fixture export
tools/rigkit/tree_skin.py                mesh, weights, deform + fixture export
tools/rigkit/tree_clips.py               build | check | dump
tools/rigkit/creature_build.py           key, labels, frames, pack writer, review sheet
tools/rigkit/creature_sheet.py           software rasteriser, contact sheet, GIFs, paw chart, facings
tools/rigkit/creature_check.py           every gate, one exit code
tests/fixtures/creature_tree_fixture.json, creature_skin_fixture.json
tools/rigkit/out/creatures/<id>/         previews
```

Import rule: the new modules import `core` only for `ROOT`, `RIGS` and `load_json` and write
with their own code. They never import `pose`, `skin`, `clips`, `anim_sheet` or `render`;
`tree_pose` carries copies of the small helpers and `creature_check` (alone) imports `pose`,
read-only, to hold the copies to the originals (gate G9).

Commands:

```
python -m tools.rigkit.creature_build wolf [--sheet-only]   pack + out/creatures/wolf/build.png
python -m tools.rigkit.tree_clips build|check|dump <clip>   --family quadruped
python -m tools.rigkit.tree_pose export-fixture
python -m tools.rigkit.tree_skin export-fixture
python -m tools.rigkit.creature_sheet wolf                  clips.jpg, GIFs (x3 and x1), walk_feet.png, facings.jpg
python -m tools.rigkit.creature_sheet wolf --strip walk --zoom 8 --out x.png     a close look
python -m tools.rigkit.creature_sheet wolf --final DIR      wolf_sheet.png + walk / bite / death GIFs
python -m tools.rigkit.creature_check                       gates G1..G9
python -m tools.rigkit.creature_check --capture DIR         isolation baseline (before any change)
python -m tools.rigkit.creature_check --isolation DIR       gate G10
```

Order after any edit: `creature_build`, `tree_clips build`, both `export-fixture`, `creature_check`.

## 2. Family schema (`Rigs/skeletons/<family>.json`)

- `bones`: parent-first. List order is evaluation order AND the label index (order + 1).
  Per bone: `name`, `parent`, `channels` (any of `rot`, `pos`, `scale`), `tier`, `skin`
  (`region` or `limb`), `sigma` (weight blur, in units), `ramp` (limb only, share of the leg
  frame's `lx`), `optional`, `chain` (a label; the check wants each chain bone's parent to be
  the previous one).
- `unit`: `root.ly`, the mean trunk half-width. Every `pos` value and `sigma` is in units.
- Sides: `_l` / `_r` and the second letter of `fl` / `fr` / `rl` / `rr` are IMAGE left / right
  (the creature faces south, so its own left is image right), as in the humanoid packs.
- Optional bones: a pack with no frame for one drops it; its children re-parent to the nearest
  live ancestor and clip tracks on it are ignored. Wolf: 10 bones (no `neck`, no `tail_3`).
- `root` owns no pixels. Its origin is the waist on the midline; `hips` and `chest` both pivot
  there, so a spine bend keeps the centre still.
- `tiers`: draw order, low z first (`legs`, `trunk`, `tail`, `head`).
- `mirror`: bone pairs `tree_pose.mirror` swaps.
- `attach`: `{bone, at: [along, across]}` in the bone's own frame (`lx`, `ly`). `saddle` is
  reserved: computed, fixtured, drawn as a dot, used by nothing. `mouth` is the bite point.
- `limits`: per channel group, glob patterns over bone names + `default`. Clips are held to them.
- Not in v1: `elev`, IK, aux channels, a jaw bone, per-clip draw swaps, a second art layer.
  A tier may later name its own `art`: the extension point for under-painted legs or a mane.

## 3. Pack build

`build.json`: `family`, `source`, `key` (`ink_lum`, `ink_close`, `leg_ink_lum`, `pockets`),
`margin`, `cuts` (`tail_mid`, `tail_base`, `waist`, `neck`; source px rows), `legs`
(`{pivot, box?}` per leg), `polys` (`{bone: [[x, y]...]}` label polygons, painted last),
`tune` (`{bone: {sigma?, ramp?}}`), `world_scale`. A cut or a leg given as `"auto"` is
measured and printed so it can be pinned.

Keying (ink fill; no art model is called):
1. ground = median of a 40 px border ring (fails if the ring's std is over 4);
2. ink = mean RGB under `ink_lum`, closed with an `ink_close` px ellipse;
3. silhouette = hole-fill of the ink, largest component;
4. loose = border flood through pixels within 10 of ground, inverted, filled; shadow = loose minus silhouette;
5. leak guard: 0.80 <= silhouette / loose <= 1.0 and exactly one component over 200 px;
6. pockets (enclosed ground-coloured regions of 120 px or more) are numbered on the sheet and
   stay opaque unless `key.pockets` says `{"3": "clear"}`;
7. alpha = Gaussian (sigma 0.8) of the silhouette; the 2 px rim's non-ink pixels take the mean
   colour of the ink within 3 px (kills the grey antialias and the shadow halo).

Wolf numbers: ground (140, 140, 140); silhouette 108,400 px; shadow dropped 11,753 px;
silhouette / loose 0.902; the 1 px rim is 100 % ink.

Labels: every silhouette pixel gets exactly one bone. Straight cuts across the spine give
tail_2, tail_1, hips, chest, head; a leg is `box` & silhouette & (a flood from the outer side
through non-ink), or its `polys` entry; strays join the nearest label so each label is one piece.

Frames `{o, ax, lx, ly}` (pack px = source px minus `crop`): root / hips / chest at the waist
on the midline; head at the neck cut; each tail bone at its cut's row centre pointing at the
next; each leg at its pinned pivot pointing at its paw, `lx` = the far end of its label.

`mesh.json`: `{version, size, step, bones, verts, tris, tri_tier, vb, vw}`. A 12 px grid, every
cell that holds paint, two triangles a cell on a fixed diagonal, ONE vertex array for every
tier (no cracks, no invented pixels). Vertices are integers; UV = vertex / size. Triangles are
stored sorted by (tier z, index); a triangle's tier is that of the bone with the largest
summed weight over its three vertices. `vb` / `vw`: 4 bone indices (into `bones`) and 4 uint8
weights per vertex, summing to exactly 255.

Weights (on the pixel grid, sampled at the vertices):
1. `G_b` = Gaussian blur of (label == b), sigma = `sigma_b` x unit.
2. Region bones take `G_b`.
3. Limb bones: with `s` = the pixel's projection on the leg axis / `lx` and
   `a = smoothstep(0, ramp, s)`, the leg takes `G_leg * a` and its parent gains
   `G_leg * (1 - a)`: weight 0 at the hidden pivot, 1 from `ramp` outward, so a leg `pos`
   slide stretches the haunch and carries the paw rigidly.
4. A vertex keeps only its owner (the label at the vertex), the owner's live parent, live
   children, siblings sharing its pivot (`hips` / `chest`), and its CONTACT partners (below).
5. Top `weights_max`, normalised, quantised to integers summing to 255 (largest remainder).
   The root gets no weight.

**Contact pairs** (`tree_skin.contact_pairs`): two bones that are not tree neighbours but whose
labels touch in the painting. On the wolf: each fore paw and the head (the paws are painted
beside the cheeks). There is no art under such a seam, so
- the bake blends the two bones across it (otherwise the cells between a rigid paw and a rigid
  cheek fold into streaks: tried, see section 9), and
- clips may slide the two apart only so far: gate G5 holds every live clip to 0.45 units of slide
  at the seam (judged clean on the wolf at 0.41) and the death hold pose to 0.90.

## 4. Posing (`tree_pose.py`)

Conventions are `pose.py`'s: pack px, +Y down, degrees, 2x2 matrices by columns,
`rot_m(a) = (c, s, -s, c)`, affines `(m0..m3, tx, ty)`. A positive `rot` swings a
south-pointing tip (head, legs) to image left and a north-pointing tip (tail) to image right.

Sample: `{"rot": {bone: deg}, "pos": {bone: [x, y]}, "scale": {bone: [along, across]}}`;
missing = 0, [0, 0], [1, 1]. Bind is rest; `fk(zero)` is the identity for every bone.

For each live bone b in order (p = live parent, J = frame `o`, alpha = angle of frame `ax`, U = unit):

```
theta_b = theta_p + rot_b                          (root: rot_b)
S_b     = R(alpha_b) * diag(along_b, across_b) * R(-alpha_b)
L_b     = R(theta_b) * S_b
P_b     = P_p + L_p * (J_b - J_p) + R(theta_p) * (pos_b * U)     (root: J_b + pos_b * U)
A_b     = about(L_b, J_b, P_b)
```

Rotation inherits, scale does not, but a parent's scale moves its children's pivots. `pos` is
in the parent's turned axes: x image right, y forward (south) at bind.

- `sample(clips, name, t)` returns only the channels the clip drives.
- `blend(a, b, w)` works in sample space.
- `add(s, clips, name, t, push, k)` lays an additive clip over `s`: with the push's unit
  `(ux, uy)` (zero push = `(0, -1)`) and `th = atan2(uy, ux) + 90 deg`, every `pos` track is
  turned by `th` and scaled by `k`, every `rot` track is scaled by `k * ux`, every scale
  multiplies as `1 + (v - 1) * k`.
- `mirror(s, family)` swaps the mirror pairs and negates every `rot` and every `pos.x`.
- `attach_point(family, pack, affines, name)` returns the point and the bone's heading.
- `phase_time`, `clip_time`, `key_value` are the humanoid functions (copies; G9).

Skin: linear blend, `v' = sum (w_i / 255) * A_i * v`.

## 5. Clips

Source = the humanoid format minus `elev` and `aux`. `_rig.json` policies: `absolute`,
`ends` (rest at 0 and at length), `additive` (rest at both ends; built with `"additive": true`).
Built keys are plain numbers at 4 decimals. A source `hints` object is passed through
(`walk.hints.stride_units` = the ground one walk cycle covers, `2 * reach / duty`, in units:
M1b's distance clock, section 9).

One source-only block, expanded by `build` (17 keys a track): `gait`, documented at the top of
`tree_clips.py`: per-leg `phase`, `duty`, `reach`, `bias` (the stride centre relative to the
bind paw), `lift_scale`, `tuck`, and `waves` (`amp * sin(2 pi (t / length - lag))` on any rot
or pos axis; the second half-cycle is the exact negation of the first).

| Clip | What it does |
|---|---|
| idle 3.2 s loop | breathing (chest, then hips), a slow look left and right, tail sway with the tip behind the base |
| walk 0.8 s loop | lateral-sequence gait (RL, FL, RR, FR), duty 0.6; every paw travels 0.66 units in stance (about 6.4 world px on the wolf), 1.1 units of ground a cycle; hips and chest counter-turn (S-bend), head counter-turns, tail trails |
| bite 0.5 s | marks windup_end 0.18, hit 0.26, strike_end 0.34: crouch back 0.2 units (trunk widens), lunge, snap, recover; mouth +0.86 units at hit (about 8 world px); the head stretches along 1.10 on the strike, the stand-in for a jaw |
| hit_react 0.4 s additive | knocked back along the push, twist by the push's side (never less than 0.35 of it, so a straight hit still twists), paws nearly planted |
| death 1.1 s hold_last | stagger, the legs give, the wolf drops on its side: all four legs thrown to one side (25..40 degrees, paws out from under body and cheeks), S-bent spine, head rolled 30 degrees (40 off the body), tail limp across (75 degrees), trunk spread and shortened |

## 6. Fixtures (Python is the reference)

- `creature_tree_fixture.json` (`tol` 1e-6): `synth` (two synthetic packs: all 12 bones with
  slanted frames; no tail and no neck), `resolve`, `keys`, `sample` (9 times a clip, before 0
  and past the end), `fk` (wolf, every sample), `fk_synth` (pos + rot + scale together, a
  3-deep chain, values at the limits), `blend`, `add`, `mirror`, `phase`, `attach`.
- `creature_skin_fixture.json` (`tolerance_px` 0.02): per pack `mesh_sha`, `labels_sha`,
  vertex and triangle counts, 64 vertex ids with their `vb` / `vw`, and their deformed
  positions at six (clip, t) pairs (the additive one over zero with push (0.6, -0.8)).

## 7. Gates (`creature_check`)

- **G1 family**: one root first; parents before children; channels, tiers, mirror, attach,
  limits resolve; `saddle` reserved; chains linear; dropping every optional bone still resolves.
- **G2 key**: leak guard; one component; >= 97 % of the rim is ink; alpha clear of the canvas edge.
- **G3 pack**: a frame and >= 200 label px per live bone; every opaque pixel labelled; one piece
  a label; pivots within 8 px of the silhouette; left / right leg areas within 35 %; shas match.
- **G4 bind**: `fk(zero)` identity; `deform(zero)` = vertices; weights sum 255, <= 4 bones, all
  from the allowed set; >= 6 vertices over half weight a bone; no degenerate triangle; the rest
  render equals `body.png` within 2 / 255.
- **G5 clips**: `clips.json` is a fresh build; tracks name family bones and channels; values
  inside the limits; loops close; marks ordered and on key times; additive and death rules;
  contact slide <= 0.45 units (death: 0.90); bite: mouth furthest forward AT `hit` and
  0.60..1.00 units ahead, hind paw tips within 0.03 units of rest, fore paw tips within 0.40;
  death's settled pose must stand apart from every live frame: head >= 25 degrees off the
  body, tail tip >= 60, and on at least three legs >= 25 degrees of splay and >= 0.60 units of
  paw travel from bind.
- **G6 gait**: every leg covers the same ground a cycle and `hints.stride_units` is that
  stride; stance share within 0.05 of `duty`, phase within 0.03; at least two paws down at
  every 30 Hz sample; `walk(t + L/2)` = `mirror(walk(t))` within 1e-4.
- **G7 deform** (every clip at 30 Hz; the additive one over idle for four pushes): no flipped
  triangle; area ratio within [0.2, 3.0] (the death hold pose: [0.12, 5.2], `HOLD_POSE`); the
  fully head-weighted core stays rigid.
- **G8**: both fixtures equal a fresh export; two builds of pack and clips are byte-identical
  and equal the files on disk.
- **G9 parity**: the copied helpers equal `pose.py`'s on 200 seeded cases.
- **G10 isolation** (`--isolation DIR`): `clips check`, `pack_check`, `anim_sheet --selftest`,
  `len(core.list_races())` and `check` print byte-identical output against the baseline, and
  `git status` shows only new paths under the creature roots. A tracked change is reported,
  not judged: another agent may be working in the same tree.

## 8. How to add an animal

1. `Rigs/creatures/<id>/default/build.json`: `family`, `source` (a plan-view painting, nose
   south, on a flat ground), `cuts` and `legs` as `"auto"`, `world_scale` =
   `body_length x body_size_mod` (data/races.json) / nose-to-tail-base px.
2. `python -m tools.rigkit.creature_build <id> --sheet-only`, open
   `tools/rigkit/out/creatures/<id>/build.png`: check the key (magenta out, green = dropped
   shadow, numbered pockets), then pin the cuts, the leg pivots (at the hidden hip / shoulder)
   and, where the box flood leaks or a part is curved, `polys`.
3. Build without `--sheet-only`; `tree_pose export-fixture`; `tree_skin export-fixture`.
4. `creature_check`. A failing contact-slide or deform gate on an existing clip means this
   animal's painting cannot take that motion: tune the pack (`tune` sigma / ramp) first, the
   family clip only if every pack gains.
5. `creature_sheet <id>`; judge the x1 row, not the x3 row.

A new body plan (bird, snake) is a new family file plus its own clip folder; nothing in the
tools names a bone except `creature_build`'s quadruped label bands and frame measuring, which
is the part a new family replaces.

Horse (M1c) will need: the medial-axis tail cut (frames are already per-bone `{o, ax}`), a
pocket pin for the tail curl, `polys` for the forelegs beside the head, a decision on the mane
(it crosses the neck and chest bands), and small head turns until a layered under-paint exists.

## 9. What M1b must twin

- `rig_tree.gd` = `tree_pose.py`: `resolve`, `key_value`, `clip_time`, `sample`, `blend`,
  `add`, `mirror`, `fk`, `attach_point`, `phase_time`; parity against
  `creature_tree_fixture.json` (every list in it).
- The skin deform (`tree_skin.deform`) against `creature_skin_fixture.json`; the engine reads
  `mesh.json` as is (it never re-bakes weights). Draw the triangles in stored order (tier
  order), one shared vertex array.
- It reads only built files: `creature.json`, `body.png`, `mesh.json`,
  `Rigs/clips/quadruped/clips.json`, `Rigs/skeletons/quadruped.json`. Never `build.json`,
  never `src/`, never the `gait` block.
- `Rigs/creatures/.gdignore` hides the packs from Godot: M1b removes it (or loads the art
  another way) and commits the `.import` / `.uid` files that appear.
- `world_scale` is provisional (65 x 0.9 world px / 564 px = 0.104); M1b owns the rule.
- `hit_react`: the twist is scaled by `tw`, the push's x share, held to at least
  `ADD_TWIST_MIN` = 0.35 in size (`tree_pose.add`; the value is also in the tree fixture as
  `add_twist_min`): `tw = ux`, and when `|ux| < 0.35`, `tw = +0.35` if `ux >= 0` else `-0.35`.
  A hit straight from the front or the back twists a little, always the same way.
- **Walk playback follows ground speed.** The cycle is authored for `hints.stride_units` (1.1)
  units of ground: at the authored 0.8 s that is only about 13 world px a second on the wolf.
  M1b must advance the walk by distance, `cycles = distance_px / (stride_units * unit *
  world_scale)`, not by time, or the paws slide. (At 60 px/s the wolf steps 5.6 cycles a
  second, a trot's rate: if that looks frantic, a trot or run clip with a longer stride is the
  fix, not a slower clock.)
- Death: the clip only poses the body. M1b still applies the game's corpse treatment (tint,
  lower z, no hover outline) on the held last frame; do not rely on either alone.
- The engine needs no rule for the fore paws: the contact blend is in the baked weights.

## 10. Where the build left the judge's spec, and why

1. **Leg labels are polygons, not floods.** The wolf's fur strokes are as dark as its outline,
   so a flood through non-ink leaks into the trunk at any threshold tried (40..55). The four
   legs are traced in `build.json` `polys`; boxes and the flood stay for cleaner paintings.
2. **Contact pairs** (section 3). With the pure tree-neighbour filter the cells between paw and
   cheek folded into streaks in bite, walk and death. The bake now blends across such seams and
   G5 limits the slide there.
3. **Bite: the fore paws step.** The spec wanted every paw within 0.03 units while the mouth
   goes 0.30..0.60 units forward; with the paws painted against the cheeks that is the worst
   case for the seam. The hind paws stay planted (0.03); the fore paws stay planted through the
   crouch and step forward with the lunge (0.36 units, limit 0.40). After review the lunge was
   lengthened past the spec's range (mouth +0.86 units, gate 0.60..1.00): +0.50 did not read
   at game size.
4. **Bite scales the trunk across only.** An along scale slides the leg pivots by a
   pack-dependent amount, which would un-plant the paws differently on every animal.
5. **Death** was first built gentle (spine 15 degrees, head 10, hind legs 6..7) because larger
   values folded the flank; review failed it (it read as a live wolf turning). The rebuilt
   pose is far stronger than the draft and has no flipped triangle. What made that possible:
   the fold was only ever at the near hind paw, which is painted against the waist on the
   inside of the bend, so that leg is pulled 0.15 units toward the tail as it swings out; and
   the far hind leg tucks by `pos`, not by turning inward (an inward turn folds at 10 degrees).
   The fore paws leave the cheeks (slide 0.72 units), so death has its own gate limits
   (`HOLD_POSE`), and new G5 checks hold the settled pose apart from the live clips.
6. **Weight widths**: trunk sigma 0.40 (draft 0.30), head 0.18 (0.12), tail 0.22 (0.10..0.12)
   in the family; wolf legs 0.14 by `tune` (family 0.06). Narrower seams failed G7.
7. **Walk**: hips and chest phases were set from the leg phases (the hip of the reaching paw
   leads), and the hind stride centre sits 0.2 units behind the bind paw (`bias`) so the paw
   does not push into the flank ahead of it (at reach 0.42 with bias -0.1 three seam triangles
   flip). `waves` and `bias` are additions to the `gait` block. After review the reach went
   from 0.20 / 0.16 to 0.33 on all four paws (equal, so neither pair slides against the other).
8. **G4 alpha** is compared on fully solid pixels: the preview raster lays a soft edge pixel
   twice where a tier seam meets the silhouette.
9. **G10** also runs `anim_sheet --selftest`.
10. **Gate limits moved after review.** Contact slide 0.25 -> 0.45 and area ratio
    [0.4, 2.2] -> [0.2, 3.0] for live clips: the first numbers were the first clips' own
    values, and the larger steps were judged clean at 1.5x pack resolution before the limits
    moved. Flipped triangles are still never allowed, in any clip.
11. **`add` keeps a minimum twist** (0.35), where the spec scaled the twist by the push's x
    share alone.

## 11. Known flaws

- One sheet, no art under anything: a paw cannot really pass under the body. Steps are 6.4
  world px on an 85 px body; the paws alternate visibly at game size, but a longer stride
  needs painted legs under the body.
- The fore paws are dragged a little by the head (contact blend), and the cheek ruff shears
  slightly when the head turns.
- Death reads as a wolf collapsed with its legs thrown to one side, not as a true side view:
  the back is still up, the eyes are open and no belly shows. Where the near hind paw left the
  flank the trunk edge has no ink line (a small jag at pack resolution, not visible at game
  size). If more is wanted, the fix is a painted corpse sheet, not more tuning.
- The bite has no jaw: the head stretch on the strike stands in for it.
- Leg polygons and cuts were read by eye (about +-3 px on the ink lines).
- Idle is very quiet at game size.
- Clip numbers are tuned for the wolf; a family clip that fails a gate on the horse will need
  either pack `tune` or a clip change that both animals pass.
