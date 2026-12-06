class_name RigCharacter
extends Node2D
## A character assembled at runtime from a race pack plus whatever it wears.
##
## Nothing is baked per race: wear() builds the item's mesh on the spot by
## fitting the item's frames to this race's frames (RigFit). So any item pack
## fits any race pack, and a new item or a new race variant is only data.
##
## STATIC MODE (the default): bind pose. Body, overlays and worn items are built and
## layered correctly and the grip frames are exposed.
##
## ANIMATED MODE (set_animated(true); docs/design/rig2_animation.md 2, 7, 8). The same
## flat siblings, cut so they can move as rigid pieces: the arms leave "Body" as
## "Arm_upper_s" / "Arm_fore_s" with a joint patch under each joint ("Joint_shoulder_s"
## / "Joint_elbow_s"), skinned garments are split into one piece per frame
## ("Item_<id>__<frame>"), "Bare" replaces "HeadBox" so the head can turn, and every
## drawable is BOUND to a posed frame. apply_pose() takes one pack-space Transform2D
## per posed frame (RigPose.fk) and assigns `transform` on every bound node; vertices
## never change and the identity pose is the bind pose. No Skeleton2D, no
## AnimationPlayer, no autoloads.
##
## HANDS (docs/rigging_rewrite.md 3.6). Each hand has a pose: "open" is the hand
## in the race painting (a cut-out of the body), "grip" is the hand set's shared
## fist on the race's palm frame, coloured by the race's skin ramp. Wearing a held
## item closes its hand: the fist is drawn over the item and the part of the item
## behind the fist goes under the body. A glove is the showing hand drawn again
## through the glove's colour ramp, plus rigid cuff / back-of-hand pieces. A race
## pack built without the hand rig keeps the old behaviour.
##
## HEAD ENCLOSURE and TRUNK OVER FEET (tools/rigkit/core.py has the rules). An item
## pack with "encloses": true (great helm, deep hood) hides the whole head while it
## is worn: the "Head" overlay is hidden and the head's box of the body ("HeadBox")
## is swapped for "Bare", the same box with the head painted out. "TrunkOverFeet"
## is the trunk round the feet drawn again above feet items, so a boot never covers
## the belly. The same flag on a feet item (boots, sabatons) hides the bare feet:
## they are cut-outs of the body like the open hands ("Foot_l" / "Foot_r"), hidden
## while enclosing footwear is worn, so no toe or claw shows past a boot.
##
## Node space is race-pack pixels with the torso origin at (0, 0); scale the
## node by `world_scale()` to get game units.

const RAMP_SHADER: Shader = preload("res://Characters/rig2/rig_ramp.gdshader")
const SIDES: Array[String] = ["l", "r"]
## Animated mode, the arm group: these share one z (skeleton.json body_layers
## .arms_over_garments) and are kept in this tree order, then garment arm pieces, then
## the open hands (docs/design/rig2_animation.md 7).
const ARM_GROUP: Array[String] = ["Joint_shoulder_", "Joint_elbow_", "Arm_upper_", "Arm_fore_"]
## Arm-group node prefix -> the race part it draws and the posed frame it follows.
const ARM_NODE_PART: Dictionary = {"Joint_shoulder_": "shoulder_", "Joint_elbow_": "elbow_",
	"Arm_upper_": "upperarm_", "Arm_fore_": "forearm_"}

var race_id: String = ""
var variant: String = ""

var _race: Dictionary = {}
var _origin: Vector2 = Vector2.ZERO
var _worn: Dictionary = {}          # item id -> Array[Node]
var _body: Node2D = null
var _hand_set: Dictionary = {}
var _pose: Dictionary = {"l": "open", "r": "open"}      # what is shown
var _forced: Dictionary = {}                               # side -> pose set by set_hand_pose
var _open_hand: Dictionary = {}                            # side -> Polygon2D (cut-out of the body)
var _fist: Dictionary = {}                                 # side -> Polygon2D (built on first use)
var _head: Sprite2D = null                                 # the head overlay (above collars and capes)
var _head_box: Polygon2D = null                            # the head's box of the body painting
var _bare: Node2D = null                                   # the same box with the head painted out (animated: a Polygon2D without the arms)
var _enclosed: bool = false
var _feet: Dictionary = {}                                 # "foot_l"/"foot_r" -> Polygon2D (cut-out of the body)
var _feet_enclosed: bool = false
var _animated: bool = false                                # survives setup() / clear()
var _arms_split: bool = false                              # animated and the pack has the arm parts
var _bound: Dictionary = {}                                # Node2D -> [posed frame name, bind Transform2D]
var _posed: Dictionary = {}                                # posed frame -> Transform2D in node space (last apply_pose)

static var _unsplit_logged: Dictionary = {}                # "race/variant" -> true: warned once


## Build the bare body. Returns false (and builds nothing) if the pack is missing.
func setup(p_race: String, p_variant: String = "default") -> bool:
	clear()
	var data: Dictionary = RigLibrary.race(p_race, p_variant)
	if data.is_empty():
		push_warning("RigCharacter: no race pack %s/%s" % [p_race, p_variant])
		return false
	_race = data
	race_id = p_race
	variant = p_variant
	var frames: Dictionary = _race["frames"]
	var torso: Dictionary = frames["torso"]
	_origin = RigFit._v(torso["o"])
	_hand_set = RigLibrary.race_hand_set(_race)
	var layers: Dictionary = RigLibrary.skeleton()["body_layers"]
	_body = _build_body(int(layers["body"]))
	var overlays: Dictionary = _race.get("overlays", {})
	if overlays.has("head"):
		var head: Dictionary = overlays["head"]
		_head = _sprite("Head", str(head["file"]), RigFit._v(head["offset"]), int(layers["head"]))
		_bind(_head, "head")
	if overlays.has("trunk") and layers.has("trunk_over_feet"):
		var trunk: Dictionary = overlays["trunk"]
		_bind(_sprite("TrunkOverFeet", str(trunk["file"]), RigFit._v(trunk["offset"]), int(layers["trunk_over_feet"])), "torso")
	if overlays.has("over"):
		var over: Dictionary = overlays["over"]
		_bind(_sprite("OverGarment", str(over["file"]), RigFit._v(over["offset"]), int(layers["arms_over_garments"])), "torso")
	_order_arm_group()
	return _body != null


