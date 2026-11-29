# vampire_female: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build slim; ear_len 0.085 -> 0.099; cap strands from the crown, wave 0.9. Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Legacy: wild curly black hair. Watch gloss on black hair.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Corrective pass (2026-11-28, after the judge rejected p2c_3):** spec and guide reworked, NOT painted yet
(Gemini HTTP 402, credits depleted on the first call of tag p2d; 0 images made). Changes: female read
(bust 1.8, look/torso/arms words for a slender woman with a modest bust), face strip uncovered
(cap.fwd -0.6, so brow and eyes are face-labelled in the guide), small heart-shaped face words, short
upward ears as an `ears_up` feature lying on the hair (ear_len 0), lumpy curl-tipped hair rim (curl_*
rods + wider hair_bushy), matte curly hair sentence, head_scale 1.212 (headsize 1.002). Core depth/span
of the new guide is 0.308, at the top of the 0.22-0.309 band. Next: `gen --tag p2e` when credits return.
