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
## gender, rig_pack, rig_scene_path, body_size_mod, head_/torso_/back_/legs_/feet_equipment with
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
## CASTS (docs/design/rig2_animation.md 6.5), visual only: while the host's AttackAnimator is
##   in CAST_WINDUP / CAST_RELEASE / CAST_RECOVERY the animator plays a cast clip
##   (RigAnimator.set_cast) phase-locked to it, the windup retimed by cast_windup_duration
##   (the ability's cast_time). The clip and its mask are picked once per cast
##   (cast_pick_for: the ability from ability_manager.current_cast, what each hand holds);
##   an ability with no cast clip (an item's free cast, a multi-step or physical one) shows
##   none. A hand that casts and holds no pack opens while the cast plays. An instant spell
##   (cast_time 0: ability_manager's cast_committed) plays a short flick of the same clip
##   (STRIKE 0.2 s, RECOVERY 0.3 s) along the facing. A cast is gameplay-time like an attack:
##   busy, and posed every frame with drives_holders. The host's cast arm IK is not needed
##   for a cast this bridge animates: ProceduralCharacter stops forwarding it.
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

static var _race_packs: Dictionary = {}    # race id -> races.json body.rig_pack (String or {gender: pack})
static var _race_packs_loaded: bool = false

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
var _pos_dt: float = 0.0             # seconds since _last_pos was read, before this sync (frames skipped out of view)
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
# a shot (shoot / shoot_left): the bullet's aim yaw (RigAnimator.set_gun_yaw) from the host's tip
# and aim point; the aim point is held once the host lets go of it, so the yaw goes out with the
# clip's aux aim and the limiter, not with a snap
var _gun_on: bool = false            # a gun yaw was set (0 is sent once the shot is over)
var _gun_new: bool = false           # an attack began this frame: aim afresh, snap the yaw
var _gun_aim: Vector2 = Vector2.ZERO
var _gun_aim_ok: bool = false
# the shot's yaw target in stages, each from a reference that does not move with the drawn arm
# (_sync_gun_aim): GUN_RAISE (the learned plateau tip), GUN_PLATEAU (held), GUN_SHOT (latched)
var _gun_stage: int = 0
var _gun_hold: float = 0.0             # the target held in GUN_PLATEAU / GUN_SHOT
var _gun_t_prev: float = -1.0          # the clip time of the pose the drawn tip shows now
var _gun_tip_local: Dictionary = {}    # clip -> the de-yawed plateau tip, host-local (unrotated) px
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
# the thrust lane (_sync_thrust_lane): the extra hit shape and the weapon hit area it sits in
var _lane_shape: CollisionShape2D = null
var _lane_area_id: int = 0             # the hit area (Area2D) it is a child of now; 0 = none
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
const _CAST_DURATION: Array[StringName] = [&"cast_windup_duration", &"cast_release_duration", &"cast_recovery_duration"]
## a cast at a point this close to the caster (world px) is a cast on the caster: cast_self
const CAST_SELF_PX: float = 8.0
## the instant-spell flick: STRIKE then RECOVERY of the cast clip, seconds
const FLICK_STRIKE: float = 0.2
const FLICK_RECOVERY: float = 0.3
## traits of an ability that is no spell: no cast clip
const CAST_NO_TRAITS: Array[String] = ["physical", "melee", "natural_weapon", "item_proc", "martial", "Martial"]
static var cast_count: int = 0       # casts that got a clip (tests, the A/B run)
static var flick_count: int = 0      # instant flicks started
var _casting: bool = false           # the host's animator is in a CAST_* state (the pick is latched)
var _cast_clip: String = ""          # the clip picked for it ("" = none)
var _cast_keep: int = RigPose.KEEP_BOTH
var _cast_open: PackedByteArray = PackedByteArray([0, 0])   # per side: opened for the cast
var _flick_on: bool = false
var _flick_t: float = 0.0
var _flick_clip: String = ""
var _flick_keep: int = RigPose.KEEP_BOTH
var _am_conn: WeakRef = null         # the ability manager whose cast_committed is connected
# a new cast while the old one's CAST_RELEASE / RECOVERY still runs (AbilityManager lets the
# next cast start once current_cast clears at the windup's end): it never leaves the CAST_*
# states, so _cast_new() tells it apart: a cast_committed of a timed spell since the pick,
# or the animator back in CAST_WINDUP from a later state or with its timer gone back
var _cast_gen: int = 0               # timed casts committed (cast_committed, cast_time > 0)
var _cast_seen_gen: int = 0          # ... when the latched pick was made
var _cast_seen_state: int = RigPose.PHASE_IDLE   # the CAST_* state and the progress in it
var _cast_seen_p: float = 0.0                    # ... last synced
# the cast's aim (world), held once the host lets go of its aim point: AbilityManager's
# cast_completed releases it at the windup's end, while the clip still plays its release and
# recovery and blends out, so the torso turn stays on the target and goes out with the clip
var _cast_aim: Vector2 = Vector2.ZERO
var _cast_aim_ok: bool = false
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
	elif what == NOTIFICATION_PREDELETE:
		# the thrust lane's shape, when it is in no weapon's hit area, is nobody else's
		if _lane_shape != null and is_instance_valid(_lane_shape) and _lane_shape.get_parent() == null:
			_lane_shape.free()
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