## The body. With the hand rig it is three polygons sharing body.png: "Body" (all
## but the hands) and "Hand_l" / "Hand_r" (the open hands, hidden while that hand
## grips). With a `bare` overlay the head's box is cut out of "Body" too and drawn
## as "HeadBox" (or "Bare" under enclosing headwear). With foot cut-outs the bare
## feet leave "Body" and "HeadBox" too and are drawn as "Foot_l" / "Foot_r" (hidden
## under enclosing footwear; `bare` is painted without them). With none, one sprite.
##
## Animated mode: the upper arms and forearms leave "Body" too and are drawn as
## "Arm_upper_s" / "Arm_fore_s", with the joint patches "Joint_shoulder_s" /
## "Joint_elbow_s" under them, all in the arm group's z; the open hands join that
## group. "HeadBox" is hidden and "Bare" shown in its place, as a polygon with the
## arms and hands cut out of it (the head's box reaches over the arms on many packs,
## and a copy of an arm left under the head would stay behind when the arm moves).
func _build_body(z: int) -> Node2D:
	var path: String = RigLibrary.race_file(_race, str(_race["art"]))
	if path == "":
		push_warning("RigCharacter: %s/%s has no %s" % [race_id, variant, _race["art"]])
		return null
	var parts: Array[Dictionary] = []
	for side: String in SIDES:
		if RigFit.hand_rig_ok(_race, side) and not _hand_set.is_empty():
			var all_parts: Dictionary = _race["parts"]
			var p: Dictionary = all_parts["hand_" + side]
			parts.append(p)
	var hands_split: bool = parts.size() == 2 and not RigFit.rest_quads(_race_size(), parts).is_empty()
	if not hands_split:
		parts.clear()
	var rest: Array[Rect2] = RigFit.body_quads(_race, parts)
	var arm_cuts: Array[Dictionary] = _arm_cut_parts()
	_arms_split = not arm_cuts.is_empty()
	if _arms_split:
		if rest.is_empty():
			rest.append(Rect2(Vector2.ZERO, _race_size()))
		for cut: Dictionary in arm_cuts:
			rest = RigFit.cut_part(rest, cut)
	if rest.is_empty():
		var whole: Sprite2D = _sprite("Body", str(_race["art"]), Vector2.ZERO, z)
		_bind(whole, "torso")
		return whole
	var tex: Texture2D = load(path)
	var body: Polygon2D = _quad_polygon("Body", tex, rest, z)
	_bind(body, "torso")
	var box: Rect2 = RigFit.head_box(_race)
	if box.has_area():
		var overlays: Dictionary = _race["overlays"]
		var bare: Dictionary = overlays["bare"]
		var box_quads: Array[Rect2] = RigFit.head_box_quads(_race)
		_head_box = _quad_polygon("HeadBox", tex, box_quads, z)
		_bind(_head_box, "torso")
		if _animated:
			var bare_cuts: Array[Dictionary] = arm_cuts.duplicate()
			bare_cuts.append_array(parts)
			_bare = _bare_polygon(str(bare["file"]), box, bare_cuts, z)
			_head_box.visible = _bare == null
		else:
			_bare = _sprite("Bare", str(bare["file"]), box.position, z)
			if _bare != null:
				_bare.visible = false
		_bind(_bare, "torso")
	for foot: String in RigFit.foot_parts(_race):
		var foot_parts: Dictionary = _race["parts"]
		var foot_part: Dictionary = foot_parts[foot]
		var foot_poly: Polygon2D = _quad_polygon("Foot_" + foot.trim_prefix("foot_"), tex, RigFit.part_quads(foot_part), z)
		_feet[foot] = foot_poly
		_bind(foot_poly, foot)
	var arm_z: int = _arm_z()
	if hands_split:
		for side: String in SIDES:
			var all_parts2: Dictionary = _race["parts"]
			var part: Dictionary = all_parts2["hand_" + side]
			var hand_poly: Polygon2D = _quad_polygon("Hand_" + side, tex, RigFit.part_quads(part), arm_z if _animated else z)
			_open_hand[side] = hand_poly
			_bind(hand_poly, "hand_" + side)
	if _arms_split:
		var race_parts: Dictionary = _race["parts"]
		for prefix: String in ARM_GROUP:
			for side: String in SIDES:
				var part_name: String = str(ARM_NODE_PART[prefix]) + side
				var arm_part: Dictionary = race_parts[part_name]
				_bind(_quad_polygon(prefix + side, tex, RigFit.part_quads(arm_part), arm_z), part_name)
	return body


## Animated mode: the upper-arm and forearm cut-outs to take out of the body, or
## nothing (static mode; or a pack built before tools.rigkit.anim_parts, which is
## logged once and keeps its arms on the body).
func _arm_cut_parts() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not _animated:
		return out
	if not RigFit.arm_parts_ok(_race):
		var key: String = "%s/%s" % [race_id, variant]
		if not _unsplit_logged.has(key):
			_unsplit_logged[key] = true
			push_warning("RigCharacter: %s has no arm parts (run python -m tools.rigkit.anim_parts); its arms stay on the body" % key)
		return out
	var race_parts: Dictionary = _race["parts"]
	for side: String in SIDES:
		for n: String in ["upperarm_", "forearm_"]:
			var part: Dictionary = race_parts[n + side]
			out.append(part)
	return out


