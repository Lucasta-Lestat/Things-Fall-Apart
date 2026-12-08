class_name RigPose
extends RefCounted
## Rig2 pose maths (docs/design/rig2_animation.md sections 2.1, 3, 4.3 and 5): clip
## sampling, sample blending, forward kinematics, arm IK. Pure static functions:
## no nodes, no autoloads.
##
## Line-for-line twin of tools/rigkit/pose.py, which is the REFERENCE.
## tests/rig2_pose_test holds this file to the fixture pose.py writes
## (`python -m tools.rigkit.pose export-fixture`). Change one file, change the
## other, re-export the fixture.
##
## SPACE   pack pixels (the coordinates race.json frames are stored in). +Y is down
##         and is the character's front; a positive angle turns clockwise on screen.
## SAMPLE  what a clip yields at a time t, and what blend / ik_arm / fk take:
##             {"rot":   {channel: degrees}      ROT_CHANNELS
##              "elev":  {channel: degrees}      ELEV_CHANNELS (out-of-plane elevation)
##              "pos":   {channel: Vector2}      POS_CHANNELS, in units of torso.lx
##              "scale": {"torso": Vector2}
##              "arm_scale": {side: k}}          optional; set by ik_arm
##         sample(), rest_sample() and zero_sample() always fill every channel.
## AFFINE  a Transform2D in pack space; fk returns {posed frame name: Transform2D}.

const SIDES: Array[String] = ["l", "r"]
const ROT_CHANNELS: Array[String] = ["upperarm_l", "forearm_l", "hand_l", "upperarm_r", "forearm_r",
	"hand_r", "head", "torso"]
const ELEV_CHANNELS: Array[String] = ["upperarm_l", "forearm_l", "upperarm_r", "forearm_r"]
const POS_CHANNELS: Array[String] = ["root", "head", "foot_l", "foot_r"]
## The posed frames (design 2.1). Every other frame resolves to one of them.
const POSED: Array[String] = ["torso", "head",
	"upperarm_l", "forearm_l", "hand_l", "shoulder_l", "elbow_l", "foot_l",
	"upperarm_r", "forearm_r", "hand_r", "shoulder_r", "elbow_r", "foot_r"]
const ALIASES: Dictionary = {"back": "torso", "head_full": "head"}

const K_FLOOR: float = 0.15  ## an arm seen end-on never thins below this share of its length
const IK_REACH_K: float = 0.82  ## an IK'd arm is drawn at this uniform scale, not foreshortened
const IK_BEND: Dictionary = {"l": 1.0, "r": -1.0}  ## elbow bend sign per side
const IK_MARGIN: float = 0.01  ## px the target is kept inside the reachable ring
## The second hand (ik_arm_fs, hand_onto_flat, second_hand_flat; pose.py has the same).
const K_GOAL: float = 0.9          ## a solved arm reaches its target at this share of its foreshortened length
const SHARE_MIN_PX: float = 0.5    ## pack px the off fist may miss by before the main hand helps
const SHARE_RAMP_PX: float = 2.0   ## the main hand's share ramps in over this much more miss
const SHARE_ITERS: int = 4         ## at full share: main moves, off re-solved, at most this often
const TWO_HAND_BEND: Dictionary = {"l": -1.0, "r": 1.0}   ## elbow out, reaching across to a weapon
const BOW_AIM_YAW_MAX: float = 30.0   ## degrees the bow layer turns the torso toward the aim, at most
const AUX_CHANNELS: Array[String] = ["reach", "hand", "string", "twang", "aim"]
## The one-handed firearm shots (RigAnimator.GUN_CLIPS): the torso takes the bullet's aim yaw
## (gun_aim_target) by the clip's aux "aim".
const GUN_CLIPS: Array[String] = ["shoot", "shoot_left"]
## rad: ProceduralCharacter._fire_ranged_async aims the bullet at the target only inside this
## angle off the facing (else along the facing). The same number as there.
const GUN_AIM_MAX: float = 0.35

## AttackAnimator.AttackState (Weapons/attack_animator.gd); phase_time takes these.
const PHASE_IDLE: int = 0
const PHASE_WINDUP: int = 1
const PHASE_STRIKE: int = 2
const PHASE_RECOVERY: int = 3
const NO_PHASE: float = -1.0  ## phase_time's answer for any other state
## AttackAnimator.AttackState's cast states; cast_phase maps them onto WINDUP / STRIKE / RECOVERY
const PHASE_CAST_WINDUP: int = 4
const PHASE_CAST_RELEASE: int = 5
const PHASE_CAST_RECOVERY: int = 6
const CAST_CLIPS: Array[String] = ["cast", "cast_left", "cast_self"]
## cast keep bits (RigAnimator.set_cast): the arm channels of that side follow the cast
const KEEP_L: int = 1
const KEEP_R: int = 2
const KEEP_BOTH: int = 3


# --------------------------------------------------------------- 2x2 and affine helpers

## R(a) as a Transform2D with no origin.
static func rot_m(deg: float) -> Transform2D:
	var a: float = deg_to_rad(deg)
	var c: float = cos(a)
	var s: float = sin(a)
	return Transform2D(Vector2(c, s), Vector2(-s, c), Vector2.ZERO)


## The affine  q -> p + m * (q - j)  (m's origin is ignored).
static func about(m: Transform2D, j: Vector2, p: Vector2) -> Transform2D:
	return Transform2D(m.x, m.y, p - m.basis_xform(j))


static func frame_origin(frame: Dictionary) -> Vector2:
	var o: Array = frame["o"]
	return Vector2(float(o[0]), float(o[1]))


## alpha_x in degrees: the direction of a frame's `ax`.
static func axis_angle(frame: Dictionary) -> float:
	var ax: Array = frame["ax"]
	return rad_to_deg(atan2(float(ax[1]), float(ax[0])))


## A_x = arm_scale * R(alpha) * diag(k, 1) * R(-alpha), k = max(cos(elev), K_FLOOR).
## ik_arm sets elev 0 and arm_scale reach_k, which makes this reach_k * identity;
## keeping both factors lets an IK ramp blend without a jump.
static func foreshorten_m(frame: Dictionary, elev_deg: float, arm_scale: float) -> Transform2D:
	var k: float = maxf(cos(deg_to_rad(elev_deg)), K_FLOOR)
	var al: float = axis_angle(frame)
	var m: Transform2D = rot_m(al) * Transform2D(Vector2(k, 0.0), Vector2(0.0, 1.0), Vector2.ZERO) * rot_m(-al)
	return Transform2D(m.x * arm_scale, m.y * arm_scale, Vector2.ZERO)


## `deg` plus the whole turns that bring it closest to `ref`.
static func near_angle(deg: float, ref: float) -> float:
	return deg - 360.0 * floorf((deg - ref) / 360.0 + 0.5)


# --------------------------------------------------------------------------- samples

## The bind pose: fk() of this is the identity for every frame.
static func zero_sample() -> Dictionary:
	var rot: Dictionary = {}
	var elev: Dictionary = {}
	var pos: Dictionary = {}
	for c: String in ROT_CHANNELS:
		rot[c] = 0.0
	for c: String in ELEV_CHANNELS:
		elev[c] = 0.0
	for c: String in POS_CHANNELS:
		pos[c] = Vector2.ZERO
	return {"rot": rot, "elev": elev, "pos": pos, "scale": {"torso": Vector2.ONE}}


## Arms at clips.json `rest`, everything else zero.
static func rest_sample(clips: Dictionary) -> Dictionary:
	var out: Dictionary = zero_sample()
	var rest: Dictionary = clips.get("rest", {})
	var rest_rot: Dictionary = rest.get("rot", {})
	var rest_elev: Dictionary = rest.get("elev", {})
	var rot: Dictionary = out["rot"]
	var elev: Dictionary = out["elev"]
	for c: String in ROT_CHANNELS:
		rot[c] = float(rest_rot.get(c, 0.0))
	for c: String in ELEV_CHANNELS:
		elev[c] = float(rest_elev.get(c, 0.0))
	return out


static func copy_sample(s: Dictionary) -> Dictionary:
	var rot: Dictionary = s["rot"]
	var elev: Dictionary = s["elev"]
	var pos: Dictionary = s["pos"]
	var scale: Dictionary = s["scale"]
	var out: Dictionary = {"rot": rot.duplicate(), "elev": elev.duplicate(),
		"pos": pos.duplicate(), "scale": scale.duplicate()}
	if s.has("arm_scale"):
		var arm_scale: Dictionary = s["arm_scale"]
		out["arm_scale"] = arm_scale.duplicate()
	return out


## Loop clips wrap, the rest clamp to [0, length].
static func clip_time(clip: Dictionary, t: float) -> float:
	var length: float = float(clip["length"])
	if length <= 0.0:
		return 0.0
	if bool(clip.get("loop", false)):
		return t - floorf(t / length) * length
	return clampf(t, 0.0, length)