## races.json body.rig_pack for a race and gender: the Rigs/races pack, "" when the
## race has none. A row that has only the old body.rig_scene (a race added before the
## key existed) is read by its scene folder, as before.
static func _race_pack(race_id: String, gender: String) -> String:
	if not _race_packs_loaded:
		_race_packs_loaded = true
		if FileAccess.file_exists(RACES_JSON):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(RACES_JSON))
			if parsed is Dictionary:
				var root: Dictionary = parsed
				var races: Array = root.get("races", [])
				for r: Variant in races:
					if r is Dictionary:
						var rd: Dictionary = r
						var body: Dictionary = rd.get("body", {})
						var named: Variant = body.get("rig_pack")
						if named == null:
							named = _packs_of_scenes(body.get("rig_scene", ""))
						_race_packs[str(rd.get("id", ""))] = named
	var pack: Variant = _race_packs.get(race_id, "")
	if pack is Dictionary:
		var by_gender: Dictionary = pack
		return str(by_gender.get(gender, ""))
	return str(pack)


## body.rig_scene (a path, or {gender: path}) as pack names in the same shape.
static func _packs_of_scenes(scenes: Variant) -> Variant:
	if scenes is Dictionary:
		var out: Dictionary = {}
		var by_gender: Dictionary = scenes
		for g: Variant in by_gender:
			out[g] = _pack_of_scene(str(by_gender[g]))
		return out
	return _pack_of_scene(str(scenes)) if scenes != null else ""


static func _pack_of_scene(scene_path: String) -> String:
	# res://RigCharacters/<pack>/CharacterMesh.tscn: the folder names match Rigs/races
	return scene_path.get_base_dir().get_file() if scene_path != "" else ""


## The Rigs/races pack for a character, "" when it has none (=> old rig).
##   1. `rig_pack`, if the data names one (a ProceduralCharacter: RaceDatabase sets it
##      from races.json body.rig_pack).
##   2. the folder inside `rig_scene_path`, for a host that has only the old field. A
##      host that HAS the field but left it empty is a character the old code draws
##      without a rig (creature, legacy body): no pack.
##   3. neither field (a Dictionary): races.json body.rig_pack for race_id + gender,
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
	for cand: String in [_race_pack(race_id, gender), "%s_%s" % [race_id, gender], race_id]:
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
	var am: Variant = _rd(o, "ability_manager")
	if typeof(am) == TYPE_OBJECT and is_instance_valid(am):
		var amo: Object = am
		if amo.has_signal(&"cast_committed") and not amo.is_connected(&"cast_committed", _on_cast_committed):
			amo.connect(&"cast_committed", _on_cast_committed)
			_am_conn = weakref(amo)


func _disconnect_host() -> void:
	if _am_conn != null:
		var amo: Object = _am_conn.get_ref()
		_am_conn = null
		if amo != null and is_instance_valid(amo) and amo.is_connected(&"cast_committed", _on_cast_committed):
			amo.disconnect(&"cast_committed", _on_cast_committed)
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


## ability_manager.cast_committed: an INSTANT spell (cast_time 0, no windup, so no CAST_*
## state follows) plays the flick of its cast clip. A timed cast is left to sync().
func _on_cast_committed(ability: Variant) -> void:
	if ability == null:
		return
	if float(_rd(ability, "cast_time", 0.0)) > 0.0:
		_cast_aim_ok = false     # a new timed cast aims afresh (an instant one keeps a held aim fading out)
		_cast_gen += 1       # a timed cast: sync() picks its clip again even with no IDLE frame between
		return
	if _rig == null or _dead or not _active:
		return
	var host: Variant = _host.get_ref() if _host != null else null
	if host == null:
		return
	var pick: Dictionary = cast_pick_for(host, ability)
	if pick.is_empty():
		return
	_flick_on = true
	_flick_t = 0.0
	_flick_clip = str(pick["clip"])
	_flick_keep = int(pick["keep"])
	_rest_skip = false
	flick_count += 1


