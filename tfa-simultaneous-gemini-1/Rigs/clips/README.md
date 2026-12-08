# Rig2 animation clips

How the engine uses them: `docs/design/rig2_animation.md` sections 4 and 5.

Built today (`clips.json`, 18 clips): `idle`, `walk`, `swing_right`, `swing_left`,
`thrust`, `thrust_left`, `shoot`, `shoot_left`, `bow_draw`, `guard_2h`, `swing_2h`,
`thrust_2h`, `hit_react`, `death`, `death_mirror`, `cast`, `cast_left`, `cast_self`.
Not built: `shield_guard`, `drink`, `cheer`, `laugh` (drafts in `src/`).

| File | What | Edit by hand? |
|---|---|---|
| `src/_rig.json` | rest pose, per-clip rest policy, units | yes |
| `src/<name>.json` | one clip as authored (bind-relative) | yes |
| `clips.json` | every built clip resolved to absolute values; the only file the game reads | no, it is built |

## Edit and rebuild

```
python -m tools.rigkit.clips build     # src/ -> clips.json
python -m tools.rigkit.clips check     # schema + invariants; prints the clip list
```

Run both from the project folder after any edit in `src/`. `check` fails if
`clips.json` does not match what `build` would write, so never edit
`clips.json` itself. `build` needs nothing outside `Rigs/clips`; `check`'s
death rule also reads the human race pack in `Rigs/races` (the arm draw tier).

After a rebuild, refresh the fixtures that hold clip samples and run their tests:

```
python -m tools.rigkit.pose export-fixture     # tests/fixtures/rig2_pose_fixture.json -> tests/rig2_pose_test
python -m tools.rigkit.skin export-fixture     # tests/fixtures/rig2_skin_fixture.json -> tests/rig2_skin_test, rig2_posed_test
```

`tests/rig2_weapon_tip_test` records where the weapon is drawn at each `hit`
mark, so a change to an attack clip moves its numbers.

## How the game plays them

- `Characters/rig2/rig_clips.gd` (`RigClips`) loads `clips.json` once.
  `RigAnimator` samples it.
- **idle / walk**: picked by ground speed (walk above 6 world px/s). The walk
  clock advances with distance: one cycle per 60 world px
  (`RigAnimator.stride_world`). Both loops are sampled on a 60 Hz grid and
  cached, so a key that lasts under 1/60 s can be missed.
- **Attacks are phase-locked to gameplay, not played by time.** The marks map
  the game's attack phases onto the clip: WINDUP runs 0 to `windup_end`, the
  first half of STRIKE `windup_end` to `hit`, the second half `hit` to
  `strike_end`, RECOVERY `strike_end` to `length`. The melee hit frame is the
  middle of STRIKE, so the pose at `hit` is what is on screen when damage is
  dealt, whatever the weapon's speed. A clip's own `length` only sets the
  proportions.
- **Which clip** (`RigAnimator.action_for(damage_type, hand, two_handed)`):

  | damage type | main hand | main hand, two-handed item held in both hands | off hand |
  |---|---|---|---|
  | slashing, bludgeoning | `swing_right` | `swing_2h` | `swing_left` |
  | piercing | `thrust` | `thrust_2h` | `thrust_left` |
  | ranged_arrow | `bow_draw` | `bow_draw` | none |
  | ranged_bullet | `shoot` | none: the arm is aimed by IK | `shoot_left` |

  `thrust_left` falls back to `swing_left` if the clip is missing. For a
  bullet the bridge draws the hand that holds the gun when the attacking hand
  holds none and the other one does (`Rig2Bridge.attack_pick` / `gun_hand`).
  | spells | a cast clip (below) | | |

- **The two-handed stance.** A character holding a two-handed item (item.json
  `hold.grip2`) with the off hand free stands and walks with `guard_2h` laid
  over its main arm, and the off hand is solved onto grip2 every frame
  (docs/design/rig2_animation.md 5). The 2H clips only move the MAIN arm; the
  off arm follows the weapon.