## n values at time t from keys [t, v1..vn] or [t, v1..vn, "smooth"]. Linear between
## keys; "smooth" on a key is a smoothstep INTO it. Held before the first and after
## the last key.
static func key_value(keys: Array, t: float, n: int) -> PackedFloat64Array:
	var out: PackedFloat64Array = PackedFloat64Array()
	out.resize(n)
	if keys.is_empty():
		return out
	var first: Array = keys[0]
	var last: Array = keys[keys.size() - 1]
	if t <= float(first[0]):
		for i: int in range(n):
			out[i] = float(first[1 + i])
		return out
	if t >= float(last[0]):
		for i: int in range(n):
			out[i] = float(last[1 + i])
		return out
	for i: int in range(1, keys.size()):
		var k1: Array = keys[i]
		if t <= float(k1[0]):
			var k0: Array = keys[i - 1]
			var span: float = float(k1[0]) - float(k0[0])
			var u: float = (t - float(k0[0])) / span if span > 0.0 else 1.0
			if k1.size() > n + 1 and str(k1[n + 1]) == "smooth":
				u = u * u * (3.0 - 2.0 * u)
			for j: int in range(n):
				out[j] = float(k0[1 + j]) + (float(k1[1 + j]) - float(k0[1 + j])) * u
			return out
	for i: int in range(n):
		out[i] = float(last[1 + i])
	return out


## key_value for one value per key, with no array made: the same arithmetic.
static func key_scalar(keys: Array, t: float) -> float:
	var count: int = keys.size()
	if count == 0:
		return 0.0
	var first: Array = keys[0]
	if t <= float(first[0]):
		return float(first[1])
	var last: Array = keys[count - 1]
	if t >= float(last[0]):
		return float(last[1])
	var k0: Array = first
	for i: int in range(1, count):
		var k1: Array = keys[i]
		var t1: float = float(k1[0])
		if t <= t1:
			var t0: float = float(k0[0])
			var span: float = t1 - t0
			var u: float = (t - t0) / span if span > 0.0 else 1.0
			if k1.size() > 2 and str(k1[2]) == "smooth":
				u = u * u * (3.0 - 2.0 * u)
			var v0: float = float(k0[1])
			return v0 + (float(k1[1]) - v0) * u
		k0 = k1
	return float(last[1])


## The sample of clip `clip_name` at `t` seconds. A channel the clip does not drive
## takes the rest value (arms) or zero (everything else). An unknown clip is the rest
## sample. `clips` is the parsed clips.json (RigClips.data()).
static func sample(clips: Dictionary, clip_name: String, t: float) -> Dictionary:
	var out: Dictionary = rest_sample(clips)
	var all_clips: Dictionary = clips.get("clips", {})
	if not all_clips.has(clip_name):
		return out
	var clip: Dictionary = all_clips[clip_name]
	var tt: float = clip_time(clip, t)
	var rot: Dictionary = out["rot"]
	var elev: Dictionary = out["elev"]
	var pos: Dictionary = out["pos"]
	var scale: Dictionary = out["scale"]
	var clip_rot: Dictionary = clip.get("rot", {})
	for c: String in clip_rot:
		var keys: Array = clip_rot[c]
		rot[c] = key_scalar(keys, tt)
	var clip_elev: Dictionary = clip.get("elev", {})
	for c: String in clip_elev:
		var keys: Array = clip_elev[c]
		elev[c] = key_scalar(keys, tt)
	var clip_pos: Dictionary = clip.get("pos", {})
	for c: String in clip_pos:
		var keys: Array = clip_pos[c]
		var v: PackedFloat64Array = key_value(keys, tt, 2)
		pos[c] = Vector2(v[0], v[1])
	var clip_scale: Dictionary = clip.get("scale", {})
	for c: String in clip_scale:
		var keys: Array = clip_scale[c]
		var v: PackedFloat64Array = key_value(keys, tt, 2)
		scale[c] = Vector2(v[0], v[1])
	return out


static func _blend_scalars(a: Dictionary, b: Dictionary, w: float) -> Dictionary:
	var out: Dictionary = {}
	for c: String in a:
		var va: float = float(a[c])
		var vb: float = float(b.get(c, 0.0))
		out[c] = va + (vb - va) * w
	for c: String in b:
		if not a.has(c):
			out[c] = float(b[c]) * w
	return out


static func _blend_vectors(a: Dictionary, b: Dictionary, w: float, fallback: Vector2) -> Dictionary:
	var out: Dictionary = {}
	for c: String in a:
		var va: Vector2 = a[c]
		var vb: Vector2 = b.get(c, fallback)
		out[c] = va + (vb - va) * w
	for c: String in b:
		if not a.has(c):
			var vb: Vector2 = b[c]
			out[c] = fallback + (vb - fallback) * w
	return out


## a toward b by w, per channel, in sample space (never matrices). A channel missing
## on one side counts as zero (scale and arm_scale: one).
static func blend(a: Dictionary, b: Dictionary, w: float) -> Dictionary:
	var a_rot: Dictionary = a["rot"]
	var b_rot: Dictionary = b["rot"]
	var a_elev: Dictionary = a["elev"]
	var b_elev: Dictionary = b["elev"]
	var a_pos: Dictionary = a["pos"]
	var b_pos: Dictionary = b["pos"]
	var a_scale: Dictionary = a["scale"]
	var b_scale: Dictionary = b["scale"]
	var out: Dictionary = {
		"rot": _blend_scalars(a_rot, b_rot, w),
		"elev": _blend_scalars(a_elev, b_elev, w),
		"pos": _blend_vectors(a_pos, b_pos, w, Vector2.ZERO),
		"scale": _blend_vectors(a_scale, b_scale, w, Vector2.ONE)}
	var sa: Dictionary = a.get("arm_scale", {})
	var sb: Dictionary = b.get("arm_scale", {})
	if not sa.is_empty() or not sb.is_empty():
		var scales: Dictionary = {}
		for side: String in SIDES:
			if sa.has(side) or sb.has(side):
				var va: float = float(sa.get(side, 1.0))
				var vb: float = float(sb.get(side, 1.0))
				scales[side] = va + (vb - va) * w
		out["arm_scale"] = scales
	return out


# ---------------------------------------------------------------------- flat samples
#
# FLAT  the same sample as one PackedFloat64Array of F_SIZE numbers, for code that poses
#       every frame (no dictionary is read or made):
#           [F_ROT + i]            rot of ROT_CHANNELS[i], degrees
#           [F_ELEV + i]           elev of ELEV_CHANNELS[i], degrees
#           [F_POS + 2 i, + 1]     pos of POS_CHANNELS[i], x then y
#           [F_SCALE, + 1]         scale.torso
#           [F_ARM + side]         arm_scale of SIDES[side] (1 = not set)
#       flat_of / sample_of convert; sample_flat, blend_flat and fk_into work on it.

const F_ROT: int = 0
const F_ROT_HEAD: int = 6
const F_ROT_TORSO: int = 7
const F_ELEV: int = 8
const F_POS: int = 12
const F_SCALE: int = 20
const F_ARM: int = 22
const F_SIZE: int = 24
## Indices into POSED (fk_into's output): the torso, the head, then six per side.
const X_TORSO: int = 0
const X_HEAD: int = 1
const X_SIDE: int = 2
const X_PER_SIDE: int = 6


## A sample as a flat array. A channel the sample lacks is zero (scale, arm_scale: one).
static func flat_of(s: Dictionary) -> PackedFloat64Array:
	var out: PackedFloat64Array = PackedFloat64Array()
	out.resize(F_SIZE)
	var rot: Dictionary = s.get("rot", {})
	var elev: Dictionary = s.get("elev", {})
	var pos: Dictionary = s.get("pos", {})
	var scale: Dictionary = s.get("scale", {})
	var arm_scale: Dictionary = s.get("arm_scale", {})
	for i: int in ROT_CHANNELS.size():
		out[F_ROT + i] = float(rot.get(ROT_CHANNELS[i], 0.0))
	for i: int in ELEV_CHANNELS.size():
		out[F_ELEV + i] = float(elev.get(ELEV_CHANNELS[i], 0.0))
	for i: int in POS_CHANNELS.size():
		var v: Vector2 = pos.get(POS_CHANNELS[i], Vector2.ZERO)
		out[F_POS + 2 * i] = v.x
		out[F_POS + 2 * i + 1] = v.y
	var sc: Vector2 = scale.get("torso", Vector2.ONE)
	out[F_SCALE] = sc.x
	out[F_SCALE + 1] = sc.y
	for i: int in 2:
		out[F_ARM + i] = float(arm_scale.get(SIDES[i], 1.0))
	return out


## A flat sample as a full dictionary sample. "arm_scale" is there only for a side that
## is not 1.
static func sample_of(f: PackedFloat64Array) -> Dictionary:
	var rot: Dictionary = {}
	var elev: Dictionary = {}
	var pos: Dictionary = {}
	for i: int in ROT_CHANNELS.size():
		rot[ROT_CHANNELS[i]] = f[F_ROT + i]
	for i: int in ELEV_CHANNELS.size():
		elev[ELEV_CHANNELS[i]] = f[F_ELEV + i]
	for i: int in POS_CHANNELS.size():
		pos[POS_CHANNELS[i]] = Vector2(f[F_POS + 2 * i], f[F_POS + 2 * i + 1])
	var out: Dictionary = {"rot": rot, "elev": elev, "pos": pos,
		"scale": {"torso": Vector2(f[F_SCALE], f[F_SCALE + 1])}}
	var scales: Dictionary = {}
	for i: int in 2:
		if f[F_ARM + i] != 1.0:
			scales[SIDES[i]] = f[F_ARM + i]
	if not scales.is_empty():
		out["arm_scale"] = scales
	return out