## {"clip", "keep"} the new rig plays for a cast of `ability` by `host`, or {} for none
## (also what ProceduralCharacter asks to know whether the cast is the bridge's: it then
## stops forwarding its cast arm IK). No clip for: an item's cast (meta free_cast), a
## multi-step ability, an ability with a physical / melee / natural_weapon / item_proc /
## martial trait, or a clip clips.json lacks. The kind: targeting.type "self", or a
## `target` (world) within CAST_SELF_PX of the host -> cast_self, else cast / cast_left;
## the side and the mask: RigPose.cast_pick with g = the host's current_hand and a hand
## free when it holds nothing or a spell (an AbilityShape: `ability_id`). `ability` null
## (adopted mid-cast): a targeted cast on the current_hand side.
static func cast_pick_for(host: Variant, ability: Variant, target: Variant = null) -> Dictionary:
	var self_cast: bool = false
	if ability != null:
		if ability is Object:
			var ao: Object = ability
			if not is_instance_valid(ao):
				return {}
			if ao.has_meta(&"free_cast") and bool(ao.get_meta(&"free_cast")):
				return {}
			if ao.has_method(&"is_multi_step") and bool(ao.call(&"is_multi_step")):
				return {}
		elif ability is Dictionary:
			var ad: Dictionary = ability
			if bool(ad.get("free_cast", false)) or bool(ad.get("multi_step", false)):
				return {}
		var traits: Variant = _rd(ability, "traits", [])
		for tr: String in CAST_NO_TRAITS:
			if (traits is Array and (traits as Array).has(tr)) or (traits is Dictionary and (traits as Dictionary).has(tr)):
				return {}
		var tg: Variant = _rd(ability, "targeting", {})
		if tg is Dictionary and str((tg as Dictionary).get("type", "")) == "self":
			self_cast = true
	if not self_cast and target is Vector2 and host is Node2D:
		var tp: Vector2 = target
		var hn: Node2D = host
		self_cast = tp.distance_to(hn.global_position) <= CAST_SELF_PX
	var hand: String = str(_rd(host, "current_hand", "Main"))
	var g: String = "l" if hand == "Off" or hand == "l" else "r"
	var pk: Array = RigPose.cast_pick(self_cast, g, _hand_free(host, "Off"), _hand_free(host, "Main"))
	var clip: String = str(pk[0])
	if not RigClips.has(clip):
		return {}
	return {"clip": clip, "keep": int(pk[1])}


## A hand is free to cast: it holds nothing, or a spell (an AbilityShape, `ability_id`).
static func _hand_free(host: Variant, hand: String) -> bool:
	var item: Variant = _held_node(host, hand)
	if item == null:
		return true
	if item is Object:
		return &"ability_id" in (item as Object)
	if item is Dictionary:
		return (item as Dictionary).has("ability_id")
	return false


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
	_casting = false
	_cast_clip = ""
	_cast_open = PackedByteArray([0, 0])
	_cast_aim_ok = false
	_flick_on = false
	_anim.clear_action()
	_anim.clear_arm_ik()
	_ik_world.clear()
	release_weapons()
	_drop_lane()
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
	_drop_lane()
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
		_drop_lane()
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


## Out of view, every frame: the host's ground speed into the animator, as sync()
## measures it, so the walk's clock and weight move on as they would on screen
## (RigAnimator.set_speed runs the time deferred so far at the old speed). Camera
## independence: an attack that starts out of view is layered over the same walk as in
## a game that never culls.
func _unseen_speed(host: Variant, dt: float) -> void:
	var hn: Node2D = host as Node2D if typeof(host) == TYPE_OBJECT else null
	if hn == null:
		_pos_dt += dt
		return
	if _h_speed:
		_anim.set_speed(float(hn.get(&"speed")))
		return
	var pos: Vector2 = hn.global_position
	var span: float = dt + _pos_dt
	_pos_dt = 0.0
	if _has_last_pos and span > 0.0:
		var moving: bool = bool(hn.get(&"is_moving")) if _h_moving else true
		_anim.set_speed((pos - _last_pos).length() / span if moving else 0.0)
	_last_pos = pos
	_has_last_pos = true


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
## not attacking or the attack has no clip (spells, a two-handed gun): only then should
## an arm be aimed with set_arm_ik.
func attack_clip(host: Variant) -> String:
	var aa: Variant = _rd(host, "attack_animator")
	if aa == null or not bool(_rd(aa, "is_attacking", false)) or bool(_rd(aa, "is_casting", false)):
		return ""      # (a cast sets is_attacking too: it is no attack)
	return attack_pick(host)


## The clip for the host's attack (attack_clip without the is-it-attacking test; the IK gate
## and the picture both go through here, so they cannot disagree): RigAnimator.action_for of
## the animator's damage type and the host's current_hand, with one exception for a gun
## (ranged_bullet): when the current_hand item is no gun and the other hand's is, the gun
## hand shoots (the AI and the context menu attack "Main" while current_hand can be "Off").
func attack_pick(host: Variant) -> String:
	var aa: Variant = _rd(host, "attack_animator")
	var dt: String = str(_rd(aa, "current_damage_type", "slashing")) if aa != null else "slashing"
	var hand: String = str(_rd(aa, "current_hand", _rd(host, "current_hand", "Main"))) if aa != null \
		else str(_rd(host, "current_hand", "Main"))
	return shot_action(host, dt, hand, _anim.hold() != null)


