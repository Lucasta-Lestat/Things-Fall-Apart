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

**Painter pass 4 (2026-11-29, 8 images, Gemini).** Crown-ray `cap.strands` dropped; the hair flow is now
5 combed-back lock chains (`lock_*` rods on the cap: from the widow's peak back over the head, wavy,
short outward flicks), head_scale 1.156 (headsize 1.00). `p4a` (4): all four read clearly female (bust,
soft face, slim shoulders); p4a_3 has the softest arms and cleanest outline. `p4b` (4, broader flatter
lock rods): finer hair but muscular arms, p4b_1 a front-view camera; not used, spec restored to the p4a guide.
Installed `p4a_3` as `tilt15` with `hair=paint` (clean hair/face cut; head frame 11.44 vs legacy 11.34 world
px, +0.9 %). Gate: 28 ok, 1 WARN (spear: handle 7.1 wide vs fist 6.5, the shared spear-shaft issue).
Gate IoU in `check` is 0.87 only because the pale feet blend into the grey ground; install IoU 0.992.
Watch: hair locks are rope-like and more orderly than the legacy's wild waves.

**Corrective pass p5 (2026-11-29, 4 images, Gemini).** The judge rejected p4a_3 because its hair looked like Medusa
snakes: round rod locks with bulging tips. In the guide, those lock chains are now broad sheets that taper to
a point at both ends. They follow the same combed-back paths and overlap into one mass. Six hooked, pointed flicks
are mirrored round the rim. The ears now lie on the hair. The swatch is now the legacy hair edge and shoulder
(hooked flicks and wavy sheets). Prompt words: flat jet-black hair in broad swept layered sheets, thin tapered
pointed ends. `p5a`: candidates 1 and 2 match the guide; 3 and 4 swept the hair far out of the silhouette.
**Installed p5a_2** as `tilt15` (hair=paint, IoU 0.944, install IoU 0.993, head frame 11.35 against legacy 11.34
world px). The gate gives 29 ok, 0 WARN. A thin face-label rim along the hair tips (642 px) was relabelled as
hair by hand in `labels.png`. If the pack is rebuilt with `install_plan --race`, the rim comes back and has to be
relabelled again. Watch: the mane is a straighter, more orderly fan of swept sheets than the legacy's curly waves.
It has no snake heads. The bust and slim shoulders are unchanged from p4a.

**Painter pass 6 (2026-12-05, 12 images, Gemini).** Held reason: hair a symmetric spiky fan, face near frontal.
Cause: the p5 guide itself was a mirrored fan of pointed `sheet_*` / `flick_*` rods with `cap.fwd -0.6` baring the
whole face. All of those rods are gone. The hair is now the promoted human_female recipe (smooth wide cap, soft
`hair_bushy` lumps, `hair_long` on the shoulders) plus a second ring of lumps (`mane_lumps`) for a scalloped mane
outline, and the cap overhangs the brow so the face is a short strip. Words: long loose tousled wavy black hair.
- `p6a` (smooth cap, head_scale 1.34): hair right in 4 of 4 but painted 10-16 % past the guide; install refused.
- `p6b` (mane_lumps, head_scale 1.185): 4 of 4 usable; p6b_4 installs at head +5.1 %.
- `p6c` (head_scale 1.135 to absorb the painted flicks, body-only symmetry): **p6c_1 installed** as `tilt15`
  (`--hair paint --contour darken`; install IoU 0.937; head frame 11.27 vs legacy 11.34 world px, -0.6 %; span matched).
  p6c_2 traced the guide exactly (IoU 0.99) but reads as a tidy cloud; p6c_3, p6c_4 blew the hair out / frontal face.
- `--contour darken` is required: without it the ashen feet and lower belly are keyed out as ground.
- Hair flick tips outside the guide's hair were relabelled hair with `relabel_hair_flicks.py` (this folder), 1537 px;
  re-run it and `build_race vampire_female/tilt15` after any re-install.
Gate: 29 ok, 0 WARN, 0 FAIL. Watch: a straight-cut fringe with a small centre point where legacy has a long
V-shaped fringe; pale eyes under dark lids (legacy: dark slits); hair wisps show beside `dark_hood` (as on legacy).
