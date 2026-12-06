extends Node2D
# Rig2 animated-mode gate (docs/design/rig2_animation.md sections 2, 7, 8 and 10).
# Headless-safe: reads node state (names, z, tree order, transforms, polygons), no pixels.
#  1. DATA     "anim" is a derived key; a re-skin variant inherits the arm parts.
#  2. CELLS    RigFit.skin_cells on hand-made weights (largest mean, second above 0.25).
#  3. NODES    per race, bare and dressed: the animated node set exists, HeadBox is
#              hidden and Bare shown, the arms are out of Body and Bare, nothing is
#              top_level, light_mask stays 1, no Area2D.
#  4. BINDING  every visible CanvasItem child is bound, and to the right posed frame.
#  5. Z ORDER  the arm group shares one z and is in the tree order of section 7.
#  6. IDENTITY apply_pose({}) and apply_pose(identity per frame) leave every node
#              EXACTLY at bind; apply_pose(fk(zero)) within float noise of it.
#  7. POSE     apply_pose(fk(rest)) puts Arm_fore_r, a sprite (Head), a garment piece
#              and a glove cuff where RigPose says; posed_xform resolves grip_r.
#  8. GARMENT  the pieces of a split garment keep every triangle of the static mesh
#              at least once, on the static mesh's vertices.
#  9. WEAR     wear / remove / hand-pose changes leave no orphan bindings; a node put
#              on mid-pose takes the pose at once; enclosing headwear still hides Head.
# 10. TOGGLE   set_animated(false) restores exactly the static node set.
# 11. HOLD     hold_pose with and without an item pack.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_posed_test.tscn
# Prints `PASS rig2_posed_test checks=<n>` or `FAIL ...`; exit code 1 on failure.
# orc and human; orc/ashen inherits its parts; naga_male has an OverGarment overlay;
# mephistkin_female's head box reaches over its arms (they must leave Bare too)
const CASES: Array = [["orc", "default"], ["human", "default"], ["orc", "ashen"], ["naga_male", "default"],
	["mephistkin_female", "default"]]
const OUTFIT: Array[String] = ["nobles_blouse", "chain_shirt", "plate_gauntlet", "leather_boot", "kettle_helm", "red_cape"]
const ARM_GROUP: Array[String] = ["Joint_shoulder_l", "Joint_shoulder_r", "Joint_elbow_l", "Joint_elbow_r",
	"Arm_upper_l", "Arm_upper_r", "Arm_fore_l", "Arm_fore_r"]
const ARM_FRAMES: Dictionary = {"Joint_shoulder_": "shoulder_", "Joint_elbow_": "elbow_", "Arm_upper_": "upperarm_",
	"Arm_fore_": "forearm_", "Hand_": "hand_", "Foot_": "foot_", "Fist_": "hand_"}
const TORSO_NODES: Array[String] = ["Body", "HeadBox", "Bare", "TrunkOverFeet", "OverGarment"]
const TOL: float = 0.002
const MIN_CHECKS: int = 1900

var fails: int = 0
var checks: int = 0
var arms_in_head_box: int = 0      # arm cut-outs whose probe point lies inside the head box


