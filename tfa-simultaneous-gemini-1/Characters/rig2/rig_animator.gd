class_name RigAnimator
extends RefCounted
## Clip state for ONE RigCharacter in animated mode (docs/design/rig2_animation.md 5).
## The owner (Rig2Bridge, a test, a showcase) feeds inputs and calls update(delta) once
## a frame; update samples, blends, runs FK and calls RigCharacter.apply_pose.
##
## LAYERS, in order:
##   1. LOCOMOTION  idle or walk, picked by set_speed (world px/s), cross-blended in
##      sample space over BASE_BLEND seconds. The walk clock advances by distance
##      (speed * delta / stride_world), so the feet do not skate; idle by time.
##   2. ACTION  swing_right / swing_left / thrust laid over the channels that clip
##      drives (the other arm and, for the swings, the feet keep walking). Its clip time
##      is NEVER a clock of this class: set_attack(action, state, progress) maps the
##      gameplay AttackAnimator phase through RigPose.phase_time every frame, so the
##      picture cannot drift from gameplay timing. STRIKE progress 0.5 (the melee hit
##      frame) is the clip's "hit" mark exactly. Only the blend WEIGHT (ACTION_IN /
##      ACTION_OUT) runs on delta. A state outside WINDUP/STRIKE/RECOVERY releases the
##      action: it blends out holding its last clip time.
##   1b. STANCE  with a two-handed item (set_hold) the guard_2h pose is laid over the
##      main arm, ramped over STANCE_BLEND (snapped before the first update).
##   2a. CAST  set_cast(clip, phase, progress, windup_s, keep) drives the action layer
##      with a spell cast (cast / cast_left / cast_self) through RigPose.cast_time: the
##      windup is retimed by the ability's cast time, so the push lands on the effect.
##      `keep` (RigPose.KEEP_L / KEEP_R bits) masks the arm channels of a busy side out
##      (mask_slots_kept): that arm keeps its stance, grip or idle; torso, head and root
##      always follow the cast. A cast kept on the grip's off side lets go of the two-handed
##      grip by the action weight (layer 4) and takes it again as it blends out. A cast
##      set under an action still shown (another clip, side or mask, an attack, or the
##      same clip gone back in time: a new cast during the last one's release) does not
##      snap: the whole frame blends from the one on screen over CAST_RESTART.
##   2b. AIM  during bow_draw (set_bow + set_aim) or a cast (set_aim) the torso turns toward
##      the aim, at most RigPose.BOW_AIM_YAW_MAX degrees, by the action weight. During a shot
##      (shoot / shoot_left) the torso turns by set_gun_yaw's angle (the bullet's own rule,
##      RigPose.gun_aim_target), eased at GUN_AIM_TURN deg/s, x the clip's aux "aim" x the
##      action weight.
##   3. ARM IK  per arm, a pack-space target with an IK_RAMP ramp in and out
##      (RigPose.ik_arm); for attacks and casts that have no clip.
##   4. SECOND HAND  the off arm solved onto a point the MAIN hand carries
##      (RigPose.second_hand_flat, foreshortened IK, the main hand helping when the off
##      arm is short): grip2 of a two-handed item (set_hold; weight = stance), or the
##      bow's string at the clip's draw depth (set_bow; weight = the clip's aux "reach"
##      x action). An off arm aimed by set_arm_ik lets go (x 1 - its IK weight). With a
##      bow the string is drawn too (RigCharacter.set_bow_string, aux "string"/"twang").
##   Specs are PACK space (RigCharacter.two_hand_spec / bow_spec); the string is handed
##   to the rig in node space (posed transforms minus origin()).
##   2c. FLINCH  flinch(push, k): hit_react (an ADDITIVE clip, RigClips.additive) laid
##      over everything above, between the bow aim and the arm IK, for its 0.4 s
##      (RigPose.add_flinch_flat). The hand chain (torso, arms, root, feet) is guarded by
##      max(action weight, arm IK weights): during a committed strike (weight 1) only the
##      head reacts, so the hand, the weapon on it and its hit area are bit-identical to
##      the unflinched frame. The second hand comes after it, so the off fist still closes
##      on grip2 or the string. A hit during a flinch blends in (see flinch()).
##   5. DEATH  set_dead(true): the death clip (absolute, hold_last) replaces every layer,
##      blended in over DEATH_IN from the frame last SHOWN, frozen at the kill (swing,
##      grip, string hand and flinch included: no snap to the bare base); once it holds its last pose the
##      animator rests: update() does nothing until the rig's pose is touched by
##      something else. Clocks run on time (a paused tree, delta 0, freezes them).
## Facing is the owner's business (the node's rotation). No node, no autoload, no timer.
##
## COST. Everything per frame runs on RigPose's FLAT samples (one PackedFloat64Array,
## no dictionaries). The two loop clips are sampled on a CACHE_HZ grid and those samples
## are cached and shared by every character; the pose of a plain idle or walk frame is
## cached per race pack too, already in node space. So a character that only stands or
## walks does no sampling and no FK: one array look-up and RigCharacter.pose_xforms, and
## not even that while its grid step has not moved on (a paused game, a frame rate over
## CACHE_HZ). Blends, actions and IK sample and solve afresh (the action clip always at
## its exact phase time, never on the grid) and go through RigCharacter.pose_flat.
## set_lod(n) updates every n-th call with the summed delta. A two-handed fighter at
## full stance is a plain frame too: its cache row is the pack's plus "|" + the hold
## key (item|held_scale), filled with the stance and the second hand already solved, so
## standing or walking with a greatsword costs the same array look-up.

const IDLE: String = "idle"
const WALK: String = "walk"
const ACTIONS: Array[String] = ["swing_right", "swing_left", "thrust", "swing_2h", "thrust_2h", "bow_draw",
	"thrust_left", "shoot", "shoot_left"]
## The one-handed firearm shots (ranged_bullet): their torso takes set_gun_yaw's angle.
const GUN_CLIPS: Array[String] = ["shoot", "shoot_left"]
## deg/s the gun's aim yaw may turn (set_gun_yaw): no snap when the target moves or the shot ends.
const GUN_AIM_TURN: float = 360.0
## The spell casts (set_cast). Not in ACTIONS: those are the attack clips the old rig's
## interface lists (Rig2Bridge.actions), and a cast is no attack.
const CASTS: Array[String] = ["cast", "cast_left", "cast_self"]
const GUARD_2H: String = "guard_2h"
const BOW_DRAW: String = "bow_draw"
const STANCE_BLEND: float = 0.15  ## s, the two-handed guard in and out
const BASE_BLEND: float = 0.12   ## s, idle <-> walk
const ACTION_IN: float = 0.08    ## s, action weight 0 -> 1
const ACTION_OUT: float = 0.12   ## s, action weight 1 -> 0
const IK_RAMP: float = 0.12      ## s, arm IK weight in and out
const CACHE_HZ: float = 60.0     ## the grid the loop clips are sampled on
const HIT_REACT: String = "hit_react"
const DEATH: String = "death"
const DEATH_MIRROR: String = "death_mirror"
const DEATH_IN: float = 0.12     ## s, the layered frame -> the death clip
## s, a cast that restarts under a shown action (a new cast during the last one's release or
## recovery, a cast over a flick or an attack): the frame shown -> the new cast's frames
const CAST_RESTART: float = 0.25
## rad/s the flinch's push direction may turn when a new hit comes from another side (no
## jump of the shoved root: a retrigger moves it no faster than the clip itself does)
const FLINCH_TURN: float = 8.0
const _GROUPS: Array[String] = ["rot", "elev", "pos", "scale"]