- An attack clip overrides only the channels it lists; the other arm, and the
  feet if the clip leaves them out, keep idling or walking.

## A source clip

```json
{
  "name": "thrust", "length": 0.6, "loop": false, "hold_last": false,
  "rot":  {"upperarm_r": [[0, 0], [0.16, 22], [0.23, 15], [0.3, 84], [0.44, 80], [0.6, 0]],
           "hand_r":     [[0, 0], [0.16, -71], [0.23, -60], [0.3, -56], [0.44, -55], [0.6, 0]]},
  "elev": {"upperarm_r": [[0, "rest"], [0.16, 74], [0.23, 68], [0.3, 0], [0.44, 30], [0.6, "rest"]]},
  "pos":  {"root": [[0, 0, 0], [0.16, 0, -0.06], [0.3, 0, 0.13], [0.44, 0, 0.08], [0.6, 0, 0]]},
  "scale": {},
  "marks": {"windup_end": 0.16, "hit": 0.3, "strike_end": 0.44}
}
```

(Abridged: the real file also drives `forearm_r`, `torso` and the feet.)

- **Keys** are `[t, value]`, or `[t, x, y]` for `pos` and `scale`. Add `"smooth"`
  as a last element to ease into that key (smoothstep); the default is linear.
- **`rot`** (degrees): `upperarm_s`, `forearm_s`, `hand_s` (s = `l`/`r`), `head`,
  `torso` (yaw). Arm angles are local and measured from the T-pose bind. The
  right arm's positive angle brings the hand to the front; the left arm uses the
  negative value for the same picture. `_r` is the main hand.
- **`elev`** (degrees, 0 to 90): `upperarm_s`, `forearm_s`. 0 is full length in
  the plane; larger is shorter. Hands have no elevation.
- **Rest references.** An arm `rot` or `elev` key may say `"rest"`, `"rest+N"`
  or `"rest-N"` instead of a number: the channel's rest value from `_rig.json`
  (rotations already signed for the side, so `"rest"` on `upperarm_l` is minus
  the right arm's) plus N. `build` resolves them; `clips.json` holds numbers
  only. Use them wherever a key means "the rest pose", so a new rest is one
  edit to `_rig.json`.
- **`pos`**: `root`, `head`, `foot_l`, `foot_r`, in units of the race's
  `torso.lx` (half the shoulder span). +Y is the facing. Feet follow the root.
- **`scale`**: `torso` only (the breath).
- **`marks`** (seconds, each on a key time): required on attack clips. `hit`
  must be the key where the attacking hand is furthest forward.
- **Blade heading.** A sword sits 60 degrees off the hand's axis toward the
  front (`Rigs/skeleton.json` `hands.hold.angles`). Its screen heading is
  `torso + upperarm + forearm + hand + 60` for the right arm; 90 is the facing.
  So the blade points along the facing when the four rotations add up to 30.
- **`{"mirror_of": "swing_right"}`** is a whole clip: `_l`/`_r` swapped, every
  rotation negated, position x negated. It uses the source clip's policy unless
  `_rig.json` names its own.
- **`"draft": true`** keeps a clip out of `clips.json`. `shield_guard`,
  `drink`, `cheer` and `laugh` are raw imports parked this way; `check` lists
  them.
- **`"aux"`**: named scalar tracks with no pose channel, keyed like the others:
  `reach`, `hand`, `string`, `twang`, `aim` (only these names; times sorted inside
  `[0, length]`; `build` adds the end holds; `mirror_of` copies them; `clips
  dump NAME` shows them). `bow_draw` uses them for the string hand:
  `reach` = weight of the string hand's IK, `hand` = draw depth (0 = the string
  at rest, 1 = full draw, `hold.string.draw` world px, capped by the pack's
  `max_draw_ratio` and by the anchor clamp below), `string` = 1 while the
  string runs through the fingers, `twang` = the released string's middle as a
  share of the draw depth. `shoot` uses `aim` = the weight of the bullet's
  aim yaw on the torso (below).

