# mephistkin_female: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build slim; cap strands from the crown, wave 0.8. Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Legacy: a wild black curly mane spreading over both shoulders and big curled horns. Watch gloss on the black hair and the horn shape.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Painted 2026-11-28 (p2a, p2b, p2c; 12 calls).** p2a: good likeness but a heavy fringe over the eyes and glossy hair. p2b (face text rewritten: parted hair falling to each side, matte charcoal and slate shading): matte hair, but faces turned masculine and one traced the guide's angular hair wings as flat dark blades. p2c (note: soft feminine face, wings as soft wavy locks): chosen **p2c_2** (IoU 0.917, depth/span 0.295), installed as `mephistkin_female/tilt15` (head frame radius 16.95 vs legacy 16.46 world px). Watch: horns sweep straight out where the legacy horns curl up; face is larger and more visible than legacy's (standard camera); hair strands falling on the chest are cut by torso items.

**Corrective pass (2026-11-28, 0 calls).** The judge found ground grey trapped inside the mane (a 36 px patch in a crown curl, a 6 px speck at the lower-left hair edge). The keyer keeps ground that hair walls in. I did not change shared code. Instead `p2c_2_clean.png` is `p2c_2.png` with every enclosed ground-grey patch (not connected to the canvas edge) filled with the median of the dark paint around it: 95 px at the crown curl, a cluster at x 477-488 y 517-523, and about 15 single pixels. The spec's install block now points at it (`p2c.guide`). Reinstalled: opaque grey (r=g=b, 100-150) in body.png went from 48 px to 2, and both of those are single anti-aliased rim pixels at real holes in the hair. `hair: paint` was tried. It is a no-op here ("label kept"), so the spec keeps the guide's hair.
