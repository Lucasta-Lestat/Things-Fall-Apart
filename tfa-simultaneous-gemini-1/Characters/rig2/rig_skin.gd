class_name RigSkin
extends RefCounted
## Mesh skinning for the animated rig: the engine-side twin of tools/rigkit/skin.py
## (docs/design/rig2_skinning.md). Pure arithmetic, no nodes.
##
## The arms, the shoulder bands of the trunk and every soft garment are meshes whose
## vertices blend linearly between the posed frame transforms of RigPose.fk (torso,
## upperarm_s, forearm_s, hand_s); across the shoulder band through in-between frames
## that turn with the arm (shoulder_frames, SHOULDER_STEPS). A race pack carries the weight field in its
## race.json block "skinning" (the design page calls it "skin"; that key was taken by
## the skin colour ramp):
##
##   field  the chain coordinate c (0 trunk, 1 upper arm, 2 forearm, 3 hand) on a grid
##   mesh   the body's skin mesh (grid lines, cells, and the cells cut out of Body)
##   lift   two straight lines per arm where a mesh is split into three draw tiers
##
## body() and garment() return the same thing: bind vertices in PACK px, texture UVs,
## c, the arm side and four weights per vertex, and the triangles of each draw tier.
## deform() is linear blend skinning on them; RigCharacter hands the same arrays to
## Polygon2D + Skeleton2D, or deforms on the CPU with deform_plan().
##
## Keep this file and skin.py in step: tests/rig2_skin_test.tscn compares them on
## tests/fixtures/rig2_skin_fixture.json (python -m tools.rigkit.skin export-fixture).
## The body mesh is built in float64 with skin.py's operation order, so its triangle
## lists are identical; a garment's fitted positions come from RigFit (float32).

const KEY: String = "skinning"
const SIDES: Array[String] = ["l", "r"]
## Bone / weight order. A vertex of side s (0 = l, 1 = r) has four weights, over
## BONES[0] and BONES[1 + 3 * s .. 3 + 3 * s].
const BONES: Array[String] = ["torso", "upperarm_l", "forearm_l", "hand_l", "upperarm_r", "forearm_r", "hand_r"]
## The shoulder band turns through this many equal steps (skin.py SHOULDER_STEPS; deform).
const SHOULDER_STEPS: int = 4
## ... and shrinks toward its joint as linear blending would, never below this share
## (skin.py SHOULDER_RHO_MIN; shoulder_frames).
const SHOULDER_RHO_MIN: float = 0.5
## The in-between frames of the shoulder band (shoulder_frames), SHOULDER_STEPS - 1 per
## side: bone index 7 + 3 * s + (k - 1) is step k of side s. Not posed frames: they are
## made from torso, shoulder_<s> and upperarm_<s> (RigPose.fk) and the bind shoulder joint.
const SHOULDER_BONES: Array[String] = ["shoulder_q1_l", "shoulder_q2_l", "shoulder_q3_l",
	"shoulder_q1_r", "shoulder_q2_r", "shoulder_q3_r"]
const N_BONES: int = 13
const SKIN_MODES: Array[String] = ["soft", "rigid", "pieces"]
const C_SCALE: float = 10000.0
const GARMENT_CELL: float = 18.0
const GARMENT_K_MAX: int = 4
const CLIP_EPS: float = 1e-4
## (elbow - shoulder) . front, in upper-arm lengths, below which an arm is BEHIND the
## shoulder line (anim_sheet.ARM_BEHIND): its soft arm tiers then draw under the
## trunk's garments.
const ARM_BEHIND: float = -0.03


## A mesh being weighted and clipped, in float64 (Vector2 is float32).
class Soup:
	var x: PackedFloat64Array = PackedFloat64Array()
	var y: PackedFloat64Array = PackedFloat64Array()
	var u: PackedFloat64Array = PackedFloat64Array()
	var v: PackedFloat64Array = PackedFloat64Array()
	var c: PackedFloat64Array = PackedFloat64Array()


# ---------------------------------------------------------------- the field

## The pack's skinning block ({} when it has none).
static func block(race: Dictionary) -> Dictionary:
	var b: Variant = race.get(KEY)
	if b is Dictionary:
		var d: Dictionary = b
		return d
	return {}


## True when the pack can be skinned: it has the block and both arms' frames.
static func usable(race: Dictionary) -> bool:
	var blk: Dictionary = block(race)
	if not (blk.has("field") and blk.has("mesh") and blk.has("lift")):
		return false
	var frames: Dictionary = race.get("frames", {})
	for n: String in BONES:
		if not frames.has(n):
			return false
	return true


## The pack's low_hair cut-out ({"step", "runs"}, race.json "parts" form, pack px), or
## empty when it has none (skin.py, _low_hair): the cells of the `head` overlay that
## hold hair lying loose beside an arm, apart from the head. In animated mode they leave
## "Head" and "Hair" and are drawn as "HairLow" on the torso, at the body's z before the
## trunk skin: under every garment and under the arms.
static func low_hair(race: Dictionary) -> Dictionary:
	var blk: Dictionary = block(race)
	var v: Variant = blk.get("low_hair")
	if v is Dictionary:
		var d: Dictionary = v
		var runs: Variant = d.get("runs")
		if runs is Array and d.has("step"):
			var arr: Array = runs
			if not arr.is_empty():
				return d
	return {}