## Above this speed (world px/s) the base clip is walk.
var walk_speed_min: float = 6.0
## World px the character travels in one walk cycle. Tunable: lower = quicker steps.
var stride_world: float = 60.0
## Poses applied so far (tests, bench).
var updates: int = 0
## Cast restarts blended from the frame shown (set_cast; tests).
var restarts: int = 0

static var _masks: Dictionary = {}   # clip name -> {group: Array of driven channels}
static var _mask_slots: Dictionary = {}     # clip name -> PackedInt32Array: the flat slots it drives
static var _mask_kept: Dictionary = {}      # "clip|keep" -> PackedInt32Array (mask_slots_kept)
static var _loop_flat: Dictionary = {}      # clip name -> Array of flat sample or null, per grid step
static var _loop_samples: Dictionary = {}   # clip name -> Array of sample or null, per grid step (loop_sample)
static var _loop_poses: Dictionary = {}     # "race/variant" -> {clip name: Array of pose_xforms array or null}
static var _gen: int = 1                    # goes up in clear_cache: instances drop what they hold
static var _clips_gen: int = 0              # the _gen the four numbers below were read at
static var _idle_len: float = 0.0
static var _walk_len: float = 0.0
static var _idle_n: int = 1                 # grid steps of the idle clip
static var _walk_n: int = 1

var _rig: RigCharacter = null
var _speed: float = 0.0
var _walk_w: float = 0.0
var _idle_t: float = 0.0
var _walk_t: float = 0.0
var _action: String = ""
var _action_t: float = 0.0
var _action_w: float = 0.0
var _action_on: bool = false
var _action_keep: int = RigPose.KEEP_BOTH    # the sides the driven (or blending out) action keeps
var _action_cast: bool = false               # ... and whether it is a cast (set_cast)
var _ik_on: PackedByteArray = PackedByteArray([0, 0])                           # per side (l, r)
var _ik_w: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
var _ik_target: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])
var _ik_any: bool = false                    # an arm is aimed or still ramping out
var _lod: int = 1
var _lod_i: int = 0
var _lod_dt: float = 0.0
var _flat: PackedFloat64Array = PackedFloat64Array()   # the sample last applied
var _sample: Dictionary = {}                 # the same as a dictionary, made when asked for
var _sample_ok: bool = false
var _seen_gen: int = 0                       # the _gen the three below were fetched at
var _seen_pack: String = ""
var _idle_poses: Array = []                  # this pack's slots of _loop_poses
var _walk_poses: Array = []
var _act_name: String = ""                   # the action clip the four below were read for
var _act_gen: int = 0
var _act_known: bool = false
var _act_keep: int = RigPose.KEEP_BOTH       # the keep _act_slots was masked with
var _act_marks: Dictionary = {}
var _act_len: float = 0.0
var _act_plan: RigPose.ClipPlan = null
var _act_slots: PackedInt32Array = PackedInt32Array()
var _last_step: int = -1                     # the loop grid step last applied (walk: + 65536), -1 = something else
var _last_serial: int = -1                   # the rig's pose_serial after that
var _hold: RigPose.HoldSpec = null           # two-handed grip (set_hold), PACK space
var _stance_w: float = 0.0                   # weight of the guard_2h stance and the grip
var _bow: RigPose.HoldSpec = null            # the bow's string hand (set_bow), PACK space
var _aim_on: bool = false
var _aim: Vector2 = Vector2.ZERO             # pack px (set_aim)
var _string_on: bool = false                 # the rig shows the drawn string
var _gun_yaw: float = 0.0                    # degrees the torso turns for a shot's aim (shown, rate-limited)
var _gun_yaw_target: float = 0.0             # ... and where set_gun_yaw asks it to go
var _gun_applied: float = 0.0                # degrees the last pose added to the torso for it
# the hit flinch (flinch()): on, clip time, amplitude, push direction (pack, unit; the
# direction shown and the one it turns toward)
var _fl_on: bool = false
var _fl_t: float = 0.0
var _fl_k: float = 1.0
var _fl_push: Vector2 = Vector2(0.0, -1.0)
var _fl_push_to: Vector2 = Vector2(0.0, -1.0)
var _fl_gen: int = 0                         # the _gen the five below were read at
var _fl_plan: RigPose.ClipPlan = null        # null: no hit_react clip
var _fl_slots: PackedInt32Array = PackedInt32Array()
var _fl_len: float = 0.0
var _fl_peak: float = 0.0                    # the clip's shared peak key time
var _fl_root_peak: float = 0.0               # |pos.root| there (torso.lx)
# death (set_dead)
var _death_on: bool = false
var _death_t: float = 0.0
var _death_w: float = 0.0
var _death_done: bool = false
var _death_clip: String = ""
var _death_plan: RigPose.ClipPlan = null
var _death_len: float = 0.0
var _death_from: PackedFloat64Array = PackedFloat64Array()   # the frame shown at the kill (DEATH_IN blends from it)
var _rs_from: PackedFloat64Array = PackedFloat64Array()      # the frame shown when a cast restarted (CAST_RESTART blends from it)
var _rs_w: float = 1.0                                       # ... and the blend's weight (1 = none)
var _shown_key: int = -1                     # the plain loop key last posed (as _last_step), -1 = a layered frame (_flat)
var _seen_hold: RigPose.HoldSpec = null      # the grip _fetch_poses' pack row was posed with (stance 1), else null


func _init(p_rig: RigCharacter = null) -> void:
	_rig = p_rig


