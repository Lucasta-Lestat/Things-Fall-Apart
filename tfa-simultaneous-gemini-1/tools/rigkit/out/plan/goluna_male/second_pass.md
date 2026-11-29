# goluna_male: second pass

**Verdict (race batch):** rejected after 12 generations. Judge: Feather coat lost on arms and chest; wings redesigned.

**Changed in the spec (2026-11-28):** build heavy.

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: feather coat lost on arms and chest; wings redesigned. As goluna_female: the guide's arms are smooth with a few tufts and the folded wings are blocky slabs. Retune the wings and arm feathers against legacy before painting.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Corrective pass (2026-11-28, p2d):** the spec was retuned to the judge's points (back plumage shrunk to legacy extent: 3-rod wing lobes, 3 flight feathers, 3-feather tail crest; pointed crown crest; slender hands palm 0.072x0.056, finger_r 0.0165, thin thumbs; tapered-arm, slender-hand, muscular-chest and slate-outline wording; no contour darken planned). Guide and the `p2d` snapshot are built, but the first Gemini call returned HTTP 402 (credits depleted), so there are 0 paintings. Next: `python -m tools.rigkit.gen_plan gen --race goluna_male --n 4 --tag p2d`. The installed tilt15 is still the rejected p2c_4.

**Third pass (2026-11-29, p3a): guide fixed, 0 paintings.** Spec changes: the beaded arm tuft blobs (the source of the puffy, cloud-like arms) were replaced by pointed feather rods (5 on the back edge of each arm, 2 smaller on the front edge of each forearm, labelled upperarm/forearm per side); arms tapered to the legacy wrist (upper_arm_r 0.086-0.072, forearm_r 0.068-0.044; the legacy wrist half-thickness is 0.053); finger_r 0.0185; wings rebuilt as one narrow covert lobe plus three parallel flight feathers lying close along its outer edge (folded, not fanned); tail crest shortened to the wing tops. Back plumage (white label) is now 0.0209 of span^2 against legacy 0.0278 and the rejected p2c 0.0585; width 0.344 of span (legacy 0.376). Head size 0.996 of legacy, core depth 0.289 (ok). Hands and arms words name a narrow palm, four separate fingers and a thumb, arms that taper to slim wrists. The heavy charcoal outline on the installed p2c_4 came from `contour: darken` at install: install the next pick with the painted contour first. The first Gemini call returned HTTP 402 (credits depleted) again. Next: `python -m tools.rigkit.gen_plan gen --race goluna_male --n 4 --tag p3a` (the p3a guide snapshot is in place). The installed tilt15 is still the rejected p2c_4.

**Corrective round retry (2026-11-29):** p3a guide re-checked by eye against legacy (wings now smaller than legacy, slim tapered arms, five-finger hands; arm feather rods read a little spiky, watch for spines in the painting). `gen --tag p3a` again returned HTTP 402 (prepaid credits depleted) on the first call: 0 paintings, nothing installed. Same next step once credits are topped up.