## The stored field as c values, row-major (ny rows of nx). Decoded once and kept in
## the block under "_grid" (a private key, like "_dirs").
static func grid(blk: Dictionary) -> PackedFloat64Array:
	var f: Dictionary = blk["field"]
	if f.has("_grid"):
		var cached: PackedFloat64Array = f["_grid"]
		return cached
	var raw: PackedByteArray = Marshalls.base64_to_raw(str(f["data"]))
	var n: int = int(f["nx"]) * int(f["ny"])
	var out: PackedFloat64Array = PackedFloat64Array()
	out.resize(n)
	if raw.size() < n * 2:
		push_warning("RigSkin: field data is %d bytes, expected %d" % [raw.size(), n * 2])
		out.fill(0.0)
	else:
		for i: int in n:
			out[i] = float(raw.decode_u16(i * 2)) / C_SCALE
	f["_grid"] = out
	return out


static func _sample(arr: PackedFloat64Array, x0: float, y0: float, step: float, nx: int, ny: int, x: float, y: float) -> float:
	var fx: float = clampf((x - x0) / step, 0.0, nx - 1.0)
	var fy: float = clampf((y - y0) / step, 0.0, ny - 1.0)
	var i: int = mini(int(floor(fx)), nx - 2)
	var j: int = mini(int(floor(fy)), ny - 2)
	var tx: float = fx - i
	var ty: float = fy - j
	var k: int = j * nx + i
	return (arr[k] * (1.0 - tx) + arr[k + 1] * tx) * (1.0 - ty) + (arr[k + nx] * (1.0 - tx) + arr[k + nx + 1] * tx) * ty


static func _sample_xy(blk: Dictionary, xs: PackedFloat64Array, ys: PackedFloat64Array) -> PackedFloat64Array:
	var f: Dictionary = blk["field"]
	var arr: PackedFloat64Array = grid(blk)
	var x0: float = float(f["x0"])
	var y0: float = float(f["y0"])
	var step: float = float(f["step"])
	var nx: int = int(f["nx"])
	var ny: int = int(f["ny"])
	var out: PackedFloat64Array = PackedFloat64Array()
	out.resize(xs.size())
	for i: int in xs.size():
		out[i] = _sample(arr, x0, y0, step, nx, ny, xs[i], ys[i])
	return out


## The chain coordinate at pack points: bilinear, clamped to the grid (design 4.4).
static func sample_c(blk: Dictionary, pts: PackedVector2Array) -> PackedFloat64Array:
	var xs: PackedFloat64Array = PackedFloat64Array()
	var ys: PackedFloat64Array = PackedFloat64Array()
	xs.resize(pts.size())
	ys.resize(pts.size())
	for i: int in pts.size():
		xs[i] = pts[i].x
		ys[i] = pts[i].y
	return _sample_xy(blk, xs, ys)


static func _side_xy(frames: Dictionary, xs: PackedFloat64Array, ys: PackedFloat64Array) -> PackedByteArray:
	var tor: Dictionary = frames["torso"]
	var o: Array = tor["o"]
	var ax: Array = tor["ax"]
	var ox: float = float(o[0])
	var oy: float = float(o[1])
	var axx: float = float(ax[0])
	var axy: float = float(ax[1])
	var out: PackedByteArray = PackedByteArray()
	out.resize(xs.size())
	for i: int in xs.size():
		out[i] = 1 if (xs[i] - ox) * axx + (ys[i] - oy) * axy >= 0.0 else 0
	return out


## Which arm chain each point blends toward: 0 = l, 1 = r (design 4.1).
static func side_of(frames: Dictionary, pts: PackedVector2Array) -> PackedByteArray:
	var xs: PackedFloat64Array = PackedFloat64Array()
	var ys: PackedFloat64Array = PackedFloat64Array()
	xs.resize(pts.size())
	ys.resize(pts.size())
	for i: int in pts.size():
		xs[i] = pts[i].x
		ys[i] = pts[i].y
	return _side_xy(frames, xs, ys)


## Four weights per value of c, over (torso, upperarm_s, forearm_s, hand_s): 4 * N floats.
static func chain_weights(c: PackedFloat64Array) -> PackedFloat32Array:
	var out: PackedFloat32Array = PackedFloat32Array()
	out.resize(c.size() * 4)
	for i: int in c.size():
		var g_sh: float = clampf(c[i], 0.0, 1.0)
		var g_el: float = clampf(c[i] - 1.0, 0.0, 1.0)
		var g_wr: float = clampf(c[i] - 2.0, 0.0, 1.0)
		out[i * 4] = 1.0 - g_sh
		out[i * 4 + 1] = g_sh * (1.0 - g_el)
		out[i * 4 + 2] = g_sh * g_el * (1.0 - g_wr)
		out[i * 4 + 3] = g_sh * g_el * g_wr
	return out


## {"side": PackedByteArray, "w": PackedFloat32Array (4 per point)} for pack points
## with chain coordinate `c` (skin.weights).
static func weights(frames: Dictionary, pts: PackedVector2Array, c: PackedFloat64Array) -> Dictionary:
	return {"side": side_of(frames, pts), "w": chain_weights(c)}


