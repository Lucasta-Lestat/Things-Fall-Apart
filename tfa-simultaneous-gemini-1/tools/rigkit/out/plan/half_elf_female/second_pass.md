# half_elf_female: second pass

**Verdict (race batch):** hold after 4 generations. Judge: Glossy wig-like hair in the wrong colour; new guide never painted (credits).

**Changed in the spec (2026-11-28):** build slim; cap strands with a centre parting, wave 0.7 (the spec already had strand forms st_*).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: glossy wig-like hair in the wrong colour. Legacy hair is wavy honey-orange with a centre parting, falling to the shoulders, plus a cloth chest band (kept by the spec's note). The new guide was never painted. Watch the hair colour against the swatch and gloss on the hair. Install with defaults (install_fix.py's two repairs are now in install_plan.key).

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Corrective pass (2026-11-28, set p2c, 4 generations):** the walnut ridges came from the guide itself: 204 generated `st_*` strand rods plus dense cap strands (n 40, wave 0.7) sculpted tight sideways corrugations that Gemini copied. Removed the rods, cap strands now n 16 / wave 0.15 / depth 0.16, `hair_long` widened to 2.0 and `locks` lengthened so the silhouette breaks past the skull over the shoulders. Hair and arm words rewritten (long S-shaped strands from the centre parting, soft slender arms). p2c_2 installed (IoU 0.943, depth/span 0.286, `hair: paint`). Remaining: gentle sideways waves on the sides of the crown, defined deltoids, faint grey in the finger notches. The next set (p2d words are in the spec) failed on HTTP 402: credits depleted.
