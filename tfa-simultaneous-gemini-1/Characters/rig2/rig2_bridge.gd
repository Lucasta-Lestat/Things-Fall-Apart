class_name Rig2Bridge
extends Node2D
## The adapter between gameplay (Characters/ProceduralCharacter.gd, which this file
## never loads or edits) and the new rig (docs/design/rig2_animation.md 6 to 8).
## One bridge per character. It owns one RigCharacter in animated mode ("Rig"), one
## RigAnimator and two plain Node2D grip anchors ("GripAnchor_r" / "GripAnchor_l").
##
## USE
##     if Rig2Bridge.enabled():
##         var bridge: Rig2Bridge = Rig2Bridge.create(character)   # null => keep the old rig
##         if bridge != null:
##             character.add_child(bridge)        # it then syncs itself every frame
## or by hand: `var b := Rig2Bridge.new(); if b.build(character) == null: b.free()`,
## then `b.sync(character, delta)` once a frame with `b.auto_sync = false`.
##
## `character_data` / `host` is duck-typed: a ProceduralCharacter (fields race_id,
## gender, rig_scene_path, body_size_mod, head_/torso_/back_/legs_/feet_equipment with
## meta "item_data", current_main_hand_item / current_off_hand_item, is_moving,
## attack_animator, is_alive()), or a Dictionary with the keys listed at describe().
##
## FACING is the owner's: the bridge is a child of the character and keeps only the
## constant FACING_OFFSET (the art faces +Y, the game's forward is -Y), so the
## character's own rotation turns it. Without a parent that is the host, sync() copies
## the host's position and rotation instead.
##
## WEAPONS: GAMEPLAY AND PICTURE ARE SEPARATE. The rig never draws a weapon of its own
## and never moves a gameplay node. The game's weapon holders, and with them every
## WeaponShape's hit area, tip and projectile origin, keep following whatever they
## follow without the new rig (the old rig's grips and outward push), so every
## gameplay result is the same with the flag on. Only the weapon's PICTURE is moved:
## draw_weapons(host), called by the host once its holders are placed, gives each held
## weapon's own Sprite2D (`sprite`, a child with no collision and no script) the
## transform it would have if its holder sat on grip_anchor(side): the gameplay grip
## point under the new rig's posed hand, +X = blade direction (design 8), at holder z
## 18 (holder_z(); the weapon is at -3 inside its holder, so it draws at 15, over the
## body and arms and always UNDER the fist at 16). release_weapons() puts every sprite
## back exactly as its WeaponShape set it. A held item with no `sprite` is left alone.
##
## The old rig's duck-typed calls exist too (set_moving, actions, play_action,
## set_arm_ik, clear_arm_ik, garments, set_garment, equipment, set_equipment), so a
## bridge stored in ProceduralCharacter.character_rig needs no guard at its call
## sites. Only the arm-IK pair does anything: sync() reads the rest from the host.

signal action_finished

const SETTING: String = "rig2/enabled"
const FLAG: String = "--rig2"
const FLAG_OFF: String = "--no-rig2"
const FACING_OFFSET: float = PI
const HOLDER_Z: int = 18
## rig side, the host's holder field, the host's held-item field
const HAND_NODES: Array = [["r", "main_hand_holder", "current_main_hand_item"],
	["l", "off_hand_holder", "current_off_hand_item"]]
const RACES_JSON: String = "res://data/races.json"
## host hand name -> rig side
const HAND_SIDE: Dictionary = {"Main": "r", "Off": "l"}
## The wearable slots, as ProceduralCharacter names its fields: <slot>_equipment.
const WEAR_SLOTS: Array[String] = ["head", "torso", "back", "legs", "feet"]
## Game ids whose pack has another name and does not list them in item.json "item_ids"
## (ProceduralCharacter.RIG_WEARABLE_ALIASES; RigLibrary.item_for_game_id is asked first).
const ITEM_ALIASES: Dictionary = {
	"breastplate_2": "breastplate",
	"leather_boots": "leather_boot",
	"golden_crown_helm": "golden_helm",
	"peasant's_stained_shirt": "peasants_stained_shirt",
	"red_travel_cape": "red_cape",
	"adventurer's_pack": "adventurer_pack",
}

