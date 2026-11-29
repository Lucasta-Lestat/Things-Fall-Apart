# human: second pass

**Verdict (race batch):** rejected after 5 generations. Judge: Orange lozenges read as eye slits; hair straight where legacy is curled.

**Changed in the spec (2026-11-28):** build heavy; cap strands from the crown, wave 1.0, n 44 (curly).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: orange lozenges read as eye slits; hair straight where legacy is curled. The strands carry the curl; watch the face strip for eye shapes.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

## Painter result (2026-11-28)

- Spec: look/skin/line words now say fair peach skin and a reddish-brown contour (legacy samples ~RGB 214,165,140); prompt note keeps the nose tip skin-coloured; strands part moved crown -> centre after p2a (the guide's radial crown swirl was copied literally by p2a_2).
- p2a (crown strands): p2a_4 chosen (IoU 0.946, depth/span 0.288, 5 fingers and 5 toes each, no eye or brow marks, natural nose). p2a_3 good hair but red nose; p2a_1 eye slits; p2a_2 radial swirl.
- p2b (centre strands + nose note): p2b_3 had the best centre parting but two brown brow bars under the fringe; p2b_4 orange nose; p2b_1 tight small curls; p2b_2 no parting.
- Installed p2a_4 as human/tilt15 (install IoU 0.957, 18 frames, head snap x1.02). Head frame radius 13.28 (legacy) vs 13.57 world px. Fit gate: legacy 20 ok / 8 WARN / 1 FAIL, tilt15 28 ok / 1 WARN (dagger inside fist, same as legacy) / 0 FAIL.
