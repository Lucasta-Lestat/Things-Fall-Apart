# res://tests/rig2_ab_cull_test.gd
#
# Gameplay identity AND picture state for the rig2 switch with VIEW CULLING ON, on real
# ProceduralCharacters under a real Camera2D (docs/rig2_in_game_testing.md 0.3, 0.4).
#
# Rig2Bridge.view_cull is false under the headless display, so rig2_ab_fight_test, the
# melee guards with `-- --rig2` and rig2_capture never run the out-of-view path, and the
# fight has no camera. This test gives the root viewport the project's size, adds a
# Camera2D, forces Rig2Bridge.view_cull = true and runs one scripted scenario
#
#     flag OFF, flag ON, flag OFF        the global RNG re-seeded every frame
#     flag ON with view_cull = false     the picture reference ("ref")
#     flag OFF, flag ON, flag OFF        the RNG seeded once, the frames paced by the wall clock
#
# GAMEPLAY LOG, two channels. At the END of every frame, after the weapon holders are
# placed, one line per character in each.
#   CHARACTER channel: position, facing, health, alive, visible, in / out of the camera
#     rectangle, moving, attack state and progress, weapon id; every attack signal,
#     melee resolution and hit, every shot's frame, every step of the script. MUST be
#     identical off / on / off and in the never-culling run (character melee is
#     MeleeReach; rig2 draws nothing from the global RNG).
#   WEAPON channel: weapon tip, hit area (monitoring, position, rotation); every REAL
#     WeaponShape -> process_object_hit call against STRUCTURES / ITEMS pegs; every
#     shot's origin and direction. Identical off / off2. With the flag on the holders
#     ride the new rig's hands (Option A, docs/rigging_rewrite.md 3.6), so off / on
#     differ by design (REPORTED). Culled against never culled (both flag on): every
#     object hit and shot must be the same (the camera must not change what a blade
#     strikes: an attacking or aiming character is posed in or out of view), and the
#     weapon rows of a character that is attacking are compared and reported.
#
# THE SCENARIO (camera rectangle = the viewport's world rectangle grown by 256 px)
#   S1  K is killed OUT OF VIEW by L's spear while K is attacking back
#   S2  G fires at W, both out of view. W's longsword is swapped for a spear out of
#       view; W WALKS into view and ATTACKS on its first in-view frame. G fires again.
#   S3  H is hidden, attacks while hidden, is shown in mid-attack
#   S4  H hidden, weapon swapped, shown at the END of a frame (after the frame's
#       draw_weapons); then hidden, swapped and shown in the same end-of-frame moment
#   S5  H hidden, turned, shown; and hidden, then turned and shown at the end of a frame
#   S6  T turns on the spot, there and back
#   S8  R (unarmed) has its visuals rebuilt out of view and is then handed a sword out
#       of view; H is rebuilt while hidden and shown; rebuilt and shown at a frame's end;
#       T is rebuilt in view
#   S9  G is hidden out of view. The camera pans: K's corpse, L and R come into view
#       standing, G comes into view hidden and is shown; L attacks, goes out of view in
#       mid-attack and comes back in mid-attack
#   S7  zoom 0.4 (below FAR_ZOOM): everybody standing comes into view at the far rate;
#       Z1 walks in; Z2 walks in in mid-attack; the camera leaves and returns while L
#       attacks
#   S10 R (holding a sword) casts a timed spell (oil_well, 0.8 s) OUT OF VIEW with the
#       off hand (cast_left); the camera pans and R comes into view in mid-cast. A cast
#       is is_attacking, so it is posed every frame out of view like a swing, and its
#       first frame in view shows the same clip and clip time as the never-culled run
#
# PICTURE STATE (flag on, every frame, every character). The test works out for itself
# whether a character is in the camera rectangle and where the weapon's sprite must be
# (the new rig's posed hand x the pack's hold pose), and asserts
#   dead                 (Rig2Bridge.corpse_body, the default since 2026-12-07) the
#                        bridge draws the corpse and the tombstone is hidden; it
#                        processes and poses only while the death clip plays, then
#                        rests (resting(), no pose); (corpse_body false) the bridge is
#                        hidden, does not process, poses nothing; either way the
#                        weapon sprite is as its WeaponShape lays it
#   in view and visible  the bridge says in view; the hand shows a fist exactly when
#                        it holds something; the weapon sprite is on the rig2 hand
#                        within 0.05 px (and 0.05 px at a 100 px lever for its angle)
#   FIRST frame in view / visible (and the first after a rebuild)
#                        the rig was posed IN THIS FRAME and the animator's pose serial
#                        is the rig's; the action clip and its clip time are those of
#                        the "ref" run on the same frame (which never culls)
#   out of view          the bridge says so and poses nothing (the cull really runs)
#   in view, hidden      poses nothing
# Three things the checks allow, because that is how the bridge works:
#   - a blow lands after the victim's own poll of that frame: the bridge is hidden at
#     once (ProceduralCharacter._hide_living_visuals) and stops processing one frame later
#   - a character that only stands is looked at on the frames it is due to pose (every
#     third, every sixth zoomed out), so the bridge learns that the CAMERA left it up to
#     5 frames late; it poses nothing in between ("the bridge says so" is asked from the
#     6th frame out of view on)
#   - the frame a rebuild_visuals runs in poses once (Rig2Bridge.refit), seen or not
#
# THE PACED RUNS seed the RNG once and start frame n at n x 18 ms of wall time, so the
# game's wall-clock sound throttles (SFXManager.throttle_ok; a sound let through draws
# from the global RNG) fall the same way in every run, and one extra draw anywhere in
# rig2's out-of-view path shifts every later gameplay roll. A sleep of a fixed length
# per frame (rig2_ab_fight_test) was not enough here: with nine characters a bleed's
# one-second tick came 1.4 to 1.5 s apart in wall time, on the 1.5 s cooldown of its
# sound, and the flag-OFF control differed from run to run.
#
# Frame timing must be the same in every run: the test re-runs itself with
# `--fixed-fps 60` when started without it. `-- --no-paced` skips the paced runs.
#
# THE STORED BASELINE (docs/design/rig_retirement_plan.md K9, Stage 0). The A/B above
# compares a live flag-off run with a live flag-on run, so it can only say "on is like
# off" while an off exists. The flag-ON run's two channels are therefore also compared
# with stored logs, tests/fixtures/rig2_golden/cull_character.txt, cull_weapon.txt and
# cull_weapon_standing.txt (the run that is re-seeded every frame; the paced runs are
# not stored). `-- --record-golden` writes them instead of comparing.
#   The character channel is compared exactly. The weapon channel's decimal numbers
#   are compared within GOLDEN_WEAPON_TOL (0.25 px): a standing character's idle is posed
#   at a reduced rate whose phase differs from process to process, which moves its weapon
#   by hundredths of a pixel; everything else on a line (frame, who, which peg) is exact.
#   Here the rows of a character that only stands are kept in their own file with a
#   2 px tolerance (out of view and zoomed out the phase moves a spear's tip by 0.5 px).
#   RE-RECORD RULE. The WEAPON channel depends on the clips by design (hit areas, tips
#   and shot origins ride the new rig's hands): a commit that changes a clip, a hold or
#   hand_reach re-records it IN THE SAME COMMIT and states the delta (object hits, pegs,
#   shot origins: the INFO lines of this test before and after). The CHARACTER channel
#   must not change for such a commit; it is re-recorded only for a deliberate gameplay
#   change (MeleeReach, damage, an item's numbers, this test's script), named in the commit.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_ab_cull_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const Golden := preload("res://tests/support/golden_lines.gd")
const GOLDEN_DIR: String = "res://tests/fixtures/rig2_golden"
## The weapon channel is compared with this tolerance on its decimal numbers (px, px/s,
## radians): from one PROCESS to the next the idle clip is sampled at another phase of
## its reduced pose rate, which moves a standing character's weapon by a few hundredths
## of a pixel (measured 2026-12-11: up to 0.07 px over four runs). The character channel is exact.
const GOLDEN_WEAPON_TOL: float = 0.25
## ... and here, where characters stand out of view and zoomed out (posed every sixth
## frame), a standing spearman's tip was up to 0.5 px apart between two processes. The
## rows of a character that only stands (" rest ", hit area off: nothing gameplay reads)
## are stored apart and compared with this tolerance; it still catches a weapon in the
## wrong hand or a hold that moved.
const GOLDEN_STANDING_TOL: float = 2.0
const CHILD_ARG: String = "--abc-child"
const NO_PACED_ARG: String = "--no-paced"
const SEED: int = 20261207
## The paced runs: frame n of the scenario starts PACE_USEC x n after frame 0 (a
## schedule, not a sleep per frame: what a frame costs, with the flag on or off, does
## not move the later ones; after a long frame, a rebuild_visuals takes about 0.35 s,
## the next ones run without waiting until the schedule is caught up). 18 ms keeps the
## game's sound cooldowns (0.12, 0.15, 0.4, 0.9, 1.5, 3 s) off whole numbers of frames.
const PACE_USEC: int = 18000
const VIEW_SIZE: Vector2i = Vector2i(1900, 1080)
const CAM_HOME: Vector2 = Vector2.ZERO
const CAM_PAN: Vector2 = Vector2(1500, 300)
const CAM_AWAY: Vector2 = Vector2(-9000, 0)
const FAR: float = 0.4
const DAMAGE_SCALE: float = 0.3
const LETHAL_SCALE: float = 80.0          # L -> K: the hit that lands kills
const PIC_TOL: float = 0.05               # px: the weapon sprite on the rig2 hand
const CULL_TOL_PX: float = 0.05           # px: object-hit contact / shot origin, culled vs never culled
const LEVER: float = 100.0                # px: the sprite's angle is judged at this lever
## [name, overrides, weapon ("" = unarmed), position, facing]
const FIGHTERS: Array = [
	["K", {"race": "human", "gender": "male"}, "longsword", Vector2(1500, 0), 0.0],
	["L", {"race": "orc", "gender": "male"}, "spear", Vector2(1500, -78), PI],
	["W", {"race": "human", "gender": "male"}, "longsword", Vector2(1256, 300), -PI * 0.5],
	["H", {"race": "dwarf", "gender": "male"}, "dagger", Vector2(-300, 0), 0.0],
	["T", {"race": "human", "gender": "male"}, "longsword", Vector2(0, 250), 0.0],
	["G", {"race": "dwarf", "gender": "male"}, "pistol", Vector2(1500, 420), -PI * 0.5],
	["Z1", {"race": "human", "gender": "male"}, "longsword", Vector2(2681, -700), -PI * 0.5],
	["Z2", {"race": "orc", "gender": "male"}, "spear", Vector2(2681, -900), -PI * 0.5],
	["R", {"race": "human", "gender": "male"}, "", Vector2(1500, 640), 0.0],
]
const W_TO: Vector2 = Vector2(1100, 300)
const Z1_TO: Vector2 = Vector2(2530, -700)
const Z2_TO: Vector2 = Vector2(2530, -900)
const PEG_STEP: float = 12.0
const PEG_RADIUS: float = 3.0
const PEG_CLEAR: float = 20.0
const LANE_CLEAR: float = 34.0


