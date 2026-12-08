class_name Rig2Bridge
extends Node2D
## The adapter between gameplay (Characters/ProceduralCharacter.gd, which this file
## never loads or edits) and the new rig (docs/design/rig2_animation.md 6 to 8).
## One bridge per character. It owns one RigCharacter in animated mode ("Rig"), one
## RigAnimator and two plain Node2D grip anchors ("GripAnchor_r" / "GripAnchor_l").
## Read an anchor through grip_anchor(side), not by node path: in the game (auto_lod)
## the anchor NODES are only written once somebody has asked for one (_place_anchors).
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
## WEAPONS. The rig never draws a weapon of its own. Two ways to put the game's weapon
## on the new rig's hand:
##   drives_holders (the game: ProceduralCharacter sets it; docs/rigging_rewrite.md 3.6,
##     Option A): place_holders(host), called by the host at the end of the frame
##     instead of placing its holders on the old rig's grips, puts each weapon HOLDER on
##     grip_anchor(side) turned 90 degrees, at holder z 18. The holder carries the
##     WeaponShape with its hit area, tip and projectile origin, so what is drawn IS the
##     gameplay weapon. grip_anchor is the hold point shifted along the blade by the
##     pack's hold_offset, i.e. Items.json grip_position: grip_position, MeleeReach and
##     every reach number are unchanged. The old rig's outward push for short blades
##     (ProceduralCharacter._held_item_clearance) is NOT applied: the new hand already
##     places the item. While drives_holders is set, a character that is attacking or
##     aiming is posed every frame whatever auto_lod would skip (out of view, hidden,
##     zoomed out): its hit area is gameplay and must not depend on the camera.
##   picture only (drives_holders false: tests, tools): draw_weapons(host), called by the
##     host once its holders are placed, gives each held weapon's own Sprite2D (`sprite`,
##     a child with no collision and no script) the transform it would have if its holder
##     sat on grip_anchor(side), at holder z 18 (holder_z(); the weapon is at -3 inside its
##     holder, so it draws at 15, over the body and arms and always UNDER the fist at 16).
##     release_weapons() puts every sprite back exactly as its WeaponShape set it. A held
##     item with no `sprite` is left alone.
##
##   bows (docs/design/rig2_animation.md 8): Items/shortbow.png is drawn sideways, the
##     pack upright, so while the new rig holds a bow pack with hold.string the main
##     weapon sprite's TEXTURE (only: never its transform, z, holder or hit area) is
##     swapped for hold.string.game_strung, and for game_unstrung while the animator
##     shows the drawn string (RigCharacter.set_bow_string). release_weapons() and every
##     path that lets the weapon go put the game's own texture back.
##   two hands: a held pack with hold.grip2 and nothing in the off hand gives the
##     animator a hold (RigCharacter.two_hand_spec); attacks then choose the 2H clips.
##
## HITS AND DEATH (docs/design/rig2_animation.md 6.4), visual only, nothing written to the
## host, no RNG:
##   flinch  the host's `damaged_by(attacker, world_hit, amount)` (connected in _adopt)
##     plays hit_react pushed away from the attacker (or the hit point), amplitude by the
##     damage's share of max_health; not for 0 damage, a DoT tick
##     (_condition_tick_damage), the death blow (is_alive() already false), a hidden,
##     out-of-view or stand-by character. hit() does the same for a host with no signal.
##   death   with corpse_body (default) the body stays: the host's `character_died` marks
##     the death as a real one, then take_corpse() (ProceduralCharacter._rig2_corpse, from
##     _enter_corpse_state; the host hides its tombstone when it returns true) plays the
##     death clip (death_mirror for a push from +X), the node turned by the rest of the
##     push angle (at most 45 degrees, eased in over the fall); a corpse restored or
##     rebuilt (no character_died) is snapped to the last pose. Weapons are let go
##     (fists open, no hold, no bow). A dying bridge processes until the last pose is
##     applied, then stops: a finished corpse costs nothing. Out of view (auto_lod) the
##     time is kept and the last pose lands once. corpse_body false: hidden at death.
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

## Tests set this instead of touching ProjectSettings or the command line. It is
## mirrored into Engine meta FORCE_META, which is where a caller that must not load
## this script (ProceduralCharacter._rig2_enabled, flag off) reads it.
const FORCE_META: StringName = &"rig2_force_enabled"
static var force_enabled: bool = false:
	set(v):
		force_enabled = v
		Engine.set_meta(FORCE_META, v)
## true: a worn item with no rig2 pack (or one this race cannot wear) makes build()
## return null and sync() return false, so the old rig stays. false: such an item is
## simply not drawn (equipped, stats intact, invisible).
static var strict_items: bool = true
## true: a dead character keeps its new-rig body (the death clip, then its last pose; the
## host hides its tombstone, see take_corpse). false: hidden at death, as before.
static var corpse_body: bool = true
## Flinches and deaths started since the run began (tests, INFO lines).
static var flinch_count: int = 0
static var death_count: int = 0
## The twist a death turns the node by, at most (degrees).
const DEATH_TWIST_MAX: float = 45.0

## auto_lod bridges do not pose a character that is outside its viewport (grown by
## VIEW_MARGIN world px). The test is made against the viewport the character lives in:
## a tool that films the same world through a SECOND viewport with its own camera
## (tests/rig2_capture.gd game mode) must set this false. Off by default in a headless
## run: the root viewport is 64 x 64 there, so a test's characters would mostly count
## as out of view (tests/rig2_bench sizes the viewport and switches it on).
static var view_cull: bool = DisplayServer.get_name() != "headless"
## auto_lod: a character that only stands and breathes is posed every IDLE_LOD-th frame
## (the idle clip moves a hand by well under 0.1 world px a frame: tests/rig2_bench
## prints the number). Walking, attacking, aiming and every blend are posed each frame.
const IDLE_LOD: int = 3
## auto_lod: with the camera zoomed out below FAR_ZOOM every rate above is halved.
const FAR_ZOOM: float = 0.5
const VIEW_MARGIN: float = 256.0
## auto_lod: a bridge that drives itself (nobody calls poll()) looks at a character out
## of view again every UNSEEN_EVERY-th frame. An owner that calls poll() every frame
## (the game) has the view tested there each frame, so the character is dressed and
## posed on the first frame it is back in view. Death is noticed at once either way.
const UNSEEN_EVERY: int = 4

static var _race_scenes: Dictionary = {}   # race id -> races.json body.rig_scene (String or Dictionary)
static var _race_scenes_loaded: bool = false