func _check(what: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 40:
			print("FAIL %s %s" % [what, detail])


func _ready() -> void:
	_data()
	_cells()
	for c: Array in CASES:
		_case(str(c[0]), str(c[1]))
	_check("an arm under the head box was tested", arms_in_head_box >= 2, "%d" % arms_in_head_box)
	# a GDScript runtime error aborts only the function it happens in, so a crashed
	# section would otherwise pass silently: assert the check count
	_check("check count", checks >= MIN_CHECKS, "only %d checks ran, need %d" % [checks, MIN_CHECKS])
	if fails > 0:
		print("FAIL rig2_posed_test checks=%d failures=%d" % [checks, fails])
	else:
		print("PASS rig2_posed_test checks=%d" % checks)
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


# ------------------------------------------------------------------------ 1. data

func _data() -> void:
	_check("anim is a derived key", RigLibrary.DERIVED_KEYS.has("anim"))
	var ashen: Dictionary = RigLibrary.race("orc", "ashen")
	var raw: Variant = JSON.parse_string(FileAccess.get_file_as_string(RigLibrary.race_dir("orc", "ashen") + "/race.json"))
	var raw_d: Dictionary = raw
	_check("orc/ashen is a re-skin (no labels, parts or anim of its own)", raw_d.has("inherits") and not raw_d.has("labels")
		and not raw_d.has("parts") and not raw_d.has("anim"))
	_check("orc/ashen inherits the arm parts", RigFit.arm_parts_ok(ashen) and ashen.has("anim"))
	var parent: Dictionary = RigLibrary.race("orc", "default")
	var a_parts: Dictionary = ashen.get("parts", {})
	var p_parts: Dictionary = parent.get("parts", {})
	_check("orc/ashen arm parts are the parent's", str(a_parts.get("upperarm_r")) == str(p_parts.get("upperarm_r")))
	# a new build (own labels) must not take the parent's anim block
	var merged: Dictionary = RigLibrary.merge_variant({"anim": {"version": 1}, "frames": {}}, {"labels": "labels.png"})
	_check("own labels drop the parent's anim", not merged.has("anim"))
	_check("no arm parts on an empty pack", not RigFit.arm_parts_ok({}))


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


## The posed frame a node must be bound to, from its name and tags.
func _want_frame(node: Node) -> String:
	var n: String = str(node.name)
	if TORSO_NODES.has(n):
		return "torso"
	if n == "Head":
		return "head"
	for prefix: String in ARM_FRAMES.keys():
		if n.begins_with(prefix):
			return str(ARM_FRAMES[prefix]) + n.right(1)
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
		return part            # a split piece is tagged with its frame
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


## The middle of the longest run of a stored cut-out, in node space.
func _run_centre(part: Dictionary, origin: Vector2) -> Vector2:
	var s: float = float(part["step"])
	var best: Array = []
	var runs: Array = part["runs"]
	for run: Array in runs:
		if best.is_empty() or float(run[2]) - float(run[1]) > float(best[2]) - float(best[1]):
			best = run
	return Vector2((float(best[1]) + float(best[2])) * 0.5 * s, (float(best[0]) + 0.5) * s) - origin


func _tri_keys(polys: Array) -> Dictionary:
	var out: Dictionary = {}
	for t: Variant in polys:
		var idx: PackedInt32Array = t
		out["%d,%d,%d" % [idx[0], idx[1], idx[2]]] = true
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
	for child: Node in rc.get_children():
		if child is CanvasItem:
			var ci: CanvasItem = child
			if ci.visible and rc.bound_frame(child) == "":
				unbound.append(str(child.name))
	_check(tag + ": every visible child is bound", unbound.is_empty(), "unbound: %s" % [unbound])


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


# --------------------------------------------------------------------- one race

func _case(race: String, variant: String) -> void:
	var tag: String = "%s/%s" % [race, variant]
	var data: Dictionary = RigLibrary.race(race, variant)
	_check(tag + " pack", not data.is_empty() and RigFit.arm_parts_ok(data))
	if data.is_empty():
		return
	var skel: Dictionary = RigLibrary.skeleton()
	var layers: Dictionary = skel["body_layers"]
	var arm_z: int = int(layers["arms_over_garments"])
	var overlays: Dictionary = data.get("overlays", {})
	var parts: Dictionary = data["parts"]

	# ---- static mode first: nothing of animated mode leaks into it
	var st: RigCharacter = _new_rig(race, variant, false)
	_check(tag + " static: not animated", not st.is_animated() and st.bindings().is_empty())
	for n: String in ARM_GROUP:
		_check(tag + " static: no " + n, st.get_node_or_null(n) == null)
	var st_bare: Array[Transform2D] = []
	for child: Node in st.get_children():
		var c2: Node2D = child as Node2D
		st_bare.append(c2.transform)
	var zero_fk: Dictionary = RigPose.fk(st.race_frames(), RigPose.zero_sample())
	var rest_fk: Dictionary = RigPose.fk(st.race_frames(), RigClips.rest())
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
	var expect: Array[String] = ["Body", "Head", "Foot_l", "Foot_r", "Hand_l", "Hand_r"]
	expect.append_array(ARM_GROUP)
	if overlays.has("bare"):
		expect.append("HeadBox")
		expect.append("Bare")
	if overlays.has("trunk"):
		expect.append("TrunkOverFeet")
	if overlays.has("over"):
		expect.append("OverGarment")
	for n: String in expect:
		_check(tag + " has " + n, rc.get_node_or_null(n) != null)
	_check(tag + " node count (bare)", rc.get_child_count() == expect.size(), "%d vs %d: %s" % [rc.get_child_count(), expect.size(), _names(rc)])
	var head_box: CanvasItem = rc.get_node_or_null("HeadBox") as CanvasItem
	var bare: Polygon2D = rc.get_node_or_null("Bare") as Polygon2D
	_check(tag + " HeadBox hidden, Bare shown", head_box != null and bare != null and not head_box.visible and bare.visible)
	var body: Polygon2D = rc.get_node_or_null("Body") as Polygon2D
	_check(tag + " Body is a polygon", body != null)
	for side: String in ["l", "r"]:
		for pair: Array in [["Arm_upper_", "upperarm_"], ["Arm_fore_", "forearm_"]]:
			var part_name: String = str(pair[1]) + side
			var part: Dictionary = parts[part_name]
			var p: Vector2 = _run_centre(part, origin)
			var arm: Polygon2D = rc.get_node_or_null(str(pair[0]) + side) as Polygon2D
			_check("%s %s draws its part" % [tag, part_name], arm != null and _in_quads(arm, p))
			_check("%s %s is cut out of Body" % [tag, part_name], body != null and not _in_quads(body, p))
			_check("%s %s is cut out of Bare" % [tag, part_name], bare != null and not _in_quads(bare, p))
			if RigFit.head_box(data).has_point(p + origin):
				arms_in_head_box += 1
			if arm != null:
				_check("%s %s uses the body painting" % [tag, part_name], arm.texture == body.texture and arm.uv.size() == arm.polygon.size())
		for joint: String in ["shoulder_", "elbow_"]:
			var jp: Polygon2D = rc.get_node_or_null("Joint_" + joint + side) as Polygon2D
			var child_frame: Dictionary = frames[("upperarm_" if joint == "shoulder_" else "forearm_") + side]
			var jpos: Vector2 = RigFit._v(child_frame["o"]) - origin
			_check("%s Joint_%s%s covers its joint" % [tag, joint, side], jp != null and _in_quads(jp, jpos))
			_check("%s Joint_%s%s leaves the trunk in Body" % [tag, joint, side], body != null and (_in_quads(body, jpos) or _in_quads(rc.get_node("Arm_upper_" + side) as Polygon2D, jpos)
				or _in_quads(rc.get_node("Arm_fore_" + side) as Polygon2D, jpos) or (bare != null and _in_quads(bare, jpos))))
	if bare != null:
		var box: Rect2 = RigFit.head_box(data)
		var uv_ok: bool = true
		for i: int in bare.polygon.size():
			if not (bare.uv[i] + box.position - origin).is_equal_approx(bare.polygon[i]):
				uv_ok = false
		_check(tag + " Bare uv is laid on the head box", uv_ok and bare.polygon.size() >= 4)
	_check(tag + " open hands are in the arm z", (rc.get_node("Hand_l") as Node2D).z_index == arm_z and (rc.get_node("Hand_r") as Node2D).z_index == arm_z)
	_check(tag + " body z", body != null and body.z_index == int(layers["body"]) and (rc.get_node("Foot_l") as Node2D).z_index == int(layers["body"]))
	_no_orphans(rc, tag + " bare")
	_bound_right(rc, tag + " bare")
	_z_group(rc, tag + " bare", arm_z, [])
	_hygiene(rc, tag + " bare")
	var bare_bound: int = rc.bindings().size()

	# identity and empty poses leave every node exactly at bind
	_check(tag + " fk(zero) is the identity", _all_identity(zero_fk))
	var ident: Dictionary = {}
	for f: String in RigPose.POSED:
		ident[f] = Transform2D.IDENTITY
	rc.apply_pose(rest_fk)
	rc.apply_pose({})
	_at_bind(rc, tag + " bare: empty pose is exactly bind")
	rc.apply_pose(rest_fk)
	rc.apply_pose(ident)
	_at_bind(rc, tag + " bare: identity pose is exactly bind")
	rc.apply_pose(zero_fk)
	_at_bind(rc, tag + " bare: fk(zero) is bind", TOL)
	_check(tag + " posed_xform is identity at bind", rc.posed_xform("forearm_r") == Transform2D.IDENTITY and rc.posed_xform("grip_l") == Transform2D.IDENTITY)

	# a known pose
	rc.apply_pose(rest_fk)
	_pose_checks(rc, tag + " bare", rest_fk)
	rc.apply_pose(ident)
	_at_bind(rc, tag + " bare: back to bind")

	# ---- animated, dressed
	for item_id: String in OUTFIT:
		_check("%s wear %s" % [tag, item_id], rc.wear(item_id))
	_no_orphans(rc, tag + " dressed")
	_bound_right(rc, tag + " dressed")
	_hygiene(rc, tag + " dressed")
	_check(tag + " no unsplit garment node", rc.get_node_or_null("Item_chain_shirt") == null and rc.get_node_or_null("Item_nobles_blouse") == null)
	var sleeves: Array[String] = []
	for item_id: String in ["nobles_blouse", "chain_shirt"]:
		var item: Dictionary = RigLibrary.item(item_id)
		var slot: Dictionary = RigFit.slot_def(item, skel)
		var torso_piece: Polygon2D = rc.get_node_or_null("Item_%s__torso" % item_id) as Polygon2D
		_check("%s %s torso piece keeps the slot z" % [tag, item_id], torso_piece != null and torso_piece.z_index == int(slot["z"]) + int(item.get("layer", 1)) - 1)
		for frame: String in ["upperarm_l", "upperarm_r"]:
			var piece: Polygon2D = rc.get_node_or_null("Item_%s__%s" % [item_id, frame]) as Polygon2D
			_check("%s %s piece %s in the arm z" % [tag, item_id, frame], piece != null and piece.z_index == arm_z)
			sleeves.append("Item_%s__%s" % [item_id, frame])
		_garment_cover(rc, st, tag, item_id)
	_z_group(rc, tag + " dressed", arm_z, sleeves)
	_check(tag + " gloves: hand, back, cuff per side", rc.item_nodes("plate_gauntlet").size() == 6, str(rc.item_nodes("plate_gauntlet").size()))
	_check(tag + " helm on the head", rc.bound_frame(rc.get_node_or_null("Item_kettle_helm")) == "head")
	_check(tag + " boots on the feet", rc.bound_frame(rc.get_node_or_null("Item_leather_boot_l")) == "foot_l" and rc.bound_frame(rc.get_node_or_null("Item_leather_boot_r")) == "foot_r")
	_check(tag + " cape and mantle on the torso", rc.bound_frame(rc.get_node_or_null("Item_red_cape")) == "torso" and rc.bound_frame(rc.get_node_or_null("Item_red_cape_over")) == "torso")
	_check(tag + " boots hide the bare feet", not (rc.get_node("Foot_l") as CanvasItem).visible and rc.feet_enclosed())
	rc.apply_pose({})
	_at_bind(rc, tag + " dressed: empty pose is exactly bind")
	rc.apply_pose(rest_fk)
	rc.apply_pose(ident)
	_at_bind(rc, tag + " dressed: identity pose is exactly bind")
	rc.apply_pose(zero_fk)
	_at_bind(rc, tag + " dressed: fk(zero) is bind", TOL)
	rc.apply_pose(rest_fk)
	_pose_checks(rc, tag + " dressed", rest_fk)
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
	_pose_checks(rc, tag + " dressed, turned", turned_fk)
	var trunk: Node2D = rc.get_node_or_null("TrunkOverFeet") as Node2D
	if trunk != null:
		var x_torso: Transform2D = turned_fk["torso"]
		var texel: Vector2 = Vector2(5.0, 9.0)
		var texel_pack: Vector2 = rc.bind_xform(trunk).origin + rc.origin() + texel
		_check(tag + " turned: TrunkOverFeet texel", _close(trunk.transform * texel, x_torso * texel_pack - rc.origin()))
	rc.apply_pose(rest_fk)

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
	_z_group(rc, tag + " sword", arm_z, sleeves)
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
	_check(tag + " toggled off", not rc.is_animated() and rc.bindings().is_empty())
	var sig_off: PackedStringArray = _signature(rc)
	# worn in another order by now (the gloves went off and on), so compare as sets
	sig_off.sort()
	sig_dressed.sort()
	_check(tag + " set_animated(false) restores the static node set", sig_off == sig_dressed, _first_diff(sig_off, sig_dressed))
	rc.set_animated(true)
	_no_orphans(rc, tag + " toggled on again")
	_z_group(rc, tag + " toggled on again", arm_z, sleeves)
	_at_bind(rc, tag + " toggled on again: at bind")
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
	_check(tag + " undressed: bindings match children", rc.bindings().size() == rc.get_child_count())
	rc.set_animated(false)
	var sig_off_bare: PackedStringArray = _signature(rc)
	_check(tag + " bare toggle restores the static node set", sig_off_bare == sig_bare, _first_diff(sig_off_bare, sig_bare))
	rc.clear()
	_check(tag + " clear drops every binding", rc.bindings().is_empty())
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


## The arm group: every node in the arm z, in tree order, must be exactly this list.
func _z_group(rc: RigCharacter, tag: String, arm_z: int, sleeves: Array[String]) -> void:
	var want: Array[String] = []
	if rc.get_node_or_null("OverGarment") != null:
		want.append("OverGarment")
	want.append_array(ARM_GROUP)
	want.append_array(sleeves)
	want.append("Hand_l")
	want.append("Hand_r")
	var got: Array[String] = []
	for child: Node in rc.get_children():
		var n2: Node2D = child as Node2D
		if n2.z_index == arm_z:
			got.append(str(child.name))
	_check(tag + ": arm group order", str(got) == str(want), "%s  vs  %s" % [got, want])


func _hygiene(rc: RigCharacter, tag: String) -> void:
	var bad: PackedStringArray = PackedStringArray()
	for child: Node in rc.get_children():
		if not (child is CanvasItem) or child is Area2D or child.get_child_count() > 0:
			bad.append(str(child.name))
			continue
		var ci: CanvasItem = child
		var n2: Node2D = child as Node2D
		if ci.top_level or ci.light_mask != 1 or n2 == null or not n2.z_as_relative or n2.z_index < -4 or n2.z_index > 23:
			bad.append(str(child.name))
	_check(tag + ": flat, light_mask 1, not top_level, z in -4..23", bad.is_empty(), str(bad))


## Node-space version of a pack-space transform.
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


func _pose_checks(rc: RigCharacter, tag: String, fk: Dictionary) -> void:
	var origin: Vector2 = rc.origin()
	_posed_where_bound(rc, tag, fk)
	# Arm_fore_r: computed straight from RigPose, without going through the rig
	var fore: Polygon2D = rc.get_node("Arm_fore_r") as Polygon2D
	var x_fore: Transform2D = fk["forearm_r"]
	var want_origin: Vector2 = x_fore * origin - origin          # where the node's own (0, 0) goes
	_check(tag + ": Arm_fore_r transform origin", _close(fore.transform.origin, want_origin), "%s vs %s" % [fore.transform.origin, want_origin])
	_check(tag + ": Arm_fore_r moved", fore.transform.origin.length() > 1.0 and not fore.transform.is_equal_approx(Transform2D.IDENTITY))
	var worst: float = 0.0
	for i: int in mini(fore.polygon.size(), 40):
		var p: Vector2 = fore.polygon[i]
		worst = maxf(worst, (fore.transform * p).distance_to(x_fore * (p + origin) - origin))
	_check(tag + ": Arm_fore_r vertices", worst <= TOL, "worst %.5f px" % worst)
	# the elbow stays attached: the forearm's joint is where the upper arm carries it
	var frames: Dictionary = rc.race_frames()
	var fore_frame: Dictionary = frames["forearm_r"]
	var elbow: Vector2 = RigFit._v(fore_frame["o"]) - origin
	var upper: Node2D = rc.get_node("Arm_upper_r") as Node2D
	var patch: Node2D = rc.get_node("Joint_elbow_r") as Node2D
	_check(tag + ": elbow attached", _close(fore.transform * elbow, upper.transform * elbow) and _close(patch.transform * elbow, fore.transform * elbow))
	# a sprite composes with its own offset: the head's pivot stays on the posed head joint
	var head: Sprite2D = rc.get_node("Head") as Sprite2D
	var x_head: Transform2D = fk["head"]
	var head_px: Vector2 = Vector2(7.0, 11.0)                      # a texel of head.png
	var head_pack: Vector2 = rc.bind_xform(head).origin + origin + head_px
	_check(tag + ": Head sprite texel", _close(head.transform * head_px, x_head * head_pack - origin))
	_check(tag + ": Body follows the torso", _close((rc.get_node("Body") as Node2D).transform.origin, (fk["torso"] as Transform2D) * origin - origin))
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
	var sleeve: Node2D = rc.get_node_or_null("Item_chain_shirt__upperarm_r") as Node2D
	if sleeve != null:
		_check(tag + ": sleeve piece rides the upper arm", sleeve.transform.is_equal_approx(upper.transform))
		_check(tag + ": garment torso piece rides the torso", (rc.get_node("Item_chain_shirt__torso") as Node2D).transform.is_equal_approx((rc.get_node("Body") as Node2D).transform))


## The pieces of a split garment against the static rig's one mesh.
func _garment_cover(rc: RigCharacter, st: RigCharacter, tag: String, item_id: String) -> void:
	var whole: Polygon2D = st.get_node_or_null("Item_" + item_id) as Polygon2D
	_check("%s %s static mesh" % [tag, item_id], whole != null)
	if whole == null:
		return
	var item: Dictionary = RigLibrary.item(item_id)
	var mesh: Dictionary = RigFit.mesh_from_cells(item["mesh"])
	var tris: PackedInt32Array = mesh["tris"]
	var cells: Array = item["mesh"]["cells"]
	@warning_ignore("integer_division")
	var tri_count: int = tris.size() / 3
	_check("%s %s static mesh has every cell" % [tag, item_id], whole.polygons.size() == tri_count and tri_count == cells.size() * 2)
	var seen: Dictionary = {}
	var total: int = 0
	var pieces: Array = rc.item_nodes(item_id)
	_check("%s %s is split in three" % [tag, item_id], pieces.size() == 3, str(pieces.size()))
	for n: Variant in pieces:
		var piece: Polygon2D = n
		_check("%s %s same vertices" % [tag, piece.name], piece.polygon == whole.polygon and piece.uv == whole.uv and piece.texture == whole.texture)
		_check("%s %s whole cells" % [tag, piece.name], piece.polygons.size() > 0 and piece.polygons.size() % 2 == 0)
		total += piece.polygons.size()
		seen.merge(_tri_keys(piece.polygons))
	var want: Dictionary = _tri_keys(whole.polygons)
	var missing: int = 0
	for k: Variant in want.keys():
		if not seen.has(k):
			missing += 1
	_check("%s %s pieces keep every cell" % [tag, item_id], missing == 0 and seen.size() == want.size(), "%d of %d triangles missing" % [missing, want.size()])
	_check("%s %s pieces overlap along the seam" % [tag, item_id], total > tri_count and total < tri_count * 2, "%d triangles in pieces, %d in the mesh" % [total, tri_count])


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