## Runs last in the frame and queues the end-of-frame hook behind every character's
## deferred holder sync (the message queue is first in, first out).
class Tail extends Node:
	var cb: Callable
	func _process(_delta: float) -> void:
		cb.call_deferred()


var _failures: int = 0
var _checks: int = 0
var _fail_seen: Dictionary = {}      # label -> times (a per-frame check prints once)
var _log: PackedStringArray = PackedStringArray()
var _wlog: PackedStringArray = PackedStringArray()      # weapon channel
var _p_busy: Dictionary = {}         # name -> attacking or aiming at the last frame end
var _pegs: Array[StaticBody2D] = []
var _obj_buf: PackedStringArray = PackedStringArray()
var _chars: Array[ProceduralCharacter] = []
var _by: Dictionary = {}             # name -> character
var _names: Dictionary = {}          # instance id -> name
var _f0: int = 0
var _hit_this_swing: Dictionary = {}
var _running: bool = false
var _paced: bool = false
var _pace_t0: int = 0                # ticks (usec) at frame 0 of a paced run
var _late: int = 0                   # the most a paced frame started behind its schedule, usec
var _rig2: bool = false
var _culled: bool = true             # this run has Rig2Bridge.view_cull on
var _tag: String = ""                # this run, for failure labels
var _out_for: Dictionary = {}        # name -> frames in a row it has been out of view
var _cam: Camera2D = null
var _tail: Tail = null
var _eof_actions: Array[Callable] = []
var _watch: Array[Callable] = []     # called at the start of every frame; true = done
var _prev_pos: Dictionary = {}       # name -> position at the start of the last frame
var _step: Dictionary = {}           # name -> how far it moved in the last frame
var _orphans: Array[Node] = []       # weapons taken out of a hand
# picture bookkeeping (flag on)
var _p_updates: Dictionary = {}      # name -> animator.updates at the last frame end
var _p_dying: Dictionary = {}        # name -> animator.dying() at the last frame end
var _p_in: Dictionary = {}           # name -> in view at the last frame end
var _p_vis: Dictionary = {}
var _p_rot: Dictionary = {}
var _rebuilt: Dictionary = {}        # name -> the frame its visuals were rebuilt in
var _st: Dictionary = {}             # counters
var _first: Dictionary = {}          # "frame/name" -> [action, action time, sprite origin in the character]
var _moment: String = ""             # what the script is doing (for failure labels)
var _worst: float = 0.0              # the largest weapon-sprite error seen on a checked frame


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


## A check made every frame: counted once per label, printed the first time it fails.
func _frame_check(ok: bool, label: String, detail: String = "") -> void:
	var key: String = _tag + " | " + label
	if not _fail_seen.has(key):
		_fail_seen[key] = 0
		_checks += 1
	if ok:
		return
	if int(_fail_seen[key]) == 0:
		_failures += 1
		print("    FAIL [%s] %s%s (first at f=%d, %s)" % [_tag, label, (": " + detail) if detail != "" else "", _frame(), _moment])
	_fail_seen[key] = int(_fail_seen[key]) + 1


func _frame() -> int:
	return Engine.get_process_frames() - _f0


func _v(p: Vector2) -> String:
	return "(%.3f,%.3f)" % [p.x, p.y]


func _bump(key: String, n: int = 1) -> void:
	_st[key] = int(_st.get(key, 0)) + n


func _nm(c: Node) -> String:
	return str(_names.get(c.get_instance_id(), "?"))


## The rectangle Rig2Bridge tests against, worked out here: the viewport's world
## rectangle grown by the margin.
func _view_rect() -> Rect2:
	var vp: Viewport = get_viewport()
	return (vp.get_canvas_transform().affine_inverse() * vp.get_visible_rect()).grow(Rig2Bridge.VIEW_MARGIN)


# ------------------------------------------------------- combat manager stubs

func can_hit_target(a: Node2D, t: Node2D) -> bool:
	var seen: Dictionary = _hit_this_swing.get(a.get_instance_id(), {})
	return not seen.has(t.get_instance_id())


func register_hit(a: Node2D, t: Node2D) -> void:
	var seen: Dictionary = _hit_this_swing.get(a.get_instance_id(), {})
	seen[t.get_instance_id()] = true
	_hit_this_swing[a.get_instance_id()] = seen


func register_attack_start(a: Node2D) -> void:
	_hit_this_swing[a.get_instance_id()] = {}


func register_attack_end(a: Node2D) -> void:
	_hit_this_swing.erase(a.get_instance_id())


func process_object_hit(attacker: Node2D, target: Node2D, hit_position: Vector2, weapon: Node2D, velocity: float) -> void:
	_obj_buf.append("f=%d OBJ %s->%s at %s weapon=%s vel=%.2f" % [_frame(), _nm(attacker),
		String(target.name), _v(hit_position), str(weapon.get("id")), velocity])


## One frame's object hits go into the log sorted: the physics server reports the bodies
## a blade entered in the same step in no fixed order.
func _flush_obj() -> void:
	if _obj_buf.is_empty():
		return
	_obj_buf.sort()
	_wlog.append_array(_obj_buf)
	_obj_buf = PackedStringArray()


func spawn_projectile(shooter: ProceduralCharacter, direction: Vector2, weapon: WeaponShape) -> Node2D:
	_wlog.append("f=%d SHOT %s origin=%s dir=(%.4f,%.4f) weapon=%s" % [_frame(), _nm(shooter),
		_v(shooter.get_weapon_tip_world_position()), direction.x, direction.y, weapon.id])
	_log.append("f=%d SHOT %s weapon=%s" % [_frame(), _nm(shooter), weapon.id])
	return null


func process_weapon_hit(attacker: ProceduralCharacter, target: ProceduralCharacter,
		hit_position: Vector2, weapon: Node2D, _velocity: float) -> void:
	var local_hit: Vector2 = target.to_local(hit_position)
	var limb: int = int(target.get_limb_at_position(local_hit, target.body_width, target.body_height))
	var scale_by: float = LETHAL_SCALE if _nm(attacker) == "L" and _nm(target) == "K" else DAMAGE_SCALE
	var dmg: Dictionary = {}
	if weapon is WeaponShape:
		var w: WeaponShape = weapon
		dmg = w.damage.duplicate()
		for k: Variant in dmg:
			dmg[k] = float(dmg[k]) * scale_by
	else:
		dmg = {attacker.unarmed_strike_damage_type: float(attacker.unarmed_strike_damage)}
	var was_attacking: bool = target.attack_animator.is_attacking
	var dealt: int = int(target.take_damage(dmg, local_hit, attacker, limb))
	_log.append("f=%d HIT %s->%s at %s limb=%d dealt=%d hp=%.2f alive=%s target_attacking=%s target_view=%s" % [_frame(),
		_nm(attacker), _nm(target), _v(hit_position), limb, dealt, float(target.current_health), str(target.is_alive()),
		str(was_attacking), "in" if _view_rect().has_point(target.global_position) else "out"])


## Game.resolve_melee_swing's loop, over this test's characters.
func resolve_melee_swing(attacker: Node2D, hand: String) -> void:
	var a: ProceduralCharacter = attacker as ProceduralCharacter
	if a == null or not a.is_alive():
		return
	var weapon: Node2D = a.current_off_hand_item if hand == "Off" else a.current_main_hand_item
	var damage_type: String = String(a.unarmed_strike_damage_type)
	var velocity: float = 0.0
	if weapon is WeaponShape:
		var w: WeaponShape = weapon
		damage_type = String(w.primary_damage_type)
		velocity = absf(float(a.attack_animator.get_weapon_rotation())) * float(w.total_length)
	_log.append("f=%d RESOLVE %s hand=%s type=%s reach=%.2f vel=%.2f" % [_frame(), _nm(a), hand, damage_type,
		MeleeReach.reach_px(a, weapon), velocity])
	var space: PhysicsDirectSpaceState2D = a.get_world_2d().direct_space_state
	for t: ProceduralCharacter in _chars:
		if t == a or not is_instance_valid(t) or not t.is_alive():
			continue
		if not MeleeReach.in_swing(a, t, weapon, damage_type):
			continue
		if not MeleeReach.blade_line_clear(space, a, t):
			continue
		if not can_hit_target(a, t):
			continue
		register_hit(a, t)
		process_weapon_hit(a, t, MeleeReach.contact_point(a, t), weapon, velocity)


func _peg(at: Vector2, structure: bool) -> void:
	var peg: StaticBody2D = StaticBody2D.new()
	peg.name = "%s_%d_%d" % ["S" if structure else "I", int(at.x), int(at.y)]
	peg.collision_layer = CollisionLayers.STRUCTURES if structure else CollisionLayers.ITEMS
	peg.collision_mask = 0
	var cs: CollisionShape2D = CollisionShape2D.new()
	var circle: CircleShape2D = CircleShape2D.new()
	circle.radius = PEG_RADIUS
	cs.shape = circle
	peg.add_child(cs)
	peg.position = at
	add_child(peg)
	_pegs.append(peg)