## The flat slots of one channel of a sample group ("rot" / "elev": one, "pos" /
## "scale": two); empty for a channel a flat sample does not carry.
static func flat_slots(group: String, channel: String) -> PackedInt32Array:
	var i: int = -1
	if group == "rot":
		i = ROT_CHANNELS.find(channel)
		return PackedInt32Array([F_ROT + i]) if i >= 0 else PackedInt32Array()
	if group == "elev":
		i = ELEV_CHANNELS.find(channel)
		return PackedInt32Array([F_ELEV + i]) if i >= 0 else PackedInt32Array()
	if group == "pos":
		i = POS_CHANNELS.find(channel)
		return PackedInt32Array([F_POS + 2 * i, F_POS + 2 * i + 1]) if i >= 0 else PackedInt32Array()
	if group == "scale" and channel == "torso":
		return PackedInt32Array([F_SCALE, F_SCALE + 1])
	return PackedInt32Array()


## a toward b by w, slot by slot (blend() on flat samples).
static func blend_flat(a: PackedFloat64Array, b: PackedFloat64Array, w: float) -> PackedFloat64Array:
	var out: PackedFloat64Array = a.duplicate()
	for i: int in F_SIZE:
		var va: float = a[i]
		out[i] = va + (b[i] - va) * w
	return out


## The hit flinch laid over the flat sample `s`, IN PLACE (twin of pose.add_flinch).
## `over` = the additive clip (hit_react, authored for a push toward pack -Y) sampled
## flat, `slots` = the flat slots it drives (RigAnimator.mask_slots), `push` = a pack
## direction (ZERO: straight back, (0, -1), no twist). Position offsets are turned onto
## the push, the twist (rot.torso, rot.head) scaled by the push's x share, all by k.
## `guard` 0..1 holds back the hand chain (torso, arms, root, feet: x (1 - guard)); at
## guard 1 those slots are not written at all, so they stay bit-identical (an attack's
## hit frame: the hand, the weapon on it and its hit area do not move). The head is
## never guarded. An arm elevation stays inside [min(base, 0), max(base, 90)].
static func add_flinch_flat(s: PackedFloat64Array, over: PackedFloat64Array, slots: PackedInt32Array, push: Vector2,
		k: float, guard: float) -> void:
	var g: float = 1.0 - guard
	var px: float = push.x
	var py: float = push.y
	var n: float = sqrt(px * px + py * py)
	var ux: float = 0.0
	var uy: float = -1.0
	var side: float = 0.0
	if n > 0.0:
		ux = px / n
		uy = py / n
		side = ux
	var th: float = atan2(uy, ux) + PI / 2.0
	var c: float = cos(th)
	var sn: float = sin(th)
	for slot: int in slots:
		if slot == F_ROT_HEAD:
			s[slot] += over[slot] * k * side
		elif slot < F_ELEV:
			if g > 0.0:
				s[slot] += over[slot] * k * side * g if slot == F_ROT_TORSO else over[slot] * k * g
		elif slot < F_POS:
			if g > 0.0:
				var b: float = s[slot]
				s[slot] = clampf(b + over[slot] * k * g, minf(b, 0.0), maxf(b, 90.0))
		elif slot < F_SCALE:
			var rel: int = slot - F_POS
			if rel % 2 == 1:
				continue          # the y slot: written with its x
			var gg: float = 1.0 if rel == 2 else g   # pos.head: never guarded
			if gg <= 0.0:
				continue
			var ox: float = over[slot]
			var oy: float = over[slot + 1]
			s[slot] += (c * ox - sn * oy) * k * gg
			s[slot + 1] += (sn * ox + c * oy) * k * gg


## One clip of clips.json made ready for sample_flat (compile_clip). Tracks that share
## their key times are one GROUP: the key search and the interpolation factor are done
## once for all of them. A track that never changes is folded into `base`.
class ClipPlan:
	var known: bool = false
	var length: float = 0.0
	var loop: bool = false
	var base: PackedFloat64Array = PackedFloat64Array()   # the rest sample + the constant tracks
	var times: Array[PackedFloat64Array] = []             # per group: key times
	var smooth: Array[PackedByteArray] = []               # per group, per key: 1 = smoothstep INTO it
	var slots: Array[PackedInt32Array] = []               # per group: the flat slots it writes
	var values: Array[PackedFloat64Array] = []            # per group: keys x slots, a row per key
	var step_inv: PackedFloat64Array = PackedFloat64Array()   # per group: keys per second, for the first guess
	var aux_keys: Dictionary = {}                         # aux channel -> its keys (clips.json "aux"; no flat slot)


## clips.json's clip `clip_name` as a ClipPlan (an unknown clip: the rest sample, forever).
static func compile_clip(clips: Dictionary, clip_name: String) -> ClipPlan:
	var cp: ClipPlan = ClipPlan.new()
	cp.base = flat_of(rest_sample(clips))
	var all_clips: Dictionary = clips.get("clips", {})
	if not all_clips.has(clip_name):
		return cp
	var clip: Dictionary = all_clips[clip_name]
	cp.known = true
	cp.length = float(clip["length"])
	cp.loop = bool(clip.get("loop", false))
	var aux: Dictionary = clip.get("aux", {})
	for ch: String in aux:
		var ak: Array = aux[ch]
		cp.aux_keys[ch] = ak
	var index: Dictionary = {}   # "times|smooth" -> group
	for g: String in ["rot", "elev", "pos", "scale"]:
		var n: int = 1 if g == "rot" or g == "elev" else 2
		var tracks: Dictionary = clip.get(g, {})
		for ch: String in tracks:
			var where: PackedInt32Array = flat_slots(g, ch)
			if where.is_empty():
				continue
			var keys: Array = tracks[ch]
			var constant: bool = true
			for key: Array in keys:
				var first: Array = keys[0]
				for j: int in n:
					if float(key[1 + j]) != float(first[1 + j]):
						constant = false
			if constant:
				# key_scalar / key_value of no keys is 0; of equal keys, that value
				for j: int in n:
					var only: Array = keys[0] if not keys.is_empty() else []
					cp.base[where[j]] = float(only[1 + j]) if not only.is_empty() else 0.0
				continue
			var t_of: PackedFloat64Array = PackedFloat64Array()
			var sm: PackedByteArray = PackedByteArray()
			for key: Array in keys:
				t_of.append(float(key[0]))
				sm.append(1 if key.size() > n + 1 and str(key[n + 1]) == "smooth" else 0)
			var tag: String = "%s|%s" % [var_to_str(t_of), var_to_str(sm)]
			if not index.has(tag):
				index[tag] = cp.times.size()
				cp.times.append(t_of)
				cp.smooth.append(sm)
				cp.slots.append(PackedInt32Array())
				cp.values.append(PackedFloat64Array())
				var span: float = t_of[t_of.size() - 1] - t_of[0]
				cp.step_inv.append(float(t_of.size() - 1) / span if span > 0.0 else 0.0)
			var gi: int = index[tag]
			# rows are keys x slots: add this track's column(s) to every row
			var had: int = cp.slots[gi].size()
			var rows: PackedFloat64Array = PackedFloat64Array()
			var old: PackedFloat64Array = cp.values[gi]
			for ki: int in keys.size():
				var key: Array = keys[ki]
				for j: int in had:
					rows.append(old[ki * had + j])
				for j: int in n:
					rows.append(float(key[1 + j]))
			cp.values[gi] = rows
			var all_slots: PackedInt32Array = cp.slots[gi]
			all_slots.append_array(where)
			cp.slots[gi] = all_slots
	return cp


## sample() as a flat sample, on a compiled clip: the same numbers (key_scalar and
## key_value's arithmetic, done per group of tracks).
static func sample_flat(cp: ClipPlan, t: float) -> PackedFloat64Array:
	var out: PackedFloat64Array = cp.base.duplicate()
	var tt: float = 0.0
	if cp.length > 0.0:
		tt = t - floorf(t / cp.length) * cp.length if cp.loop else clampf(t, 0.0, cp.length)
	for g: int in cp.times.size():
		var times: PackedFloat64Array = cp.times[g]
		var slots: PackedInt32Array = cp.slots[g]
		var vals: PackedFloat64Array = cp.values[g]
		var m: int = slots.size()
		var last: int = times.size() - 1
		if tt <= times[0]:
			for j: int in m:
				out[slots[j]] = vals[j]
			continue
		if tt >= times[last]:
			var at: int = last * m
			for j: int in m:
				out[slots[j]] = vals[at + j]
			continue
		# the first key at or after tt: guess from the mean spacing, then walk to it
		var i: int = clampi(int((tt - times[0]) * cp.step_inv[g]) + 1, 1, last)
		while tt > times[i]:
			i += 1
		while tt <= times[i - 1]:
			i -= 1
		var t0: float = times[i - 1]
		var span: float = times[i] - t0
		var u: float = (tt - t0) / span if span > 0.0 else 1.0
		if cp.smooth[g][i] == 1:
			u = u * u * (3.0 - 2.0 * u)
		var a: int = (i - 1) * m
		var b: int = i * m
		for j: int in m:
			var v0: float = vals[a + j]
			out[slots[j]] = v0 + (vals[b + j] - v0) * u
	return out


