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
## ANIMATED MODE (set_animated(true); docs/design/rig2_animation.md 7, 8 and
## docs/design/rig2_skinning.md). Two kinds of drawable:
##   RIGID  head, open hands, fists, feet, held items, headwear, gloves, boots, back
##          items, plate. Each is BOUND to one posed frame; apply_pose() assigns
##          `transform = pose * bind` and its vertices never change.
##   SKINNED  the arms with the shoulder bands of the trunk ("SkinTrunk", "SkinShoulder",
##          "SkinUpper_s", "SkinFore_s", plus "...Bare..." twins for the cells under the
##          head's box)
##          and every soft torso garment ("Item_<id>__t0", "__t1_s", "__t2_s"). Each
##          vertex blends between the torso and the arm frames of its side (RigSkin), so
##          skin and cloth stretch across shoulder and elbow as one piece. Three draw
##          tiers per mesh: trunk (the body's z, or the garment's), upper arm and
##          forearm (the arm group's z, over every torso garment). The body's trunk
##          tier is drawn in two parts: its triangles with arm weight ("SkinShoulder")
##          at trunk_over_feet's z, over feet items, the rest ("SkinTrunk") at the
##          body's z (docs/design/rig2_animation.md 7).
## The deforming cells leave "Body" and "Bare"; "Bare" replaces "HeadBox" so the head
## can turn. apply_pose() takes one pack-space Transform2D per posed frame (RigPose.fk).
## Skinning is done by the engine: the skinned polygons are attached to "Skel", a
## Skeleton2D with thirteen FLAT Bone2D children (rest = identity) whose `transform` is
## assigned from code, so a bone's transform IS its frame's posed affine (the seven
## RigSkin.BONES; the six RigSkin.SHOULDER_BONES are the shoulder band's in-between
## frames, RigSkin.shoulder_frames, made from the pose in _apply_px). There is no
## AnimationPlayer and no track anywhere (the old rig's nested-bone track bug cannot
## come back), and no autoload. `skin_mode = "cpu"` builds no skeleton and rewrites the
## polygons' vertices instead (tests, and the fallback should engine skinning differ).
## The identity pose is the bind pose. A pack without a "skinning" block keeps its arms
## on the body (warned once).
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
## is worn: the "Head" overlay is hidden ("Hair", the same overlay's hair alone, is
## shown in its place: what the helm does not cover spills out from under it) and the
## head's box of the body ("HeadBox")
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
## Animated mode, the body's skin mesh: node name per draw tier (docs/design/
## rig2_skinning.md 7). Arm tiers are one node per side ("SkinUpper_l"); triangles
## under the head's box draw the `bare` overlay from a twin node ("SkinUpperBare_l").
const SKIN_TIER_NAMES: Array[String] = ["SkinTrunk", "SkinUpper", "SkinFore"]
## The trunk tier's arm-weighted triangles (RigSkin.body "lift": the shoulder band) are
## drawn by this node (and its "...Bare" twin) at body_layers.trunk_over_feet, after
## "TrunkOverFeet" in tree order; "SkinTrunk" keeps the rest at the body's z.
const SKIN_SHOULDER_NAME: String = "SkinShoulder"
## Tree order inside the arm group (one z; same-z siblings draw in tree order): upper
## tier skin, upper tier garments by layer, fore tier skin, fore tier garments by
## layer; then the open hands. Mirrors anim_sheet's ORD_T1_SKIN .. ORD_T2_GARMENT.
const RANK_T1_SKIN: int = 10
const RANK_T1_GARMENT: int = 20
const RANK_T2_SKIN: int = 50
const RANK_T2_GARMENT: int = 60

## How skinned polygons are deformed: "bones" (Polygon2D + Skeleton2D, the engine
## skins) or "cpu" (apply_pose rewrites each polygon's vertices with RigSkin). Read
## when a character is built (setup / set_animated).
static var skin_mode: String = "bones"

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
var _head: Node2D = null                                   # the head overlay (above collars and capes); a Polygon2D when the pack has low hair
var _hair: Node2D = null                                   # the head overlay's hair alone: shown under enclosing headwear
var _head_box: Polygon2D = null                            # the head's box of the body painting
var _bare: Node2D = null                                   # the same box with the head painted out (animated: a Polygon2D without the arms)
var _enclosed: bool = false
var _feet: Dictionary = {}                                 # "foot_l"/"foot_r" -> Polygon2D (cut-out of the body)
var _feet_enclosed: bool = false
var _animated: bool = false                                # survives setup() / clear()
var _skin_ok: bool = false                                 # animated and the pack has a skinning block
var _skin_cpu: bool = false                                # this character was built with skin_mode "cpu"
var _skel: Skeleton2D = null                               # "Skel" (bones mode)
var _bones: Dictionary = {}                                # posed frame -> Bone2D
var _sh_bones: Array[Bone2D] = []                          # RigSkin.SHOULDER_BONES (bones mode), posed in _apply_px
var _skinned: Dictionary = {}                              # Polygon2D -> RigSkin.plan (bind vertices in node space, side, weights)
var _under: Dictionary = {"l": false, "r": false}          # side -> its arm is behind the shoulder line (RigSkin.arms_behind)
var _seq: int = 0                                          # build order of arm-group nodes
var _fk_plan: RigPose.FkPlan = null                        # RigPose.fk's constants for this pack
var _bow_string: Node2D = null                             # "BowString": the drawn string (set_bow_string), made on first use
var _bow_pts: PackedVector2Array = PackedVector2Array()    # the points it shows (node space), empty = hidden
# apply_pose's flat copies of _bound and _bones (rebuilt when a node is bound or unbound)
var _b_dirty: bool = true
var _b_nodes: Array[Node2D] = []
var _b_frame: PackedInt32Array = PackedInt32Array()        # index into RigPose.POSED, POSED.size() = a frame no pose carries
var _b_bind: Array[Transform2D] = []
var _b_plain: PackedByteArray = PackedByteArray()          # 1 = the bind transform is the identity
var _b_n_plain: int = 0                                    # the lists are sorted: this many plain nodes come first
var _node_plan: RigPose.FkPlan = null                      # RigPose.fk_into's constants in this node's space
var _posed_stale: bool = false                             # _px is newer than _posed (pose_flat / pose_xforms)
## Goes up whenever a pose is applied or lost (apply_pose, pose_flat, pose_xforms,
## setup, clear). RigAnimator reads it to know its last pose is still the one shown.
var pose_serial: int = 0
var _px_loose: bool = true                                 # _px may hold frames _node_plan does not write (apply_pose)
var _bone_nodes: Array[Bone2D] = []
var _bone_frame: PackedInt32Array = PackedInt32Array()
var _px: Array[Transform2D] = []                           # the pose per POSED index, node space (+ one identity)
# RigSkin.arms_behind's constants in node space: the trunk's front, shoulder and elbow per side
var _ab_front: Vector2 = Vector2.ZERO
var _ab_shoulder: PackedVector2Array = PackedVector2Array()
var _ab_elbow: PackedVector2Array = PackedVector2Array()
var _ab_len: PackedFloat32Array = PackedFloat32Array()
var _ab_frames: PackedInt32Array = PackedInt32Array()      # POSED index of torso, upperarm_l, forearm_l, upperarm_r, forearm_r
var _bound: Dictionary = {}                                # Node2D -> [posed frame name, bind Transform2D]
var _posed: Dictionary = {}                                # posed frame -> Transform2D in node space (last apply_pose)