## Tests set this instead of touching ProjectSettings or the command line.
static var force_enabled: bool = false
## true: a worn item with no rig2 pack (or one this race cannot wear) makes build()
## return null and sync() return false, so the old rig stays. false: such an item is
## simply not drawn (equipped, stats intact, invisible).
static var strict_items: bool = true

static var _race_scenes: Dictionary = {}   # race id -> races.json body.rig_scene (String or Dictionary)
static var _race_scenes_loaded: bool = false

## The bridge syncs itself in _process against the host given to build() / create().
## Set false to call sync() yourself.
var auto_sync: bool = true

var _rig: RigCharacter = null
var _anim: RigAnimator = RigAnimator.new()
var _anchors: Dictionary = {}        # side -> Node2D
var _hold: Dictionary = {}           # side -> RigCharacter.hold_pose (bind, rig node space)
var _held: Dictionary = {"l": "", "r": ""}      # side -> rig item id of the held weapon ("" = none or no pack)
var _gripping: Dictionary = {"l": false, "r": false}
var _slot_item: Dictionary = {}      # slot -> rig item id worn for it
var _unsupported: PackedStringArray = PackedStringArray()
var _host: WeakRef = null
var _sig: int = -1                   # equipment signature at the last refresh
var _size_mod: float = -1.0
var _last_pos: Vector2 = Vector2.ZERO
var _has_last_pos: bool = false
var _dead: bool = false
var _attacking: bool = false
var _ik_world: Dictionary = {}       # side -> Vector2 world target
var _synced_frame: int = -1
var _polled_frame: int = -1
var _active: bool = true             # false: a hidden stand-by (set_active); nothing is posed
var _views: Dictionary = {}          # side -> {"ref": WeakRef Sprite2D, "rest": Transform2D, "set": Transform2D, "z": int}


func _init() -> void:
	name = "CharacterRig"
	for side: String in RigPose.SIDES:
		var a: Node2D = Node2D.new()
		a.name = "GripAnchor_" + side
		add_child(a)
		_anchors[side] = a


func _ready() -> void:
	# entering the tree switches _process back on: a bridge put on stand-by (or whose
	# character died) before that must stay off
	_refresh_process()


# ------------------------------------------------------------------------ flag

## Is the new rig switched on? `-- --no-rig2` on the command line beats everything;
## then the test switch, ProjectSettings "rig2/enabled" (put it in a git-excluded
## override.cfg: `[rig2]` / `enabled=true`; project.godot is not edited), or
## `-- --rig2` among the user arguments. Default off.
static func enabled() -> bool:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if flag_value(args) == 0:
		return false
	if force_enabled:
		return true
	if bool(ProjectSettings.get_setting(SETTING, false)):
		return true
	return flag_value(args) == 1


## What a user-argument list says: 1 = on (`--rig2`, `--rig2=1|true|on|yes`), 0 = off
## (`--no-rig2`, `--rig2=0|false|off|no`), -1 = says nothing. The last one wins.
static func flag_value(args: PackedStringArray) -> int:
	var out: int = -1
	for raw: String in args:
		var a: String = raw.strip_edges()
		if a == FLAG:
			out = 1
		elif a == FLAG_OFF:
			out = 0
		elif a.begins_with(FLAG + "="):
			var v: String = a.substr(FLAG.length() + 1).to_lower()
			if v in ["1", "true", "on", "yes"]:
				out = 1
			elif v in ["0", "false", "off", "no"]:
				out = 0
	return out


# --------------------------------------------------------------- reading the host

static func _rd(data: Variant, key: String, fallback: Variant = null) -> Variant:
	if data is Dictionary:
		var d: Dictionary = data
		return d.get(key, fallback)
	if data is Object:
		var o: Object = data
		if is_instance_valid(o) and key in o:
			return o.get(key)
	return fallback


static func _hk(data: Variant, key: String) -> bool:
	if data is Dictionary:
		var d: Dictionary = data
		return d.has(key)
	if data is Object:
		var o: Object = data
		return is_instance_valid(o) and key in o
	return false