## Two-handed clips (`guard_2h`, `swing_2h`, `thrust_2h`)

- Right arm only (plus torso, root and, for the swing, the feet of
  `swing_right`); policy `absolute`, so the keys are the values shown.
- `guard_2h` has ONE key time (it is a pose, `hold_last`). `swing_2h` and
  `thrust_2h` must START and END on `guard_2h`'s arm values, so the stance and
  the attack meet without a jump.
- Write angle unwraps explicitly (-182.4, not 177.6): keys are interpolated as
  written.
- The blade heading rule applies with the two-handed hold angle (60 degrees);
  `check` measures the 2H pre-jab against the guard pose and holds `swing_2h`'s
  hit to 30 degrees of the facing, `thrust_2h`'s to 12.

## The bow (`bow_draw`)

- Marks 0.35 / 0.375 / 0.40: WINDUP (ranged_arrow 0.35 s) is the draw, STRIKE
  (0.05 s) the release, RECOVERY (0.25 s) the return, so gameplay's durations
  map one to one.
- **Stave rule**: the bow is held at 120 degrees (`hold.angle` of the shortbow);
  `torso + upperarm_r + forearm_r + hand_r + 120` must be 180 +/- 10 at
  `windup_end` and `hit`, so the stave lies across the aim line with the string
  toward the archer.
- `check` also wants: aux `string` 1 and `hand` 1 at `windup_end`, `hand` never
  going back over [0.12, windup_end], `string` 0 after `windup_end`, and the
  human's bow hold point at least 0.75 of the arm chain ahead of the shoulder
  line at `windup_end`.
- The `_l` keys are a fallback pose (the hand at the chin) for an archer whose
  off hand cannot work the string; with a string hand the IK replaces them by
  the `reach` weight.
- **Anchor clamp** (engine and `pose.py`, not clip data): the drawing fist never
  goes back past the head joint along the draw line, whatever `hand` says
  (`RigPose.bow_draw_point` / `pose.bow_draw_point`). naga_male and goluna_male,
  whose arms are short against the bow, anchor at the head; every other race
  draws the full depth. A clip edit cannot pull a hand behind the head.

Policies in use: `swing_right`, `thrust`, `thrust_left`, `shoot`, `bow_draw`, `cast`, `cast_self` "ends"; `idle`, `walk`,
`guard_2h`, `swing_2h`, `thrust_2h`, `death` "absolute"; `hit_react`
"additive".

**Renders** (offline, no Godot): `python -m tools.rigkit.anim_sheet --race human
--clip swing_2h --outfit leather_boot,greatsword --gif`, `--clip thrust_2h
--outfit leather_boot,glaive`, `--clip idle --outfit leather_boot,glaive` (the
stance), `--clip bow_draw --outfit leather_boot,shortbow --frames 10 --gif` (the
string drawn as the engine draws it); `--overview bow_draw 0.35 --outfit
leather_boot,shortbow` (every race at full draw, with the second hand and the
string). `--clip hit_react --outfit leather_boot,longsword --push 1,0 --gif`
(the flinch laid over idle, pushed toward pack +x; `--over swing_right` lays it
over the attack held at its hit mark, where only the head moves); `--clip
death --outfit chain_shirt,leather_boot,kettle_helm` and `--clip
death_mirror`.

## The hit flinch (`hit_react`, policy `additive`)

- Its keys are OFFSETS, added by the engine to whatever frame is showing
  (`RigPose.add_flinch_flat`, `pose.add_flinch`); the built clip carries
  `"additive": true` and no rest pose is merged in.
- Authored for a blow from straight in front: a push toward pack -Y. The engine
  turns the `pos` offsets onto the real push and scales the twist (`rot.torso`,
  `rot.head`) by the push's sideways share, then everything by the strength
  (0.7 to 1.3).
- While an attack plays or an arm is aimed, only the head flinches (the hand
  chain is guarded), so a flinch never moves a weapon off its phase-locked pose.