## The character to pose. It must be in animated mode (RigCharacter.set_animated(true)).
## Two things are dropped:
##  - the pose serial remembered from the last rig. No rig's pose_serial is ever -1, so
##    the first update() poses the new rig even at an unchanged grid step.
##  - for a rig of ANOTHER pack, the pack whose two rows of the shared pose cache this
##    animator holds (_seen_gen = 0: fetched again before the next plain frame). The
##    serial alone does not do that when the first frames after setup() are layered
##    ones (a walk blend, an action, arm IK): they store the rig's serial, and the
##    first plain frame after them would then read the OLD pack's rows and write this
##    rig's poses into them, for every character of that pack.
func setup(p_rig: RigCharacter) -> void:
	_rig = p_rig
	_last_serial = -1
	if p_rig == null or _seen_pack != p_rig.race_id + "/" + p_rig.variant:
		_seen_gen = 0
		_seen_hold = null


func rig() -> RigCharacter:
	return _rig


## Back to idle at time 0, no action, no IK. The LOD setting is kept.
func reset() -> void:
	_speed = 0.0
	_walk_w = 0.0
	_idle_t = 0.0
	_walk_t = 0.0
	_action = ""
	_action_t = 0.0
	_action_w = 0.0
	_action_on = false
	_action_keep = RigPose.KEEP_BOTH
	_action_cast = false
	for i: int in 2:
		_ik_on[i] = 0
		_ik_w[i] = 0.0
	_ik_any = false
	_lod_i = 0
	_lod_dt = 0.0
	_last_step = -1
	_stance_w = 1.0 if _hold != null else 0.0
	_seen_gen = 0
	_aim_on = false
	_gun_yaw = 0.0
	_gun_yaw_target = 0.0
	_gun_applied = 0.0
	_hide_string()
	_fl_on = false
	_death_on = false
	_death_done = false
	_death_t = 0.0
	_death_w = 0.0
	_rs_from = PackedFloat64Array()
	_rs_w = 1.0


# ------------------------------------------------------------------ locomotion

## Ground speed in world px/s. 0 = standing. A new speed first runs the time a skipped
## pose (LOD) or defer() kept through the clocks at the old one, so the walk clock and
## weight do not depend on how often the character was posed (on screen, zoomed out,
## out of view): each frame's time goes at that frame's speed.
func set_speed(px_per_s: float) -> void:
	var v: float = maxf(px_per_s, 0.0)
	if v != _speed and _lod_dt > 0.0:
		var dt: float = _lod_dt
		_lod_dt = 0.0
		_advance(dt)
	_speed = v


func speed() -> float:
	return _speed


## The base clip the speed selects: "walk" or "idle" (the blend may still be under way).
func locomotion() -> String:
	return WALK if _speed > walk_speed_min else IDLE


## 0 = all idle, 1 = all walk.
func walk_weight() -> float:
	return _walk_w


## Clip seconds of the base clocks.
func idle_time() -> float:
	return _idle_t


func walk_time() -> float:
	return _walk_t


# ---------------------------------------------------------------------- action

## The clip for a gameplay attack: damage type as AttackAnimator.current_damage_type,
## hand "Main" / "Off" (also "r" / "l"); `two_handed` = the character holds a
## two-handed item with both hands (set_hold). ranged_arrow plays bow_draw (main hand);
## an off-hand thrust plays thrust_left (swing_left where clips.json lacks it); a
## one-handed firearm (ranged_bullet) shoot / shoot_left. "" when the type has no clip
## (spells; a two-handed gun: aim the arm with set_arm_ik instead) or clips.json lacks it.
static func action_for(damage_type: String, hand: String = "Main", two_handed: bool = false) -> String:
	var left: bool = hand == "Off" or hand == "l"
	var clip: String = ""
	if damage_type == "slashing" or damage_type == "bludgeoning":
		clip = "swing_left" if left else ("swing_2h" if two_handed else "swing_right")
	elif damage_type == "piercing":
		if left:
			clip = "thrust_left" if RigClips.has("thrust_left") else "swing_left"
		else:
			clip = "thrust_2h" if two_handed else "thrust"
	elif damage_type == "ranged_arrow":
		clip = "" if left else BOW_DRAW
	elif damage_type == "ranged_bullet":
		clip = "" if two_handed else ("shoot_left" if left else "shoot")   # no long-gun clip yet
	if clip != "" and not RigClips.has(clip):
		return ""
	return clip


## Drive the action layer from the gameplay attack phase. `state` is an
## AttackAnimator.AttackState int, `progress` 0..1 inside that phase. Returns the clip
## time it mapped to (RigPose.phase_time), or RigPose.NO_PHASE when this released the
## action instead: any state other than WINDUP / STRIKE / RECOVERY, "" or an unknown clip.
## Call it every frame while the attack lasts; nothing here advances on its own.
func set_attack(action_name: String, state: int, progress: float) -> float:
	if action_name != _act_name or _act_gen != _gen or _act_keep != RigPose.KEEP_BOTH:
		_load_action(action_name, RigPose.KEEP_BOTH)
	if not _act_known:
		_action_on = false
		return RigPose.NO_PHASE
	var t: float = RigPose.phase_time(_act_marks, _act_len, state, progress)
	if t == RigPose.NO_PHASE:
		_action_on = false
		return t
	if not _action_on:
		_settle()
		_gun_yaw = _gun_yaw_target      # a new shot starts already aimed (its aux aim is 0 at t = 0)
	_action = action_name
	_action_t = t
	_action_on = true
	_action_keep = RigPose.KEEP_BOTH
	_action_cast = false
	return t


## Drive the action layer with a spell cast (layer 2a): `cast_name` one of CASTS, `state`
## a PHASE (RigPose.cast_phase of the AttackAnimator's CAST_* state), `progress` 0..1 in it,
## `windup_s` the windup's length (the ability's cast time; RigPose.cast_time retimes the
## WINDUP by it), `keep` the RigPose.KEEP_* bits of the arms that follow the clip. Returns
## the clip time, or RigPose.NO_PHASE when this released the action (as set_attack).
func set_cast(cast_name: String, state: int, progress: float, windup_s: float, keep: int = RigPose.KEEP_BOTH) -> float:
	var k: int = keep if keep >= RigPose.KEEP_L and keep <= RigPose.KEEP_BOTH else RigPose.KEEP_BOTH
	if cast_name != _act_name or _act_gen != _gen or _act_keep != k:
		_load_action(cast_name, k)
	if not _act_known:
		_action_on = false
		return RigPose.NO_PHASE
	var t: float = RigPose.cast_time(_act_marks, _act_len, state, progress, windup_s)
	if t == RigPose.NO_PHASE:
		_action_on = false
		return t
	if not _action_on:
		_settle()
	# a new cast under an action still shown (another clip, side or mask, or the same clip
	# gone back in time): no snap, it blends in from the frame on screen
	if _action_w > 0.0 and _action != "" and (_action != cast_name or _action_keep != k or not _action_cast
			or t < _action_t - 1e-6):
		_settle()
		_restart_from_shown()
	_action = cast_name
	_action_t = t
	_action_on = true
	_action_keep = k
	_action_cast = true
	return t