## The frame name weight slot `k` (0..3) of a vertex on side `s` (0 / 1) blends to.
static func bone_of(s: int, k: int) -> String:
	return BONES[0] if k == 0 else BONES[s * 3 + k]


## BONES then SHOULDER_BONES: the names of the N_BONES bone indices of plan() / deform().
static func all_bones() -> Array[String]:
	var out: Array[String] = BONES.duplicate()
	out.append_array(SHOULDER_BONES)
	return out


## The bind shoulder joints [l, r] (pack px; a side without an upper arm: (0, 0)), the
## points deform() turns the shoulder band about. Subtract a node's origin for its space.
static func joints(frames: Dictionary) -> PackedVector2Array:
	var out: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])
	for i: int in 2:
		var n: String = "upperarm_" + SIDES[i]
		if frames.has(n):
			var f: Dictionary = frames[n]
			var o: Array = f["o"]
			out[i] = Vector2(float(o[0]), float(o[1]))
	return out


## The SHOULDER_STEPS - 1 in-between frames of one side's shoulder band (skin.py
## shoulder_frames): step k (f = k / SHOULDER_STEPS) is turned f of the way from the
## torso `t` to the upper arm `up` about `joint`, its stretch (the torso's scale, the
## arm's foreshortening) mixed linearly and scaled by rho = |(1 - f) + f e^(i phi)|, the
## shrink linear blending gives there, floored at SHOULDER_RHO_MIN: up to ~120 degrees
## (rest, the one-handed clips) the band moves as with linear blending (within ~1 game
## px); past that it no longer collapses onto the joint. The turn is read off `sh`, RigPose.fk's
## shoulder_<s> frame (the torso turned by half the arm's turn), so an arm turned past
## 180 degrees turns its band the way the arm went.
static func shoulder_frames(t: Transform2D, sh: Transform2D, up: Transform2D, joint: Vector2) -> Array[Transform2D]:
	var th_t: float = atan2(t.x.y, t.x.x)
	var half: float = fposmod(atan2(sh.x.y, sh.x.x) - th_t + PI, TAU) - PI
	var th_u: float = th_t + 2.0 * half
	var st: Transform2D = Transform2D(-th_t, Vector2.ZERO) * Transform2D(t.x, t.y, Vector2.ZERO)
	var su: Transform2D = Transform2D(-th_u, Vector2.ZERO) * Transform2D(up.x, up.y, Vector2.ZERO)
	var p: Vector2 = t * joint
	var phi: float = 2.0 * half
	var out: Array[Transform2D] = []
	for k: int in range(1, SHOULDER_STEPS):
		var f: float = float(k) / float(SHOULDER_STEPS)
		var rho: float = maxf(Vector2((1.0 - f) + f * cos(phi), f * sin(phi)).length(), SHOULDER_RHO_MIN)
		var mix: Transform2D = Transform2D((st.x * (1.0 - f) + su.x * f) * rho, (st.y * (1.0 - f) + su.y * f) * rho, Vector2.ZERO)
		var l: Transform2D = Transform2D(th_t + f * 2.0 * half, Vector2.ZERO) * mix
		l.origin = p - l.basis_xform(joint)
		out.append(l)
	return out


## Every bone's transform for a pose: [N_BONES], BONES from `xforms` (a frame it lacks:
## the identity) and SHOULDER_BONES from shoulder_frames; a pose without a side's
## shoulder_<s> frame puts its in-betweens on the straight blend of torso and upper arm
## (plain linear skinning, as skin.py does then). With no `joints` they are left null
## (deform blends linearly; plan() without joints never uses them).
static func bone_xforms(xforms: Dictionary, joints: PackedVector2Array) -> Array:
	var out: Array = []
	out.resize(N_BONES)
	for k: int in BONES.size():
		out[k] = xforms.get(BONES[k], Transform2D.IDENTITY)
	if joints.size() < 2:
		return out
	for i: int in 2:
		var sn: String = SIDES[i]
		var t: Transform2D = out[0]
		var up: Transform2D = out[3 * i + 1]
		if xforms.has("shoulder_" + sn):
			var q: Array[Transform2D] = shoulder_frames(t, xforms["shoulder_" + sn], up, joints[i])
			for k: int in q.size():
				out[BONES.size() + 3 * i + k] = q[k]
		else:
			# no turn to read: the in-betweens lie on the straight blend (plain linear skinning)
			for k: int in range(1, SHOULDER_STEPS):
				var f: float = float(k) / float(SHOULDER_STEPS)
				out[BONES.size() + 3 * i + k - 1] = Transform2D(t.x.lerp(up.x, f), t.y.lerp(up.y, f), t.origin.lerp(up.origin, f))
	return out