## A compiled clip's aux track (clips.json "aux", e.g. bow_draw's reach / hand / string /
## twang) at clip time t (wrapped or clamped like sample_flat); `fallback` when the clip
## has no such track. Twin of pose.aux_value.
static func aux_value(cp: ClipPlan, channel: String, t: float, fallback: float = 0.0) -> float:
	if not cp.aux_keys.has(channel):
		return fallback
	var keys: Array = cp.aux_keys[channel]
	var tt: float = 0.0
	if cp.length > 0.0:
		tt = t - floorf(t / cp.length) * cp.length if cp.loop else clampf(t, 0.0, cp.length)
	return key_scalar(keys, tt)


## Degrees the bullet leaves off the facing, the game's rule (ProceduralCharacter.
## _fire_ranged_async): the angle of aim - tip minus `facing_deg`, wrapped to [-180, 180), when
## `aim` is a Vector2 more than 1 px from `tip` and that angle is under GUN_AIM_MAX rad; 0
## (along the facing) otherwise. World space. Twin of pose.gun_aim_target.
static func gun_aim_target(facing_deg: float, tip: Vector2, aim: Variant) -> float:
	if not (aim is Vector2):
		return 0.0
	var p: Vector2 = aim
	var d: Vector2 = p - tip
	if d.length() <= 1.0:
		return 0.0
	var a: float = wrapf(rad_to_deg(d.angle()) - facing_deg, -180.0, 180.0)
	if absf(deg_to_rad(a)) >= GUN_AIM_MAX:
		return 0.0
	return a


# ------------------------------------------------------------------------------- fk

## Steps 1-2: M_torso(p) = J_torso + root + R(rot.torso) * diag(scale.torso) * (p - J_torso).
static func torso_affine(frames: Dictionary, s: Dictionary) -> Transform2D:
	var tor: Dictionary = frames["torso"]
	var lx: float = float(tor["lx"])
	var jt: Vector2 = frame_origin(tor)
	var pos: Dictionary = s["pos"]
	var scale: Dictionary = s["scale"]
	var rot: Dictionary = s["rot"]
	var root: Vector2 = pos.get("root", Vector2.ZERO)
	var sc: Vector2 = scale.get("torso", Vector2.ONE)
	var lt: Transform2D = rot_m(float(rot.get("torso", 0.0))) * Transform2D(Vector2(sc.x, 0.0), Vector2(0.0, sc.y), Vector2.ZERO)
	return about(lt, jt, jt + root * lx)


static func has_arm(frames: Dictionary, side: String) -> bool:
	return frames.has("upperarm_" + side) and frames.has("forearm_" + side) and frames.has("hand_" + side)


## What fk() needs of a race pack's frames, read once: joints, axis directions and
## which posed frames the pack has. Build it with fk_plan() and keep it per pack (a
## character poses every frame; reading the frame dictionaries each time costs more
## than the arithmetic).
class FkPlan:
	var lx: float = 1.0                                         # the torso's length scale
	var jt: Vector2 = Vector2.ZERO                              # torso origin
	var arm: PackedByteArray = PackedByteArray([0, 0])          # per side (l, r): the pack has that arm
	var ju: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])    # shoulder
	var jf: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])    # elbow
	var jh: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])    # wrist
	var au: PackedVector2Array = PackedVector2Array([Vector2.RIGHT, Vector2.RIGHT])  # (cos, sin) of the upper arm's axis
	var af: PackedVector2Array = PackedVector2Array([Vector2.RIGHT, Vector2.RIGHT])  # the same for the forearm
	var has_head: bool = false
	var jhd: Vector2 = Vector2.ZERO
	var foot: PackedByteArray = PackedByteArray([0, 0])
	# cos^2, sin^2 and cos * sin of the two axis directions, per side, for fk_into
	var au_cc: PackedFloat64Array = PackedFloat64Array([1.0, 1.0])
	var au_ss: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var au_cs: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var af_cc: PackedFloat64Array = PackedFloat64Array([1.0, 1.0])
	var af_ss: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var af_cs: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var frames: PackedInt32Array = PackedInt32Array()           # the POSED indices fk_into writes, in fk()'s key order


const _N_UPPER: Array[String] = ["upperarm_l", "upperarm_r"]
const _N_FORE: Array[String] = ["forearm_l", "forearm_r"]
const _N_HAND: Array[String] = ["hand_l", "hand_r"]
const _N_SHOULDER: Array[String] = ["shoulder_l", "shoulder_r"]
const _N_ELBOW: Array[String] = ["elbow_l", "elbow_r"]
const _N_FOOT: Array[String] = ["foot_l", "foot_r"]


static func _axis_cs(frame: Dictionary) -> Vector2:
	var al: float = deg_to_rad(axis_angle(frame))
	return Vector2(cos(al), sin(al))


static func fk_plan(frames: Dictionary) -> FkPlan:
	var p: FkPlan = FkPlan.new()
	var tor: Dictionary = frames["torso"]
	p.lx = float(tor["lx"])
	p.jt = frame_origin(tor)
	for i: int in 2:
		var side: String = SIDES[i]
		if has_arm(frames, side):
			var fu: Dictionary = frames[_N_UPPER[i]]
			var ff: Dictionary = frames[_N_FORE[i]]
			var fh: Dictionary = frames[_N_HAND[i]]
			p.arm[i] = 1
			p.ju[i] = frame_origin(fu)
			p.jf[i] = frame_origin(ff)
			p.jh[i] = frame_origin(fh)
			p.au[i] = _axis_cs(fu)
			p.af[i] = _axis_cs(ff)
		if frames.has(_N_FOOT[i]):
			p.foot[i] = 1
	if frames.has("head"):
		var fhd: Dictionary = frames["head"]
		p.has_head = true
		p.jhd = frame_origin(fhd)
	_finish_plan(p)
	return p


## The derived fields of a plan (after its joints and axes are set).
static func _finish_plan(p: FkPlan) -> void:
	p.frames = PackedInt32Array([X_TORSO])
	for i: int in 2:
		var u: Vector2 = p.au[i]
		var f: Vector2 = p.af[i]
		p.au_cc[i] = u.x * u.x
		p.au_ss[i] = u.y * u.y
		p.au_cs[i] = u.x * u.y
		p.af_cc[i] = f.x * f.x
		p.af_ss[i] = f.y * f.y
		p.af_cs[i] = f.x * f.y
		if p.arm[i] == 1:
			var b: int = X_SIDE + X_PER_SIDE * i
			p.frames.append_array(PackedInt32Array([b, b + 1, b + 2, b + 3, b + 4]))
	if p.has_head:
		p.frames.append(X_HEAD)
	for i: int in 2:
		if p.foot[i] == 1:
			p.frames.append(X_SIDE + X_PER_SIDE * i + 5)


## `p` for a space moved by -origin (RigCharacter's node space: pack px with the torso
## origin at (0, 0)). fk_into on it gives  translate(-origin) * fk * translate(origin).
static func fk_plan_shifted(p: FkPlan, origin: Vector2) -> FkPlan:
	var q: FkPlan = FkPlan.new()
	q.lx = p.lx
	q.jt = p.jt - origin
	q.arm = p.arm.duplicate()
	q.foot = p.foot.duplicate()
	q.au = p.au.duplicate()
	q.af = p.af.duplicate()
	for i: int in 2:
		q.ju[i] = p.ju[i] - origin
		q.jf[i] = p.jf[i] - origin
		q.jh[i] = p.jh[i] - origin
	q.has_head = p.has_head
	q.jhd = p.jhd - origin
	_finish_plan(q)
	return q


## foreshorten_m from the axis direction (cos, sin): R(al) * diag(k, 1) * R(-al) written
## out, times arm_scale.
static func _foreshorten_cs(cs: Vector2, elev_deg: float, arm_scale: float) -> Transform2D:
	var k: float = maxf(cos(deg_to_rad(elev_deg)), K_FLOOR)
	var cc: float = cs.x * cs.x
	var ss: float = cs.y * cs.y
	var off: float = (k - 1.0) * cs.x * cs.y
	return Transform2D(Vector2(k * cc + ss, off) * arm_scale, Vector2(off, k * ss + cc) * arm_scale, Vector2.ZERO)


## {posed frame name: Transform2D} for the posed frames this pack has (design 3,
## steps 1-9). With zero_sample() every transform is the identity.
static func fk(frames: Dictionary, s: Dictionary) -> Dictionary:
	return fk_planned(fk_plan(frames), s)


