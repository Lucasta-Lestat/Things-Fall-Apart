# goatmen_male: second pass

**Verdict (race batch):** rejected after 12 generations. Judge: Horn shape wrong; great helm breaks (horns lie over the shoulders).

**Changed in the spec (2026-11-28):** build average. Horns not retuned.

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: horn shape wrong; great helm breaks because the horns lie over the shoulders. Legacy ram horns rise and curl back and down; the guide's sweep out almost flat. A horn change cannot be judged without paint, so it is left to the painter: try a tighter ram curl and look at guide_t15_tint.png first. Install: a shoulder cut that ends under a horn now falls back to the guide's cut on that side by itself and horn windows stay trunk; add --snap-symmetric if the head label leaks down the chest fur (install_goatmen.py is no longer needed).

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.