## RigAnimator.action_for of `damage_type` and gun_hand(host, ...), except that a gun with no
## Rigs/items pack (chrome_smoker) plays no clip: its held orientation is not the clip's, so
## its arm keeps the IK aim (attack_clip "" opens ProceduralCharacter's IK gate).
static func shot_action(host: Variant, damage_type: String, hand: String, two_handed: bool) -> String:
	var h: String = gun_hand(host, damage_type, hand)
	var clip: String = RigAnimator.action_for(damage_type, h, two_handed)
	if RigAnimator.GUN_CLIPS.has(clip):
		var item: Variant = _held_node(host, "Off" if h == "Off" or h == "l" else "Main")
		if _held_gun(item) and rig_item_id(_held_game_id(item)) == "":
			return ""
	return clip


## `hand` ("Main" / "Off"), except for a gun shot (`damage_type` ranged_bullet) whose `hand`
## holds no gun while the other hand does: then the other hand.
static func gun_hand(host: Variant, damage_type: String, hand: String) -> String:
	if damage_type != "ranged_bullet":
		return hand
	var h: String = "Off" if hand == "Off" or hand == "l" else "Main"
	var other: String = "Main" if h == "Off" else "Off"
	if not _held_gun(_held_node(host, h)) and _held_gun(_held_node(host, other)):
		return other
	return hand


## A held item that shoots bullets: its primary_damage_type (an object's property, a
## Dictionary's key) is ranged_bullet.
static func _held_gun(item: Variant) -> bool:
	if item == null:
		return false
	if item is Object:
		var o: Object = item
		return is_instance_valid(o) and str(o.get(&"primary_damage_type")) == "ranged_bullet"
	if item is Dictionary:
		var d: Dictionary = item
		return str(d.get("primary_damage_type", "")) == "ranged_bullet"
	return false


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
		_drop_lane()
		return 0
	var o: Object = host
	if not is_instance_valid(o):
		_drop_lane()
		return 0
	if o.get_instance_id() != _h_id:
		_learn(host)
	if _dead:
		_drop_lane()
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
	_sync_thrust_lane(o, placed)
	return placed


## THE THRUST LANE. A thrust clip stabs along the SHOULDER's lane: the blade runs
## parallel to the facing, 8 to 20 px to the weapon hand's side of it (the wider the
## body, the further), where the old rig's hand stabbed along the facing line itself.
## With the hit area under the drawn blade alone (Option A), an orc's dagger passed
## beside a crate standing straight ahead, and every wide body missed a narrow object
## on its facing line (rig_retirement_plan.md G1, regression 3). So from the clip's
## windup_end mark on, the thrusting hand's weapon hit area also covers the strip
## between the blade and the facing line: one more shape in the weapon's own `hitbox`
## Area2D, the convex hull of the blade's rectangle (`hitbox_shape`) and the same
## rectangle moved sideways (across the host's facing) until its centre is on the
## facing line. Nothing reaches further forward or further out than the drawn blade
## does. Objects only: the hit area's mask has no characters (they are MeleeReach's).
## Laid by place_holders, every frame the holders are; gone when no thrust is playing,
## the weapon left the hand, or the bridge stands by, dies or leaves the tree.
const THRUST_LANE_SIDE: Dictionary = {"thrust": 1, "thrust_left": 0, "thrust_2h": 1}
## a blade already this near the facing line (px) gets no lane
const THRUST_LANE_MIN: float = 0.5


func _sync_thrust_lane(o: Object, placed: int) -> void:
	var clip: String = _anim.action()
	if not THRUST_LANE_SIDE.has(clip):
		_drop_lane()
		return
	var si: int = int(THRUST_LANE_SIDE[clip])
	var host: Node2D = o as Node2D
	if host == null or (placed & (1 << si)) == 0 or _h_items[si] == &"" \
			or _anim.action_time() < float(RigClips.marks(clip).get("windup_end", 0.0)):
		_drop_lane()
		return
	var held: Variant = o.get(_h_items[si])
	var item: Node2D = (held as Node2D) if is_instance_valid(held) else null
	var area: Area2D = null
	var blade: CollisionShape2D = null
	if item != null:
		var av: Variant = item.get(&"hitbox")
		var bv: Variant = item.get(&"hitbox_shape")
		if is_instance_valid(av) and is_instance_valid(bv):
			area = av as Area2D
			blade = bv as CollisionShape2D
	var rect: RectangleShape2D = (blade.shape as RectangleShape2D) if blade != null else null
	if area == null or rect == null or not area.is_inside_tree() or blade.get_parent() != area:
		_drop_lane()
		return
	var across: Vector2 = Vector2.RIGHT.rotated(host.global_rotation)
	var off: float = (blade.global_position - host.global_position).dot(across)
	if absf(off) < THRUST_LANE_MIN:
		_drop_lane()
		return
	# the sideways move, in the hit area's own space (the blade shape is its child)
	var move: Vector2 = area.global_transform.affine_inverse().basis_xform(across * -off)
	var half: Vector2 = rect.size * 0.5
	var pts: PackedVector2Array = PackedVector2Array()
	for corner: Vector2 in [Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]:
		var p: Vector2 = blade.transform * corner
		pts.append(p)
		pts.append(p + move)
	if _lane_shape == null or not is_instance_valid(_lane_shape):
		_lane_shape = CollisionShape2D.new()
		_lane_shape.name = "Rig2ThrustLane"
		_lane_shape.shape = ConvexPolygonShape2D.new()
		_lane_area_id = 0
	if _lane_area_id != area.get_instance_id():
		if _lane_shape.get_parent() != null:
			_lane_shape.get_parent().remove_child(_lane_shape)
		area.add_child(_lane_shape)
		_lane_area_id = area.get_instance_id()
	(_lane_shape.shape as ConvexPolygonShape2D).set_point_cloud(pts)