- `check`: length 0.3 to 0.5 s; every track starts and ends at 0; rot within
  15 degrees, elev within 20, pos within 0.25 `torso.lx`; every channel peaks
  at the same key (the first after 0, printed as `peak 0.06`).

## Death (`death`, `death_mirror`)

- Policy `absolute`, `hold_last`: from the rest pose to a body lying on its
  back seen from directly above, then held as the corpse. `death_mirror` is
  `{"mirror_of": "death"}`.
- `check` (lying rules, at the last key unless noted): length 0.8 to 1.4 s;
  every arm elevation at most 10 (one forearm may stay at 25); root y at most
  -0.3 and |root x| at most 0.1; `scale.torso` y 1.15 to 1.3 at the end and 0.9
  to 1.3 throughout; head y + root y at most -0.9 (the head lies past the
  shoulder line); root y + foot y within -0.1 to 0.3 at every key (the feet
  stay put); `death_mirror` the exact mirror.
- **Arm draw tier**: on the human pack at 30 Hz the elbow-behind-the-shoulder
  test (`ARM_BEHIND`, -0.03) may change at most once per arm and never between
  0.15 and 0.6 s, so an arm does not pop under and back over the garments mid
  fall.
- In game the clip starts at the rest pose but is cross-faded in over 0.12 s
  from the frame shown at the kill (frozen by `RigAnimator.set_dead`), so a body
  killed mid-swing, in the 2H guard or mid-draw does not snap to rest first.

## Spell casts (`cast`, `cast_left`, `cast_self`)

- 0.9 s, policy `ends`, marks `charge` 0.15, `push` 0.38, `windup_end` 0.45,
  `hit` 0.5, `strike_end` 0.6. `cast_left` is `{"mirror_of": "cast"}`;
  `cast_self` is its own source. No foot tracks.
- **Phase lock with a retimed windup.** AttackAnimator's CAST_WINDUP lasts the
  ability's `cast_time` (0.3 s to 2 s and more), so the windup is not mapped
  linearly: the gather `0 -> charge` takes `min(charge, D/3)` s, the push
  `push -> windup_end` the last `min(windup_end - push, D/3)` s, and the hold
  `charge -> push` fills the rest (`RigPose.cast_time` / `pose.cast_time`).
  CAST_RELEASE maps as STRIKE (its midpoint is `hit`), CAST_RECOVERY as
  RECOVERY. Instant spells (no CAST states) play a short flick from
  `windup_end`.
- **Which clip and which arms**: the bridge picks per cast
  (`Rig2Bridge.cast_pick_for`, docs/design/rig2_animation.md 6.5): the casting
  hand if it is free (empty or a spell shape), else the other hand; `cast_self`
  for a self-targeted spell. A hand that holds a weapon is masked out
  (`RigAnimator.mask_slots_kept`) and keeps idling, walking or guarding; a
  two-handed wielder's off fist lets go of grip2 for the cast.