## The bridge syncs itself in _process against the host given to build() / create().
## Set false to call sync() yourself.
var auto_sync: bool = true
## true: sync() chooses how often to pose (IDLE_LOD, FAR_ZOOM) and skips a character
## that is out of view (view_cull); its clocks keep real time. The game sets it
## (ProceduralCharacter._rig2_attach). false (the default): every sync() poses, at the
## animator's own set_lod().
var auto_lod: bool = false
## true: the host's weapon holders follow this rig's hands (place_holders; see WEAPONS).
## Set by ProceduralCharacter._rig2_attach. Characters attacking or aiming are then
## posed every frame, in view or not, shown or not, at any zoom.
var drives_holders: bool = false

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
# the weapon sprite draw_weapons moved, per side (l, r): which one (instance id, 0 =
# none), the transform and z its WeaponShape gave it, and what was last written to it
var _w_id: PackedInt64Array = PackedInt64Array([0, 0])
var _w_spr: Array[Sprite2D] = [null, null]
var _w_rest: Array[Transform2D] = [Transform2D.IDENTITY, Transform2D.IDENTITY]
var _w_set: Array[Transform2D] = [Transform2D.IDENTITY, Transform2D.IDENTITY]
var _w_z: PackedInt32Array = PackedInt32Array([0, 0])
var _in_tree: bool = false
var _vis: bool = false               # in the tree and visible in it (kept by _notification)
var _parent: Node = null             # get_parent(), kept by _notification
var _tree: SceneTree = null          # get_tree() while in the tree
var _vp: Viewport = null             # the viewport this bridge is in (auto_lod's view test)
var _vp_id: int = 0                  # its instance id
var _unseen: bool = false            # auto_lod skipped the last sync: out of view
var _force: bool = false             # the next pose ignores the pose rate (back in view, shown, switched on)
var _alive_frame: int = -1           # the frame an out-of-view host was last found alive
var _hid: bool = false               # a sync() posed nothing because the bridge was hidden
var _rest_skip: bool = false         # auto_lod: standing at the idle rate; sync() may return early
var _hold_on: PackedByteArray = PackedByteArray([0, 0])                 # per side (l, r): _hold has a pose
var _hold_point: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])   # bind: the gameplay grip point
var _hold_dir: PackedVector2Array = PackedVector2Array([Vector2.RIGHT, Vector2.RIGHT])   # bind: the blade direction
var _a_pos: PackedVector2Array = PackedVector2Array([Vector2.ZERO, Vector2.ZERO])        # the anchors' position / rotation
var _a_rot: PackedFloat64Array = PackedFloat64Array([0.0, 0.0])
var _anchor_list: Array[Node2D] = []                                     # per side (l, r)
# per side (l, r): 0 = _a_pos / _a_rot and the anchor node are the last pose's; 1 = the
# numbers are, the node is not written yet; 2 = neither (see _place_anchors)
var _a_state: PackedByteArray = PackedByteArray([2, 2])
var _anchors_live: bool = false      # somebody was handed an anchor node (grip_anchor): keep the nodes written
# the attack under way, as last read (while it lasts the clip is not chosen again)
var _att_dv: Variant = null
var _att_hv: Variant = null
var _att_action: String = ""
# what the host object has, read once per host (sync / poll run on these, not on `in`)
var _h_id: int = 0                   # the instance these were read from; 0 = none or a Dictionary
var _h_alive: bool = false           # has is_alive()
var _h_speed: bool = false           # has `speed`
var _h_moving: bool = false          # has `is_moving`
var _h_aa: bool = false              # has `attack_animator`
var _h_node: bool = false            # is a Node2D
var _h_holders: Array[StringName] = []     # per side (l, r): its holder field, &"" = it has none
var _h_items: Array[StringName] = []       # per side (l, r): its held-item field
# the held item of each side (l, r) whose `sprite` field was last read, and that sprite
var _v_item: PackedInt64Array = PackedInt64Array([0, 0])
var _v_spr: Array[Sprite2D] = [null, null]
# the bow texture swap: the paths of the held bow pack (hold.string), the sprite whose
# texture was swapped and the texture it had
var _bow_paths: Array[String] = []       # [game_sprite, game_strung, game_unstrung], [] = no bow
var _bow_spr: Sprite2D = null
var _bow_orig: Texture2D = null
static var _bow_tex: Dictionary = {}     # path -> Texture2D
# hits and death
var _alive_seen: bool = false        # poll() has seen this host alive
var _died_pending: bool = false      # the host emitted character_died: take_corpse plays the clip
var _last_push: Vector2 = Vector2.ZERO   # pack space, the last hit's push (unit or ZERO)
var _last_push_frame: int = -1
var _conn_host: WeakRef = null       # the host whose signals are connected
var _twist: float = 0.0              # degrees the dead rig node turns by (eased in)

static var _view_frame: int = -1     # the frame and viewport _view_rect / _view_far were read for
static var _view_vp: int = 0
static var _view_rect: Rect2 = Rect2()
static var _view_far: bool = false
const _SIG_KEYS: Array[StringName] = [&"head_equipment", &"torso_equipment", &"back_equipment", &"legs_equipment",
	&"feet_equipment", &"current_main_hand_item", &"current_off_hand_item"]
const _HAND_FRAME: Array[StringName] = [&"hand_l", &"hand_r"]
## AttackAnimator's duration field per AttackState (index 1..3: windup, strike, recovery)
const _PHASE_DURATION: Array[StringName] = [&"", &"windup_duration", &"strike_duration", &"recovery_duration"]
static var _hand_index: PackedInt32Array = PackedInt32Array()   # RigPose.POSED index of hand_l, hand_r


func _init() -> void:
	name = "CharacterRig"
	for side: String in RigPose.SIDES:
		var a: Node2D = Node2D.new()
		a.name = "GripAnchor_" + side
		add_child(a)
		_anchors[side] = a
		_anchor_list.append(a)
	if _hand_index.is_empty():
		for frame: StringName in _HAND_FRAME:
			_hand_index.append(RigPose.POSED.find(String(frame)))


func _ready() -> void:
	# entering the tree switches _process back on: a bridge put on stand-by (or whose
	# character died) before that must stay off
	_refresh_process()


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE:
		_in_tree = true
		_tree = get_tree()
		_vp = get_viewport()
		_vp_id = _vp.get_instance_id() if _vp != null else 0
		_vis = is_visible_in_tree()
	elif what == NOTIFICATION_EXIT_TREE:
		_in_tree = false
		_tree = null
		_vp = null
		_vp_id = 0
		_vis = false
	elif what == NOTIFICATION_PARENTED:
		_parent = get_parent()
	elif what == NOTIFICATION_UNPARENTED:
		_parent = null
	elif what == NOTIFICATION_VISIBILITY_CHANGED:
		# sent whenever this node's visibility IN THE TREE changes (its own flag or an
		# ancestor's), so _vis is is_visible_in_tree() without the walk up the tree
		_vis = _in_tree and is_visible_in_tree()
		if _hid and _vis and _active and (not _dead or _anim.dying()) and _rig != null:
			_shown()