## Take the thrust lane's shape out of the weapon hit area it sits in (kept for the next thrust).
func _drop_lane() -> void:
	if _lane_area_id == 0:
		return
	_lane_area_id = 0
	if _lane_shape != null and is_instance_valid(_lane_shape) and _lane_shape.get_parent() != null:
		_lane_shape.get_parent().remove_child(_lane_shape)


## The thrust lane's shape while it is in a weapon's hit area, else null (tests).
func thrust_lane() -> CollisionShape2D:
	if _lane_area_id == 0 or _lane_shape == null or not is_instance_valid(_lane_shape):
		return null
	return _lane_shape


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
		return _flick_on
	var state: int = int(st)
	return (state >= RigPose.PHASE_WINDUP and state <= RigPose.PHASE_CAST_RECOVERY) or _flick_on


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
	_drop_lane()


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
			var d: float = 0.0 if _tree.paused else delta
			_unseen_speed(host, d)
			_anim.defer(d)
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
	if _flick_on:
		_flick_t += dt       # (before any return below: the flick keeps game time out of view too)
	if _unseen and _out_of_view(host, frame) and not (drives_holders and _busy(host)):
		# out of view a moment ago and still: nothing else is read, but its death and
		# its ground speed (the walk keeps its clock and weight, so an attack started out
		# of view is laid over the same walk as with the camera on it)
		if _alive_frame == frame or _host_alive(host):
			_unseen_speed(host, dt)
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
	var cast_state: bool = false
	var ao: Object = null
	var state: int = RigPose.PHASE_IDLE
	if typeof(aa) == TYPE_OBJECT and is_instance_valid(aa):
		ao = aa
		var st: Variant = ao.get(&"current_state")
		if st != null:
			state = int(st)
		cast_state = state >= RigPose.PHASE_CAST_WINDUP and state <= RigPose.PHASE_CAST_RECOVERY
		no_attack = state < RigPose.PHASE_WINDUP or state > RigPose.PHASE_CAST_RECOVERY
	elif aa == null:
		no_attack = true
	# drives_holders: an attack, a cast or an aim makes this pose gameplay (the hit area,
	# tip and projectile origin ride the hand), so none of auto_lod's savings below applies
	var gp: bool = drives_holders and (not no_attack or _flick_on or not _ik_world.is_empty())
	if _rest_skip:
		# auto_lod, and the last full sync left the character standing, in view, at
		# the idle rate. While the host still neither moves nor attacks nor aims, a
		# frame that is not this character's turn to pose has nothing else to do.
		if o != null and no_attack and not _flick_on and _ik_world.is_empty() and not _anim.due() \
				and not bool(o.get(&"is_moving")):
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
		var span: float = dt + _pos_dt      # (frames skipped out of view included)
		_pos_dt = 0.0
		if _has_last_pos and span > 0.0:
			var moving: bool = true
			if o == null:
				moving = bool(_rd(host, "is_moving", true))
			elif _h_moving:
				moving = bool(o.get(&"is_moving"))
			_anim.set_speed((pos - _last_pos).length() / span if moving else 0.0)
		_last_pos = pos
		_has_last_pos = true
	# attack or cast
	if no_attack:
		# no attack under way: the same as _sync_attack would do, without the reads
		if _casting:
			_cast_end()
		if not (_flick_on and _sync_flick()):
			_anim.clear_action()
			if _attacking:
				_attacking = false
				action_finished.emit()
	elif o != null and ao != null:
		_flick_on = false
		if cast_state:
			var cp: float = _cast_progress_obj(ao, state)
			if _cast_new(state, cp):
				_cast_end()
			if not _casting:
				_cast_begin(host)
			_cast_seen_state = state
			_cast_seen_p = cp
			if not _sync_cast_obj(ao, state, cp):
				_anim.clear_action()
				if _attacking:
					_attacking = false
					action_finished.emit()
		else:
			if _casting:
				_cast_end()
			_sync_attack_obj(o, ao, state)
	else:
		_sync_attack(host)
	# a shot turns the torso onto the bullet's line (the game's own aim rule)
	if _gun_on or _gun_new:
		_sync_gun_aim(host, o, in_tree)
	elif RigAnimator.GUN_CLIPS.has(_anim.action()):
		_sync_gun_aim(host, o, in_tree)
	# a bow being drawn or a spell cast turns toward its aim: the host's aim point into pack space
	if _anim.bow() != null or _casting or _anim.casting():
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
	var act: String = _anim.action()
	var cast: bool = _anim.casting()      # a cast (or flick) driven or blending out
	var aimed: bool = act == RigAnimator.BOW_DRAW or cast
	if not aimed or not in_tree:
		_anim.set_aim(null)
		return
	var p: Variant = null
	if o != null:
		if o.has_method(&"get_attack_aim_point"):
			p = o.call(&"get_attack_aim_point")
	else:
		p = _rd(host, "aim_point")
	var world: Vector2 = Vector2.ZERO
	if p is Vector2:
		world = p
		if cast:
			_cast_aim = world
			_cast_aim_ok = true
	elif cast and _cast_aim_ok:
		world = _cast_aim         # the host let go of its aim (the windup ended): held to the end
	else:
		_anim.set_aim(null)
		return
	_anim.set_aim(_rig.get_global_transform().affine_inverse() * world + _rig.origin())