static var _unsplit_logged: Dictionary = {}                # "race/variant" -> true: warned once
static var _frame_index: Dictionary = {}                   # posed frame name -> index into RigPose.POSED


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
	# animated: hair lying loose beside an arm leaves the head and is drawn low (RigSkin.low_hair)
	var low: Dictionary = {}
	if _skin_ok:
		low = RigSkin.low_hair(_race)
	if overlays.has("head"):
		var head: Dictionary = overlays["head"]
		if low.is_empty():
			_head = _sprite("Head", str(head["file"]), RigFit._v(head["offset"]), int(layers["head"]))
		else:
			_head = _overlay_cut("Head", str(head["file"]), RigFit._v(head["offset"]), int(layers["head"]), low, false)
			var hair_low: Polygon2D = _overlay_cut("HairLow", str(head["file"]), RigFit._v(head["offset"]), int(layers["body"]), low, true)
			if hair_low != null:
				_bind(hair_low, "torso")
				# straight after Body and Bare, before the skin mesh and the feet
				var at: int = _body.get_index() + 1 if _body != null else 0
				for nm: String in ["HeadBox", "Bare"]:
					var prev: Node = get_node_or_null(nm)
					if prev != null:
						at = maxi(at, prev.get_index() + 1)
				move_child(hair_low, at)
		_bind(_head, "head")
	if overlays.has("hair"):
		var hair: Dictionary = overlays["hair"]
		if low.is_empty():
			_hair = _sprite("Hair", str(hair["file"]), RigFit._v(hair["offset"]), int(layers["head"]))
		else:
			_hair = _overlay_cut("Hair", str(hair["file"]), RigFit._v(hair["offset"]), int(layers["head"]), low, false)
		_bind(_hair, "head")
		if _hair != null:
			_hair.visible = false
	if overlays.has("trunk") and layers.has("trunk_over_feet"):
		var trunk: Dictionary = overlays["trunk"]
		_bind(_sprite("TrunkOverFeet", str(trunk["file"]), RigFit._v(trunk["offset"]), int(layers["trunk_over_feet"])), "torso")
		# the shoulder band shares its z and draws over it (same-z siblings: tree order)
		for nm: String in [SKIN_SHOULDER_NAME + "Bare", SKIN_SHOULDER_NAME]:
			var sh: Node = get_node_or_null(nm)
			if sh != null:
				move_child(sh, -1)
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
## Animated mode: the deforming cells of the skin mesh (the arms and the shoulder
## bands, RigSkin.core_rects) leave "Body" too and are drawn by the skinned "Skin*"
## polygons; the open hands join the arm group's z. "HeadBox" is hidden and "Bare"
## shown in its place, as a polygon with the same cells and the hands cut out of it
## (the head's box reaches over the arms on many packs, and a copy of an arm left
## under the head would stay behind when the arm moves).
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
	_skin_ok = _animated and _skin_ready()
	_skin_cpu = skin_mode == "cpu"
	var core: Array[Rect2] = []
	if _skin_ok:
		core = RigSkin.core_rects(RigSkin.block(_race))
		if rest.is_empty():
			rest.append(Rect2(Vector2.ZERO, _race_size()))
		rest = RigFit.cut_rects(rest, core)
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
			_bare = _bare_polygon(str(bare["file"]), box, parts, core, z)
			_head_box.visible = _bare == null
		else:
			_bare = _sprite("Bare", str(bare["file"]), box.position, z)
			if _bare != null:
				_bare.visible = false
		_bind(_bare, "torso")
	if _skin_ok:
		_build_skin(tex, z)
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
	return body


## Animated mode: true when the pack can be skinned. A pack built before
## tools.rigkit.skin is logged once and keeps its arms on the body.
func _skin_ready() -> bool:
	if RigSkin.usable(_race):
		return true
	var key: String = "%s/%s" % [race_id, variant]
	if not _unsplit_logged.has(key):
		_unsplit_logged[key] = true
		push_warning("RigCharacter: %s has no skinning block (run python -m tools.rigkit.skin); its arms stay on the body" % key)
	return false