## Pegs round the characters that swing where they stand (K and L out of view, H while
## hidden, T), and beside the lanes where W and Z2 swing as they come into view.
func _build_pegs() -> void:
	var stand: Array[Vector2] = []
	for row: Array in FIGHTERS:
		var p: Vector2 = row[3]
		stand.append(p)
	for block: Array in [[Vector2(1500, -39), 8, 10], [Vector2(-300, -36), 6, 6], [Vector2(0, 214), 6, 6]]:
		var centre: Vector2 = block[0]
		for gy: int in range(-int(block[2]), int(block[2]) + 1):
			for gx: int in range(-int(block[1]), int(block[1]) + 1):
				var at: Vector2 = centre + Vector2(gx, gy) * PEG_STEP
				var clear: bool = true
				for k: Vector2 in stand:
					clear = clear and at.distance_to(k) >= PEG_CLEAR
				if clear:
					_peg(at, posmod(gx + gy, 2) == 0)
	for lane: Array in [[300.0, 1100.0, 1236.0], [-900.0, 2540.0, 2660.0]]:
		var x: float = float(lane[1])
		var i: int = 0
		while x <= float(lane[2]):
			for k: int in 3:
				for side: float in [-1.0, 1.0]:
					_peg(Vector2(x, float(lane[0]) + side * (LANE_CLEAR + PEG_STEP * float(k))), posmod(i + k, 2) == 0)
			x += PEG_STEP
			i += 1


# ------------------------------------------------------------------ characters

func _spawn(row: Array) -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	c.position = row[3]
	add_child(c)
	var overrides: Dictionary = row[1]
	TopDownCharacterDatabase.build_character(c, "default_human", overrides.duplicate(true))
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	for i: int in 20:
		await get_tree().process_frame
	if str(row[2]) != "":
		var held: WeaponShape = c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(str(row[2])).duplicate(true), "Main")
		if held != null and held.ammo_type != "":
			for i: int in 6:
				c.inventory.add_item(ItemDatabase.get_item_data(held.ammo_type).duplicate(true))
	for i: int in 10:
		await get_tree().process_frame
	c.global_position = row[3]
	c.rotation = float(row[4])
	c.target_rotation = float(row[4])
	return c


func _on_signal(what: String, c: ProceduralCharacter) -> void:
	_log.append("f=%d %s %s state=%d" % [_frame(), what, _nm(c), int(c.attack_animator.current_state)])


func _ev(text: String) -> void:
	_moment = text
	_log.append("f=%d EV %s" % [_frame(), text])


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


func _wait_idle(who: Array, label: String) -> void:
	var guard: int = 0
	while guard < 500:
		var busy: bool = false
		for n: String in who:
			var c: ProceduralCharacter = _by[n]
			busy = busy or c.attack_animator.is_attacking
		if not busy:
			break
		await get_tree().process_frame
		guard += 1
	_check(guard < 500, "%s: the attack ends" % label)


## Until `c` is inside the camera rectangle at the start of a frame.
func _wait_view(c: ProceduralCharacter, label: String) -> void:
	var guard: int = 0
	while guard < 600 and not _view_rect().has_point(c.global_position):
		await get_tree().process_frame
		guard += 1
	_check(guard < 600, "%s: %s comes into view" % [label, _nm(c)])


func _wait_arrive(who: Array, label: String) -> void:
	var guard: int = 0
	while guard < 900:
		var busy: bool = false
		for n: String in who:
			var c: ProceduralCharacter = _by[n]
			busy = busy or c.is_moving
		if not busy:
			break
		await get_tree().process_frame
		guard += 1
	_check(guard < 900, "%s: the walk ends" % label)


func _camera(at: Vector2, zoom: float) -> void:
	_cam.position = at
	_cam.zoom = Vector2(zoom, zoom)
	_cam.force_update_scroll()
	var r: Rect2 = _view_rect()
	_ev("CAMERA at=%s zoom=%.2f rect=%s..%s" % [_v(at), zoom, _v(r.position), _v(r.end)])


func _swap(c: ProceduralCharacter, weapon_id: String) -> void:
	var old: Node2D = c.inventory.unequip_hand("Main")
	if old != null:
		_orphans.append(old)
	c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(weapon_id).duplicate(true), "Main")


func _walk(c: ProceduralCharacter, to: Vector2) -> void:
	c.target_position = to
	c.target_rotation = (to - c.global_position).angle() + PI / 2
	c.is_moving = true


func _ahead(c: ProceduralCharacter) -> Vector2:
	return c.global_position + Vector2.UP.rotated(c.rotation) * 80.0


func _rebuild(c: ProceduralCharacter) -> void:
	_rebuilt[_nm(c)] = _frame()
	c.rebuild_visuals()


# ---------------------------------------------------------------- every frame

func _process(_delta: float) -> void:
	if not _running:
		return
	if _paced:
		var due: int = _pace_t0 + _frame() * PACE_USEC
		var now: int = Time.get_ticks_usec()
		if due - now > 1500:
			OS.delay_usec(due - now - 1000)
		while Time.get_ticks_usec() < due:
			pass
		_late = maxi(_late, Time.get_ticks_usec() - due)
	else:
		seed(SEED + _frame())
	_flush_obj()
	for c: ProceduralCharacter in _chars:
		var n: String = _nm(c)
		var before: Vector2 = _prev_pos.get(n, c.global_position)
		_step[n] = c.global_position - before
		_prev_pos[n] = c.global_position
	var i: int = 0
	while i < _watch.size():
		if bool(_watch[i].call()):
			_watch.remove_at(i)
		else:
			i += 1


## The end of the frame: every _process has run and every character has placed its
## weapon holders (and, flag on, its bridge has drawn the weapon's picture).
func _eof() -> void:
	if not _running:
		return
	for act: Callable in _eof_actions:
		act.call()
	_eof_actions.clear()
	var rect: Rect2 = _view_rect()
	for c: ProceduralCharacter in _chars:
		var n: String = _nm(c)
		var w: WeaponShape = c.current_main_hand_item as WeaponShape
		var tip: Vector2 = c.get_weapon_tip_world_position()
		var aa: Node = c.attack_animator
		var hb: String = "-"
		if w != null and w.hitbox != null:
			hb = "%s %s r=%.4f" % ["armed" if w.hitbox.monitoring else "off", _v(w.hitbox.global_position), w.hitbox.global_rotation]
		var in_view: bool = rect.has_point(c.global_position)
		_log.append("f=%d C %s pos=%s rot=%.4f hp=%d alive=%s vis=%s view=%s moving=%s att=%d/%s prog=%.4f weapon=%s" % [
			_frame(), n, _v(c.global_position), c.rotation, int(c.current_health), str(c.is_alive()), str(c.is_visible_in_tree()),
			"in" if in_view else "out", str(c.is_moving), int(aa.current_state), str(aa.is_attacking), float(aa.attack_progress),
			w.id if w != null else "-"])
		_wlog.append("f=%d W %s %s tip=%s hit=%s" % [_frame(), n, "busy" if (aa.is_attacking or c._rig2_ik) else "rest", _v(tip), hb])
		if _rig2:
			_picture(c, n, in_view)
		_p_in[n] = in_view
		_p_vis[n] = c.is_visible_in_tree()
		_p_rot[n] = c.rotation


## Where the weapon's sprite must be for it to sit on the new rig's hand, worked out
## from the rig's posed hand and the pack's hold pose (not from the bridge's own grip
## numbers): [error px (origin, and the angle at LEVER px), a hold exists].
func _sprite_error(c: ProceduralCharacter, bridge: Rig2Bridge, w: WeaponShape) -> Array:
	var rig: RigCharacter = bridge.rig()
	var rid: String = Rig2Bridge.rig_item_id(w.id)
	if rid != "" and not RigFit.is_held(RigLibrary.item(rid)):
		rid = ""
	var hp: Dictionary = rig.hold_pose("r", rid)
	if hp.is_empty() or w.sprite == null:
		return [0.0, false]
	var hand: Transform2D = rig.posed_at(RigPose.POSED.find("hand_r"))
	var hp_pos: Vector2 = hp["position"]
	var hp_dir: Vector2 = hp["direction"]
	var anchor: Transform2D = bridge.global_transform * Transform2D(hand.basis_xform(hp_dir).angle(), hand * (hp_pos + hp_dir * float(hp["hold_offset_px"])))
	var holder: Node2D = c.main_hand_holder
	var drawn: Transform2D = Transform2D(anchor.get_rotation() + PI / 2.0, holder.global_scale, 0.0, anchor.origin)
	var rest: Transform2D = Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)
	var want: Transform2D = drawn * w.transform * rest
	var got: Transform2D = w.sprite.get_global_transform()
	var err: float = maxf(got.origin.distance_to(want.origin), absf(angle_difference(got.get_rotation(), want.get_rotation())) * LEVER)
	return [err, true]


func _sprite_at_rest(w: WeaponShape) -> bool:
	if w == null or w.sprite == null:
		return true
	var rest: Transform2D = Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)
	return w.sprite.transform.origin.distance_to(rest.origin) < 0.001 and w.sprite.transform.x.distance_to(rest.x) < 0.0001 \
		and w.sprite.transform.y.distance_to(rest.y) < 0.0001 and w.sprite.z_index == 0


