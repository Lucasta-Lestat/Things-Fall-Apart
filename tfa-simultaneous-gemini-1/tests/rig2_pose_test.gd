extends Node2D
# Rig2 pose maths gate (docs/design/rig2_animation.md sections 3, 4.3, 5 and 10).
# Headless-safe: pure arithmetic, no nodes, no pixels.
#  1. SAMPLE   RigPose.sample / RigClips.sample against tools/rigkit/pose.py
#              (tests/fixtures/rig2_pose_fixture.json; regenerate with
#              `python -m tools.rigkit.pose export-fixture`): every clip at 9 times
#              plus loop wraps and clamps.
#  2. FK       RigPose.fk against pose.py for 6 races x every clip x 9 times, within
#              0.01 px; and at each of those poses: joints stay attached (parent and
#              child agree on every joint, patches sit on their joint) and the hand
#              is a pure rotation (no shear, no scale).
#     POSE     the same on hand-made samples no M1 clip produces: the 0.15 floor,
#              a head offset, an uneven torso scale, large turns, arm_scale.
#  3. BIND     the zero sample gives the identity for every posed frame of every race.
#  4. BLEND    RigPose.blend against pose.py, including an IK'd side (arm_scale).
#  5. IK       RigPose.ik_arm against pose.py; the wrist lands within 1 px of a
#              reachable target and on the reach ring for one out of reach.
#  6. REACH    swing_right at its hit mark stretches the arm to at least 0.92 of the chain.
#  7. PHASE    RigPose.phase_time against pose.py for the five damage types'
#              durations; STRIKE progress 0.5 is exactly marks.hit.
#  8. RESOLVE  RigPose.resolve_frame against pose.py, and always lands on a posed frame.
#  9. CLIPS    the RigClips API (has, names, length, marks, sample, rest).
# 10. IK_FS    RigPose.ik_arm_fs (the foreshortened arm solve) against pose.py.
# 11. 2HAND    RigPose.second_hand against pose.py: 3 two-handed packs x 4 races at the
#              guard and through swing_2h / thrust_2h (sample, off fist, grip2 point).
# 12. BOW      the bow's string hand through bow_draw (bow_draw_point: the aux draw
#              depth with the anchor clamp, naga_male among the races; second_hand at it
#              and the aux reach) and the string's three points, against pose.py.
# 13. AUX      RigPose.aux_value (clips.json "aux") against pose.aux_value.
# 14. FLINCH   RigPose.add_flinch_flat against pose.add_flinch: hit_react over idle and
#              over a base with out-of-range elevations, four pushes, two amplitudes,
#              three guards; a fully guarded swing_right hit frame leaves every slot but
#              the head's bit-identical.
# 15. CAST     RigPose.cast_time (the windup retimed by the cast time: 0.3 / 1.0 / 2.0 s at
#              the gather's end, the hold's end and D), cast_phase and cast_pick against
#              pose.py; STRIKE / RECOVERY are phase_time; no windup or no charge/push marks
#              fall back to phase_time. (The cast LAYER: rig2_cast_test.)
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_pose_test.tscn
# Prints `PASS rig2_pose_test checks=<n>` or `FAIL ...`; exit code 1 on failure.
const FIXTURE: String = "res://tests/fixtures/rig2_pose_fixture.json"
const TOL_PX: float = 0.01
const TOL_UNIT: float = 1e-4
const TOL_CLOSE_DEG: float = 2e-3
const MIN_CHECKS: int = 14000
## second_hand's angles: the reach share chains several 32-bit Transform2D (the main
## hand, then the off arm, up to SHARE_ITERS times), so angles are held to 0.01 degree
## (under 0.005 px on these arms); the points themselves are still held to TOL_PX.
const TOL_SECOND_DEG: float = 1e-2
const PROBES: Array[Vector2] = [Vector2(0.0, 0.0), Vector2(1000.0, 600.0)]

var fails: int = 0
var checks: int = 0
var worst_px: float = 0.0
var worst_unit: float = 0.0


