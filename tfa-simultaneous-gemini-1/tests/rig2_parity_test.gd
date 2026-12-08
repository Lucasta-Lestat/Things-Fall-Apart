extends Node2D
# Rig2 (anchor-based rig) gate, headless-safe (reads data and node state, not pixels).
#  1. PARITY  RigFit (GDScript) must place every mesh vertex where
#             tools/rigkit/core.py placed it (tests/fixtures/rig2_parity.json,
#             regenerate with `python -m tools.rigkit.export_parity`).
#  2. PACKS   every race pack has the skeleton's required frames and its art.
#  3. BUILD   RigCharacter assembles a dressed character for every race: one
#             node per item side, right z order, variant inheritance, grips.
#  4. HANDS   the hand rig (docs 3.6): body cut-outs, fist and glove-piece
#             vertices against core.py, and the pose rule on a built character
#             (holding closes the hand, the fist is above the weapon, the glove
#             above the fist, the weapon crosses the fist at its hold angle and its
#             tail is over the body and sleeves, under the front; removing reopens).
#  5. BODY    head enclosure and trunk over feet (tools/rigkit/core.py): the body
#             polygon's quads against core.py, and on a built character: an
#             enclosing helm hides the head and swaps the head box for the bare
#             patch, an open helm does not, the trunk is drawn again above boots
#             and below shirts, and enclosing footwear hides the bare feet (the
#             foot cut-outs) while a helm or no boots leaves them.
#  7. SCALE   race-scaled held items (docs 3.6, "Weapon scale"): every pack's held
#             scale is gameplay's races.json body_size_mod, held items fit like
#             core.py at that scale and at overrides, and on a built character
#             held_frame reports the scale and set_held_scale rebuilds the item.
#  6. VARIANTS variant inheritance (core.merge_variant): a re-skin takes its
#             parent's frames, a new build with its own labels never does (no
#             leaked leg frames), and every pack resolves to the frame names
#             core.py resolves it to.
#  8. SECOND  the second hand's bind constants (docs/design/rig2_animation.md 5):
#             RigFit.two_hand_frames and string_frame against core.py for every pack
#             with the hand rig x the two-handed packs and the shortbow; grip_target
#             is grip2_point in node space.
# Run:  godot --headless --path . res://tests/rig2_parity_test.tscn
const FIXTURE := "res://tests/fixtures/rig2_parity.json"
const TOLERANCE := 0.05
const OUTFIT: Array[String] = ["peasants_stained_shirt", "breastplate", "kettle_helm", "leather_boot",
	"leather_glove", "red_cape"]
const MIN_CHECKS := 400

var fails := 0
var checks := 0