## Skinning: v' = sum_i W_i * M_i(v) over the four frames of the vertex's side (linear
## blend), except across the SHOULDER band: with `joints` (joints(), in the space of
## `verts`) a vertex between the torso and the upper arm blends between the two frames
## of the chain [torso, shoulder_frames, upper arm] its upper-arm weight falls between
## (skin.py deform). `xforms` = {frame: Transform2D} in the space of `verts` (RigPose.fk
## for pack px); a frame it lacks is the identity. The plain reference; see deform_plan().
static func deform(verts: PackedVector2Array, side: PackedByteArray, w: PackedFloat32Array, xforms: Dictionary,
		joints: PackedVector2Array = PackedVector2Array()) -> PackedVector2Array:
	var bx: Array = bone_xforms(xforms, joints)
	var out: PackedVector2Array = PackedVector2Array()
	out.resize(verts.size())
	for i: int in verts.size():
		var s: int = int(side[i])
		var s3: int = s * 3
		var w0: float = w[i * 4]
		var w1: float = w[i * 4 + 1]
		var acc: Vector2 = Vector2.ZERO
		var k0: int = 0
		if w0 > 0.0 and w1 > 0.0 and bx[BONES.size() + 3 * s] != null:
			var u: float = w1 * SHOULDER_STEPS
			var seg: int = clampi(int(floor(u)), 0, SHOULDER_STEPS - 1)
			var fr: float = u - seg
			var xa: Transform2D = bx[_chain(s, seg)]
			var xb: Transform2D = bx[_chain(s, seg + 1)]
			acc = (xa * verts[i]) * (1.0 - fr) + (xb * verts[i]) * fr
			k0 = 2
		for k: int in range(k0, 4):
			var wk: float = w[i * 4 + k]
			if wk != 0.0:
				var x: Transform2D = bx[0 if k == 0 else s3 + k]
				acc += (x * verts[i]) * wk
		out[i] = acc
	return out


## Bone index of step `j` (0 = torso .. SHOULDER_STEPS = upper arm) of side `s`'s
## shoulder chain.
static func _chain(s: int, j: int) -> int:
	if j <= 0:
		return 0
	if j >= SHOULDER_STEPS:
		return s * 3 + 1
	return BONES.size() + 3 * s + j - 1


## deform() prepared for repeated use on one mesh. A vertex has at most two non-zero
## weights (c is one number), so the plan stores, per pair of bones, the vertices that
## blend between them; vertices wholly on the mesh's commonest bone cost nothing. With
## `joints` a shoulder-band vertex is put on the pair of its shoulder chain (deform);
## the plan keeps the joints for deform_plan. Per vertex: "fa", "fb" (bone indices into
## all_bones()) and "wv" (the weight of fb; fa has 1 - wv), what a Skeleton2D is given.
static func plan(verts: PackedVector2Array, side: PackedByteArray, w: PackedFloat32Array,
		joints: PackedVector2Array = PackedVector2Array()) -> Dictionary:
	var n: int = verts.size()
	var chained: bool = joints.size() >= 2
	var fa: PackedInt32Array = PackedInt32Array()
	var fb: PackedInt32Array = PackedInt32Array()
	var wb: PackedFloat32Array = PackedFloat32Array()
	fa.resize(n)
	fb.resize(n)
	wb.resize(n)
	var count: PackedInt32Array = PackedInt32Array()
	count.resize(N_BONES)
	count.fill(0)
	for i: int in n:
		var s3: int = int(side[i]) * 3
		var a: int = -1
		var b: int = -1
		for k: int in 4:
			if w[i * 4 + k] != 0.0:
				var bone: int = 0 if k == 0 else s3 + k
				if a < 0:
					a = bone
				else:
					b = bone
					wb[i] = w[i * 4 + k]
		if a < 0:
			a = 0
		if b < 0:
			b = a
			wb[i] = 0.0
			count[a] += 1
		elif chained and a == 0 and b == s3 + 1:
			var u: float = wb[i] * SHOULDER_STEPS
			var seg: int = clampi(int(floor(u)), 0, SHOULDER_STEPS - 1)
			a = _chain(int(side[i]), seg)
			b = _chain(int(side[i]), seg + 1)
			wb[i] = u - seg
		fa[i] = a
		fb[i] = b
	var base: int = 0
	for k: int in N_BONES:
		if count[k] > count[base]:
			base = k
	var groups: Dictionary = {}          # a * 16 + b -> index in the lists below
	var g_a: PackedInt32Array = PackedInt32Array()
	var g_b: PackedInt32Array = PackedInt32Array()
	var g_idx: Array[PackedInt32Array] = []
	var g_w: Array[PackedFloat32Array] = []
	var used: PackedByteArray = PackedByteArray()
	used.resize(N_BONES)
	used.fill(0)
	used[base] = 1
	for i: int in n:
		used[fa[i]] = 1
		used[fb[i]] = 1
		if fa[i] == base and fb[i] == base:
			continue
		var key: int = fa[i] * 16 + fb[i]
		if not groups.has(key):
			groups[key] = g_a.size()
			g_a.append(fa[i])
			g_b.append(fb[i])
			g_idx.append(PackedInt32Array())
			g_w.append(PackedFloat32Array())
		var g: int = groups[key]
		g_idx[g].append(i)
		g_w[g].append(wb[i])
	return {"verts": verts, "side": side, "w": w, "joints": joints if chained else PackedVector2Array(),
		"base": base, "used": used, "a": g_a, "b": g_b, "idx": g_idx, "wb": g_w, "fa": fa, "fb": fb, "wv": wb}