## The bridge (or an ancestor: the character) was just shown. A hidden character is
## not posed, so what it shows may be old: pose it now, at once and in full, and lay
## the weapon picture on the posed hand, so the first frame anybody sees is right
## whenever in the frame the owner showed it. No time passes here: the frame's own
## sync() still runs (or already ran) with the frame's delta.
func _shown() -> void:
	_hid = false
	_force = true
	_rest_skip = false
	if _host == null:
		return
	var host: Variant = _host.get_ref()
	if host == null:
		return
	var synced: int = _synced_frame
	# what it holds or wears may have changed since this frame's poll (a weapon
	# swapped and the character shown in the same end-of-frame moment): read it again,
	# or the new weapon is laid on the old one's grip point for the frame that is drawn
	_polled_frame = -1
	sync(host, 0.0)
	_synced_frame = synced
	if not _unseen and not _dead:
		if drives_holders:
			place_holders(host)
		else:
			draw_weapons(host)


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
##    "grip": {"r"/"l": bool}                  that hand holds something (closed fist)
##    "two_hand": bool                         the main pack has hold.grip2, the off hand is empty
##    "bow": bool}                             the main pack has hold.string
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
	# the main hand's pack worked by both hands: a two-handed grip (hold.grip2, the off
	# hand empty) or a bow's string (hold.string)
	var two_hand: bool = false
	var bow: bool = false
	var main_id: String = str(held["r"])
	if main_id != "":
		var mhold: Dictionary = RigLibrary.item(main_id).get("hold", {})
		bow = mhold.get("string") is Dictionary
		two_hand = not bow and mhold.get("grip2") is Dictionary and _held_node(character_data, "Off") == null
	return {"pack": pack_id(character_data), "variant": str(_rd(character_data, "rig_variant", "default")),
		"body_size_mod": size_mod, "wear": wear, "missing": missing, "held": held, "grip": grip,
		"two_hand": two_hand, "bow": bow}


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
	_size_mod = -1.0
	_adopt(character_data, info)
	return rig


## The second half of build(), shared with refit(): this bridge now belongs to
## `character_data`, in the state a new bridge starts in.
func _adopt(character_data: Variant, info: Dictionary) -> void:
	_host = weakref(character_data) if character_data is Object else null
	_learn(character_data)
	_connect_host(character_data)
	_alive_seen = false
	_died_pending = false
	_last_push_frame = -1
	_twist = 0.0
	if _rig != null:
		_rig.rotation = 0.0
	if _anim.dead():
		_anim.set_dead(false)
	_sig = -1
	_dead = false
	_attacking = false
	_has_last_pos = false
	_polled_frame = -1
	_synced_frame = -1
	_unseen = false
	_force = false
	_hid = false
	_alive_frame = -1
	_rest_skip = false
	_ik_world.clear()
	_refresh_process()
	_apply_equipment(character_data, info)
	_sig = _signature(character_data)
	_anim.update(0.0, true)
	_place_anchors()


## Keep this bridge for a character whose visuals are being rebuilt, instead of
## building a new one (about 8 ms of GDScript for a dressed character): true when the
## rig it holds is the pack and variant `character_data` needs. The bridge is then
## exactly what build() would have left: animator reset, active, shown, equipment
## applied as a difference (wear / remove), weapon sprites released. False (nothing
## changed) when the pack differs or, with strict_items, something worn cannot be
## drawn: the caller frees this bridge and builds a new one.
func refit(character_data: Variant) -> bool:
	if _rig == null or not is_instance_valid(_rig):
		return false
	var info: Dictionary = describe(character_data)
	if str(info["pack"]) == "" or str(info["pack"]) != _rig.race_id or str(info["variant"]) != _rig.variant:
		return false
	if strict_items:
		var missing: PackedStringArray = info["missing"]
		if not missing.is_empty():
			return false
		var wear: Dictionary = info["wear"]
		for slot: String in wear:
			if _rig.cannot_wear(str(wear[slot])) != "":
				return false
	release_weapons()
	rotation = FACING_OFFSET
	visible = true
	_active = true
	_anim.reset()
	_anim.set_lod(1)
	_adopt(character_data, info)
	return true


## What a host OBJECT has, read once: sync() and poll() run every frame on these
## answers and on StringName gets, not on `key in host`.
func _learn(host: Variant) -> void:
	_h_id = 0
	_h_holders = [&"", &""]
	_h_items = [&"", &""]
	_v_item = PackedInt64Array([0, 0])
	_v_spr = [null, null]
	if typeof(host) != TYPE_OBJECT or not is_instance_valid(host):
		return
	var o: Object = host
	_h_id = o.get_instance_id()
	_h_alive = o.has_method(&"is_alive")
	_h_speed = &"speed" in o
	_h_moving = &"is_moving" in o
	_h_aa = &"attack_animator" in o
	_h_node = o is Node2D
	for row: Array in HAND_NODES:
		var si: int = RigPose.SIDES.find(str(row[0]))
		if str(row[1]) in o and str(row[2]) in o:
			_h_holders[si] = StringName(str(row[1]))
			_h_items[si] = StringName(str(row[2]))


## damaged_by / character_died of the host, if it has them (the previous host's let go).
func _connect_host(host: Variant) -> void:
	_disconnect_host()
	if typeof(host) != TYPE_OBJECT or not is_instance_valid(host):
		return
	var o: Object = host
	var any: bool = false
	if o.has_signal(&"damaged_by") and not o.is_connected(&"damaged_by", _on_host_damaged):
		o.connect(&"damaged_by", _on_host_damaged)
		any = true
	if o.has_signal(&"character_died") and not o.is_connected(&"character_died", _on_host_died):
		o.connect(&"character_died", _on_host_died)
		any = true
	if any:
		_conn_host = weakref(o)


func _disconnect_host() -> void:
	if _conn_host == null:
		return
	var o: Object = _conn_host.get_ref()
	_conn_host = null
	if o == null or not is_instance_valid(o):
		return
	if o.has_signal(&"damaged_by") and o.is_connected(&"damaged_by", _on_host_damaged):
		o.disconnect(&"damaged_by", _on_host_damaged)
	if o.has_signal(&"character_died") and o.is_connected(&"character_died", _on_host_died):
		o.disconnect(&"character_died", _on_host_died)


func _host_has_died_signal() -> bool:
	if _conn_host == null:
		return false
	var o: Object = _conn_host.get_ref()
	return o != null and is_instance_valid(o) and o.is_connected(&"character_died", _on_host_died)


## The host's damaged_by(attacker, location (world), total_damage): see HITS AND DEATH.
func _on_host_damaged(attacker: Variant, world_hit: Vector2, amount: float) -> void:
	var host: Variant = _host.get_ref() if _host != null else null
	if host != null:
		_damaged(host, attacker, world_hit, amount)