func _check(what: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL %s %s" % [what, detail])


func _ready() -> void:
	_parity()
	_packs()
	_build()
	_hands()
	_body_rules()
	_variants()
	_scale()
	_second()
	# a GDScript runtime error aborts only the function it happens in, so a
	# crashed section would otherwise pass silently: assert the check count
	_check("check count", checks >= MIN_CHECKS, "only %d checks ran" % checks)
	print("rig2_parity_test: %d checks, %d failures" % [checks, fails])
	get_tree().quit(1 if fails > 0 else 0)


func _parity() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var root: Dictionary = parsed
	var cases: Array = root["cases"]
	var skel: Dictionary = RigLibrary.skeleton()
	var worst: float = 0.0
	for c: Dictionary in cases:
		var tag: String = "%s x %s%s" % [c["race"], c["item"], c["side"]]
		var race: Dictionary = RigLibrary.race(str(c["race"]))
		var item: Dictionary = RigLibrary.item(str(c["item"]))
		var mesh: Dictionary = RigFit.mesh_from_cells(item["mesh"])
		var verts: PackedVector2Array = mesh["verts"]
		var tris: PackedInt32Array = mesh["tris"]
		@warning_ignore("integer_division")
		var tri_count: int = tris.size() / 3
		_check("mesh size " + tag, verts.size() == int(c["n_verts"]) and tri_count == int(c["n_tris"]),
			"%d verts / %d tris" % [verts.size(), tri_count])
		var names: Array[String] = RigFit.weight_names(item, skel)
		var want_names: Array = c["frames"]
		_check("frames " + tag, str(names) == str(want_names), "%s vs %s" % [names, want_names])
		var fitted: PackedVector2Array = RigFit.fit_points(item, skel, race, verts, str(c["side"]))
		var sample: Array = c["sample"]
		var step: int = int(c["sample_step"])
		var err: float = 0.0
		for k: int in sample.size():
			var want: Array = sample[k]
			err = maxf(err, fitted[k * step].distance_to(Vector2(float(want[0]), float(want[1]))))
		worst = maxf(worst, err)
		_check("parity " + tag, err <= TOLERANCE, "off by %.3f px" % err)
	print("parity: %d cases, worst error %.4f px" % [cases.size(), worst])


func _race_ids() -> PackedStringArray:
	var d: DirAccess = DirAccess.open(RigLibrary.ROOT + "/races")
	if d == null:
		return PackedStringArray()
	return d.get_directories()


func _packs() -> void:
	var skel: Dictionary = RigLibrary.skeleton()
	var required: Array = skel["required_frames"]
	var ids: PackedStringArray = _race_ids()
	_check("race packs present", ids.size() >= 50, "%d found" % ids.size())
	for id: String in ids:
		for v: String in RigLibrary.variants(id):
			var race: Dictionary = RigLibrary.race(id, v)
			var frames: Dictionary = race.get("frames", {})
			var missing: Array[String] = []
			for f: Variant in required:
				if not frames.has(str(f)):
					missing.append(str(f))
			_check("frames %s/%s" % [id, v], missing.is_empty(), "missing %s" % [missing])
			_check("art %s/%s" % [id, v], RigLibrary.race_file(race, str(race.get("art", ""))) != "")


func _build() -> void:
	for id: String in _race_ids():
		for v: String in RigLibrary.variants(id):
			var rc: RigCharacter = RigCharacter.new()
			add_child(rc)
			var tag: String = "%s/%s" % [id, v]
			_check("setup " + tag, rc.setup(id, v))
			_check("body " + tag, rc.get_node_or_null("Body") != null and rc.get_node_or_null("Head") != null)
			var expect: int = 0
			for item_id: String in OUTFIT:
				if rc.cannot_wear(item_id) != "":
					continue
				_check("wear %s %s" % [tag, item_id], rc.wear(item_id))
				expect += rc.item_nodes(item_id).size()
			var polys: int = 0
			for child: Node in rc.get_children():
				if child is Polygon2D and child.has_meta("item"):
					polys += 1
			_check("item nodes " + tag, polys == expect and expect >= 5, "%d built, %d expected" % [polys, expect])
			var shirt: Array = rc.item_nodes("peasants_stained_shirt")
			var plate: Array = rc.item_nodes("breastplate")
			var cape: Array = rc.item_nodes("red_cape")
			var helm: Array = rc.item_nodes("kettle_helm")
			if shirt.size() == 1 and plate.size() == 1 and cape.size() == 2 and helm.size() == 1:
				var zs: int = (shirt[0] as Polygon2D).z_index
				var zp: int = (plate[0] as Polygon2D).z_index
				var zc: int = _z(cape, "")
				var zco: int = _z(cape, "over")
				var zh: int = (helm[0] as Polygon2D).z_index
				var head: Sprite2D = rc.get_node("Head")
				# a back item: whole art under the body, its over piece (mantle) above garments, under the head
				_check("z order " + tag, zc < 0 and zs < zp and zp < zco and zco < head.z_index and head.z_index < zh,
					"cape %d shirt %d plate %d mantle %d head %d helm %d" % [zc, zs, zp, zco, head.z_index, zh])
			else:
				_check("core outfit worn " + tag, false)
			var g: Dictionary = rc.grip("r")
			_check("grip " + tag, g.has("position") and float(g.get("px_per_world", 0.0)) > 1.0)
			rc.remove("breastplate")
			_check("remove " + tag, rc.item_nodes("breastplate").is_empty() and not ("breastplate" in rc.worn()))
			rc.queue_free()
	_check("game id alias", RigLibrary.item_for_game_id("peasant's_stained_shirt") == "peasants_stained_shirt")
	_check("unknown item", RigLibrary.item_for_game_id("no_such_item") == "")


func _sample_err(fitted: PackedVector2Array, sample: Array, step: int) -> float:
	var err: float = 0.0
	for k: int in sample.size():
		var want: Array = sample[k]
		err = maxf(err, fitted[k * step].distance_to(Vector2(float(want[0]), float(want[1]))))
	return err


func _quad_sum(quads: Array[Rect2]) -> float:
	var total: float = 0.0
	for q: Rect2 in quads:
		total += q.position.x + q.position.y + q.end.x + q.end.y
	return total


func _hands() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var root: Dictionary = parsed
	var hands: Dictionary = root["hands"]
	var skel: Dictionary = RigLibrary.skeleton()
	var races: Array = hands["races"]
	_check("hand fixture", races.size() >= 4, "%d races" % races.size())
	var worst: float = 0.0
	for row: Dictionary in races:
		var tag: String = "%s/%s" % [row["race"], row["variant"]]
		var race: Dictionary = RigLibrary.race(str(row["race"]), str(row["variant"]))
		var hs: Dictionary = RigLibrary.race_hand_set(race)
		_check("hand set " + tag, not hs.is_empty())
		_check("hand rig " + tag, RigFit.hand_rig_ok(race, "l") and RigFit.hand_rig_ok(race, "r"))
		var parts: Dictionary = race["parts"]
		var both: Array[Dictionary] = [parts["hand_l"], parts["hand_r"]]
		var size_arr: Array = race["size"]
		var rest: Array[Rect2] = RigFit.rest_quads(Vector2(float(size_arr[0]), float(size_arr[1])), both)
		var want_rest: Dictionary = row["rest"]
		_check("rest quads " + tag, rest.size() == int(want_rest["n"]) and absf(_quad_sum(rest) - float(want_rest["sum"])) < 0.5,
			"%d quads, sum %.2f vs %s" % [rest.size(), _quad_sum(rest), want_rest])
		var poses: Dictionary = hs["poses"]
		var g: Dictionary = poses["grip"]
		var fist_mesh: Dictionary = RigFit.mesh_from_cells(g["mesh"])
		var fist_verts: PackedVector2Array = fist_mesh["verts"]
		var sides: Dictionary = row["sides"]
		for side: String in ["l", "r"]:
			var s: Dictionary = sides[side]
			var pq: Array[Rect2] = RigFit.part_quads(parts["hand_" + side])
			var want_part: Dictionary = s["part"]
			_check("hand quads %s %s" % [tag, side], pq.size() == int(want_part["n"]) and absf(_quad_sum(pq) - float(want_part["sum"])) < 0.5)
			var err: float = _sample_err(RigFit.fist_points(race, hs, side, fist_verts), s["fist"], int(s["fist_step"]))
			worst = maxf(worst, err)
			_check("fist %s %s" % [tag, side], err <= TOLERANCE, "off by %.3f px" % err)
			var pieces: Array = s["pieces"]
			for pc: Dictionary in pieces:
				var item: Dictionary = RigLibrary.item(str(pc["item"]))
				var hand: Dictionary = item["hand"]
				var piece: Dictionary = {}
				var item_pieces: Array = hand["pieces"]
				for cand: Dictionary in item_pieces:
					if str(cand["name"]) == str(pc["piece"]):
						piece = cand
				var pm: Dictionary = RigFit.mesh_from_cells(piece["mesh"])
				var fitted: PackedVector2Array = RigFit.glove_piece_points(piece, skel, race, hs, side, str(pc["pose"]),
					pm["verts"], str(item.get("authored_side", "r")))
				var perr: float = _sample_err(fitted, pc["sample"], int(pc["step"]))
				worst = maxf(worst, perr)
				_check("glove %s %s %s %s %s" % [tag, side, pc["item"], pc["piece"], pc["pose"]], perr <= TOLERANCE, "off by %.3f px" % perr)
	var held: Array = hands["held"]
	for h: Dictionary in held:
		var item: Dictionary = RigLibrary.item(str(h["item"]))
		var tail: PackedByteArray = RigFit.held_tail(item, item["mesh"])
		_check("tail cells " + str(h["item"]), tail.size() == int(h["cells"]) and tail.count(1) == int(h["tail"]),
			"%d of %d" % [tail.count(1), tail.size()])
		_check("hold style " + str(h["item"]), RigFit.hold_style(item) == str(h["style"])
			and absf(RigFit.hold_angle(item, skel) - float(h["angle"])) < 0.001,
			"%s %.1f" % [RigFit.hold_style(item), RigFit.hold_angle(item, skel)])
		_check("under piece " + str(h["item"]), item.has("under") == h.has("under_z"), "item %s fixture %s" % [item.has("under"), h.has("under_z")])
		if h.has("under_z") and item.has("under"):
			var um: Dictionary = RigFit.mesh_from_cells(item["under"]["mesh"])
			var uverts: PackedVector2Array = um["verts"]
			var utris: PackedInt32Array = um["tris"]
			_check("under layer " + str(h["item"]), RigFit.under_z(item, skel) == int(h["under_z"])
				and uverts.size() == int(h["under_verts"]) and utris.size() == 3 * int(h["under_tris"]),
				"z %d verts %d tri indices %d" % [RigFit.under_z(item, skel), uverts.size(), utris.size()])
	var holds: Array = hands.get("holds", [])
	_check("hold fixture", holds.size() >= 40, "%d rows" % holds.size())
	for hrow: Dictionary in holds:
		var hitem: Dictionary = RigLibrary.item(str(hrow["item"]))
		var hrace: Dictionary = RigLibrary.race(str(hrow["race"]), str(hrow["variant"]))
		var hside: String = str(hrow["side"])
		var hf: Dictionary = {}
		var want_angle: Variant = hrow["angle"]
		if want_angle == null:
			hf = RigFit.hold_frame(hitem, skel, hrace, hside)
		else:
			hf = RigFit.hold_frame_at(hitem, skel, hrace, hside, float(want_angle))
		var herr: float = RigFit._v(hf["o"]).distance_to(RigFit._v(hrow["o"]))
		var aerr: float = RigFit._v(hf["ax"]).distance_to(RigFit._v(hrow["ax"]))
		worst = maxf(worst, herr)
		_check("hold frame %s %s/%s %s %s" % [hrow["item"], hrow["race"], hrow["variant"], hside, want_angle],
			herr <= TOLERANCE and aerr < 0.0001 and absf(float(hf["lx"]) - float(hrow["lx"])) < 0.001,
			"off by %.4f px, axis %.6f" % [herr, aerr])
	print("hands: worst error %.4f px" % worst)
	_hand_poses()


func skel_slots_z(slot: String) -> int:
	var skel: Dictionary = RigLibrary.skeleton()
	var slots: Dictionary = skel["slots"]
	var d: Dictionary = slots[slot]
	return int(d["z"])


func _z(nodes: Array, part: String) -> int:
	for n: Node in nodes:
		if str(n.get_meta("part", "")) == part:
			return (n as Node2D).z_index
	return -999


func _hand_poses() -> void:
	for pack: Array in [["orc", "default"], ["human", "default"], ["goblin_male", "default"], ["orc", "ashen"], ["orc", "legacy"]]:
		var tag: String = "%s/%s" % [pack[0], pack[1]]
		var rc: RigCharacter = RigCharacter.new()
		add_child(rc)
		_check("hands setup " + tag, rc.setup(str(pack[0]), str(pack[1])))
		var body: Node = rc.get_node_or_null("Body")
		var open_r: Polygon2D = rc.get_node_or_null("Hand_r")
		var open_l: Polygon2D = rc.get_node_or_null("Hand_l")
		_check("body split " + tag, body is Polygon2D and open_r != null and open_l != null)
		_check("can grip " + tag, rc.cannot_grip("r") == "" and rc.cannot_grip("l") == "")
		_check("starts open " + tag, rc.hand_pose("r") == "open" and open_r.visible and rc.get_node_or_null("Fist_r") == null)
		_check("glove open " + tag, rc.wear("plate_gauntlet"))
		var glove: Array = rc.item_nodes("plate_gauntlet")
		_check("glove parts open " + tag, glove.size() == 6 and _z(glove, "hand") < _z(glove, "back") and _z(glove, "back") < _z(glove, "cuff"),
			"%d nodes" % glove.size())
		_check("hold " + tag, rc.wear("longsword"))
		var fist: Polygon2D = rc.get_node_or_null("Fist_r")
		_check("holding closes the hand " + tag, rc.hand_pose("r") == "grip" and rc.hand_pose("l") == "open"
			and not open_r.visible and open_l.visible and fist != null and fist.visible)
		var sword: Array = rc.item_nodes("longsword")
		glove = rc.item_nodes("plate_gauntlet")
		_check("sword split " + tag, sword.size() == 2, "%d nodes" % sword.size())
		if fist != null and sword.size() == 2:
			var zb: int = (body as Node2D).z_index
			# the tail (pommel side of the fist) is over the body and sleeves, under the item's front
			var sleeve_z: int = skel_slots_z("torso") + 3
			_check("layering " + tag, zb < _z(sword, "tail") and sleeve_z < _z(sword, "tail")
				and _z(sword, "tail") < _z(sword, "front") and _z(sword, "front") < fist.z_index
				and fist.z_index < _z(glove, "hand") and _z(glove, "hand") < _z(glove, "cuff")
				and _z(glove, "cuff") < (rc.get_node("Head") as Node2D).z_index,
				"tail %d body %d front %d fist %d glove %d cuff %d" % [_z(sword, "tail"), zb, _z(sword, "front"), fist.z_index,
				_z(glove, "hand"), _z(glove, "cuff")])
			var mat: ShaderMaterial = fist.material as ShaderMaterial
			_check("fist skin ramp " + tag, mat != null and mat.get_shader_parameter("ramp2") is Vector3)
		_check("glove rebuilt for the grip " + tag, glove.size() == 6 and (glove[0] as Node).is_inside_tree())
		var g: Dictionary = rc.grip("r")
		_check("grip pose " + tag, str(g.get("pose", "")) == "grip")
		var race_d: Dictionary = RigLibrary.race(str(pack[0]), str(pack[1]))
		var race_frames: Dictionary = race_d["frames"]
		var palm_r: Dictionary = race_frames["palm_r"]
		var hfr: Dictionary = rc.held_frame("longsword", "r")
		var want_hf: Dictionary = RigFit.hold_frame(RigLibrary.item("longsword"), RigLibrary.skeleton(), race_d, "r")
		var want_dir: Vector2 = RigFit._v(want_hf["ax"])
		_check("held frame " + tag, hfr.has("position") and absf(angle_difference(float(hfr.get("rotation", 0.0)), want_dir.angle())) < 0.0001
			and want_dir.dot(RigFit._v(palm_r["ax"])) < 0.95 and want_dir.y > 0.0, str(hfr))
		rc.remove("longsword")
		_check("release reopens " + tag, rc.hand_pose("r") == "open" and open_r.visible and fist != null and not fist.visible)
		rc.set_hand_pose("l", "grip")
		_check("forced fist " + tag, rc.hand_pose("l") == "grip" and not open_l.visible)
		rc.set_hand_pose("l", "")
		_check("forced fist released " + tag, rc.hand_pose("l") == "open" and open_l.visible)
		rc.queue_free()


func _body_rules() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var root: Dictionary = parsed
	var body: Dictionary = root["body"]
	var skel: Dictionary = RigLibrary.skeleton()
	var layers: Dictionary = skel["body_layers"]
	var slots: Dictionary = skel["slots"]
	var feet_slot: Dictionary = slots["feet"]
	var torso_slot: Dictionary = slots["torso"]
	_check("trunk layer order", int(feet_slot["z"]) < int(layers["trunk_over_feet"]) and int(layers["trunk_over_feet"]) < int(torso_slot["z"]))
	var enclosing: Array = body["encloses"]
	_check("an enclosing pack exists", enclosing.has("great_helm"), str(enclosing))
	for item_id: Variant in enclosing:
		var pack: Dictionary = RigLibrary.item(str(item_id))
		_check("encloses flag " + str(item_id), bool(pack.get("encloses", false)))
	var shoes: Array = body["encloses_feet"]
	_check("enclosing footwear exists", shoes.has("leather_boot") and shoes.has("plate_sabaton"), str(shoes))
	var worn_head: Array[Dictionary] = [RigLibrary.item("great_helm")]
	var worn_feet: Array[Dictionary] = [RigLibrary.item("leather_boot")]
	_check("encloses is per slot", RigFit.encloses(worn_head, "head") and not RigFit.encloses(worn_head, "feet")
		and RigFit.encloses(worn_feet, "feet") and not RigFit.encloses(worn_feet, "head"))
	var races: Array = body["races"]
	_check("body fixture", races.size() >= 6, "%d races" % races.size())
	var with_trunk: int = 0
	var with_feet: int = 0
	for row: Dictionary in races:
		var tag: String = "%s/%s" % [row["race"], row["variant"]]
		var race: Dictionary = RigLibrary.race(str(row["race"]), str(row["variant"]))
		var parts: Array[Dictionary] = []
		if RigFit.hand_rig_ok(race, "l") and RigFit.hand_rig_ok(race, "r") and not RigLibrary.race_hand_set(race).is_empty():
			var race_parts: Dictionary = race["parts"]
			parts.append(race_parts["hand_l"])
			parts.append(race_parts["hand_r"])
		var quads: Array[Rect2] = RigFit.body_quads(race, parts)
		var want_quads: Variant = row["quads"]
		if want_quads == null:
			_check("body quads " + tag, quads.is_empty())
		else:
			var wq: Dictionary = want_quads
			_check("body quads " + tag, quads.size() == int(wq["n"]) and absf(_quad_sum(quads) - float(wq["sum"])) < 0.5,
				"%d quads, sum %.2f vs %s" % [quads.size(), _quad_sum(quads), wq])
		var box: Rect2 = RigFit.head_box(race)
		var want_box: Variant = row["head_box"]
		if want_box == null:
			_check("head box " + tag, not box.has_area())
		else:
			var wb: Array = want_box
			_check("head box " + tag, box.position.distance_to(Vector2(float(wb[0]), float(wb[1]))) < 0.01
				and box.end.distance_to(Vector2(float(wb[2]), float(wb[3]))) < 0.01, str(box))
		var hq: Array[Rect2] = RigFit.head_box_quads(race)
		var want_hq: Variant = row["head_box_quads"]
		if want_hq == null:
			_check("head box quads " + tag, hq.is_empty())
		else:
			var whq: Dictionary = want_hq
			_check("head box quads " + tag, hq.size() == int(whq["n"]) and absf(_quad_sum(hq) - float(whq["sum"])) < 0.5,
				"%d quads, sum %.2f vs %s" % [hq.size(), _quad_sum(hq), whq])
		var want_feet: Dictionary = row["feet"]
		var feet_names: Array[String] = RigFit.foot_parts(race)
		_check("foot cut-outs " + tag, feet_names.size() == want_feet.size(), str(feet_names))
		for foot: String in feet_names:
			var all_parts: Dictionary = race["parts"]
			var fq: Array[Rect2] = RigFit.part_quads(all_parts[foot])
			var wf: Dictionary = want_feet.get(foot, {"n": -1, "sum": 0.0})
			_check("foot quads %s %s" % [foot, tag], fq.size() == int(wf["n"]) and absf(_quad_sum(fq) - float(wf["sum"])) < 0.5,
				"%d quads, sum %.2f vs %s" % [fq.size(), _quad_sum(fq), wf])
		var rc: RigCharacter = RigCharacter.new()
		add_child(rc)
		_check("body setup " + tag, rc.setup(str(row["race"]), str(row["variant"])))
		var foot_l: Polygon2D = rc.get_node_or_null("Foot_l")
		var foot_r: Polygon2D = rc.get_node_or_null("Foot_r")
		_check("foot nodes " + tag, (foot_l != null) == want_feet.has("foot_l") and (foot_r != null) == want_feet.has("foot_r"))
		if foot_l != null and foot_r != null:
			with_feet += 1
			_check("starts barefoot " + tag, foot_l.visible and foot_r.visible and not rc.feet_enclosed())
			_check("helm keeps the feet " + tag, rc.wear("great_helm") and foot_l.visible and foot_r.visible and not rc.feet_enclosed())
			_check("boot worn " + tag, rc.wear("leather_boot"))
			_check("boot hides the bare feet " + tag, rc.feet_enclosed() and not foot_l.visible and not foot_r.visible)
			_check("sabaton worn " + tag, rc.wear("plate_sabaton"))
			rc.remove("leather_boot")
			_check("still shod " + tag, rc.feet_enclosed() and not foot_l.visible and not foot_r.visible)
			rc.remove("plate_sabaton")
			rc.remove("great_helm")
			_check("boots off shows the feet " + tag, not rc.feet_enclosed() and foot_l.visible and foot_r.visible and not rc.head_enclosed())
		var head: Sprite2D = rc.get_node_or_null("Head")
		var head_box: Polygon2D = rc.get_node_or_null("HeadBox")
		var bare: Sprite2D = rc.get_node_or_null("Bare")
		var body_node: Node2D = rc.get_node_or_null("Body")
		_check("head box nodes " + tag, (want_box == null) == (head_box == null) and (head_box == null) == (bare == null))
		var trunk: Sprite2D = rc.get_node_or_null("TrunkOverFeet")
		_check("trunk node " + tag, (trunk != null) == bool(row["trunk"]))
		var hair: Sprite2D = rc.get_node_or_null("Hair")
		_check("hair node " + tag, (hair != null) == bool(row.get("hair", false)) and (hair == null or not hair.visible))
		if head == null or head_box == null or bare == null or body_node == null:
			rc.queue_free()
			continue
		_check("starts with a head " + tag, head.visible and head_box.visible and not bare.visible and not rc.head_enclosed())
		_check("box on the body layer " + tag, head_box.z_index == body_node.z_index and bare.z_index == body_node.z_index)
		_check("open helm worn " + tag, rc.wear("kettle_helm"))
		_check("open helm keeps the head " + tag, head.visible and head_box.visible and not bare.visible)
		_check("enclosing helm worn " + tag, rc.wear("great_helm"))
		_check("enclosing helm hides the head " + tag, rc.head_enclosed() and not head.visible and not head_box.visible and bare.visible)
		_check("enclosing helm keeps the hair " + tag, hair == null or (hair.visible and hair.z_index == head.z_index))
		_check("boots keep the head " + tag, not RigFit.encloses(worn_feet, "head"))
		rc.remove("kettle_helm")
		_check("still enclosed " + tag, rc.head_enclosed() and not head.visible and bare.visible)
		rc.remove("great_helm")
		_check("helm off shows the head " + tag, not rc.head_enclosed() and head.visible and head_box.visible and not bare.visible)
		_check("helm off hides the hair overlay " + tag, hair == null or not hair.visible)
		if trunk != null:
			with_trunk += 1
			_check("boots worn " + tag, rc.wear("leather_boot") and rc.wear("peasants_stained_shirt"))
			var boots: Array = rc.item_nodes("leather_boot")
			var shirt: Array = rc.item_nodes("peasants_stained_shirt")
			if boots.size() == 2 and shirt.size() == 1:
				var zb: int = (boots[0] as Node2D).z_index
				var zs: int = (shirt[0] as Node2D).z_index
				_check("trunk over boots, under shirt " + tag, body_node.z_index < zb and zb < trunk.z_index and trunk.z_index < zs,
					"body %d boot %d trunk %d shirt %d" % [body_node.z_index, zb, trunk.z_index, zs])
			else:
				_check("boots and shirt built " + tag, false, "%d boot nodes" % boots.size())
		rc.queue_free()
	_check("a pack with a trunk overlay was tested", with_trunk >= 2, "%d" % with_trunk)
	_check("packs with foot cut-outs were tested", with_feet >= 4, "%d" % with_feet)


func _canon(v: Variant) -> String:
	# JSON numbers come back as floats on both sides; sort keys so order cannot matter
	return JSON.stringify(v, "", true)


func _variants() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var root: Dictionary = parsed
	var block: Dictionary = root.get("variants", {})
	var cases: Array = block.get("cases", [])
	_check("variant fixture", cases.size() >= 4, "%d cases" % cases.size())
	for c: Dictionary in cases:
		var base: Dictionary = c["base"]
		var own: Dictionary = c["own"]
		var before: String = _canon(base)
		var merged: Dictionary = RigLibrary.merge_variant(base, own)
		_check("merge " + str(c["name"]), _canon(merged) == _canon(c["merged"]), _canon(merged))
		_check("merge leaves the parent alone " + str(c["name"]), _canon(base) == before)
		if own.has("labels"):
			var frames: Dictionary = merged["frames"]
			_check("no leaked frames " + str(c["name"]), not frames.has("leg_l") and not frames.has("leg_r")
				and not merged.has("parts") and not merged.has("pinned"))
	var packs: Array = block.get("packs", [])
	var seen: Dictionary = {}
	for p: Dictionary in packs:
		var tag: String = "%s/%s" % [p["race"], p["variant"]]
		seen[tag] = true
		var race: Dictionary = RigLibrary.race(str(p["race"]), str(p["variant"]))
		var frames: Dictionary = race.get("frames", {})
		var names: Array = frames.keys()
		names.sort()
		var want: Array = p["frames"]
		_check("frame names " + tag, str(names) == str(want), "%s vs %s" % [names, want])
	for id: String in _race_ids():
		for v: String in RigLibrary.variants(id):
			_check("pack in the fixture %s/%s" % [id, v], seen.has("%s/%s" % [id, v]), "re-run export_parity")


func _scale() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var root: Dictionary = parsed
	var block: Dictionary = root.get("scale", {})
	var packs: Array = block.get("packs", [])
	_check("scale fixture", packs.size() >= 50, "%d packs" % packs.size())
	var small: int = 0
	for p: Dictionary in packs:
		var tag: String = "%s/%s" % [p["race"], p["variant"]]
		var race: Dictionary = RigLibrary.race(str(p["race"]), str(p["variant"]))
		var bsm: float = RigLibrary.body_size_mod(str(p["race_id"]))
		_check("body_size_mod " + tag, absf(bsm - float(p["body_size_mod"])) < 0.0001, "%.3f vs %.3f" % [bsm, float(p["body_size_mod"])])
		_check("held scale " + tag, absf(RigFit.held_scale(race) - float(p["held_scale"])) < 0.0001)
		if float(p["held_scale"]) < 0.99:
			small += 1
	_check("some packs draw held items smaller", small >= 10, "%d" % small)
	var skel: Dictionary = RigLibrary.skeleton()
	var fits: Array = block.get("fits", [])
	var worst: float = 0.0
	for f: Dictionary in fits:
		var race: Dictionary = RigLibrary.race(str(f["race"]), str(f["variant"])).duplicate()
		if f["override"] != null:
			race["held_scale"] = float(f["override"])
		var item: Dictionary = RigLibrary.item(str(f["item"]))
		var mesh: Dictionary = RigFit.mesh_from_cells(item["mesh"])
		var verts: PackedVector2Array = mesh["verts"]
		var fitted: PackedVector2Array = RigFit.fit_points(item, skel, race, verts, str(f["side"]))
		var sample: Array = f["sample"]
		var step: int = int(f["step"])
		var err: float = 0.0
		for k: int in sample.size():
			var want: Array = sample[k]
			err = maxf(err, fitted[k * step].distance_to(Vector2(float(want[0]), float(want[1]))))
		worst = maxf(worst, err)
		_check("scaled fit %s/%s %s %s x%s" % [f["race"], f["variant"], f["item"], f["side"], f["override"]],
			err <= TOLERANCE and absf(RigFit.held_scale(race) - float(f["held_scale"])) < 0.0001, "off by %.3f px" % err)
	_check("scaled fits ran", fits.size() >= 100, "%d" % fits.size())
	print("scale: %d fits, worst error %.4f px" % [fits.size(), worst])
	# on a built character: the drawn sword follows the scale; set_held_scale rebuilds it
	for pack: Array in [["goblin_male", "default"], ["orc", "default"]]:
		var tag: String = "%s/%s" % [pack[0], pack[1]]
		var rc: RigCharacter = RigCharacter.new()
		add_child(rc)
		rc.setup(str(pack[0]), str(pack[1]))
		var race_d: Dictionary = RigLibrary.race(str(pack[0]), str(pack[1]))
		var bsm: float = RigLibrary.body_size_mod(str(race_d.get("race", "")))
		_check("held scale is body_size_mod " + tag, absf(rc.held_scale() - bsm) < 0.0001, "%.3f vs %.3f" % [rc.held_scale(), bsm])
		rc.wear("longsword")
		var hf: Dictionary = rc.held_frame("longsword", "r")
		var g: Dictionary = rc.grip("r")
		var item: Dictionary = RigLibrary.item("longsword")
		var hold: Dictionary = item["hold"]
		_check("held frame scale " + tag, absf(float(hf.get("scale", 0.0)) - bsm) < 0.0001
			and absf(float(hf.get("px_per_world", 0.0)) - float(g.get("px_per_world", -1.0))) < 0.001
			and absf(float(hf.get("hold_offset", 0.0)) - float(hold["offset"]) * bsm) < 0.0001, str(hf))
		var before: float = _extent(rc.item_nodes("longsword"))
		rc.set_held_scale(1.0)
		var after: float = _extent(rc.item_nodes("longsword"))
		_check("set_held_scale rebuilds " + tag, rc.item_nodes("longsword").size() == 2 and absf(rc.held_scale() - 1.0) < 0.0001
			and absf(after * bsm / maxf(before, 0.001) - 1.0) < 0.02, "extent %.2f -> %.2f" % [before, after])
		_check("override leaves the library alone " + tag, not RigLibrary.race(str(pack[0]), str(pack[1])).has("held_scale"))
		rc.set_held_scale(0.0)
		_check("override released " + tag, absf(rc.held_scale() - bsm) < 0.0001
			and absf(_extent(rc.item_nodes("longsword")) - before) < 0.01)
		rc.queue_free()


## Length of the longest side of the bounding box of every polygon in `nodes` (pack px).
func _extent(nodes: Array) -> float:
	var r: Rect2 = Rect2()
	var first: bool = true
	for n: Node in nodes:
		var poly: Polygon2D = n as Polygon2D
		if poly == null or not is_instance_valid(poly):
			continue
		for v: Vector2 in poly.polygon:
			if first:
				r = Rect2(v, Vector2.ZERO)
				first = false
			else:
				r = r.expand(v)
	return maxf(r.size.x, r.size.y)


static func _v2(a: Variant) -> Vector2:
	var arr: Array = a
	return Vector2(float(arr[0]), float(arr[1]))


func _second() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var root: Dictionary = parsed
	var rows: Array = root.get("second", [])
	_check("second fixture", rows.size() >= 300, "%d rows" % rows.size())
	var skel: Dictionary = RigLibrary.skeleton()
	var worst: float = 0.0
	var strings: int = 0
	for r: Dictionary in rows:
		var tag: String = "%s/%s %s" % [r["race"], r["variant"], r["item"]]
		var race: Dictionary = RigLibrary.race(str(r["race"]), str(r["variant"]))
		var item: Dictionary = RigLibrary.item(str(r["item"]))
		var tf: Dictionary = RigFit.two_hand_frames(item, skel, race, "r")
		var err: float = 0.0
		var g2: Vector2 = tf["g2"]
		if r["g2"] == null:
			_check("no grip2 " + tag, g2 == Vector2.INF)
		else:
			err = maxf(err, g2.distance_to(_v2(r["g2"])))
		for k: String in ["main_centre", "off_centre"]:
			var p: Vector2 = tf[k]
			err = maxf(err, p.distance_to(_v2(r[k])))
		for k: String in ["main_dir", "off_dir"]:
			var d: Vector2 = tf[k]
			err = maxf(err, d.distance_to(_v2(r[k])) * 100.0)    # unit vectors: 1e-4 counts as 0.01 px
		var sf: Dictionary = RigFit.string_frame(item, skel, race, "r")
		if r.has("string"):
			strings += 1
			var st: Dictionary = r["string"]
			if sf.is_empty():
				_check("string frame " + tag, false, "RigFit has none")
			else:
				var nocks: PackedVector2Array = sf["nocks"]
				var wn: Array = st["nocks"]
				err = maxf(err, maxf(nocks[0].distance_to(_v2(wn[0])), nocks[1].distance_to(_v2(wn[1]))))
				var mid: Vector2 = sf["mid"]
				var nv: Vector2 = sf["n"]
				err = maxf(err, mid.distance_to(_v2(st["mid"])))
				err = maxf(err, nv.distance_to(_v2(st["n"])) * 100.0)
				for k: String in ["draw_px", "edge_px", "core_px"]:
					err = maxf(err, absf(float(sf[k]) - float(st[k])))
		else:
			_check("no string frame " + tag, sf.is_empty())
		worst = maxf(worst, err)
		_check("second " + tag, err <= TOLERANCE, "off by %.4f" % err)
	_check("second: the shortbow rows ran", strings >= 50, "%d" % strings)
	print("second: %d rows, worst error %.4f" % [rows.size(), worst])
	# grip_target is grip2_point in node space
	var rc: RigCharacter = RigCharacter.new()
	add_child(rc)
	if rc.setup("human"):
		var item: Dictionary = RigLibrary.item("greatsword")
		var g2: Vector2 = RigFit.grip2_point(item, skel, RigLibrary.race("human"), "r")
		var gt: Dictionary = rc.grip_target("greatsword", "r")
		var at: Vector2 = gt.get("position", Vector2.INF)
		_check("grip_target = grip2_point - origin", at.distance_to(g2 - rc.origin()) < 1e-4, "%s vs %s" % [at, g2 - rc.origin()])
		_check("grip_target of a one-handed item is empty", rc.grip_target("longsword", "r").is_empty())
	rc.queue_free()