## Animated mode: the skeleton (bones mode) and the body's skin mesh, one polygon per
## draw tier, arm side and texture (docs/design/rig2_skinning.md 5, 7, 8.3).
func _build_skin(body_tex: Texture2D, z: int) -> void:
	var data: Dictionary = RigLibrary.body_skin(_race)
	if data.is_empty():
		return
	var frames: Dictionary = _race["frames"]
	var torso: Dictionary = frames["torso"]
	var torso_ax: Vector2 = RigFit._v(torso["ax"])
	_ab_front = Vector2(-torso_ax.y, torso_ax.x)
	_ab_shoulder.clear()
	_ab_elbow.clear()
	_ab_len.clear()
	for arm_side: String in SIDES:
		var fu: Dictionary = frames["upperarm_" + arm_side]
		var ff: Dictionary = frames["forearm_" + arm_side]
		_ab_shoulder.append(RigFit._v(fu["o"]) - _origin)
		_ab_elbow.append(RigFit._v(ff["o"]) - _origin)
		_ab_len.append(float(fu["lx"]))
	_b_dirty = true
	if not _skin_cpu:
		_skel = Skeleton2D.new()
		_skel.name = "Skel"
		add_child(_skel)
		_sh_bones.clear()
		for bone_name: String in RigSkin.all_bones():
			var bone: Bone2D = Bone2D.new()
			bone.name = bone_name
			bone.set_autocalculate_length_and_angle(false)
			bone.set_length(1.0)
			bone.rest = Transform2D.IDENTITY
			_skel.add_child(bone)
			if RigSkin.SHOULDER_BONES.has(bone_name):
				_sh_bones.append(bone)
				continue
			_bones[bone_name] = bone
			_sync_posed()
			if _posed.has(bone_name):
				var x: Transform2D = _posed[bone_name]
				bone.transform = x
		_sync_posed()
		_pose_shoulder_bones(RigSkin.bone_xforms(_posed, _ab_shoulder) if not _posed.is_empty() else [])
	var box: Rect2 = RigFit.head_box(_race)
	var bare_tex: Texture2D = null
	var overlays: Dictionary = _race.get("overlays", {})
	if overlays.has("bare"):
		var bare: Dictionary = overlays["bare"]
		var bare_path: String = RigLibrary.race_file(_race, str(bare["file"]))
		if bare_path != "":
			bare_tex = load(bare_path)
	var tiers: Array = data["tiers"]
	var flags: Array = data["bare"]
	var lifts: Array = data["lift"]
	var side: PackedByteArray = data["side"]
	var arm_z: int = _arm_z()
	var lift_z: int = _lift_z(z)
	for tier: int in 3:
		var tris: PackedInt32Array = tiers[tier]
		var fl: PackedByteArray = flags[tier]
		# the trunk tier in two parts: its triangles with no arm weight at the body's z, then
		# the arm-weighted ones (the shoulder band, "SkinShoulder") at trunk_over_feet's z
		for lift_pass: int in ([0, 1] if tier == 0 else [-1]):
			var part: PackedInt32Array = tris if lift_pass < 0 else _pick_tris(tris, side, -1, lifts[0], lift_pass)
			var part_fl: PackedByteArray = fl if lift_pass < 0 else _pick_flags(fl, lifts[0], lift_pass)
			# the cells under the head's box first: they lie nearer the trunk (lower c)
			for bare_pass: int in [1, 0]:
				if bare_pass == 1 and bare_tex == null:
					continue
				for si: int in (1 if tier == 0 else 2):
					var want: PackedByteArray = part_fl if bare_tex != null else PackedByteArray()
					var mine: PackedInt32Array = _pick_tris(part, side, -1 if tier == 0 else si, want, bare_pass)
					if mine.is_empty():
						continue
					var node_name: String = (SKIN_SHOULDER_NAME if lift_pass == 1 else SKIN_TIER_NAMES[tier]) + ("Bare" if bare_pass == 1 else "")
					if tier > 0:
						node_name += "_" + SIDES[si]
					var tz: int = arm_z if tier > 0 else (lift_z if lift_pass == 1 else z)
					var poly: Polygon2D = _skin_polygon(node_name, bare_tex if bare_pass == 1 else body_tex, data, mine,
						tz, box.position if bare_pass == 1 else Vector2.ZERO, true)
					poly.set_meta("skin_tier", tier)
					if tier > 0:
						_arm_meta(poly, (RANK_T1_SKIN if tier == 1 else RANK_T2_SKIN) - bare_pass, SIDES[si])


## The triangles (three indices each) of `tris` whose first corner is on arm side `s`
## (-1 = either) and whose flag is `flag` (`flags` empty = any).
static func _pick_tris(tris: PackedInt32Array, side: PackedByteArray, s: int, flags: PackedByteArray, flag: int) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	for t: int in range(0, tris.size(), 3):
		if s >= 0 and int(side[tris[t]]) != s:
			continue
		@warning_ignore("integer_division")
		if not flags.is_empty() and int(flags[t / 3]) != flag:
			continue
		out.append(tris[t])
		out.append(tris[t + 1])
		out.append(tris[t + 2])
	return out


## The flags of `flags` (one per triangle) whose triangle's `lift` flag is `flag`: the
## flag list of _pick_tris(tris, side, -1, lift, flag).
static func _pick_flags(flags: PackedByteArray, lift: PackedByteArray, flag: int) -> PackedByteArray:
	var out: PackedByteArray = PackedByteArray()
	for i: int in flags.size():
		if int(lift[i]) == flag:
			out.append(flags[i])
	return out


## An arm-group node (the arm z, tree order by `rank` then build order). `side` = "l" /
## "r" marks a SOFT arm tier: it drops under the trunk's garments while that arm is
## behind the shoulder line (apply_pose); "" = it never does.
func _arm_meta(node: Node, rank: int, side: String) -> void:
	node.set_meta("arm_rank", rank)
	node.set_meta("arm_seq", _seq)
	_seq += 1
	if side != "":
		node.set_meta("arm_side", side)