## fk() on a pack's FkPlan: the same result, without reading the frames again. This is
## fk_into behind the dictionary types; a caller posing every frame uses fk_into.
static func fk_planned(p: FkPlan, s: Dictionary) -> Dictionary:
	var xs: Array[Transform2D] = []
	xs.resize(POSED.size())
	fk_into(p, flat_of(s), xs)
	var out: Dictionary = {}
	for fi: int in p.frames:
		out[POSED[fi]] = xs[fi]
	return out


## The forward kinematics itself (design 3, steps 1-9) on a flat sample (FLAT, below):
## writes the transform of every posed frame the pack has into out[index in POSED] and
## leaves the other entries alone (p.frames lists the ones written). `out` needs
## POSED.size() entries or more. Nothing is allocated.
static func fk_into(p: FkPlan, s: PackedFloat64Array, out: Array[Transform2D]) -> void:
	var lx: float = p.lx
	var rt: float = s[F_ROT_TORSO]
	var root_px: Vector2 = Vector2(s[F_POS], s[F_POS + 1]) * lx
	# 1-2. the torso: J + root + R(rot.torso) * diag(scale.torso) * (p - J)
	var a: float = deg_to_rad(rt)
	var c: float = cos(a)
	var sn: float = sin(a)
	var jt: Vector2 = p.jt
	var m_torso: Transform2D = Transform2D(Vector2(c, sn) * s[F_SCALE], Vector2(-sn, c) * s[F_SCALE + 1], Vector2.ZERO)
	m_torso.origin = jt + root_px - m_torso.basis_xform(jt)
	out[X_TORSO] = m_torso
	for i: int in 2:
		if p.arm[i] == 0:
			continue
		var b: int = X_SIDE + X_PER_SIDE * i
		var r: int = 3 * i
		var e: int = F_ELEV + 2 * i
		var ju: Vector2 = p.ju[i]
		var jf: Vector2 = p.jf[i]
		# 3. cumulative angles
		var th_u: float = rt + s[r]
		var th_f: float = th_u + s[r + 1]
		var k_arm: float = s[F_ARM + i]
		# 4-6. the upper arm: R(th_u) * foreshorten, about the shoulder
		var k: float = maxf(cos(deg_to_rad(s[e])), K_FLOOR)
		var off: float = (k - 1.0) * p.au_cs[i]
		a = deg_to_rad(th_u)
		c = cos(a)
		sn = sin(a)
		var l: Transform2D = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO) * Transform2D(
			Vector2(k * p.au_cc[i] + p.au_ss[i], off) * k_arm, Vector2(off, k * p.au_ss[i] + p.au_cc[i]) * k_arm, Vector2.ZERO)
		var p_u: Vector2 = m_torso * ju
		var p_f: Vector2 = p_u + l.basis_xform(jf - ju)
		l.origin = p_u - l.basis_xform(ju)
		out[b] = l
		# the forearm, about the elbow
		k = maxf(cos(deg_to_rad(s[e + 1])), K_FLOOR)
		off = (k - 1.0) * p.af_cs[i]
		a = deg_to_rad(th_f)
		c = cos(a)
		sn = sin(a)
		l = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO) * Transform2D(
			Vector2(k * p.af_cc[i] + p.af_ss[i], off) * k_arm, Vector2(off, k * p.af_ss[i] + p.af_cc[i]) * k_arm, Vector2.ZERO)
		var jh: Vector2 = p.jh[i]
		var p_h: Vector2 = p_f + l.basis_xform(jh - jf)
		l.origin = p_f - l.basis_xform(jf)
		out[b + 1] = l
		# the hand: never squashed
		a = deg_to_rad(th_f + s[r + 2])
		c = cos(a)
		sn = sin(a)
		l = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO)
		l.origin = p_h - l.basis_xform(jh)
		out[b + 2] = l
		# 7. joint patches: at the joint, turned by the mean angle, never squashed
		a = deg_to_rad((rt + th_u) * 0.5)
		c = cos(a)
		sn = sin(a)
		l = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO)
		l.origin = p_u - l.basis_xform(ju)
		out[b + 3] = l
		a = deg_to_rad((th_u + th_f) * 0.5)
		c = cos(a)
		sn = sin(a)
		l = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO)
		l.origin = p_f - l.basis_xform(jf)
		out[b + 4] = l
	# 8. head
	if p.has_head:
		var jhd: Vector2 = p.jhd
		a = deg_to_rad(rt + s[F_ROT_HEAD])
		c = cos(a)
		sn = sin(a)
		var m_head: Transform2D = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO)
		m_head.origin = m_torso * jhd + Vector2(s[F_POS + 2], s[F_POS + 3]) * lx - m_head.basis_xform(jhd)
		out[X_HEAD] = m_head
	# 9. feet: translate only
	if p.foot[0] == 1:
		out[X_SIDE + 5] = Transform2D(Vector2.RIGHT, Vector2.DOWN, root_px + Vector2(s[F_POS + 4], s[F_POS + 5]) * lx)
	if p.foot[1] == 1:
		out[X_SIDE + X_PER_SIDE + 5] = Transform2D(Vector2.RIGHT, Vector2.DOWN, root_px + Vector2(s[F_POS + 6], s[F_POS + 7]) * lx)


## Bind length shoulder -> elbow -> wrist, pack px.
static func chain_length(frames: Dictionary, side: String) -> float:
	var fu: Dictionary = frames["upperarm_" + side]
	var ff: Dictionary = frames["forearm_" + side]
	var fh: Dictionary = frames["hand_" + side]
	var ju: Vector2 = frame_origin(fu)
	var jf: Vector2 = frame_origin(ff)
	var jh: Vector2 = frame_origin(fh)
	return (jf - ju).length() + (jh - jf).length()


# ------------------------------------------------------------------------------- ik

## `s` with one arm's three rotations replaced so the wrist (hand origin) lands on
## `target` (pack px), its elevations 0 and arm_scale[side] = reach_k. Analytic
## two-joint solve on the bind lengths times reach_k; a target outside the reachable
## ring is pulled onto it. The hand continues the forearm (rot 0). Angles are
## unwrapped next to the incoming pose, so blending from it takes the short way round.
static func ik_arm(frames: Dictionary, s: Dictionary, side: String, target: Vector2,
		reach_k: float = IK_REACH_K) -> Dictionary:
	var out: Dictionary = copy_sample(s)
	if not has_arm(frames, side):
		return out
	var nu: String = "upperarm_" + side
	var nf: String = "forearm_" + side
	var nh: String = "hand_" + side
	var fu: Dictionary = frames[nu]
	var ff: Dictionary = frames[nf]
	var fh: Dictionary = frames[nh]
	# The solve runs in 64-bit floats (Vector2 is 32-bit): at the edges of the
	# reachable ring, and for a target next to the shoulder, it magnifies rounding.
	var ou: Array = fu["o"]
	var of: Array = ff["o"]
	var oh: Array = fh["o"]
	var bux: float = float(of[0]) - float(ou[0])
	var buy: float = float(of[1]) - float(ou[1])
	var bfx: float = float(oh[0]) - float(of[0])
	var bfy: float = float(oh[1]) - float(of[1])
	var l1: float = sqrt(bux * bux + buy * buy) * reach_k
	var l2: float = sqrt(bfx * bfx + bfy * bfy) * reach_k
	if l1 <= 0.0 or l2 <= 0.0:
		return out
	var a_up: float = atan2(buy, bux)
	var a_fo: float = atan2(bfy, bfx)
	# origin = M_torso(J_u), as torso_affine
	var tor: Dictionary = frames["torso"]
	var ot: Array = tor["o"]
	var lx: float = float(tor["lx"])
	var s_rot: Dictionary = s["rot"]
	var s_pos: Dictionary = s["pos"]
	var s_scale: Dictionary = s["scale"]
	var rt: float = float(s_rot.get("torso", 0.0))
	var root: Vector2 = s_pos.get("root", Vector2.ZERO)
	var sc: Vector2 = s_scale.get("torso", Vector2.ONE)
	var qx: float = (float(ou[0]) - float(ot[0])) * float(sc.x)
	var qy: float = (float(ou[1]) - float(ot[1])) * float(sc.y)
	var ct: float = cos(deg_to_rad(rt))
	var st: float = sin(deg_to_rad(rt))
	var origin_x: float = float(ot[0]) + float(root.x) * lx + ct * qx - st * qy
	var origin_y: float = float(ot[1]) + float(root.y) * lx + st * qx + ct * qy
	var to_x: float = float(target.x) - origin_x
	var to_y: float = float(target.y) - origin_y
	var dist: float = sqrt(to_x * to_x + to_y * to_y)
	var d: float = clampf(dist, absf(l1 - l2) + IK_MARGIN, l1 + l2 - IK_MARGIN)
	var base: float = atan2(to_y, to_x) if dist > 1e-9 else 0.0
	var goal_x: float = origin_x + cos(base) * d
	var goal_y: float = origin_y + sin(base) * d
	var cos_sh: float = clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var up_axis: float = base - float(IK_BEND[side]) * acos(cos_sh)
	var elbow_x: float = origin_x + cos(up_axis) * l1
	var elbow_y: float = origin_y + sin(up_axis) * l1
	var fo_axis: float = atan2(goal_y - elbow_y, goal_x - elbow_x)
	var was_u: float = rt + float(s_rot.get(nu, 0.0))
	var was_f: float = was_u + float(s_rot.get(nf, 0.0))
	var th_u: float = near_angle(rad_to_deg(up_axis - a_up), was_u)
	var th_f: float = near_angle(rad_to_deg(fo_axis - a_fo), was_f)
	var rot: Dictionary = out["rot"]
	var elev: Dictionary = out["elev"]
	rot[nu] = th_u - rt
	rot[nf] = th_f - th_u
	rot[nh] = 0.0
	elev[nu] = 0.0
	elev[nf] = 0.0
	var scales: Dictionary = {}
	if out.has("arm_scale"):
		var had: Dictionary = out["arm_scale"]
		scales = had
	scales[side] = reach_k
	out["arm_scale"] = scales
	return out