## {bone index: per-vertex weights} of a plan, for every bone it uses (Polygon2D.add_bone).
static func bone_weights(p: Dictionary) -> Dictionary:
	var fa: PackedInt32Array = p["fa"]
	var fb: PackedInt32Array = p["fb"]
	var wv: PackedFloat32Array = p["wv"]
	var used: PackedByteArray = p["used"]
	var n: int = fa.size()
	var out: Dictionary = {}
	for b: int in N_BONES:
		if used[b] == 0:
			continue
		var bw: PackedFloat32Array = PackedFloat32Array()
		bw.resize(n)
		bw.fill(0.0)
		for i: int in n:
			if fa[i] == fb[i]:
				if fa[i] == b:
					bw[i] = 1.0
			elif fa[i] == b:
				bw[i] = 1.0 - wv[i]
			elif fb[i] == b:
				bw[i] = wv[i]
		out[b] = bw
	return out


## deform() through a plan; the same result within float noise.
static func deform_plan(p: Dictionary, xforms: Dictionary) -> PackedVector2Array:
	var verts: PackedVector2Array = p["verts"]
	var used: PackedByteArray = p["used"]
	var joints: PackedVector2Array = p["joints"]
	var per: Array[PackedVector2Array] = []
	var bx: Array = []
	var sh_used: bool = false
	for k: int in range(BONES.size(), N_BONES):
		sh_used = sh_used or used[k] == 1
	if sh_used:
		bx = bone_xforms(xforms, joints)
	for k: int in N_BONES:
		if used[k] == 0:
			per.append(PackedVector2Array())
			continue
		var x: Transform2D = Transform2D.IDENTITY
		if k < BONES.size():
			x = xforms.get(BONES[k], Transform2D.IDENTITY)
		elif bx[k] != null:
			x = bx[k]
		per.append(x * verts)
	var base: int = p["base"]
	var out: PackedVector2Array = per[base].duplicate()
	var g_a: PackedInt32Array = p["a"]
	var g_b: PackedInt32Array = p["b"]
	var g_idx: Array[PackedInt32Array] = p["idx"]
	var g_w: Array[PackedFloat32Array] = p["wb"]
	for g: int in g_a.size():
		var pa: PackedVector2Array = per[g_a[g]]
		var idx: PackedInt32Array = g_idx[g]
		if g_a[g] == g_b[g]:
			for i: int in idx:
				out[i] = pa[i]
			continue
		var pb: PackedVector2Array = per[g_b[g]]
		var wb: PackedFloat32Array = g_w[g]
		for j: int in idx.size():
			var i: int = idx[j]
			out[i] = pa[i].lerp(pb[i], wb[j])
	return out


## {"l": bool, "r": bool}: true while that arm's posed elbow is behind the shoulder
## line (a thrust's wind-up). Seen from above such an arm is UNDER the shoulder, so its
## soft arm tiers draw straight after the trunk skin, below every torso garment
## (anim_sheet.PosedRig.arms_behind). `xforms` = RigPose.fk output, pack space.
static func arms_behind(frames: Dictionary, xforms: Dictionary) -> Dictionary:
	var out: Dictionary = {"l": false, "r": false}
	if not frames.has("torso"):
		return out
	var tor: Dictionary = frames["torso"]
	var tax: Array = tor["ax"]
	var x_t: Transform2D = xforms.get("torso", Transform2D.IDENTITY)
	var front: Vector2 = x_t.basis_xform(Vector2(-float(tax[1]), float(tax[0])))
	for s: String in SIDES:
		if not (frames.has("upperarm_" + s) and frames.has("forearm_" + s)):
			continue
		var fu: Dictionary = frames["upperarm_" + s]
		var ff: Dictionary = frames["forearm_" + s]
		var x_u: Transform2D = xforms.get("upperarm_" + s, Transform2D.IDENTITY)
		var x_f: Transform2D = xforms.get("forearm_" + s, Transform2D.IDENTITY)
		var pu: Vector2 = x_u * RigFit._v(fu["o"])
		var pf: Vector2 = x_f * RigFit._v(ff["o"])
		out[s] = (pf - pu).dot(front) / float(fu["lx"]) < ARM_BEHIND
	return out


# ---------------------------------------------------------------- lift lines and tiers

## Per side (l, r): [upper line, fore line]; a line is [ox, oy, ax, ay, t] and "beyond"
## it means (p - o) . a > t (skin.lift_lines).
static func lift_lines(frames: Dictionary, blk: Dictionary) -> Array:
	var out: Array = []
	var lift: Dictionary = blk["lift"]
	for s: String in SIDES:
		var lt: Dictionary = lift[s]
		var pair: Array = []
		for part: Array in [["upperarm_", "upper"], ["forearm_", "fore"]]:
			var f: Dictionary = frames[str(part[0]) + s]
			var o: Array = f["o"]
			var ax: Array = f["ax"]
			pair.append(PackedFloat64Array([float(o[0]), float(o[1]), float(ax[0]), float(ax[1]), float(lt[str(part[1])])]))
		out.append(pair)
	return out