- **Back to back.** The game lets the next cast start in the last one's
  CAST_RELEASE / RECOVERY (`current_cast` clears at the windup's end), so the
  animator can go straight back to CAST_WINDUP. The bridge picks the new cast
  again (a timed `cast_committed`, or CAST_WINDUP after a later state or with
  its timer gone back) and `RigAnimator.set_cast` blends the whole frame from
  the one shown over `CAST_RESTART` (0.25 s) instead of snapping to `t` 0.
- `check` (cast rules): marks in order and on key times; policy `ends`; no
  feet; |root| at most 0.1; `scale.torso` within 1.0 to 1.06; the casting hand
  near the midline at `charge` (within 0.6 `torso.lx`); its heading at `hit`
  within 15 degrees of the facing, elevation at most 5; `cast_self`
  symmetric and widest at `hit`; `cast_left` the exact mirror; no arm draw tier
  flip at all.
- Look at them: `python -m tools.rigkit.anim_sheet --cast-sheet` (six races x
  bare, robes, longsword, glaive, shortbow, sword and shield, plus cast_self
  and aimed rows; `out/anim/cast_sheet.jpg`, about 3 minutes) and
  `--cast-time S` (a strip of one cast with an S-second windup).

## Guns (`shoot`, `shoot_left`)

- 0.46 s, policy `ends`, marks `windup_end` 0.20, `hit` 0.23, `strike_end`
  0.26. `shoot_left` is `{"mirror_of": "shoot"}`. Main arm, torso and head
  only: no foot tracks, so the feet keep idling or walking.
- **Phase lock.** ranged_bullet's phases are 0.20 / 0.06 / 0.20 s (scaled by
  the attacker's speed) and the bullet leaves at WINDUP -> STRIKE, so the SHOT
  pose is `windup_end`. The arm is up and level on the facing from 0.15 to 0.20
  (the plateau: the bullet direction is read off the drawn muzzle there).
  `hit` 0.23 is the KICK: the hand back about 0.8 `torso.lx`, the forearm
  foreshortened and the muzzle about 16 degrees outward. 0.26 settles, the
  recovery lowers the arm to rest.
- **Muzzle heading** = `torso + upperarm_r + forearm_r + hand_r + hold.angle`
  (pistol -10); 90 is the facing.
- **Aim yaw (engine, not clip data).** The bullet flies along the facing, or
  along the weapon tip -> aim point line if that is within 0.35 rad of it
  (gameplay's rule). The bridge works out that angle each frame
  (`RigPose.gun_aim_target` / `pose.gun_aim_target`) and the animator adds it to
  the torso yaw, weighted by the aux `aim` track (0 at rest, 1 over the plateau
  and the kick), turning at most 360 degrees a second; a new attack snaps to it.
  So the drawn muzzle points where the bullet goes. The target is never fed
  back from the moving drawn tip: one target for the raise, one solved on the
  plateau (`Rig2Bridge.gun_settle`, the yaw whose turned tip the rule agrees
  with), the bullet's own angle latched from the shot on (rig2_animation.md 6.6).
  A gun with no item pack (`chrome_smoker`) plays no clip and keeps the arm IK.
- `check` (gun rules): marks in order and on key times; policy `ends`; no feet;
  the plateau (the last 25 % of the windup) moves the hand under 0.02 `torso.lx`
  and the muzzle under 1 degree; the muzzle within 3 degrees of the facing and
  elevation at most 5 at `windup_end`; at `hit` the hand 0.5 to 0.9 `torso.lx`
  back and the muzzle 10 to 20 degrees out; aux `aim` 1 at `windup_end` and
  `hit`, 0 at both ends; no arm draw tier flip; `shoot_left` the exact mirror.
- Look at them: `python -m tools.rigkit.anim_sheet --sheet gun`
  (`out/anim/gun_sheet.jpg`: six races x pistol, pistol + iron_shield, pistol
  in the off hand with a longsword, a pistol in each hand; plus aimed rows that
  turn the torso +/-15 degrees). `--sheet thrust_left`
  (`out/anim/thrust_left_sheet.jpg`) draws the off-hand thrust the same way.

## Rest policy (`_rig.json` `policy`)

Clips are authored from the T-pose (0 = arms straight out). The policy says how
a clip's arm channels meet the hanging rest pose when built:

| Policy | Effect on each arm channel the clip drives |
|---|---|
| `ends` | first and last key become the rest pose; elevation goes rest, 0, rest |
| `start` | first key only; elevation rest, then 0 |
| `relative` | every key is added to the rest pose, at rest elevation |
| `absolute` | used as written (idle, walk: authored on the rest pose) |
| `additive` | used as written, as offsets; no rest merge, elevation range not checked (`hit_react`) |
| none listed | used as written at full arm length (elevation 0) |

An `elev` track written in the clip always wins over the policy's. An arm
channel a clip does not mention stays at rest when the clip plays.

`rest` is given for the right arm; the left arm negates the rotations. Changing
the rest numbers is an edit to `_rig.json` and a rebuild: idle and walk
(`absolute`) are written as rest references (`"rest+2"`), and so are the rest
keys of every authored `elev` track that an `ends` / `start` policy does not
fill (the attack, shot and cast clips) and death's first key. Check the
death clip's next keys and the attack wind-ups by eye after a change.

## What the sources look like and why

`src/` is authored by hand, by looking at `tools/rigkit/anim_sheet.py` renders
(`python -m tools.rigkit.anim_sheet --race human --clip thrust --gif`).

- **Rest** (`_rig.json`), "relaxed hang" (the user's pick, 2026-12-08): rot
  74 / 10 / -26, elev 60 / 50 (it was 78 / 12 / -32, elev 78 / 70). The arms
  hang angled slightly forward so they show their length: the upper arm at
  half its length (cos 60 = 0.5), the forearm close to the facing (74 + 10 =
  84) at 0.64 of its length. The hand heading (58) is unchanged and a
  compromise: an open hand would like 90 (fingers along the facing), a held
  sword would like about 30 (blade along the facing). At 58 the open hand
  splays 32 degrees outward and a sword points forward and 28 degrees inward.
  `check`: the rest hand is 0 to 1.30 `torso.lx` ahead of the shoulder line
  (this rest: 1.29).
- **idle**: the rest pose with a small breath (2 degrees of upper-arm rotation,
  2 to 3 of elevation), written as rest references, so it follows the rest.
- **walk**: the arms swing by ELEVATION (a forward arm gets longer, a back arm
  shorter) plus 5 degrees of upper-arm rotation; the hand rotation cancels the
  torso yaw and that swing exactly (`hand = rest - 3 s - 5 s`), so a held blade
  keeps one heading. Feet: 0.30 `torso.lx` back (the foot tucks under the trunk)
  but only 0.13 forward: there are no legs, so a foot that slides further
  forward floats free of the body. Torso yaw 3 degrees.
- **swing_right**: tucked turn-out (0.075, still foreshortened: no pre-jab),
  wind-up behind the shoulder with the blade pointing back (0.15), full-length
  sweep round the outside (0.235), HIT with the arm ahead-right and the blade
  16 degrees inward of the facing (0.32), follow-through across the body with
  the blade pointing left (0.48), then a recovery that travels back to rest.
- **thrust**: the fist is held back beside the ribs with the blade
  already along the facing (0.16). The elbow stays level with the shoulder line
  or just in front of it (upper arm 22 degrees, lifted 74; forearm 90, lifted
  66) and the wind-up reads from the trunk leaning back (root -0.06, torso -14):
  an elbow drawn BEHIND the shoulder line sends the arm under the trunk's
  garments (`ARM_BEHIND`) and the elbow stood up above the shoulder as a knob
  of bare skin beside the head. Then the upper arm swings under the shoulder while
  foreshortened so the fist runs straight forward (0.23), HIT at full length,
  blade exactly along the facing (0.3). The right foot steps into it and the
  left stays planted.
- `check` invariants: at `hit` the blade is within 12 degrees (thrust) or
  30 degrees (swing) of the facing; no sample of the wind-up puts the hand
  forward of rest; `strike_end` is not the end pose; the rest hand is 0 to 1.30
  `torso.lx` ahead of the shoulder line; `swing_left`, `thrust_left` and
  `shoot_left` are the exact mirrors of `swing_right`, `thrust` and `shoot`.
- **Tuned on the human.** The attack clips extend the arm at `hit`. On a race
  drawn larger than its `body_size_mod` says (the orc) the weapon is drawn 16 to
  29 px past its melee reach (`docs/rig2_in_game_testing.md` section 0.6).

## Where the sources came from

`python -m tools.rigkit.clips import` read the old generator once (read-only)
and applied the first authoring pass (marks, torso yaw, the walk foot slide,
the idle breath). It refuses to run again over existing files; `--force`
overwrites every hand edit in `src/` with that first, rejected state (and
`check` then fails), so do not use it. Old pixel offsets
were divided by `import_span_px` (233.5).