## The picture state of one character at the end of a frame (flag on).
func _picture(c: ProceduralCharacter, n: String, in_view: bool) -> void:
	var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
	_frame_check(bridge != null, "%s has a bridge" % n)
	if bridge == null:
		return
	var anim: RigAnimator = bridge.animator()
	var posed: int = anim.updates - int(_p_updates.get(n, anim.updates))
	_p_updates[n] = anim.updates
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	var vis: bool = c.is_visible_in_tree()
	var just_rebuilt: bool = int(_rebuilt.get(n, -9)) == _frame()
	if not c.is_alive():
		_bump("dead_frames")
		if in_view:
			_bump("dead_in_view_frames")
		var was_dying: bool = bool(_p_dying.get(n, true))
		_p_dying[n] = anim.dying()
		if Rig2Bridge.corpse_body and c._rig2_on:
			# the corpse is the new rig's body (docs/design/rig2_animation.md 6.4): drawn,
			# the death clip plays (out of view: the time is kept and the last pose lands
			# once), then it rests: no processing and no pose once the last pose is on
			_frame_check(bridge.visible and anim.dead(), "dead: %s's bridge draws the corpse" % n)
			_frame_check(c._death_marker == null or not c._death_marker.visible, "dead: %s's tombstone is hidden under the rig2 corpse" % n)
			_frame_check(not bridge.is_processing() or anim.dying() or bool(_p_alive(n)), "dead: %s's bridge processes only while dying" % n)
			_frame_check(posed == 0 or was_dying or bool(_p_alive(n)), "dead: %s's finished corpse poses nothing" % n, "%d poses" % posed)
			if anim.corpse_done():
				_bump("corpse_rest_frames")
				_frame_check(posed == 0 or was_dying, "dead: %s's corpse at rest is not posed again" % n, "%d poses" % posed)
				_frame_check(anim.resting(), "dead: %s's animator rests" % n)
		else:
			_frame_check(not bridge.visible, "dead: %s's bridge is hidden" % n)
			# (the blow lands after the character's own poll of that frame: the bridge is
			# hidden at once by _hide_living_visuals and stops with the next poll)
			_frame_check(not bridge.is_processing() or bool(_p_alive(n)), "dead: %s's bridge does not process" % n)
			_frame_check(posed == 0 or bool(_p_alive(n)), "dead: %s's bridge poses nothing" % n, "%d poses" % posed)
		_frame_check(_sprite_at_rest(w), "dead: %s's weapon sprite is as its WeaponShape lays it" % n)
		_st["alive_" + n] = false
		return
	_st["alive_" + n] = true
	_frame_check(c._rig2_on, "%s is drawn by the new rig" % n, "unsupported=%s" % str(bridge.unsupported()))
	if not c._rig2_on:
		return
	# Option A: an attacking or aiming character's pose is gameplay (its hit area rides
	# the hand), so it is posed every frame, in view or not, shown or not. Judged on
	# frames that were busy at this frame's end and the last one's.
	var busy_now: bool = c.attack_animator.is_attacking or c._rig2_ik
	var was_busy: bool = bool(_p_busy.get(n, false))
	var busy: bool = busy_now and was_busy
	_p_busy[n] = busy_now
	if not in_view:
		_bump("out_frames")
		_out_for[n] = int(_out_for.get(n, 0)) + 1
		if _culled:
			if busy:
				_bump("out_busy_frames")
				_frame_check(posed >= 1, "out of view, attacking: posed every frame (%s)" % n, "%d poses" % posed)
				return
			# a character that stands is looked at on the frames it is due to pose
			# (every IDLE_LOD-th, half as often zoomed out), so the bridge may learn it
			# left the view that many frames late; it poses nothing meanwhile
			if int(_out_for[n]) >= Rig2Bridge.IDLE_LOD * 2 and not busy_now:
				_bump("out_known_frames")
				_frame_check(not bridge.in_view(), "out of view: the bridge says so (%s)" % n)
			if not just_rebuilt and not busy_now and not was_busy:
				_frame_check(posed == 0, "out of view: nothing is posed (%s)" % n, "%d poses" % posed)
		return
	_out_for[n] = 0
	if not vis:
		_bump("hidden_frames")
		if busy and _culled:
			_bump("hidden_busy_frames")
			_frame_check(posed >= 1, "hidden, attacking: posed every frame (%s)" % n, "%d poses" % posed)
		elif not just_rebuilt and _culled and not busy_now and not was_busy:
			_frame_check(posed == 0, "hidden: nothing is posed (%s)" % n, "%d poses" % posed)
		return
	# in view and visible: what is on screen
	_bump("seen_frames")
	_frame_check(bridge.in_view(), "in view: the bridge says so (%s)" % n)
	_frame_check(bridge.visible and bridge.is_processing(), "in view: the bridge is shown and processes (%s)" % n)
	var fist: bool = bridge.rig().hand_pose("r") == "grip"
	_frame_check(fist == (c.current_main_hand_item != null), "in view: the hand is a fist exactly when it holds something (%s)" % n,
		"fist=%s weapon=%s" % [str(fist), w.id if w != null else "-"])
	var err: float = 0.0
	if w != null:
		var se: Array = _sprite_error(c, bridge, w)
		if bool(se[1]):
			err = float(se[0])
			_worst = maxf(_worst, err)
			_bump("sprite_checked")
			_frame_check(err <= PIC_TOL, "in view: the weapon sprite is on the rig2 hand within %.2f px (%s)" % [PIC_TOL, n],
				"%.3f px, weapon=%s" % [err, w.id])
	var turned: bool = absf(angle_difference(float(_p_rot.get(n, c.rotation)), c.rotation)) > 0.0001
	if turned and not c.is_moving and not c.attack_animator.is_attacking:
		_bump("turn_frames")
		if posed == 0:
			_bump("turn_unposed_frames")
		if w != null:
			_frame_check(err <= PIC_TOL, "turning on the spot: the weapon sprite stays on the rig2 hand (%s)" % n, "%.3f px" % err)
	var first_view: bool = not bool(_p_in.get(n, true))
	var first_vis: bool = not bool(_p_vis.get(n, true))
	var first_built: bool = just_rebuilt
	if not (first_view or first_vis or first_built):
		return
	var far: bool = get_viewport().get_canvas_transform().get_scale().x < Rig2Bridge.FAR_ZOOM
	var kind: String = ("first frame in view" if first_view else ("first visible frame" if first_vis else "first frame after a rebuild")) \
		+ (", zoomed out" if far else "")
	_bump("first:" + kind)
	if c.attack_animator.is_attacking:
		_bump("first_attacking:" + kind)
	if c.is_moving:
		_bump("first_moving:" + kind)
	if _culled:
		_frame_check(posed >= 1, "%s: the rig was posed in this frame (%s)" % [kind, n], "%d poses" % posed)
	_frame_check(int(anim.get("_last_serial")) == bridge.rig().pose_serial, "%s: the animator's pose serial is the rig's (%s)" % [kind, n],
		"animator %d, rig %d" % [int(anim.get("_last_serial")), bridge.rig().pose_serial])
	if w != null:
		_frame_check(err <= PIC_TOL, "%s: the weapon sprite is on the rig2 hand within %.2f px (%s)" % [kind, PIC_TOL, n],
			"%.3f px, weapon=%s" % [err, w.id])
	var local: Vector2 = c.to_local(w.sprite.global_position) if w != null and w.sprite != null else Vector2.ZERO
	_first["%d/%s" % [_frame(), n]] = [anim.action(), anim.action_time(), local, kind]


func _p_alive(n: String) -> bool:
	# the frame a character dies its bridge may still have posed before the blow landed
	return bool(_st.get("alive_" + n, true))


## Right after the script showed a character (before anything else runs): the bridge
## posed it there and then and laid the weapon on the posed hand.
func _shown_now(c: ProceduralCharacter, label: String, updates_before: int) -> void:
	if not _rig2:
		return
	var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
	if bridge == null or not c._rig2_on:
		_check(false, "%s: the character is on the new rig" % label)
		return
	# (an ATTACKING character is posed while hidden, Option A: nothing is stale to re-pose)
	if _culled and not c.attack_animator.is_attacking:
		_check(bridge.animator().updates > updates_before, "[%s] %s: shown, the bridge posed at once (%d poses)" % [_tag, label, bridge.animator().updates - updates_before])
	_check(int(bridge.animator().get("_last_serial")) == bridge.rig().pose_serial, "[%s] %s: shown, the animator's pose serial is the rig's" % [_tag, label])
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	if w != null:
		var se: Array = _sprite_error(c, bridge, w)
		_check(bool(se[1]) and float(se[0]) <= PIC_TOL, "[%s] %s: shown, the weapon sprite is on the rig2 hand at once (%.3f px, weapon=%s)" % [_tag, label, float(se[0]), w.id])
		_worst = maxf(_worst, float(se[0]))
	_bump("shown_now")


func _updates(c: ProceduralCharacter) -> int:
	var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
	return bridge.animator().updates if bridge != null else 0


func _show(c: ProceduralCharacter, label: String) -> void:
	var before: int = _updates(c)
	c.visible = true
	_ev("SHOW %s (%s) attacking=%s" % [_nm(c), label, str(c.attack_animator.is_attacking)])
	_shown_now(c, label, before)


# ------------------------------------------------------------------ the scenario