## The next frames blend from the frame on screen to the layers over CAST_RESTART.
func _restart_from_shown() -> void:
	_rs_from = _shown_flat()
	_rs_w = 0.0 if not _rs_from.is_empty() else 1.0
	restarts += 1


## True while a cast restart blends in (CAST_RESTART).
func restarting() -> bool:
	return _rs_w < 1.0


## True while the action layer shows a cast (driven or blending out).
func casting() -> bool:
	return _action_cast and _action != "" and (_action_on or _action_w > 0.0)


## The keep bits of the action shown (RigPose.KEEP_BOTH for an attack).
func action_keep() -> int:
	return _action_keep


## A ramp is about to start (an action or an arm aim switched on): time held back by
## the LOD or by defer() (a character posed less often, or not at all out of view)
## belongs to BEFORE it, so it is spent on the clocks now. Otherwise the first pose
## after the hold-back would push the new ramp by all of it at once, and where the
## weapon is at the start of an attack (with Rig2Bridge.drives_holders: where its hit
## area is) would depend on the pose rate, i.e. on the camera.
func _settle() -> void:
	if _lod_dt > 0.0:
		_advance(_lod_dt)
		_lod_dt = 0.0


## What set_attack and the action layer need of a clip, read once per change of clip.
func _load_action(action_name: String, keep: int = RigPose.KEEP_BOTH) -> void:
	_act_name = action_name
	_act_gen = _gen
	_act_keep = keep
	_act_known = action_name != "" and RigClips.has(action_name)
	if _act_known:
		_act_marks = RigClips.marks(action_name)
		_act_len = RigClips.length(action_name)
		_act_plan = RigClips.plan(action_name)
		_act_slots = mask_slots_kept(action_name, keep)


## Release the action (attack finished or interrupted): it blends out over ACTION_OUT.
func clear_action() -> void:
	_action_on = false


## The action clip being driven, "" when none is (a released one still blending out
## answers "" too; see action_weight).
func action() -> String:
	return _action if _action_on else ""


## Clip seconds the action layer is sampled at.
func action_time() -> float:
	return _action_t


func action_weight() -> float:
	return _action_w


# -------------------------------------------------------------------------- ik

## Aim an arm ("l" / "r") at a point in PACK space (node space + RigCharacter.origin()),
## or pass null to let it go. Both ramp over IK_RAMP.
func set_arm_ik(side: String, target: Variant) -> void:
	var i: int = RigPose.SIDES.find(side)
	if i < 0:
		return
	if target == null:
		_ik_on[i] = 0
		return
	var p: Vector2 = target
	_ik_target[i] = p
	if _ik_on[i] != 1:
		_settle()
	_ik_on[i] = 1
	_ik_any = true


func clear_arm_ik() -> void:
	_ik_on[0] = 0
	_ik_on[1] = 0


func arm_ik_weight(side: String) -> float:
	var i: int = RigPose.SIDES.find(side)
	return _ik_w[i] if i >= 0 else 0.0


# ------------------------------------------------------------------ second hand

## The two-handed grip (RigCharacter.two_hand_spec, PACK space), or null to let go. The
## guard stance and the grip ramp over STANCE_BLEND (set before the first update: at
## once). A new key (item|held_scale) moves the plain frames to another cache row.
func set_hold(spec: RigPose.HoldSpec) -> void:
	var old_key: String = _hold.key if _hold != null else ""
	var new_key: String = spec.key if spec != null else ""
	_hold = spec
	if new_key != old_key:
		_seen_gen = 0
		_last_step = -1
		if updates == 0:
			_stance_w = 1.0 if spec != null else 0.0
		elif spec != null and old_key != "":
			_stance_w = 1.0           # one grip for another: no new ramp


func hold() -> RigPose.HoldSpec:
	return _hold


func stance_weight() -> float:
	return _stance_w


## The bow's string hand (RigCharacter.bow_spec, PACK space), or null. Used while
## bow_draw plays.
func set_bow(spec: RigPose.HoldSpec) -> void:
	if spec == null:
		_hide_string()
	_bow = spec


func bow() -> RigPose.HoldSpec:
	return _bow


## Where a bow_draw aims, PACK space (node space + RigCharacter.origin()), or null:
## along the facing.
func set_aim(target: Variant) -> void:
	if target == null:
		_aim_on = false
		return
	var p: Vector2 = target
	_aim = p
	_aim_on = true


## The bullet's aim yaw for a shot (shoot / shoot_left), degrees off the facing (positive
## toward +angle in pack and world alike: RigPose.gun_aim_target). The torso turns toward it at
## GUN_AIM_TURN deg/s (set at once when an attack starts), by the clip's aux "aim" x the
## action weight. Set 0 when no shot plays: it eases out. `snap`: shown at once (a new shot).
func set_gun_yaw(deg: float, snap: bool = false) -> void:
	_gun_yaw_target = deg
	if snap:
		_gun_yaw = deg


## The gun's aim yaw shown now (degrees, before aux aim and the weight).
func gun_yaw() -> float:
	return _gun_yaw


## Degrees the last pose turned the torso for the gun's aim (gun_yaw x aux aim x the action
## weight, as layered); 0 when it turned none. What the drawn tip carries until the next pose.
func gun_applied() -> float:
	return _gun_applied


## The action clip's aux track `channel` at clip time `t` (the action's own time when t < 0);
## 0 with no action or no such track.
func action_aux(channel: String, t: float = -1.0) -> float:
	if _action == "" or not RigClips.has(_action):
		return 0.0
	return RigPose.aux_value(RigClips.plan(_action), channel, _action_t if t < 0.0 else t)


## True while the rig shows the drawn string (RigCharacter.set_bow_string): the bow is
## nocked or the string still springing back.
func string_shown() -> bool:
	return _string_on


func _hide_string() -> void:
	if _string_on:
		_string_on = false
		if _rig != null and is_instance_valid(_rig):
			_rig.set_bow_string(PackedVector2Array())


# ---------------------------------------------------------------------- flinch