## One Polygon2D drawing the triangles `tris` of a skin mesh `data` (RigSkin.body /
## RigSkin.garment: vertices in pack px), holding only the vertices they use, in
## first-use order. `skinned` true: its vertices blend between the posed frames (bones
## mode: attached to "Skel" with one weight array per bone used; cpu mode: rewritten by
## apply_pose). False: a rigid piece bound to the torso. `uv_off` is subtracted from
## the mesh's UVs (the `bare` overlay's offset).
func _skin_polygon(node_name: String, tex: Texture2D, data: Dictionary, tris: PackedInt32Array, z: int,
		uv_off: Vector2, skinned: bool) -> Polygon2D:
	var verts: PackedVector2Array = data["verts"]
	var uvs: PackedVector2Array = data["uvs"]
	var side: PackedByteArray = data["side"]
	var w: PackedFloat32Array = data["w"]
	var remap: PackedInt32Array = PackedInt32Array()
	remap.resize(verts.size())
	remap.fill(-1)
	var pts: PackedVector2Array = PackedVector2Array()
	var puv: PackedVector2Array = PackedVector2Array()
	var pside: PackedByteArray = PackedByteArray()
	var pw: PackedFloat32Array = PackedFloat32Array()
	var psrc: PackedInt32Array = PackedInt32Array()
	var polys: Array = []
	for t: int in range(0, tris.size(), 3):
		var ids: PackedInt32Array = PackedInt32Array([0, 0, 0])
		for k: int in 3:
			var src: int = tris[t + k]
			if remap[src] < 0:
				remap[src] = pts.size()
				psrc.append(src)
				pts.append(verts[src] - _origin)
				puv.append(uvs[src] - uv_off)
				pside.append(side[src])
				for q: int in 4:
					pw.append(w[src * 4 + q])
			ids[k] = remap[src]
		polys.append(ids)
	var poly: Polygon2D = Polygon2D.new()
	poly.name = node_name
	poly.texture = tex
	poly.polygon = pts
	poly.uv = puv
	poly.polygons = polys
	poly.z_index = z
	poly.z_as_relative = true
	if not skinned:
		add_child(poly)
		_bind(poly, "torso")
		return poly
	var plan: Dictionary = RigSkin.plan(pts, pside, pw, _ab_shoulder)
	plan["src"] = psrc
	_skinned[poly] = plan
	if _skin_cpu:
		_sync_posed()
		if not _posed.is_empty():
			poly.polygon = RigSkin.deform_plan(plan, _posed)
	else:
		var names: Array[String] = RigSkin.all_bones()
		var weights: Dictionary = RigSkin.bone_weights(plan)
		for b: int in RigSkin.N_BONES:
			if weights.has(b):
				var bw: PackedFloat32Array = weights[b]
				poly.add_bone(NodePath(names[b]), bw)
		poly.skeleton = NodePath("../Skel")
	add_child(poly)
	return poly


## Bones mode: the shoulder band's in-between bones from RigSkin.bone_xforms output
## (nothing to do on an empty or partial pose: they stay where they are).
func _pose_shoulder_bones(bx: Array) -> void:
	if bx.size() < RigSkin.N_BONES:
		return
	for k: int in _sh_bones.size():
		var x: Variant = bx[RigSkin.BONES.size() + k]
		if x != null:
			_sh_bones[k].transform = x


## The z of the arm group (animated mode): the over-garment anatomy layer.
func _arm_z() -> int:
	var layers: Dictionary = RigLibrary.skeleton()["body_layers"]
	return int(layers["arms_over_garments"])


## Animated mode: the z of the skin that moves with an arm but is not in the arm group:
## the trunk tier's shoulder band ("SkinShoulder") and the soft arm tiers of an arm
## behind the shoulder line. trunk_over_feet's z: over feet items (an arm swung across
## the legs never takes its shoulder under a boot), under every torso garment. `fallback`
## (the body's z) for a skeleton without that layer.
func _lift_z(fallback: int) -> int:
	var layers: Dictionary = RigLibrary.skeleton()["body_layers"]
	return int(layers.get("trunk_over_feet", fallback))


## Animated mode's "Bare": the `bare` overlay as a polygon over the head's box with
## the given cut-outs (open hands) and rectangles (the skin mesh's deforming cells)
## removed. Null when the file is missing.
func _bare_polygon(file_name: String, box: Rect2, cuts: Array[Dictionary], core: Array[Rect2], z: int) -> Polygon2D:
	var path: String = RigLibrary.race_file(_race, file_name)
	if path == "":
		push_warning("RigCharacter: %s/%s has no %s" % [race_id, variant, file_name])
		return null
	var quads: Array[Rect2] = [box]
	for cut: Dictionary in cuts:
		quads = RigFit.cut_part(quads, cut)
	quads = RigFit.cut_rects(quads, core)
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


## An overlay drawn as a polygon with the cells of the cut-out `part` (pack px) taken
## out of it (`keep` false: "Head", "Hair") or as those cells alone (`keep` true:
## "HairLow"). The two abut exactly and never reach outside the texture. Null when the
## file is missing or nothing is left.
func _overlay_cut(node_name: String, file_name: String, offset: Vector2, z: int, part: Dictionary, keep: bool) -> Polygon2D:
	var path: String = RigLibrary.race_file(_race, file_name)
	if path == "":
		push_warning("RigCharacter: %s/%s has no %s" % [race_id, variant, file_name])
		return null
	var tex: Texture2D = load(path)
	var box: Rect2 = Rect2(offset, tex.get_size())
	var quads: Array[Rect2] = []
	if keep:
		for q: Rect2 in RigFit.part_quads(part, 0.0):
			var c: Rect2 = q.intersection(box)
			if c.has_area():
				quads.append(c)
	else:
		var whole: Array[Rect2] = [box]
		quads = RigFit.cut_part(whole, part, 0.0)
	if quads.is_empty():
		return null
	return _quad_polygon(node_name, tex, quads, z, offset)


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
	_hair = null
	_head_box = null
	_bare = null
	_enclosed = false
	_feet = {}
	_feet_enclosed = false
	_skin_ok = false
	_skel = null
	_bones.clear()
	_sh_bones.clear()
	_skinned.clear()
	_under = {"l": false, "r": false}
	_seq = 0
	_fk_plan = null
	_bow_string = null
	_bow_pts = PackedVector2Array()
	_node_plan = null
	pose_serial += 1
	_posed_stale = false
	_px_loose = true
	_b_dirty = true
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
	_sync_posed()
	_bound[node] = [frame, bind]
	_b_dirty = true
	if _posed.has(frame):
		var x: Transform2D = _posed[frame]
		node.transform = x * bind


func _unbind(node: Node) -> void:
	_bound.erase(node)
	_b_dirty = true