## One whole run. Returns [gameplay log, counters, first-frame picture records, worst sprite error].
func _run(rig2: bool, paced: bool, cull: bool) -> Array:
	Rig2Bridge.force_enabled = rig2
	Rig2Bridge.view_cull = cull
	_rig2 = rig2
	_culled = cull
	_tag = "%s%s%s" % ["paced " if paced else "", "on" if rig2 else "off", "" if cull else ", not culled (ref)"]
	_out_for.clear()
	_paced = paced
	_log = PackedStringArray()
	_wlog = PackedStringArray()
	_p_busy.clear()
	_obj_buf = PackedStringArray()
	_chars.clear()
	_by.clear()
	_names.clear()
	_hit_this_swing.clear()
	_eof_actions.clear()
	_watch.clear()
	_prev_pos.clear()
	_step.clear()
	_p_updates.clear()
	_p_dying.clear()
	_p_in.clear()
	_p_vis.clear()
	_p_rot.clear()
	_rebuilt.clear()
	_st = {}
	_first = {}
	_worst = 0.0
	_moment = "start"
	_cam.position = CAM_HOME
	_cam.zoom = Vector2.ONE
	_cam.force_update_scroll()
	seed(SEED)
	for row: Array in FIGHTERS:
		var c: ProceduralCharacter = await _spawn(row)
		_chars.append(c)
		_by[str(row[0])] = c
		_names[c.get_instance_id()] = str(row[0])
		c.attack_animator.attack_started.connect(func(_t: String) -> void: _on_signal("STARTED", c))
		c.attack_animator.attack_hit_frame.connect(func(_h: String) -> void: _on_signal("HITFRAME", c))
		c.attack_animator.attack_finished.connect(func() -> void: _on_signal("FINISHED", c))
	var on_count: int = 0
	for c: ProceduralCharacter in _chars:
		if rig2:
			_check(c._rig2 != null and c._rig2_on, "%s: flag on, the new rig is the one shown" % _nm(c))
			on_count += 1 if c._rig2_on else 0
		else:
			_check(c._rig2 == null and not c._rig2_on and c.get_node_or_null("Rig2Bridge") == null, "%s: flag off builds no bridge" % _nm(c))
	_st["on_count"] = on_count
	move_child(_tail, get_child_count() - 1)
	seed(SEED + 1)
	await _wait(5)
	_f0 = Engine.get_process_frames()
	_pace_t0 = Time.get_ticks_usec()
	_late = 0
	_running = true
	var k: ProceduralCharacter = _by["K"]
	var l: ProceduralCharacter = _by["L"]
	var w: ProceduralCharacter = _by["W"]
	var h: ProceduralCharacter = _by["H"]
	var t: ProceduralCharacter = _by["T"]
	var g: ProceduralCharacter = _by["G"]
	var z1: ProceduralCharacter = _by["Z1"]
	var z2: ProceduralCharacter = _by["Z2"]
	var r: ProceduralCharacter = _by["R"]
	_camera(CAM_HOME, 1.0)
	await _wait(12)

	# S1: K is killed out of view while it is attacking back
	_ev("S1 L attacks K, out of view")
	l.attack("Main", k.global_position, k)
	await _wait(3)
	_ev("S1 K attacks back")
	k.attack("Main", l.global_position, l)
	await _wait_idle(["K", "L"], "S1")
	await _wait(10)

	# S2: shots out of view; a weapon swapped out of view; W walks in and attacks on
	# its first frame in view
	_ev("S2 G fires at W, both out of view")
	g.attack("Main", null, w)
	await _wait(4)
	_ev("S2 W swaps longsword for spear out of view")
	_swap(w, "spear")
	await _wait_idle(["G"], "S2 first shot")
	await _wait(4)
	_ev("S2 W walks toward the view")
	_walk(w, W_TO)
	_watch.append(func() -> bool:
		var rect: Rect2 = _view_rect()
		var step: Vector2 = _step.get("W", Vector2.ZERO)
		if rect.has_point(w.global_position):
			return true        # (missed: the check on the log fails)
		if step.length() > 0.0 and rect.has_point(w.global_position + step):
			_ev("S2 W attacks: it comes into view in this frame")
			w.attack("Main", _ahead(w), null)
			return true
		return false)
	await _wait_view(w, "S2")
	await _wait_idle(["W"], "S2 entering attack")
	_ev("S2 G fires at W again: G out of view, W in view")
	g.attack("Main", null, w)
	await _wait_idle(["G"], "S2 second shot")
	await _wait_arrive(["W"], "S2")
	await _wait(4)

	# S3: hidden, attacks while hidden, shown in mid-attack
	_ev("S3 H hidden")
	h.visible = false
	await _wait(4)
	_ev("S3 H attacks while hidden")
	h.attack("Main", _ahead(h), null)
	await _wait(9)
	_show(h, "S3 mid-attack, at the start of a frame")
	await _wait_idle(["H"], "S3")
	await _wait(6)

	# S4: hidden, weapon swapped, shown at the END of a frame
	_ev("S4 H hidden")
	h.visible = false
	await _wait(3)
	_ev("S4 H swaps dagger for longsword while hidden")
	_swap(h, "longsword")
	await _wait(4)
	_eof_actions.append(func() -> void: _show(h, "S4 at the end of a frame"))
	await _wait(6)
	_ev("S4b H hidden")
	h.visible = false
	await _wait(4)
	_eof_actions.append(func() -> void:
		_ev("S4b H swaps longsword for spear and is shown, both at the end of this frame")
		_swap(h, "spear")
		_show(h, "S4b swapped and shown at the end of a frame"))
	await _wait(6)

	# S5: hidden, turned, shown
	_ev("S5 H hidden")
	h.visible = false
	await _wait(3)
	_ev("S5 H turned while hidden")
	h.rotation = 2.1
	h.target_rotation = 2.1
	await _wait(3)
	_show(h, "S5 turned, at the start of a frame")
	await _wait(5)
	_ev("S5b H hidden")
	h.visible = false
	await _wait(3)
	_eof_actions.append(func() -> void:
		_ev("S5b H turned and shown at the end of this frame")
		h.rotation = -1.0
		h.target_rotation = -1.0
		_show(h, "S5b turned and shown at the end of a frame"))
	await _wait(6)
	h.target_rotation = 0.0

	# S6: turning on the spot
	_ev("S6 T turns on the spot")
	t.target_rotation = PI * 0.9
	await _wait(40)
	_ev("S6 T turns back")
	t.target_rotation = 0.0
	await _wait(40)

	# S8: rebuilds out of view and while hidden
	_ev("S8 R (unarmed) rebuilds its visuals out of view")
	_rebuild(r)
	await _wait(5)
	_ev("S8 R is handed a longsword out of view")
	r.inventory.equip_weapon_from_data(ItemDatabase.get_item_data("longsword").duplicate(true), "Main")
	await _wait(5)
	_ev("S8 H hidden")
	h.visible = false
	await _wait(3)
	_ev("S8 H rebuilds its visuals while hidden")
	_rebuild(h)
	await _wait(4)
	_show(h, "S8 rebuilt while hidden, at the start of a frame")
	await _wait(6)
	_ev("S8b H hidden")
	h.visible = false
	await _wait(3)
	_ev("S8b H rebuilds while hidden, to be shown at the end of this frame")
	_rebuild(h)
	_eof_actions.append(func() -> void: _show(h, "S8b rebuilt this frame, shown at its end"))
	await _wait(6)

	_ev("S8c T rebuilds its visuals in view, visible")
	_rebuild(t)
	await _wait(6)

	# S9: the camera pans over the ones that were out of view; G was hidden out of view,
	# comes into view still hidden and is shown there
	_ev("S9 G hidden, out of view")
	g.visible = false
	await _wait(3)
	_camera(CAM_PAN, 1.0)
	await _wait(4)
	_show(g, "S9 hidden out of view, shown in view")
	await _wait(6)
	_ev("S9 L attacks in view")
	l.attack("Main", _ahead(l), null)
	await _wait(5)
	_camera(CAM_HOME, 1.0)
	await _wait(5)
	_camera(CAM_PAN, 1.0)
	await _wait_idle(["L"], "S9")
	await _wait(6)
	_camera(CAM_HOME, 1.0)
	await _wait(8)

	# S7: zoomed out below FAR_ZOOM
	_camera(CAM_HOME, FAR)
	await _wait(14)
	_ev("S7 Z1 and Z2 walk toward the view")
	_walk(z1, Z1_TO)
	_walk(z2, Z2_TO)
	_watch.append(func() -> bool:
		var rect: Rect2 = _view_rect()
		var step: Vector2 = _step.get("Z2", Vector2.ZERO)
		if rect.has_point(z2.global_position):
			return true
		if step.length() > 0.0 and rect.has_point(z2.global_position + step * 7.0):
			_ev("S7 Z2 attacks: it comes into view in mid-attack")
			z2.attack("Main", _ahead(z2), null)
			return true
		return false)
	await _wait(20)
	_ev("S7 L attacks; the camera leaves")
	l.attack("Main", _ahead(l), null)
	await _wait(4)
	_camera(CAM_AWAY, FAR)
	await _wait(7)
	_camera(CAM_HOME, FAR)
	await _wait_idle(["L", "Z2"], "S7")
	await _wait_arrive(["Z1", "Z2"], "S7")
	_ev("S7 T attacks, zoomed out")
	t.attack("Main", _ahead(t), null)
	await _wait_idle(["T"], "S7 T")
	await _wait(6)
	_camera(CAM_HOME, 1.0)
	await _wait(8)

	# S10: a timed spell cast out of view, seen from the middle of it on
	var rr: ProceduralCharacter = _by["R"]
	rr.npc_unlimited_resources = true
	_ev("S10 R casts oil_well out of view")
	rr.use_ability(Ability.from_dict(AbilityDatabase.get_ability_data("oil_well")), {"position": rr.global_position + Vector2(0, -90)})
	await _wait(25)
	_camera(CAM_PAN, 1.0)
	await _wait_idle(["R"], "S10")
	await _wait(6)
	_camera(CAM_HOME, 1.0)
	await _wait(8)

	_flush_obj()
	_log.append("f=%d END" % _frame())
	for c: ProceduralCharacter in _chars:
		var conds: Array = c.condition_manager.conditions.keys() if c.condition_manager != null else []
		conds.sort()
		_log.append("FINAL %s pos=%s rot=%.4f hp=%.2f conditions=%s alive=%s" % [_nm(c), _v(c.global_position), c.rotation,
			float(c.current_health), str(conds), str(c.is_alive())])
	_running = false
	var out: Array = [_log.duplicate(), _st.duplicate(), _first.duplicate(), _worst, _late, _wlog.duplicate()]
	for c: ProceduralCharacter in _chars:
		c.queue_free()
	_chars.clear()
	for o: Node in _orphans:
		if is_instance_valid(o) and not o.is_inside_tree():
			o.free()
	_orphans.clear()
	await _wait(5)
	return out


# --------------------------------------------------------------------- report