## Flinch from a hit: hit_react laid over whatever plays (layer 2c). `push` = the way the
## blow shoves the body, PACK space (any length; ZERO = straight back, no twist), k = the
## amplitude (Rig2Bridge: 0.7 .. 1.3 by the damage's share of max health). Ignored while
## dead, without a rig or without the clip. A hit during a flinch does not restart it:
## the amplitude goes to the larger one, the clip time goes back onto the rising edge at
## the height the root shows now (so nothing jumps), and the push turns toward the old
## direction (weighted by how much of the flinch is left) plus the new one at FLINCH_TURN.
## The flinch ends hit_react's length after the last rewind.
func flinch(push: Vector2, k: float = 1.0) -> void:
	if _death_on or _rig == null or not _load_flinch():
		return
	var p: Vector2 = push.normalized() if push.length_squared() > 0.0 else Vector2(0.0, -1.0)
	if not _fl_on:
		_settle()
		_fl_t = 0.0
		_fl_k = k
		_fl_push = p
		_fl_push_to = p
		_fl_on = true
		return
	var now: float = _fl_root(_fl_t)
	var e: float = clampf(now / _fl_root_peak, 0.0, 1.0) if _fl_root_peak > 0.0 else 0.0
	var mix: Vector2 = _fl_push_to * e + p
	_fl_push_to = mix.normalized() if mix.length_squared() > 1e-12 else p
	var k_new: float = maxf(_fl_k, k)
	if _fl_t > _fl_peak or k_new != _fl_k:
		# back onto the rising edge, where k_new x |root| is what is shown now
		var want: float = _fl_k * now / k_new
		var lo: float = 0.0
		var hi: float = _fl_peak
		for i: int in 18:
			var mid: float = (lo + hi) * 0.5
			if _fl_root(mid) < want:
				lo = mid
			else:
				hi = mid
		_fl_t = minf(lo, _fl_t)
		_fl_k = k_new


func flinching() -> bool:
	return _fl_on


## hit_react's clip time while flinching.
func flinch_time() -> float:
	return _fl_t


## The push direction the flinch shows now (pack, unit).
func flinch_push() -> Vector2:
	return _fl_push


func flinch_amplitude() -> float:
	return _fl_k


## hit_react's peak key time (0 without the clip).
func flinch_peak() -> float:
	_load_flinch()
	return _fl_peak


## |pos.root| of hit_react at clip time t (torso.lx).
func _fl_root(t: float) -> float:
	var f: PackedFloat64Array = RigPose.sample_flat(_fl_plan, t)
	return Vector2(f[RigPose.F_POS], f[RigPose.F_POS + 1]).length()


## hit_react read once per clips generation; false without the clip.
func _load_flinch() -> bool:
	if _fl_gen == _gen:
		return _fl_plan != null
	_fl_gen = _gen
	_fl_plan = null
	if not RigClips.has(HIT_REACT):
		return false
	_fl_plan = RigClips.plan(HIT_REACT)
	_fl_slots = mask_slots(HIT_REACT)
	_fl_len = RigClips.length(HIT_REACT)
	_fl_peak = additive_peak(HIT_REACT)
	_fl_root_peak = _fl_root(_fl_peak)
	return true


## The key time an additive clip's tracks all peak at (clips check holds them to one):
## the largest |value| key of its first position track (else rotation, elevation).
static func additive_peak(clip_name: String) -> float:
	var clips: Dictionary = RigClips.data().get("clips", {})
	var clip: Dictionary = clips.get(clip_name, {})
	for g: String in ["pos", "rot", "elev"]:
		var tracks: Dictionary = clip.get(g, {})
		for ch: String in tracks:
			var keys: Array = tracks[ch]
			var best_t: float = 0.0
			var best_v: float = -1.0
			for key: Array in keys:
				var v: float = 0.0
				for j: int in range(1, 3 if g == "pos" else 2):
					v += float(key[j]) * float(key[j])
				v = sqrt(v)
				if v > best_v + 1e-6:
					best_v = v
					best_t = float(key[0])
			return best_t
	return 0.0


# ----------------------------------------------------------------------- death

## Dead (on) or alive again (off). On: the death clip (`mirror`: death_mirror, when built)
## from time 0, blended in over DEATH_IN from the frame last shown, frozen here (so it
## does not matter that the owner already dropped the hold, the bow or the action; snapped
## when nothing was posed yet); `snap` starts it at its last pose at full weight (a corpse rebuilt or
## restored: no fall played again). The action, the arm IK, the flinch and the drawn
## string are dropped; the stance ramps out as set_hold(null) leaves it. Off: back to the
## living layers, posed afresh on the next update.
func set_dead(on: bool, snap: bool = false, mirror: bool = false) -> void:
	if not on:
		_death_on = false
		_death_done = false
		_death_t = 0.0
		_death_w = 0.0
		_death_from = PackedFloat64Array()
		_seen_gen = 0
		_last_step = -1
		return
	_death_clip = DEATH_MIRROR if mirror and RigClips.has(DEATH_MIRROR) else DEATH
	_death_plan = RigClips.plan(_death_clip)
	_death_len = RigClips.length(_death_clip)
	_death_on = true
	_death_done = false
	_death_t = _death_len if snap else 0.0
	_death_w = 1.0 if snap or updates == 0 else 0.0
	_death_from = PackedFloat64Array() if _death_w >= 1.0 else _shown_flat()
	if _death_from.is_empty():
		_death_w = 1.0
	_action_on = false
	_action_w = 0.0
	_rs_from = PackedFloat64Array()
	_rs_w = 1.0
	for i: int in 2:
		_ik_on[i] = 0
		_ik_w[i] = 0.0
	_ik_any = false
	_fl_on = false
	_lod_dt = 0.0
	_hide_string()


func dead() -> bool:
	return _death_on


## Dead and the clip not yet resting on its last pose.
func dying() -> bool:
	return _death_on and not _death_done


## Dead and the last pose applied: nothing more to do.
func corpse_done() -> bool:
	return _death_on and _death_done


func death_clip() -> String:
	return _death_clip if _death_on else ""


func death_time() -> float:
	return _death_t


func death_weight() -> float:
	return _death_w


## Seconds of the death clip left to play, counting time defer() is holding back (<= 0:
## the next update lands on the last pose).
func death_remaining() -> float:
	return maxf(_death_len - _death_t, (1.0 - _death_w) * DEATH_IN) - _lod_dt


# ------------------------------------------------------------------------- lod

## Pose every n-th update() only (n >= 1); the skipped deltas are summed, so clocks
## keep real time. Phase-locked actions stay exact on the frames that do update.
## `phase` staggers characters sharing a rate: this one poses on the frames where the
## call count is `phase` modulo n (any int; an instance id will do).
func set_lod(n: int, phase: int = 0) -> void:
	_lod = maxi(n, 1)
	_lod_i = posmod(phase, _lod)


func lod() -> int:
	return _lod


## True when the next update() poses (false: the LOD will skip it).
func due() -> bool:
	return _lod_i + 1 >= _lod


## Time passes with no pose applied and no LOD step counted (a character out of view):
## the delta is kept and the next update() advances the clocks by it.
func defer(delta: float) -> void:
	_lod_dt += maxf(delta, 0.0)


## True while nothing but the idle clip is shown and nothing asks for more: standing,
## no action driven or blending out, no arm aimed, no idle <-> walk blend under way.
## The owner may pose such a character less often (set_lod).
## Dead: true once the death clip holds its last pose (corpse_done).
func resting() -> bool:
	if _death_on:
		return _death_done
	return _walk_w <= 0.0 and _speed <= walk_speed_min and not _action_on and _action_w <= 0.0 and not _ik_any \
		and (_stance_w <= 0.0 or _stance_w >= 1.0) and not _fl_on and _rs_w >= 1.0