# ------------------------------------------------- foreshortened IK and the second hand
#
# A two-handed weapon (item.json hold.grip2) and a bow's string are worked by the OTHER
# hand after the main arm is posed (docs/design/rig2_animation.md 5, layer 6): the main
# hand's transform (arm_hand_xform) -> the second point in pack space -> IK of the off arm
# onto it (hand_onto_flat). ik_arm_fs shortens the arm to reach a near point by ELEVATION
# (as the clips draw arms), not by ik_arm's uniform reach_k scale, so a solved arm meets a
# clip-posed one without a jump. All in PACK space (RigLibrary.fk_plan, ik_plan), 64-bit
# scalars in the solve; the main hand's transform is fk_into's own arithmetic. Twins of
# pose.py ik_arm_fs / hand_onto / second_hand; tests/rig2_pose_test holds them to the
# fixture, tests/rig2_two_hand_test the flat path to the dictionary path.

## What the foreshortened arm solve needs of a pack, read once (64-bit): joints, bind bone
## vectors, the bones' axis directions, the chain length. ik_plan() builds it.
class IkPlan:
	var ok: PackedByteArray = PackedByteArray([0, 0])          # per side: the pack has that arm
	var jtx: float = 0.0                                        # torso origin
	var jty: float = 0.0
	var lx: float = 1.0
	var ux: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])   # shoulder joint, per side
	var uy: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var hx: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])   # wrist joint
	var hy: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var bux: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])  # bind upper arm vector
	var buy: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var bfx: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])  # bind forearm vector
	var bfy: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var uc: PackedFloat64Array = PackedFloat64Array([1.0, 1.0])   # cos / sin of the upper arm's axis
	var us: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var fc: PackedFloat64Array = PackedFloat64Array([1.0, 1.0])   # the same for the forearm
	var fs: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
	var full: PackedFloat64Array = PackedFloat64Array([0.0, 0.0]) # bind chain length


static func ik_plan(frames: Dictionary) -> IkPlan:
	var ip: IkPlan = IkPlan.new()
	var tor: Dictionary = frames["torso"]
	var ot: Array = tor["o"]
	ip.jtx = float(ot[0])
	ip.jty = float(ot[1])
	ip.lx = float(tor["lx"])
	for i: int in 2:
		var side: String = SIDES[i]
		if not has_arm(frames, side):
			continue
		var fu: Dictionary = frames[_N_UPPER[i]]
		var ff: Dictionary = frames[_N_FORE[i]]
		var fh: Dictionary = frames[_N_HAND[i]]
		var ou: Array = fu["o"]
		var of: Array = ff["o"]
		var oh: Array = fh["o"]
		ip.ok[i] = 1
		ip.ux[i] = float(ou[0])
		ip.uy[i] = float(ou[1])
		ip.hx[i] = float(oh[0])
		ip.hy[i] = float(oh[1])
		ip.bux[i] = float(of[0]) - float(ou[0])
		ip.buy[i] = float(of[1]) - float(ou[1])
		ip.bfx[i] = float(oh[0]) - float(of[0])
		ip.bfy[i] = float(oh[1]) - float(of[1])
		var au: float = deg_to_rad(axis_angle(fu))
		var af: float = deg_to_rad(axis_angle(ff))
		ip.uc[i] = cos(au)
		ip.us[i] = sin(au)
		ip.fc[i] = cos(af)
		ip.fs[i] = sin(af)
		ip.full[i] = sqrt(ip.bux[i] * ip.bux[i] + ip.buy[i] * ip.buy[i]) + sqrt(ip.bfx[i] * ip.bfx[i] + ip.bfy[i] * ip.bfy[i])
	return ip


## One second hand, in PACK space, bind (RigCharacter.two_hand_spec / bow_spec build it
## from RigFit.two_hand_frames / string_frame; the animator holds it):
##   point / heading      the second point and a direction both carried by the MAIN hand
##   off_centre / off_dir the off fist's centre, and the bind direction it lines up with
##                        the posed heading (off_dir_deg = its angle)
##   main_centre / main_dir  the main fist's centre and blade direction (reach share)
##   share  the main hand may move to help an off fist that cannot reach; bend = off elbow
##   key    "item|held_scale": the animator's pose cache row
## A bow also carries its string: nocks, mid, n (unit, toward the stave), draw_px, the
## line widths and colours and the under layer's z.
class HoldSpec:
	var key: String = ""
	var main: int = 1
	var off: int = 0
	var point: Vector2 = Vector2.ZERO
	var heading: Vector2 = Vector2.RIGHT
	var off_centre: Vector2 = Vector2.ZERO
	var off_dir: Vector2 = Vector2.RIGHT
	var off_dir_deg: float = 0.0
	var main_centre: Vector2 = Vector2.ZERO
	var main_dir: Vector2 = Vector2.RIGHT
	var main_dir_deg: float = 0.0
	var share: bool = true
	var bend: float = -1.0
	var reached: Vector2 = Vector2.ZERO      # second_hand_flat's answer: where the off fist got to
	var bow: bool = false
	var nocks: PackedVector2Array = PackedVector2Array()
	var mid: Vector2 = Vector2.ZERO
	var n: Vector2 = Vector2.ZERO
	var draw_px: float = 0.0
	var edge_px: float = 1.0
	var core_px: float = 0.5
	var edge_col: Color = Color(0.1, 0.1, 0.1)
	var core_col: Color = Color(0.85, 0.85, 0.85)
	var under_z: int = 9


## A HoldSpec from a dictionary of pose.py's spec shape (tests, the fixture): main, off,
## point, heading, off_centre, off_dir, main_centre, main_dir, share, bend.
static func hold_spec_of(d: Dictionary) -> HoldSpec:
	var h: HoldSpec = HoldSpec.new()
	h.main = SIDES.find(str(d.get("main", "r")))
	h.off = SIDES.find(str(d.get("off", "l")))
	h.point = _v2(d["point"])
	h.heading = _v2(d["heading"])
	h.off_centre = _v2(d["off_centre"])
	h.off_dir = _v2(d["off_dir"])
	h.main_centre = _v2(d["main_centre"])
	h.main_dir = _v2(d["main_dir"])
	h.off_dir_deg = rad_to_deg(atan2(float(h.off_dir.y), float(h.off_dir.x)))
	h.main_dir_deg = rad_to_deg(atan2(float(h.main_dir.y), float(h.main_dir.x)))
	h.share = bool(d.get("share", true))
	h.bend = float(d.get("bend", -1.0))
	if d.has("draw_px"):
		h.bow = true
		h.mid = _v2(d["mid"])
		h.n = _v2(d["n"])
		h.draw_px = float(d["draw_px"])
		var raw: Array = d.get("nocks", [])
		for q: Variant in raw:
			h.nocks.append(_v2(q))
	return h


static func _v2(v: Variant) -> Vector2:
	if v is Vector2:
		var already: Vector2 = v
		return already
	var a: Array = v
	return Vector2(float(a[0]), float(a[1]))


