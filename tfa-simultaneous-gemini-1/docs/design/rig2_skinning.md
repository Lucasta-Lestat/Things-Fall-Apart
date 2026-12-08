# Rig2 skinning: how it is built

Status, 2026-12-07: **built, in both languages.** `tools/rigkit/skin.py` is the reference and `Characters/rig2/rig_skin.gd` its twin; a fixture test holds them together. All 104 packs with a label map carry the baked block. The engine's GPU bone skinning has been captured in a real renderer and equals `cpu` mode (section 8). The posed gate passes: 0 hard rows, 3 warnings (section 10). Latest change: the sleeve-side rule and the sleeve sweep (7.2, section 10).

It replaced the rigid arm cut-outs, joint patches and split garment pieces of the first animation wave. The arms, the shoulder region of the trunk and every soft garment are meshes whose vertices blend between frame transforms across shoulder, elbow and wrist. Head, hands, feet, held items, headwear, gloves, boots, back items and rigid plate stay rigid nodes bound to one frame.

Everything else about animation (clips, pose maths, animator, bridge, weapons) is in `docs/design/rig2_animation.md`.

## 1. Summary

| Question | Answer |
|---|---|
| Blend | Linear blend skinning (LBS) over `torso`, `upperarm_s`, `forearm_s`, `hand_s`, except across the shoulder band, which blends along a chain of in-between frames that turn with the arm (section 9.1). |
| Weights | One scalar field per pack, the chain coordinate `c` in 0..3, baked offline from the label map and stored in `race.json`. Body and garments both sample it. |
| Body topology | A rigid core (quad polygons, pixel-exact cuts) plus one skin mesh over the arms and shoulder bands, on a 12 px grid. |
| Garments | The item's own mesh, subdivided, fitted as in static mode, then weighted by sampling `c` at the fitted positions. |
| Draw order | Each mesh is clipped along two straight lines that lie in rigid zones (mid upper arm, mid forearm) into three tiers: trunk, upper, fore. |
| Engine | `Polygon2D` + `Skeleton2D` with thirteen flat `Bone2D` nodes (the seven frames and the shoulder band's six in-betweens) whose `transform` is assigned from code. No `AnimationPlayer`. A `cpu` mode on the same data exists for tests and as a fallback. |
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
3. Fade: beyond `r = max(1.5 * ly_u, FADE_MIN = 48 px)` (and at least 1.5 times a widened sleeve side, 7.2) from the nearest silhouette node with `c > 0` the value is 0; between `0.5 r` and `r` it is multiplied by `1 - S(0.5 r, r, d)`. The floor keeps the fade from starting inside the first mesh cell.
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
- **Hidden shoulder.** Where hair or an ear lies over the root of the upper arm the label map has no skin, so the arm used to end in a notch under the head. `skin.shoulder_capsule` gives each upper arm a capsule from the joint to the elbow whose back and front edges are the 90th percentile (`CAPSULE_PCT`) of the upper-arm label's reach across the frame axis, measured on 10 to 50 % of the arm (`CAPSULE_SPAN`), each side on its own and never less than the frame's `ly`. Hair and face pixels inside the head box and inside that capsule count as occupied cells, and `build_race.bare_patch` paints the same area in `bare.png` (inpainted skin; pieces that do not survive an opening of `CAPSULE_OPEN = 9` px are left out, so no sliver floats under a horn). A loose lock (4.4) is never part of the capsule: it hides nothing, the arm is drawn over it, so skin invented on it is in plain view. Before that rule mephistkin_female's capsule (front edge at the 90th percentile of an armpit web 1.85 half-thicknesses deep) ran out along her hair wings and the mesh carried a flat flap of body skin there, 117 game px squared in view at swing wind-up; 4 now (section 10).
- **Tiers.** Triangles are clipped along the lift lines (4.3) and ordered inside each tier by ascending mean `c`.

### 4.2 Rigid ends

| Part | How it attaches |
|---|---|
| Open hand | `Hand_s`, the pixel-exact cut-out bound to `hand_s`. The mesh keeps a `HAND_RIM = 3` px strip of the hand cut-out along the forearm's end, so it always reaches under the rigid hand. Grid lines run along the far edge of that strip and along both sides of the wrist, so no cell reaches further under the hand than the strip. |
| Fist, gloves | Bound to `hand_s` at z 16 to 19. `pose_check` counts palm-heel pixels showing outside the fist (`heel_px`). |
| Head | `Head` bound to `head`, z 20. Under it the core's `Bare` and the mesh's `bare.png` cells. |
| Feet | `Foot_s` cut-outs, translate only, under `TrunkOverFeet` and `SkinShoulder`. |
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

The `Head` overlay is static art drawn over everything. Hair painted sideways under the T-posed arms as a blob of its own (the two hair wings of mephistkin_female's earlier art, still on mephistkin_female/legacy) would lie on top of the arm as soon as the arm swings over it.

- **Rule** (`skin.loose_hair`): a connected piece of the head labels that does not hold the head frame's centre, has no face pixel, is at least 400 px, and has at least 40 px against an arm label.
- **Stored** as `skinning.low_hair` (`{"step": 2, "runs": ...}`, the cut-out form of `parts`), only on packs that have such a lock: mephistkin_female `legacy` (196 cells) and aedelf_female `legacy` (65). No `default` pack has one: mephistkin_female/default lost hers with the hair3_4 art (2026-12-07), whose hair is one mass joined to the head. The engine path is kept under test on mephistkin_female/legacy (`skin.py` `FIXTURE_RACES` carries it as the fixture key `mephistkin_female/legacy`; `rig2_skin_test` and `rig2_posed_test` check its `HairLow`).
- **Drawn** in animated mode as `HairLow`: the cells leave `Head` and `Hair` and are bound to the torso at the body's z, straight after `Body` and `Bare` and before the skin mesh, so they are under the arms and under every garment. On such a pack `Head` and `Hair` are `Polygon2D`, not `Sprite2D`.
- **`bare.png`** on those packs gets no skin rim round a loose lock (`build_race.bare_patch`); every other pack's `bare.png` is unchanged by the rule. The shoulder capsule (4.1) leaves loose locks out as well.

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
| 0 | `Body`, `Bare`, `HairLow`, `SkinTrunkBare`, `SkinTrunk` (tier 0's triangles with no arm weight), `Foot_s` |
| 3, 4 | legs items, feet items |
| 5 | `TrunkOverFeet`, `SkinShoulderBare`, `SkinShoulder` (tier 0's arm-weighted triangles, `lift` flags: the shoulder band moves with the arm and draws over feet items), the soft arm tiers of an arm that is **behind the shoulder line** |
| 6 to 9 | each torso garment's tier 0 (`Item_<id>__t0`), at the slot z plus layer |
| 10 | `OverGarment`; upper tier: `SkinUpper_s`, `SkinUpperBare_s`, garment `__t1_s` by layer; fore tier: `SkinFore_s`, `SkinForeBare_s`, garment `__t2_s` by layer; then `Hand_s` |
| 11 and up | cape mantle, pack straps, held items, fist, gloves, head, head items |

- **Arm across the chest.** Beyond the upper lift line the arm and its sleeve are at z 10, over every torso garment.
- **Shoulder under the collar.** Inside the line, skin is at z 0 (the shoulder band at 5) and each garment at its own layer (6 and up).
- **Arm across the legs.** The shoulder band (`SkinShoulder`) and every arm tier are above the feet items (z 4), so a boot never covers an arm swung across the legs.
- **Arm behind the shoulder line.** When `(elbow - shoulder) . front`, in upper-arm lengths, is below `ARM_BEHIND = -0.03`, that side's soft arm tiers drop to `trunk_over_feet`'s z (5), after `SkinShoulder`, under the trunk's garments. Without this a bare upper arm past a short sleeve lies on top of the sleeve's root and the shirt reads as torn open. `apply_pose` checks it every pose and reorders only on a change.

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

- **Torso frame pins.** Four default packs have a hand-set torso frame with a larger back reach (`ly_neg`) so the trunk covers the shoulder: mephistkin_female, gnome_female, goblin_female (38.2), cerebrals_male (27.4). They are listed in `race.json` `pinned`. **A pin stores the whole frame, not only the back reach, so it goes stale when the label map changes.** goblin_female's was written at 49455f90 from the label map of that day (origin 497.92, 144.52; axis tilted 5.3 degrees; `lx` 142.71: the frame between a left shoulder and a right shoulder that sat 26 px lower and 28 px further in, because the right upper-arm label ran into the trunk). The skin-fix-5 label fix made the arms mirror images, but the pin kept every garment's trunk 14 px left of the body's middle, tilted, and ending 24 px inboard of the right shoulder joint. Skin-fix-6 re-pinned it to the frame `derive_frames` gives today (origin 512.09, 131.21; axis 1.0, -0.001; `lx` 156.273; `ly` 125.781) with a hand-set back reach of 38.2 px, the back scale of her sleeves (below), so the trunk's back edge is level with the sleeve root's. The other three pins equal their derived frames in everything but `ly_neg` (checked).
- **Label fixes.** `labels.png` was relabelled by hand on mephistkin_female/default (1078 px, arm to hair: the hair locks on the shoulder tops; re-done 2026-12-07 for the hair3_4 art installed from `hair3_4_eyes.png`, replacing the 1907 px fix of the earlier painting; notes in `tools/rigkit/races_td/mephistkin_female.json`) and gnome_female/default (2607 px, hair to skin under the cap). Each fix is now stored beside the pack as `labels_fix.png` (pack canvas, an opaque pixel is the label colour to write; its PNG text field `note` is the line recorded in `install.label_fixes`). `install_plan.install` applies it to the resampled label map before the frames are derived, so a re-install from the source painting gives a byte-identical `labels.png`. A new fix is saved with `python -m tools.rigkit.install_plan ... --save-label-fix "<note>"` after the hand edit; the command now also works where the unpatched map needs the shoulder fallback, and it refuses to save a fix that does not reproduce `labels.png` when applied. goblin_female/default has a third fix (905 px): the moved shoulder cut had given the trunk's right shoulder lump to the upper-arm label (everything of that label below the arm's lower edge, y >= 133), so the right arm measured 2.64 half-thicknesses deep, the midline joint sat 22.5 px out of line with the left one and the sleeve rule cut a very deep right sleeve. Relabelled trunk, as the left side already was; the right frame is now the mirror of the left (`ly` 23.1, no widening). A re-install from the plan directory gives `labels.png`, `body.png`, `bare.png`, `head.png` and `trunk.png` byte for byte.
- **Sleeve side** (`build_race.sleeve_reach`, packs with an `install` block only, after the midline rule). A sleeve is fitted across the arm by the upper-arm frame's across scale, which `derive.py` sets to the label's mean half-thickness. Over the 52 default packs the arm's root reaches 0.99 of that in front of the axis (median; nine sides in ten under 1.26), and the sleeves in `Rigs/items` reach 1.05 to 1.16 in front. Where the painted root is much deeper in front (an armpit web under a big head, a thick arm), the cloth covered the back of the arm only and the front of the root showed as a strip of skin under the sleeve when the arm swung out from under the head. When the front reach (the `shoulder_capsule` measure: `CAPSULE_PCT` percentile on `CAPSULE_SPAN`) is over `SLEEVE_FIT = 1.15` across scales, the frame's front side gets `reach / SLEEVE_FIT`, stored as `ly` or `ly_neg`, whichever faces the trunk's front. Widened today: cerebrals_male (1.95, 1.98), gnome_female (1.77, 1.78), mephistkin_female (back side, see `shoulder_joint` below), quadrelf_female (1.41, 1.47), human_undead_male (1.27, 1.29), vampire_female (1.24, 1.24), half_elf_female (1.16, 1.17), newt_female r (1.15). Only the garment fit reads the wider side (`core.frame_local`, `RigFit`, both already generic over `ly_neg`). Everything that measures the limb reads `core.half(frame)`, the smaller of the two: joint bands, the capsule, cut-out radii, `pose_check`'s hole reach. One exception: the field's fade radius (3.4) is at least `R_EXT` times the widest sleeve side on such a pack, so the field is whole under the wider hem.
- **Shoulder on the arm's midline** (`build_race.shoulders_on_midline`, packs with an `install` block only). `derive_frames` puts the shoulder joint at the centroid of the upper-arm / trunk label seam. Where the head hides the back of the arm's root that centroid lies in front of the arm, sleeves hang in front of the arm and a strip of skin shows behind them. When the joint lies more than `SHOULDER_OFF = 0.85` upper-arm half-thicknesses off a straight line fitted through the label's middle on 35 to 95 % of the arm (`SHOULDER_FIT`), the upper-arm frame is rebuilt from the point on that line; the torso frame is not touched and a hand pin still wins. Moved today: cerebrals_male, gnome_female, goblin_male (`default`); mephistkin_female was moved until skin-fix-5 and goblin_female until skin-fix-6, and both now opt out (below). mephistkin_male (0.76) is under the threshold. `legacy` packs are excluded: on mephistkin_female/legacy the move cost fit-gate cover (0.95 to 0.77).
- **`shoulder_joint: "seam"`** (`race.json`, hand-set, kept across a re-install; `build_race.SHOULDER_MODES`). Opts one pack out of the midline rule. Set on mephistkin_female/default and, since skin-fix-6, goblin_female/default (her paragraph is at the end of this bullet). The midline point is geometrically right for her too, but it lies beside her horn, outside the trunk's silhouette, so the sleeve cap drew as a piece of cloth on its own beside the horn (shirt at rest: three visible pieces, 282 + 63 + 37 game px squared, against one piece of 533 at 49455f90). With the joint on the seam the back of the arm's root is bare instead, so on such a pack `sleeve_reach(back=True)` widens the BACK side of the upper-arm frame by the same measure and the same `SLEEVE_FIT` (l 1.82 to 57.5 px, r 1.75 to 53.8 px); the front side is not widened because her seam joint already lies on the arm's front edge. Shirt at rest and walking is one piece again (632 and 647). **This is a hand decision, not a derived rule.** No measure taken from the label map separates her from the four packs that keep the midline joint (tried: the joint's place in the torso frame, how much of a disc round the joint the head covers, cover of the arm's stub at rest, distance to the skull, size of the move). cerebrals_male has the same detached sleeve caps at rest (32 and 31 game px squared in a shirt) and keeps the midline joint, because the seam joint gives it, gnome_female and goblin_male wings of cloth beside the head, which is worse. Back reach over `SLEEVE_FIT` is the common case (84 of 104 sides, median 1.32), so the back side is not widened without the key. **goblin_female/default** (skin-fix-6): her midline joints lie under the ears (y 109), so at rest and walking each sleeve was a small cap beyond the ear tip with the ear between it and the collar (shirt at rest: 138 + 12 game px squared). With the joint on the seam (355.81, 131.39 and 668.36, 131.03, mirror images since the label fix) the sleeve root lies below the ear, where 49455f90 had it, and the back side is widened as on mephistkin_female (l 1.86 to 38.2 px, r 1.84 to 37.6 px). One piece at rest and at walk (215 and 216 game px squared; 49455f90: 160). The reason she was on the midline was the right arm's label fault, which the label fix removed: the sleeve sweep's worst pose is 0.1 (shirt) and 0.7 / 0.8 (robes) game px squared with the seam joint.

## 8. Engine

### 8.1 Node layout (animated mode, `bones`)

```
RigCharacter (Node2D)
  Skel (Skeleton2D)
    torso, upperarm_l, forearm_l, hand_l, upperarm_r, forearm_r, hand_r   (Bone2D, all direct children)
    shoulder_q1_l .. shoulder_q3_l, shoulder_q1_r .. shoulder_q3_r       (Bone2D: the shoulder band's in-betweens, 9.1)
  Body, Bare, HairLow, Foot_s, Head, Hair, TrunkOverFeet, OverGarment, Hand_s, items ...  (rigid, bound)
  SkinTrunkBare, SkinTrunk, SkinShoulderBare, SkinShoulder (after TrunkOverFeet),
  SkinUpper_s, SkinUpperBare_s, SkinFore_s, SkinForeBare_s                                (Polygon2D, skinned)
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
skin.deform(affines, verts, side, W, joints) -> verts'   v' = sum over the 4 frames of the vertex's side of W_i * M_i(v),
                                                         shoulder band: along the SHOULDER_STEPS chain (9.1)
RigSkin.deform(..., joints) / RigSkin.plan(..., joints) / RigSkin.deform_plan(plan, xforms)
RigSkin.joints(frames), skin.joints(frames)              the bind shoulder joints (pack px; node space = minus origin)
```

Python computes in float64, GDScript in float32; the fixture tolerance is 0.02 px.

## 9. Why linear blend

- It is the only blend `Polygon2D` skinning does.
- **Flipped triangles are expected and are a warning, not a failure.** LBS folds the front of the shoulder band over itself whenever the upper arm hangs (rest: a 78 degree turn across the band), on every race: all 1040 `pose_check` rows have folded body triangles. It reads as the arm lying over the chest. `pose_check` warns when a row's body count is over `FLIP_WARN = 160` (no row is today), so a change in band widths can be compared.
- An elbow bent past about 120 degrees thins (thrust wind-up). The cure is data: widen `b_el` in `tune`, or cap the forearm rotation in the clip.

### 9.1 The shoulder band turns through in-between frames

Plain LBS of two frames turned by an angle `phi` puts a vertex of weight 1/2 at `cos(phi / 2)` of its distance from the joint. At the rest pose (`phi` 74, 78 before the 2026-12-08 relaxed hang) that is 0.80, which reads as the arm lying over the chest. The two-handed stance and attacks (`guard_2h`, `swing_2h`, `thrust_2h`) and `bow_draw` solve the off arm onto the grip and fold it across the chest by 180 to 200 degrees on short-armed races (dwarf_male `guard_2h`: -191; halfling, dwarves, human at `thrust_2h` wind-up): there the middle of the band collapses onto the joint, the shoulder's outer side ends at the joint and its painted outline folds through the band. It reads as the arm torn off at the shoulder (the user's "the dwarf's arm dislocates at his shoulder"). The fold arrived with the two-handed clips (ca455f4a); the field, the weights and the race data were not at fault.

So a shoulder-band vertex (torso and upper-arm weight both non-zero) is blended along a chain of `SHOULDER_STEPS + 1 = 5` frames: torso, three in-betweens, upper arm. A vertex with upper-arm weight `w` blends between steps `floor(4 w)` and the next. Step `k` (f = k / 4) is the torso turned by `f * phi` about the bind shoulder joint, its stretch (torso scale, arm foreshortening, each de-rotated) mixed linearly and scaled by `rho = |(1 - f) + f e^(i phi)|`, the shrink plain LBS gives at that weight, floored at `SHOULDER_RHO_MIN = 0.5`. Up to a turn of about 120 degrees the floor never acts and the band moves as with plain LBS (rest, swing and thrust: within 6 pack px, about 1 game px); past it the band's middle keeps half its size and turns the way the arm went instead of collapsing. Without the floor (a pure turn) the band kept its full size and swung out into flat "wings" beside the head on every race at the two-handed stance; half is the look of a shoulder cap round a folded arm.

The in-betweens are made per pose from `torso`, `upperarm_s` and fk's `shoulder_s` frame (the torso turned by half the arm's turn, the same frame the cut-out joint patches use): the turn is read off `shoulder_s`, so an arm unwrapped past 180 degrees turns its band the way the arm went. A pose without `shoulder_s` gets in-betweens on the straight blend, which is plain LBS. Data and weights are unchanged. In `bones` mode the in-betweens are six more bones (`shoulder_q1_s` .. `shoulder_q3_s`) posed in `RigCharacter._apply_px`; in `cpu` mode `deform_plan` makes them.

Gate: `pose_check`'s shoulder band pass (every race, every sampled frame of the stance, the two-handed clips, `bow_draw` and the one-handed set): the band's middle must keep `BAND_MIN = 0.35` of its bind size. With plain LBS every race fails (dwarf_male 0.13, human 0.11, orc 0.18); with the chain every race is about 0.45. `rig2_skin_test` checks the engine twin at the fixture's `arms_across` pose (both upper arms past 180) and that plain LBS misses the fixture there.

## 10. Tests and gates

**Python**

| Command | Proves |
|---|---|
| `python -m tools.rigkit.skin --check [targets]` | block present, version and `labels_sha` current, byte-stable on re-run, field 0 at the torso origin, 1 and 2 on the lift lines, reaches 3, no empty body tier, shoulder seam within 1.5 `ly` of the joint **measured along the arm axis** (it was total distance until the midline rule; the largest value today is 0.76; see "The seam measure" below). 104 packs ok |
| `python -m tools.rigkit.anim_parts --check` | the older arm cut-outs are current. 104 packs ok |
| `python -m tools.rigkit.skin export-fixture` | writes `tests/fixtures/rig2_skin_fixture.json` (9 races x 8 poses: the 8 default packs of `FIXTURE_RACES` and mephistkin_female/legacy; 3 items on each default pack) |
| `python -m tools.rigkit.pose_check` | the posed gate, below. About 20 minutes |
| `python -m tools.rigkit.sleeve_check` | the sleeve sweep, below. Reported only. About 25 minutes on 14 processes |
| `python -m tools.rigkit.anim_sheet --skin-look / --skin-joints / --skin-gifs` | the pictures |

**`pose_check`** draws 52 default races x 5 poses (rest, swing wind-up and hit, thrust wind-up and hit) x 4 outfits (bare, shirt, robes, plate; each with a longsword) and writes `tools/rigkit/out/anim/pose_check.json` (version 3) and `.csv`.

| Column | Meaning | Gate |
|---|---|---|
| `hole_px` | thin enclosed gaps at the posed shoulders and elbows, minus the same count at bind. **Counted only on pixels that are see-through in the finished picture** (a gap under the head is not seen). Not counted when present at bind (below) | hard above `HOLE_MAX = 30` |
| `hole_bind_bg_px`, `hole_all_px` | the pixels the present-at-bind rule left out; the count without the rule | reported |
| `skin_through_px` | visible skin-mesh pixels that a soft garment covered at bind; a pixel of skin drawn at `trunk_over_feet`'s z after `TrunkOverFeet` (`SkinShoulder`, an arm tier behind the shoulder) does not count where `TrunkOverFeet` itself is opaque, since in the order before the shoulder band was lifted that pixel showed `TrunkOverFeet`'s painted bind body (`pose_check.over_trunk`) | hard above `SKIN_MAX = 40` at rest, swing hit, thrust hit; a warning at the two wind-ups |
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

**The seam measure.** `skin --check` asks one thing of the shoulder seam: that the arm meets the trunk at its root and not at its elbow or hand. That is a distance ALONG the arm. The old measure, total distance from the joint to the seam's centroid, also counted the distance ACROSS the arm, and across the arm the seam may lie anywhere: where the head hides the back of the arm's root, the arm touches the visible trunk only along its front edge, so the seam's centroid lies on that edge or beyond it, while the joint belongs in the arm's middle. Total distance fails two packs that are right (goblin_female r 2.50: along 0.76, across 2.38; mephistkin_female l 1.51: along 0.40, across 1.45) and would only pass with the joint back on the arm's edge, which is the fault the midline rule removed. Over all 208 sides the along-axis value is at most 0.76; total distance is over 1.0 on nine sides, all of them midline-moved packs. Picture: `tools/rigkit/out/anim/skin_seam_measure.jpg` (joint, 1.5 `ly` circle, seam and its centroid). The sleeve-side rule does not move the joint, so this did not change; the measure divides by `core.half`.

**`sleeve_check`** (the sleeve sweep) draws 52 default races x {shirt, robes} x 49 poses (rest; per clip 8 evenly spaced times plus every mark) and writes `tools/rigkit/out/anim/sleeve_check.json`. `bare_r` / `bare_l` = visible skin-mesh pixels whose texel is upper arm inside the sleeve's span (from the joint to the hem, the furthest point along the arm where the garment's bind picture covers half of the arm's painted column), whether or not the garment covered that texel at bind. `pose_check`'s `skin_through_px` only counts texels the garment did cover at bind, so cloth fitted too narrow for the arm shows here and not there.

What the sweep found, before the sleeve-side rule (`sleeve_check_before.json`, 5096 rows; game px squared):

- **Thrust wind-up: nothing.** The largest `bare_r` at `thrust@windup_end` over all 104 rigs is 0.29. The bare band the eye sees beside the sleeve there, from the top of the shoulder down to the hand, is the FOREARM. Both garments are `"sleeve": "short"` and end before the elbow; in this pose the upper arm points back and is foreshortened to under half its length, and the forearm folds back along it to the hand at the hip. The knob above the sleeve (orc_female, elf) is the elbow: the stretch of upper arm past the hem, and the forearm's root. Every sleeve vertex over the arm carries the arm's weights; none is bound to the trunk.
- **Why it grew with the midline rule.** With the joint on the arm's front edge the folded forearm lay under the head and under the garment's trunk tier. With the joint in the arm's middle the whole arm sits further back and out, and the same forearm is in the open.
- **Swing wind-up: real.** Where the arm's root is much deeper in front than a sleeve is cut for, the front of the root is bare at bind already (hidden by the head there) and swings into view: mephistkin_female 47.9 (sword arm) and 96.4 (off arm, `swing_left`), cerebrals_male 18.6, goblin_female 12.5, quadrelf_female 6.7, gnome_female 5.6. This is what `sleeve_reach` (7.2) addresses.

After (`sleeve_check_after.json`): 172 rows better by more than 0.5, none worse by more than 0.5 (largest +0.1). Worst pose per rig, sword arm / off arm: mephistkin_female shirt 47.9 / 96.4 to 18.1 / 27.2, robes 35.3 / 77.5 to 9.6 / 5.6; cerebrals_male shirt 18.6 / 18.7 to 8.3 / 8.4, robes 15.4 / 15.9 to 4.8 / 7.1; goblin_female shirt 12.5 to 0.5, robes 10.0 to 0.1; quadrelf_female shirt 6.7 / 4.8 to 0.8 / 0.6; gnome_female shirt 5.6 / 5.3 to 0.1 / 0.0. Rigs whose worst pose is 10 or more: 7 to 3 (mephistkin_female shirt, and mephistkin_male shirt and robes, 13.6 and 10.3, which the rule does not touch: its root is deep at the BACK, 1.63). The wider sleeve's trunk tier also covers most of the folded forearm at thrust wind-up on the widened packs, which is the band the eye reviewer reported.

**`pose_check` after the sleeve-side rule (1040 rows): 0 hard failures, the same 3 warnings.** Rows changed on the nine widened packs only. Better: mephistkin_female `max_stretch` 12.05 to 1.77 at rest (2.43 at thrust wind-up; robes 8.76) and `flipped_body_tris` 138 to 133, because the wider fade radius makes the field whole under her hair wings. Worse, all reported columns: goblin_female robes `max_stretch` 2.39 to 39.76 (the largest of any row is now that, was 24.23); `flipped_tris` (garment folds) sum 139654 to 140767, largest step +50 (gnome_female robes at rest, 237 to 287); `slit_px` sum 9374 to 9420 (gnome_female robes at swing wind-up 0 to 30, goblin_female shirt 4 to 22, human_undead_male robes 12 to 26); `skin_through_px` sum 2406 to 2446 (goblin_female shirt at swing wind-up 0 to 8, gnome_female 3 to 9, mephistkin_female robes at rest 7 to 13; all under `SKIN_MAX`); `arm_over_head_px` sum 145736 to 149791 (deeper sleeves under the head: cerebrals_male at rest 691 to 1001). `hole_px` and `head_uncovered_px` did not change on any row. Fit gate (`check.py`, 3045 rows): 31 rows changed, cover up or equal on every one (mephistkin_female dark_robes 0.892 to 0.902, cerebrals_male dark_robes 0.934 to 0.956), spill up on most (cerebrals_male dark_robes 0.051 to 0.088); one status change, goblin_female dark_robes ok to WARN (spill 0.096 to 0.109).

**Skin-fix-5 (2026-12-07): the loose-lock rule for the capsule, `shoulder_joint: seam` on mephistkin_female, the goblin_female label fix, and a thrust wind-up with the elbow in front of the shoulder line.** Three trees compared: 49455f90, a5b44e6b (before) and the working tree (after). Picture: `tools/rigkit/out/anim/skin_fix5_before_after.jpg` (2x game size and a 6x detail of the shoulders, 39 rows).

- **Flap** (visible skin the build invented, on a loose-lock texel, worst of 49 poses, game px squared; mephistkin_female): bare 5.6 / 117.4 / 4.0; shirt 82.4 to 0.3; robes 61.7 to 0.3. The four packs that keep the midline joint and mephistkin_male have no loose lock: 0.0 in all three trees.
- **One piece** (visible soft-garment components of 4 game px squared or more, at rest and at walk 0.2): mephistkin_female shirt 1 / 3 / 1 piece, robes 1 / 3 / 1. Races with more than one piece: 16 / 20 / 19; cerebrals_male (154 + 32 + 31), gnome_female (142 + 6 + 6) and goblin_male are unchanged from a5b44e6b. goblin_female at rest went from one piece to two (138 + 12): her right sleeve cap is now the same small piece under the ear that the left one is at walk.
- **Thrust wind-up knob** (sword-arm skin behind the posed shoulder line at `thrust@windup_end`, summed over the 52 default races, game px squared): shirt 756 to 264 (largest row 62.1 sahuagin_male to 15.2 sobruaro_male; races at 4 or more: 46 to 28), robes 637 to 222 (57.2 to 13.8). No race worse by more than 0.5. The elbow was 2.3 to 10.6 game px behind the shoulder line and is 0.5 to 2.6 in front on all 52, so no arm is `ARM_BEHIND` at that mark any more. What is left above the shoulder is the sleeve's back corner (cloth; it stood there at 49455f90 too) and a rim of upper arm. `thrust@hit` rows are identical except on the two rebuilt packs. `clips check` hand-forward at the wind-up: 0.223 `torso.lx` (was 0.283; rest 0.755, hit 2.350 unchanged).
- **`pose_check`** (1040 rows): 0 hard, 0 warnings (was 0 and 3: the three thrust wind-up skin warnings, sahuagin_male shirt 99 and robes 55, sobruaro_male shirt 47, are gone; largest `skin_through_px` is now 34, mephistkin_male shirt at thrust hit, unchanged). `max_stretch` largest 39.76 to 18.15; goblin_female robes 39.76 to 1.88 at rest (2.43 at swing wind-up). `arm_over_head_px` rows 257 to 178. Reported columns that got worse on some rows, all at `thrust_windup_end` unless said: `flipped_tris` 61 rows (largest +40, gnome_female robes 243 to 283; sum over all rows fell 140767 to 136504); `flipped_body_tris` 96 rows (largest +21, cerebrals_male 69 to 90; under `FLIP_WARN`); `hole_px` 19 rows (largest +2; sum 92 to 71); `hole_all_px` 37 rows (mephistkin_male bare and plate 1 to 36, all of it present at bind; goblin_male shirt 0 to 16); `slit_px` 42 rows (human plate 28 to 59; mephistkin_female robes at swing wind-up 0 to 40 and at thrust hit 0 to 30; sum 9420 to 8110); `skin_through_px` 39 rows (goblin_male shirt 6 to 21 and robes 2 to 21; goatmen_female shirt 6 to 13; three rest rows by +2 at most); `heel_px` 96 rows (80 at the wind-up: dwarf_male shirt 0 to 141; the forearm is in the open beside the body now, so the palm heel is too); `max_stretch` 15 rows, all mephistkin_female (1.77 to 2.5 at rest; shirt at thrust hit 2.26 to 5.0). `arm_over_head_px`, `head_uncovered_px` and `hand_outside` got worse on no row.
- **`sleeve_check`** (`sleeve_check_fix5.json` against `sleeve_check_after.json`, worst pose per rig): sword arm largest 18.1 to 13.6, off arm 27.2 to 14.7. mephistkin_female shirt 18.1 / 27.2 to 0.3 / 1.0, robes 9.6 / 5.6 to 1.9 / 3.7. Worse by more than 0.3: goblin_female robes sword arm 0.1 to 0.9. Per pose, 28 rows got worse by more than 0.5, 17 of them in the thrust wind-up (mephistkin_male shirt at 0.15 s 0.1 to 4.2). `fore_over_sleeve` (forearm drawn over the sleeve) rose on 84 rigs, sum of worst poses 70 to 181, largest 4.2 to 7.1 (saurian_male robes): at the new wind-up the forearm folds forward across the foreshortened upper arm.
- **Fit gate** (`check.py`, baseline `check_after_helm_fit_v3.json`, regenerated): FAIL 18, WARN 210, ok 2817, the same counts; 18 rows changed, all on goblin_female/default, mephistkin_female/default and mephistkin_female/legacy. Status changes: goblin_female dark_robes WARN to ok (spill 0.109 to 0.095); goblin_female great_helm ok to WARN (`void` 0.7 % to 1.9 %, WARN line 1 %: with the right arm no deeper than the left, the capsule paints less skin under the ear and the notch between helm and right shoulder now matches the left one). goblin_female breastplate stays WARN for a new reason (cover 0.98 to 0.85; the lump is trunk now and the plate does not reach it), leather_armor cover 1.0 to 0.91 (ok). mephistkin_female cover up on six torso items (shirt 0.97 to 0.99).
- **`tests/rig2_posed_test` fails until the test is edited** (35 failures, 5 per fixture race): it takes `thrust_windup` as its example of an arm behind the shoulder line, and that arm is no longer behind. With `swing_windup` in its place (the right arm is behind there on all 8 fixture races) a copy of the test passes, 2626 checks.

**Skin-fix-6 (2026-12-07): goblin_female/default only. Torso pin re-set, `shoulder_joint: seam`.** Cause and change are in 7.2. `labels.png` and `labels_fix.png` are unchanged: the 905 px relabel was right (left and right arm labels differ by 49 px of 6177, the frames mirror to 0.5 px). Files changed: `race.json` and `bare.png` (the capsule follows the joints). A re-install from the plan directory in a scratch copy gives `labels.png`, `body.png`, `bare.png`, `head.png` and `trunk.png` byte for byte; `race.json` has the same content in another key order, and `install.match` reads `goblin_female/legacy` (the default once a legacy variant exists) where the stored file says `goblin_female/default`. Four trees compared (49455f90, a5b44e6b, a7362299, now) beside goblin_male: `tools/rigkit/out/anim/skin_fix6_goblin_female.jpg` (2x and 4.5x game size, 19 rows).

- **Not reproduced: a lost robe sleeve at a7362299.** The report was bare skin from shoulder to hand in dark_robes at swing hit, strike end and thrust hit. In the Python reference the a7362299 sleeve is there in all three (sleeve-tier pixels in view, sword arm, game px squared: 26.7, 23.5, 27.0; the off arm at `swing_left` wind-up 21.7; hem at 123 of 132.5 px of upper arm; sleeve sweep worst pose 0.9). It was shorter than at a5b44e6b (52.1 at swing hit, the oversized sleeve) and 49455f90 (38.3). Now 38.6 / 34.2 / 39.4, and 31.5 on the off arm. Not checked in a renderer.
- **One piece** (visible soft-garment components of 4 game px squared or more): shirt at rest 160.5 / 113.6 / 138.3 + 12.0 / 215.4; shirt at walk 160.6 / 98.4 + 7.8 + 4.1 / 143.4 + 7.8 / 216.3; robes at rest 211.1 / 172.1 / 188.4 + 13.4 / 280.2; robes at walk one piece of 283.4. One piece in all nine poses of the picture, both garments. goblin_male for comparison: shirt at rest 4 pieces (49 + 49 + 8 + 7), robes 3.
- **Fit gate** (`check.py`, baseline regenerated): FAIL 18, WARN 208, ok 2819 (was 18 / 210 / 2817); 16 rows changed, all goblin_female/default. great_helm WARN to ok (`void` 1.94 % to 0.67 %; a5b44e6b 0.72 %, 49455f90 0.86 %). breastplate WARN to ok: cover 0.85 to 0.971, **still under a5b44e6b's 0.982**; spill 0.101 to 0.100, on the WARN line. leather_armor cover 0.914 to 1.0. dark_robes ok (cover 1.0, spill 0.094; a5b44e6b WARN at 0.109). legionnaires_armor stays WARN (spill 0.117 to 0.119). `helm_w` of the three helms 0.72 to 0.66: the measure divides by `torso.lx`, which grew 142.7 to 156.3; the helms did not change size. red_cape `low` 0.101 to 0.124.
- **`pose_check`** (full run, 1040 rows): 0 hard, 0 warnings; only goblin_female's 20 rows differ from the a7362299 run. On those: 0 hard, 0 warnings. Better: `arm_over_head_px` 19 to 113 down to 0 on 18 rows (27 at robes swing wind-up), `flipped_body_tris` on every row (rest 35 to 28), `skin_through_px` 6 at most. Worse, all reported columns: `flipped_tris` (garment folds) on 8 rows (robes thrust wind-up 156 to 196, shirt at rest 110 to 147), `slit_px` on 5 (bare thrust hit 0 to 33, bare and plate swing hit 0 to 16), `max_stretch` 1.87 to 2.01 up to 2.38 to 2.93, `skin_through_px` shirt at rest 1 to 6.
- **`sleeve_check`** (`sleeve_check_fix6_goblins.json`, 98 rows for her): worst pose shirt 0.1 / 0.0 (fix-5: 0.7 / 0.4), robes 0.7 / 0.8 (0.9 / 0.8); forearm over sleeve 0.1 at most.
- **Godot, headless, after `--import`:** `rig2_parity_test` 3437 checks, `rig2_pose_test` 13137, `rig2_posed_test` 2646, `rig2_skin_test` 429, all pass. The three fixtures re-export byte-identical (goblin_female is in none of the skin or pose cases; her four parity cases came out the same).
- **Still wrong or not looked at.** Her sleeves are puffs beside the ear lobes at rest, wider than goblin_male's caps (shirt 215 game px squared against 160 at 49455f90). Bare and under a great helm the capsule's invented skin shows as a flat, darker shoulder slab under each ear. The breastplate's rim shows under the left ear at rest. Nothing here was seen in a renderer.

Pictures: `tools/rigkit/out/anim/skin_fix4_before_after.jpg` (the sleeve-side rule, 3x and 2x game size, detail on the sword-arm shoulder), `tools/rigkit/out/anim/skin_fix3_before_after.jpg` (the capsule and midline change, 3x and 2x), and the older `skin_fix2_remaining.jpg`, `skin_fix2_present_at_bind.jpg`, `skin_fix2_before_after.jpg`.

**Godot, headless**

| Test | Proves |
|---|---|
| `tests/rig2_skin_test` | `RigSkin` against the fixture: `sample_c`, body mesh vertices, weights and triangle lists per tier (exact), `deform` at 8 poses per race, garments, `arms_behind`; then the same comparisons on deliberately broken data, which must fail |
| `tests/rig2_posed_test` | the node set and tree order of section 6; `Skel` has 7 flat bones; each bone carries its frame's posed affine; sum of weight x bone transform x vertex equals the fixture; `cpu` mode vertices equal the fixture; `rigid` and `pieces` items; `HairLow` (on mephistkin_female/legacy); wear and remove mid-pose; a pack with no block keeps its arms |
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
| `SLEEVE_FIT` | 1.15 across scales | `build_race.py` |
| clip epsilon | 1e-4 px | both |
| `SHOULDER_STEPS`, `SHOULDER_RHO_MIN` | 4 (three in-between bones per side), 0.5 | both (`skin.py`, `RigSkin`) |
| `BAND_MIN`, `BAND_W` | 0.35 of the bind size, weights over 0.3 | `pose_check.py`; `rig2_skin_test` |
| fixture tolerance | 0.02 px | tests |

## 13. What is not done

- **The bare band and the knob beside the sleeve at thrust wind-up are the forearm and the elbow** (section 10, the sleeve sweep), on every race, human included. No weight or fit change removes a bare forearm past a short sleeve. What would: a long-sleeved robe (art plus `forearm_s` item frames), or a thrust wind-up clip whose forearm stays under the upper arm. Skin-fix-5 retuned the clip (elbow in front of the shoulder line): the knob of skin is down by about two thirds (section 10) but the forearm is bare beside the body, as a short sleeve leaves it, and the sleeve's back corner still stands beside the head.
- **Widened sleeves hang deeper in front of a thin arm** (cerebrals_male front scale 45.9 px against a 26.7 px half-thickness): a bell cuff, with a tooth of hem 2 game px below the cuff at swing wind-up. (Fixed in skin-fix-5 by a label fix, 7.2; what follows describes the state before.) goblin_female's right upper-arm label runs down into the trunk's shoulder lump (reach 2.64; the left arm is clean): that is a label fault, and the rule answers it with a very deep right sleeve (fit gate: dark_robes ok to WARN, spill 0.096 to 0.109; `max_stretch` 2.4 to 39.8 on one 1 px sliver of robe hem that lies beyond the field's fade). Relabelling the lump as `body` (`labels_fix.png`) is the proper cure.
- **mephistkin_female's `shoulder_joint: seam` is a hand decision** (7.2); no derived rule separates her from the packs that keep the midline joint, and cerebrals_male still has two detached sleeve caps at rest. In the bare outfit her seam-mode capsule shows as a broad rounded shoulder under the mane on the off side (invented skin under the main head art, worst pose 36.5 to 52.0 game px squared at `swing_left` 0.406 s; 0.7 or less dressed). Her sleeves are wider than at 49455f90 (shirt 632 against 533 game px squared at rest). **mephistkin_male** (sleeve sweep 13.6) has its deep side at the back and is untouched.
- **goblin_female** (skin-fix-6, section 10): great_helm is ok again and her garments are one piece; her breastplate cover is 0.971 against 0.982 before skin-fix-5, and her seam-mode sleeves are puffs beside the ears at rest. **A torso pin is a whole frame and goes stale when the label map changes** (7.2); pinning only `ly_neg` would be the tool fix, not done.
- **`tests/rig2_posed_test` needs `thrust_windup` replaced by `swing_windup`** (section 10); not done, the test is outside the data remit.
- **gnome_female, thrust wind-up**: a pale strip of upper arm, 1 to 2 game px, still shows between the cap's rim and the sleeve on the sword side.
- **mephistkin_female**: the thin dark stroke beside the left sleeve should be gone (its `max_stretch` fell from 12.05 to 1.77 with the wider fade radius); nobody has looked. Before that: a thin dark stroke about 9 game px long beside the left sleeve (one clipped vertex on the upper lift line, forced `c = 1` beside a hair-wing ring cell at 0.65; this is the `max_stretch` 12.05).
- **mephistkin_male** has the same off-midline shoulder at 0.76, under `SHOULDER_OFF`, and was left alone; `legacy` packs are excluded from the rule.
- **Sleeveless plate on cerebrals_male** now shows a rounded bare shoulder where the spike was; its top outline is slightly jagged at 3x.
- **Seen at 3x and not addressed**: serrated upper arm (goblin_female), shoulder outline clipped under the elf ear, breastplate square notch (halfling_male, goatmen_female), bright hem line under robe sleeves, floating contour strokes at thrust wind-up, elbow wedge at `strike_end`, foot spike at walk 0.60, palm-heel nub, lumpy shoulder at rest.
- **`legacy` packs are untuned**: they carry the block, but `pose_check` runs on `default` only and nobody has looked at them posed.
- **`HairLow`, the shoulder capsule and the moved shoulders have not been seen in a renderer** (8.2); everything here was checked headless and in the Python reference.
- **The first-wave cut-out data** is still in every pack (section 11); deleting it is one change once the before picture is no longer wanted.