## The z of the arm group (animated mode): the over-garment anatomy layer.
func _arm_z() -> int:
	var layers: Dictionary = RigLibrary.skeleton()["body_layers"]
	return int(layers["arms_over_garments"])


## Animated mode's "Bare": the `bare` overlay as a polygon over the head's box with
## the given cut-outs (arms, open hands) removed. Null when the file is missing.
func _bare_polygon(file_name: String, box: Rect2, cuts: Array[Dictionary], z: int) -> Polygon2D:
	var path: String = RigLibrary.race_file(_race, file_name)
	if path == "":
		push_warning("RigCharacter: %s/%s has no %s" % [race_id, variant, file_name])
		return null
	var quads: Array[Rect2] = [box]
	for cut: Dictionary in cuts:
		quads = RigFit.cut_part(quads, cut)
	var tex: Texture2D = load(path)
	return _quad_polygon("Bare", tex, quads, z, box.position)


## One Polygon2D drawing `quads` (pack px) of a texture laid 1:1 on the pack, its
## top-left corner at `tex_at` (pack px; the body painting is at the pack's origin).
func _quad_polygon(node_name: String, tex: Texture2D, quads: Array[Rect2], z: int, tex_at: Vector2 = Vector2.ZERO) -> Polygon2D:
	var pts: PackedVector2Array = PackedVector2Array()
	var uvs: PackedVector2Array = PackedVector2Array()
	var polys: Array = []
	for q: Rect2 in quads:
		var n: int = pts.size()
		for corner: Vector2 in [q.position, Vector2(q.end.x, q.position.y), q.end, Vector2(q.position.x, q.end.y)]:
			uvs.append(corner - tex_at)
			pts.append(corner - _origin)
		polys.append(PackedInt32Array([n, n + 1, n + 2, n + 3]))
	var poly: Polygon2D = Polygon2D.new()
	poly.name = node_name
	poly.texture = tex
	poly.polygon = pts
	poly.uv = uvs
	poly.polygons = polys
	poly.z_index = z
	poly.z_as_relative = true
	add_child(poly)
	return poly


func _sprite(node_name: String, file_name: String, offset: Vector2, z: int) -> Sprite2D:
	var path: String = RigLibrary.race_file(_race, file_name)
	if path == "":
		push_warning("RigCharacter: %s/%s has no %s" % [race_id, variant, file_name])
		return null
	var s: Sprite2D = Sprite2D.new()
	s.name = node_name
	s.texture = load(path)
	s.centered = false
	s.position = offset - _origin
	s.z_index = z
	s.z_as_relative = true
	add_child(s)
	return s


func _race_size() -> Vector2:
	var size_arr: Array = _race["size"]
	return Vector2(float(size_arr[0]), float(size_arr[1]))


func clear() -> void:
	for child: Node in get_children():
		remove_child(child)
		child.queue_free()
	_worn.clear()
	_race = {}
	_body = null
	_hand_set = {}
	_pose = {"l": "open", "r": "open"}
	_forced = {}
	_open_hand = {}
	_fist = {}
	_head = null
	_head_box = null
	_bare = null
	_enclosed = false
	_feet = {}
	_feet_enclosed = false
	_arms_split = false
	_bound.clear()
	_posed.clear()


# ---------------------------------------------------------------- animated mode

func is_animated() -> bool:
	return _animated


## Switch between static mode (false, the default: today's node set, nothing bound)
## and animated mode (see the top of this file). Call after setup(); if the mode
## changes on a built character, the body is rebuilt and everything worn is put back
## on. Forced hand poses and a held-scale override are kept; the applied pose is not
## (call apply_pose again).
func set_animated(on: bool) -> void:
	if on == _animated:
		return
	_animated = on
	if _race.is_empty():
		return
	var items: PackedStringArray = worn()
	var forced: Dictionary = _forced.duplicate()
	var scale_override: float = float(_race.get("held_scale", 0.0))
	var keep_race: String = race_id
	var keep_variant: String = variant
	if not setup(keep_race, keep_variant):
		return
	if scale_override > 0.0:
		set_held_scale(scale_override)
	_forced = forced
	for item_id: String in items:
		wear(item_id)
	_refresh_hands()


## Bind a drawable to the posed frame `frame_name` resolves to (RigPose.resolve_frame:
## grip_s and palm_s follow hand_s, wrist_s follows forearm_s, back the torso).
## Animated mode only. The node's transform at this moment is its bind transform; if a
## pose is applied, the node takes it at once, so something put on mid-animation does
## not flash in bind pose.
func _bind(node: Node2D, frame_name: String) -> void:
	if not _animated or node == null:
		return
	var frame: String = RigPose.resolve_frame(RigLibrary.skeleton(), frame_name)
	var bind: Transform2D = node.transform
	_bound[node] = [frame, bind]
	if _posed.has(frame):
		var x: Transform2D = _posed[frame]
		node.transform = x * bind


func _unbind(node: Node) -> void:
	_bound.erase(node)


## Every bound drawable: [{"node": Node2D, "frame": posed frame name}], in the order
## they were bound. Empty in static mode.
func bindings() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for node: Node2D in _bound.keys():
		var entry: Array = _bound[node]
		out.append({"node": node, "frame": str(entry[0])})
	return out