static func _race_scene(race_id: String, gender: String) -> String:
	if not _race_scenes_loaded:
		_race_scenes_loaded = true
		if FileAccess.file_exists(RACES_JSON):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(RACES_JSON))
			if parsed is Dictionary:
				var root: Dictionary = parsed
				var races: Array = root.get("races", [])
				for r: Variant in races:
					if r is Dictionary:
						var rd: Dictionary = r
						var body: Dictionary = rd.get("body", {})
						_race_scenes[str(rd.get("id", ""))] = body.get("rig_scene", "")
	var scene: Variant = _race_scenes.get(race_id, "")
	if scene is Dictionary:
		var by_gender: Dictionary = scene
		return str(by_gender.get(gender, ""))
	return str(scene)


static func _pack_of_scene(scene_path: String) -> String:
	# res://RigCharacters/<pack>/CharacterMesh.tscn: the folder names match Rigs/races
	return scene_path.get_base_dir().get_file() if scene_path != "" else ""


## The Rigs/races pack for a character, "" when it has none (=> old rig).
##   1. `rig_pack`, if the data names one.
##   2. the folder inside `rig_scene_path` (what RaceDatabase set from races.json). A
##      host that HAS the field but left it empty is a character the old code draws
##      without a rig (creature, legacy body): no pack.
##   3. no such field (a Dictionary): races.json body.rig_scene for race_id + gender,
##      then "<race_id>_<gender>", then "<race_id>".
static func pack_id(character_data: Variant) -> String:
	var variant: String = str(_rd(character_data, "rig_variant", "default"))
	var named: String = str(_rd(character_data, "rig_pack", ""))
	if named != "":
		return named if RigLibrary.has_race(named, variant) else ""
	if _hk(character_data, "rig_scene_path"):
		var pack: String = _pack_of_scene(str(_rd(character_data, "rig_scene_path", "")))
		return pack if pack != "" and RigLibrary.has_race(pack, variant) else ""
	var race_id: String = str(_rd(character_data, "race_id", ""))
	if race_id == "":
		return ""
	var gender: String = str(_rd(character_data, "gender", "male"))
	for cand: String in [_pack_of_scene(_race_scene(race_id, gender)), "%s_%s" % [race_id, gender], race_id]:
		if cand != "" and RigLibrary.has_race(cand, variant):
			return cand
	return ""


## The Rigs/items pack for a game item: an Items.json id, or an item_data Dictionary
## ({"id", "display_name" | "name"}). "" when there is no pack.
static func rig_item_id(item: Variant) -> String:
	var cands: PackedStringArray = PackedStringArray()
	if item is Dictionary:
		var d: Dictionary = item
		if d.get("id") != null and str(d.get("id")) != "":
			cands.append(str(d.get("id")))
		var dn: Variant = d.get("display_name", d.get("name", ""))
		if dn != null and str(dn) != "":
			cands.append(str(dn).to_lower().replace(" ", "_").replace("'", ""))
	elif item != null and str(item) != "":
		cands.append(str(item))
	for c: String in cands:
		var hit: String = RigLibrary.item_for_game_id(c)
		if hit != "":
			return hit
		if ITEM_ALIASES.has(c):
			var alias: String = str(ITEM_ALIASES[c])
			if not RigLibrary.item(alias).is_empty():
				return alias
	return ""


static func _worn_item(data: Variant, slot: String) -> Variant:
	# a host: <slot>_equipment is an EquipmentShape carrying meta "item_data"
	var key: String = slot + "_equipment"
	if _hk(data, key):
		var shape: Variant = _rd(data, key)
		if shape is Object:
			var o: Object = shape
			if is_instance_valid(o) and o.has_meta("item_data"):
				return o.get_meta("item_data")
		return null
	# a Dictionary: "equipment": {slot: game id | item_data}
	var eq: Variant = _rd(data, "equipment", {})
	if eq is Dictionary:
		var d: Dictionary = eq
		return d.get(slot)
	return null


static func _held_node(data: Variant, hand: String) -> Variant:
	var key: String = "current_main_hand_item" if hand == "Main" else "current_off_hand_item"
	if _hk(data, key):
		var item: Variant = _rd(data, key)
		if item is Object:
			var o: Object = item
			return o if is_instance_valid(o) else null
		return null
	var held: Variant = _rd(data, "held", {})
	if held is Dictionary:
		var d: Dictionary = held
		var v: Variant = d.get(hand, d.get(str(HAND_SIDE[hand])))
		if v != null and str(v) != "":
			return v
	return null