# ---------------------------------------------------------------------- update

## Advance the clocks and ramps by `delta` (pass 0 while the game is paused: the pose
## is still applied, nothing moves on) and pose the character. Returns true when a pose
## was applied, false on a frame the LOD skipped or without a usable rig. `force`
## ignores the LOD for this call.
func update(delta: float, force: bool = false) -> bool:
	_lod_dt += maxf(delta, 0.0)
	_lod_i += 1
	if _lod_i < _lod and not force:
		return false
	var dt: float = _lod_dt
	_lod_i = 0
	_lod_dt = 0.0
	_advance(dt)
	var rig: RigCharacter = _rig
	if rig == null or not is_instance_valid(rig) or not rig.is_animated():
		return false
	if _death_on:
		return _update_death(rig, force)
	_sample_ok = false
	updates += 1
	if (_action_w > 0.0 and _action != "") or _ik_any or (_walk_w > 0.0 and _walk_w < 1.0) \
			or (_hold != null and _stance_w < 1.0) or (_hold == null and _stance_w > 0.0) or _fl_on or _rs_w < 1.0:
		_flat = _layered()
		if _rs_w < 1.0:
			_flat = RigPose.blend_flat(_rs_from, _flat, _smooth(_rs_w))
		_last_step = -1
		_shown_key = -1
		rig.pose_flat(_flat)
		_last_serial = rig.pose_serial
		if _bow != null:
			_update_string()
		return true
	if _string_on:
		_hide_string()
	# a plain idle or walk frame: the pack's shared pose at this grid step
	# (the pack can only have changed if something else touched the rig's pose)
	if _seen_gen != _gen or (rig.pose_serial != _last_serial and _seen_pack != _pack_key()):
		_fetch_poses()
	var walking: bool = _walk_w >= 1.0
	var step: int = posmod(int(_walk_t * CACHE_HZ), _walk_n) if walking else posmod(int(_idle_t * CACHE_HZ), _idle_n)
	var key: int = step + 65536 if walking else step
	if key == _last_step and rig.pose_serial == _last_serial:
		return true      # the rig still shows exactly this pose
	var slots: Array = _walk_poses if walking else _idle_poses
	if slots[step] == null:
		var plain: PackedFloat64Array = _flat_slot(WALK if walking else IDLE, step)
		slots[step] = rig.fk_flat(_two_hand_frame(plain) if _hold != null else plain)
	var xs: Array[Transform2D] = slots[step]
	rig.pose_xforms(xs)
	_last_step = key
	_shown_key = key
	_last_serial = rig.pose_serial
	return true


## The death layer's update: the clip (blended in from the layered frame while its weight
## ramps), then nothing at all once it rests on the last pose (false: no pose work; the
## rig is posed again only if something else touched its pose, or with `force`).
func _update_death(rig: RigCharacter, force: bool) -> bool:
	if _death_done and rig.pose_serial == _last_serial and not force:
		return false
	var d: PackedFloat64Array = RigPose.sample_flat(_death_plan, _death_t)
	var s: PackedFloat64Array = d if _death_w >= 1.0 else RigPose.blend_flat(_death_from, d, _smooth(_death_w))
	if _death_w >= 1.0 and not _death_from.is_empty():
		_death_from = PackedFloat64Array()
	_sample_ok = false
	rig.pose_flat(s)
	_flat = s
	_last_step = -1
	_shown_key = -1
	_last_serial = rig.pose_serial
	updates += 1
	_death_done = _death_t >= _death_len and _death_w >= 1.0
	return true


## The sample last applied ({} before the first update). Read only: a plain idle or
## walk frame hands out the shared cached sample (loop_sample).
func current_sample() -> Dictionary:
	if _sample_ok:
		return _sample
	if updates == 0:
		return {}
	if _last_step >= 65536:
		_sample = loop_sample(WALK, _walk_t)
	elif _last_step >= 0:
		_sample = loop_sample(IDLE, _idle_t)
	else:
		_sample = RigPose.sample_of(_flat)
	_sample_ok = true
	return _sample


static func _ramp(w: float, on: bool, dt: float, t_in: float, t_out: float) -> float:
	if on:
		return minf(w + dt / t_in, 1.0)
	return maxf(w - dt / t_out, 0.0)


## The loop clips' lengths and grid sizes, read once (again after clear_cache).
static func _read_clips() -> void:
	_clips_gen = _gen
	_idle_len = RigClips.length(IDLE)
	_walk_len = RigClips.length(WALK)
	_idle_n = maxi(ceili(_idle_len * CACHE_HZ - 1e-6), 1)
	_walk_n = maxi(ceili(_walk_len * CACHE_HZ - 1e-6), 1)


func _advance(dt: float) -> void:
	if _clips_gen != _gen:
		_read_clips()
	var walking: bool = _speed > walk_speed_min
	if walking:
		if _walk_w < 1.0:
			_walk_w = minf(_walk_w + dt / BASE_BLEND, 1.0)
	elif _walk_w > 0.0:
		_walk_w = maxf(_walk_w - dt / BASE_BLEND, 0.0)
	if _idle_len > 0.0:
		_idle_t = fposmod(_idle_t + dt, _idle_len)
	if _walk_len > 0.0 and stride_world > 0.0:
		_walk_t = fposmod(_walk_t + _speed * dt / stride_world * _walk_len, _walk_len)
	if _action_on or _action_w > 0.0:
		_action_w = _ramp(_action_w, _action_on, dt, ACTION_IN, ACTION_OUT)
	if _gun_yaw != _gun_yaw_target:
		_gun_yaw = move_toward(_gun_yaw, _gun_yaw_target, GUN_AIM_TURN * dt)
	if (_hold != null and _stance_w < 1.0) or (_hold == null and _stance_w > 0.0):
		_stance_w = _ramp(_stance_w, _hold != null, dt, STANCE_BLEND, STANCE_BLEND)
		if _stance_w <= 0.0 or _stance_w >= 1.0:
			_seen_gen = 0          # the plain frames' cache row changes with the stance
	if _ik_any:
		for i: int in 2:
			_ik_w[i] = _ramp(_ik_w[i], _ik_on[i] == 1, dt, IK_RAMP, IK_RAMP)
		_ik_any = _ik_on[0] == 1 or _ik_on[1] == 1 or _ik_w[0] > 0.0 or _ik_w[1] > 0.0
	if _fl_on:
		_fl_t += dt
		if _fl_push != _fl_push_to:
			var a: float = _fl_push.angle_to(_fl_push_to)
			var step: float = FLINCH_TURN * dt
			_fl_push = _fl_push_to if absf(a) <= step else _fl_push.rotated(signf(a) * step)
		if _fl_t >= _fl_len:
			_fl_on = false
			_last_step = -1
	if _rs_w < 1.0:
		_rs_w = minf(_rs_w + dt / CAST_RESTART, 1.0)
		if _rs_w >= 1.0:
			_rs_from = PackedFloat64Array()
	if _death_on:
		_death_t = minf(_death_t + dt, _death_len)
		_death_w = minf(_death_w + dt / DEATH_IN, 1.0)