## The posed frame a node follows ("" = not bound).
func bound_frame(node: Node) -> String:
	if not _bound.has(node):
		return ""
	var entry: Array = _bound[node]
	return str(entry[0])


## A bound node's own transform in bind pose (sprites carry their offset here).
func bind_xform(node: Node) -> Transform2D:
	if not _bound.has(node):
		return Transform2D.IDENTITY
	var entry: Array = _bound[node]
	var bind: Transform2D = entry[1]
	return bind


## Pose the character. `xforms` is {posed frame name: Transform2D} in PACK space, as
## RigPose.fk returns it. Each transform is moved into this node's space (pack px
## with the torso origin at (0, 0)) and every bound node gets `pose * bind`. A frame
## missing from `xforms` (and so an empty dictionary) leaves its nodes at bind; the
## identity leaves a node exactly at its bind transform. Does nothing in static mode.
func apply_pose(xforms: Dictionary) -> void:
	if not _animated:
		return
	_posed.clear()
	var to_pack: Transform2D = Transform2D(Vector2(1.0, 0.0), Vector2(0.0, 1.0), _origin)
	var to_node: Transform2D = Transform2D(Vector2(1.0, 0.0), Vector2(0.0, 1.0), -_origin)
	for key: Variant in xforms.keys():
		var x: Transform2D = xforms[key]
		_posed[str(key)] = to_node * x * to_pack
	for node: Node2D in _bound.keys():
		var entry: Array = _bound[node]
		var frame: String = str(entry[0])
		var bind: Transform2D = entry[1]
		if _posed.has(frame):
			var pose: Transform2D = _posed[frame]
			node.transform = pose * bind
		else:
			node.transform = bind


## The transform last applied to a frame, in this node's space (identity before the
## first apply_pose and for a frame that pose did not carry). Any frame name: a
## non-posed one answers for the posed frame it follows (grip_r -> hand_r).
func posed_xform(frame: String) -> Transform2D:
	var f: String = RigPose.resolve_frame(RigLibrary.skeleton(), frame)
	if _posed.has(f):
		var x: Transform2D = _posed[f]
		return x
	return Transform2D.IDENTITY


## The race pack's frames in PACK space (what RigPose.fk and ik_arm take). Read only:
## this is RigLibrary's cached data.
func race_frames() -> Dictionary:
	var frames: Dictionary = _race.get("frames", {})
	return frames


## The torso origin in pack px: node space = pack space - origin().
func origin() -> Vector2:
	return _origin


## Where a hand holds a weapon in BIND pose, in this node's space:
## {position, direction, hold_offset_px, px_per_world}. `position` is the hold point,
## `direction` the unit blade direction, `hold_offset_px` the distance along it (node
## px) from the hold point to the item's gameplay grip point (Items.json
## grip_position), `px_per_world` node px per game world px. With `item_id` naming a
## held item pack this is held_frame(); otherwise (any weapon the rig has no pack for)
## the hold centre of the fist at the default sword angle, offset 0. Move it with
## posed_xform("hand_" + side) (docs/design/rig2_animation.md 8). {} when the pack
## has no grip frame on that side.
func hold_pose(side: String, item_id: String = "") -> Dictionary:
	if item_id != "":
		var hf: Dictionary = held_frame(item_id, side)
		if not hf.is_empty():
			var per_world: float = float(hf["px_per_world"])
			var pos: Vector2 = hf["position"]
			return {"position": pos, "direction": Vector2.from_angle(float(hf["rotation"])),
				"hold_offset_px": float(hf["hold_offset"]) * per_world, "px_per_world": per_world}
	var g: Dictionary = grip(side)
	if g.is_empty():
		return {}
	var per_world_g: float = float(g["px_per_world"])
	if not RigFit.hand_rig_ok(_race, side):
		var gpos: Vector2 = g["position"]
		return {"position": gpos, "direction": Vector2.from_angle(float(g["rotation"])),
			"hold_offset_px": 0.0, "px_per_world": per_world_g}
	var skel: Dictionary = RigLibrary.skeleton()
	var hands: Dictionary = skel.get("hands", {})
	var spec: Dictionary = hands.get("hold", {})
	var angles: Dictionary = spec.get("angles", {})
	var a: float = deg_to_rad(float(angles.get("sword", 0.0)))
	var frames: Dictionary = _race["frames"]
	var palm: Dictionary = frames["palm_" + side]
	var ax: Vector2 = RigFit._v(palm["ax"])
	var across: Vector2 = RigFit._perp(palm) * (-1.0 if side == "l" else 1.0)
	var dir: Vector2 = (ax * cos(a) + across * sin(a)).normalized()
	return {"position": RigFit.hold_centre(skel, _race, side, true) - _origin, "direction": dir,
		"hold_offset_px": 0.0, "px_per_world": per_world_g}


## Animated mode: put the arm group (one z) in its tree order, since same-z siblings
## draw in tree order: OverGarment, joint patches, upper arms, forearms, garment arm
## pieces by slot layer (upper before fore), open hands. Called whenever a node joins.
func _order_arm_group() -> void:
	if not _animated:
		return
	var order: Array[Node] = []
	var over: Node = get_node_or_null("OverGarment")
	if over != null:
		order.append(over)
	for prefix: String in ARM_GROUP:
		for side: String in SIDES:
			var n: Node = get_node_or_null(prefix + side)
			if n != null:
				order.append(n)
	var pieces: Array[Node] = []
	for child: Node in get_children():
		if child.has_meta("arm_rank") and not child.is_queued_for_deletion():
			pieces.append(child)
	pieces.sort_custom(func(a: Node, b: Node) -> bool:
		var ra: int = a.get_meta("arm_rank")
		var rb: int = b.get_meta("arm_rank")
		return ra < rb)
	order.append_array(pieces)
	for side: String in SIDES:
		if _open_hand.has(side):
			var hand: Node = _open_hand[side]
			order.append(hand)
	for n: Node in order:
		move_child(n, -1)