func _check(what: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 40:
			print("FAIL %s %s" % [what, detail])


func _ready() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	if not (parsed is Dictionary):
		print("FAIL rig2_pose_test: cannot read %s" % FIXTURE)
		get_tree().quit(1)
		return
	var fx: Dictionary = parsed
	_samples(fx)
	_fk(fx)
	_poses(fx)
	_bind(fx)
	_blend(fx)
	_ik(fx)
	_reach(fx)
	_phase(fx)
	_resolve(fx)
	_clips_api(fx)
	_ik_fs(fx)
	_two_hand(fx)
	_bow(fx)
	_aux(fx)
	_flinch(fx)
	_cast(fx)
	# a GDScript runtime error aborts only the function it happens in, so a crashed
	# section would otherwise pass silently: assert the check count
	_check("check count", checks >= MIN_CHECKS, "only %d checks ran, need %d" % [checks, MIN_CHECKS])
	print("rig2_pose_test: worst affine point error %.5f px, worst linear/sample error %.7f" % [worst_px, worst_unit])
	if fails > 0:
		print("FAIL rig2_pose_test checks=%d failures=%d" % [checks, fails])
	else:
		print("PASS rig2_pose_test checks=%d" % checks)
	get_tree().quit(1 if fails > 0 else 0)


# ------------------------------------------------------------------------- comparing

func _frames(race_id: String) -> Dictionary:
	var race: Dictionary = RigLibrary.race(race_id)
	var frames: Dictionary = race.get("frames", {})
	return frames


func _affine_of(a: Array) -> Transform2D:
	return Transform2D(Vector2(float(a[0]), float(a[1])), Vector2(float(a[2]), float(a[3])),
		Vector2(float(a[4]), float(a[5])))


## One check: the linear part within TOL_UNIT and the probe points within TOL_PX.
func _same_affine(tag: String, got: Transform2D, want_a: Array) -> void:
	var want: Transform2D = _affine_of(want_a)
	var lin: float = maxf(maxf(absf(got.x.x - want.x.x), absf(got.x.y - want.x.y)),
		maxf(absf(got.y.x - want.y.x), absf(got.y.y - want.y.y)))
	var px: float = 0.0
	for p: Vector2 in PROBES:
		# the fixture's side in double precision, so only RigPose's error is measured
		var wx: float = float(want_a[0]) * p.x + float(want_a[2]) * p.y + float(want_a[4])
		var wy: float = float(want_a[1]) * p.x + float(want_a[3]) * p.y + float(want_a[5])
		var g: Vector2 = got * p
		px = maxf(px, maxf(absf(g.x - wx), absf(g.y - wy)))
	worst_px = maxf(worst_px, px)
	worst_unit = maxf(worst_unit, lin)
	_check(tag, lin <= TOL_UNIT and px <= TOL_PX, "linear off %.6f, point off %.4f px" % [lin, px])


func _same_affines(tag: String, got: Dictionary, want: Dictionary, exact_set: bool) -> void:
	if exact_set:
		_check(tag + " frame set", got.size() == want.size(), "%d posed frames, fixture has %d" % [got.size(), want.size()])
	for n: String in want:
		if not got.has(n):
			_check("%s %s" % [tag, n], false, "missing from fk()")
			continue
		var g: Transform2D = got[n]
		var w: Array = want[n]
		_same_affine("%s %s" % [tag, n], g, w)


## One check per sample: every channel within TOL_UNIT, same channel set.
func _same_sample(tag: String, got: Dictionary, want: Dictionary, tol: float = TOL_UNIT) -> void:
	var off: float = 0.0
	var missing: String = ""
	for group: String in ["rot", "elev"]:
		var g: Dictionary = got.get(group, {})
		var w: Dictionary = want.get(group, {})
		if g.size() != w.size():
			missing += " %s:%d!=%d" % [group, g.size(), w.size()]
		for c: String in w:
			if not g.has(c):
				missing += " %s.%s" % [group, c]
				continue
			off = maxf(off, absf(float(g[c]) - float(w[c])))
	for group: String in ["pos", "scale"]:
		var g: Dictionary = got.get(group, {})
		var w: Dictionary = want.get(group, {})
		if g.size() != w.size():
			missing += " %s:%d!=%d" % [group, g.size(), w.size()]
		for c: String in w:
			if not g.has(c):
				missing += " %s.%s" % [group, c]
				continue
			var gv: Vector2 = g[c]
			var wv: Array = w[c]
			off = maxf(off, maxf(absf(gv.x - float(wv[0])), absf(gv.y - float(wv[1]))))
	var gs: Dictionary = got.get("arm_scale", {})
	var ws: Dictionary = want.get("arm_scale", {})
	if gs.size() != ws.size():
		missing += " arm_scale:%d!=%d" % [gs.size(), ws.size()]
	for c: String in ws:
		if gs.has(c):
			off = maxf(off, absf(float(gs[c]) - float(ws[c])))
		else:
			missing += " arm_scale.%s" % c
	if tol <= TOL_UNIT:
		worst_unit = maxf(worst_unit, off)
	_check(tag, missing == "" and off <= tol, "off %.6f%s" % [off, missing])


# -------------------------------------------------------------------------- sections

func _samples(fx: Dictionary) -> void:
	var clips: Dictionary = RigClips.data()
	var cases: Array = fx["sample"]
	for c: Dictionary in cases:
		var clip: String = str(c["clip"])
		var t: float = float(c["t"])
		var want: Dictionary = c["sample"]
		_same_sample("sample %s @%.4f" % [clip, t], RigPose.sample(clips, clip, t), want)
		_same_sample("RigClips.sample %s @%.4f" % [clip, t], RigClips.sample(clip, t), want)


func _fk(fx: Dictionary) -> void:
	var clips: Dictionary = RigClips.data()
	var cases: Array = fx["fk"]
	for c: Dictionary in cases:
		var race_id: String = str(c["race"])
		var clip: String = str(c["clip"])
		var t: float = float(c["t"])
		var tag: String = "fk %s %s @%.4f" % [race_id, clip, t]
		var frames: Dictionary = _frames(race_id)
		var s: Dictionary = RigPose.sample(clips, clip, t)
		var got: Dictionary = RigPose.fk(frames, s)
		var want: Dictionary = c["affines"]
		_same_affines(tag, got, want, true)
		_check(tag + " 14 posed frames", got.size() == RigPose.POSED.size(), "%d" % got.size())
		_attached(tag, frames, got)
		_hand_rigid(tag, got)


## Parent and child agree on every joint; a joint patch sits on its joint.
func _attached(tag: String, frames: Dictionary, aff: Dictionary) -> void:
	var m_torso: Transform2D = aff["torso"]
	for side: String in RigPose.SIDES:
		var fu: Dictionary = frames["upperarm_" + side]
		var ff: Dictionary = frames["forearm_" + side]
		var fh: Dictionary = frames["hand_" + side]
		var ju: Vector2 = RigPose.frame_origin(fu)
		var jf: Vector2 = RigPose.frame_origin(ff)
		var jh: Vector2 = RigPose.frame_origin(fh)
		var m_u: Transform2D = aff["upperarm_" + side]
		var m_f: Transform2D = aff["forearm_" + side]
		var m_h: Transform2D = aff["hand_" + side]
		var m_s: Transform2D = aff["shoulder_" + side]
		var m_e: Transform2D = aff["elbow_" + side]
		var gap: float = (m_torso * ju).distance_to(m_u * ju)
		gap = maxf(gap, (m_u * jf).distance_to(m_f * jf))
		gap = maxf(gap, (m_f * jh).distance_to(m_h * jh))
		gap = maxf(gap, (m_s * ju).distance_to(m_u * ju))
		gap = maxf(gap, (m_e * jf).distance_to(m_f * jf))
		_check("%s joints attached %s" % [tag, side], gap <= TOL_PX, "gap %.4f px" % gap)
		# a patch is a pure rotation too: never squashed
		for m: Transform2D in [m_s, m_e]:
			_check("%s patch rigid %s" % [tag, side], _rigid_error(m) <= TOL_UNIT, "%.6f" % _rigid_error(m))


## How far a transform's linear part is from a pure rotation (0 = none).
func _rigid_error(m: Transform2D) -> float:
	var e: float = absf(m.x.length() - 1.0)
	e = maxf(e, absf(m.y.length() - 1.0))
	e = maxf(e, absf(m.x.dot(m.y)))
	e = maxf(e, absf(m.x.cross(m.y) - 1.0))
	return e


func _hand_rigid(tag: String, aff: Dictionary) -> void:
	for side: String in RigPose.SIDES:
		var m: Transform2D = aff["hand_" + side]
		_check("%s hand unsheared %s" % [tag, side], _rigid_error(m) <= TOL_UNIT, "%.6f" % _rigid_error(m))


## A fixture sample (pos and scale as [x, y]) as RigPose takes it (Vector2).
func _sample_of(j: Dictionary) -> Dictionary:
	var rot: Dictionary = j["rot"]
	var elev: Dictionary = j["elev"]
	var out: Dictionary = {"rot": rot.duplicate(), "elev": elev.duplicate(), "pos": {}, "scale": {}}
	for group: String in ["pos", "scale"]:
		var src: Dictionary = j[group]
		var dst: Dictionary = out[group]
		for c: String in src:
			var v: Array = src[c]
			dst[c] = Vector2(float(v[0]), float(v[1]))
	if j.has("arm_scale"):
		var arm_scale: Dictionary = j["arm_scale"]
		out["arm_scale"] = arm_scale.duplicate()
	return out


## fk on hand-made samples: the k floor, head offset, uneven torso scale, large
## turns, arm_scale together with elevation (nothing an M1 clip drives).
func _poses(fx: Dictionary) -> void:
	var cases: Array = fx["pose"]
	var floored: int = 0
	for c: Dictionary in cases:
		var race_id: String = str(c["race"])
		var tag: String = "pose %s #%d" % [race_id, int(c["n"])]
		var frames: Dictionary = _frames(race_id)
		var js: Dictionary = c["sample"]
		var s: Dictionary = _sample_of(js)
		var got: Dictionary = RigPose.fk(frames, s)
		var want: Dictionary = c["affines"]
		_same_affines(tag, got, want, true)
		_attached(tag, frames, got)
		_hand_rigid(tag, got)
		# an arm seen end-on keeps K_FLOOR of its length
		var elev: Dictionary = s["elev"]
		if float(elev["upperarm_r"]) > 85.0 and not s.has("arm_scale"):
			var fu: Dictionary = frames["upperarm_r"]
			var ax: Array = fu["ax"]
			var m_u: Transform2D = got["upperarm_r"]
			var along: float = m_u.basis_xform(Vector2(float(ax[0]), float(ax[1]))).length()
			_check(tag + " k floor", absf(along - RigPose.K_FLOOR) <= TOL_UNIT, "%.5f" % along)
			floored += 1
	_check("k floor exercised", floored >= 6, "%d" % floored)


func _bind(fx: Dictionary) -> void:
	var races: Array = fx["races"]
	for r: Variant in races:
		var race_id: String = str(r)
		var frames: Dictionary = _frames(race_id)
		_check("pack %s has frames" % race_id, frames.has("torso"), "")
		var aff: Dictionary = RigPose.fk(frames, RigPose.zero_sample())
		_check("bind %s frame count" % race_id, aff.size() == RigPose.POSED.size(), "%d" % aff.size())
		for n: String in RigPose.POSED:
			if not aff.has(n):
				_check("bind %s %s" % [race_id, n], false, "not posed")
				continue
			var m: Transform2D = aff[n]
			var off: float = maxf((m * Vector2(1000.0, 600.0)).distance_to(Vector2(1000.0, 600.0)), m.origin.length())
			_check("bind %s %s is identity" % [race_id, n], off <= 0.001 and _rigid_error(m) <= 1e-6, "off %.5f px" % off)


func _blend(fx: Dictionary) -> void:
	var clips: Dictionary = RigClips.data()
	var orc: Dictionary = _frames("orc")
	var cases: Array = fx["blend"]
	for c: Dictionary in cases:
		var ca: Array = c["a"]
		var cb: Array = c["b"]
		var w: float = float(c["w"])
		var a: Dictionary = RigPose.sample(clips, str(ca[0]), float(ca[1]))
		var b: Dictionary = RigPose.sample(clips, str(cb[0]), float(cb[1]))
		var tag: String = "blend %s>%s w=%.2f" % [str(ca[0]), str(cb[0]), w]
		if bool(c["ik"]):
			var tg: Array = c["ik_target"]
			b = RigPose.ik_arm(orc, a, str(c["ik_side"]), Vector2(float(tg[0]), float(tg[1])))
			tag += " ik"
		var got: Dictionary = RigPose.blend(a, b, w)
		var want: Dictionary = c["sample"]
		_same_sample(tag, got, want)
		if c.has("affines"):
			var want_aff: Dictionary = c["affines"]
			_same_affines(tag, RigPose.fk(orc, got), want_aff, true)
	# the ends of a blend are its inputs, and the inputs are not modified
	var p: Dictionary = RigPose.sample(clips, "idle", 0.7)
	var q: Dictionary = RigPose.sample(clips, "swing_right", 0.32)
	var p_rot: Dictionary = p["rot"]
	var before: float = float(p_rot["upperarm_r"])
	var half: Dictionary = RigPose.blend(p, q, 0.5)
	var half_rot: Dictionary = half["rot"]
	half_rot["upperarm_r"] = 999.0
	_check("blend leaves its inputs alone", is_equal_approx(float(p_rot["upperarm_r"]), before), "")


func _ik(fx: Dictionary) -> void:
	var clips: Dictionary = RigClips.data()
	var cases: Array = fx["ik"]
	var seen: Dictionary = {}
	for c: Dictionary in cases:
		var race_id: String = str(c["race"])
		var side: String = str(c["side"])
		var kind: String = str(c["kind"])
		var tg: Array = c["target"]
		var target: Vector2 = Vector2(float(tg[0]), float(tg[1]))
		var tag: String = "ik %s %s %s %s (%.0f, %.0f)" % [race_id, str(c["clip"]), side, kind, target.x, target.y]
		var frames: Dictionary = _frames(race_id)
		var base: Dictionary = RigPose.sample(clips, str(c["clip"]), float(c["t"]))
		var solved: Dictionary = RigPose.ik_arm(frames, base, side, target)
		var want: Dictionary = c["sample"]
		# A target a few px from the shoulder is inside the inner ring: only its
		# direction is used, and that direction magnifies the 32-bit rounding of the
		# sample's Vector2 scale. The angles get a looser bound there; the affines
		# below are still held to 0.01 px.
		_same_sample(tag + " sample", solved, want, TOL_CLOSE_DEG if kind == "close" else TOL_UNIT)
		var aff: Dictionary = RigPose.fk(frames, solved)
		var want_aff: Dictionary = c["affines"]
		_same_affines(tag, aff, want_aff, false)
		var fh: Dictionary = frames["hand_" + side]
		var fu: Dictionary = frames["upperarm_" + side]
		var m_h: Transform2D = aff["hand_" + side]
		var m_u: Transform2D = aff["upperarm_" + side]
		var hand: Vector2 = m_h * RigPose.frame_origin(fh)
		var shoulder: Vector2 = m_u * RigPose.frame_origin(fu)
		var wh: Array = c["hand"]
		_check(tag + " hand as pose.py", hand.distance_to(Vector2(float(wh[0]), float(wh[1]))) <= TOL_PX, "")
		var reach: float = RigPose.chain_length(frames, side) * RigPose.IK_REACH_K
		if kind == "inside" or kind == "at":
			_check(tag + " hand on target", hand.distance_to(target) <= 1.0, "%.3f px away" % hand.distance_to(target))
		elif kind == "beyond":
			_check(tag + " hand on the reach ring", absf(shoulder.distance_to(hand) - reach) <= 1.0,
				"%.3f of reach %.3f" % [shoulder.distance_to(hand), reach])
			var aim: float = absf(angle_difference((hand - shoulder).angle(), (target - shoulder).angle()))
			_check(tag + " arm points at the target", aim <= 0.01, "%.4f rad off" % aim)
		_check(tag + " hand unsheared", _rigid_error(m_h) <= TOL_UNIT, "")
		_attached(tag, frames, RigPose.fk(frames, solved))
		# the arm is drawn at uniform reach_k, the other arm and everything else are untouched
		var m_lin: float = absf(m_u.x.length() - RigPose.IK_REACH_K) + absf(m_u.y.length() - RigPose.IK_REACH_K) + absf(m_u.x.dot(m_u.y))
		_check(tag + " arm at uniform reach_k", m_lin <= TOL_UNIT, "%.6f" % m_lin)
		var other: String = "l" if side == "r" else "r"
		var base_aff: Dictionary = RigPose.fk(frames, base)
		var o_new: Transform2D = aff["hand_" + other]
		var o_old: Transform2D = base_aff["hand_" + other]
		_check(tag + " other arm untouched", o_new.is_equal_approx(o_old), "")
		seen[kind + side] = true
	_check("ik covers inside/at/beyond/close on both sides", seen.size() == 8, "%d of 8" % seen.size())


func _reach(fx: Dictionary) -> void:
	var races: Array = fx["races"]
	var hit: float = float(RigClips.marks("swing_right").get("hit", -1.0))
	_check("swing_right has a hit mark", hit > 0.0, "")
	for r: Variant in races:
		var race_id: String = str(r)
		var frames: Dictionary = _frames(race_id)
		var aff: Dictionary = RigPose.fk(frames, RigClips.sample("swing_right", hit))
		var fu: Dictionary = frames["upperarm_r"]
		var fh: Dictionary = frames["hand_r"]
		var m_u: Transform2D = aff["upperarm_r"]
		var m_h: Transform2D = aff["hand_r"]
		var span: float = (m_u * RigPose.frame_origin(fu)).distance_to(m_h * RigPose.frame_origin(fh))
		var chain: float = RigPose.chain_length(frames, "r")
		_check("swing_right reach at hit, %s" % race_id, chain > 0.0 and span >= 0.92 * chain,
			"%.1f px of a %.1f px chain (%.3f)" % [span, chain, span / maxf(chain, 0.001)])


func _phase(fx: Dictionary) -> void:
	var cases: Array = fx["phase"]
	for c: Dictionary in cases:
		var clip: String = str(c["clip"])
		var state: int = int(c["state"])
		var p: float = float(c["progress"])
		var got: float = RigPose.phase_time(RigClips.marks(clip), RigClips.length(clip), state, p)
		_check("phase_time %s state %d p=%.3f" % [clip, state, p], absf(got - float(c["t"])) <= 1e-6,
			"%.6f, pose.py says %.6f" % [got, float(c["t"])])
	for clip: String in ["swing_right", "swing_left", "thrust"]:
		var m: Dictionary = RigClips.marks(clip)
		var length: float = RigClips.length(clip)
		_check("%s has marks" % clip, m.has("windup_end") and m.has("hit") and m.has("strike_end"), str(m))
		_check("%s STRIKE 0.5 is the hit mark" % clip,
			RigPose.phase_time(m, length, RigPose.PHASE_STRIKE, 0.5) == float(m.get("hit", -1.0)), "")
		_check("%s WINDUP 0 is the clip start" % clip, RigPose.phase_time(m, length, RigPose.PHASE_WINDUP, 0.0) == 0.0, "")
		_check("%s WINDUP 1 meets STRIKE 0" % clip,
			is_equal_approx(RigPose.phase_time(m, length, RigPose.PHASE_WINDUP, 1.0), RigPose.phase_time(m, length, RigPose.PHASE_STRIKE, 0.0)), "")
		_check("%s STRIKE 1 meets RECOVERY 0" % clip,
			is_equal_approx(RigPose.phase_time(m, length, RigPose.PHASE_STRIKE, 1.0), RigPose.phase_time(m, length, RigPose.PHASE_RECOVERY, 0.0)), "")
		_check("%s RECOVERY 1 is the clip end" % clip,
			is_equal_approx(RigPose.phase_time(m, length, RigPose.PHASE_RECOVERY, 1.0), length), "")
		_check("%s IDLE is no phase" % clip, RigPose.phase_time(m, length, RigPose.PHASE_IDLE, 0.5) == RigPose.NO_PHASE, "")
		# clip time never runs backwards through an attack
		var prev: float = -1.0
		var ordered: bool = true
		for state: int in [RigPose.PHASE_WINDUP, RigPose.PHASE_STRIKE, RigPose.PHASE_RECOVERY]:
			for i: int in range(21):
				var t: float = RigPose.phase_time(m, length, state, float(i) / 20.0)
				if t < prev - 1e-9:
					ordered = false
				prev = t
		_check("%s phase time is monotonic" % clip, ordered, "")


func _resolve(fx: Dictionary) -> void:
	var skel: Dictionary = RigLibrary.skeleton()
	var cases: Array = fx["resolve"]
	for c: Array in cases:
		var got: String = RigPose.resolve_frame(skel, str(c[0]))
		_check("resolve_frame %s" % str(c[0]), got == str(c[1]), "%s, pose.py says %s" % [got, str(c[1])])
		_check("resolve_frame %s is posed" % str(c[0]), RigPose.POSED.has(got), got)
	var expect: Dictionary = {"grip_r": "hand_r", "palm_l": "hand_l", "wrist_r": "forearm_r", "back": "torso",
		"head_full": "head", "foot_l": "foot_l", "shoulder_r": "shoulder_r", "torso": "torso"}
	for n: String in expect:
		_check("resolve_frame %s -> %s" % [n, str(expect[n])], RigPose.resolve_frame(skel, n) == str(expect[n]),
			RigPose.resolve_frame(skel, n))
	# every frame name of every fixture race resolves to a posed frame fk() produces
	var races: Array = fx["races"]
	for r: Variant in races:
		var frames: Dictionary = _frames(str(r))
		var aff: Dictionary = RigPose.fk(frames, RigPose.zero_sample())
		var lost: String = ""
		for n: String in frames:
			if not aff.has(RigPose.resolve_frame(skel, n)):
				lost += " " + n
		_check("every %s frame resolves to a posed frame" % str(r), lost == "", lost)


func _clips_api(fx: Dictionary) -> void:
	var want_names: Array = fx["clips"]
	var names: PackedStringArray = RigClips.names()
	_check("RigClips.names count", names.size() == want_names.size(), "%d, fixture has %d" % [names.size(), want_names.size()])
	for n: Variant in want_names:
		var clip: String = str(n)
		_check("RigClips.has %s" % clip, RigClips.has(clip) and names.has(clip), "")
		_check("RigClips.length %s" % clip, RigClips.length(clip) > 0.0, "")
	for clip: String in ["idle", "walk", "swing_right", "swing_left", "thrust"]:
		_check("M1 clip %s is built" % clip, RigClips.has(clip), "")
	_check("RigClips.has rejects an unknown clip", not RigClips.has("no_such_clip"), "")
	_check("RigClips.length of an unknown clip is 0", RigClips.length("no_such_clip") == 0.0, "")
	_check("RigClips.marks of an unknown clip is empty", RigClips.marks("no_such_clip").is_empty(), "")
	_check("idle and walk loop, swings do not", RigClips.loops("idle") and RigClips.loops("walk") and not RigClips.loops("swing_right"), "")
	var rest: Dictionary = RigClips.rest()
	var rest_rot: Dictionary = rest["rot"]
	var rest_elev: Dictionary = rest["elev"]
	var data_rest: Dictionary = RigClips.data().get("rest", {})
	var data_rot: Dictionary = data_rest.get("rot", {})
	var data_elev: Dictionary = data_rest.get("elev", {})
	for c: String in ["upperarm_l", "forearm_l", "hand_l", "upperarm_r", "forearm_r", "hand_r"]:
		_check("rest rot %s" % c, data_rot.has(c) and is_equal_approx(float(rest_rot[c]), float(data_rot[c])), "")
	for c: String in RigPose.ELEV_CHANNELS:
		_check("rest elev %s" % c, data_elev.has(c) and is_equal_approx(float(rest_elev[c]), float(data_elev[c])), "")
	_check("rest leaves head and torso at zero", float(rest_rot["head"]) == 0.0 and float(rest_rot["torso"]) == 0.0, "")
	_check("rest sample has every channel", rest_rot.size() == RigPose.ROT_CHANNELS.size() and rest_elev.size() == RigPose.ELEV_CHANNELS.size(), "")
	# a channel the clip does not drive takes rest: thrust never moves the left arm
	var th: Dictionary = RigClips.sample("thrust", 0.3)
	var th_rot: Dictionary = th["rot"]
	_check("undriven arm takes rest", is_equal_approx(float(th_rot["upperarm_l"]), float(rest_rot["upperarm_l"])), "")
	# loops wrap, one-shots clamp
	var w0: Dictionary = RigClips.sample("walk", 0.2)
	var w1: Dictionary = RigClips.sample("walk", 0.2 + 3.0 * RigClips.length("walk"))
	var w0_rot: Dictionary = w0["rot"]
	var w1_rot: Dictionary = w1["rot"]
	_check("walk wraps", absf(float(w0_rot["torso"]) - float(w1_rot["torso"])) <= TOL_UNIT, "")
	var e0: Dictionary = RigClips.sample("thrust", RigClips.length("thrust"))
	var e1: Dictionary = RigClips.sample("thrust", 99.0)
	var e0_rot: Dictionary = e0["rot"]
	var e1_rot: Dictionary = e1["rot"]
	_check("thrust clamps", is_equal_approx(float(e0_rot["upperarm_r"]), float(e1_rot["upperarm_r"])), "")


# ------------------------------------------------------------- the second hand

static func _v(a: Variant) -> Vector2:
	var arr: Array = a
	return Vector2(float(arr[0]), float(arr[1]))


func _ik_fs(fx: Dictionary) -> void:
	var clips: Dictionary = RigClips.data()
	var cases: Array = fx.get("ik_fs", [])
	_check("ik_fs cases", cases.size() >= 48, "%d" % cases.size())
	for c: Dictionary in cases:
		var race_id: String = str(c["race"])
		var side: String = str(c["side"])
		var target: Vector2 = _v(c["target"])
		var tag: String = "ik_fs %s %s (%.1f, %.1f)" % [race_id, side, target.x, target.y]
		var frames: Dictionary = _frames(race_id)
		var base: Dictionary = RigPose.sample(clips, "idle", 0.7)
		var solved: Dictionary = RigPose.ik_arm_fs(frames, base, side, target, RigPose.K_GOAL, float(c["bend"]))
		_same_sample(tag + " sample", solved, c["sample"], 1e-3)
		var aff: Dictionary = RigPose.fk(frames, solved)
		var m_h: Transform2D = aff["hand_" + side]
		var fh: Dictionary = frames["hand_" + side]
		var hand: Vector2 = m_h * RigPose.frame_origin(fh)
		_check(tag + " hand as pose.py", hand.distance_to(_v(c["hand"])) <= TOL_PX, "%.4f px" % hand.distance_to(_v(c["hand"])))
		_check(tag + " hand unsheared", _rigid_error(m_h) <= TOL_UNIT, "")
		_attached(tag, frames, aff)


func _two_hand(fx: Dictionary) -> void:
	var cases: Array = fx.get("two_hand", [])
	_check("two_hand cases", cases.size() >= 60, "%d" % cases.size())
	for c: Dictionary in cases:
		var tag: String = "two_hand %s %s %s@%.3f" % [str(c["item"]), str(c["race"]), str(c["action"]), float(c["t"])]
		var frames: Dictionary = _frames(str(c["race"]))
		var spec: Dictionary = c["spec"]
		var got: Dictionary = RigPose.second_hand(frames, _sample_of(c["in"]), spec)
		var solved: Dictionary = got["sample"]
		_same_sample(tag + " sample", solved, c["sample"], TOL_SECOND_DEG)
		var reached: Vector2 = got["reached"]
		_check(tag + " off fist as pose.py", reached.distance_to(_v(c["off_fist"])) <= TOL_PX,
			"%.4f px" % reached.distance_to(_v(c["off_fist"])))
		var aff: Dictionary = RigPose.fk(frames, solved)
		var m_r: Transform2D = aff["hand_r"]
		var g2: Vector2 = m_r * _v(spec["point"])
		_check(tag + " grip2 as pose.py", g2.distance_to(_v(c["g2"])) <= TOL_PX, "%.4f px" % g2.distance_to(_v(c["g2"])))
		_attached(tag, frames, aff)


func _bow(fx: Dictionary) -> void:
	var cases: Array = fx.get("bow", [])
	_check("bow cases", cases.size() >= 15, "%d" % cases.size())
	var cp: RigPose.ClipPlan = RigClips.plan("bow_draw")
	for c: Dictionary in cases:
		var t: float = float(c["t"])
		var tag: String = "bow %s @%.4f" % [str(c["race"]), t]
		var frames: Dictionary = _frames(str(c["race"]))
		var spec: Dictionary = c["spec"]
		var w: float = RigPose.aux_value(cp, "reach", t)
		_check(tag + " reach weight", absf(w - float(c["w"])) <= 1e-6, "%f vs %f" % [w, float(c["w"])])
		var s_in: Dictionary = _sample_of(c["in"])
		# the string point with the anchor clamp (pose.bow_draw_point)
		var bp: Vector2 = RigPose.bow_draw_point(RigPose.fk_plan(frames), RigPose.flat_of(s_in), RigPose.hold_spec_of(spec),
			float(c["depth"]))
		_check(tag + " bow_draw_point as pose.py", bp.distance_to(_v(spec["point"])) <= TOL_PX,
			"%s vs %s" % [str(bp), str(spec["point"])])
		var solved: Dictionary = s_in
		if w > 0.0:
			var got: Dictionary = RigPose.second_hand(frames, s_in, spec)
			var sh: Dictionary = got["sample"]
			solved = sh if w >= 1.0 else RigPose.blend(s_in, sh, w)
		_same_sample(tag + " sample", solved, c["sample"], TOL_SECOND_DEG)
		# the string as the animator draws it (pack space)
		var aff: Dictionary = RigPose.fk(frames, solved)
		var xm: Transform2D = aff["hand_r"]
		var xo: Transform2D = aff["hand_l"]
		var nocks: Array = spec["nocks"]
		var pts: PackedVector2Array = PackedVector2Array()
		if RigPose.aux_value(cp, "string", t) >= 0.5 and w > 0.5:
			pts = PackedVector2Array([xm * _v(nocks[0]), xo * _v(spec["off_centre"]), xm * _v(nocks[1])])
		else:
			var tw: float = RigPose.aux_value(cp, "twang", t)
			if tw != 0.0:
				var mid: Vector2 = xm * _v(spec["mid"]) - xm.basis_xform(_v(spec["n"]) * (float(spec["draw_px"]) * tw))
				pts = PackedVector2Array([xm * _v(nocks[0]), mid, xm * _v(nocks[1])])
		var want: Array = c["string"]
		var ok: bool = pts.size() == want.size()
		var off: float = 0.0
		if ok:
			for i: int in pts.size():
				off = maxf(off, pts[i].distance_to(_v(want[i])))
		_check(tag + " string as pose.py", ok and off <= TOL_PX, "%d points, %d wanted, off %.4f px" % [pts.size(), want.size(), off])


func _flinch(fx: Dictionary) -> void:
	var cases: Array = fx.get("flinch", [])
	_check("flinch cases", cases.size() >= 90, "%d" % cases.size())
	var slots: PackedInt32Array = RigAnimator.mask_slots(RigAnimator.HIT_REACT)
	_check("hit_react is additive", RigClips.additive(RigAnimator.HIT_REACT), "")
	for c: Dictionary in cases:
		var tag: String = "flinch %s t%.2f push %s k%.1f g%.1f" % [str(c["base"]), float(c["t"]), str(c["push"]), float(c["k"]), float(c["guard"])]
		var s: PackedFloat64Array = RigPose.flat_of(_sample_of(c["in"]))
		var before: PackedFloat64Array = s.duplicate()
		RigPose.add_flinch_flat(s, RigClips.sample_flat(RigAnimator.HIT_REACT, float(c["t"])), slots, _v(c["push"]),
			float(c["k"]), float(c["guard"]))
		_same_sample(tag, RigPose.sample_of(s), c["sample"])
		if float(c["guard"]) >= 1.0:
			var moved: String = ""
			for i: int in RigPose.F_SIZE:
				if i == RigPose.F_ROT_HEAD or i == RigPose.F_POS + 2 or i == RigPose.F_POS + 3:
					continue
				if s[i] != before[i]:
					moved += " %d" % i
			_check(tag + " guard 1: only the head moves (bit-identical)", moved == "", moved)


func _aux(fx: Dictionary) -> void:
	var cases: Array = fx.get("aux", [])
	_check("aux cases", cases.size() >= 100, "%d" % cases.size())
	for c: Dictionary in cases:
		var cp: RigPose.ClipPlan = RigClips.plan(str(c["clip"]))
		var v: float = RigPose.aux_value(cp, str(c["channel"]), float(c["t"]), float(c.get("fallback", 0.0)))
		_check("aux %s %s @%.4f" % [str(c["clip"]), str(c["channel"]), float(c["t"])], absf(v - float(c["v"])) <= 1e-6,
			"%f vs %f" % [v, float(c["v"])])


# ------------------------------------------------------------------------------ cast

func _cast(fx: Dictionary) -> void:
	var rows: Array = fx.get("cast_time", [])
	_check("cast: fixture has cast_time rows", rows.size() > 100, "%d rows" % rows.size())
	var worst: float = 0.0
	for r: Dictionary in rows:
		var clip: String = str(r["clip"])
		var t: float = RigPose.cast_time(RigClips.marks(clip), RigClips.length(clip), int(r["state"]),
			float(r["progress"]), float(r["windup_s"]))
		var off: float = absf(t - float(r["t"]))
		worst = maxf(worst, off)
		_check("cast_time %s state %d p %.4f D %.2f" % [clip, int(r["state"]), float(r["progress"]), float(r["windup_s"])],
			off <= 1e-6, "got %.9f want %.9f" % [t, float(r["t"])])
	for r: Array in fx.get("cast_phase", []):
		_check("cast_phase %d" % int(r[0]), RigPose.cast_phase(int(r[0])) == int(r[1]))
	var picks: Array = fx.get("cast_pick", [])
	_check("cast: fixture has 16 cast_pick rows", picks.size() == 16)
	for r: Array in picks:
		var got: Array = RigPose.cast_pick(bool(r[0]), str(r[1]), bool(r[2]), bool(r[3]))
		_check("cast_pick %s" % str(r), str(got[0]) == str(r[4]) and int(got[1]) == int(r[5]), str(got))
	# the retime's shape on the real clip: monotonic, the gather done at min(charge, D/3),
	# the push begun at D - min(windup_end - push, D/3), windup_end at D, hit at release 0.5
	var mk: Dictionary = RigClips.marks("cast")
	var ln: float = RigClips.length("cast")
	for d: float in [0.3, 0.8, 2.0]:
		var prev: float = -1.0
		var mono: bool = true
		for i: int in 401:
			var t: float = RigPose.cast_time(mk, ln, RigPose.PHASE_WINDUP, float(i) / 400.0, d)
			mono = mono and t >= prev - 1e-12
			prev = t
		_check("cast_time D %.1f: monotonic" % d, mono)
		var g: float = minf(float(mk["charge"]), d / 3.0)
		var rr: float = minf(float(mk["windup_end"]) - float(mk["push"]), d / 3.0)
		_check("cast_time D %.1f: charge at g" % d, absf(RigPose.cast_time(mk, ln, 1, g / d, d) - float(mk["charge"])) < 1e-9)
		_check("cast_time D %.1f: push at D - r" % d, absf(RigPose.cast_time(mk, ln, 1, (d - rr) / d, d) - float(mk["push"])) < 1e-9)
		_check("cast_time D %.1f: windup_end at D" % d, absf(RigPose.cast_time(mk, ln, 1, 1.0, d) - float(mk["windup_end"])) < 1e-9)
		_check("cast_time D %.1f: hit at release 0.5" % d, absf(RigPose.cast_time(mk, ln, 2, 0.5, d) - float(mk["hit"])) < 1e-9)