static func _held_game_id(item: Variant) -> String:
	if item == null:
		return ""
	if item is Object:
		return str(_rd(item, "id", ""))
	if item is Dictionary:
		var d: Dictionary = item
		return str(d.get("id", ""))
	return str(item)


static func _held_two_handed(item: Variant) -> bool:
	if item is Object:
		var o: Object = item
		return o.has_method("is_two_handed") and bool(o.call("is_two_handed"))
	if item is Dictionary:
		var d: Dictionary = item
		return bool(d.get("two_handed", false))
	return false


## Everything build() and sync() take from a character, resolved to rig ids:
##   {"pack": Rigs/races id ("" = none), "variant", "body_size_mod",
##    "wear": {slot: rig item id}             worn items that have a pack
##    "missing": PackedStringArray             game ids worn with NO pack
##    "held": {"r"/"l": rig item id or ""}     a held weapon's pack (hold pose only)
##    "grip": {"r"/"l": bool}}                 that hand holds something (closed fist)
## A Dictionary character uses: race_id, gender, [rig_pack], [rig_variant],
## [rig_scene_path], [body_size_mod], equipment {head|torso|back|legs|feet: game id or
## item_data}, held {"Main"|"Off": game id or {"id", "two_handed"}}.
static func describe(character_data: Variant) -> Dictionary:
	var wear: Dictionary = {}
	var missing: PackedStringArray = PackedStringArray()
	for slot: String in WEAR_SLOTS:
		var item: Variant = _worn_item(character_data, slot)
		if item == null or (item is String and str(item) == ""):
			continue
		var rid: String = rig_item_id(item)
		if rid != "":
			wear[slot] = rid
		else:
			missing.append(_held_game_id(item))
	var held: Dictionary = {"l": "", "r": ""}
	var grip: Dictionary = {"l": false, "r": false}
	for hand: String in HAND_SIDE:
		var side: String = str(HAND_SIDE[hand])
		var item: Variant = _held_node(character_data, hand)
		if item == null:
			continue
		grip[side] = true
		if _held_two_handed(item):
			grip["l" if side == "r" else "r"] = true
		var rid: String = rig_item_id(_held_game_id(item))
		if rid != "" and RigFit.is_held(RigLibrary.item(rid)):
			held[side] = rid
	var size_mod: float = 0.0
	var raw: Variant = _rd(character_data, "body_size_mod")
	if raw != null:
		size_mod = float(raw)
	return {"pack": pack_id(character_data), "variant": str(_rd(character_data, "rig_variant", "default")),
		"body_size_mod": size_mod, "wear": wear, "missing": missing, "held": held, "grip": grip}


# ------------------------------------------------------------------------ build

## A ready bridge for `host`, or null when the character has no rig2 pack (or, with
## strict_items, wears something that has none): the caller keeps the old rig. The
## bridge is NOT in the tree yet: add it as a child of the character.
static func create(host: Variant) -> Rig2Bridge:
	var b: Rig2Bridge = Rig2Bridge.new()
	if b.build(host) == null:
		b.free()
		return null
	return b


## Build (or rebuild) this bridge's RigCharacter from a character: race pack, animated
## mode, worn items, fists and grip anchors, scaled to world units, facing offset set.
## Returns the RigCharacter (a child of this bridge), or null when the character
## cannot be drawn by the new rig; nothing is left built then and the old rig stays.
func build(character_data: Variant) -> RigCharacter:
	_drop_rig()
	var info: Dictionary = describe(character_data)
	var pack: String = str(info["pack"])
	if pack == "":
		return null
	var missing: PackedStringArray = info["missing"]
	if strict_items and not missing.is_empty():
		return null
	var rig: RigCharacter = RigCharacter.new()
	rig.name = "Rig"
	rig.set_animated(true)
	if not rig.setup(pack, str(info["variant"])):
		rig.free()
		return null
	if strict_items:
		var wear: Dictionary = info["wear"]
		for slot: String in wear:
			if rig.cannot_wear(str(wear[slot])) != "":
				rig.free()
				return null
	_rig = rig
	add_child(rig)
	move_child(rig, 0)
	scale = Vector2.ONE * rig.world_scale()
	rotation = FACING_OFFSET
	visible = true
	_anim.setup(rig)
	_anim.reset()
	_host = weakref(character_data) if character_data is Object else null
	_sig = -1
	_size_mod = -1.0
	_dead = false
	_attacking = false
	_has_last_pos = false
	_polled_frame = -1
	_ik_world.clear()
	_refresh_process()
	_apply_equipment(character_data, info)
	_sig = _signature(character_data)
	_anim.update(0.0, true)
	_place_anchors()
	return rig