## The posed transform of one hand (side index i), pack space if `p` is a pack plan: a
## COPY of fk_into's steps 1-6 for that side, the same arithmetic (fk_into itself is
## left alone so a character that uses none of this pays nothing). Identity for a side
## the pack lacks.
static func arm_hand_xform(p: FkPlan, s: PackedFloat64Array, i: int) -> Transform2D:
	if p.arm[i] == 0:
		return Transform2D.IDENTITY
	var lx: float = p.lx
	var rt: float = s[F_ROT_TORSO]
	var root_px: Vector2 = Vector2(s[F_POS], s[F_POS + 1]) * lx
	var a: float = deg_to_rad(rt)
	var c: float = cos(a)
	var sn: float = sin(a)
	var jt: Vector2 = p.jt
	var m_torso: Transform2D = Transform2D(Vector2(c, sn) * s[F_SCALE], Vector2(-sn, c) * s[F_SCALE + 1], Vector2.ZERO)
	m_torso.origin = jt + root_px - m_torso.basis_xform(jt)
	var r: int = 3 * i
	var e: int = F_ELEV + 2 * i
	var ju: Vector2 = p.ju[i]
	var jf: Vector2 = p.jf[i]
	var th_u: float = rt + s[r]
	var th_f: float = th_u + s[r + 1]
	var k_arm: float = s[F_ARM + i]
	var k: float = maxf(cos(deg_to_rad(s[e])), K_FLOOR)
	var off: float = (k - 1.0) * p.au_cs[i]
	a = deg_to_rad(th_u)
	c = cos(a)
	sn = sin(a)
	var l: Transform2D = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO) * Transform2D(
		Vector2(k * p.au_cc[i] + p.au_ss[i], off) * k_arm, Vector2(off, k * p.au_ss[i] + p.au_cc[i]) * k_arm, Vector2.ZERO)
	var p_u: Vector2 = m_torso * ju
	var p_f: Vector2 = p_u + l.basis_xform(jf - ju)
	k = maxf(cos(deg_to_rad(s[e + 1])), K_FLOOR)
	off = (k - 1.0) * p.af_cs[i]
	a = deg_to_rad(th_f)
	c = cos(a)
	sn = sin(a)
	l = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO) * Transform2D(
		Vector2(k * p.af_cc[i] + p.af_ss[i], off) * k_arm, Vector2(off, k * p.af_ss[i] + p.af_cc[i]) * k_arm, Vector2.ZERO)
	var jh: Vector2 = p.jh[i]
	var p_h: Vector2 = p_f + l.basis_xform(jh - jf)
	a = deg_to_rad(th_f + s[r + 2])
	c = cos(a)
	sn = sin(a)
	l = Transform2D(Vector2(c, sn), Vector2(-sn, c), Vector2.ZERO)
	l.origin = p_h - l.basis_xform(jh)
	return l


## ik_arm_fs on a flat sample (side index i, target in pack px, 64-bit): see ik_arm_fs.
## Solves `s` IN PLACE and returns it; its hand slot holds the solved CUMULATIVE forearm angle th_f
## (degrees) for hand_onto_flat, which overwrites it (ik_arm_fs_flat sets it to 0).
static func _ik_fs_flat(ip: IkPlan, s: PackedFloat64Array, i: int, tx: float, ty: float, k_goal: float,
		bend: float) -> PackedFloat64Array:
	if ip.ok[i] == 0 or ip.full[i] <= 0.0:
		s[3 * i + 2] = s[F_ROT_TORSO] + s[3 * i] + s[3 * i + 1]
		return s
	var rt: float = s[F_ROT_TORSO]
	var qx: float = (ip.ux[i] - ip.jtx) * s[F_SCALE]
	var qy: float = (ip.uy[i] - ip.jty) * s[F_SCALE + 1]
	var ct: float = cos(deg_to_rad(rt))
	var st: float = sin(deg_to_rad(rt))
	var ox: float = ip.jtx + s[F_POS] * ip.lx + ct * qx - st * qy
	var oy: float = ip.jty + s[F_POS + 1] * ip.lx + st * qx + ct * qy
	var to_x: float = tx - ox
	var to_y: float = ty - oy
	var dist: float = sqrt(to_x * to_x + to_y * to_y)
	var k: float = clampf(dist / (k_goal * ip.full[i]), K_FLOOR, 1.0)
	# the bones at that elevation: foreshorten_m(acos k) times the bind vectors
	var c: float = ip.uc[i]
	var sn: float = ip.us[i]
	var m00: float = k * c * c + sn * sn
	var m01: float = (k - 1.0) * c * sn
	var m11: float = k * sn * sn + c * c
	var vux: float = m00 * ip.bux[i] + m01 * ip.buy[i]
	var vuy: float = m01 * ip.bux[i] + m11 * ip.buy[i]
	c = ip.fc[i]
	sn = ip.fs[i]
	m00 = k * c * c + sn * sn
	m01 = (k - 1.0) * c * sn
	m11 = k * sn * sn + c * c
	var vfx: float = m00 * ip.bfx[i] + m01 * ip.bfy[i]
	var vfy: float = m01 * ip.bfx[i] + m11 * ip.bfy[i]
	var l1: float = sqrt(vux * vux + vuy * vuy)
	var l2: float = sqrt(vfx * vfx + vfy * vfy)
	var a_up: float = atan2(vuy, vux)
	var a_fo: float = atan2(vfy, vfx)
	var d: float = clampf(dist, absf(l1 - l2) + IK_MARGIN, l1 + l2 - IK_MARGIN)
	var base: float = atan2(to_y, to_x) if dist > 1e-9 else 0.0
	var goal_x: float = ox + cos(base) * d
	var goal_y: float = oy + sin(base) * d
	var cos_sh: float = clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var up_axis: float = base - bend * acos(cos_sh)
	var elbow_x: float = ox + cos(up_axis) * l1
	var elbow_y: float = oy + sin(up_axis) * l1
	var fo_axis: float = atan2(goal_y - elbow_y, goal_x - elbow_x)
	var was_u: float = rt + s[3 * i]
	var was_f: float = was_u + s[3 * i + 1]
	var th_u: float = near_angle(rad_to_deg(up_axis - a_up), was_u)
	var th_f: float = near_angle(rad_to_deg(fo_axis - a_fo), was_f)
	var el: float = rad_to_deg(acos(k))
	s[3 * i] = th_u - rt
	s[3 * i + 1] = th_f - th_u
	s[3 * i + 2] = th_f
	s[F_ELEV + 2 * i] = el
	s[F_ELEV + 2 * i + 1] = el
	s[F_ARM + i] = 1.0
	return s


## `s` (flat) with arm i solved so the wrist lands on `target` (pack px), the arm
## FORESHORTENED to reach it: k = clamp(shoulder-to-target / (k_goal x bind chain),
## K_FLOOR, 1), both elevations acos(k), the in-plane bones those of fk at that elevation,
## then ik_arm's two-joint solve (clamp, margin, unwrap) with elbow sign `bend`. Hand
## rotation 0, arm_scale 1. Writes into `s` (pass a copy to keep it). Twin of pose.ik_arm_fs.
static func ik_arm_fs_flat(ip: IkPlan, s: PackedFloat64Array, i: int, target: Vector2, k_goal: float = K_GOAL,
		bend: float = 0.0) -> PackedFloat64Array:
	var b: float = bend if bend != 0.0 else float(IK_BEND[SIDES[i]])
	var out: PackedFloat64Array = _ik_fs_flat(ip, s, i, float(target.x), float(target.y), k_goal, b)
	out[3 * i + 2] = 0.0
	return out


## `s` (flat) with arm i solved so the rigid hand puts the bind point `centre` (pack px)
## on `point`, its bind direction (angle `dir_deg`) turned to `heading_deg`: th_h =
## heading - dir; wrist = point - R(th_h) (centre - J_hand); ik_arm_fs onto the wrist;
## hand rot = th_h - th_f next to the incoming hand rotation. Writes into `s`. Twin of
## pose.hand_onto.
static func hand_onto_flat(ip: IkPlan, s: PackedFloat64Array, i: int, point: Vector2, heading_deg: float,
		centre: Vector2, dir_deg: float, bend: float) -> PackedFloat64Array:
	if ip.ok[i] == 0:
		return s
	var was_h: float = s[3 * i + 2]
	var th_h: float = heading_deg - dir_deg
	var a: float = deg_to_rad(th_h)
	var cx: float = float(centre.x) - ip.hx[i]
	var cy: float = float(centre.y) - ip.hy[i]
	var wx: float = float(point.x) - (cos(a) * cx - sin(a) * cy)
	var wy: float = float(point.y) - (sin(a) * cx + cos(a) * cy)
	var out: PackedFloat64Array = _ik_fs_flat(ip, s, i, wx, wy, K_GOAL, bend)
	out[3 * i + 2] = near_angle(th_h - out[3 * i + 2], was_h)
	return out


## The second hand on a flat sample (`fp` the PACK FkPlan, `ip` the pack's IkPlan):
##  1. Xm = the posed main hand; P = Xm * point; H = angle(Xm * spec.heading).
##  2. hand_onto_flat(off, P, H).
##  3. spec.share: an off fist that misses P by more than SHARE_MIN_PX has the main hand
##     move by the miss (same heading, IK_BEND) and is solved again; the move's weight
##     ramps in over SHARE_RAMP_PX (a sample-space blend: no jump from the clip's arm to
##     the solved one); at full weight the pair repeats up to SHARE_ITERS times.
## `point` overrides spec.point (the bow's string point at the draw depth). Returns a
## solved copy (`s` is left alone); spec.reached = where the off fist centre got to (pack px). Twin of
## pose.second_hand.
static func second_hand_flat(fp: FkPlan, ip: IkPlan, s: PackedFloat64Array, spec: HoldSpec,
		point: Vector2) -> PackedFloat64Array:
	var m: int = spec.main
	var o: int = spec.off
	var xm: Transform2D = arm_hand_xform(fp, s, m)
	var p: Vector2 = xm * point
	var hd: float = rad_to_deg(xm.basis_xform(spec.heading).angle())
	var out: PackedFloat64Array = hand_onto_flat(ip, s.duplicate(), o, p, hd, spec.off_centre, spec.off_dir_deg, spec.bend)
	var got: Vector2 = arm_hand_xform(fp, out, o) * spec.off_centre
	var err: float = got.distance_to(p)
	if spec.share and err > SHARE_MIN_PX:
		var w: float = minf((err - SHARE_MIN_PX) / SHARE_RAMP_PX, 1.0)
		var main_bend: float = float(IK_BEND[SIDES[m]])
		var rounds: int = SHARE_ITERS if w >= 1.0 else 1
		for _r: int in rounds:
			var mc: Vector2 = xm * spec.main_centre
			var mh: float = rad_to_deg(xm.basis_xform(spec.main_dir).angle())
			var moved: PackedFloat64Array = hand_onto_flat(ip, out.duplicate(), m, mc + (got - p), mh,
				spec.main_centre, spec.main_dir_deg, main_bend)
			out = moved if w >= 1.0 else blend_flat(out, moved, w)
			xm = arm_hand_xform(fp, out, m)
			p = xm * point
			hd = rad_to_deg(xm.basis_xform(spec.heading).angle())
			out = hand_onto_flat(ip, out, o, p, hd, spec.off_centre, spec.off_dir_deg, spec.bend)
			got = arm_hand_xform(fp, out, o) * spec.off_centre
			if got.distance_to(p) <= SHARE_MIN_PX:
				break
	spec.reached = got
	return out


