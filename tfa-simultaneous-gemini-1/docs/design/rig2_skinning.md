# Rig2 skinning: how it is built

Status, 2026-12-07: **built, in both languages.** `tools/rigkit/skin.py` is the reference and `Characters/rig2/rig_skin.gd` its twin; a fixture test holds them together. All 104 packs with a label map carry the baked block. The engine's GPU bone skinning has been captured in a real renderer and equals `cpu` mode (section 8). The posed gate passes: 0 hard rows, 3 warnings (section 10).

It replaced the rigid arm cut-outs, joint patches and split garment pieces of the first animation wave. The arms, the shoulder region of the trunk and every soft garment are meshes whose vertices blend between frame transforms across shoulder, elbow and wrist. Head, hands, feet, held items, headwear, gloves, boots, back items and rigid plate stay rigid nodes bound to one frame.

Everything else about animation (clips, pose maths, animator, bridge, weapons) is in `docs/design/rig2_animation.md`.

## 1. Summary

| Question | Answer |
|---|---|
| Blend | Linear blend skinning (LBS) over `torso`, `upperarm_s`, `forearm_s`, `hand_s`. |
| Weights | One scalar field per pack, the chain coordinate `c` in 0..3, baked offline from the label map and stored in `race.json`. Body and garments both sample it. |
| Body topology | A rigid core (quad polygons, pixel-exact cuts) plus one skin mesh over the arms and shoulder bands, on a 12 px grid. |
| Garments | The item's own mesh, subdivided, fitted as in static mode, then weighted by sampling `c` at the fitted positions. |
| Draw order | Each mesh is clipped along two straight lines that lie in rigid zones (mid upper arm, mid forearm) into three tiers: trunk, upper, fore. |
| Engine | `Polygon2D` + `Skeleton2D` with seven flat `Bone2D` nodes whose `transform` is assigned from code. No `AnimationPlayer`. A `cpu` mode on the same data exists for tests and as a fallback. |
| Soft or rigid | `item.json` key `"skin"`: `soft`, `rigid` or `pieces`. |
| Block name | `race.json` key **`"skinning"`**. (`"skin"` in `race.json` is the skin colour ramp. `"skin"` in `item.json` is the soft / rigid switch.) |

## 2. Coordinates and names

Pack pixels, +Y down, as `pose.py`. `s` is `l` or `r`. `J_u`, `J_f`, `J_h` are the origins of `upperarm_s`, `forearm_s`, `hand_s`; `ax_x`, `lx_x`, `ly_x` the frame's axis and scales. `S(e0, e1, x)` is `core.smoothstep`.

## 3. The weight field

### 3.1 Chain coordinate

Each side has three joint ramps, each 0 on the body side of a joint and 1 beyond it: `g_sh`, `g_el`, `g_wr`. The bands never overlap, so they are stored as one number:

```
c = g_sh + g_el + g_wr            0 = trunk, 1 = upper arm, 2 = forearm, 3 = hand
g_sh = clamp(c, 0, 1)   g_el = clamp(c - 1, 0, 1)   g_wr = clamp(c - 2, 0, 1)
```

Weights of a vertex, over the four frames of its side:

```
W_torso = 1 - g_sh
W_upper = g_sh * (1 - g_el)
W_fore  = g_sh * g_el * (1 - g_wr)
W_hand  = g_sh * g_el * g_wr
```

Side of a vertex: `l` when `(p - torso.o) . torso.ax < 0`, else `r`.

### 3.2 Ramps inside the silhouette (offline, from `labels.png`)

Per side and joint:

- **Far labels**: shoulder `{upperarm_s, forearm_s, hand_s}`, elbow `{forearm_s, hand_s}`, wrist `{hand_s}`.
- **Seam set**: far-label pixels that touch the near label after a 7 px elliptical dilation of the near label. Near label: shoulder `body` alone (over-garment anatomy such as a tail coil along the arm is no seam); elbow `upperarm_s`; wrist `forearm_s`. If the arm does not touch the trunk at all (hair or a fin over the shoulder), the shoulder seam is taken against every non-arm label.
- **Signed distance** `sigma(p)` = Euclidean distance to the seam set, positive when the label nearest to `p` is a far label. Silhouette = pixels within `derive.PART_REACH` (6 px) of a label.
- **Ramp** `g = S(-b_in, +b_out, sigma)`.

