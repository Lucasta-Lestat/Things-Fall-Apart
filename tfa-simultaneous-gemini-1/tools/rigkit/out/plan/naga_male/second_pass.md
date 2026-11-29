# naga_male: second pass

**Verdict (race batch):** never painted (every call returned HTTP 402).

**Changed in the spec (2026-11-28):** build average; tail moved to the image left with a smaller curl (len 0.66 -> 0.48, curl 180 -> 150), as legacy has it. Never painted (no credits).

Shared changes for every race: the swatch sentence asks for soft matte shading in steps of the skin's own hue and a thin two-pixel contour (no highlights per muscle or on the scalp); haired races get a sentence on separate locks flowing from the crown; the build knob sets the deltoid caps and pectoral swells of the guide.

**For the painter:** A tail lying on the floor behind the body shows NORTH of the shoulders at this camera, so the loop above the arm is right for the standard even though the three-quarter legacy shows it lower. Watch the hands: the legacy world scale is tiny (README note on palm size).

The guide was re-rendered with these changes (`guide_t15_tint.png`; head size checked with `gen_plan headsize`, ears with `gen_plan ears`). Paint with a NEW tag. Sheet: `tools/rigkit/out/plan/second_pass_guides.jpg`.

## Corrective pass (2026-11-28, p2b / p2c)

**Tail ruling changed.** The north loop above was wrong for this race: at game size it framed the head like the
cape collar the user complained about, and it sat on the opposite side from the legacy. The legacy tail lies on the
floor IN FRONT of the body. The shared `tail` preset always leaves out past the back, so the spec now builds the tail
from 22 body-space `rod` features (`tail_00`..`tail_21`, label over_garment, core false), written by
`tail_s_curve.py` in this folder (edit its CTRL points and re-run it; it replaces every `tail*` feature). The tail comes
out from under the belly beside the image-right foot and sweeps down to the image right in a tapering S that ends
below the feet. Nothing is north of the shoulder line.

Prompt: belly described as a narrow head-wide column of pale belly plates with lavender muscle either side;
fingertips "smooth rounded lavender fingertips"; a note keeps the space above the head empty.

- p2b (1 of 4 painted, then HTTP 402 credits depleted): p2b_1 IoU 0.975, auto pass. Tail is right. Belly still a wide
  pale crescent (ruff) right under the snout and the fingertips still have pale claw caps. Installed as tilt15
  (better than p2a_4: no hoop over the head).
- p2c: 0 painted (402). Its guide narrows the belly bulge (`belly_half` 0.2044 -> 0.15, torso_tilt "narrow rounded
  upper belly"); this is in the spec now and UNTESTED. Next painter: paint p2d on it first.

## Third pass (2026-11-29, p3a): guide and prompt fixed, 0 painted (HTTP 402 again)

- Tail: `tail_s_curve.py` CTRL now gives the legacy topology: a round coil with a visible hole on the floor beside the
  belly under the IMAGE-LEFT arm, then behind the body, out under the right arm and down the image right in the old S.
  44 rods, R0 0.08. All floor points have y >= -0.22, so nothing shows north of the shoulder line.
- Belly: feature `belly_plates` (body blob, colour `belly` = [178,161,214], a shade over the legacy belly median
  166,148,201) is a narrow column at the sternum; the words say "light lavender ribbed belly plates ... the same
  lavender hue as the skin a shade lighter" (no "pale"); torso words ask for a V-shaped chest tapering to the waist.
- Tail and claws: "covered all round in the same lavender scales as the arms"; toes "short dark violet claws";
  fingers "scaled to its rounded lavender tip"; note "every scale of the body, belly and tail is a shade of lavender".
- Head size unchanged: headsize 1.003. Core depth/span 0.294 (ok).
- Limit: the "flat dome / shell" trunk outline is the anat rib-cage ellipsoid, whose half width is always
  `shoulder_half + 0.005` (gen_plan.primitives). No spec knob narrows the rib cage below the shoulders without also
  narrowing the shoulders, so a V taper cannot be built in the guide from this spec.
- Next painter: `gen --race naga_male --n 4 --tag p3b` on this guide (p3a holds the snapshot, no candidates).

## Third pass, retry (2026-11-29, p3b): 0 painted (HTTP 402 again)

- `gen --race naga_male --n 4 --tag p3b` on the unchanged p3a guide: the first call returned HTTP 402 (prepayment
  credits depleted) three times, then "[stop] no image credits". The guide was the same as p3a (same prompt), so the
  p3b snapshot was deleted. Nothing installed; tilt15 is still p2b_1. Paint on this guide once Gemini credits are topped up.