## A hit for a host with no damaged_by signal (a Dictionary, a fake): the same as the
## signal, from a world point (the attacker or where it struck).
func hit(source_world: Vector2, amount: float) -> void:
	var host: Variant = _host.get_ref() if _host != null else null
	_damaged(host, null, source_world, amount)


func _damaged(host: Variant, attacker: Variant, world_hit: Vector2, amount: float) -> void:
	if _rig == null:
		return
	# the push: away from the attacker (or the hit point), in pack space. Worked out for
	# every hit, so a death blow's direction is there for take_corpse
	var src: Vector2 = world_hit
	if typeof(attacker) == TYPE_OBJECT and is_instance_valid(attacker) and attacker is Node2D and attacker != host:
		var an: Node2D = attacker
		src = an.global_position
	var at: Vector2 = global_position
	if typeof(host) == TYPE_OBJECT and is_instance_valid(host) and host is Node2D:
		var hn: Node2D = host
		at = hn.global_position
	var d: Vector2 = at - src
	_last_push = Vector2.ZERO
	if d.length() >= 1.0:
		_last_push = _rig.get_global_transform().affine_inverse().basis_xform(d).normalized()
	_last_push_frame = Engine.get_process_frames()
	if not _active or _dead or amount <= 0.0 or _unseen:
		return
	if host != null and not _host_alive(host):
		return      # the death blow: death takes over
	if bool(_rd(host, "_condition_tick_damage", false)):
		return      # a damage-over-time tick
	if _in_tree and not _vis:
		return
	var mh: float = maxf(float(_rd(host, "max_health", 1.0)), 1.0)
	var k: float = clampf(0.7 + 2.0 * amount / mh, 0.7, 1.3)
	_anim.flinch(_last_push, k)
	flinch_count += 1
	_rest_skip = false


## The body stays at death: corpse_body, a rig, active, and the death clip is built.
func _corpse_ok() -> bool:
	return corpse_body and _rig != null and _active and RigClips.has(RigAnimator.DEATH)


## The host's character_died: the death is a real one (take_corpse plays the clip).
func _on_host_died() -> void:
	_died_pending = true


## Called by the host as it enters its corpse state (ProceduralCharacter._rig2_corpse):
## true = this bridge draws the corpse (the host hides its tombstone). A death the host
## announced (character_died) plays the death clip; a corpse restored or rebuilt (no
## signal) is snapped to the last pose. False (nothing changed): corpse_body is off, no
## rig, on stand-by or unable to draw what the character wears.
func take_corpse(_corpse_host: Variant = null) -> bool:
	if not _corpse_ok() or not _ok():
		return false
	if not _anim.dead():
		_die(not _died_pending)
	_died_pending = false
	visible = true
	return true


## Die: drop the action, the aims, the weapons (fists open, no hold, no bow), choose the
## clip and the twist, start the death layer. `snap`: at the last pose at once.
func _die(snap: bool) -> void:
	_dead = true
	_unseen = false
	_force = true
	_has_last_pos = false
	_sig = -1
	_anim.clear_action()
	_anim.clear_arm_ik()
	_ik_world.clear()
	release_weapons()
	_anim.set_bow(null)
	_anim.set_hold(null)
	for side: String in RigPose.SIDES:
		_gripping[side] = false
		_rig.set_hand_pose(side, "open")      # forced open: the rig's own rule would close a hand on its item
	var p: Vector2 = _last_push if _last_push_frame == Engine.get_process_frames() else Vector2.ZERO
	var mirror: bool = p.x > 0.3
	if p != Vector2.ZERO:
		_twist = clampf(rad_to_deg(Vector2(0.0, -1.0).angle_to(p)), -DEATH_TWIST_MAX, DEATH_TWIST_MAX)
	else:
		_twist = float((get_instance_id() % 7) - 3) * 6.0     # deterministic, no RNG
	_anim.set_dead(true, snap, mirror)
	death_count += 1
	if snap:
		_rig.rotation = deg_to_rad(_twist)
		_anim.update(0.0, true)
	else:
		_rig.rotation = 0.0
	_refresh_process()


func _drop_rig() -> void:
	_disconnect_host()
	release_weapons()
	_bow_paths = []
	_anim.set_hold(null)
	_anim.set_bow(null)
	if _rig != null and is_instance_valid(_rig):
		remove_child(_rig)
		_rig.queue_free()
	_rig = null
	_anim.setup(null)
	_slot_item.clear()
	_hold.clear()
	_hold_on = PackedByteArray([0, 0])
	_held = {"l": "", "r": ""}
	_gripping = {"l": false, "r": false}
	_unsupported = PackedStringArray()


func rig() -> RigCharacter:
	return _rig


func animator() -> RigAnimator:
	return _anim


## The Node2D a weapon holder follows for a hand ("r" = main, "l" = off): global
## position = the weapon's gameplay grip point, global rotation = blade direction (+X).
## Asking for one keeps both anchor nodes written on every pose from then on.
func grip_anchor(side: String) -> Node2D:
	var a: Node2D = _anchors.get(side)
	if a != null and not _anchors_live:
		_anchors_live = true
		_anchor(0, true)
		_anchor(1, true)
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
	_unseen = false
	_rest_skip = false
	_force = on          # switched on: the first sync() poses, whatever the pose rate
	_has_last_pos = false
	if not on:
		release_weapons()
		_anim.clear_arm_ik()
		_ik_world.clear()
	_refresh_process()


func is_active() -> bool:
	return _active


func _refresh_process() -> void:
	set_process(_active and (not _dead or _anim.dying()))


## The cheap part of sync(), for an owner that calls it every frame whether or not
## the bridge is the picture: death (a corpse costs this one is_alive call and
## nothing else) and the equipment signature. Returns what sync() returns: false
## when the new rig cannot show what the character now wears (strict_items).
func poll(host: Variant) -> bool:
	if _rig == null or host == null:
		return false
	var frame: int = Engine.get_process_frames()
	if _unseen and _active:
		# Out of view (auto_lod). DEATH is still noticed at once: one is_alive call.
		# The EQUIPMENT waits until the character is back in view, which is looked for
		# here every frame, so it is dressed below, and posed by sync() later this
		# frame, before anybody can see it.
		# (_host_alive and _out_of_view, written out: this runs every frame for every
		# character that is out of view)
		var alive: bool = true
		var hn: Node2D = null
		if typeof(host) == TYPE_OBJECT:
			var o: Object = host
			if o.get_instance_id() != _h_id:
				_learn(host)
			if _h_alive:
				alive = bool(o.call(&"is_alive"))
			if _h_node:
				hn = o as Node2D
		else:
			alive = bool(_rd(host, "alive", true))
		if alive:
			_alive_frame = frame
			if hn != null and auto_lod and view_cull and _in_tree:
				if frame != _view_frame or _vp_id != _view_vp:
					_read_view(frame, _vp)
				if not _view_rect.has_point(hn.global_position) and not (drives_holders and _busy(hn)):
					return _ok()
			_force = true
			_rest_skip = false
		_unseen = false
	_polled_frame = frame   # sync() later this frame need not ask again
	return _poll(host)