func _drop_rig() -> void:
	release_weapons()
	if _rig != null and is_instance_valid(_rig):
		remove_child(_rig)
		_rig.queue_free()
	_rig = null
	_anim.setup(null)
	_slot_item.clear()
	_hold.clear()
	_held = {"l": "", "r": ""}
	_gripping = {"l": false, "r": false}
	_unsupported = PackedStringArray()


func rig() -> RigCharacter:
	return _rig


func animator() -> RigAnimator:
	return _anim


## The Node2D a weapon holder follows for a hand ("r" = main, "l" = off): global
## position = the weapon's gameplay grip point, global rotation = blade direction (+X).
func grip_anchor(side: String) -> Node2D:
	var a: Node2D = _anchors.get(side)
	return a


func holder_z() -> int:
	return HOLDER_Z


# ------------------------------------------------------- active / stand-by, poll

## false = stand-by: the character is drawn by something else for now (the old rig,
## because it wears an item with no pack). A stand-by bridge does not run _process,
## poses nothing and holds no weapon sprite; poll() still tracks death and equipment
## so the owner knows when it can come back. true resumes with the walk speed
## measured afresh. Visibility stays the owner's.
func set_active(on: bool) -> void:
	if on == _active:
		return
	_active = on
	_has_last_pos = false
	if not on:
		release_weapons()
		_anim.clear_arm_ik()
		_ik_world.clear()
	_refresh_process()


func is_active() -> bool:
	return _active


func _refresh_process() -> void:
	set_process(_active and not _dead)


## The cheap part of sync(), for an owner that calls it every frame whether or not
## the bridge is the picture: death (a corpse costs this one is_alive call and
## nothing else) and the equipment signature. Returns what sync() returns: false
## when the new rig cannot show what the character now wears (strict_items).
func poll(host: Variant) -> bool:
	if _rig == null or host == null:
		return false
	_polled_frame = Engine.get_process_frames()   # sync() later this frame need not ask again
	return _poll(host)


func _poll(host: Variant) -> bool:
	var alive: bool = true
	if host is Object:
		var ho: Object = host
		if ho.has_method("is_alive"):
			alive = bool(ho.call("is_alive"))
	else:
		alive = bool(_rd(host, "alive", true))
	if alive == _dead:
		_dead = not alive
		visible = alive and _active
		if _dead:
			_anim.clear_action()
			_anim.clear_arm_ik()
			_ik_world.clear()
			release_weapons()
		_has_last_pos = false
		_sig = -1
		_refresh_process()
	if _dead:
		return _ok()
	var sig: int = _signature(host)
	if sig != _sig:
		_sig = sig
		_apply_equipment(host, describe(host))
	return _ok()


## The clip the new rig plays for the attack the host is making now, "" when it is
## not attacking or the attack has no clip (ranged, spells): only then should an arm
## be aimed with set_arm_ik.
func attack_clip(host: Variant) -> String:
	var aa: Variant = _rd(host, "attack_animator")
	if aa == null or not bool(_rd(aa, "is_attacking", false)):
		return ""
	var hand: String = str(_rd(aa, "current_hand", _rd(host, "current_hand", "Main")))
	return RigAnimator.action_for(str(_rd(aa, "current_damage_type", "slashing")), hand)


# ---------------------------------------------------------- the weapon's picture

