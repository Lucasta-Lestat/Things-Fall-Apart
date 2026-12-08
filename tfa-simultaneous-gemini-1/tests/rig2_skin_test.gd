extends Node2D
# Rig2 skinning gate (docs/design/rig2_skinning.md 4, 5, 6, 8.4 and 10): RigSkin against
# tools/rigkit/skin.py. Headless-safe: pure arithmetic, no nodes, no pixels.
# Fixture: tests/fixtures/rig2_skin_fixture.json; regenerate with
#     python -m tools.rigkit.skin export-fixture
#  1. FIELD    RigSkin.sample_c at 200 points per race (inside, outside and off the grid).
#  2. BODY     RigSkin.body per race: vertices, chain coordinate, arm side, the four
#              weights, the triangle list of every draw tier (exact, in order), the
#              bare flags, the lift flags (the trunk tier's arm-weighted triangles, drawn
#              as "SkinShoulder" over feet items), the core rectangles.
#  3. DEFORM   RigSkin.deform of the body mesh at 11 poses per race (the hit flinch peak,
#              the death clip's last pose and "arms_across", both upper arms turned past
#              180 degrees as a two-handed grip turns them, among them), within the
#              fixture's tolerance (0.02 px; the task's limit is 0.05); deform_plan
#              agrees with deform; the zero and empty poses give the bind vertices;
#              RigSkin.arms_behind against anim_sheet's rule; at arms_across the shoulder
#              band keeps its size (SHOULDER_STEPS chain) where plain linear blending
#              collapses it onto the joint.
#  4. GARMENT  RigSkin.garment for 3 items x 8 races: mode, subdivision, fitted
#              vertices, UVs, c, side, the triangles of every tier, and the deformed
#              vertices at 3 poses. (Fitted positions are float32 here and float64 in
#              Python, so a tier is compared as a set of triangles plus "ordered by
#              ascending c"; the summary line says how many also match in order.)
#  5. PIECES   subdivide, skin_mode defaults, chain weights, clipping keeps area and
#              puts every new vertex on one frame and every triangle in its tier.
#  6. MUTATION the comparisons above are run again on deliberately broken data and
#              must FAIL each time: swapped weights, no weights, a one-frame blend, a
#              flipped arm side, a reversed tier, a weight field scaled by 0.9, hard
#              bands (c rounded), bands 3 % narrower, moved lift lines; and on a garment.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_skin_test.tscn
# Prints `PASS rig2_skin_test checks=<n> ...` or `FAIL ...`; exit code 1 on failure.
const FIXTURE: String = "res://tests/fixtures/rig2_skin_fixture.json"
const TOL_C: float = 2e-6          # the fixture rounds c to 6 places
const TOL_C_FIT: float = 1e-4      # c sampled at a float32 fitted position
const TOL_W: float = 2e-6
const MIN_CHECKS: int = 300
const BAND_MIN: float = 0.35       # _band_size at arms_across (pose_check.BAND_MIN)

var fails: int = 0
var checks: int = 0
var tol: float = 0.02
var worst_body: float = 0.0
var worst_garment: float = 0.0
var worst_plan: float = 0.0
var ordered_same: int = 0
var garments_seen: int = 0
var poses: Array = []              # [[name, sample]]


