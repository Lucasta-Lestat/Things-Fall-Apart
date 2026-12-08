extends Node2D
# Rig2 animated-mode gate (docs/design/rig2_animation.md 7, 8, 10 and
# docs/design/rig2_skinning.md 5 to 8, 10).
# Headless-safe: reads node state (names, z, tree order, transforms, polygons, bone
# weights), no pixels. The dummy renderer does not skin, so what is asserted for the
# engine's skinning is every array and transform handed to it: sum over a polygon's
# bones of weight * bone.transform * vertex must equal the Python reference
# (tests/fixtures/rig2_skin_fixture.json). In "cpu" mode the drawn vertices
# themselves are compared with it.
#  1. DATA     "anim" and "skinning" are derived keys; a re-skin variant inherits both.
#  2. CELLS    RigFit.skin_cells on hand-made weights ("pieces" garments).
#  3. NODES    per race, bare and dressed: the animated node set exists; "Skel" has
#              thirteen flat bones at rest = identity (RigSkin.all_bones: the seven
#              frames and the shoulder band's six in-betweens); HeadBox is hidden and Bare shown;
#              the deforming cells are out of Body and Bare and inside a Skin polygon;
#              no Arm_* / Joint_* cut-out is left; nothing is top_level, light_mask
#              stays 1, no Area2D, no AnimationPlayer.
#  4. BINDING  every visible CanvasItem child is bound to the right posed frame, or
#              is a skinned polygon attached to Skel.
#  5. Z ORDER  the arm group shares one z and is in the tree order of skinning 7; an
#              arm behind the shoulder line drops its soft tiers under the garments.
#  6. IDENTITY apply_pose({}) and apply_pose(identity per frame) leave every node and
#              bone EXACTLY at bind; apply_pose(fk(zero)) within float noise of it.
#  7. POSE     apply_pose(fk(rest)): every bone carries its frame's posed affine, the
#              rigid nodes sit at pose * bind, and the skinned arrays reproduce the
#              reference's deformed vertices (body, a soft shirt) within 0.02 px.
#  8. GARMENT  soft garments are skinned tiers, a rigid one is bound to the torso,
#              a "pieces" one keeps wave 1's rigid pieces.
#  9. WEAR     wear / remove / hand-pose changes leave no orphan bindings or skin
#              data; a node put on mid-pose takes the pose at once; enclosing headwear
#              still hides Head.
# 10. TOGGLE   set_animated(false) restores exactly the static node set.
# 11. HOLD     hold_pose with and without an item pack.
# 12. CPU      skin_mode "cpu": no skeleton; apply_pose writes the reference's
#              vertices into each polygon; a garment put on mid-pose is deformed at once.
# 13. NO BLOCK a pack without a skinning block keeps its arms on the body.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_posed_test.tscn
# Prints `PASS rig2_posed_test checks=<n>` or `FAIL ...`; exit code 1 on failure.
# orc and human; orc/ashen inherits its parts; naga_male has an OverGarment overlay;
# mephistkin_female's head box reaches over its arms (they must leave Bare too);
# mephistkin_female/legacy is the pack with loose hair (HairLow): no default pack has any
# since her hair3_4 art, so the legacy pack keeps that path under test (skin.py FIXTURE_RACES)
const CASES: Array = [["orc", "default"], ["human", "default"], ["orc", "ashen"], ["naga_male", "default"],
	["mephistkin_female", "default"], ["mephistkin_female", "legacy"]]
const OUTFIT: Array[String] = ["peasants_stained_shirt", "chain_shirt", "breastplate", "plate_gauntlet", "leather_boot", "kettle_helm", "red_cape"]
const SOFT: Array[String] = ["peasants_stained_shirt", "chain_shirt"]
const WAVE1_NODES: Array[String] = ["Joint_shoulder_l", "Joint_shoulder_r", "Joint_elbow_l", "Joint_elbow_r",
	"Arm_upper_l", "Arm_upper_r", "Arm_fore_l", "Arm_fore_r"]
const RIGID_FRAMES: Dictionary = {"Hand_": "hand_", "Foot_": "foot_", "Fist_": "hand_"}
const TORSO_NODES: Array[String] = ["Body", "HeadBox", "Bare", "TrunkOverFeet", "OverGarment", "HairLow"]
const SKIN_TIERS: Array[String] = ["SkinTrunk", "SkinUpper", "SkinFore"]
const FIXTURE: String = "res://tests/fixtures/rig2_skin_fixture.json"
const TOL: float = 0.002
const TOL_SKIN: float = 0.02
const MIN_CHECKS: int = 2600

var fails: int = 0
var checks: int = 0
var cells_in_head_box: int = 0     # deforming cells whose centre lies inside the head box
var fx: Dictionary = {}
var fx_poses: Dictionary = {}      # pose name -> RigPose sample
var worst_engine: float = 0.0      # bone arrays against the fixture
var worst_cpu: float = 0.0
var fixture_nodes: int = 0
var hair_low_seen: int = 0         # _hair_low calls on a pack that has loose hair


func _check(what: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 40:
			print("FAIL %s %s" % [what, detail])


func _ready() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	if not (parsed is Dictionary):
		print("FAIL rig2_posed_test: cannot read %s" % FIXTURE)
		get_tree().quit(1)
		return
	fx = parsed
	var poses: Array = fx["poses"]
	for p: Dictionary in poses:
		var sample_json: Dictionary = p["sample"]
		fx_poses[str(p["name"])] = _sample_of(sample_json)
	_check("default skin mode is bones", RigCharacter.skin_mode == "bones")
	_data()
	_cells()
	for c: Array in CASES:
		_case(str(c[0]), str(c[1]))
	_cpu("human")
	_cpu("orc")
	_no_block()
	_check("a deforming cell under the head box was tested", cells_in_head_box >= 2, "%d" % cells_in_head_box)
	_check("skinned nodes were compared with the fixture", fixture_nodes >= 30, "%d" % fixture_nodes)
	_check("a pack with loose hair (HairLow) was tested, bare, dressed and posed", hair_low_seen >= 6, "%d" % hair_low_seen)
	# a GDScript runtime error aborts only the function it happens in, so a crashed
	# section would otherwise pass silently: assert the check count
	_check("check count", checks >= MIN_CHECKS, "only %d checks ran, need %d" % [checks, MIN_CHECKS])
	var tail: String = "checks=%d engine arrays vs fixture worst %.5f px, cpu worst %.5f px (%d skinned nodes compared)" % [
		checks, worst_engine, worst_cpu, fixture_nodes]
	if fails > 0:
		print("FAIL rig2_posed_test failures=%d %s" % [fails, tail])
	else:
		print("PASS rig2_posed_test %s" % tail)
	get_tree().quit(1 if fails > 0 else 0)


func _new_rig(race: String, variant: String, animated: bool) -> RigCharacter:
	var rc: RigCharacter = RigCharacter.new()
	add_child(rc)
	rc.setup(race, variant)
	if animated:
		rc.set_animated(true)
	return rc


func _drop(rc: RigCharacter) -> void:
	remove_child(rc)
	rc.queue_free()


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
	return out


# ------------------------------------------------------------------------ 1. data

func _data() -> void:
	_check("anim is a derived key", RigLibrary.DERIVED_KEYS.has("anim"))
	_check("skinning is a derived key", RigLibrary.DERIVED_KEYS.has(RigSkin.KEY))
	var ashen: Dictionary = RigLibrary.race("orc", "ashen")
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(RigLibrary.race_dir("orc", "ashen") + "/race.json"))
	var raw_d: Dictionary = raw
	_check("orc/ashen is a re-skin (no labels, parts, anim or skinning of its own)", raw_d.has("inherits") and not raw_d.has("labels")
		and not raw_d.has("parts") and not raw_d.has("anim") and not raw_d.has(RigSkin.KEY))
	_check("orc/ashen inherits the arm parts", RigFit.arm_parts_ok(ashen) and ashen.has("anim"))
	_check("orc/ashen inherits the skinning block", RigSkin.usable(ashen))
	var parent: Dictionary = RigLibrary.race("orc", "default")
	var a_parts: Dictionary = ashen.get("parts", {})
	var p_parts: Dictionary = parent.get("parts", {})
	_check("orc/ashen arm parts are the parent's", str(a_parts.get("upperarm_r")) == str(p_parts.get("upperarm_r")))
	var a_blk: Dictionary = RigSkin.block(ashen)
	var p_blk: Dictionary = RigSkin.block(parent)
	_check("orc/ashen lift lines are the parent's", str(a_blk.get("lift")) == str(p_blk.get("lift")))
	# a new build (own labels) must not take the parent's anim or skinning block
	var merged: Dictionary = RigLibrary.merge_variant({"anim": {"version": 1}, RigSkin.KEY: {"version": 1}, "frames": {}}, {"labels": "labels.png"})
	_check("own labels drop the parent's anim", not merged.has("anim"))
	_check("own labels drop the parent's skinning", not merged.has(RigSkin.KEY))
	_check("no arm parts on an empty pack", not RigFit.arm_parts_ok({}))
	_check("an empty pack cannot be skinned", not RigSkin.usable({}) and RigSkin.body({}).is_empty())


# ----------------------------------------------------------------------- 2. cells