## Split triangles along one line (design 5.3, skin._clip). Returns [before, beyond];
## new vertices are appended to `m` with c = `c_on_line`.
static func _clip(m: Soup, tris: PackedInt32Array, line: PackedFloat64Array, c_on_line: float) -> Array[PackedInt32Array]:
	var ox: float = line[0]
	var oy: float = line[1]
	var ax: float = line[2]
	var ay: float = line[3]
	var t: float = line[4]
	var n: int = m.x.size()
	var d: PackedFloat64Array = PackedFloat64Array()
	var pos: PackedByteArray = PackedByteArray()
	d.resize(n)
	pos.resize(n)
	for i: int in n:
		var di: float = (m.x[i] - ox) * ax + (m.y[i] - oy) * ay - t
		d[i] = di
		pos[i] = 1 if (di > 0.0 or absf(di) < CLIP_EPS) else 0
	var made: Dictionary = {}
	var before: PackedInt32Array = PackedInt32Array()
	var beyond: PackedInt32Array = PackedInt32Array()
	for ti: int in range(0, tris.size(), 3):
		var cnt: int = int(pos[tris[ti]]) + int(pos[tris[ti + 1]]) + int(pos[tris[ti + 2]])
		if cnt == 3:
			beyond.append(tris[ti])
			beyond.append(tris[ti + 1])
			beyond.append(tris[ti + 2])
			continue
		if cnt == 0:
			before.append(tris[ti])
			before.append(tris[ti + 1])
			before.append(tris[ti + 2])
			continue
		var want: int = 1 if cnt == 1 else 0           # the lone corner is the positive one
		var lone: int = 0
		for k: int in 3:
			if int(pos[tris[ti + k]]) == want:
				lone = k
				break
		var a: int = tris[ti + lone]
		var b: int = tris[ti + (lone + 1) % 3]
		var e: int = tris[ti + (lone + 2) % 3]
		var cut_ids: PackedInt32Array = PackedInt32Array([0, 0])
		var ends: PackedInt32Array = PackedInt32Array([a, b, e, a])
		for q: int in 2:
			var p0: int = ends[q * 2]
			var p1: int = ends[q * 2 + 1]
			var key: int = (p0 << 32) | p1 if p0 < p1 else (p1 << 32) | p0
			if not made.has(key):
				var k2: float = d[p0] / (d[p0] - d[p1])
				m.x.append(m.x[p0] + (m.x[p1] - m.x[p0]) * k2)
				m.y.append(m.y[p0] + (m.y[p1] - m.y[p0]) * k2)
				m.u.append(m.u[p0] + (m.u[p1] - m.u[p0]) * k2)
				m.v.append(m.v[p0] + (m.v[p1] - m.v[p0]) * k2)
				m.c.append(c_on_line)
				d.append(0.0)
				pos.append(1)
				made[key] = m.x.size() - 1
			var id: int = made[key]
			cut_ids[q] = id
		var ab: int = cut_ids[0]
		var ea: int = cut_ids[1]
		var lone_side: PackedInt32Array = PackedInt32Array([a, ab, ea])
		var rest: PackedInt32Array = PackedInt32Array([ab, b, e, ab, e, ea])
		if want == 1:
			beyond.append_array(lone_side)
			before.append_array(rest)
		else:
			before.append_array(lone_side)
			beyond.append_array(rest)
	return [before, beyond]


## Python's round(): half to even.
static func _round_even(v: float) -> int:
	var f: float = floor(v)
	var diff: float = v - f
	var i: int = int(f)
	if diff > 0.5:
		return i + 1
	if diff < 0.5:
		return i
	return i if i % 2 == 0 else i + 1


## Triangles ordered by ascending summed c of their corners, stable.
static func _sort_tier(tris: PackedInt32Array, cq: PackedInt32Array) -> PackedInt32Array:
	@warning_ignore("integer_division")
	var n: int = tris.size() / 3
	var keys: PackedInt64Array = PackedInt64Array()
	keys.resize(n)
	for i: int in n:
		keys[i] = (cq[tris[i * 3]] + cq[tris[i * 3 + 1]] + cq[tris[i * 3 + 2]]) * 16777216 + i
	keys.sort()
	var out: PackedInt32Array = PackedInt32Array()
	out.resize(n * 3)
	for i: int in n:
		var src: int = int(keys[i] % 16777216) * 3
		out[i * 3] = tris[src]
		out[i * 3 + 1] = tris[src + 1]
		out[i * 3 + 2] = tris[src + 2]
	return out


## Split a mesh into the three draw tiers along the lift lines of both sides
## (skin.clip_tiers). New vertices on an upper line get c = 1, on a fore line c = 2
## (one frame, so the line stays straight). Each tier is ordered by ascending summed c.
static func _clip_tiers(m: Soup, tris: PackedInt32Array, lines: Array) -> Array[PackedInt32Array]:
	var t0: PackedInt32Array = tris
	var t1: PackedInt32Array = PackedInt32Array()
	var t2: PackedInt32Array = PackedInt32Array()
	for pair: Array in lines:
		var upper: PackedFloat64Array = pair[0]
		var fore: PackedFloat64Array = pair[1]
		var cut: Array[PackedInt32Array] = _clip(m, t0, upper, 1.0)
		t0 = cut[0]
		var cut2: Array[PackedInt32Array] = _clip(m, cut[1], fore, 2.0)
		t1.append_array(cut2[0])
		t2.append_array(cut2[1])
	var cq: PackedInt32Array = PackedInt32Array()
	cq.resize(m.c.size())
	for i: int in m.c.size():
		cq[i] = _round_even(m.c[i] * C_SCALE)
	return [_sort_tier(t0, cq), _sort_tier(t1, cq), _sort_tier(t2, cq)]