## A shot's aim yaw (RigAnimator.set_gun_yaw), the bullet's own rule (RigPose.gun_aim_target
## of the host's facing, its weapon tip and its aim point: get_weapon_tip_world_position /
## get_attack_aim_point; a Dictionary host: "tip_point" / "aim_point" / "position"), but never
## fed back from a tip that moves with the drawn arm (the raise swings it out, the kick pulls
## it back, the torso yaw itself turns it: near the 0.35 rad cone edge that flipped the
## target from frame to frame). In stages, one target each, so the torso turns at most twice:
##   GUN_RAISE    (the arm not yet level, aux aim < 1): gun_settle of the tip this clip had
##                on its last plateau (de-yawed, host-local), or of the host's centre on the
##                first shot;
##   GUN_PLATEAU  (the drawn tip shows a plateau pose): the live tip de-yawed (turned back
##                by the yaw the last pose applied), solved for the yaw it settles at
##                (gun_settle); computed on the first such frame, then held;
##   GUN_SHOT     (the clip passed windup_end, the bullet is out): the bullet's own angle,
##                the rule on the live tip of the pose it left from; latched to the clip's end.
## The aim point is held once the host lets go of it. Pure reads. No shot playing: 0 (the
## limiter eases it out). A new attack snaps the yaw to its first target.
const GUN_RAISE: int = 0
const GUN_PLATEAU: int = 1
const GUN_SHOT: int = 2


func _sync_gun_aim(host: Variant, o: Object, in_tree: bool) -> void:
	var snap: bool = _gun_new
	_gun_new = false
	if snap:
		_gun_aim_ok = false
		_gun_stage = GUN_RAISE
		_gun_t_prev = -1.0
	var clip: String = _anim.action()
	if not RigAnimator.GUN_CLIPS.has(clip):
		_anim.set_gun_yaw(0.0)
		_gun_on = false
		_gun_aim_ok = false
		_gun_t_prev = -1.0
		return
	_gun_on = true
	var t: float = _anim.action_time()
	var t_shown: float = _gun_t_prev           # the pose the drawn tip carries (last frame's)
	_gun_t_prev = t
	if t_shown >= 0.0 and t < t_shown - 1e-6:
		_gun_stage = GUN_RAISE                 # the clip began again: a new shot
		t_shown = -1.0
	if not in_tree and o != null:
		_anim.set_gun_yaw(0.0)
		return
	var tip: Variant = null
	var p: Variant = null
	var rot: float = 0.0
	var centre: Vector2 = Vector2.ZERO
	if o != null:
		if o.has_method(&"get_weapon_tip_world_position"):
			tip = o.call(&"get_weapon_tip_world_position")
		if o.has_method(&"get_attack_aim_point"):
			p = o.call(&"get_attack_aim_point")
		var n2: Node2D = o as Node2D
		if n2 != null:
			rot = n2.global_rotation
			centre = n2.global_position
	else:
		tip = _rd(host, "tip_point")
		p = _rd(host, "aim_point")
		rot = float(_rd(host, "rotation", 0.0))
		var hp: Variant = _rd(host, "position", Vector2.ZERO)
		if hp is Vector2:
			centre = hp
	if p is Vector2:
		_gun_aim = p
		_gun_aim_ok = true
	elif _gun_aim_ok:
		p = _gun_aim            # the host let go of its aim: held to the clip's end
	var facing: float = rad_to_deg(Vector2.UP.rotated(rot).angle())
	var w: float = float(RigClips.marks(clip).get("windup_end", 0.0))
	var live: bool = tip is Vector2
	if _gun_stage != GUN_SHOT and t > w and live and t_shown >= 0.0 and t_shown <= w:
		# the shot left from the pose shown now: its own angle, latched
		_gun_hold = RigPose.gun_aim_target(facing, tip, p)
		_gun_stage = GUN_SHOT
	elif _gun_stage == GUN_RAISE and t <= w and live and t_shown >= 0.0 \
			and _anim.action_aux("aim", t_shown) >= 1.0:
		# the drawn tip is on the plateau: the yaw turned back out of it, then settled
		var tip0: Vector2 = centre + ((tip as Vector2) - centre).rotated(-deg_to_rad(_anim.gun_applied()))
		_gun_tip_local[clip] = (tip0 - centre).rotated(-rot)
		_gun_hold = gun_settle(facing, tip0, centre, p)
		_gun_stage = GUN_PLATEAU
	var deg: float = _gun_hold
	if _gun_stage == GUN_RAISE:
		var est: Vector2 = centre
		if _gun_tip_local.has(clip):
			est = centre + (_gun_tip_local[clip] as Vector2).rotated(rot)
		deg = gun_settle(facing, est, centre, p)
	_anim.set_gun_yaw(deg, snap)