func _cells() -> void:
	# three cells (quads 0-3, 4-7, 8-11), two frames
	var tris: PackedInt32Array = PackedInt32Array([0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7, 8, 9, 10, 8, 10, 11])
	var w0: PackedFloat32Array = PackedFloat32Array([1, 1, 1, 1, 0.7, 0.7, 0.7, 0.7, 0.1, 0.1, 0.3, 0.3])
	var w1: PackedFloat32Array = PackedFloat32Array([0, 0, 0, 0, 0.3, 0.3, 0.3, 0.3, 0.9, 0.9, 0.7, 0.7])
	var weights: Array[PackedFloat32Array] = [w0, w1]
	var masks: Array[PackedByteArray] = RigFit.skin_cells(weights, tris)
	_check("cells: one mask per frame", masks.size() == 2 and masks[0].size() == 3 and masks[1].size() == 3)
	if masks.size() == 2 and masks[0].size() == 3:
		_check("cells: frame 0", masks[0] == PackedByteArray([1, 1, 0]), str(masks[0]))
		_check("cells: frame 1", masks[1] == PackedByteArray([0, 1, 1]), str(masks[1]))
	# exactly 0.25 is not above 0.25
	var e0: PackedFloat32Array = PackedFloat32Array([0.75, 0.75, 0.75, 0.75])
	var e1: PackedFloat32Array = PackedFloat32Array([0.25, 0.25, 0.25, 0.25])
	var edge: Array[PackedFloat32Array] = [e0, e1]
	var em: Array[PackedByteArray] = RigFit.skin_cells(edge, PackedInt32Array([0, 1, 2, 0, 2, 3]))
	_check("cells: 0.25 is not above 0.25", em.size() == 2 and em[0] == PackedByteArray([1]) and em[1] == PackedByteArray([0]))
	var one: Array[PackedFloat32Array] = [e0]
	var om: Array[PackedByteArray] = RigFit.skin_cells(one, PackedInt32Array([0, 1, 2, 0, 2, 3]))
	_check("cells: one frame keeps every cell", om.size() == 1 and om[0] == PackedByteArray([1]))
	# a weak winner still keeps its cell, and a weak runner-up does not join
	var many: Array[PackedFloat32Array] = []
	for v: float in [0.19, 0.24, 0.19, 0.19, 0.19]:
		many.append(PackedFloat32Array([v, v, v, v]))
	var mm: Array[PackedByteArray] = RigFit.skin_cells(many, PackedInt32Array([0, 1, 2, 0, 2, 3]))
	var got: Array[int] = []
	for m: PackedByteArray in mm:
		got.append(int(m[0]))
	_check("cells: a weak winner keeps its cell alone", str(got) == str([0, 1, 0, 0, 0]), str(got))


# ------------------------------------------------------------------------ helpers

func _names(rc: RigCharacter) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for child: Node in rc.get_children():
		out.append(str(child.name))
	return out


## The posed frame a BOUND node must follow, from its name and tags.
func _want_frame(node: Node) -> String:
	var n: String = str(node.name)
	if TORSO_NODES.has(n):
		return "torso"
	if n == "Head" or n == "Hair":
		return "head"
	for prefix: String in RIGID_FRAMES.keys():
		if n.begins_with(prefix):
			return str(RIGID_FRAMES[prefix]) + n.right(1)
	if not node.has_meta("item"):
		return "?"
	var slot: String = str(node.get_meta("slot"))
	var side: String = str(node.get_meta("side"))
	var part: String = str(node.get_meta("part"))
	if slot == "head":
		return "head"
	if slot == "back":
		return "torso"
	if slot == "feet":
		return "foot_" + side
	if slot == "hands":
		return ("forearm_" + side) if part == "cuff" else ("hand_" + side)
	if slot == "main_hand" or slot == "off_hand":
		return "hand_" + side
	if slot == "torso" or slot == "legs":
		# a rigid garment's tiers stay on the torso; a "pieces" piece is tagged with its frame
		return "torso" if part.begins_with("t") and part.length() == 2 else part
	return "?"


func _in_quads(poly: Polygon2D, p: Vector2) -> bool:
	var pts: PackedVector2Array = poly.polygon
	for q: Variant in poly.polygons:
		var idx: PackedInt32Array = q
		var r: Rect2 = Rect2(pts[idx[0]], Vector2.ZERO)
		for i: int in idx:
			r = r.expand(pts[i])
		if r.has_point(p):
			return true
	return false


func _in_tris(poly: Polygon2D, p: Vector2) -> bool:
	var pts: PackedVector2Array = poly.polygon
	for q: Variant in poly.polygons:
		var idx: PackedInt32Array = q
		if Geometry2D.point_is_inside_triangle(p, pts[idx[0]], pts[idx[1]], pts[idx[2]]):
			return true
	return false


