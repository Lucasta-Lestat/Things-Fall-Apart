# cerebrals_male: second pass

**Verdict (race batch):** hold after 8 generations. Judge: Glossy, heavy outline, grey skin, human eyes; no corrective paint (credits).

**Changed in the spec (2026-11-28):** build slim (legacy forearm 2.0 % of span, the thinnest of all races).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Gloss and heavy outline were the judge's main reasons: the shared swatch sentence no longer asks for highlights and asks for a two-pixel contour. Watch the skin hue (legacy is lilac; the held set came out grey) and the eyes (large dark almond eyes, not human ones). The head is a big cranium (cap label face): keep the face a strip under it. Install with the defaults: install_plan now handles the dashed contour and the head ring that install_tilt15.py worked around.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.