func _host_alive(host: Variant) -> bool:
	if typeof(host) == TYPE_OBJECT:
		var o: Object = host
		if o.get_instance_id() != _h_id:
			_learn(host)
		return bool(o.call(&"is_alive")) if _h_alive else true
	return bool(_rd(host, "alive", true))


## auto_lod's view test: true when `host` is a node this bridge knows, the test applies
## (auto_lod, view_cull, in the tree) and the node is outside its viewport's rectangle.
func _out_of_view(host: Variant, frame: int) -> bool:
	if not (auto_lod and view_cull and _in_tree and _h_node) or typeof(host) != TYPE_OBJECT:
		return false
	var hn: Node2D = host as Node2D
	if hn == null or hn.get_instance_id() != _h_id:
		return false
	if frame != _view_frame or _vp_id != _view_vp:
		_read_view(frame, _vp)
	return not _view_rect.has_point(hn.global_position)


func _poll(host: Variant) -> bool:
	var alive: bool = true
	var o: Object = null
	if typeof(host) == TYPE_OBJECT:
		o = host
		if o.get_instance_id() != _h_id:
			_learn(host)
		if _h_alive:
			alive = bool(o.call(&"is_alive"))
	else:
		alive = bool(_rd(host, "alive", true))
	if alive == _dead:
		if not alive and _corpse_ok():
			# the body stays (visibility is the owner's): a death the host announced, or
			# one first seen alive by a host without the signal, plays the clip
			_die(not _died_pending if _host_has_died_signal() else not _alive_seen)
			_died_pending = false
		else:
			_dead = not alive
			_unseen = false
			_force = alive
			visible = alive and _active
			if _dead:
				_anim.clear_action()
				_anim.clear_arm_ik()
				_ik_world.clear()
				release_weapons()
			elif _anim.dead():
				_anim.set_dead(false)
				_rig.rotation = 0.0
				_twist = 0.0
				_died_pending = false
				for side: String in RigPose.SIDES:
					_rig.set_hand_pose(side, "")    # the hands back to the rule; _sig = -1 re-grips below
			_has_last_pos = false
			_sig = -1
			_refresh_process()
	if _dead:
		return _ok()
	_alive_seen = true
	var sig: int = _signature_obj(o) if o != null else _signature(host)
	if sig != _sig:
		_sig = sig
		_apply_equipment(host, describe(host))
		_place_anchors()     # the hold may have changed: the grip point is the new item's at once
	return _ok()


## The clip the new rig plays for the attack the host is making now, "" when it is
## not attacking or the attack has no clip (ranged, spells): only then should an arm
## be aimed with set_arm_ik.
func attack_clip(host: Variant) -> String:
	var aa: Variant = _rd(host, "attack_animator")
	if aa == null or not bool(_rd(aa, "is_attacking", false)):
		return ""
	var hand: String = str(_rd(aa, "current_hand", _rd(host, "current_hand", "Main")))
	return RigAnimator.action_for(str(_rd(aa, "current_damage_type", "slashing")), hand, _anim.hold() != null)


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
	if drives_holders or _rig == null or not _active or _dead or host == null:
		# drives_holders: the holder itself is on the new hand (place_holders), so the
		# sprite stays as its WeaponShape lays it (its texture is place_holders' business)
		if _w_id[0] != 0 or _w_id[1] != 0:
			release_weapons()
		elif not drives_holders and _bow_spr != null:
			_restore_bow()
		return
	if _unseen:
		return      # out of view (auto_lod): the sprites keep what they have
	var o: Object = null
	if typeof(host) == TYPE_OBJECT:
		o = host
		if o.get_instance_id() != _h_id:
			_learn(host)
	for si: int in 2:
		var holder: Node2D = null
		var item: Node2D = null
		var spr: Sprite2D = null
		if o == null:
			# a Dictionary host has no nodes
			pass
		elif _hold_on[si] == 0 or _h_holders[si] == &"":
			pass
		else:
			var held: Variant = o.get(_h_items[si])
			if is_instance_valid(held):
				item = held as Node2D
				if item != null:
					holder = o.get(_h_holders[si]) as Node2D
					if holder != null and item.get_parent() == holder:
						if item.get_instance_id() == _v_item[si] and is_instance_valid(_v_spr[si]):
							spr = _v_spr[si]
						else:
							var sv: Variant = _rd(item, "sprite")
							if typeof(sv) == TYPE_OBJECT and is_instance_valid(sv):
								spr = sv as Sprite2D
							_v_item[si] = item.get_instance_id() if spr != null else 0
							_v_spr[si] = spr
		if _w_id[si] != 0 and (spr == null or spr.get_instance_id() != _w_id[si]):
			_release_side(si)
		if spr == null:
			continue
		var now: Transform2D = spr.transform
		if _w_id[si] == 0:
			_w_id[si] = spr.get_instance_id()
			_w_spr[si] = spr
			_w_rest[si] = now
			_w_z[si] = spr.z_index
		elif now != _w_set[si]:
			# the weapon re-laid its own sprite (a new texture): that is the rest now
			spr.skew = 0.0
			_w_rest[si] = spr.transform
		var rest: Transform2D = _w_rest[si]
		var out: Transform2D
		var wl: Transform2D = item.transform
		if _a_state[si] == 2:
			_anchor(si, false)      # this pose's grip point, worked out now that it is needed
		if _in_tree and holder.get_parent() == _parent:
			# holder and bridge are siblings under a parent that is never sheared or
			# unevenly scaled (the character): that parent cancels out of D * H^-1, so
			# the same transform comes from local values alone, with no global
			# transform fetched (each fetch walks and re-multiplies the chain)
			var d_local: Transform2D = Transform2D(rotation + _a_rot[si] + PI / 2.0, holder.scale, 0.0, transform * _a_pos[si])
			out = wl.affine_inverse() * holder.transform.affine_inverse() * d_local * wl * rest
		else:
			_anchor(si, true)
			var a: Node2D = _anchor_list[si]
			var gameplay: Transform2D = holder.global_transform
			var drawn: Transform2D = Transform2D(a.global_rotation + PI / 2.0, holder.global_scale, 0.0, a.global_position)
			var wg: Transform2D = gameplay * wl
			out = wg.affine_inverse() * drawn * gameplay.affine_inverse() * wg * rest
		spr.transform = out
		_w_set[si] = spr.transform
		var z: int = _w_z[si] + HOLDER_Z - holder.z_index
		if spr.z_index != z:
			spr.z_index = z
		if si == 1 and not _bow_paths.is_empty():
			_swap_bow(spr)