## The skin nodes a pack must have: one per draw tier, arm side and texture that has
## triangles, in the tree order RigCharacter builds them (bare twin first).
func _skin_names(data: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var skin: Dictionary = RigLibrary.body_skin(data)
	if skin.is_empty():
		return out
	var tiers: Array = skin["tiers"]
	var flags: Array = skin["bare"]
	var lifts: Array = skin["lift"]
	var side: PackedByteArray = skin["side"]
	for t: int in 3:
		var tris: PackedInt32Array = tiers[t]
		var fl: PackedByteArray = flags[t]
		var lf: PackedByteArray = lifts[t]
		# the trunk tier: unlifted triangles ("SkinTrunk"), then the shoulder band ("SkinShoulder")
		for lift_pass: int in ([0, 1] if t == 0 else [-1]):
			for bare_pass: int in [1, 0]:
				for si: int in (1 if t == 0 else 2):
					var any: bool = false
					for k: int in fl.size():
						if int(fl[k]) == bare_pass and (t == 0 or int(side[tris[k * 3]]) == si) and (lift_pass < 0 or int(lf[k]) == lift_pass):
							any = true
							break
					if any:
						var base: String = RigCharacter.SKIN_SHOULDER_NAME if lift_pass == 1 else SKIN_TIERS[t]
						out.append(base + ("Bare" if bare_pass == 1 else "") + ("" if t == 0 else "_" + ["l", "r"][si]))
	return out


## Every bound node at its bind transform: exactly (tol 0), or within `tol` px.
func _at_bind(rc: RigCharacter, tag: String, tol: float = 0.0) -> void:
	var off: PackedStringArray = PackedStringArray()
	for b: Dictionary in rc.bindings():
		var node: Node2D = b["node"]
		var bind: Transform2D = rc.bind_xform(node)
		if tol == 0.0:
			if node.transform != bind:
				off.append(str(node.name))
		elif node.transform.origin.distance_to(bind.origin) > tol or node.transform.x.distance_to(bind.x) > 1e-5 				or node.transform.y.distance_to(bind.y) > 1e-5:
			off.append(str(node.name))
	_check(tag, off.is_empty(), "moved: %s" % [off])


func _no_orphans(rc: RigCharacter, tag: String) -> void:
	var bad: PackedStringArray = PackedStringArray()
	for b: Dictionary in rc.bindings():
		var node: Node2D = b["node"]
		if not is_instance_valid(node) or node.get_parent() != rc or node.is_queued_for_deletion():
			bad.append(str(b["frame"]))
	_check(tag + ": no orphan bindings", bad.is_empty(), "%d orphan(s): %s" % [bad.size(), bad])
	# a polygon's vertices are already in node space, so its bind transform is the identity
	var skewed: PackedStringArray = PackedStringArray()
	for b: Dictionary in rc.bindings():
		var bound: Node2D = b["node"]
		if bound is Polygon2D and rc.bind_xform(bound) != Transform2D.IDENTITY:
			skewed.append(str(bound.name))
	_check(tag + ": polygons bind at the identity", skewed.is_empty(), str(skewed))
	var unbound: PackedStringArray = PackedStringArray()
	var both: PackedStringArray = PackedStringArray()
	var skinned: int = 0
	for child: Node in rc.get_children():
		if child.name == "Skel":
			continue
		var is_skinned: bool = not rc.skin_bind(child).is_empty()
		if is_skinned:
			skinned += 1
			if rc.bound_frame(child) != "":
				both.append(str(child.name))
		if child is CanvasItem:
			var ci: CanvasItem = child
			if ci.visible and rc.bound_frame(child) == "" and not is_skinned:
				unbound.append(str(child.name))
	_check(tag + ": every visible child is bound or skinned", unbound.is_empty(), "neither: %s" % [unbound])
	_check(tag + ": a skinned polygon is not bound too", both.is_empty(), str(both))
	_check(tag + ": skin data only for live children", skinned == rc.skinned_nodes().size() and skinned > 0, "%d vs %d" % [skinned, rc.skinned_nodes().size()])
	var skel: int = 1 if rc.get_node_or_null("Skel") != null else 0
	_check(tag + ": children = bound + skinned + Skel", rc.get_child_count() == rc.bindings().size() + skinned + skel,
		"%d vs %d + %d + %d" % [rc.get_child_count(), rc.bindings().size(), skinned, skel])


func _signature(rc: RigCharacter) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for child: Node in rc.get_children():
		var n2: Node2D = child as Node2D
		var verts: int = 0
		var faces: int = 0
		if child is Polygon2D:
			var poly: Polygon2D = child
			verts = poly.polygon.size()
			faces = poly.polygons.size()
		out.append("%s|%s|z%d|vis%s|%s|%d|%d" % [child.name, child.get_class(), n2.z_index, n2.visible, n2.transform, verts, faces])
	return out


# --------------------------------------------------------------------- skinning

## The skeleton: thirteen flat bones (RigSkin.all_bones), rest = identity, nothing
## animating them.
func _skeleton(rc: RigCharacter, tag: String) -> void:
	var skel: Skeleton2D = rc.get_node_or_null("Skel") as Skeleton2D
	_check(tag + ": Skel is a Skeleton2D", skel != null)
	if skel == null:
		return
	_check(tag + ": Skel sits at the identity", skel.transform == Transform2D.IDENTITY and skel.get_parent() == rc)
	_check(tag + ": thirteen bones", skel.get_child_count() == RigSkin.N_BONES and skel.get_bone_count() == RigSkin.N_BONES, "%d children, %d bones" % [skel.get_child_count(), skel.get_bone_count()])
	var flat: bool = true
	var names: Array[String] = []
	for child: Node in skel.get_children():
		var bone: Bone2D = child as Bone2D
		if bone == null or bone.get_child_count() > 0 or bone.rest != Transform2D.IDENTITY or bone.get_autocalculate_length_and_angle():
			flat = false
		names.append(str(child.name))
	_check(tag + ": bones are flat, rest = identity", flat)
	_check(tag + ": bone names", str(names) == str(RigSkin.all_bones()), str(names))
	var players: Array[Node] = rc.find_children("*", "AnimationMixer", true, false)
	_check(tag + ": no AnimationPlayer", players.is_empty())


## Every bone carries the posed affine of its frame (identity for `fk` = {}).
func _bones_at(rc: RigCharacter, tag: String, fk: Dictionary, tol: float) -> void:
	var skel: Node = rc.get_node_or_null("Skel")
	if skel == null:
		_check(tag + ": Skel", false)
		return
	var off: PackedStringArray = PackedStringArray()
	# the shoulder band's in-betweens: RigSkin.bone_xforms on the node-space pose
	var node_fk: Dictionary = {}
	for k: String in fk.keys():
		var xk: Transform2D = fk[k]
		node_fk[k] = _node_space(xk, rc.origin())
	var bx: Array = RigSkin.bone_xforms(node_fk, _node_joints(rc))
	var names: Array[String] = RigSkin.all_bones()
	for child: Node in skel.get_children():
		var bone: Bone2D = child as Bone2D
		var want: Transform2D = Transform2D.IDENTITY
		var bi: int = names.find(str(bone.name))
		if bi >= RigSkin.BONES.size():
			want = bx[bi]
		elif fk.has(str(bone.name)):
			var x: Transform2D = fk[str(bone.name)]
			want = _node_space(x, rc.origin())
		if tol == 0.0:
			if bone.transform != want:
				off.append(str(bone.name))
		elif bone.transform.origin.distance_to(want.origin) > tol or bone.transform.x.distance_to(want.x) > 1e-5 or bone.transform.y.distance_to(want.y) > 1e-5:
			off.append(str(bone.name))
	_check(tag + ": bones carry the posed frames", off.is_empty(), str(off))


## What the engine will draw for a skinned polygon, from the arrays handed to it:
## sum over its bones of weight * bone.transform * vertex. Empty on a broken node.
func _engine_skin(rc: RigCharacter, poly: Polygon2D) -> PackedVector2Array:
	var skel: Node = poly.get_node_or_null(poly.skeleton)
	var pts: PackedVector2Array = poly.polygon
	var out: PackedVector2Array = PackedVector2Array()
	if skel == null or skel != rc.get_node_or_null("Skel"):
		return out
	out.resize(pts.size())
	out.fill(Vector2.ZERO)
	var sum: PackedFloat32Array = PackedFloat32Array()
	sum.resize(pts.size())
	sum.fill(0.0)
	for b: int in poly.get_bone_count():
		var bone: Bone2D = skel.get_node_or_null(poly.get_bone_path(b)) as Bone2D
		var w: PackedFloat32Array = poly.get_bone_weights(b)
		if bone == null or bone.get_parent() != skel or w.size() != pts.size():
			return PackedVector2Array()
		var moved: PackedVector2Array = bone.transform * pts
		for i: int in pts.size():
			out[i] += moved[i] * w[i]
			sum[i] += w[i]
	for i: int in pts.size():
		if absf(sum[i] - 1.0) > 1e-5:
			return PackedVector2Array()
	return out


## Every skinned polygon, for the pose `fk` (pack space) last applied:
##  - its arrays reproduce RigSkin.deform on its bind data;
##  - where the fixture has this mesh (`pose_name` != ""), they reproduce skin.py.
func _skin_arrays(rc: RigCharacter, tag: String, fk: Dictionary, pose_name: String) -> void:
	var origin: Vector2 = rc.origin()
	var node_fk: Dictionary = {}
	for k: String in fk.keys():
		var x: Transform2D = fk[k]
		node_fk[k] = _node_space(x, origin)
	var races: Dictionary = fx["races"]
	var bad: PackedStringArray = PackedStringArray()
	var off_fixture: PackedStringArray = PackedStringArray()
	var cpu: bool = rc.get_node_or_null("Skel") == null
	for poly: Polygon2D in rc.skinned_nodes():
		var bind: Dictionary = rc.skin_bind(poly)
		var verts: PackedVector2Array = bind["verts"]
		var side: PackedByteArray = bind["side"]
		var w: PackedFloat32Array = bind["w"]
		var got: PackedVector2Array = poly.polygon if cpu else _engine_skin(rc, poly)
		if not cpu and poly.polygon != verts:
			bad.append("%s: polygon is not the bind mesh" % poly.name)
		if got.size() != verts.size() or verts.is_empty() or poly.uv.size() != verts.size():
			bad.append("%s: arrays" % poly.name)
			continue
		var want: PackedVector2Array = RigSkin.deform(verts, side, w, node_fk, _node_joints(rc))
		var worst: float = 0.0
		for i: int in verts.size():
			worst = maxf(worst, got[i].distance_to(want[i]))
		if worst > 0.005:
			bad.append("%s: %.4f px from RigSkin.deform" % [poly.name, worst])
		# the fixture
		var deformed: Array = []
		var bind_ref: Array = []
		if pose_name != "" and str(poly.name).begins_with("Skin") and races.has(rc.race_id) and rc.variant == "default":
			var entry: Dictionary = races[rc.race_id]
			var deforms: Dictionary = entry["deform"]
			deformed = deforms[pose_name]
			bind_ref = entry["verts"]
		elif pose_name != "" and poly.has_meta("item"):
			var garments: Array = fx["garments"]
			for g: Dictionary in garments:
				var g_deforms: Dictionary = g["deform"]
				if str(g["item"]) == str(poly.get_meta("item")) and str(g["race"]) == rc.race_id and rc.variant == "default" and g_deforms.has(pose_name):
					deformed = g_deforms[pose_name]
					bind_ref = g["verts"]
		if bind_ref.is_empty():
			continue
		fixture_nodes += 1
		# the polygon's vertex i is vertex src[i] of the mesh, numbered as skin.py numbers it
		var src: PackedInt32Array = bind["src"]
		var worst_fx: float = 0.0
		var worst_bind: float = 0.0
		for i: int in verts.size():
			var idx: int = src[i]
			if idx * 2 + 1 >= deformed.size():
				worst_fx = INF
				break
			var ref: Vector2 = Vector2(float(deformed[idx * 2]), float(deformed[idx * 2 + 1])) - origin
			worst_fx = maxf(worst_fx, got[i].distance_to(ref))
			var ref_bind: Vector2 = Vector2(float(bind_ref[idx * 2]), float(bind_ref[idx * 2 + 1])) - origin
			worst_bind = maxf(worst_bind, verts[i].distance_to(ref_bind))
		if worst_fx > TOL_SKIN or worst_bind > TOL_SKIN:
			off_fixture.append("%s: posed %.4f px, bind %.4f px" % [poly.name, worst_fx, worst_bind])
		if cpu:
			worst_cpu = maxf(worst_cpu, worst_fx)
		else:
			worst_engine = maxf(worst_engine, worst_fx)
	_check(tag + ": skinned arrays equal RigSkin.deform", bad.is_empty(), str(bad))
	_check(tag + ": skinned arrays equal the Python reference", off_fixture.is_empty(), str(off_fixture))


## The arm group: every node in the arm z, in tree order, must be exactly: OverGarment,
## upper tier (skin, then garments by layer), fore tier (the same), the open hands.
## `under` = sides whose soft tiers are at trunk_over_feet's z instead (after
## TrunkOverFeet and SkinShoulder in tree order, so over feet items and the shoulder
## band, under every torso garment).
func _z_group(rc: RigCharacter, tag: String, arm_z: int, _body_z: int, garments: Array[String], under: Array[String]) -> void:
	var data: Dictionary = RigLibrary.race(rc.race_id, rc.variant)
	var skin: Array[String] = _skin_names(data)
	var skel: Dictionary = RigLibrary.skeleton()
	var under_z: int = int(skel["body_layers"]["trunk_over_feet"])
	var by_layer: Array[String] = garments.duplicate()
	by_layer.sort_custom(func(a: String, b: String) -> bool:
		return int(RigLibrary.item(a).get("layer", 1)) < int(RigLibrary.item(b).get("layer", 1)))
	var want: Array[String] = []
	var want_under: Array[String] = []
	if rc.get_node_or_null("OverGarment") != null:
		want.append("OverGarment")
	for tier: int in [1, 2]:
		for n: String in skin:
			if n.begins_with(SKIN_TIERS[tier]):
				if under.has(n.right(1)):
					want_under.append(n)
				else:
					want.append(n)
		for item_id: String in by_layer:
			var soft: bool = RigSkin.skin_mode(RigLibrary.item(item_id), skel) == "soft"
			for side: String in ["l", "r"]:
				var n2: String = "Item_%s__t%d_%s" % [item_id, tier, side]
				if rc.get_node_or_null(n2) == null:
					continue
				if soft and under.has(side):
					want_under.append(n2)
				else:
					want.append(n2)
	want.append("Hand_l")
	want.append("Hand_r")
	var got: Array[String] = []
	var got_under: Array[String] = []
	var trunk_at: int = -1
	var first_under: int = -1
	var last_under: int = -1
	var i: int = 0
	for child: Node in rc.get_children():
		var c2: Node2D = child as Node2D
		if c2.z_index == arm_z:
			got.append(str(child.name))
		if str(child.name).begins_with(RigCharacter.SKIN_SHOULDER_NAME) or str(child.name) == "TrunkOverFeet":
			trunk_at = i
		if child.has_meta("arm_side") and c2.z_index == under_z:
			got_under.append(str(child.name))
			if first_under < 0:
				first_under = i
			last_under = i
		i += 1
	_check(tag + ": arm group order", str(got) == str(want), "%s  vs  %s" % [got, want])
	got_under.sort()
	want_under.sort()
	_check(tag + ": tiers under the garments", str(got_under) == str(want_under), "%s  vs  %s" % [got_under, want_under])
	if not want_under.is_empty():
		# same-z siblings draw in tree order: after TrunkOverFeet and the shoulder band
		_check(tag + ": the under tiers draw after TrunkOverFeet and SkinShoulder", trunk_at >= 0 and first_under > trunk_at,
			"shoulder/trunk-over-feet %d, under %d..%d" % [trunk_at, first_under, last_under])
	# the shoulder band shares TrunkOverFeet's z and draws after it
	var tof: Node = rc.get_node_or_null("TrunkOverFeet")
	var sh: Node2D = rc.get_node_or_null(RigCharacter.SKIN_SHOULDER_NAME) as Node2D
	if sh != null:
		_check(tag + ": SkinShoulder at trunk_over_feet's z, after TrunkOverFeet", sh.z_index == under_z
			and (tof == null or (tof as Node2D).z_index == under_z and tof.get_index() < sh.get_index()),
			"z %d, index %d vs %d" % [sh.z_index, sh.get_index(), tof.get_index() if tof != null else -1])


## Loose hair (skin.py low_hair; docs/design/rig2_skinning.md): what the pack must have
## is taken from the Python reference's fixture, NOT from RigSkin.low_hair, so a
## reader that loses the cells fails here. A pack with such hair draws it as the
## polygon "HairLow": every fixture cell, on the torso, at the body's z, straight
## after Body / HeadBox / Bare and BEFORE every skin tier, garment tier and the feet
## (tree order is draw order inside one z); Head is then a cut polygon. A pack
## without it has no such node and keeps Head a sprite.
func _hair_low(rc: RigCharacter, tag: String, body_z: int) -> void:
	var fx_races: Dictionary = fx["races"]
	# a variant the fixture carries is keyed "race/variant"; a re-skin it does not carry
	# (orc/ashen) is checked against its race's default entry
	var key: String = rc.race_id if rc.variant == "default" else "%s/%s" % [rc.race_id, rc.variant]
	if not fx_races.has(key):
		key = rc.race_id
	if not fx_races.has(key):
		_check(tag + ": the fixture knows this pack's loose hair", false, rc.race_id)
		return
	var entry: Dictionary = fx_races[key]
	var want: Array = entry["low_hair"]
	var node: Node = rc.get_node_or_null("HairLow")
	if want.is_empty():
		_check(tag + ": no loose hair, no HairLow, Head is a sprite", node == null and rc.get_node_or_null("Head") is Sprite2D)
		return
	hair_low_seen += 1
	var hl: Polygon2D = node as Polygon2D
	_check(tag + ": HairLow is there, a polygon, and Head is a cut polygon", hl != null and rc.get_node_or_null("Head") is Polygon2D,
		"%d cells in the fixture" % want.size())
	if hl == null:
		return
	_check(tag + ": HairLow holds every fixture cell", hl.polygons.size() == want.size(), "%d vs %d" % [hl.polygons.size(), want.size()])
	var lo: Vector2 = Vector2(INF, INF)
	var hi: Vector2 = Vector2(-INF, -INF)
	# (a cell is a square of the field's grid and may overhang the head painting by a
	# pixel or two: the node holds the part of each cell that lies on the painting)
	var overlays: Dictionary = RigLibrary.race(rc.race_id, rc.variant).get("overlays", {})
	var head_overlay: Dictionary = overlays.get("head", {})
	var painting: Rect2 = Rect2(RigFit._v(head_overlay.get("offset", [0, 0])), hl.texture.get_size() if hl.texture != null else Vector2.ZERO)
	for r: Array in want:
		var cell: Rect2 = Rect2(float(r[0]), float(r[1]), float(r[2]) - float(r[0]), float(r[3]) - float(r[1])).intersection(painting)
		if cell.has_area():
			lo = lo.min(cell.position)
			hi = hi.max(cell.end)
	var got_lo: Vector2 = Vector2(INF, INF)
	var got_hi: Vector2 = Vector2(-INF, -INF)
	for v: Vector2 in hl.polygon:
		got_lo = got_lo.min(v)
		got_hi = got_hi.max(v)
	var origin: Vector2 = rc.origin()
	_check(tag + ": HairLow spans the fixture's cells", _close(got_lo + origin, lo) and _close(got_hi + origin, hi),
		"%s..%s vs %s..%s" % [got_lo + origin, got_hi + origin, lo, hi])
	_check(tag + ": HairLow at the body's z, shown, on the torso", hl.z_index == body_z and hl.visible and rc.bound_frame(hl) == "torso",
		"z %d, frame '%s'" % [hl.z_index, rc.bound_frame(hl)])
	var at: int = hl.get_index()
	var last_rigid: int = -1
	var first_over: int = rc.get_child_count()
	var first_name: String = ""
	for child: Node in rc.get_children():
		var nm: String = str(child.name)
		if nm in ["Body", "HeadBox", "Bare"]:
			last_rigid = maxi(last_rigid, child.get_index())
		elif nm.begins_with("Skin") or nm.begins_with("Item_") or nm.begins_with("Foot_") or nm.begins_with("Hand_") or nm.begins_with("Fist_"):
			if child.get_index() < first_over:
				first_over = child.get_index()
				first_name = nm
	_check(tag + ": HairLow is drawn straight after Body / Bare, before the skin, the garments and the feet",
		at == last_rigid + 1 and at < first_over, "HairLow %d, last of Body/HeadBox/Bare %d, first later node %d (%s) of %d" % [
		at, last_rigid, first_over, first_name, rc.get_child_count()])


func _hygiene(rc: RigCharacter, tag: String) -> void:
	var bad: PackedStringArray = PackedStringArray()
	for child: Node in rc.get_children():
		if child.name == "Skel":
			continue
		if not (child is CanvasItem) or child is Area2D or child.get_child_count() > 0:
			bad.append(str(child.name))
			continue
		var ci: CanvasItem = child
		var n2: Node2D = child as Node2D
		if ci.top_level or ci.light_mask != 1 or n2 == null or not n2.z_as_relative or n2.z_index < -4 or n2.z_index > 23:
			bad.append(str(child.name))
	_check(tag + ": flat, light_mask 1, not top_level, z in -4..23", bad.is_empty(), str(bad))
	for n: String in WAVE1_NODES:
		_check(tag + ": no " + n, rc.get_node_or_null(n) == null)


# --------------------------------------------------------------------- one race

func _case(race: String, variant: String) -> void:
	var tag: String = "%s/%s" % [race, variant]
	var data: Dictionary = RigLibrary.race(race, variant)
	_check(tag + " pack", not data.is_empty() and RigSkin.usable(data))
	if data.is_empty():
		return
	var skel: Dictionary = RigLibrary.skeleton()
	var layers: Dictionary = skel["body_layers"]
	var arm_z: int = int(layers["arms_over_garments"])
	var body_z: int = int(layers["body"])
	var overlays: Dictionary = data.get("overlays", {})
	var none: Array[String] = []

	# ---- static mode first: nothing of animated mode leaks into it
	var st: RigCharacter = _new_rig(race, variant, false)
	_check(tag + " static: not animated", not st.is_animated() and st.bindings().is_empty() and st.skinned_nodes().is_empty())
	_check(tag + " static: no skeleton", st.get_node_or_null("Skel") == null and st.get_node_or_null("SkinTrunk") == null)
	var st_bare: Array[Transform2D] = []
	for child: Node in st.get_children():
		var c2: Node2D = child as Node2D
		st_bare.append(c2.transform)
	var zero_fk: Dictionary = RigPose.fk(st.race_frames(), RigPose.zero_sample())
	var rest_fk: Dictionary = RigPose.fk(st.race_frames(), fx_poses["rest"])
	var windup_fk: Dictionary = RigPose.fk(st.race_frames(), fx_poses["swing_windup"])
	# the retuned thrust wind-up no longer puts the arm behind; it stays as a fixture pose (the
	# garment fixture has no swing wind-up)
	var thrust_fk: Dictionary = RigPose.fk(st.race_frames(), fx_poses["thrust_windup"])
	var same_rest: bool = true
	var clips_rest: Dictionary = RigPose.fk(st.race_frames(), RigClips.rest())
	for k: String in rest_fk.keys():
		var xa: Transform2D = rest_fk[k]
		var xb: Transform2D = clips_rest[k]
		if not xa.is_equal_approx(xb):
			same_rest = false
	_check(tag + " the fixture's rest pose is RigClips.rest()", same_rest)
	st.apply_pose(rest_fk)
	var st_moved: bool = false
	var st_i: int = 0
	for child: Node in st.get_children():
		var c3: Node2D = child as Node2D
		if c3.transform != st_bare[st_i]:
			st_moved = true
		st_i += 1
	_check(tag + " static: apply_pose does nothing", not st_moved)
	var sig_bare: PackedStringArray = _signature(st)
	for item_id: String in OUTFIT:
		st.wear(item_id)
	var sig_dressed: PackedStringArray = _signature(st)

	# ---- animated, bare
	var rc: RigCharacter = _new_rig(race, variant, true)
	_check(tag + " animated", rc.is_animated())
	var origin: Vector2 = rc.origin()
	var frames: Dictionary = rc.race_frames()
	var torso_frame: Dictionary = frames["torso"]
	_check(tag + " origin is the torso origin", origin.is_equal_approx(RigFit._v(torso_frame["o"])))
	_check(tag + " race_frames", frames.has("forearm_r") and frames.has("hand_l") and frames.size() == data["frames"].size())
	var skin_names: Array[String] = _skin_names(data)
	# every tier and side is there, drawn from the body painting, the bare patch or both
	var tiers_ok: bool = skin_names.has("SkinTrunk") or skin_names.has("SkinTrunkBare")
	for t_name: String in ["SkinUpper", "SkinFore"]:
		for side: String in ["l", "r"]:
			if not (skin_names.has(t_name + "_" + side) or skin_names.has(t_name + "Bare_" + side)):
				tiers_ok = false
	_check(tag + " skin tiers", tiers_ok, str(skin_names))
	var expect: Array[String] = ["Body", "Head", "Foot_l", "Foot_r", "Hand_l", "Hand_r", "Skel"]
	expect.append_array(skin_names)
	if overlays.has("bare"):
		expect.append("HeadBox")
		expect.append("Bare")
	if overlays.has("hair"):
		expect.append("Hair")
	if overlays.has("trunk"):
		expect.append("TrunkOverFeet")
	if overlays.has("over"):
		expect.append("OverGarment")
	if overlays.has("head") and not RigSkin.low_hair(data).is_empty():
		expect.append("HairLow")        # hair lying loose beside an arm (skin.py low_hair)
	for n: String in expect:
		_check(tag + " has " + n, rc.get_node_or_null(n) != null)
	_check(tag + " node count (bare)", rc.get_child_count() == expect.size(), "%d vs %d: %s" % [rc.get_child_count(), expect.size(), _names(rc)])
	_skeleton(rc, tag)
	var head_box: CanvasItem = rc.get_node_or_null("HeadBox") as CanvasItem
	var bare: Polygon2D = rc.get_node_or_null("Bare") as Polygon2D
	_check(tag + " HeadBox hidden, Bare shown", head_box != null and bare != null and not head_box.visible and bare.visible)
	var body: Polygon2D = rc.get_node_or_null("Body") as Polygon2D
	_check(tag + " Body is a polygon", body != null)
	# the deforming cells left Body and Bare and are drawn by a skin polygon
	var box: Rect2 = RigFit.head_box(data)
	var in_body: int = 0
	var in_bare: int = 0
	var uncovered: int = 0
	var rects: Array[Rect2] = RigSkin.core_rects(RigSkin.block(data))
	for r: Rect2 in rects:
		# a point inside the run's first cell, off every cell edge and diagonal
		var p: Vector2 = r.position + Vector2(minf(r.size.x, 12.0) * 0.3, r.size.y * 0.6) - origin
		if body != null and _in_quads(body, p):
			in_body += 1
		if bare != null and _in_quads(bare, p):
			in_bare += 1
		var covered: bool = false
		for poly: Polygon2D in rc.skinned_nodes():
			if _in_tris(poly, p):
				covered = true
				break
		if not covered:
			uncovered += 1
		if box.has_point(p + origin):
			cells_in_head_box += 1
	_check(tag + " the deforming cells are cut out of Body", rects.size() > 10 and in_body == 0, "%d of %d still in Body" % [in_body, rects.size()])
	_check(tag + " the deforming cells are cut out of Bare", in_bare == 0, "%d still in Bare" % in_bare)
	_check(tag + " the deforming cells are drawn by the skin mesh", uncovered == 0, "%d of %d uncovered" % [uncovered, rects.size()])
	# the trunk away from the arms stays in Body
	var trunk_p: Vector2 = RigFit._v(torso_frame["o"]) - origin
	_check(tag + " the trunk stays in Body", body != null and (_in_quads(body, trunk_p) or (bare != null and _in_quads(bare, trunk_p))))
	# textures and UVs of the skin polygons
	var bare_tex: Texture2D = bare.texture if bare != null else null
	for n: String in skin_names:
		var sp: Polygon2D = rc.get_node_or_null(n) as Polygon2D
		if sp == null:
			continue
		var is_bare: bool = n.contains("Bare")
		var uv_ok: bool = sp.uv.size() == sp.polygon.size() and sp.polygon.size() >= 3
		var off: Vector2 = box.position if is_bare else Vector2.ZERO
		if uv_ok:
			for i: int in sp.polygon.size():
				if not (sp.uv[i] + off - origin).is_equal_approx(sp.polygon[i]):
					uv_ok = false
		_check("%s %s texture and uv" % [tag, n], uv_ok and sp.texture == (bare_tex if is_bare else body.texture))
		var lift_z: int = int(layers["trunk_over_feet"])
		var trunk_tier: bool = n.begins_with("SkinTrunk") or n.begins_with(RigCharacter.SKIN_SHOULDER_NAME)
		_check("%s %s z" % [tag, n], sp.z_index == (body_z if n.begins_with("SkinTrunk") else (lift_z if trunk_tier else arm_z)), str(sp.z_index))
		_check("%s %s is attached to Skel" % [tag, n], sp.get_node_or_null(sp.skeleton) == rc.get_node("Skel") and sp.get_bone_count() >= 1
			and sp.get_bone_count() <= (RigSkin.N_BONES if trunk_tier else 4 + RigSkin.SHOULDER_STEPS - 1), "%d bones" % sp.get_bone_count())
	if bare != null:
		var bare_uv_ok: bool = true
		for i: int in bare.polygon.size():
			if not (bare.uv[i] + box.position - origin).is_equal_approx(bare.polygon[i]):
				bare_uv_ok = false
		_check(tag + " Bare uv is laid on the head box", bare_uv_ok and bare.polygon.size() >= 4)
	_check(tag + " open hands are in the arm z", (rc.get_node("Hand_l") as Node2D).z_index == arm_z and (rc.get_node("Hand_r") as Node2D).z_index == arm_z)
	_check(tag + " body z", body != null and body.z_index == body_z and (rc.get_node("Foot_l") as Node2D).z_index == body_z)
	_no_orphans(rc, tag + " bare")
	_bound_right(rc, tag + " bare")
	_z_group(rc, tag + " bare", arm_z, body_z, none, none)
	_hygiene(rc, tag + " bare")
	_hair_low(rc, tag + " bare", body_z)
	var bare_bound: int = rc.bindings().size()
	var bare_skinned: int = rc.skinned_nodes().size()

	# identity and empty poses leave every node exactly at bind
	_check(tag + " fk(zero) is the identity", _all_identity(zero_fk))
	var ident: Dictionary = {}
	for f: String in RigPose.POSED:
		ident[f] = Transform2D.IDENTITY
	rc.apply_pose(rest_fk)
	rc.apply_pose({})
	_at_bind(rc, tag + " bare: empty pose is exactly bind")
	_bones_at(rc, tag + " bare: empty pose", {}, 0.0)
	rc.apply_pose(rest_fk)
	rc.apply_pose(ident)
	_at_bind(rc, tag + " bare: identity pose is exactly bind")
	_bones_at(rc, tag + " bare: identity pose", {}, 0.0)
	_skin_arrays(rc, tag + " bare: identity pose", {}, "")
	rc.apply_pose(zero_fk)
	_at_bind(rc, tag + " bare: fk(zero) is bind", TOL)
	_bones_at(rc, tag + " bare: fk(zero)", {}, TOL)
	_skin_arrays(rc, tag + " bare: fk(zero)", zero_fk, "zero")
	_check(tag + " posed_xform is identity at bind", rc.posed_xform("forearm_r") == Transform2D.IDENTITY and rc.posed_xform("grip_l") == Transform2D.IDENTITY)

	# a known pose
	rc.apply_pose(rest_fk)
	_pose_checks(rc, tag + " bare", rest_fk, "rest")
	_z_group(rc, tag + " bare, rest", arm_z, body_z, none, none)
	# an arm drawn back behind the shoulder line goes under the trunk's garments
	rc.apply_pose(windup_fk)
	_check(tag + " swing wind-up: the right arm is behind", rc.arm_under("r") and not rc.arm_under("l"))
	var right: Array[String] = ["r"]
	_z_group(rc, tag + " bare, swing wind-up", arm_z, body_z, none, right)
	_hair_low(rc, tag + " bare, swing wind-up", body_z)
	_skin_arrays(rc, tag + " bare, swing wind-up", windup_fk, "swing_windup")
	rc.apply_pose(thrust_fk)
	_skin_arrays(rc, tag + " bare, thrust wind-up", thrust_fk, "thrust_windup")
	rc.apply_pose(rest_fk)
	_check(tag + " back at rest: no arm is behind", not rc.arm_under("r") and not rc.arm_under("l"))
	_z_group(rc, tag + " bare, rest again", arm_z, body_z, none, none)
	rc.apply_pose(ident)
	_at_bind(rc, tag + " bare: back to bind")

	# ---- animated, dressed
	rc.apply_pose(rest_fk)
	for item_id: String in OUTFIT:
		_check("%s wear %s" % [tag, item_id], rc.wear(item_id))
	_no_orphans(rc, tag + " dressed")
	_bound_right(rc, tag + " dressed")
	_hygiene(rc, tag + " dressed")
	_hair_low(rc, tag + " dressed", body_z)
	_check(tag + " no unsplit garment node", rc.get_node_or_null("Item_chain_shirt") == null and rc.get_node_or_null("Item_peasants_stained_shirt") == null
		and rc.get_node_or_null("Item_breastplate") == null)
	var torso_items: Array[String] = ["peasants_stained_shirt", "chain_shirt", "breastplate"]
	for item_id: String in SOFT:
		var item: Dictionary = RigLibrary.item(item_id)
		var slot: Dictionary = RigFit.slot_def(item, skel)
		var t0: Polygon2D = rc.get_node_or_null("Item_%s__t0" % item_id) as Polygon2D
		_check("%s %s trunk tier keeps the slot z" % [tag, item_id], t0 != null and t0.z_index == int(slot["z"]) + int(item.get("layer", 1)) - 1)
		_check("%s %s trunk tier is skinned, not bound" % [tag, item_id], t0 != null and not rc.skin_bind(t0).is_empty() and rc.bound_frame(t0) == "")
		for side: String in ["l", "r"]:
			var sleeve: Polygon2D = rc.get_node_or_null("Item_%s__t1_%s" % [item_id, side]) as Polygon2D
			_check("%s %s sleeve %s is a skinned arm tier" % [tag, item_id, side], sleeve != null and sleeve.z_index == arm_z and not rc.skin_bind(sleeve).is_empty()
				and sleeve.texture == t0.texture)
		_garment_cover(rc, st, tag, item_id)
	var plate: Polygon2D = rc.get_node_or_null("Item_breastplate__t0") as Polygon2D
	_check(tag + " breastplate is rigid on the torso", plate != null and rc.bound_frame(plate) == "torso" and rc.skin_bind(plate).is_empty() and plate.get_bone_count() == 0)
	_z_group(rc, tag + " dressed", arm_z, body_z, torso_items, none)
	_check(tag + " gloves: hand, back, cuff per side", rc.item_nodes("plate_gauntlet").size() == 6, str(rc.item_nodes("plate_gauntlet").size()))
	_check(tag + " helm on the head", rc.bound_frame(rc.get_node_or_null("Item_kettle_helm")) == "head")
	_check(tag + " boots on the feet", rc.bound_frame(rc.get_node_or_null("Item_leather_boot_l")) == "foot_l" and rc.bound_frame(rc.get_node_or_null("Item_leather_boot_r")) == "foot_r")
	_check(tag + " cape and mantle on the torso", rc.bound_frame(rc.get_node_or_null("Item_red_cape")) == "torso" and rc.bound_frame(rc.get_node_or_null("Item_red_cape_over")) == "torso")
	_check(tag + " boots hide the bare feet", not (rc.get_node("Foot_l") as CanvasItem).visible and rc.feet_enclosed())
	# worn mid-pose: everything is where the pose puts it at once
	_pose_checks(rc, tag + " dressed mid-pose", rest_fk, "rest")
	rc.apply_pose({})
	_at_bind(rc, tag + " dressed: empty pose is exactly bind")
	_bones_at(rc, tag + " dressed: empty pose", {}, 0.0)
	rc.apply_pose(rest_fk)
	rc.apply_pose(ident)
	_at_bind(rc, tag + " dressed: identity pose is exactly bind")
	rc.apply_pose(zero_fk)
	_at_bind(rc, tag + " dressed: fk(zero) is bind", TOL)
	rc.apply_pose(rest_fk)
	_pose_checks(rc, tag + " dressed", rest_fk, "rest")
	rc.apply_pose(windup_fk)
	_z_group(rc, tag + " dressed, swing wind-up", arm_z, body_z, torso_items, right)
	_hair_low(rc, tag + " dressed, swing wind-up", body_z)
	_skin_arrays(rc, tag + " dressed, swing wind-up", windup_fk, "swing_windup")
	rc.apply_pose(thrust_fk)
	_skin_arrays(rc, tag + " dressed, thrust wind-up", thrust_fk, "thrust_windup")
	# a pose that turns the torso and the head: a sprite's offset must be applied BEFORE
	# the pose (pose * bind), which a pose of pure translations cannot tell apart
	var turned: Dictionary = RigPose.copy_sample(RigClips.rest())
	var turned_rot: Dictionary = turned["rot"]
	turned_rot["torso"] = 18.0
	turned_rot["head"] = -12.0
	var turned_pos: Dictionary = turned["pos"]
	turned_pos["root"] = Vector2(0.1, -0.05)
	var turned_fk: Dictionary = RigPose.fk(st.race_frames(), turned)
	rc.apply_pose(turned_fk)
	_pose_checks(rc, tag + " dressed, turned", turned_fk, "")
	var trunk: Node2D = rc.get_node_or_null("TrunkOverFeet") as Node2D
	if trunk != null:
		var x_torso: Transform2D = turned_fk["torso"]
		var texel: Vector2 = Vector2(5.0, 9.0)
		var texel_pack: Vector2 = rc.bind_xform(trunk).origin + rc.origin() + texel
		_check(tag + " turned: TrunkOverFeet texel", _close(trunk.transform * texel, x_torso * texel_pack - rc.origin()))
	rc.apply_pose(rest_fk)

	# ---- a "pieces" garment keeps wave 1's rigid pieces
	rc.remove("chain_shirt")
	_no_orphans(rc, tag + " chain shirt off")
	var chain: Dictionary = RigLibrary.item("chain_shirt")
	chain["skin"] = "pieces"
	_check(tag + " wear a pieces garment", rc.wear("chain_shirt"))
	chain.erase("skin")
	var piece_torso: Polygon2D = rc.get_node_or_null("Item_chain_shirt__torso") as Polygon2D
	var piece_arm: Polygon2D = rc.get_node_or_null("Item_chain_shirt__upperarm_r") as Polygon2D
	_check(tag + " pieces: torso and arm pieces, bound", piece_torso != null and piece_arm != null and rc.bound_frame(piece_torso) == "torso"
		and rc.bound_frame(piece_arm) == "upperarm_r" and piece_arm.z_index == arm_z and rc.get_node_or_null("Item_chain_shirt__t0") == null)
	if piece_arm != null:
		_check(tag + " pieces: the arm piece rides the upper arm", piece_arm.transform.is_equal_approx(rc.posed_xform("upperarm_r")))
		# with the upper tier's garments, after the shirt's sleeve (layer 1), before the fore tier
		var shirt_at: int = rc.get_node("Item_peasants_stained_shirt__t1_r").get_index()
		var fore_at: int = rc.get_child_count()
		for child: Node in rc.get_children():
			if str(child.name).begins_with("SkinFore"):
				fore_at = mini(fore_at, child.get_index())
		_check(tag + " pieces: arm piece order", piece_arm.get_index() > shirt_at and piece_arm.get_index() < fore_at,
			"%d, shirt %d, fore %d" % [piece_arm.get_index(), shirt_at, fore_at])
	_no_orphans(rc, tag + " pieces")
	_bound_right(rc, tag + " pieces")
	rc.remove("chain_shirt")
	_check(tag + " wear the soft chain shirt again", rc.wear("chain_shirt") and rc.get_node_or_null("Item_chain_shirt__t0") != null
		and rc.get_node_or_null("Item_chain_shirt__torso") == null)
	_z_group(rc, tag + " chain shirt back", arm_z, body_z, torso_items, none)
	_hair_low(rc, tag + " chain shirt back", body_z)

	# ---- wear / remove while posed
	rc.remove("plate_gauntlet")
	_no_orphans(rc, tag + " gloves off")
	_check(tag + " wear a glove mid-pose", rc.wear("plate_gauntlet"))
	_no_orphans(rc, tag + " gloves on again")
	_posed_where_bound(rc, tag + " glove put on mid-pose", rest_fk)
	var gloved: Node2D = rc.get_node_or_null("Item_plate_gauntlet_l_hand") as Node2D
	_check(tag + " gloved hand put on mid-pose lies on the hand", gloved != null and gloved.transform.is_equal_approx((rc.get_node("Hand_l") as Node2D).transform))
	_check(tag + " hold a sword mid-pose", rc.wear("longsword") and rc.hand_pose("r") == "grip")
	var fist: Node2D = rc.get_node_or_null("Fist_r") as Node2D
	_check(tag + " fist bound to the hand", fist != null and rc.bound_frame(fist) == "hand_r" and fist.visible)
	_check(tag + " open hand hidden, still bound", not (rc.get_node("Hand_r") as CanvasItem).visible and rc.bound_frame(rc.get_node("Hand_r")) == "hand_r")
	_no_orphans(rc, tag + " sword")
	_bound_right(rc, tag + " sword")
	_posed_where_bound(rc, tag + " sword, fist and regloved hand mid-pose", rest_fk)
	_z_group(rc, tag + " sword", arm_z, body_z, torso_items, none)
	_hold(rc, tag)
	rc.remove("longsword")
	_check(tag + " hand reopens", rc.hand_pose("r") == "open" and (rc.get_node("Hand_r") as CanvasItem).visible)
	rc.set_hand_pose("l", "grip")
	_no_orphans(rc, tag + " forced fist")
	rc.set_hand_pose("l", "")
	_no_orphans(rc, tag + " fist released")
	_check(tag + " great helm", rc.wear("great_helm") and rc.head_enclosed())
	var head: CanvasItem = rc.get_node("Head") as CanvasItem
	_check(tag + " enclosed: Head hidden, Bare shown, HeadBox hidden", not head.visible and bare != null and bare.visible and head_box != null and not head_box.visible)
	rc.remove("great_helm")
	_check(tag + " helm off: Head back, HeadBox still hidden", head.visible and bare != null and bare.visible and head_box != null and not head_box.visible)

	# ---- toggling restores the static node set, dressed
	rc.set_animated(false)
	_check(tag + " toggled off", not rc.is_animated() and rc.bindings().is_empty() and rc.skinned_nodes().is_empty() and rc.get_node_or_null("Skel") == null)
	var sig_off: PackedStringArray = _signature(rc)
	# worn in another order by now (the gloves went off and on), so compare as sets
	sig_off.sort()
	sig_dressed.sort()
	_check(tag + " set_animated(false) restores the static node set", sig_off == sig_dressed, _first_diff(sig_off, sig_dressed))
	rc.set_animated(true)
	_no_orphans(rc, tag + " toggled on again")
	_skeleton(rc, tag + " toggled on again")
	_z_group(rc, tag + " toggled on again", arm_z, body_z, torso_items, none)
	_hair_low(rc, tag + " toggled on again", body_z)
	_at_bind(rc, tag + " toggled on again: at bind")
	_bones_at(rc, tag + " toggled on again", {}, 0.0)
	_check(tag + " toggling keeps what is worn", rc.worn().size() == OUTFIT.size(), str(rc.worn()))

	# ---- take everything off: back to the bare binding list and node set
	for item_id: String in rc.worn():
		rc.remove(item_id)
	_no_orphans(rc, tag + " undressed")
	# the two fists were built on first use and stay (hidden) for reuse
	var fists: int = 0
	for side: String in ["l", "r"]:
		if rc.get_node_or_null("Fist_" + side) != null:
			fists += 1
	_check(tag + " undressed: bindings back to the bare set", rc.bindings().size() == bare_bound + fists,
		"%d vs %d + %d" % [rc.bindings().size(), bare_bound, fists])
	_hair_low(rc, tag + " undressed", body_z)
	_check(tag + " undressed: skin back to the body's tiers", rc.skinned_nodes().size() == bare_skinned, "%d vs %d" % [rc.skinned_nodes().size(), bare_skinned])
	rc.set_animated(false)
	var sig_off_bare: PackedStringArray = _signature(rc)
	_check(tag + " bare toggle restores the static node set", sig_off_bare == sig_bare, _first_diff(sig_off_bare, sig_bare))
	rc.clear()
	_check(tag + " clear drops every binding and all skin data", rc.bindings().is_empty() and rc.skinned_nodes().is_empty() and rc.get_child_count() == 0)
	_drop(rc)
	_drop(st)


func _first_diff(a: PackedStringArray, b: PackedStringArray) -> String:
	if a.size() != b.size():
		return "%d nodes vs %d" % [a.size(), b.size()]
	for i: int in a.size():
		if a[i] != b[i]:
			return "%s  vs  %s" % [a[i], b[i]]
	return ""


func _all_identity(xforms: Dictionary) -> bool:
	if xforms.is_empty():
		return false
	for k: Variant in xforms.keys():
		var x: Transform2D = xforms[k]
		# float noise only: a pack corner must not move by a hundredth of a pixel
		for probe: Vector2 in [Vector2.ZERO, Vector2(1024.0, 600.0)]:
			if (x * probe).distance_to(probe) > 0.01:
				return false
	return true


func _bound_right(rc: RigCharacter, tag: String) -> void:
	for b: Dictionary in rc.bindings():
		var node: Node2D = b["node"]
		var want: String = _want_frame(node)
		_check("%s: %s bound to %s" % [tag, node.name, want], str(b["frame"]) == want, "is %s" % [b["frame"]])
		_check("%s: %s frame is posed" % [tag, node.name], RigPose.POSED.has(str(b["frame"])))


## Node-space version of a pack-space transform.
## The pack's bind shoulder joints in the character's node space (RigSkin.joints).
func _node_joints(rc: RigCharacter) -> PackedVector2Array:
	var race: Dictionary = RigLibrary.race(rc.race_id, rc.variant)
	var frames: Dictionary = race.get("frames", {})
	var j: PackedVector2Array = RigSkin.joints(frames)
	for i: int in j.size():
		j[i] -= rc.origin()
	return j


func _node_space(x: Transform2D, origin: Vector2) -> Transform2D:
	return Transform2D(Vector2(1.0, 0.0), Vector2(0.0, 1.0), -origin) * x * Transform2D(Vector2(1.0, 0.0), Vector2(0.0, 1.0), origin)


func _close(a: Vector2, b: Vector2) -> bool:
	return a.distance_to(b) <= TOL


## Every bound node sits at pose * bind for the pose last applied.
func _posed_where_bound(rc: RigCharacter, tag: String, fk: Dictionary) -> void:
	var off: PackedStringArray = PackedStringArray()
	for b: Dictionary in rc.bindings():
		var node: Node2D = b["node"]
		var x: Transform2D = fk[str(b["frame"])]
		var want: Transform2D = _node_space(x, rc.origin()) * rc.bind_xform(node)
		if not (_close(node.transform.origin, want.origin) and _close(node.transform.x, want.x) and _close(node.transform.y, want.y)):
			off.append(str(node.name))
	_check(tag + ": every node at pose * bind", off.is_empty(), str(off))


func _pose_checks(rc: RigCharacter, tag: String, fk: Dictionary, pose_name: String) -> void:
	var origin: Vector2 = rc.origin()
	_posed_where_bound(rc, tag, fk)
	_bones_at(rc, tag, fk, TOL)
	_skin_arrays(rc, tag, fk, pose_name)
	# the forearm bone: computed straight from RigPose, without going through the rig
	var fore: Bone2D = rc.get_node("Skel/forearm_r") as Bone2D
	var x_fore: Transform2D = fk["forearm_r"]
	var want_origin: Vector2 = x_fore * origin - origin          # where the node's own (0, 0) goes
	_check(tag + ": forearm_r bone origin", _close(fore.transform.origin, want_origin), "%s vs %s" % [fore.transform.origin, want_origin])
	_check(tag + ": forearm_r bone moved", fore.transform.origin.length() > 1.0 and not fore.transform.is_equal_approx(Transform2D.IDENTITY))
	# the joints stay attached: both bones of a joint agree on where it is
	var frames: Dictionary = rc.race_frames()
	var fore_frame: Dictionary = frames["forearm_r"]
	var elbow: Vector2 = RigFit._v(fore_frame["o"]) - origin
	var upper: Bone2D = rc.get_node("Skel/upperarm_r") as Bone2D
	_check(tag + ": elbow attached", _close(fore.transform * elbow, upper.transform * elbow))
	var hand_frame: Dictionary = frames["hand_r"]
	var wrist: Vector2 = RigFit._v(hand_frame["o"]) - origin
	var hand_bone: Bone2D = rc.get_node("Skel/hand_r") as Bone2D
	_check(tag + ": wrist attached", _close(hand_bone.transform * wrist, fore.transform * wrist))
	# the open hand (a rigid cut-out) and the skin under it move as one
	_check(tag + ": Hand_r rides the hand bone", (rc.get_node("Hand_r") as Node2D).transform.is_equal_approx(hand_bone.transform))
	# a sprite composes with its own offset: the head's pivot stays on the posed head joint
	var head: Node2D = rc.get_node("Head") as Node2D
	var x_head: Transform2D = fk["head"]
	var head_px: Vector2 = Vector2(7.0, 11.0)                      # a texel of head.png
	if head is Sprite2D:
		var head_pack: Vector2 = rc.bind_xform(head).origin + origin + head_px
		_check(tag + ": Head sprite texel", _close(head.transform * head_px, x_head * head_pack - origin))
	else:
		# a pack with low hair (skin.py low_hair): the head is a polygon in node space, cut round HairLow
		var head_at: Vector2 = origin + Vector2(40.0, -60.0)          # a pack point
		_check(tag + ": Head polygon follows the head frame", head is Polygon2D and _close(head.transform * (head_at - origin), x_head * head_at - origin))
		var low_node: Node2D = rc.get_node_or_null("HairLow") as Node2D
		_check(tag + ": HairLow follows the torso", low_node != null and _close(low_node.transform * (head_at - origin), (fk["torso"] as Transform2D) * head_at - origin))
	var x_torso: Transform2D = fk["torso"]
	_check(tag + ": Body follows the torso", _close((rc.get_node("Body") as Node2D).transform.origin, x_torso * origin - origin))
	# accessors
	var x_hand: Transform2D = fk["hand_r"]
	var hand_node: Transform2D = _node_space(x_hand, origin)
	_check(tag + ": posed_xform(hand_r)", rc.posed_xform("hand_r").is_equal_approx(hand_node))
	_check(tag + ": posed_xform resolves grip_r and palm_r", rc.posed_xform("grip_r") == rc.posed_xform("hand_r") and rc.posed_xform("palm_r") == rc.posed_xform("hand_r"))
	_check(tag + ": posed_xform resolves wrist_l and back", rc.posed_xform("wrist_l") == rc.posed_xform("forearm_l") and rc.posed_xform("back") == rc.posed_xform("torso"))
	_check(tag + ": Hand_r is where posed_xform says", (rc.get_node("Hand_r") as Node2D).transform.is_equal_approx(rc.posed_xform("hand_r")))
	var cuff: Node2D = rc.get_node_or_null("Item_plate_gauntlet_r_cuff") as Node2D
	if cuff != null:
		_check(tag + ": glove cuff rides the forearm", cuff.transform.is_equal_approx(fore.transform))
	var plate: Node2D = rc.get_node_or_null("Item_breastplate__t0") as Node2D
	if plate != null:
		_check(tag + ": the rigid garment rides the torso", plate.transform.is_equal_approx((rc.get_node("Body") as Node2D).transform))
	var sleeve: Polygon2D = rc.get_node_or_null("Item_peasants_stained_shirt__t1_r") as Polygon2D
	if sleeve != null:
		_check(tag + ": a skinned sleeve keeps an identity node transform", sleeve.transform == Transform2D.IDENTITY)


func _tri_area(poly: Polygon2D) -> float:
	var pts: PackedVector2Array = poly.polygon
	var a: float = 0.0
	for q: Variant in poly.polygons:
		var idx: PackedInt32Array = q
		a += absf((pts[idx[1]] - pts[idx[0]]).cross(pts[idx[2]] - pts[idx[0]])) * 0.5
	return a


## The tiers of a soft garment against the static rig's one mesh: together they cover
## what the static mesh covers (the subdivided mesh only drops sub-cells off the art),
## with the same texture, and every tier has weights.
func _garment_cover(rc: RigCharacter, st: RigCharacter, tag: String, item_id: String) -> void:
	var whole: Polygon2D = st.get_node_or_null("Item_" + item_id) as Polygon2D
	_check("%s %s static mesh" % [tag, item_id], whole != null)
	if whole == null:
		return
	var total: float = 0.0
	var pieces: Array = rc.item_nodes(item_id)
	_check("%s %s has a trunk tier and two sleeves" % [tag, item_id], pieces.size() >= 3 and pieces.size() <= 5, str(pieces.size()))
	var all_on_torso: bool = true
	var lo: Vector2 = Vector2(INF, INF)
	var hi: Vector2 = Vector2(-INF, -INF)
	for n: Variant in pieces:
		var piece: Polygon2D = n
		var bind: Dictionary = rc.skin_bind(piece)
		_check("%s %s is skinned with the item's texture" % [tag, piece.name], not bind.is_empty() and piece.texture == whole.texture and piece.polygons.size() > 0)
		if bind.is_empty():
			continue
		var verts: PackedVector2Array = bind["verts"]
		var w: PackedFloat32Array = bind["w"]
		var holder: Polygon2D = Polygon2D.new()
		holder.polygon = verts
		holder.polygons = piece.polygons
		total += _tri_area(holder)
		holder.free()
		for i: int in verts.size():
			lo = lo.min(verts[i])
			hi = hi.max(verts[i])
			if w[i * 4] != 1.0:
				all_on_torso = false
	var want: float = _tri_area(whole)
	_check("%s %s tiers cover the static mesh" % [tag, item_id], total <= want * 1.001 and total >= want * 0.85, "%.0f vs %.0f px2" % [total, want])
	var w_lo: Vector2 = Vector2(INF, INF)
	var w_hi: Vector2 = Vector2(-INF, -INF)
	for p: Vector2 in whole.polygon:
		w_lo = w_lo.min(p)
		w_hi = w_hi.max(p)
	_check("%s %s bind mesh lies where the static mesh does" % [tag, item_id], lo.distance_to(w_lo) < 0.01 and hi.distance_to(w_hi) <= 20.0, "%s..%s vs %s..%s" % [lo, hi, w_lo, w_hi])
	_check("%s %s has arm weights" % [tag, item_id], not all_on_torso)


# ------------------------------------------------------------------------ 12. cpu

func _cpu(race: String) -> void:
	var tag: String = race + " cpu"
	RigCharacter.skin_mode = "cpu"
	var rc: RigCharacter = _new_rig(race, "default", true)
	RigCharacter.skin_mode = "bones"
	_check(tag + ": no skeleton", rc.get_node_or_null("Skel") == null)
	var no_bones: bool = true
	for poly: Polygon2D in rc.skinned_nodes():
		if poly.get_bone_count() != 0 or not poly.skeleton.is_empty():
			no_bones = false
	_check(tag + ": polygons carry no bones", no_bones and rc.skinned_nodes().size() >= 5)
	_no_orphans(rc, tag)
	var rest_fk: Dictionary = RigPose.fk(rc.race_frames(), fx_poses["rest"])
	var hit_fk: Dictionary = RigPose.fk(rc.race_frames(), fx_poses["swing_hit"])
	rc.apply_pose(rest_fk)
	_skin_arrays(rc, tag + " rest", rest_fk, "rest")
	var moved: float = 0.0
	var fore: Polygon2D = rc.get_node("SkinFore_r") as Polygon2D
	var fore_bind: PackedVector2Array = rc.skin_bind(fore)["verts"]
	for i: int in fore_bind.size():
		moved = maxf(moved, fore.polygon[i].distance_to(fore_bind[i]))
	_check(tag + ": the forearm's vertices moved", moved > 20.0, "%.2f px" % moved)
	# a garment put on mid-pose is deformed at once, to the reference's vertices
	_check(tag + ": wear a shirt mid-pose", rc.wear("peasants_stained_shirt") and rc.wear("dark_robes") and rc.wear("breastplate"))
	_skin_arrays(rc, tag + " dressed mid-pose", rest_fk, "rest")
	rc.apply_pose(hit_fk)
	_skin_arrays(rc, tag + " swing hit", hit_fk, "swing_hit")
	_posed_where_bound(rc, tag + " swing hit", hit_fk)
	rc.apply_pose({})
	var off: PackedStringArray = PackedStringArray()
	for poly: Polygon2D in rc.skinned_nodes():
		var bind: PackedVector2Array = rc.skin_bind(poly)["verts"]
		for i: int in bind.size():
			if poly.polygon[i].distance_to(bind[i]) > 1e-4:
				off.append(str(poly.name))
				break
	_check(tag + ": the empty pose restores the bind vertices", off.is_empty(), str(off))
	_at_bind(rc, tag + ": rigid nodes at bind")
	rc.set_animated(false)
	_check(tag + ": toggled off", rc.skinned_nodes().is_empty())
	_drop(rc)
	# a character built in bones mode afterwards has its skeleton again
	var again: RigCharacter = _new_rig(race, "default", true)
	_check(tag + ": the next character is in bones mode", again.get_node_or_null("Skel") != null)
	_drop(again)


# ------------------------------------------------------------------- 13. no block

func _no_block() -> void:
	var data: Dictionary = RigLibrary.race("elf", "default")
	var blk: Variant = data.get(RigSkin.KEY)
	data.erase(RigSkin.KEY)
	var rc: RigCharacter = _new_rig("elf", "default", true)
	data[RigSkin.KEY] = blk
	_check("no block: animated, no skeleton, no skin polygons", rc.is_animated() and rc.get_node_or_null("Skel") == null and rc.skinned_nodes().is_empty()
		and rc.get_node_or_null("SkinTrunk") == null)
	var body: Polygon2D = rc.get_node_or_null("Body") as Polygon2D
	var frames: Dictionary = rc.race_frames()
	var upper: Dictionary = frames["upperarm_r"]
	var mid: Vector2 = RigFit._v(upper["o"]) + RigFit._v(upper["ax"]) * (float(upper["lx"]) * 0.5) - rc.origin()
	var bare: Polygon2D = rc.get_node_or_null("Bare") as Polygon2D
	_check("no block: the arm stays on the body", body != null and (_in_quads(body, mid) or (bare != null and _in_quads(bare, mid))))
	_check("no block: a shirt falls back to rigid pieces", rc.wear("peasants_stained_shirt") and rc.get_node_or_null("Item_peasants_stained_shirt__torso") != null
		and rc.get_node_or_null("Item_peasants_stained_shirt__t0") == null)
	rc.apply_pose(RigPose.fk(frames, RigClips.rest()))
	_check("no block: the hand still follows its frame", (rc.get_node("Hand_r") as Node2D).transform.is_equal_approx(rc.posed_xform("hand_r")))
	_drop(rc)
	var ok: RigCharacter = _new_rig("elf", "default", true)
	_check("no block: the pack skins again once the block is back", ok.get_node_or_null("Skel") != null and ok.skinned_nodes().size() >= 5)
	_drop(ok)


func _hold(rc: RigCharacter, tag: String) -> void:
	var hf: Dictionary = rc.held_frame("longsword", "r")
	var hp: Dictionary = rc.hold_pose("r", "longsword")
	_check(tag + " hold_pose keys", hp.has("position") and hp.has("direction") and hp.has("hold_offset_px"))
	if hp.has("position") and not hf.is_empty():
		var pos: Vector2 = hp["position"]
		var dir: Vector2 = hp["direction"]
		var hf_pos: Vector2 = hf["position"]
		_check(tag + " hold_pose(item) is held_frame", pos.is_equal_approx(hf_pos) and dir.is_equal_approx(Vector2.from_angle(float(hf["rotation"]))))
		var item: Dictionary = RigLibrary.item("longsword")
		var hold: Dictionary = item["hold"]
		var frames: Dictionary = rc.race_frames()
		var grip_frame: Dictionary = frames["grip_r"]
		var want_px: float = float(hold["offset"]) * rc.held_scale() * float(grip_frame["lx"])
		_check(tag + " hold_offset_px is pack px", absf(float(hp["hold_offset_px"]) - want_px) <= 0.01 and want_px > 0.0,
			"%.3f vs %.3f" % [float(hp["hold_offset_px"]), want_px])
		# bind pose, whatever pose is applied
		var item_node: Polygon2D = rc.get_node_or_null("Item_longsword_r") as Polygon2D
		_check(tag + " held item bound to the hand", item_node != null and rc.bound_frame(item_node) == "hand_r")
	var dflt: Dictionary = rc.hold_pose("l")
	_check(tag + " default hold_pose keys", dflt.has("position") and dflt.has("direction") and dflt.has("hold_offset_px"))
	if dflt.has("position"):
		var dpos: Vector2 = dflt["position"]
		var ddir: Vector2 = dflt["direction"]
		var skel: Dictionary = RigLibrary.skeleton()
		var centre: Vector2 = RigFit.hold_centre(skel, RigLibrary.race(rc.race_id, rc.variant), "l", true) - rc.origin()
		_check(tag + " default hold is the hold centre, offset 0", dpos.is_equal_approx(centre) and float(dflt["hold_offset_px"]) == 0.0)
		var frames_l: Dictionary = rc.race_frames()
		var palm: Dictionary = frames_l["palm_l"]
		var ax: Vector2 = RigFit._v(palm["ax"])
		var angle: float = rad_to_deg(acos(clampf(ddir.dot(ax), -1.0, 1.0)))
		_check(tag + " default hold is the sword angle from the forearm", absf(ddir.length() - 1.0) < 1e-4 and absf(angle - 60.0) < 0.05, "%.2f deg" % angle)
		# toward the character's front, like an item pack's hold on that side
		var pack_item: Dictionary = RigFit.hold_frame_at({}, skel, RigLibrary.race(rc.race_id, rc.variant), "l", 60.0)
		_check(tag + " default hold direction matches RigFit.hold_frame_at", ddir.is_equal_approx(RigFit._v(pack_item["ax"])))
	_check(tag + " hold_pose for a pack-less item falls back", rc.hold_pose("r", "no_such_item").has("position"))