func world_scale() -> float:
	return float(_race.get("world_scale", 1.0))


## The factor held items are drawn at on top of their authored world size. By default
## gameplay's body_size_mod for this race (data/races.json), the same factor the game
## scales the weapon holder and melee reach by, so the drawn weapon matches the reach.
func held_scale() -> float:
	if _race.is_empty():
		return 1.0
	return RigFit.held_scale(_race)


## Draw held items at `s` times their authored world size instead of the race's
## body_size_mod (pass the live character's body_size_mod when it differs from the
## race's, e.g. a template or save override; s <= 0 returns to the race value). Held
## items already worn are rebuilt.
func set_held_scale(s: float) -> void:
	if _race.is_empty():
		return
	_race = _race.duplicate()          # never write into RigLibrary's cached pack
	if s > 0.0:
		_race["held_scale"] = s
	else:
		_race.erase("held_scale")
	for item_id: String in _worn.keys():
		var item: Dictionary = RigLibrary.item(item_id)
		if _is_held(item):
			_free_nodes(item_id)
			_worn[item_id] = _build_item(item_id)


## Why an item cannot be worn by this race ("" = it can).
func cannot_wear(item_id: String) -> String:
	var item: Dictionary = RigLibrary.item(item_id)
	if item.is_empty():
		return "no item pack '%s'" % item_id
	if _race.is_empty():
		return "no race set up"
	var missing: Array[String] = RigFit.missing_frames(item, RigLibrary.skeleton(), _race)
	if not missing.is_empty():
		return "race %s has no %s" % [race_id, ", ".join(missing)]
	return ""


## Put an item on. Items sharing a slot are NOT removed here: slot exclusivity
## belongs to the inventory, and torso layers legitimately stack.
func wear(item_id: String) -> bool:
	if _worn.has(item_id):
		return true
	var why: String = cannot_wear(item_id)
	if why != "":
		push_warning("RigCharacter: %s not shown: %s" % [item_id, why])
		return false
	var item: Dictionary = RigLibrary.item(item_id)
	var tex_path: String = "%s/%s" % [item["_dir"], item["art"]]
	if not ResourceLoader.exists(tex_path):
		push_warning("RigCharacter: %s has no imported art (%s)" % [item_id, tex_path])
		return false
	_worn[item_id] = [] as Array[Node]
	if _is_held(item):
		_refresh_hands()                # closes the hand; rebuilds gloves in the new pose
	_worn[item_id] = _build_item(item_id)
	_refresh_enclosed()
	_order_arm_group()
	return true


func remove(item_id: String) -> void:
	if not _worn.has(item_id):
		return
	var item: Dictionary = RigLibrary.item(item_id)
	_free_nodes(item_id)
	_worn.erase(item_id)
	if _is_held(item):
		_refresh_hands()
	_refresh_enclosed()


## True while something worn encloses the head (item.json "encloses"): the head is
## then not drawn, so nothing of it can stick out of a great helm or a deep hood.
func head_enclosed() -> bool:
	return _enclosed


## True while enclosing footwear is worn (a feet item with "encloses"): the bare feet
## are then not drawn, so no toe or claw shows past a boot.
func feet_enclosed() -> bool:
	return _feet_enclosed


func _refresh_enclosed() -> void:
	var items: Array[Dictionary] = []
	for item_id: String in _worn.keys():
		var item: Dictionary = RigLibrary.item(item_id)
		items.append(item)
	var enc: bool = RigFit.encloses(items, "head")
	_enclosed = enc
	_feet_enclosed = RigFit.encloses(items, "feet")
	# a pack without foot cut-outs keeps its feet: the boot still covers most of them
	for foot: String in _feet.keys():
		var piece: Polygon2D = _feet[foot]
		piece.visible = not _feet_enclosed
	if _head != null:
		_head.visible = not enc
	# without a `bare` overlay the body keeps its head pixels: the helm still covers the skull
	# animated mode: always the bare patch, so the head can turn with no stale head under it
	if _head_box != null and _bare != null:
		_head_box.visible = not enc and not _animated
		_bare.visible = enc or _animated


func _free_nodes(item_id: String) -> void:
	var nodes: Array = _worn[item_id]
	for n: Node in nodes:
		_unbind(n)
		remove_child(n)
		n.queue_free()


func worn() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for k: String in _worn.keys():
		out.append(k)
	return out


func item_nodes(item_id: String) -> Array:
	return _worn.get(item_id, [])


static func _is_held(item: Dictionary) -> bool:
	var slot: String = str(item.get("slot", ""))
	return slot == "main_hand" or slot == "off_hand"


# ---------------------------------------------------------------- hands

## The pose a hand is showing: "open" or "grip".
func hand_pose(side: String) -> String:
	return str(_pose.get(side, "open"))


## Force a hand's pose ("grip" = an empty fist), or pass "" to hand it back to the
## rule: a hand grips while a held item occupies it or needs it as a second hand.
func set_hand_pose(side: String, pose: String) -> void:
	if pose == "":
		_forced.erase(side)
	else:
		_forced[side] = pose
	_refresh_hands()


## Why this race cannot close its hand on a held item ("" = it can).
func cannot_grip(side: String) -> String:
	if _hand_set.is_empty():
		return "no hand set installed (Rigs/hands)"
	if not RigFit.hand_rig_ok(_race, side) or not _open_hand.has(side):
		return "race %s/%s was built without the hand rig (run tools.rigkit.build_race)" % [race_id, variant]
	return ""


