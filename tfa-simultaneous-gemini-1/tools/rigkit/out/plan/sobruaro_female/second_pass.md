# sobruaro_female: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build slim. Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** The legacy head is ribbed like a cactus; the guide is smooth. Name the ribs in note if the paint drops them.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Painted 2026-11-28 (set p2a, 4 calls):** spec fixed against the legacy first: legacy has human hands (four slender fingers + thumb) and five-toed feet, so the 3-toe claw `foot` was removed and the hand/feet words changed; "stocky" dropped (legacy is lean); `note` names the head ribs. p2a_3 chosen (IoU 0.959, depth 0.294), installed as tilt15. p2a_1 also passes but ribs its shoulders and bust; p2a_2 and p2a_4 fail IoU (p2a_4 head oversized). Face strip is a little larger and grimmer than the legacy's shadowed brow-and-nose.