func _diff(name_a: String, a: PackedStringArray, name_b: String, b: PackedStringArray, limit: int = 8) -> int:
	var n: int = 0
	for i: int in maxi(a.size(), b.size()):
		var la: String = a[i] if i < a.size() else "<nothing>"
		var lb: String = b[i] if i < b.size() else "<nothing>"
		if la != lb:
			n += 1
			if n <= limit:
				print("    line %d\n      %-4s %s\n      %-4s %s" % [i, name_a, la, name_b, lb])
	return n


func _has(log: PackedStringArray, part: String) -> int:
	var n: int = 0
	for l: String in log:
		if l.contains(part):
			n += 1
	return n


## The frame number of the first line holding `part`, -1 when there is none.
func _frame_of(log: PackedStringArray, part: String) -> int:
	for l: String in log:
		if l.contains(part):
			return int(l.substr(2, l.find(" ") - 2))
	return -1


## Character `n`'s line of frame `f`.
func _row(log: PackedStringArray, f: int, n: String) -> String:
	var head: String = "f=%d C %s " % [f, n]
	for l: String in log:
		if l.begins_with(head):
			return l
	return ""


## The scenario really did what its header says (read from the flag-off log, so it holds
## for every run that has the same log).
func _scenario_checks(g: PackedStringArray, w: PackedStringArray) -> void:
	# S1
	_check(_has(g, "HIT L->K") >= 1 and _has(g, "alive=false target_attacking=true target_view=out") == 1,
		"S1: K is killed out of view while its own attack is under way (%d killing hits)" % _has(g, "alive=false target_attacking=true target_view=out"))
	var f_dead: int = _frame_of(g, "alive=false target_attacking=true")
	_check(f_dead >= 0 and _row(g, f_dead, "K").contains("alive=false") and _row(g, f_dead, "K").contains("view=out"), "S1: K is dead and out of view at the end of that frame")
	_check(_has(w, "OBJ L->") >= 1 and _has(w, "OBJ K->") >= 1, "S1: both blades strike pegs out of view (L %d, K %d)" % [_has(w, "OBJ L->"), _has(w, "OBJ K->")])
	# S2
	_check(_has(g, "SHOT G ") == 2, "S2: the gunner's two shots are fired (%d)" % _has(g, "SHOT G "))
	var f_g1: int = _frame_of(g, "EV S2 G fires at W, both")
	var f_g2: int = _frame_of(g, "EV S2 G fires at W again")
	_check(f_g1 >= 0 and _row(g, f_g1, "G").contains("view=out") and _row(g, f_g1, "W").contains("view=out")
		and f_g2 >= 0 and _row(g, f_g2, "G").contains("view=out") and _row(g, f_g2, "W").contains("view=in"),
		"S2: G fires out of view, at W out of view and then at W in view")
	var f_in: int = _frame_of(g, "EV S2 W attacks")
	_check(f_in >= 0, "S2: W's entering attack was ordered")
	if f_in >= 0:
		var before: String = _row(g, f_in - 1, "W")
		var at: String = _row(g, f_in, "W")
		_check(before.contains("view=out") and before.contains("weapon=spear") and before.contains("/false") and before.contains("moving=true"),
			"S2: the frame before, W walks out of view with the spear, not attacking")
		_check(at.contains("view=in") and at.contains("/true") and at.contains("weapon=spear") and at.contains("moving=true"),
			"S2: W attacks with the spear on its first frame in view, walking (%s)" % at.substr(0, 60))
	_check(_has(g, "RESOLVE W ") == 1 and _has(g, "RESOLVE W hand=Main type=piercing") == 1, "S2: W's thrust reaches its hit frame")
	# S3 .. S5, S8
	var f_s3: int = _frame_of(g, "EV SHOW H (S3")
	_check(f_s3 >= 0 and _has(g, "EV SHOW H (S3 mid-attack, at the start of a frame) attacking=true") == 1, "S3: H is shown in mid-attack")
	var f_att: int = _frame_of(g, "EV S3 H attacks while hidden")
	_check(f_att >= 0 and _row(g, f_att, "H").contains("vis=false") and _row(g, f_att, "H").contains("/true"), "S3: H attacks while hidden")
	var f_s4: int = _frame_of(g, "EV SHOW H (S4 at the end")
	_check(f_s4 >= 0 and _row(g, f_s4, "H").contains("vis=true") and _row(g, f_s4, "H").contains("weapon=longsword")
		and _row(g, f_s4 - 1, "H").contains("vis=false"), "S4: H, hidden with a swapped weapon, is shown at the end of a frame")
	var f_s4b: int = _frame_of(g, "EV SHOW H (S4b")
	_check(f_s4b >= 0 and _row(g, f_s4b, "H").contains("weapon=spear") and _row(g, f_s4b - 1, "H").contains("weapon=longsword")
		and _row(g, f_s4b, "H").contains("vis=true"), "S4b: H's weapon is swapped and H shown in the same end-of-frame moment")
	var f_s5: int = _frame_of(g, "EV SHOW H (S5 turned")
	_check(f_s5 >= 0 and _row(g, f_s5, "H").contains("rot=2.1000"), "S5: H is shown turned")
	var f_s5b: int = _frame_of(g, "EV SHOW H (S5b")
	_check(f_s5b >= 0 and _row(g, f_s5b, "H").contains("rot=-1.0000") and _row(g, f_s5b - 1, "H").contains("rot=2.1000"), "S5b: H is turned and shown at the end of one frame")
	_check(_has(g, "EV SHOW H (S8 rebuilt") == 1 and _has(g, "EV SHOW H (S8b rebuilt") == 1, "S8: H is rebuilt while hidden, twice, and shown")
	var f_r: int = _frame_of(g, "EV S8 R (unarmed) rebuilds")
	_check(f_r >= 0 and _row(g, f_r, "R").contains("view=out") and _row(g, f_r, "R").contains("weapon=-"), "S8: R is rebuilt out of view, unarmed")
	var f_t: int = _frame_of(g, "EV S8c T rebuilds")
	_check(f_t >= 0 and _row(g, f_t, "T").contains("view=in") and _row(g, f_t, "T").contains("vis=true"), "S8c: T is rebuilt in view, visible")
	var f_g: int = _frame_of(g, "EV SHOW G (S9")
	var f_pan: int = _frame_of(g, "EV CAMERA at=(1500.000,300.000)")
	_check(f_g > f_pan and f_pan >= 0 and _row(g, f_pan - 1, "G").contains("vis=false view=out") and _row(g, f_pan, "G").contains("vis=false view=in")
		and _row(g, f_g, "G").contains("vis=true view=in"), "S9: G, hidden out of view, comes into view hidden and is shown there")
	_check(f_pan >= 0 and _row(g, f_pan, "R").contains("view=in") and _row(g, f_pan, "R").contains("weapon=longsword")
		and _row(g, f_pan - 1, "R").contains("view=out"), "S9: R comes into view holding the sword it was handed out of view")
	_check(f_pan >= 0 and _row(g, f_pan, "K").contains("view=in") and _row(g, f_pan, "K").contains("alive=false"), "S9: K's corpse comes into view")
	# S9: L leaves and re-enters the view in mid-attack
	var f_l: int = _frame_of(g, "EV S9 L attacks in view")
	_check(f_l >= 0 and _row(g, f_l + 5, "L").contains("view=out") and _row(g, f_l + 5, "L").contains("/true")
		and _row(g, f_l + 10, "L").contains("view=in") and _row(g, f_l + 10, "L").contains("/true"),
		"S9: L goes out of view in mid-attack and is back in view in mid-attack")
	# S7
	var f_far: int = _frame_of(g, "zoom=0.40")
	_check(f_far >= 0 and _row(g, f_far, "L").contains("view=in") and _row(g, f_far - 1, "L").contains("view=out")
		and _row(g, f_far, "Z1").contains("view=out"), "S7: zoomed out, the standing characters come into view; the walkers are still outside")
	var f_z2: int = _frame_of(g, "EV S7 Z2 attacks")
	_check(f_z2 >= 0, "S7: Z2's attack was ordered")
	var z2_in: int = -1
	var z1_in: int = -1
	if f_z2 >= 0:
		for f: int in range(f_z2, f_z2 + 60):
			if z2_in < 0 and _row(g, f, "Z2").contains("view=in"):
				z2_in = f
		for f: int in range(f_far, f_far + 200):
			if z1_in < 0 and _row(g, f, "Z1").contains("view=in"):
				z1_in = f
	_check(z2_in > f_z2 and _row(g, z2_in, "Z2").contains("/true") and _row(g, z2_in, "Z2").contains("moving=true") and _row(g, z2_in - 1, "Z2").contains("view=out"),
		"S7: Z2 walks into view in mid-attack, zoomed out (attack f=%d, in view f=%d)" % [f_z2, z2_in])
	_check(z1_in > f_far and _row(g, z1_in, "Z1").contains("moving=true") and _row(g, z1_in, "Z1").contains("/false"),
		"S7: Z1 walks into view, zoomed out (f=%d)" % z1_in)
	var f_away: int = _frame_of(g, "EV CAMERA at=(-9000.000,0.000)")
	_check(f_away >= 0 and _row(g, f_away, "L").contains("view=out") and _row(g, f_away, "L").contains("/true")
		and _row(g, f_away + 7, "L").contains("view=in") and _row(g, f_away + 7, "L").contains("/true")
		and _row(g, f_away + 7, "T").contains("view=in"),
		"S7: zoomed out, the camera leaves and returns while L attacks")
	_check(_has(g, "RESOLVE T ") == 1, "S7: T's attack, zoomed out, reaches its hit frame")
	_check(_has(w, "->S_") >= 20 and _has(w, "->I_") >= 20, "blades strike STRUCTURES and ITEMS pegs (%d and %d)" % [_has(w, "->S_"), _has(w, "->I_")])
	var turned: int = 0
	var last: String = ""
	for l: String in g:
		if l.contains(" C T "):
			var rot: String = l.substr(l.find("rot="), 12)
			if last != "" and rot != last and l.contains("moving=false") and l.contains("/false"):
				turned += 1
			last = rot
	_check(turned >= 20, "S6: T turns on the spot (%d frames)" % turned)