func _wanted_poses() -> Dictionary:
	var want: Dictionary = {"l": "open", "r": "open"}
	var skel: Dictionary = RigLibrary.skeleton()
	for item_id: String in _worn.keys():
		var item: Dictionary = RigLibrary.item(item_id)
		if not _is_held(item):
			continue
		var side: String = str(RigFit.slot_def(item, skel)["side"])
		want[side] = RigFit.held_pose(item)
		if RigFit.held_two_handed(item):
			want["l" if side == "r" else "r"] = "grip"
	for side: String in _forced.keys():
		want[side] = _forced[side]
	for side: String in SIDES:
		if cannot_grip(side) != "":
			want[side] = "open"
	return want


func _refresh_hands() -> void:
	var want: Dictionary = _wanted_poses()
	var changed: bool = false
	for side: String in SIDES:
		if str(want[side]) == str(_pose[side]):
			continue
		changed = true
		_pose[side] = want[side]
		var grip: bool = str(want[side]) == "grip"
		if _open_hand.has(side):
			var open_hand: Polygon2D = _open_hand[side]
			open_hand.visible = not grip
		if grip and not _fist.has(side):
			var hands: Dictionary = RigLibrary.skeleton()["hands"]
			var skin: Dictionary = _race["skin"]
			var new_fist: Polygon2D = _fist_polygon("Fist_" + side, side, int(hands["z_fist"]), skin["ramp"], false)
			_fist[side] = new_fist
			_bind(new_fist, "hand_" + side)
		if _fist.has(side):
			var fist: Polygon2D = _fist[side]
			fist.visible = grip
	if not changed:
		return
	# gloves follow the hand: rebuild them in the new pose
	for item_id: String in _worn.keys():
		var item: Dictionary = RigLibrary.item(item_id)
		if str(item.get("slot", "")) == "hands":
			_free_nodes(item_id)
			_worn[item_id] = _build_item(item_id)


func _ramp_material(stops: Array, ramp: Array, cut: float) -> ShaderMaterial:
	var m: ShaderMaterial = ShaderMaterial.new()
	m.shader = RAMP_SHADER
	m.set_shader_parameter("src_stops", Vector4(float(stops[0]), float(stops[1]), float(stops[2]), float(stops[3])))
	for i: int in 4:
		var c: Array = ramp[i]
		m.set_shader_parameter("ramp%d" % i, Vector3(float(c[0]), float(c[1]), float(c[2])))
	m.set_shader_parameter("cut", cut)
	return m


## The hand set's fist on one side, drawn through a colour ramp.
func _fist_polygon(node_name: String, side: String, z: int, ramp: Array, gloved: bool) -> Polygon2D:
	var poses: Dictionary = _hand_set["poses"]
	var g: Dictionary = poses["grip"]
	var tex: Texture2D = load("%s/%s" % [_hand_set["_dir"], g["art"]])
	var mesh: Dictionary = RigFit.mesh_from_cells(g["mesh"])
	var verts: PackedVector2Array = mesh["verts"]
	var fitted: PackedVector2Array = RigFit.fist_points(_race, _hand_set, side, verts)
	var size: Array = g["size"]
	var cut: float = RigFit.glove_cut(_hand_set) / float(size[0]) if gloved else -1.0
	var poly: Polygon2D = _mesh_polygon(node_name, tex, verts, fitted, mesh["tris"], z)
	poly.material = _ramp_material(g["stops"], ramp, cut)
	return poly


func _mesh_polygon(node_name: String, tex: Texture2D, verts: PackedVector2Array, fitted: PackedVector2Array,
		tris: PackedInt32Array, z: int, keep: PackedByteArray = PackedByteArray(), keep_value: int = 0) -> Polygon2D:
	var polys: Array = []
	for t: int in range(0, tris.size(), 3):
		@warning_ignore("integer_division")
		var cell: int = t / 6
		if not keep.is_empty() and int(keep[cell]) != keep_value:
			continue
		polys.append(PackedInt32Array([tris[t], tris[t + 1], tris[t + 2]]))
	var pts: PackedVector2Array = fitted.duplicate()
	for i: int in pts.size():
		pts[i] -= _origin
	var poly: Polygon2D = Polygon2D.new()
	poly.name = node_name
	poly.texture = tex
	poly.polygon = pts
	poly.uv = verts
	poly.polygons = polys
	poly.z_index = z
	poly.z_as_relative = true
	add_child(poly)
	return poly


func _tag(node: Node, item_id: String, slot: String, side: String, part: String) -> void:
	node.set_meta("item", item_id)
	node.set_meta("slot", slot)
	node.set_meta("side", side)
	node.set_meta("part", part)