static func _soup(pos: PackedVector2Array, uvs: PackedVector2Array) -> Soup:
	var m: Soup = Soup.new()
	var n: int = pos.size()
	m.x.resize(n)
	m.y.resize(n)
	m.u.resize(n)
	m.v.resize(n)
	for i: int in n:
		m.x[i] = pos[i].x
		m.y[i] = pos[i].y
		m.u[i] = uvs[i].x
		m.v[i] = uvs[i].y
	return m


static func _pack(xs: PackedFloat64Array, ys: PackedFloat64Array) -> PackedVector2Array:
	var out: PackedVector2Array = PackedVector2Array()
	out.resize(xs.size())
	for i: int in xs.size():
		out[i] = Vector2(xs[i], ys[i])
	return out


static func _result(m: Soup, frames: Dictionary, tiers: Array[PackedInt32Array]) -> Dictionary:
	return {"verts": _pack(m.x, m.y), "uvs": _pack(m.u, m.v), "c": m.c, "side": _side_xy(frames, m.x, m.y),
		"w": chain_weights(m.c), "tiers": tiers}


## A mesh (pack px positions, texture UVs, triangle indices) weighted by the pack's
## field and split into tiers: what a soft garment is, exposed for tests.
static func clip_tiers(race: Dictionary, pos: PackedVector2Array, uvs: PackedVector2Array, tris: PackedInt32Array) -> Dictionary:
	var blk: Dictionary = block(race)
	var frames: Dictionary = race["frames"]
	var m: Soup = _soup(pos, uvs)
	m.c = _sample_xy(blk, m.x, m.y)
	var tiers: Array[PackedInt32Array] = _clip_tiers(m, tris, lift_lines(frames, blk))
	return _result(m, frames, tiers)


# ---------------------------------------------------------------- the body mesh

## The M0 cells as rectangles in pack px, one per row run: what is cut out of Body and
## Bare in animated mode (skin.core_rects).
static func core_rects(blk: Dictionary) -> Array[Rect2]:
	var mesh: Dictionary = blk["mesh"]
	var xs: Array = mesh["xs"]
	var ys: Array = mesh["ys"]
	var out: Array[Rect2] = []
	var runs: Array = mesh["core"]
	for run: Array in runs:
		var j: int = int(run[0])
		var x0: float = float(xs[int(run[1])])
		var y0: float = float(ys[j])
		out.append(Rect2(x0, y0, float(xs[int(run[2])]) - x0, float(ys[j + 1]) - y0))
	return out


## The body's skin mesh, weighted and split (skin.body_tiers): {"verts", "uvs" (pack
## px, = verts), "c", "side", "w", "tiers": 3 x PackedInt32Array (triangle indices),
## "bare": 3 x PackedByteArray, "lift": 3 x PackedByteArray}. bare = per triangle of a
## tier, 1 when it lies in the head's box and is drawn from the `bare` overlay (subtract
## the overlay's offset from its UVs). lift = per triangle of a tier, 1 when a corner
## carries arm weight: its c * C_SCALE rounds above 0, the quantised c the tiers are
## sorted by, so a tier's unlifted triangles come first (always 1 on tiers 1 and 2).
## RigCharacter draws the trunk tier's lifted triangles (the shoulder band) as
## "SkinShoulder" at body_layers.trunk_over_feet, over feet items. {} when the pack cannot be
## skinned. Not cached here: RigLibrary.body_skin.
static func body(race: Dictionary) -> Dictionary:
	if not usable(race):
		return {}
	var blk: Dictionary = block(race)
	var frames: Dictionary = race["frames"]
	var mesh: Dictionary = blk["mesh"]
	var xs: Array = mesh["xs"]
	var ys: Array = mesh["ys"]
	var cells: Array = mesh["cells"]
	var index: Dictionary = {}
	var m: Soup = Soup.new()
	var tris: PackedInt32Array = PackedInt32Array()
	var ids: PackedInt32Array = PackedInt32Array([0, 0, 0, 0])
	for cell: Array in cells:
		var ci: int = int(cell[0])
		var cj: int = int(cell[1])
		for q: int in 4:
			var vi: int = ci + (1 if q == 1 or q == 2 else 0)
			var vj: int = cj + (1 if q >= 2 else 0)
			var key: int = vi * 65536 + vj
			if not index.has(key):
				index[key] = m.x.size()
				m.x.append(float(xs[vi]))
				m.y.append(float(ys[vj]))
			var id: int = index[key]
			ids[q] = id
		tris.append_array(PackedInt32Array([ids[0], ids[1], ids[2], ids[0], ids[2], ids[3]]))
	m.u = m.x.duplicate()
	m.v = m.y.duplicate()
	m.c = _sample_xy(blk, m.x, m.y)
	var tiers: Array[PackedInt32Array] = _clip_tiers(m, tris, lift_lines(frames, blk))
	var overlays: Dictionary = race.get("overlays", {})
	var box: Rect2 = RigFit.head_box(race) if overlays.has("bare") else Rect2()
	var flags: Array[PackedByteArray] = []
	var lifts: Array[PackedByteArray] = []
	for ts: PackedInt32Array in tiers:
		var lf: PackedByteArray = PackedByteArray()
		@warning_ignore("integer_division")
		lf.resize(ts.size() / 3)
		for i: int in lf.size():
			var on: bool = false
			for k: int in 3:
				if _round_even(m.c[ts[i * 3 + k]] * C_SCALE) > 0:
					on = true
			lf[i] = 1 if on else 0
		lifts.append(lf)
		var fl: PackedByteArray = PackedByteArray()
		@warning_ignore("integer_division")
		fl.resize(ts.size() / 3)
		fl.fill(0)
		if box.has_area():
			for i: int in fl.size():
				var cx: float = (m.x[ts[i * 3]] + m.x[ts[i * 3 + 1]] + m.x[ts[i * 3 + 2]]) / 3.0
				var cy: float = (m.y[ts[i * 3]] + m.y[ts[i * 3 + 1]] + m.y[ts[i * 3 + 2]]) / 3.0
				if cx > box.position.x and cx < box.end.x and cy > box.position.y and cy < box.end.y:
					fl[i] = 1
		flags.append(fl)
	var out: Dictionary = _result(m, frames, tiers)
	out["bare"] = flags
	out["lift"] = lifts
	return out