## apply_pose's flat lists: the bound nodes with their frame as an index, and the bones.
func _flatten_bound() -> void:
	_b_dirty = false
	if _frame_index.is_empty():
		for i: int in RigPose.POSED.size():
			_frame_index[RigPose.POSED[i]] = i
	var none: int = RigPose.POSED.size()
	_px.resize(none + 1)
	_px[none] = Transform2D.IDENTITY
	_b_nodes.clear()
	_b_bind.clear()
	_b_frame.resize(_bound.size())
	_b_plain.resize(_bound.size())
	var i: int = 0
	# the nodes whose bind transform is the identity first (apply: no multiply)
	for plain: int in [1, 0]:
		for node: Node2D in _bound.keys():
			var entry: Array = _bound[node]
			var bind: Transform2D = entry[1]
			if (1 if bind == Transform2D.IDENTITY else 0) != plain:
				continue
			_b_nodes.append(node)
			_b_bind.append(bind)
			_b_frame[i] = int(_frame_index.get(str(entry[0]), none))
			_b_plain[i] = plain
			i += 1
		if plain == 1:
			_b_n_plain = i
	_ab_frames.clear()
	for frame_name: String in ["torso", "upperarm_l", "forearm_l", "upperarm_r", "forearm_r"]:
		_ab_frames.append(int(_frame_index.get(frame_name, none)))
	_bone_nodes.clear()
	_bone_frame.resize(_bones.size())
	i = 0
	for bone_name: String in _bones.keys():
		var bone: Bone2D = _bones[bone_name]
		_bone_nodes.append(bone)
		_bone_frame[i] = int(_frame_index.get(bone_name, none))
		i += 1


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
	if _b_dirty:
		_flatten_bound()
	_posed.clear()
	var none: int = _px.size() - 1
	for i: int in none:
		_px[i] = Transform2D.IDENTITY
	for key: Variant in xforms:
		var x: Transform2D = xforms[key]
		# into node space: translate(-origin) * x * translate(origin)
		var xn: Transform2D = Transform2D(x.x, x.y, x.basis_xform(_origin) + x.origin - _origin)
		_posed[key] = xn
		var fi: int = _frame_index.get(key, none)
		if fi != none:
			_px[fi] = xn
	_posed_stale = false
	_px_loose = true
	_apply_px()


## RigPose.fk + apply_pose in one step for a FLAT sample (RigPose FLAT;
## RigClips.sample_flat, RigPose.flat_of): the same pose, with no dictionary read or
## made. This is the call for a character posed every frame. Does nothing in static mode.
func pose_flat(sample: PackedFloat64Array) -> void:
	if not _animated or _race.is_empty():
		return
	if _b_dirty:
		_flatten_bound()
	if _node_plan == null:
		_node_plan = RigLibrary.fk_plan_node(_race)
	if _px_loose:
		_px_loose = false
		for i: int in _px.size():
			_px[i] = Transform2D.IDENTITY
	RigPose.fk_into(_node_plan, sample, _px)
	_posed_stale = true
	_apply_px()


## Pose from transforms that are already in THIS NODE's space, one per RigPose.POSED
## index (what posed_xforms returns; a frame the pack lacks: the identity). For a pose
## computed once and shared by every character of a pack (RigAnimator's loop cache).
func pose_xforms(xforms: Array[Transform2D]) -> void:
	if not _animated or _race.is_empty():
		return
	if _b_dirty:
		_flatten_bound()
	if _node_plan == null:
		_node_plan = RigLibrary.fk_plan_node(_race)
	var none: int = RigPose.POSED.size()
	_px.assign(xforms)
	if _px.size() != none + 1:
		_px.resize(none + 1)
	_px[none] = Transform2D.IDENTITY
	_px_loose = true
	_posed_stale = true
	_apply_px()


## The pose last applied as pose_xforms takes it: a copy, one transform per
## RigPose.POSED index, in this node's space.
func posed_xforms() -> Array[Transform2D]:
	if _b_dirty:
		_flatten_bound()
	var out: Array[Transform2D] = _px.duplicate()
	out.resize(RigPose.POSED.size())
	return out


## The pose a FLAT sample gives this character's pack, as pose_xforms takes it, without
## applying it.
func fk_flat(sample: PackedFloat64Array) -> Array[Transform2D]:
	var out: Array[Transform2D] = []
	out.resize(RigPose.POSED.size() + 1)
	if _race.is_empty():
		return out
	if _node_plan == null:
		_node_plan = RigLibrary.fk_plan_node(_race)
	RigPose.fk_into(_node_plan, sample, out)
	return out


## _posed brought up to date with _px after pose_flat / pose_xforms (they do not fill
## the dictionary: only _bind, posed_xform and the cpu skin read it).
func _sync_posed() -> void:
	if not _posed_stale:
		return
	_posed_stale = false
	_posed.clear()
	if _node_plan == null:
		return
	for fi: int in _node_plan.frames:
		_posed[RigPose.POSED[fi]] = _px[fi]


## _px onto the bound nodes, the bones and the arm draw order.
func _apply_px() -> void:
	pose_serial += 1
	var px: Array[Transform2D] = _px
	for i: int in _b_n_plain:
		_b_nodes[i].transform = px[_b_frame[i]]
	for i: int in range(_b_n_plain, _b_nodes.size()):
		_b_nodes[i].transform = px[_b_frame[i]] * _b_bind[i]
	if not _skin_ok:
		return
	for i: int in _bone_nodes.size():
		_bone_nodes[i].transform = px[_bone_frame[i]]
	if not _sh_bones.is_empty():
		# the shoulder band's in-between bones (RigSkin.shoulder_frames), from the torso, the
		# shoulder_<s> frame and the upper arm (RigPose.POSED order: X_SIDE + X_PER_SIDE * s
		# + 0 upper arm, + 3 shoulder)
		for si: int in 2:
			var b: int = RigPose.X_SIDE + RigPose.X_PER_SIDE * si
			var q: Array[Transform2D] = RigSkin.shoulder_frames(px[RigPose.X_TORSO], px[b + 3], px[b], _ab_shoulder[si])
			for k: int in q.size():
				_sh_bones[3 * si + k].transform = q[k]
	if _skin_cpu:
		_sync_posed()
		for poly: Polygon2D in _skinned.keys():
			var plan: Dictionary = _skinned[poly]
			poly.polygon = RigSkin.deform_plan(plan, _posed)
	# an arm whose elbow is behind the shoulder line goes under the trunk's garments
	# (RigSkin.arms_behind, on this pack's constants)
	var front: Vector2 = px[_ab_frames[0]].basis_xform(_ab_front)
	var changed: bool = false
	for si: int in 2:
		var d: Vector2 = px[_ab_frames[2 + si * 2]] * _ab_elbow[si] - px[_ab_frames[1 + si * 2]] * _ab_shoulder[si]
		var behind: bool = d.dot(front) / _ab_len[si] < RigSkin.ARM_BEHIND
		if behind != bool(_under[SIDES[si]]):
			_under[SIDES[si]] = behind
			changed = true
	if changed:
		_order_arm_group()


