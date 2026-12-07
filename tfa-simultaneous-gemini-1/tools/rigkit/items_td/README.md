# Item specs for `gen_item`

One JSON file per worn item: `<item>.json`, where `<item>` is the id of the ORIGINAL pack in
`Rigs/items/`. `tools/rigkit/gen_item.py` holds no per-item data; everything a painter tunes is here.

```bash
python -m tools.rigkit.gen_item list
python -m tools.rigkit.gen_item guide   <item>                 # guide.png, guide_mask.png, swatch.png, guide.json
python -m tools.rigkit.gen_item prompt  <item>                 # print the prompt, no API call
python -m tools.rigkit.gen_item gen     <item> --n 4 --tag r1  # paint (GEMINI_API_KEY), then check
python -m tools.rigkit.gen_item check   <item> r1              # r1_check.json, r1_sheet.jpg, r1_<n>_iou.png
python -m tools.rigkit.gen_item install <item> tools/rigkit/out/items_td/<item>/r1_3.png --id <item>_td
python -m tools.rigkit.gen_item sheet   <item>                 # <item>/compare.jpg: original vs <item>_td
python -m tools.rigkit.gen_item promote <item>                 # <item>_td becomes Rigs/items/<item>
```

Outputs go to `tools/rigkit/out/items_td/<item>/`. `install` writes `Rigs/items/<item>_td/`
(`art.png`, `item.json`); a new `art.png` needs a Godot `--import` pass before the engine can load it.

Gate after an install or a promote: `python -m tools.rigkit.check --items <item> --list` (fit, helm size, eye line, toes). Posed look, dressed: `python -m tools.rigkit.anim_sheet --race human --clip swing_right --outfit <item> --gif`.

`promote` moves the `_td` art, frames and mesh into `Rigs/items/<item>/`, which keeps its id, layer
and `item_ids`, deletes the `_td` pack, and files the old art as
`tools/rigkit/out/items_td/<item>/original.png`. From then on that file is "the ORIGINAL art" for the
swatch, `ground: auto`, the guide tint and `tone_match`. `ingest --legacy` skips promoted packs.

A repaint must be recognisably the SAME item as the original (same materials, colours, trim and
design), only seen from the race camera. Prompt text is phrased positively only: name what is
there, never what is absent.

## Fields

| Field | Meaning |
|---|---|
| `shell` | `torso`, `bucket`, `brim`, `open`, `hood`, `foot` or `back`. Sets the slot (torso / head / feet / back) |
| `swatch.box` | `[x0, y0, x1, y1]` crop of the ORIGINAL `Rigs/items/<item>/art.png`: the material reference shown to the model, the source of `ground: auto`, and the target of `tone_match`. Pick a patch of the main material with as little empty background as possible |
| `ground` | `auto` (default), `blue`, `green` or `magenta`: the key colour. `auto` = the key hue farthest from the swatch's hues; a colourless swatch (steel, black cloth) gets green |
| `tint_pct` | Luminance percentile of the original art the guide's flat tint is read above (default 65). Lower = a darker guide |
| `tone_match` | 0..1 (default 0). At install, pull the painting's mean colour and contrast (Lab) toward the swatch. Use it when a repaint drifts lighter, darker or tinted |
| `face`, `slide` | Head items with eye slots or a face opening. `slide`: `[back, forward]`, how far the item may move along the head's front-back line to bring its eye line onto the wearer's (`core.face_slide`), in head radii. The eye line itself comes from the guide (`visor`, below) and lands in `item.json` as `"face": {"eye": v, "slide": [...]}`; a spec `"face": {"eye": v}` overrides it for a shell without a visor |
| `encloses` | `true` = while worn, the anatomy of the item's slot is hidden. Head (`great_helm`): the wearer's whole head is hidden (ears, jaw, tusks, nose) and the race's `hair` overlay is drawn in its place, so hair the helm does not cover spills out from under it. Feet (`leather_boot`, `plate_sabaton`): the bare feet are hidden, so no toe shows past the boot. Copied to `item.json` by `install`. Default false |
| `over_hair` | Head items. `true` = cloth that goes over all the hair (`dark_hood`): fitted to the race's hair-inclusive `head` frame. Without it a head item is sized by the helm rule (`core.head_fit`: the head frame clamped to 1.15 x the skull, the skull not under 0.50 half shoulder spans; `docs/rigging_rewrite.md` 3.7). Copied to `item.json` by `install`. Default false |
| `skin` | Torso items, animated mode: `soft` (skinned with the arms; the default for a torso item), `rigid` (stays on the torso; the part past the shoulder is drawn over the arm: `breastplate`) or `pieces` (`docs/design/rig2_skinning.md` 5.1). `install` does NOT copy this field: it is a record of what `Rigs/items/<item>/item.json` holds; put `"skin"` back in `item.json` by hand after a re-install |
| `what`, `reads`, `look`, `paint`, `material` | The prompt's words: what the block-out is; how to read its forms; the finished item; how to paint it; the swatch's material. A string or a list of strings (joined). `{ground}` becomes the key colour's name |
| `hole_words` | Appended where the prompt names what the ground fills, e.g. `" and the round neck opening"` |
| `note` | Extra positive sentence(s) appended to the prompt (`gen --note` adds one more for a single run) |