## drives_holders: put the host's weapon HOLDERS on this rig's hands (see WEAPONS), at
## the end of the frame, after this bridge posed. Each hand that has a hold gets its
## holder at grip_anchor(side) (the Items.json grip point under the posed hand), turned
## 90 degrees (the weapon art points -Y, the grip's +X is the blade direction), at z
## HOLDER_Z; the holder's scale (body_size_mod) is left alone. No outward push. Returns
## a bit per placed side (1 = "l" / off hand, 2 = "r" / main hand): the host places the
## other holders itself. Out of view (auto_lod) the last pose is used.
func place_holders(host: Variant) -> int:
	if not drives_holders or _rig == null or not _active or typeof(host) != TYPE_OBJECT:
		return 0
	var o: Object = host
	if not is_instance_valid(o):
		return 0
	if o.get_instance_id() != _h_id:
		_learn(host)
	if _dead:
		return 0
	var placed: int = 0
	for si: int in 2:
		if _hold_on[si] == 0 or _h_holders[si] == &"":
			continue
		var holder: Node2D = o.get(_h_holders[si]) as Node2D
		if holder == null:
			continue
		if _a_state[si] == 2:
			_anchor(si, false)
		if _in_tree and holder.get_parent() == _parent:
			# siblings under the character: local values, no global transform fetched
			holder.position = transform * _a_pos[si]
			holder.rotation = rotation + _a_rot[si] + PI / 2.0
		else:
			_anchor(si, true)
			var a: Node2D = _anchor_list[si]
			holder.global_position = a.global_position
			holder.global_rotation = a.global_rotation + PI / 2.0
		if holder.z_index != HOLDER_Z:
			holder.z_index = HOLDER_Z
		placed |= 1 << si
		if si == 1 and not _bow_paths.is_empty():
			if _dead:
				_restore_bow()
			else:
				_swap_bow(_main_sprite(o))
	return placed


## The main hand's held weapon Sprite2D (`sprite` of the item in the host's holder), or null.
func _main_sprite(o: Object) -> Sprite2D:
	if _h_items[1] == &"" or _h_holders[1] == &"":
		return null
	var held: Variant = o.get(_h_items[1])
	if not is_instance_valid(held):
		return null
	var item: Object = held
	if item.get_instance_id() == _v_item[1] and is_instance_valid(_v_spr[1]):
		return _v_spr[1]
	var sv: Variant = _rd(item, "sprite")
	var spr: Sprite2D = null
	if typeof(sv) == TYPE_OBJECT and is_instance_valid(sv):
		spr = sv as Sprite2D
	_v_item[1] = item.get_instance_id() if spr != null else 0
	_v_spr[1] = spr
	return spr


static func _bow_texture(path: String) -> Texture2D:
	if not _bow_tex.has(path):
		_bow_tex[path] = load(path) if ResourceLoader.exists(path) else null
	var t: Texture2D = _bow_tex[path]
	return t


## The bow's game sprite drawn like the pack: game_strung, or game_unstrung while the
## animator shows the drawn string. Only a sprite showing the game's own bow texture
## (hold.string.game_sprite) is taken; only its texture is written.
func _swap_bow(spr: Sprite2D) -> void:
	if spr != _bow_spr:
		_restore_bow()
		if spr == null or spr.texture == null or spr.texture.resource_path != _bow_paths[0]:
			return
		_bow_spr = spr
		_bow_orig = spr.texture
	if _bow_spr == null or not is_instance_valid(_bow_spr):
		_bow_spr = null
		return
	var want: Texture2D = _bow_texture(_bow_paths[2] if _anim.string_shown() else _bow_paths[1])
	if want != null and _bow_spr.texture != want:
		_bow_spr.texture = want


## The swapped bow sprite gets the game's texture back.
func _restore_bow() -> void:
	if _bow_spr != null and is_instance_valid(_bow_spr) and _bow_orig != null:
		_bow_spr.texture = _bow_orig
	_bow_spr = null
	_bow_orig = null


## Both hands have a hold, so place_holders places both holders and nothing needs the
## old rig's grips. Given the host, it also asks what place_holders asks before it places
## a holder (the bridge drives the holders and is active, the host has the holder field and
## the node is there), so the old rig is never stopped while a holder would be left unplaced.
func holds_both(host: Variant = null) -> bool:
	if _rig == null or _hold_on[0] == 0 or _hold_on[1] == 0:
		return false
	if host == null:
		return true
	if not drives_holders or not _active or typeof(host) != TYPE_OBJECT or not is_instance_valid(host):
		return false
	var o: Object = host
	if o.get_instance_id() != _h_id:
		_learn(host)
	for si: int in 2:
		if _h_holders[si] == &"" or (o.get(_h_holders[si]) as Node2D) == null:
			return false
	return true


## The host is attacking, or an arm is aimed: the pose is gameplay this frame.
func _busy(host: Variant) -> bool:
	if not _ik_world.is_empty():
		return true
	if typeof(host) != TYPE_OBJECT or not is_instance_valid(host):
		return false
	var o: Object = host
	if o.get_instance_id() != _h_id:
		_learn(host)
	if not _h_aa:
		return false
	var aa: Variant = o.get(&"attack_animator")
	if typeof(aa) != TYPE_OBJECT or not is_instance_valid(aa):
		return false
	var ao: Object = aa
	var st: Variant = ao.get(&"current_state")
	if st == null:
		return false
	var state: int = int(st)
	return state >= RigPose.PHASE_WINDUP and state <= RigPose.PHASE_RECOVERY


## Give every weapon sprite draw_weapons moved its own transform and z back.
func release_weapons() -> void:
	if _w_id[0] != 0:
		_release_side(0)
	if _w_id[1] != 0:
		_release_side(1)
	if _bow_spr != null:
		_restore_bow()


func _release_side(si: int) -> void:
	var spr: Sprite2D = _w_spr[si]
	if si == 1 and _bow_spr != null:
		_restore_bow()
	_w_id[si] = 0
	_w_spr[si] = null
	if is_instance_valid(spr):
		spr.transform = _w_rest[si]
		spr.z_index = _w_z[si]


## Where draw_weapons puts a hand's weapon, as the global transform its holder would
## have on the new rig's hand (tests, debug drawing). Identity when the hand has no hold.
func drawn_holder_xform(side: String, holder_scale: Vector2 = Vector2.ONE) -> Transform2D:
	var hold: Dictionary = _hold.get(side, {})
	if hold.is_empty() or not _anchors.has(side):
		return Transform2D.IDENTITY
	_anchor(RigPose.SIDES.find(side), true)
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