## Every skinned polygon (animated mode), in tree order.
func skinned_nodes() -> Array[Polygon2D]:
	var out: Array[Polygon2D] = []
	for child: Node in get_children():
		if _skinned.has(child):
			var poly: Polygon2D = child as Polygon2D
			out.append(poly)
	return out


## A skinned polygon's bind data: {"verts": bind vertices in this node's space, "side":
## 0 / 1 per vertex, "w": four weights per vertex over RigSkin.bone_of(side, 0..3),
## "src": each vertex's index in the mesh it was taken from (RigSkin.body /
## RigSkin.garment)} (plus RigSkin.plan's private keys). {} for any other node. Read only.
func skin_bind(node: Node) -> Dictionary:
	if not _skinned.has(node):
		return {}
	var plan: Dictionary = _skinned[node]
	return plan


## True while that side's soft arm tiers are drawn under the trunk's garments: the
## posed elbow is behind the shoulder line (RigSkin.arms_behind).
func arm_under(side: String) -> bool:
	return bool(_under.get(side, false))


## The transform last applied to a frame, in this node's space (identity before the
## first apply_pose and for a frame that pose did not carry). Any frame name: a
## non-posed one answers for the posed frame it follows (grip_r -> hand_r).
func posed_xform(frame: String) -> Transform2D:
	var f: String = RigPose.resolve_frame(RigLibrary.skeleton(), frame)
	_sync_posed()
	if _posed.has(f):
		var x: Transform2D = _posed[f]
		return x
	return Transform2D.IDENTITY


## posed_xform for a posed frame given as its index into RigPose.POSED: no name
## look-up and no dictionary, for a caller that asks every frame (Rig2Bridge's grip
## anchors). The identity before the first pose and for a frame the pack lacks.
func posed_at(index: int) -> Transform2D:
	if _b_dirty:
		_flatten_bound()
	if index < 0 or index >= _px.size():
		return Transform2D.IDENTITY
	return _px[index]


## RigPose.fk of a sample for this character's pack: {posed frame: Transform2D} in pack
## space, ready for apply_pose. The same as RigPose.fk(race_frames(), sample), on the
## pack's cached constants (use this one every frame).
func fk(sample: Dictionary) -> Dictionary:
	if _fk_plan == null:
		_fk_plan = RigLibrary.fk_plan(_race)
	return RigPose.fk_planned(_fk_plan, sample)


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


## Animated mode: put the arm group in its tree order, since same-z siblings draw in
## tree order (docs/design/rig2_skinning.md 7; anim_sheet.PosedRig.draw_order):
##   OverGarment
##   the soft arm tiers of a side whose arm is BEHIND the shoulder line, at
##     trunk_over_feet's z (after TrunkOverFeet and SkinShoulder, over feet items, under
##     every torso garment), in build order
##   every other arm-tier node at the arm z, by rank (upper tier: skin, garments by
##     layer; fore tier: the same), then build order
##   the open hands, then the feet
## Called whenever a node joins and when an arm crosses the shoulder line.
func _order_arm_group() -> void:
	if not _animated:
		return
	var order: Array[Node] = []
	var over: Node = get_node_or_null("OverGarment")
	if over != null:
		order.append(over)
	var layers: Dictionary = RigLibrary.skeleton()["body_layers"]
	var under_z: int = _lift_z(int(layers["body"]))
	var arm_z: int = int(layers["arms_over_garments"])
	var under: Array[Node] = []
	var pieces: Array[Node] = []
	for child: Node in get_children():
		if not child.has_meta("arm_rank") or child.is_queued_for_deletion():
			continue
		var is_under: bool = false
		if child.has_meta("arm_side"):
			is_under = bool(_under.get(str(child.get_meta("arm_side")), false))
		var n2: Node2D = child as Node2D
		n2.z_index = under_z if is_under else arm_z
		if is_under:
			under.append(child)
		else:
			pieces.append(child)
	under.sort_custom(func(a: Node, b: Node) -> bool:
		var sa: int = a.get_meta("arm_seq")
		var sb: int = b.get_meta("arm_seq")
		return sa < sb)
	pieces.sort_custom(func(a: Node, b: Node) -> bool:
		var ra: int = a.get_meta("arm_rank")
		var rb: int = b.get_meta("arm_rank")
		if ra != rb:
			return ra < rb
		var sa: int = a.get_meta("arm_seq")
		var sb: int = b.get_meta("arm_seq")
		return sa < sb)
	order.append_array(under)
	order.append_array(pieces)
	for side: String in SIDES:
		if _open_hand.has(side):
			var hand: Node = _open_hand[side]
			order.append(hand)
	if _skin_ok:
		for foot: String in _feet.keys():
			var foot_node: Node = _feet[foot]
			order.append(foot_node)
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
## then not drawn, so nothing of it can stick out of a great helm or a deep hood. Its
## hair is (the `hair` overlay, node "Hair").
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
	if _hair != null:
		_hair.visible = enc
	# without a `bare` overlay the body keeps its head pixels: the helm still covers the skull
	# animated mode: always the bare patch, so the head can turn with no stale head under it
	if _head_box != null and _bare != null:
		_head_box.visible = not enc and not _animated
		_bare.visible = enc or _animated


