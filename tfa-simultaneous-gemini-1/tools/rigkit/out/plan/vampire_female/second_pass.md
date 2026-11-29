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

**Third pass (2026-11-29):** held because it read male (flat broad chest with pectoral lines, navel, sharp
deltoids and biceps, square shoulders). Guide reworked: the `bust` preset (flat lobes on the pec shelf)
replaced by two round `breasts` blobs flanking and below the chin as in legacy; narrower shoulders and a
small deltoid cap (shoulder_half 0.315, delt_r 0.06, pec_half 0.095); the spiky curl rods removed, a lumpy
hair_bushy ring plus a wide hair_long spread over the shoulders; head_scale 1.16 (headsize 1.002), core
depth/span 0.3045. Prompt: woman's bust and soft stomach, sloping feminine shoulders, porcelain-smooth
arms, wavy matte black hair "as matte as soft wool". NOT painted: Gemini HTTP 402 on the first call of
`p3a` (0 images). Next: `gen --race vampire_female --n 4 --tag p3a` when credits return.

Retry 2026-11-29 01:27: still HTTP 402 on the first call of `p3a` (0 images). Spec and guide unchanged; same next step.