### `torso` knobs

| Knob | Meaning |
|---|---|
| `build` | `neutral` (default): a smooth tailor's form of the proxy's proportions. `proxy`: the proxy race's own muscles (the accepted shirt pilot) |
| `sleeve` | `sleeveless`, `short` or `long`. Sets the item's frames: torso; + upper arms; + forearms |
| `layer` | 1..4, the torso draw layer (shirt 1 ... plate 4) |
| `inflate` | Clearance of the shell over the body, in half-span units (0.012 plate ... 0.020 padding) |
| `hole_clear`, `ring_r`, `hole_y` | Neck opening: radius beyond the neck, thickness of the collar ring, shift toward the front (+) |
| `sleeve_cover` | Share of the upper arm (short) or of the whole arm (long) the sleeve reaches |
| `sleeve_inflate`, `sleeve_taper` | Looser sleeve; sleeve that widens toward the cuff (0.25 = a quarter wider at the cuff) |
| `cap_x` | Sleeveless only: trunk forms further out than this share of the half shoulder width are dropped (1.01 = keep the shoulder caps, 0.62 = plate without them) |
| `clip_half` | Sleeveless only: cut the piece square at this share of the half shoulder width (straight arm holes) |
| `hip_wide` | Widen the trunk forms below the chest by this much (world units, 0.07 on the breastplate): a lower rim that flares over the hips. Raises cover on long-bodied legacy packs; above about 0.08 thin races WARN on spill |
| `flange` | Needs `clip_half`: draw a rolled band this wide (0.05) down each arm-hole edge, lighter than the plate and set off by a dark groove |
| `rim_steps`, `rim_step` | Draw the lower rim as this many stepped bands (2), each `rim_step` wide (0.024) |
| `skirt` | A robe: `{"hem": 0.02, "flare": 0.02, "wide": 0, "front": 0, "top": 1.0}`. A wall from the hips to `hem` above the floor, hugging the body footprint; `wide` / `front` push it out, `flare` widens it toward the hem |

### Head knobs

