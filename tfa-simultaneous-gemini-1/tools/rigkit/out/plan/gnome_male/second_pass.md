# gnome_male: second pass

**Verdict (race batch):** rejected after 8 generations. Judge: Glossy cap, pink bulb nose; head 6.9 % larger.

**Changed in the spec (2026-11-28):** build heavy (legacy forearm 4.0 % of span); the cap is marked as a hat.

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: glossy cap, pink bulb nose, head 6.9 % larger. The gloss request is gone from the shared prompt. Run gen_plan headsize before painting and nudge head_scale if in_game_head_now_vs_legacy is above 1.03. Watch the nose colour (skin, not pink).

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Third pass (2026-11-29, tag p4a, 0 generations: Gemini HTTP 402).** Held because the waiting tilt15 (p3a_3e) has a head 7.7 % over legacy: the painted curly tufts ran wider than the guide. Spec (recorded in the `notes` of `races_td/gnome_male.json`, "Painter pass 4"): `head_scale` 1.665 -> 1.59; the temple, side and jaw hair blobs replaced by one thin mirrored rod per side (temple to moustache corner); hair words now "thin soft wisps of fine straight silver hair". Guide headsize 0.951 of legacy, on purpose, since paint ran about 8 % over the guide before. Next: `python tools/rigkit/out/plan/gnome_male/gen_flat_cap.py p4a 4` once credits are back (this race paints through `gen_flat_cap.py`, not plain `gen_plan gen`). tilt15 is still p3a_3e.

**Fourth pass (2026-11-29, tags p4a, p4b, p4c, 12 generations).** Temple hair now paints as thin straight wisps in all 12 (no ornamental scrolls). Cap wording moved to "deep warm tomato red" after p4a came out orange; head_scale 1.645 for p4c after p4b_4 installed 5.1 % small. tilt15 = `p4c_2e.png` (p4c_2 with the skin warmed toward the legacy tone): head frame 9.11 vs legacy 9.16 world px, install IoU 0.984, fit gate 28 ok / 1 WARN (dagger pommel inside the fist, same as default). Open: small ears beside the cap; leaner arms and trunk than legacy.