## Move the PICTURE of each held weapon onto the new rig's hand; gameplay nodes are
## not touched (see WEAPONS above). Call it at the end of the frame, after the host
## placed its weapon holders and after this bridge posed (sync). For each hand whose
## held item sits in the host's holder and has a Sprite2D `sprite`:
##     sprite.transform = W^-1 * D * H^-1 * W * rest
## H = the holder's global transform (gameplay), D = the same holder as if it sat on
## grip_anchor(side) turned 90 degrees (the picture), W = the weapon's global
## transform, rest = the sprite transform the WeaponShape itself set. Its z_index
## makes up the difference between the holder's z and holder_z(). A sprite whose
## weapon left the hand, and every sprite when the bridge is on stand-by or its
## character dead, gets rest and its z back.
func draw_weapons(host: Variant) -> void:
	if _rig == null or not _active or _dead or host == null:
		release_weapons()
		return
	for row: Array in HAND_NODES:
		var side: String = str(row[0])
		var holder: Node2D = _rd(host, str(row[1])) as Node2D
		var item: Node2D = null
		var spr: Sprite2D = null
		var held: Variant = _rd(host, str(row[2]))
		var hold: Dictionary = _hold.get(side, {})
		if holder != null and not hold.is_empty() and typeof(held) == TYPE_OBJECT and is_instance_valid(held):
			item = held as Node2D
			if item != null and item.get_parent() == holder:
				var sv: Variant = _rd(item, "sprite")
				if typeof(sv) == TYPE_OBJECT and is_instance_valid(sv):
					spr = sv as Sprite2D
		var view: Dictionary = _views.get(side, {})
		if not view.is_empty():
			var ref: WeakRef = view["ref"]
			if ref.get_ref() != spr:
				_release_view(side)
				view = {}
		if spr == null:
			continue
		if view.is_empty():
			view = {"ref": weakref(spr), "rest": spr.transform, "set": spr.transform, "z": spr.z_index}
			_views[side] = view
		else:
			var was_set: Transform2D = view["set"]
			if spr.transform != was_set:
				# the weapon re-laid its own sprite (a new texture): that is the rest now
				spr.skew = 0.0
				view["rest"] = spr.transform
		var a: Node2D = _anchors[side]
		var gameplay: Transform2D = holder.global_transform
		var drawn: Transform2D = Transform2D(a.global_rotation + PI / 2.0, holder.global_scale, 0.0, a.global_position)
		var wg: Transform2D = item.global_transform
		var rest: Transform2D = view["rest"]
		spr.transform = wg.affine_inverse() * drawn * gameplay.affine_inverse() * wg * rest
		view["set"] = spr.transform
		spr.z_index = int(view["z"]) + HOLDER_Z - holder.z_index


## Give every weapon sprite draw_weapons moved its own transform and z back.
func release_weapons() -> void:
	for side: String in _views.keys():
		_release_view(side)


func _release_view(side: String) -> void:
	var view: Dictionary = _views.get(side, {})
	_views.erase(side)
	if view.is_empty():
		return
	var ref: WeakRef = view["ref"]
	var spr: Sprite2D = ref.get_ref() as Sprite2D
	if spr != null and is_instance_valid(spr):
		spr.transform = view["rest"]
		spr.z_index = int(view["z"])


## Where draw_weapons puts a hand's weapon, as the global transform its holder would
## have on the new rig's hand (tests, debug drawing). Identity when the hand has no hold.
func drawn_holder_xform(side: String, holder_scale: Vector2 = Vector2.ONE) -> Transform2D:
	var hold: Dictionary = _hold.get(side, {})
	if hold.is_empty() or not _anchors.has(side):
		return Transform2D.IDENTITY
	var a: Node2D = _anchors[side]
	return Transform2D(a.global_rotation + PI / 2.0, holder_scale, 0.0, a.global_position)


func _exit_tree() -> void:
	release_weapons()


## Game ids worn now that the new rig cannot draw (no pack, or the race lacks a frame).
func unsupported() -> PackedStringArray:
	return _unsupported


## Pose only every n-th frame (far or crowded characters). See RigAnimator.set_lod.
func set_lod(n: int) -> void:
	_anim.set_lod(n)


# -------------------------------------------------------------------- equipment

static func _oid(v: Variant) -> int:
	if typeof(v) == TYPE_OBJECT:
		if not is_instance_valid(v):
			return 0
		var o: Object = v
		return o.get_instance_id()
	return hash(v)