| Shell | Knobs |
|---|---|
| `bucket` | `pad` |
| `brim` | `pad`, `brim` (brim radius over the crown's), `brim_drop`, `brim_slope`, `brim_thick`, `crown`, `forward`, `ridge` (0 = none) |
| `open` | `pad`, `spikes` (count), `spike_len`, `spike_rise`, `spike_gap_deg` (front arc left free), `spike_base` (where a spike is rooted, as a share of the dome's radius: default 0.92 = inside the dome, 1.02 = on its surface, needed for steep upright spikes with `spike_rise` 4+), `cheek` (0 = none; size of the cheek guards), `cheek_in` (above 0: the guards become plates that curve in round the face toward the centre line, stopping `cheek_gap` x the head's half width short of it; `cheek` 1.8 = bands with eye gaps, 2.6 = a solid apron), `nasal` (0 = none; thickness of a nasal bar from the brow), `ridge`, `visor` (see below; use it instead of `cheek` / `nasal`) |
| `hood` | `pad`, `wide`, `drape` (cloth on the nape, 0 = none), `peak` (0 = round), `opening` (width of the dark face opening) |

### `visor` (open shell): the face guard as the camera sees it

`"visor": {}` (defaults) or a dict of overrides. A 3D face wall in the guide gets painted face-on, three
times too tall for the 15 degree camera (the first golden helm: eye holes over the beard). The visor is
authored on the picture instead, in head radii on the proxy's head frame (`u` across, `v` toward the front):

| Knob | Default | Meaning |
|---|---|---|
| `brow`, `brow_u`, `band` | 0.80, 1.10, 0.065 | The brow band: the arc `v = brow * sqrt(1 - (u / brow_u)^2)`, `band` thick |
| `front`, `front_u`, `plate`, `gap` | 1.38, 1.08, 0.11, 0.13 | The helm's front edge (same kind of arc); the cheek plates run along its inside, `plate` thick, and stop `gap` short of the centre line |
| `nasal`, `nasal_to`, `diamond` | 0.10, 1.24, 0.12 | Nasal bar from the brow band forward to `v = nasal_to`; the boss on the band |
| `slot_u` | 0.82 | How far out the eye slots reach |

The eye slots (between band and plates) are drawn dark in the guide and are part of the mask: they are
painted as opaque shadow, never keyed out, so the helm looks the same on every face. Their line is
written to `guide.json` as `face.eye` and copied to `item.json` by `install`. To replace an earlier
repaint of the same camera: `install ... --id <item>_td`, then `promote <item> --again`.

### `foot` knobs

`inflate`, `cuff` (height, 0.10), `cuff_wide`, `cuff_open` (share of the cuff's top that is open),
`toe_point` (0 round ... 1 long point), `toe_reach`. One boot, painted on the image-left foot; the
rig mirrors it. The cuff's open top is ground and is keyed out, so the wearer's leg shows through it.

### `back` knobs (cape, pack)

The guide is rendered WITH the proxy's trunk and arms as occluders: only what the camera sees past
the body is painted (the head is left out, so the collar behind it is painted; the race's head is drawn
over it). `install` makes two pictures on the same frames: `art.png`, the whole item plus the part the
trunk hides (filled from the painting's own colours, shaded), drawn under the body; and `over.png`, the
painting where it lies on the body (mantle, collar, clasp, straps), drawn again at the back slot's
`over_z` (above torso garments, under the head). `layer` 1 = cape, 2 = pack (straps over the mantle).
`item.json` `rise` = how far the item genuinely stands above the head on the proxy; the gate warns
beyond it.

| Knob | Meaning |
|---|---|
| `kind` | `cape` or `pack` |
| `layer` | 1 cape, 2 pack |
| cape: `inflate`, `mantle_low`, `front_max`, `v_open`, `clasp_out` | Mantle: cloth clearance; lowest z of its edge over the arms; how far forward it reaches; how fast its two front edges part below the clasp (a V) |
| cape: `collar_r`, `collar_tube`, `collar_back`, `clasp` | Rolled collar round the neck (thicker at the back) and the throat clasp |
| cape: `top`, `hem`, `half_top`, `half_hem`, `depth_top`, `depth_hem`, `wrap_deg` | The hanging body: a half-ellipse sheet round the back from the mantle to `hem` above the floor, widening to the hem; `wrap_deg` stops it short of the sides so its edges stay behind the arms |
| pack: `box_half`, `box_depth`, `box_h`, `box_top`, `squareness`, `flap`, `pockets`, `handle`, `bedroll` | The bag: a rounded block (superellipse exponent `squareness`) behind the shoulder blades, a top flap, side pockets, an optional top loop and bedroll |
| pack: `strap_x`, `strap_w`, `strap_t`, `strap_end`, `strap_out` | Shoulder straps shrink-wrapped over the trunk from the back (0 deg) over the shoulder (90) down the chest to `strap_end`, drifting `strap_out` outward |

## What the guide fixes and what it does not

- Frames are NOT read from the painting. They are the proxy's own anatomy, written to
  `guide.json` and copied into `item.json` by `install`. Changing a shell knob never moves a frame;
  it only changes what the painter sees. A painting that leaves the guide's outline is therefore
  misplaced on the body: keep IoU high (0.95+ on the pilots).
- `check` measures the painting against the guide with the same key `install` uses.