## The yaw a shot settles at for a de-yawed tip `tip0` turning with the torso about `pivot`:
## the yaw y whose turned tip the bullet's rule sends along y itself (f(y) = y, f = RigPose.
## gun_aim_target from pivot + (tip0 - pivot) turned by y), so the muzzle drawn and the bullet
## agree. Close in, f falls steeply with y (the muzzle swings past the aim as the torso turns),
## so iterating f overshoots from side to side; the root is bracketed on GUN_SETTLE_STEPS
## samples over the cone and bisected instead, the one nearest 0 taken. f(0) = 0 (the aim
## outside the cone): 0. No root inside the cone: 0 (the shot latch turns it afterwards).
const GUN_SETTLE_STEPS: int = 32


static func gun_settle(facing_deg: float, tip0: Vector2, pivot: Vector2, aim: Variant) -> float:
	var f0: float = RigPose.gun_aim_target(facing_deg, tip0, aim)
	if f0 == 0.0:
		return 0.0
	var lim: float = rad_to_deg(RigPose.GUN_AIM_MAX) * 0.999
	var best: float = INF
	var y_prev: float = -lim
	var g_prev: float = _gun_g(facing_deg, tip0, pivot, aim, y_prev)
	for i: int in range(1, GUN_SETTLE_STEPS + 1):
		var y: float = -lim + 2.0 * lim * float(i) / float(GUN_SETTLE_STEPS)
		var g: float = _gun_g(facing_deg, tip0, pivot, aim, y)
		if g != INF and g_prev != INF and (g == 0.0 or signf(g) != signf(g_prev)):
			var lo: float = y_prev
			var hi: float = y
			var g_lo: float = g_prev
			for k: int in 20:
				var mid: float = 0.5 * (lo + hi)
				var gm: float = _gun_g(facing_deg, tip0, pivot, aim, mid)
				if gm == INF:
					break
				if signf(gm) == signf(g_lo):
					lo = mid
					g_lo = gm
				else:
					hi = mid
			var r: float = 0.5 * (lo + hi)
			if absf(r) < absf(best):
				best = r
		y_prev = y
		g_prev = g
	return 0.0 if best == INF else best


## f(y) - y for gun_settle; INF where the turned tip's rule leaves the cone (f = 0, y != 0).
static func _gun_g(facing_deg: float, tip0: Vector2, pivot: Vector2, aim: Variant, y: float) -> float:
	var f: float = RigPose.gun_aim_target(facing_deg, pivot + (tip0 - pivot).rotated(deg_to_rad(y)), aim)
	if f == 0.0:
		return INF
	return f - y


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
		elif state >= RigPose.PHASE_CAST_WINDUP and state <= RigPose.PHASE_CAST_RECOVERY:
			key = str(_CAST_DURATION[state - RigPose.PHASE_CAST_WINDUP])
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
	if state >= RigPose.PHASE_CAST_WINDUP and state <= RigPose.PHASE_CAST_RECOVERY:
		# a cast (a Dictionary animator): as sync() does for an object one
		_flick_on = false
		if _cast_new(state, progress):
			_cast_end()
		if not _casting:
			_cast_begin(host)
		_cast_seen_state = state
		_cast_seen_p = progress
		if _cast_clip != "" and _drive_cast(RigPose.cast_phase(state), progress,
				float(_rd(aa, "cast_windup_duration", 0.0))):
			return
		_anim.clear_action()
		if _attacking:
			action_finished.emit()
		_attacking = false
		return
	if _casting:
		_cast_end()
	if state < RigPose.PHASE_WINDUP or state > RigPose.PHASE_RECOVERY:
		if _flick_on and _sync_flick():
			return
	else:
		_flick_on = false
		if state >= RigPose.PHASE_WINDUP and state <= RigPose.PHASE_RECOVERY:
			action = attack_pick(host)
	if not _attacking:
		_gun_new = true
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
	if not _attacking:
		_gun_new = true
	if not _attacking or typeof(dv) != typeof(_att_dv) or typeof(hv) != typeof(_att_hv) or dv != _att_dv or hv != _att_hv:
		_att_dv = dv
		_att_hv = hv
		var dts: String = str(dv) if dv != null else "slashing"
		_att_action = shot_action(o, dts, str(hv) if hv != null else "Main", _anim.hold() != null)
	var t: float = _anim.set_attack(_att_action, state, clampf(progress, 0.0, 1.0))
	var now: bool = t != RigPose.NO_PHASE
	if _attacking and not now:
		action_finished.emit()
	_attacking = now


