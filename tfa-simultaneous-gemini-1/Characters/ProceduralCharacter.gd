# procedrual character.gd
# Attach to a Node2D that will be the character root
extends CharacterBody2D
class_name ProceduralCharacter
@onready var game = get_node_or_null("/root/Game")
# Character data
var character_data: Dictionary = {}
var Name = ""
var skin_color: Color = Color.BEIGE
var hair_color: Color = Color("#4a3728")  # Default brown hair
var body_color: Color  # Derived from skin_color, slightly darker
var traits: Dictionary = {}
# Faction
var faction_id: String = "neutral"
# Spawn-time default alertness for this character's AI. Cascade:
#   1. Maps.json npc_spawn override
#   2. factions.json default_alertness for our faction
#   3. "unaware" fallback
# Set by TopDownCharacterDatabase.build_character and applied to $AI via
# ai.apply_default_alertness(). Empty string until build_character runs.
var default_alertness: String = ""
# Stable id from data/TopDownCharacters.json - assigned by build_character.
# Used by QuestManager (and PartySidePanel's icon lookup) to identify a
# character independently of their (mutable) display_name.
var template_id: String = ""
var is_protagonist = false
var AI_enabled = false
var is_player_controlled: bool = false
# WAIT order (party context menu or T): the AI still targets and attacks
# hostiles in LOS but all AI locomotion is gated off (ai.gd _move_toward).
# Persists across selection changes until "Resume"/T. The setter drives the
# stop-hand indicator so every writer (menu, hotkey, tests) stays in sync.
var hold_position: bool = false:
	set(v):
		hold_position = v
		_sync_wait_indicator()
# Dialogue / interaction
var dialogues: Array = []
var current_dialogue_index: int = 0
var interact_options: Array = ["Inspect"]

# Favorability toward the protagonist. Shifted by dialogue choices whose
# preferred/disliked traits match this character's `traits`. Clamped to
# [-100, 100]. Protagonist's own value is unused (skipped on apply).
var favorability: int = 0
signal favorability_changed(delta: int, total: int, reason: String)

# Net trait rating for a dialogue choice: sum of preferred trait tiers minus
# sum of disliked trait tiers, both pulled from this character's `traits`.
# Missing traits contribute 0. Used both for choice-button reaction display
# and the favorability delta applied on selection.
func rate_choice(preferred: Array, disliked: Array) -> int:
	var score: int = 0
	for t in preferred:
		score += int(traits.get(t, 0))
	for t in disliked:
		score -= int(traits.get(t, 0))
	return score

## Smallest favour change (after clamping) that plays the approve/disapprove cue.
const FAVOUR_SFX_MIN_DELTA := 2

func apply_favorability_delta(delta: int, reason: String = "") -> void:
	if delta == 0:
		return
	var old_favorability: int = favorability
	favorability = clamp(favorability + delta, -100, 100)
	favorability_changed.emit(delta, favorability, reason)
	# Favour decides whether a companion refuses downtime work, so announce
	# every change (dialogue choices, forced downtime, downtime results).
	var applied: int = favorability - old_favorability
	if applied == 0 or is_protagonist:
		return
	GameLog.add_entry("%s %s (%+d favour, now %d)." % [Name, "approves" if applied > 0 else "disapproves", applied, favorability])
	# Companions only, and not for a ±1 nudge. One dialogue choice moves every
	# companion's favour at once, so the throttle makes that a single cue.
	if is_party_member() and absi(applied) >= FAVOUR_SFX_MIN_DELTA:
		if applied > 0:
			SfxManager.play_ui_throttled("favour_up", 0.5, "charm_chime", Vector2(0.97, 1.03), -8.0)
		else:
			SfxManager.play_ui_throttled("favour_down", 0.5, "favor_down", Vector2(0.97, 1.03), -6.0)
	if is_inside_tree() and get_parent():
		# While paused only PROCESS_MODE_ALWAYS nodes tween (see notify()).
		var host: Node = self if PauseManager.is_paused else get_parent()
		Globals.show_floating_text("%+d favour" % applied, global_position, host,
			Color.LIGHT_GREEN if applied > 0 else Color.SALMON, 0, Globals.NOTICE_FONT_SIZE)

# Titles (e.g. "Reverend Mother", "Smith"). Drives town services panel and
# is shown above the speaker name in dialogue. The first title is the primary.
var titles: Array = []

var action_queue: ActionQueue = null
var _was_paused: bool = false

const DEATH_MARKER_TEXTURE_PATH := "res://Items/tombstone.png"
# Meta set on a character whose coming death is already explained in the log,
# so _on_character_died skips its generic "<Name> has died." line.
const DEATH_LOGGED_META := &"death_already_logged"

# Throw targeting state — set by PartySidePanel when "Throw" is selected
var pending_throw: Dictionary = {}  # {item_index, item_data} or empty
var pending_dash: bool = false
var pending_bite: bool = false
var _aim_line: AimLine = null
# Thrown items fly this far whatever the clicked distance; the aim line is
# clamped to match (PartySidePanel's paused throws use it too).
const THROW_RANGE := 400.0

var _death_marker: Sprite2D = null

# Tactical path planning (Doorkickers 2-style)
var tactical_path: TacticalPath = null
var path_drawer: PathDrawer = null
var path_input_handler: PathInputHandler = null
# Body parts
var body: Line2D
var head: Line2D
var hair: Line2D
var left_arm: Line2D
var right_arm: Line2D
var left_leg: Line2D
var right_leg: Line2D

var current_hand = "Main"
var display_name = "John Doe"

# Ability Resolution:
## AbilityManager handles casting, cooldowns, and multi-step sequences
var ability_manager: AbilityManager

## Currently casting ability — delegates to ability_manager.current_cast
var current_cast: Dictionary:
	get: return ability_manager.current_cast if ability_manager else {}
	set(value):
		if ability_manager:
			ability_manager.current_cast = value

## Cooldowns are no longer tracked — the school-resource system replaces them.
## Reads return an empty dict so any lingering save/load code that touches this
## property doesn't crash.
var cooldowns: Dictionary:
	get: return {}
	set(_value):
		pass

## This character's duration multipliers by trait: a condition landing on
## them with its template duration lasts that times the entry for each of its
## traits (ConditionManager.apply_condition), and the impact VFX of an ability
## they cast lasts visual_duration times the entries for its traits
## (_get_modified_visual_duration). Neutral, i.e. empty, unless the
## character's data gives entries ("modify_duration_by_trait": {"fire": 1.5}
## for a creature that burns longer; load_from_data). Round 5 dropped the old
## defaults every character carried (fire 1.2, ice 1.5, aoe 1.3, magical 1.1),
## which made Burning last 6 s instead of its authored 5. Only the data load
## sets it, so saves don't carry it (Game._serialize_character).
var MODIFY_DURATION_BY_TRAIT: Dictionary = {}

## Preloaded visual effect scenes
var _effect_cache: Dictionary = {}
var _active_condition_vfx: Dictionary = {}  # condition_id -> Node (VFX instance attached to character)
var _active_condition_sfx: Dictionary = {}  # condition_id -> int SfxManager handle (loop or one-shot)
## While true, conditions applied to this character play no sound. Game sets it
## around the save / map-restore re-apply, which would otherwise sting every
## restored condition on load.
var suppress_condition_sfx: bool = false
## The windup sound of the cast in progress (SfxManager handle), so an
## interrupted cast can cut it off instead of booming on after the fizzle.
var _cast_sfx_handle: int = 0
# What the last take_damage did, for hit_sound_key(): raw damage, how much of it
# armour / DR soaked up, and whether an off-hand shield did at least half of that.
var _last_hit_raw: float = 0.0
var _last_hit_absorbed: float = 0.0
var _last_hit_by_shield: bool = false

#Shaking
# --- NEW: Shake & Push Variables ---
var current_shake_intensity: float = 0.0
var shake_decay_rate: float = 10.0
var current_shake_offset: Vector2 = Vector2.ZERO
@export var body_size_mod = 1.1
# Leg animation
var leg_swing_time: float = body_size_mod * Globals.default_leg_swing_time
@export var leg_swing_speed: float = body_size_mod *Globals.default_leg_swing_speed  # How fast legs oscillate
@export var leg_swing_amount: float = body_size_mod * Globals.default_leg_swing_amount  # How far legs swing
@export var leg_length: float = body_size_mod *Globals.default_leg_length       # Length of each leg
@export var leg_width: float = body_size_mod *Globals.default_leg_width         # Thickness of legs
@export var leg_spacing: float =body_size_mod * Globals.default_leg_spacing       # Distance between legs (left-right)

# Equipment slots (using new shape-based system)
var head_equipment: EquipmentShape = null
var torso_equipment: EquipmentShape = null  # Breastplate, armor covering body
var back_equipment: EquipmentShape = null   # Cape, backpack
var legs_equipment: EquipmentShape = null   # Pants
var feet_equipment: EquipmentShape = null   # Boots

# Equipment holders (Node2D attachment points)
var head_slot: Node2D
var torso_slot: Node2D
var back_slot: Node2D
var legs_slot: Node2D
var feet_slot: Node2D

# Body part sprite overlays (bespoke art over procedural animation)
var body_part_sprites: BodyPartSprites = null
var use_sprite_overlays: bool = false
var body_sprite_data: Dictionary = {}  # Paths to body part sprite textures
# Manifest-driven rig (Option B): when the body_sprite_data's head sprite has a
# sibling body_manifest.json, head/torso/arms are driven by SkeletalBodyRig
# (gap-free, proportion-preserving) instead of legacy BodyPartSprites. Legs stay
# procedural in both paths. Mutually exclusive with body_part_sprites.
var skeletal_rig: SkeletalBodyRig = null
var use_skeletal_rig: bool = false

# --- Auto-rig (CharacterRig mesh scene) integration -------------------------
# Option C: when a race's body block declares body.rig_scene, the visual +
# animation layer is a packaged CharacterRig (Node2D) child, replacing BOTH the
# legacy Line2D body and SkeletalBodyRig. The CharacterBody2D host is unchanged;
# it feeds the rig only high-level state (set_moving / play_action / facing via
# node rotation) and NEVER pushes per-frame joints (the rig self-animates). See
# _setup_character_rig().
var rig_scene_path: String = ""          # res:// path to a CharacterMesh.tscn
var rig_pack: String = ""                # races.json body.rig_pack: the Rigs/races pack (read by rig2 only)
var rig_scale: float = 0.0               # uniform scale; 0 = auto/default
var character_rig: Node2D = null         # the instantiated CharacterRig scene
var _rig_grip_r: Node2D = null            # rig weapon anchors (WRIST->HAND joint, +X = blade)
var _rig_grip_l: Node2D = null
var _rig_holder_sync_queued := false

# Holder z for rig characters. The weapon inside the holder carries z -3 (set in
# _on_active_weapon_changed for the legacy arms, which sit at -2), and the character
# Facing-aware: the foreshortened rest pose tucks the hands (and anything they
# hold) in FRONT of the body, where the EQ boots (rig z19) live on short races.
# Front-facing, the held item must draw ABOVE those layers or a knife visibly
# vanishes under the boots -- the cost is the grip handle drawing over the
# fingers, a sub-pixel sliver at game scale (the old z2 "blade under the Body
# polygon so the fist covers the grip" trade went the other way and lost).
# Back-facing, the hands are on the FAR side of the body: the item hides
# behind everything, including z-4 back equipment.
const RIG_HOLDER_Z_FRONT := 21
const RIG_HOLDER_Z_BACK := -7

# --- Held-item hand clearance ------------------------------------------------
# grip_l/grip_r sit on the WRIST->HAND joint, NOT on the fingertips: rig.json
# also carries a fingertip_* joint that export_mesh_godot.py never emits. Across
# all 43 exported rig.json files |hand->fingertip| / |wrist->hand| measures
# 0.97-1.26 (mean 1.11, median 1.11), so the drawn fist covers roughly one
# hand-length of whatever is pinned AT the anchor -- ~10 world units on a
# dhampir male, ~7 on a human female. A dagger only reaches
# total_length * grip_position * body_size_mod = 25 * 0.65 * 1.1 = 17.9 units
# forward of the anchor, so barely 7 units of blade clear the fingers; a
# greatsword reaches 64 and never had the problem. So the push MUST scale
# (inversely) with weapon size, and with the race's hand size.
#
# NOTE: the holder also carries the weapon's melee Area2D (WeaponShape._setup_hitbox
# add_childs it onto the weapon) and Game.gd's blade-clash sampling, so this nudge
# moves the hitbox forward by the same few pixels. Keep the cap small for that reason.
#
# Tuning: raise HAND_CLEARANCE_TARGET to show more blade; raise
# HAND_CLEARANCE_MAX only if the grip should ride further toward the fingertips.
# HAND_FINGER_REACH is measured geometry, not taste -- leave it alone.
const HAND_FINGER_REACH := 1.10        # |hand->fingertip| as a multiple of |wrist->hand|
const HAND_CLEARANCE_TARGET := 2.4     # aim the tip this many finger-reaches past the anchor
const HAND_CLEARANCE_MAX := 0.65       # cap the push at this fraction of the finger reach,
# so the grip itself never travels out from under the fingers
const HAND_CLEARANCE_MIN_GRIP := 0.55  # centre-gripped gear (bows, staves) is exempt

# World-space distance from the rig's grip anchor to the fingertips, cached in
# _setup_character_rig. 0 = no rig / unknown, which disables the push.
var _rig_finger_reach: float = 0.0

## Outward push (world units, along the grip's +X == the forearm/hand axis) for
## an item held at a rig grip anchor. The fist covers _rig_finger_reach units of
## anything pinned at the anchor, so short weapons are pushed out until their tip
## stands HAND_CLEARANCE_TARGET finger-reaches clear of it; anything already
## longer than that (longswords, axes, greatswords, polearms) gets exactly 0 and
## keeps its current, correct grip. Capped at HAND_CLEARANCE_MAX of the reach so
## the grip stays under the fingers -- the weapon reads as HELD, just further out.
## OLD RIG ONLY. With the rig2 flag on and the new rig on screen the holders ride the
## new rig's hands (Rig2Bridge.place_holders, Option A of docs/rigging_rewrite.md 3.6)
## and this push is NOT applied: the new hand already places the item (its fist is
## drawn over the hilt and the pack's hold point puts Items.json grip_position under
## it), so the hit area stays exactly under the drawn blade.
func _held_item_clearance(item: Node2D, holder: Node2D) -> float:
	# is_instance_valid, not '== null': a freed Object does NOT compare equal to
	# null in Godot 4, and this runs deferred, a frame after a disarm/queue_free.
	if _rig_finger_reach <= 0.0 or holder == null or not is_instance_valid(item):
		return 0.0
	var w: WeaponShape = item as WeaponShape
	if w == null:
		return 0.0
	# Centre-gripped gear has no outward end to reveal; pushing a bow or a staff
	# along the hand axis just balances it on the fingertips.
	if w.grip_position <= HAND_CLEARANCE_MIN_GRIP:
		return 0.0
	# holder.scale is body_size_mod (see _update_holder_scale), and the host
	# CharacterBody2D itself is never scaled, so this is already world units.
	var forward: float = w.total_length * w.grip_position * holder.scale.x
	var want: float = _rig_finger_reach * HAND_CLEARANCE_TARGET
	return clampf(want - forward, 0.0, _rig_finger_reach * HAND_CLEARANCE_MAX)

func _rig_sync_holders() -> void:
	# End-of-frame holder sync (see _sync_character_rig). WeaponShape art
	# points -Y at rot 0 while the grip's +X is the blade direction, hence
	# the +PI/2. The holder is then nudged along that same +X by
	# _held_item_clearance so a short blade emerges from under the fingers
	# instead of being swallowed by the fist.
	_rig_holder_sync_queued = false
	# Facing 0 == the art's authored south (toward the viewer); the far half
	# flips the held items behind the body (see RIG_HOLDER_Z_FRONT/BACK).
	var hz: int = RIG_HOLDER_Z_FRONT if absf(wrapf(rotation, -PI, PI)) < PI * 0.5 \
		else RIG_HOLDER_Z_BACK
	# rig2 on screen: the holders (and with them the hit areas, tip and projectile
	# origin) ride the NEW rig's hands, no push (Option A, docs/rigging_rewrite.md 3.6).
	# Bit 1 = off hand placed, bit 2 = main hand; a hand it did not place follows the
	# old rig as below.
	var placed: int = 0
	if _rig2_on:
		placed = int(_rig2.place_holders(self))
	if (placed & 2) == 0 and _rig_grip_r != null and is_instance_valid(_rig_grip_r) and main_hand_holder != null:
		var push_r: float = _held_item_clearance(current_main_hand_item, main_hand_holder)
		var out_r: Vector2 = Vector2.RIGHT.rotated(_rig_grip_r.global_rotation)
		main_hand_holder.global_position = _rig_grip_r.global_position + out_r * push_r
		main_hand_holder.global_rotation = _rig_grip_r.global_rotation + PI / 2.0
		main_hand_holder.z_index = hz
	if (placed & 1) == 0 and _rig_grip_l != null and is_instance_valid(_rig_grip_l) and off_hand_holder != null:
		var push_l: float = _held_item_clearance(current_off_hand_item, off_hand_holder)
		var out_l: Vector2 = Vector2.RIGHT.rotated(_rig_grip_l.global_rotation)
		off_hand_holder.global_position = _rig_grip_l.global_position + out_l * push_l
		off_hand_holder.global_rotation = _rig_grip_l.global_rotation + PI / 2.0
		off_hand_holder.z_index = hz
	if _rig2_on:
		_rig2.draw_weapons(self)   # with place_holders this only keeps each weapon's sprite as its WeaponShape lays it

## Defer a holder sync to end-of-frame. The rig is a CHILD, so it animates its
## bones after this node's _process; copying the grip transforms inline would
## trail the hand by a frame -- visible as a detached blade during fast swings.
func _queue_rig_holder_sync() -> void:
	if (_rig_grip_r != null or _rig_grip_l != null) and not _rig_holder_sync_queued:
		_rig_holder_sync_queued = true
		call_deferred("_rig_sync_holders")
var _rig_last_moving: bool = false       # so set_moving fires only on change
# The rig art is authored FRONT-FACING (+Y / south); TFA forward is local -Y. A
# single local rotation on the rig child makes its face LEAD the movement
# direction (verified in all directions). Applied in ONE place only — never
# per-part — which structurally avoids the legacy split-orientation bug.
const RIG_FACING_OFFSET := PI
# Uniform scale fallback. Matches the legacy SkeletalBodyRig render_scale (~0.065).
# NOTE: deriving from body_width/bone-root-span overshoots ~2x because the arm
# bone ROOTS sit inboard of the visual shoulders — a proper auto-derive must
# measure the VISUAL shoulder width (torso polygon), not the bone spacing.
const RIG_DEFAULT_SCALE := 0.06

enum HairStyle {
	NONE,
	HORSESHOE,      # Original balding/receding hairline
	FULL,           # Normal full head of hair
	COMBOVER,       # Side-swept comb over
	POMPADOUR,      # High volume front swept back
	BUZZCUT,        # Very short all over
	MOHAWK,         # Strip down the middle
	LONG,           # Long hair extending past back of head
	BRAIDS,         # Two braids running along left and right sides
	BUN,            # Hair gathered in a bun at the back
	PIGTAILS,       # Two small bunches on left and right sides
	MANE            # Mane running along spine (for horses/quadrupeds)
}
var hair_style: HairStyle = HairStyle.FULL

enum HeadShape {
	HUMANOID,    # Default oval
	ORCISH,      # Wider, squarer jaw + tusks
	DRACONIC,    # Elongated snout, tapering forward
	CANINE,      # Animal head with short snout
	EQUINE       # Long narrow head (horse)
}
var head_shape: HeadShape = HeadShape.HUMANOID
var head_features: Array = []  # e.g. ["elf_ears", "animal_ears"]

# Head feature nodes (created by _create_racial_features)
var head_features_node: Node2D = null

enum BodyType {
	BIPEDAL,     # Default (2 legs, 2 arms)
	QUADRUPED    # 4 legs, no arms (unless has_arms), elongated body, tail
}
var body_type: BodyType = BodyType.BIPEDAL
var body_length: float = 0.0       # Front-to-back length for quadrupeds
var has_tail: bool = false
var tail_length: float = 0.0
var has_arms: bool = true          # Quadrupeds can have arms (centaur)

# Quadruped-specific body parts
var front_left_leg: Line2D = null
var front_right_leg: Line2D = null
var tail: Line2D = null
var tail_swing_time: float = 0.0
var tail_swing_speed: float = 4.0  # Faster when moving
var tail_idle_speed: float = 1.5
# Offset applied to head/hair/features for quadrupeds (head at front of body)
var _head_offset: Vector2 = Vector2.ZERO
# Inventory and weapons (using new shape-based system)
var inventory: Inventory
var current_main_hand_item: Node2D = null
var current_off_hand_item: Node2D = null
var main_hand_holder: Node2D
var off_hand_holder: Node2D
var unarmed_strike_damage_type = "bludgeoning"
var unarmed_strike_damage = 5  # final damage at STR 50; scaled by damage_multiplier
# Optional natural-weapon proc: an ability id whose effects fire when an
# unarmed strike lands (same vocabulary as WeaponShape.on_hit_ability).
# Set per-race via races.json "unarmed_strike", overridable per-template.
var unarmed_on_hit_ability = ""

func _main_hand_is_two_handed() -> bool:
	return current_main_hand_item is WeaponShape and current_main_hand_item.is_two_handed()

# Attack system
@onready var attack_animator: AttackAnimator = $AttackAnimator

# Movement
var target_position: Vector2
var target_rotation: float = 0.0
var is_moving: bool = false

# --- Planned-facing hold -----------------------------------------------------
# After a planned action node resolves (a drawn FACE arrow, a queued attack) the
# character KEEPS that facing for a beat before path-aligned facing takes over
# again. Without this the very next MOVE waypoint write clobbers target_rotation
# on the same frame the turn lands, so a drawn "check the left alley" arrow is
# invisible and a body can never look sideways while walking forward.
# Path-aligned facing writes go through set_path_facing(), which PARKS the angle
# in _pending_path_facing while the hold runs and applies it when the hold
# expires (the existing rotation_speed lerp in _update_movement eases it in).
# Direct target_rotation writes (real-time input, AI, an explicit new aim) are
# deliberately NOT gated - an explicit re-aim always wins immediately.
# Set to 0.0 to restore the old snap-back behaviour exactly.
@export var planned_facing_hold_time: float = 0.8
var _facing_hold_remaining: float = 0.0
var _pending_path_facing: float = NAN
# Time the character has been blocked against a wall while is_moving; once it
# exceeds the threshold, _update_movement repaths (or gives up so the action
# queue advances).
var _movement_stuck_time: float = 0.0
# Consecutive stuck-repaths without reaching a waypoint; bounded so a truly
# trapped body still falls back to the fake-arrival contract.
var _stuck_repaths: int = 0
# Net-progress stuck tracking: best distance-to-target achieved on the current
# leg, and the leg's target (a change of target resets the window).
var _stuck_best_dist: float = INF
var _stuck_target: Vector2 = Vector2(INF, INF)
# Waypoint-based pathfinding for real-time movement
var _nav_waypoints: Array[Vector2] = []
var _nav_index: int = 0
var _last_nav_target_tile: Vector2i = Vector2i(-999, -999)
# The last held-click goal came back pathless: don't re-drain the whole A*
# component every frame while the button is held on the same tile.
var _nav_goal_failed: bool = false
# "No path" was shown during the current middle-button hold
var _cant_reach_shown: bool = false
# Queued MOVE already announced as "Path blocked" (its instance id)
var _blocked_move_id: int = 0

# Ice sliding state
var is_ice_sliding: bool = false
var _ice_slide_direction: Vector2 = Vector2.ZERO
var _ice_slide_speed: float = 0.0

# Knockback / external force state. apply_external_force integrates force over
# its duration into knockback_velocity; _update_knockback drains it via
# friction each frame and overrides regular movement until it reaches zero.
var knockback_velocity: Vector2 = Vector2.ZERO
var knockback_friction: float = 150.0
var knockback_active: bool = false

# Scripted dash state (ability move_to_target). Drives velocity through
# move_and_slide so the dash respects walls instead of phasing through them.
var _dash_motion_active: bool = false
var _dash_motion_dir: Vector2 = Vector2.ZERO
var _dash_motion_speed: float = 0.0
var _dash_motion_remaining: float = 0.0
var _dash_motion_max_time: float = 0.0
var _dash_motion_elapsed: float = 0.0
var _dash_motion_on_complete: Callable

# Scripted JUMP state (rooftop traversal; jump-capable races only). The arc is
# a straight lerp that deliberately phases over walls/gaps — collision vs
# STRUCTURES is suspended for its duration and restored on landing.
var _jump_active: bool = false
var _jump_from: Vector2 = Vector2.ZERO
var _jump_to_world: Vector2 = Vector2.ZERO
var _jump_target_surface: float = 0.0
var _jump_target_on_roof: bool = false
var _jump_elapsed: float = 0.0
var _jump_duration: float = 0.0
var _jump_saved_mask: int = 0
var _jump_takeoff_elev: float = 0.0

# Scripted FALL state (forced off a ledge/roof, deck destroyed, or a jumper's
# controlled big drop). Short vertical settle; damage applied on landing.
var _fall_active: bool = false
var _fall_from_elev: float = 0.0
var _fall_to_elev: float = 0.0
var _fall_elapsed: float = 0.0
var _fall_duration: float = 0.0

# Condition-driven movement timers (for player-controlled override)
var _panic_timer: float = 0.0
var _flee_timer: float = 0.0

# Footstep tracking: emit one footstep sound + hearing event per
# FOOTSTEP_DISTANCE pixels of accumulated motion.
const FOOTSTEP_DISTANCE: float = 32.0
var _distance_since_last_step: float = 0.0

@export var sight: float = 1.0  # Base sight stat
var fov_angle_degrees: float = 150.0  # Field of view in degrees
@export var hearing: float = 1.0 #base hearing stat

@export var targeting_confusion = 0.0
@export var restricted_actions_by_trait= {
		"manipulate": false,
		"attack": false,
		"magic": false,
		"arcane": false,
		"holy": false,
		"occult": false,
		"primal": false,
		"concentration": false
	}
@export var bonus_damage = 0.0
var bide_pending_bonus: float = 0.0
@export var bonus_damage_against_trait = {
	"giant": 0.0,
	"draconic": 0.0,
	"fungal": 0.0,
	"fae": 0.0,
	"oneiric":0.0,
	"mechanical": 0.0,
	"organic": 0.0,
	"metal": 0.0,
	"undead": 0.0,
	"angelic": 0.0,
	"devil": 0.0,
	"demon": 0.0
}

var CRIT_FAIL_THRESHOLD = 96
var CRIT_THRESHOLD = 5

# Arm IK settings (smaller for top-down proportions)
var ARM_SEGMENT_LENGTHS: Array = Globals.DEFAULT_ARM_SEGMENT_LENGTHS.map(func(length): return length * body_size_mod)
const ARM_JOINT_CONSTRAINTS: Array[Vector2] = [
	Vector2(-135, 135),  # Shoulder
	Vector2(0, 145),      # Elbow
	Vector2(-45, 45)      # Wrist
]
const IK_ITERATIONS: int = 10

# Arm state
var left_arm_joints: Array[Vector2] = []
var right_arm_joints: Array[Vector2] = []
var left_arm_target: Vector2
var right_arm_target: Vector2

# Base attributes (1-100 scale, 50 is average human)
@export var strength: int = 50      # Damage multiplier, weapon clash power
@export var constitution: int = 50  # HP multiplier, stagger resistance
@export var dexterity: int = 50     # Speed multiplier (move + attack)
@export var will: int = 50
@export var intelligence: int = 50
@export var charisma: int = 50
@export var luck: int = 0
# --- Add these modifier variables near your other vars ---
var strength_modifier: float = 0.0
var constitution_modifier: float = 0.0
var dexterity_modifier: float = 0.0
var will_modifier: float = 0.0
var intelligence_modifier: float = 0.0
var charisma_modifier: float = 0.0
var luck_modifier: float = 0.0
var sight_modifier: float = 0.0
var hearing_modifier: float = 0.0
var fov_modifier: float = 0.0
var mp_regen_modifier: float = 0.0
var crit_threshold_modifier: float = 0.0
var crit_fail_modifier: float = 0.0
# Pool-size modifiers from conditions (Hypochondria halves max HP, Focused adds
# a focus pip), cached by _on_stats_recalculated.
var max_hp_mult: float = 1.0
var max_focus_bonus: int = 0

# --- Helper to get effective attribute values ---
func effective_strength() -> float:
	return strength + strength_modifier

func effective_constitution() -> float:
	return constitution + constitution_modifier

func effective_dexterity() -> float:
	return dexterity + dexterity_modifier

func effective_will() -> float:
	return will + will_modifier

func effective_intelligence() -> float:
	return intelligence + intelligence_modifier

func effective_charisma() -> float:
	return charisma + charisma_modifier

func effective_luck() -> float:
	return luck + luck_modifier

## The sight stat with its condition modifiers: the same value the vision code
## uses (_sight_stat), which also re-derives when the base `sight` changes.
func effective_sight() -> float:
	return _sight_stat()

func effective_hearing() -> float:
	return hearing + hearing_modifier

func effective_fov() -> float:
	return fov_angle_degrees + fov_modifier

func effective_mp_regen() -> int:
	return int(mp_regen_amount + mp_regen_modifier)

func effective_crit_threshold() -> float:
	return CRIT_THRESHOLD + crit_threshold_modifier

func effective_crit_fail_threshold() -> float:
	return CRIT_FAIL_THRESHOLD + crit_fail_modifier
	
	
var speed_modifier: float = 0.0
# Innate (racial) speed offset, as the same FRACTION of base walking speed that
# conditions use. Kept separate from `speed_modifier` because that field is
# recomputed from scratch on every stat recalculation — writing the racial bonus
# straight into it meant the first condition a character picked up silently
# deleted their race's legs. This is the base the recalculation starts from.
var base_speed_modifier: float = 0.0
# Additional speed bonus that applies *only* on the world map. Conditions like
# "force_marching" stack onto this and never affect tactical-map movement.
# Game.gd sets `on_world_map = true` for every character it spawns into a map
# with is_world_map; the move_speed getter folds this bonus in when that flag
# is set.
var overland_speed_modifier: float = 0.0
var on_world_map: bool = false
# Elevation in signed stories, purely POSITIONAL (tile under feet, refreshed
# each frame + on spawn). Intentionally not persisted in live_state.
var current_elevation: float = 0.0
# Roof layer: true while standing ON a roof (a stacked surface over the ground;
# interiors below keep ground elevation). Only jumpers ever set this.
var on_roof: bool = false
# Local ground under the tile current_elevation was last read from (ABSOLUTE
# stories; GridManager.ground_ref: the bare terrain, or on a water-layer map the
# open-water surface over a river bed, or a bridge's bank ground). Cached by _refresh_elevation — which is suppressed while airborne —
# so height_above_ground (and with it the view layer / cone tier) cannot
# flicker mid-jump off a terrace. Tests that poke current_elevation directly
# keep reading it against ground 0.
var current_ground_elev: float = 0.0

# Height of the surface we stand on above the local terrain (0 on bare ground,
# deck height on a battlement, roof height on a roof).
func height_above_ground() -> float:
	return current_elevation - current_ground_elev

# On a roof, or on a surface at least one story above the local ground. THE
# predicate for the sight-cone tier and (via GridManager.is_high_layer) the
# view layer — never an absolute elevation compare (a terrace walker at
# ground 8 is on the ground layer).
func is_on_raised_surface() -> bool:
	return on_roof or height_above_ground() >= GridManager.HIGH_LAYER_STORIES

# shadow_item_cull_mask of this character's sight cones (LineOfSight /
# NPCLineOfSight). Relief maps: GROUND (so the ground and art, light_mask 1,
# receive the shadows at all) plus the elevation-band bit of our eye, so an
# uphill viewer's cone is not shadowed by lower-terrace walls and cliffs
# shadow cones from below. Flat maps: the GROUND/HIGH tiers exactly.
func sight_cone_mask() -> int:
	if GridManager.relief_los:
		return CollisionLayers.SIGHT_MASK_GROUND | GridManager.cone_band_bit(GridManager.cone_band(current_elevation))
	return CollisionLayers.SIGHT_MASK_HIGH if is_on_raised_surface() else CollisionLayers.SIGHT_MASK_GROUND

# Stealth mode's pink elevated-surface cone (NPCLineOfSightHigh): what a
# viewer one story up would see — the band above ours on relief maps.
func elevated_cone_mask() -> int:
	if GridManager.relief_los:
		return CollisionLayers.SIGHT_MASK_GROUND | GridManager.cone_band_bit(GridManager.cone_band(current_elevation) + 1)
	return CollisionLayers.SIGHT_MASK_HIGH

# Render-layer boost while on_roof: above the RoofLayer cover quads (z 120) so
# roof-walkers draw ON the roof instead of vanishing under it in roof view.
# Managed exclusively by _refresh_elevation. Must stay BELOW
# UnexploredFogLayer.FOG_Z (140): a roof-walker in never-seen territory has to
# be filtered blue-grey like everything else.
const ROOF_WALKER_Z := 135
var _roof_z_boosted: bool = false
var _pre_roof_z: int = 5
# Race-driven jump capability (RaceDatabase): 0.0 = non-jumper (every existing
# race; all jump/fall branches are dead code for them).
var jump_height: float = 0.0
var jump_range: int = 1
var fall_damage_mult: float = 1.0
var arm_length: float = 0.0
var race_id: String = ""
# Melee hand reach per unit body_size_mod (MeleeReach.hand_reach_px): this race's
# data/races.json body.hand_reach, MeleeReach.HAND_REACH_PX (48) when the race
# has none or no race is set. Read from the race table on demand and cached per
# race_id, so a race change (RaceDatabase.apply_race_to_character sets race_id)
# is picked up without a second copy to keep in sync.
var hand_reach: float:
	get:
		if not _hand_reach_cached or race_id != _hand_reach_race:
			_hand_reach_cached = true
			_hand_reach_race = race_id
			_hand_reach_val = MeleeReach.HAND_REACH_PX
			if race_id != "" and RaceDatabase.has_race(race_id):
				var race: Dictionary = RaceDatabase.get_race_data(race_id)
				var body: Dictionary = race.get("body", {})
				_hand_reach_val = float(body.get("hand_reach", MeleeReach.HAND_REACH_PX))
		return _hand_reach_val
var _hand_reach_cached: bool = false
var _hand_reach_race: String = ""
var _hand_reach_val: float = 48.0
var creature_type: String = "Humanoid"
var gender: String = "male"
var creature_size: String = "Medium"
var racial_features: Array = []
var walking_noise: float = 1.0
var background_id: String = ""

# --- Physical record (RaceDatabase.roll_body_metrics) ---
# Rolled per character from the race's height/weight/age blocks in races.json.
# Flavour, not simulation: nothing in combat reads them, but the character
# sheet — the Scarlatti carta d'identità — prints them, so they have to be
# stable across map transitions (see options.body_metrics in RaceDatabase).
var race_height: int = 0    # cm
var race_weight: int = 0    # kg
var age: int = 0
var base_age: int = 20      # the race's adulthood / middle / venerable brackets
var middle_age: int = 40
var old_age: int = 60

# Per-character portrait override. Empty means "use the template's icon" —
# only a character built through creation (or a template-less spawn) sets it.
var icon_path: String = ""

func get_elevation() -> float:
	return current_elevation

# Re-derive elevation from the tile under our feet and retier the sight-cone
# lights. Called every unpaused frame + on spawn (Game._spawn_character) so a
# warp arrival onto a deck reads deck elevation before its light is added.
# Layer-aware: a character ON a roof reads the roof surface, not the ground
# (or interior) beneath it.
func _refresh_elevation() -> void:
	var t := GridManager.world_to_map(global_position)
	var e: float
	if on_roof and GridManager.has_roof(t):
		e = GridManager.roof_at(t)
	else:
		e = GridManager.effective_elev(t)
	# the local ground: the terrain, or the open-water surface over a river bed
	# (P3-D: a bridge walker is measured from its banks, never the bed)
	var g: float = GridManager.ground_ref(t)
	# Roof-walkers render ABOVE the RoofLayer cover (z 120): boost the root z
	# while on_roof and restore on dismount. This is the single chokepoint
	# every mover path funnels through (jump land, fall, warp, per-frame), so
	# no transition can leave the boost stale. Checked before the no-change
	# early-out: on_roof can flip while the ELEVATION value stays equal (e.g.
	# roof at 0-ish story deltas), and the boost must track the flag, not e.
	if on_roof and not _roof_z_boosted:
		_roof_z_boosted = true
		_pre_roof_z = z_index
		z_index = ROOF_WALKER_Z
	elif not on_roof and _roof_z_boosted:
		_roof_z_boosted = false
		z_index = _pre_roof_z
	# Both must match: a deck spanning a slope keeps e constant while the
	# ground under it (and so the height above it) changes.
	if is_equal_approx(e, current_elevation) and is_equal_approx(g, current_ground_elev):
		return
	current_elevation = e
	current_ground_elev = g
	var mask: int = sight_cone_mask()
	for n in ["LineOfSight", "NPCLineOfSight"]:
		var l := get_node_or_null(n)
		if l:
			l.shadow_item_cull_mask = mask
	# Stealth mode's elevated-surface cone shows what a GROUND viewer sees on
	# raised walkways; from up on one, the main cone already covers it.
	if has_node("NPCLineOfSightHigh") and game != null and is_instance_valid(game) and game.has_method("sync_npc_elevated_cone"):
		game.sync_npc_elevated_cone(self)

# Configuration
@export_group("Wound Lines")
@export var wound_line_color: Color = Color(0.6, 0.0, 0.0, 0.9)  # Dark red
@export var wound_line_width: float = 2.0
@export var wound_line_min_length: float = 8.0
@export var wound_line_max_length: float = 20.0

@export_group("Severing")
@export var sever_blood_multiplier: float = 5.0  # Stronger bleed burst when severed
@export var stump_color: Color = Color(0.5, 0.0, 0.0, 1.0)  # Dark red stump

# Active wound lines on each limb (LimbType -> Array of Line2D)
var wound_lines: Dictionary = {}

# Track severed limbs for visual updates
var severed_limbs: Dictionary = {}  # LimbType -> bool

var conditions = {}
@onready var condition_manager: ConditionManager = $ConditionManager
# Derived stats (calculated from attributes)

# --- Update your existing getters to use effective values ---

# HP scale (balance pass): an average character (CON 50, no Martial tier) has
# 30 HP. That's the yardstick the whole damage table is authored against —
# average one-hander ~15 net damage = 2 hits, dagger ~10 = 3 hits, a heavy
# two-hander ~30 = 1 hit on an unarmoured target. Martial tiers add +2 each,
# so the toughest plausible body (CON 100, Martial 5) sits at 50 HP = 5 dagger
# hits, the design ceiling for "nobody is a raw-HP sponge".
# Note the /5.0 is float division on purpose: the old `int(con) / 10` was
# integer division and made HP a coarse step function.
var max_hp: int:
	get: return maxi(1, int((20 + int(effective_constitution() / 5.0) + int(traits.get("Martial", 0)) * 2) * max_hp_mult))

# --- Single-bar character HP (replaces the old per-limb HP system) ---
# `max_health` is an alias of `max_hp` so the conventional name lives alongside
# the legacy one (CharacterUI already references max_health/current_health).
# `current_health` is the only stored HP value; initialized in load_from_data
# (or after _create_body_parts when spawned without data).
var max_health: int:
	get: return max_hp
var current_health: int = 1  # placeholder; set to max_health on init

var max_MP: int:
	get: return int(effective_will())

var rotation_speed: float:
	get: return 8.0 * (effective_dexterity() / 50.0)

# Pure STRENGTH scaling: 1.0 at the average STR of 50, 0.7 at STR 20, 1.5 at
# STR 100. Weapon damage in Items.json is authored as the STR-50 final number.
# `bonus_damage` used to be summed in here, which made a condition granting
# "+2 bonus damage" into a ×3.0 multiplier — three times the intended effect
# and scaling with the weapon. It is now applied as the flat bonus it was
# authored as, in Game._apply_attacker_damage_mods.
var damage_multiplier: float:
	get: return 0.5 + (effective_strength() / 100.0)

var move_speed: float:
	get:
		var bonus := speed_modifier
		if on_world_map:
			bonus += overland_speed_modifier
		return GridManager.TILE_SIZE * (0.7 + (effective_dexterity() / 100.0)) * (1.0 + bonus)
@export var dash_speed_multiplier: float = 5.0
@export var dash_duration: float = 0.2
@export var dash_cooldown: float = 0.8
@export var avoidance_radius: float = 50.0
@export var avoidance_strength: float = 200.0
var is_dashing: bool = false
var dash_timer: float = 0.0
var dash_cooldown_timer: float = 0.0


var attack_speed_multiplier: float:
	get: return 0.5 + (effective_dexterity() / 100.0)

var clash_power: float:
	get: return effective_strength() + (effective_constitution() * 0.3)
#MP — retained for backwards compat (some legacy abilities/conditions still
# reference it). New ability costs flow through the school resources below.
@export var MP = max_MP
@export var mp_regen_amount: int = 5
@export var mp_regen_interval: float = 0.5
var mp_regen_timer: float = 0.0

# ===== School Resources =====
# Five school-tied resources. Max for each comes from the matching character
# trait tier (Martial→adrenaline, Arcane→focus, Primal→harmony, Holy→devotion,
# Occult→souls). When a character has tier 0 in a school, that pool is zero
# and the side panel hides its icon.
const SCHOOL_RESOURCE_MAP := {
	"Martial": "adrenaline",
	"Arcane": "focus",
	"Primal": "harmony",
	"Holy": "devotion",
	"Occult": "souls",
}
const RESOURCE_SCHOOL_MAP := {
	"adrenaline": "Martial",
	"focus": "Arcane",
	"harmony": "Primal",
	"devotion": "Holy",
	"souls": "Occult",
}

var adrenaline: int = 0
var focus: int = 0
var harmony: int = 0
var devotion: int = 0
var souls: int = 0
var stress: int = 0  # Will-based stress meter; at max it rolls an affliction

# Focus held by an active Concentration spell (part of `focus`, not spendable)
# until the spell ends.
var concentration_locked_focus: int = 0
# Concentration tracking: ability_id -> {"name": String, "focus": int,
# "conditions": Array of {"target", "condition_id", "instance"},
# "objects": Array of Nodes (force fields, clouds)}: what the cast installed.
var active_concentrations: Dictionary = {}
const CONCENTRATION_COLOR := Color(0.8, 0.65, 1.0)

# Rich soul records captured by bind_soul. Each entry is a Dictionary describing
# the source victim (name, race, gender, intelligence, traits...). Overflow beyond
# `max_souls` is placed into the inventory as Soul items.
var captured_souls: Array = []

# Holy Vow state.
var active_vows: Dictionary = {}      # vow_id -> { days_maintained: int, broken: bool }
var vow_holy_bonus: int = 0           # daily Holy tier bonus from vows
var saint_day_devotion_bonus: int = 0  # +1 today if any observed saint's feast falls today
var vow_poverty_points: int = 0       # accumulated Poverty points
var holy_tier_next_day_pending: int = 0  # queued from meditation/devotion/flagellation/ration burn
var holy_tier_today: int = 0  # the one-day part of vow_holy_bonus; VowManager takes it back next day

# Patron pact (Occult). Empty string = no patron.
var patron_id: String = ""

# NPC opt-out for the school-resource cost gate. NPCs without school tiers
# would otherwise be locked out of every school-tagged ability. Set true on
# legacy NPC templates so their existing kit keeps firing.
var npc_unlimited_resources: bool = false

# Resource tick state
const RESOURCE_TICK_INTERVAL := 0.5
var _resource_tick_timer: float = 0.0
var _focus_regen_accum: float = 0.0
var _harmony_regen_accum: float = 0.0
var _devotion_regen_accum: float = 0.0
var _adrenaline_regen_accum: float = 0.0

# Visible-ally adrenaline trigger radius (px).
const ALLY_VISION_RADIUS := 500.0

var max_adrenaline: int:
	get: return int(traits.get("Martial", 0))
var max_focus: int:
	get: return int(traits.get("Arcane", 0)) + max_focus_bonus
var max_harmony: int:
	get: return int(traits.get("Primal", 0))
var max_devotion: int:
	get: return int(traits.get("Holy", 0)) + vow_holy_bonus + saint_day_devotion_bonus
var max_souls: int:
	get: return int(traits.get("Occult", 0))
var max_stress: int:
	get: return max(1, int(effective_will()))

# Spendable focus excludes the portion locked by an active Concentration spell.
var spendable_focus: int:
	get: return max(0, focus - concentration_locked_focus)

# Load from dictionary

func to_data() -> Dictionary:
	return {
		"strength": strength,
		"constitution": constitution,
		"dexterity": dexterity,
		"will": will,  
		"intelligence": intelligence, 
		"charisma": charisma,
		"stress": stress
	}

# Body dimensions (top-down view: width is left-right, height is front-back)
@export var body_width: float = Globals.default_body_width   # Shoulder width (horizontal)
@export var body_height: float = Globals.default_body_height  # Body depth/thickness (vertical in top-down)
@export var head_width: float = Globals.default_head_width   # Head width (left-right)
@export var head_length: float = Globals.default_head_length  # Head length (front-back, oval shape)
@export var shoulder_y_offset: float = Globals.default_shoulder_y_offset # How far back shoulders are from head center (positive = back)
# When > 0, BodyPartSprites scales head/torso/arms by this single uniform factor
# (preserving the source PNGs' relative proportions) instead of stretching each
# sprite to per-axis race dimensions. Legs still use legacy scaling. Set in race
# data via `body.body_scale` (see races.json).
@export var body_scale: float = 0.0


# Collision settings
@export var collision_enabled: bool = true
var collision_radius: float:
	get: return max(body_width, head_width) / 2.0 + 2.0  # Derived from body size
@export var minimum_separation: float = 5.0  # Extra buffer between characters
var collision_shape: CollisionShape2D
var collision_area: Area2D
var body_collision_shape: CollisionShape2D
# Corpse-loot container view: aliased to inventory.items on death so the corpse
# quacks like a chest for ChestInventoryWindow (which reads/mutates `contents`).
var contents: Array = []

const AbilityTargetingScript = preload("res://Abilities/AbilityTargeting.gd")
var targeting_system: Node2D
var _awaiting_target_release: bool = false

# Add reference to the child ConditionManager
signal character_reached_target
signal character_died
signal weapon_changed(weapon: WeaponShape)
signal attack_hit(damage: int, damage_type: int)
signal limb_severed_event(character, limb_type)
signal took_damage(character, amount)
signal resource_changed(resource_name: String, current: int, max_value: int)
# Fires whenever this character takes any damage (via take_damage). The
# attacker may be null for condition-driven damage (poison ticks, etc.).
# Game.gd subscribes to broadcast a "witnessed attack" event to nearby AI;
# this character's own AI also self-bumps from AT_EASE.
signal damaged_by(attacker, location: Vector2, total_damage: float)
# Fires whenever current_health changes (damage, heal, init, load).
# CharacterUI and PartySidePanel subscribe to keep the bar in sync.
signal health_changed(new_health: int, max_health_val: int, character)

func _ready() -> void:
	target_position = global_position
	targeting_system = AbilityTargetingScript.new()
	 # Connect condition signals
	condition_manager.condition_applied.connect(_on_condition_applied)
	condition_manager.condition_removed.connect(_on_condition_removed)
	condition_manager.condition_expired.connect(_on_condition_expired)
	condition_manager.stats_recalculated.connect(_on_stats_recalculated)
	condition_manager.triggered_effect_fired.connect(_on_triggered_effect_fired)
	condition_manager.condition_suppressed.connect(_on_condition_suppressed)
	condition_manager.condition_unsuppressed.connect(_on_condition_unsuppressed)
	condition_manager.condition_stacks_changed.connect(_on_condition_stacks_changed)
	# 2. Name it (optional, but helps with debugging)
	targeting_system.name = "AbilityTargeting"
	add_child(targeting_system)
	# Set up AbilityManager
	ability_manager = AbilityManager.new()
	ability_manager.name = "AbilityManager"
	add_child(ability_manager)
	ability_manager.cast_started.connect(_on_ability_cast_started)
	ability_manager.cast_completed.connect(_on_ability_cast_completed)
	ability_manager.cast_interrupted.connect(_on_ability_cast_interrupted)
	ability_manager.cast_failed.connect(_on_ability_cast_failed)
	ability_manager.cast_committed.connect(_on_ability_cast_committed)
	ability_manager.step_started.connect(_on_ability_step_started)
	ability_manager.step_completed.connect(_on_ability_step_completed)

	_setup_condition_display()
	process_mode = Node.PROCESS_MODE_ALWAYS
	_setup_inventory()
	_setup_action_queue()
	_setup_tactical_path()
	_setup_equipment_slots()
	_setup_attack_system()
	_setup_collision()
	_create_body_parts()
	_initialize_arms()
	initialize_limbs()
	# Init the single-bar HP pool. load_from_data also sets this after parsing,
	# but spawning a character without data (debug paths) still needs full HP.
	current_health = max_health
	TimeManager.time_updated.connect(_on_time_updated)
	targeting_system.connect("targeting_confirmed", _on_targeting_confirmed)
	_on_stats_recalculated() # Initialize the effective stats
	_setup_alertness_indicator()
	_setup_wait_indicator()
	# Ordering hardening: every current spawner add_childs BEFORE
	# build_character, so _ready's fresh procedural Line2Ds always precede the
	# rig build. If a future caller builds first, the Line2Ds created above
	# would paint OVER the live rig with nothing re-hiding them — re-assert.
	if character_rig != null and is_instance_valid(character_rig):
		_set_procedural_geometry_visible(false)
	# LOS light is added by Game.gd after spawn (not here) to control
	# per-character settings like cull masks and NPC visibility
func _setup_action_queue() -> void:
	action_queue = ActionQueue.new()
	action_queue.name = "ActionQueue"
	add_child(action_queue)
	
	# Configure queue behavior
	action_queue.max_queue_size = 10
	action_queue.queue_only_when_paused = false  # Set true if you only want queueing while paused
	
	# Optional: connect to signals for UI feedback
	action_queue.action_queued.connect(_on_action_queued)
	action_queue.action_started.connect(_on_action_started)
	action_queue.action_completed.connect(_on_action_completed)

# Optional signal handlers for UI feedback
# Orders given while paused that get no target reticle (weapon swap, turn,
# item use, throw) would leave no trace until unpause, so confirm each with a
# short label and a log line. Path conversions run unpaused and are drawn by
# PathDrawer; a queued dash shows its own aim ribbon (its reticle).
func _on_action_queued(action: ActionQueue.Action) -> void:
	if not PauseManager.is_paused or action.reticle != null or action.data.get("from_path", false):
		return
	if not is_party_member():
		return
	var label := ""
	var what := ""
	match action.type:
		ActionQueue.ActionType.CYCLE_WEAPON:
			label = "Swap planned"
			what = "swap %s-hand weapon" % String(action.data.get("hand", "Main")).to_lower()
		ActionQueue.ActionType.FACE:
			label = "Turn planned"
			what = "turn"
		ActionQueue.ActionType.USE_ITEM:
			label = "Item planned"
			what = "use an item"
		ActionQueue.ActionType.USE_ABILITY:
			var ability_id: String = action.data.get("ability_id", "")
			var ability_data: Dictionary = AbilityDatabase.get_ability_data(ability_id)
			label = "Cast planned"
			what = "use %s" % ability_data.get("display_name", ability_id.replace("_", " "))
		ActionQueue.ActionType.CUSTOM:
			var callable = action.data.get("callable")
			var method: String = String(callable.get_method()) if callable is Callable and callable.is_valid() else ""
			if method == "dash" or action.data.has("dash_target"):
				label = "Dash planned"
				what = "dash"
			elif method == "_execute_throw":
				label = "Throw planned"
				what = "throw an item"
			else:
				label = "Item planned"
				what = "use an item"
	if label.is_empty():
		return
	# Parented to self (PROCESS_MODE_ALWAYS) so the label animates while paused.
	Globals.show_floating_text(label, global_position, self, Color.LIGHT_BLUE, 0, Globals.NOTICE_FONT_SIZE)
	GameLog.add_entry("%s will %s." % [Name, what])

func _on_action_started(action: ActionQueue.Action) -> void:
	pass

func _on_action_completed(action: ActionQueue.Action) -> void:
	pass

func _setup_tactical_path() -> void:
	tactical_path = TacticalPath.new()

	path_drawer = PathDrawer.new()
	path_drawer.name = "PathDrawer"
	path_drawer.tactical_path = tactical_path
	path_drawer.character = self
	add_child(path_drawer)

	path_input_handler = PathInputHandler.new()
	path_input_handler.name = "PathInputHandler"
	path_input_handler.tactical_path = tactical_path
	path_input_handler.path_drawer = path_drawer
	add_child(path_input_handler)

	PauseManager.game_unpaused.connect(_on_game_unpaused_convert_path)
	action_queue.action_completed.connect(_on_tactical_action_completed)

func _on_game_unpaused_convert_path() -> void:
	if tactical_path == null or tactical_path.is_empty():
		return
	# NO is_player_controlled gate here. Selection flips that flag on every click
	# (Game._sync_character_flags), so planning for A and then for B left A's drawn
	# path unconverted while A's re-enabled AI drove the body instead - the
	# "only the selected character follows its path" bug. A non-empty tactical_path
	# IS the authorization: only a player-driven character can ever acquire one
	# (PathInputHandler runs inside _handle_input, which IS is_player_controlled-
	# gated), and every NPC's path stays permanently empty so the is_empty()
	# early-out above still costs them nothing.

	# Out cold, fleeing or compelled: the plan is dropped, not run. Stunned,
	# Frozen or Apathetic: it converts as usual but waits, paused, until the
	# character can act (_update_plan_pause).
	var plan_blocker := _get_plan_blocking_condition()
	if plan_blocker != null and _plan_blocker_drops(plan_blocker):
		_plan_paused_by = ""
		_abandon_plan(plan_blocker)
		return

	# If the path was being executed (paused mid-execution), trim the consumed portion
	# so the character continues from their current position instead of restarting.
	if tactical_path.is_executing:
		var snap = tactical_path.find_nearest_point_on_path(global_position)
		if snap.distance < INF:
			tactical_path.truncate_before(snap)

	# Clear the stale actions a previous conversion of this path queued
	# (every step is tagged "from_path"). Orders given directly while paused
	# (attacks, weapon swaps, dashes, turns, item use) are kept, and run
	# before the re-queued path.
	if action_queue.current_action != null and action_queue.current_action.data.get("from_path", false):
		action_queue.cancel_current()
	var pending := action_queue.get_queue()
	for i in range(pending.size() - 1, -1, -1):
		if pending[i].data.get("from_path", false):
			action_queue.remove_action(i)
	_nav_waypoints.clear()
	_nav_index = 0
	var actions = tactical_path.to_action_queue_actions()
	for a in actions:
		# Tag each step as this path's, so the next conversion removes exactly
		# these and nothing given directly. TacticalPath.to_action_queue_actions
		# already tags every step (MOVE and FACE included); this is only a guard
		# should one ever come back untagged.
		var step_data: Dictionary = a.data if a.data.get("from_path", false) else a.data.duplicate()
		step_data["from_path"] = true
		action_queue.queue_action(a.type, step_data)
	tactical_path.is_executing = true
	path_drawer.queue_redraw()
	if plan_blocker != null:
		if _plan_paused_by == "":
			_pause_plan(plan_blocker)
		else:
			# Re-planned while still paused: judge the new route from here.
			_plan_route_blocked_before = _plan_route_blocked_segments()

func _on_tactical_action_completed(action: ActionQueue.Action) -> void:
	# Remove action nodes as they execute; path line trimming is handled
	# by PathDrawer based on character position each frame.
	if tactical_path == null or not tactical_path.is_executing:
		return

	# Clean up queued targeting indicator when its ability finishes executing
	if action.type == ActionQueue.ActionType.USE_ABILITY:
		var indicator = action.data.get("queued_indicator", null)
		if indicator and is_instance_valid(indicator) and targeting_system:
			targeting_system.remove_queued_indicator(indicator)

	if action.type != ActionQueue.ActionType.MOVE and action.data.get("from_path", false):
		# Remove this step's node. Direct orders that run during the plan
		# don't consume one; a node's action and FACE share it (erase is a no-op
		# the second time).
		var path_node = action.data.get("path_node")
		if path_node != null:
			tactical_path.action_nodes.erase(path_node)
		elif not tactical_path.action_nodes.is_empty():
			tactical_path.action_nodes.remove_at(0)
	# Defer the empty check so the action queue has time to dequeue the next action
	call_deferred("_check_tactical_path_finished")
	path_drawer.queue_redraw()

func _check_tactical_path_finished() -> void:
	if tactical_path == null or not tactical_path.is_executing:
		return
	if action_queue.current_action == null and action_queue.get_queue_size() == 0:
		# Path fully complete — clean up any leftover indicators
		if targeting_system:
			targeting_system.clear_all_queued_indicators()
		tactical_path.clear()
		path_drawer.queue_redraw()

func _clear_tactical_path_if_executing() -> void:
	# Called when the player takes manual action that should cancel the path display
	if tactical_path and tactical_path.is_executing:
		if targeting_system:
			targeting_system.clear_all_queued_indicators()
		tactical_path.clear()
		path_drawer.queue_redraw()

## Tear down every LIVE, un-confirmed planning gesture on this body. Called from
## Game._sync_character_flags the instant selection moves elsewhere, because
## _handle_input is is_player_controlled-gated: a deselected character never runs
## another frame of input and so can never finish or abandon the gesture itself.
##
## CONFIRMED orders are deliberately left alone - the drawn waypoints, the action
## nodes and their blue queued ghosts ARE the plan, and the whole point of
## switching characters is to keep planning for the rest of the party. Only the
## half-made gesture dies, which is why this goes through
## cancel_targeting()/end_targeting() and never clear_all_queued_indicators().
##
## Idempotent and safe on a character that was never planning anything.
func abort_planning_input() -> void:
	if path_input_handler != null:
		path_input_handler.abort_pending_input()
	# A cast armed straight from the hand (not bound to a path node) leaves no
	# path-handler state to unwind, so catch it here as well. Guarded on
	# is_targeting: a confirmed real-time cast parks is_targeting = false while
	# deliberately holding its preview up until the ability lands (see
	# _confirm_ability_target), and end_targeting() would blank that early.
	if targeting_system != null and targeting_system.is_targeting:
		targeting_system.cancel_targeting()
	# The reticle modes freeze the same way - their aim line is only redrawn from
	# _handle_input, so it would hang on screen with no way to dismiss it.
	if not pending_throw.is_empty():
		_cancel_pending_throw()
	if pending_dash:
		_cancel_pending_dash()
	if pending_bite:
		_cancel_pending_bite()


## True while player-drawn orders are still outstanding. This is the ONE
## predicate that revokes the AI's movement authority (see ai.gd
## _movement_locked) - and ONLY its movement authority: targeting, attacking,
## casting, alertness and every reaction keep running while it is true.
##
## Deliberately reads the ACTION QUEUE rather than tactical_path.is_executing:
## the queue is what actually drives the body, and ai.gd never touches it, so a
## non-empty queue can only ever mean "the player said so". is_executing is
## cleared a deferred frame later and from more places.
##
## Cleared by natural completion (_complete_current_action), ESC and unpaused
## middle-click (action_queue.cancel_all). Re-conversion at unpause replaces
## only the path's own ("from_path") steps; direct paused orders stay queued.
## Also cleared by _begin_ice_slide / _begin_fall (_drop_plan_on_lost_control
## cancels the whole plan, the running MOVE included), so a slipping or
## falling member's AI gets its movement back at once. A plan PAUSED by a
## stun (_update_plan_pause) still counts: it resumes when the stun ends.
func has_player_orders() -> bool:
	if action_queue == null:
		return false
	return action_queue.current_action != null or action_queue.get_queue_size() > 0

## The condition that stops this character following a drawn plan, or null:
## Unconscious (checked the way _handle_input checks it), any active condition
## with the "incapacitate" trait (Stunned, Frozen, Apathetic), or a condition
## that takes the legs or the will (Panicked, the Panic affliction, Frightened,
## and the Transfixed / Incited compulsions, the set _handle_input refuses
## orders for).
func _get_plan_blocking_condition() -> ConditionInstance:
	if condition_manager == null:
		return null
	if condition_manager.has_condition("unconscious"):
		return condition_manager.get_condition("unconscious")
	var incap := get_incapacitating_condition()
	if incap != null:
		return incap
	for cond_id in ["panicked", "panic", "frightened", "transfixed", "incited"]:
		if condition_manager.has_active_condition(cond_id):
			return condition_manager.get_condition(cond_id)
	return null

## Drop the drawn plan: its queued steps, the direct orders queued with it, its
## AoE ghosts and its drawn path (the same teardown as Esc while paused). With
## the queue empty has_player_orders() is false, so the AI gets the legs back,
## as when a plan finishes. `blocking` names the reason for a party member's
## one-time notice; clearing the path makes a repeat impossible.
func _abandon_plan(blocking: ConditionInstance) -> void:
	if action_queue != null:
		action_queue.cancel_all()
	_nav_waypoints.clear()
	_nav_index = 0
	is_moving = false
	if path_input_handler != null:
		path_input_handler.cancel_path()
	elif tactical_path != null:
		tactical_path.clear()
	if targeting_system != null:
		targeting_system.clear_all_queued_indicators()
	if path_drawer != null:
		path_drawer.queue_redraw()
	if blocking != null and is_party_member():
		var cond_name := "Incapacitated"
		if blocking.condition:
			cond_name = blocking.condition.display_name if blocking.condition.display_name != "" else blocking.condition.id.capitalize()
		notify("Can't follow plan", Color(1.0, 0.6, 0.4), "%s abandons their plan: %s." % [Name, cond_name])

## The plan's state while a condition stops this character acting: the
## condition's name while the plan is paused, "" otherwise. Paused, the action
## queue holds every step where it is (ActionQueue._process) and PathDrawer
## dims the route and marks it paused; the player can still edit or clear it.
var _plan_paused_by: String = ""
## The legs of the route ahead that were already blocked when the plan paused
## (_plan_route_blocked_segments): only a leg that was clear then and isn't
## now counts as newly blocked.
var _plan_route_blocked_before: Dictionary = {}

## True while this character's plan waits out Stunned, Frozen or Apathetic.
## A plan cleared during a planning pause stops counting at once (its flag
## clears on the next unpaused frame), so no pause badge is left on nothing.
func is_plan_paused() -> bool:
	return _plan_paused_by != "" and is_alive() \
		and (has_player_orders() or (tactical_path != null and not tactical_path.is_empty()))

## The condition holding a paused plan ("Stunned"), or "" (PathDrawer's badge).
func plan_pause_cause() -> String:
	return _plan_paused_by if is_plan_paused() else ""

## Whether `blocking` ends the plan instead of pausing it. Unconscious ends the
## fight for them; the conditions that take the legs or the will (Panicked,
## Frightened, the compulsions) exist to replace the plan (ai.gd
## _break_player_orders tears an unselected member's plan down the same way).
## The "incapacitate" conditions that only stop the body (Stunned, Frozen,
## Apathetic) pause it.
func _plan_blocker_drops(blocking: ConditionInstance) -> bool:
	if blocking == null or blocking.condition == null:
		return true
	return blocking.condition.id == "unconscious" or not blocking.condition.traits.has("incapacitate")

## Keeps the plan in step with whether this character can act. Runs every
## unpaused frame while there are orders or a paused plan, and the moment an
## incapacitating condition lands (_react_to_incapacitation): pauses the plan
## while the character can't act, resumes it when they can, and drops it, with
## the reason, when it can't go on.
func _update_plan_pause() -> void:
	if not has_player_orders():
		# Cleared while paused (Esc, a manual move, a fall, death): nothing
		# left to resume.
		if _plan_paused_by != "":
			_plan_paused_by = ""
			if path_drawer != null:
				path_drawer.queue_redraw()
		return
	var blocker := _get_plan_blocking_condition()
	if blocker != null:
		if _plan_blocker_drops(blocker):
			_plan_paused_by = ""
			_abandon_plan(blocker)
		elif _plan_paused_by == "" or _plan_paused_by == PLAN_TARGET_LOST:
			_pause_plan(blocker)
		return
	# The next step aims at an NPC the party has lost from sight (round 6:
	# out of sight for any reason, Invisible included): the plan waits for it,
	# as it waits out a stun.
	var hidden_target := _plan_next_target_hidden()
	if hidden_target != "":
		if _plan_paused_by != PLAN_TARGET_LOST:
			_pause_plan_target_lost(hidden_target)
		return
	if _plan_paused_by == PLAN_TARGET_LOST:
		_resume_plan_target_found()
	elif _plan_paused_by != "":
		_resume_plan()

## The pause cause (badge "Paused: Target lost") while the plan's next step
## aims at an NPC the party has lost from sight. The dev's round 5 answer
## ("Invisible NPCs should be invisible, unless the party is aware of their
## presence") stopped plans following an unseen invisible target by its true
## position; asked in round 5 whether a target that simply walks out of sight
## should pause the plan too, the dev answered "Yes". It waits, as round 3's
## stun pause does, and the player can still edit or clear it.
const PLAN_TARGET_LOST := "Target lost"
## The character that pause waits for, for the resume line.
var _plan_lost_target = null
## Seconds of game time a plan's target may be out of the party's sight before
## the step aimed at it pauses. A foe passing behind a pillar mustn't pause the
## plan and log a pause and a resume for a blink: within this the step goes
## ahead, aimed where the party last saw it (plan_last_seen), which is where a
## blinking target still nearly is. Game time, so a planning pause doesn't use
## it up.
const PLAN_TARGET_LOST_GRACE := 0.5

# Plans and targets the party can't see (round 6). A plan step aimed at a
# character follows it while the party perceives it (Game.is_seen_by_party).
# Once the party doesn't, the step never homes on where it really is (that
# would show the player where it went): it aims at the spot the party last
# saw it (plan_last_seen; a step under way switches there,
# _plan_track_lost_target), and the next step aimed at it pauses before it
# starts once it has been unseen for PLAN_TARGET_LOST_GRACE
# (_plan_next_target_hidden). Seen again, the plan follows it again.

## True while the party doesn't perceive `t`, a character a plan step of ours
## aims at: out of sight, range or the cone, in the dark or fog, Invisible
## with no cue. Party members are always perceived.
func plan_target_unseen(t) -> bool:
	if t == null or not is_instance_valid(t) or not (t is ProceduralCharacter):
		return false
	if game == null or not is_instance_valid(game) or not game.has_method("is_seen_by_party"):
		return false
	return not game.is_seen_by_party(t)

## Where a plan step aims at `t`: its live position while the party perceives
## it, else the spot the party last saw it at (Game.party_last_seen_position),
## or `fallback` (the step's own last aim) when the sight pass never saw it.
func plan_last_seen(t, fallback: Vector2) -> Vector2:
	if not plan_target_unseen(t):
		return t.global_position
	var seen_at: Vector2 = game.party_last_seen_position(t) if game.has_method("party_last_seen_position") else Vector2.INF
	return seen_at if seen_at.is_finite() else fallback

## True once a living `t` has been out of the party's sight for longer than
## PLAN_TARGET_LOST_GRACE: a step aimed at it pauses before it starts.
func _plan_target_lost(t) -> bool:
	if not plan_target_unseen(t) or not t.is_alive():
		return false
	var saw_at: float = game.party_last_saw_at(t) if game.has_method("party_last_saw_at") else -INF
	return TimeManager.absolute_time() - saw_at > PLAN_TARGET_LOST_GRACE

## The name of the NPC the plan's next step aims at (an attack on a designated
## character, a spell following one, or a spell on picked characters when
## every living one is lost) when the party has lost it from sight
## (_plan_target_lost); "" otherwise. Only the step about to start counts, so
## the walk toward a foe out of sight isn't held up before it gets there. A
## target dead or gone isn't lost: the resume check drops the plan for that
## (_plan_step_target_lost).
func _plan_next_target_hidden() -> String:
	if action_queue == null or action_queue.current_action != null or action_queue.get_queue_size() == 0:
		return ""
	if game == null or not is_instance_valid(game) or not game.has_method("is_seen_by_party"):
		return ""
	var step = action_queue.peek_next()
	if step.type == ActionQueue.ActionType.ATTACK_TARGET:
		return _hidden_plan_target_name(step.data.get("target"))
	if step.type != ActionQueue.ActionType.USE_ABILITY:
		return ""
	var anchored := _hidden_plan_target_name(step.data.get("target_anchor"))
	if anchored != "":
		return anchored
	var picked = step.data.get("targets")
	if not (picked is Array) or picked.is_empty():
		return ""
	var first := ""
	var first_t = null
	for t in picked:
		var hidden := _hidden_plan_target_name(t)
		if hidden == "":
			if is_instance_valid(t) and t.has_method("is_alive") and t.is_alive():
				return ""   # someone it can still land on
			continue
		if first == "":
			first = hidden
			first_t = t
	if first_t != null:
		_plan_lost_target = first_t   # the one the pause names
	return first

func _hidden_plan_target_name(t) -> String:
	if t == null or not is_instance_valid(t) or not _plan_target_lost(t):
		return ""
	_plan_lost_target = t
	return str(t.get("Name"))

## Hold the plan before a step aimed at a target the party has lost from
## sight: the body stops, the route dims with "Paused: Target lost", and a
## party member says why, once per pause: "Target lost: Bandit is out of
## sight. Aldric's plan is paused." ("is invisible" when Invisible is why:
## Game.invisible_hidden_from_party).
func _pause_plan_target_lost(target_name: String) -> void:
	_plan_paused_by = PLAN_TARGET_LOST
	_plan_route_blocked_before = _plan_route_blocked_segments()
	_nav_waypoints.clear()
	_nav_index = 0
	is_moving = false
	if path_drawer != null:
		path_drawer.queue_redraw()
	if is_party_member():
		var why := "is out of sight"
		if is_instance_valid(_plan_lost_target) and game != null and is_instance_valid(game) \
				and game.has_method("invisible_hidden_from_party") and game.invisible_hidden_from_party(_plan_lost_target):
			why = "is invisible"
		notify("Target lost", Color.LIGHT_BLUE, "Target lost: %s %s. %s's plan is paused." % [target_name, why, Name])

## The step's target can be seen again (or was replaced): the plan carries on,
## or is dropped with the reason when it can't (the target died meanwhile).
func _resume_plan_target_found() -> void:
	_plan_paused_by = ""
	if path_drawer != null:
		path_drawer.queue_redraw()
	var lost = _plan_lost_target
	_plan_lost_target = null
	var problem := _plan_resume_problem()
	if problem != "":
		_abandon_plan(null)
		if is_party_member():
			notify("Plan dropped", Color(1.0, 0.6, 0.4), "%s's plan is dropped: %s." % [Name, problem])
		return
	if action_queue != null:
		action_queue.resume_current()
	if not is_party_member():
		return
	if is_instance_valid(lost) and game != null and is_instance_valid(game) and game.has_method("is_seen_by_party") and game.is_seen_by_party(lost):
		notify("Plan resumes", Color.LIGHT_BLUE, "%s can see %s again: plan resumes." % [Name, str(lost.get("Name"))])
	else:
		notify("Plan resumes", Color.LIGHT_BLUE, "%s's plan resumes." % Name)

## A plan step under way stops homing on a target the party no longer
## perceives (plan_target_unseen): it aims at the spot the party last saw it
## and finishes there, and follows the target again if it is seen before the
## step lands. Quiet: the next step aimed at it pauses, with the reason, if it
## stays unseen.
##   - An attack on a designated character: the swing's aim (the rig arm, a
##     ranged shot's last correction) leaves the body for that spot.
##   - A spell following a designated character (its anchor), in its windup or
##     between the steps of a sequence (a leap at it): it goes off at that
##     spot, and a single-target spell bound to that character alone lands
##     there instead (_plan_cast_bound_to_only), as one aimed at bare ground.
## Runs every unpaused frame there are orders, after _update_plan_pause, and
## before the action queue and the AbilityManager (our children, processed
## after us) act on this frame.
func _plan_track_lost_target() -> void:
	if action_queue == null or action_queue.current_action == null:
		return
	var step = action_queue.current_action
	if step.type == ActionQueue.ActionType.ATTACK_TARGET:
		var t = step.data.get("target")
		if t == null or not is_instance_valid(t) or attack_animator == null or not attack_animator.is_attacking:
			return
		if plan_target_unseen(t):
			if is_instance_valid(attack_aim_node) and attack_aim_node == t:
				var fallback: Vector2 = attack_aim_point if attack_aim_point is Vector2 else global_position
				set_attack_aim(plan_last_seen(t, fallback), null)
				step.data["aim_lost"] = true
		elif step.data.get("aim_lost", false):
			set_attack_aim(t.global_position, t)
			step.data.erase("aim_lost")
		return
	if step.type != ActionQueue.ActionType.USE_ABILITY or ability_manager == null:
		return
	var anchor = step.data.get("target_anchor")
	var cast: Dictionary = ability_manager.current_cast
	if anchor == null or not is_instance_valid(anchor) or cast.is_empty():
		return
	if plan_target_unseen(anchor):
		if is_instance_valid(cast.get("anchor")) and cast.get("anchor") == anchor:
			cast["target_position"] = plan_last_seen(anchor, cast.get("target_position", global_position))
			cast["anchor"] = null
			if _plan_cast_bound_to_only(cast.get("ability"), cast.get("explicit_targets", []), anchor):
				cast["explicit_targets"] = []
			step.data["anchor_lost"] = true
	elif step.data.get("anchor_lost", false):
		cast["anchor"] = anchor
		cast["explicit_targets"] = step.data.get("targets", [])
		step.data.erase("anchor_lost")

## The target data a planned cast starts with (action_queue USE_ABILITY): an
## anchor the party has stopped perceiving (only ever within
## PLAN_TARGET_LOST_GRACE: longer, and the plan paused before this step) is
## swapped for the spot it was last seen at, as _plan_track_lost_target does
## for a cast already under way. "anchor_lost" says it was.
func plan_cast_target_data(ability, position: Vector2, targets: Array, anchor) -> Dictionary:
	var data := {"position": position, "targets": targets, "anchor": anchor}
	if anchor == null or not is_instance_valid(anchor) or not plan_target_unseen(anchor):
		return data
	data["position"] = plan_last_seen(anchor, position)
	data["anchor"] = null
	data["anchor_lost"] = true
	if _plan_cast_bound_to_only(ability, targets, anchor):
		data["targets"] = []
	return data

## True when a planned cast's effects are bound to `anchor` alone by a
## single-target designation (AbilityTargeting: "targets" = [designated]),
## not by a pick of characters (shape "characters": the picks stay bound).
func _plan_cast_bound_to_only(ability, explicit, anchor) -> bool:
	if not (explicit is Array) or explicit.size() != 1 or not is_instance_valid(explicit[0]) or explicit[0] != anchor:
		return false
	var shape := "none"
	if ability is Ability:
		shape = String(ability.targeting.get("shape", "none"))
	elif ability is Dictionary:
		var targeting = ability.get("targeting", {})
		if targeting is Dictionary:
			shape = String(targeting.get("shape", "none"))
	return shape != "characters"

## Hold the plan where it is: the body stops (the running MOVE picks up from
## wherever it stands when the plan resumes). Party members say so.
func _pause_plan(blocking: ConditionInstance) -> void:
	var cond_name := "Incapacitated"
	if blocking != null and blocking.condition:
		cond_name = blocking.condition.display_name if blocking.condition.display_name != "" else blocking.condition.id.capitalize()
	_plan_paused_by = cond_name
	_plan_route_blocked_before = _plan_route_blocked_segments()
	_nav_waypoints.clear()
	_nav_index = 0
	is_moving = false
	if path_drawer != null:
		path_drawer.queue_redraw()
	if is_party_member():
		notify("Plan paused", Color.LIGHT_BLUE, "%s is %s: plan paused." % [Name, cond_name])

## The character can act again: the plan carries on from where it stopped, or
## is dropped with the reason when it can't (_plan_resume_problem).
func _resume_plan() -> void:
	_plan_paused_by = ""
	if path_drawer != null:
		path_drawer.queue_redraw()
	var problem := _plan_resume_problem()
	if problem != "":
		_abandon_plan(null)
		if is_party_member():
			notify("Plan dropped", Color(1.0, 0.6, 0.4), "%s recovers, but %s: plan dropped." % [Name, problem])
		return
	if action_queue != null:
		action_queue.resume_current()
	if is_party_member():
		notify("Plan resumes", Color.LIGHT_BLUE, "%s recovers: plan resumes." % Name)

## Why a paused plan can't go on, or "" when it can: a planned attack's target,
## or every character a planned spell picked, is dead or gone; or the route
## ahead, walkable when the plan paused, is blocked now.
func _plan_resume_problem() -> String:
	if action_queue == null:
		return ""
	var steps: Array = []
	if action_queue.current_action != null:
		steps.append(action_queue.current_action)
	steps.append_array(action_queue.get_queue())
	for step in steps:
		var lost := _plan_step_target_lost(step)
		if lost != "":
			return lost
	for leg in _plan_route_blocked_segments():
		if not _plan_route_blocked_before.has(leg):
			return "the way is blocked"
	return ""

## "Bandit is dead" / "the target is gone" when every character `step` aims at
## (an attack's target, a spell's picked targets) is dead or has left; else "".
## A spell aimed at a spot, or following a designated character, still has
## somewhere to land (AbilityManager falls back to the planned point).
func _plan_step_target_lost(step) -> String:
	var aimed: Array = []
	if step.type == ActionQueue.ActionType.ATTACK_TARGET:
		aimed = [step.data.get("target")]
	elif step.type == ActionQueue.ActionType.USE_ABILITY:
		aimed = step.data.get("targets", [])
	if aimed.is_empty():
		return ""
	var reason := ""
	for t in aimed:
		var gone: bool = not is_instance_valid(t) or not t.is_inside_tree()
		var dead: bool = not gone and t.has_method("is_alive") and not t.is_alive()
		if not gone and not dead:
			return ""
		if reason == "":
			reason = "%s is dead" % str(t.get("Name")) if dead else "the target is gone"
	return reason

## The legs of the route the plan still has to walk that aren't walkable for
## this body (a locked door or a wall across them), keyed by their end points:
## the same test the path pen applies while drawing (PathInputHandler.
## _segment_standable), along the running MOVE from the leg it is on and every
## later MOVE. Compared leg by leg against the same test when the plan paused
## (_plan_route_blocked_before), so clutter one leg already brushed past never
## reads as a new block, nor hides one on another leg. Roof routes count as
## clear: the pen doesn't draw them.
func _plan_route_blocked_segments() -> Dictionary:
	var blocked := {}
	if path_input_handler == null or action_queue == null or on_roof:
		return blocked
	var steps: Array = []
	if action_queue.current_action != null:
		steps.append(action_queue.current_action)
	steps.append_array(action_queue.get_queue())
	var points: Array = []
	for step in steps:
		if step.type != ActionQueue.ActionType.MOVE:
			continue
		var wps: Array = step.data.get("waypoints", [])
		var from_i := 0
		if step == action_queue.current_action:
			from_i = maxi(0, int(step.data.get("waypoint_index", 0)) - 1)
		for i in range(from_i, wps.size()):
			points.append(wps[i])
	for p in points:
		if GridManager.has_roof(GridManager.world_to_map(p)):
			return blocked
	for i in range(points.size() - 1):
		var a: Vector2 = points[i]
		var b: Vector2 = points[i + 1]
		if not path_input_handler._segment_standable(a, b):
			blocked[Vector4(a.x, a.y, b.x, b.y)] = true
	return blocked

# --- Throw targeting helpers ---

func start_throw_targeting(item_index: int, item_data: Dictionary, source_node = null) -> void:
	# source_node is an optional WeaponShape (or similar) to remove from
	# inventory at commit time. When provided, item_index should be -1 and
	# item_data should already contain the full payload to throw.
	pending_throw = {
		"item_index": item_index,
		"item_data": item_data,
		"source_node": source_node,
	}
	_ensure_aim_line()
	_aim_line.default_color = Color(1, 1, 1, 0.5)
	_aim_line.show_aim(global_position, global_position, CollisionLayers.STRUCTURES, THROW_RANGE)

func _update_throw_reticle(mouse_pos: Vector2) -> void:
	if _aim_line:
		_aim_line.update_aim(global_position, mouse_pos, CollisionLayers.STRUCTURES, THROW_RANGE)

func _execute_pending_throw(mouse_pos: Vector2) -> void:
	var item_index = pending_throw.get("item_index", -1)
	var item_data = pending_throw.get("item_data", {})
	var source_node = pending_throw.get("source_node", null)
	pending_throw = {}
	_hide_throw_reticle()

	# Three source modes:
	#   1) item_index >= 0  → remove a dict item from inventory.items by index.
	#   2) source_node set  → remove a WeaponShape node from main/off/stowed.
	#   3) neither          → use item_data directly (caller pre-removed).
	var item: Dictionary
	if item_index >= 0:
		item = inventory.remove_item(item_index)
	elif source_node != null and is_instance_valid(source_node):
		if source_node == inventory.main_hand_item:
			inventory.unequip_hand("Main")
		elif source_node == inventory.off_hand_item:
			inventory.unequip_hand("Off")
		else:
			inventory.stowed_items.erase(source_node)
			# unequip_hand signals for the hands; a stowed weapon needs it too,
			# or its party-panel slot outlives the freed node.
			inventory.emit_signal("weapon_unequipped", source_node)
		source_node.queue_free()
		item = item_data
	else:
		item = item_data
	if item.is_empty():
		return

	var direction = (mouse_pos - global_position).normalized()
	var speed = 600.0

	var projectile = {
		"type": "thrown_item",
		"item_data": item,
		"position": global_position,
		"velocity": direction * speed,
		"shooter": self,
		"max_range": THROW_RANGE,
		"distance_traveled": 0.0,
		"damage": item.get("damage", {"bludgeoning": 1}),
		"size": Vector2(8, 8),
	}

	if game and game.has_method("_add_thrown_projectile"):
		game._add_thrown_projectile(projectile)

func _cancel_pending_throw() -> void:
	pending_throw = {}
	_hide_aim_line()

func _hide_throw_reticle() -> void:
	_hide_aim_line()

# --- Dash targeting helpers (mirror the throw flow) ---

func start_dash_targeting() -> void:
	"""Enter dash-targeting mode. Aim line follows the cursor (truncated at the
	first wall, clamped to get_dash_range()) until the player commits with
	left-click or cancels with right-click / escape / shift."""
	if _dash_motion_active:
		return
	if dash_cooldown_timer > 0.0:
		if is_party_member():
			notify("Dash recovering", Color(1.0, 0.6, 0.4), "%s can't dash yet: still recovering from the last dash." % Name)
		return
	pending_dash = true
	_ensure_aim_line()
	# Yellow-tinted to distinguish from throw aim.
	_aim_line.default_color = Color(1.0, 0.85, 0.3, 0.6)
	_aim_line.show_aim(global_position, global_position, CollisionLayers.STRUCTURES, get_dash_range())

func _update_dash_reticle(mouse_pos: Vector2) -> void:
	if _aim_line:
		_aim_line.update_aim(global_position, mouse_pos, CollisionLayers.STRUCTURES, get_dash_range())

func _execute_pending_dash(mouse_pos: Vector2) -> void:
	pending_dash = false
	_hide_aim_line()
	dash(mouse_pos)

func _cancel_pending_dash() -> void:
	pending_dash = false
	_hide_aim_line()

# --- Bite (mutation-granted natural attack, bound to Z) ---

func has_bite_attack() -> bool:
	return condition_manager and condition_manager.has_condition("the_jaws_that_bite")

func start_bite_targeting() -> void:
	if not has_bite_attack():
		return
	pending_bite = true
	_ensure_aim_line()
	# Reddish tint to distinguish from yellow dash and other reticles.
	_aim_line.default_color = Color(0.95, 0.2, 0.2, 0.6)
	# The bite lands where the ribbon ends, terrain stop included (throw and dash
	# leave it off: their actions don't stop at terrain).
	_aim_line.show_aim(global_position, global_position, CollisionLayers.STRUCTURES, _get_bite_range(), true)

func _update_bite_reticle(mouse_pos: Vector2) -> void:
	if _aim_line:
		_aim_line.update_aim(global_position, mouse_pos, CollisionLayers.STRUCTURES, _get_bite_range(), true)

func _execute_pending_bite(mouse_pos: Vector2) -> void:
	pending_bite = false
	_hide_aim_line()
	var data: Dictionary = AbilityDatabase.get_ability_data("natural_bite")
	if data.is_empty():
		return
	var ability := Ability.from_dict(data)
	# Land the bite where the preview line ends (clamped to its range and
	# stopped by walls and terrain), not wherever the cursor happens to be.
	var hit_pos := AimLine.compute_endpoint(get_world_2d(), global_position, mouse_pos, CollisionLayers.STRUCTURES,
		_get_bite_range(), true)
	use_ability(ability, {"position": hit_pos})

func _cancel_pending_bite() -> void:
	pending_bite = false
	_hide_aim_line()

func _get_bite_range() -> float:
	var data: Dictionary = AbilityDatabase.get_ability_data("natural_bite")
	if data.is_empty():
		return 60.0
	return float(data.get("targeting", {}).get("range", 60.0))

# --- Shared AimLine plumbing ---

func _ensure_aim_line() -> void:
	if _aim_line == null:
		_aim_line = AimLine.new()
		add_child(_aim_line)

func _hide_aim_line() -> void:
	if _aim_line:
		_aim_line.hide_aim()

func _setup_inventory() -> void:
	inventory = Inventory.new()
	inventory.name = "Inventory"
	add_child(inventory)
	
	# Connect to weapon change signals
	inventory.active_weapon_changed.connect(_on_active_weapon_changed)
	
	# Create weapon holder (attaches to right hand position)
	main_hand_holder = Node2D.new()
	off_hand_holder = Node2D.new()
	main_hand_holder.name = "WeaponHolder"
	off_hand_holder.name = "OffHandHolder"
	#look here for updating to dual hand system.
	add_child(main_hand_holder)
	add_child(off_hand_holder)
	_update_holder_scale()

func _update_holder_scale() -> void:
	# Scale weapon holders so weapons match character size (race body_size_mod)
	var s = Vector2(body_size_mod, body_size_mod)
	if main_hand_holder:
		main_hand_holder.scale = s
	if off_hand_holder:
		off_hand_holder.scale = s

func _setup_equipment_slots() -> void:
	# Create holder nodes for each equipment slot
	back_slot = Node2D.new()
	back_slot.name = "BackSlot"
	back_slot.z_index = -3  # Behind everything
	add_child(back_slot)
	
	# Legs slot (pants) - behind body but above back
	legs_slot = Node2D.new()
	legs_slot.name = "LegsSlot"
	legs_slot.z_index = -3  # Same level as legs
	add_child(legs_slot)
	
	# Feet slot (boots) - at leg level
	feet_slot = Node2D.new()
	feet_slot.name = "FeetSlot"
	feet_slot.z_index = -3
	add_child(feet_slot)
	
	# Torso slot (breastplate, armor) - covers body, above arms
	torso_slot = Node2D.new()
	torso_slot.name = "TorsoSlot"
	torso_slot.z_index = 0  # At body level, above arms
	add_child(torso_slot)
	
	head_slot = Node2D.new()
	head_slot.name = "HeadSlot"
	head_slot.z_index = 2  # Above head
	add_child(head_slot)

func _setup_attack_system() -> void:
	# AttackAnimator is now a scene child node (see ProceduralCharacter.tscn)
	# Just connect signals here
	attack_animator.attack_hit_frame.connect(_on_attack_hit)
	attack_animator.attack_finished.connect(_on_attack_finished)

func _setup_collision() -> void:
	if not collision_enabled:
		return

	# Body-level collision: structures block movement (move_and_slide), and
	# other physics queries (projectiles, raycasts) can hit this body.
	# Char-on-char remains the soft Area2D separation below — Phase B will
	# revisit this if hard char-on-char collision is desired.
	collision_layer = CollisionLayers.CHARACTERS
	collision_mask = CollisionLayers.STRUCTURES

	# BODY shape: a CIRCLE (bipeds) / CAPSULE (quadrupeds). The old rotating
	# rectangle collider corner-caught on door jambs and wall-segment
	# junctions (a 48px-wide human rect had ~0 clearance through 48px doors),
	# and the per-frame `rotation +=` facing writes are un-swept, so turning
	# while pressed against a wall embedded a rear corner for physics to pop
	# out. Round shapes cannot corner-catch. Melee/projectile hits resolve
	# against this body; get_limb_at_position rescales rim contacts onto the
	# old rect silhouette so limb thresholds keep their tuned meaning.
	body_collision_shape = CollisionShape2D.new()
	body_collision_shape.name = "BodyShape"
	body_collision_shape.shape = _make_body_shape()
	add_child(body_collision_shape)

	# Area2D for soft character-on-character separation keeps the full body
	# RECTANGLE (its own resource now — the body circle must not resize it).
	var polygon = ConvexPolygonShape2D.new()
	polygon.points = _get_body_collision_points()

	collision_area = Area2D.new()
	collision_area.name = "CollisionArea"
	collision_area.collision_layer = CollisionLayers.CHARACTERS
	collision_area.collision_mask = CollisionLayers.CHARACTERS
	add_child(collision_area)

	collision_shape = CollisionShape2D.new()
	collision_shape.name = "CollisionShape"
	collision_shape.shape = polygon
	collision_area.add_child(collision_shape)

func _update_collision_shape() -> void:
	# Call this if body dimensions change at runtime (race dims can also flip
	# body_type, which swaps circle <-> capsule — rebuild, don't mutate)
	if collision_shape and collision_shape.shape is ConvexPolygonShape2D:
		collision_shape.shape.points = _get_body_collision_points()
	if body_collision_shape:
		body_collision_shape.shape = _make_body_shape()


# Bipeds: a CIRCLE — cannot corner-catch, indifferent to facing writes.
# Quadrupeds: a body-length CAPSULE (round ends, still nothing to catch) so
# the long body keeps a real hit/click silhouette — a narrow-axis circle left
# up to ~45% of a horse untargetable.
func _make_body_shape() -> Shape2D:
	var r := _body_circle_radius()
	if body_type == BodyType.QUADRUPED:
		var cap := CapsuleShape2D.new()
		cap.radius = r
		cap.height = maxf(body_length, r * 2.0)
		return cap
	var circle := CircleShape2D.new()
	circle.radius = r
	return circle


# Physical footprint radius. 0.45 * width keeps a human (body_width 48) at
# r = 21.6 — a 43.2px diameter threads the 48px doors the exporter emits —
# while the visual shoulders overhang the physics circle slightly, which
# reads fine top-down. Quadrupeds use their narrow axis (capsule radius).
func _body_circle_radius() -> float:
	var w: float = maxf(body_width, 20.0)
	if body_type == BodyType.QUADRUPED:
		w = minf(w, maxf(body_length, 20.0))
	return w * 0.45

func _get_body_collision_points() -> PackedVector2Array:
	var half_width = body_width / 2

	if body_type == BodyType.QUADRUPED:
		# Elongated body collision for quadrupeds
		var front = -body_length * 0.5
		var rear = body_length * 0.5
		return PackedVector2Array([
			Vector2(-half_width, front),
			Vector2(half_width, front),
			Vector2(half_width, rear),
			Vector2(-half_width, rear)
		])
	else:
		var top = -head_length * 0.35
		var bottom = shoulder_y_offset + leg_length
		return PackedVector2Array([
			Vector2(-half_width, top),
			Vector2(half_width, top),
			Vector2(half_width, bottom),
			Vector2(-half_width, bottom)
		])



var _condition_display: HBoxContainer = null
const COND_DISPLAY_ICON_SIZE := Vector2(16, 16)
const COND_DISPLAY_OFFSET_Y := -30.0

func _setup_condition_display() -> void:
	_condition_display = HBoxContainer.new()
	_condition_display.name = "ConditionDisplay"
	_condition_display.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_condition_display.z_index = 100
	_condition_display.add_theme_constant_override("separation", 2)
	add_child(_condition_display)


# Three stages of escalation over an AI-driven NPC: a small pale "?" when it
# is SUSPICIOUS (heard something, still wary after a search), a yellow "?"
# while SEARCHING, and a red flashing "!" when it turns HOSTILE (the outcry
# fuse's amber "!" shares the Label). Kept upright and above the head
# whatever the facing. Inherits parent modulate so it fades with the
# hearing-pulse visibility.
var _alertness_indicator: Label = null
var _alertness_flash_tween: Tween = null
const ALERT_FONT_SIZE := 28
const SUSPICIOUS_FONT_SIZE := 20
const SUSPICIOUS_COLOR := Color(0.92, 0.92, 0.92)
const SEARCHING_COLOR := Color(1.0, 0.9, 0.2)
const HOSTILE_COLOR := Color(1.0, 0.15, 0.15)
# Screen-space centre of the glyph relative to the character (above the head,
# over the condition icons).
const ALERT_INDICATOR_CENTER := Vector2(0, COND_DISPLAY_OFFSET_Y - 14)

# Stop-hand over the head while hold_position is set (WAIT order). Same badge
# as the party panel's — one glance says "this one was told to stand here".
const WAIT_HAND_TEXTURE := preload("res://UI/wait_hand.png")
var _wait_indicator: Sprite2D = null

func _setup_wait_indicator() -> void:
	_wait_indicator = Sprite2D.new()
	_wait_indicator.name = "WaitIndicator"
	_wait_indicator.texture = WAIT_HAND_TEXTURE
	_wait_indicator.scale = Vector2(0.34, 0.34)   # 64px art -> ~22px badge
	# The character ROOT rotates to face (see _update_movement), so a plain
	# child would orbit the body and flip at the south-facing rest pose.
	# top_level opts out of the parent transform; _sync_wait_indicator pins
	# the badge above the head in world space instead.
	_wait_indicator.top_level = true
	_wait_indicator.z_index = 110
	add_child(_wait_indicator)
	character_died.connect(_sync_wait_indicator)
	_sync_wait_indicator()                        # flag may pre-date _ready


# Visibility + placement in one spot: called from the hold_position setter
# (instant feedback, even while paused), on death, and after each movement
# tick so the badge follows a player-steered held character.
func _sync_wait_indicator() -> void:
	if _wait_indicator == null or not is_instance_valid(_wait_indicator):
		return
	_wait_indicator.visible = hold_position and is_alive()
	if _wait_indicator.visible:
		_wait_indicator.global_rotation = 0.0
		_wait_indicator.global_position = global_position + Vector2(0, COND_DISPLAY_OFFSET_Y - 14)

func _setup_alertness_indicator() -> void:
	var ai_node := get_node_or_null("AI")
	if not ai_node or not ai_node.has_signal("alertness_changed"):
		return
	_alertness_indicator = Label.new()
	_alertness_indicator.name = "AlertnessIndicator"
	_alertness_indicator.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_alertness_indicator.z_index = 110
	_alertness_indicator.add_theme_font_size_override("font_size", ALERT_FONT_SIZE)
	_alertness_indicator.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_alertness_indicator.add_theme_color_override("font_outline_color", Color.BLACK)
	_alertness_indicator.add_theme_constant_override("outline_size", 4)
	_alertness_indicator.position = Vector2(-8, COND_DISPLAY_OFFSET_Y - 28)
	_alertness_indicator.visible = false
	add_child(_alertness_indicator)
	ai_node.alertness_changed.connect(_on_alertness_changed)
	if ai_node.has_signal("target_acquired"):
		ai_node.target_acquired.connect(_on_ai_target_acquired)
	# The outcry fuse gets the same Label: an accelerating amber ! that
	# communicates time-remaining with no new art (law/crime Phase 5-6).
	if ai_node.has_signal("outcry_state_changed"):
		ai_node.outcry_state_changed.connect(_on_outcry_state_changed)
	# Hide the indicator on death so ? / ! don't linger over corpses/graves.
	character_died.connect(_on_alertness_character_died)


func _on_alertness_character_died() -> void:
	if _alertness_flash_tween and _alertness_flash_tween.is_valid():
		_alertness_flash_tween.kill()
		_alertness_flash_tween = null
	if _alertness_indicator and is_instance_valid(_alertness_indicator):
		_alertness_indicator.visible = false


# A new target (a switch, or a re-find after a search) replays the HOSTILE '!'
# flash: the meter is already HOSTILE then, so alertness_changed stays quiet.
# NPCs only (unselected party members are AI-driven too); _on_alertness_changed
# keeps non-AI characters blank and yields to a burning outcry fuse.
func _on_ai_target_acquired(_target) -> void:
	if not is_alive() or is_party_member():
		return
	var hostile: int = $AI.Alertness.HOSTILE
	_on_alertness_changed(hostile, hostile)


# Accelerating amber ! while an outcry fuse burns. It reads as a fuse
# because it IS one: flash period lerps 0.30 s -> 0.08 s across the delay.
# Takes priority over the alertness glyphs; re-issued at most ~5 Hz.
var _outcry_flash_period: float = -1.0
var _outcry_flash_restart_ms: int = 0

func _on_outcry_state_changed(active: bool, frac: float) -> void:
	# Party members never show the AI glyphs (see _on_alertness_changed).
	if not _alertness_indicator or not AI_enabled or is_party_member():
		return
	if not active:
		_outcry_flash_period = -1.0
		if _alertness_flash_tween and _alertness_flash_tween.is_valid():
			_alertness_flash_tween.kill()
			_alertness_flash_tween = null
		_alertness_indicator.visible = false
		_alertness_indicator.modulate.a = 1.0
		# Restore whatever the alertness glyph should be showing now.
		var ai_node := get_node_or_null("AI")
		if ai_node != null:
			_on_alertness_changed(int(ai_node.current_alertness), int(ai_node.current_alertness))
		return
	var period: float = lerpf(0.30, 0.08, clampf(frac, 0.0, 1.0))
	var now_ms: int = Time.get_ticks_msec()
	if _outcry_flash_period > 0.0 and absf(period - _outcry_flash_period) < 0.02 \
			and now_ms - _outcry_flash_restart_ms < 200:
		return
	_outcry_flash_period = period
	_outcry_flash_restart_ms = now_ms
	if _alertness_flash_tween and _alertness_flash_tween.is_valid():
		_alertness_flash_tween.kill()
	_alertness_indicator.text = "!"
	# Full size even straight after a (smaller) Suspicious "?".
	_alertness_indicator.add_theme_font_size_override("font_size", ALERT_FONT_SIZE)
	# Amber: distinct from red-HOSTILE and yellow-SEARCHING.
	_alertness_indicator.add_theme_color_override("font_color", Color(1.0, 0.72, 0.2))
	_alertness_indicator.visible = true
	_alertness_flash_tween = create_tween().set_loops()
	_alertness_flash_tween.tween_property(_alertness_indicator, "modulate:a", 0.25, period)
	_alertness_flash_tween.tween_property(_alertness_indicator, "modulate:a", 1.0, period)
	_keep_alertness_indicator_upright()

func _on_alertness_changed(old_alertness: int, new_alertness: int) -> void:
	if not _alertness_indicator:
		return
	# Party members don't use the AI alertness UI — only AI-driven NPCs get
	# ? / !. Unselected party members run with AI_enabled (and Game.alert_party
	# raises idle ones to SEARCHING), so check party membership too, or a
	# companion who is hit or called to alert shows a '?'. This is a
	# belt-and-suspenders pair with the party_chars skip in
	# Game._on_character_damaged so incidental alertness bumps still don't
	# surface as icons on PCs.
	if not AI_enabled or is_party_member():
		if _alertness_flash_tween and _alertness_flash_tween.is_valid():
			_alertness_flash_tween.kill()
			_alertness_flash_tween = null
		_alertness_indicator.visible = false
		_alertness_indicator.modulate.a = 1.0
		return
	# An outcry fuse owns the indicator while it burns.
	if _outcry_flash_period > 0.0:
		return
	# Cancel any flash currently running — entering a new state resets it.
	if _alertness_flash_tween and _alertness_flash_tween.is_valid():
		_alertness_flash_tween.kill()
		_alertness_flash_tween = null

	# A bark only on the way INTO "!" or "?". A new target while already
	# HOSTILE and the outcry fuse handing the glyph back both replay (n, n),
	# and stay quiet.
	if old_alertness != new_alertness and new_alertness in [4, 3] and is_alive() \
			and _alert_concerns_party():
		var alert_key: String = "alert_spotted" if new_alertness == 4 else "alert_search"
		# Per NPC, and once per group: a gunshot or an AoE tips a whole camp
		# over in one call, and that is one bark, not one each.
		var own_id: String = "%s_%d" % [alert_key, get_instance_id()]
		if not SfxManager.is_throttled(own_id) \
				and SfxManager.throttle_ok("alert_any_" + alert_key, ALERT_GROUP_SFX_COOLDOWN):
			SfxManager.play_throttled(own_id, ALERT_SFX_COOLDOWN,
				alert_key, global_position, Vector2(0.95, 1.05), -4.0)

	# AI.Alertness enum order: AT_EASE=0, UNAWARE=1, SUSPICIOUS=2, SEARCHING=3, HOSTILE=4.
	match new_alertness:
		4:  # HOSTILE — red ! that flashes briefly
			_alertness_indicator.text = "!"
			_alertness_indicator.add_theme_font_size_override("font_size", ALERT_FONT_SIZE)
			_alertness_indicator.add_theme_color_override("font_color", HOSTILE_COLOR)
			_alertness_indicator.visible = true
			_alertness_flash_tween = create_tween().set_loops(6)
			_alertness_flash_tween.tween_property(_alertness_indicator, "modulate:a", 0.25, 0.12)
			_alertness_flash_tween.tween_property(_alertness_indicator, "modulate:a", 1.0, 0.12)
			# After the flash, drop the indicator (HOSTILE state is implied by
			# the enemy actively chasing — no need for a persistent icon).
			_alertness_flash_tween.finished.connect(func():
				if is_instance_valid(_alertness_indicator):
					_alertness_indicator.visible = false
					_alertness_indicator.modulate.a = 1.0
			)
		3:  # SEARCHING — steady yellow ?
			_alertness_indicator.text = "?"
			_alertness_indicator.add_theme_font_size_override("font_size", ALERT_FONT_SIZE)
			_alertness_indicator.add_theme_color_override("font_color", SEARCHING_COLOR)
			_alertness_indicator.modulate.a = 1.0
			_alertness_indicator.visible = true
		2:  # SUSPICIOUS — smaller, paler ?: heard something, not coming yet
			_alertness_indicator.text = "?"
			_alertness_indicator.add_theme_font_size_override("font_size", SUSPICIOUS_FONT_SIZE)
			_alertness_indicator.add_theme_color_override("font_color", SUSPICIOUS_COLOR)
			_alertness_indicator.modulate.a = 0.8
			_alertness_indicator.visible = true
		_:  # AT_EASE / UNAWARE — hide
			_alertness_indicator.visible = false
			_alertness_indicator.modulate.a = 1.0
	_keep_alertness_indicator_upright()

## Seconds between one NPC's "!" (or "?") barks.
const ALERT_SFX_COOLDOWN := 3.0
## Seconds between any two barks of the same kind, whoever makes them.
const ALERT_GROUP_SFX_COOLDOWN := 0.4

## Whether this NPC's "!" / "?" is about the party: its faction is hostile to
## the party's, its AI is after a party member anyway (a guard on a manhunt,
## say), or the sound that just raised it was a party member's (a neutral
## guard hearing a sneaker: the "?" is the stealth warning).
func _alert_concerns_party() -> bool:
	if is_hostile_to_party():
		return true
	var ai_node: Node = get_node_or_null("AI")
	if ai_node == null:
		return false
	for field in ["current_target", "manhunt_target"]:
		var who: Variant = ai_node.get(field)
		if is_instance_valid(who) and who is ProceduralCharacter and who.is_party_member():
			return true
	# Only a sound heard this frame: an older one didn't cause this change.
	var heard_frame: Variant = ai_node.get("last_heard_frame")
	if heard_frame is int and heard_frame == Engine.get_process_frames():
		var heard: Variant = ai_node.get("last_heard_source")
		if is_instance_valid(heard) and heard is ProceduralCharacter and heard.is_party_member():
			return true
	return false

## Counter-rotates the alertness glyph so a '?' never reads upside down, and
## keeps it screen-above the head whatever way the character faces. Runs
## every frame (paused too) from _process, and after each stage change.
func _keep_alertness_indicator_upright() -> void:
	if _alertness_indicator == null or not _alertness_indicator.visible:
		return
	_alertness_indicator.pivot_offset = _alertness_indicator.size * 0.5
	_alertness_indicator.rotation = -rotation
	_alertness_indicator.position = ALERT_INDICATOR_CENTER.rotated(-rotation) - _alertness_indicator.pivot_offset

func _refresh_condition_display() -> void:
	if not _condition_display:
		return
	for child in _condition_display.get_children():
		child.queue_free()
	var icon_count := 0
	for cond_id in condition_manager.conditions:
		var instance = condition_manager.conditions[cond_id]
		var cond_res = instance.condition
		# Skip conditions shown by a VFX that actually spawned. One whose VFX
		# scene failed to load falls back to its icon so it stays visible.
		if _active_condition_vfx.has(cond_id) and is_instance_valid(_active_condition_vfx[cond_id]):
			continue
		var icon_tex = cond_res.icon if cond_res else null
		var tex_rect = TextureRect.new()
		tex_rect.custom_minimum_size = COND_DISPLAY_ICON_SIZE
		tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		# Which condition this icon is: the world hover tooltip names it when
		# the cursor is over the icon (UI/WorldHoverInfo.gd). IGNORE stays, so
		# the icon never takes a click meant for the character.
		tex_rect.set_meta("cond_id", cond_id)
		if icon_tex and icon_tex is Texture2D:
			tex_rect.texture = icon_tex
		# Suppressed (a worn cloak's Invisible an attack broke, Winter's Grip
		# under fire): the icon stays, dimmed, until it comes back.
		if instance.is_suppressed:
			tex_rect.modulate.a = 0.4
		# Shrouded during an attack's reveal window: dimmed the same way.
		elif _reveal_window_open and instance == concealment_condition():
			tex_rect.modulate.a = 0.4
		# Stack count in the icon's bottom-right corner (Poisoned x7, Chilled x2).
		if instance.stacks > 1:
			var stack_label := Label.new()
			stack_label.text = str(instance.stacks)
			stack_label.add_theme_font_size_override("font_size", 9)
			stack_label.add_theme_color_override("font_outline_color", Color.BLACK)
			stack_label.add_theme_constant_override("outline_size", 2)
			stack_label.position = Vector2(10, 4)
			stack_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
			tex_rect.add_child(stack_label)
		_condition_display.add_child(tex_rect)
		icon_count += 1
	# Center the icons above the character
	var total_width = icon_count * (COND_DISPLAY_ICON_SIZE.x + 2)
	_condition_display.position = Vector2(-total_width * 0.5, COND_DISPLAY_OFFSET_Y)
	# A corpse hides its icons (_enter_corpse_state); anyone alive again shows
	# them on their next refresh. Only ever re-shows: a corpse stays hidden.
	if not _condition_display.visible and is_alive():
		_condition_display.visible = true

## How see-through an Invisible character is drawn: a party member always (the
## player can still find their own invisible characters), an NPC while the
## party is aware of it (Game._update_npc_los_visibility; unaware, it isn't
## drawn at all). One value for both, so they look the same.
const INVISIBLE_ALPHA := 0.35

func _on_condition_applied(instance: ConditionInstance) -> void:
	_spawn_condition_vfx(instance)
	_start_condition_sfx(instance)
	_refresh_condition_display()
	if instance and instance.condition and instance.condition.id == "invisible":
		# Ghostly translucency: the player can still find their own invisible
		# characters; AI target selection is what actually ignores them.
		modulate.a = INVISIBLE_ALPHA
		_tell_game_invisibility("applied")
	# A condition a party member put on an invisible NPC, or one put on a
	# party member: it landed, so the party knows where that NPC is. (Invisible
	# itself is the branch above: seen vanishing, not "located by a hit".) Not
	# a transform (Poisoned's 4th stack turning into Toxic Shock) or one a
	# condition's own tick applies: both carry the first applier as their
	# source, however long ago it dosed, so they are no new contact.
	elif instance != null and game != null and is_instance_valid(game) and game.has_method("note_invisible_contact") \
			and not condition_manager.transforming and not condition_manager.firing_triggered_effect:
		game.note_invisible_contact(instance.source, self)
	_react_to_incapacitation(instance)

## What the party sees of an invisible NPC is Game's call
## (Game.note_npc_invisibility): "<NPC> turns invisible." when the party saw
## it vanish, or seen again at once when it shows itself. `cause`: "applied",
## "returns" (an attack's reveal window ended), "ended", "ran_out" or
## "suppressed". Party members' own look is unchanged (INVISIBLE_ALPHA).
func _tell_game_invisibility(cause: String) -> void:
	if game != null and is_instance_valid(game) and game.has_method("note_npc_invisibility") and not is_party_member():
		game.note_npc_invisibility(self, cause)

## Stunned / Frozen / Apathetic / Unconscious (the "incapacitate" trait)
## landing, or coming out of suppression, ends a windup, even one marked
## "interruptible": false.
func _react_to_incapacitation(instance: ConditionInstance) -> void:
	if instance == null or instance.condition == null or not instance.is_active():
		return
	if not instance.condition.traits.has("incapacitate"):
		return
	var cond_name: String = AbilityEffect.condition_display_name(instance.condition.id)
	interrupt_cast(cond_name, true)
	if not active_concentrations.is_empty():
		end_concentration("incapacitated", cond_name)
	# Pause (or drop) the plan now, not next frame: a condition can land
	# between our _process and the action queue's.
	if has_player_orders():
		_update_plan_pause()

func _on_condition_removed(instance: ConditionInstance) -> void:
	_remove_condition_vfx(instance)
	_stop_condition_sfx(instance)
	_refresh_condition_display()
	if instance and instance.condition and instance.condition.id == "invisible":
		modulate.a = 1.0
		_tell_game_invisibility("ended")

func _on_condition_expired(instance: ConditionInstance) -> void:
	_remove_condition_vfx(instance)
	_stop_condition_sfx(instance)
	_refresh_condition_display()
	if instance and instance.condition and instance.condition.id == "invisible":
		modulate.a = 1.0
		_tell_game_invisibility("ran_out")

	if instance and instance.condition and instance.condition.id == "bide":
		var absorbed = float(instance.custom_data.get("absorbed", 0.0))
		var ratio = float(instance.custom_data.get("ratio", 1.0))
		var gained: float = absorbed * ratio
		bide_pending_bonus += gained
		# Show what was stored (Game.process_weapon_hit adds it to the next
		# weapon hit); only damage that got past armour and DR counts. NPCs the
		# party doesn't see stay quiet, and only the party hears about an
		# empty Bide.
		var shown_gain: int = int(round(gained))
		if shown_gain > 0 and _announces_to_party():
			notify("Bide stored +%d" % shown_gain, Color.ORANGE,
				"%s's Bide stores %d bonus damage for the next weapon hit." % [Name, shown_gain])
		elif shown_gain <= 0 and is_party_member():
			notify("Bide: nothing stored", Color.ORANGE,
				"%s's Bide ends with nothing stored: no physical damage got through." % Name)
	else:
		_announce_condition_ran_out(instance)

## Conditions that last an hour or more are travel and downtime ones (Force
## March, Exhausted, Hungover, Blessed), authored in in-world hours.
const LONG_CONDITION_SEC := 3600.0

## A party member's condition running out on its own clock gets a float and a
## log line when it is a long one, or anything at all on the world map, where
## the 7200x clock ends conditions between glances. Combat-length conditions
## on a local map stay quiet: they come and go every few seconds.
func _announce_condition_ran_out(instance: ConditionInstance) -> void:
	if instance == null or instance.condition == null or not is_party_member():
		return
	var lasted: float = instance.expires_at - instance.applied_at
	if not on_world_map and lasted < LONG_CONDITION_SEC:
		return
	var cond_name: String = instance.get_display_name()
	notify("%s ends" % cond_name, Color(0.75, 0.85, 1.0), "%s is no longer %s." % [Name, cond_name])

func _on_condition_stacks_changed(instance: ConditionInstance, old_stacks: int, new_stacks: int) -> void:
	_refresh_condition_display()
	# A wound deepening (a second cut, a failed save) is quieter than the
	# condition's own apply sting, which only plays once.
	if new_stacks > old_stacks and not suppress_condition_sfx and is_alive():
		_play_dot_sound(instance, -10.0)

## Damage-over-time sounds, by the damage a condition ticks. Bleeding ticks
## "true" damage, so it is matched by id instead.
const DOT_SFX_BY_DAMAGE_TYPE := {"poison": "poison_tick", "fire": "burning_flesh", "cold": "ice_crack"}
## Shared by the stack and tick sounds: Burning stacking up while it ticks
## (standing in a fire) would otherwise play from both.
const DOT_SFX_COOLDOWN := 1.5

func _dot_sound_key(instance: ConditionInstance) -> String:
	if instance == null or instance.condition == null:
		return ""
	if instance.condition.id == "bleeding":
		return "bleed_drip"
	for effect in instance.condition.triggered_effects:
		if effect is Dictionary and str(effect.get("type", "")) == "damage":
			var key: String = str(DOT_SFX_BY_DAMAGE_TYPE.get(str(effect.get("damage_type", "")), ""))
			if key != "":
				return key
	return ""

## One DoT sound on this character, at most every DOT_SFX_COOLDOWN s per
## sound (a new stack or a tick alike), so stacked conditions don't drum.
func _play_dot_sound(instance: ConditionInstance, volume_db: float) -> void:
	var key: String = _dot_sound_key(instance)
	if key == "":
		return
	SfxManager.play_throttled("dot_%s_%d" % [key, get_instance_id()], DOT_SFX_COOLDOWN,
		key, global_position, Vector2(0.92, 1.08), volume_db)


func _change_weather(effect: Dictionary, _targets: Array, _ability, _target_position: Vector2) -> Dictionary:
	# Drive the weather on whatever map the caster is standing on. Previously this
	# hardcoded the "Scarlatti" weather group, so the change was ignored on every
	# other map (and on the many maps with no weather group at all). Game.force_weather
	# resolves the current map and renders the precipitation regardless of its group.
	var precip_type: String = effect.get("precipitation_type", "clear")
	var game_node = get_tree().current_scene
	if not game_node or not game_node.has_method("force_weather"):
		return {"success": false, "error": "force_weather not available on current scene"}
	# No sky to call weather from: refuse rather than rain inside a tavern.
	if game_node.has_method("is_map_indoors") and game_node.is_map_indoors():
		if is_party_member():
			notify("No open sky here", Color(1.0, 0.6, 0.4), "%s calls for the weather, but there is no open sky here." % Name)
		return {"success": false, "error": "indoors"}
	# Spell weather lasts `duration` seconds (0 = until something changes it),
	# and what it does to anyone out in it is the caster's doing.
	game_node.force_weather(precip_type, float(effect.get("duration", 0.0)), self)
	return {"success": true, "precipitation_type": precip_type}


func _place_surface(effect: Dictionary, _targets: Array, _ability, target_position: Vector2) -> Dictionary:
	var surface_id = effect.get("surface_id", "")
	var radius = float(effect.get("radius", 80.0))
	var duration = float(effect.get("duration", -2.0))
	if surface_id.is_empty():
		return {"success": false, "error": "No surface_id"}
	var game_node = get_tree().current_scene
	if not game_node or not "surface_manager" in game_node:
		return {"success": false, "error": "SurfaceManager not found"}
	var sm = game_node.surface_manager
	if not sm:
		return {"success": false, "error": "SurfaceManager null"}
	var placed = sm.place_surface_in_area(surface_id, target_position, radius, duration)
	return {"success": true, "surface_id": surface_id, "tiles_placed": placed}


func _self_heal(effect: Dictionary, _targets: Array, _ability, _target_position: Vector2) -> Dictionary:
	var amount: float = float(effect.get("amount", 0.0))
	if amount <= 0:
		return {"success": false, "error": "No heal amount"}
	var healed: int = heal(int(amount))
	return {"success": true, "healed": healed}


func _copy_conditions(effect: Dictionary, targets: Array, _ability, _target_position: Vector2) -> Dictionary:
	var result = {"success": true, "copied": []}
	var ability_name: String = _ability.display_name if _ability is Ability and _ability.display_name != "" else "Psych Up"
	if targets.is_empty():
		result["success"] = false
		result["error"] = "No target"
		if is_party_member():
			notify("No target", Color(1.0, 0.6, 0.4), "%s's %s found no one to copy." % [Name, ability_name])
		return result

	var source_target = targets[0]
	var source_cm = null
	if source_target.has_node("ConditionManager"):
		source_cm = source_target.get_node("ConditionManager")
	elif "condition_manager" in source_target:
		source_cm = source_target.condition_manager
	if not source_cm:
		result["success"] = false
		result["error"] = "Target has no ConditionManager"
		if is_party_member():
			notify("No target", Color(1.0, 0.6, 0.4), "%s's %s needs a creature as its target." % [Name, ability_name])
		return result

	var duration = float(effect.get("duration", 12.0))
	var filter_traits = effect.get("filter_traits", [])
	var attempted := 0   # conditions that qualified and were tried

	for cond_id in source_cm.conditions:
		var inst: ConditionInstance = source_cm.conditions[cond_id]
		if not inst.is_active():
			continue
		if not filter_traits.is_empty():
			var has_match = false
			for t in filter_traits:
				if t in inst.condition.traits:
					has_match = true
					break
			if not has_match:
				continue
		attempted += 1
		# apply_condition returns null when the copy is saved against or immune.
		if condition_manager.apply_condition(cond_id, source_target, inst.stacks, duration):
			result["copied"].append(cond_id)

	var source_name: String = str(source_target.Name) if "Name" in source_target else "the target"
	if result["copied"].is_empty() and attempted > 0:
		# There were conditions, but every copy was resisted or blocked by an
		# immunity, so say so in the log (when the party is involved).
		var target_in_party: bool = source_target.has_method("is_party_member") and source_target.is_party_member()
		if is_party_member() or target_in_party:
			GameLog.add_entry("None of %s's conditions took hold." % source_name)
	elif result["copied"].is_empty():
		if is_party_member():
			notify("Nothing copied", Color(1.0, 0.6, 0.4), "%s finds nothing in %s to mirror." % [Name, source_name])
	elif _announces_to_party():
		var copied_names: PackedStringArray = []
		for cid in result["copied"]:
			var cond = ConditionManager.condition_registry.get(cid)
			copied_names.append(cond.display_name if cond and cond.display_name != "" else String(cid).replace("_", " "))
		GameLog.add_entry("%s mirrors %s: %s." % [Name, source_name, ", ".join(copied_names)])

	return result


func _on_stats_recalculated() -> void:
	# --- Core attributes (conditions can buff/debuff these) ---
	# We store the base values and let conditions modify them.
	# Using "add" operations on these means a condition with
	# {"stat": "strength", "operation": "add", "value": -10} reduces STR by 10.
	
	# For base attributes, calculate_effective_stat takes the export value as base.
	# But we don't want to overwrite the export — we need separate "effective" values
	# that the getters can use. So we use modifier floats.
	
	# --- Simple modifier stats (base is 0.0, conditions add/multiply onto them) ---
	# Racial speed is the BASE here, not 0.0 — conditions modify a grimalkin's
	# native quickness rather than replacing it. A "set" operation (paralysis,
	# rooted) still overrides it outright, which is the intent.
	speed_modifier = condition_manager.calculate_effective_stat(base_speed_modifier, "speed_modifier")
	overland_speed_modifier = condition_manager.calculate_effective_stat(0.0, "overland_speed_modifier")
	bonus_damage = condition_manager.calculate_effective_stat(0.0, "bonus_damage")
	
	# --- Attribute modifiers (applied on top of base attributes) ---
	# These are separate floats that getters can incorporate. Each is the
	# condition-adjusted value minus the base, so "multiply" and "set"
	# operations act on the real attribute (against a 0.0 base, Hasted's x1.5
	# or Frozen's set-to-0 came out as +0).
	strength_modifier = condition_manager.calculate_effective_stat(float(strength), "strength") - strength
	constitution_modifier = condition_manager.calculate_effective_stat(float(constitution), "constitution") - constitution
	dexterity_modifier = condition_manager.calculate_effective_stat(float(dexterity), "dexterity") - dexterity
	will_modifier = condition_manager.calculate_effective_stat(float(will), "will") - will
	intelligence_modifier = condition_manager.calculate_effective_stat(float(intelligence), "intelligence") - intelligence
	charisma_modifier = condition_manager.calculate_effective_stat(float(charisma), "charisma") - charisma
	luck_modifier = condition_manager.calculate_effective_stat(float(luck), "luck") - luck

	# --- Sensory stats (same delta-from-base scheme) ---
	sight_modifier = condition_manager.calculate_effective_stat(sight, "sight") - sight
	hearing_modifier = condition_manager.calculate_effective_stat(hearing, "hearing") - hearing
	fov_modifier = condition_manager.calculate_effective_stat(fov_angle_degrees, "fov_angle_degrees") - fov_angle_degrees
	targeting_confusion = condition_manager.calculate_effective_stat(0.0, "targeting_confusion")
	
	# --- MP regen ---
	mp_regen_modifier = condition_manager.calculate_effective_stat(float(mp_regen_amount), "mp_regen_amount") - mp_regen_amount
	
	# --- Crit thresholds ---
	crit_threshold_modifier = condition_manager.calculate_effective_stat(0.0, "crit_threshold")
	crit_fail_modifier = condition_manager.calculate_effective_stat(0.0, "crit_fail_threshold")

	# --- Concealment (Shrouded): multiplies observers' sight range to us ---
	visibility_mult = condition_manager.calculate_effective_stat(1.0, "visibility")
	_update_concealment_look()   # its smoky look follows it on and off
	
	# --- Bonus damage against trait (each trait is its own stat key) ---
	for trait_key in bonus_damage_against_trait:
		bonus_damage_against_trait[trait_key] = condition_manager.calculate_effective_stat(
			0.0, "bonus_damage_against_%s" % trait_key
		)
	
	# --- Action restrictions (conditions can set these to true) ---
	# A "set" operation with value 1.0 means restricted
	for action_trait in restricted_actions_by_trait:
		var val = condition_manager.calculate_effective_stat(0.0, "restrict_%s" % action_trait)
		restricted_actions_by_trait[action_trait] = val >= 1.0

	# --- Pool maximums (Hypochondria: max_hp_multiplier -0.5; Focused: max_focus +1) ---
	max_hp_mult = maxf(0.1, 1.0 + condition_manager.calculate_effective_stat(0.0, "max_hp_multiplier"))
	var old_focus_bonus: int = max_focus_bonus
	max_focus_bonus = int(condition_manager.calculate_effective_stat(0.0, "max_focus"))
	if current_health > max_health:
		current_health = max_health
		health_changed.emit(current_health, max_health, self)
	if max_focus_bonus != old_focus_bonus:
		emit_signal("resource_changed", "focus", focus, max_focus)


## True while a condition's damage tick (Shocked, Burning...) is being applied.
## A tick isn't a fresh wound: it brings no new damage-type condition (Burning
## would feed itself), no "-N blocked" float, no stress, focus drain or
## Concentration break, and allies don't witness it. The electric branch of
## handle_damage_effect_based_on_type skips try_electrify then too: Shocked's
## own tick would otherwise re-electrify the tile, which re-applies Shocked,
## for as long as the character stands there.
var _condition_tick_damage: bool = false
## The heal-side twin: set while a condition's heal tick (Regenerating) runs,
## so heal() doesn't chime over the condition's own loop.
var _condition_tick_heal: bool = false

## Damage types that bring their own condition with every damaging hit
## (slashing and piercing bleed; see handle_damage_effect_based_on_type).
const DAMAGE_TYPE_CONDITIONS := {"fire": "burning", "poison": "poisoned", "cold": "chilled"}
## Conditions an ability is applying itself in the effect list being resolved
## (condition_id -> true); its damage doesn't add a second stack of them.
var _suppressed_damage_conditions: Dictionary = {}

## Wrap damage that arrives with an explicit application of the same condition
## (Fireball's Burning): between begin and end, damage of that type doesn't
## also apply the condition.
func begin_damage_condition_suppression(condition_ids: Dictionary) -> void:
	_suppressed_damage_conditions = condition_ids.duplicate()

func end_damage_condition_suppression() -> void:
	_suppressed_damage_conditions = {}

## The condition a damaging hit of some type brings (Bleeding, Burning,
## Poisoned, Chilled), with a stack per the condition's damage_per_stack points
## of `dealt` (that type's damage after armour; at least 1 stack, at most its
## max tier): a 1-point fire rider lights 1 small stack, a heavy fire hit
## several. Not from a condition's own damage tick (Burning would feed itself),
## not on top of an ability applying it explicitly, and not on a corpse.
## `source` (the attacker) makes the ticks the attacker's, as an ability's
## Burning is, so a burn death still counts as their kill.
func _apply_damage_type_condition(condition_id: String, limb = null, source: Node = null, dealt: float = 1.0) -> void:
	if _condition_tick_damage or _suppressed_damage_conditions.has(condition_id):
		return
	if condition_manager == null or not is_alive():
		return
	var template: Condition = ConditionManager.condition_registry.get(condition_id)
	var stacks: int = template.stacks_for_damage(dealt) if template != null else 1
	if stacks <= 0:
		return
	condition_manager.apply_condition(condition_id, source, stacks, -2.0, limb)

## The condition whose damage tick is being applied ("Burning"), named as the
## cause when that damage cancels another condition. "" outside a tick.
var _tick_condition_name: String = ""

## canceled_by_trait for damage actually dealt (handle_damage_effect_based_on_type):
## the damage type is the trait. The cause named is the tick's condition
## ("Burning"), else the attacker's hit, else just the damage. An attacker the
## party can't see isn't named (as interrupt_cast's "took a hit"): "a hit from
## someone unseen".
func _cancel_conditions_by_damage(damage_type: String, attacker: Node) -> void:
	if condition_manager == null or not is_alive():
		return
	var cause := "damage"
	if _condition_tick_damage and _tick_condition_name != "":
		cause = _tick_condition_name
	elif is_instance_valid(attacker) and attacker is ProceduralCharacter:
		cause = "%s's hit" % attacker.Name if attacker._announces_to_party() else "a hit from someone unseen"
	condition_manager.cancel_by_trait(damage_type, cause, attacker)

func _on_triggered_effect_fired(instance: ConditionInstance, effect: Dictionary, result: Dictionary) -> void:
	if result.has("damage"):
		var damage_amount = result["damage"]
		var damage_type = result.get("damage_type", "true")
		# `hit_limb` only selects which armor piece's DR applies; the damage
		# itself comes off the single HP pool. Default to TORSO when the
		# condition isn't pinned to a specific limb (bleeding, poison, etc.).
		var hit_limb: int = instance.target_limb if instance.target_limb != null else LimbType.TORSO
		var damage_dict = {damage_type: damage_amount}
		_condition_tick_damage = true
		_tick_condition_name = instance.get_display_name()
		var tick_dealt: int = take_damage(damage_dict, global_position, instance.source, hit_limb)
		_condition_tick_damage = false
		_tick_condition_name = ""
		# A quiet tick by what is hurting; a lethal one has the death sound.
		if tick_dealt > 0 and is_alive():
			_play_dot_sound(instance, -12.0)

	if result.has("heal"):
		# Heals now go to the single HP pool. `target_limb` no longer affects
		# the amount healed (no per-limb HP to top off).
		var heal_amount = int(result["heal"])
		_condition_tick_heal = true
		heal(heal_amount)
		_condition_tick_heal = false

	if result.has("stress"):
		gain_stress(int(result["stress"]))

	if result.has("sever_limb") and is_alive():
		# Condition asked us to remove a limb. If the condition wasn't pinned
		# to a specific limb, pick one at random (excluding lethal). HEAD/TORSO
		# severing kills the character — handled inside _on_limb_severed.
		# Dead-gated: a corpse's lingering condition must not detach limbs.
		var sever_limb_type: int = instance.target_limb if instance.target_limb != null else _pick_random_severable_limb()
		_on_limb_severed(sever_limb_type)

	if result.has("condition_id") and effect.get("type") == "apply_condition" and is_alive():
		if randf() <= result.get("chance", 1.0):
			# Chain-applied conditions inherit the same limb
			condition_manager.apply_condition(result["condition_id"], instance.source, 1, -2.0, instance.target_limb)
	
	if result.has("condition_id") and effect.get("type") == "remove_condition":
		condition_manager.remove_condition(result["condition_id"])

	# Handle custom triggered effects
	if result.has("custom_type"):
		match result["custom_type"]:
			"spread_sickness":
				_handle_spread_sickness(instance, result.get("custom_data", {}))
			"vomit":
				_handle_vomit(instance, result.get("custom_data", {}))
			"spawn_animal":
				_handle_spawn_animal(instance, result.get("custom_data", {}))
			"bleed_puddle":
				_handle_bleed_puddle(instance, result.get("custom_data", {}))
			"ink_puddle":
				_handle_ink_puddle(instance, result.get("custom_data", {}))
			"frost_fog":
				_handle_frost_fog(instance, result.get("custom_data", {}))


func _handle_spread_sickness(instance: ConditionInstance, data: Dictionary) -> void:
	var chance: float = data.get("chance", 0.3)
	var radius_tiles: int = data.get("radius_tiles", 2)
	var my_tile = GridManager.world_to_map(global_position)
	var game = get_tree().current_scene

	for c in game.characters_in_scene:
		if c == self or not is_instance_valid(c) or not c.is_alive():
			continue
		var their_tile = GridManager.world_to_map(c.global_position)
		var tile_dist = abs(their_tile.x - my_tile.x) + abs(their_tile.y - my_tile.y)
		if tile_dist <= radius_tiles:
			if randf() <= chance:
				var their_cm = c.get_node_or_null("ConditionManager")
				if their_cm and not their_cm.has_condition("sickened"):
					# Only log a spread that landed (apply_condition returns
					# null on immunity or a passed save), and only name who the
					# party can see: an unseen carrier is left out, an unseen
					# catcher says nothing.
					var caught = their_cm.apply_condition("sickened", self, 1)
					if caught:
						# The carrier's cough is what passes it on.
						SfxManager.play_throttled("cough_%d" % get_instance_id(), 3.0, "disease_cough",
							global_position, Vector2(0.92, 1.08), -6.0)
					if caught and c._announces_to_party():
						if _announces_to_party():
							GameLog.add_entry(Name + "'s sickness spreads to " + c.Name)
						else:
							GameLog.add_entry("Sickness spreads to " + c.Name)


func _handle_bleed_puddle(instance: ConditionInstance, data: Dictionary) -> void:
	# Each tick of the bleeding condition drips blood where the victim stands:
	# a base drop plus more per stack. Damage is the condition's separate
	# "damage" triggered_effect (routed to the torso in
	# _on_triggered_effect_fired).
	# Sized for the CELL fluid sim (every structured map): the old 0.05 per
	# stack spread out of its cell below the render floor at once, so bleeding
	# left no trail at all. fluid_manager.drip deposits one cell, deep enough
	# (~CellFluidFX.FULL) to read as a drop; blood's thick "puddle" floor
	# (fluids.json) keeps it from creeping off into an invisible film.
	if not is_alive():
		return
	var base_amount: float = float(data.get("amount", 0.3))
	var per_stack: float = float(data.get("per_stack", 0.04))
	var stacks: int = instance.stacks if instance else 1
	var amount: float = base_amount + per_stack * float(maxi(1, stacks))
	# a little scatter around the feet, so a standing bleeder pools and a
	# walking one leaves a trail of drops rather than one stacked cell
	var at: Vector2 = global_position + Vector2(randf_range(-8.0, 8.0), randf_range(-4.0, 10.0))
	var g = get_tree().current_scene
	if g and "fluid_manager" in g and g.fluid_manager:
		g.fluid_manager.drip(at, "blood", amount)


## A cutting or piercing hit flicks a little blood onto the ground under the
## wound -- the hit's own spatter, separate from the bleed it opens. Scales
## gently with the damage; a scratch leaves nothing.
func _spatter_blood(world_pos: Vector2, damage: int) -> void:
	if damage < 4:
		return
	var g = get_tree().current_scene
	if g == null or not ("fluid_manager" in g) or g.fluid_manager == null:
		return
	var dir := (world_pos - global_position)
	dir = dir.normalized() if dir.length() > 0.5 else Vector2.RIGHT.rotated(randf() * TAU)
	var at: Vector2 = global_position + dir * randf_range(10.0, 26.0)
	g.fluid_manager.drip(at, "blood", clampf(0.22 + 0.01 * float(damage), 0.25, 0.45))


func _handle_ink_puddle(_instance: ConditionInstance, data: Dictionary) -> void:
	# The Pensword drips: each tick deposits a little ink fluid on the
	# wielder's current tile (same shape as _handle_bleed_puddle).
	# Dead-gated: corpse flattening strips while-drawn conditions, but a
	# leaked instance must not turn a tombstone into an ink fountain.
	if not is_alive():
		return
	var amount: float = data.get("amount", 0.06)
	var my_tile = GridManager.world_to_map(global_position)
	var game = get_tree().current_scene
	if game and "fluid_manager" in game and game.fluid_manager:
		game.fluid_manager.register_fluid(my_tile, "ink", amount)


func _handle_frost_fog(_instance: ConditionInstance, data: Dictionary) -> void:
	# Winter's Grip: cold fog pours off the drawn blade — a small short-lived
	# cloud puff at the wielder each tick, drifting slightly. Dead-gated like
	# _handle_ink_puddle.
	if not is_alive():
		return
	var game = get_tree().current_scene
	if game == null or not ("fog_manager" in game) or game.fog_manager == null:
		return
	var size: float = float(data.get("size", 70.0))
	var duration: float = float(data.get("duration", 3.0))
	game.fog_manager.create_cloud(
		Color(0.75, 0.85, 0.95, 0.5), Vector2(size, size), duration,
		"", 1, -2.0, 1.0, 0.45, 3.0,
		Vector2(randf_range(-0.02, 0.02), randf_range(-0.03, -0.01)),
		global_position, self)


func _handle_vomit(_instance: ConditionInstance, data: Dictionary) -> void:
	var chance: float = data.get("chance", 0.4)
	if randf() > chance:
		return
	var fluid_type: String = data.get("fluid_type", "acid")
	var amount: float = data.get("amount", 0.3)
	var my_tile = GridManager.world_to_map(global_position)
	var game = get_tree().current_scene

	if game.fluid_manager:
		game.fluid_manager.register_fluid(my_tile, fluid_type, amount)
		if is_alive():
			SfxManager.play_throttled("retch_%d" % get_instance_id(), 2.0, "nausea_retch",
				global_position, Vector2(0.92, 1.08), -6.0)
		# Unseen, the puddle is the only tell (as a hidden bleeder's blood).
		if _announces_to_party():
			GameLog.add_entry(Name + " vomits " + fluid_type + "!")


func _handle_spawn_animal(_instance: ConditionInstance, data: Dictionary) -> void:
	var templates: Array = data.get("templates", ["wild_wolf"])
	var radius_tiles: int = data.get("radius_tiles", 3)
	var game = get_tree().current_scene
	var my_tile = GridManager.world_to_map(global_position)

	var template_id: String = templates[randi() % templates.size()]

	# Find a random walkable tile within radius
	var attempts = 10
	while attempts > 0:
		var dx = randi_range(-radius_tiles, radius_tiles)
		var dy = randi_range(-radius_tiles, radius_tiles)
		var target_tile = my_tile + Vector2i(dx, dy)
		if not GridManager.walls.get(target_tile, false) and GridManager.grid_costs.get(target_tile, INF) < INF:
			var spawn_pos = GridManager.map_to_world(target_tile)
			var animal = game._spawn_character(template_id, spawn_pos)
			if animal:
				# _spawn_character leaves AI_enabled = false; without this the
				# animal just stands still. Match the NPC spawn path in Game.gd.
				animal.AI_enabled = true
				animal.visible = false
				if game.has_method("_add_npc_line_of_sight_light"):
					game._add_npc_line_of_sight_light(animal)
			# Named after the bearer only when the party sees the bearer; an
			# animal appearing in view is still news, one out of view isn't.
			var beast: String = "A " + template_id.replace("_", " ")
			if animal and _announces_to_party():
				GameLog.add_entry(beast + " appears near " + Name + "!")
			elif animal and animal._announces_to_party():
				GameLog.add_entry(beast + " appears!")
			return
		attempts -= 1


# ===== CUSTOM ABILITY METHODS (called via "custom" effect type) =====

func _confess(effect: Dictionary, targets: Array, ability, target_position: Vector2) -> Dictionary:
	"""Confess: caster and target become mutually infatuated."""
	for target in targets:
		if not is_instance_valid(target) or target == self:
			continue
		if target is ProceduralCharacter and target.is_alive():
			# Target becomes infatuated with caster
			var target_cm = target.get_node_or_null("ConditionManager")
			if target_cm:
				target_cm.apply_condition("infatuated", self, 1)
			# Caster becomes infatuated with target
			condition_manager.apply_condition("infatuated", target, 1)
			# Both named, so both must be in the party's sight.
			if _announces_to_party() and target._announces_to_party():
				GameLog.add_entry(Name + " and " + target.Name + " confess their feelings!")
			return {"success": true}
	# The cost is already spent, so say why nothing happened (Hitch and Fatal
	# Attraction log their misses too).
	if is_party_member():
		notify("No target", Color(1.0, 0.6, 0.4), "There is no one there to hear %s's confession." % Name)
	return {"success": false}

func _hitch(effect: Dictionary, targets: Array, ability, target_position: Vector2) -> Dictionary:
	"""Hitch: the two chosen characters become infatuated with each other."""
	var pair = _validate_pair_targets(targets)
	if pair.is_empty():
		if _announces_to_party():
			GameLog.add_entry("Not enough targets for Hitch!")
		return {"success": false}
	var target_a = pair[0]
	var target_b = pair[1]
	var cm_a = target_a.get_node_or_null("ConditionManager")
	var cm_b = target_b.get_node_or_null("ConditionManager")
	if cm_a:
		cm_a.apply_condition("infatuated", target_b, 1)
	if cm_b:
		cm_b.apply_condition("infatuated", target_a, 1)
	if target_a._announces_to_party() and target_b._announces_to_party():
		GameLog.add_entry(target_a.Name + " and " + target_b.Name + " become smitten with each other!")
	return {"success": true}

func _fatal_attraction(effect: Dictionary, targets: Array, ability, target_position: Vector2) -> Dictionary:
	"""Fatal Attraction: the two chosen characters become infatuated and their fates are linked."""
	var pair = _validate_pair_targets(targets)
	if pair.is_empty():
		if _announces_to_party():
			GameLog.add_entry("Not enough targets for Fatal Attraction!")
		return {"success": false}
	var target_a = pair[0]
	var target_b = pair[1]
	var cm_a = target_a.get_node_or_null("ConditionManager")
	var cm_b = target_b.get_node_or_null("ConditionManager")
	if cm_a:
		cm_a.apply_condition("infatuated", target_b, 1)
		cm_a.apply_condition("fatal_attraction", target_b, 1)
	if cm_b:
		cm_b.apply_condition("infatuated", target_a, 1)
		cm_b.apply_condition("fatal_attraction", target_a, 1)
	if target_a._announces_to_party() and target_b._announces_to_party():
		GameLog.add_entry(target_a.Name + " and " + target_b.Name + " are bound by Fatal Attraction!")
	return {"success": true}

func _validate_pair_targets(targets: Array) -> Array:
	"""Return the first two valid, alive, non-self ProceduralCharacters in `targets`, or [] if there aren't two."""
	var valid: Array = []
	for target in targets:
		if not is_instance_valid(target):
			continue
		if not (target is ProceduralCharacter):
			continue
		if target == self:
			continue
		if target.has_method("is_alive") and not target.is_alive():
			continue
		valid.append(target)
		if valid.size() == 2:
			break
	if valid.size() < 2:
		return []
	return valid


# A compelled body runs its AI even while selected. A selected party member has
# AI_enabled false and never enters process_ai, so without this the compulsions
# would be inert on exactly the character the player is watching. panicked and
# frightened solve the same problem by duplicating their movement into
# _process_condition_movement_overrides below, but a forced ATTACK cannot be
# duplicated that way -- there is no player-side auto-attack driver -- so the
# brain comes back on for the duration instead. Reverts the frame it lapses.
func _compulsion_active() -> bool:
	if condition_manager == null:
		return false
	return condition_manager.has_active_condition("incited") 		or condition_manager.has_active_condition("transfixed")


func _process_condition_movement_overrides(delta: float) -> void:
	# Panicked: force random movement
	if condition_manager.has_active_condition("panicked"):
		_panic_timer -= delta
		if _panic_timer <= 0 or (not is_moving and _nav_waypoints.is_empty()):
			_panic_timer = randf_range(1.0, 2.0)
			var my_tile = GridManager.world_to_map(global_position)
			var angle = randf() * TAU
			var dist_tiles = randi_range(3, 5)
			var offset = Vector2(cos(angle), sin(angle)) * dist_tiles
			var target_tile = my_tile + Vector2i(int(offset.x), int(offset.y))
			target_tile.x = clampi(target_tile.x, GridManager.map_rect.position.x, GridManager.map_rect.position.x + GridManager.map_rect.size.x - 1)
			target_tile.y = clampi(target_tile.y, GridManager.map_rect.position.y, GridManager.map_rect.position.y + GridManager.map_rect.size.y - 1)
			if not GridManager.walls.get(target_tile, false) and GridManager.grid_costs.get(target_tile, INF) < INF:
				var start_tile = GridManager.world_to_map(global_position)
				var tile_path = GridManager.find_path(start_tile, target_tile, jump_height, jump_range, on_roof)
				_nav_waypoints.clear()
				for tile in tile_path:
					_nav_waypoints.append(GridManager.map_to_world(tile))
				_nav_index = 0
				if not _nav_waypoints.is_empty():
					target_position = _nav_waypoints[0]
					target_rotation = (target_position - global_position).angle() + PI / 2
					is_moving = true
		return

	# Frightened: flee from fear source
	if condition_manager.has_active_condition("frightened"):
		var fear_instance = condition_manager.conditions.get("frightened")
		if fear_instance and is_instance_valid(fear_instance.source):
			_flee_timer -= delta
			if _flee_timer <= 0 or (not is_moving and _nav_waypoints.is_empty()):
				_flee_timer = 1.0
				var fear_source = fear_instance.source
				var dir_away = (global_position - fear_source.global_position).normalized()
				var flee_dist_tiles = 5
				var my_tile = GridManager.world_to_map(global_position)
				var flee_tile = my_tile + Vector2i(int(dir_away.x * flee_dist_tiles), int(dir_away.y * flee_dist_tiles))
				flee_tile.x = clampi(flee_tile.x, GridManager.map_rect.position.x, GridManager.map_rect.position.x + GridManager.map_rect.size.x - 1)
				flee_tile.y = clampi(flee_tile.y, GridManager.map_rect.position.y, GridManager.map_rect.position.y + GridManager.map_rect.size.y - 1)

				var found_path = false
				for angle_offset in [0.0, 0.5, -0.5, 1.0, -1.0]:
					var test_dir = dir_away.rotated(angle_offset)
					var test_tile = my_tile + Vector2i(int(test_dir.x * flee_dist_tiles), int(test_dir.y * flee_dist_tiles))
					test_tile.x = clampi(test_tile.x, GridManager.map_rect.position.x, GridManager.map_rect.position.x + GridManager.map_rect.size.x - 1)
					test_tile.y = clampi(test_tile.y, GridManager.map_rect.position.y, GridManager.map_rect.position.y + GridManager.map_rect.size.y - 1)
					if not GridManager.walls.get(test_tile, false) and GridManager.grid_costs.get(test_tile, INF) < INF:
						var start_tile = GridManager.world_to_map(global_position)
						var tile_path = GridManager.find_path(start_tile, test_tile, jump_height, jump_range, on_roof)
						if not tile_path.is_empty():
							_nav_waypoints.clear()
							for tile in tile_path:
								_nav_waypoints.append(GridManager.map_to_world(tile))
							_nav_index = 0
							target_position = _nav_waypoints[0]
							target_rotation = (target_position - global_position).angle() + PI / 2
							is_moving = true
							found_path = true
							break
		return


func get_overlapping_characters() -> Array[ProceduralCharacter]:
	"""Get all characters currently overlapping with this one"""
	var result: Array[ProceduralCharacter] = []
	if not collision_area:
		return result
	
	for area in collision_area.get_overlapping_areas():
		var parent = area.get_parent()
		if parent is ProceduralCharacter and parent != self:
			result.append(parent)
	return result

func get_separation_vector() -> Vector2:
	"""Calculate a vector to push this character away from overlapping characters"""
	var separation = Vector2.ZERO
	var overlapping = get_overlapping_characters()

	for other in overlapping:
		# A deck walker directly above a ground character must not repel it.
		if absf(other.current_elevation - current_elevation) > 0.5:
			continue
		# The dead are ground clutter: step over a corpse, don't orbit it.
		if other.has_method("is_alive") and not other.is_alive():
			continue
		var to_self = global_position - other.global_position
		var distance = to_self.length()
		# Push starts at true body-circle contact. The old model used the
		# oversized collision_radius pair, repelling ~14px before bodies
		# touched — and harder than walk speed, so followers ground in place.
		var min_dist = _body_circle_radius() + other._body_circle_radius() + minimum_separation

		if distance < min_dist and distance > 0.01:
			# Calculate push strength (stronger when closer)
			var overlap = min_dist - distance
			var push_dir = to_self.normalized()
			# A mover shoved straight backwards can never pass: rotate the
			# push mostly onto the tangent so bodies SLIP past each other
			# (side picked by which flank of the other we're already on).
			if is_moving and velocity.length() > 1.0:
				var vn := velocity.normalized()
				if push_dir.dot(vn) < -0.4:
					var tang := Vector2(-vn.y, vn.x)
					if tang.dot(push_dir) < 0.0:
						tang = -tang
					push_dir = (tang * 0.85 + push_dir * 0.15).normalized()
			separation += push_dir * overlap
		elif distance <= 0.01:
			# Characters are at same position, push in random direction
			separation += Vector2(randf() - 0.5, randf() - 0.5).normalized() * min_dist

	return separation

# Updated load_from_data function
func load_from_data(data: Dictionary) -> void:
	character_data = data
	if data.has("name"):
		Name = data["name"]
	
	if data.has("skin_color"):
		skin_color = Color.html(data["skin_color"])
	if data.has("hair_color"):
		hair_color = Color.html(data["hair_color"])
	if data.has("hair_style"):
		hair_style = _parse_hair_style(data["hair_style"])
	if data.has("head_shape"):
		head_shape = _parse_head_shape(data["head_shape"])
	if data.has("head_features"):
		head_features = data["head_features"]
	if data.has("faction"):
		faction_id = data["faction"]
	
	body_color = skin_color.darkened(0.15)
	
	# --- Body dimensions (respect size override) ---
	var use_custom_size = data.has("size") and data["size"] != "default"
	if data.has("body_width") and use_custom_size:
		body_width = data["body_width"]
	if data.has("body_height") and use_custom_size:
		body_height = data["body_height"]
	if data.has("head_width") and use_custom_size:
		head_width = data["head_width"]
	if data.has("head_length") and use_custom_size:
		head_length = data["head_length"]
	if data.has("shoulder_y_offset") and use_custom_size:
		shoulder_y_offset = data["shoulder_y_offset"]
	
	# --- Core attributes ---
	if data.has("strength"): strength = data["strength"]
	if data.has("constitution"): constitution = data["constitution"]
	if data.has("dexterity"): dexterity = data["dexterity"]
	if data.has("intelligence"): intelligence = data["intelligence"]
	if data.has("will"): will = data["will"]
	if data.has("stress"): stress = data["stress"]
	if data.has("charisma"): charisma = data["charisma"]
	if data.has("luck"): luck = data["luck"]
	# Short forms
	if data.has("str"): strength = data["str"]
	if data.has("con"): constitution = data["con"]
	if data.has("dex"): dexterity = data["dex"]
	if data.has("int"): intelligence = data["int"]
	if data.has("wil"): will = data["wil"]
	if data.has("cha"): charisma = data["cha"]
	if data.has("lck"): luck = data["lck"]
	
	# --- Identity / race ---
	if data.has("race_id"): race_id = data["race_id"]
	if data.has("creature_size"): creature_size = data["creature_size"]
	if data.has("racial_features"): racial_features = data["racial_features"]
	if data.has("walking_noise"): walking_noise = data["walking_noise"]
	
	# --- Combat stats ---
	if data.has("unarmed_strike_damage_type"):
		unarmed_strike_damage_type = data["unarmed_strike_damage_type"]
	if data.has("unarmed_strike_damage"):
		unarmed_strike_damage = data["unarmed_strike_damage"]
	if data.has("unarmed_on_hit_ability"):
		unarmed_on_hit_ability = str(data["unarmed_on_hit_ability"]) if data["unarmed_on_hit_ability"] != null else ""
	if data.has("crit_threshold"): CRIT_THRESHOLD = data["crit_threshold"]
	if data.has("crit_fail_threshold"): CRIT_FAIL_THRESHOLD = data["crit_fail_threshold"]
	
	# --- Sensory ---
	if data.has("sight"): sight = data["sight"]
	if data.has("hearing"): hearing = data["hearing"]
	if data.has("fov_angle_degrees"): fov_angle_degrees = data["fov_angle_degrees"]
	
	# --- MP ---
	if data.has("mp_regen_amount"): mp_regen_amount = data["mp_regen_amount"]
	if data.has("mp_regen_interval"): mp_regen_interval = data["mp_regen_interval"]
	
	# --- Bonus damage / trait bonuses ---
	if data.has("bonus_damage"): bonus_damage = data["bonus_damage"]
	if data.has("bonus_damage_against_trait"):
		var trait_data = data["bonus_damage_against_trait"]
		for trait_key in trait_data:
			if trait_key in bonus_damage_against_trait:
				bonus_damage_against_trait[trait_key] = trait_data[trait_key]
	
	# --- Action restrictions ---
	if data.has("restricted_actions_by_trait"):
		var restrict_data = data["restricted_actions_by_trait"]
		for action_key in restrict_data:
			if action_key in restricted_actions_by_trait:
				restricted_actions_by_trait[action_key] = restrict_data[action_key]
	
	# --- Duration modifiers ---
	if data.has("modify_duration_by_trait"):
		var dur_data = data["modify_duration_by_trait"]
		for trait_key in dur_data:
			MODIFY_DURATION_BY_TRAIT[trait_key] = dur_data[trait_key]
	
	# --- Targeting ---
	if data.has("targeting_confusion"):
		targeting_confusion = data["targeting_confusion"]
	
	_update_colors()

func _parse_head_shape(shape_name: String) -> HeadShape:
	match shape_name.to_lower():
		"humanoid", "default":
			return HeadShape.HUMANOID
		"orcish", "orc":
			return HeadShape.ORCISH
		"draconic", "dragon":
			return HeadShape.DRACONIC
		"canine", "wolf", "dog":
			return HeadShape.CANINE
		"equine", "horse":
			return HeadShape.EQUINE
		_:
			return HeadShape.HUMANOID

func _parse_hair_style(style_name: String) -> HairStyle:
	match style_name.to_lower():
		"none", "bald":
			return HairStyle.NONE
		"horseshoe", "balding", "receding":
			return HairStyle.HORSESHOE
		"full", "normal", "default":
			return HairStyle.FULL
		"combover", "comb_over", "comb-over":
			return HairStyle.COMBOVER
		"pompadour", "pomp":
			return HairStyle.POMPADOUR
		"buzzcut", "buzz", "short":
			return HairStyle.BUZZCUT
		"mohawk":
			return HairStyle.MOHAWK
		"long":
			return HairStyle.LONG
		"braids":
			return HairStyle.BRAIDS
		"bun":
			return HairStyle.BUN
		"pigtails":
			return HairStyle.PIGTAILS
		"mane":
			return HairStyle.MANE
		_:
			return HairStyle.FULL

func rebuild_visuals() -> void:
	# Remove all existing visual body parts and recreate them
	# Called after race/appearance data is applied post-_ready()
	var to_remove: Array[Node] = []
	for node_name in ["LeftLeg", "RightLeg", "FrontLeftLeg", "FrontRightLeg",
			"RearLeftLeg", "RearRightLeg",
			"LeftArm", "RightArm", "Body", "Head", "Snout", "TuskL", "TuskR",
			"Tail", "HeadFeatures", "BodyPartSprites", "SkeletalBodyRig", "CharacterRig"]:
		var node = get_node_or_null(node_name)
		if node:
			to_remove.append(node)
	for child in get_children():
		if child is Line2D and child.name.begins_with("Hair"):
			to_remove.append(child)
	for node in to_remove:
		remove_child(node)
		node.free()
	body_part_sprites = null
	skeletal_rig = null
	character_rig = null
	if _rig2 != null:
		_rig2_park()
	_rig_last_moving = false
	use_sprite_overlays = false
	use_skeletal_rig = false

	# Reset references
	left_leg = null
	right_leg = null
	front_left_leg = null
	front_right_leg = null
	left_arm = null
	right_arm = null
	body = null
	head = null
	hair = null
	tail = null
	head_features_node = null
	left_arm_joints.clear()
	right_arm_joints.clear()

	_create_body_parts()
	_initialize_arms()
	_update_colors()
	_update_hair_colors()
	_update_collision_shape()

	# Set up body part sprite overlays if sprite data exists — or when the race
	# declares a rig_scene: rigged races don't need legacy sprite art at all.
	if (body_sprite_data and not body_sprite_data.is_empty()) or rig_scene_path != "":
		_setup_body_part_sprites()
	elif race_id != "":
		# No bespoke art of ANY kind for this race: the player sees the raw
		# procedural body. Deliberate for placeholder races, but say so loudly —
		# a 2%-weight artless race in a faction spawn table reads as a random
		# graphics glitch in playtests (the "old proc-gen orc" was a troll,
		# 2026-07-31).
		push_warning("[ProceduralCharacter] race '%s' has no rig_scene or body_sprites — rendering procedural body (%s)" % [race_id, Name])
	if character_rig == null:
		if _rig2 != null:
			_rig2_drop()   # rig2: no old rig came of the rebuild, so nothing for a parked bridge to stand in for
		# Rig -> legacy rebuild: restore the flat armor icons the rig had hidden.
		_rig_worn.clear()
		for shape in [head_equipment, torso_equipment, back_equipment, legs_equipment, feet_equipment]:
			if shape and is_instance_valid(shape):
				shape.visible = true

func _create_body_parts() -> void:
	if body_type == BodyType.QUADRUPED:
		_create_quadruped_body()
		# Quadruped head is well in front of the body
		_head_offset = Vector2(0, -body_length * 0.4 - head_length * 0.5)
	else:
		_create_bipedal_body()
		_head_offset = Vector2.ZERO

	# Create hair based on style
	_create_hair()

	# Create head based on race head shape
	_create_head_by_shape()

	# Create racial features (ears, tusks, etc.)
	_create_racial_features()

	# Create tail if applicable
	if has_tail and tail_length > 0:
		_create_tail()

func _create_bipedal_body() -> void:
	# Create legs first (behind everything else)
	left_leg = _create_leg("LeftLeg")
	left_leg.z_index = -3
	add_child(left_leg)

	right_leg = _create_leg("RightLeg")
	right_leg.z_index = -3
	add_child(right_leg)

	# Create arms (behind body)
	left_arm = _create_arm("LeftArm")
	left_arm.z_index = -2
	add_child(left_arm)

	right_arm = _create_arm("RightArm")
	right_arm.z_index = -2
	add_child(right_arm)

	# Create body (horizontal capsule for top-down view - shoulders)
	body = Line2D.new()
	body.name = "Body"
	body.width = body_height
	body.default_color = skin_color
	body.begin_cap_mode = Line2D.LINE_CAP_ROUND
	body.end_cap_mode = Line2D.LINE_CAP_ROUND
	body.z_index = -1
	add_child(body)

	body.add_point(Vector2(-body_width / 2, shoulder_y_offset))
	body.add_point(Vector2(body_width / 2, shoulder_y_offset))

func _create_quadruped_body() -> void:
	# Quadruped: elongated body running front-to-back (-Y to +Y)
	# Rear legs (reuse left_leg/right_leg for compatibility)
	var rear_y = body_length * 0.4  # Rear hips position
	left_leg = _create_quad_leg("RearLeftLeg", -leg_spacing, rear_y)
	left_leg.z_index = -3
	add_child(left_leg)

	right_leg = _create_quad_leg("RearRightLeg", leg_spacing, rear_y)
	right_leg.z_index = -3
	add_child(right_leg)

	# Front legs
	var front_y = -body_length * 0.35  # Front shoulder position
	front_left_leg = _create_quad_leg("FrontLeftLeg", -leg_spacing, front_y)
	front_left_leg.z_index = -3
	add_child(front_left_leg)

	front_right_leg = _create_quad_leg("FrontRightLeg", leg_spacing, front_y)
	front_right_leg.z_index = -3
	add_child(front_right_leg)

	# Create arms only if this quadruped has arms (e.g. centaur)
	if has_arms:
		left_arm = _create_arm("LeftArm")
		left_arm.z_index = -2
		add_child(left_arm)

		right_arm = _create_arm("RightArm")
		right_arm.z_index = -2
		add_child(right_arm)

	# Quadruped body: vertical line from front to back
	body = Line2D.new()
	body.name = "Body"
	body.width = body_width  # Left-right width of the body
	body.default_color = skin_color
	body.begin_cap_mode = Line2D.LINE_CAP_ROUND
	body.end_cap_mode = Line2D.LINE_CAP_ROUND
	body.z_index = -1
	add_child(body)

	# Body runs front-to-back (vertical in top-down view)
	body.add_point(Vector2(0, -body_length * 0.4))  # Front (head end)
	body.add_point(Vector2(0, body_length * 0.45))   # Rear (tail end)

func _create_quad_leg(leg_name: String, x_offset: float, hip_y: float) -> Line2D:
	var leg = Line2D.new()
	leg.name = leg_name
	leg.default_color = skin_color
	leg.begin_cap_mode = Line2D.LINE_CAP_ROUND
	leg.end_cap_mode = Line2D.LINE_CAP_ROUND
	leg.width = leg_width
	# Legs extend outward from the body using leg_length
	var outward_dir = sign(x_offset)
	leg.add_point(Vector2(x_offset, hip_y))  # Hip
	leg.add_point(Vector2(x_offset + outward_dir * leg_length, hip_y))  # Foot
	return leg

func _create_tail() -> void:
	tail = Line2D.new()
	tail.name = "Tail"
	tail.default_color = skin_color
	tail.begin_cap_mode = Line2D.LINE_CAP_ROUND
	tail.end_cap_mode = Line2D.LINE_CAP_ROUND
	tail.z_index = -1  # Same level as body

	# Width curve: tapers from base to tip
	var curve = Curve.new()
	curve.add_point(Vector2(0.0, 1.0))    # Base: full width
	curve.add_point(Vector2(0.3, 0.7))
	curve.add_point(Vector2(0.6, 0.4))
	curve.add_point(Vector2(1.0, 0.15))   # Tip: thin
	tail.width_curve = curve
	tail.width = max(leg_width * 2.0, body_width * 0.3)

	add_child(tail)

	# 5 points from base to tip, extending backward (+Y)
	var tail_base_y = body_length * 0.45 if body_type == BodyType.QUADRUPED else shoulder_y_offset + leg_length
	for i in range(5):
		var t = float(i) / 4.0
		tail.add_point(Vector2(0, tail_base_y + t * tail_length))

func _create_head_by_shape() -> void:
	match head_shape:
		HeadShape.HUMANOID:
			_create_humanoid_head()
		HeadShape.ORCISH:
			_create_orcish_head()
		HeadShape.DRACONIC:
			_create_draconic_head()
		HeadShape.CANINE:
			_create_canine_head()
		HeadShape.EQUINE:
			_create_equine_head()
		_:
			_create_humanoid_head()

func _create_humanoid_head() -> void:
	# Default oval head
	head = Line2D.new()
	head.name = "Head"
	head.width = head_width
	head.default_color = skin_color
	head.begin_cap_mode = Line2D.LINE_CAP_ROUND
	head.end_cap_mode = Line2D.LINE_CAP_ROUND
	head.z_index = 1
	add_child(head)
	head.add_point(_head_offset + Vector2(0, -head_length * 0.35))
	head.add_point(_head_offset + Vector2(0, head_length * 0.25))

func _create_orcish_head() -> void:
	# Wider, squarer jaw with box cap at the front
	head = Line2D.new()
	head.name = "Head"
	head.width = head_width + 4
	head.default_color = skin_color
	head.begin_cap_mode = Line2D.LINE_CAP_BOX
	head.end_cap_mode = Line2D.LINE_CAP_ROUND
	head.z_index = 1
	add_child(head)
	head.add_point(_head_offset + Vector2(0, -head_length * 0.35))
	head.add_point(_head_offset + Vector2(0, head_length * 0.25))

	# Tusks extending forward from the jaw sides
	var tusk_l = Line2D.new()
	tusk_l.name = "TuskL"
	tusk_l.width = 2.5
	tusk_l.default_color = Color("#FFFFF0")
	tusk_l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	tusk_l.end_cap_mode = Line2D.LINE_CAP_ROUND
	tusk_l.z_index = 2
	add_child(tusk_l)
	tusk_l.add_point(_head_offset + Vector2(-head_width * 0.3, -head_length * 0.3))
	tusk_l.add_point(_head_offset + Vector2(-head_width * 0.35, -head_length * 0.6))

	var tusk_r = Line2D.new()
	tusk_r.name = "TuskR"
	tusk_r.width = 2.5
	tusk_r.default_color = Color("#FFFFF0")
	tusk_r.begin_cap_mode = Line2D.LINE_CAP_ROUND
	tusk_r.end_cap_mode = Line2D.LINE_CAP_ROUND
	tusk_r.z_index = 2
	add_child(tusk_r)
	tusk_r.add_point(_head_offset + Vector2(head_width * 0.3, -head_length * 0.3))
	tusk_r.add_point(_head_offset + Vector2(head_width * 0.35, -head_length * 0.6))

func _create_draconic_head() -> void:
	# Elongated snout head with width_curve tapering from back to front
	head = Line2D.new()
	head.name = "Head"
	head.width = head_width
	head.default_color = skin_color
	head.begin_cap_mode = Line2D.LINE_CAP_ROUND
	head.end_cap_mode = Line2D.LINE_CAP_ROUND
	head.z_index = 1
	add_child(head)

	var curve = Curve.new()
	curve.add_point(Vector2(0.0, 0.4))
	curve.add_point(Vector2(0.3, 0.65))
	curve.add_point(Vector2(0.6, 0.9))
	curve.add_point(Vector2(1.0, 1.0))
	head.width_curve = curve

	head.add_point(_head_offset + Vector2(0, -head_length * 0.55))
	head.add_point(_head_offset + Vector2(0, head_length * 0.25))

func _create_canine_head() -> void:
	# Animal head with a separate snout extending forward
	head = Line2D.new()
	head.name = "Head"
	head.width = head_width
	head.default_color = skin_color
	head.begin_cap_mode = Line2D.LINE_CAP_ROUND
	head.end_cap_mode = Line2D.LINE_CAP_ROUND
	head.z_index = 1
	add_child(head)
	head.add_point(_head_offset + Vector2(0, -head_length * 0.2))
	head.add_point(_head_offset + Vector2(0, head_length * 0.25))

	# Snout extending forward
	var snout = Line2D.new()
	snout.name = "Snout"
	snout.width = head_width * 0.5
	snout.default_color = skin_color.darkened(0.05)
	snout.begin_cap_mode = Line2D.LINE_CAP_ROUND
	snout.end_cap_mode = Line2D.LINE_CAP_ROUND
	snout.z_index = 2
	add_child(snout)
	snout.add_point(_head_offset + Vector2(0, -head_length * 0.15))
	snout.add_point(_head_offset + Vector2(0, -head_length * 0.55))

func _create_equine_head() -> void:
	# Very elongated narrow horse head
	head = Line2D.new()
	head.name = "Head"
	head.width = head_width
	head.default_color = skin_color
	head.begin_cap_mode = Line2D.LINE_CAP_ROUND
	head.end_cap_mode = Line2D.LINE_CAP_ROUND
	head.z_index = 1
	add_child(head)

	var curve = Curve.new()
	curve.add_point(Vector2(0.0, 0.45))
	curve.add_point(Vector2(0.4, 0.6))
	curve.add_point(Vector2(0.7, 0.85))
	curve.add_point(Vector2(1.0, 1.0))
	head.width_curve = curve

	head.add_point(_head_offset + Vector2(0, -head_length * 0.6))
	head.add_point(_head_offset + Vector2(0, head_length * 0.25))

func _create_racial_features() -> void:
	# Create a container for head features that will rotate with the head
	if head_features_node:
		head_features_node.queue_free()
	head_features_node = Node2D.new()
	head_features_node.name = "HeadFeatures"
	head_features_node.z_index = 1  # Same level as head, below hair (z=2)
	head_features_node.position = _head_offset
	add_child(head_features_node)

	for feature in head_features:
		match feature:
			"elf_ears":
				_create_elf_ears()
			"animal_ears":
				_create_animal_ears()
			"round_ears":
				_create_round_ears()
			"horse_ears":
				_create_horse_ears()

func _create_elf_ears() -> void:
	# Pointed ears extending outward and slightly backward from sides of head
	var ear_l = Line2D.new()
	ear_l.name = "ElfEarL"
	ear_l.width = 3.0
	ear_l.default_color = skin_color
	ear_l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_l.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_l)
	# Left ear: base at side of head, extends outward and backward
	ear_l.add_point(Vector2(-head_width * 0.45, 0))
	ear_l.add_point(Vector2(-head_width * 0.8, head_length * 0.15))

	var ear_r = Line2D.new()
	ear_r.name = "ElfEarR"
	ear_r.width = 3.0
	ear_r.default_color = skin_color
	ear_r.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_r.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_r)
	ear_r.add_point(Vector2(head_width * 0.45, 0))
	ear_r.add_point(Vector2(head_width * 0.8, head_length * 0.15))

func _create_animal_ears() -> void:
	# Triangular ears pointing upward from top of head (wolf, etc.)
	var ear_l = Line2D.new()
	ear_l.name = "AnimalEarL"
	ear_l.width = 4.0
	ear_l.default_color = skin_color
	ear_l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_l.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_l)
	ear_l.add_point(Vector2(-head_width * 0.35, -head_length * 0.1))
	ear_l.add_point(Vector2(-head_width * 0.55, -head_length * 0.45))

	var ear_r = Line2D.new()
	ear_r.name = "AnimalEarR"
	ear_r.width = 4.0
	ear_r.default_color = skin_color
	ear_r.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_r.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_r)
	ear_r.add_point(Vector2(head_width * 0.35, -head_length * 0.1))
	ear_r.add_point(Vector2(head_width * 0.55, -head_length * 0.45))

func _create_round_ears() -> void:
	# Small round ears on left/right of head (bear, rat)
	var ear_l = Line2D.new()
	ear_l.name = "RoundEarL"
	ear_l.width = 5.0
	ear_l.default_color = skin_color
	ear_l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_l.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_l)
	# Short line creates a round bump on each side
	ear_l.add_point(Vector2(-head_width * 0.4, -head_length * 0.15))
	ear_l.add_point(Vector2(-head_width * 0.5, -head_length * 0.25))

	var ear_r = Line2D.new()
	ear_r.name = "RoundEarR"
	ear_r.width = 5.0
	ear_r.default_color = skin_color
	ear_r.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_r.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_r)
	ear_r.add_point(Vector2(head_width * 0.4, -head_length * 0.15))
	ear_r.add_point(Vector2(head_width * 0.5, -head_length * 0.25))

func _create_horse_ears() -> void:
	# Small forward-pointing ears (horse)
	var ear_l = Line2D.new()
	ear_l.name = "HorseEarL"
	ear_l.width = 2.5
	ear_l.default_color = skin_color
	ear_l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_l.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_l)
	ear_l.add_point(Vector2(-head_width * 0.3, -head_length * 0.05))
	ear_l.add_point(Vector2(-head_width * 0.35, -head_length * 0.35))

	var ear_r = Line2D.new()
	ear_r.name = "HorseEarR"
	ear_r.width = 2.5
	ear_r.default_color = skin_color
	ear_r.begin_cap_mode = Line2D.LINE_CAP_ROUND
	ear_r.end_cap_mode = Line2D.LINE_CAP_ROUND
	head_features_node.add_child(ear_r)
	ear_r.add_point(Vector2(head_width * 0.3, -head_length * 0.05))
	ear_r.add_point(Vector2(head_width * 0.35, -head_length * 0.35))

func _create_hair() -> void:
	# Remove existing hair if any
	if hair:
		hair.queue_free()
		hair = null
	
	# Remove any additional hair components
	for child in get_children():
		if child.name.begins_with("Hair"):
			child.queue_free()
	
	if hair_style == HairStyle.NONE:
		return
	
	match hair_style:
		HairStyle.HORSESHOE:
			_create_horseshoe_hair()
		HairStyle.FULL:
			_create_full_hair()
		HairStyle.COMBOVER:
			_create_combover_hair()
		HairStyle.POMPADOUR:
			_create_pompadour_hair()
		HairStyle.BUZZCUT:
			_create_buzzcut_hair()
		HairStyle.MOHAWK:
			_create_mohawk_hair()
		HairStyle.LONG:
			_create_long_hair()
		HairStyle.BRAIDS:
			_create_braids_hair()
		HairStyle.BUN:
			_create_bun_hair()
		HairStyle.PIGTAILS:
			_create_pigtails_hair()
		HairStyle.MANE:
			_create_mane_hair()

func _create_horseshoe_hair() -> void:
	# Receding/balding - only back and sides visible, top of head exposed
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 4
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 0  # Behind head - intentionally shows bald top
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.1))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.4))

func _create_full_hair() -> void:
	# Full head of hair - covers the head from top-down view
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 6
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # ON TOP of head - hair covers the skull
	add_child(hair)
	# Covers most of head, leaving only the front face edge visible
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.15))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.45))

func _create_combover_hair() -> void:
	# Hair swept from one side to the other
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width * 0.7
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top of head
	add_child(hair)
	hair.add_point(_head_offset + Vector2(-head_width * 0.35, -head_length * 0.1))
	hair.add_point(_head_offset + Vector2(head_width * 0.2, -head_length * 0.25))
	hair.add_point(_head_offset + Vector2(head_width * 0.35, head_length * 0.1))

	# Back portion
	var hair_back = Line2D.new()
	hair_back.name = "HairBack"
	hair_back.width = head_width + 2
	hair_back.default_color = hair_color
	hair_back.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair_back.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair_back.z_index = 0  # Behind head
	add_child(hair_back)
	hair_back.add_point(_head_offset + Vector2(0, head_length * 0.1))
	hair_back.add_point(_head_offset + Vector2(0, head_length * 0.4))

func _create_pompadour_hair() -> void:
	# High volume at the front
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 8
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top of head
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.5))
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.2))

	# Back hair
	var hair_back = Line2D.new()
	hair_back.name = "HairBack"
	hair_back.width = head_width + 4
	hair_back.default_color = hair_color.darkened(0.1)
	hair_back.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair_back.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair_back.z_index = 2  # Also on top
	add_child(hair_back)
	hair_back.add_point(_head_offset + Vector2(0, -head_length * 0.15))
	hair_back.add_point(_head_offset + Vector2(0, head_length * 0.45))

func _create_buzzcut_hair() -> void:
	# Very short hair all over - slightly wider than head to show texture
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 2
	hair.default_color = hair_color.darkened(0.2)
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top of head
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.32))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.35))

func _create_mohawk_hair() -> void:
	# Narrow strip down the middle
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width * 0.35
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top of head
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.45))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.35))

func _create_long_hair() -> void:
	# Long hair extending past the back into shoulder area
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 4
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top of head
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.15))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.5))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.5 + 10))

func _create_braids_hair() -> void:
	# Two braids along left and right sides
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width * 0.3
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top
	add_child(hair)
	hair.add_point(_head_offset + Vector2(-head_width * 0.35, -head_length * 0.1))
	hair.add_point(_head_offset + Vector2(-head_width * 0.4, head_length * 0.3))
	hair.add_point(_head_offset + Vector2(-head_width * 0.35, head_length * 0.5 + 4))

	var hair_right = Line2D.new()
	hair_right.name = "HairBraidR"
	hair_right.width = head_width * 0.3
	hair_right.default_color = hair_color
	hair_right.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair_right.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair_right.z_index = 2
	add_child(hair_right)
	hair_right.add_point(_head_offset + Vector2(head_width * 0.35, -head_length * 0.1))
	hair_right.add_point(_head_offset + Vector2(head_width * 0.4, head_length * 0.3))
	hair_right.add_point(_head_offset + Vector2(head_width * 0.35, head_length * 0.5 + 4))

func _create_bun_hair() -> void:
	# Hair covering back half of head + bun blob at back
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 2
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.1))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.25))

	var bun = Line2D.new()
	bun.name = "HairBun"
	bun.width = head_width * 0.6
	bun.default_color = hair_color.darkened(0.05)
	bun.begin_cap_mode = Line2D.LINE_CAP_ROUND
	bun.end_cap_mode = Line2D.LINE_CAP_ROUND
	bun.z_index = 2
	add_child(bun)
	bun.add_point(_head_offset + Vector2(0, head_length * 0.3))
	bun.add_point(_head_offset + Vector2(0, head_length * 0.45))

func _create_pigtails_hair() -> void:
	# Main hair on top + two side bunches
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width + 2
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top
	add_child(hair)
	hair.add_point(_head_offset + Vector2(0, -head_length * 0.25))
	hair.add_point(_head_offset + Vector2(0, head_length * 0.15))

	var pigtail_l = Line2D.new()
	pigtail_l.name = "HairPigtailL"
	pigtail_l.width = head_width * 0.35
	pigtail_l.default_color = hair_color
	pigtail_l.begin_cap_mode = Line2D.LINE_CAP_ROUND
	pigtail_l.end_cap_mode = Line2D.LINE_CAP_ROUND
	pigtail_l.z_index = 2
	add_child(pigtail_l)
	pigtail_l.add_point(_head_offset + Vector2(-head_width * 0.4, -head_length * 0.05))
	pigtail_l.add_point(_head_offset + Vector2(-head_width * 0.6, head_length * 0.15))

	var pigtail_r = Line2D.new()
	pigtail_r.name = "HairPigtailR"
	pigtail_r.width = head_width * 0.35
	pigtail_r.default_color = hair_color
	pigtail_r.begin_cap_mode = Line2D.LINE_CAP_ROUND
	pigtail_r.end_cap_mode = Line2D.LINE_CAP_ROUND
	pigtail_r.z_index = 2
	add_child(pigtail_r)
	pigtail_r.add_point(_head_offset + Vector2(head_width * 0.4, -head_length * 0.05))
	pigtail_r.add_point(_head_offset + Vector2(head_width * 0.6, head_length * 0.15))

func _create_mane_hair() -> void:
	# Mane running along spine for quadrupeds
	hair = Line2D.new()
	hair.name = "Hair"
	hair.width = head_width * 0.3
	hair.default_color = hair_color
	hair.begin_cap_mode = Line2D.LINE_CAP_ROUND
	hair.end_cap_mode = Line2D.LINE_CAP_ROUND
	hair.z_index = 2  # On top of body
	add_child(hair)
	# From back of head along the spine
	hair.add_point(_head_offset + Vector2(0, head_length * 0.2))
	hair.add_point(Vector2(0, 0))  # Mid-body (absolute, not head-relative)
	hair.add_point(Vector2(0, body_length * 0.2))

# Add this to your _update_colors function if you have one, or create it
func _update_hair_colors() -> void:
	if hair:
		if hair_style == HairStyle.BUZZCUT:
			hair.default_color = hair_color.darkened(0.2)
		else:
			hair.default_color = hair_color

	# Update any secondary hair components
	for child in get_children():
		if child is Line2D and child.name.begins_with("Hair") and child != hair:
			if child.name == "HairBack" and hair_style == HairStyle.POMPADOUR:
				child.default_color = hair_color.darkened(0.1)
			elif child.name == "HairBun":
				child.default_color = hair_color.darkened(0.05)
			else:
				child.default_color = hair_color
func _create_leg(leg_name: String) -> Line2D:
	var leg = Line2D.new()
	leg.name = leg_name
	leg.default_color = skin_color
	leg.begin_cap_mode = Line2D.LINE_CAP_ROUND
	leg.end_cap_mode = Line2D.LINE_CAP_ROUND
	leg.width = leg_width
	
	# Initial leg position (will be updated by animation)
	# Legs extend backward from the body (positive Y)
	var is_left = leg_name == "LeftLeg"
	var x_offset = -leg_spacing if is_left else leg_spacing
	leg.add_point(Vector2(x_offset, shoulder_y_offset + 2))  # Hip
	leg.add_point(Vector2(x_offset, shoulder_y_offset + 2 + leg_length))  # Foot
	
	return leg

func _create_arm(arm_name: String) -> Line2D:
	var arm = Line2D.new()
	arm.name = arm_name
	arm.default_color = skin_color
	arm.begin_cap_mode = Line2D.LINE_CAP_ROUND
	arm.end_cap_mode = Line2D.LINE_CAP_ROUND
	
	# Create width curve for arm (thicker at shoulder, thinner at hand)
	var curve = Curve.new()
	curve.add_point(Vector2(0.0, 1.0))    # Shoulder: full width
	curve.add_point(Vector2(0.4, 0.85))   # Upper arm
	curve.add_point(Vector2(0.6, 0.7))    # Forearm
	curve.add_point(Vector2(1.0, 0.5))    # Hand: half width
	arm.width_curve = curve
	arm.width = 7.0*Globals.default_body_scale  # Smaller for top-down view
	
	return arm

func _initialize_arms() -> void:
	# Skip arm initialization for armless quadrupeds
	if body_type == BodyType.QUADRUPED and not has_arms:
		return

	# Initialize joint arrays
	left_arm_joints.clear()
	right_arm_joints.clear()

	# For centaur-type quadrupeds, shoulders are at the front of the body
	var shoulder_base_y = -body_length * 0.35 if (body_type == BodyType.QUADRUPED and has_arms) else shoulder_y_offset

	# Scale arm segments for quadrupeds (arms should be proportional to body, not full humanoid size)
	var seg_lengths = ARM_SEGMENT_LENGTHS
	if body_type == BodyType.QUADRUPED and has_arms:
		var arm_scale = 0.5  # Centaur arms are smaller relative to horse body
		seg_lengths = ARM_SEGMENT_LENGTHS.map(func(l): return l * arm_scale)

	# Shoulders are at the BACK of the body (positive Y = behind)
	# Left arm extends to the LEFT (negative X)
	var left_shoulder = Vector2(-body_width / 2, shoulder_base_y)
	left_arm_joints.append(left_shoulder)
	var pos = left_shoulder
	for length in seg_lengths:
		pos += Vector2(-length, 0)  # Extend left
		left_arm_joints.append(pos)
	left_arm_target = left_arm_joints[-1]
	
	# Right arm extends to the RIGHT (positive X)
	var right_shoulder = Vector2(body_width / 2, shoulder_base_y)
	right_arm_joints.append(right_shoulder)
	pos = right_shoulder
	for length in seg_lengths:
		pos += Vector2(length, 0)  # Extend right
		right_arm_joints.append(pos)
	right_arm_target = right_arm_joints[-1]
	
	_update_arm_visuals()

func _update_colors() -> void:
	if body:
		body.default_color = skin_color
	if head:
		head.default_color = skin_color
	if hair:
		hair.default_color = hair_color
	if left_arm:
		left_arm.default_color = skin_color
	if right_arm:
		right_arm.default_color = skin_color
	if left_leg:
		left_leg.default_color = skin_color
	if right_leg:
		right_leg.default_color = skin_color
	if front_left_leg:
		front_left_leg.default_color = skin_color
	if front_right_leg:
		front_right_leg.default_color = skin_color
	if tail:
		tail.default_color = skin_color
	# Update snout color if present
	var snout = get_node_or_null("Snout")
	if snout:
		snout.default_color = skin_color.darkened(0.05)
	# Update head features (ears) color
	if head_features_node:
		for child in head_features_node.get_children():
			if child is Line2D and not child.name.begins_with("Tusk"):
				child.default_color = skin_color
	# Update body part sprite tints
	if body_part_sprites:
		body_part_sprites.set_skin_color(skin_color)
	if skeletal_rig:
		skeletal_rig.set_skin_color(skin_color)

# ===== BODY PART SPRITE OVERLAY SYSTEM =====

func _setup_body_part_sprites() -> void:
	"""Create and configure body part sprite overlays from body_sprite_data.
	Prefers a packaged CharacterRig (body.rig_scene); then the manifest-driven
	SkeletalBodyRig when a body_manifest.json sits next to the part sprites;
	otherwise falls back to legacy BodyPartSprites."""
	# Option C: packaged auto-rig scene wins over both older paths.
	if rig_scene_path != "" and _setup_character_rig():
		if _rig2 != null or _rig2_enabled():
			_rig2_attach()
		return
	if body_sprite_data == null or body_sprite_data.is_empty():
		return  # rig-only race whose scene failed to load: keep procedural body
	# Everything below is an OLDER body system (no fitted garments, flat armor
	# icons). Legitimate only for a race with no rig art yet — say so, because
	# in a crowd it reads as a random art glitch (the launch map's "tan
	# gentleman" was a halfling on Male Human part sprites, 2026-11-12).
	if body_type == BodyType.BIPEDAL and race_id != "":
		push_warning("[ProceduralCharacter] race '%s' has no usable rig_scene — LEGACY body-part sprites (%s)" % [race_id, Name])
	var head_path: String = body_sprite_data.get("head", "")
	if head_path != "" and SkeletalBodyRig.has_manifest(head_path):
		_setup_skeletal_rig(head_path)
		return

	# Remove old sprites if any
	if body_part_sprites:
		remove_child(body_part_sprites)
		body_part_sprites.queue_free()
		body_part_sprites = null

	body_part_sprites = BodyPartSprites.new()
	body_part_sprites.name = "BodyPartSprites"
	add_child(body_part_sprites)

	# Load textures from data
	body_part_sprites.load_sprites(body_sprite_data)

	# Scale sprites to match character dimensions
	body_part_sprites.auto_scale_sprites(self)

	# Position static parts initially
	# For bipedals, shift the head sprite back toward the neck area of the torso.
	# _head_offset is Vector2.ZERO for bipedals, but the torso center is at
	# shoulder_y_offset — the head needs to sit at the neck, roughly 85% of
	# the way from origin to torso center. Add an extra push-back proportional
	# to how much larger the head is than the baseline (24), so races with
	# larger heads (elves, draconians) don't stick out too far forward.
	var sprite_head_offset = _head_offset
	if body_type == BodyType.BIPEDAL:
		var baseline_head_length: float = 24.0
		var head_size_compensation: float = max(0.0, head_length - baseline_head_length) * 0.5
		sprite_head_offset = _head_offset + Vector2(0, shoulder_y_offset * 0.85 + head_size_compensation)
	# Quadruped heads: keep the default offset — the push-forward adjustment
	# separated heads from bodies because the sprite body doesn't actually
	# extend to its full scaled edge (transparent padding in sprites).
	body_part_sprites.update_head(sprite_head_offset)
	body_part_sprites.update_torso(shoulder_y_offset)

	# Apply skin color tint
	body_part_sprites.set_skin_color(skin_color)

	# Hide procedural Line2D geometry (animation still runs)
	_set_procedural_geometry_visible(false)
	use_sprite_overlays = true

func _setup_skeletal_rig(head_path: String) -> void:
	"""Manifest-driven rig path (Option B). Builds head/torso/arms from
	body_manifest.json so proportions are preserved and joints connect gap-free.
	Legs stay procedural. Uniform scale comes from race body_scale when set, else
	is auto-derived so the art's shoulder span matches the character's body_width."""
	# Tear down any prior overlay of either kind.
	if body_part_sprites:
		remove_child(body_part_sprites)
		body_part_sprites.queue_free()
		body_part_sprites = null
	if skeletal_rig:
		remove_child(skeletal_rig)
		skeletal_rig.queue_free()
		skeletal_rig = null

	skeletal_rig = SkeletalBodyRig.new()
	skeletal_rig.name = "SkeletalBodyRig"
	add_child(skeletal_rig)

	if not skeletal_rig.load_manifest(SkeletalBodyRig.manifest_path_for(head_path)):
		# Manifest unreadable — abandon rig, leave procedural geometry visible.
		remove_child(skeletal_rig)
		skeletal_rig.queue_free()
		skeletal_rig = null
		push_warning("[ProceduralCharacter] body_manifest.json failed to load; using procedural body")
		return

	# Uniform render scale: explicit race body_scale wins; otherwise derive it so
	# the art's shoulder-to-shoulder span equals body_width (auto, no hand tuning).
	var bs = get("body_scale")
	var scale_val: float
	if bs != null and float(bs) > 0.0:
		scale_val = float(bs)
	else:
		var unit: float = skeletal_rig.get_unit_px()
		scale_val = (body_width / unit) if unit > 0.0 else 0.065
	skeletal_rig.render_scale = scale_val

	skeletal_rig.shoulder_y = shoulder_y_offset
	skeletal_rig.build(body_sprite_data.get("leg", ""))
	skeletal_rig.set_skin_color(skin_color)

	# Hide procedural Line2D geometry (animation still runs to drive the rig).
	_set_procedural_geometry_visible(false)
	use_skeletal_rig = true
	use_sprite_overlays = true

func _setup_character_rig() -> bool:
	"""Auto-rig path (Option C): instantiate a packaged CharacterRig mesh scene as
	the character's visual. The CharacterRig owns an internal AnimationPlayer, so
	— unlike SkeletalBodyRig — we do NOT push per-frame joints into it; the
	per-frame legacy posing chain is skipped for rig characters (see _process),
	and we feed it only set_moving()/play_action(). Returns false to fall back to
	the legacy paths if the scene can't be loaded."""
	if not ResourceLoader.exists(rig_scene_path):
		push_error("[ProceduralCharacter] rig_scene not found: " + rig_scene_path)
		return false
	var scn: PackedScene = load(rig_scene_path)
	if scn == null:
		push_error("[ProceduralCharacter] rig_scene failed to load: " + rig_scene_path)
		return false
	# Tear down any prior overlay of any kind.
	if body_part_sprites:
		remove_child(body_part_sprites); body_part_sprites.queue_free(); body_part_sprites = null
	if skeletal_rig:
		remove_child(skeletal_rig); skeletal_rig.queue_free(); skeletal_rig = null
	if character_rig:
		remove_child(character_rig); character_rig.queue_free(); character_rig = null
	_rig_grip_r = null
	_rig_grip_l = null
	_rig_finger_reach = 0.0

	character_rig = scn.instantiate() as Node2D
	if character_rig == null:
		push_warning("[ProceduralCharacter] rig_scene root is not a Node2D: " + rig_scene_path)
		return false
	character_rig.name = "CharacterRig"
	add_child(character_rig)

	# Uniform scale: explicit race body.rig_scale wins; else a measured default
	# (TODO: publish the rig's shoulder span so this auto-derives from body_width).
	var s: float = rig_scale if rig_scale > 0.0 else RIG_DEFAULT_SCALE
	character_rig.scale = Vector2(s, s)
	# ONE facing offset — parent (CharacterBody2D) rotation carries live facing.
	character_rig.rotation = RIG_FACING_OFFSET
	# Center the rig's visual centroid on the host origin.
	var center: Vector2 = character_rig.get_meta("center") if character_rig.has_meta("center") else Vector2.ZERO
	character_rig.position = -(center * s).rotated(RIG_FACING_OFFSET)

	# Front-facing art: default to facing SOUTH so it reads upright at rest instead
	# of inverted at rotation 0 (forward = UP.rotated(rotation) → south at PI).
	target_rotation = PI
	rotation = PI

	# Hide the legacy Line2D geometry (the rig self-animates; no push needed).
	_set_procedural_geometry_visible(false)
	use_sprite_overlays = true
	use_skeletal_rig = false
	_rig_last_moving = false
	# Weapon anchors: every exported rig ships grip_l/grip_r Node2Ds on the hand
	# bones (origin = the WRIST->HAND joint, +X = blade direction). Generalized equipping
	# parents nothing — the hand holders just follow these each frame, so ANY
	# TFA weapon works on ANY rigged race with no baking.
	_rig_grip_r = character_rig.get_node_or_null("Rig/Skeleton2D/root/upperarm_r/forearm_r/hand_r/grip_r")
	_rig_grip_l = character_rig.get_node_or_null("Rig/Skeleton2D/root/upperarm_l/forearm_l/hand_l/grip_l")
	# How much drawn hand overlaps anything held at that anchor. grip_*.position is
	# the wrist->hand vector in rig-local px (its parent bone sits on the wrist, and
	# no bone in that chain carries a scale, so `* s` is exact), and the fingers run
	# on ~HAND_FINGER_REACH x further -- this is the world-space length of fist that
	# hides a held weapon. Fed to _held_item_clearance.
	_rig_finger_reach = 0.0
	if _rig_grip_r != null:
		_rig_finger_reach = _rig_grip_r.position.length() * s * HAND_FINGER_REACH
	elif _rig_grip_l != null:
		_rig_finger_reach = _rig_grip_l.position.length() * s * HAND_FINGER_REACH
	# Fitted wearables for armor equipped before this (re)build.
	_rig_apply_wearables()
	if character_rig.has_method("set_moving"):
		character_rig.set_moving(is_moving)
	return true

func _sync_character_rig() -> void:
	"""Per-frame bridge for rig characters: push locomotion STATE (not joints).
	set_moving is called only on change so the base idle/walk clip isn't restarted
	every frame. Facing is carried by the parent node rotation (single authority)."""
	if character_rig == null:
		return
	if _rig2 != null:
		_rig2_tick()
	if is_moving != _rig_last_moving:
		_rig_last_moving = is_moving
		if character_rig.has_method("set_moving"):
			character_rig.set_moving(is_moving)
	# Live IK tracking: while an arm is aim-posed (clipless attack / cast),
	# re-aim it every frame so it follows a moving target.
	if _rig_ik_hand != "":
		rig_aim(_rig_ik_hand, _rig_aim_fallback_point())
	# Generalized equipping: the legacy weapon holders ride the rig's grip
	# anchors, so the equipped WeaponShape (visuals + melee hitbox, unchanged)
	# follows the animated/IK-posed hand.
	_queue_rig_holder_sync()

# --- rig2: the new rig, drawn INSTEAD of character_rig while the rig2 flag is on ---
# Opt-in (docs/rig2_in_game_testing.md 0.2). The bridge is a sibling that draws the
# body. While it is the picture, the weapon HOLDERS ride its hands (_rig_sync_holders
# -> Rig2Bridge.place_holders; Option A of docs/rigging_rewrite.md 3.6): the hit areas,
# weapon tip and projectile origin are where the weapon is drawn, at Items.json
# grip_position, with no outward push. Character melee is MeleeReach and does not read
# the hands. The old rig is still built and still gets every call it always got; it is
# stopped (process DISABLED) while the new rig is the picture and places both holders,
# and runs again, advanced by the time it stood, when the picture flips back to it (an
# item with no pack). Nothing below runs with the flag off: _rig2 stays null and
# _rig2_on false.
# NOTHING HERE NAMES A rig2 CLASS: with the flag off no script under Characters/rig2 is
# ever loaded, so an error in one of them cannot break a character. The bridge script
# is load()ed on first use with the flag on; if it does not load, the old rig stays.
var _rig2: Node2D = null         # a Rig2Bridge (Characters/rig2/rig2_bridge.gd), untyped on purpose
var _rig2_on: bool = false       # the new rig is the one on screen
var _rig2_ik: bool = false       # an arm aim was forwarded to it
var _rig2_cast_owned: bool = false  # the new rig animates this cast itself (Rig2Bridge.cast_pick_for): no arm IK forwarded
var _rig2_old_still: float = 0.0  # game seconds the hidden old rig has been stopped
var _rig2_old_frame: int = -1     # the frame _rig2_old_still was last counted
const _RIG2_SCRIPT: String = "res://Characters/rig2/rig2_bridge.gd"
static var _rig2_gd: GDScript = null
static var _rig2_gd_tried: bool = false

## Rig2Bridge.enabled() without loading Rig2Bridge; keep the two alike. `-- --no-rig2`
## (or `--rig2=0`) beats everything; then the test switch (Rig2Bridge.force_enabled,
## mirrored into Engine meta "rig2_force_enabled"), ProjectSettings "rig2/enabled", or
## `-- --rig2` among the user arguments. The last switch on the command line wins.
static func _rig2_enabled() -> bool:
	var said: int = -1
	for raw: String in OS.get_cmdline_user_args():
		var a: String = raw.strip_edges()
		if a == "--rig2":
			said = 1
		elif a == "--no-rig2":
			said = 0
		elif a.begins_with("--rig2="):
			var v: String = a.substr(7).to_lower()
			if v in ["1", "true", "on", "yes"]:
				said = 1
			elif v in ["0", "false", "off", "no"]:
				said = 0
	if said == 0:
		return false
	if bool(Engine.get_meta(&"rig2_force_enabled", false)):
		return true
	if bool(ProjectSettings.get_setting("rig2/enabled", false)):
		return true
	return said == 1

## The bridge script, loaded on first use (only ever called with the flag on). Null
## when it, or anything it needs, does not compile: the character keeps the old rig.
static func _rig2_script() -> GDScript:
	if not _rig2_gd_tried:
		_rig2_gd_tried = true
		var gd: GDScript = load(_RIG2_SCRIPT) as GDScript
		if gd != null and gd.can_instantiate():
			_rig2_gd = gd
		else:
			push_warning("rig2: %s did not load; characters keep the old rig" % _RIG2_SCRIPT)
	return _rig2_gd

func _rig2_drop() -> void:
	_rig2_old_run(true)
	if is_instance_valid(_rig2):
		_rig2.release_weapons()
		if _rig2.get_parent() == self:
			remove_child(_rig2)
		_rig2.queue_free()
	_rig2 = null
	_rig2_on = false
	_rig2_ik = false

## Switch the bridge off but keep it, for _rig2_attach to take over again if the
## character still needs the same pack (Rig2Bridge.refit). Parked, it is hidden, does
## not process and holds no weapon sprite.
## Called by rebuild_visuals AFTER the old rig was freed and character_rig set to null:
## there is then no old rig to hand the "is drawn" state back to, and none is needed
## (the rebuilt old rig starts shown, and _rig2_tick hides it again if the new rig
## takes over). The hand-back below only does something for a caller that parks with
## the old rig still in place (tests/rig2_bench times park + attach that way). If the
## rebuild ends with no character_rig at all, rebuild_visuals drops the parked bridge.
func _rig2_park() -> void:
	if not is_instance_valid(_rig2) or not _rig2_enabled():
		_rig2_drop()
		return
	_rig2_old_run(true)
	_rig2.release_weapons()
	_rig2.clear_arm_ik()
	if _rig2_on and character_rig != null and is_instance_valid(character_rig):
		character_rig.visible = _rig2.visible   # not from rebuild_visuals (see above)
	_rig2.visible = false
	_rig2.set_active(false)
	_rig2_on = false
	_rig2_ik = false

func _rig2_attach() -> void:
	# after _setup_character_rig built the old rig. The old rig stays as it is.
	var gd: GDScript = null
	if character_rig != null and _rig2_enabled():
		gd = _rig2_script()
	if gd == null:
		_rig2_drop()
		return
	# Built whenever the race has a pack; an item with no pack only decides which
	# rig is SHOWN (_rig2_tick), so taking it off brings the new rig back.
	var strict: bool = bool(gd.get("strict_items"))
	gd.set("strict_items", false)
	if is_instance_valid(_rig2) and _rig2.get_parent() == self and bool(_rig2.call("refit", self)):
		pass      # same pack: kept, re-dressed (no rebuild of its nodes)
	else:
		_rig2_drop()
		_rig2 = gd.call("create", self)
		if _rig2 != null:
			_rig2.name = "Rig2Bridge"
			add_child(_rig2)
	gd.set("strict_items", strict)
	if _rig2 == null:
		return
	_rig2_on = false
	_rig2_ik = false
	_rig2.visible = false
	_rig2.set_active(false)          # not the picture until _rig2_tick says so
	_rig2.set("auto_lod", true)      # in the game: idle at a lower rate, nothing out of view
	_rig2.set("drives_holders", true)  # the weapon holders ride the new rig's hands (Option A)
	move_child(_rig2, character_rig.get_index() + 1)
	_rig2_tick()
	if not is_alive():
		_rig2_corpse()   # a rebuilt corpse keeps its body, at the death clip's last pose

## rig2, VISUAL ONLY (flag on; docs/design/rig2_animation.md 6.4): the new rig draws the
## corpse instead of the tombstone. Called from _enter_corpse_state after the marker was
## created and shown, so the marker still exists and nothing about the death is delayed
## or skipped; the bridge only plays its death clip (or, for a corpse restored without
## character_died, snaps to the last pose) and the marker is hidden while it does.
func _rig2_corpse() -> void:
	if not _rig2_on or not is_instance_valid(_rig2):
		return
	if bool(_rig2.call("take_corpse", self)) and _death_marker != null and is_instance_valid(_death_marker):
		_death_marker.visible = false

func _rig2_tick() -> void:
	# poll: death and equipment only (cheap; a corpse costs one is_alive call).
	var on: bool = _rig2.poll(self)
	if on != _rig2_on:
		_rig2_on = on
		# Hand the "is this character drawn" state across; death hides both. The
		# old rig is never stopped, so mid-attack it is already in the right pose.
		if on:
			_rig2.visible = character_rig.visible
			character_rig.visible = false
		else:
			character_rig.visible = _rig2.visible
			_rig2.visible = false
		_rig2.set_active(on)         # off: no posing, no _process, weapon sprites put back
	# Arm IK is forwarded only where the new rig has no clip of its own for the
	# attack (the old rig may lack a clip the new one has), nor for a cast it
	# animates (or an item's free cast, which it leaves alone): _rig2_cast_owned.
	if on and _rig_ik_hand != "" and not (_rig_ik_owner == "attack" and _rig2.attack_clip(self) != "") \
			and not (_rig_ik_owner == "cast" and _rig2_cast_owned):
		_rig2.set_arm_ik(_rig_ik_hand, _rig_aim_fallback_point())
		_rig2_ik = true
	elif _rig2_ik:
		_rig2.clear_arm_ik()
		_rig2_ik = false
	# nothing reads the hidden old rig's pose while the new rig is the picture and
	# places both holders: stop it (cost), and run it again when it is needed
	_rig2_old_run(not (on and bool(_rig2.holds_both(self))))

## Run (true) or stop (false) the old rig while the new rig stands in for it. Stopped,
## its AnimationPlayer and IK stand still (it is hidden; the new rig places the
## holders). Run again, it is first advanced by the game time it stood still, so a
## picture that flips back to it in the middle of an attack shows the swing in phase.
func _rig2_old_run(run: bool) -> void:
	if character_rig == null or not is_instance_valid(character_rig):
		_rig2_old_still = 0.0
		return
	var stopped: bool = character_rig.process_mode == Node.PROCESS_MODE_DISABLED
	if not run:
		if not stopped:
			character_rig.process_mode = Node.PROCESS_MODE_DISABLED
			_rig2_old_still = 0.0
			_rig2_old_frame = Engine.get_process_frames()
		elif _rig2_old_frame != Engine.get_process_frames():
			_rig2_old_frame = Engine.get_process_frames()
			if not get_tree().paused:
				_rig2_old_still += get_process_delta_time()
		return
	if stopped:
		character_rig.process_mode = Node.PROCESS_MODE_INHERIT
		var ap: AnimationPlayer = character_rig.get_node_or_null("AnimationPlayer") as AnimationPlayer
		if ap != null and ap.is_playing() and _rig2_old_still > 0.0:
			ap.advance(_rig2_old_still)
		_rig2_old_still = 0.0

# --- Attack aim target (world) -----------------------------------------------
# Set by callers right before attack()/cast — mirrors the target_rotation
# pattern (AI passes its live target node; player/queue pass a world point).
# Consumed by the rig IK fallback pose and target-aware ranged fire; cleared
# when the attack/cast ends. Legacy (non-rig) characters simply ignore it.
var attack_aim_node: Node2D = null      # live target (tracks movement)
var attack_aim_point = null             # Vector2 world point, or null
var _rig_ik_hand := ""                  # "l"/"r" while a rig arm is IK-aiming
var _rig_ik_owner := ""                 # "attack"/"cast" — who armed the hold

# Damage types with no baked rig clip: aim the attacking arm at the target via
# IK instead of faking an unrelated pose (pistol used to play bow_draw; thrown
# flasks a sword swing).
const RIG_IK_FALLBACK_TYPES := ["ranged_bullet", "acid", "electric", "cold", "radiant", "poison"]

func set_attack_aim(point = null, node: Node2D = null) -> void:
	attack_aim_point = point
	attack_aim_node = node

func get_attack_aim_point():
	# Live node wins (tracks movement); then the stashed point; null if neither.
	# A dead target falls through to the stashed point rather than steering the
	# shot onto a corpse — corpses stay in the scene, so is_instance_valid alone
	# would keep aiming at one. Mirrors AbilityManager._anchored_position.
	if attack_aim_node != null and is_instance_valid(attack_aim_node):
		if not (attack_aim_node.has_method("is_alive") and not attack_aim_node.is_alive()):
			return attack_aim_node.global_position
	return attack_aim_point

func _rig_aim_fallback_point() -> Vector2:
	var p = get_attack_aim_point()
	if p != null:
		return p
	# No explicit target: aim along current facing at roughly arm's reach.
	return global_position + Vector2.UP.rotated(rotation) * 120.0

func _rig_ik_set(side: String, owner: String) -> void:
	# Arm an IK hold. If the OTHER arm is still held (a cast starting mid
	# off-hand attack), release it first so no arm is ever left pinned to a
	# stale world point.
	if _rig_ik_hand != "" and _rig_ik_hand != side:
		rig_aim(_rig_ik_hand, null)
	_rig2_cast_owned = false
	_rig_ik_hand = side
	_rig_ik_owner = owner
	rig_aim(side, _rig_aim_fallback_point())

func _rig_ik_release(owner: String = "") -> void:
	# Release an IK hold — but only for its owner: cast_failed/cast_completed
	# fire for casts that never armed IK (instant potions, precondition
	# failures, projectile impacts seconds later) and must not drop a live
	# attack's arm or its aim stash. "" forces the release.
	if owner != "" and _rig_ik_owner != owner:
		return
	if _rig_ik_hand != "":
		rig_aim(_rig_ik_hand, null)
		_rig_ik_hand = ""
	_rig_ik_owner = ""
	_rig2_cast_owned = false
	attack_aim_point = null
	attack_aim_node = null

func _rig_play_attack(damage_type: String, hand: String) -> void:
	"""Cosmetic overlay: map a TFA attack to a CharacterRig one-shot clip. Timing
	(hit frames, projectile spawn) still belongs to AttackAnimator — the clip only
	needs to visually overlap the swing window. Damage types with no fitting clip
	fall back to the 2-bone arm IK: the attacking arm aims at the current attack
	target (live-tracked in _sync_character_rig) until attack_finished releases it."""
	if character_rig == null or not character_rig.has_method("play_action"):
		return
	var side := "right" if hand == "Main" else "left"
	var action := "swing_" + side
	match damage_type:
		"piercing":
			action = "thrust"
		"ranged_arrow":
			action = "bow_draw"
	var avail: PackedStringArray = character_rig.actions() if character_rig.has_method("actions") else PackedStringArray()
	var clipless: bool = damage_type in RIG_IK_FALLBACK_TYPES or action not in avail
	if clipless and character_rig.has_method("set_arm_ik"):
		_rig_ik_set("r" if hand == "Main" else "l", "attack")
		return
	if action not in avail:
		action = ("swing_" + side) if ("swing_" + side) in avail \
			else (avail[0] if avail.size() > 0 else "")
	if action == "":
		return  # rig has no action clips at all — never wedge the base loop
	# Time-scale the clip to the REAL attack window (dex/weight-scaled), so the
	# swing peaks inside the hitbox-monitoring window for every weapon speed.
	var dur := 0.0
	if attack_animator:
		dur = attack_animator.windup_duration + attack_animator.strike_duration 			+ attack_animator.recovery_duration
	character_rig.play_action(action, dur)
	_rig2_old_still = 0.0   # rig2: a stopped old rig's clip starts now; _rig2_old_run advances it from here

func rig_aim(side: String, target_global) -> void:
	# Drive the CharacterRig's 2-bone arm IK toward a WORLD target (Vector2), or
	# pass null to release that arm back to its animation. No-op for legacy
	# characters. Use for target-aware reach and as a fallback pose for actions
	# with no baked clip (firearms, cast). side is "l" or "r".
	if character_rig and character_rig.has_method("set_arm_ik"):
		character_rig.set_arm_ik(side, target_global)

func rig_aim_clear() -> void:
	if character_rig and character_rig.has_method("clear_arm_ik"):
		character_rig.clear_arm_ik()

func _set_procedural_geometry_visible(is_visible: bool) -> void:
	"""Show or hide the procedural Line2D geometry.
	When hidden, animations still run to compute positions for sprite overlays."""
	if body: body.visible = is_visible
	if head: head.visible = is_visible
	if hair: hair.visible = is_visible
	if left_arm: left_arm.visible = is_visible
	if right_arm: right_arm.visible = is_visible
	if left_leg: left_leg.visible = is_visible
	if right_leg: right_leg.visible = is_visible
	if front_left_leg: front_left_leg.visible = is_visible
	if front_right_leg: front_right_leg.visible = is_visible
	if tail: tail.visible = is_visible
	# Hide racial features (tusks, ears, snout) — they'd be part of head sprite
	if head_features_node: head_features_node.visible = is_visible
	var snout = get_node_or_null("Snout")
	if snout: snout.visible = is_visible
	var tusk_l = get_node_or_null("TuskL")
	if tusk_l: tusk_l.visible = is_visible
	var tusk_r = get_node_or_null("TuskR")
	if tusk_r: tusk_r.visible = is_visible
	# Hide additional hair nodes created by multi-part hair styles
	# (COMBOVER→HairBack, POMPADOUR→HairBack, BRAIDS→HairBraidR,
	#  BUN→HairBun, PIGTAILS→HairPigtailL/R, etc.)
	for child in get_children():
		if child is Line2D and child.name.begins_with("Hair"):
			child.visible = is_visible

func set_body_sprites(data: Dictionary) -> void:
	"""Public API: Set body part sprite data and rebuild visuals."""
	body_sprite_data = data
	rebuild_visuals()

func set_sprite_overlays_enabled(enabled: bool) -> void:
	"""Toggle between sprite overlays (rig or legacy) and procedural Line2D geometry."""
	if enabled and body_sprite_data and not body_sprite_data.is_empty():
		if not body_part_sprites and not skeletal_rig:
			_setup_body_part_sprites()
		else:
			if body_part_sprites:
				body_part_sprites.set_all_visible(true)
			if skeletal_rig:
				skeletal_rig.set_all_visible(true)
			_set_procedural_geometry_visible(false)
		use_sprite_overlays = true
	else:
		if body_part_sprites:
			body_part_sprites.set_all_visible(false)
		if skeletal_rig:
			skeletal_rig.set_all_visible(false)
		_set_procedural_geometry_visible(true)
		use_sprite_overlays = false
		use_skeletal_rig = false

func _process(delta: float) -> void:
	_handle_input()
	_update_hover_cursor()
	_keep_alertness_indicator_upright()
	if _reveal_window_open:
		_tick_reveal_window()   # Shrouded back after an attack's reveal
	# A plan whose character is stunned, frozen or apathetic is paused, and
	# resumes when they can act again; knocked out, set fleeing or compelled,
	# it is dropped. Either way at once, with a notice, before the action queue
	# (a child, processed after us) can start its next step. Ahead of the
	# forced movement below, so a drop's is_moving = false can't cancel the
	# flee step that same frame starts.
	if not PauseManager.is_paused and (has_player_orders() or _plan_paused_by != ""):
		_update_plan_pause()
		_plan_track_lost_target()   # a step under way stops homing on a lost target
	# Condition-driven forced movement (applies to all characters, not just AI)
	if not PauseManager.is_paused and is_player_controlled:
		_process_condition_movement_overrides(delta)
	if not PauseManager.is_paused:
		# Airborne: the tile under the lerped mid-arc position is meaningless
		# (it may be an INF wall or the unroofed landing before we've landed).
		# _end_jump/_end_fall refresh explicitly on touchdown.
		if not _jump_active and not _fall_active:
			_refresh_elevation()
		handle_visual_shake(delta)
		_update_movement(delta)
		if character_rig != null:
			# Rig characters self-animate: skip the ENTIRE legacy per-part posing
			# chain (the single facing/pose authority) and push only locomotion state.
			_sync_character_rig()
		else:
			_update_leg_animation(delta)
			_update_body_rotation()
			_update_arm_ik()
			_update_arm_visuals()
			_update_weapon_position()
		_update_severed_limb_visuals()
		# MP regeneration (only when not stunned)
		if true: # make stun alter mp_regen_timer
			mp_regen_timer += delta
			if mp_regen_timer >= mp_regen_interval:
				mp_regen_timer -= mp_regen_interval
				MP = min(MP + mp_regen_amount, max_MP)
		_tick_school_resources(delta)
		if not active_concentrations.is_empty():
			_tick_concentration()
		# Delegate to AI child node. A party member EXECUTING a drawn tactical
		# path keeps its brain even while selected: the path takes MOVEMENT
		# authority (ai.gd _movement_locked), not the right to fight. Without this
		# the one character the player happens to have highlighted is the only one
		# that walks its path without shooting at what it walks into.
		# BOTH clauses are required. has_player_orders() alone also fires for a
		# bare queued attack / ability / weapon-cycle / dash with no path drawn
		# (see _process_hand_action, _confirm_ability_target), which would wake the
		# AI during ordinary manual play; is_executing alone can linger when a path
		# is cancelled without an action_completed signal. Reverts to plain manual
		# control the frame the queue empties.
		if AI_enabled or (has_player_orders() and tactical_path != null and tactical_path.is_executing) or _compulsion_active():
			$AI.process_ai(delta)
	elif character_rig != null:
		# Paused: the rig freezes its own clip (CharacterRig gates advance on
		# get_tree().paused), but a pose can still be re-posed under us — an IK
		# re-aim, a rebuild, a swapped weapon. Keep the holders on the grips so a
		# blade never sits detached from the hand for the whole planning phase.
		if _rig2 != null:
			_rig2_tick()
		_queue_rig_holder_sync()

func handle_visual_shake(delta) -> void:
	if current_shake_intensity > 0:
		current_shake_intensity = move_toward(current_shake_intensity, 0, shake_decay_rate * delta)
		# Generate random jitter based on intensity
		current_shake_offset = Vector2(
			randf_range(-1.0, 1.0),
			randf_range(-1.0, 1.0)
		) * current_shake_intensity
	else:
		current_shake_offset = Vector2.ZERO	
func shake_body(intensity: float) -> void:
	"""
	Applies a visual shake to the character.
	intensity: How many pixels to offset (e.g., 5.0 is a mild hit, 15.0 is a heavy hit)
	"""
	current_shake_intensity = intensity
func get_shake_offset() -> Vector2:
	"""Add this to your character sprite's position in your main script"""
	return current_shake_offset	
func _update_body_rotation() -> void:
	# Apply body rotation during attacks
	var body_rotation = 0.0
	if attack_animator and attack_animator.is_attacking:
		body_rotation = attack_animator.get_body_rotation()

	if body_type == BodyType.QUADRUPED:
		# Quadruped body doesn't rotate much during attacks
		# Body line runs front-to-back, so rotation is applied differently
		if body:
			var front = Vector2(0, -body_length * 0.4).rotated(body_rotation * 0.3)
			var rear = Vector2(0, body_length * 0.45).rotated(body_rotation * 0.1)
			body.clear_points()
			body.add_point(front)
			body.add_point(rear)
	else:
		# Bipedal: update body line (shoulders)
		if body:
			var left_shoulder = Vector2(-body_width / 2, shoulder_y_offset).rotated(body_rotation)
			var right_shoulder = Vector2(body_width / 2, shoulder_y_offset).rotated(body_rotation)
			body.clear_points()
			body.add_point(left_shoulder)
			body.add_point(right_shoulder)

	# Update head position/rotation (head follows body slightly)
	if head:
		var head_rotation = body_rotation * 0.5
		head.rotation = head_rotation

	# Update hair to follow head
	if hair:
		hair.rotation = head.rotation if head else 0.0

	# Update head features (ears, tusks) to follow head rotation
	if head_features_node:
		head_features_node.rotation = head.rotation if head else 0.0

	# Update snout rotation for canine/equine heads
	var snout = get_node_or_null("Snout")
	if snout:
		snout.rotation = head.rotation if head else 0.0

	# Update tusk rotation for orcish heads
	var tusk_l = get_node_or_null("TuskL")
	var tusk_r = get_node_or_null("TuskR")
	if tusk_l:
		tusk_l.rotation = head.rotation if head else 0.0
	if tusk_r:
		tusk_r.rotation = head.rotation if head else 0.0

func _update_leg_animation(delta: float) -> void:
	if body_type == BodyType.QUADRUPED:
		_update_quadruped_legs(delta)
		_update_tail_animation(delta)
	else:
		_update_bipedal_legs(delta)

func _update_bipedal_legs(delta: float) -> void:
	if is_moving:
		leg_swing_time += delta * leg_swing_speed
	else:
		var target_time = round(leg_swing_time / TAU) * TAU
		leg_swing_time = lerpf(leg_swing_time, target_time, delta * 5.0)
		if abs(leg_swing_time - target_time) < 0.01:
			leg_swing_time = target_time

	var swing = sin(leg_swing_time) * leg_swing_amount
	var hip_y = shoulder_y_offset + 2

	var left_hip = Vector2(-leg_spacing, hip_y)
	var left_foot = Vector2(-leg_spacing + swing * 0.3, hip_y - leg_length + swing)
	var right_hip = Vector2(leg_spacing, hip_y)
	var right_foot = Vector2(leg_spacing - swing * 0.3, hip_y - leg_length - swing)

	if left_leg:
		left_leg.clear_points()
		left_leg.add_point(left_hip)
		left_leg.add_point(left_foot)

	if right_leg:
		right_leg.clear_points()
		right_leg.add_point(right_hip)
		right_leg.add_point(right_foot)

	if legs_equipment:
		legs_equipment.update_leg_positions(left_hip, left_foot, right_hip, right_foot)
	if feet_equipment:
		feet_equipment.update_leg_positions(left_hip, left_foot, right_hip, right_foot)
	if body_part_sprites:
		body_part_sprites.update_legs(left_hip, left_foot, right_hip, right_foot)
	if skeletal_rig:
		skeletal_rig.update_legs(left_hip, left_foot, right_hip, right_foot)

func _update_quadruped_legs(delta: float) -> void:
	if is_moving:
		leg_swing_time += delta * leg_swing_speed
	else:
		var target_time = round(leg_swing_time / TAU) * TAU
		leg_swing_time = lerpf(leg_swing_time, target_time, delta * 5.0)
		if abs(leg_swing_time - target_time) < 0.01:
			leg_swing_time = target_time

	# Trot gait: diagonal pairs move together
	var swing_a = sin(leg_swing_time) * leg_swing_amount
	var swing_b = sin(leg_swing_time + PI) * leg_swing_amount

	var front_y = -body_length * 0.35
	var rear_y = body_length * 0.4

	# Front-left + Rear-right move together (swing_a)
	if front_left_leg:
		front_left_leg.clear_points()
		front_left_leg.add_point(Vector2(-leg_spacing, front_y))
		front_left_leg.add_point(Vector2(-leg_spacing - leg_length, front_y + swing_a))

	if right_leg:  # Rear-right
		right_leg.clear_points()
		right_leg.add_point(Vector2(leg_spacing, rear_y))
		right_leg.add_point(Vector2(leg_spacing + leg_length, rear_y + swing_a))

	# Front-right + Rear-left move together (swing_b)
	if front_right_leg:
		front_right_leg.clear_points()
		front_right_leg.add_point(Vector2(leg_spacing, front_y))
		front_right_leg.add_point(Vector2(leg_spacing + leg_length, front_y + swing_b))

	if left_leg:  # Rear-left
		left_leg.clear_points()
		left_leg.add_point(Vector2(-leg_spacing, rear_y))
		left_leg.add_point(Vector2(-leg_spacing - leg_length, rear_y + swing_b))

func _update_tail_animation(delta: float) -> void:
	if not tail or not has_tail:
		return

	# Tail wags faster when moving
	var current_tail_speed = tail_swing_speed if is_moving else tail_idle_speed
	tail_swing_time += delta * current_tail_speed

	var tail_base_y = body_length * 0.45 if body_type == BodyType.QUADRUPED else shoulder_y_offset + leg_length
	tail.clear_points()

	for i in range(5):
		var t = float(i) / 4.0
		# Progressive lateral displacement creating a wave
		var lateral = sin(tail_swing_time + t * 1.5) * (t * t * 6.0)
		tail.add_point(Vector2(lateral, tail_base_y + t * tail_length))
# Helper to distinguish Weapon vs Ability logic
func _process_hand_action(item: Node2D, hand_str: String, mouse_pos: Vector2, paused: bool) -> void:
	# An empty off hand beside a two-handed weapon is on its grip: the off
	# button swings the two-hander.
	if item == null and hand_str == "Off" and _main_hand_is_two_handed():
		hand_str = "Main"
		current_hand = "Main"
		item = current_main_hand_item
	if item == null or item is WeaponShape:
		# Weapon swing, or an unarmed strike (punch, bite, claw) with an empty
		# hand, as a planned attack node with nothing equipped already does.
		# Clicking a character designates them, so the
		# swing/shot follows them as they move; clicking bare ground keeps the
		# old "attack this spot" behaviour. A planned attack keeps its hand.
		var designated := _find_character_at(mouse_pos)
		target_rotation = (mouse_pos - global_position).angle() + PI / 2
		if paused:
			if designated != null:
				action_queue.queue_attack_target(designated, hand_str)
			else:
				action_queue.queue_attack(mouse_pos, hand_str)
		else:
			if designated != null:
				attack(hand_str, designated.global_position, designated)
			else:
				attack(hand_str, mouse_pos)

	elif item is AbilityShape:
		# Ability Logic — always face the target
		target_rotation = (mouse_pos - global_position).angle() + PI / 2
		var ability_data = item.get_ability_data()
		if ability_data.get("requires_targeting", false):
			targeting_system.start_targeting(hand_str, ability_data, mouse_pos)
		else:
			# Instant cast (self buffs, etc). A self buff is centred on the caster,
			# so a paused plan's reticle sits on them rather than at the cursor.
			var cast_pos: Vector2 = global_position if ability_data.get("target_type", "") == "self" else mouse_pos
			if paused:
				action_queue.queue_ability(item.ability_id, cast_pos)
			else:
				var ability_obj = Ability.from_dict(ability_data)
				use_ability(ability_obj, {"position": cast_pos})

func cast_ability(ability: AbilityShape):
	if attack_animator.is_attacking: return
	
	print("Casting ability: ", ability.ability_name)

	# 1. Trigger Visuals
	ability.activate_visuals(true)

	# 2. Trigger Animation (Straight arm push)
	attack_animator.start_cast()

	# 3. Wait for hit frame (via signal) to spawn actual projectile.
	# If the cast was interrupted (knockback, stagger, etc.) the hit frame
	# never fires — bail out with cleanup so the coroutine doesn't orphan
	# and resume on a future cast's hit_frame.
	var hit = await attack_animator.await_hit_frame_or_end()
	if not hit:
		ability.activate_visuals(false)
		targeting_system._end_targeting()
		return

	# 4. Execute Logic (Spawn fireball, etc)

	# 5. Cleanup Visuals
	# interrupt_attack() also emits attack_finished, so this resolves on both
	# natural completion and interruption mid-recovery.
	if attack_animator.is_attacking:
		await attack_animator.attack_finished
	ability.activate_visuals(false)
	targeting_system._end_targeting()

## DEBUG: live body-rig tuning. Press F9 (any player-controlled char with a
## SkeletalBodyRig) to re-read body_manifest.json's `tuning` block from disk and
## re-apply rotations / overlap / flips WITHOUT respawning. Edit the JSON, press
## F9, see the change instantly. Logs the values so you can record the final set.
func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.keycode == KEY_F9 and skeletal_rig:
		var t: Dictionary = skeletal_rig.reload_tuning()
		if not t.is_empty():
			print("[rig reload] ", JSON.stringify(t))

func _handle_input() -> void:
	if not is_player_controlled:
		return
	if not is_alive():
		return
	# Block game-world clicks when a popup menu is open (PopupMenu lives in
	# its own Window, invisible to gui_get_hovered_control).
	if game and game.context_menu_open:
		return
	# Block game-world clicks when hovering UI hosted in a CanvasLayer.
	var _hovered := get_viewport().gui_get_hovered_control()
	if _hovered != null:
		var node := _hovered as Node
		while node != null:
			if node is CanvasLayer:
				return
			node = node.get_parent()
	# Unconscious, or panicked / frightened / transfixed / incited (movement
	# is forced): no orders. Checked after the UI guards so only clicks on the
	# world get the notice.
	var blocking_id := ""
	if condition_manager.has_condition("unconscious"):
		blocking_id = "unconscious"
	else:
		for cond_id in ["panicked", "frightened", "transfixed", "incited"]:
			if condition_manager.has_active_condition(cond_id):
				blocking_id = cond_id
				break
	if blocking_id != "":
		if Input.is_action_just_pressed("left_click") or Input.is_action_just_pressed("right_click") or Input.is_action_just_pressed("middle_mouse"):
			var blocking_inst = condition_manager.get_condition(blocking_id)
			var blocking_name: String = blocking_inst.condition.display_name if blocking_inst and blocking_inst.condition and blocking_inst.condition.display_name != "" else blocking_id.capitalize()
			notify(blocking_name, Color(1.0, 0.6, 0.4), "%s can't take orders: %s." % [Name, blocking_name])
		return
	var mouse_pos = get_global_mouse_position()
	var paused = PauseManager.is_paused

	if paused != _was_paused:
		_was_paused = paused
		return

	# Several selected characters all see the same click. One meant for another
	# selected character's body, path or open gesture belongs to that plan;
	# don't also turn it into an attack, a talk or a new path here.
	if paused and _click_belongs_to_other_selected(mouse_pos):
		return

	# Tactical path input (only when paused)
	if paused and path_input_handler != null:
		if path_input_handler.handle_input(mouse_pos):
			return  # Path input consumed the event

	# --- Throw targeting mode ---
	if not pending_throw.is_empty():
		_update_throw_reticle(mouse_pos)
		if Input.is_action_just_pressed("left_click"):
			_execute_pending_throw(mouse_pos)
			return
		if Input.is_action_just_pressed("right_click") or Input.is_action_just_pressed("ui_cancel"):
			_cancel_pending_throw()
			return
		return  # Block all other input while throw targeting

	# --- Dash targeting mode ---
	if pending_dash:
		_update_dash_reticle(mouse_pos)
		if Input.is_action_just_pressed("left_click"):
			_execute_pending_dash(mouse_pos)
			return
		if Input.is_action_just_pressed("right_click") or Input.is_action_just_pressed("ui_cancel") or Input.is_action_just_pressed("dash"):
			_cancel_pending_dash()
			return
		return  # Block all other input while dash targeting

	# --- Bite targeting mode (Z) ---
	if pending_bite:
		_update_bite_reticle(mouse_pos)
		if Input.is_action_just_pressed("left_click"):
			_execute_pending_bite(mouse_pos)
			return
		if Input.is_action_just_pressed("right_click") or Input.is_action_just_pressed("ui_cancel") or Input.is_action_just_pressed("bite_attack"):
			_cancel_pending_bite()
			return
		return  # Block all other input while bite targeting

	# --- Right mouse button - Off hand ---
	if Input.is_action_just_pressed("right_click"):
		# Warps get a context menu of their own (handled in show_context_menu via
		# the target_map metadata branch).
		var warp_target = _find_warp_at(mouse_pos)
		if warp_target != null and game:
			game.show_context_menu(warp_target, get_viewport().get_mouse_position())
			return
		# Probe for a context-menu target (chest in world, non-hostile NPC).
		# If hit, open menu instead of firing off-hand. Hostile NPCs and empty
		# space fall through to the existing off-hand attack.
		var ctx_target = _find_context_menu_target_at(mouse_pos)
		if ctx_target != null and game:
			game.show_context_menu(ctx_target, get_viewport().get_mouse_position(), self)
			return
		current_hand = "Off"
		_handle_hand_input("Off", current_off_hand_item, mouse_pos, paused)

	# --- Left mouse button - probe warp first ---
	# A warp click teleports immediately; bail before the main-hand swing so the
	# player doesn't visibly attack the cursor on the same frame as the load.
	if Input.is_action_just_pressed("left_click"):
		var warp = _find_warp_at(mouse_pos)
		if warp != null and game:
			var target_map: String = warp.get_meta("target_map", "")
			if not target_map.is_empty():
				# target_spawn (when the destination defines that key) beats the
				# from_<map> convention -- same-map stairs land at their marker
				game.load_map(target_map, game.current_map_id,
					warp.get_meta("target_spawn", ""))
				return

	# --- Left mouse button - probe readable (note/book) ---
	# Readables open a reading window on click and are filed into the journal,
	# not the inventory. Probe before the chest/main-hand paths so a readable
	# never falls through to them.
	if Input.is_action_just_pressed("left_click"):
		var readable = _find_readable_at(mouse_pos)
		if readable != null and game:
			readable.interact("Read")
			return

	# --- Left mouse button - probe openable item (chest) ---
	# Chests show a pickup cursor on hover; clicking should open their inventory,
	# not swing the main hand. Items whose first interact_option is "Open"
	# (chests, per Items.json) take this fast path.
	if Input.is_action_just_pressed("left_click"):
		var openable = _find_openable_at(mouse_pos)
		if openable != null and game:
			game.show_chest_inventory(openable)
			return

	# --- Left mouse button - loose item (default action = Pick Up) ---
	# Left-clicking a loose world item performs its default interaction (pick it
	# up) instead of swinging at it. Readables and containers are handled above.
	if Input.is_action_just_pressed("left_click"):
		var pickup_target = _find_pickup_item_at(mouse_pos)
		if pickup_target != null and game:
			pickup_target.interact("Pick Up")
			return

	# --- Left mouse button - talk to a non-hostile NPC ---
	# Pairs with the talk hover cursor: if the pointer says they would answer,
	# clicking opens the conversation instead of swinging at them. Probed AFTER
	# the item paths for the same reason the hover cursor prefers items — an item
	# lying on someone's tile is the thing under the pointer. _would_talk_to is
	# the same predicate the cursor uses, so the two cannot drift apart.
	if Input.is_action_just_pressed("left_click"):
		var talk_target := _find_character_at(mouse_pos)
		if talk_target != null and _would_talk_to(talk_target):
			DialogueManager.start_dialogue(talk_target.active_dialogue_id(), str(talk_target.Name))
			return
		# A peaceful NPC with a dialogue assigned that Dialogues.json lacks
		# (town guard, merchant...): still a talk click, never a swing, which
		# a guard would take as assault. Say so instead (on the NPC, so every
		# selected member seeing this click makes one notice, not several).
		if talk_target != null and _click_is_talk(talk_target):
			talk_target.notify("Nothing to say", Color(1.0, 0.6, 0.4), "%s has nothing to say." % talk_target.Name)
			return

	# --- Left mouse button - Main hand ---
	# Not on ui_select: that is Space, the pause key. While a dialogue is open,
	# its panel consumes Space before PauseManager, and the press would swing
	# the main hand at whoever is under the cursor.
	if Input.is_action_just_pressed("left_click"):
		current_hand = "Main"
		_handle_hand_input("Main", current_main_hand_item, mouse_pos, paused)

	# --- Middle mouse button - Move ---
	# When paused, middle-click is handled by PathInputHandler (A* path via tactical path system).
	# When unpaused, middle-click drives real-time movement directly.
	if not paused:
		if Input.is_mouse_button_pressed(MOUSE_BUTTON_MIDDLE):
			# Manual movement cancels any executing tactical path and queued actions
			if action_queue.current_action != null or action_queue.get_queue_size() > 0:
				action_queue.cancel_all()
			_clear_tactical_path_if_executing()
			var target_tile = GridManager.world_to_map(mouse_pos)
			# also re-path when idle: a fake-arrival (stuck detector) used to
			# make the SAME destination unretryable. A goal that came back
			# PATHLESS stays skipped until the cursor moves to another tile —
			# retrying it every held frame drained the full A* component.
			if target_tile != _last_nav_target_tile or (not is_moving and not _nav_goal_failed):
				_last_nav_target_tile = target_tile
				_nav_goal_failed = false
				var start_tile = GridManager.world_to_map(global_position)
				if target_tile == start_tile:
					# sub-tile micro-move within the current tile (clamped off
					# wall edges: a click 3px from the blocked band is a target
					# the body circle can never reach)
					_nav_waypoints.clear()
					_nav_index = 0
					target_position = GridManager.clamp_off_walls(mouse_pos)
					target_rotation = (target_position - global_position).angle() + PI / 2
					is_moving = true
				else:
					var goal_tile: Vector2i = target_tile
					# JUMP input: Shift+middle-click a roof sends a jumper ONTO it
					# (plain click under a roof still paths indoors through doors);
					# a roof over unreachable ground falls back to the roof anyway.
					var can_roof := jump_height > 0.0 and GridManager.has_roof(target_tile)
					var want_roof := can_roof and Input.is_key_pressed(KEY_SHIFT)
					var tile_path = GridManager.find_path(start_tile, goal_tile, jump_height, jump_range, on_roof, want_roof)
					if tile_path.is_empty() and can_roof and not want_roof:
						tile_path = GridManager.find_path(start_tile, goal_tile, jump_height, jump_range, on_roof, true)
					if tile_path.is_empty():
						# clicked a wall/blocked tile: snap to the floor beside it
						goal_tile = GridManager.nearest_walkable(target_tile)
						if goal_tile != target_tile:
							tile_path = GridManager.find_path(start_tile, goal_tile, jump_height, jump_range, on_roof)
					_nav_waypoints.assign(GridManager.path_to_waypoints(tile_path))
					_nav_index = 0
					if _nav_waypoints.is_empty():
						# genuinely unreachable — refuse the order (the old
						# straight-line fallback ground into the wall forever),
						# and say so (same wording as the paused planner)
						is_moving = false
						_nav_goal_failed = true
						# Say so, once per press: a held drag re-plans for
						# every new tile it crosses.
						if not _cant_reach_shown:
							_cant_reach_shown = true
							notify("No path", Color(1.0, 0.6, 0.4), "%s can't reach that spot: no walkable route." % Name)
					else:
						target_position = _nav_waypoints[0]
						target_rotation = (target_position - global_position).angle() + PI / 2
						is_moving = true
		else:
			_cant_reach_shown = false
			# A new press re-plans even to the same tile, so a repeat click on an
			# unreachable spot says "No path" again instead of doing nothing.
			_nav_goal_failed = false

	# Per-hand weapon cycling: E/Shift+E for main hand, Q/Shift+Q for off hand
	if Input.is_action_just_pressed("cycle_main_hand_next"):
		if paused:
			action_queue.queue_cycle_weapon(1, "Main")
		else:
			inventory.cycle_weapon_for_hand("Main", 1)
	elif Input.is_action_just_pressed("cycle_main_hand_prev"):
		if paused:
			action_queue.queue_cycle_weapon(-1, "Main")
		else:
			inventory.cycle_weapon_for_hand("Main", -1)

	if Input.is_action_just_pressed("cycle_off_hand_next"):
		if paused:
			action_queue.queue_cycle_weapon(1, "Off")
		else:
			inventory.cycle_weapon_for_hand("Off", 1)
	elif Input.is_action_just_pressed("cycle_off_hand_prev"):
		if paused:
			action_queue.queue_cycle_weapon(-1, "Off")
		else:
			inventory.cycle_weapon_for_hand("Off", -1)

	if paused:
		if Input.is_action_just_pressed("ui_cancel"):
			action_queue.cancel_all()
			if path_input_handler:
				path_input_handler.cancel_path()
			
	if Input.is_action_just_pressed("dash"):
		if paused:
			action_queue.queue_dash(mouse_pos)
		else:
			# Enter the dash-targeting mode handled above; the targeting block
			# itself listens for the click that commits the dash.
			start_dash_targeting()
	if Input.is_action_just_pressed("bite_attack") and has_bite_attack():
		# Z is a real-time bite — fire-and-target, not queued. The pending_bite
		# block above commits on the next left-click. Mutation gating means
		# pressing Z without The Jaws That Bite does nothing.
		start_bite_targeting()
	if Input.is_action_just_pressed("ui_cancel") and targeting_system.is_targeting:
		targeting_system.cancel_targeting()

## Paused multi-select: true when this frame's click belongs to another
## selected character's tactical path gesture (a press on its body or drawn
## path, or any click while its handler is mid-gesture), so this character
## must not also read it as an attack, ability, talk or new path.
func _click_belongs_to_other_selected(mouse_pos: Vector2) -> bool:
	if game == null or not ("selected_characters" in game) or game.selected_characters.size() < 2 or path_input_handler == null:
		return false
	# Aiming an ability, throw, dash or bite: the click is our confirm, even
	# when it lands on another selected character's body or path.
	if (targeting_system != null and targeting_system.is_targeting) \
			or not pending_throw.is_empty() or pending_dash or pending_bite:
		return false
	if path_input_handler.state != PathInputHandler.PathInputState.IDLE:
		return false   # our own gesture: our handler consumes the click
	var left := Input.is_action_just_pressed("left_click")
	var middle := Input.is_action_just_pressed("middle_mouse")
	if not (left or middle or Input.is_action_just_pressed("right_click")):
		return false
	# A press on our own body or path is ours as well (characters standing
	# close, paths that cross); defer only a click that is purely another's,
	# or both characters would drop it.
	var own_hit: bool = mouse_pos.distance_to(global_position) < PathInputHandler.CHARACTER_HIT_RADIUS \
			or (tactical_path != null and not tactical_path.is_empty() \
				and tactical_path.find_nearest_point_on_path(mouse_pos).distance < PathInputHandler.PATH_HIT_DISTANCE)
	for c in game.selected_characters:
		if c == self or not is_instance_valid(c) or not c.is_alive() or c.path_input_handler == null:
			continue
		if c.path_input_handler.state != PathInputHandler.PathInputState.IDLE:
			return true
		# An idle handler only starts gestures on left / middle presses
		if not (left or middle) or own_hit:
			continue
		if mouse_pos.distance_to(c.global_position) < PathInputHandler.CHARACTER_HIT_RADIUS:
			return true
		if c.tactical_path != null and not c.tactical_path.is_empty() \
				and c.tactical_path.find_nearest_point_on_path(mouse_pos).distance < PathInputHandler.PATH_HIT_DISTANCE:
			return true
	return false

## Probe the world at mouse_pos for a right-click context-menu target. Returns the
## first Door, Item, or non-hostile ProceduralCharacter under the cursor, or null.
## Hostile characters, plain structures (walls/trees), and empty space return null
## so the existing right-click (off-hand attack) flow continues.
func _find_context_menu_target_at(world_pos: Vector2) -> Node:
	var space = get_world_2d().direct_space_state
	if space == null:
		return null
	var query = PhysicsPointQueryParameters2D.new()
	query.position = world_pos
	query.collide_with_bodies = true
	query.collide_with_areas = false
	# STRUCTURES finds closed doors, INTERACTABLES finds open ones,
	# CORPSES finds dead characters (Search Body).
	query.collision_mask = CollisionLayers.ITEMS | CollisionLayers.CHARACTERS \
		| CollisionLayers.STRUCTURES | CollisionLayers.INTERACTABLES \
		| CollisionLayers.CORPSES
	# exclude expects an Array[RID], not a node — use this character's body RID.
	query.exclude = [self.get_rid()]
	# 16, not 8: wall bodies can now crowd the hit list.
	# intersect_point results are UNORDERED — decide by fixed priority across
	# the whole hit list, or a door body spanning an open doorway hijacks the
	# menu from the NPC/item/hostile standing in it.
	var hits = space.intersect_point(query, 16)
	var first_item: Item = null
	var first_door: Door = null
	var first_corpse: ProceduralCharacter = null
	var saw_hostile := false
	for hit in hits:
		var collider = hit.get("collider")
		if collider == null:
			continue
		if collider is Door and first_door == null:
			first_door = collider
		elif collider is Item and first_item == null:
			first_item = collider
		elif collider is ProceduralCharacter and collider != self and _hidden_from_party(collider):
			# Not seen by the party (out of sight, Invisible, not drawn in this
			# view; a corpse out of sight too): not there for the menu, and it
			# mustn't turn a right-click into an attack either.
			continue
		elif collider is ProceduralCharacter and collider != self:
			# Corpses are loot targets regardless of former faction — a dead
			# hostile must not trip the hostile-attack fallthrough below.
			if not collider.is_alive():
				if first_corpse == null:
					first_corpse = collider
			# Only non-hostile NPCs get a context menu; hostile characters
			# keep the off-hand attack path. We check vs the player faction
			# (not the controlling character's own faction) so the decision
			# matches show_context_menu's Trade injection — the menu
			# represents the party's perspective, not an individual member's.
			elif not FactionDatabase.are_hostile("player", collider.faction_id):
				return collider
			else:
				saw_hostile = true
	if first_item != null:
		return first_item
	if saw_hostile:
		return null   # right-click on a hostile in a doorway must stay an attack
	if first_corpse != null:
		return first_corpse   # after the hostile check: a living enemy standing
							  # on tombstones still takes the swing, not a menu
	return first_door

## Probe the world for an "openable" Item (chest-style) at mouse_pos. The
## chest's first interact_option is "Open" (see Items.json) — clicking it
## should display its inventory, not swing the main hand.
func _find_openable_at(world_pos: Vector2) -> Item:
	var space = get_world_2d().direct_space_state
	if space == null:
		return null
	var query = PhysicsPointQueryParameters2D.new()
	query.position = world_pos
	query.collide_with_bodies = true
	query.collide_with_areas = false
	query.collision_mask = CollisionLayers.ITEMS
	var hits = space.intersect_point(query, 4)
	for hit in hits:
		var collider = hit.get("collider")
		if collider is Item and collider.options.size() > 0 and collider.options[0] == "Open":
			return collider
	return null

## Probe the world at mouse_pos for a "readable" Item (note/book). Left-clicking
## one opens its reading window instead of swinging the main hand.
func _find_readable_at(world_pos: Vector2) -> Item:
	var space = get_world_2d().direct_space_state
	if space == null:
		return null
	var query = PhysicsPointQueryParameters2D.new()
	query.position = world_pos
	query.collide_with_bodies = true
	query.collide_with_areas = false
	query.collision_mask = CollisionLayers.ITEMS
	var hits = space.intersect_point(query, 4)
	for hit in hits:
		var collider = hit.get("collider")
		if collider is Item and (collider.item_type == "readable" or (collider.options.size() > 0 and str(collider.options[0]) == "Read")):
			return collider
	return null

## Topmost world Item under the cursor (any item), used to pick the hover cursor.
func _find_world_item_at(world_pos: Vector2) -> Item:
	var space = get_world_2d().direct_space_state
	if space == null:
		return null
	var query = PhysicsPointQueryParameters2D.new()
	query.position = world_pos
	query.collide_with_bodies = true
	query.collide_with_areas = false
	query.collision_mask = CollisionLayers.ITEMS
	var hits = space.intersect_point(query, 8)
	var best: Item = null
	for hit in hits:
		var collider = hit.get("collider")
		if collider is Item:
			if best == null or collider.z_index >= best.z_index:
				best = collider
	return best

## Topmost living character under a world point, excluding self. This is the one
## canonical "who did the player click on" probe — planning, free-cast targeting
## and the hover highlight all route through it so a designation always means the
## same thing. Point-query based for the same reason _update_hover_cursor is: the
## GUI layer eats mouse motion, so mouse_entered on characters never fires.
##
## Returns null when the cursor is over bare ground, which is what makes plain
## area/ground targeting still reachable — no character under the cursor means no
## designation, and callers fall back to the raw position.
func _find_character_at(world_pos: Vector2, require_alive: bool = true) -> ProceduralCharacter:
	var space = get_world_2d().direct_space_state
	if space == null:
		return null
	var query = PhysicsPointQueryParameters2D.new()
	query.position = world_pos
	query.collide_with_bodies = true
	query.collide_with_areas = false
	query.collision_mask = CollisionLayers.CHARACTERS
	var hits = space.intersect_point(query, 8)
	var best: ProceduralCharacter = null
	for hit in hits:
		var collider = hit.get("collider")
		if not (collider is ProceduralCharacter) or collider == self:
			continue
		# Aliveness belt-and-braces. NOTE: corpses now live on the CORPSES
		# layer, so this CHARACTERS-mask query can no longer surface them —
		# require_alive=false would need the CORPSES bit added to the mask.
		# The filter stays for the one-frame window before the corpse's
		# deferred layer write lands.
		if require_alive and collider.has_method("is_alive") and not collider.is_alive():
			continue
		# An NPC the party can't see (out of sight, range or the cone, in the
		# dark or fog, Invisible with no cue) isn't there for the player's
		# clicks either: no designation, talk or hover cursor that would give
		# it away (Game.hidden_from_party).
		if _hidden_from_party(collider):
			continue
		# View-layer filter: point queries hit INVISIBLE bodies, so without
		# this a click lands on a character the render refuses to show — a
		# designated ghost. Mirror what is actually drawn: ground view hides
		# roof-walkers entirely; roof view covers INTERIOR characters with the
		# opaque roof quads (open-ground people stay visible from above).
		if game != null and ("roof_view" in game) and game.has_method("_char_on_high_layer"):
			if not game.roof_view:
				if game._char_on_high_layer(collider):
					continue
			elif not game._char_on_high_layer(collider) \
					and GridManager.has_roof(GridManager.world_to_map(collider.global_position)):
				continue
		if best == null or collider.z_index >= best.z_index:
			best = collider
	return best

## True for a non-party character the player can't see right now
## (Game.hidden_from_party): the party doesn't perceive it, or the view layer
## doesn't draw it. The player's pickers and previews skip it: the click probe
## above, the context menu, AbilityTargeting's character picks, highlights and
## previews, the plan leash (PathDrawer). Only a party member's picks are the
## player's (only the party is ever selected), so a stand-in caster that isn't
## one (a harness's) picks as before.
func _hidden_from_party(other) -> bool:
	return is_party_member() and game.has_method("hidden_from_party") and game.hidden_from_party(other)

## Round 5's name, from when only Invisible hid an NPC from the pickers; the
## rule now covers every NPC out of sight (_hidden_from_party).
func _invisible_to_party(other) -> bool:
	return _hidden_from_party(other)


## Probe for a loose, pick-up-able world Item (not a readable, not a container).
## Used by the left-click "default interaction" fast-path.
func _find_pickup_item_at(world_pos: Vector2) -> Item:
	var item := _find_world_item_at(world_pos)
	if item == null:
		return null
	if item.item_type == "readable":
		return null
	if item.num_slots > 0 or (item.options.size() > 0 and str(item.options[0]) == "Open"):
		return null
	return item

# Tracks whether we currently own a custom hover cursor, so we only reset to the
# default when we were the one that set it.
var _hover_cursor_active: bool = false

## Per-frame hover cursor for world items. Polling-based: the Item mouse_entered
## signal doesn't fire reliably because the GUI layer consumes mouse motion, so
## we reuse the same point-query the click probes use. Only the primary-selected
## player character drives the shared hardware cursor.
func _update_hover_cursor() -> void:
	if not is_player_controlled or not is_alive():
		return
	if game != null and game.primary_selected != null and game.primary_selected != self:
		return
	var desired: Texture2D = null
	var blocked: bool = false
	if game != null and game.context_menu_open:
		blocked = true
	if not blocked:
		var hovered: Control = get_viewport().gui_get_hovered_control()
		if hovered != null:
			var n: Node = hovered
			while n != null:
				if n is CanvasLayer:
					blocked = true
					break
				n = n.get_parent()
	var hotspot: Vector2 = Vector2.ZERO
	if not blocked:
		var item: Item = _find_world_item_at(get_global_mouse_position())
		if item != null:
			desired = item.get_hover_cursor_texture()
		else:
			# No item under the cursor, but a character means clicking here
			# designates them as the target rather than aiming at the ground.
			# Show a cursor so that distinction is visible before committing:
			# the dagger on a hostile, the talk cursor on someone who would
			# actually answer, and the plain reticle on everyone else.
			var hovered_char := _find_character_at(get_global_mouse_position())
			if hovered_char != null:
				desired = _hover_cursor_for_character(hovered_char)
				# Only the reticle is a crosshair. The verb cursors aim with
				# their top-left pixel, like the default arrow.
				if desired != null and desired == _get_targeting_cursor():
					hotspot = desired.get_size() / 2.0
	if desired != null:
		Input.set_custom_mouse_cursor(desired, Input.CURSOR_ARROW, hotspot)
		_hover_cursor_active = true
	elif _hover_cursor_active:
		CursorManager.reset()
		_hover_cursor_active = false


const TARGETING_CURSOR_PATH := "res://targeting icon.png"
const ATTACK_CURSOR_PATH := "res://UI/attack-cursor.png"
const TALK_CURSOR_PATH := "res://UI/talking-cursor.png"

# Hover cursors, loaded once on demand and cached by path. A null result is
# cached too, so a missing file doesn't retry the load every frame.
var _hover_cursor_cache: Dictionary = {}

func _get_hover_cursor(path: String) -> Texture2D:
	if not _hover_cursor_cache.has(path):
		var tex: Texture2D = null
		if ResourceLoader.exists(path):
			var res = load(path)
			if res is Texture2D:
				tex = res
		_hover_cursor_cache[path] = tex
	return _hover_cursor_cache[path]

## Reticle shown when hovering a character no verb applies to.
func _get_targeting_cursor() -> Texture2D:
	return _get_hover_cursor(TARGETING_CURSOR_PATH)


## Which cursor a hovered character should show. Hostility is read from
## FactionDatabase — the one hostility oracle — and from the PLAYER faction
## rather than this character's own, matching _find_context_menu_target_at:
## the cursor speaks for the party, not for whichever member is selected.
func _hover_cursor_for_character(other: ProceduralCharacter) -> Texture2D:
	if FactionDatabase.are_hostile("player", other.faction_id):
		var attack_cursor := _get_hover_cursor(ATTACK_CURSOR_PATH)
		if attack_cursor != null:
			return attack_cursor
	elif _would_talk_to(other):
		var talk_cursor := _get_hover_cursor(TALK_CURSOR_PATH)
		if talk_cursor != null:
			return talk_cursor
	elif _click_is_talk(other):
		# Nothing to say, but the click won't designate them either: the
		# default arrow, not the reticle.
		return null
	return _get_targeting_cursor()


## True when left-clicking `other` opens a conversation — and therefore when the
## hover cursor shows the talk cursor. Both the cursor and the click route
## through here so they can never disagree about who will answer.
func _would_talk_to(other: ProceduralCharacter) -> bool:
	if FactionDatabase.are_hostile("player", other.faction_id):
		return false
	return _can_be_talked_to(other)


## True when left-clicking `other` is a talk click, whether or not the dialogue
## exists: not hostile, not sneaking, the Talk verb, and a dialogue id at the
## current index. A superset of _would_talk_to; the rest (an id Dialogues.json
## lacks) say they have nothing to say rather than take the main-hand swing,
## as the click did before active_dialogue_id checked the file.
func _click_is_talk(other: ProceduralCharacter) -> bool:
	if FactionDatabase.are_hostile("player", other.faction_id):
		return false
	if game != null and "stealth_mode" in game and bool(game.stealth_mode):
		return false
	if not ("Talk" in other.interact_options):
		return false
	var idx: int = other.current_dialogue_index
	return idx >= 0 and idx < other.dialogues.size()


## True when right-clicking `other` would offer a "Talk" that actually opens a
## dialogue. Mirrors the two gates the menu itself applies — Game.show_context_menu
## only lists verbs from `interact_options`, and context_menu.gd's "Talk" branch
## no-ops unless `current_dialogue_index` indexes into `dialogues` — so the cursor
## can't promise a conversation the menu won't deliver.
##
## Sneaking suppresses it: while stealth_mode is on the player is avoiding notice,
## and offering a chat cursor over every passer-by reads as an invitation to blow
## the approach. Corpses can't surface here at all (they sit on the CORPSES layer,
## which _find_character_at doesn't mask), so there's no aliveness check.
func _can_be_talked_to(other: ProceduralCharacter) -> bool:
	if game != null and "stealth_mode" in game and bool(game.stealth_mode):
		return false
	if not ("Talk" in other.interact_options):
		return false
	return other.active_dialogue_id() != ""


## The dialogue this character would open right now, or "" when they have nothing
## to say. The right-click "Talk" verb, the left-click fast path, and the hover
## cursor all read it from here rather than re-deriving the index bounds.
## The id must also name a loaded dialogue with nodes to show: templates that
## point at a dialogue Dialogues.json lacks would otherwise offer a Talk that
## opens nothing.
func active_dialogue_id() -> String:
	var idx: int = current_dialogue_index
	if idx < 0 or idx >= dialogues.size():
		return ""
	var dlg_id := str(dialogues[idx])
	var dlg = DialogueManager.dialogues.get(dlg_id)
	if not (dlg is Dictionary):
		return ""
	var nodes = dlg.get("dialogueNodes")
	if not (nodes is Dictionary) or nodes.is_empty():
		return ""
	return dlg_id

## Probe the world for a warp Area2D at mouse_pos. Warps sit on a dedicated
## layer (CollisionLayers.WARPS) and carry their destination in the
## "target_map" metadata key.
func _find_warp_at(world_pos: Vector2) -> Area2D:
	var space = get_world_2d().direct_space_state
	if space == null:
		return null
	var query = PhysicsPointQueryParameters2D.new()
	query.position = world_pos
	query.collide_with_areas = true
	query.collide_with_bodies = false
	query.collision_mask = CollisionLayers.WARPS
	var hits = space.intersect_point(query, 4)
	for hit in hits:
		var collider = hit.get("collider")
		if collider is Area2D and collider.has_meta("target_map"):
			return collider
	return null

func _handle_hand_input(hand: String, item, mouse_pos: Vector2, paused: bool) -> void:
	if targeting_system.is_targeting:
		if targeting_system.current_hand == hand:
			# Character-targeting mode: every click picks/toggles a character
			# until N are selected (auto-confirm fires the targeting_confirmed
			# signal, which is handled below in _on_targeting_confirmed).
			if targeting_system.target_shape == targeting_system.TargetShape.CHARACTERS:
				targeting_system._handle_character_click(mouse_pos)
				return
			# AoE shapes: 2nd click confirms the target and casts
			_confirm_ability_target(paused)
		else:
			# Clicked the other hand while targeting — cancel current targeting
			# and start a new action with this hand instead
			targeting_system.cancel_targeting()
			_process_hand_action(item, hand, mouse_pos, paused)
	else:
		# 1st click: this will enter targeting if the ability requires it,
		# or execute immediately for non-targeted actions (melee, items, etc.)
		_process_hand_action(item, hand, mouse_pos, paused)
func _confirm_ability_target(paused: bool) -> void:
	# Retrieve the data from the targeting system
	var result = targeting_system.confirm_targeting()

	if result.is_empty(): return

	var ability_data = result.get("ability", {})
	var target_pos = result.get("position", Vector2.ZERO)
	var ability_id = ability_data.get("id", "")
	var explicit_targets: Array = result.get("targets", [])
	var target_anchor = result.get("anchor", null)
	var is_character_mode = result.get("shape") == targeting_system.TargetShape.CHARACTERS

	# Face the target when confirming an ability
	target_rotation = (target_pos - global_position).angle() + PI / 2

	if paused:
		# End targeting — queued indicator takes over the visual role
		targeting_system.end_targeting()
		var queued := action_queue.queue_ability(ability_id, target_pos, explicit_targets, target_anchor)

		# A refused order (plan full) must not leave a ghost preview behind.
		if queued and not is_character_mode:
			# Create persistent ghost indicator for the queued ability, where
			# the live preview showed it: a projectile AoE's burst point (red
			# when that falls short of the aim), not the aimed point.
			var ghost = targeting_system.create_queued_indicator(
				result.get("burst_position", target_pos),
				result.get("shape"),
				result.get("radius", 0),
				result.get("size", Vector2.ZERO),
				result.get("rotation", 0.0),
				result.get("caster_position", global_position),
				Ability.classify_intent(ability_data)
			)
			if (ghost != null and is_instance_valid(ghost) and result.get("burst_blocked", false)
					and ghost.get_child_count() > 0 and "is_blocked" in ghost.get_child(0)):
				ghost.get_child(0).is_blocked = true
				ghost.get_child(0).queue_redraw()
	else:
		# Keep the targeting indicator visible until the ability actually lands.
		# Disable interactivity but preserve the visual preview.
		# For character-targeting we end immediately — the chosen targets are
		# locked in and there's no AoE preview to hold open.
		if is_character_mode:
			targeting_system.end_targeting()
		else:
			targeting_system.is_targeting = false
		var ability_obj = Ability.from_dict(ability_data)
		use_ability(ability_obj, {
			"position": target_pos,
			"targets": explicit_targets,
			"anchor": target_anchor,
		})


# --- Planned-facing hold API -------------------------------------------------
func begin_facing_hold(duration: float = -1.0) -> void:
	"""Freeze path-aligned facing writes for `duration` seconds (default:
	planned_facing_hold_time). Called when a queued FACE / attack finishes so the
	aimed direction survives into the next MOVE segment instead of being snapped
	back down the path on the following frame. A fresh aim also invalidates any
	angle parked under the PREVIOUS hold."""
	_pending_path_facing = NAN
	var hold: float = duration if duration >= 0.0 else planned_facing_hold_time
	if hold <= 0.0:
		return
	_facing_hold_remaining = hold

func clear_facing_hold() -> void:
	"""Drop the hold AND the parked path angle (manual order / cancelled queue /
	an explicit new aim starting)."""
	_facing_hold_remaining = 0.0
	_pending_path_facing = NAN

func set_path_facing(angle: float) -> void:
	"""Path-aligned facing write (movement code only). Parked - not applied -
	while a planned-facing hold is running; the most recently parked angle is
	applied when the hold expires. Explicit aims must keep writing
	target_rotation directly so they win immediately."""
	if _facing_hold_remaining > 0.0:
		_pending_path_facing = angle
		return
	target_rotation = angle

func _tick_facing_hold(delta: float) -> void:
	if _facing_hold_remaining <= 0.0:
		return
	_facing_hold_remaining -= delta
	if _facing_hold_remaining > 0.0:
		return
	_facing_hold_remaining = 0.0
	if not is_nan(_pending_path_facing):
		target_rotation = _pending_path_facing
		_pending_path_facing = NAN

func _update_movement(delta: float) -> void:
	# Planned-facing hold expires HERE, ahead of the rotate integration below and
	# ahead of the fall/jump/ice/knockback/dash early-returns, so the parked path
	# angle starts easing in on the frame it is released and the timer always
	# drains even while airborne. Only ever ticks unpaused (see _process).
	_tick_facing_hold(delta)
	# Facing authority while a CAST has an arm IK-pinned to a world aim point
	# (_on_ability_cast_started -> set_attack_aim + _rig_ik_set(cast_arm, "cast")).
	# The rig re-solves that arm at the WORLD aim point every frame in
	# _sync_character_rig, but body facing belongs to whoever last wrote
	# target_rotation — and a tactical path that is STILL executing re-steers it to
	# the next waypoint on every waypoint advance (action_queue._is_action_complete)
	# and on every new MOVE segment (action_queue._execute_action). An ability fired
	# MID-PATH therefore had the facing set by _confirm_ability_target stomped back
	# along the path while the casting arm stayed nailed to the target: arm and body
	# visibly pointing different ways. Planned casts avoid the fight by construction
	# (TacticalPath splits the path at the node, so the MOVE is finished first).
	# Runs AFTER _tick_facing_hold so an expiring planned-facing hold can't reclaim
	# the body mid-cast: while an arm is pinned, the cast aim is the authority.
	# Deliberately scoped:
	#  - owner "cast" only. A clipless ATTACK arms the same hold (_rig_play_attack,
	#    for ranged_bullet/acid/electric/cold/radiant/poison) and that path already
	#    ships with facing-follows-movement; do not change combat visuals here.
	#  - never during a FACE action. _is_action_complete(FACE) waits for `rotation`
	#    to reach its OWN angle, so overriding target_rotation would stall the whole
	#    action queue for the duration of the hold (which, for a projectile ability,
	#    lasts until impact).
	# No-op for legacy / SkeletalBodyRig bodies: they pose arms in character-local
	# space and _rig_ik_hand is always "" for them.
	if _rig_ik_hand != "" and _rig_ik_owner == "cast":
		var facing_free: bool = true
		if action_queue != null and action_queue.current_action != null:
			facing_free = action_queue.current_action.type != ActionQueue.ActionType.FACE
		if facing_free:
			var aim_pt = get_attack_aim_point()
			if aim_pt is Vector2:
				var aim_v: Vector2 = aim_pt
				var to_aim: Vector2 = aim_v - global_position
				if to_aim.length_squared() > 1.0:
					target_rotation = to_aim.angle() + PI / 2
	# Smoothly rotate toward target
	var angle_diff = wrapf(target_rotation - rotation, -PI, PI)
	rotation += sign(angle_diff) * min(abs(angle_diff), rotation_speed * delta)
	# keep the WAIT badge pinned above the head (it's top_level: the rotating
	# root doesn't carry it, so a steered held character must drag it along)
	if hold_position:
		_sync_wait_indicator()
	# Update dash timers
	if is_dashing:
		dash_timer -= delta
		if dash_timer <= 0.0:
			is_dashing = false
	if dash_cooldown_timer > 0.0:
		dash_cooldown_timer -= delta

	# --- Fall / jump overrides (win over everything: the body is airborne) ---
	if _fall_active:
		_update_fall_motion(delta)
		return
	if _jump_active:
		_update_jump_motion(delta)
		return

	# --- Ice sliding override ---
	if is_ice_sliding:
		_update_ice_slide(delta)
		return

	# --- Knockback / external force override ---
	if knockback_active:
		_update_knockback(delta)
		return

	# --- Scripted dash override (ability move_to_target) ---
	if _dash_motion_active:
		_update_dash_motion(delta)
		return

	# Move toward target if moving
	if is_moving:
		var to_target = target_position - global_position
		var distance = to_target.length()

		# Intermediate waypoints accept a body-radius arrival — pressing to the
		# exact tile centre beside a wall is what used to wedge bodies. The
		# FINAL stop keeps the tight 5px so destinations stay precise.
		var arrive := 5.0
		if not _nav_waypoints.is_empty() and _nav_index < _nav_waypoints.size() - 1:
			arrive = maxf(5.0, _body_circle_radius() * 0.6)

		if distance > arrive:
			var move_dir = to_target.normalized()
			# Elevation traverse gate: crossing into a tile more than
			# MAX_STEP_STORIES away is a cliff, not a wall — physics won't stop
			# it, so veto here. Sub-tile movement is never blocked (no jitter
			# hugging an edge). Slide along the scarp if one axis is safe.
			var from_t := GridManager.world_to_map(global_position)
			# ROOF-MOUNT dispatch (must precede the tile-crossing gate below):
			# mounting a roof is a jump the layered A* chose, but the ground
			# under the mount tile is bare (elev 0) so the cliff gate never fires
			# AND the wall's STRUCTURES collider pins the body a tile short before
			# `to_t` ever becomes the roof tile. Fire on waypoint intent instead.
			# Guard against turning ordinary indoor walking into hopping: only
			# when the waypoint carries a roof we're not already on AND cannot be
			# reached by a plain ground step (no pathable ground there, or too
			# tall). can_jump_to vets cardinality/range/rise.
			if jump_height > 0.0 and not on_roof:
				var wp_mt := GridManager.world_to_map(target_position)
				if wp_mt != from_t and GridManager.has_roof(wp_mt) and can_jump_to(from_t, wp_mt):
					# door_pass counts as ground: a closed-unlocked door leg is
					# WALKED (the body shoves the leaf open on contact). Reading
					# only grid_costs (INF under the closed leaf) turned every
					# closed-door leg of a roofed building into a mount onto the
					# roof above the doorway — on_roof=true indoors, which makes
					# the body fireproof, kills the hazard-escape override, and
					# re-plans every route on the roof layer (the DJARGO
					# burning-building wall-grind's entry vector).
					var ground_walkable: bool = (GridManager.grid_costs.get(wp_mt, INF) != INF \
						or GridManager.door_pass.has(wp_mt)) and GridManager.can_step(from_t, wp_mt)
					# mirror the planner's mount cap (GridManager jump edges): a
					# body under a roof can't leap up through its own ceiling onto
					# a roof at or below it. can_jump_to must NOT carry this guard
					# itself — same-height roof-gap jumps from layer 1 are legal.
					var mountable: bool = not GridManager.has_roof(from_t) \
						or GridManager.roof_at(from_t) > GridManager.roof_at(wp_mt) + 0.01
					if not ground_walkable and mountable:
						_begin_jump(wp_mt)
						return
			var step: Vector2 = move_dir * walk_speed() * delta
			var to_t := GridManager.world_to_map(global_position + step)
			if to_t != from_t and not _step_ok(from_t, to_t):
				# JUMP dispatch: a jumper whose current WAYPOINT is leapable
				# (roof mount, roof-gap crossing, or a controlled drop) takes
				# the arc instead of fizzling at the ledge. The layered A* is
				# what put that waypoint there; walkers never get one.
				var wp_t := GridManager.world_to_map(target_position)
				if jump_height > 0.0 and can_jump_to(from_t, wp_t):
					_begin_jump(wp_t)
					return
				# Probe each slide axis with the FULL step magnitude actually
				# applied after the slide (velocity becomes a unit axis *
				# move_speed) — probing only the diagonal component would
				# approve slides that slip into cliff tiles at inside corners.
				var slid := false
				var full := step.length()
				if absf(step.x) > 0.001:
					var tx := GridManager.world_to_map(global_position + Vector2(signf(step.x) * full, 0.0))
					if tx == from_t or _step_ok(from_t, tx):
						move_dir = Vector2(signf(step.x), 0.0)
						slid = true
				if not slid and absf(step.y) > 0.001:
					var ty := GridManager.world_to_map(global_position + Vector2(0.0, signf(step.y) * full))
					if ty == from_t or _step_ok(from_t, ty):
						move_dir = Vector2(0.0, signf(step.y))
						slid = true
				if not slid:
					# Manual stuck accumulation: is_on_wall() is false against a
					# logical cliff, so the detector below never fires. Reuse the
					# fake-arrival contract so ActionQueue MOVE completion (reads
					# is_moving) advances cleanly.
					_movement_stuck_time += delta
					if _movement_stuck_time > 0.5:
						_movement_stuck_time = 0.0
						_nav_waypoints.clear()
						_nav_index = 0
						is_moving = false
						_announce_move_blocked("Too steep", "the ground is too steep")
						emit_signal("character_reached_target")
					return
			# No manual wall-glide here: with wall_min_slide_angle 0 the FLOATING
			# move_and_slide is magnitude-preserving — even a steep press slides
			# along the wall at full commanded speed. (An intent-projection that
			# redirected move_dir onto the wall tangent was tried and REMOVED:
			# it only knew about the wall on post-contact frames, so it strobed
			# press/parallel on alternate frames — near-zero net motion AND the
			# parallel frames broke contact, resetting the stuck timer below =
			# jitter in place forever. Only exact head-on and inside-corner
			# presses stop dead now, and the stuck escape handles those.)
			velocity = move_dir * walk_speed()
			var prev_pos := global_position
			move_and_slide()
			# unlocked doors give way when walked into (push_open self-guards
			# open/locked/paused) — NPCs and party alike; A* routes through
			# closed-unlocked doors (GridManager.door_pass), this is the shove
			# that makes the tile actually passable when the body arrives
			for ci in get_slide_collision_count():
				var pusher_col := get_slide_collision(ci).get_collider()
				if pusher_col is Door:
					# The pusher is the door's noise source, so HearingManager
					# can skip it and faction-filter a townsperson's shove.
					(pusher_col as Door).push_open(global_position, self)
			# Roof support check: a roof-walker carried off the footprint
			# (deflection / channel granularity at the true edge) falls.
			if on_roof:
				var ut := GridManager.world_to_map(global_position)
				if not GridManager.has_roof(ut):
					_begin_fall(GridManager.effective_elev(ut))
					return
			# Post-move validation: physics wall deflection (or a long frame)
			# can land us in a tile the pre-move probe never tested. Revert
			# rather than climb a cliff; the reverted frame counts as stuck so
			# the fake-arrival contract still terminates the MOVE. (Skipped on
			# a roof: the ground field under the footprint is irrelevant there;
			# the support check above already guards the rim.)
			if not on_roof and not GridManager.can_traverse(prev_pos, global_position):
				global_position = prev_pos
				velocity = Vector2.ZERO
				_movement_stuck_time += delta
				if _movement_stuck_time > 0.5:
					_movement_stuck_time = 0.0
					_nav_waypoints.clear()
					_nav_index = 0
					is_moving = false
					_announce_move_blocked("Too steep", "the ground is too steep")
					emit_signal("character_reached_target")
				return
			# Wall-stuck detection by NET PROGRESS, not per-frame displacement:
			# with wall_min_slide_angle 0 the slide is magnitude-preserving, so
			# a body converging on the perpendicular foot of a near-wall target
			# overshoots at FULL speed and flips slide direction every frame —
			# vibrating in place while a displacement test reads "moving fine"
			# (the playtest's eternal jitter). Stuck = wall contact while the
			# best distance-to-target this leg stops improving for 0.4s; then
			# REPATH to the final nav destination, and only a failed/exhausted
			# repath falls back to the fake arrival (the action queue's
			# MOVE-complete check reads is_moving).
			var actual_motion := (global_position - prev_pos).length()
			if target_position != _stuck_target:
				_stuck_target = target_position
				_stuck_best_dist = INF
				_movement_stuck_time = 0.0
			# 0.15s window: no-improvement-while-touching-a-wall is diagnostic
			# within a few frames (vibration/dead-stop stops improving at all;
			# a real glide improves every frame) — 0.4s made every escape a
			# visible stall ("get stuck, slide, get stuck, slide")
			var new_dist := global_position.distance_to(target_position)
			if new_dist < _stuck_best_dist - 0.5:
				_stuck_best_dist = new_dist
				_movement_stuck_time = 0.0
			elif is_on_wall():
				_movement_stuck_time += delta
				if _movement_stuck_time > 0.15:
					_movement_stuck_time = 0.0
					_stuck_repaths += 1
					if _stuck_repaths > 3 or not _try_stuck_repath():
						_nav_waypoints.clear()
						_nav_index = 0
						is_moving = false
						_announce_move_blocked()
						emit_signal("character_reached_target")
					return
			# Check if we just stepped onto an ice tile
			_check_ice_entry(move_dir)
			# Emit footstep sound + hearing event every FOOTSTEP_DISTANCE
			_accumulate_step(actual_motion)
		else:
			_movement_stuck_time = 0.0
			_stuck_repaths = 0
			# If the action queue is driving movement, let it handle waypoint
			# advancement — don't use _nav_waypoints which are for real-time input only
			if action_queue and action_queue.current_action != null:
				# Action queue's _is_action_complete() will advance or finish
				pass
			elif not _nav_waypoints.is_empty() and _nav_index < _nav_waypoints.size() - 1:
				# Real-time nav waypoints (middle-click drag)
				_nav_index += 1
				target_position = _nav_waypoints[_nav_index]
				target_rotation = (target_position - global_position).angle() + PI / 2
			else:
				_nav_waypoints.clear()
				_nav_index = 0
				is_moving = false
				emit_signal("character_reached_target")

	# Apply collision separation
	if collision_enabled:
		var separation = get_separation_vector()
		if separation.length() > 0.1:
			# Apply separation force (scaled by delta for smooth movement) —
			# capped below walk speed so a mover always keeps net progress
			# (the uncapped push used to outrun walking and grind marching
			# columns to a halt), and never over a cliff edge.
			var nudge: Vector2 = separation * min(1.0, delta * 10.0)
			# rate-based cap (px/s * delta): a per-frame constant floor would
			# EXCEED walk speed on high-refresh displays and reinstate the grind
			var nudge_cap: float = maxf(move_speed * 0.6, 60.0) * delta
			if nudge.length() > nudge_cap:
				nudge = nudge.normalized() * nudge_cap
			var cur_t := GridManager.world_to_map(global_position)
			var nudged: Vector2 = global_position + nudge
			var nudged_t := GridManager.world_to_map(nudged)
			# Layer-aware (_step_ok, not can_step): a roof-walker's nudge is gated
			# on the roof surface, so it can't be shoved onto the INF ground under
			# the footprint and embed in a wall. If a nudge does carry a
			# roof-walker off the footprint, it falls — same as a move would.
			if nudged_t == cur_t or _step_ok(cur_t, nudged_t):
				global_position = nudged
				if on_roof and not GridManager.has_roof(nudged_t):
					_begin_fall(GridManager.effective_elev(nudged_t))

# Wedged against a wall mid-path: re-plan to the final nav destination and
# keep walking. Returns false when no replan is possible (no waypoints — e.g.
# AI-driven single-target moves — or no path); the caller then falls back to
# the fake-arrival contract, which the AI answers with its own repath.
func _try_stuck_repath() -> bool:
	if _nav_waypoints.is_empty():
		return false
	var dest: Vector2 = _nav_waypoints[_nav_waypoints.size() - 1]
	var from_t := GridManager.world_to_map(global_position)
	var dest_t := GridManager.world_to_map(dest)
	if from_t == dest_t:
		return false
	var tile_path := GridManager.find_path(from_t, dest_t, jump_height, jump_range, on_roof)
	if tile_path.is_empty():
		return false
	_nav_waypoints.assign(GridManager.path_to_waypoints(tile_path))
	_nav_index = 0
	target_position = _nav_waypoints[0]
	target_rotation = (target_position - global_position).angle() + PI / 2
	return true

## A move the player ordered (selected character, or a party member's drawn
## plan) gave up against a wall or cliff. AI movement stays quiet: it re-paths
## and could repeat this every half second. A queued MOVE whose next
## waypoints are also inside the wall is announced once, not per waypoint.
## Cliffs pass "Too steep"; a wall or body in the way uses the defaults.
func _announce_move_blocked(short_text: String = "Path blocked", reason: String = "something is in the way") -> void:
	if not is_party_member():
		return
	var running_plan: bool = has_player_orders() and tactical_path != null and tactical_path.is_executing
	if not is_player_controlled and not running_plan:
		return
	# Forced movement (panic, fear, compulsion) isn't an order and re-paths
	# every second or two; a corner would repeat the notice for its whole span.
	for cond_id in ["panicked", "frightened", "transfixed", "incited"]:
		if condition_manager.has_active_condition(cond_id):
			return
	var move_id: int = action_queue.current_action.get_instance_id() if action_queue and action_queue.current_action != null else 0
	if move_id != 0 and move_id == _blocked_move_id:
		return
	_blocked_move_id = move_id
	notify(short_text, Color(1.0, 0.6, 0.4), "%s can't go that way: %s." % [Name, reason])


func _accumulate_step(distance_moved: float) -> void:
	_distance_since_last_step += distance_moved
	if _distance_since_last_step >= FOOTSTEP_DISTANCE:
		_distance_since_last_step = 0.0
		_emit_footstep()


## One footstep's loudness and what makes it up. The step itself
## (_emit_footstep: its sound and the HearingManager event NPCs hear) and every
## readout (party panel, noise rings) use this, so they always agree:
##   loudness = (floor_base x footwear_mult + gear) x race_mult x sneak_mult
func footstep_noise() -> Dictionary:
	var tile := GridManager.world_to_map(global_position)
	var floor_id := ""
	if "floors" in GridManager:
		floor_id = String(GridManager.floors.get(tile, ""))
	# On a roof the tile underneath is the room (or street) below, not what
	# the feet touch: every roof treads like timber.
	if on_roof:
		floor_id = "floor_wood"
	# Standing in a fluid (e.g. water) overrides the underlying floor for
	# footstep purposes.
	elif "fluids" in GridManager:
		var fluid_id := String(GridManager.fluids.get(tile, ""))
		if fluid_id != "":
			floor_id = "shallow_water"

	var floor_data: Dictionary = {}
	if floor_id != "":
		floor_data = FloorDatabase.floor_definitions.get(floor_id, {})

	var base_sound: float = float(floor_data.get("base_sound_level", 0.5))
	var sfx_key: String = String(floor_data.get("footstep_sfx", ""))

	var wears_boots := feet_equipment != null
	# Bare feet are notably quieter on the same surface; boots = 1.0 baseline.
	var footwear_mult := 1.0 if wears_boots else 0.5

	# Worn-item noise sums across all 5 equipment slots. Each EquipmentShape
	# exposes noise_per_step (its item's authored value, else a type/name guess).
	var item_noise := 0.0
	var gear_items: Array = []   # [name, noise] per piece that adds any
	for slot in [head_equipment, torso_equipment, back_equipment, legs_equipment, feet_equipment]:
		if slot and "noise_per_step" in slot:
			var n: float = slot.noise_per_step
			if n > 0.0:
				item_noise += n
				var item_data = slot.get_meta("item_data", {})
				gear_items.append([str(item_data.get("display_name", slot.equipment_name)) if item_data is Dictionary else str(slot.equipment_name), n])

	# walking_noise is the racial gait multiplier from races.json (0.3 for the
	# silent-footed up to 1.5 for the heavy) — set in load_from_data alongside
	# the other race stats. Sneaking scales the whole step again.
	var sneak_mult: float = SNEAK_NOISE_MULT if is_sneaking() else 1.0
	return {
		"floor_id": floor_id,
		"floor_name": "Roof" if on_roof else (str(floor_data.get("name", "ground")) if not floor_data.is_empty() else "ground"),
		"floor_base": base_sound,
		"wading": floor_id == "shallow_water",
		"boots": wears_boots,
		"footwear_mult": footwear_mult,
		"gear": item_noise,
		"gear_items": gear_items,
		"race_mult": walking_noise,
		"sneak_mult": sneak_mult,
		"loudness": (base_sound * footwear_mult + item_noise) * walking_noise * sneak_mult,
		"sfx_key": sfx_key,
	}

func _emit_footstep() -> void:
	var noise := footstep_noise()
	var loudness: float = noise["loudness"]

	if noise["sfx_key"] != "":
		var full_key := "%s_%s" % [noise["sfx_key"], "boots" if noise["boots"] else "bare"]
		# Map loudness to a reasonable dB range: ~1.0 -> 0dB, ~0.25 -> -12dB.
		var vol_db: float = linear_to_db(clamp(loudness, 0.05, 1.5))
		SfxManager.play(full_key, global_position, Vector2(0.9, 1.1), vol_db)
	HearingManager.emit(global_position, loudness, self)

	# Wading ripple: a character moving through a fluid tile pushes out a ring.
	if noise["wading"]:
		var game := get_tree().current_scene
		if game and "fluid_manager" in game and game.fluid_manager:
			game.fluid_manager.add_ripple(global_position, 0.55)


func _check_ice_entry(move_dir: Vector2) -> void:
	"""Check if the character just stepped onto an ice tile and begin sliding."""
	var current_tile = GridManager.world_to_map(global_position)
	var game = get_tree().current_scene
	if game and "surface_manager" in game and game.surface_manager:
		if game.surface_manager.is_ice_at(current_tile):
			_begin_ice_slide(move_dir)

func _begin_ice_slide(direction: Vector2) -> void:
	"""Start sliding on ice in the given direction."""
	if direction.length() < 0.01:
		return
	# Snap direction to cardinal (4-directional) for clean grid-based sliding
	if abs(direction.x) >= abs(direction.y):
		_ice_slide_direction = Vector2(sign(direction.x), 0)
	else:
		_ice_slide_direction = Vector2(0, sign(direction.y))
	_ice_slide_speed = move_speed * 1.3  # Slightly faster on ice
	is_ice_sliding = true
	SfxManager.play_throttled("ice_slip_%d" % get_instance_id(), 1.0, "ice_crack",
		global_position, Vector2(0.95, 1.1), -10.0)
	# Cancel existing pathfinding — player has lost control
	_nav_waypoints.clear()
	_nav_index = 0
	var had_plan := _drop_plan_on_lost_control()
	if is_party_member():
		notify("Slipped!", Color.LIGHT_BLUE,
			"%s slips on the ice; the rest of their plan is cancelled." % Name if had_plan else "")

## Control is lost (ice slide, fall): cancel the whole plan, including the
## MOVE driving it, or that MOVE resumes the stale route once the slide or
## fall ends. The drawn path goes at once too. True if anything was planned.
func _drop_plan_on_lost_control() -> bool:
	var had_plan := tactical_path != null and tactical_path.is_executing and not tactical_path.is_empty()
	if action_queue and (action_queue.current_action != null or action_queue.get_queue_size() > 0):
		had_plan = true
		action_queue.cancel_all()
	_clear_tactical_path_if_executing()
	return had_plan

func _update_ice_slide(delta: float) -> void:
	"""Move the character in a straight line while on ice. Stops on hitting a
	wall (via physics) or an UP-cliff; slides OFF a down-ledge into a fall."""
	var ice_step := _ice_slide_direction * _ice_slide_speed * delta
	if _forced_drop_check(ice_step):
		is_ice_sliding = false
		_ice_slide_direction = Vector2.ZERO
		_ice_slide_speed = 0.0
		return
	if not _forced_step_ok(global_position, global_position + ice_step):
		_end_ice_slide()
		return
	velocity = _ice_slide_direction * _ice_slide_speed
	move_and_slide()
	if is_on_wall():
		_end_ice_slide()
		return
	var current_tile = GridManager.world_to_map(global_position)
	var game = get_tree().current_scene
	if game and "surface_manager" in game and game.surface_manager:
		if not game.surface_manager.is_ice_at(current_tile):
			_end_ice_slide()

func _end_ice_slide() -> void:
	"""Stop ice sliding and resume normal movement control."""
	is_ice_sliding = false
	_ice_slide_direction = Vector2.ZERO
	_ice_slide_speed = 0.0
	is_moving = false
	emit_signal("character_reached_target")

## Defensive cap on knockback velocity. Prevents runaway acceleration from
## per-frame force fields (e.g. INVERSE_SQUARE near a singularity) launching
## characters off the map at thousands of pixels per frame. Tuned for
## visible-but-bounded knockback distance under knockback_friction=150.
const MAX_KNOCKBACK_SPEED: float = 800.0
## Knockback slower than this stops at a wall without the slam sound.
const WALL_SLAM_SFX_MIN_SPEED: float = 150.0

func apply_external_force(force: Vector2, duration: float = 0.1) -> void:
	"""Canonical entry point for non-melee force application (force fields,
	ability knockbacks, etc.). Integrates `force` over `duration` seconds
	into knockback_velocity; the knockback update loop drains it via friction
	and overrides regular movement until it reaches zero. Velocity is clamped
	to MAX_KNOCKBACK_SPEED so accumulated forces can't reach escape velocity."""
	knockback_velocity += force * duration
	if knockback_velocity.length() > MAX_KNOCKBACK_SPEED:
		knockback_velocity = knockback_velocity.normalized() * MAX_KNOCKBACK_SPEED
	knockback_active = true

## Where this body would come to rest if `force` were applied to it right now.
## Closed-form mirror of apply_external_force + _update_knockback: the impulse
## becomes v0 = min(|force| * duration, MAX_KNOCKBACK_SPEED), then move_toward
## drains it LINEARLY at knockback_friction, so the body travels the area under
## that ramp — v0^2 / (2 * friction). Then clipped at the first wall, using the
## same GridManager sweep that stops the real thing.
##
## Deliberately approximate in two places the planning UI can live with: a
## down-ledge converts the momentum into a fall (_forced_drop_check) and
## move_and_slide lets a body slide along a structure it clips. Both make the
## real landing differ from the ghost; neither is worth simulating per frame.
func predict_knockback_landing(force: Vector2, duration: float = 0.25) -> Vector2:
	if force == Vector2.ZERO or knockback_friction <= 0.0:
		return global_position
	var v0: float = minf(force.length() * duration, MAX_KNOCKBACK_SPEED)
	var distance: float = (v0 * v0) / (2.0 * knockback_friction)
	return _clip_to_traversable(global_position, global_position + force.normalized() * distance)

## Last point along `from`→`to` still reachable without crossing a wall or cliff.
func _clip_to_traversable(from: Vector2, to: Vector2) -> Vector2:
	var total := from.distance_to(to)
	if total < 1.0:
		return to
	var step: float = maxf(float(GridManager.TILE_SIZE) * 0.45, 4.0)
	var dir := (to - from) / total
	var travelled := 0.0
	var last := from
	while travelled < total:
		var next_dist: float = minf(travelled + step, total)
		var next := from + dir * next_dist
		if not _forced_step_ok(last, next):
			return last
		last = next
		travelled = next_dist
	return to

func _update_knockback(delta: float) -> void:
	if knockback_velocity.length() > 0.0:
		# Knocked OFF a down-ledge/roof rim: momentum carries the body over
		# into a fall. An UP-cliff still stops knockback dead. can_traverse
		# samples the whole segment: at 800px/s a frame hitch spans >1 tile
		# and an endpoint check would tunnel across a ravine.
		var kb_step := knockback_velocity * delta
		if _forced_drop_check(kb_step):
			knockback_active = false
			knockback_velocity = Vector2.ZERO
			return
		if not _forced_step_ok(global_position, global_position + kb_step):
			# Slammed into the wall. A force field pinning someone there
			# re-stops them every frame at a crawl, below the threshold.
			if knockback_velocity.length() >= WALL_SLAM_SFX_MIN_SPEED:
				SfxManager.play_throttled("wall_slam_%d" % get_instance_id(), 0.6, "armor-impact",
					global_position, Vector2(0.85, 1.0), -4.0)
			knockback_active = false
			knockback_velocity = Vector2.ZERO
			return
		knockback_velocity = knockback_velocity.move_toward(Vector2.ZERO, knockback_friction * delta)
		velocity = knockback_velocity
		move_and_slide()
	else:
		knockback_active = false
		knockback_velocity = Vector2.ZERO

func dash_to(target_pos: Vector2, speed: float, on_complete: Callable = Callable()) -> void:
	"""Drive the character at `speed` toward `target_pos` via move_and_slide
	(so walls actually stop the dash). Calls `on_complete` when the target is
	reached, when blocked against a wall, or when a duration safety net
	fires."""
	var to_target := target_pos - global_position
	var distance := to_target.length()
	if distance < 1.0 or speed <= 0.0:
		if on_complete.is_valid():
			on_complete.call()
		return
	_dash_motion_dir = to_target / distance
	_dash_motion_speed = speed
	_dash_motion_remaining = distance
	# Safety timeout — 50% over the no-obstruction transit time. Belt-and-
	# suspenders against the stuck-on-wall detection missing an edge case.
	_dash_motion_max_time = (distance / speed) * 1.5
	_dash_motion_elapsed = 0.0
	_dash_motion_on_complete = on_complete
	_dash_motion_active = true

func _update_dash_motion(delta: float) -> void:
	_dash_motion_elapsed += delta
	# A dash OFF a down-ledge becomes a fall — _end_dash_motion runs FIRST so
	# the owning ability's on_complete still fires. An UP-cliff ends the dash
	# as before (segment-sampled: dashes run at 600-700px/s and an endpoint-
	# only check would tunnel across one-tile gaps on hitches).
	var dash_step := _dash_motion_dir * _dash_motion_speed * delta
	if _forced_drop_check(dash_step):
		_end_dash_motion()   # fires on_complete; doesn't touch the fall state
		return
	if not _forced_step_ok(global_position, global_position + dash_step):
		_end_dash_motion()
		return
	velocity = _dash_motion_dir * _dash_motion_speed
	var prev_pos := global_position
	move_and_slide()
	var actual_motion := (global_position - prev_pos).length()
	_dash_motion_remaining -= actual_motion
	var arrived := _dash_motion_remaining <= 0.0
	# blocked = no progress ALONG the dash axis: with wall_min_slide_angle 0
	# the body glides on oblique wall hits, so raw displacement no longer
	# collapses against a wall (the old dead-stop assumption). Delta-scaled
	# like the walk stuck test. Genuinely glancing deflections keep going.
	var along := (global_position - prev_pos).dot(_dash_motion_dir)
	var blocked := is_on_wall() and along < _dash_motion_speed * delta * 0.35
	var timed_out := _dash_motion_elapsed >= _dash_motion_max_time
	if arrived or blocked or timed_out:
		_end_dash_motion()

func _end_dash_motion() -> void:
	_dash_motion_active = false
	_dash_motion_dir = Vector2.ZERO
	_dash_motion_speed = 0.0
	_dash_motion_remaining = 0.0
	_dash_motion_max_time = 0.0
	_dash_motion_elapsed = 0.0
	var cb := _dash_motion_on_complete
	_dash_motion_on_complete = Callable()
	if cb.is_valid():
		cb.call()


# --- jump / fall (rooftop traversal; see GridManager's roof layer) -----------

# Layer-aware step gate: a roof-walker steps on the roof surface, everyone
# else on the ground/deck surface. Dead code (on_roof false) for non-jumpers.
func _step_ok(a: Vector2i, b: Vector2i) -> bool:
	return GridManager.can_step_roof(a, b) if on_roof else GridManager.can_step(a, b)


# Mirrors the planner's jump edges: cardinal, within jump_range, target tile
# pathable, and the TARGET SURFACE (roof if roofed, else ground/deck) rises at
# most jump_height above us. Falling rises are negative -> always allowed (a
# jumper may leap DOWN any distance; the landing applies fall damage), except
# into deep water (no swimming).
func can_jump_to(from_t: Vector2i, to_t: Vector2i) -> bool:
	if jump_height <= 0.001:
		return false
	var dt := to_t - from_t
	if (dt.x != 0 and dt.y != 0) or maxi(absi(dt.x), absi(dt.y)) > jump_range or dt == Vector2i.ZERO:
		return false
	# roof landings float above ground obstacles (real roofs sit over INF wall
	# tiles); only GROUND landings need a pathable tile, never solid rock and
	# never deep water (the planner's ground jump edges carry the same vetoes;
	# deep water is GridManager.is_deep_water, relative to the water's own
	# surface on a map with the open-water layer: P3-D)
	if not GridManager.has_roof(to_t) and (GridManager.grid_costs.get(to_t, INF) == INF
			or GridManager.is_solid_rock(to_t) or GridManager.is_deep_water(to_t)):
		return false
	var target_surface := GridManager.roof_at(to_t) if GridManager.has_roof(to_t) else GridManager.effective_elev(to_t)
	return target_surface - current_elevation <= jump_height


func _begin_jump(to_t: Vector2i) -> void:
	var to_world := GridManager.map_to_world(to_t)
	_jump_from = global_position
	_jump_to_world = to_world
	_jump_target_on_roof = GridManager.has_roof(to_t)
	_jump_target_surface = GridManager.roof_at(to_t) if _jump_target_on_roof else GridManager.effective_elev(to_t)
	# Snapshot the takeoff surface NOW: the per-frame _refresh_elevation is
	# suppressed while airborne, but capturing here also guards against any
	# other mid-arc mutation of current_elevation (else a controlled drop reads
	# takeoff == landing and deals zero fall damage).
	_jump_takeoff_elev = current_elevation
	_jump_duration = maxf(0.12, _jump_from.distance_to(to_world) / maxf(1.0, move_speed * 1.5))
	_jump_elapsed = 0.0
	# the arc deliberately clears walls/gaps: suspend hard structure collision
	# for its duration (restored on landing)
	_jump_saved_mask = collision_mask
	collision_mask &= ~CollisionLayers.STRUCTURES
	_jump_active = true


func _update_jump_motion(delta: float) -> void:
	_jump_elapsed += delta
	var f := clampf(_jump_elapsed / maxf(0.001, _jump_duration), 0.0, 1.0)
	global_position = _jump_from.lerp(_jump_to_world, f)
	if f >= 1.0:
		_end_jump()


func _end_jump() -> void:
	global_position = _jump_to_world
	collision_mask = _jump_saved_mask
	_jump_active = false
	var takeoff := _jump_takeoff_elev
	on_roof = _jump_target_on_roof
	_refresh_elevation()
	_play_landing()
	# a controlled big drop still lands hard
	_apply_fall_damage(takeoff - _jump_target_surface)


# Control is lost mid-air: nav cancels; the queue is released on landing.
func _begin_fall(to_elev: float) -> void:
	_fall_from_elev = current_elevation
	_fall_to_elev = to_elev
	_fall_duration = 0.18
	_fall_elapsed = 0.0
	_fall_active = true
	_nav_waypoints.clear()
	_nav_index = 0
	is_moving = false
	# Control is lost — drop the whole plan (same as an ice slide), the driving
	# MOVE included. Else the MOVE's `not is_moving` completion check advances
	# the waypoint mid-fall and the now-stale path resumes from the landing surface.
	if _drop_plan_on_lost_control() and is_party_member():
		# The fall itself is visible; any damage is labelled on landing.
		GameLog.add_entry("%s falls; the rest of their plan is cancelled." % Name)


func _update_fall_motion(delta: float) -> void:
	_fall_elapsed += delta
	if _fall_elapsed >= _fall_duration:
		_end_fall()


func _end_fall() -> void:
	_fall_active = false
	on_roof = false
	_refresh_elevation()
	_play_landing()
	_apply_fall_damage(_fall_from_elev - _fall_to_elev)
	emit_signal("character_reached_target")   # release any driving queue/nav


## A jump or fall touching down: a thud the AI hears too (a little over a
## footstep's 0.3), so a rooftop runner is not silent where they land.
func _play_landing() -> void:
	SfxManager.play("land_thud", global_position, Vector2(0.9, 1.1), -6.0)
	HearingManager.emit(global_position, 0.4, self)


# The forced-mover (ice/knockback/dash, knockback preview) step gate:
# can_traverse, and never INTO deep water (no swimming: a body knocked off the
# quay would be soft-locked on the seabed). Identical to can_traverse on maps
# without deep water: without the open-water layer is_deep_water is relief-map
# only; with it (contract 3) a river is deep below its own surface, off a
# bridge deck too (P3-D).
func _forced_step_ok(from_pos: Vector2, to_pos: Vector2) -> bool:
	return GridManager.can_traverse(from_pos, to_pos) \
		and not GridManager.segment_enters_deep_water(from_pos, to_pos)


# Forced movers (ice/knockback/dash) carry a body OFF a down-ledge into a fall
# instead of dead-stopping at the rim. Returns true when a fall began (the
# caller must end its frame). UP-cliffs keep the existing can_traverse stop.
# Deep water is never a fall destination: the check bails (false) and the
# caller's _forced_step_ok dead-stops the body at the rim.
func _forced_drop_check(step_vec: Vector2) -> bool:
	# Segment-sample like can_traverse: a forced mover can span more than one
	# tile per frame (knockback ~800px/s, frame hitches), so an endpoint-only
	# test tunnels through walls and lands the body INSIDE an impassable tile.
	# Walk the path tile by tile; fall off the FIRST down-ledge; a wall or an
	# up-cliff before any ledge returns false so can_traverse dead-stops.
	var start := global_position
	var dist := step_vec.length()
	if dist < 0.001:
		return false
	var steps := int(ceil(dist / (GridManager.TILE_SIZE * 0.45)))
	var prev_t := GridManager.world_to_map(start)
	var prev_elev := current_elevation
	for i in range(1, steps + 1):
		var p := start + step_vec * (float(i) / float(steps))
		var t := GridManager.world_to_map(p)
		if t == prev_t:
			continue
		var t_roof: bool = on_roof and GridManager.has_roof(t)
		# a wall (or solid rock) stops the body before any rim — bail so the
		# caller dead-stops
		if not t_roof and (GridManager.grid_costs.get(t, INF) == INF or GridManager.is_solid_rock(t)):
			return false
		# so does the sea (unless we are already in it)
		if not t_roof and GridManager.is_deep_water(t) and not GridManager.is_deep_water(prev_t):
			return false
		var t_elev := GridManager.roof_at(t) if t_roof else GridManager.effective_elev(t)
		if prev_elev - t_elev > GridManager.MAX_STEP_STORIES:
			# down-ledge: stop at this tile's near edge, then fall
			global_position = p
			_begin_fall(t_elev)
			return true
		if t_elev - prev_elev > GridManager.MAX_STEP_STORIES:
			return false   # up-cliff before any drop
		prev_t = t
		prev_elev = t_elev
	return false


# Damage only ever comes from an actual jump landing or fall state, so ramps
# (walked step by step) and warps/spawns are free by construction.
# fall_damage_for is pure/deterministic (harness-testable); take_damage may
# layer its own limb/condition effects on top of the base amount.
func fall_damage_for(drop: float) -> int:
	if drop <= GridManager.FALL_SAFE_STORIES:
		return 0
	return int(round((drop - GridManager.FALL_SAFE_STORIES) * GridManager.FALL_DMG_PER_STORY * fall_damage_mult))


func _apply_fall_damage(drop: float) -> void:
	var dmg := fall_damage_for(drop)
	if dmg > 0:
		var dealt := take_damage({"bludgeoning": dmg}, global_position, null, LimbType.LEFT_LEG)
		# Over the landing thud: this one hurt.
		if dealt > 0:
			SfxManager.play("stun_impact", global_position, Vector2(0.9, 1.0), -4.0)
		# Name the source next to the bare damage number. NPCs the party
		# doesn't see stay quiet.
		if dealt > 0 and _announces_to_party():
			notify("Fall", Color.LIGHT_GRAY, "%s takes %d damage from the fall." % [Name, dealt])

func _update_arm_ik() -> void:
	# Skip for armless quadrupeds
	if body_type == BodyType.QUADRUPED and not has_arms:
		return

	# Shoulder positions - at the sides and toward the back
	var shoulder_base_y = -body_length * 0.35 if (body_type == BodyType.QUADRUPED and has_arms) else shoulder_y_offset
	var left_shoulder = Vector2(-body_width / 2, shoulder_base_y)
	var right_shoulder = Vector2(body_width / 2, shoulder_base_y)
	var arm_scale_factor = 0.5 if (body_type == BodyType.QUADRUPED and has_arms) else 1.0
	var arm_length = (ARM_SEGMENT_LENGTHS[0] + ARM_SEGMENT_LENGTHS[1] + ARM_SEGMENT_LENGTHS[2]) * arm_scale_factor
	
	# Get attack animation offset and body rotation if attacking
	var attack_offset = Vector2.ZERO
	var body_rotation = 0.0
	
	# Determine which hand is currently active/dominant
	var is_off_hand = current_hand == "Off"
	
	if attack_animator and attack_animator.is_attacking:
		attack_offset = attack_animator.get_arm_offset()
		body_rotation = attack_animator.get_body_rotation()
	
	# Apply body rotation to shoulders
	if body_rotation != 0.0:
		left_shoulder = left_shoulder.rotated(body_rotation)
		right_shoulder = right_shoulder.rotated(body_rotation)
	
	# Check if we are in a "combat state" (attacking or holding a weapon)
	# (Updated condition to check for EITHER weapon or active attack)
	var in_combat_stance = (current_main_hand_item != null) or (current_off_hand_item != null) or (attack_animator and attack_animator.is_attacking)

	if in_combat_stance:
		# Define the "Active" arm base target (bent arm close to body)
		# If Off-Hand, we flip the X offset to the left side
		var active_base_x = -arm_length * 0.05 if is_off_hand else arm_length * 0.05
		var base_target = Vector2(active_base_x, -arm_length * 0.5)
		
		# Apply body rotation to the base target
		if body_rotation != 0.0:
			base_target = base_target.rotated(body_rotation)
		
		# Define the "Ready" arm base (the non-attacking hand)
		# If Off-Hand is active, Right arm is "Ready". If Main is active, Left arm is "Ready".
		var ready_shoulder = right_shoulder if is_off_hand else left_shoulder
		
		# Flip the X offset for the ready position if we are checking the Right arm
		var ready_x_offset = -arm_length * 0.2 if is_off_hand else arm_length * 0.2
		var ready_base = ready_shoulder + Vector2(ready_x_offset, -arm_length * 0.5)
		
		if body_rotation != 0.0:
			ready_base = ready_base.rotated(body_rotation * 0.3)
		
		# ASSIGN TARGETS BASED ON HAND
		if is_off_hand:
			# Left Arm gets the Attack Offset
			left_arm_target = base_target + attack_offset
			# Right Arm is in Ready position
			right_arm_target = ready_base
		else:
			# Right Arm gets the Attack Offset
			right_arm_target = base_target + attack_offset
			# Left Arm is in Ready position
			left_arm_target = ready_base

		# Two-handed weapon override: off-hand tracks weapon instead of "ready" position
		if _main_hand_is_two_handed() and not is_off_hand:
			if attack_animator and attack_animator.is_attacking:
				var off_hand_two_handed = attack_animator.get_off_arm_offset_two_handed()
				if off_hand_two_handed != Vector2.ZERO:
					var off_base = Vector2(-arm_length * 0.05, -arm_length * 0.5)
					if body_rotation != 0.0:
						off_base = off_base.rotated(body_rotation)
					left_arm_target = off_base + off_hand_two_handed
			else:
				# Idle with two-handed: off-hand grips near main hand on weapon
				left_arm_target = right_arm_target + Vector2(-6, 4)

	else:
		# Rest positions: arms curling forward and inward (hands near front of body).
		# The offset is in body-local coords (forward = -Y), so rotate it by
		# body_rotation so the rest pose tracks the torso's facing direction.
		# No-op when body_rotation == 0 (currently always the case in this
		# branch since it requires no-weapon-and-not-attacking), but keeps the
		# stance correct if body_rotation is ever set outside attacks.
		var left_rest_offset = Vector2(arm_length * 0.3, -arm_length * 0.6)
		var right_rest_offset = Vector2(-arm_length * 0.3, -arm_length * 0.6)
		if body_rotation != 0.0:
			left_rest_offset = left_rest_offset.rotated(body_rotation)
			right_rest_offset = right_rest_offset.rotated(body_rotation)
		left_arm_target = left_shoulder + left_rest_offset
		right_arm_target = right_shoulder + right_rest_offset
	
	# Solve IK for both arms
	_solve_arm_ik(left_arm_joints, left_arm_target, true)
	_solve_arm_ik(right_arm_joints, right_arm_target, false)

func _solve_arm_ik(joints: Array[Vector2], target: Vector2, is_left: bool) -> void:
	var shoulder_pos = Vector2(-body_width / 2, shoulder_y_offset) if is_left else Vector2(body_width / 2, shoulder_y_offset)
	
	for _iter in range(IK_ITERATIONS):
		# Forward pass: end to base
		joints[-1] = target
		for i in range(ARM_SEGMENT_LENGTHS.size() - 1, -1, -1):
			var dir = (joints[i] - joints[i + 1]).normalized()
			joints[i] = joints[i + 1] + dir * ARM_SEGMENT_LENGTHS[i]
		
		# Backward pass: base to end
		joints[0] = shoulder_pos
		for i in range(ARM_SEGMENT_LENGTHS.size()):
			var dir = (joints[i + 1] - joints[i]).normalized()
			var constrained = _apply_arm_constraint(joints, i, dir, is_left)
			joints[i + 1] = joints[i] + constrained * ARM_SEGMENT_LENGTHS[i]

func _apply_arm_constraint(joints: Array[Vector2], joint_idx: int, direction: Vector2, is_left: bool) -> Vector2:
	var angle = direction.angle()
	
	# Get parent angle
	var parent_angle: float
	if joint_idx == 0:
		# Shoulder: default arm direction is outward horizontally
		if is_left:
			parent_angle = PI  # 180 degrees (pointing left)
		else:
			parent_angle = 0.0  # 0 degrees (pointing right)
	else:
		var parent_dir = joints[joint_idx] - joints[joint_idx - 1]
		parent_angle = parent_dir.angle()
	
	var relative_angle = angle - parent_angle
	
	# Normalize
	while relative_angle > PI:
		relative_angle -= TAU
	while relative_angle < -PI:
		relative_angle += TAU
	
	# Apply constraints
	var constraint = ARM_JOINT_CONSTRAINTS[joint_idx]
	var min_ang = deg_to_rad(constraint.x)
	var max_ang = deg_to_rad(constraint.y)
	
	if is_left:
		# Mirror the constraints for left arm
		var temp = -max_ang
		max_ang = -min_ang
		min_ang = temp
	
	relative_angle = clamp(relative_angle, min_ang, max_ang)
	
	return Vector2.from_angle(parent_angle + relative_angle)

func _update_arm_visuals() -> void:
	if left_arm:
		left_arm.clear_points()
		for joint in left_arm_joints:
			left_arm.add_point(joint)

	if right_arm:
		right_arm.clear_points()
		for joint in right_arm_joints:
			right_arm.add_point(joint)

	if body_part_sprites:
		body_part_sprites.update_arms(left_arm_joints, right_arm_joints)

	if skeletal_rig:
		var brot: float = 0.0
		if attack_animator and attack_animator.is_attacking:
			brot = attack_animator.get_body_rotation()
		skeletal_rig.update_pose(brot, left_arm_joints, right_arm_joints)

func _update_weapon_position() -> void:
	# Position weapon at the right hand (last joint of right arm)
	# When using sprite overlays, nudge weapon slightly toward elbow so the grip
	# aligns with the visual hand in the forearm sprite (which ends before the joint)
	var hand_pullback: float = 0.0
	if body_part_sprites and use_sprite_overlays:
		hand_pullback = 0.12  # fraction of last segment to pull back

	if left_arm_joints.size() > 0:
		var off_hand_pos = left_arm_joints[-1]
		if hand_pullback > 0 and left_arm_joints.size() >= 2:
			off_hand_pos = off_hand_pos.lerp(left_arm_joints[-2], hand_pullback)
		off_hand_holder.position = off_hand_pos
		var off_hand_attack_rotation = 0.0
		if attack_animator and attack_animator.is_attacking:
			off_hand_attack_rotation = attack_animator.get_weapon_rotation()

	if right_arm_joints.size() > 0:
		var main_hand_pos = right_arm_joints[-1]
		if hand_pullback > 0 and right_arm_joints.size() >= 2:
			main_hand_pos = main_hand_pos.lerp(right_arm_joints[-2], hand_pullback)
		main_hand_holder.position = main_hand_pos
		
		# Apply attack animation rotation if attacking
		var main_hand_attack_rotation = 0.0
		if attack_animator and attack_animator.is_attacking:
			main_hand_attack_rotation = attack_animator.get_weapon_rotation()
		
		main_hand_holder.rotation = main_hand_attack_rotation
	# Rig characters set holder z_index 20 (above the mesh); restore the
	# legacy default here so a rig->legacy rebuild can't leave it raised.
	main_hand_holder.z_index = 0
	off_hand_holder.z_index = 0

func _on_active_weapon_changed(weapon, hand) -> void:
	# Determine the holder for this hand
	var holder = main_hand_holder if hand == "Main" else off_hand_holder

	if _rig2 != null:
		_rig2.release_weapons()   # the outgoing weapon gets its own sprite transform back
	# While-drawn conditions: whatever the OLD weapon granted goes away first.
	_remove_drawn_weapon_conditions(hand)

	# Remove ALL children from the holder (the old item). Don't free — still in inventory.
	for child in holder.get_children():
		# If the previous child was a WeaponShape, deactivate its hitbox and
		# clear its holder back-reference so it can't fire any further hits.
		if child is WeaponShape:
			if child.hitbox:
				child.hitbox.monitoring = false
			child.holder = null
		holder.remove_child(child)

	# Update the character reference
	if hand == "Main":
		current_main_hand_item = weapon
	else:
		current_off_hand_item = weapon

	# Add new weapon/ability to holder
	if weapon != null:
		holder.add_child(weapon)
		if weapon is WeaponShape:
			weapon.holder = self
			_apply_drawn_weapon_conditions(weapon, hand)
		var grip_offset = weapon.get_grip_offset_for_hand()
		weapon.position = grip_offset
		# Render below the forearm/hand sprites (z = -2) so the hand visually grips the weapon
		weapon.z_index = -3
	emit_signal("weapon_changed", weapon)


# ---- while-drawn item conditions (Winter's Grip, Pensword ink, torches...) ----
# adds_condition_on_equip on a WEAPON means "while this is in your hand":
# applied permanent on draw, stripped on stow/swap/disarm. Armor pieces get the
# same treatment per-slot in equip_equipment/unequip_slot.
var _drawn_weapon_conditions := {}  # hand -> Array[String] of condition ids we applied

## Item helpers (condition ids, worn-pack slots, light) shared with the
## inventory, the item tooltips and WeaponShape.
const EquipmentEffects = preload("res://Items/equipment_effects.gd")

func _resolve_equip_condition_ids(raw) -> Array:
	# Items author display-style names ("Inspired"); condition ids are
	# lowercase_snake. EquipmentEffects normalises them, and skips unregistered
	# ids with one warning instead of letting apply_condition push per-frame
	# errors. The item tooltips read effects through the same resolver.
	return EquipmentEffects.resolve_condition_ids(raw)

func _apply_drawn_weapon_conditions(weapon: WeaponShape, hand: String) -> void:
	if condition_manager == null:
		return
	var applied: Array = []
	for key in _resolve_equip_condition_ids(weapon.adds_condition_on_equip):
		if condition_manager.apply_condition(key, self, 1, -1.0):
			applied.append(key)
	if not applied.is_empty():
		_drawn_weapon_conditions[hand] = applied

func _remove_drawn_weapon_conditions(hand: String) -> void:
	if condition_manager == null or not _drawn_weapon_conditions.has(hand):
		_drawn_weapon_conditions.erase(hand)
		return
	for cid in _drawn_weapon_conditions[hand]:
		condition_manager.remove_condition(cid)
		# Also strip anything the drawn condition chained into (a triggered
		# apply_condition like Winter's Grip's bite, or a transforms_into) —
		# the wielder shouldn't keep freezing after sheathing the sword.
		var tmpl = ConditionManager.condition_registry.get(cid)
		if tmpl:
			for te in tmpl.triggered_effects:
				if te is Dictionary and str(te.get("type", "")) == "apply_condition" and te.has("condition_id"):
					condition_manager.remove_condition(str(te["condition_id"]))
			if tmpl.transforms_into is Dictionary and tmpl.transforms_into.has("id"):
				condition_manager.remove_condition(str(tmpl.transforms_into["id"]))
	_drawn_weapon_conditions.erase(hand)

func _on_attack_hit(hand) -> void:
	# Character melee damage resolves HERE, at the animation's hit frame, via an
	# explicit reach + arc test — not via the weapon's Area2D, which is parented
	# to the rig hand and swept an arc offset off this character's facing.
	# Duck-typed on the scene root the same way WeaponShape's hitbox is, so the
	# headless combat harnesses can stub it.
	var combat_manager: Node = get_tree().current_scene
	if combat_manager != null and combat_manager.has_method("resolve_melee_swing"):
		combat_manager.resolve_melee_swing(self, String(hand))
	if hand== "Main":
	# Called when attack hits (at the impact frame)
		if current_main_hand_item:
			emit_signal("attack_hit", current_main_hand_item.base_damage, current_main_hand_item.primary_damage_type)
		else:
			emit_signal("attack_hit", unarmed_strike_damage, unarmed_strike_damage_type)
	if hand == "Off":
		# Gate on the SAME hand that gets read: this used to check the main hand
		# and then dereference the off-hand item — a null-deref for an off-hand
		# punch thrown while a main-hand weapon was held.
		if current_off_hand_item:
			emit_signal("attack_hit", current_off_hand_item.base_damage, current_off_hand_item.primary_damage_type)
		else:
			emit_signal("attack_hit", unarmed_strike_damage, unarmed_strike_damage_type)

func _on_attack_finished() -> void:
	attack_animator.is_attacking = false
	# Release the attack's IK aim pose and stash (fires on interrupts too).
	# Owner-scoped: never drops a cast's hold.
	_rig_ik_release("attack")

func get_weapon_tip_world_position() -> Vector2:
	var weapon = current_main_hand_item if current_hand == "Main" else current_off_hand_item
	if weapon and weapon.has_method("get_tip_local_position"):
		return weapon.to_global(weapon.get_tip_local_position())
	# Fallback: use hand position
	var joints = right_arm_joints if current_hand == "Main" else left_arm_joints
	if joints.size() > 0:
		return to_global(joints[-1])
	return global_position

# ===== PUBLIC ATTACK API =====

func attack(Ability:String= "Main", aim_point = null, aim_node: Node2D = null) -> void:
	"""Perform an attack with current weapon. aim_point/aim_node (optional) name
	the attack's target; committed to the aim stash only once the attack really
	starts, so a refused attack can't redirect an in-flight one."""
	# Stunned / Frozen / Apathetic / Unconscious ("incapacitate"): no attacks.
	# Say why, as Infatuated does below.
	var incap := get_incapacitating_condition()
	if incap != null:
		var incap_name: String = incap.condition.display_name if incap.condition and incap.condition.display_name != "" else "Incapacitated"
		_announce_attack_refusal(incap_name, "%s can't attack: %s." % [Name, incap_name])
		return
	# Infatuated: refuse to swing if infatuation source is in front and in melee range
	if condition_manager.has_active_condition("infatuated"):
		var inf_instance = condition_manager.conditions.get("infatuated")
		if inf_instance and is_instance_valid(inf_instance.source):
			var to_source = inf_instance.source.global_position - global_position
			var dist = to_source.length()
			if dist <= 150.0:  # Within melee engagement range
				var facing = Vector2.UP.rotated(rotation)
				var angle = abs(facing.angle_to(to_source.normalized()))
				if angle < PI / 2:  # Source is in the forward arc
					# Logged once per Infatuated; an attack the player ordered
					# still gets the floating notice each time (AI retries stay quiet).
					# Only where the party sees the one refusing, and the charmer
					# is named only when seen too (round 6: no unseen NPC named).
					if not inf_instance.custom_data.get("refusal_logged", false) and _announces_to_party():
						inf_instance.custom_data["refusal_logged"] = true
						var charmer = inf_instance.source
						var charmer_name: String = charmer.Name if (not charmer.has_method("_announces_to_party") or charmer._announces_to_party()) else "someone unseen"
						GameLog.add_entry("%s can't bring themselves to attack %s." % [Name, charmer_name])
					_announce_attack_refusal("Infatuated", "")
					return
	if Ability == "Main":
		if attack_animator.is_attacking:
			return  # Already attacking
		# No ammo: don't draw (or make noise) for a shot that can't be fired
		if not _has_ammo_for(current_main_hand_item):
			return

		# Get damage type from weapon and start appropriate animation
		var damage_type
		if current_main_hand_item != null:
			damage_type = current_main_hand_item.primary_damage_type
		else:
			damage_type = unarmed_strike_damage_type
		_play_swing_sound(current_main_hand_item, str(damage_type))
		# Swing makes noise even on miss — broadcast for AI hearing. Weapon
		# DISCHARGES carry: a gunshot is a map-wide event, not a knife swish
		# (1.9 > LOUD_SOUND_THRESHOLD 1.2, so it also wakes AT_EASE listeners;
		# 0.5 could not, which is why bandits ignored a firefight next door).
		var swing_loud := 0.5
		if damage_type == "ranged_bullet":
			swing_loud = 1.9
		elif damage_type == "ranged_arrow":
			swing_loud = 0.7
		HearingManager.emit(global_position, swing_loud, self)
		# start_attack must run before _fire_ranged_async so is_attacking=true
		# is set before await_hit_frame_or_end polls it; otherwise the helper
		# bails on its first check and the projectile never spawns.
		set_attack_aim(aim_point, aim_node)
		attack_animator.start_attack(damage_type, Vector2.UP, "Main", current_main_hand_item)
		_rig_play_attack(damage_type, "Main")
		if damage_type in ["ranged_arrow", "ranged_bullet"]:
			_fire_ranged_async(current_main_hand_item)
	if Ability == "Off":
		if attack_animator.is_attacking:
			return  # Already attacking
		if not _has_ammo_for(current_off_hand_item):
			return
		# Get damage type from weapon and start appropriate animation
		var damage_type
		if current_off_hand_item != null:
			damage_type = current_off_hand_item.primary_damage_type
		else:
			damage_type = unarmed_strike_damage_type
		_play_swing_sound(current_off_hand_item, str(damage_type))
		HearingManager.emit(global_position, 0.5, self)
		set_attack_aim(aim_point, aim_node)
		attack_animator.start_attack(damage_type, Vector2.UP, "Off", current_off_hand_item)
		_rig_play_attack(damage_type, "Off")
		if damage_type in ["ranged_arrow", "ranged_bullet"]:
			_fire_ranged_async(current_off_hand_item)

## The whoosh of a melee swing, by what is swung: a blade "slash", a club or
## hammer a heavy whoosh, a dagger or spear a thrust; an empty hand (fists,
## claws, bites) a light one. Ranged weapons sound on release instead.
const SWING_SFX_BY_DAMAGE_TYPE := {"slashing": "slash", "bludgeoning": "swing_heavy", "piercing": "swing_thrust"}

func _play_swing_sound(item, damage_type: String) -> void:
	if not SWING_SFX_BY_DAMAGE_TYPE.has(damage_type):
		return
	var key: String = str(SWING_SFX_BY_DAMAGE_TYPE[damage_type]) if item is WeaponShape else "swing_light"
	SfxManager.play(key, global_position)

func _fire_ranged_async(weapon: WeaponShape) -> void:
	"""Wait for the release frame, then play SFX and ask Game.gd to spawn a projectile."""
	# Bail if the attack ends (interrupted) before the release frame —
	# otherwise the orphaned coroutine resumes on a future attack's hit_frame
	# and spawns a phantom projectile.
	var hit = await attack_animator.await_hit_frame_or_end()
	if not hit:
		return
	if not is_instance_valid(weapon):
		return
	# Consume ammo if the weapon requires it
	if weapon.ammo_type != "":
		var ammo_index = _find_ammo_in_inventory(weapon.ammo_type)
		if ammo_index == -1:
			# Ran out during the draw (attack() checks before it starts)
			_announce_out_of_ammo(weapon)
			return
		inventory.remove_item(ammo_index)
	# Play the appropriate firing sound at the moment of release
	if weapon.primary_damage_type == "ranged_bullet":
		SfxManager.play("gun", global_position)
	else:
		SfxManager.play("bow_release", global_position)
	# A pistol or crossbow is reloaded after every shot (on the game clock, so
	# not through a pause); a bow just nocks the next arrow.
	if weapon.primary_damage_type == "ranged_bullet" or weapon.id.contains("crossbow"):
		get_tree().create_timer(RELOAD_SFX_DELAY, false).timeout.connect(_play_reload_sound)
	# Ask Game.gd to spawn and manage the projectile
	var game = get_tree().current_scene
	if game and game.has_method("spawn_projectile"):
		var fire_direction = Vector2.UP.rotated(rotation)
		# Target-aware refinement: if an aim point exists and the shooter is
		# already facing close to it, fire exactly at it. Facing (dex-gated
		# turn speed) still gates accuracy — this only removes the residual
		# few-degree error so aimed shots actually connect.
		var aim = get_attack_aim_point()
		if aim != null:
			var to_aim: Vector2 = aim - get_weapon_tip_world_position()
			if to_aim.length() > 1.0 and absf(fire_direction.angle_to(to_aim.normalized())) < 0.35:
				fire_direction = to_aim.normalized()
		game.spawn_projectile(self, fire_direction, weapon)

const RELOAD_SFX_DELAY := 0.35

## Fired by a timer after the shot; a shooter freed meanwhile takes the
## connection with it, and a dead one doesn't reload.
func _play_reload_sound() -> void:
	if is_inside_tree() and is_alive():
		SfxManager.play("reload", global_position, Vector2(0.95, 1.05), -6.0)

func _find_ammo_in_inventory(ammo_id: String) -> int:
	"""Find the first inventory item matching the given ammo id. Returns index or -1."""
	for i in range(inventory.items.size()):
		if inventory.items[i].get("id", "") == ammo_id:
			return i
	return -1

func _has_ammo_for(item) -> bool:
	"""False (and say so) when `item` is a ranged weapon whose ammo isn't in
	the inventory. Anything else needs no ammo."""
	if not (item is WeaponShape) or item.ammo_type == "":
		return true
	if item.primary_damage_type not in ["ranged_arrow", "ranged_bullet"]:
		return true
	if _find_ammo_in_inventory(item.ammo_type) != -1:
		return true
	_announce_out_of_ammo(item)
	return false

func _announce_out_of_ammo(weapon: WeaponShape) -> void:
	# Heard from anyone (an NPC archer out of arrows clicks too); throttled
	# because the AI retries the attack.
	SfxManager.play_throttled("dry_fire_%d" % get_instance_id(), 1.5, "dry_fire_click",
		global_position, Vector2(0.95, 1.05), -6.0)
	var ammo_name: String = weapon.ammo_type.replace("_", " ") + "s"
	_announce_attack_refusal("Out of %s" % ammo_name,
		"%s can't fire the %s: no %s left." % [Name, weapon.display_name, ammo_name])

func is_attacking() -> bool:
	"""Check if currently performing an attack"""
	#print("Does character think they're attacking? ", attack_animator.is_attacking)
	return attack_animator.is_attacking

# ===== PUBLIC WEAPON API =====

func give_weapon(weapon_data: Dictionary, hand = "Main") -> WeaponShape:
	"""Give the character a weapon from data and equip it"""
	return inventory.equip_weapon_from_data(weapon_data, hand)

func give_weapon_by_name(weapon_name: String, hand:String = "Main") -> WeaponShape:
	"""Give the character a weapon by looking up its name in the database"""
	var db = ItemDatabase.weapons
	#print("weapon database: ", db )
	if db:
		#print("the fucking data is structured like: ",db)
		var data = db[weapon_name.to_lower()]
		if not data.is_empty():
			return give_weapon(data, hand)
	push_warning("Could not find weapon: %s" % weapon_name)
	return null
func give_ability_by_name(ability_name: String, hand:String= "Main"):
	inventory.equip_ability_from_id(ability_name, hand)
	
func give_weapon_by_type(weapon_type: String) -> WeaponShape:
	"""Quick method to give a weapon by type name (creates default weapon of that type)"""
	return give_weapon({"type": weapon_type})

func cycle_weapon(direction: int = 1) -> void:
	"""Cycle to next/previous weapon"""
	inventory.cycle_weapon(direction)

func holster_weapon() -> void:
	"""Put away current weapon"""
	inventory.holster_weapon()

func draw_weapon() -> void:
	"""Draw first available weapon"""
	inventory.draw_weapon()

func get_current_main_hand_item() -> WeaponShape:
	"""Get the currently held weapon"""
	return current_main_hand_item

func has_weapon_equipped() -> bool:
	"""Check if character is holding a weapon"""
	return current_main_hand_item != null or current_off_hand_item != null

## True when either hand holds a shield (buckler, iron_shield): a WeaponShape
## of the SHIELD type, or one whose Items.json entry is a shield. The dict is
## read directly so a procedural id that isn't in Items.json doesn't push a
## lookup warning.
func has_shield() -> bool:
	for item in [current_off_hand_item, current_main_hand_item]:
		if not is_instance_valid(item) or not (item is WeaponShape):
			continue
		if item.weapon_type == WeaponShape.WeaponType.SHIELD:
			return true
		if String(item.id) != "":
			var entry = ItemDatabase.equipment.get(Globals.name_to_id(String(item.id)), {})
			if entry is Dictionary and String(entry.get("type", "")).to_lower() == "shield":
				return true
	return false

## An ability's requirements.traits entry ("has_shield"), else a trait tier.
func meets_ability_requirement(trait_id: String) -> bool:
	match trait_id:
		"has_shield":
			return has_shield()
	return int(traits.get(trait_id, 0)) > 0

# ===== PUBLIC EQUIPMENT API =====


# --- Rig wearables: fitted armor layers on CharacterRig ----------------------
# On rig characters, worn armor renders as the FITTED, mesh-deforming layers
# baked into the rig scene (torso -> additive garments; head/feet/hands ->
# radio part-equipment), resolved from the item id against the rig's own
# metadata. The flat inventory-icon EquipmentShape sprite is hidden (it would
# float over the mesh); items with no fitted art yet stay invisible-but-
# equipped, stats intact. Legacy characters are untouched.
const RIG_WEARABLE_ALIASES := {
	"breastplate_2": "breastplate",
	"leather_boots": "leather_boot",
	"golden_crown_helm": "golden_helm",
	"peasant's_stained_shirt": "peasants_stained_shirt",
	"red_travel_cape": "red_cape",
	"adventurer's_pack": "adventurer_pack",
	"venonan_vestments": "venonan_vestament",
}
const RIG_SLOT_NAMES := {
	EquipmentShape.EquipmentSlot.HEAD: "head",
	EquipmentShape.EquipmentSlot.FEET: "feet",
	EquipmentShape.EquipmentSlot.BACK: "back",
	EquipmentShape.EquipmentSlot.LEGS: "legs",
}
var _rig_worn := {}  # slot enum -> rig layer name currently shown

func _rig_wearable_candidates(item_data: Dictionary) -> Array:
	var out := []
	var id := str(item_data.get("id", "")) if item_data.get("id") != null else ""
	if id != "":
		out.append(id)
	var dn = item_data.get("display_name", item_data.get("name", ""))
	if dn != null and str(dn) != "":
		out.append(str(dn).to_lower().replace(" ", "_").replace("'", ""))
	var aliased := []
	for cand in out:
		if RIG_WEARABLE_ALIASES.has(cand):
			aliased.append(RIG_WEARABLE_ALIASES[cand])
	return out + aliased

func _rig_show_wearable(slot: int, item_data: Dictionary, shape: EquipmentShape) -> void:
	if character_rig == null:
		return
	if shape:
		shape.visible = false            # never float the flat icon over the mesh
	_rig_hide_wearable(slot)
	var cands := _rig_wearable_candidates(item_data)
	if slot == EquipmentShape.EquipmentSlot.TORSO and character_rig.has_method("garments"):
		var have: PackedStringArray = character_rig.garments()
		for cand in cands:
			if String(cand) in have:
				character_rig.set_garment(cand, true)
				_rig_worn[slot] = cand
				return
	elif RIG_SLOT_NAMES.has(slot) and character_rig.has_method("equipment"):
		var srig: String = RIG_SLOT_NAMES[slot]
		var have2: PackedStringArray = character_rig.equipment(srig)
		for cand in cands:
			if String(cand) in have2:
				character_rig.set_equipment(srig, cand)
				_rig_worn[slot] = cand
				return

func _rig_hide_wearable(slot: int) -> void:
	if character_rig == null or not _rig_worn.has(slot):
		_rig_worn.erase(slot)
		return
	if slot == EquipmentShape.EquipmentSlot.TORSO:
		if character_rig.has_method("set_garment"):
			character_rig.set_garment(_rig_worn[slot], false)
	elif RIG_SLOT_NAMES.has(slot) and character_rig.has_method("set_equipment"):
		character_rig.set_equipment(RIG_SLOT_NAMES[slot], "")
	_rig_worn.erase(slot)

func _rig_apply_wearables() -> void:
	# After a rig (re)build: strip EVERY baked wearable first, then re-show only
	# what's equipped (a rig that kept a stale layer would stack the wardrobe).
	# The base mesh under the garments is bare skin: a character with no torso
	# item is naked, which is why TopDownCharacterDatabase._ensure_clothed exists.
	_rig_worn.clear()
	if character_rig == null:
		return
	if character_rig.has_method("garments") and character_rig.has_method("set_garment"):
		for g in character_rig.garments():
			character_rig.set_garment(g, false)
	if character_rig.has_method("set_equipment"):
		for srig in ["head", "hands", "feet", "back", "legs"]:
			character_rig.set_equipment(srig, "")
	for pair in [[EquipmentShape.EquipmentSlot.HEAD, head_equipment],
			[EquipmentShape.EquipmentSlot.TORSO, torso_equipment],
			[EquipmentShape.EquipmentSlot.BACK, back_equipment],
			[EquipmentShape.EquipmentSlot.LEGS, legs_equipment],
			[EquipmentShape.EquipmentSlot.FEET, feet_equipment]]:
		var shape = pair[1]
		if shape and is_instance_valid(shape) and shape.has_meta("item_data"):
			_rig_show_wearable(pair[0], shape.get_meta("item_data"), shape)

func _refresh_limb_armor() -> void:
	# Armor DR, recomputed from every worn piece: sum per damage type on each
	# limb the slot covers. Items author "damage_resitances" (sic) in
	# Items.json; the corrected spelling is accepted too. Previously nothing
	# ever called set_limb_armor, so armor granted zero protection.
	var totals := {}
	for lt in limbs.keys():
		totals[lt] = {}
	for pair in [[EquipmentShape.EquipmentSlot.HEAD, head_equipment],
			[EquipmentShape.EquipmentSlot.TORSO, torso_equipment],
			[EquipmentShape.EquipmentSlot.BACK, back_equipment],
			[EquipmentShape.EquipmentSlot.LEGS, legs_equipment],
			[EquipmentShape.EquipmentSlot.FEET, feet_equipment]]:
		var shape = pair[1]
		if shape == null or not is_instance_valid(shape) or not shape.has_meta("item_data"):
			continue
		var data: Dictionary = shape.get_meta("item_data")
		var dr = data.get("damage_resitances", data.get("damage_resistances"))
		if dr == null or not (dr is Dictionary):
			continue
		for lt in get_limb_for_equipment_slot(pair[0]):
			if not totals.has(lt):
				continue
			for k in dr.keys():
				if dr[k] != null:
					totals[lt][k] = totals[lt].get(k, 0) + int(dr[k])
	for lt in totals.keys():
		set_limb_armor(lt, totals[lt])

func equip_equipment(equipment_data: Dictionary) -> EquipmentShape:
	"""Equip armor/equipment from data using new shape-based system"""
	var equipment = EquipmentShape.new()
	equipment.load_from_data(equipment_data)
	
	var slot = equipment.get_slot()
	var holder: Node2D = null
	
	match slot:
		EquipmentShape.EquipmentSlot.HEAD:
			if head_equipment:
				head_slot.remove_child(head_equipment)
				head_equipment.queue_free()
			head_equipment = equipment
			holder = head_slot
		EquipmentShape.EquipmentSlot.TORSO:
			if torso_equipment:
				torso_slot.remove_child(torso_equipment)
				torso_equipment.queue_free()
			torso_equipment = equipment
			holder = torso_slot
		EquipmentShape.EquipmentSlot.BACK:
			if back_equipment:
				back_slot.remove_child(back_equipment)
				back_equipment.queue_free()
			back_equipment = equipment
			holder = back_slot
		EquipmentShape.EquipmentSlot.LEGS:
			if legs_equipment:
				legs_slot.remove_child(legs_equipment)
				legs_equipment.queue_free()
			legs_equipment = equipment
			holder = legs_slot
		EquipmentShape.EquipmentSlot.FEET:
			if feet_equipment:
				feet_slot.remove_child(feet_equipment)
				feet_equipment.queue_free()
			feet_equipment = equipment
			holder = feet_slot
	
	if holder:
		holder.add_child(equipment)
		equipment.set_meta("item_data", equipment_data)
		_rig_show_wearable(slot, equipment_data, equipment)
		_apply_worn_conditions(slot, equipment_data)
		_play_armor_rustle()
	_refresh_limb_armor()
	_refresh_worn_gear_effects()

	return equipment

## Armour going on or coming off, for a party member changing gear in play
## only: a spawn dresses the body before it joins party_chars, and the save /
## warp re-dress runs under suppress_condition_sfx. Throttled so a swap (the
## old piece off, the new one on) is one rustle.
func _play_armor_rustle() -> void:
	if suppress_condition_sfx or not is_alive() or not is_inside_tree() or not is_party_member():
		return
	SfxManager.play_throttled("armor_rustle_%d" % get_instance_id(), 0.4, "armor_rustle",
		global_position, Vector2(0.95, 1.05), -8.0)


# ---- while-worn armor conditions (crown's Inspired, cloak's Invisible...) ----
var _worn_slot_conditions := {}  # slot enum -> Array[String] of condition ids we applied
## ConditionInstance.custom_data key: the instance's own expiry from before a
## worn item made it permanent (a spell's timed Invisible when the cloak went
## on; -1 when another permanent source holds it). Taking the item off hands
## that expiry back instead of stripping the condition. custom_data is
## serialized, so the mark survives map warps.
const EQUIP_PREV_EXPIRY_KEY := "equip_prev_expires_at"
var _worn_recheck_pending := false

func _apply_worn_conditions(slot: int, equipment_data: Dictionary) -> void:
	_remove_worn_conditions(slot)
	if condition_manager == null:
		return
	_watch_worn_conditions()
	var applied: Array = []
	for key in _resolve_equip_condition_ids(equipment_data.get("adds_condition_on_equip")):
		var before: ConditionInstance = condition_manager.get_condition(key)
		var prev_expiry: float = before.expires_at if before != null else -1.0
		var shared: bool = _equip_condition_held_elsewhere(key)
		var inst: ConditionInstance = condition_manager.apply_condition(key, self, 1, -1.0)
		if inst:
			applied.append(key)
			if before != null and not shared and not inst.custom_data.has(EQUIP_PREV_EXPIRY_KEY):
				inst.custom_data[EQUIP_PREV_EXPIRY_KEY] = prev_expiry
	if not applied.is_empty():
		_worn_slot_conditions[slot] = applied

func _remove_worn_conditions(slot: int) -> void:
	if condition_manager == null or not _worn_slot_conditions.has(slot):
		_worn_slot_conditions.erase(slot)
		return
	var ids: Array = _worn_slot_conditions[slot]
	_worn_slot_conditions.erase(slot)
	for cid in ids:
		# Another worn item or a drawn weapon still grants it: it stays.
		if _equip_condition_held_elsewhere(cid):
			continue
		var inst: ConditionInstance = condition_manager.get_condition(cid)
		if inst != null and inst.custom_data.has(EQUIP_PREV_EXPIRY_KEY):
			# It was already on from another source when the item went on:
			# that source's own expiry comes back while it has time left.
			var prev := float(inst.custom_data[EQUIP_PREV_EXPIRY_KEY])
			inst.custom_data.erase(EQUIP_PREV_EXPIRY_KEY)
			# (A timed re-cast while it was worn may have given it a later one.)
			if prev >= 0.0 and inst.expires_at > prev:
				prev = inst.expires_at
			if prev < 0.0 or prev > TimeManager.absolute_time():
				inst.expires_at = prev
				continue
		elif inst != null and inst.expires_at > TimeManager.absolute_time():
			# The item applied it, but a timed re-cast while it was worn (an
			# explicit duration) gave it an expiry of its own: that remainder
			# outlasts the item instead of being stripped with it.
			continue
		condition_manager.remove_condition(cid)

## True when a worn slot or a drawn hand holds condition `cid` (the slot being
## changed is already out of the table when its caller asks).
func _equip_condition_held_elsewhere(cid: String) -> bool:
	for ids in _worn_slot_conditions.values():
		if cid in ids:
			return true
	for ids in _drawn_weapon_conditions.values():
		if cid in ids:
			return true
	return false

## True when worn gear or a drawn weapon holds condition `cid` on us. A trait
## that cancels such a condition only suppresses it for a while
## (ConditionManager.cancel_by_traits); the item has it back after.
func is_condition_equip_granted(cid: String) -> bool:
	return _equip_condition_held_elsewhere(cid)

## Display name of the worn item or drawn weapon holding condition `cid`, or
## "" when none does ("Aldric's Invisible returns (Shadow Cloak).").
func equip_source_name(cid: String) -> String:
	var worn := {
		EquipmentShape.EquipmentSlot.HEAD: head_equipment,
		EquipmentShape.EquipmentSlot.TORSO: torso_equipment,
		EquipmentShape.EquipmentSlot.BACK: back_equipment,
		EquipmentShape.EquipmentSlot.LEGS: legs_equipment,
		EquipmentShape.EquipmentSlot.FEET: feet_equipment,
	}
	for slot in _worn_slot_conditions:
		if not cid in _worn_slot_conditions[slot]:
			continue
		var shape = worn.get(slot)
		if shape != null and is_instance_valid(shape) and shape.has_meta("item_data") and shape.get_meta("item_data") is Dictionary:
			return EquipmentEffects.item_name(shape.get_meta("item_data"))
	for hand in _drawn_weapon_conditions:
		if not cid in _drawn_weapon_conditions[hand]:
			continue
		var weapon = current_main_hand_item if hand == "Main" else current_off_hand_item
		if weapon != null and is_instance_valid(weapon) and "display_name" in weapon and str(weapon.display_name) != "":
			return str(weapon.display_name)
	return ""

## A worn item's condition that ends while the item is still on (a purge by
## trait, or Illuminated evicting the cloak's Invisible) comes back once
## nothing blocks it: any condition leaving re-checks what is worn.
func _watch_worn_conditions() -> void:
	if not condition_manager.condition_removed.is_connected(_on_condition_left_recheck_worn):
		condition_manager.condition_removed.connect(_on_condition_left_recheck_worn)
		condition_manager.condition_expired.connect(_on_condition_left_recheck_worn)

func _on_condition_left_recheck_worn(_instance: ConditionInstance) -> void:
	if _worn_recheck_pending or not is_alive():
		return
	# Deferred, so the removal (or the whole equip/unequip) finishes first.
	_worn_recheck_pending = true
	_recheck_worn_conditions.call_deferred()

func _recheck_worn_conditions() -> void:
	_worn_recheck_pending = false
	if condition_manager == null or not is_alive():
		return
	var worn := {
		EquipmentShape.EquipmentSlot.HEAD: head_equipment,
		EquipmentShape.EquipmentSlot.TORSO: torso_equipment,
		EquipmentShape.EquipmentSlot.BACK: back_equipment,
		EquipmentShape.EquipmentSlot.LEGS: legs_equipment,
		EquipmentShape.EquipmentSlot.FEET: feet_equipment,
	}
	for slot in worn:
		var shape = worn[slot]
		if shape == null or not is_instance_valid(shape) or not shape.has_meta("item_data"):
			continue
		var data = shape.get_meta("item_data")
		if not (data is Dictionary):
			continue
		for key in _resolve_equip_condition_ids(data.get("adds_condition_on_equip")):
			if condition_manager.has_condition(key):
				continue
			if condition_manager.apply_condition(key, self, 1, -1.0) != null:
				var held: Array = _worn_slot_conditions.get(slot, [])
				if not key in held:
					held.append(key)
				_worn_slot_conditions[slot] = held

func unequip_slot(slot: EquipmentShape.EquipmentSlot) -> void:
	"""Remove equipment from a slot"""
	# Only a piece that was on makes a sound (a re-dress empties every slot).
	var took_off: bool = false
	match slot:
		EquipmentShape.EquipmentSlot.HEAD:
			if head_equipment:
				head_slot.remove_child(head_equipment)
				head_equipment.queue_free()
				head_equipment = null
				took_off = true
		EquipmentShape.EquipmentSlot.TORSO:
			if torso_equipment:
				torso_slot.remove_child(torso_equipment)
				torso_equipment.queue_free()
				torso_equipment = null
				took_off = true
		EquipmentShape.EquipmentSlot.BACK:
			if back_equipment:
				back_slot.remove_child(back_equipment)
				back_equipment.queue_free()
				back_equipment = null
				took_off = true
		EquipmentShape.EquipmentSlot.LEGS:
			if legs_equipment:
				legs_slot.remove_child(legs_equipment)
				legs_equipment.queue_free()
				legs_equipment = null
				took_off = true
		EquipmentShape.EquipmentSlot.FEET:
			if feet_equipment:
				feet_slot.remove_child(feet_equipment)
				feet_equipment.queue_free()
				feet_equipment = null
				took_off = true
	if took_off:
		_play_armor_rustle()
	_rig_hide_wearable(slot)
	_remove_worn_conditions(slot)
	_refresh_limb_armor()
	_refresh_worn_gear_effects()

func equip_equipment_by_name(equipment_name: String) -> EquipmentShape:
	"""Equip equipment by looking up its name in the database"""
	var db = ItemDatabase.equipment
	if db:
		#print("The fucking equipment looks like: ",db)
		var data = db[Globals.name_to_id(equipment_name)]
		if not data.is_empty():
			return equip_equipment(data)
	push_warning("Could not find equipment: %s" % equipment_name)
	return null

# ===== WORN GEAR: PACK SLOTS, LIGHT, WARP REBUILD =====
# What worn gear does beyond armour DR and its conditions (above): a worn
# pack's num_slots raise the inventory cap, and the brightest worn item's
# emits_light lights its wearer. equip_equipment and unequip_slot keep both
# current. rebuild_worn_from_inventory re-wears the _equipped inventory dicts
# (after a warp the body still wears the template's gear).

## equip_slot string -> EquipmentShape.EquipmentSlot, as PartySidePanel maps
## them. Capes share the BACK slot (the rig has one back layer), so a cloak
## displaces a worn pack.
const WEAR_SLOT_BY_NAME := {
	"Head": EquipmentShape.EquipmentSlot.HEAD,
	"Torso": EquipmentShape.EquipmentSlot.TORSO,
	"Back": EquipmentShape.EquipmentSlot.BACK,
	"Legs": EquipmentShape.EquipmentSlot.LEGS,
	"Feet": EquipmentShape.EquipmentSlot.FEET,
	"Cape": EquipmentShape.EquipmentSlot.BACK,
}

## item_data of every worn EquipmentShape (head, torso, back, legs, feet).
func worn_item_datas() -> Array:
	var out := []
	for shape in [head_equipment, torso_equipment, back_equipment, legs_equipment, feet_equipment]:
		if shape != null and is_instance_valid(shape) and shape.has_meta("item_data"):
			var d = shape.get_meta("item_data")
			if d is Dictionary:
				out.append(d)
	return out

## Worn-pack carry slots (Inventory.bonus_slots) and the worn light follow
## what is worn now. Idempotent.
func _refresh_worn_gear_effects() -> void:
	if inventory:
		var bonus := 0
		for d in worn_item_datas():
			bonus += EquipmentEffects.container_slots(d)
		inventory.bonus_slots = bonus
	_refresh_worn_light()

## The brightest worn item's emits_light as one "WornLight" on the torso slot,
## which hides with it on death. Held weapons carry their own light.
func _refresh_worn_light() -> void:
	if torso_slot == null:
		return
	var old := torso_slot.get_node_or_null("WornLight")
	if old:
		torso_slot.remove_child(old)
		old.queue_free()
	var best := 0.0
	var best_data := {}
	for d in worn_item_datas():
		var lv := EquipmentEffects.light_level(d)
		if lv > best:
			best = lv
			best_data = d
	if best <= 0.0:
		return
	var light: PointLight2D = EquipmentEffects.make_light(best, best_data.get("traits", {}),
		best_data.get("light_color"))
	light.name = "WornLight"
	torso_slot.add_child(light)

## Re-wears exactly the inventory dicts flagged _equipped, replacing whatever
## is on the body (after a warp that is still the template's gear). A flag
## with no wearable slot, a second item for a filled slot, or a slot whose
## limb is gone (a helmet on a severed head) is cleared instead.
func rebuild_worn_from_inventory() -> void:
	if inventory == null:
		return
	for slot in [EquipmentShape.EquipmentSlot.HEAD, EquipmentShape.EquipmentSlot.TORSO,
			EquipmentShape.EquipmentSlot.BACK, EquipmentShape.EquipmentSlot.LEGS,
			EquipmentShape.EquipmentSlot.FEET]:
		unequip_slot(slot)
	var filled := {}
	for it in inventory.items:
		if not (it is Dictionary) or not it.get("_equipped", false):
			continue
		var raw_slot = it.get("equip_slot")
		var slot = WEAR_SLOT_BY_NAME.get(str(raw_slot) if raw_slot != null else "", -1)
		if slot == -1 or filled.has(slot) or _wear_slot_lost(slot):
			it["_equipped"] = false
			continue
		filled[slot] = true
		equip_equipment(it)

## True when the limb a slot sits on is severed (head; feet once both legs are).
func _wear_slot_lost(slot: int) -> bool:
	if slot == EquipmentShape.EquipmentSlot.HEAD:
		return bool(severed_limbs.get(LimbType.HEAD, false))
	if slot == EquipmentShape.EquipmentSlot.FEET:
		return bool(severed_limbs.get(LimbType.LEFT_LEG, false)) and bool(severed_limbs.get(LimbType.RIGHT_LEG, false))
	return false

## "" when a gear change keeps everything carried within the cap: `taking_off`
## comes off (counts only if worn), `putting_on` goes on, and `leaving` items
## also leave the inventory (a dropped pack takes itself). Otherwise the
## player-facing reason. Only a worn pack's num_slots can shrink the cap.
func worn_capacity_problem(taking_off: Dictionary, putting_on: Dictionary = {}, leaving: int = 0) -> String:
	if inventory == null:
		return ""
	var off: int = EquipmentEffects.container_slots(taking_off) if taking_off.get("_equipped", false) else 0
	var on: int = EquipmentEffects.container_slots(putting_on)
	if off <= on:
		return ""
	var new_cap: int = inventory.max_slots - off + on
	var used: int = inventory.slots_used() - leaving
	if used <= new_cap:
		return ""
	var verb: String = "take off the %s" % EquipmentEffects.item_name(taking_off)
	if not putting_on.is_empty():
		verb = "swap the %s for the %s" % [EquipmentEffects.item_name(taking_off), EquipmentEffects.item_name(putting_on)]
	return "%s can't %s: carrying %d items, and only %d fit without it. Drop %d first." % [Name, verb, used, new_cap, used - new_cap]

# ===== PUBLIC FACTION API =====

func get_faction() -> String:
	return faction_id

func set_faction(new_faction_id: String) -> void:
	faction_id = new_faction_id

# ===== SHARED QUERY API =====
# One answer per question for every system (AI, hearing, abilities, UI). The
# baselines below are what features extend; call these rather than
# re-deriving faction, sight or stealth rules locally.

## Faction-level hostility toward `other` (untyped: any node, or already
## freed). A thin wrapper over FactionDatabase.are_hostile, the one hostility
## oracle: false for null, freed, self, or a node without a faction_id,
## otherwise exactly are_hostile(faction_id, other.faction_id). AI targeting
## adds per-character exceptions on top (ai._is_enemy: manhunt target,
## compulsion victim, post-robbery truce), so "will this NPC attack X right
## now" is its AI node's question, not this one.
func is_hostile_to(other) -> bool:
	if other == null or not is_instance_valid(other) or other == self:
		return false
	var other_faction = other.get("faction_id")
	if other_faction == null:
		return false
	return FactionDatabase.are_hostile(faction_id, str(other_faction))

## The party's point of view, for UI (hover cursor, context menu, colouring):
## are_hostile("player", faction_id), the same question the attack cursor and
## the right-click attack-vs-talk split ask.
func is_hostile_to_party() -> bool:
	return FactionDatabase.are_hostile("player", faction_id)

## Sight range in world pixels: Globals.SIGHT_PX_PER_POINT times the sight
## stat with its condition modifiers (_sight_stat: creature senses are the
## base, Perceptive x1.2, Blinded 0), times the environment multiplier at our
## position (weather, fog: Game.get_sight_multiplier_at; 1.0 without a Game,
## e.g. headless tests). 0 while blinded or unconscious, the viewers every LOS
## check skips. This is the drawn cone's radius and the AI's detection range.
func get_sight_range_px() -> float:
	if _sight_disabled():
		return 0.0
	return Globals.SIGHT_PX_PER_POINT * maxf(0.0, _sight_stat()) * _env_sight_mult(global_position)

## Sight range toward a specific point: as get_sight_range_px, but the thicker
## fog of viewer and target applies, so someone standing in fog or smoke is
## only seen up close.
func get_sight_range_px_to(target_pos: Vector2) -> float:
	if _sight_disabled():
		return 0.0
	var env: float = minf(_env_sight_mult(global_position), _env_sight_mult(target_pos))
	return Globals.SIGHT_PX_PER_POINT * maxf(0.0, _sight_stat()) * env

func _env_sight_mult(world_pos: Vector2) -> float:
	if game != null and is_instance_valid(game) and game.has_method("get_sight_multiplier_at"):
		return float(game.get_sight_multiplier_at(world_pos))
	return 1.0

func _sight_disabled() -> bool:
	return condition_manager != null and (condition_manager.has_condition("blinded") \
		or condition_manager.has_condition("unconscious"))

# The sight stat with condition modifiers applied to it, computed from the
# base so "multiply" and "set" act on the real stat (Perceptive x1.2, Blinded
# 0) whatever sight_modifier holds. Cached until the conditions or the base
# change: can_see_point runs per item and NPC per party member every frame.
var _sight_stat_cache: float = 0.0
var _sight_stat_base: float = -1.0
var _sight_stat_dirty: bool = true

func _sight_stat() -> float:
	if condition_manager == null:
		return sight
	if _sight_stat_dirty or _sight_stat_base != sight:
		if not condition_manager.stats_recalculated.is_connected(_on_sight_mods_changed):
			condition_manager.stats_recalculated.connect(_on_sight_mods_changed)
		_sight_stat_cache = condition_manager.calculate_effective_stat(sight, "sight")
		_sight_stat_base = sight
		_sight_stat_dirty = false
	return _sight_stat_cache

func _on_sight_mods_changed() -> void:
	_sight_stat_dirty = true

## THE visual test, shared by AI detection, party visibility and crime
## witnesses: alive and sighted, the point within sight range (fog at either
## end counts), inside the effective FOV cone, and an elevation-aware sight
## line clear of walls. range_mult scales the range (a held or hard-to-see
## target); within fov_free_radius px facing doesn't matter (close contact).
func can_see_point(target_pos: Vector2, target_elev: float = NAN, range_mult: float = 1.0, fov_free_radius: float = 0.0) -> bool:
	if not sight_may_reach(target_pos, range_mult, fov_free_radius):
		return false
	if global_position.distance_to(target_pos) > get_sight_range_px_to(target_pos) * range_mult:
		return false
	var world: World2D = get_world_2d() if is_inside_tree() else null
	if world == null:
		return true
	return GridManager.sight_line_clear(world.direct_space_state, global_position, target_pos, get_elevation(), target_elev)

## can_see_point's cheap half: alive and sighted, the point within the bare
## stat range (times range_mult) and inside the FOV cone (facing doesn't
## matter within fov_free_radius px). No weather, fog or ray. For callers
## with a costlier factor to work out before the full test
## (Game._party_sees_character's visibility_to): false = can_see_point false.
func sight_may_reach(target_pos: Vector2, range_mult: float = 1.0, fov_free_radius: float = 0.0) -> bool:
	if not is_alive() or _sight_disabled():
		return false
	var to_target: Vector2 = target_pos - global_position
	var dist: float = to_target.length()
	# Cheap tests first (this runs per item and NPC per party member each
	# frame): the environment only ever shortens sight, so the bare stat range
	# bounds it before any weather or fog lookup.
	var base_px: float = sight_range_bound_px() * range_mult
	if base_px <= 0.0 or dist > base_px:
		return false
	var half_fov: float = effective_fov() * 0.5
	if half_fov < 180.0 and dist > 0.01 and dist > fov_free_radius:
		var facing: Vector2 = Vector2.UP.rotated(rotation)
		if absf(rad_to_deg(facing.angle_to(to_target))) > half_fov:
			return false
	return true

## The bare sight-stat range in px, before weather and fog (which only ever
## shorten it): every sight range of ours is within it. can_see_point's and
## visibility_to's cheap bound.
func sight_range_bound_px() -> float:
	return Globals.SIGHT_PX_PER_POINT * maxf(0.0, _sight_stat())

## How easy we are to see, as a multiplier on observers' sight (1.0 =
## normal), for a check with no particular observer. The "invisible"
## condition is separate and binary: the AI can't acquire an invisible foe at
## all (ai.gd checks the condition itself). Worn concealment
## (concealment_visibility) or, under a live tree crown, the canopy's
## CANOPY_VISIBILITY (P3-F), whichever hides more. The checks that know who is
## looking ask visibility_to(observer), which judges the canopy from there.
func effective_visibility() -> float:
	var vis: float = concealment_visibility()
	if vis > CANOPY_VISIBILITY and not _canopy_revealed() and canopy_crown() >= 0:
		vis = CANOPY_VISIBILITY
	return vis

## Worn concealment alone (a Dark Hood's Shrouded, x0.5) via the "visibility"
## stat; attacking or casting shows us in full for REVEAL_SECONDS
## (reveal()). A corpse doesn't hide. Shrouded's look and notices follow it.
func concealment_visibility() -> float:
	if visibility_mult >= 1.0 or not is_alive() or TimeManager.absolute_time() < _revealed_until:
		return 1.0
	return clampf(visibility_mult, 0.0, 1.0)

# --- Tree crowns hide (P3-F, decision 7) ------------------------------------
# GridManager.canopy holds the crowns (disc minus trunk, cluster, alive). Under
# a live one we are hard to see from the ground, and not seen at all by a
# viewer looking down on it: from a roof or a deck a story or more above us,
# or from relief terrain a story or more up when the eye line goes in through
# the leaves (a cliff edge over the tree; not a gentle slope whose line runs
# in under the crown). A crown between two eyes at crown height blocks the
# line. A corpse is never hidden by it.

## Visibility under a live crown: a ground observer beyond CANOPY_NEAR_TILES
## sees us only within this much of their sight range.
const CANOPY_VISIBILITY := 0.5
## Within this many tiles (GridManager.TILE_SIZE) plus the observer's body
## radius -- the AI's close quarters (ai.gd _close_quarters_radius) -- the
## canopy's factor doesn't apply.
const CANOPY_NEAR_TILES := 2.0
## TimeManager.absolute_time() until which the canopy's factor is lifted: any
## attack or cast (reveal()), concealed by a condition or not.
var _canopy_revealed_until: float = -1.0

## The live crown over us (a GridManager.canopy index), or -1: alive, off the
## world map, inside a crown's disc, outside its trunk and below its top. O(1).
func canopy_crown() -> int:
	if on_world_map or not is_alive():
		return -1
	return GridManager.canopy.crown_at(global_position, current_elevation)

func _canopy_revealed() -> bool:
	return TimeManager.absolute_time() < _canopy_revealed_until

## effective_visibility() as `observer` sees us, for the checks that know who
## is looking (ai.gd can_see_character and _update_target,
## CrimeManager.hidden_from, Game's party visibility). Worn concealment as
## always; the canopy judged from where they stand:
##   - under a live crown, CANOPY_VISIBILITY unless they are within
##     CANOPY_NEAR_TILES (plus their body radius) of us or under the same
##     crown cluster, or an attack or cast gave us away (reveal());
##   - canopy_hides_from(observer): 0.0. They look down on our crown (from a
##     roof or a deck a story or more above us, or from relief terrain a
##     story or more up with the eye line going in through the leaves), or
##     the sight line runs through a crown between us at crown height. In a
##     reveal() window only the crown between still hides us: an attacker
##     under a crown shows from above for those 3 s.
## Party members never hide from each other this way, and a corpse not at
## all. A range multiplier like effective_visibility: 0.0 = seen at no range.
func visibility_to(observer) -> float:
	if not (observer is Node2D) or not is_instance_valid(observer) or observer == self:
		return effective_visibility()
	var vis: float = concealment_visibility()
	if not _canopy_applies_to(observer):
		return vis
	var o_pos: Vector2 = observer.global_position
	var dist: float = o_pos.distance_to(global_position)
	if observer.has_method("sight_range_bound_px") and dist > observer.sight_range_bound_px():
		return vis   # beyond their eyes whatever the canopy does: skip its tests
	var o_elev: float = _canopy_observer_elev(observer)
	# The full block first: it ends in the band test's tile walk along the line.
	if _canopy_blocks(observer, o_pos, o_elev):
		return 0.0
	if not _canopy_revealed() and dist > _canopy_near_px(observer):
		var crown: int = canopy_crown()
		if crown >= 0 and GridManager.canopy.cluster_at(o_pos, o_elev) != GridManager.canopy.cluster_of(crown):
			vis = minf(vis, CANOPY_VISIBILITY)
	return vis

## True when a tree crown cuts `observer`'s view of us outright (P3-F,
## decision 7: crowns fully block sight from roofs, decks and cliffs):
## CanopyMap.blocks_view from where they stand -- looking down on our crown
## from a roof or a deck a story or more above us, or from relief terrain a
## story or more up through the leaves -- or a crown between us at crown
## height. Never between party members, never for a corpse. In a reveal()
## window only the crown between counts. visibility_to's 0.0, and the AI's
## hold rule (ai.gd: a held target that ducks under a crown an archer on a
## roof looks down on is occluded).
func canopy_hides_from(observer) -> bool:
	if not (observer is Node2D) or not is_instance_valid(observer) or observer == self:
		return false
	if not _canopy_applies_to(observer):
		return false
	return _canopy_blocks(observer, observer.global_position, _canopy_observer_elev(observer))

# CanopyMap's full block from `observer` (its raised surface known, not
# guessed). While an attack or a cast gives us away (reveal()), our own crown
# no longer hides us from above; a crown between us still cuts the line.
func _canopy_blocks(observer, o_pos: Vector2, o_elev: float) -> bool:
	if _canopy_revealed():
		return GridManager.canopy.line_blocked(o_pos, global_position, o_elev, current_elevation)
	var raised: int = 1 if GridManager.is_high_layer(observer) else 0
	return GridManager.canopy.blocks_view(o_pos, o_elev, global_position, current_elevation, raised)

# The near exemption's reach from `observer`: CANOPY_NEAR_TILES tiles plus its
# body radius, the AI's close quarters (so a foe the AI treats as at its elbow
# is not also hidden by the factor).
func _canopy_near_px(observer) -> float:
	var near: float = GridManager.TILE_SIZE * CANOPY_NEAR_TILES
	if observer.has_method("_body_circle_radius"):
		var br: float = observer._body_circle_radius()
		near += br
	return near

# The canopy judges us at all: alive, off the world map, and not a party
# member seen by a party member (the party always sees the party).
func _canopy_applies_to(observer) -> bool:
	if on_world_map or not is_alive():
		return false
	return not (observer.has_method("is_party_member") and observer.is_party_member() and is_party_member())

func _canopy_observer_elev(observer) -> float:
	if observer.has_method("get_elevation"):
		var e: float = observer.get_elevation()
		return e
	var o_pos: Vector2 = observer.global_position
	return GridManager.effective_elev(GridManager.world_to_map(o_pos))

## Concealment from conditions (the "visibility" stat, 1.0 = normal; a Dark
## Hood's Shrouded halves it), cached by _on_stats_recalculated.
## effective_visibility() is the answer to use.
var visibility_mult: float = 1.0
## TimeManager.absolute_time() until which concealment is off after an
## attack or a cast.
var _revealed_until: float = -1.0
const REVEAL_SECONDS := 3.0

## Attacking (Game.register_attack_start, a throw) or casting (use_ability)
## gives a concealed character away for a few seconds. It breaks Invisible the
## same way (dev: "Should attacking break it, as it reveals Shrouded? Yes"): a
## worn Shadow Cloak's is suppressed for the same window and the cloak has it
## back after; a timed one (a spell, a potion) simply ends. `cause` is
## "attacking" or "casting", for the notice. `break_invisible` false spares
## Invisible (use_ability: an instant cast that itself granted it).
func reveal(seconds: float = REVEAL_SECONDS, cause: String = "attacking", break_invisible: bool = true) -> void:
	# The canopy's factor (P3-F) gives way too, concealed by a condition or not.
	_canopy_revealed_until = maxf(_canopy_revealed_until, TimeManager.absolute_time() + seconds)
	if visibility_mult < 1.0:
		# (A window that ran out this frame but hasn't said "returns" yet is
		# still open: no second "Revealed" without the "returns" between.)
		var was_hidden: bool = not _reveal_window_open and TimeManager.absolute_time() >= _revealed_until
		_revealed_until = maxf(_revealed_until, TimeManager.absolute_time() + seconds)
		if was_hidden:
			# A worn cloak's Invisible breaking on this same swing has its own
			# pair ("Invisibility broken" / "Invisible returns"), which says it.
			# Only while it is on: one already down (a splash of water) breaks
			# silently (_break_invisibility), so Shrouded speaks for itself.
			var cloak_says_it: bool = break_invisible and condition_manager != null \
				and condition_manager.has_active_condition("invisible") and is_condition_equip_granted("invisible")
			_open_reveal_window(seconds, cause, cloak_says_it)
		_mark_concealment_revealed()
	if break_invisible:
		_break_invisibility(seconds, cause)

## The open window on the concealing condition itself (revealed_until), so the
## party panel pip, the hover and the portraits say "Shrouded (revealed 2s)"
## and dim it as the overhead icon is dimmed. Cleared when the window shuts.
func _mark_concealment_revealed() -> void:
	var inst: ConditionInstance = concealment_condition()
	if inst != null:
		inst.revealed_until = _revealed_until if _reveal_window_open else -1.0

## Shrouded's half of the reveal notice, as the Shadow Cloak's pair is
## Invisible's: when a reveal window opens on a hidden character, "Revealed"
## floats over them and the log says "Djargo is revealed for 3 s
## (attacking)."; swings inside the window stretch it silently;
## _tick_reveal_window says "Shrouded returns" when it ends. The smoky look
## comes off for the window (_update_concealment_look) and the condition icon
## dims. The log line is party-only; an NPC the party sees gets the float, as
## the cloak's return notice does; unseen NPCs say nothing. Not on the world
## map (as _break_invisibility). `quiet`: the cloak's own notices cover it.
var _reveal_window_open: bool = false
var _reveal_window_quiet: bool = false
const REVEALED_COLOR := Color(1.0, 0.75, 0.3)   # "Invisibility broken"'s

func _open_reveal_window(seconds: float, cause: String, quiet: bool) -> void:
	if not is_alive() or on_world_map:
		return
	_reveal_window_open = true
	_reveal_window_quiet = quiet
	_update_concealment_look()
	_refresh_condition_display()
	if quiet or not _announces_to_party():
		return
	var log_text: String = ""
	if is_party_member():
		log_text = "%s is revealed for %d s (%s)." % [Name, int(round(seconds)), cause]
	notify("Revealed", REVEALED_COLOR, log_text)

## Per frame while a reveal window is open: when it ends, the smoky look comes
## back and "Shrouded returns" (log: "Djargo's Shrouded returns (Dark Hood).",
## Invisible's return line). Nothing if the concealment came off meanwhile.
func _tick_reveal_window() -> void:
	if not _reveal_window_open or TimeManager.absolute_time() < _revealed_until:
		return
	_reveal_window_open = false
	_mark_concealment_revealed()
	var quiet: bool = _reveal_window_quiet
	_reveal_window_quiet = false
	_update_concealment_look()
	_refresh_condition_display()
	if quiet or not is_alive() or on_world_map or visibility_mult >= 1.0 or not _announces_to_party():
		return
	var inst: ConditionInstance = concealment_condition()
	var cond_name: String = inst.condition.display_name if inst != null and inst.condition.display_name != "" else "Shrouded"
	var log_text: String = ""
	if is_party_member():
		var item: String = equip_source_name(inst.condition.id) if inst != null else ""
		log_text = "%s's %s returns%s." % [Name, cond_name, (" (%s)" % item) if item != "" and item != cond_name else ""]
	notify(cond_name + " returns", ConditionManager.RESIST_COLOR, log_text)

## The condition that conceals us (it lowers the "visibility" stat: a Dark
## Hood's Shrouded), or null. For the notices' and the witnesses' wording.
func concealment_condition() -> ConditionInstance:
	if condition_manager == null:
		return null
	for inst in condition_manager.conditions.values():
		if inst == null or inst.condition == null:
			continue
		for mod in inst.condition.stat_modifiers:
			if mod is Dictionary and str(mod.get("stat", "")) == "visibility" and float(mod.get("value", 1.0)) < 1.0:
				return inst
	return null

## Shrouded's look: while concealment is on (concealment_visibility below 1:
## outside a reveal window, alive; a tree crown's cover has no look of its
## own, the canopy art over us is it) the body takes a dark, smoky violet-grey
## tint, so "hard to see" reads at a glance and differs from Invisible's
## see-through 35%; revealed, it is drawn normally. RGB only: Invisible owns
## modulate.a, and Game._update_npc_los_visibility rewrites NPCs' alpha every
## frame, so the two stack (Invisible and Shrouded: see-through and smoky)
## and an NPC the party sees wears it too. The icons, the ?/! above the head
## and the conditions' own effects (Burning's flames: a condition with one
## shows no icon) are tinted back so they stay readable. Called on every stat
## recalculation (a condition on, off, suppressed or restored, after its
## effect spawns) and when a reveal window opens or closes.
const CONCEALED_TINT := Color(0.5, 0.47, 0.62)

func _update_concealment_look() -> void:
	var tint: Color = CONCEALED_TINT if is_alive() and concealment_visibility() < 1.0 else Color.WHITE
	modulate = Color(tint.r, tint.g, tint.b, modulate.a)
	var overlays: Array = [_condition_display, _alertness_indicator]
	overlays.append_array(_active_condition_vfx.values())
	for overlay in overlays:
		if is_instance_valid(overlay) and overlay is CanvasItem:
			overlay.modulate = Color(1.0 / tint.r, 1.0 / tint.g, 1.0 / tint.b, overlay.modulate.a)

## reveal()'s half for the binary "invisible" condition. While the window runs
## the AI can acquire us (it only skips an ACTIVE Invisible); a further attack
## inside it stretches the window without another notice. Not on the world
## map: no one there acquires targets, and a travel cast (Force March) would
## only break the cloak's Invisible for a 3 s window the 7200x clock ends at
## once, a "broken" / "returns" pair for nothing.
func _break_invisibility(seconds: float, cause: String) -> void:
	if condition_manager == null or not is_alive() or on_world_map:
		return
	var inst: ConditionInstance = condition_manager.get_condition("invisible")
	if inst == null or not inst.is_active():
		if inst != null:
			condition_manager.suppress_for("invisible", seconds, cause)   # stretch an open window
		return
	var log_text := ""
	if is_condition_equip_granted("invisible"):
		if not condition_manager.suppress_for("invisible", seconds, cause):
			return
		var item := equip_source_name("invisible")
		log_text = "%s's invisibility breaks: %s gives them away for %d s%s." % [
			Name, cause, int(round(seconds)), ("; the %s restores it after" % item) if item != "" else ""]
	else:
		condition_manager.remove_condition("invisible")
		log_text = "%s's invisibility breaks: %s ends it." % [Name, cause]
	# Over anyone the party sees; the line in the log too (an invisible foe
	# the party can see showing itself is worth a line).
	if _announces_to_party():
		notify("Invisibility broken", Color(1.0, 0.75, 0.3), log_text)

## True while this character is moving stealthily: stealth mode
## (Game.stealth_mode, the C key) makes every party member sneak, whether
## selected, walking a drawn plan or following its AI. Nobody sneaks on the
## world map; NPCs never do. ai._is_sneaking asks this, so the AI's
## close-quarters carve-out and the quieter, slower steps agree.
func is_sneaking() -> bool:
	if game == null or not is_instance_valid(game) or not ("stealth_mode" in game) or not game.stealth_mode:
		return false
	return not on_world_map and is_party_member()

## Sneaking: footsteps this much as loud (halves the distance they carry) ...
const SNEAK_NOISE_MULT := 0.5
## ... and walking at this fraction of normal pace.
const SNEAK_SPEED_MULT := 0.7

## Walking pace: move_speed, slowed while sneaking. Dashes, ice slides and
## jumps keep the full move_speed, so an escape is never slowed by stealth.
func walk_speed() -> float:
	return move_speed * (SNEAK_SPEED_MULT if is_sneaking() else 1.0)

# Limb identifiers
enum LimbType { HEAD, TORSO, LEFT_ARM, RIGHT_ARM, LEFT_LEG, RIGHT_LEG }

# Limb data structure
# After the single-HP-bar refactor, the Limb class no longer carries HP.
# It still owns:
#   - identity (limb_type, name) for logs and equipment slot mapping
#   - per-limb armor DR (lets armor pieces protect specific hit locations)
#   - is_severed (visual/equipment state, set only via condition/ability)
#   - is_disabled (reserved for future "broken but not severed" conditions)
class Limb:
	var limb_type: LimbType
	var name: String
	var armor_dr: Dictionary = Globals.DR_0  # Damage Resistance from armor
	var is_disabled: bool = false
	var is_severed: bool = false

	func _init(type: LimbType) -> void:
		limb_type = type
		name = LimbType.keys()[type].capitalize().replace("_", " ")

	func set_armor(dr: Dictionary) -> void:
		armor_dr = dr

# All limbs
var limbs: Dictionary = {}  # LimbType -> Limb

func initialize_limbs() -> void:
	"""Initialize all limbs. HP is no longer per-limb; see current_health."""
	limbs.clear()
	for limb_type in LimbType.values():
		limbs[limb_type] = Limb.new(limb_type)

func get_limb(limb_type: LimbType) -> Limb:
	return limbs.get(limb_type)

func get_total_hp() -> int:
	"""Single-bar HP — returns current_health. Name kept for back-compat with
	any caller that still expects the aggregate accessor."""
	return current_health

func is_alive() -> bool:
	"""Pure alive check — no side effects. Use _check_death() to actually
	trigger death side effects when state warrants it. Severing the HEAD or
	TORSO is also lethal (handled in _on_limb_severed)."""
	return current_health > 0

func heal(amount: int) -> int:
	"""Restore HP to the single pool, clamped to max_health. Returns the actual
	amount healed. Dead characters cannot be healed (use a resurrect path)."""
	if amount <= 0 or not is_alive():
		return 0
	var before: int = current_health
	current_health = min(current_health + amount, max_health)
	var healed: int = current_health - before
	if healed > 0:
		health_changed.emit(current_health, max_health, self)
		# Not for a condition's heal tick: Regenerating's regen_loop already
		# voices the heal over time, and a chime every tick would ring over it.
		# Throttled for bursts (Drain on several targets, stacked potions).
		if is_inside_tree() and not _condition_tick_heal:
			SfxManager.play_throttled("heal_%d" % get_instance_id(), 2.0, "heal_chime",
				global_position, Vector2(0.95, 1.05), -8.0)
		# The one place heal numbers are shown (potions, Drain, Regenerating,
		# downtime all come through here). NPCs the party doesn't see stay quiet.
		if is_inside_tree() and get_parent() and _announces_to_party():
			# While paused only PROCESS_MODE_ALWAYS nodes tween (see notify()).
			var host: Node = self if PauseManager.is_paused else get_parent()
			Globals.show_floating_text("+%d" % healed, global_position, host, Color(0.4, 1.0, 0.4))
	return healed

func _check_death() -> void:
	"""Trigger death side effects if the character should be dead."""
	if not is_alive():
		_on_character_died()

func _hide_living_visuals() -> void:
	"""Hide all living-character visuals so a death marker can replace them.
	Equipment slot holders are hidden too — otherwise armored characters
	(usually party members) leave their gear floating after death while
	bare-handed NPCs disappear cleanly."""
	_set_procedural_geometry_visible(false)
	if body_part_sprites:
		body_part_sprites.set_all_visible(false)
	if skeletal_rig:
		skeletal_rig.set_all_visible(false)
	if character_rig:
		character_rig.visible = false
	if _rig2 != null:
		_rig2.visible = false
		_rig2.release_weapons()
	for holder in [main_hand_holder, off_hand_holder, head_slot, torso_slot, back_slot, legs_slot, feet_slot]:
		if holder:
			holder.visible = false

func _show_death_marker() -> void:
	"""Lazily create and show a tombstone sprite at the character's position."""
	if _death_marker and is_instance_valid(_death_marker):
		_death_marker.visible = true
		return
	if not ResourceLoader.exists(DEATH_MARKER_TEXTURE_PATH):
		return
	_death_marker = Sprite2D.new()
	_death_marker.name = "DeathMarker"
	_death_marker.texture = load(DEATH_MARKER_TEXTURE_PATH)
	_death_marker.z_index = 5
	add_child(_death_marker)

## "-N blocked" (armour that partly stopped a hit): the grey of "Blocked", and
## smaller than both the 30 px damage numbers and the 18 px notices.
const ABSORBED_TEXT_COLOR := Color(0.72, 0.72, 0.72)
const ABSORBED_FONT_SIZE := 16


## Rage's payoff, sized from how badly hurt this character is RIGHT NOW:
## round(missing_hp / 15). Returns 0 unless the `rage` condition is active.
##
## This is deliberately NOT a stat_modifier. Those carry a constant `value`
## from the condition template, scaled only by stack count, and nothing
## recomputes them when HP changes -- they can only express a cast-time
## snapshot. Rage has to grow as the bearer is wounded and shrink when they
## are healed, so it is read live instead.
##
## SINGLE SOURCE OF TRUTH for both halves of the effect. Callers:
##   * take_damage (below)                -- physical damage reduction
##   * Game._apply_attacker_damage_mods   -- flat bonus damage on weapon hits
## Keep it that way; if the two sites ever compute this separately they will
## drift.
func rage_bonus() -> int:
	if condition_manager == null or not condition_manager.has_active_condition("rage"):
		return 0
	if max_health <= 0:
		return 0
	# +1 per FULL 20% of max HP missing. Proportional rather than a flat
	# missing-HP divisor: max_hp spans roughly 25 (frail) to 50 (CON 100,
	# Martial 5), so any absolute divisor would mean something very different
	# to a barbarian tank than to a scholar. As a fraction it reads the same
	# for everyone and re-tunes in one place.
	# floor(), so the step lands exactly AT each fifth rather than a hair
	# early. Practical ceiling is +4: +5 needs 100% of HP missing, and a
	# character at 0 HP is not swinging.
	var missing: int = maxi(0, max_health - current_health)
	return clampi(floori(float(missing) / float(max_health) * 5.0), 0, 5)


func take_damage(damage: Dictionary, location: Vector2, attacker = null, hit_limb: int = LimbType.TORSO) -> int:
	"""Apply damage to the character's single HP pool.

	`hit_limb` selects which limb's armor DR is applied (preserving hit-location
	flavor for armor pieces), but the damage itself comes off `current_health` —
	there is no per-limb HP anymore. Defaults to TORSO for condition-driven
	damage (bleeding, poison) and any code path that doesn't know a hit limb.

	A condition's damage tick (_condition_tick_damage) ignores worn armour and
	a raised shield, weaknesses included (round 5).

	`attacker` is optional but should be passed for any character-sourced damage
	so the witness/wake-from-AT_EASE pipeline can attribute the attack."""
	# hit_sound_key() reads these right after the call; a hit on a corpse
	# must not report the previous hit's armour.
	_last_hit_raw = 0.0
	_last_hit_absorbed = 0.0
	_last_hit_by_shield = false
	# The dead take no further damage. Lingering DoTs (bleed from the killing
	# attack) kept ticking through the child ConditionManager and spawned
	# floating numbers over tombstones for ~30s after death; stray AoEs and
	# fall damage numbered corpses too. The killing blow itself still shows —
	# the character is alive when it lands. Corpses are mechanically inert
	# until a resurrect path exists.
	if not is_alive():
		return 0
	# 1. Per-limb armor DR (armor still protects specific hit locations)
	var armor_dr = get_limb_armor(hit_limb)
	# Damage over time ignores armour (round 5, "DoT should Ignore armor"):
	# every condition tick, Burning's first included, comes through here with
	# the tick flag set, so this one line covers them all. Its weaknesses too
	# (Legionnaire's electric -1), so a tick deals what its summary says
	# (ConditionInstance.get_dot_text) whatever is worn. Condition DR and Rage
	# below are not armour and still apply.
	# The off-hand shield's part of armor_dr (get_limb_armor adds it on top of
	# worn armour), so the hit sound can tell a shield block from plate.
	var shield_dr: Dictionary = _off_hand_shield_dr(hit_limb)
	if _condition_tick_damage:
		armor_dr = {}
		shield_dr = {}
	var shield_absorbed: float = 0.0
	var total_damage: int = 0
	var physical_damage_taken: float = 0.0
	var raw_total: float = 0.0
	var raw_val
	var dr_val

	# Character-level DR pool (from conditions like physically_resistant, shielded).
	# Consumed across physical damage types in this hit.
	var character_dr_remaining: float = 0.0
	if condition_manager:
		character_dr_remaining = max(0.0, condition_manager.calculate_effective_stat(0.0, "dr"))
	# Rage joins the same pool, but is read LIVE on every hit because its size
	# tracks current missing HP (see rage_bonus). Pooling it here rather than
	# subtracting it separately gets three things for free: it lands AFTER the
	# per-limb armour DR and its chip floor, it is spent only on the physical
	# types in the branch below, and it is consumed across a multi-type hit
	# exactly like physically_resistant / shielded.
	character_dr_remaining += float(rage_bonus())

	# 2. Calculate damage for each type after resistances
	# Damage armour and condition DR actually stopped (raw minus what got
	# through, positive DR only, the chip floor and Rage included), for the
	# "-N blocked" float below.
	var absorbed_total: float = 0.0
	# Who a Burning / Poisoned / Chilled this hit brings belongs to.
	var condition_source: Node = attacker if is_instance_valid(attacker) and attacker is ProceduralCharacter and attacker != self else null
	for damage_type in damage:
		raw_val = damage[damage_type]
		raw_total += max(0.0, float(raw_val))
		dr_val = armor_dr.get(damage_type, 0)  # Default to 0 if type not in DR
		var after_armor = max(0, raw_val - dr_val)
		# Chip floor: DR is flat subtraction, so a heavily armoured target could
		# reduce a light weapon to exactly 0 and become literally unkillable by
		# it. Any hit that carried real damage always gets through for at least
		# 1 — slowly, but it gets through.
		if raw_val > 0 and after_armor <= 0:
			after_armor = 1
		var char_dr_used: float = 0.0
		if character_dr_remaining > 0 and damage_type in ["slashing", "bludgeoning", "piercing"]:
			char_dr_used = min(character_dr_remaining, after_armor)
			character_dr_remaining -= char_dr_used
		if raw_val > 0:
			var armor_absorbed: float = maxf(0.0, float(raw_val) - float(after_armor))
			absorbed_total += armor_absorbed + char_dr_used
			# DR is one flat sum, so the shield takes its proportional share
			# of what the armour stopped.
			var type_dr: float = float(dr_val)
			var type_shield_dr: float = float(shield_dr.get(damage_type, 0))
			if type_dr > 0.0 and type_shield_dr > 0.0:
				shield_absorbed += armor_absorbed * minf(1.0, type_shield_dr / type_dr)
		var dealt: int = int(after_armor - char_dr_used)
		if dealt > 0:
			handle_damage_effect_based_on_type(dealt, damage_type, hit_limb, location, condition_source)
		total_damage += dealt
		if damage_type in ["slashing", "bludgeoning", "piercing"]:
			physical_damage_taken += dealt
	_last_hit_raw = raw_total
	_last_hit_absorbed = absorbed_total
	# At least half: plate under an iron shield splits a blow evenly, and the
	# shield is what the weapon meets first.
	_last_hit_by_shield = shield_absorbed > 0.0 and shield_absorbed * 2.0 >= absorbed_total

	# A real hit that condition DR or Rage soaked up entirely (armour alone
	# can't: the chip floor) gets no damage number, so say so; otherwise it
	# looks like a miss. notify() drops repeats within 1 s (e.g. DoT ticks).
	# NPCs the party doesn't see (only hears, at most) stay quiet. A sub-1 hit
	# on an unarmoured spot truncates to 0 without anything blocking it.
	if raw_total > 0.0 and total_damage == 0 and absorbed_total > 0.0 and is_alive() \
			and is_inside_tree() and _announces_to_party():
		notify("Blocked", Color(0.75, 0.75, 0.75))
	# A hit armour only partly stopped: a small grey "-N blocked" stacked just
	# above its damage numbers (same parent and spot, so Globals stacks it).
	# Not on DoT ticks, where the same number would float every second.
	var shown_absorbed: int = int(round(absorbed_total))
	if total_damage > 0 and shown_absorbed >= 1 and not _condition_tick_damage \
			and is_inside_tree() and get_parent() and _announces_to_party():
		var text_pos: Vector2 = location if location.length() > 200.0 else to_global(location)
		Globals.show_floating_text("-%d blocked" % shown_absorbed, text_pos, get_parent(), ABSORBED_TEXT_COLOR, 0, ABSORBED_FONT_SIZE)

	# Bide: track actual physical damage that hit HP, for delayed payoff
	if condition_manager and condition_manager.has_active_condition("bide") and physical_damage_taken > 0:
		var bide_inst = condition_manager.get_condition("bide")
		if bide_inst:
			bide_inst.custom_data["absorbed"] = bide_inst.custom_data.get("absorbed", 0.0) + physical_damage_taken

	# 3. Apply the damage to the single HP pool
	var prospective_hp: int = current_health - total_damage
	# Deny Ending: refuses to die. Clamp lethal HP to 1 while active.
	if prospective_hp < 1 and condition_manager and condition_manager.has_active_condition("deny_ending"):
		prospective_hp = 1
		total_damage = current_health - prospective_hp
		# The full damage number already floated up; show why HP stopped at 1.
		# Logged once per Deny Ending, since every later hit at 1 HP lands here too.
		if _announces_to_party():
			var deny_inst = condition_manager.get_condition("deny_ending")
			var first_denial: bool = deny_inst != null and not deny_inst.custom_data.get("death_denied", false)
			if deny_inst:
				deny_inst.custom_data["death_denied"] = true
			notify("Denied!", Color.GOLD)
			if first_denial:
				GameLog.add_entry("%s refuses to die (Deny Ending)." % Name)

	# The law judges this blow on the hunt as it stood before it: our own AI
	# reacts to damaged_by first (dies, panics, acquires the striker), and
	# CrimeManager._victim_hunts reads this through ai.hunt_at_blow.
	var _blow_ai = get_node_or_null("AI")
	if total_damage > 0 and _blow_ai != null and _blow_ai.has_method("snapshot_hunt_before_blow"):
		_blow_ai.snapshot_hunt_before_blow()

	current_health = clamp(prospective_hp, 0, max_health)

	if total_damage > 0:
		_on_self_damaged(int(total_damage), _condition_tick_damage)
		# Allies' witness handlers skip DoT ticks (_on_ally_took_damage).
		emit_signal("took_damage", self, int(total_damage))
		# Broadcast for the AT_EASE wake / witness systems. attacker may be null
		# for condition-driven damage; subscribers handle that gracefully.
		# Callers pass MIXED spaces (weapon/projectile hits are local, ability/
		# condition/fall damage are world — see handle_damage_effect_based_on_type);
		# subscribers (ai.gd wake, Game witness) treat it as WORLD, so a local
		# hit pos sent a no-LOS victim searching toward map origin. Normalize
		# with the same magnitude discrimination the damage-number path uses.
		var world_hit: Vector2 = location if location.length() > 200.0 else to_global(location)
		emit_signal("damaged_by", attacker, world_hit, float(total_damage))
		health_changed.emit(current_health, max_health, self)
	_check_death()
	# A hit that gets through breaks a windup. Damage-over-time ticks
	# (_condition_tick_damage, the one tick flag) and hits armour soaked up
	# entirely don't; a lethal hit goes through the death path.
	var dot_tick: bool = _condition_tick_damage
	if total_damage > 0 and is_alive() and not dot_tick:
		_play_pain_sound()
		# Named only when the party can see the attacker; a hidden archer stays hidden.
		var hit_by: String = "took a hit"
		if is_instance_valid(attacker) and attacker is ProceduralCharacter and attacker != self and attacker._announces_to_party():
			hit_by = "hit by %s" % attacker.Name
		interrupt_cast(hit_by)
	return total_damage


## The impact sound for the hit take_damage just resolved on this character:
## when armour / DR stopped at least half the raw damage, "shield_brace" if an
## off-hand shield did at least half of that stopping, else `armor_key`;
## otherwise `flesh_key`. Call it right after take_damage. The chip floor means armour
## almost never stops a hit outright, so "did it get through" can't decide this.
func hit_sound_key(flesh_key: String, armor_key: String = "armor-impact") -> String:
	if _last_hit_raw <= 0.0 or _last_hit_absorbed < _last_hit_raw * 0.5:
		return flesh_key
	return "shield_brace" if _last_hit_by_shield else armor_key


## A grunt for a hit that hurt but didn't kill (a lethal one screams in
## _on_character_died; a DoT tick has its own quiet sound). A voice for
## humanoids, a yelp for beasts, the same yelp pitched down for monsters;
## undead, plants and the rest take it in silence. At most one per
## PAIN_SFX_COOLDOWN s per character, so a flurry of hits is one grunt.
const PAIN_SFX_COOLDOWN := 0.9

## The pain_beast pool is three recordings of particular animals (1 dog snarl,
## 2 rat scream, 3 bear growl) and beast_death two yelps (1 a wild dog's cry,
## 2 a heavier squeal-grunt), so a random pick let a rat growl like a bear.
## By race_id; "" = no grunt (there's no horse recording). Races not listed
## keep the whole pool.
const BEAST_PAIN_SFX := {"wolf": "pain_beast_1", "rat": "pain_beast_2",
	"bear": "pain_beast_3", "troll": "pain_beast_3", "horse": ""}
const BEAST_DEATH_SFX := {"wolf": "beast_death_1", "rat": "rat_squeak_3",
	"bear": "beast_death_2", "horse": "beast_death_2"}

func _play_pain_sound() -> void:
	var key: String = ""
	var pitch := Vector2(0.92, 1.08)
	if creature_type.begins_with("Humanoid"):
		key = "pain_female" if gender == "female" else "pain_male"
	elif creature_type.begins_with("Beast"):
		key = str(BEAST_PAIN_SFX.get(race_id, "pain_beast"))
	elif creature_type.begins_with("Monstrosity") or creature_type.begins_with("Aberration"):
		key = str(BEAST_PAIN_SFX.get(race_id, "pain_beast"))
		pitch = Vector2(0.7, 0.8)
	if key == "":
		return
	SfxManager.play_throttled("pain_%d" % get_instance_id(), PAIN_SFX_COOLDOWN, key,
		global_position, pitch, -8.0)


func damage_limb(limb_type: LimbType, damage: Dictionary, location: Vector2, attacker = null) -> int:
	"""Legacy entry point. Forwards to take_damage; `limb_type` is treated as
	the hit-location for armor DR purposes only. Kept so existing call sites
	(Game.gd weapon/projectile/thrown, AbilityEffect.gd) keep compiling — new
	code should call take_damage directly."""
	return take_damage(damage, location, attacker, limb_type)

func set_limb_armor(limb_type: LimbType, dr: Dictionary) -> void:
	"""Set armor DR for a limb"""
	var limb = limbs.get(limb_type)
	if limb:
		limb.set_armor(dr)

func get_limb_armor(limb_type: LimbType) -> Dictionary:
	"""Get current armor DR for a limb, worn armor plus any off-hand shield."""
	var limb = limbs.get(limb_type)
	var worn: Dictionary = limb.armor_dr if limb else Globals.DR_0 #DR_0 = {"slashing":0, "bludgeoning": 0, "piercing": 0, "sonic": 0, "radiant":0, "necrotic": 0, "fire":0, "cold":0, "acid":0, "poison":0, "force":0 }
	var shield: Dictionary = _off_hand_shield_dr(limb_type)
	if shield.is_empty():
		return worn
	# Additive: a shield stacks on top of worn armour. Plate + iron_shield can
	# reach 8 physical DR and reduce a dagger to a scratch — that's the point,
	# and the chip floor in take_damage guarantees it can never reach zero.
	var total: Dictionary = worn.duplicate()
	for k in shield.keys():
		total[k] = int(total.get(k, 0)) + int(shield[k])
	return total


# Shields live in the off hand as WeaponShapes, not EquipmentShapes, so
# _refresh_limb_armor (which only walks the five armour slots) never saw them
# and their authored damage_resitances did nothing. Resolve them here instead
# of hooking every off-hand mutation site in inventory.gd. A raised shield
# covers the torso and arms — not the head or legs.
const _SHIELD_COVERED_LIMBS := [LimbType.TORSO, LimbType.LEFT_ARM, LimbType.RIGHT_ARM]

func _off_hand_shield_dr(limb_type: LimbType) -> Dictionary:
	if not limb_type in _SHIELD_COVERED_LIMBS:
		return {}
	if inventory == null or not is_instance_valid(inventory):
		return {}
	var off = inventory.off_hand_item
	if off == null or not is_instance_valid(off):
		return {}
	if not (off is WeaponShape) or off.weapon_type != WeaponShape.WeaponType.SHIELD:
		return {}
	return off.damage_resitances


# Map equipment slots to limb types for armor
static func get_limb_for_equipment_slot(slot: int) -> Array[LimbType]:
	# EquipmentShape.EquipmentSlot values
	match slot:
		0:  # HEAD
			return [LimbType.HEAD]
		1:  # TORSO
			return [LimbType.TORSO, LimbType.LEFT_ARM, LimbType.RIGHT_ARM]
		2:  # BACK (capes, backpacks) — had no case at all, so every cape and
			# pack contributed exactly zero DR no matter what Items.json said.
			return [LimbType.TORSO]
		3:  # LEGS
			return [LimbType.LEFT_LEG, LimbType.RIGHT_LEG]
		4:  # FEET
			return [LimbType.LEFT_LEG, LimbType.RIGHT_LEG]  # Feet armor protects legs too
		_:
			return []
# Determine which limb was hit based on local hit position
func get_limb_at_position(local_pos: Vector2, body_width: float, body_height: float) -> LimbType:
	"""Determine which limb is at a local position relative to character center"""
	# The biped physics body is a CIRCLE (radius _body_circle_radius) — melee
	# and projectile contacts land on its rim, OUTSIDE the rect silhouette
	# these thresholds were tuned for (a frontal contact at -r read as HEAD
	# for every mainline race). Rescale rim-space onto the old rect extents
	# first. Quadrupeds keep a body-length capsule whose silhouette already
	# tracks the old rect — no rescale.
	var r := _body_circle_radius()
	if r > 0.5 and body_type != BodyType.QUADRUPED:
		var front := -head_length * 0.35
		var back := shoulder_y_offset + leg_length
		local_pos.x = clampf(local_pos.x / r, -1.0, 1.0) * (body_width * 0.5)
		local_pos.y = front + (clampf(local_pos.y / r, -1.0, 1.0) + 1.0) * 0.5 * (back - front)
	var x = local_pos.x
	var y = local_pos.y
	
	# Head is at front center (negative Y)
	if y < -body_height * 0.3 and abs(x) < body_width * 0.3:
		return LimbType.HEAD
	
	# Arms are to the sides
	if abs(x) > body_width * 0.35:
		if x < 0:
			return LimbType.LEFT_ARM
		else:
			return LimbType.RIGHT_ARM
	
	# Legs are at the back (positive Y in our coordinate system after the fix)
	# Actually legs are forward now (-Y), but let's check lower body area
	if y > body_height * 0.2:
		if x < 0:
			return LimbType.LEFT_LEG
		else:
			return LimbType.RIGHT_LEG
	# Default to torso
	return LimbType.TORSO
func set_stats(str_val: int, con_val: int, dex_val: int) -> void:
	"""Set character stats"""
	strength = str_val
	constitution = con_val
	dexterity = dex_val
	
func get_status_string() -> String:
	"""Get a debug string showing character HP and any severed/disabled limbs."""
	var parts: Array = ["HP: %d/%d" % [current_health, max_health]]
	for limb_type in LimbType.values():
		var limb = limbs.get(limb_type)
		if not limb:
			continue
		if limb.is_severed:
			parts.append("%s [SEVERED]" % limb.name)
		elif limb.is_disabled:
			parts.append("%s [DISABLED]" % limb.name)
	return "\n".join(parts)
func get_dash_range() -> float:
	"""Maximum world-space distance a single dash() can cover, derived from
	dash_speed × dash_duration. Exposed so the path planner and the aim-line
	preview can clamp to the same reach the dash itself enforces."""
	return move_speed * dash_speed_multiplier * dash_duration

func dash(target_pos: Vector2) -> void:
	"""Player-input dash. Drives motion through dash_to (move_and_slide), so
	walls actually stop the dash. Distance is clamped to one dash_duration
	worth of dash-speed travel so abilities and shift-dash share the same
	bounded burst feel."""
	if _dash_motion_active:
		return
	if dash_cooldown_timer > 0.0:
		# Also reached by a planned dash that comes up during the cooldown.
		if is_party_member():
			notify("Dash recovering", Color(1.0, 0.6, 0.4), "%s can't dash yet: still recovering from the last dash." % Name)
		return
	var to_target = target_pos - global_position
	var distance = to_target.length()
	if distance < 1.0:
		return
	var dash_speed: float = move_speed * dash_speed_multiplier
	var max_distance: float = get_dash_range()
	var clamped_target := target_pos
	if distance > max_distance:
		clamped_target = global_position + to_target / distance * max_distance
	dash_cooldown_timer = dash_cooldown
	SfxManager.play("haste_wind", global_position, Vector2(0.95, 1.1), -8.0)
	dash_to(clamped_target, dash_speed)

# ===== EVENTS =====

func _on_limb_damaged(limb_type: int, damage_info: Dictionary) -> void:
	# React to being hit. (Currently nothing subscribes to a "limb damaged"
	# signal — kept as a stub so AI/condition callbacks can hook in later.)
	if damage_info.get("actual_damage", 0) > 0:
		# Stun briefly
		if not "stunned" in conditions:
			condition_manager.apply_condition("stunned")

		# Check if should retreat (low health) — single HP pool replaces the
		# old torso-HP percentage.
		var hp_percent: float = float(current_health) / float(max(1, max_health))
		# TODO: Will Check for retreat using ability check function (hp_percent)
		
func _on_character_died() -> void:
	if $AI.current_state == $AI.AIState.DEAD:
		return  # Already dead, don't re-trigger
	# Death releases any active Concentration spells (they end with the caster).
	if not active_concentrations.is_empty():
		_release_concentration_all()
	# begins_with: dhampir, high elves and aedelfs are "Humanoid, <subtype>".
	if creature_type.begins_with("Humanoid"):
		if gender == "female":
			SfxManager.play("woman-death-scream", global_position)
		else:
			SfxManager.play("man-death-scream", global_position)
		# The scream is a real in-world sound, not just player-facing audio:
		# alarm channel (empty payload = wake-and-return in the AI) so it
		# bypasses the ambient same-faction gate and carries across a plaza —
		# allies out of sight of a kill now come looking.
		HearingManager.emit(global_position, 1.5, self, "alarm", {})
	elif creature_type.begins_with("Beast"):
		SfxManager.play(str(BEAST_DEATH_SFX.get(race_id, "beast_death")), global_position)
	elif creature_type.contains("Undead"):
		SfxManager.play("undead_death", global_position)
	else:
		SfxManager.play("monster_death", global_position)
	$AI.die()
	character_died.emit()
	# The one death line in the log (Game.gd only prints). Deaths of NPCs the
	# party can't see stay unannounced. restore_dead_state skips this path, so
	# re-entering a map doesn't repeat it. A death whose cause was already
	# logged (DEATH_LOGGED_META, set by the Fatal Attraction chain) isn't
	# announced twice.
	if _announces_to_party() and not has_meta(DEATH_LOGGED_META):
		GameLog.add_entry("[color=#cc3333]%s has died.[/color]" % (Name if Name != "" else String(name)))
	_enter_corpse_state()

	# Fatal Attraction: linked death — if partner is still alive, kill them too
	if condition_manager.has_condition("fatal_attraction"):
		var fa_instance = condition_manager.conditions.get("fatal_attraction")
		if fa_instance and is_instance_valid(fa_instance.source) and fa_instance.source.is_alive():
			var partner = fa_instance.source
			# Named only where the party can see the partner.
			if partner._announces_to_party():
				GameLog.add_entry(partner.Name + " dies from the severed bond of Fatal Attraction!")
			# Remove their fatal_attraction first to prevent infinite recursion
			var partner_cm = partner.get_node_or_null("ConditionManager")
			if partner_cm:
				partner_cm.remove_condition("fatal_attraction")
			# Kill the partner directly — the single HP pool replaces the old
			# "zero out torso HP" trick. The line above explains this death, so
			# the partner skips the generic "has died." line.
			partner.set_meta(DEATH_LOGGED_META, true)
			partner.current_health = 0
			partner.health_changed.emit(partner.current_health, partner.max_health, partner)
			partner._check_death()
			if is_instance_valid(partner):
				partner.remove_meta(DEATH_LOGGED_META)

func _enter_corpse_state() -> void:
	## Visual + physics state of a corpse, with no death events. Shared by
	## _on_character_died and restore_dead_state.
	_hide_living_visuals()
	_show_death_marker()
	if _rig2 != null:
		_rig2_corpse()
	set_process(false)
	# A corpse keeps its conditions (only worn and drawn-weapon ones are
	# stripped below) and takes no tick damage, so a killing fire blow's
	# flames, frost or poison bubbles would play over the marker for as long
	# as the condition lasts. The conditions stay; only their presentation goes.
	if condition_manager:
		for inst in condition_manager.conditions.values():
			_remove_condition_vfx(inst)
			_stop_condition_sfx(inst)
	# Nor do their overhead condition icons stay: a corpse reads only as dead.
	# Nothing brings a corpse back today; should one live again,
	# _refresh_condition_display shows them (a revive path should call it, as
	# it must undo the rest of this state).
	if _condition_display:
		_condition_display.visible = false
	# set_process(false) is PER-NODE: child systems keep processing on the
	# corpse. An armed targeting preview kept following the mouse forever over
	# the battlefield and overlapped every later cast's preview (playtest
	# find); queued ghost indicators outlived their caster; an in-flight cast
	# would complete from a corpse. Scrub all three. (Non-interruptible
	# abilities are kept — a dying breath may still finish those.)
	if targeting_system != null:
		targeting_system.cancel_targeting()
		targeting_system.clear_all_queued_indicators()
	# ...and the plan those ghosts belonged to. PathDrawer is a CHILD with
	# process_mode = ALWAYS, so set_process(false) above does not stop it: without
	# this the corpse kept painting its route ribbon, node discs and order badges
	# over the battlefield, tethered to blasts that were just deleted.
	if tactical_path != null:
		tactical_path.clear()
		if path_drawer != null:
			path_drawer.queue_redraw()
	# ...and its queued steps. ActionQueue is a child with PROCESS_MODE_ALWAYS
	# too, so without this a corpse's queue went on to cast, swing or dash.
	if action_queue != null:
		action_queue.cancel_all()
	if ability_manager != null:
		# Windups and step sequences alike, silently; interrupt_cast now only
		# covers windups and announces.
		ability_manager.cancel_cast("", true)
	# Corpse body physics: move the body OFF the CHARACTERS layer instead of
	# disabling its shape. Melee kills arrive inside the weapon-hitbox
	# body_entered flush, where the physics server silently REJECTS
	# body_set_shape_disabled — the node property read true but the shape
	# stayed live, so every melee-killed corpse kept a clickable CHARACTERS
	# body: right-clicks near the killer opened context menus on tombstones in
	# an inescapable menu/dismiss loop, projectiles despawned on corpses, and
	# doors refused to close over them. Deferred writes always land after the
	# flush. On CORPSES the body blocks nothing (no composite mask includes
	# that bit) but stays point-queryable, so the corpse can be clicked and
	# looted (Search Body). The Area2D stays enabled for overlap queries, but
	# it no longer REPELS — get_separation_vector skips the dead so the living
	# step over corpses instead of orbiting them.
	set_deferred("collision_layer", CollisionLayers.CORPSES)
	set_deferred("collision_mask", 0)
	# Loot view: the corpse's inventory dict-array IS its container contents
	# (same Array reference — ChestInventoryWindow transfers mutate the real
	# inventory, and save/load persists them for free). Held/stowed weapon
	# NODES are flattened into dicts first (a dead swordsman's sword must be
	# lootable, and cleared hands stop capture/restore re-arming the corpse).
	# Equipped-armor marks are stripped so a looted piece doesn't auto-equip
	# on the receiver's next save-load. Idempotent: restore_dead_state re-runs
	# this on map re-entry after Game re-equips saved weapons; the flatten's
	# id-dedupe converges instead of duplicating.
	if inventory != null:
		# Strip while-drawn/worn conditions BEFORE flattening: flatten nulls
		# the hands with NO active_weapon_changed signal, which would leak
		# permanent conditions (inking, winters_grip) ticking on the corpse.
		_remove_drawn_weapon_conditions("Main")
		_remove_drawn_weapon_conditions("Off")
		for slot in _worn_slot_conditions.keys():
			if condition_manager:
				for cid in _worn_slot_conditions[slot]:
					condition_manager.remove_condition(cid)
		_worn_slot_conditions.clear()
		if inventory.has_method("flatten_for_corpse"):
			inventory.flatten_for_corpse()
		contents = inventory.items
		for d in inventory.items:
			if d is Dictionary:
				d.erase("_equipped")

func restore_dead_state() -> void:
	## Re-enter the corpse state for a character respawned at 0 HP after a map
	## transition or save load. Deliberately skips the death scream,
	## character_died signal, and Fatal Attraction chain so those one-shot
	## events don't re-fire every time we re-enter a map.
	if has_node("AI") and $AI.current_state != $AI.AIState.DEAD:
		$AI.die()
	_enter_corpse_state()

# ===== BLEED VFX BURST =====
#
# Replaces the old cartoon-sized Sprite2D blood drop pool. Spawns a short,
# self-destructing GPU-particle burst of the bleeding VFX scene at `origin`
# (in character-local space). Called on hit impacts and on severing.
func _spawn_bleed_burst(origin: Vector2, intensity: float = 1.0) -> void:
	var scene := _load_effect_scene("res://vfx/bleeding.tscn")
	if not scene:
		return
	var vfx := scene.instantiate()
	vfx.z_index = 10
	add_child(vfx)
	vfx.position = origin
	if vfx.has_method("burst"):
		vfx.burst(intensity)
	else:
		# Fallback: play briefly, then free.
		if vfx.has_method("play"):
			vfx.play(intensity)
		get_tree().create_timer(1.0).timeout.connect(func():
			if is_instance_valid(vfx):
				vfx.queue_free()
		, CONNECT_ONE_SHOT)


# ===== LIMB SEVERING =====

func _handle_limb_severing(limb_type: ProceduralCharacter.LimbType) -> void:
	"""Handle visual and equipment changes when a limb is severed"""
	# Hide the limb visual
	_hide_limb_visual(limb_type)
	
	# Drop equipment from that limb
	_drop_limb_equipment(limb_type)
	
	# Clear wound lines on that limb
	_clear_limb_wounds(limb_type)
	
	# Add stump visual
	_add_stump_visual(limb_type)

func _hide_limb_visual(limb_type: ProceduralCharacter.LimbType) -> void:
	"""Hide the Line2D visual for a severed limb"""
	var limb_node: Line2D = null
	
	match limb_type:
		ProceduralCharacter.LimbType.LEFT_ARM:
			limb_node = self.left_arm
		ProceduralCharacter.LimbType.RIGHT_ARM:
			limb_node = self.right_arm
		ProceduralCharacter.LimbType.LEFT_LEG:
			limb_node = self.left_leg
		ProceduralCharacter.LimbType.RIGHT_LEG:
			limb_node = self.right_leg
		# HEAD and TORSO severing = death, no need to hide
	
	if limb_node:
		limb_node.visible = false

func _drop_limb_equipment(limb_type: ProceduralCharacter.LimbType) -> void:
	"""Drop any equipment held on the severed limb"""
	match limb_type:
		ProceduralCharacter.LimbType.RIGHT_ARM:
			# Drop held weapon
			if self.current_main_hand_item:
				_drop_weapon()
		ProceduralCharacter.LimbType.LEFT_ARM:
			# Could handle shield/off-hand here
			pass
		ProceduralCharacter.LimbType.LEFT_LEG, ProceduralCharacter.LimbType.RIGHT_LEG:
			# Check if both legs are severed for feet equipment
			var left_severed = severed_limbs.get(ProceduralCharacter.LimbType.LEFT_LEG, false)
			var right_severed = severed_limbs.get(ProceduralCharacter.LimbType.RIGHT_LEG, false)
			if left_severed and right_severed:
				if self.feet_equipment:
					self.unequip_slot(EquipmentShape.EquipmentSlot.FEET)
		ProceduralCharacter.LimbType.HEAD:
			# Drop head equipment
			if self.head_equipment:
				self.unequip_slot(EquipmentShape.EquipmentSlot.HEAD)

func _drop_weapon(hand:String = "Main") -> void:
	"""Drop the currently held weapon"""
	if not self.current_main_hand_item or self.current_off_hand_item:
		return
	var weapon
	# Store reference before removing
	if current_hand == "Main":
		weapon = self.current_main_hand_item
	else:
		weapon = self.current_off_hand_item
	
	# Remove from inventory's active slot
	self.inventory.holster_weapon()
	
	# Optionally: spawn a dropped weapon pickup here
	# For now, just remove it
	print("Weapon dropped due to arm severing: ", weapon.name if weapon else "unknown")

func _clear_limb_wounds(limb_type: ProceduralCharacter.LimbType) -> void:
	"""Remove all wound lines from a limb"""
	if wound_lines.has(limb_type):
		for wound in wound_lines[limb_type]:
			if is_instance_valid(wound):
				wound.queue_free()
		wound_lines[limb_type].clear()

func _add_stump_visual(limb_type: ProceduralCharacter.LimbType) -> void:
	"""Add a bloody stump where the limb was"""
	var stump_pos = _get_limb_attachment_position(limb_type)
	
	# Create a small circle for the stump
	var stump = Line2D.new()
	stump.name = "Stump_" + ProceduralCharacter.LimbType.keys()[limb_type]
	stump.width = 6.0
	stump.default_color = stump_color
	stump.begin_cap_mode = Line2D.LINE_CAP_ROUND
	stump.end_cap_mode = Line2D.LINE_CAP_ROUND
	stump.z_index = 3
	
	# Short line to represent stump
	stump.add_point(stump_pos)
	stump.add_point(stump_pos + Vector2(2, 2))
	
	add_child(stump)

func _update_severed_limb_visuals() -> void:
	"""Keep severed limbs hidden (in case animation tries to show them)"""
	for limb_type in severed_limbs:
		if severed_limbs[limb_type]:
			_hide_limb_visual(limb_type)


func _pick_random_severable_limb() -> int:
	"""Pick a non-lethal, non-already-severed limb for random-target sever
	effects. Falls back to RIGHT_ARM if every non-lethal limb is already gone
	(a deliberate quirky default — at that point the character is mostly torso
	anyway and the caller can decide to no-op)."""
	var candidates: Array[int] = []
	for limb_type in [LimbType.LEFT_ARM, LimbType.RIGHT_ARM, LimbType.LEFT_LEG, LimbType.RIGHT_LEG]:
		if not severed_limbs.get(limb_type, false):
			candidates.append(limb_type)
	if candidates.is_empty():
		return LimbType.RIGHT_ARM
	return candidates[randi() % candidates.size()]


func _on_limb_severed(limb_type: ProceduralCharacter.LimbType) -> void:
	"""Single entry point for losing a limb. Called by:
	  * condition triggered_effects of type 'sever_limb'
	  * ability effects of type 'sever_limb'
	  * (defense in depth) anything that needs to forcibly remove a limb.
	Severing HEAD or TORSO is always lethal — current_health is zeroed and
	_check_death is fired. There is no longer an HP-driven sever path."""
	severed_limbs[limb_type] = true
	var limb = limbs.get(limb_type)
	if limb:
		limb.is_severed = true
	emit_signal("limb_severed_event", self, limb_type)

	# Apply a strong bleed to the severed limb and spawn a big one-shot burst.
	# (Bleeding's tick still chips current_health via take_damage on TORSO.)
	condition_manager.apply_condition("bleeding", null, int(sever_blood_multiplier), -2.0, limb_type)
	var limb_pos = _get_limb_center_position(limb_type)
	_spawn_bleed_burst(limb_pos, sever_blood_multiplier)
	SfxManager.play("gore", global_position, Vector2(0.9, 1.1), -4.0)

	# Hide the limb visual and drop equipment
	_handle_limb_severing(limb_type)

	# Lethal limbs: head or torso loss kills the character outright.
	if limb_type == LimbType.HEAD or limb_type == LimbType.TORSO:
		current_health = 0
		health_changed.emit(current_health, max_health, self)
		_check_death()

# ===== HELPER FUNCTIONS =====

const NOTIFY_REPEAT_MS := 1000
var _last_notify_text: String = ""
var _last_notify_ms: int = -NOTIFY_REPEAT_MS

## Player-facing notice over this character: a short floating word/phrase,
## plus a GameLog line when log_text is given. The standard channel for
## refusals and hidden outcomes ("Out of ammo", "Immune", "Blocked").
## Identical notices within NOTIFY_REPEAT_MS are dropped, so callers that run
## every frame can't stack labels.
func notify(text: String, color: Color = Color.WHITE, log_text: String = "") -> void:
	var now := Time.get_ticks_msec()
	if text == _last_notify_text and now - _last_notify_ms < NOTIFY_REPEAT_MS:
		return
	_last_notify_text = text
	_last_notify_ms = now
	if get_parent():
		# While paused only PROCESS_MODE_ALWAYS nodes tween, so parent the label
		# to the character then (it is top_level) or it hangs until unpause.
		var host: Node = self if PauseManager.is_paused else get_parent()
		Globals.show_floating_text(text, global_position, host, color, 0, Globals.NOTICE_FONT_SIZE)
	if not log_text.is_empty():
		GameLog.add_entry(log_text)

## True for characters in the player's party (controlled or not).
func is_party_member() -> bool:
	return game != null and is_instance_valid(game) and "party_chars" in game and self in game.party_chars

## True when what happens to this character may be shown to the player: a
## party member, or an NPC the party currently sees (Game.is_seen_by_party:
## line of sight, not a hearing pulse). Without a Game (headless harnesses)
## falls back to `visible`.
func _announces_to_party() -> bool:
	if is_party_member():
		return true
	if game != null and is_instance_valid(game) and game.has_method("is_seen_by_party"):
		return game.is_seen_by_party(self)
	return visible

## The active condition that stops this character acting (Stunned, Frozen,
## Apathetic, Unconscious: the "incapacitate" trait), or null. Suppressed
## instances don't count.
func get_incapacitating_condition() -> ConditionInstance:
	if condition_manager == null:
		return null
	for inst in condition_manager.get_conditions_with_trait("incapacitate"):
		if inst.is_active():
			return inst
	return null

## Refusal notice for an attack the player ordered: a click on a selected
## character, or a queued attack coming up. AI-driven attacks (an unselected
## member's combat AI keeps swinging even while its plan walks it) can retry
## every frame, so they stay silent.
func _announce_attack_refusal(short_text: String, log_text: String) -> void:
	if not is_party_member():
		return
	var queued_attack: bool = action_queue != null and action_queue.current_action != null \
			and action_queue.current_action.type in [ActionQueue.ActionType.ATTACK, ActionQueue.ActionType.ATTACK_TARGET]
	if not is_player_controlled and not queued_attack:
		return
	notify(short_text, Color(1.0, 0.6, 0.4), log_text)

func _get_limb_center_position(limb_type: ProceduralCharacter.LimbType) -> Vector2:
	"""Get the center position of a limb in local coordinates"""
	match limb_type:
		ProceduralCharacter.LimbType.HEAD:
			return Vector2(0, -self.head_length * 0.1)
		ProceduralCharacter.LimbType.TORSO:
			return Vector2(0, self.shoulder_y_offset)
		ProceduralCharacter.LimbType.LEFT_ARM:
			if self.left_arm_joints.size() > 1:
				# Middle of arm
				var start = self.left_arm_joints[0]
				var end = self.left_arm_joints[-1]
				return (start + end) / 2
			return Vector2(-self.body_width / 2, self.shoulder_y_offset)
		ProceduralCharacter.LimbType.RIGHT_ARM:
			if self.right_arm_joints.size() > 1:
				var start = self.right_arm_joints[0]
				var end = self.right_arm_joints[-1]
				return (start + end) / 2
			return Vector2(self.body_width / 2, self.shoulder_y_offset)
		ProceduralCharacter.LimbType.LEFT_LEG:
			return Vector2(-self.leg_spacing, self.shoulder_y_offset + self.leg_length / 2)
		ProceduralCharacter.LimbType.RIGHT_LEG:
			return Vector2(self.leg_spacing, self.shoulder_y_offset + self.leg_length / 2)
	return Vector2.ZERO

func _get_limb_attachment_position(limb_type: ProceduralCharacter.LimbType) -> Vector2:
	"""Get where a limb attaches to the body"""
	match limb_type:
		ProceduralCharacter.LimbType.LEFT_ARM:
			return Vector2(-self.body_width / 2, self.shoulder_y_offset)
		ProceduralCharacter.LimbType.RIGHT_ARM:
			return Vector2(self.body_width / 2, self.shoulder_y_offset)
		ProceduralCharacter.LimbType.LEFT_LEG:
			return Vector2(-self.leg_spacing, self.shoulder_y_offset + 2)
		ProceduralCharacter.LimbType.RIGHT_LEG:
			return Vector2(self.leg_spacing, self.shoulder_y_offset + 2)
	return Vector2.ZERO

func _get_limb_size(limb_type: ProceduralCharacter.LimbType) -> Vector2:
	"""Get approximate size of a limb for wound placement"""
	match limb_type:
		ProceduralCharacter.LimbType.HEAD:
			return Vector2(self.head_width, self.head_length)
		ProceduralCharacter.LimbType.TORSO:
			return Vector2(self.body_width, self.body_height)
		ProceduralCharacter.LimbType.LEFT_ARM, ProceduralCharacter.LimbType.RIGHT_ARM:
			var arm_length = 0.0
			for seg in self.ARM_SEGMENT_LENGTHS:
				arm_length += seg
			return Vector2(arm_length, 7.0)
		ProceduralCharacter.LimbType.LEFT_LEG, ProceduralCharacter.LimbType.RIGHT_LEG:
			return Vector2(self.leg_width, self.leg_length)
	return Vector2(10, 10)

# ===== CLEANUP =====

func clear_all_wounds() -> void:
	"""Remove all wound effects (for healing, respawn, etc.)"""
	for limb_type in wound_lines:
		for wound in wound_lines[limb_type]:
			if is_instance_valid(wound):
				wound.queue_free()
		wound_lines[limb_type].clear()

func reset_severed_limbs() -> void:
	"""Reset all severed limbs (for respawn)"""
	for limb_type in severed_limbs:
		severed_limbs[limb_type] = false
	
	# Show all limb visuals again
	if self.left_arm:
		self.left_arm.visible = true
	if self.right_arm:
		self.right_arm.visible = true
	if self.left_leg:
		self.left_leg.visible = true
	if self.right_leg:
		self.right_leg.visible = true
	
	# Remove stump visuals
	for child in get_children():
		if child.name.begins_with("Stump_"):
			child.queue_free()

func handle_damage_effect_based_on_type(damage: int, damage_type: String, limb: LimbType, location: Vector2, attacker: Node = null):
		# Floating damage number. Callers pass either local hit pos (Game.gd weapon/projectile/thrown)
		# or global pos (AbilityEffect, condition tick); discriminate by magnitude.
		var world_pos: Vector2 = location if location.length() > 200.0 else to_global(location)
		# Only over characters the party sees (_announces_to_party: party
		# always, NPCs by this frame's LOS pass). The label is parented beside
		# the character, so an unseen NPC's hidden sprite wouldn't hide it, and
		# DoT ticks and AoE would float numbers through walls and fog.
		if _announces_to_party():
			Globals.show_floating_text(str(damage), world_pos, get_parent(), Globals.damage_color(damage_type))
		# canceled_by_trait: damage of a type actually dealt carries it as a
		# trait (fire thaws Chilled and Frozen, cold puts out Burning), before
		# the hit's own condition below lands.
		_cancel_conditions_by_damage(damage_type, attacker)
		#match statement for adding conditions, or knockback for force
		match damage_type:
			"slashing":
				# Slashing applies a bleed on the hit limb (bleeding's damage
				# tick is still routed to the single HP pool — see
				# _on_triggered_effect_fired). Limbs are no longer severed by
				# raw slash damage; severing only happens via a condition or
				# ability effect (see _on_limb_severed callers).
				_apply_damage_type_condition("bleeding", limb, null, damage)
				# world_pos -> local: _spawn_bleed_burst positions in local
				# space, and a caller's GLOBAL location threw the spatter
				# hundreds of px off the body
				_spawn_bleed_burst(to_local(world_pos), 2.0)
				_spatter_blood(world_pos, damage)
			"piercing":
				_apply_damage_type_condition("bleeding", limb, null, damage)
				_spawn_bleed_burst(to_local(world_pos), 1.5)
				_spatter_blood(world_pos, damage)
			"fire", "poison", "cold":
				# Burning / Poisoned / Chilled through ConditionManager (they
				# used to land in the dead legacy `conditions` dict). Whole-body,
				# so no target limb. Carries the attacker (kill credit for a burn
				# death). Bleeding above stays sourceless: with a source its CON
				# save would announce on every slash.
				_apply_damage_type_condition(DAMAGE_TYPE_CONDITIONS[damage_type], null, attacker, damage)

			"electric", "lightning":
				# Propagate the hit through any contiguous conductive surface
				# or fluid the character is standing on (water, blood, etc.).
				# The electrified surface itself ticks shocked + CON-save stun.
				# A condition tick (Shocked's own damage) doesn't propagate, or
				# the tile and the condition would keep refreshing each other.
				var game = get_tree().current_scene
				if not _condition_tick_damage and game and "surface_manager" in game and game.surface_manager:
					var tile = GridManager.world_to_map(global_position)
					game.surface_manager.try_electrify(tile)

			_:
				# This is the 'default' case (wildcard)
				# useful for damage types that don't have conditions yet
				pass
					
# ===== PUBLIC API =====
		# Visual feedback could be added here (screen shake, etc)

func apply_stagger(intensity: float) -> void:
	"""Apply stagger effect to character (interrupts attack, brief pause)"""
	if self.attack_animator:
		# Interrupt current attack if stagger is strong enough
		if intensity >= 0.2 and self.attack_animator.is_attacking:
			self.attack_animator.interrupt_attack()
			#TODO: implement movement and shaking of the character
		
func disarm_character() -> void:
	"""Force character to drop their weapon"""
	if not drop_held_weapon("Main"):
		# Nothing droppable in hand (unarmed / AbilityShape): just interrupt.
		if self.attack_animator:
			self.attack_animator.interrupt_attack()


func drop_held_weapon(hand: String = "Main") -> bool:
	# A REAL disarm: the held weapon leaves the character entirely and lands
	# at their feet as a world item (not stowed — that was the old TODO).
	var weapon = current_main_hand_item if hand == "Main" else current_off_hand_item
	if weapon == null or not (weapon is WeaponShape):
		return false
	var wid: String = str(weapon.id)
	if wid == "":
		return false
	if self.attack_animator:
		self.attack_animator.interrupt_attack()
	# Clear the hand WITHOUT stowing; the active_weapon_changed handler
	# detaches the node and strips while-drawn conditions.
	if inventory:
		if hand == "Main":
			inventory.main_hand_item = null
		else:
			inventory.off_hand_item = null
		inventory.emit_signal("active_weapon_changed", null, hand)
	weapon.queue_free()
	var game = get_tree().current_scene
	if game and game.has_method("create_item"):
		var drop_pos: Vector2 = global_position + Vector2(randf_range(-18, 18), randf_range(12, 26))
		# Carry the theft mark — a fresh canonical copy would launder a stolen
		# weapon clean (confiscation/return-goods sweeps read stolen_from).
		var extras := {}
		if weapon.stolen_from != "":
			extras["stolen_from"] = weapon.stolen_from
		game.create_item(wid, drop_pos, 1, extras)
		SfxManager.play("sword-fall", drop_pos, Vector2(0.9, 1.1), -4.0)
	var disarm_line := "%s is disarmed — their %s clatters to the ground!" % [Name, weapon.display_name]
	# Floats too where the party can see it: the game log starts closed. One
	# the party can't see isn't named: the dropped weapon is the only tell.
	if _announces_to_party():
		notify("Disarmed!", Color(1.0, 0.6, 0.4), disarm_line)
	return true

func set_target(target: ProceduralCharacter) -> void:
	if target and $AI._is_enemy(target):
		$AI._acquire_target(target)

func clear_target() -> void:
	$AI._lose_target()

func get_state_name() -> String:
	return $AI.AIState.keys()[$AI.current_state]
	
func _on_time_updated(_hour: int, _minute: int, _second: int):
	# Bleeding is driven by the ConditionManager's triggered_effects on the
	# "bleeding" condition: every 2 s it deals damage routed to the torso
	# (see _on_triggered_effect_fired), and every 2s it drops a blood fluid
	# puddle (see _handle_bleed_puddle). Death from bleeding is just torso
	# HP reaching 0.
	pass

#Ability Checks, character.gd code
# `domain` is a flexible parameter for historical reasons:
#   Dictionary {"advantages": [...], "disadvantages": [...]}
#   Array — treated as advantages only (matches existing dialogue calls like
#     `protagonist.ability_check('charisma', ['secular', 'occult'])`)
#   int / float — treated as a static DC; replaces the default stat-derived target
#   Object with .advantages / .disadvantages fields
func ability_check(stat, domain) -> int:
	var roll = randi() % 100 + 1
	var success_target = get_stat_by_name(stat)
	var bonus = 0
	var advs: Array = []
	var disadvs: Array = []
	if domain is Dictionary:
		advs = domain.get("advantages", [])
		disadvs = domain.get("disadvantages", [])
	elif domain is Array:
		advs = domain
	elif typeof(domain) == TYPE_INT or typeof(domain) == TYPE_FLOAT:
		success_target = int(domain)
	elif domain != null:
		if "advantages" in domain:
			advs = domain.advantages
		if "disadvantages" in domain:
			disadvs = domain.disadvantages
	for trait_id in advs:
		if traits.has(trait_id): bonus += 20 * traits[trait_id]
	for trait_id in disadvs:
		if traits.has(trait_id): bonus -= 20 * traits[trait_id]
	success_target += bonus
	# Exposed for the log lines of otherwise hidden rolls (dialogue checks,
	# downtime checks).
	last_check = {"roll": roll, "target": success_target}
	return _calculate_success_level(roll, success_target)

## The last ability_check's {"roll", "target"}, read by the log lines that
## report hidden rolls (Dialogue_Manager, DowntimeResolver).
var last_check: Dictionary = {}

## Check / save target for a stat, condition modifiers included (Weakened's
## -STR, Courageous's +Will, Hasted's x1.5 DEX). Unknown names (dialogue
## domains like "persuasion") fall back to an average 50.
func get_stat_by_name(stat_name) -> int:
	# Accept either String or StringName; normalize so callers don't have to care.
	var key := StringName(str(stat_name).to_lower())
	match key:
		&"str", &"strength": return int(effective_strength())
		&"dex", &"dexterity": return int(effective_dexterity())
		&"con", &"constitution": return int(effective_constitution())
		&"int", &"intelligence": return int(effective_intelligence())
		&"cha", &"charisma": return int(effective_charisma())
		# Missing arm meant every will-save (frightened, panicked, charms)
		# silently rolled against the flat-50 fallback below.
		&"wil", &"will", &"wis", &"wisdom": return int(effective_will())
	return 50

## Roll a saving throw against `stat_name` and return the tier delta to apply to
## an incoming condition's stack count.
##   margin = stat - d100
##   margin >= 0  → success.  Crit success (margin >= 50 OR roll <= CRIT_THRESHOLD) → -2, else -1.
##   margin <  0  → failure.  Crit fail   (margin <= -50 OR roll >= CRIT_FAIL_THRESHOLD) → +1, else 0.
## Crit thresholds compose with the margin rule: either alone is enough to crit.
## In the success branch the crit_fail check is intentionally ignored (margin
## determines pass/fail first; the crit rules only intensify the outcome).
func saving_throw(stat_name, save_bonus: int = 0) -> int:
	var stat: int = get_stat_by_name(stat_name)
	var roll: int = randi() % 100 + 1
	last_save_roll = roll
	last_save_target = stat + save_bonus
	var margin: int = stat + save_bonus - roll
	# Explicit `: bool` rather than `:=` — CRIT_THRESHOLD / CRIT_FAIL_THRESHOLD
	# are declared untyped (var CRIT_THRESHOLD = 5), so the comparison result
	# can't be type-inferred and the parser rejects `var x := …` here.
	var crit_success: bool = roll <= CRIT_THRESHOLD
	var crit_fail: bool = roll >= CRIT_FAIL_THRESHOLD
	if margin >= 0:
		if margin >= 50 or crit_success:
			return -2
		return -1
	else:
		if margin <= -50 or crit_fail:
			return 1
		return 0

## saving_throw's last d100 roll and the target it rolled against (-1 before
## any save), read by ConditionManager's save notices and log lines.
var last_save_roll: int = -1
var last_save_target: int = -1

func _calculate_success_level(roll: int, target: int) -> int:
	var margin = target - roll
	var level = 0
	
	if margin >= 0: # It's a success
		level = 1 + int(margin / 50) # Every 50 points over is another success level
	
	# Special roll modifiers
	if roll <= CRIT_THRESHOLD: level += 1
	if roll >= CRIT_FAIL_THRESHOLD: level -= 1
	
	return level


## Ability Use
## Start using an ability
signal cast_started(ability: Ability, target_position: Vector2)
signal cast_completed(ability: Ability, results: Array)
signal cast_interrupted(ability: Ability, reason: String)
signal cast_failed(ability: Ability, reason: String)
signal targeting_started(ability: Ability)
signal targeting_cancelled(ability: Ability)

func use_ability(ability: Ability, target_data: Dictionary = {}) -> bool:
	# Casting gives a concealed caster away (reveal()), from the moment the
	# cast is committed (_on_ability_cast_committed): an instant cast resolves
	# inside the call below, and its crime is reported there, so the window
	# has to be open by then. One that grants Invisible itself (a
	# self-invisibility spell) mustn't be broken by its own reveal: only an
	# Invisible the caster already had breaks.
	var had_invisible: bool = condition_manager != null and condition_manager.has_condition("invisible")
	_cast_had_invisible = had_invisible
	_cast_reveals = true
	var ok: bool = ability_manager.use_ability(ability, target_data)
	_cast_reveals = false
	# Again once it has resolved: an instant cast that granted Invisible to a
	# caster who already had it breaks it too (casting while invisible does).
	if ok:
		reveal(REVEAL_SECONDS, "casting", had_invisible)
	return ok

## Set across our own use_ability's call into the AbilityManager: the cast
## the AbilityManager commits then is ours, and reveals us. An item's cast
## (ActionQueue, PartySidePanel: straight to the AbilityManager) does not.
var _cast_reveals: bool = false
var _cast_had_invisible: bool = false

## AbilityManager.cast_committed: past every gate, costs paid, before an
## instant cast resolves or a timed one winds up. use_ability's reveal.
func _on_ability_cast_committed(_ability: Ability) -> void:
	if not _cast_reveals:
		return
	_cast_reveals = false
	reveal(REVEAL_SECONDS, "casting", _cast_had_invisible)


## AbilityManager signal handlers
func _on_ability_cast_started(ability: Ability, target_position: Vector2) -> void:
	# Casting an ability is a sound source. Loudness picks up from the ability
	# definition if present; otherwise a moderate default that suggests focused
	# activity without being a shout.
	var cast_loudness: float = 0.6
	if ability and ability.has_method("get"):
		var override = ability.get("cast_loudness")
		if override != null:
			cast_loudness = float(override)
	HearingManager.emit(global_position, cast_loudness, self)
	# Aim the CASTING arm, not a hardcoded one. The arm is whichever hand holds
	# this ability's shape — the rig path was hardcoded "r", so an off-hand
	# cast swung the main-hand arm while the off hand spawned the storm
	# (playtest find; the attack path already picks its arm from the hand).
	var cast_arm := _casting_arm(ability)
	# The legacy animator mirrors per-frame off current_hand, and a QUEUED cast
	# executes long after the initiating click — pin the active hand to the
	# casting hand for the cast's duration so both body types swing correctly.
	current_hand = "Off" if cast_arm == "l" else "Main"
	# Rig characters have no baked cast clip: IK-aim for the cast's duration
	# (live-tracked in _sync_character_rig; released by cast
	# completed/interrupted/failed and by attack_finished).
	if character_rig != null and character_rig.has_method("set_arm_ik"):
		set_attack_aim(target_position)
		_rig_ik_set(cast_arm, "cast")
		# The new rig plays a cast clip of its own (or, for an item's free cast, shows
		# nothing): then it is not handed the arm aim. Flag off: _rig2 is null.
		if _rig2 != null:
			var pick: Dictionary = _rig2.call("cast_pick_for", self, ability, target_position)
			_rig2_cast_owned = not pick.is_empty() or (ability != null and bool(ability.get_meta("free_cast", false)))
	cast_started.emit(ability, target_position)

## Which physical arm performs a cast: the hand slot holding this ability's
## shape wins ("Off" hand = left arm, mirroring _get_hand_mirror); falls back
## to the initiating click's hand, then the right arm (AI casts have no click).
func _casting_arm(ability: Ability) -> String:
	var aid: String = ability.id if ability != null else ""
	if aid != "":
		if current_off_hand_item is AbilityShape and current_off_hand_item.ability_id == aid:
			return "l"
		if current_main_hand_item is AbilityShape and current_main_hand_item.ability_id == aid:
			return "r"
	return "l" if current_hand == "Off" else "r"

## Drop every queued AoE ghost EXCEPT the ones a still-pending path node owns.
## A cast finishing means "my own preview is spent", not "forget the rest of the
## plan" — the old blanket clear_all_queued_indicators() erased the second and
## third planned blasts the instant the first one landed, which also silently
## killed their PathDrawer tethers and order badges (those gate on the ghost
## still being alive). Ghosts from unplanned queued casts belong to no node and
## are still swept, exactly as before.
func _clear_orphan_queued_indicators() -> void:
	if targeting_system == null:
		return
	var owned: Array = []
	if tactical_path != null:
		for n in tactical_path.action_nodes:
			var ind = n.action_data.get("queued_indicator", null)
			if ind != null and is_instance_valid(ind):
				owned.append(ind)
	# Rebuild the array rather than calling remove_queued_indicator per ghost:
	# that helper erases from queued_indicators, so driving it from a loop over
	# the same array would mutate during iteration. Rebuilding also compacts out
	# entries freed elsewhere, which would otherwise linger forever now that the
	# blanket clear this replaces no longer purges the array wholesale.
	var keep: Array[Node2D] = []
	for ghost in targeting_system.queued_indicators:
		if not is_instance_valid(ghost):
			continue
		if ghost in owned:
			keep.append(ghost)
		else:
			ghost.queue_free()
	targeting_system.queued_indicators = keep

func _on_ability_cast_completed(ability: Ability, results: Array) -> void:
	# Clear the queued targeting indicators this cast is done with, KEEPING the
	# ones later path nodes still need to show.
	if targeting_system:
		_clear_orphan_queued_indicators()
		# Also clean up any live indicator that was left visible until the ability landed
		targeting_system.end_targeting()
	# Check if any conditions should gain stacks based on this ability's traits
	ability_manager._check_action_trait_stacking(ability)
	# Law: the crime report fires on completion, beside the trait-stacking
	# hook — an interrupted cast is not a crime.
	CrimeManager.report(self, "cast", CrimeManager.cast_payload(ability))
	# A Concentration spell holds its focus once it has landed (an item's cast
	# doesn't concentrate; an interrupted windup never gets here).
	if ability and ability.is_concentration() and not ability.get_meta("free_cast", false):
		begin_concentration(ability, results)
	else:
		# A finished cast's sound rings out: only a held spell's may still be
		# cut (end_concentration), never by some later, unrelated break.
		_cast_sfx_handle = 0
	_rig_ik_release("cast")
	cast_completed.emit(ability, results)

func _on_ability_cast_interrupted(ability: Ability, reason: String) -> void:
	# The windup sound goes with the cast. Death (empty reason) cuts it
	# silently; anything else fizzles where everyone nearby can hear it.
	_stop_cast_sound()
	if reason != "" and is_alive():
		_play_fizzle()
	if targeting_system:
		_clear_orphan_queued_indicators()
		targeting_system.end_targeting()
	_rig_ik_release("cast")
	# Drop the casting arm pose along with the cast.
	if attack_animator and attack_animator.is_casting:
		attack_animator.interrupt_attack()
	# A planned cast cut off by a stun is tried again when the paused plan
	# resumes (ActionQueue.resume_current). Unpaused, the queue just moves on.
	if action_queue != null and action_queue.current_action != null \
			and action_queue.current_action.type == ActionQueue.ActionType.USE_ABILITY:
		action_queue.current_action.data["cast_interrupted"] = true
	# Death cancels with an empty reason, silently.
	if reason != "" and is_alive() and _announces_to_party():
		var ability_name: String = ability.display_name if ability else "spell"
		notify("Interrupted!", Color(1.0, 0.6, 0.4), "%s's %s is interrupted: %s." % [Name, ability_name, reason])
	cast_interrupted.emit(ability, reason)

func _on_ability_cast_failed(ability: Ability, reason: String) -> void:
	# The AI never aims through targeting_system, so its own refused cast has
	# nothing to tear down there; doing it anyway would cancel an aim the
	# player has started and sweep the ghosts of casts queued directly.
	if targeting_system and not ai_cast_attempt:
		_clear_orphan_queued_indicators()
		targeting_system.end_targeting()
	_rig_ik_release("cast")
	_announce_cast_failure(ability, reason)
	cast_failed.emit(ability, reason)

## True only inside ai.gd's own use_ability call (ai._cast). An AI-driven party
## member (any unselected one) retries a refused cast every 1.2 s, so those
## refusals stay quiet: the notices below are for casts the player ordered.
var ai_cast_attempt: bool = false

## Tell the player why a party member's ability didn't go off. The reasons
## come from AbilityManager._check_ability_usable / use_ability ("Not enough
## <resource>", "Already casting", "Cannot act", "Cannot pay costs", ...).
func _announce_cast_failure(ability: Ability, reason: String) -> void:
	if not is_party_member() or ai_cast_attempt:
		return
	# A planned cast re-queued on unpause while that same cast is still going
	# fails as "Already casting", but the cast itself is fine. Compared by id:
	# Ability objects are rebuilt for every use_ability call. Only that
	# re-queued path step ("from_path", TacticalPath) is silenced; clicking the
	# spell again mid-cast still says "Already casting".
	if reason == "Already casting" and ability:
		var casting = current_cast.get("ability")
		var step: ActionQueue.Action = action_queue.current_action if action_queue else null
		if casting is Ability and casting.id == ability.id and step != null and step.data.get("from_path", false):
			return
	var ability_name: String = ability.display_name if ability else "ability"
	var readable := reason.replace("_", " ")
	if reason == "Cannot harm charm source":
		# AbilityManager already logged "<name> can't use X against <charmer>!"
		notify("Charmed", Color(1.0, 0.55, 0.75))
		return
	if reason.begins_with("Illegal here"):
		# AbilityManager already logged the statute and the cast-again-to-confirm
		# line; the float only flags which character was stopped.
		notify("Illegal here", Color(1.0, 0.75, 0.3))
		return
	# A refusal never started a windup, so there is no cast sound of its own
	# to stop (the one playing, if any, is a cast still going or just done).
	# "Already casting" keeps that cast going: no fizzle over it.
	if reason != "Already casting":
		_play_fizzle()
	notify(readable, Color(1.0, 0.6, 0.4), "%s can't use %s: %s." % [Name, ability_name, readable])

func _on_ability_step_started(_ability: Ability, _step_index: int, _step_data: Dictionary) -> void:
	pass

func _on_ability_step_completed(_ability: Ability, _step_index: int, _results: Array) -> void:
	pass

## Spawn a projectile that travels to the target
func _spawn_projectile(ability: Ability, target_position: Vector2) -> void:
	print("spawning projectile with target_position ", target_position)
	var projectile_path = ability.visuals.get("projectile", "")
	var scene = _load_effect_scene(projectile_path)
	if not scene:
		print("Did not find projectile scene at path: ", projectile_path)
		_resolve_ability_at(ability, target_position)
		return

	var spawn_offset: Vector2 = ability.visuals.get("projectile_spawn_offset", Vector2(0, -20))
	var spawn_pos: Vector2 = global_position + spawn_offset
	var direction: Vector2 = (target_position - spawn_pos).normalized()
	var distance: float = spawn_pos.distance_to(target_position)
	var speed: float = ability.visuals.get("projectile_speed", 400.0)
	var max_lifetime: float = ability.visuals.get("projectile_max_lifetime", 5.0)

	var proj := Projectile.new()
	proj.name = "AbilityProjectile"
	proj.z_index = 3
	proj.speed = speed
	# Range = aim distance, so unblocked shots expire at the original target
	# point (matches the previous tween-to-target behavior for clear paths).
	proj.max_range = distance
	proj.max_lifetime = max_lifetime

	# Loaded scene is a Node2D-based visual; add it as a visual child. Its local
	# rotation stays 0 so its world rotation matches the Projectile body's
	# direction-aligned rotation.
	var visual = scene.instantiate()
	proj.add_child(visual)

	proj.hit.connect(_on_ability_projectile_hit.bind(ability))
	proj.expired.connect(_on_ability_projectile_expired.bind(ability))

	get_tree().current_scene.add_child(proj)
	proj.launch(spawn_pos, direction, self)


func _on_ability_projectile_hit(collision: KinematicCollision2D, ability: Ability) -> void:
	_resolve_ability_at(ability, collision.get_position())


func _on_ability_projectile_expired(final_position: Vector2, ability: Ability) -> void:
	_resolve_ability_at(ability, final_position)


func _resolve_ability_at(ability: Ability, pos: Vector2) -> void:
	var results = ability_manager._resolve_effects(ability, ability.effects, pos)
	_spawn_ability_visuals(ability, pos)
	ability_manager.cast_completed.emit(ability, results)
func _get_modified_visual_duration(ability: Ability) -> float:
	var base_duration = ability.visual_duration
	var traits = ability.traits  # assuming this is an Array of strings like ["spell", "fire", "aoe"]
	
	var final_multiplier = 1.0
	for TRAIT in traits:
		if MODIFY_DURATION_BY_TRAIT.has(TRAIT):
			final_multiplier *= MODIFY_DURATION_BY_TRAIT[TRAIT]
	
	return base_duration * final_multiplier
## Whether a targeting block describes a region with actual extent, as opposed to
## a bare point. Shapes carry their extent in different fields, and an authored
## radius/size of 0 is the data's way of saying "no ring at all" (Force March).
static func _targeting_has_area(shape: String, radius: float, size: Vector2) -> bool:
	match shape:
		"circle", "cone":
			return radius > 0.0
		"rectangle", "line":
			return size.x > 0.0 or size.y > 0.0
	return false


## Find targets in the ability's area of effect
func _find_targets_in_area(ability: Ability, center: Vector2) -> Array:
	var targets: Array = []
	var shape = ability.targeting.get("shape", "none")
	var radius = ability.targeting.get("radius", 0.0)
	var size = ability.targeting.get("size", Vector2.ZERO)
	# "self" carries TWO meanings across Abilities.json, told apart by whether the
	# targeting describes an actual area:
	#   no area (Rage, Bide, Force March — shape none/single, or radius 0)
	#       = "this lands on me". Return [self] so apply_condition still fires
	#       when there is no ring to sweep at all.
	#   real area (Repulsion Wave — a 100px circle)
	#       = "this bursts OUT of me". Fall through to the ordinary sweep, which
	#       is already centred on the caster because use_ability rewrites a self
	#       ability's target_position to the live body position. Returning [self]
	#       for these made the wave shove and damage nobody but its own caster.
	# Whether the caster themself belongs in that burst is an EFFECT question,
	# not a geometric one, so it is settled by AbilityManager (a self-centred
	# aura buff includes them; a self-centred blast does not).
	if ability.targeting.get("type", "") == "self" and not _targeting_has_area(shape, radius, size):
		return [self]
	# (No tracing here: the knockback landing preview calls this every time the
	# cursor moves during targeting, so a print would flood the console.)
	# Get all potential targets
	var potential_targets: Array = []
	if game:
		if "characters_in_scene" in game:
			potential_targets.append_array(game.characters_in_scene)
		if "items_in_scene" in game:
			potential_targets.append_array(game.items_in_scene)
		if "structures_in_scene" in game:
			potential_targets.append_array(game.structures_in_scene)
	
	# Filter by area
	for target in potential_targets:
		if not is_instance_valid(target):
			continue
		
		var in_area = false
		
		match shape:
			"circle":
				var distance = center.distance_to(target.global_position)
				in_area = distance <= radius
			"rectangle":
				# Axis-aligned rectangle check
				var half_size = size / 2
				var diff = target.global_position - center
				in_area = abs(diff.x) <= half_size.x and abs(diff.y) <= half_size.y
			"cone":
				# Cone check (direction from caster to target_position).
				# The caster is the cone's apex, so they are never a target —
				# without this, to_target is zero-length, angle_to() returns 0,
				# and the caster always counts as inside their own cone.
				if target == self:
					continue
				var cone_direction = (center - global_position).normalized()
				var to_target = (target.global_position - global_position)
				var distance = to_target.length()
				if distance > 0.01 and distance <= radius:
					var angle_to_target = cone_direction.angle_to(to_target.normalized())
					var half_angle = deg_to_rad(ability.targeting.get("angle", 45.0)) / 2
					in_area = abs(angle_to_target) <= half_angle
			"line":
				# Line from caster to target_position — hit anything within half-width
				if target == self:
					continue  # Don't hit the caster
				var half_width = size.y / 2.0 if size.y > 0 else 15.0
				var line_start = global_position
				var line_end = center
				var seg = line_end - line_start
				var seg_len_sq = seg.length_squared()
				if seg_len_sq < 1.0:
					continue
				var to_pt = target.global_position - line_start
				var t = clamp(to_pt.dot(seg) / seg_len_sq, 0.0, 1.0)
				var closest = line_start + seg * t
				var dist_to_line = target.global_position.distance_to(closest)
				in_area = dist_to_line <= half_width
			"none", "single":
				# No AoE - would need different targeting logic
				in_area = target.global_position.distance_to(center) < 50.0
		
		if in_area:
			targets.append(target)
	
	return targets


## Spawn visual effects for ability. The impact sound plays with or without an
## impact effect (a summon squeak has nothing to draw).
func _spawn_ability_visuals(ability: Ability, target_position: Vector2) -> void:
	var impact_path = ability.visuals.get("impact_effect", "")
	if impact_path != "":
		_spawn_ability_impact_effect(ability, impact_path, target_position)

	# Play ability SFX. A condition this ability just applied may already have
	# stung with the very same sound this frame (Beguile's charm_chime, Acid
	# Splash's acid_splash): one is enough. A cast that lands no condition
	# still gets its impact.
	var sfx_path: String = String(ability.visuals.get("sound_impact", ""))
	if sfx_path != "" and not SfxManager.is_throttled("cond_" + sfx_path.get_file().get_basename()):
		_play_sfx_at(sfx_path, target_position)


## An ability's sounds and impact effect without casting it: sound_cast at the
## caster, impact effect and sound_impact at `target_position`. For item procs
## and consumables, which resolve the ability's effects directly.
func play_ability_feedback(ability: Ability, target_position: Vector2) -> void:
	if ability == null:
		return
	var cast_sfx: String = String(ability.visuals.get("sound_cast", ""))
	if cast_sfx != "":
		_play_sfx_at(cast_sfx, global_position)
	_spawn_ability_visuals(ability, target_position)


func _spawn_ability_impact_effect(ability: Ability, impact_path: String, target_position: Vector2) -> void:
	var shape = ability.targeting.get("shape", "none")
	if shape == "line":
		_spawn_line_effect(ability, target_position)
	elif shape == "cone":
		# Cone VFX spawns at caster, facing toward target
		var size_scale = 1.0
		var radius = ability.get_aoe_radius()
		if radius > 0:
			size_scale = radius / 25.0
		var duration = _get_modified_visual_duration(ability)
		var instance = _spawn_effect(impact_path, global_position, size_scale, duration, radius)
		if instance:
			var dir = (target_position - global_position).angle()
			instance.rotation = dir
			# Pass cone angle to the effect so its geometry matches the preview cone
			var cone_half_angle = deg_to_rad(ability.targeting.get("angle", 60.0)) / 2.0
			if instance.has_method("set_cone_angle"):
				instance.set_cone_angle(cone_half_angle)
			else:
				var wave_layer = instance.get_node_or_null("WaveLayer")
				if wave_layer and wave_layer.material is ShaderMaterial:
					wave_layer.material.set_shader_parameter("cone_half_angle", cone_half_angle)
	else:
		var size_scale = 1.0
		var radius = ability.get_aoe_radius()
		if radius > 0:
			size_scale = radius / 25.0
		var duration = _get_modified_visual_duration(ability)
		_spawn_effect(impact_path, target_position, size_scale, duration, radius)


## Spawn a line effect (e.g., lightning bolt) from caster to target
func _spawn_line_effect(ability: Ability, target_position: Vector2) -> void:
	var impact_path = ability.visuals.get("impact_effect", "")
	var scene = _load_effect_scene(impact_path)
	if not scene:
		return

	var instance = scene.instantiate()
	instance.z_index = 3

	if "start_position" in instance:
		# LightningVFX-style: has start/end position properties
		instance.start_position = Vector2.ZERO
		instance.end_position = target_position - global_position
		instance.global_position = global_position
	else:
		# Generic particle VFX: position at midpoint, rotate toward target, stretch
		var midpoint = (global_position + target_position) / 2.0
		instance.global_position = midpoint
		var direction = target_position - global_position
		instance.rotation = direction.angle()
		# Stretch along the line direction
		var line_length = direction.length()
		var base_size = 100.0  # Default VFX diameter
		instance.scale.x = line_length / base_size

	var scene_root = get_tree().current_scene
	scene_root.add_child(instance)

	var duration = _get_modified_visual_duration(ability)
	_schedule_effect_cleanup(instance, duration)

# --- Add these variables near your other vars in character.gd ---




# ============================================================
# ABILITY SFX
# ============================================================

## Play a one-shot sound effect at a world position. Goes through SfxManager
## like every other world sound, so Silence zones damp spells too. `path` may
## be a res:// path (ability data) or a bare SfxManager key. Returns the
## SfxManager handle (0 when nothing played).
func _play_sfx_at(path: String, position: Vector2, volume_db: float = 0.0, pitch_scale: float = 1.0) -> int:
	return SfxManager.play(path, position, Vector2(pitch_scale, pitch_scale), volume_db)


## Play a one-shot sound where this character stands.
func _play_sfx_on_self(path: String, volume_db: float = 0.0, pitch_scale: float = 1.0) -> int:
	return _play_sfx_at(path, global_position, volume_db, pitch_scale)


## A cast's windup sound. Kept by handle so _stop_cast_sound() can cut it when
## the cast is interrupted; a new cast replaces the last one's.
func _play_cast_sound(path: String) -> void:
	_stop_cast_sound()
	_cast_sfx_handle = _play_sfx_on_self(path)


func _stop_cast_sound() -> void:
	if _cast_sfx_handle != 0:
		SfxManager.stop(_cast_sfx_handle)
		_cast_sfx_handle = 0


## A cast that came to nothing: interrupted, refused, or a held spell broken.
## An interrupt by an incapacitating condition also breaks concentration in
## the same moment, so one fizzle covers both.
func _play_fizzle() -> void:
	SfxManager.play_throttled("fizzle_%d" % get_instance_id(), 0.3, "fizzle", global_position, Vector2(0.95, 1.05), -6.0)


# ============================================================
# CONDITION VFX — attached to character, persistent while active
# ============================================================

func _spawn_condition_vfx(instance: ConditionInstance) -> void:
	var vfx_path = instance.condition.custom_vfx
	if vfx_path == "" or vfx_path == "no vfx scene":
		return
	
	# Don't double-spawn
	if instance.condition.id in _active_condition_vfx:
		return
	
	var scene = _load_effect_scene(vfx_path)
	if not scene:
		return
	
	var vfx = scene.instantiate()
	vfx.z_index = 2
	
	# Attach as child of character so it follows movement
	add_child(vfx)
	
	# Offset to the target limb if applicable
	if instance.target_limb != null:
		vfx.position = _get_limb_vfx_offset(instance.target_limb)
	else:
		vfx.position = Vector2.ZERO
	
	# Start playing if the effect supports it
	if vfx.has_method("play"):
		vfx.play(1.0)
	elif vfx.has_method("start"):
		vfx.start(1.0)
	elif vfx is GPUParticles2D or vfx is CPUParticles2D:
		vfx.emitting = true
	
	_active_condition_vfx[instance.condition.id] = vfx


func _remove_condition_vfx(instance: ConditionInstance) -> void:
	var cond_id = instance.condition.id
	if cond_id not in _active_condition_vfx:
		return
	
	var vfx = _active_condition_vfx[cond_id]
	_active_condition_vfx.erase(cond_id)
	
	if not is_instance_valid(vfx):
		return
	
	# Graceful shutdown: stop emitting, then clean up after particles finish
	if vfx.has_method("stop"):
		vfx.stop()
	
	if vfx is GPUParticles2D or vfx is CPUParticles2D:
		vfx.emitting = false
		var lifetime = vfx.lifetime if "lifetime" in vfx else 1.0
		get_tree().create_timer(lifetime).timeout.connect(func():
			if is_instance_valid(vfx):
				vfx.queue_free()
		, CONNECT_ONE_SHOT)
	else:
		vfx.queue_free()


## Approximate visual offset for a limb — 
## Position VFX relative to the procedural body layout
func _get_limb_vfx_offset(limb_type) -> Vector2:
	match limb_type:
		LimbType.HEAD:
			# Head center is at origin, face points -Y
			return Vector2(0, -head_length * 0.1)
		LimbType.TORSO:
			# Body line runs at shoulder_y_offset
			return Vector2(0, shoulder_y_offset)
		LimbType.LEFT_ARM:
			# Left shoulder is at (-body_width/2, shoulder_y_offset)
			# Mid-arm is a bit further left
			return Vector2(-body_width / 2 - 5, shoulder_y_offset)
		LimbType.RIGHT_ARM:
			return Vector2(body_width / 2 + 5, shoulder_y_offset)
		LimbType.LEFT_LEG:
			# Legs start at shoulder_y_offset+2, extend by leg_length
			# Place VFX at mid-leg
			return Vector2(-leg_spacing, shoulder_y_offset + 2 + leg_length * 0.5)
		LimbType.RIGHT_LEG:
			return Vector2(leg_spacing, shoulder_y_offset + 2 + leg_length * 0.5)
		_:
			return Vector2.ZERO


# ============================================================
# CONDITION SFX — an apply sting, or a quiet loop while the condition lasts
# ============================================================

## Condition sounds that loop for as long as the condition is on (any key
## ending in "_loop" also does). Every other custom_sfx is a one-shot sting on
## apply: the sfx imports don't loop, so a "loop" played the old way sounded
## once anyway. (Not heavy_breathing: Exhausted lasts 24 in-game hours, which
## is 24 real hours on a local map.)
const CONDITION_SFX_LOOPS := ["shield_hum"]
const CONDITION_STING_DB := -4.0
const CONDITION_LOOP_DB := -8.0
const CONDITION_LOOP_MAX_DISTANCE := 1500.0
## One sting per sound per this long: a failed fear save across a crowd, or
## an AoE condition, lands on every target in the same frame.
const CONDITION_STING_COOLDOWN := 0.12

func _start_condition_sfx(instance: ConditionInstance) -> void:
	var sfx_path: String = instance.condition.custom_sfx
	if sfx_path == "" or sfx_path == "no sfx scene":
		return
	# A corpse's conditions stay but make no sound (see _enter_corpse_state).
	if not is_alive():
		return
	# One sound per condition while it is on: no retrigger.
	if instance.condition.id in _active_condition_sfx:
		return

	var key: String = sfx_path.get_file().get_basename()
	var is_loop: bool = key.ends_with("_loop") or key in CONDITION_SFX_LOOPS
	# The save / map-restore re-apply skips the sting, but a loop still has to
	# start: that re-apply is the only thing that restarts it after a warp.
	if suppress_condition_sfx and not is_loop:
		return
	var handle: int
	if is_loop:
		# Follows the bearer and stops on its own if the bearer is freed.
		handle = SfxManager.start_loop(sfx_path, global_position, CONDITION_LOOP_DB, "SFX", self, null, CONDITION_LOOP_MAX_DISTANCE)
	else:
		handle = SfxManager.play_throttled("cond_" + key, CONDITION_STING_COOLDOWN, sfx_path, global_position, Vector2(0.95, 1.05), CONDITION_STING_DB)
	# Kept even when nothing played (0), so a later re-apply stays quiet too.
	_active_condition_sfx[instance.condition.id] = handle


## Ends a condition's loop. A sting is left to ring out: the condition did land.
func _stop_condition_sfx(instance: ConditionInstance) -> void:
	var cond_id = instance.condition.id
	if cond_id not in _active_condition_sfx:
		return
	var handle: int = int(_active_condition_sfx[cond_id])
	_active_condition_sfx.erase(cond_id)
	SfxManager.stop_loop(handle)


# ============================================================
# UPDATED CONDITION SIGNAL HANDLERS
# ============================================================



func _on_condition_suppressed(instance: ConditionInstance) -> void:
	# Hide VFX/mute SFX while suppressed but don't destroy them
	var vfx = _active_condition_vfx.get(instance.condition.id)
	if vfx and is_instance_valid(vfx):
		vfx.visible = false
		if vfx is GPUParticles2D or vfx is CPUParticles2D:
			vfx.emitting = false

	# Only loops have anything to pause (a sting's handle is no loop's: no-op).
	if instance.condition.id in _active_condition_sfx:
		SfxManager.set_loop_paused(int(_active_condition_sfx[instance.condition.id]), true)
	# A suppressed Invisible (an attack broke the cloak's for a few seconds)
	# shows the character solid again, and its icon dims.
	if instance.condition.id == "invisible":
		modulate.a = 1.0
		_tell_game_invisibility("suppressed")
	_refresh_condition_display()

func _on_condition_unsuppressed(instance: ConditionInstance) -> void:
	var vfx = _active_condition_vfx.get(instance.condition.id)
	if vfx and is_instance_valid(vfx):
		vfx.visible = true
		if vfx is GPUParticles2D or vfx is CPUParticles2D:
			vfx.emitting = true

	if instance.condition.id in _active_condition_sfx:
		SfxManager.set_loop_paused(int(_active_condition_sfx[instance.condition.id]), false)
	if instance.condition.id == "invisible" and is_alive():
		modulate.a = INVISIBLE_ALPHA
		_tell_game_invisibility("returns")
	_refresh_condition_display()
	_react_to_incapacitation(instance)
## Spawn a visual effect
func _spawn_effect(scene_path: String, position: Vector2, size_scale: float = 1.0, duration: float = 1.0, aoe_radius: float = 0.0) -> Node:
	var scene = _load_effect_scene(scene_path)
	if not scene:
		print("did not find ability vfx scene at scene path: ", scene_path)
		return null
	print("DID FIND ABILITY VFX SCENE at scene path: ", scene_path)

	var instance = scene.instantiate()

	# A VFX scene may declare the world-space radius (or, for cones/beams, the
	# range) its artwork is authored at. When it does, derive the scale from the
	# ability's actual AoE so the effect matches the targeting preview instead of
	# the legacy radius/25 guess.
	if aoe_radius > 0.0 and "vfx_base_radius" in instance:
		var base_radius: float = instance.vfx_base_radius
		if base_radius > 0.0:
			size_scale = aoe_radius / base_radius
	# Only positionable nodes get global_position/z_index — CanvasLayer-rooted
	# scenes (e.g. full-screen weather shaders) live in screen space and don't
	# expose those properties; setting them would crash.
	if instance is Node2D:
		instance.global_position = position
		instance.z_index = 3
	else:
		push_warning("VFX scene '%s' has non-Node2D root (%s); spawning at screen-space position only." % [scene_path, instance.get_class()])

	var scene_root = get_tree().current_scene
	scene_root.add_child(instance)

	if instance.has_method("explode"):
		instance.explode(size_scale)
	elif instance.has_method("play"):
		instance.play(size_scale)
	elif instance.has_method("start"):
		instance.start(size_scale)
	elif "scale" in instance:
		instance.scale = Vector2(size_scale, size_scale)

	# Schedule cleanup after modified duration
	_schedule_effect_cleanup(instance, duration)

	return instance


func _schedule_effect_cleanup(effect: Node, duration: float) -> void:
	get_tree().create_timer(duration).timeout.connect(func():
		if is_instance_valid(effect):
			# Fade out if possible, otherwise just remove
			if effect.has_method("stop"):
				effect.stop()
			if effect is GPUParticles2D or effect is CPUParticles2D:
				effect.emitting = false
				# Give particles time to finish their current emission
				get_tree().create_timer(effect.lifetime if "lifetime" in effect else 1.0).timeout.connect(func():
					if is_instance_valid(effect):
						effect.queue_free()
				, CONNECT_ONE_SHOT)
			else:
				effect.queue_free()
	, CONNECT_ONE_SHOT)


## Load and cache effect scene
func _load_effect_scene(path: String) -> PackedScene:
	if path in _effect_cache:
		return _effect_cache[path]
	
	if not ResourceLoader.exists(path):
		push_warning("Effect scene not found: %s" % path)
		return null
	
	var scene = load(path) as PackedScene
	_effect_cache[path] = scene
	return scene


## The one entry point for interrupting a windup (see
## AbilityManager.interrupt_cast for the rule); the "Interrupted!" notice comes
## from _on_ability_cast_interrupted. `force` also ends uninterruptible casts.
func interrupt_cast(cause: String = "Interrupted", force: bool = false) -> bool:
	return ability_manager.interrupt_cast(cause, force) if ability_manager else false

## Get character resource value. For school resources, returns the current pool;
## for focus, returns the spendable amount (excluding concentration-locked).
func _get_character_resource(resource_name: String) -> float:
	if resource_name == "focus":
		return float(spendable_focus)
	var stat_name = resource_name
	if stat_name in self:
		return self.get(stat_name)
	if resource_name in self:
		return self.get(resource_name)
	print("Did not find resource ", resource_name, "in get_character_resource")
	return 0.0


## Spend character resource. School resources clamp to [0, max].
func _spend_character_resource(resource_name: String, amount: float) -> bool:
	if RESOURCE_SCHOOL_MAP.has(resource_name):
		var current: int = int(self.get(resource_name))
		var new_val: int = max(0, current - int(amount))
		self.set(resource_name, new_val)
		emit_signal("resource_changed", resource_name, new_val, int(_get_resource_max(resource_name)))
		return true
	var stat_name = resource_name
	if stat_name in self:
		self.set(stat_name, self.get(stat_name) - amount)
		return true
	if resource_name in self:
		self.set(resource_name, self.get(resource_name) - amount)
		return true
	print("Did not find resource ", resource_name, "in spend_character_resource")
	return false


## Grant a character resource, clamped to its max. Returns the new value.
## For souls: overflow above max is routed into the inventory as Soul items
## (callers passing rich soul records should use `_grant_soul` instead).
func _grant_character_resource(resource_name: String, amount: int) -> int:
	if RESOURCE_SCHOOL_MAP.has(resource_name):
		var max_val: int = int(_get_resource_max(resource_name))
		var current: int = int(self.get(resource_name))
		var new_val: int = clamp(current + amount, 0, max_val)
		self.set(resource_name, new_val)
		emit_signal("resource_changed", resource_name, new_val, max_val)
		return new_val
	if resource_name in self:
		self.set(resource_name, self.get(resource_name) + amount)
		return int(self.get(resource_name))
	return 0


func _get_resource_max(resource_name: String) -> int:
	match resource_name:
		"adrenaline": return max_adrenaline
		"focus": return max_focus
		"harmony": return max_harmony
		"devotion": return max_devotion
		"souls": return max_souls
	return 0


# Per-frame tick for the five school resources.
# Recovery scales with the matching attribute; combat events (taking damage,
# witnessing allies suffer) additionally grant adrenaline as burst gains.
func _tick_school_resources(delta: float) -> void:
	# Focus regen scales with Intelligence. Cap at spendable max (locked focus
	# can never be regenerated past, it stays locked).
	if max_focus > 0 and focus < max_focus:
		_focus_regen_accum += delta * (effective_intelligence() / 50.0)
		while _focus_regen_accum >= 1.0:
			_focus_regen_accum -= 1.0
			if focus < max_focus:
				focus += 1
				emit_signal("resource_changed", "focus", focus, max_focus)

	# Harmony regen scales with Will.
	if max_harmony > 0 and harmony < max_harmony:
		_harmony_regen_accum += delta * (effective_will() / 50.0)
		while _harmony_regen_accum >= 1.0:
			_harmony_regen_accum -= 1.0
			if harmony < max_harmony:
				harmony += 1
				emit_signal("resource_changed", "harmony", harmony, max_harmony)

	# Devotion regen scales with Will.
	if max_devotion > 0 and devotion < max_devotion:
		_devotion_regen_accum += delta * (effective_will() / 50.0)
		while _devotion_regen_accum >= 1.0:
			_devotion_regen_accum -= 1.0
			if devotion < max_devotion:
				devotion += 1
				emit_signal("resource_changed", "devotion", devotion, max_devotion)

	# Adrenaline regen scales with Constitution.
	if max_adrenaline > 0 and adrenaline < max_adrenaline:
		_adrenaline_regen_accum += delta * (effective_constitution() / 50.0)
		while _adrenaline_regen_accum >= 1.0:
			_adrenaline_regen_accum -= 1.0
			if adrenaline < max_adrenaline:
				adrenaline += 1
				emit_signal("resource_changed", "adrenaline", adrenaline, max_adrenaline)


# === Stress / affliction system ===
# Stress accrues like adrenaline (combat damage + witnessing allies suffer)
# and does not decay passively; it is shed by conditions and downtime. Near
# max, Will saves gate a breakdown; at max a breakdown is automatic. A
# breakdown rolls one of ConditionDatabase's stress responses, then resets.
const STRESS_DANGER_RATIO := 0.75

func gain_stress(amount: int) -> void:
	if amount == 0:
		return
	var cap: int = max_stress
	if cap <= 0:
		return
	var gained: int = amount
	if amount > 0:
		var mult: float = 1.0 + condition_manager.calculate_effective_stat(0.0, "stress_gain_multiplier")
		gained = max(1, int(round(amount * mult)))
	stress = clamp(stress + gained, 0, cap)
	emit_signal("resource_changed", "stress", stress, cap)
	if gained <= 0:
		return
	if stress >= cap:
		_resolve_stress_breakdown(true)
	elif float(stress) / float(cap) >= STRESS_DANGER_RATIO:
		_resolve_stress_breakdown(false)


func reduce_stress(amount: int) -> void:
	gain_stress(-abs(amount))


# auto=true: at/over max -> guaranteed affliction. auto=false: danger zone ->
# Will save; failure -> affliction, strong success -> virtue, else endure.
func _resolve_stress_breakdown(auto: bool) -> void:
	var give_virtue: bool = false
	# Why it happened, for the log: the hidden Will roll, or a full stress bar.
	var cause: String = "stress at its limit"
	if not auto:
		var roll: int = randi() % 100 + 1
		var w: float = effective_will()
		if roll <= w:
			if w - roll >= 50:
				give_virtue = true
			else:
				# Endured. Not announced: this rolls on every stress gain in
				# the danger zone.
				return
		cause = "Will save: rolled %d vs %d" % [roll, int(w)]
	if not give_virtue and condition_manager.has_condition("courageous"):
		condition_manager.remove_condition("courageous")
		stress = 0
		emit_signal("resource_changed", "stress", stress, max_stress)
		_play_character_sting("holy_cast", -8.0)
		if is_party_member():
			notify("Courage holds", Color.GOLD,
				"%s's courage holds (%s): Courageous is spent and their stress is shaken off." % [Name, cause])
		return
	var pool: Array = ConditionDatabase.get_stress_virtue_ids() if give_virtue else ConditionDatabase.get_stress_affliction_ids()
	if not pool.is_empty():
		var cid: String = String(pool[randi() % pool.size()])
		call_deferred("_apply_stress_response", cid, give_virtue, cause)
	stress = 0
	emit_signal("resource_changed", "stress", stress, max_stress)

## Apply the affliction / virtue a stress breakdown rolled (deferred, as
## before) and, if it took, tell the player what it was and why.
func _apply_stress_response(cid: String, virtue: bool, cause: String) -> void:
	# Died between the roll and this deferred call: no affliction on a corpse.
	if not is_instance_valid(condition_manager) or not is_alive():
		return
	var inst = condition_manager.apply_condition(cid, self, 1, -2.0, null)
	if inst == null:
		return
	# One resolve or dread sting covers every virtue and affliction.
	_play_character_sting("stress_virtue" if virtue else "stress_affliction", -4.0)
	if not is_party_member():
		return
	var cond_name: String = inst.condition.display_name if inst.condition and inst.condition.display_name != "" else cid.replace("_", " ").capitalize()
	if virtue:
		notify(cond_name, Color.GOLD, "%s rises to the occasion (%s): %s." % [Name, cause, cond_name])
	else:
		notify(cond_name, Color(0.63, 0.44, 1.0),
			"[color=#a070ff]%s breaks under the strain (%s): %s.[/color]" % [Name, cause, cond_name])

## A sting about this character: on the UI bus for a party member (their
## moment, wherever the camera is), else positional, where they stand.
func _play_character_sting(key: String, volume_db: float) -> void:
	if is_party_member():
		SfxManager.play_ui(key, Vector2(0.97, 1.03), volume_db)
	elif is_inside_tree():
		SfxManager.play(key, global_position, Vector2(0.97, 1.03), volume_db)


# Damage-side hooks: increment adrenaline, decrement focus, break concentration
# if pressure pushes focus below the locked threshold. A damage-over-time tick
# (from_tick) only feeds adrenaline: the hit that applied it was the wound, so
# Concentration holds through Burning or Acid Rain. A lethal hit (HP is already
# applied; Deny Ending keeps 1) skips all of it: death ends Concentration
# silently, and a corpse rolls no stress breakdown.
func _on_self_damaged(amount: int, from_tick: bool = false) -> void:
	if amount <= 0 or not is_alive():
		return
	_grant_character_resource("adrenaline", 1)
	if from_tick:
		return
	gain_stress(1)
	# Focus loss never drops the locked portion; instead it breaks concentration.
	if max_focus > 0:
		if focus - 1 < concentration_locked_focus:
			_break_concentration_under_pressure()
		else:
			focus = max(0, focus - 1)
			emit_signal("resource_changed", "focus", focus, max_focus)


# A Concentration spell pays its focus cost when it is cast (AbilityManager.
# _pay_ability_costs), and once it lands it also holds up to that much again
# of the focus left, for as long as what it installed lasts: the conditions it
# applied (by instance) and the fields and clouds it created. The hold is best
# effort (less focus left, less held). Nothing trackable installed (weather,
# surfaces, a missed condition roll, summons) means nothing to hold. One spell
# at a time.
func begin_concentration(ability: Ability, results: Array) -> void:
	if ability == null or not is_alive():
		return
	if ability_manager and ability_manager._get_incapacitating_condition() != null:
		return
	var entry := {
		"name": ability.display_name if ability.display_name != "" else ability.id,
		"focus": 0,
		"conditions": [],
		"objects": [],
	}
	_collect_concentration_installs(results, entry)
	if entry["conditions"].is_empty() and entry["objects"].is_empty():
		return
	# Normally let go when this spell was committed (AbilityManager.use_ability);
	# this catches one that landed in the meantime (a projectile in flight).
	if not active_concentrations.is_empty():
		end_concentration("replaced", entry["name"])
	var spent: int = 0
	var held: int = 0
	if not npc_unlimited_resources:
		var cost: int = int(AbilityManager.school_costs_for(ability).get("focus", 0))
		# What the cast already paid: innate abilities pay nothing.
		if not (ability_manager and ability_manager._is_innate_ability(ability)):
			spent = cost
		held = mini(cost, focus)
	entry["focus"] = held
	active_concentrations[ability.id] = entry
	concentration_locked_focus = held
	emit_signal("resource_changed", "focus", focus, max_focus)
	if is_party_member():
		GameLog.add_entry("%s concentrates on %s (%d focus spent, %d held)." % [Name, entry["name"], spent, held])


# Gathers the conditions and objects a cast installed. Multi-step casts report
# an array per step.
func _collect_concentration_installs(results: Array, entry: Dictionary) -> void:
	for r in results:
		if r is Array:
			_collect_concentration_installs(r, entry)
		elif r is Dictionary:
			for applied in r.get("conditions_applied", []):
				if not (applied is Dictionary) or not is_instance_valid(applied.get("target")):
					continue
				var inst = applied.get("instance")
				# Only this caster's own application: a non-stackable condition
				# someone else already put there comes back as their instance.
				# Keyed by the instance's own id (Chilled may have become Frozen).
				if inst is ConditionInstance and inst.condition and inst.source == self:
					entry["conditions"].append({"target": applied["target"], "condition_id": String(inst.condition.id), "instance": inst})
			for obj in r.get("created_objects", []):
				# Only fields and clouds: summoned characters, items and
				# structures aren't dispelled, and fluid tiles aren't nodes.
				if is_instance_valid(obj) and (obj is ForceField or obj is FogOverlay):
					entry["objects"].append(obj)


# Whether a tracked condition is still the one this spell applied.
func _concentration_condition_holds(c: Dictionary) -> bool:
	var tgt = c.get("target")
	if not is_instance_valid(tgt) or (tgt.has_method("is_alive") and not tgt.is_alive()):
		return false
	var cm = AbilityEffect._get_condition_manager(tgt)
	return cm != null and cm.conditions.get(c.get("condition_id", "")) == c.get("instance")


func _concentration_installs_remain(entry: Dictionary) -> bool:
	for obj in entry.get("objects", []):
		if is_instance_valid(obj) and not obj.is_queued_for_deletion():
			return true
	for c in entry.get("conditions", []):
		if _concentration_condition_holds(c):
			return true
	return false


# Natural end: a spell whose installs have all run out frees its focus.
func _release_concentration(ability_id: String, announce: bool = false) -> void:
	if not active_concentrations.has(ability_id):
		return
	var entry: Dictionary = active_concentrations[ability_id]
	var held: int = int(entry.get("focus", 0))
	active_concentrations.erase(ability_id)
	concentration_locked_focus = max(0, concentration_locked_focus - held)
	emit_signal("resource_changed", "focus", focus, max_focus)
	if announce and is_party_member():
		if held > 0:
			GameLog.add_entry("%s's %s ends; %d focus is free again." % [Name, entry.get("name", ability_id), held])
		else:
			GameLog.add_entry("%s's %s ends." % [Name, entry.get("name", ability_id)])


## Ends every held Concentration spell: removes the conditions it applied
## (only while that same application is still on the target) and its fields
## and clouds, and frees the held focus. Damage already dealt stays. reason:
## "broken" (a hit, or focus fell below what is held), "incapacitated" (cause
## is the condition's name), "replaced" (cause is the new spell's name), or ""
## for silent (death).
func end_concentration(reason: String = "", cause: String = "") -> void:
	if active_concentrations.is_empty():
		return
	var spell_names: String = ", ".join(get_concentration_names())
	for ability_id in active_concentrations:
		_dispel_concentration_installs(active_concentrations[ability_id])
	active_concentrations.clear()
	concentration_locked_focus = 0
	emit_signal("resource_changed", "focus", focus, max_focus)
	# A broken spell fizzles for anyone in earshot, party or not. A windup in
	# progress is a different spell and keeps its sound; otherwise any cast
	# sound still ringing is this spell's, and it ends with it.
	if reason == "broken" or reason == "incapacitated":
		if ability_manager == null or not ability_manager.is_casting():
			_stop_cast_sound()
		_play_fizzle()
	if reason == "" or not _announces_to_party():
		return
	match reason:
		"broken":
			notify("Concentration broken", CONCENTRATION_COLOR, "%s loses concentration: %s ends." % [Name, spell_names])
		"incapacitated":
			notify("Concentration broken", CONCENTRATION_COLOR, "%s is %s and loses concentration: %s ends." % [Name, cause, spell_names])
		"replaced":
			GameLog.add_entry("%s lets %s go to concentrate on %s." % [Name, spell_names, cause])


func _dispel_concentration_installs(entry: Dictionary) -> void:
	for c in entry.get("conditions", []):
		if _concentration_condition_holds(c):
			AbilityEffect._get_condition_manager(c["target"]).remove_condition(String(c["condition_id"]))
	for obj in entry.get("objects", []):
		if not is_instance_valid(obj) or obj.is_queued_for_deletion():
			continue
		# A cloud goes through its FogManager, which would otherwise keep
		# ticking a stale entry.
		var holder = obj.get_parent()
		if obj is FogOverlay and holder and holder.has_method("remove_fog"):
			holder.remove_fog(obj)
		else:
			obj.queue_free()


# Per frame while concentrating: focus pushed below what is held (max_focus
# shrank, say) breaks the spell; a spell whose installs have all run out ends
# naturally.
func _tick_concentration() -> void:
	if focus < concentration_locked_focus:
		end_concentration("broken")
		return
	for ability_id in active_concentrations.keys():
		if not _concentration_installs_remain(active_concentrations[ability_id]):
			_release_concentration(ability_id, true)


## Names of the Concentration spells being held, for the UI.
func get_concentration_names() -> PackedStringArray:
	var names: PackedStringArray = []
	for ability_id in active_concentrations:
		names.append(String(active_concentrations[ability_id].get("name", ability_id)))
	return names


func _release_concentration_all() -> void:
	end_concentration("")


# A hit that finds no free focus to take (it would dip into held focus) breaks
# the spell. That includes a spell holding nothing because the cast spent the
# last of the caster's focus: otherwise casting with exactly the cost would
# make it unbreakable. An NPC with npc_unlimited_resources concentrates for
# free, so a hit can't: only incapacitation, death or a new Concentration
# spell ends theirs.
func _break_concentration_under_pressure() -> void:
	if npc_unlimited_resources:
		return
	end_concentration("broken")


# Called by allies' signal handlers when they take damage / lose a limb / die
# within vision range. Each event grants one stress and one adrenaline, but only
# if this character actually sees it (range, facing, walls and both
# elevations: CrimeManager's witness test), so a fight behind a wall doesn't
# fill the bars.
func _on_visible_ally_event(other) -> void:
	if other == self or not is_instance_valid(other):
		return
	if global_position.distance_to(other.global_position) > ALLY_VISION_RADIUS:
		return
	var other_elev: float = float(other.get_elevation()) if other.has_method("get_elevation") else 0.0
	if not CrimeManager.has_visual_los(self, other.global_position, other_elev):
		return
	gain_stress(1)
	if max_adrenaline <= 0:
		return
	_grant_character_resource("adrenaline", 1)


# Connect to another character so ally-witness events grant this character
# adrenaline when the other suffers. Idempotent via _wired_witnesses dedup set.
var _wired_witnesses: Dictionary = {}  # other.get_instance_id() -> true

func connect_ally_witness(other) -> void:
	if other == null or other == self or not is_instance_valid(other):
		return
	if not FactionDatabase.are_allies(faction_id, other.faction_id):
		return
	var key: int = other.get_instance_id()
	if _wired_witnesses.has(key):
		return
	_wired_witnesses[key] = true
	# took_damage and limb_severed_event both pass `other` as first arg, so
	# their handlers are reusable across allies.
	if not other.took_damage.is_connected(_on_ally_took_damage):
		other.took_damage.connect(_on_ally_took_damage)
	if not other.limb_severed_event.is_connected(_on_ally_limb_severed):
		other.limb_severed_event.connect(_on_ally_limb_severed)
	# character_died is the legacy zero-arg signal; bind the source explicitly
	# so the handler knows whose death triggered it.
	other.character_died.connect(_on_ally_died.bind(other))


func _on_ally_took_damage(other, _amount: int) -> void:
	# A DoT tick isn't a fresh wound to witness: the hit that applied it was
	# (took_damage is synchronous, so the tick flag is still set).
	if is_instance_valid(other) and other._condition_tick_damage:
		return
	_on_visible_ally_event(other)


func _on_ally_limb_severed(other, _limb_type) -> void:
	_on_visible_ally_event(other)


func _on_ally_died(other) -> void:
	_on_visible_ally_event(other)


# Custom-effect entry point for the bind_soul ability. Invoked by
# AbilityEffect._resolve_custom() with the targets array (any character whose
# HEAD or TORSO is dead and whose soul has not yet been bound). For each
# eligible target, captures a rich soul record.
func bind_soul_effect(_effect: Dictionary, targets: Array, _ability, _target_position: Vector2) -> Dictionary:
	var captured: Array = []
	var lost: Array = []
	for t in targets:
		if not is_instance_valid(t):
			continue
		if t == self:
			continue
		# Only dead creatures surrender souls (items and structures in the
		# circle have no is_alive and used to count as corpses).
		if not (t is ProceduralCharacter) or t.is_alive():
			continue
		# Don't double-bind: tag the corpse so a second bind_soul over the same
		# AOE doesn't replicate the soul. Characters carry the tag as meta.
		if t.has_meta("soul_bound") or ("soul_bound" in t and t.get("soul_bound")):
			continue
		var soul := _build_soul_record(t)
		if not _grant_soul(soul):
			# Nowhere to keep it: the soul stays in the corpse for a later bind
			lost.append(soul)
			continue
		if "soul_bound" in t:
			t.set("soul_bound", true)
		else:
			# Attach as meta so corpses without a soul_bound field still mark.
			t.set_meta("soul_bound", true)
		captured.append(soul)
	if is_party_member():
		if not captured.is_empty():
			var names: PackedStringArray = []
			for soul in captured:
				names.append(String(soul.get("name", "Unknown")))
			GameLog.add_entry("%s binds the soul%s of %s." % [Name, "" if captured.size() == 1 else "s", ", ".join(names)])
		for soul in lost:
			# Inventory already announced the full pack; say what it cost.
			GameLog.add_entry("%s has no room for the soul of %s; it stays with the body." % [Name, String(soul.get("name", "Unknown"))])
		if captured.is_empty() and lost.is_empty():
			notify("No souls to bind", Color(0.75, 0.75, 0.75), "%s finds no unbound souls there." % Name)
	return {"souls_captured": captured.size()}


# Build the rich soul record for a victim. Patron exchange logic filters on
# these fields (Lilith → gender == "male", Lucifer → intelligence above a
# threshold, etc.).
func _build_soul_record(victim) -> Dictionary:
	var soul := {
		"id": "%s_%d" % [String(victim.get("template_id")), Time.get_ticks_msec()],
		"name": String(victim.get("Name")) if "Name" in victim else "Unknown",
		"race": String(victim.get("race_id")) if "race_id" in victim else "",
		"gender": String(victim.get("gender")) if "gender" in victim else "",
		"intelligence": int(victim.get("intelligence")) if "intelligence" in victim else 0,
		"strength": int(victim.get("strength")) if "strength" in victim else 0,
		"will": int(victim.get("will")) if "will" in victim else 0,
		"charisma": int(victim.get("charisma")) if "charisma" in victim else 0,
		"template_id": String(victim.get("template_id")) if "template_id" in victim else "",
		# victim may be a Node (Object.get takes only the property name) or a
		# Dictionary; use a guarded read so the call site works for both.
		"traits": (victim.get("traits") if "traits" in victim else {}).duplicate(),
		"captured_at": Time.get_ticks_msec(),
	}
	return soul


# Build a quest-proof trophy taken FROM this character (self is the victim, so
# this is called on the corpse, not the killer). Mirrors _grant_soul's shape: a
# plain inventory Dictionary using a REAL ItemDatabase id, plus per-instance
# overrides. Inventory items are unvalidated dicts that ride through
# Game._serialize_character verbatim, and PartySidePanel reads display_name /
# sprite_path off the instance, so the victim's name renders with no UI work.
#
# The id must exist in Items.json: Item._apply_item_data looks it up and errors
# on a miss, so a synthetic id would break the moment the trophy hits the world.
# Identity therefore lives in `origin`, not in the id.
func build_trophy_item(item_id: String) -> Dictionary:
	var base: Dictionary = {}
	if ItemDatabase and ItemDatabase.has_method("get_item_data"):
		var looked_up = ItemDatabase.get_item_data(item_id)
		if looked_up is Dictionary and not looked_up.is_empty():
			base = looked_up.duplicate(true)
	var kind: String = String(base.get("display_name", "Trophy"))
	base["id"] = item_id
	var victim_name: String = String(Name)
	if victim_name.is_empty():
		victim_name = String(display_name)
	if victim_name.is_empty():
		victim_name = "an unknown body"
	base["display_name"] = "%s of %s" % [kind, victim_name]
	base["origin"] = {
		"template_id": String(template_id),
		"name": victim_name,
		"race": String(race_id),
		"taken_on_day": int(TimeManager.today()) if TimeManager else 0,
	}
	return base


# Grant a captured soul. Souls beyond `max_souls` overflow into the inventory.
# False when the pack is full too: nothing is recorded, so the soul isn't
# silently lost (Inventory.add_failed announces the full pack).
func _grant_soul(soul_record: Dictionary) -> bool:
	if souls < max_souls:
		captured_souls.append(soul_record)
		souls += 1
		emit_signal("resource_changed", "souls", souls, max_souls)
		return true
	# Overflow → inventory item
	var inv = get_node_or_null("Inventory")
	if inv == null:
		captured_souls.append(soul_record)
		return true
	var victim_name: String = String(soul_record.get("name", "Unknown"))
	# A trade is open: its Cancel restores the pack from its snapshot and would
	# wipe a soul item added now. Keep the soul recorded (as with no pack, so
	# it can still be offered) and say why it isn't in the pack.
	if game != null and game.has_method("trade_open") and game.trade_open():
		captured_souls.append(soul_record)
		notify("Finish the trade first", Color(1.0, 0.6, 0.4),
			"%s can't stow the soul of %s while a trade is open; it stays bound to them without a pack slot." % [Name, victim_name])
		return true
	var item := {
		"id": "soul_" + String(soul_record.get("id", str(Time.get_ticks_msec()))),
		"display_name": "Soul of %s" % victim_name,
		"sprite_path": "res://UI/UI Icons/soul icon.png",
		"is_stackable": false,
		"max_stack_size": null,
		"num_stacks": null,
		"weight": 0.0,
		# No menu can offer it (that's a downtime activity), so don't list
		# "Offer to Patron"; the description says where it's done.
		"interact_options": ["Drop"],
		"description": "A bound soul. Offer it to your patron with the 'Offer Souls to Patron' downtime activity.",
		"soul_record": soul_record,
	}
	if not inv.add_item(item):
		return false
	captured_souls.append(soul_record)
	return true

func _on_targeting_confirmed(_hand, _ability, _pos):
	# Signal listener if you need audio/UI feedback outside the input flow
	pass

func _get_item_for_ability(id: String) -> Node2D:
	print("Attempting to get item for ability")
	# Helper to find the AbilityShape node in hands that matches the ID
	if current_main_hand_item is AbilityShape and current_main_hand_item.ability_id == id:
		return current_main_hand_item
	if current_off_hand_item is AbilityShape and current_off_hand_item.ability_id == id:
		return current_off_hand_item
	return null
## Get condition manager
func _get_condition_manager():
	if self.has_node("ConditionManager"):
		return self.get_node("ConditionManager")
	return null