func _check(what: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 40:
			print("FAIL %s %s" % [what, detail])


func _ready() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	if not (parsed is Dictionary):
		print("FAIL rig2_skin_test: cannot read %s" % FIXTURE)
		get_tree().quit(1)
		return
	var fx: Dictionary = parsed
	tol = float(fx["tolerance_px"])
	_check("fixture key is RigSkin.KEY", str(fx["key"]) == RigSkin.KEY)
	_check("tolerance is within the 0.05 px limit", tol <= 0.05)
	var fx_poses: Array = fx["poses"]
	for p: Dictionary in fx_poses:
		var sample_json: Dictionary = p["sample"]
		poses.append([str(p["name"]), _sample_of(sample_json)])
	_check("11 poses", poses.size() == 11, str(poses.size()))
	var races: Dictionary = fx["races"]
	_check("9 races (8 default packs + mephistkin_female/legacy)", races.size() == 9, str(races.size()))
	_check("the fixture carries a pack with loose hair", races.has("mephistkin_female/legacy"))
	for race_id: String in races.keys():
		var entry: Dictionary = races[race_id]
		_field(race_id, entry)
		_body(race_id, entry)
	var garments: Array = fx["garments"]
	_check("3 garments x 8 races", garments.size() == 24, str(garments.size()))
	for g: Dictionary in garments:
		_garment(g)
	_pieces()
	_mutations(fx)
	# a GDScript runtime error aborts only the function it happens in, so a crashed
	# section would otherwise pass silently: assert the check count
	_check("check count", checks >= MIN_CHECKS, "only %d checks ran, need %d" % [checks, MIN_CHECKS])
	var tail: String = "checks=%d worst body %.5f px, garment %.5f px, plan %.6f px (tolerance %.2f); %d of %d garments in the reference's triangle order" % [
		checks, worst_body, worst_garment, worst_plan, tol, ordered_same, garments_seen]
	if fails > 0:
		print("FAIL rig2_skin_test failures=%d %s" % [fails, tail])
	else:
		print("PASS rig2_skin_test %s" % tail)
	get_tree().quit(1 if fails > 0 else 0)


# ------------------------------------------------------------------------ helpers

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


func _pts(flat: Array) -> PackedVector2Array:
	var out: PackedVector2Array = PackedVector2Array()
	@warning_ignore("integer_division")
	out.resize(flat.size() / 2)
	for i: int in out.size():
		out[i] = Vector2(float(flat[i * 2]), float(flat[i * 2 + 1]))
	return out


func _ints(flat: Array) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	out.resize(flat.size())
	for i: int in flat.size():
		out[i] = int(flat[i])
	return out


## Largest distance between two point lists (INF when the sizes differ).
func _worst(a: PackedVector2Array, b: PackedVector2Array) -> float:
	if a.size() != b.size():
		return INF
	var w: float = 0.0
	for i: int in a.size():
		w = maxf(w, a[i].distance_to(b[i]))
	return w


func _worst_f(a: PackedFloat64Array, b: Array) -> float:
	if a.size() != b.size():
		return INF
	var w: float = 0.0
	for i: int in a.size():
		w = maxf(w, absf(a[i] - float(b[i])))
	return w


func _worst_w(a: PackedFloat32Array, b: Array) -> float:
	if a.size() != b.size():
		return INF
	var w: float = 0.0
	for i: int in a.size():
		w = maxf(w, absf(a[i] - float(b[i])))
	return w


## A triangle list as sorted keys: equal lists = the same set of (ordered) triangles.
func _tri_set(tris: PackedInt32Array) -> PackedInt64Array:
	var out: PackedInt64Array = PackedInt64Array()
	@warning_ignore("integer_division")
	out.resize(tris.size() / 3)
	for i: int in out.size():
		out[i] = (tris[i * 3] << 40) | (tris[i * 3 + 1] << 20) | tris[i * 3 + 2]
	out.sort()
	return out


## True when the triangles are in ascending order of the summed (quantised) c of their
## corners, as skin.clip_tiers sorts them.
func _ascending(tris: PackedInt32Array, c: PackedFloat64Array) -> bool:
	var prev: int = -1
	for t: int in range(0, tris.size(), 3):
		var key: int = 0
		for k: int in 3:
			key += RigSkin._round_even(c[tris[t + k]] * RigSkin.C_SCALE)
		if key < prev:
			return false
		prev = key
	return true


## A fixture race key is "race" (the default variant) or "race/variant" (skin.py FIXTURE_RACES).
func _pack(key: String) -> Dictionary:
	var parts: PackedStringArray = key.split("/")
	return RigLibrary.race(parts[0], parts[1] if parts.size() > 1 else "default")


## The pack's bind shoulder joints (pack px), as deform and plan take them.
func _joints(race_id: String) -> PackedVector2Array:
	var race: Dictionary = _pack(race_id)
	return RigSkin.joints(race["frames"])


func _pose_index(pose_name: String) -> int:
	for i: int in poses.size():
		var pose: Array = poses[i]
		if str(pose[0]) == pose_name:
			return i
	return -1


## The middle of both shoulder bands (vertices with torso and upper-arm weight both
## over 0.3): summed posed distance to the posed shoulder joint over the summed bind
## distance to the bind joint. ~1 when the band turns with the arm; linear blending of
## two frames turned ~180 degrees apart pulls it onto the joint (~0.1). Lowest side.
func _band_size(verts: PackedVector2Array, side: PackedByteArray, w: PackedFloat32Array,
		posed: PackedVector2Array, joints: PackedVector2Array, fk: Dictionary) -> float:
	var worst: float = INF
	for s: int in 2:
		var x_u: Transform2D = fk.get("upperarm_" + RigSkin.SIDES[s], Transform2D.IDENTITY)
		var pj: Vector2 = x_u * joints[s]
		var db: float = 0.0
		var dp: float = 0.0
		for i: int in verts.size():
			if int(side[i]) == s and w[i * 4] > 0.3 and w[i * 4 + 1] > 0.3:
				db += verts[i].distance_to(joints[s])
				dp += posed[i].distance_to(pj)
		if db > 0.0:
			worst = minf(worst, dp / db)
	return worst


func _fk(race_id: String, pose_index: int) -> Dictionary:
	var race: Dictionary = _pack(race_id)
	var frames: Dictionary = race["frames"]
	var pose: Array = poses[pose_index]
	var sample: Dictionary = pose[1]
	return RigPose.fk(frames, sample)


# ------------------------------------------------------------------------ 1. field

func _field(race_id: String, e: Dictionary) -> void:
	var race: Dictionary = _pack(race_id)
	_check(race_id + " pack can be skinned", RigSkin.usable(race))
	if not RigSkin.usable(race):
		return
	var blk: Dictionary = RigSkin.block(race)
	var flat: Array = e["points"]
	var pts: PackedVector2Array = _pts(flat)
	var want: Array = e["c"]
	_check(race_id + " field: 200 points", pts.size() == 200 and want.size() == 200)
	# the fixture's points have two decimals: sample them in float64, as Python does
	var xs: PackedFloat64Array = PackedFloat64Array()
	var ys: PackedFloat64Array = PackedFloat64Array()
	for i: int in pts.size():
		xs.append(float(flat[i * 2]))
		ys.append(float(flat[i * 2 + 1]))
	var got: PackedFloat64Array = RigSkin._sample_xy(blk, xs, ys)
	var w: float = _worst_f(got, want)
	_check(race_id + " field: sample_c (float64)", w <= TOL_C, "worst %.8f" % w)
	var w32: float = _worst_f(RigSkin.sample_c(blk, pts), want)
	_check(race_id + " field: sample_c (Vector2 points)", w32 <= TOL_C_FIT, "worst %.8f" % w32)
	var lo: float = 9.0
	var hi: float = -9.0
	var inside: int = 0
	for v: float in got:
		lo = minf(lo, v)
		hi = maxf(hi, v)
		if v > 0.0 and v < 3.0:
			inside += 1
	_check(race_id + " field: the points cover trunk, bands and arm", lo == 0.0 and hi > 2.0 and inside >= 10, "%.3f..%.3f, %d in a band" % [lo, hi, inside])
	var frames: Dictionary = race["frames"]
	var torso: Dictionary = frames["torso"]
	var at_torso: PackedFloat64Array = RigSkin.sample_c(blk, PackedVector2Array([RigFit._v(torso["o"])]))
	_check(race_id + " field: 0 at the torso origin", at_torso[0] == 0.0)
	var rects: Array[Rect2] = RigSkin.core_rects(blk)
	var want_rects: Array = e["core_rects"]
	var same: bool = rects.size() == want_rects.size()
	if same:
		for i: int in rects.size():
			var r: Array = want_rects[i]
			if not (rects[i].position.is_equal_approx(Vector2(float(r[0]), float(r[1]))) and rects[i].end.is_equal_approx(Vector2(float(r[2]), float(r[3])))):
				same = false
	_check(race_id + " core rectangles", same and rects.size() > 0, "%d vs %d" % [rects.size(), want_rects.size()])
	# loose hair (skin.py low_hair): the same cells, and the animated character draws them as
	# "HairLow" straight after Body / Bare, before the skin mesh; a pack without any has no such node
	var low: Dictionary = RigSkin.low_hair(race)
	var want_low: Array = e.get("low_hair", [])
	var low_quads: Array[Rect2] = []
	if not low.is_empty():
		low_quads = RigFit.part_quads(low, 0.0)
	var low_same: bool = low_quads.size() == want_low.size()
	if low_same:
		for i: int in low_quads.size():
			var lr: Array = want_low[i]
			if not (low_quads[i].position.is_equal_approx(Vector2(float(lr[0]), float(lr[1]))) and low_quads[i].end.is_equal_approx(Vector2(float(lr[2]), float(lr[3])))):
				low_same = false
	_check(race_id + " low hair cells", low_same, "%d vs %d" % [low_quads.size(), want_low.size()])
	# the pack that keeps HairLow under test (no default pack has loose hair since
	# mephistkin_female's hair3_4 art; skin.py FIXTURE_RACES)
	if race_id == "mephistkin_female/legacy":
		_check(race_id + " has loose locks", want_low.size() > 50, str(want_low.size()))
	var rc: RigCharacter = RigCharacter.new()
	add_child(rc)
	rc.set_animated(true)
	var key_parts: PackedStringArray = race_id.split("/")
	rc.setup(key_parts[0], key_parts[1] if key_parts.size() > 1 else "default")
	var hl: Node = rc.get_node_or_null("HairLow")
	var skin_at: int = -1
	var last_rigid: int = -1
	for child: Node in rc.get_children():
		if skin_at < 0 and str(child.name).begins_with("Skin"):
			skin_at = child.get_index()
		if str(child.name) in ["Body", "HeadBox", "Bare"]:
			last_rigid = child.get_index()
	if want_low.is_empty():
		_check(race_id + " no HairLow node", hl == null and rc.get_node_or_null("Head") is Sprite2D)
	else:
		var ok_low: bool = hl is Polygon2D and rc.get_node_or_null("Head") is Polygon2D
		if ok_low:
			var hp: Polygon2D = hl
			var layers: Dictionary = RigLibrary.skeleton()["body_layers"]
			ok_low = hp.polygons.size() == want_low.size() and hp.z_index == int(layers["body"]) and hp.get_index() > last_rigid and (skin_at < 0 or hp.get_index() < skin_at) and rc.bound_frame(hp) == "torso"
		_check(race_id + " HairLow: the cells, at the body's z, after Body / Bare and before the skin mesh, on the torso", ok_low, "index %d, rigid %d, skin %d, %d polygons of %d, frame %s" % [hl.get_index() if hl != null else -1, last_rigid, skin_at, (hl as Polygon2D).polygons.size() if hl is Polygon2D else -1, want_low.size(), rc.bound_frame(hl) if hl != null else "-"])
	rc.set_animated(false)
	_check(race_id + " static mode keeps the whole head", rc.get_node_or_null("HairLow") == null and rc.get_node_or_null("Head") is Sprite2D)
	rc.queue_free()


# ------------------------------------------------------------------------ 2, 3. body

## Which of the body comparisons fail for a skin mesh `got` against the fixture entry
## `e` (empty = the engine agrees with the reference). `one_frame` breaks the blend
## itself: every frame gets the torso's transform. Used for the real check and for the
## mutation self-checks.
func _body_mismatches(race_id: String, got: Dictionary, e: Dictionary, track: bool, one_frame: bool = false) -> PackedStringArray:
	var bad: PackedStringArray = PackedStringArray()
	if got.is_empty():
		bad.append("no mesh")
		return bad
	var verts: PackedVector2Array = got["verts"]
	var c: PackedFloat64Array = got["c"]
	var side: PackedByteArray = got["side"]
	var w: PackedFloat32Array = got["w"]
	var tiers: Array = got["tiers"]
	var flags: Array = got["bare"]
	var want_verts: PackedVector2Array = _pts(e["verts"])
	var d_verts: float = _worst(verts, want_verts)
	if d_verts > tol:
		bad.append("verts %.4f" % d_verts)
	var d_c: float = _worst_f(c, e["c_verts"])
	if d_c > TOL_C:
		bad.append("c %.7f" % d_c)
	var want_side: Array = e["side"]
	var side_off: int = 0 if side.size() == want_side.size() else 1
	for i: int in mini(side.size(), want_side.size()):
		if int(side[i]) != int(want_side[i]):
			side_off += 1
	if side_off > 0:
		bad.append("side x%d" % side_off)
	var d_w: float = _worst_w(w, e["W"])
	if d_w > TOL_W:
		bad.append("W %.7f" % d_w)
	var want_tiers: Array = e["tiers"]
	var want_flags: Array = e["bare"]
	var lifts: Array = got.get("lift", [])
	var want_lifts: Array = e["lift"]
	for t: int in 3:
		var lf: PackedByteArray = lifts[t] if t < lifts.size() else PackedByteArray()
		var wl: Array = want_lifts[t]
		var lf_off: bool = lf.size() != wl.size()
		for i: int in mini(lf.size(), wl.size()):
			if int(lf[i]) != int(wl[i]):
				lf_off = true
		if lf_off:
			bad.append("tier %d lift flags" % t)
	for t: int in 3:
		var tris: PackedInt32Array = tiers[t]
		if tris != _ints(want_tiers[t]):
			bad.append("tier %d triangles" % t)
		var fl: PackedByteArray = flags[t]
		var wf: Array = want_flags[t]
		var fl_off: bool = fl.size() != wf.size()
		for i: int in mini(fl.size(), wf.size()):
			if int(fl[i]) != int(wf[i]):
				fl_off = true
		if fl_off:
			bad.append("tier %d bare flags" % t)
	var deforms: Dictionary = e["deform"]
	var joints: PackedVector2Array = _joints(race_id)
	var plan: Dictionary = RigSkin.plan(verts, side, w, joints)
	for pi: int in poses.size():
		var pose: Array = poses[pi]
		var pose_name: String = str(pose[0])
		var fk: Dictionary = _fk(race_id, pi)
		if one_frame:
			var x_t: Transform2D = fk["torso"]
			for k: String in fk.keys():
				fk[k] = x_t
		var out: PackedVector2Array = RigSkin.deform(verts, side, w, fk, joints)
		var d: float = _worst(out, _pts(deforms[pose_name]))
		if d > tol:
			bad.append("deform %s %.4f" % [pose_name, d])
		var d_plan: float = _worst(RigSkin.deform_plan(plan, fk), out)
		if d_plan > 0.001:
			bad.append("deform_plan %s %.5f" % [pose_name, d_plan])
		if track and d < INF:
			worst_body = maxf(worst_body, d)
			worst_plan = maxf(worst_plan, d_plan)
	return bad


func _body(race_id: String, e: Dictionary) -> void:
	var race: Dictionary = _pack(race_id)
	var got: Dictionary = RigLibrary.body_skin(race)
	_check(race_id + " body mesh", not got.is_empty())
	if got.is_empty():
		return
	var bad: PackedStringArray = _body_mismatches(race_id, got, e, true)
	_check(race_id + " body: vertices, c, side, W, tiers, bare and lift flags and 11 deformed poses match skin.py", bad.is_empty(), str(bad))
	var verts: PackedVector2Array = got["verts"]
	var side: PackedByteArray = got["side"]
	var w: PackedFloat32Array = got["w"]
	var tiers: Array = got["tiers"]
	var tier0: PackedInt32Array = tiers[0]
	var tier1: PackedInt32Array = tiers[1]
	var tier2: PackedInt32Array = tiers[2]
	_check(race_id + " body: mesh size", verts.size() >= 200 and tier0.size() > 0 and tier1.size() > 0 and tier2.size() > 0, str(verts.size()))
	_check(race_id + " body: cached per pack", is_same(RigLibrary.body_skin(race), got))
	# lift flags: the trunk tier is split into a torso-only part and an arm-weighted part
	# (both non-empty), a lifted triangle has a corner with arm weight and an unlifted one
	# none, the unlifted ones come first (the tier is sorted by summed c, so splitting it
	# keeps the draw order) and every arm-tier triangle is lifted
	var lifts: Array = got["lift"]
	var c_all: PackedFloat64Array = got["c"]
	var lift_bad: int = 0
	var n_lift: int = 0
	var seen_lift: bool = false
	var lf0: PackedByteArray = lifts[0]
	for k: int in lf0.size():
		var cm: float = maxf(c_all[tier0[k * 3]], maxf(c_all[tier0[k * 3 + 1]], c_all[tier0[k * 3 + 2]]))
		var on: bool = int(lf0[k]) == 1
		if on != (RigSkin._round_even(cm * RigSkin.C_SCALE) > 0) or (seen_lift and not on):
			lift_bad += 1
		if on:
			n_lift += 1
			seen_lift = true
	for t: int in [1, 2]:
		var lft: PackedByteArray = lifts[t]
		for k: int in lft.size():
			if int(lft[k]) != 1:
				lift_bad += 1
	@warning_ignore("integer_division")
	var n0: int = tier0.size() / 3
	_check(race_id + " body: lift flags split the trunk tier (rigid first, then the shoulder band)",
		lift_bad == 0 and n_lift > 0 and n_lift < n0, "%d bad, %d of %d lifted" % [lift_bad, n_lift, n0])
	# per pose, reported one by one
	var deforms: Dictionary = e["deform"]
	var behind_fx: Dictionary = e["behind"]
	var frames: Dictionary = race["frames"]
	var joints: PackedVector2Array = RigSkin.joints(frames)
	for pi: int in poses.size():
		var pose: Array = poses[pi]
		var pose_name: String = str(pose[0])
		var fk: Dictionary = _fk(race_id, pi)
		var d: float = _worst(RigSkin.deform(verts, side, w, fk, joints), _pts(deforms[pose_name]))
		_check("%s body deform %s" % [race_id, pose_name], d <= tol, "worst %.5f px" % d)
		var want_b: Array = behind_fx[pose_name]
		var got_b: Dictionary = RigSkin.arms_behind(frames, fk)
		_check("%s arms_behind %s" % [race_id, pose_name], bool(got_b["l"]) == (int(want_b[0]) == 1) and bool(got_b["r"]) == (int(want_b[1]) == 1),
			"%s vs %s" % [got_b, want_b])
	# the identity: the empty pose and fk(zero) give the bind vertices back
	var d_empty: float = _worst(RigSkin.deform(verts, side, w, {}, joints), verts)
	_check(race_id + " body: the empty pose is the bind mesh", d_empty <= 1e-3, "%.6f" % d_empty)
	var d_zero: float = _worst(RigSkin.deform(verts, side, w, RigPose.fk(frames, RigPose.zero_sample()), joints), verts)
	_check(race_id + " body: fk(zero) is the bind mesh", d_zero <= 2e-3, "%.6f" % d_zero)
	# the rest pose really moves the arm (so the comparison above is not vacuous)
	var moved: float = _worst(RigSkin.deform(verts, side, w, _fk(race_id, 1), joints), verts)
	_check(race_id + " body: the rest pose moves the mesh", moved > 20.0, "%.2f px" % moved)
	# the shoulder band at arms_across: with the joints it keeps its size; plain linear
	# blending (no joints) collapses its middle onto the joint and misses the fixture
	var ai: int = _pose_index("arms_across")
	if ai >= 0:
		var fk_a: Dictionary = _fk(race_id, ai)
		var kept: float = _band_size(verts, side, w, RigSkin.deform(verts, side, w, fk_a, joints), joints, fk_a)
		var lbs: PackedVector2Array = RigSkin.deform(verts, side, w, fk_a)
		var lost: float = _band_size(verts, side, w, lbs, joints, fk_a)
		_check(race_id + " body: arms_across keeps the shoulder band (posed / bind size of its middle)",
			kept >= BAND_MIN and lost < BAND_MIN, "%.3f with the chain, %.3f linear" % [kept, lost])
		_check(race_id + " body: plain linear blending misses skin.py at arms_across",
			_worst(lbs, _pts(deforms["arms_across"])) > 1.0)
	# weights: sum to 1, at most two non-zero
	var sum_off: float = 0.0
	var many: int = 0
	for i: int in verts.size():
		var sum: float = 0.0
		var nz: int = 0
		for k: int in 4:
			sum += w[i * 4 + k]
			if w[i * 4 + k] != 0.0:
				nz += 1
		sum_off = maxf(sum_off, absf(sum - 1.0))
		if nz > 2:
			many += 1
	_check(race_id + " body: weights sum to 1, at most two frames per vertex", sum_off <= 1e-6 and many == 0, "%.8f, %d" % [sum_off, many])


# ------------------------------------------------------------------------ 4. garments

func _garment_mismatches(g: Dictionary, got: Dictionary, track: bool) -> PackedStringArray:
	var bad: PackedStringArray = PackedStringArray()
	var race_id: String = str(g["race"])
	var verts: PackedVector2Array = got["verts"]
	var uvs: PackedVector2Array = got["uvs"]
	var c: PackedFloat64Array = got["c"]
	var side: PackedByteArray = got["side"]
	var w: PackedFloat32Array = got["w"]
	var tiers: Array = got["tiers"]
	if str(got["mode"]) != str(g["mode"]):
		bad.append("mode %s" % got["mode"])
	var d_verts: float = _worst(verts, _pts(g["verts"]))
	if d_verts > tol:
		bad.append("verts %.4f" % d_verts)
	var d_uv: float = _worst(uvs, _pts(g["uvs"]))
	if d_uv > tol:
		bad.append("uvs %.4f" % d_uv)
	var want_c: Array = g["c"]
	var d_c: float = _worst_f(c, want_c)
	if d_c > TOL_C_FIT:
		bad.append("c %.7f" % d_c)
	# side only matters where a vertex has arm weight
	var want_side: Array = g["side"]
	var side_off: int = 0 if side.size() == want_side.size() else 1
	for i: int in mini(side.size(), want_side.size()):
		if int(side[i]) != int(want_side[i]) and float(want_c[i]) > 0.0:
			side_off += 1
	if side_off > 0:
		bad.append("side x%d" % side_off)
	var want_tiers: Array = g["tiers"]
	var in_order: bool = true
	for t: int in 3:
		var tris: PackedInt32Array = tiers[t]
		var want: PackedInt32Array = _ints(want_tiers[t])
		if _tri_set(tris) != _tri_set(want):
			bad.append("tier %d triangles (%d vs %d indices)" % [t, tris.size(), want.size()])
		if str(g["mode"]) == "soft" and not _ascending(tris, c):
			bad.append("tier %d order" % t)
		if tris != want:
			in_order = false
	if track:
		garments_seen += 1
		if in_order:
			ordered_same += 1
	var deforms: Dictionary = g["deform"]
	var joints: PackedVector2Array = _joints(race_id)
	var plan: Dictionary = RigSkin.plan(verts, side, w, joints)
	for pi: int in poses.size():
		var pose: Array = poses[pi]
		var pose_name: String = str(pose[0])
		if not deforms.has(pose_name):
			continue
		var fk: Dictionary = _fk(race_id, pi)
		var out: PackedVector2Array = RigSkin.deform(verts, side, w, fk, joints)
		var d: float = _worst(out, _pts(deforms[pose_name]))
		if d > tol:
			bad.append("deform %s %.4f" % [pose_name, d])
		var d_plan: float = _worst(RigSkin.deform_plan(plan, fk), out)
		if d_plan > 0.001:
			bad.append("deform_plan %s %.5f" % [pose_name, d_plan])
		if track and d < INF:
			worst_garment = maxf(worst_garment, d)
			worst_plan = maxf(worst_plan, d_plan)
	return bad


func _garment(g: Dictionary) -> void:
	var item_id: String = str(g["item"])
	var race_id: String = str(g["race"])
	var tag: String = "%s on %s" % [item_id, race_id]
	var skel: Dictionary = RigLibrary.skeleton()
	var item: Dictionary = RigLibrary.item(item_id)
	var race: Dictionary = RigLibrary.race(race_id)
	_check(tag + " packs", not item.is_empty() and RigSkin.usable(race))
	if item.is_empty() or not RigSkin.usable(race):
		return
	_check(tag + " skin mode", RigSkin.skin_mode(item, skel) == str(g["mode"]), RigSkin.skin_mode(item, skel))
	_check(tag + " subdivision", RigSkin.garment_k(item, skel, race) == int(g["k"]), "%d vs %d" % [RigSkin.garment_k(item, skel, race), int(g["k"])])
	var got: Dictionary = RigSkin.garment(item, skel, race)
	var bad: PackedStringArray = _garment_mismatches(g, got, true)
	_check(tag + ": vertices, UVs, c, side, tiers and 3 deformed poses match skin.py", bad.is_empty(), str(bad))
	var verts: PackedVector2Array = got["verts"]
	var side: PackedByteArray = got["side"]
	var w: PackedFloat32Array = got["w"]
	var tiers: Array = got["tiers"]
	var t1: PackedInt32Array = tiers[1]
	var g_frames: Dictionary = race["frames"]
	var moved: float = _worst(RigSkin.deform(verts, side, w, _fk(race_id, 1), RigSkin.joints(g_frames)), verts)
	if str(g["mode"]) == "soft":
		_check(tag + ": a soft garment has sleeves in the arm tier and moves with the arm", t1.size() > 0 and moved > 20.0, "%d, %.2f px" % [t1.size(), moved])
	else:
		var on_torso: bool = true
		for i: int in verts.size():
			if w[i * 4] != 1.0:
				on_torso = false
		_check(tag + ": a rigid garment is wholly on the torso", on_torso and moved <= 1e-3, "%.4f px" % moved)


# ------------------------------------------------------------------------ 5. pieces

func _area(pos: PackedVector2Array, tris: PackedInt32Array) -> float:
	var a: float = 0.0
	for t: int in range(0, tris.size(), 3):
		a += absf((pos[tris[t + 1]] - pos[tris[t]]).cross(pos[tris[t + 2]] - pos[tris[t]])) * 0.5
	return a


func _pieces() -> void:
	var skel: Dictionary = RigLibrary.skeleton()
	# subdivide: k x k sub-cells per cell, rows first; cells past the art are dropped
	var mesh: Dictionary = {"x0": 2.0, "y0": 4.0, "step": 10.0, "cells": [[0, 0], [1, 0]]}
	var sub: Dictionary = RigSkin.subdivide(mesh, 2)
	var cells: Array = sub["cells"]
	_check("subdivide: step and count", float(sub["step"]) == 5.0 and cells.size() == 8, str(sub))
	_check("subdivide: rows first inside a cell", str(cells.slice(0, 4)) == str([[0, 0], [1, 0], [0, 1], [1, 1]]), str(cells))
	var cut: Dictionary = RigSkin.subdivide(mesh, 2, [17.0, 100.0])
	var cut_cells: Array = cut["cells"]
	_check("subdivide: a sub-cell starting past the art is dropped", cut_cells.size() == 6, str(cut_cells))
	var same: Dictionary = RigSkin.subdivide(mesh, 1)
	_check("subdivide: k = 1 keeps the cells", str(same["cells"]) == str(mesh["cells"]))
	# skin modes
	_check("skin_mode: a skinned torso garment is soft", RigSkin.skin_mode(RigLibrary.item("peasants_stained_shirt"), skel) == "soft")
	_check("skin_mode: breastplate is rigid", RigSkin.skin_mode(RigLibrary.item("breastplate"), skel) == "rigid")
	_check("skin_mode: item.json wins", RigSkin.skin_mode({"slot": "torso", "skin": "pieces"}, skel) == "pieces")
	_check("skin_mode: boots are rigid", RigSkin.skin_mode(RigLibrary.item("leather_boot"), skel) == "rigid")
	# chain weights at the landmarks
	var cw: PackedFloat32Array = RigSkin.chain_weights(PackedFloat64Array([0.0, 0.5, 1.0, 1.25, 2.0, 2.5, 3.0]))
	_check("chain_weights", cw == PackedFloat32Array([1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1, 0, 0, 0, 0.75, 0.25, 0, 0, 0, 1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 1]), str(cw))
	_check("bone_of", RigSkin.bone_of(0, 0) == "torso" and RigSkin.bone_of(1, 0) == "torso" and RigSkin.bone_of(0, 2) == "forearm_l" and RigSkin.bone_of(1, 3) == "hand_r")
	_check("round half to even", RigSkin._round_even(0.5) == 0 and RigSkin._round_even(1.5) == 2 and RigSkin._round_even(2.5) == 2 and RigSkin._round_even(2.4999) == 2 and RigSkin._round_even(2.5001) == 3)
	# clipping a sheet laid over the whole human: area is kept, every new vertex is on
	# one frame, and every triangle is in the tier its centroid lies in
	var race: Dictionary = RigLibrary.race("human")
	var size: Array = race["size"]
	var pos: PackedVector2Array = PackedVector2Array()
	var tris: PackedInt32Array = PackedInt32Array()
	var nx: int = int(float(size[0]) / 40.0) + 1
	var ny: int = int(float(size[1]) / 40.0) + 1
	for j: int in ny + 1:
		for i: int in nx + 1:
			pos.append(Vector2(i * 40.0 + 3.0, j * 40.0 + 1.0))
	for j: int in ny:
		for i: int in nx:
			var a: int = j * (nx + 1) + i
			tris.append_array(PackedInt32Array([a, a + 1, a + nx + 2, a, a + nx + 2, a + nx + 1]))
	var res: Dictionary = RigSkin.clip_tiers(race, pos, pos, tris)
	var rv: PackedVector2Array = res["verts"]
	var rc: PackedFloat64Array = res["c"]
	var rt: Array = res["tiers"]
	var rt1: PackedInt32Array = rt[1]
	var rt2: PackedInt32Array = rt[2]
	var total: float = 0.0
	for t: int in 3:
		var tier_tris: PackedInt32Array = rt[t]
		total += _area(rv, tier_tris)
	var want_area: float = _area(pos, tris)
	_check("clip: area is kept", absf(total - want_area) <= want_area * 1e-5, "%.2f vs %.2f" % [total, want_area])
	_check("clip: three tiers, new vertices", rt1.size() > 0 and rt2.size() > 0 and rv.size() > pos.size())
	var on_frame: bool = true
	for i: int in range(pos.size(), rv.size()):
		if rc[i] != 1.0 and rc[i] != 2.0:
			on_frame = false
	_check("clip: every new vertex is wholly on the upper arm or the forearm", on_frame)
	var frames: Dictionary = race["frames"]
	var lines: Array = RigSkin.lift_lines(frames, RigSkin.block(race))
	var wrong: int = 0
	for t: int in 3:
		var tt: PackedInt32Array = rt[t]
		for k: int in range(0, tt.size(), 3):
			var cen: Vector2 = (rv[tt[k]] + rv[tt[k + 1]] + rv[tt[k + 2]]) / 3.0
			var beyond_upper: bool = false
			var beyond_fore: bool = false
			for pair: Array in lines:
				var up: PackedFloat64Array = pair[0]
				var fo: PackedFloat64Array = pair[1]
				if (cen.x - up[0]) * up[2] + (cen.y - up[1]) * up[3] > up[4]:
					beyond_upper = true
					if (cen.x - fo[0]) * fo[2] + (cen.y - fo[1]) * fo[3] > fo[4]:
						beyond_fore = true
			var want_tier: int = 2 if beyond_fore else (1 if beyond_upper else 0)
			if want_tier != t:
				wrong += 1
	_check("clip: every triangle is in the tier its centroid lies in", wrong == 0, "%d wrong" % wrong)


# ------------------------------------------------------------------------ 6. mutation

## The comparisons must fail on broken data, or they prove nothing.
func _mutations(fx: Dictionary) -> void:
	var race_id: String = "human"
	var races: Dictionary = fx["races"]
	var e: Dictionary = races[race_id]
	var race: Dictionary = RigLibrary.race(race_id)
	var good: Dictionary = RigSkin.body(race)
	_check("mutation baseline: the untouched mesh passes", _body_mismatches(race_id, good, e, false).is_empty())

	# weights: upper arm and forearm swapped
	var m1: Dictionary = good.duplicate()
	var good_w: PackedFloat32Array = good["w"]
	var w: PackedFloat32Array = good_w.duplicate()
	for i: int in range(0, w.size(), 4):
		var t: float = w[i + 1]
		w[i + 1] = w[i + 2]
		w[i + 2] = t
	m1["w"] = w
	var b1: PackedStringArray = _body_mismatches(race_id, m1, e, false)
	_check("mutation: swapped weights are caught", _has(b1, "W ") and _has(b1, "deform rest"), str(b1))

	# weights: everything on the torso (no skinning at all)
	var m2: Dictionary = good.duplicate()
	var w2: PackedFloat32Array = PackedFloat32Array()
	w2.resize(w.size())
	w2.fill(0.0)
	for i: int in range(0, w2.size(), 4):
		w2[i] = 1.0
	m2["w"] = w2
	_check("mutation: an unskinned mesh is caught", _has(_body_mismatches(race_id, m2, e, false), "deform rest"))

	# the blend: every frame given the torso's transform
	var b3: PackedStringArray = _body_mismatches(race_id, good, e, false, true)
	_check("mutation: a one-frame blend is caught", _has(b3, "deform rest") and not _has(b3, "W "), str(b3))

	# arm side flipped
	var m4: Dictionary = good.duplicate()
	var good_side: PackedByteArray = good["side"]
	var side: PackedByteArray = good_side.duplicate()
	for i: int in side.size():
		side[i] = 1 - side[i]
	m4["side"] = side
	var b4: PackedStringArray = _body_mismatches(race_id, m4, e, false)
	_check("mutation: a flipped arm side is caught", _has(b4, "side") and _has(b4, "deform rest"), str(b4))

	# a tier drawn in reverse order
	var m5: Dictionary = good.duplicate()
	var good_tiers: Array = good["tiers"]
	var tiers: Array = good_tiers.duplicate()
	var t1: PackedInt32Array = tiers[1]
	var rev: PackedInt32Array = PackedInt32Array()
	for k: int in range(t1.size() - 3, -1, -3):
		rev.append_array(t1.slice(k, k + 3))
	tiers[1] = rev
	m5["tiers"] = tiers
	var b5: PackedStringArray = _body_mismatches(race_id, m5, e, false)
	_check("mutation: a reversed tier is caught", _has(b5, "tier 1 triangles"), str(b5))

	# bands: the stored field scaled by 0.9 (every band wider, the arm never fully an arm)
	var scaled: Dictionary = _mutated_race(race, func(c: float) -> float: return c * 0.9, 0.0)
	var b6: PackedStringArray = _body_mismatches(race_id, RigSkin.body(scaled), e, false)
	_check("mutation: a scaled weight field is caught", b6.size() > 0 and (_has(b6, "deform rest") or _has(b6, "verts")), str(b6))

	# bands: no ramp at all (c rounded to whole frames = the rigid cut-outs of wave 1)
	var hard: Dictionary = _mutated_race(race, func(c: float) -> float: return roundf(c), 0.0)
	var b7: PackedStringArray = _body_mismatches(race_id, RigSkin.body(hard), e, false)
	_check("mutation: hard bands are caught", b7.size() > 0 and (_has(b7, "deform rest") or _has(b7, "verts")), str(b7))

	# bands: slightly narrower (c pushed 3 % toward the nearest frame)
	var narrow: Dictionary = _mutated_race(race, func(c: float) -> float: return roundf(c) + (c - roundf(c)) * 0.97, 0.0)
	var b8: PackedStringArray = _body_mismatches(race_id, RigSkin.body(narrow), e, false)
	_check("mutation: 3 % narrower bands are caught", b8.size() > 0 and (_has(b8, "deform") or _has(b8, "verts")), str(b8))

	# lift lines moved 6 px down the arm
	var moved: Dictionary = _mutated_race(race, func(c: float) -> float: return c, 6.0)
	var b9: PackedStringArray = _body_mismatches(race_id, RigSkin.body(moved), e, false)
	_check("mutation: moved lift lines are caught", _has(b9, "verts") or _has(b9, "tier 0 triangles"), str(b9))

	# the same on a garment
	var garments: Array = fx["garments"]
	var g: Dictionary = garments[0]
	var skel: Dictionary = RigLibrary.skeleton()
	var item: Dictionary = RigLibrary.item(str(g["item"]))
	var g_race: Dictionary = RigLibrary.race(str(g["race"]))
	_check("mutation baseline: the untouched garment passes", _garment_mismatches(g, RigSkin.garment(item, skel, g_race), false).is_empty())
	var g_scaled: Dictionary = _mutated_race(g_race, func(c: float) -> float: return c * 0.9, 0.0)
	var gb: PackedStringArray = _garment_mismatches(g, RigSkin.garment(item, skel, g_scaled), false)
	_check("mutation: a garment on a scaled field is caught", gb.size() > 0 and (_has(gb, "deform rest") or _has(gb, "verts")), str(gb))
	var g_moved: Dictionary = _mutated_race(g_race, func(c: float) -> float: return c, 6.0)
	var gb2: PackedStringArray = _garment_mismatches(g, RigSkin.garment(item, skel, g_moved), false)
	_check("mutation: a garment split on moved lift lines is caught", _has(gb2, "verts") or _has(gb2, "tier 0 triangles"), str(gb2))
	var stiff: Dictionary = item.duplicate()
	stiff["skin"] = "rigid"
	var gb3: PackedStringArray = _garment_mismatches(g, RigSkin.garment(stiff, skel, g_race), false)
	_check("mutation: a soft garment built rigid is caught", _has(gb3, "mode"), str(gb3))
	# the library's own data is untouched by all of this
	_check("mutations left the cached pack alone", _body_mismatches(race_id, RigSkin.body(RigLibrary.race(race_id)), e, false).is_empty())


func _has(list: PackedStringArray, prefix: String) -> bool:
	for s: String in list:
		if s.begins_with(prefix):
			return true
	return false


## A copy of a race pack whose weight field is passed through `fn` and whose lift
## lines are moved `lift_add` px down the arm.
func _mutated_race(race: Dictionary, fn: Callable, lift_add: float) -> Dictionary:
	var out: Dictionary = race.duplicate()
	var blk: Dictionary = RigSkin.block(race).duplicate(true)
	var field: Dictionary = blk["field"]
	var grid: PackedFloat64Array = RigSkin.grid(RigSkin.block(race)).duplicate()
	for i: int in grid.size():
		var v: float = fn.call(grid[i])
		grid[i] = v
	field["_grid"] = grid
	var lift: Dictionary = blk["lift"]
	for s: String in lift.keys():
		var lt: Dictionary = lift[s]
		lt["upper"] = float(lt["upper"]) + lift_add
		lt["fore"] = float(lt["fore"]) + lift_add
	out[RigSkin.KEY] = blk
	return out