static func _smooth(w: float) -> float:
	return w * w * (3.0 - 2.0 * w)


## Grid step of a loop clip at t seconds.
static func loop_index(clip_name: String, t: float) -> int:
	var n: int = maxi(ceili(RigClips.length(clip_name) * CACHE_HZ - 1e-6), 1)
	return posmod(int(t * CACHE_HZ), n)


static func _loop_slots(store: Dictionary, clip_name: String) -> Array:
	if store.has(clip_name):
		var have: Array = store[clip_name]
		return have
	var slots: Array = []
	slots.resize(maxi(ceili(RigClips.length(clip_name) * CACHE_HZ - 1e-6), 1))
	store[clip_name] = slots
	return slots


## A loop clip's flat sample at grid step i. SHARED and cached: read only.
static func _flat_slot(clip_name: String, i: int) -> PackedFloat64Array:
	var slots: Array = _loop_slots(_loop_flat, clip_name)
	if slots[i] == null:
		slots[i] = RigClips.sample_flat(clip_name, float(i) / CACHE_HZ)
	var f: PackedFloat64Array = slots[i]
	return f


## A loop clip's sample at the grid step under t (at most 1 / CACHE_HZ s early).
## SHARED and cached: read only, RigPose.copy_sample it before changing anything.
static func loop_sample(clip_name: String, t: float) -> Dictionary:
	var slots: Array = _loop_slots(_loop_samples, clip_name)
	var i: int = loop_index(clip_name, t)
	if slots[i] == null:
		slots[i] = RigPose.sample_of(_flat_slot(clip_name, i))
	var s: Dictionary = slots[i]
	return s


## The shared pose cache's row name: "race/variant", plus "|" + the hold key while a
## two-handed grip is at full stance.
func _pack_key() -> String:
	var k: String = _rig.race_id + "/" + _rig.variant
	if _hold != null and _stance_w >= 1.0:
		k += "|" + _hold.key
	return k


## This pack's two rows of the shared pose cache.
func _fetch_poses() -> void:
	if _clips_gen != _gen:
		_read_clips()
	_seen_gen = _gen
	_seen_pack = _pack_key()
	_seen_hold = _hold if _hold != null and _stance_w >= 1.0 else null
	_last_step = -1
	if not _loop_poses.has(_seen_pack):
		_loop_poses[_seen_pack] = {}
	var per_pack: Dictionary = _loop_poses[_seen_pack]
	_idle_poses = _loop_slots(per_pack, IDLE)
	_walk_poses = _loop_slots(per_pack, WALK)


## The flat sample of a frame that is more than one plain loop clip: the idle <-> walk
## blend, the action laid over its channels, the arm IK.
func _layered() -> PackedFloat64Array:
	var s: PackedFloat64Array
	if _walk_w > 0.0 and _walk_w < 1.0:
		s = RigPose.blend_flat(_flat_slot(IDLE, posmod(int(_idle_t * CACHE_HZ), _idle_n)),
			_flat_slot(WALK, posmod(int(_walk_t * CACHE_HZ), _walk_n)), _smooth(_walk_w))
	elif _walk_w >= 1.0:
		s = _flat_slot(WALK, posmod(int(_walk_t * CACHE_HZ), _walk_n)).duplicate()
	else:
		s = _flat_slot(IDLE, posmod(int(_idle_t * CACHE_HZ), _idle_n)).duplicate()
	if _stance_w > 0.0:
		_overlay_stance(s, _smooth(_stance_w))
	var aw: float = 0.0
	if _action_w > 0.0 and _action != "":
		if _action != _act_name or _act_gen != _gen or _act_keep != _action_keep:
			_load_action(_action, _action_keep)
		var over: PackedFloat64Array = RigPose.sample_flat(_act_plan, _action_t)
		aw = _smooth(_action_w)
		for k: int in _act_slots:
			var vb: float = s[k]
			s[k] = vb + (over[k] - vb) * aw
	var bow_on: bool = _bow != null and aw > 0.0 and _action == BOW_DRAW
	var cast_on: bool = _action_cast and aw > 0.0
	if (bow_on or cast_on) and _aim_on:
		var jt: Vector2 = _rig.pack_fk_plan().jt
		var a: float = rad_to_deg((_aim - jt).angle())
		var yaw: float = clampf(wrapf(a - 90.0, -180.0, 180.0), -RigPose.BOW_AIM_YAW_MAX, RigPose.BOW_AIM_YAW_MAX)
		s[RigPose.F_ROT_TORSO] += yaw * aw
	_gun_applied = 0.0
	if aw > 0.0 and _gun_yaw != 0.0 and GUN_CLIPS.has(_action):
		_gun_applied = _gun_yaw * RigPose.aux_value(_act_plan, "aim", _action_t) * aw
		s[RigPose.F_ROT_TORSO] += _gun_applied
	if _fl_on and _fl_plan != null:
		var guard: float = aw
		for i: int in 2:
			guard = maxf(guard, _smooth(_ik_w[i]))
		RigPose.add_flinch_flat(s, RigPose.sample_flat(_fl_plan, _fl_t), _fl_slots, _fl_push, _fl_k, guard)
	if _ik_any:
		for i: int in 2:
			var wi: float = _ik_w[i]
			if wi <= 0.0:
				continue
			var aimed: PackedFloat64Array = RigPose.flat_of(
				RigPose.ik_arm(_rig.race_frames(), RigPose.sample_of(s), RigPose.SIDES[i], _ik_target[i]))
			s = aimed if wi >= 1.0 else RigPose.blend_flat(s, aimed, _smooth(wi))
	if _hold != null:
		var wh: float = _smooth(_stance_w) * (1.0 - _smooth(_ik_w[_hold.off]))
		if cast_on and (_action_keep & (1 << _hold.off)) != 0:
			wh *= 1.0 - aw         # the off hand casts: it lets go of grip2 by the cast's weight
		if wh > 0.0:
			var held: PackedFloat64Array = RigPose.second_hand_flat(_rig.pack_fk_plan(), _rig.pack_ik_plan(), s, _hold,
				_hold.point)
			s = held if wh >= 1.0 else RigPose.blend_flat(s, held, wh)
	elif bow_on:
		var wb: float = RigPose.aux_value(_act_plan, "reach", _action_t) * aw * (1.0 - _smooth(_ik_w[_bow.off]))
		if wb > 0.0:
			var depth: float = RigPose.aux_value(_act_plan, "hand", _action_t)
			var fp: RigPose.FkPlan = _rig.pack_fk_plan()
			var drawn: PackedFloat64Array = RigPose.second_hand_flat(fp, _rig.pack_ik_plan(), s, _bow,
				RigPose.bow_draw_point(fp, s, _bow, depth))
			s = drawn if wb >= 1.0 else RigPose.blend_flat(s, drawn, wb)
	return s


