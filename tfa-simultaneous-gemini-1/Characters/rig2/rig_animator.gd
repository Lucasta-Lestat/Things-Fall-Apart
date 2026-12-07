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
##   3. ARM IK  per arm, a pack-space target with an IK_RAMP ramp in and out
##      (RigPose.ik_arm); for attacks and casts that have no clip.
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
## set_lod(n) updates every n-th call with the summed delta.

const IDLE: String = "idle"
const WALK: String = "walk"
const ACTIONS: Array[String] = ["swing_right", "swing_left", "thrust"]
const BASE_BLEND: float = 0.12   ## s, idle <-> walk
const ACTION_IN: float = 0.08    ## s, action weight 0 -> 1
const ACTION_OUT: float = 0.12   ## s, action weight 1 -> 0
const IK_RAMP: float = 0.12      ## s, arm IK weight in and out
const CACHE_HZ: float = 60.0     ## the grid the loop clips are sampled on
const _GROUPS: Array[String] = ["rot", "elev", "pos", "scale"]

## Above this speed (world px/s) the base clip is walk.
var walk_speed_min: float = 6.0
## World px the character travels in one walk cycle. Tunable: lower = quicker steps.
var stride_world: float = 60.0
## Poses applied so far (tests, bench).
var updates: int = 0

static var _masks: Dictionary = {}   # clip name -> {group: Array of driven channels}
static var _mask_slots: Dictionary = {}     # clip name -> PackedInt32Array: the flat slots it drives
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
var _act_marks: Dictionary = {}
var _act_len: float = 0.0
var _act_plan: RigPose.ClipPlan = null
var _act_slots: PackedInt32Array = PackedInt32Array()
var _last_step: int = -1                     # the loop grid step last applied (walk: + 65536), -1 = something else
var _last_serial: int = -1                   # the rig's pose_serial after that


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
	for i: int in 2:
		_ik_on[i] = 0
		_ik_w[i] = 0.0
	_ik_any = false
	_lod_i = 0
	_lod_dt = 0.0
	_last_step = -1


# ------------------------------------------------------------------ locomotion

## Ground speed in world px/s. 0 = standing.
func set_speed(px_per_s: float) -> void:
	_speed = maxf(px_per_s, 0.0)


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
## hand "Main" / "Off" (also "r" / "l"). "" when the type has no clip (ranged, spells:
## aim the arm with set_arm_ik instead) or clips.json lacks it.
static func action_for(damage_type: String, hand: String = "Main") -> String:
	var left: bool = hand == "Off" or hand == "l"
	var clip: String = ""
	if damage_type == "slashing" or damage_type == "bludgeoning":
		clip = "swing_left" if left else "swing_right"
	elif damage_type == "piercing":
		clip = "swing_left" if left else "thrust"   # thrust is a right-arm clip
	if clip != "" and not RigClips.has(clip):
		return ""
	return clip


## Drive the action layer from the gameplay attack phase. `state` is an
## AttackAnimator.AttackState int, `progress` 0..1 inside that phase. Returns the clip
## time it mapped to (RigPose.phase_time), or RigPose.NO_PHASE when this released the
## action instead: any state other than WINDUP / STRIKE / RECOVERY, "" or an unknown clip.
## Call it every frame while the attack lasts; nothing here advances on its own.
func set_attack(action_name: String, state: int, progress: float) -> float:
	if action_name != _act_name or _act_gen != _gen:
		_load_action(action_name)
	if not _act_known:
		_action_on = false
		return RigPose.NO_PHASE
	var t: float = RigPose.phase_time(_act_marks, _act_len, state, progress)
	if t == RigPose.NO_PHASE:
		_action_on = false
		return t
	if not _action_on:
		_settle()
	_action = action_name
	_action_t = t
	_action_on = true
	return t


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
func _load_action(action_name: String) -> void:
	_act_name = action_name
	_act_gen = _gen
	_act_known = action_name != "" and RigClips.has(action_name)
	if _act_known:
		_act_marks = RigClips.marks(action_name)
		_act_len = RigClips.length(action_name)
		_act_plan = RigClips.plan(action_name)
		_act_slots = mask_slots(action_name)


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
func resting() -> bool:
	return _walk_w <= 0.0 and _speed <= walk_speed_min and not _action_on and _action_w <= 0.0 and not _ik_any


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
	_sample_ok = false
	updates += 1
	if (_action_w > 0.0 and _action != "") or _ik_any or (_walk_w > 0.0 and _walk_w < 1.0):
		_flat = _layered()
		_last_step = -1
		rig.pose_flat(_flat)
		_last_serial = rig.pose_serial
		return true
	# a plain idle or walk frame: the pack's shared pose at this grid step
	# (the pack can only have changed if something else touched the rig's pose)
	if _seen_gen != _gen or (rig.pose_serial != _last_serial and _seen_pack != rig.race_id + "/" + rig.variant):
		_fetch_poses()
	var walking: bool = _walk_w >= 1.0
	var step: int = posmod(int(_walk_t * CACHE_HZ), _walk_n) if walking else posmod(int(_idle_t * CACHE_HZ), _idle_n)
	var key: int = step + 65536 if walking else step
	if key == _last_step and rig.pose_serial == _last_serial:
		return true      # the rig still shows exactly this pose
	var slots: Array = _walk_poses if walking else _idle_poses
	if slots[step] == null:
		slots[step] = rig.fk_flat(_flat_slot(WALK if walking else IDLE, step))
	var xs: Array[Transform2D] = slots[step]
	rig.pose_xforms(xs)
	_last_step = key
	_last_serial = rig.pose_serial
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
	if _ik_any:
		for i: int in 2:
			_ik_w[i] = _ramp(_ik_w[i], _ik_on[i] == 1, dt, IK_RAMP, IK_RAMP)
		_ik_any = _ik_on[0] == 1 or _ik_on[1] == 1 or _ik_w[0] > 0.0 or _ik_w[1] > 0.0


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


## This pack's two rows of the shared pose cache.
func _fetch_poses() -> void:
	if _clips_gen != _gen:
		_read_clips()
	_seen_gen = _gen
	_seen_pack = _rig.race_id + "/" + _rig.variant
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
	if _action_w > 0.0 and _action != "":
		if _action != _act_name or _act_gen != _gen:
			_load_action(_action)
		var over: PackedFloat64Array = RigPose.sample_flat(_act_plan, _action_t)
		var w: float = _smooth(_action_w)
		for k: int in _act_slots:
			var vb: float = s[k]
			s[k] = vb + (over[k] - vb) * w
	if _ik_any:
		for i: int in 2:
			var wi: float = _ik_w[i]
			if wi <= 0.0:
				continue
			var aimed: PackedFloat64Array = RigPose.flat_of(
				RigPose.ik_arm(_rig.race_frames(), RigPose.sample_of(s), RigPose.SIDES[i], _ik_target[i]))
			s = aimed if wi >= 1.0 else RigPose.blend_flat(s, aimed, _smooth(wi))
	return s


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


## Drop everything cached from clips.json and the race packs (after either changed).
static func clear_cache() -> void:
	_masks = {}
	_mask_slots = {}
	_loop_flat = {}
	_loop_samples = {}
	_loop_poses = {}
	_gen += 1
