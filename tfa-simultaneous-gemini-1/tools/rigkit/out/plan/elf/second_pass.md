# elf: second pass

**Verdict (race batch):** rejected after 12 generations. Judge: Over-muscled; hair mass smaller and darker; face now shown.

**Changed in the spec (2026-11-28):** build slim (legacy is slender; the forearm measure drafts average at 3.3 % of span); ear_len 0.15 -> 0.133 (guide ear reach was 18.2 % of span against legacy 16.3 %); cap strands from the crown, wave 1.0 (curly).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Judge: over-muscled; hair mass smaller and darker; face shown. The guide's deltoid caps and pecs are now smaller. Watch: the hair stays pale golden and as big as the guide's mop, the fringe over the brow so only the nose tip and chin show.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

## Third pass (2026-11-28, hair fix) - BLOCKED on credits

Judge rejected p2c_2's hair as a pinwheel / cauliflower rosette (scalloped ring outline). Spec changed:
the regular `hair_bushy` ring and fringe ring are replaced by eight hand-placed asymmetric `rod` locks
(back-left / back-right / top tufts, a left mid lock, side locks over the ear roots, two fringe locks);
strands side part -1, n 11, wave 0.35, seed 5; hair tint (215,175,118); prompt rewritten as a loose
shaggy forward-swept mop (dome, face_paint, hair_paint) and "lean, defined" arms; head_scale 1.195
(headsize 0.997). Guide is ready. `gen --tag p3a` failed: HTTP 402 credits depleted on the first call,
0 images made. Re-run `python -m tools.rigkit.gen_plan gen --race elf --n 4 --tag p3a` when credits return.
Previous spec saved by the painter; elf/tilt15 is still the p2c_2 install.
