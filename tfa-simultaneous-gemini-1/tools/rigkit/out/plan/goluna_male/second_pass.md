# goluna_male: second pass

**Verdict (race batch):** rejected after 12 generations. Judge: Feather coat lost on arms and chest; wings redesigned.

**Changed in the spec (2026-11-28):** build heavy.

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: feather coat lost on arms and chest; wings redesigned. As goluna_female: the guide's arms are smooth with a few tufts and the folded wings are blocky slabs. Retune the wings and arm feathers against legacy before painting.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Corrective pass (2026-11-28, p2d):** the spec was retuned to the judge's points (back plumage shrunk to legacy extent: 3-rod wing lobes, 3 flight feathers, 3-feather tail crest; pointed crown crest; slender hands palm 0.072x0.056, finger_r 0.0165, thin thumbs; tapered-arm, slender-hand, muscular-chest and slate-outline wording; no contour darken planned). Guide and the `p2d` snapshot are built, but the first Gemini call returned HTTP 402 (credits depleted), so there are 0 paintings. Next: `python -m tools.rigkit.gen_plan gen --race goluna_male --n 4 --tag p2d`. The installed tilt15 is still the rejected p2c_4.