func _build_item(item_id: String) -> Array[Node]:
	var skel: Dictionary = RigLibrary.skeleton()
	var item: Dictionary = RigLibrary.item(item_id)
	var tex: Texture2D = load("%s/%s" % [item["_dir"], item["art"]])
	var mesh: Dictionary = RigFit.mesh_from_cells(item["mesh"])
	var verts: PackedVector2Array = mesh["verts"]
	var tris: PackedInt32Array = mesh["tris"]
	var slot: Dictionary = RigFit.slot_def(item, skel)
	var slot_name: String = str(item["slot"])
	var z: int = int(slot["z"])
	if slot.has("layers"):
		z += int(item.get("layer", 1)) - 1
	var nodes: Array[Node] = []
	for side: String in RigFit.slot_sides(item, skel):
		var suffix: String = ("_" + side) if side != "" else ""
		if slot_name == "hands" and RigFit.glove_ok(item, _race, side) and cannot_grip(side) == "":
			nodes.append_array(_build_glove(item_id, item, tex, side))
			continue
		var fitted: PackedVector2Array = RigFit.fit_points(item, skel, _race, verts, side)
		# the race frame this side's item rides (animated mode binds to what it resolves to)
		var on_frame: String = RigFit._target_name(item, skel, RigFit.root_frame_name(item, skel), side)
		if _is_held(item):
			var zz: Vector2i = RigFit.held_layers(item, skel, _race, side)
			if cannot_grip(side) != "":
				zz = Vector2i(z, z)
			if zz.x != zz.y:
				var tail: PackedByteArray = RigFit.held_tail(item, item["mesh"])
				var front: Polygon2D = _mesh_polygon("Item_%s%s" % [item_id, suffix], tex, verts, fitted, tris, zz.x, tail, 0)
				_tag(front, item_id, slot_name, side, "front")
				_bind(front, on_frame)
				nodes.append(front)
				if tail.has(1):
					var back: Polygon2D = _mesh_polygon("Item_%s%s_tail" % [item_id, suffix], tex, verts, fitted, tris, zz.y, tail, 1)
					_tag(back, item_id, slot_name, side, "tail")
					_bind(back, on_frame)
					nodes.append(back)
				continue
			z = zz.x
		if _animated and RigFit.is_skinned(item, skel):
			nodes.append_array(_build_skinned_pieces(item_id, item, tex, verts, fitted, tris, z))
		else:
			var poly: Polygon2D = _mesh_polygon("Item_%s%s" % [item_id, suffix], tex, verts, fitted, tris, z)
			_tag(poly, item_id, slot_name, side, "")
			_bind(poly, on_frame)
			nodes.append(poly)
		if item.has("over"):
			# the part lying ON the wearer (cape mantle, pack straps): a second picture on the
			# same frames, drawn again above torso garments (core.over_z)
			var ov: Dictionary = item["over"]
			var otex: Texture2D = load("%s/%s" % [item["_dir"], ov["art"]])
			var omesh: Dictionary = RigFit.mesh_from_cells(ov["mesh"])
			var overts: PackedVector2Array = omesh["verts"]
			var ofitted: PackedVector2Array = RigFit.fit_points(item, skel, _race, overts, side)
			var oz: int = int(slot.get("over_z", slot["z"]))
			if slot.has("layers"):
				oz += int(item.get("layer", 1)) - 1
			var opoly: Polygon2D = _mesh_polygon("Item_%s%s_over" % [item_id, suffix], otex, overts, ofitted, omesh["tris"], oz)
			_tag(opoly, item_id, slot_name, side, "over")
			_bind(opoly, on_frame)
			nodes.append(opoly)
	return nodes


## Animated mode: a fitted skinned garment (torso and legs slots) as rigid pieces, one
## Polygon2D per posed frame, named "Item_<id>__<frame>" and bound to that frame
## (docs/design/rig2_animation.md 2.4). The fit is the bind-pose fit, done once; a cell
## goes to the frame it is weighted to most and also to its second frame above 0.25
## (RigFit.skin_cells), so neighbouring pieces overlap along the seam. Frames that
## resolve to the same posed frame (leg_l, leg_r -> torso) share one piece. The torso
## piece keeps the slot's z; arm pieces join the arm group.
func _build_skinned_pieces(item_id: String, item: Dictionary, tex: Texture2D, verts: PackedVector2Array,
		fitted: PackedVector2Array, tris: PackedInt32Array, z: int) -> Array[Node]:
	var skel: Dictionary = RigLibrary.skeleton()
	var names: Array[String] = RigFit.weight_names(item, skel)
	var masks: Array[PackedByteArray] = RigFit.skin_cells(RigFit.skin_weights(item, skel, verts), tris)
	var root: String = RigPose.resolve_frame(skel, names[0])
	var order: Array[String] = []
	var by_frame: Dictionary = {}
	for j: int in names.size():
		var mask: PackedByteArray = masks[j]
		if not mask.has(1):
			continue
		var frame: String = RigPose.resolve_frame(skel, names[j])
		if not by_frame.has(frame):
			order.append(frame)
			by_frame[frame] = mask
			continue
		var merged: PackedByteArray = by_frame[frame]
		for k: int in mask.size():
			if mask[k] == 1:
				merged[k] = 1
		by_frame[frame] = merged
	var layer: int = int(item.get("layer", 1))
	var nodes: Array[Node] = []
	for frame: String in order:
		var keep: PackedByteArray = by_frame[frame]
		var on_arm: bool = frame != root
		var poly: Polygon2D = _mesh_polygon("Item_%s__%s" % [item_id, frame], tex, verts, fitted, tris,
			_arm_z() if on_arm else z, keep, 1)
		_tag(poly, item_id, str(item["slot"]), "", frame)
		if on_arm:
			# arm group order: by slot layer, upper arm before forearm, left before right
			var rank: int = layer * 4 + (0 if frame.begins_with("upperarm") else 2) + (1 if frame.ends_with("_r") else 0)
			poly.set_meta("arm_rank", rank)
		_bind(poly, frame)
		nodes.append(poly)
	return nodes


