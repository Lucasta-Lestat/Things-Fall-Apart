# goblin_female: second pass

**Verdict (race batch):** rejected after 4 generations. Judge: Glossy scalp; nose and warts lost; legionnaires_armor FAIL.

**Changed in the spec (2026-11-28):** build slim.

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: glossy scalp; nose and warts lost; legionnaires_armor FAIL. The gloss request is gone. The warts and the tan nose are guide features; if the paint drops them again, add one positive sentence to note. Ear reach matches legacy (21.7 % against 20.8 %).

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Corrective pass p2b (2026-11-28):** judge rejected p2a_2 for 14 dark crown pits. Spec: 5 uneven light-topped wart domes (wart colour [146,160,82]), prompt names 'a few small raised knobbly warts ... lighter yellow-green top and a soft shadow on its lower side'. 4 generations; p2b_4 installed as tilt15 (IoU 0.979, depth/span 0.289). Warts now read as raised bumps.
