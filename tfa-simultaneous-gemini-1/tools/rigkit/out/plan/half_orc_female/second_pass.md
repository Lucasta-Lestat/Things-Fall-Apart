# half_orc_female: second pass

**Verdict (race batch):** rejected after 8 generations. Judge: Reads male; glossy; one ear labelled trunk.

**Changed in the spec (2026-11-28):** build average; ear_len 0.125 -> 0.113; cap strands from the crown, wave 0.8, for the wild mane.

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: reads male; glossy; one ear labelled trunk. Watch the bust and soft belly (in the words), the wild mane's outline, and the ears showing through the hair. The ear-as-trunk label came from snap_head; ring_to_head and install option hair: paint now cover it.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Painter pass 2 (2026-11-28, 8 generations, p2a + p2b).** Spec: build slim (the average-build pec shelf plus the bust blob read as a muscled male chest), bust raised onto the chest (z 1.33), anat ear_len 0.105 (the top-level 0.113 was shadowed by anat 0.125), hair darkened to the legacy's measured 77/63/49, strands from a side parting with coarser wavy locks plus a `hair_paint` sentence (the crown strands were painted as a coconut starburst in p2a). Installed p2b_2 (IoU 0.978 check / 0.982 install, hair: paint) as tilt15; spec `install` block written.

**Painter pass 3 (2026-11-28, corrective, 0 generations: Gemini HTTP 402 credits depleted on the first call).** Spec prepared for the judge's hair/face fix, not yet painted: side hair lobes (`hair_side`, `hair_side2`) removed so the mane stays off the shoulders and bust; `hair_bushy` narrower (radius 1.12, arc 70-290); cap thick 1.5 / deep 0.9 (pulls the hairline back to bare a brow band; headsize 0.994); crown strands n18 wave 0.6 (radial from the crown = swept back seen from above); ears angled out and up (anat ear_len 0.092, ear_tilt [0.034, 0.065, 0.07]; reach 16.7 % vs legacy 16.3 %); words: swept-back mane from a bare heavy brow, fierce scowl, slitted eyes, broad flat nose, strong tusks (look, dome, face_paint, face_tilt, hair_paint, note). Pre-pass spec saved as `spec_before_p3.json`. Next: `gen --tag p3b` (p3a was snapshotted but has no paintings). tilt15 is still the rejected p2b_2 install.