func _free_nodes(item_id: String) -> void:
	var nodes: Array = _worn[item_id]
	for n: Node in nodes:
		_unbind(n)
		_skinned.erase(n)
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
		if _skin_ok and slot_name == "torso" and RigSkin.skin_mode(item, skel) != "pieces":
			# soft: one cloth on the body's weight field; rigid: on the torso, the overhang
			# past the upper lift line drawn over the arm (docs/design/rig2_skinning.md 6)
			nodes.append_array(_build_skin_garment(item_id, item, tex, z))
			continue
		var fitted: PackedVector2Array = RigFit.fit_points(item, skel, _race, verts, side)
		# the race frame this side's item rides (animated mode binds to what it resolves to)
		var on_frame: String = RigFit._target_name(item, skel, RigFit.root_frame_name(item, skel), side)
		if _is_held(item):
			var utex: Texture2D = null
			if item.has("under"):
				utex = load("%s/%s" % [item["_dir"], item["under"]["art"]])
			if utex != null:
				# the part the arm passes over (a bow's string): a second picture on the same
				# frames, drawn under the arms (RigFit.under_z / core.under_z)
				var un: Dictionary = item["under"]
				var umesh: Dictionary = RigFit.mesh_from_cells(un["mesh"])
				var uverts: PackedVector2Array = umesh["verts"]
				var ufitted: PackedVector2Array = RigFit.fit_points(item, skel, _race, uverts, side)
				var upoly: Polygon2D = _mesh_polygon("Item_%s%s_under" % [item_id, suffix], utex, uverts, ufitted,
					umesh["tris"], RigFit.under_z(item, skel))
				_tag(upoly, item_id, slot_name, side, "under")
				_bind(upoly, on_frame)
				nodes.append(upoly)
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


## Animated mode: a torso garment on the skin mesh's weights (RigSkin.garment), one
## polygon per draw tier: "Item_<id>__t0" (trunk, the slot's z), "Item_<id>__t1_s" and
## "Item_<id>__t2_s" (upper arm and forearm of side s, the arm group). A "soft" item
## is skinned: body and sleeves are one mesh that cannot come apart. A "rigid" item
## (plate) stays on the torso; its part past the upper lift line is still drawn in the
## arm group, over the arm sliding under it.
func _build_skin_garment(item_id: String, item: Dictionary, tex: Texture2D, z: int) -> Array[Node]:
	var g: Dictionary = RigLibrary.garment_skin(_race, item_id)
	var soft: bool = str(g["mode"]) == "soft"
	var tiers: Array = g["tiers"]
	var side: PackedByteArray = g["side"]
	var layer: int = int(item.get("layer", 1))
	var none: PackedByteArray = PackedByteArray()
	var nodes: Array[Node] = []
	for tier: int in 3:
		var tris: PackedInt32Array = tiers[tier]
		for si: int in (1 if tier == 0 else 2):
			var mine: PackedInt32Array = tris if tier == 0 else _pick_tris(tris, side, si, none, 0)
			if mine.is_empty():
				continue
			var node_name: String = "Item_%s__t%d" % [item_id, tier]
			if tier > 0:
				node_name += "_" + SIDES[si]
			var poly: Polygon2D = _skin_polygon(node_name, tex, g, mine, z if tier == 0 else _arm_z(), Vector2.ZERO, soft)
			_tag(poly, item_id, "torso", "" if tier == 0 else SIDES[si], "t%d" % tier)
			poly.set_meta("skin_tier", tier)
			if tier > 0:
				_arm_meta(poly, (RANK_T1_GARMENT if tier == 1 else RANK_T2_GARMENT) + layer, SIDES[si] if soft else "")
			nodes.append(poly)
	return nodes


## Animated mode, item.json "skin": "pieces" (and legs items, and any skinned garment
## on a pack without a skinning block): a fitted skinned garment as rigid pieces, one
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
			# arm group order: with the garments of its tier, by slot layer
			_arm_meta(poly, (RANK_T1_GARMENT if frame.begins_with("upperarm") else RANK_T2_GARMENT) + layer, "")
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
# Hit areas (Option A, docs/rigging_rewrite.md 3.6, done 2026-12-07): the game's weapon
# holder is put at `position` shifted along `rotation` by `hold_offset` (the Items.json
# grip_position point; Rig2Bridge._hold_point / place_holders), so the WeaponShape's hit area
# is under the drawn weapon and grip_position and every reach number stay as they are. The
# old rig's outward push (ProceduralCharacter._held_item_clearance) is not repeated.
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
## node's space ({} when the item has no grip2). The point lives in hold.grip2 (ingest
## writes it there; a grip2 FRAME would ask every race for a grip2 frame); a legacy
## frames.grip2 is still read (RigFit.grip2_point). two_hand_spec carries it to the
## animator, whose second-hand layer closes the off fist on it.
func grip_target(item_id: String, side: String) -> Dictionary:
	var item: Dictionary = RigLibrary.item(item_id)
	if item.is_empty():
		return {}
	var g2: Vector2 = RigFit.grip2_point(item, RigLibrary.skeleton(), _race, side)
	if g2 == Vector2.INF:
		return {}
	return {"position": g2 - _origin}


# ------------------------------------------------------------------ second hand

## RigPose.fk_plan of this pack, PACK space (RigLibrary's cache): what
## RigPose.second_hand_flat and arm_hand_xform take.
func pack_fk_plan() -> RigPose.FkPlan:
	if _fk_plan == null:
		_fk_plan = RigLibrary.fk_plan(_race)
	return _fk_plan


## RigPose.ik_plan of this pack, PACK space (RigLibrary's cache).
func pack_ik_plan() -> RigPose.IkPlan:
	return RigLibrary.ik_plan(_race)


## Can the off hand of `main` work a second point at all: both arms in the pack, the
## hand rig on both sides, a fist to close (cannot_grip) and the grip frames.
func _second_hand_ok(main: String) -> bool:
	if _race.is_empty():
		return false
	var off: String = "l" if main == "r" else "r"
	var frames: Dictionary = _race.get("frames", {})
	return RigPose.has_arm(frames, "l") and RigPose.has_arm(frames, "r") and RigFit.hand_rig_ok(_race, off) \
		and RigFit.hand_rig_ok(_race, main) and cannot_grip(off) == "" and frames.has("grip_" + main) \
		and frames.has("grip_" + off)


func _spec_key(kind: String, item_id: String, main: String) -> String:
	var dirs: Array = _race.get("_dirs", [])
	var pack: String = str(dirs[0]) if not dirs.is_empty() else race_id + "/" + variant
	return "%s|%s|%s|%s|%.4f" % [pack, kind, main, item_id, held_scale()]