## A cheap number that changes when what the character wears or holds changes.
static func _signature(data: Variant) -> int:
	var h: int = 17
	if data is Dictionary:
		var d: Dictionary = data
		h = h * 31 + hash(d.get("equipment"))
		h = h * 31 + hash(d.get("held"))
	else:
		for slot: String in WEAR_SLOTS:
			h = h * 31 + _oid(_rd(data, slot + "_equipment"))
		h = h * 31 + _oid(_rd(data, "current_main_hand_item"))
		h = h * 31 + _oid(_rd(data, "current_off_hand_item"))
	var raw: Variant = _rd(data, "body_size_mod")
	if raw != null:
		h = h * 31 + hash(float(raw))
	return h


func _apply_equipment(_data: Variant, info: Dictionary) -> void:
	var size_mod: float = float(info["body_size_mod"])
	if size_mod != _size_mod:
		_size_mod = size_mod
		_rig.set_held_scale(size_mod)
	var wear: Dictionary = info["wear"]
	var missing: PackedStringArray = info["missing"]
	var bad: PackedStringArray = missing.duplicate()
	for slot: String in WEAR_SLOTS:
		var want: String = str(wear.get(slot, ""))
		var have: String = str(_slot_item.get(slot, ""))
		if want == have:
			continue
		if have != "":
			_rig.remove(have)
			_slot_item.erase(slot)
		if want != "":
			if _rig.cannot_wear(want) == "" and _rig.wear(want):
				_slot_item[slot] = want
			else:
				bad.append(want)
	_unsupported = bad
	var grip: Dictionary = info["grip"]
	var held: Dictionary = info["held"]
	for side: String in RigPose.SIDES:
		var on: bool = bool(grip[side])
		if on != bool(_gripping[side]):
			_gripping[side] = on
			_rig.set_hand_pose(side, "grip" if on else "")
		_held[side] = str(held[side])
		_hold[side] = _rig.hold_pose(side, str(_held[side]))


# ------------------------------------------------------------------------- sync

func _process(delta: float) -> void:
	if not auto_sync or _host == null:
		return
	var host: Variant = _host.get_ref()
	if host == null:
		return
	if _synced_frame == Engine.get_process_frames():
		return
	sync(host, delta)


## Once a frame: copy the character's state into the rig and pose it.
##   movement   idle / walk from how far the host moved since the last sync (and its
##              `is_moving`, when it has one: a shove is not a walk)
##   attack     host.attack_animator's state and phase progress, phase-locked
##              (RigAnimator.set_attack); `action_finished` is emitted when it ends
##   facing     nothing to do as a child of the host; else follows it
##   equipment  wear / remove / fists when a slot or a hand changed
##   death      hides the bridge once when is_alive() turns false (the game's corpse
##              logic draws the body) and stops its _process; shows it again on
##              revival. On a corpse and on stand-by (set_active(false)) sync is poll().
## `delta` < 0 (the default) takes the engine's frame delta. While the tree is paused
## the clocks stand still, the pose is still applied. Returns false when the new rig
## cannot show what the character now wears (strict_items): the caller may rebuild the
## old rig; the bridge carries on meanwhile with that item undrawn.
func sync(host: Variant, delta: float = -1.0) -> bool:
	if _rig == null or host == null:
		return false
	_synced_frame = Engine.get_process_frames()
	var dt: float = delta
	if dt < 0.0:
		dt = get_process_delta_time() if is_inside_tree() else 0.0
	if is_inside_tree() and get_tree().paused:
		dt = 0.0
	# death and equipment (already read this frame when the owner called poll)
	if _polled_frame != _synced_frame or not is_inside_tree():
		_poll(host)
	if _dead or not _active:
		return _ok()
	# facing and place
	var pos: Vector2 = _last_pos
	var has_pos: bool = false
	if host is Node2D:
		var hn: Node2D = host
		pos = hn.global_position
		has_pos = true
		if get_parent() != hn:
			global_position = pos
			global_rotation = hn.global_rotation + FACING_OFFSET
	elif _hk(host, "position"):
		pos = _rd(host, "position")
		has_pos = true
	# movement
	if _hk(host, "speed"):
		_anim.set_speed(float(_rd(host, "speed", 0.0)))
	elif has_pos:
		if _has_last_pos and dt > 0.0:
			var moving: bool = bool(_rd(host, "is_moving", true))
			_anim.set_speed((pos - _last_pos).length() / dt if moving else 0.0)
		_last_pos = pos
		_has_last_pos = true
	# attack
	_sync_attack(host)
	# arm IK targets are world points: into pack space each frame
	if not _ik_world.is_empty() and is_inside_tree():
		var inv: Transform2D = _rig.get_global_transform().affine_inverse()
		for side: String in _ik_world:
			var world: Vector2 = _ik_world[side]
			_anim.set_arm_ik(side, inv * world + _rig.origin())
	if is_inside_tree() and not is_visible_in_tree():
		return _ok()
	if _anim.update(dt):
		_place_anchors()
	return _ok()