## The picture counters of a flag-on run: every moment the header lists was really seen.
func _picture_checks(st: Dictionary, culled: bool, tag: String) -> void:
	_check(int(st.get("on_count", 0)) == FIGHTERS.size(), "%s: all %d characters are on the new rig (%d)" % [tag, FIGHTERS.size(), int(st.get("on_count", 0))])
	_check(int(st.get("seen_frames", 0)) >= 1000 and int(st.get("sprite_checked", 0)) >= 1000,
		"%s: the picture is checked on every frame a character is on screen (%d frames, %d weapon sprites)" % [tag, int(st.get("seen_frames", 0)), int(st.get("sprite_checked", 0))])
	_check(int(st.get("out_frames", 0)) >= 1000 and int(st.get("out_known_frames", 0)) >= 1000, "%s: characters spend frames out of view (%d, %d of them past the idle rate's delay)" % [
		tag, int(st.get("out_frames", 0)), int(st.get("out_known_frames", 0))])
	_check(int(st.get("hidden_frames", 0)) >= 20, "%s: a character spends frames hidden (%d)" % [tag, int(st.get("hidden_frames", 0))])
	_check(int(st.get("dead_frames", 0)) >= 100 and int(st.get("dead_in_view_frames", 0)) >= 10,
		"%s: a corpse is checked out of view and in view (%d frames, %d in view)" % [tag, int(st.get("dead_frames", 0)), int(st.get("dead_in_view_frames", 0))])
	if Rig2Bridge.corpse_body:
		_check(int(st.get("corpse_rest_frames", 0)) >= 100, "%s: the corpse finishes its death clip and rests (%d frames at rest)" % [tag, int(st.get("corpse_rest_frames", 0))])
	_check(int(st.get("turn_frames", 0)) >= 20, "%s: turning on the spot is checked (%d frames)" % [tag, int(st.get("turn_frames", 0))])
	if culled:
		_check(int(st.get("turn_unposed_frames", 0)) >= 10, "%s: most frames of the turn pose nothing, the weapon still follows (%d of %d)" % [
			tag, int(st.get("turn_unposed_frames", 0)), int(st.get("turn_frames", 0))])
	_check(int(st.get("shown_now", 0)) == 8, "%s: all 8 shows were checked at the moment of showing (%d)" % [tag, int(st.get("shown_now", 0))])
	_check(int(st.get("first:first frame after a rebuild", 0)) >= 1, "%s: a rebuild in view was seen (%d)" % [tag, int(st.get("first:first frame after a rebuild", 0))])
	for row: Array in [["first:first frame in view", 6], ["first_attacking:first frame in view", 2], ["first_moving:first frame in view", 1],
			["first:first visible frame", 8], ["first_attacking:first visible frame", 1],
			["first:first frame in view, zoomed out", 8], ["first_attacking:first frame in view, zoomed out", 2],
			["first_moving:first frame in view, zoomed out", 2]]:
		_check(int(st.get(str(row[0]), 0)) >= int(row[1]), "%s: '%s' was seen at least %d times (%d)" % [tag, str(row[0]), int(row[1]), int(st.get(str(row[0]), 0))])


## The flag-on run against the stored baseline (see THE STORED BASELINE at the top).
## The weapon channel is stored in two files: what gameplay reads (object hits, shots,
## the rows of a character that is attacking or aiming: cull_weapon.txt) and the rows
## of a character that only stands (cull_weapon_standing.txt, GOLDEN_STANDING_TOL).
func _golden(g_on: PackedStringArray, w_on: PackedStringArray) -> void:
	var w_busy: PackedStringArray = PackedStringArray()
	var w_rest: PackedStringArray = PackedStringArray()
	for l: String in w_on:
		if l.contains(" rest tip="):
			w_rest.append(l)
		else:
			w_busy.append(l)
	for row: Array in [["character", "cull_character", g_on, 0.0], ["weapon", "cull_weapon", w_busy, GOLDEN_WEAPON_TOL],
			["weapon (standing rows)", "cull_weapon_standing", w_rest, GOLDEN_STANDING_TOL]]:
		var channel: String = str(row[0])
		var lines: PackedStringArray = row[2]
		var res: Dictionary = Golden.check("%s/%s.txt" % [GOLDEN_DIR, str(row[1])], lines, PackedStringArray([
			"rig2_ab_cull_test, flag ON, %s channel. Recorded with `-- --record-golden`." % channel,
			"Re-record rule (docs/design/rig_retirement_plan.md K9): the weapon channel is re-recorded in the same commit as a clip,",
			"hold or hand_reach change, with the delta stated; the character channel only for a deliberate gameplay change.",
		]), 8, float(row[3]))
		print("INFO golden %s channel: %s" % [channel, str(res["message"])])
		if bool(res["recorded"]):
			_check(bool(res["ok"]), "golden: the flag-on %s channel was recorded" % channel)
		elif channel == "character":
			_check(bool(res["ok"]), "golden: the flag-on CHARACTER channel is the stored one (it must not change; %d lines differ)" % int(res["n"]))
		else:
			_check(bool(res["ok"]), "golden: the flag-on %s channel is the stored one (%d lines differ; after a clip, hold or hand_reach change re-record it in the same commit and state the delta)" % [channel.to_upper(), int(res["n"])])


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_ab_cull_test.tscn", "--", CHILD_ARG])
	for a: String in OS.get_cmdline_user_args():
		if a != CHILD_ARG:
			args.append(a)
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("\n"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "=== rig2", "INFO", "line ", "off ", "off2 ", "on ", "ref ", "first frame ", "stored ", "now "]:
				keep = keep or l.begins_with(head)
			if keep:
				print(line.rstrip("\r"))
	get_tree().quit(code)


