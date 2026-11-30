# naga_female: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build slim. Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Watch the scales staying matte and the slim build.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

## Painter result (2026-11-28)

- p2a (4): all pass the gate, but every face was a scowling crocodile (heavy brow ridges, ridged snout), unlike the legacy's calm big-eyed snake face.
- Spec fix: `dome`, `face_tilt`, `face_paint` now name large six-sided head plates, large round pale silver slit-pupil eyes, a short smooth snout and a calm gentle expression; `arms_paint` / `torso_paint` softened.
- p2b (4): faces now match the legacy. Chosen **p2b_4** (IoU 0.978, depth/span 0.279). Installed as `naga_female/tilt15` (guide IoU 0.991, 18 frames, head snap x1.04). Head frame radius 11.37 vs legacy 11.23 world px.
- Fit gate: legacy 28 ok / 1 WARN, tilt15 28 ok / 1 WARN (dagger pommel inside fist, same on both).
- Open: head plates read a little like a turtle shell (larger, more regular than legacy); bust barely readable at this camera; shoulders still fairly broad (guide-driven).

## Corrective pass (2026-11-28): judge rejected p2b as a turtle

- Spec: `dome` / `face_*` now name small overlapping snake scales flowing back from the snout over a long, narrow,
  tapering snake head with a pair of slightly larger plates between the eyes (no hexagons); `torso_*` a slender
  feminine torso with a soft rounded bust under fine lavender scales; feet smooth, rounded, four short soft toes.
  Guide: snout widened at the root and lengthened (`root [0,0.6,-0.25]`, `len 0.95`, `r [0.82,0.40]`, `droop 0.25`)
  so the head tapers out of the skull; `belly_half` 0.1854 -> 0.155; `brow` 0.6. Head size unchanged (1.002).
- p2c (4, all pass): every head is now a snake head. Chosen **p2c_4** (IoU 0.949, depth/span 0.278): long tapering
  head, plates between the eyes, scale rows down the snout like the legacy. Installed as `naga_female/tilt15`
  (guide IoU 0.956, 18 frames, head snap x1.02); head frame radius 11.37 vs legacy 11.23 world px.
- p2d (belly tucked behind the chest `belly_depth_s` 0.15, slimmer `leg_r`, a scaled-chest note) was never painted:
  HTTP 402, credits ran out. Spec reverted to the p2c guide; try p2d next pass if the pale band under the bust bothers.
- Fit gate: legacy 28 ok / 1 WARN, tilt15 28 ok / 1 WARN (dagger inside the fist on both).
- Cape/pack checked by eye (render.compose): pack fine; red_cape's back collar rim arcs behind the head up to about
  the head's top edge on tilt15 (higher above the head on legacy), plus small skin gaps at the cape's shoulder seams on
  both. Item/fit issue, not this race.
- Open: a lighter band with a soft rim under the bust remains (milder than p2b's plastron); legs still short scaled
  columns with four toes (legacy has the same columns, softer toes); bust readable but modest.

## Third pass (2026-11-29): guide fixed, not painted (HTTP 402)

- Held because the bust read as one wide pale crescent (plastron) and the feet had a net texture.
- Cause in the guide: the `bust` preset draws two wide flat lobes (rx = 0.92 x pec_half at x = +-0.95 x pec_half)
  that meet at the centre, sit below the pec ledge and only take a `size` knob, so they made one shelf; with
  `belly_half` 0.155 a wide belly crescent with a dark rim showed under the snout tip.
- Spec: `bust` is now a mirrored body `blob` (label body, core) at [0.135, 0.17, 1.36], r [0.088, 0.085, 0.095]:
  two separate round forms either side of the snout tip, high enough to cover the pec ledge. `belly_half` 0.10,
  `belly_depth_s` 0.15 (narrow belly column between and below the busts). `torso_paint` / `feet_paint` ask for the
  arms' small overlapping lavender scales over the whole torso and the feet, one even tone; the breasts are named
  once (the blob's guide sentence). Guide depth/span 0.2767, head size unchanged (1.002).
- Look: `p3_guide_vs_legacy.jpg` (legacy top, new guide below).
- p3a: the first call returned HTTP 402 (prepaid credits depleted) after three retries; nothing was painted, the
  installed tilt15 is still p2c_4. Next painter: run `gen --race naga_female --n 4 --tag p3a` as is.

## Third pass retry (2026-11-29): still HTTP 402

- Guide re-rendered (depth/span 0.2767, ok) and checked beside the legacy: two separate round bust forms either
  side of the snout tip, narrow belly between them. `p3_guide_vs_legacy.jpg` was rebuilt (the previous file showed
  an elf by mistake): legacy on top, new guide below.
- p3a: the first call again returned HTTP 402 (prepaid credits depleted) after three retries. Nothing painted,
  nothing installed; tilt15 is still p2c_4. No OpenAI fallback used. Next painter: top up Gemini credits, then
  `gen --race naga_female --n 4 --tag p3a`.

## Third pass painted (2026-11-29, credits back)

- p3a (4, guide unchanged from the p3 fix): all pass (IoU 0.979 / 0.965 / 0.976 / 0.955, depth/span 0.278-0.281).
  Every candidate now shows two separate round bust forms either side of the snout tip, covered in the same scales
  as the arms; no pale crescent or plastron rim. Feet carry the arms' scales with four short blunt toes.
- Chosen **p3a_1** (IoU 0.979, depth/span 0.280): crispest scale rows, calm big-eyed face. Installed as
  `naga_female/tilt15` (match naga_female/default, guide IoU 0.991, 18 frames, head snap x1.04). Head frame radius
  11.27 vs legacy 11.23 world px. Spec `install` block now names p3a_1.png.
- Fit gate (naga_female default + tilt15): 56 ok / 2 WARN / 0 FAIL; the WARNs are the dagger inside the fist, one per pack, same as before.
- Open: the scalp reads as rounded overlapping scales where the legacy has a few large plates; the head dome is a
  little rounder; hands are smoother (fewer visible scales) than the legacy's.
