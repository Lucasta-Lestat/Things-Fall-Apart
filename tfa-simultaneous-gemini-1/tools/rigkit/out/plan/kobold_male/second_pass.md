# kobold_male: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build average. Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Watch the matte scale finish and the horn count against legacy.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Painter (2026-11-28, set p2a, 4 calls):** all 4 passed the auto gate (IoU 0.927-0.960). Installed p2a_1 as kobold_male/tilt15 (IoU 0.956, core depth/span 0.295, install guide IoU 0.966, 18 frames, head snap x1.05). Scaled like the legacy art, 5 clawed fingers and 4 clawed toes per side, symmetric. Head frame 7.58 vs legacy 7.79 world px (-2.7 %). Gate: legacy 4 WARN / 25 ok, tilt15 1 WARN (spear fist width, same as legacy) / 28 ok. Differences from legacy: horns are straighter and shorter (legacy's long horns sweep up in a curve), and the belly plates are cream all the way down (legacy shades orange under the chest). p2a_3 (IoU 0.960) is the backup, with smoother skin and fewer scales drawn.

**Label fix (2026-11-28, 0 calls):** the judge rejected the labels of p2a_1 (painting kept). (1) A head-label lobe leaked onto the chest plates on image-left beside the snout: fixed with `snap_symmetric: true`. (2) The two small cheek spikes the painting added (not in the guide) were trunk: `p2a_fix.guide_labels.png` is `p2a.guide_labels.png` with those spikes (horn-coloured pixels + their contour, 1032 px) painted head; the other p2a_fix.guide files are copies of p2a.guide. Spec `install`: painting p2a_1.png, guide p2a_fix.guide, snap_symmetric. Rebuild: `python -m tools.rigkit.install_plan --race kobold_male --match kobold_male/default`. Result: 18 frames, head area x1.01 of the guide's, head-label mirror IoU 0.968, head frame 7.58 vs legacy 7.79 world px (-2.7 %). Gate: legacy 4 WARN / 25 ok, tilt15 1 WARN (spear fist width) / 28 ok.