Band half-widths in pack px (`skin._bands`):

| Joint | `b_in` (body side) | `b_out` (far side) |
|---|---|---|
| shoulder | `B_IN * ly_u`, `B_IN = 0.45` | `min(B_OUT * ly_u, 0.45 * lx_u)`, `B_OUT = 1.10` |
| elbow | `min(B_EL * ly_f, 0.30 * lx_u)`, `B_EL = 0.60` | `min(B_EL * ly_f, 0.30 * lx_f)` |
| wrist | `min(w, 0.60 * lx_f) + 4`, `w = min(B_WR * ly_f, 0.30 * lx_f) + B_WR * ly_f`, `B_WR = 0.45` | `-4` |

`g_el` and `g_wr` are 0 outside that side's arm labels.

**The wrist band lies wholly on the forearm** and is complete `WR_PAD = 4` px before the wrist seam. The open hand is a rigid cut-out that starts on the seam, so every mesh vertex at or beyond the cut must be exactly on the hand's transform, or a slit opens when the wrist bends.

**Short limbs.** If a limb's rigid zone between its two bands is under `FIT_RIGID = 8` px, the two bands on it are narrowed by 0.85 per step (at most 16 steps) until it fits.

What the field gives:

- **Trunk not dragged.** A trunk pixel has arm weight only within `b_in` of the seam itself.
- **Armpit.** The underside of the upper arm near the seam stretches between flank and arm instead of opening a hole.
- **Shoulder cap.** `b_out` is wider than `b_in`, so the whole deltoid lies inside the band and the foreshortening squash grows outward from the seam.

### 3.3 Hair, head and over-garment anatomy are left out of the field solve

The labels `face`, `hair` and `over_garment` (`skin.RIGID_LABELS`) are drawn rigid by their own overlays. For the field they are **outside the silhouette**:

- Where one of them lies against an arm (long hair or a wing under the upper arm, an ear or a horn over the shoulder, a tail coil), the arm's value runs on into it and fades, instead of dropping to 0 on the label boundary. A drop inside one mesh cell smears that cell into a spike when the arm turns and tears a sleeve whose hem lies over the hair.
- **Anchor.** What a head hides inboard of the shoulder joint is trunk. Those pixels are held at 0, so a big head of hair over narrow shoulders does not hand the hidden chest to the arms. Not within `max(b_in, ANCHOR_CLEAR = 24 px)` of the arm labels, so an arm never meets a 0 on its own edge.

### 3.4 Outside the silhouette

Garment vertices lie outside the painted body, so the field must exist there.

1. Downsample to the field grid (`FIELD_STEP = 8` px). The grid covers the pack rectangle grown by `FIELD_MARGIN = 64` px.
2. Harmonic extension: outside nodes start at the value of the nearest silhouette node, then 400 passes of a 3x3 box blur with silhouette nodes held fixed.
3. Fade: beyond `r = max(1.5 * ly_u, FADE_MIN = 48 px)` from the nearest silhouette node with `c > 0` the value is 0; between `0.5 r` and `r` it is multiplied by `1 - S(0.5 r, r, d)`. The floor keeps the fade from starting inside the first mesh cell.
4. Quantise: `round(c * 10000)` as unsigned 16 bit. Trunk nodes are exactly 0.

### 3.5 Sampling (both languages, identical)

```
fx = (x - x0) / step, fy = (y - y0) / step, clamped to [0, nx - 1] and [0, ny - 1]
i = min(floor(fx), nx - 2), j = min(floor(fy), ny - 2), bilinear over nodes (i..i+1, j..j+1)
c = that / 10000
```

`skin.sample_c(block, pts)` / `RigSkin.sample_c`; `skin.weights(frames, pts, c)` / `RigSkin.weights`.

### 3.6 Lift lines