func _ready() -> void:
	if not OS.get_cmdline_user_args().has(CHILD_ARG) and not OS.get_cmdline_args().has("--fixed-fps"):
		print("INFO rig2_ab_cull_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	# headless the root viewport is 64 x 64: the project's size, and a real camera
	get_tree().root.size = VIEW_SIZE
	_cam = Camera2D.new()
	_cam.name = "Camera"
	add_child(_cam)
	_cam.make_current()
	_tail = Tail.new()
	_tail.name = "Tail"
	_tail.process_priority = 1000
	_tail.cb = _eof
	add_child(_tail)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled
	var was_cull: bool = Rig2Bridge.view_cull
	_build_pegs()
	await get_tree().physics_frame
	var rect: Rect2 = _view_rect()
	print("=== rig2 A/B with view culling: off, on, off (seed %d, %d characters, %d pegs, view %s..%s) ===" % [
		SEED, FIGHTERS.size(), _pegs.size(), _v(rect.position), _v(rect.end)])
	_check(rect.position.distance_to(Vector2(-1206, -796)) < 1.0 and rect.end.distance_to(Vector2(1206, 796)) < 1.0,
		"the camera rectangle is the 1900 x 1080 view grown by 256 px (%s..%s)" % [_v(rect.position), _v(rect.end)])
	# warm-up: the first character of a race spawned in a process starts its idle clip on
	# another frame than later ones (rig2_ab_fight_test)
	for warm: bool in [false, true]:
		Rig2Bridge.force_enabled = warm
		for row: Array in FIGHTERS:
			var tmp: ProceduralCharacter = await _spawn(row)
			tmp.queue_free()
		await _wait(5)

	var off1: Array = await _run(false, false, true)
	var on1: Array = await _run(true, false, true)
	var off2: Array = await _run(false, false, true)
	var ref: Array = await _run(true, false, false)
	var g_off: PackedStringArray = off1[0]
	var g_on: PackedStringArray = on1[0]
	var g_off2: PackedStringArray = off2[0]
	var g_ref: PackedStringArray = ref[0]
	var w_off: PackedStringArray = off1[5]
	var w_on: PackedStringArray = on1[5]
	var w_off2: PackedStringArray = off2[5]
	var w_ref: PackedStringArray = ref[5]
	print("INFO character log: %d lines (%d character rows, melee hits=%d, shots=%d, script steps=%d); weapon log: %d lines (object hits=%d, shots=%d)" % [
		g_off.size(), _has(g_off, " C "), _has(g_off, " HIT "), _has(g_off, " SHOT "), _has(g_off, " EV "), w_off.size(), _has(w_off, " OBJ "), _has(w_off, " SHOT ")])
	_scenario_checks(g_off, w_off)
	var d_control: int = _diff("off", g_off, "off2", g_off2)
	_check(d_control == 0, "control: flag off twice gives the same character log (%d lines differ)" % d_control)
	var dw_control: int = _diff("off", w_off, "off2", w_off2)
	_check(dw_control == 0, "control: flag off twice gives the same weapon log (%d lines differ)" % dw_control)
	var d_ab: int = _diff("off", g_off, "on", g_on)
	_check(d_ab == 0, "A/B: flag on with view culling gives the identical character log, every character's every frame included (%d lines differ)" % d_ab)
	var d_ref: int = _diff("off", g_off, "ref", g_ref)
	_check(d_ref == 0, "A/B: flag on without view culling gives the identical character log (%d lines differ)" % d_ref)
	# the weapon channel: off against on is reported (Option A moves the hit areas);
	# culled against never culled must agree on every object hit and shot
	_report_weapon("off", w_off, "on", w_on)
	_golden(g_on, w_on)
	_report_weapon("on (culled)", w_on, "ref (never culled)", w_ref)
	# (which peg, which frame, which attacker, velocity; contact points and shot origins
	# within CULL_TOL_PX: a pose sampled at another idle-rate phase before the attack
	# moves them by about 1e-2 px)
	var raw_on: PackedStringArray = _only(w_on, [" OBJ ", " SHOT "])
	var raw_ref: PackedStringArray = _only(w_ref, [" OBJ ", " SHOT "])
	var oc_on: PackedStringArray = _obj_keys(raw_on)
	var oc_ref: PackedStringArray = _obj_keys(raw_ref)
	var d_cull: int = _diff("on", oc_on, "ref", oc_ref)
	var pt_max: float = 0.0
	if d_cull == 0:
		for i: int in raw_on.size():
			pt_max = maxf(pt_max, _tip_of(raw_on[i].replace(" at (", " tip=(").replace("origin=(", "tip=(")).distance_to(
				_tip_of(raw_ref[i].replace(" at (", " tip=(").replace("origin=(", "tip=("))))
	print("INFO culled vs never culled: contact points and shot origins up to %.4f px apart" % pt_max)
	_check(pt_max <= CULL_TOL_PX, "flag on: culled and never culled put every object hit and shot within %.2f px (%.4f)" % [CULL_TOL_PX, pt_max])
	if d_cull > 0:
		var shown: int = 0
		for i: int in maxi(oc_on.size(), oc_ref.size()):
			var la: String = oc_on[i] if i < oc_on.size() else "-"
			var lb: String = oc_ref[i] if i < oc_ref.size() else "-"
			if la != lb and shown < 6:
				shown += 1
				print("INFO cull diff %d
INFO   on  %s
INFO   ref %s" % [i, la, lb])
	_check(d_cull == 0 and oc_on.size() > 0, "flag on: culled and never culled give the same object hits and shots: the camera does not change what a blade strikes (%d of %d lines differ)" % [d_cull, oc_on.size()])

	var st_on: Dictionary = on1[1]
	var st_ref: Dictionary = ref[1]
	print("INFO picture counters, flag on, culled: %s" % str(st_on))
	print("INFO worst weapon-sprite error on a checked frame: culled %.4f px, not culled %.4f px (tolerance %.2f)" % [float(on1[3]), float(ref[3]), PIC_TOL])
	_picture_checks(st_on, true, "culled")
	_check(int(st_off_count(off1)) == 0, "flag off: no picture is checked (%d)" % st_off_count(off1))
	_check(int(st_ref.get("seen_frames", 0)) == int(st_on.get("seen_frames", 0)), "ref: the same frames on screen as in the culled run (%d / %d)" % [
		int(st_ref.get("seen_frames", 0)), int(st_on.get("seen_frames", 0))])
	# the first frames against the run that never culls
	var f_on: Dictionary = on1[2]
	var f_ref: Dictionary = ref[2]
	var same_keys: bool = f_on.size() == f_ref.size()
	var clip_bad: int = 0
	var attacks: int = 0
	var pic_max: float = 0.0
	var pic_max_att: float = 0.0
	var pic_at: String = ""
	for key: String in f_on:
		if not f_ref.has(key):
			same_keys = false
			continue
		var a: Array = f_on[key]
		var b: Array = f_ref[key]
		if str(a[0]) != "":
			attacks += 1
		# (with no action driven the clip time is a leftover and means nothing)
		if str(a[0]) != str(b[0]) or (str(a[0]) != "" and absf(float(a[1]) - float(b[1])) > 0.000001):
			clip_bad += 1
			if clip_bad <= 6:
				print("    first frame %s (%s): culled '%s' at %.5f s, not culled '%s' at %.5f s" % [key, str(a[3]), str(a[0]), float(a[1]), str(b[0]), float(b[1])])
		var pa: Vector2 = a[2]
		var pb: Vector2 = b[2]
		var dist: float = pa.distance_to(pb)
		if dist > pic_max:
			pic_max = dist
			pic_at = "%s, %s" % [key, str(a[3])]
		if str(a[0]) != "":
			pic_max_att = maxf(pic_max_att, dist)
	_check(same_keys and f_on.size() >= 24, "the culled and the reference run have the same first frames (%d / %d)" % [f_on.size(), f_ref.size()])
	_check(clip_bad == 0 and attacks >= 5, "on every first frame the action clip and its clip time are those of the run that never culls (%d of %d differ; %d in mid-attack)" % [
		clip_bad, f_on.size(), attacks])
	print("INFO first frames, weapon picture against the run that never culls (sprite origin in the character's space): max %.3f px (%s); in mid-attack max %.3f px" % [
		pic_max, pic_at, pic_max_att])

	if not OS.get_cmdline_user_args().has(NO_PACED_ARG):
		var t0: int = Time.get_ticks_msec()
		var p_off1: Array = await _run(false, true, true)
		var p_on1: Array = await _run(true, true, true)
		var p_off2: Array = await _run(false, true, true)
		var pg_off: PackedStringArray = p_off1[0]
		var pg_on: PackedStringArray = p_on1[0]
		var pg_off2: PackedStringArray = p_off2[0]
		print("INFO paced runs (RNG seeded once per run, one frame every %.1f ms by schedule; %.1f s): off lines=%d | on lines=%d | off2 lines=%d; latest frame start behind schedule %.0f / %.0f / %.0f ms" % [
			float(PACE_USEC) / 1000.0, float(Time.get_ticks_msec() - t0) / 1000.0, pg_off.size(), pg_on.size(), pg_off2.size(),
			float(p_off1[4]) / 1000.0, float(p_on1[4]) / 1000.0, float(p_off2[4]) / 1000.0])
		var pd_control: int = _diff("off", pg_off, "off2", pg_off2)
		_check(pd_control == 0, "paced control: flag off twice, RNG seeded once, gives the same gameplay log (%d lines differ)" % pd_control)
		var pd_wc: int = _diff("off", p_off1[5] as PackedStringArray, "off2", p_off2[5] as PackedStringArray)
		_check(pd_wc == 0, "paced control: and the same weapon log (%d lines differ)" % pd_wc)
		var pd_ab: int = _diff("off", pg_off, "on", pg_on)
		_check(pd_ab == 0, "paced A/B: flag on with view culling, RNG seeded once, gives the identical character log: the out-of-view path draws nothing from the global RNG (%d lines differ)" % pd_ab)
		_picture_checks(p_on1[1], true, "paced, culled")
	else:
		print("INFO paced runs skipped (%s)" % NO_PACED_ARG)
	if OS.get_cmdline_user_args().has("--dump"):
		for l: String in g_off:
			print("    off | " + l)
	Rig2Bridge.force_enabled = was
	Rig2Bridge.view_cull = was_cull
	if _failures == 0:
		print("PASS rig2_ab_cull_test checks=%d" % _checks)
	else:
		print("FAIL rig2_ab_cull_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)


## OBJ / SHOT lines with every "(x,y)" left out (compared separately).
func _obj_keys(lines: PackedStringArray) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for l: String in lines:
		var r: String = ""
		var at: int = 0
		while true:
			var i: int = l.find("(", at)
			if i < 0:
				break
			var j: int = l.find(")", i)
			var xy: PackedStringArray = l.substr(i + 1, j - i - 1).split(",")
			r += l.substr(at, i - at)
			if xy.size() == 2 and not l.substr(maxi(i - 4, 0), 4).begins_with("dir"):
				r += "(.)"
			else:
				r += l.substr(i, j - i + 1)
			at = j + 1
		out.append(r + l.substr(at))
	return out


## The lines of `log` holding any of `parts`.
func _only(log: PackedStringArray, parts: Array) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for l: String in log:
		for p: String in parts:
			if l.contains(p):
				out.append(l)
				break
	return out


## Weapon channel, run a against run b: reported. Object hits and shots counted; the
## per-frame weapon rows compared for characters that are attacking (busy) and standing.
func _report_weapon(name_a: String, a: PackedStringArray, name_b: String, b: PackedStringArray) -> void:
	var rows: Dictionary = {"busy": [0, 0, 0.0], "rest": [0, 0, 0.0]}     # kind -> [rows, differing, max tip shift]
	var lines_diff: int = 0
	for i: int in mini(a.size(), b.size()):
		if a[i] != b[i]:
			lines_diff += 1
	var wb: Dictionary = {}       # "f=N W name" -> line
	for lb: String in b:
		var k: int = lb.find(" W ")
		if k >= 0:
			wb[lb.substr(0, lb.find(" ", k + 3))] = lb
	for la: String in a:
		var k: int = la.find(" W ")
		if k < 0:
			continue
		var key: String = la.substr(0, la.find(" ", k + 3))
		if not wb.has(key):
			continue
		var lb: String = wb[key]
		var kind: String = "busy" if la.contains(" busy ") else "rest"
		var r: Array = rows[kind]
		r[0] = int(r[0]) + 1
		if la != lb:
			r[1] = int(r[1]) + 1
			r[2] = maxf(float(r[2]), _tip_of(la).distance_to(_tip_of(lb)))
	print("INFO weapon channel %s vs %s: %d / %d lines, %d differ | object hits %d vs %d (structures %d vs %d, items %d vs %d) | shots %d vs %d | per-frame weapon rows: attacking %d (%d differ, tip up to %.1f px), standing %d (%d differ, tip up to %.1f px)" % [
		name_a, name_b, a.size(), b.size(), lines_diff + absi(a.size() - b.size()), _has(a, " OBJ "), _has(b, " OBJ "), _has(a, "->S_"), _has(b, "->S_"),
		_has(a, "->I_"), _has(b, "->I_"), _has(a, " SHOT "), _has(b, " SHOT "),
		int(rows["busy"][0]), int(rows["busy"][1]), float(rows["busy"][2]), int(rows["rest"][0]), int(rows["rest"][1]), float(rows["rest"][2])])


func _tip_of(l: String) -> Vector2:
	var i: int = l.find("tip=(")
	if i < 0:
		return Vector2.ZERO
	var j: int = l.find(")", i)
	var xy: PackedStringArray = l.substr(i + 5, j - i - 5).split(",")
	return Vector2(float(xy[0]), float(xy[1])) if xy.size() == 2 else Vector2.ZERO


func st_off_count(run: Array) -> int:
	var st: Dictionary = run[1]
	return int(st.get("seen_frames", 0)) + int(st.get("out_frames", 0)) + int(st.get("dead_frames", 0))
