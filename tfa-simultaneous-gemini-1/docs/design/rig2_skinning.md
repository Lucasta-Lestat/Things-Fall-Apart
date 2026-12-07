# Rig2 skinning: implementation design

Status: design, 2026-12-06. Nothing here is built. It replaces the rigid arm cut-outs, joint patches and split garment pieces of `docs/design/rig2_animation.md` (sections 2.2 to 2.4, the arm group in 7, risk 1). Everything else on that page stands: clips, pose maths, animator, bridge, weapon holder.

Why: the user rejected the first offline renders. With rigid pieces the shirt tears at the shoulders, sleeves travel apart from the shirt body, and seams show between body parts.

What changes: the arms, the shoulder region of the trunk and every soft garment are drawn as meshes whose vertices blend between frame transforms across shoulder, elbow and wrist. Head, hands, feet, held items, headwear, gloves, boots, back items and rigid plate stay rigid nodes bound to one frame, exactly as wave 1 built them.

Two engineers implement this: the Python reference first (`tools/rigkit/skin.py`), then the GDScript twin (`Characters/rig2/rig_skin.gd`), held together by a fixture test as `pose.py` and `rig_pose.gd` are.

## 1. Summary of decisions

| Question | Decision |
|---|---|
| Blend | Linear blend skinning (LBS) over `torso`, `upperarm_s`, `forearm_s`, `hand_s`. |
| Weights | One scalar field per pack, the chain coordinate `c` in 0..3, baked offline from the label map and stored in `race.json`. Body and garments both sample it. |
| Body topology | A rigid core (today's quad polygons, pixel-exact cuts) plus one skin mesh over the arms and shoulder bands, on a 12 px grid. |
| Garments | The item's own mesh, subdivided, fitted as today, then weighted by sampling `c` at the fitted positions. |
| Draw order | Each mesh is clipped along two straight lines that lie in rigid zones (mid upper arm, mid forearm) into three tiers: trunk, upper, fore. |
| Engine | `Polygon2D` + `Skeleton2D` with seven flat `Bone2D` nodes whose `transform` is assigned from code. No `AnimationPlayer`. A CPU mode using the same data exists for tests and as a fallback. |
| Soft or rigid | New `item.json` key `"skin"`: `soft`, `rigid` or `pieces`. |

## 2. Evidence this was based on

A throwaway prototype (deleted) built the field, the mesh and LBS on top of `pose.fk`, `core.fit_points` and `render.warp_mesh`, and rendered bind, rest, walk, swing and thrust poses. I looked at every sheet.

| Run | Result |
|---|---|
| human bare, LBS | No seams at shoulder, elbow or wrist in any of the 8 poses. |
| human + `peasants_stained_shirt` | Shirt body and sleeves stay one piece at rest, wind-up, hit and thrust. The tear and the detached sleeves are gone. |
| dwarf_male + `dark_robes`, orc + `leather_armor`, naga_male + `chain_shirt` | Same. The orc's sleeveless leather shoulder is dragged by the arm at the thrust wind-up; that is why `rigid` exists (section 6). |
| LBS against angle-interpolated blend | Indistinguishable at rest, swing and hit. At the thrust wind-up (elbow bent 150 degrees) both fold the elbow; the angle blend is slightly fuller. Not enough to give up engine skinning. |
| Coarse against fine (body 16 px / garment x2 / field 8 px against 8 px / x4 / 4 px) | Same picture apart from slight faceting of the silhouette. |

The prototype used a whole-body mesh, split tiers by a weight threshold and had no fade on the field outside the silhouette. Sections 4.3, 4.6 and 7 differ from it on purpose and are not yet proven by a picture.

Headless probe on Godot 4.6-stable (script deleted), printed:

- three `Bone2D` nodes placed directly under a `Skeleton2D`: `get_bone_count()` = 3; `Polygon2D.add_bone` / `get_bone_weights` round-trip.
- a sheared, non-uniform `Transform2D` assigned to `Bone2D.transform` is kept exactly (`skew 0.42`, `scale (0.5, 0.92)`).
- `Skeleton2D.get_skeleton().is_valid()` is false headless: the dummy renderer does not skin, so drawn vertices can never be read back.
- LBS of 750 vertices in GDScript (two `Transform2D * PackedVector2Array` and a lerp loop): 26 to 29 microseconds.
- assigning seven bone transforms: 1 to 4 microseconds per character.
- `CanvasItem.set_instance_shader_parameter` exists; an `ArrayMesh` with `ARRAY_CUSTOM0` builds headless; `Texture2D.get_image()` returns the image headless.

## 3. Coordinates and names

Pack pixels, +Y down, as `pose.py`. `s` is `l` or `r`. `J_u`, `J_f`, `J_h` are the origins of `upperarm_s`, `forearm_s`, `hand_s`; `ax_x`, `lx_x`, `ly_x` the frame's axis and scales. `S(e0, e1, x)` is `core.smoothstep`.

## 4. The weight field

### 4.1 Chain coordinate

Each side has three joint ramps, each 0 on the body side of a joint and 1 beyond it: `g_sh`, `g_el`, `g_wr`. The bands never overlap (4.2), so they are stored as one number:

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

### 4.2 Ramps inside the silhouette (offline, from `labels.png`)

Per side and joint:

- **Far labels**: shoulder `{upperarm_s, forearm_s, hand_s}`, elbow `{forearm_s, hand_s}`, wrist `{hand_s}`.
- **Seam set**: far-label pixels that touch the near label after a 7 px elliptical dilation of the near label. Near label: shoulder `body` plus `over_garment`; elbow `upperarm_s`; wrist `forearm_s`. This is `derive._seam`'s touch set.
- **Signed distance** `sigma(p)` = Euclidean distance to the seam set (`cv2.distanceTransform`, `DIST_L2`, mask 5), positive when the label nearest to `p` is a far label, negative otherwise. Nearest label as `anim_parts._nearest_label`; silhouette = pixels within `derive.PART_REACH` (6 px) of a label.
- **Ramp** `g = S(-b_in, +b_out, sigma)`.

Band half-widths, in pack px, from limb half-thickness and clamped by limb length so bands cannot meet:

| Joint | `b_in` (body side) | `b_out` (far side) |
|---|---|---|
| shoulder | `B_IN * ly_u`, `B_IN = 0.45` | `min(B_OUT * ly_u, 0.45 * lx_u)`, `B_OUT = 1.10` |
| elbow | `min(B_EL * ly_f, 0.30 * lx_u)`, `B_EL = 0.60` | `min(B_EL * ly_f, 0.30 * lx_f)` |
| wrist | `min(B_WR * ly_f, 0.30 * lx_f)`, `B_WR = 0.45` | `B_WR * ly_f` |

`g_el` and `g_wr` are set to 0 outside that side's arm labels. Human, for scale: shoulder 21 px into the trunk and 52 px out along the arm, elbow 17 px each way, wrist 13 px.

What this gives:

- **Trunk not dragged.** A trunk pixel has arm weight only within `b_in` of the seam itself. The flank below the armpit and the chest are further than that from the seam, so they are exactly torso however the arm moves.
- **Armpit.** The underside of the upper arm near the seam's lower end has a small `sigma`, so it stretches between flank and arm instead of opening a hole. The arm tiers draw over it.
- **Shoulder cap.** `b_out` is wider than `b_in` so the whole deltoid lies inside the band. The foreshortening squash is part of the upper-arm affine, so LBS applies it in proportion to `g_sh`: the cap next to the seam keeps its size and the squash grows outward. No separate scale channel is needed.
- **Seam shape.** Distance to the seam set works for a straight, tilted or curved seam. Distance along the arm axis (what `core.skin_weights` uses in item space) would put the flank of a broad race inside the band.

### 4.3 Outside the silhouette

Garment vertices lie outside the painted body, so the field must exist there.

1. Downsample to the field grid (`FIELD_STEP = 8` px, nodes at multiples of 8 from the grid origin).
2. Harmonic extension: nodes outside the silhouette start at the value of the nearest silhouette node, then 400 passes of a 3x3 box blur with silhouette nodes held fixed.
3. Fade: an outside node further than `R_EXT = 1.5 * ly_u` from the nearest silhouette node with `c > 0` is 0; between `0.5 * R_EXT` and `R_EXT` its value is multiplied by `1 - S(0.5 * R_EXT, R_EXT, d)`. Without this, tiny non-zero values creep along the whole trunk outline.
4. Quantise: `round(c * 10000)` as unsigned 16 bit. Trunk nodes are exactly 0, so bilinear samples in the trunk are exactly 0.

The grid covers the pack rectangle grown by `FIELD_MARGIN = 64` px on every side. Sampling clamps to the grid edge.

### 4.4 Sampling (both languages, identical)

```
fx = (x - x0) / step, fy = (y - y0) / step, clamped to [0, nx - 1] and [0, ny - 1]
i = min(floor(fx), nx - 2), j = min(floor(fy), ny - 2), bilinear over nodes (i..i+1, j..j+1)
c = that / 10000
```

`skin.sample_c(skin_block, pts) -> c[N]` and `RigSkin.sample_c(skin_block: Dictionary, pts: PackedVector2Array) -> PackedFloat32Array`. `skin.weights(frames, pts, c) -> (side[N], W[N, 4])` and `RigSkin.weights(...)`.

### 4.5 Why linear blend

- The prototype shows no visible difference from an angle-interpolated blend in the poses the clips use most. The one place it is weaker is an elbow bent past about 120 degrees (thrust wind-up, bow draw), where the elbow thins.
- LBS is the only blend `Polygon2D` skinning does, and section 8 wants that path.
- If the elbow fold is judged bad on the sheets, the fix is local and keeps LBS: widen `B_EL`, or cap the forearm rotation in the clip. Both are data.

A triangle must never flip. With bands this wide a flip needs `k` at the floor (0.15) together with a turn past 150 degrees; `skin_check` (section 10) counts flipped triangles so this is measured, not assumed.

### 4.6 Lift lines

Per side, two straight lines in bind space, both in zones where the arm is rigid:

```
upper line: points with (p - J_u) . ax_u = t_u,  t_u = (a + b) / 2
    a = max over shoulder-seam pixels of (q - J_u) . ax_u, plus b_out(shoulder)
    b = lx_u - b_in(elbow) - max over elbow-seam pixels of |(q - J_f) . ax_u|
fore line:  points with (p - J_f) . ax_f = t_f, the same construction between elbow and wrist bands
```

`b - a` must be at least 4 px or the pack fails `skin --check` ("no rigid zone on the upper arm"); the cure is smaller bands in `skin.tune`.

Tier of a point: 0 (trunk) unless it is beyond the upper line; then 1 (upper) unless it is also beyond the fore line; then 2 (fore).

## 5. Body topology

### 5.1 Rigid core plus skin mesh

The trunk outside the bands only ever takes the torso transform, and it needs pixel-exact cuts for the feet, the hands and the head's box. Those cuts exist and work (`RigFit.body_quads`, `cut_part`, `cut_rect`). So the core stays as quads bound to `torso`, and only the part that deforms becomes a mesh.

**Grid.** Rectilinear: x lines at multiples of `SKIN_STEP = 12` px from 0 to the pack width, plus the head box's left and right edges; y lines the same with its top and bottom. A regular line within 2 px of a box line is dropped. Every cell is therefore wholly inside or wholly outside the head's box. Packs with no `bare` overlay have a plain 12 px grid.

**Cells.**

- A cell is *occupied* when it holds a pixel of `body.png` with alpha above 8 that is not in a hand or foot cut-out (`parts.hand_s`, `parts.foot_s`).
- `M0` = occupied cells with `c > 0` at any corner. These deform.
- `M` = `M0` plus every occupied cell that touches an `M0` cell (8 neighbours). The added ring has `c = 0` at all four corners by construction, so it is rigid and draws the same pixels as the core under it. It exists only so no hairline can open between core and mesh.

**Cuts.** In animated mode `Body`, `Bare` and `HeadBox` are cut by the `M0` cells (a list of rectangles, one per row run) in place of wave 1's arm cut-outs. New helper `core.cut_rects(quads, rects)` / `RigFit.cut_rects`, built on `cut_rect`.

**Vertices and triangles.** As `core.mesh_from_cells`: vertices numbered in first-use order walking `cells` as stored, corners clockwise from top-left, triangles `(a, b, c)` and `(a, c, d)`. UV = pack position (minus the `bare` offset for cells inside the head's box).

**Textures.** Cells outside the head's box draw `body.png`; cells inside it draw `bare.png`, so no hair or ear pixel is ever in a moving mesh. Both sets share the same vertex positions and weights along the box edge.

**Tiers.** Triangles are clipped along the lift lines (5.3) and ordered inside each tier by ascending mean `c`, so the cap draws over the chest and the forearm over the upper arm.

Expected size: about 300 to 450 vertices per body.

### 5.2 Rigid ends

| Part | How it attaches |
|---|---|
| Open hand | `Hand_s` stays the pixel-exact cut-out bound to `hand_s`, last in the fore tier. The mesh ends in cells that straddle the wrist cut, so up to one cell (12 px, under 2 world px) of palm heel lies under the hand. The wrist band (`g_wr`) carries the forearm skin onto the hand's transform, so there is no gap and no step at the wrist. |
| Fist, gloves | Unchanged, bound to `hand_s` at z 16 to 19. The fist art reaches 0.57 palm half-widths behind the wrist seam and is at least as wide as the heel, so it covers the straddling cells. `skin_check` counts heel pixels showing outside the fist. If any pack fails, put the straddling cells in their own node hidden with the open hand. |
| Head | `Head` sprite bound to `head`, z 20, over everything. Under it the core's `Bare` and the mesh's `bare.png` cells. |
| Feet | `Foot_s` cut-outs, translate only, under `TrunkOverFeet`. The mesh never reaches them. |
| Held items | Bound to `hand_s` as wave 1. |

### 5.3 Clipping a mesh along a lift line

The same routine for the body mesh and for garments (on fitted positions), in both languages, so index arrays match exactly:

1. `d_k` = signed distance of vertex k to the line, positive beyond it. Values with `|d| < 1e-4` count as positive.
2. Walk triangles in order. All three positive: beyond. None positive: before. Otherwise split.
3. A split makes one new vertex per crossed edge at `t = d_a / (d_a - d_b)`: position and UV interpolated linearly. New vertices are shared between the two triangles on that edge, keyed by `(min(a, b), max(a, b))`, and appended to the vertex list in creation order.
4. The lone corner and the two new vertices form one triangle; the other side is a quad split as `(p, q, r)`, `(p, r, s)` starting at its first original vertex in the triangle's own order. Each piece goes to its side.
5. **Weights of new vertices are forced**: on the upper line `W_upper = 1`; on the fore line `W_fore = 1`. The line is then mapped by one affine, so it stays straight and every mesh agrees on where it is in every pose. That is what makes the tier boundary exact across meshes with different triangles.

Clip everything by the upper line first, then the "beyond" set by the fore line.

`skin.clip_tiers(verts, uvs, W, tris, lift) -> (verts, uvs, W, [tris0, tris1, tris2])`; `RigSkin.clip_tiers(...) -> Dictionary`.

## 6. Garments

### 6.1 The `skin` key

`item.json`, optional: `"skin": "soft" | "rigid" | "pieces"`.

| Value | Behaviour in animated mode |
|---|---|
| `soft` | Skinned by the body's field (6.2). One continuous cloth. |
| `rigid` | Whole item bound to its root frame, as a static item. A torso item is still clipped along the upper lift line, and the part beyond it is drawn in the upper tier, still on the torso transform: a pauldron or a strap overhang stays put and covers the arm sliding under it. |
| `pieces` | Wave 1's rigid piece per frame with overlap (`_build_skinned_pieces`, `RigFit.skin_cells`). For segmented plate that should ride the upper arm. |

Defaults when the key is absent:

| Slot | Default |
|---|---|
| torso, fit `skinned` | `soft` |
| legs | `rigid` (no leg frame is posed) |
| back (capes, packs), head, feet, hands, held | `rigid` on their frame, as wave 1 |

Starting values for the existing packs:

| Item | `skin` | Note |
|---|---|---|
| `peasants_stained_shirt`, `nobles_blouse`, `dark_robes`, `padded_vest`, `chain_shirt` | `soft` (default) | |
| `leather_armor` | `soft` | Reads well at rest and at the hit; the shoulder distorts at the thrust wind-up. Switch to `rigid` if the sheet says so. |
| `breastplate` | `rigid` | Plate. |
| `legionnaires_armor` | `pieces` | Shoulder plates ride the upper arm. |
| `red_cape`, `adventurer_pack` | default | Body under the character at z -4, mantle and straps at z 11 to 12 over the arm tiers, all on the torso. Sway is a later item. |

### 6.2 Soft garment build (at `wear()`, once)

1. **Subdivide** the stored cell mesh: each cell into `k x k`, `k = clamp(ceil(mesh.step * stretch / GARMENT_CELL), 1, 4)`, `GARMENT_CELL = 18` px, `stretch` = the along-axis value of `core.frame_stretch` for the root frame. Current shirts come out at `k = 2` (about 1,100 vertices). Sub-cells whose top-left corner is outside the art are dropped. `skin.subdivide(mesh, k)` / `RigSkin.subdivide`.
2. **Fit** with `core.fit_points` / `RigFit.fit_points`, unchanged. This is the bind position. Static mode never subdivides, so `rig2_parity_test` is unaffected.
3. **Weights**: `sample_c` at the fitted positions, then `weights`. The item-space weights of `core.skin_weights` are used for the fit only.
4. **Clip** along the lift lines (5.3) and order each tier by ascending mean `c`.

Because skin and cloth read the same field at the same pack positions, a sleeve moves with the arm under it, and a shirt's body and sleeves are one mesh that cannot separate.

`skin.garment(item, skel, race) -> dict(verts, uvs, W, tiers)`; `RigSkin.garment(item: Dictionary, skel: Dictionary, race: Dictionary) -> Dictionary`.

## 7. Draw order in animated mode

Z numbers are unchanged from `rig2_animation.md` section 7. Same-z siblings draw in tree order; `RigCharacter._order_arm_group` keeps the order.

| z | Nodes, in tree order |
|---|---|
| 0 | `Body`, `Bare` (core, minus `M0`), `SkinTrunk`, `SkinTrunkBare`, `Foot_s` |
| 3 to 5 | legs items, feet items, `TrunkOverFeet` |
| 6 to 9 | each torso garment's tier 0, at the slot z plus layer |
| 10 | `OverGarment`; then tier 1: `SkinUpper`, garment tier 1 by layer; then tier 2: `SkinFore`, garment tier 2 by layer; then `Hand_s` |
| 11 and up | cape mantle, pack straps, held items, fist, gloves, head, head items: unchanged |

What this buys:

- **Arm across the chest.** Beyond the upper lift line the arm and its sleeve are at z 10, over every torso garment.
- **Shoulder under the collar.** Inside the line, skin is at z 0 and each garment at its own layer, so a vest's armhole covers the shoulder cap and a shirt sleeve's root lies under a vest worn over it. This is ordinary layer order, with no special case.
- **No slivers between layers.** The tier boundary is the same straight, rigid line for every mesh (5.3 step 5).
- **Bent elbow.** Tier 2 draws after all of tier 1, so a folded forearm is over the upper arm and over a short sleeve.

A single mesh cannot be both under and over the chest. The split is by triangle, the tiers of one mesh share vertices along the line, and both sides of the line are deformed by the same data.

## 8. Engine implementation

### 8.1 Options

| | (a) `Polygon2D` + `Skeleton2D`, bones set from code | (b) GDScript rewrites `Polygon2D.polygon` | (c) `MeshInstance2D` + vertex shader |
|---|---|---|---|
| Per-frame script cost | 7 transform writes, 1 to 4 us per character (measured) | about 30 us per 750 vertices (measured); 80 to 120 us for a dressed character | uniform writes only |
| Render cost | GPU skinning by the engine | each assignment makes the node rebuild its mesh on the render side every frame | static buffers |
| 100 characters | fine | 8 to 12 ms of script plus hundreds of mesh rebuilds per frame; needs throttling | fine |
| Equip cost | arrays built once | same | same, plus a material |
| What a headless test can assert | every array and transform handed to the engine | the drawn vertices themselves | nothing about the shader |
| Unverified without a renderer | the engine's skinning | nothing | our own shader |
| Other | no material slot used | none | needs a material on body and garments, which collides with anything the game puts there; `Polygon2D` cannot carry custom vertex data, so it means `ArrayMesh` with `CUSTOM0` |

### 8.2 Recommendation: (a), with (b) kept as test mode and fallback

- **The old bug does not apply.** It was `AnimationMixer` summing tracks of nested `Bone2D` nodes (`forearm_r` onto `forearm_l`, for rotation, scale and skew alike; `EditorScripts/MixerProbe.tscn`). Here there are no tracks and no `AnimationPlayer`, and the bones are not nested.
- **Non-uniform scale and skew are already proven in this game.** The old rig foreshortened by animating `Bone2D` scale and skew, and its `Polygon2D` meshes followed correctly on Godot 4.6 once the tracks were repaired. The skinning matrix is the bone's whole `Transform2D`.
- **Not verified here:** I could not render. That Godot's result equals `sum(W_i * M_i * v)` to the pixel is confirmed only by the engine capture (section 10). If it fails, switch `skin_mode` to `cpu`; nothing else changes.

### 8.3 Node layout (animated mode)

```
RigCharacter (Node2D)
  Skel (Skeleton2D)
    torso, upperarm_l, forearm_l, hand_l, upperarm_r, forearm_r, hand_r   (Bone2D, all direct children)
  Body, Bare, Foot_s, Head, TrunkOverFeet, OverGarment, Hand_s, items ...  (rigid, bound as wave 1)
  SkinTrunk, SkinTrunkBare, SkinUpper, SkinFore                            (Polygon2D, skinned)
  Item_<id>__t0, Item_<id>__t1, Item_<id>__t2                              (Polygon2D, skinned; empty tiers not built)
```

- Each bone: `rest = Transform2D.IDENTITY`, `set_autocalculate_length_and_angle(false)`, `set_length(1.0)`. With an identity rest the skinning matrix is the bone's transform.
- `apply_pose` assigns `bone.transform = _posed[frame]` (the node-space affine it already computes), identity for a frame the pose lacks. Rigid nodes are driven exactly as today.
- A skinned `Polygon2D` keeps an identity node transform and is not in `_bound`. `skeleton = get_path_to(Skel)`; one `add_bone(NodePath(name), weights)` per bone, weights a full-length `PackedFloat32Array`. A vertex has at most two non-zero weights, inside Godot's limit of four.
- Each tier node holds only the vertices its triangles use (compacted, first-use order).
- `RigCharacter.skin_mode: String`, static, `"bones"` (default) or `"cpu"`. In `cpu` mode no skeleton is attached and `apply_pose` writes `polygon = RigSkin.deform(...)` on each skinned node.
- Static mode builds none of this.

### 8.4 Reference maths

```
skin.deform(frames, affines, verts, side, W) -> verts'      v' = sum over the 4 frames of the vertex's side of W_i * M_i(v)
RigSkin.deform(verts: PackedVector2Array, side: PackedByteArray, w: PackedFloat32Array, xforms: Dictionary) -> PackedVector2Array
```

`affines` / `xforms` are `pose.fk` / `RigPose.fk` output. Python computes in float64, GDScript in float32; the tolerance is 0.02 px.

## 9. Data

### 9.1 `race.json`: new `skin` block, derived

```json
"skin": {
  "version": 1,
  "labels_sha": "<sha1 of labels.png>",
  "tune": {"b_in": 0.45, "b_out": 1.10, "b_el": 0.60, "b_wr": 0.45},
  "field": {"x0": -64, "y0": -64, "step": 8, "nx": 145, "ny": 62, "data": "<base64, nx*ny little-endian uint16, row-major>"},
  "mesh": {"xs": [0, 12, 24], "ys": [0, 12], "cells": [[i, j]], "core": [[j, i0, i1]]},
  "lift": {"l": {"upper": 96.4, "fore": 55.1}, "r": {"upper": 95.8, "fore": 54.7}}
}
```

- `tune` is the per-pack knob, kept across rebuilds as `anim.cap` is.
- `mesh.cells` is `M` in row-major order; `mesh.core` is `M0` as row runs in cell indices (the cut list).
- `lift` values are `t_u` and `t_f` in pack px.
- About 25 to 30 KB per pack, mostly the field.
- `"skin"` joins `core.DERIVED_KEYS` and `RigLibrary.DERIVED_KEYS`: a re-skin inherits it, a new build must have its own.

Written by `python -m tools.rigkit.skin <race>[/<variant>] | --all`, and by `build_race` at the end of a rebuild, as `anim_parts.apply` is. Adds the one key and touches nothing else.

### 9.2 `item.json`

Only `"skin"` (6.1). Nothing derived is stored.

### 9.3 Computed at load or at `wear()`

Body mesh vertices, weights and tiers (once per pack; cache in `RigLibrary`), garment subdivision, fit, weights and tiers (per character and item at `wear()`).

## 10. Tests and the offline look

**Python**

| Command | Proves |
|---|---|
| `python -m tools.rigkit.skin --check [targets]` | block present, `labels_sha` current, bands do not overlap, a rigid zone of at least 4 px on each limb, shoulder seam within `1.5 * ly_u` of `J_u`, field exactly 0 at the torso origin and 3 at each fingertip, byte-stable on re-run, only `skin` differs from git |
| `python -m tools.rigkit.skin export-fixture` | writes `tests/fixtures/rig2_skin_fixture.json` |
| `python -m tools.rigkit.pose_check` (extended) | per race and key pose, bare and dressed: flipped triangles (must be 0), largest edge stretch, hole pixels inside the drawn silhouette at shoulder and elbow, palm-heel pixels outside the fist, bare-skin pixels showing through a garment that covers them in bind pose |
| `python -m tools.rigkit.anim_sheet ... [--cutout]` | skinned by default; `--cutout` draws wave 1's pieces for a before/after until they are deleted |

`anim_sheet.PosedRig` gains skinned pieces: a piece holds `verts, uvs, side, W, tris` and is drawn with `render.warp_mesh` after `skin.deform`, in the order of section 7.

First sheets to send: human, orc, dwarf_male, elf, naga_male; bare and with shirt, robes, chain, breastplate, leather; rest, walk, swing wind-up and hit, thrust wind-up and hit.

**Godot, headless**

| Test | Proves |
|---|---|
| `tests/rig2_skin_test` (new) | against the fixture, with a minimum check count: `sample_c` at 200 points per race, body mesh vertices and triangle indices per tier, weights, `deform` for 6 races x 8 poses, a soft garment's subdivided, fitted, weighted and deformed vertices for 3 items x 3 races, within 0.02 px. Identity pose returns the bind vertices. |
| `tests/rig2_posed_test` (changed) | node set and tree order of section 7; `Skel` has 7 flat bones; after `apply_pose` each bone's transform equals the posed affine; every skinned node's `get_bone_weights` equals the fixture; in `cpu` mode each node's `polygon` equals the fixture; `rigid` and `pieces` items build the nodes of 6.1; wear and remove mid-pose |
| `tests/rig2_parity_test` (unchanged) | static mode identical |
| `tests/rig2_bench` | 100 dressed characters, both skin modes: script ms per frame |

**Engine truth.** The one announced capture in `rig2_animation.md` section 11 also renders three posed characters in `bones` and in `cpu` mode and prints the pixel difference between the two and against the `anim_sheet` picture. That is the only proof that engine skinning matches the reference.

## 11. Wave 1: kept, changed, deleted

| Item | Fate |
|---|---|
| `Rigs/clips`, `clips.py`, `rig_clips.gd` | kept |
| `pose.py`, `rig_pose.gd`, pose fixture and test | kept unchanged. `fk` still returns `shoulder_s` and `elbow_s`; nothing draws with them. Remove them only together with the fixture, later. |
| `RigCharacter.set_animated`, `apply_pose`, `_bind`, `posed_xform`, `hold_pose` | kept; `apply_pose` also drives the bones |
| `Hand_s`, `Foot_s`, `Head`, `Bare`, fist, gloves, rigid items, held items | kept |
| `Body` and `Bare` cuts in animated mode | changed: cut by `skin.mesh.core`, not the arm cut-outs |
| `Arm_upper_s`, `Arm_fore_s`, `Joint_shoulder_s`, `Joint_elbow_s` | deleted from `RigCharacter` and `anim_sheet`; replaced by the `Skin*` nodes |
| `Item_<id>__<frame>` pieces, `RigFit.skin_cells`, `anim_sheet.split_cells` | kept only for `"skin": "pieces"` |
| `_order_arm_group`, `ARM_GROUP`, `arm_rank` | changed to the tier order of section 7 |
| `parts.upperarm_s`, `parts.forearm_s`, `parts.shoulder_s`, `parts.elbow_s`, `anim.cap`, `anim_parts.py`, the `--cutout` path | kept one wave as the before/after, then deleted in one change once the user accepts the skinned look. A pack with no `skin` block warns once and keeps its arms on the body. |
| `pose_check` gap and patch metrics | replaced by the metrics in section 10 |

## 12. Work order

| Package | Owns | Depends on |
|---|---|---|
| S1 Python reference | `tools/rigkit/skin.py`, `core.py` (`DERIVED_KEYS`, `cut_rects`), `build_race.py` hook, `Rigs/races/**/race.json` (`skin` key only), `tests/fixtures/rig2_skin_fixture.json` | none |
| S2 offline look | `anim_sheet.py`, `pose_check.py`, `tools/rigkit/out/anim/**` | S1 |
| S3 GDScript twin | `rig_skin.gd`, `rig_fit.gd` (`cut_rects`), `rig_library.gd` (`DERIVED_KEYS`, body mesh cache), `rig_character.gd`, `tests/rig2_skin_test.*`, `tests/rig2_posed_test.*`, `tests/rig2_bench.*` | S1 |
| S4 items | `"skin"` in `Rigs/items/*/item.json` | S2 sheets |
| S5 cleanup | row 10 of section 11 | user accepts the look |

S2's sheets go to the user before S3 is called done.

## 13. Constants

| Name | Value | Where |
|---|---|---|
| `B_IN`, `B_OUT`, `B_EL`, `B_WR` | 0.45, 1.10, 0.60, 0.45 | `skin.py` defaults; per pack in `skin.tune` |
| band length clamps | 0.45 `lx_u` (shoulder out), 0.30 of the limb (elbow, wrist) | `skin.py` |
| `FIELD_STEP`, `FIELD_MARGIN` | 8 px, 64 px | `skin.py`; stored in the block |
| `R_EXT` | 1.5 `ly_u` | `skin.py` |
| harmonic passes | 400 | `skin.py` |
| `C_SCALE` | 10000 | both |
| `SKIN_STEP` | 12 px | `skin.py`; the lines are stored |
| `GARMENT_CELL`, max `k` | 18 px, 4 | both |
| clip epsilon | 1e-4 px | both |
| fixture tolerance | 0.02 px | tests |

## 14. Risks

1. **Engine skinning is unverified until the capture.** Mitigation: `cpu` mode from the same data.
2. **Sections 4.3, 4.6, 5.1 and 5.3 are not in the prototype.** The lift-line clip and the rigid core are designed, not seen. S2 must render them before S3 depends on them.
3. **Elbow past about 120 degrees thins** under LBS. Tunable by band width or clip limits.
4. **Shoulder top stretches** by up to about 2x at rest (a 78 degree turn across a 73 px band). It read as cloth tension on the prototype shirt; a hard-edged pattern across the shoulder would show it.
5. **Packs whose arm touches the trunk outside the shoulder** (a hand painted on a hip) get a wrong seam set. `skin --check` catches it by the seam-distance rule; the cure is a label fix.
6. **Naga and other packs with `over_garment` anatomy near the arm**: the tail stays rigid at z 10 under the arm tiers. It looked acceptable on naga_male; not checked on the others.
7. **`race.json` grows by about 25 to 30 KB per pack** and all packs are rewritten once.
8. **Loose cloth under the arm** follows the harmonic field between arm and flank. Long hanging sleeves and wide robe skirts are the cases to look at first.
