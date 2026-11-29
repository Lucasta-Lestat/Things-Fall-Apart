# orc_female: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build average (drafted heavy, capped); cap strands from the crown, wave 0.8. ear_len kept at 0.105 (the ear check suggests 0.074, but its legacy reach is dominated by the hair). Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** Legacy: shaggy copper-brown hair with pointed ears showing at the sides. In the guide the hair cap covers the ears: if the paint loses them, raise ear_len or narrow cap.wide and re-check headsize. Watch the bust.

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

**Painted 2026-11-28 (8 generations, p2a + p2b).** p2a (spec as drafted): 1 of 4 locked to the guide (IoU 0.99) but with a smooth radial helmet of hair; the other 3 grew the hair upward, enlarged the face and painted an orange nose (IoU 0.81-0.88). For p2b the spec got cap.strands n 24 / wave 1.0 / rim 10 (larger scalloped locks in the guide), "thick tousled mass" instead of "wild mane" in dome/face_paint, and head_scale 1.47 (headsize 1.005). Result: 2 of 4 passed the gate. Chosen p2b_1 (IoU 0.973, core depth/span 0.324, symmetry 0.99, green nose, 5 fingers and 5 toes). Installed with `hair: paint`: `hair: guide` labels skin beside the ears and under the fringe as hair, because the guide's bushy hair ring is wider than the painted hair. The spec's `install` block records it.

**Corrective pass (2026-11-28, 0 generations: Gemini returned HTTP 402 "prepayment credits are depleted" on the first p2c call).**
Spec changes, ready for the next paint with a new tag (p2c or later); guide re-rendered, headsize 0.998:
- Bust: `features.bust` is now a mirrored body-space blob (at [0.125, 0.205, 1.37], r [0.105, 0.08, 0.095]) that stands proud of the chest, so two round forms show right under the chin in the guide. The old `bust` preset sat inside the pec mass and never showed. Prompt: look / torso_tilt / torso_paint name "a full rounded bust with two soft round swells directly below the chin" and "broad soft hips".
- Hair: cap.wide 1.4, deep 0.85 (head frame unchanged), strands rim 14; guide hair width is 0.287 of span (legacy 0.296, p2b_1 0.219). Words: "wide wild mane of light golden-chestnut hair ... lighter sunlit gold highlights". After painting, sample the hair median against legacy RGB 143/112/74 and reject redder or darker results.
- Ears: ear_len 0.085 (was 0.105). The ear tips now poke a little past the wider mane, as in the legacy.
- Chin: jaw 1.5. The guide's face label now reaches the lower lip under the tusks.
Current install (still p2b_1): re-installed with guide `p2bj.guide` (the p2b guide plus jaw 1.5), `hair: paint`, `head_snap: false`. The face label now covers the chin and lower lip; gate unchanged. `compare_back.jpg` shows red_cape, shirt + cape, adventurer_pack and dagger: on tilt15 the cape's back band sits behind the hair, not above the head. The bust and hair-width problems are still in the installed art until the repaint.

**Third pass (2026-11-29, 0 generations: the first p3a call returned HTTP 402 "prepayment credits are depleted" after 3 retries; no OpenAI fallback by ruling).**
Spec fixes, guide re-rendered (`guide_t15_tint.png`), ready for the next paint with a NEW tag (p3a was used by the failed call; its snapshot was deleted, so p3a can be reused or start at p3b):
- Bust: `features.bust` blob moved forward and down to at [0.12, 0.235, 1.31], r [0.115, 0.08, 0.10]. The p2c blob (z 1.37, front at y 0.285) sat behind the chin and read as pecs; now two round breasts show clearly BELOW the chin and the feet still show under them. Guide core depth/span 0.324 (band 0.333).
- Ears: `ear_len` 0 and a mirrored `rod` feature `ears` (face label, core false) from [0.8, 0.85, -0.6] to [1.55, 0.8, 0.1], r [0.30, 0.04] in head units: a broad pointed ear in FRONT of the mane's lower corners, beside the face, tip rising slightly. The old ear_len rod started under the cap and only its tip showed past a mane wider than the legacy. `gen_plan ears`: reach 14.64 % vs legacy 14.89 %. `headsize`: 1.004.
- Words: look = "stout, full-figured orc woman ... full rounded bust right below her chin, a soft rounded belly and broad soft hips ... broad pointed ears ... strong, rounded arms" ("heavy-set muscular" and "thick" dropped); torso_tilt / torso_paint name "two large soft round breasts" below the chin; arms_paint "strong, rounded level arms of a sturdy woman, smooth and full, with gently shaped muscle"; face_tilt / face_paint put the ears "jutting out sideways at each side of the face, below the corners of the mane".
Installed tilt15 is unchanged (p2b_1); fit gate on orc_female/tilt15: 27 ok, 2 WARN (dagger/longsword hilt inside the fist, the known big-fist WARN), 0 FAIL.
Retry 2026-11-29 (tag p3b): the first call again returned HTTP 402 "prepayment credits are depleted" after 3 retries, so nothing was painted (0 generations). The empty p3b snapshot was deleted; calls.json logs the call. The guide was checked once more beside legacy: two breasts below the chin, and broad pointed ears beside the face under the mane corners. Paint with p3c or later once credits are restored.