## A glove on one side: the showing hand in the glove's material, then its pieces.
func _build_glove(item_id: String, item: Dictionary, tex: Texture2D, side: String) -> Array[Node]:
	var skel: Dictionary = RigLibrary.skeleton()
	var hz: Dictionary = skel["hands"]
	var hand: Dictionary = item["hand"]
	var pose: String = hand_pose(side)
	var nodes: Array[Node] = []
	if str(hand.get("fingers", "tint")) != "none":
		var skin: Polygon2D = null
		if pose == "grip":
			skin = _fist_polygon("Item_%s_%s_hand" % [item_id, side], side, int(hz["z_glove"]), hand["ramp"], true)
		else:
			var src: Polygon2D = _open_hand[side]
			skin = src.duplicate() as Polygon2D
			skin.name = "Item_%s_%s_hand" % [item_id, side]
			skin.visible = true
			if _animated:
				skin.transform = bind_xform(src)      # the copy starts in bind pose, not the source's pose
			skin.z_index = int(hz["z_glove"])
			var race_skin: Dictionary = _race["skin"]
			skin.material = _ramp_material(race_skin["stops"], hand["ramp"], -1.0)
			add_child(skin)
		_tag(skin, item_id, "hands", side, "hand")
		_bind(skin, "hand_" + side)
		nodes.append(skin)
	var pieces: Array = hand["pieces"]
	for piece: Dictionary in pieces:
		var mesh: Dictionary = RigFit.mesh_from_cells(piece["mesh"])
		var verts: PackedVector2Array = mesh["verts"]
		var fitted: PackedVector2Array = RigFit.glove_piece_points(piece, skel, _race, _hand_set, side, pose, verts,
			str(item.get("authored_side", "r")))
		var pz: int = int(hz["z_cuff"]) if str(piece["name"]) == "cuff" else int(hz["z_back"])
		var poly: Polygon2D = _mesh_polygon("Item_%s_%s_%s" % [item_id, side, piece["name"]], tex, verts, fitted, mesh["tris"], pz)
		_tag(poly, item_id, "hands", side, str(piece["name"]))
		# the cuff rides the wrist (-> forearm), the back of the hand the palm (-> hand)
		_bind(poly, str(piece["frame"]) + "_" + side)
		nodes.append(poly)
	return nodes


## Where a held item goes, in this node's space: {position, rotation, px_per_world}.
## The weapon's own art points -Y at rotation 0 and the grip axis is the blade
## direction, matching what ProceduralCharacter does with the old rig's grip_r/l.
## With the hand rig the position is the FRONT of the closed fist along the forearm;
## a held item itself crosses the fist at its hold angle: see held_frame().
func grip(side: String) -> Dictionary:
	var frames: Dictionary = _race.get("frames", {})
	var key: String = "grip_" + side
	if not frames.has(key):
		return {}
	var f: Dictionary = frames[key]
	var ax: Vector2 = RigFit._v(f["ax"])
	return {"position": RigFit._v(f["o"]) - _origin, "rotation": ax.angle(), "px_per_world": float(f["lx"]),
		"pose": hand_pose(side)}


## Where a held item actually lies in this hand, in this node's space: {position,
## rotation, px_per_world, angle, scale, hold_offset}. `position` is the item's hold point (the back of its
## guard, or the middle of a shaft), `rotation` the tip direction: the item crosses the
## closed fist at its hold angle (item.json hold.angle or the style default in
## skeleton.json hands.hold, degrees from the forearm toward the front). Phase 2 may
## rotate it. Without the hand rig this is grip(side) with angle 0.
##
## `px_per_world` is pack px per game world px (as grip()). `scale` is the factor the
## item is drawn at on top of its authored world size (held_scale(): gameplay's
## body_size_mod): phase 3 sets the WeaponShape holder's scale to it, exactly as
## ProceduralCharacter._update_holder_scale does, so the drawn item, its hit area and
## MeleeReach agree. `hold_offset` is item.json hold.offset (authored world px between
## the hold point and Items.json grip_position) times `scale`, in game world px.
# RIG2-PHASE3 FLAG: the hold point returned here is 3-4 px from Items.json grip_position
# (`hold_offset`) and nothing here repeats ProceduralCharacter._held_item_clearance's outward
# push for short weapons. The hit area must follow the drawn weapon; how is the user's call:
# docs/rigging_rewrite.md, "FLAGGED FOR PHASE 3: weapon hitbox placement".
func held_frame(item_id: String, side: String) -> Dictionary:
	var item: Dictionary = RigLibrary.item(item_id)
	if item.is_empty() or not RigFit.is_held(item):
		return {}
	var s: float = held_scale()
	var hold: Dictionary = item.get("hold", {})
	var offset: float = float(hold.get("offset", 0.0)) * s
	if not RigFit.hand_rig_ok(_race, side):
		var g: Dictionary = grip(side)
		if not g.is_empty():
			g["angle"] = 0.0
			g["scale"] = s
			g["hold_offset"] = offset
		return g
	var skel: Dictionary = RigLibrary.skeleton()
	var f: Dictionary = RigFit.hold_frame(item, skel, _race, side)
	var ax: Vector2 = RigFit._v(f["ax"])
	return {"position": RigFit._v(f["o"]) - _origin, "rotation": ax.angle(), "px_per_world": float(f["lx"]) / maxf(s, 0.0001),
		"angle": RigFit.hold_angle(item, skel), "scale": s, "hold_offset": offset}


## Where the SECOND hand closes on a two-handed item held in `side`'s hand, in this
## node's space ({} when the item has no grip2 frame). Phase 2's arm IK reaches the
## other hand's grip frame to it; nothing moves in bind pose.
func grip_target(item_id: String, side: String) -> Dictionary:
	var item: Dictionary = RigLibrary.item(item_id)
	var iframes: Dictionary = item.get("frames", {})
	if not iframes.has("grip2") or not _race.get("frames", {}).has("grip_" + side):
		return {}
	var pts: PackedVector2Array = PackedVector2Array([RigFit._v(iframes["grip2"]["o"])])
	var fitted: PackedVector2Array = RigFit.fit_points(item, RigLibrary.skeleton(), _race, pts, side)
	return {"position": fitted[0] - _origin}
