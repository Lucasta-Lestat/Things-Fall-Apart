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

## AttackAnimator.AttackState (Weapons/attack_animator.gd); phase_time takes these.
const PHASE_IDLE: int = 0
const PHASE_WINDUP: int = 1
const PHASE_STRIKE: int = 2
const PHASE_RECOVERY: int = 3
const NO_PHASE: float = -1.0  ## phase_time's answer for any other state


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
	return p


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


## fk() on a pack's FkPlan: the same result, without reading the frames again.
static func fk_planned(p: FkPlan, s: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var lx: float = p.lx
	var rot: Dictionary = s["rot"]
	var elev: Dictionary = s["elev"]
	var pos: Dictionary = s["pos"]
	var scale: Dictionary = s["scale"]
	var rt: float = float(rot.get("torso", 0.0))
	var root: Vector2 = pos.get("root", Vector2.ZERO)
	var root_px: Vector2 = root * lx
	# 1-2. the torso: J + root + R(rot.torso) * diag(scale.torso) * (p - J)
	var sc: Vector2 = scale.get("torso", Vector2.ONE)
	var r_t: Transform2D = rot_m(rt)
	var m_torso: Transform2D = about(Transform2D(r_t.x * sc.x, r_t.y * sc.y, Vector2.ZERO), p.jt, p.jt + root_px)
	out["torso"] = m_torso
	var arm_scale: Dictionary = s.get("arm_scale", {})
	for i: int in 2:
		if p.arm[i] == 0:
			continue
		var nu: String = _N_UPPER[i]
		var nf: String = _N_FORE[i]
		var nh: String = _N_HAND[i]
		var ju: Vector2 = p.ju[i]
		var jf: Vector2 = p.jf[i]
		var jh: Vector2 = p.jh[i]
		# 3. cumulative angles
		var th_u: float = rt + float(rot.get(nu, 0.0))
		var th_f: float = th_u + float(rot.get(nf, 0.0))
		var th_h: float = th_f + float(rot.get(nh, 0.0))
		# 4. linear parts
		var k_arm: float = float(arm_scale.get(SIDES[i], 1.0))
		var l_u: Transform2D = rot_m(th_u) * _foreshorten_cs(p.au[i], float(elev.get(nu, 0.0)), k_arm)
		var l_f: Transform2D = rot_m(th_f) * _foreshorten_cs(p.af[i], float(elev.get(nf, 0.0)), k_arm)
		var l_h: Transform2D = rot_m(th_h)
		# 5. posed joints
		var p_u: Vector2 = m_torso * ju
		var p_f: Vector2 = p_u + l_u.basis_xform(jf - ju)
		var p_h: Vector2 = p_f + l_f.basis_xform(jh - jf)
		# 6. part transforms
		out[nu] = about(l_u, ju, p_u)
		out[nf] = about(l_f, jf, p_f)
		out[nh] = about(l_h, jh, p_h)
		# 7. joint patches: at the joint, turned by the mean angle, never squashed
		out[_N_SHOULDER[i]] = about(rot_m((rt + th_u) * 0.5), ju, p_u)
		out[_N_ELBOW[i]] = about(rot_m((th_u + th_f) * 0.5), jf, p_f)
	# 8. head
	if p.has_head:
		var hp: Vector2 = pos.get("head", Vector2.ZERO)
		out["head"] = about(rot_m(rt + float(rot.get("head", 0.0))), p.jhd, m_torso * p.jhd + hp * lx)
	# 9. feet: translate only
	for i: int in 2:
		if p.foot[i] == 1:
			var fp: Vector2 = pos.get(_N_FOOT[i], Vector2.ZERO)
			out[_N_FOOT[i]] = Transform2D(Vector2(1.0, 0.0), Vector2(0.0, 1.0), root_px + fp * lx)
	return out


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