## The second hand of a TWO-HANDED item (hold.grip2) held in `main`, for
## RigAnimator.set_hold: a RigPose.HoldSpec in PACK space (RigFit.two_hand_frames; the
## off fist closes on grip2 with its handle along the main hand's blade). null when the
## item has no grip2 or this pack cannot (_second_hand_ok). Whether the off hand is FREE
## is the caller's business (Rig2Bridge.describe). key = "item|held_scale": the
## animator's pose-cache row. Built once per pack, item and held scale (RigLibrary).
func two_hand_spec(item_id: String, main: String = "r") -> RigPose.HoldSpec:
	if not _second_hand_ok(main):
		return null
	var ck: String = _spec_key("2h", item_id, main)
	if RigLibrary.has_hold_spec(ck):
		return RigLibrary.hold_spec(ck)
	var spec: RigPose.HoldSpec = null
	var item: Dictionary = RigLibrary.item(item_id)
	if not item.is_empty():
		var tf: Dictionary = RigFit.two_hand_frames(item, RigLibrary.skeleton(), _race, main)
		var g2: Vector2 = tf["g2"]
		if g2 != Vector2.INF:
			spec = _spec_from(tf, main, item_id)
			spec.point = g2
			spec.heading = spec.main_dir
	RigLibrary.store_hold_spec(ck, spec)
	return spec


## The string hand of a BOW (hold.string) held in `main`, for RigAnimator.set_bow: a
## RigPose.HoldSpec in PACK space with the string (RigFit.string_frame): nocks, mid,
## n, draw_px, the line widths and colours, the under layer's z. The off fist holds
## the string point mid - n x draw_px x depth with its handle along the nock line.
## null without a hold.string or when this pack cannot (_second_hand_ok).
func bow_spec(item_id: String, main: String = "r") -> RigPose.HoldSpec:
	if not _second_hand_ok(main):
		return null
	var ck: String = _spec_key("bow", item_id, main)
	if RigLibrary.has_hold_spec(ck):
		return RigLibrary.hold_spec(ck)
	var spec: RigPose.HoldSpec = null
	var item: Dictionary = RigLibrary.item(item_id)
	if not item.is_empty():
		var skel: Dictionary = RigLibrary.skeleton()
		var sf: Dictionary = RigFit.string_frame(item, skel, _race, main)
		if not sf.is_empty():
			var tf: Dictionary = RigFit.two_hand_frames(item, skel, _race, main)
			spec = _spec_from(tf, main, item_id)
			var nocks: PackedVector2Array = sf["nocks"]
			spec.bow = true
			spec.nocks = nocks
			spec.mid = sf["mid"]
			spec.n = sf["n"]
			spec.draw_px = float(sf["draw_px"])
			spec.edge_px = float(sf["edge_px"])
			spec.core_px = float(sf["core_px"])
			spec.point = spec.mid
			spec.heading = nocks[1] - nocks[0]
			var hold: Dictionary = item.get("hold", {})
			var st: Dictionary = hold.get("string", {})
			spec.edge_col = _rgb(st.get("edge", [24, 24, 25]))
			spec.core_col = _rgb(st.get("colour", [216, 217, 219]))
			spec.under_z = RigFit.under_z(item, skel)
	RigLibrary.store_hold_spec(ck, spec)
	return spec


func _spec_from(tf: Dictionary, main: String, item_id: String) -> RigPose.HoldSpec:
	var spec: RigPose.HoldSpec = RigPose.HoldSpec.new()
	var off: String = "l" if main == "r" else "r"
	spec.key = "%s|%.4f" % [item_id, held_scale()]
	spec.main = RigPose.SIDES.find(main)
	spec.off = RigPose.SIDES.find(off)
	spec.main_centre = tf["main_centre"]
	spec.main_dir = tf["main_dir"]
	spec.off_centre = tf["off_centre"]
	spec.off_dir = tf["off_dir"]
	spec.main_dir_deg = rad_to_deg(spec.main_dir.angle())
	spec.off_dir_deg = rad_to_deg(spec.off_dir.angle())
	spec.share = true
	spec.bend = float(RigPose.TWO_HAND_BEND[off])
	return spec


static func _rgb(v: Variant) -> Color:
	var a: Array = v
	return Color8(int(a[0]), int(a[1]), int(a[2]))


## Show the bow's string as two straight runs nock -> drawing fingers -> nock (`pts`,
## THIS NODE's space, 3 points), or hide it (empty `pts`). While it shows, the item's
## painted straight string (its "under" piece, meta part "under") is hidden; hiding the
## string shows it again. Lines: `spec`'s edge and core widths and colours, at its
## under_z (under the arms, the fist over it). Points are only written when they change.
func set_bow_string(pts: PackedVector2Array, spec: RigPose.HoldSpec = null) -> void:
	if pts.is_empty():
		if _bow_pts.is_empty():
			return
		_bow_pts = PackedVector2Array()
		if _bow_string != null:
			_bow_string.visible = false
		_show_under(true)
		return
	if _bow_string == null:
		if spec == null:
			return
		_bow_string = Node2D.new()
		_bow_string.name = "BowString"
		_bow_string.z_index = spec.under_z
		_bow_string.z_as_relative = true
		for part: String in ["Edge", "Core"]:
			var ln: Line2D = Line2D.new()
			ln.name = part
			ln.antialiased = false
			ln.begin_cap_mode = Line2D.LINE_CAP_NONE
			ln.end_cap_mode = Line2D.LINE_CAP_NONE
			ln.joint_mode = Line2D.LINE_JOINT_ROUND
			ln.width = maxf(spec.edge_px if part == "Edge" else spec.core_px, 0.5)
			ln.default_color = spec.edge_col if part == "Edge" else spec.core_col
			_bow_string.add_child(ln)
		add_child(_bow_string)
	var was_hidden: bool = _bow_pts.is_empty()
	if pts != _bow_pts:
		_bow_pts = pts
		for child: Node in _bow_string.get_children():
			var line: Line2D = child
			line.points = pts
	if was_hidden:
		_bow_string.visible = true
		_show_under(false)


## The points the string shows (node space; empty while hidden).
func bow_string_points() -> PackedVector2Array:
	return _bow_pts


func bow_string_node() -> Node2D:
	return _bow_string


func _show_under(on: bool) -> void:
	for item_id: String in _worn.keys():
		var nodes: Array = _worn[item_id]
		for n: Variant in nodes:
			if is_instance_valid(n) and n is CanvasItem:
				var ci: CanvasItem = n
				if ci.has_meta("part") and str(ci.get_meta("part")) == "under":
					ci.visible = on