## _signature for a host OBJECT, on StringName gets (a field the host lacks reads null).
static func _signature_obj(o: Object) -> int:
	var h: int = 17
	for key: StringName in _SIG_KEYS:
		var v: Variant = o.get(key)
		h = h * 31
		if typeof(v) == TYPE_OBJECT and is_instance_valid(v):
			var held: Object = v
			h += held.get_instance_id()
	var raw: Variant = o.get(&"body_size_mod")
	if raw != null:
		h = h * 31 + hash(float(raw))
	return h


## A cheap number that changes when what the character wears or holds changes.
static func _signature(data: Variant) -> int:
	if typeof(data) == TYPE_OBJECT and is_instance_valid(data):
		var o: Object = data
		return _signature_obj(o)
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
		var hp: Dictionary = _hold[side]
		var si: int = RigPose.SIDES.find(side)
		_hold_on[si] = 0 if hp.is_empty() else 1
		if not hp.is_empty():
			var hp_p: Vector2 = hp["position"]
			var hp_dir: Vector2 = hp["direction"]
			_hold_point[si] = hp_p + hp_dir * float(hp["hold_offset_px"])
			_hold_dir[si] = hp_dir
	# the main hand's pack worked by both hands (describe: two_hand / bow)
	var main_id: String = str(held["r"])
	_anim.set_hold(_rig.two_hand_spec(main_id, "r") if bool(info.get("two_hand", false)) else null)
	var bow_spec: RigPose.HoldSpec = _rig.bow_spec(main_id, "r") if bool(info.get("bow", false)) else null
	_anim.set_bow(bow_spec)
	var paths: Array[String] = []
	if bow_spec != null:
		var st: Dictionary = RigLibrary.item(main_id).get("hold", {}).get("string", {})
		if st.has("game_sprite") and st.has("game_strung") and st.has("game_unstrung"):
			paths = [str(st["game_sprite"]), str(st["game_strung"]), str(st["game_unstrung"])]
	if paths != _bow_paths:
		_restore_bow()
		_bow_paths = paths
	RigLibrary.keep_textures(_rig)      # (equipment changed, or a new build)
	_rest_skip = false                  # the next sync() runs in full


# ------------------------------------------------------------------------- sync

func _process(delta: float) -> void:
	if not auto_sync or _host == null:
		return
	var host: Variant = _host.get_ref()
	if host == null:
		return
	var frame: int = Engine.get_process_frames()
	if _synced_frame == frame:
		return
	if _unseen and auto_lod and (frame + _h_id) % UNSEEN_EVERY != 0 and not (drives_holders and _busy(host)):
		# out of view: look again only every UNSEEN_EVERY-th frame (an owner's poll()
		# looks every frame and clears _unseen before this runs); the clocks keep time.
		# Death is not left waiting: asked here unless poll() already asked this frame.
		if _alive_frame == frame or _host_alive(host):
			_anim.defer(0.0 if _tree.paused else delta)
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
	var frame: int = Engine.get_process_frames()
	_synced_frame = frame
	var in_tree: bool = _in_tree
	var dt: float = delta
	if dt < 0.0:
		dt = get_process_delta_time() if in_tree else 0.0
	if in_tree and _tree.paused:
		dt = 0.0
	if _unseen and _out_of_view(host, frame) and not (drives_holders and _busy(host)):
		# out of view a moment ago and still: nothing else is read, but its death
		if _alive_frame == frame or _host_alive(host):
			_anim.defer(dt)
			return _ok()
	# death and equipment (already read this frame when the owner called poll)
	if _polled_frame != frame or not in_tree:
		_poll(host)
	if _dead:
		return _sync_dying(host, dt, in_tree, frame) if _active and _anim.dying() else _ok()
	if not _active:
		return _ok()
	var o: Object = null
	if typeof(host) == TYPE_OBJECT:
		o = host
		if o.get_instance_id() != _h_id:
			_learn(host)
	# attack: is one under way?
	var aa: Variant = null
	if o == null:
		aa = _rd(host, "attack_animator")
	elif _h_aa:
		aa = o.get(&"attack_animator")
	var no_attack: bool = false
	var ao: Object = null
	var state: int = RigPose.PHASE_IDLE
	if typeof(aa) == TYPE_OBJECT and is_instance_valid(aa):
		ao = aa
		var st: Variant = ao.get(&"current_state")
		if st != null:
			state = int(st)
		no_attack = state < RigPose.PHASE_WINDUP or state > RigPose.PHASE_RECOVERY
	elif aa == null:
		no_attack = true
	# drives_holders: an attack or an aim makes this pose gameplay (the hit area, tip and
	# projectile origin ride the hand), so none of auto_lod's savings below applies
	var gp: bool = drives_holders and (not no_attack or not _ik_world.is_empty())
	if _rest_skip:
		# auto_lod, and the last full sync left the character standing, in view, at
		# the idle rate. While the host still neither moves nor attacks nor aims, a
		# frame that is not this character's turn to pose has nothing else to do.
		if o != null and no_attack and _ik_world.is_empty() and not _anim.due() and not bool(o.get(&"is_moving")):
			_anim.update(dt)
			return _ok()
		_rest_skip = false
	# facing and place
	var pos: Vector2 = _last_pos
	var has_pos: bool = false
	if o != null and _h_node:
		var hn: Node2D = o as Node2D
		pos = hn.global_position
		has_pos = true
		if _parent != hn:
			global_position = pos
			global_rotation = hn.global_rotation + FACING_OFFSET
	elif _hk(host, "position"):
		pos = _rd(host, "position")
		has_pos = true
	# movement
	if (_h_speed if o != null else _hk(host, "speed")):
		_anim.set_speed(float(_rd(host, "speed", 0.0)))
	elif has_pos:
		if _has_last_pos and dt > 0.0:
			var moving: bool = true
			if o == null:
				moving = bool(_rd(host, "is_moving", true))
			elif _h_moving:
				moving = bool(o.get(&"is_moving"))
			_anim.set_speed((pos - _last_pos).length() / dt if moving else 0.0)
		_last_pos = pos
		_has_last_pos = true
	# attack
	if no_attack:
		# no attack under way: the same as _sync_attack would do, without the reads
		_anim.clear_action()
		if _attacking:
			_attacking = false
			action_finished.emit()
	elif o != null and ao != null:
		_sync_attack_obj(o, ao, state)
	else:
		_sync_attack(host)
	# a bow being drawn turns toward its aim: the host's aim point into pack space
	if _anim.bow() != null:
		_sync_aim(host, o, in_tree)
	# arm IK targets are world points: into pack space each frame
	if not _ik_world.is_empty() and in_tree:
		var inv: Transform2D = _rig.get_global_transform().affine_inverse()
		for side: String in _ik_world:
			var world: Vector2 = _ik_world[side]
			_anim.set_arm_ik(side, inv * world + _rig.origin())
	if auto_lod and in_tree:
		if frame != _view_frame or _vp_id != _view_vp:
			_read_view(frame, _vp)
		if view_cull and has_pos and not gp and not _view_rect.has_point(pos):
			# nobody can see it: the clocks keep time, nothing is posed
			_anim.defer(dt)
			_unseen = true
			_has_last_pos = false     # the speed is measured afresh when it is seen again
			return _ok()
		if _unseen:
			_unseen = false
			_force = true
	if in_tree and not _vis and not gp:
		# hidden (the character, or something above it): in view or not was settled
		# above, so a hidden character that came back into view is no longer _unseen.
		# Nothing is posed; the clocks keep time; _shown() poses it in full the moment
		# it is shown, and failing that the next sync() does.
		_anim.defer(dt)
		_hid = true
		_force = true
		_rest_skip = false
		return _ok()
	var force: bool = _force
	_force = false
	_hid = false
	if auto_lod and in_tree:
		var n: int = IDLE_LOD if (_anim.resting() and not gp) else 1
		if _view_far and not gp:
			n *= 2
		if n != _anim.lod():
			_anim.set_lod(n, get_instance_id())
		if _anim.update(dt, force):
			_place_anchors()
		# (a host with no is_moving has its speed measured from its position each frame)
		_rest_skip = n > 1 and o != null and _h_moving and _h_node and _anim.resting() and _parent == o
		return _ok()
	if _anim.update(dt, force):
		_place_anchors()
	return _ok()


