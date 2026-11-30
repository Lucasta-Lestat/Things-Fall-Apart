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

## Third pass, round 2 (2026-11-29, hair guide redone) - BLOCKED on credits again

The 2026-11-28 rod locks radiated outward from the head centre like a splat, which would paint as the
same rosette. `cap.strands` is removed: `strand_field` only makes rays from one point (the crown, or a
centre / side parting), so no knob gives a forward sweep. The hair is now the cap plus 23 `rod` segments
laid on the cap surface (each segment's z = cap surface + dz, lock roots sunk 0.35 into the cap):
five wavy locks combed from the back of the head to the brow and converging on a ragged fringe of
pointed tips, two side locks hugging the outline over the ear roots, two short flicks at the back
corners, one back tuft. `dome`, `face_paint` and `hair_paint` now say "combed forward from the back of
the head" and never name the crown. headsize 0.997, ears 16.31 % vs legacy 16.33 %, core depth 0.3014.
`gen --tag p3a` (guide snapshot p3a.*) failed with HTTP 402 on the first call: 0 images. Re-run
`python -m tools.rigkit.gen_plan gen --race elf --n 4 --tag p3a` when credits return.
elf/tilt15 is still the p2c_2 install.

## Third pass, painted (2026-11-29, credits back) - 12 generations

- `p3b` (guide as above): rosette gone in all 4, but 1-2 painted lank, long curtain hair over the face and
  3-4 copied the rods literally as dreadlocks.
- `p3c` (hair words: layered medium-length locks in loose C-waves, nothing "long"): p3c_1 tousled but a
  mirrored chevron (regular again, narrow); 2-4 curtains.
- `p3d` (plus: the mop swept forward and over toward the image left, each lock turned differently, filling
  the hair area): **p3d_3 chosen**, a tousled side-swept asymmetric mop with the fringe over the brow, nose
  tip and chin below. Installed as `elf/tilt15` with `--hair paint` (the painted mop is narrower than the
  guide's hanging side locks; 9725 px of guide hair became skin). Spec `install` = p3d_3, hair paint.
- Gate (`check --races elf/tilt15`): 28 ok, 1 WARN spear (73 % of the handle inside the hand; legacy also
  WARNs on spear and on boots/sabatons stretched x0.59, which tilt15 no longer does).
- `compare`: head frame 10.45 vs legacy 9.98 world px (+4.7 %).
- Watch: curls are bolder and swirlier than legacy's fine shaggy strands, hair a little paler/creamier; the
  chest shows more pec and belly modelling than the slender legacy.

## Fourth pass (2026-11-29, corrective) - 8 generations

Judge rejected p3d_3: bold S-swirl lobes reading as ringlets, a narrow column (hair 0.237 of span vs
legacy 0.262, gap to the ears), creamy highlights, beefy modelled torso.

- Guide: `cap.wide` 1.05 -> 1.32 and every hair rod's x scaled by the same factor, so the hair reaches the
  ear roots (guide hair 0.268 of span); `ear_len` 0.11 -> 0.0906 keeps ear reach 16.38 % (legacy 16.33);
  `head_scale` 1.195 -> 1.11 (guide headsize 0.967, because paint lands about 5 % over the guide).
- Words: "loose, shaggy, layered mop of many fine wavy strands ... uneven ragged tips, softly tousled,
  spreading wide ... to the roots of the ears, ragged fringe swept forward over the brow", the p3d
  sweep-to-image-left sentence kept, "slender, lean, smooth torso with soft gentle modelling". No curl,
  swirl or S-curve words.
- `p4a` (wide 1.25, head_scale 1.175): all four fine shaggy strands, no ringlets. p4a_4 was best but
  installed at head frame 10.97 vs 9.98 (+9.9 %), so the head was shrunk for p4b.
- `p4b`: 1, 2 and 4 are curtain mop-tops (2 hides the face); **p4b_3 chosen**, a shaggy side-swept mop
  with the fringe over the brow, nose tip and chin below, slender torso. Hair 0.260 x 0.271 of span
  (legacy 0.262 x 0.270). Installed as `elf/tilt15`, `--hair paint`: hair label 47.2k px, 273 x 282
  (legacy 50.8k, 277 x 275). Head frame 9.62 vs legacy 9.98 world px (-3.6 %).
- Gate: 28 ok, 1 WARN spear (73 % of the handle inside the hand; spear item art, not this race).
- Watch: hair is a little darker / more amber than legacy (mean 194,149,97 vs 206,167,115 at game
  scale) and straighter, side-parted rather than legacy's loose rounded waves; faint pec line and navel.