Per side, two straight lines in bind space, both in zones where the arm is rigid:

```
upper line: points with (p - J_u) . ax_u = t_u,  t_u = (a + b) / 2
    a = max over shoulder-seam pixels of (q - J_u) . ax_u, plus b_out(shoulder)
    b = lx_u - b_in(elbow) - max over elbow-seam pixels of |(q - J_f) . ax_u|
fore line:  the same construction between the elbow and wrist bands
```

Tier of a point: 0 (trunk) unless it is beyond the upper line; then 1 (upper) unless it is also beyond the fore line; then 2 (fore).

## 4. Body topology

### 4.1 Rigid core plus skin mesh

The trunk outside the bands only ever takes the torso transform and needs pixel-exact cuts for the feet, the hands and the head's box. So the core stays as quads bound to `torso` and only the part that deforms is a mesh.

- **Grid.** x and y lines at multiples of `SKIN_STEP = 12` px, plus the head box's edges, plus lines along each wrist (below). A regular line within 2 px of a forced line is dropped. Every cell is wholly inside or outside the head's box.
- **Cells.** A cell is occupied when it holds a pixel of `body.png` with alpha above 8 outside the hand and foot cut-outs. `M0` = occupied cells with `c > 0` at any corner (these deform). `M` = `M0` plus a one-cell ring of occupied neighbours, which is rigid (`c = 0` at all corners) and exists only so no hairline opens between core and mesh.
- **Cuts.** In animated mode `Body` and `Bare` are cut by the `M0` cells (`mesh.core`, row runs; `core.cut_rects` / `RigFit.cut_rects`).
- **Textures.** Cells outside the head's box draw `body.png`; cells inside it draw `bare.png` from a twin node, so no hair or ear pixel is ever in a moving mesh.
- **Hidden shoulder.** Where hair or an ear lies over the root of the upper arm the label map has no skin, so the arm used to end in a notch under the head. `skin.shoulder_capsule` gives each upper arm a capsule from the joint to the elbow whose back and front edges are the 90th percentile (`CAPSULE_PCT`) of the upper-arm label's reach across the frame axis, measured on 10 to 50 % of the arm (`CAPSULE_SPAN`), each side on its own and never less than the frame's `ly`. Hair and face pixels inside the head box and inside that capsule count as occupied cells, and `build_race.bare_patch` paints the same area in `bare.png` (inpainted skin; pieces that do not survive an opening of `CAPSULE_OPEN = 9` px are left out, so no sliver floats under a horn).
- **Tiers.** Triangles are clipped along the lift lines (4.3) and ordered inside each tier by ascending mean `c`.

### 4.2 Rigid ends

| Part | How it attaches |
|---|---|
| Open hand | `Hand_s`, the pixel-exact cut-out bound to `hand_s`. The mesh keeps a `HAND_RIM = 3` px strip of the hand cut-out along the forearm's end, so it always reaches under the rigid hand. Grid lines run along the far edge of that strip and along both sides of the wrist, so no cell reaches further under the hand than the strip. |
| Fist, gloves | Bound to `hand_s` at z 16 to 19. `pose_check` counts palm-heel pixels showing outside the fist (`heel_px`). |
| Head | `Head` bound to `head`, z 20. Under it the core's `Bare` and the mesh's `bare.png` cells. |
| Feet | `Foot_s` cut-outs, translate only, under `TrunkOverFeet`. |
| Held items | Bound to `hand_s`. |

### 4.3 Clipping a mesh along a lift line

The same routine for the body mesh and for garments, in both languages, so index arrays match exactly:

1. `d_k` = signed distance of vertex k to the line, positive beyond it. `|d| < 1e-4` counts as positive.
2. Walk triangles in order. All three positive: beyond. None positive: before. Otherwise split.
3. A split makes one new vertex per crossed edge at `t = d_a / (d_a - d_b)`, shared between the two triangles on that edge and appended in creation order.
4. The lone corner and the two new vertices form one triangle; the other side is a quad split as `(p, q, r)`, `(p, r, s)`.
5. **Weights of new vertices are forced**: on the upper line `W_upper = 1`; on the fore line `W_fore = 1`. The line is then mapped by one affine, so it stays straight and every mesh agrees on where it is in every pose.