## A dead character's death clip: posed every frame while seen; out of view or hidden
## the time is kept and the last pose is applied once, when it is due. The bridge stops
## processing once the last pose is on.
func _sync_dying(host: Variant, dt: float, in_tree: bool, frame: int) -> bool:
	var seen: bool = not _out_of_view(host, frame) and (not in_tree or _vis)
	if seen:
		_anim.set_lod(1)
		_anim.update(dt, true)
		_rig.rotation = deg_to_rad(_twist) * smoothstep(0.10, 0.55, _anim.death_time())
	else:
		_anim.defer(dt)
		if _anim.death_remaining() <= 0.0:
			_anim.update(0.0, true)
			_rig.rotation = deg_to_rad(_twist)
	if _anim.corpse_done():
		_refresh_process()
	return _ok()


## bow_draw's aim (RigAnimator.set_aim): the host's get_attack_aim_point() (a
## Dictionary host: "aim_point"), a world point, into pack space as the arm IK targets
## are; null (along the facing) otherwise.
func _sync_aim(host: Variant, o: Object, in_tree: bool) -> void:
	if _anim.action() != RigAnimator.BOW_DRAW or not in_tree:
		_anim.set_aim(null)
		return
	var p: Variant = null
	if o != null:
		if o.has_method(&"get_attack_aim_point"):
			p = o.call(&"get_attack_aim_point")
	else:
		p = _rd(host, "aim_point")
	if not (p is Vector2):
		_anim.set_aim(null)
		return
	var world: Vector2 = p
	_anim.set_aim(_rig.get_global_transform().affine_inverse() * world + _rig.origin())


## The world rectangle a viewport shows this frame, grown by VIEW_MARGIN, and whether
## its camera is zoomed out past FAR_ZOOM. Read once a frame, for every bridge.
static func _read_view(frame: int, vp: Viewport) -> void:
	_view_frame = frame
	_view_vp = vp.get_instance_id()
	var ct: Transform2D = vp.get_canvas_transform()
	_view_rect = (ct.affine_inverse() * vp.get_visible_rect()).grow(VIEW_MARGIN)
	_view_far = ct.get_scale().x < FAR_ZOOM


## false while auto_lod keeps this character unposed because it is out of view.
func in_view() -> bool:
	return not _unseen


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
			action = RigAnimator.action_for(str(_rd(aa, "current_damage_type", "slashing")), hand, _anim.hold() != null)
	var t: float = _anim.set_attack(action, state, progress)
	var now: bool = t != RigPose.NO_PHASE
	if _attacking and not now:
		action_finished.emit()
	_attacking = now


## _sync_attack for a host object whose animator object is in WINDUP / STRIKE /
## RECOVERY (`state`): the same reads (attack_phase's rule included) as StringName gets.
func _sync_attack_obj(o: Object, ao: Object, state: int) -> void:
	var progress: float = 0.0
	var timer: Variant = ao.get(&"attack_timer")
	var dur: Variant = ao.get(_PHASE_DURATION[state]) if timer != null else null
	if dur != null and float(dur) > 0.0:
		progress = float(timer) / float(dur)
	else:
		var pv: Variant = ao.get(&"attack_progress")
		if pv != null:
			progress = float(pv)
	var hv: Variant = ao.get(&"current_hand")
	if hv == null:
		hv = o.get(&"current_hand")
	var dv: Variant = ao.get(&"current_damage_type")
	# the clip is chosen when an attack begins and again if its type or hand changes
	if not _attacking or typeof(dv) != typeof(_att_dv) or typeof(hv) != typeof(_att_hv) or dv != _att_dv or hv != _att_hv:
		_att_dv = dv
		_att_hv = hv
		_att_action = RigAnimator.action_for(str(dv) if dv != null else "slashing", str(hv) if hv != null else "Main",
			_anim.hold() != null)
	var t: float = _anim.set_attack(_att_action, state, clampf(progress, 0.0, 1.0))
	var now: bool = t != RigPose.NO_PHASE
	if _attacking and not now:
		action_finished.emit()
	_attacking = now


## After every pose (and every change of what is held): the grip anchors are out of
## date. A bridge the game drives (auto_lod) leaves it at that: draw_weapons works out
## the one grip point it needs (_a_pos / _a_rot, no node written), and the anchor NODES
## are written only for somebody who reads them (grip_anchor, drawn_holder_xform).
## Otherwise, and once grip_anchor() has handed a node out, both nodes are written now.
func _place_anchors() -> void:
	if _rig == null:
		return
	_a_state[0] = 2
	_a_state[1] = 2
	if _anchors_live or not auto_lod:
		_anchor(0, true)
		_anchor(1, true)


## Bring one side's grip point (and, with `node`, its anchor node) up to the rig's pose.
func _anchor(si: int, node: bool) -> void:
	if si < 0 or _rig == null or _hold_on[si] == 0:
		return
	var st: int = _a_state[si]
	if st == 0:
		return
	if st == 2:
		var x: Transform2D = _rig.posed_at(_hand_index[si])
		_a_pos[si] = x * _hold_point[si]
		_a_rot[si] = x.basis_xform(_hold_dir[si]).angle()
		st = 1
	if node:
		_anchor_list[si].transform = Transform2D(_a_rot[si], _a_pos[si])      # one write: position and rotation
		st = 0
	_a_state[si] = st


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
