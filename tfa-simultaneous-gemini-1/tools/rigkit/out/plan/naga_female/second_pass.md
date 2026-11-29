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