`skin.clip_tiers` / `RigSkin.clip_tiers`.

### 4.4 Loose hair locks (`low_hair`)

The `Head` overlay is static art drawn over everything. Hair painted sideways under the T-posed arms as a blob of its own (mephistkin_female's two hair wings) would lie on top of the arm as soon as the arm swings over it.

- **Rule** (`skin.loose_hair`): a connected piece of the head labels that does not hold the head frame's centre, has no face pixel, is at least 400 px, and has at least 40 px against an arm label.
- **Stored** as `skinning.low_hair` (`{"step": 2, "runs": ...}`, the cut-out form of `parts`), only on packs that have such a lock: mephistkin_female `default` and `legacy`, aedelf_female `legacy`.
- **Drawn** in animated mode as `HairLow`: the cells leave `Head` and `Hair` and are bound to the torso at the body's z, straight after `Body` and `Bare` and before the skin mesh, so they are under the arms and under every garment. On such a pack `Head` and `Hair` are `Polygon2D`, not `Sprite2D`.
- **`bare.png`** on those packs gets no skin rim round a loose lock (`build_race.bare_patch`); every other pack's `bare.png` is unchanged by the rule.

## 5. Garments

### 5.1 The `skin` key (`item.json`, optional)

| Value | Behaviour in animated mode |
|---|---|
| `soft` | Skinned by the body's field (5.2). One continuous cloth. |
| `rigid` | Whole item on the torso transform. A torso item is still clipped along the upper lift lines, and the part beyond them is drawn in the arm group: a pauldron or a strap overhang stays put and covers the arm sliding under it. |
| `pieces` | One rigid piece per frame with overlap (`RigCharacter._build_skinned_pieces`, `RigFit.skin_cells`). |

Default when the key is absent (`skin.skin_mode` / `RigSkin.skin_mode`): `soft` for a torso item with a skinned fit, `rigid` for everything else. Legs items and any skinned garment on a pack without a `skinning` block take the `pieces` path.

Set today: `breastplate` `rigid`, `legionnaires_armor` `soft`. Every other pack uses the default. No pack uses `pieces`. The same value is recorded in `tools/rigkit/items_td/<id>.json` and `gen_item install` copies it into `item.json` (a value outside `skin.SKIN_MODES` is an error).

### 5.2 Soft garment build (at `wear()`, once)

1. **Subdivide** the stored cell mesh `k x k`, `k = clamp(ceil(mesh.step * stretch / 18), 1, 4)`.
2. **Fit** with `core.fit_points` / `RigFit.fit_points`, unchanged. Static mode never subdivides.
3. **Weights**: `sample_c` at the fitted positions, then `weights`.
4. **Clip** along the lift lines and order each tier by ascending mean `c`.

Skin and cloth read the same field at the same pack positions, so a sleeve moves with the arm under it and a shirt's body and sleeves cannot separate. `skin.garment` / `RigSkin.garment`; cached per pack and item in `RigLibrary.garment_skin`.

## 6. Draw order in animated mode

Same-z siblings draw in tree order; `RigCharacter._order_arm_group` keeps the order.

| z | Nodes, in tree order |
|---|---|
| 0 | `Body`, `Bare`, `HairLow`, `SkinTrunk`, `SkinTrunkBare`, the soft arm tiers of an arm that is **behind the shoulder line**, `Foot_s` |
| 3 to 5 | legs items, feet items, `TrunkOverFeet` |
| 6 to 9 | each torso garment's tier 0 (`Item_<id>__t0`), at the slot z plus layer |
| 10 | `OverGarment`; upper tier: `SkinUpper_s`, `SkinUpperBare_s`, garment `__t1_s` by layer; fore tier: `SkinFore_s`, `SkinForeBare_s`, garment `__t2_s` by layer; then `Hand_s` |
| 11 and up | cape mantle, pack straps, held items, fist, gloves, head, head items |

- **Arm across the chest.** Beyond the upper lift line the arm and its sleeve are at z 10, over every torso garment.
- **Shoulder under the collar.** Inside the line, skin is at z 0 and each garment at its own layer.
- **Arm behind the shoulder line.** When `(elbow - shoulder) . front`, in upper-arm lengths, is below `ARM_BEHIND = -0.03`, that side's soft arm tiers drop to the body's z, under the trunk's garments. Without this a bare upper arm past a short sleeve lies on top of the sleeve's root and the shirt reads as torn open. `apply_pose` checks it every pose and reorders only on a change.

## 7. Data

### 7.1 `race.json`: the `skinning` block, derived

```json
"skinning": {
  "version": 1,
  "labels_sha": "<sha1 of labels.png>",
  "tune": {"b_in": 0.45, "b_out": 1.10, "b_el": 0.60, "b_wr": 0.45},
  "field": {"x0": -64, "y0": -64, "step": 8, "nx": 145, "ny": 62, "data": "<base64, nx*ny little-endian uint16, row-major>"},
  "mesh": {"xs": [0, 12, 24], "ys": [0, 12], "cells": [[i, j]], "core": [[j, i0, i1]]},
  "lift": {"l": {"upper": 96.4, "fore": 55.1}, "r": {"upper": 95.8, "fore": 54.7}},
  "low_hair": {"step": 2, "runs": []}
}
```

- `tune` is the per-pack knob, kept across rebuilds.
- `mesh.cells` is `M` in row-major order; `mesh.core` is `M0` as row runs.
- `low_hair` only on packs with a loose lock.
- `"skinning"` is in `core.DERIVED_KEYS` and `RigLibrary.DERIVED_KEYS`: a re-skin inherits it, a new build has its own.
- `anim` and then `skinning` are kept as the file's last keys (`build_race.tail_last`), including after `--skull` / `--eye` pins, so `--check` stays byte-stable.

Written by `python -m tools.rigkit.skin <race>[/<variant>] | --all`, and by `build_race` at the end of a rebuild. A pack without the block keeps its arms on the body and warns once.

### 7.2 Hand edits that feed the bake

- **Torso frame pins.** Four default packs have a hand-set torso frame with a larger back reach (`ly_neg`) so the trunk covers the shoulder: mephistkin_female, gnome_female, goblin_female (22.6), cerebrals_male (27.4). They are listed in `race.json` `pinned`.
- **Label fixes.** `labels.png` was relabelled by hand on mephistkin_female/default (1907 px, arm to hair) and gnome_female/default (2607 px, hair to skin under the cap). Each fix is now stored beside the pack as `labels_fix.png` (pack canvas, an opaque pixel is the label colour to write; its PNG text field `note` is the line recorded in `install.label_fixes`). `install_plan.install` applies it to the resampled label map before the frames are derived, so a re-install from the source painting gives a byte-identical `labels.png`. A new fix is saved with `python -m tools.rigkit.install_plan ... --save-label-fix "<note>"` after the hand edit.
- **Shoulder on the arm's midline** (`build_race.shoulders_on_midline`, packs with an `install` block only). `derive_frames` puts the shoulder joint at the centroid of the upper-arm / trunk label seam. Where the head hides the back of the arm's root that centroid lies in front of the arm, sleeves hang in front of the arm and a strip of skin shows behind them. When the joint lies more than `SHOULDER_OFF = 0.85` upper-arm half-thicknesses off a straight line fitted through the label's middle on 35 to 95 % of the arm (`SHOULDER_FIT`), the upper-arm frame is rebuilt from the point on that line; the torso frame is not touched and a hand pin still wins. Moved today: cerebrals_male, gnome_female, goblin_female, goblin_male, mephistkin_female (`default`). mephistkin_male (0.76) is under the threshold. `legacy` packs are excluded: on mephistkin_female/legacy the move cost fit-gate cover (0.95 to 0.77).

## 8. Engine

### 8.1 Node layout (animated mode, `bones`)

```
RigCharacter (Node2D)
  Skel (Skeleton2D)
    torso, upperarm_l, forearm_l, hand_l, upperarm_r, forearm_r, hand_r   (Bone2D, all direct children)
  Body, Bare, HairLow, Foot_s, Head, Hair, TrunkOverFeet, OverGarment, Hand_s, items ...  (rigid, bound)
  SkinTrunk, SkinTrunkBare, SkinUpper_s, SkinUpperBare_s, SkinFore_s, SkinForeBare_s      (Polygon2D, skinned)
  Item_<id>__t0, Item_<id>__t1_s, Item_<id>__t2_s                                         (Polygon2D, skinned; empty tiers not built)
```

- Each bone has rest = identity, so the skinning matrix is the bone's `transform`. Each pose assigns `bone.transform = posed affine` in node space.
- A skinned `Polygon2D` keeps an identity node transform. A vertex has at most two non-zero weights.
- `RigCharacter.skin_mode` (static): `"bones"` (default) or `"cpu"`. In `cpu` mode no skeleton is built and each pose writes `polygon = RigSkin.deform_plan(...)`.
- No track and no `AnimationPlayer` exists, and the bones are not nested, so the old rig's mixer bug cannot occur.

### 8.2 Engine truth (captured)

Headless Godot does not skin, so a headless test can only assert the arrays and transforms handed to the engine. The lead's windowed capture (`tests/rig2_capture`, pictures in `tools/rigkit/out/anim/engine/rig_*.png`) draws each pose in `bones` mode on the top row and `cpu` mode on the bottom row. **GPU bone skinning draws correctly and equals `cpu` mode**: over the three weapon-free columns of all 15 sheets, 1 pixel of 2.8 million differs by more than 8 of 255 between the rows. Non-uniform scale and skew on a `Bone2D` are skinned as assigned.

Those captures predate the `low_hair` change; `HairLow` has not been seen in a renderer.

### 8.3 Reference maths

```
skin.deform(affines, verts, side, W) -> verts'      v' = sum over the 4 frames of the vertex's side of W_i * M_i(v)
RigSkin.deform(...) / RigSkin.deform_plan(plan, xforms)
```

Python computes in float64, GDScript in float32; the fixture tolerance is 0.02 px.

## 9. Why linear blend

- It is the only blend `Polygon2D` skinning does.
- **Flipped triangles are expected and are a warning, not a failure.** LBS folds the front of the shoulder band over itself whenever the upper arm hangs (rest: a 78 degree turn across the band), on every race: all 1040 `pose_check` rows have folded body triangles. It reads as the arm lying over the chest. `pose_check` warns when a row's body count is over `FLIP_WARN = 160` (no row is today), so a change in band widths can be compared.
- An elbow bent past about 120 degrees thins (thrust wind-up). The cure is data: widen `b_el` in `tune`, or cap the forearm rotation in the clip.

## 10. Tests and gates

**Python**

| Command | Proves |
|---|---|
| `python -m tools.rigkit.skin --check [targets]` | block present, version and `labels_sha` current, byte-stable on re-run, field 0 at the torso origin, 1 and 2 on the lift lines, reaches 3, no empty body tier, shoulder seam within 1.5 `ly` of the joint **measured along the arm axis** (it was total distance until the midline rule; the largest value today is 0.76). 104 packs ok |
| `python -m tools.rigkit.anim_parts --check` | the older arm cut-outs are current. 104 packs ok |
| `python -m tools.rigkit.skin export-fixture` | writes `tests/fixtures/rig2_skin_fixture.json` (8 races x 8 poses, 3 items on each race) |
| `python -m tools.rigkit.pose_check` | the posed gate, below. About 20 minutes |
| `python -m tools.rigkit.anim_sheet --skin-look / --skin-joints / --skin-gifs` | the pictures |

**`pose_check`** draws 52 default races x 5 poses (rest, swing wind-up and hit, thrust wind-up and hit) x 4 outfits (bare, shirt, robes, plate; each with a longsword) and writes `tools/rigkit/out/anim/pose_check.json` (version 3) and `.csv`.

| Column | Meaning | Gate |
|---|---|---|
| `hole_px` | thin enclosed gaps at the posed shoulders and elbows, minus the same count at bind. **Counted only on pixels that are see-through in the finished picture** (a gap under the head is not seen). Not counted when present at bind (below) | hard above `HOLE_MAX = 30` |
| `hole_bind_bg_px`, `hole_all_px` | the pixels the present-at-bind rule left out; the count without the rule | reported |
| `skin_through_px` | visible skin-mesh pixels that a soft garment covered at bind | hard above `SKIN_MAX = 40` at rest, swing hit, thrust hit; a warning at the two wind-ups |
| `head_uncovered_px` | head-label pixels that `Body`, `Bare` and `Head` do not cover at bind | hard above 1 % of the head label |
| `flipped_tris`, `flipped_body_tris` | folded triangles | warning above `FLIP_WARN = 160` (body) |
| `max_stretch`, `slit_px`, `heel_px`, `arm_over_head_px`, `hand_outside` | | reported |

**Present at bind.** A gap pixel does not count when the body's skin mesh covers it with a texel that is background in `body.png`. Mesh cells straddle the painted outline, so every arm carries a rim of the painting's own background; where a hanging arm lies against the flank the sliver between them is that rim, an opening the painting has, not a torn surface. A pixel no skin triangle covers, or one whose texel the painting had paint on, still counts. `HOLE_MAX` is unchanged.

**Result, 2026-12-07 (1040 rows): 0 hard failures, 3 warnings.** Before the shoulder capsule and the midline rule: 9 hard, 3 warnings.

| Measure | Before | After |
|---|---|---|
| hard rows | 9 (elf plate x4, 34 to 41 hole px; orc_female plate x5, 63 to 66) | 0 (elf 0; orc_female 0 to 1) |
| rows with holes; `hole_px` sum; max | 88; 667; 66 | 55; 92; 4 |
| rows reclassified as present at bind | 3 | 0 |
| warnings | sahuagin_male shirt 99 and robes 55, sobruaro_male shirt 47 skin px, thrust wind-up | the same three |
| `slit_px` sum; max | 10207; 108 | 9374; 95 |

Worse after, all under their gates: mephistkin_female `flipped_body_tris` 53 to 138 (warning at 160), `max_stretch` 2.5 to 12.05 and shirt `slit_px` at rest 0 to 36; `skin_through_px` at thrust wind-up in a shirt 0 to 9 (gnome_female) and 0 to 7 (goblin_female); `arm_over_head_px` rows 193 to 257 (the moved shoulders sit under the head). The fit gate (`check.py`) changed on one row: goblin_female dark_robes WARN to ok.

Pictures: `tools/rigkit/out/anim/skin_fix3_before_after.jpg` (this change, 3x and 2x), and the older `skin_fix2_remaining.jpg`, `skin_fix2_present_at_bind.jpg`, `skin_fix2_before_after.jpg`.

**Godot, headless**

| Test | Proves |
|---|---|
| `tests/rig2_skin_test` | `RigSkin` against the fixture: `sample_c`, body mesh vertices, weights and triangle lists per tier (exact), `deform` at 8 poses per race, garments, `arms_behind`; then the same comparisons on deliberately broken data, which must fail |
| `tests/rig2_posed_test` | the node set and tree order of section 6; `Skel` has 7 flat bones; each bone carries its frame's posed affine; sum of weight x bone transform x vertex equals the fixture; `cpu` mode vertices equal the fixture; `rigid` and `pieces` items; `HairLow`; wear and remove mid-pose; a pack with no block keeps its arms |
| `tests/rig2_parity_test` | static mode identical |
| `tests/rig2_bench` | 60 dressed characters, script ms per frame, `bones` and `cpu`; numbers in `rig2_animation.md` section 9 |

## 11. What is left of the first wave

| Item | State |
|---|---|
| `Arm_upper_s`, `Arm_fore_s`, `Joint_shoulder_s`, `Joint_elbow_s` nodes | gone from `RigCharacter`; `rig2_posed_test` asserts none is left |
| `parts.upperarm_s`, `parts.forearm_s`, `parts.shoulder_s`, `parts.elbow_s`, `anim.cap`, `anim_parts.py` | still written to every pack; read only by `anim_sheet --cutout` (the before picture). `skin.py` uses `anim_parts`' label helpers and `labels_sha` |
| `Item_<id>__<frame>` pieces, `RigFit.skin_cells` | the `pieces` path only |
| `pose.fk` returning `shoulder_s`, `elbow_s` | still returned; nothing draws with them |

## 12. Constants

| Name | Value | Where |
|---|---|---|
| `B_IN`, `B_OUT`, `B_EL`, `B_WR` | 0.45, 1.10, 0.60, 0.45 | `skin.DEFAULT_TUNE`; per pack in `skinning.tune` |
| band length clamps | 0.45 `lx_u` (shoulder out), 0.30 of the limb (elbow, wrist) | `skin.py` |
| `WR_PAD`, `HAND_RIM`, `WRIST_LOOK` | 4, 3, 6 px | `skin.py` |
| `FIT_RIGID`, `MIN_RIGID`, shrink step | 8 px, 4 px, 0.85 | `skin.py` |
| `FIELD_STEP`, `FIELD_MARGIN` | 8 px, 64 px | `skin.py`; stored in the block |
| `R_EXT`, `FADE_MIN`, `ANCHOR_CLEAR` | 1.5 `ly_u`, 48 px, 24 px | `skin.py` |
| harmonic passes | 400 | `skin.py` |
| `C_SCALE` | 10000 | both |
| `SKIN_STEP` | 12 px | `skin.py`; the lines are stored |
| `GARMENT_CELL`, max `k` | 18 px, 4 | both |
| `ARM_BEHIND` | -0.03 upper-arm lengths | both (`anim_sheet`, `RigSkin`) |
| `LOW_HAIR_MIN`, `LOW_HAIR_TOUCH`, `LOW_HAIR_GROW`, `LOW_HAIR_STEP` | 400 px, 40 px, 3 px, 2 px | `skin.py` |
| `CAPSULE_SPAN`, `CAPSULE_PCT` | 0.10 to 0.50 of the upper arm, 90th percentile | `skin.py` |
| `CAPSULE_OPEN` | 9 px | `build_race.py` |
| `SHOULDER_OFF`, `SHOULDER_FIT` | 0.85 half-thicknesses, 0.35 to 0.95 of the arm | `build_race.py` |
| clip epsilon | 1e-4 px | both |
| fixture tolerance | 0.02 px | tests |

## 13. What is not done

- **Shoulder tip at thrust wind-up in robes, elf and orc_female** (seen at 3x only). The capsule and the midline rule do not touch it.
- **gnome_female, thrust wind-up**: a pale strip of upper arm, 1 to 2 game px, still shows between the cap's rim and the sleeve on the sword side.
- **mephistkin_female**: a thin dark stroke about 9 game px long beside the left sleeve (one clipped vertex on the upper lift line, forced `c = 1` beside a hair-wing ring cell at 0.65; this is the `max_stretch` 12.05).
- **mephistkin_male** has the same off-midline shoulder at 0.76, under `SHOULDER_OFF`, and was left alone; `legacy` packs are excluded from the rule.
- **Sleeveless plate on cerebrals_male** now shows a rounded bare shoulder where the spike was; its top outline is slightly jagged at 3x.
- **Seen at 3x and not addressed**: serrated upper arm (goblin_female), shoulder outline clipped under the elf ear, breastplate square notch (halfling_male, goatmen_female), bright hem line under robe sleeves, floating contour strokes at thrust wind-up, elbow wedge at `strike_end`, foot spike at walk 0.60, palm-heel nub, lumpy shoulder at rest.
- **`legacy` packs are untuned**: they carry the block, but `pose_check` runs on `default` only and nobody has looked at them posed.
- **`HairLow`, the shoulder capsule and the moved shoulders have not been seen in a renderer** (8.2); everything here was checked headless and in the Python reference.
- **The first-wave cut-out data** is still in every pack (section 11); deleting it is one change once the before picture is no longer wanted.