## The flat sample of the frame last shown (a copy), whatever the owner changed since:
## _flat after a layered frame, else the plain loop step it posed (with the grip its
## pack row was posed with). Empty before the first pose.
func _shown_flat() -> PackedFloat64Array:
	if updates == 0:
		return PackedFloat64Array()
	if _shown_key < 0:
		return _flat.duplicate()
	var walking: bool = _shown_key >= 65536
	var plain: PackedFloat64Array = _flat_slot(WALK if walking else IDLE, _shown_key - 65536 if walking else _shown_key)
	if _seen_hold == null or _rig == null:
		return plain.duplicate()
	var s: PackedFloat64Array = plain.duplicate()
	_overlay_stance(s, 1.0)
	return RigPose.second_hand_flat(_rig.pack_fk_plan(), _rig.pack_ik_plan(), s, _seen_hold, _seen_hold.point)


## guard_2h laid over `s` (in place) on the channels it drives, by weight w.
static func _overlay_stance(s: PackedFloat64Array, w: float) -> void:
	if not RigClips.has(GUARD_2H):
		return
	var over: PackedFloat64Array = RigClips.sample_flat(GUARD_2H, 0.0)
	for k: int in mask_slots(GUARD_2H):
		var vb: float = s[k]
		s[k] = vb + (over[k] - vb) * w


## A plain loop frame of a two-handed fighter at full stance (the cache row's filler):
## the guard over it, the off hand on grip2.
func _two_hand_frame(plain: PackedFloat64Array) -> PackedFloat64Array:
	var s: PackedFloat64Array = plain.duplicate()
	_overlay_stance(s, 1.0)
	return RigPose.second_hand_flat(_rig.pack_fk_plan(), _rig.pack_ik_plan(), s, _hold, _hold.point)


## The drawn string after a bow frame was posed: nock -> the off fist -> nock while
## nocked (aux string >= 0.5 and the hand's weight over 0.5), the twang's bent line
## just after release, else hidden. Node space, from the rig's posed transforms.
func _update_string() -> void:
	var pts: PackedVector2Array = PackedVector2Array()
	if _action == BOW_DRAW and _action_w > 0.0:
		if _action != _act_name or _act_gen != _gen or _act_keep != _action_keep:
			_load_action(_action, _action_keep)
		var aw: float = _smooth(_action_w)
		var reach: float = RigPose.aux_value(_act_plan, "reach", _action_t) * aw * (1.0 - _smooth(_ik_w[_bow.off]))
		var org: Vector2 = _rig.origin()
		var xm: Transform2D = _rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * _bow.main + 2)
		if RigPose.aux_value(_act_plan, "string", _action_t) >= 0.5 and reach > 0.5:
			var xo: Transform2D = _rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * _bow.off + 2)
			pts = PackedVector2Array([xm * (_bow.nocks[0] - org), xo * (_bow.off_centre - org), xm * (_bow.nocks[1] - org)])
		else:
			var tw: float = RigPose.aux_value(_act_plan, "twang", _action_t) * aw
			if tw != 0.0:
				var mid: Vector2 = xm * (_bow.mid - org) - xm.basis_xform(_bow.n * (_bow.draw_px * tw))
				pts = PackedVector2Array([xm * (_bow.nocks[0] - org), mid, xm * (_bow.nocks[1] - org)])
	if pts.is_empty():
		_hide_string()
		return
	_string_on = true
	_rig.set_bow_string(pts, _bow)


## The channels a clip drives, per sample group: {"rot": [...], "elev": [...], "pos":
## [...], "scale": [...]}. The action layer overrides only these.
static func mask(clip_name: String) -> Dictionary:
	if _masks.has(clip_name):
		var cached: Dictionary = _masks[clip_name]
		return cached
	var out: Dictionary = {}
	var clips: Dictionary = RigClips.data().get("clips", {})
	var clip: Dictionary = clips.get(clip_name, {})
	for g: String in _GROUPS:
		var driven: Dictionary = clip.get(g, {})
		out[g] = driven.keys()
	_masks[clip_name] = out
	return out


## mask() as the slots of a flat sample (RigPose.flat_slots).
static func mask_slots(clip_name: String) -> PackedInt32Array:
	if _mask_slots.has(clip_name):
		var cached: PackedInt32Array = _mask_slots[clip_name]
		return cached
	var out: PackedInt32Array = PackedInt32Array()
	var m: Dictionary = mask(clip_name)
	for g: String in _GROUPS:
		var chans: Array = m[g]
		for c: Variant in chans:
			out.append_array(RigPose.flat_slots(g, str(c)))
	_mask_slots[clip_name] = out
	return out


## mask_slots() without the arm channels (rot upperarm_/forearm_/hand_, elev upperarm_/
## forearm_) of a side `keep` (RigPose.KEEP_L / KEEP_R bits) leaves out; torso, head,
## root, feet and scale stay. KEEP_BOTH is mask_slots itself. Cached per "clip|keep".
static func mask_slots_kept(clip_name: String, keep: int) -> PackedInt32Array:
	if keep == RigPose.KEEP_BOTH:
		return mask_slots(clip_name)
	var key: String = "%s|%d" % [clip_name, keep]
	if _mask_kept.has(key):
		var cached: PackedInt32Array = _mask_kept[key]
		return cached
	var out: PackedInt32Array = PackedInt32Array()
	var m: Dictionary = mask(clip_name)
	for g: String in _GROUPS:
		var chans: Array = m[g]
		for c: Variant in chans:
			var ch: String = str(c)
			if (ch.begins_with("upperarm_") or ch.begins_with("forearm_") or ch.begins_with("hand_")) \
					and (keep & (RigPose.KEEP_L if ch.ends_with("_l") else RigPose.KEEP_R)) == 0:
				continue
			out.append_array(RigPose.flat_slots(g, ch))
	_mask_kept[key] = out
	return out


## Drop everything cached from clips.json and the race packs (after either changed).
static func clear_cache() -> void:
	_masks = {}
	_mask_slots = {}
	_mask_kept = {}
	_loop_flat = {}
	_loop_samples = {}
	_loop_poses = {}
	_gen += 1