## The posed head joint (pack px if `p` is a pack plan): M_torso * J_head + pos.head x
## lx, fk_into step 8's pivot. Vector2.INF for a pack without a head. Twin of
## pose.head_point.
static func head_point_flat(p: FkPlan, s: PackedFloat64Array) -> Vector2:
	if not p.has_head:
		return Vector2.INF
	var lx: float = p.lx
	var a: float = deg_to_rad(s[F_ROT_TORSO])
	var c: float = cos(a)
	var sn: float = sin(a)
	var jt: Vector2 = p.jt
	var m_torso: Transform2D = Transform2D(Vector2(c, sn) * s[F_SCALE], Vector2(-sn, c) * s[F_SCALE + 1], Vector2.ZERO)
	m_torso.origin = jt + Vector2(s[F_POS], s[F_POS + 1]) * lx - m_torso.basis_xform(jt)
	return m_torso * p.jhd + Vector2(s[F_POS + 2], s[F_POS + 3]) * lx


## The bow's string point at draw `depth` (bind, pack px, carried by the main hand:
## second_hand_flat's `point`): mid - n x d with the ANCHOR clamp, d = min(depth x
## draw_px, room), room = how far the string's rest middle lies in front of the posed
## head joint along the posed n (never below 0). Short arms against the bow (naga_male,
## goluna_male) anchor at the head instead of drawing behind it. Twin of
## pose.bow_draw_point.
static func bow_draw_point(p: FkPlan, s: PackedFloat64Array, spec: HoldSpec, depth: float) -> Vector2:
	var d: float = spec.draw_px * depth
	if d > 0.0 and p.has_head:
		var xm: Transform2D = arm_hand_xform(p, s, spec.main)
		var room: float = (xm * spec.mid - head_point_flat(p, s)).dot(xm.basis_xform(spec.n))
		d = minf(d, maxf(room, 0.0))
	return spec.mid - spec.n * d


## ik_arm_fs on a dictionary sample (tools, the fixture): ik_arm_fs_flat behind the
## dictionary types. The side's arm_scale entry is dropped (1).
static func ik_arm_fs(frames: Dictionary, s: Dictionary, side: String, target: Vector2, k_goal: float = K_GOAL,
		bend: float = 0.0) -> Dictionary:
	var i: int = SIDES.find(side)
	if i < 0 or not has_arm(frames, side):
		return copy_sample(s)
	return sample_of(ik_arm_fs_flat(ik_plan(frames), flat_of(s), i, target, k_goal, bend))


## second_hand on a dictionary sample and a pose.py-shaped spec dictionary: {"sample":
## the solved sample, "reached": Vector2, the off fist centre}. Twin of pose.second_hand.
static func second_hand(frames: Dictionary, s: Dictionary, spec_d: Dictionary) -> Dictionary:
	var spec: HoldSpec = hold_spec_of(spec_d)
	var f: PackedFloat64Array = second_hand_flat(fk_plan(frames), ik_plan(frames), flat_of(s), spec, spec.point)
	return {"sample": sample_of(f), "reached": spec.reached}


# -------------------------------------------------------------------- frames, phases

## The posed frame a frame name moves with: itself, an alias (back -> torso,
## head_full -> head), or the first posed name up the skeleton's `bones` table.
## Anything else: torso.
static func resolve_frame(skeleton: Dictionary, frame_name: String) -> String:
	var bones: Dictionary = skeleton.get("bones", {})
	var cur: String = frame_name
	for _i: int in range(16):
		if ALIASES.has(cur):
			cur = str(ALIASES[cur])
		if POSED.has(cur):
			return cur
		var parent: Variant = bones.get(cur)
		if parent == null:
			break
		cur = str(parent)
	return "torso"


## Clip seconds for an AttackAnimator phase (design 5, phase-locked action layer).
## WINDUP p -> [0, windup_end]; STRIKE p in [0, .5] -> [windup_end, hit], [.5, 1] ->
## [hit, strike_end]; RECOVERY p -> [strike_end, length]. Any other state: NO_PHASE.
static func phase_time(marks: Dictionary, length: float, state: int, progress: float) -> float:
	var p: float = clampf(progress, 0.0, 1.0)
	var w: float = float(marks.get("windup_end", 0.0))
	var h: float = float(marks.get("hit", w))
	var e: float = float(marks.get("strike_end", h))
	if state == PHASE_WINDUP:
		return w * p
	if state == PHASE_STRIKE:
		if p <= 0.5:
			return w + (h - w) * (p * 2.0)
		return h + (e - h) * (p * 2.0 - 1.0)
	if state == PHASE_RECOVERY:
		return e + (length - e) * p
	return NO_PHASE


## An AttackAnimator state as the phase a cast clip is driven by: CAST_WINDUP /
## CAST_RELEASE / CAST_RECOVERY (4 / 5 / 6) -> WINDUP / STRIKE / RECOVERY; else PHASE_IDLE.
static func cast_phase(state: int) -> int:
	if state >= PHASE_CAST_WINDUP and state <= PHASE_CAST_RECOVERY:
		return state - (PHASE_CAST_WINDUP - PHASE_WINDUP)
	return PHASE_IDLE


## Clip seconds for a cast clip (design 5, the cast layer; pose.cast_time is the twin):
## phase_time, except the WINDUP is retimed by its length D = windup_s and the marks
## charge (c), push (q), windup_end (W). With e = p x D, g = min(c, D/3), r = min(W - q,
## D/3): the gather 0 -> c takes the first g s, the push q -> W the last r s (the arm comes
## out as the effect spawns), the hold c -> q what is between. D <= 0 or a clip without
## the two marks: phase_time.
static func cast_time(marks: Dictionary, length: float, state: int, progress: float, windup_s: float) -> float:
	if state != PHASE_WINDUP or windup_s <= 0.0 or not marks.has("charge") or not marks.has("push"):
		return phase_time(marks, length, state, progress)
	var p: float = clampf(progress, 0.0, 1.0)
	var c: float = float(marks["charge"])
	var q: float = float(marks["push"])
	var w: float = float(marks.get("windup_end", q))
	var d: float = windup_s
	var g: float = minf(c, d / 3.0)
	var r: float = minf(w - q, d / 3.0)
	if g <= 0.0 or r <= 0.0:
		return phase_time(marks, length, state, progress)
	var e: float = p * d
	if e < g:
		return c * e / g
	if e > d - r:
		return q + (w - q) * (e - (d - r)) / r
	return c + (q - c) * (e - g) / (d - g - r)


## [clip, keep] a cast plays (pose.cast_pick is the twin). `self_cast`: cast_self, else
## cast (right arm) / cast_left; `g` "l" / "r": the side gameplay casts with; free_l /
## free_r: that hand holds nothing or a spell (a two-handed item or a bow leaves the main
## hand busy, the off hand free).
##   g free                  -> g; keep both arms when the other is free too, else g's
##   g busy, the other free  -> the other side, kept alone (a sword in the main hand, a
##                              two-handed item, a bow: the off hand casts)
##   neither free            -> g, kept alone (the item rides along)
## cast_self keeps every free side (both when none is).
static func cast_pick(self_cast: bool, g: String, free_l: bool, free_r: bool) -> Array:
	if self_cast:
		var k: int = (KEEP_L if free_l else 0) | (KEEP_R if free_r else 0)
		return ["cast_self", k if k != 0 else KEEP_BOTH]
	var other: String = "l" if g == "r" else "r"
	var free_g: bool = free_l if g == "l" else free_r
	var free_o: bool = free_l if other == "l" else free_r
	var side: String = g
	var keep: int = 0
	if free_g:
		keep = KEEP_BOTH if free_o else (KEEP_L if g == "l" else KEEP_R)
	elif free_o:
		side = other
		keep = KEEP_L if other == "l" else KEEP_R
	else:
		keep = KEEP_L if g == "l" else KEEP_R
	return ["cast" if side == "r" else "cast_left", keep]