# ---------------------------------------------------------------- garments

## "soft", "rigid" or "pieces" (design 6.1): item.json "skin", else the slot's default
## (a skinned torso item is soft, everything else rigid).
static func skin_mode(item: Dictionary, skel: Dictionary) -> String:
	if item.has("skin"):
		var v: String = str(item["skin"])
		if SKIN_MODES.has(v):
			return v
		push_warning("RigSkin: %s: skin must be one of %s, is '%s'" % [item.get("id", "?"), ", ".join(SKIN_MODES), v])
	return "soft" if str(item.get("slot", "")) == "torso" and RigFit.is_skinned(item, skel) else "rigid"


## A stored cell mesh with every cell split k x k (rows first inside a cell). Sub-cells
## whose top-left corner lies outside the art (`size` = [w, h], or null) are dropped.
static func subdivide(mesh: Dictionary, k: int, size: Variant = null) -> Dictionary:
	var x0: float = float(mesh["x0"])
	var y0: float = float(mesh["y0"])
	var step: float = float(mesh["step"]) / k
	var limit: bool = size is Array
	var w: float = 0.0
	var h: float = 0.0
	if limit:
		var sz: Array = size
		w = float(sz[0])
		h = float(sz[1])
	var out: Array = []
	var cells: Array = mesh["cells"]
	for cell: Array in cells:
		var i: int = int(cell[0])
		var j: int = int(cell[1])
		for b: int in k:
			for a: int in k:
				var ci: int = i * k + a
				var cj: int = j * k + b
				if limit and (x0 + ci * step >= w or y0 + cj * step >= h):
					continue
				out.append([ci, cj])
	return {"x0": x0, "y0": y0, "step": step, "cells": out}


## How finely a soft garment's mesh is subdivided on this race (design 6.2).
static func garment_k(item: Dictionary, skel: Dictionary, race: Dictionary) -> int:
	var root: String = RigFit.root_frame_name(item, skel)
	var iframes: Dictionary = item["frames"]
	var fi: Dictionary = iframes[root]
	var t: Dictionary = RigFit.target_frame(item, skel, race, root, "")
	var fr: Dictionary = t["frame"]
	var along: float = float(fr["lx"]) * float(t["ease_x"]) / float(fi["lx"])
	var mesh: Dictionary = item["mesh"]
	return clampi(int(ceil(float(mesh["step"]) * along / GARMENT_CELL)), 1, GARMENT_K_MAX)


## A torso garment for animated mode (skin.garment): {"mode", "verts" (fitted, pack
## px), "uvs" (item px), "c", "side", "w", "tiers"}. "soft": weights from the body's
## field at the fitted positions. "rigid" (and "pieces", which RigCharacter does not
## build from this): every vertex on the torso; the tiers still split it along the
## upper lift lines, so the overhang past them can be drawn over the arm.
static func garment(item: Dictionary, skel: Dictionary, race: Dictionary) -> Dictionary:
	var blk: Dictionary = block(race)
	var frames: Dictionary = race["frames"]
	var mode: String = skin_mode(item, skel)
	var cells: Dictionary = item["mesh"]
	if mode == "soft":
		cells = subdivide(cells, garment_k(item, skel, race), item.get("size"))
	var mesh: Dictionary = RigFit.mesh_from_cells(cells)
	var src: PackedVector2Array = mesh["verts"]
	var tris: PackedInt32Array = mesh["tris"]
	var dst: PackedVector2Array = RigFit.fit_points(item, skel, race, src, "")
	var lines: Array = lift_lines(frames, blk)
	var m: Soup = _soup(dst, src)
	var tiers: Array[PackedInt32Array] = []
	if mode == "soft":
		m.c = _sample_xy(blk, m.x, m.y)
		tiers = _clip_tiers(m, tris, lines)
	else:
		# rigid: one cut per side (the upper line); nothing is put on an arm frame
		m.c.resize(dst.size())
		m.c.fill(0.0)
		var t0: PackedInt32Array = tris
		var t1: PackedInt32Array = PackedInt32Array()
		for pair: Array in lines:
			var upper: PackedFloat64Array = pair[0]
			var cut: Array[PackedInt32Array] = _clip(m, t0, upper, 0.0)
			t0 = cut[0]
			t1.append_array(cut[1])
		tiers = [t0, t1, PackedInt32Array()]
	var out: Dictionary = _result(m, frames, tiers)
	out["mode"] = mode
	return out