func _ok() -> bool:
	return not (strict_items and not _unsupported.is_empty())


## The attack phase of a host's AttackAnimator as [state, progress]. The progress is
## rebuilt from attack_timer and the phase's duration when the animator has them:
## attack_progress itself is one frame stale on the frame a phase begins.
static func attack_phase(aa: Variant) -> Array:
	var state: int = int(_rd(aa, "current_state", RigPose.PHASE_IDLE))
	var progress: float = float(_rd(aa, "attack_progress", 0.0))
	if _hk(aa, "attack_timer"):
		var key: String = ""
		if state == RigPose.PHASE_WINDUP:
			key = "windup_duration"
		elif state == RigPose.PHASE_STRIKE:
			key = "strike_duration"
		elif state == RigPose.PHASE_RECOVERY:
			key = "recovery_duration"
		if key != "" and _hk(aa, key):
			var dur: float = float(_rd(aa, key, 0.0))
			if dur > 0.0:
				progress = float(_rd(aa, "attack_timer", 0.0)) / dur
	return [state, clampf(progress, 0.0, 1.0)]


func _sync_attack(host: Variant) -> void:
	var aa: Variant = _rd(host, "attack_animator")
	var action: String = ""
	var state: int = RigPose.PHASE_IDLE
	var progress: float = 0.0
	if aa != null:
		var phase: Array = attack_phase(aa)
		state = int(phase[0])
		progress = float(phase[1])
		if state >= RigPose.PHASE_WINDUP and state <= RigPose.PHASE_RECOVERY:
			var hand: String = str(_rd(aa, "current_hand", _rd(host, "current_hand", "Main")))
			action = RigAnimator.action_for(str(_rd(aa, "current_damage_type", "slashing")), hand)
	var t: float = _anim.set_attack(action, state, progress)
	var now: bool = t != RigPose.NO_PHASE
	if _attacking and not now:
		action_finished.emit()
	_attacking = now


func _place_anchors() -> void:
	if _rig == null:
		return
	for side: String in RigPose.SIDES:
		var hp: Dictionary = _hold.get(side, {})
		if hp.is_empty():
			continue
		var x: Transform2D = _rig.posed_xform("hand_" + side)
		var p: Vector2 = hp["position"]
		var dir: Vector2 = hp["direction"]
		var a: Node2D = _anchors[side]
		a.position = x * (p + dir * float(hp["hold_offset_px"]))
		a.rotation = x.basis_xform(dir).angle()


# ------------------------------------------- the old rig's duck-typed interface

## Aim an arm ("l" / "r") at a WORLD point, or null to release it (0.12 s ramps). This
## is what ProceduralCharacter.rig_aim calls for casts and for attacks with no clip.
func set_arm_ik(side: String, target_global: Variant) -> void:
	if side != "l" and side != "r":
		return
	if target_global == null:
		_ik_world.erase(side)
		_anim.set_arm_ik(side, null)
		return
	var p: Vector2 = target_global
	_ik_world[side] = p


func clear_arm_ik() -> void:
	_ik_world.clear()
	_anim.clear_arm_ik()


## The attack clips there are. ProceduralCharacter._rig_play_attack uses the list to
## choose between a clip and arm IK.
func actions() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for a: String in RigAnimator.ACTIONS:
		if RigClips.has(a):
			out.append(a)
	return out


## No-ops: sync() reads movement, the attack phase and the equipment from the host.
func set_moving(_on: bool) -> void:
	pass


func play_action(_action_name: String, _duration: float = 0.0) -> void:
	pass


func garments() -> PackedStringArray:
	return PackedStringArray()


func set_garment(_garment: Variant, _on: bool) -> void:
	pass


func equipment(_slot: String) -> PackedStringArray:
	return PackedStringArray()


func set_equipment(_slot: String, _id: Variant) -> void:
	pass