## A cast begins (the first frame in a CAST_* state): pick and latch its clip and mask
## (cast_pick_for on ability_manager.current_cast's ability and target), open the hands it
## casts with that hold no pack.
func _cast_begin(host: Variant) -> void:
	_casting = true
	_cast_seen_gen = _cast_gen
	_cast_aim_ok = false
	var ability: Variant = null
	var target: Variant = null
	var am: Variant = _rd(host, "ability_manager")
	if am != null:
		var cc: Variant = _rd(am, "current_cast")
		if cc is Dictionary:
			var cd: Dictionary = cc
			ability = cd.get("ability")
			target = cd.get("target_position")
	var pick: Dictionary = cast_pick_for(host, ability, target)
	_cast_clip = str(pick.get("clip", ""))
	_cast_keep = int(pick.get("keep", RigPose.KEEP_BOTH))
	_rest_skip = false
	if _cast_clip == "":
		return
	cast_count += 1
	for si: int in 2:
		var side: String = RigPose.SIDES[si]
		if (_cast_keep & (1 << si)) != 0 and str(_held[side]) == "" and _rig.hand_pose(side) != "open":
			_rig.set_hand_pose(side, "open")
			_cast_open[si] = 1


## The cast is over (the animator left its CAST_* states): the hands opened for it go back
## to the rule (a fist on a held spell). The clip blends out on its own.
func _cast_end() -> void:
	_casting = false
	_cast_clip = ""
	for si: int in 2:
		if _cast_open[si] == 1:
			_cast_open[si] = 0
			var side: String = RigPose.SIDES[si]
			_rig.set_hand_pose(side, "grip" if bool(_gripping[side]) else "")


## A new cast began while the latched one was still in its CAST_* states (no IDLE frame
## between, so the latch would keep the old cast's clip, side, mask and open hands): a
## timed cast_committed since the pick, or the animator in CAST_WINDUP again after a later
## CAST_* state or with its progress gone back. `state` / `progress`: this frame's.
func _cast_new(state: int, progress: float) -> bool:
	if not _casting:
		return false
	if _cast_gen != _cast_seen_gen:
		return true
	return state == RigPose.PHASE_CAST_WINDUP and (_cast_seen_state > RigPose.PHASE_CAST_WINDUP
		or progress < _cast_seen_p - 1e-6)


## The phase progress of an animator object in a CAST_* `state`: rebuilt from attack_timer
## and the state's duration (attack_phase's rule), else attack_progress.
func _cast_progress_obj(ao: Object, state: int) -> float:
	var timer: Variant = ao.get(&"attack_timer")
	var dur: Variant = ao.get(_CAST_DURATION[state - RigPose.PHASE_CAST_WINDUP]) if timer != null else null
	if dur != null and float(dur) > 0.0:
		return float(timer) / float(dur)
	var pv: Variant = ao.get(&"attack_progress")
	return float(pv) if pv != null else 0.0


## The cast clip for an animator object in a CAST_* `state` at `progress` (_cast_progress_obj),
## the windup's length from cast_windup_duration. False when this cast has no clip or the
## clip let go.
func _sync_cast_obj(ao: Object, state: int, progress: float) -> bool:
	if _cast_clip == "":
		return false
	var wv: Variant = ao.get(&"cast_windup_duration")
	var windup: float = float(wv) if wv != null else 0.0
	return _drive_cast(RigPose.cast_phase(state), progress, windup)


func _drive_cast(phase: int, progress: float, windup_s: float) -> bool:
	var t: float = _anim.set_cast(_cast_clip, phase, clampf(progress, 0.0, 1.0), windup_s, _cast_keep)
	var now: bool = t != RigPose.NO_PHASE
	if _attacking and not now:
		action_finished.emit()
	_attacking = now
	return now


## The instant-spell flick (no CAST_* state): STRIKE over FLICK_STRIKE s, RECOVERY over
## FLICK_RECOVERY s, on _flick_t (advanced at the top of sync()). False once it is over.
func _sync_flick() -> bool:
	var phase: int = RigPose.PHASE_STRIKE
	var p: float = _flick_t / FLICK_STRIKE
	if _flick_t >= FLICK_STRIKE:
		phase = RigPose.PHASE_RECOVERY
		p = (_flick_t - FLICK_STRIKE) / FLICK_RECOVERY
	if _flick_t >= FLICK_STRIKE + FLICK_RECOVERY:
		_flick_on = false
		return false
	var t: float = _anim.set_cast(_flick_clip, phase, p, 0.0, _flick_keep)
	_attacking = t != RigPose.NO_PHASE
	if not _attacking:
		_flick_on = false
	return _attacking


## True while the instant-spell flick plays.
func flicking() -> bool:
	return _flick_on


## True while the host is in a CAST_* state; cast_clip() is the clip picked ("" = none).
func casting() -> bool:
	return _casting


func cast_clip() -> String:
	return _cast_clip


func cast_keep() -> int:
	return _cast_keep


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
