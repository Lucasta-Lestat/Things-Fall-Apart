# res://tests/rig2_ab_fight_test.gd
#
# A/B guard for the rig2 switch (docs/rig2_in_game_testing.md 0.2, 0.4;
# docs/design/rig2_animation.md 8, 10). The same seeded, scripted fight is run three
# times in one process: flag OFF, flag ON, flag OFF again. Fresh characters and the
# same seed each time. The log is in two channels:
#
#   CHARACTER channel  attacks, melee resolutions and hits, hit-area arm / disarm
#                      frames, positions, facing, health, equipment, the walker's and the
#                      gunner's state, conditions. MUST be identical off / on / off:
#                      character melee is MeleeReach (centre, facing, reach, arc) and never
#                      reads a hand, and rig2 draws nothing from the global RNG.
#   WEAPON channel     every object hit, shot origin and direction, weapon tip and blade
#                      clash. Must be identical off / off2 (control). With the flag ON the
#                      weapon holders ride the NEW rig's hands (Option A,
#                      docs/rigging_rewrite.md 3.6), so this channel differs by design: the
#                      differences (object hits, pegs, shot origins, tips) are REPORTED.
#
# What is logged:
#
#   attacks      attack_started, attack_hit_frame, attack_finished with their frame
#   melee        every resolution (who hit whom, contact point, limb, damage, health)
#   hit areas    the frames each blade's Area2D arms and disarms, and every REAL
#                WeaponShape -> process_object_hit call against a grid of STRUCTURES
#                and ITEMS pegs standing all round the fighters (which peg, contact
#                point, swing velocity)
#   projectiles  each bow shot's spawn origin (get_weapon_tip_world_position, what
#                Game.spawn_projectile reads) and direction
#   weapon       every fighter's weapon tip at each hit frame and every 10th frame,
#                and the blade-clash sample (a copy of Game.check_weapon_weapon_collision)
#   state        position, facing, health every 10th frame; conditions at the end
#   equipment    one fighter puts on a backpack the new rig has no pack for in the middle
#                of an attack (the picture flips to the old rig mid-swing) and takes
#                it off in the middle of a later one
#   walker       fighter E WALKS the whole fight (real _update_movement and
#                move_and_slide, back and forth between two points) and swings its
#                sword in mid-stride every round; its position, facing and weapon tip
#                are logged EVERY frame
#   gunner       fighter F fires a pistol at the walking E every round: with the flag off
#                the old rig's arm is aimed by IK at the moving target; with it on the
#                new rig plays shoot (no IK forwarded; the torso takes the bullet's aim
#                yaw); its weapon tip is logged every frame, and each shot's origin and
#                direction
#
#   PICTURE log (flag on): how far the DRAWN weapon tip is from the gameplay tip,
#   measured on the weapon's own Sprite2D. Option A: they coincide (asserted <= 2 px;
#   tests/rig2_hit_area_test covers more races, the off hand and ranged weapons).
#
# The stage is the one the melee_* guards use: this node is the "game" (group and
# current_scene) and stands in for the combat manager. resolve_melee_swing below is a
# copy of Game.resolve_melee_swing's target loop; damage is weapon.damage x
# DAMAGE_SCALE straight into take_damage (no attacker mods, no penetration, no procs:
# those never read a rig). process_object_hit and spawn_projectile only log.
#
# Then one character checks the wiring (gameplay holder on the new rig's grip anchor at
# z 18, no push, the weapon's sprite at its own rest so it draws at 15 under the fist; on
# stand-by the holder back on the old rig's grip + push; stand-by and corpse bridges not
# processing; the hidden old rig stopped while the new rig places both holders and
# running again in phase when the picture flips back; arm IK only where the new rig has
# no clip; rebuilds), and the cost of the old rig is timed (INFO only).
#
# Frame timing must be the same in every run, so the test needs `--fixed-fps 60`.
# Started without it, it re-runs itself headless with it and relays the result.
#
# THE RNG. In the three fights above the global RNG is re-seeded EVERY frame, so the
# fight's own rolls are the same from run to run whatever else draws from it. That
# also means a rig2 line that drew from the global RNG would go unnoticed: the next
# frame's seed wipes the shift out. So the fight is run three more times (off, on,
# off) PACED: the RNG is seeded ONCE, when the fight begins, and every frame sleeps
# PACE_MSEC, so the game's wall-clock sound throttles (SFXManager.throttle_ok reads
# Time.get_ticks_msec, and a sound that is let through draws from the global RNG)
# fall the same way in every run. One extra draw anywhere in rig2 then shifts every
# later gameplay roll and the CHARACTER channels differ (an object hit draws nothing
# here: process_object_hit only logs). `-- --no-paced` skips these three fights;
# `-- --paced-only` runs nothing else.
#
# THE STORED BASELINE (docs/design/rig_retirement_plan.md K9, Stage 0). The A/B above
# compares a live flag-off run with a live flag-on run, so it can only say "on is like
# off" while an off exists. The flag-ON run's two channels are therefore also compared
# with stored logs, tests/fixtures/rig2_golden/fight_character.txt and
# fight_weapon.txt (the fight that is re-seeded every frame; the paced runs are not
# stored). `-- --record-golden` writes them instead of comparing.
#   The character channel is compared exactly. The weapon channel's decimal numbers
#   are compared within GOLDEN_WEAPON_TOL (0.25 px): a standing character's idle is posed
#   at a reduced rate whose phase differs from process to process, which moves its weapon
#   by hundredths of a pixel; everything else on a line (frame, who, which peg) is exact.
#   RE-RECORD RULE. The WEAPON channel depends on the clips by design (hit areas, tips
#   and shot origins ride the new rig's hands): a commit that changes a clip, a hold or
#   hand_reach re-records it IN THE SAME COMMIT and states the delta (object hits, pegs,
#   shot origins: the INFO lines of this test before and after). The CHARACTER channel
#   must not change for such a commit; it is re-recorded only for a deliberate gameplay
#   change (MeleeReach, damage, an item's numbers, this test's script), named in the commit.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_ab_fight_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const Golden := preload("res://tests/support/golden_lines.gd")
const GOLDEN_DIR: String = "res://tests/fixtures/rig2_golden"
## The weapon channel is compared with this tolerance on its decimal numbers (px, px/s,
## radians): from one PROCESS to the next the idle clip is sampled at another phase of
## its reduced pose rate, which moves a standing character's weapon by a few hundredths
## of a pixel (measured 2026-12-11: up to 0.07 px over four runs). The character channel is exact.
const GOLDEN_WEAPON_TOL: float = 0.25
const CHILD_ARG: String = "--ab-child"
const SEED: int = 20261206
## The paced fights: every frame sleeps this long (one 60 Hz frame, rounded up).
const PACE_MSEC: int = 17
const NO_PACED_ARG: String = "--no-paced"
const PACED_ONLY_ARG: String = "--paced-only"
const ROUNDS: int = 6
## Weapon damage is scaled down in this test's stub so the first death comes late.
const DAMAGE_SCALE: float = 0.3
## [name, template, overrides, weapon, position, facing]
const FIGHTERS: Array = [
	["A", "default_human", {"race": "human", "gender": "male"}, "longsword", Vector2(0, 0), 0.0],
	["B", "default_human", {"race": "orc", "gender": "male"}, "spear", Vector2(0, -78), PI],
	["C", "default_human", {"race": "dwarf", "gender": "male"}, "dagger", Vector2(52, -6), -PI * 0.5],
	["D", "default_human", {"race": "human", "gender": "male"}, "shortbow", Vector2(0, 190), 0.0],
	["E", "default_human", {"race": "human", "gender": "male"}, "longsword", Vector2(300, 200), PI],
	["F", "default_human", {"race": "dwarf", "gender": "male"}, "pistol", Vector2(700, 310), -PI * 0.5],
]
## E walks between these two points for the whole fight (clear of the pegs and of
## everyone's reach); F stands east of that line, facing it.
const WALK_POINTS: Array[Vector2] = [Vector2(300, 420), Vector2(300, 200)]
const WALKER: int = 4
const GUNNER: int = 5
## The archer's aim: a little off its facing, so the shot's direction is worked out
## from the weapon tip (ProceduralCharacter._fire_ranged_async).
const BOW_AIM: Vector2 = Vector2(18, -40)
const NO_PACK: String = "leather_backpack"     # an item with no rig2 pack (full_face_helmet got one in item batch 1)
## Peg grid: spacing, radius, the cells it spans, and how close to a fighter's feet
## a peg may stand.
const PEG_STEP: float = 12.0
const PEG_RADIUS: float = 3.0
const PEG_CELLS: Rect2i = Rect2i(-11, -15, 24, 25)
const PEG_CLEAR: float = 20.0
const PEG_KEEP_OUT: Array[Vector2] = [Vector2(0, 0), Vector2(0, -78), Vector2(52, -6), Vector2(24, -74), Vector2(0, 190)]

var _failures: int = 0
var _checks: int = 0
var _log: PackedStringArray = PackedStringArray()       # gameplay, character channel
var _wlog: PackedStringArray = PackedStringArray()      # gameplay, weapon channel (object hits, shots, tips, clash)
var _pic_log: PackedStringArray = PackedStringArray()   # picture (flag on): gameplay tip to drawn tip, px
var _pegs: Array[StaticBody2D] = []
var _peg_hits: Dictionary = {}       # peg name -> true, this run
var _obj_buf: PackedStringArray = PackedStringArray()   # this frame's object hits
var _chars: Array[ProceduralCharacter] = []
var _names: Dictionary = {}          # instance id -> name
var _f0: int = 0
var _armed: Dictionary = {}          # name -> bool
var _hit_this_swing: Dictionary = {} # attacker id -> {target id: true}
var _running: bool = false
var _paced: bool = false             # this fight is seeded once and paced by wall clock
var _leg: int = 0                    # the walker's legs ordered so far, this run
var _st: Dictionary = {}             # this run's walker / gunner counters (see _track)


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


func _frame() -> int:
	return Engine.get_process_frames() - _f0


func _v(p: Vector2) -> String:
	return "(%.2f,%.2f)" % [p.x, p.y]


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


## A real call from WeaponShape._on_hitbox_body_entered: the blade's Area2D entered a
## STRUCTURES or ITEMS body.
func process_object_hit(attacker: Node2D, target: Node2D, hit_position: Vector2, weapon: Node2D, velocity: float) -> void:
	_peg_hits[String(target.name)] = true
	_obj_buf.append("f=%d OBJ %s->%s at %s weapon=%s vel=%.2f" % [_frame(), str(_names.get(attacker.get_instance_id(), "?")),
		String(target.name), _v(hit_position), str(weapon.get("id")), velocity])


## The object hits of one frame go into the log sorted: the physics server reports the
## bodies one blade entered in the same step in no fixed order (flag off twice differs
## in that order and in nothing else).
func _flush_obj() -> void:
	if _obj_buf.is_empty():
		return
	_obj_buf.sort()
	_wlog.append_array(_obj_buf)
	_obj_buf = PackedStringArray()


## What Game.spawn_projectile is given, and the origin it reads.
func spawn_projectile(shooter: ProceduralCharacter, direction: Vector2, weapon: WeaponShape) -> Node2D:
	_wlog.append("f=%d SHOT %s origin=%s dir=(%.4f,%.4f) weapon=%s" % [_frame(), str(_names[shooter.get_instance_id()]),
		_v(shooter.get_weapon_tip_world_position()), direction.x, direction.y, weapon.id])
	_log.append("f=%d SHOT %s weapon=%s" % [_frame(), str(_names[shooter.get_instance_id()]), weapon.id])
	return null


func _build_pegs() -> void:
	for gy: int in range(PEG_CELLS.position.y, PEG_CELLS.end.y):
		for gx: int in range(PEG_CELLS.position.x, PEG_CELLS.end.x):
			var at: Vector2 = Vector2(gx, gy) * PEG_STEP
			var clear: bool = true
			for k: Vector2 in PEG_KEEP_OUT:
				clear = clear and at.distance_to(k) >= PEG_CLEAR
			if not clear:
				continue
			var structure: bool = posmod(gx + gy, 2) == 0
			var peg: StaticBody2D = StaticBody2D.new()
			peg.name = "%s_%d_%d" % ["S" if structure else "I", gx, gy]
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


func process_weapon_hit(attacker: ProceduralCharacter, target: ProceduralCharacter,
		hit_position: Vector2, weapon: Node2D, _velocity: float) -> void:
	var local_hit: Vector2 = target.to_local(hit_position)
	var limb: int = int(target.get_limb_at_position(local_hit, target.body_width, target.body_height))
	var dmg: Dictionary = {}
	if weapon is WeaponShape:
		var w: WeaponShape = weapon
		dmg = w.damage.duplicate()
		for k: Variant in dmg:
			dmg[k] = float(dmg[k]) * DAMAGE_SCALE
	else:
		dmg = {attacker.unarmed_strike_damage_type: float(attacker.unarmed_strike_damage)}
	var dealt: int = int(target.take_damage(dmg, local_hit, attacker, limb))
	_log.append("f=%d HIT %s->%s at %s limb=%d dealt=%d hp=%.2f alive=%s" % [_frame(),
		str(_names[attacker.get_instance_id()]), str(_names[target.get_instance_id()]),
		_v(hit_position), limb, dealt, float(target.current_health), str(target.is_alive())])


## Game.resolve_melee_swing's loop, over this test's fighters.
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
	_log.append("f=%d RESOLVE %s hand=%s type=%s reach=%.2f vel=%.2f" % [_frame(),
		str(_names[a.get_instance_id()]), hand, damage_type, MeleeReach.reach_px(a, weapon), velocity])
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
	# the weapon tip once the holders have followed the hand this frame
	_tip_later.call_deferred(a)


func _tip_later(a: ProceduralCharacter) -> void:
	if not is_instance_valid(a):
		return
	var tip: Vector2 = a.get_weapon_tip_world_position()
	_wlog.append("f=%d TIP %s %s" % [_frame(), str(_names[a.get_instance_id()]), _v(a.to_local(tip))])
	if a._rig2_on:
		_pic_log.append("%.3f" % tip.distance_to(_drawn(a, tip)))


## Where the PICTURE of a point of the main-hand weapon is, measured on the weapon's
## own Sprite2D (the node Rig2Bridge.draw_weapons moves): the point goes into the
## sprite's space through the transform its WeaponShape gave it
## (WeaponShape._update_sprite_transform) and out through the sprite's global
## transform as it stands.
func _drawn(c: ProceduralCharacter, world_point: Vector2) -> Vector2:
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	if w == null or w.sprite == null:
		return world_point
	var rest: Transform2D = Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)
	return w.sprite.get_global_transform() * ((w.global_transform * rest).affine_inverse() * world_point)


## A copy of Game.check_weapon_weapon_collision (unwired in the game; reads the holders).
func _clash(c1: ProceduralCharacter, c2: ProceduralCharacter) -> bool:
	if not c1.attack_animator.is_attacking or not c2.attack_animator.is_attacking:
		return false
	var w1: WeaponShape = c1.current_main_hand_item as WeaponShape
	var w2: WeaponShape = c2.current_main_hand_item as WeaponShape
	if w1 == null or w2 == null:
		return false
	var tip1: Vector2 = w1.get_tip_local_position()
	var start1: Vector2 = w1.get_blade_start_local()
	var tip2: Vector2 = w2.get_tip_local_position()
	var start2: Vector2 = w2.get_blade_start_local()
	for i: int in 3:
		var p1: Vector2 = w1.to_global(tip1.lerp(start1, float(i) / 2.0))
		for j: int in 3:
			var p2: Vector2 = w2.to_global(tip2.lerp(start2, float(j) / 2.0))
			if p1.distance_to(p2) < 8.0:
				return true
	return false


# ------------------------------------------------------------------ the fight

func _spawn(row: Array) -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	c.position = row[4]
	add_child(c)
	var overrides: Dictionary = row[2]
	TopDownCharacterDatabase.build_character(c, str(row[1]), overrides.duplicate(true))
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	for i: int in 20:
		await get_tree().process_frame
	var data: Dictionary = ItemDatabase.get_item_data(str(row[3]))
	var held: WeaponShape = c.inventory.equip_weapon_from_data(data.duplicate(true), "Main")
	if held != null and held.ammo_type != "":
		for i: int in ROUNDS + 2:
			c.inventory.add_item(ItemDatabase.get_item_data(held.ammo_type).duplicate(true))
	for i: int in 10:
		await get_tree().process_frame
	c.global_position = row[4]
	c.rotation = float(row[5])
	c.target_rotation = float(row[5])
	return c


func _on_signal(what: String, c: ProceduralCharacter) -> void:
	var aa: Node = c.attack_animator
	_log.append("f=%d %s %s state=%d" % [_frame(), what, str(_names[c.get_instance_id()]), int(aa.current_state)])


func _process(_delta: float) -> void:
	if not _running:
		return
	if _paced:
		# seeded once (in _fight); the frames are paced instead, so that whatever in
		# the game goes by the wall clock goes the same way in every run
		OS.delay_msec(PACE_MSEC)
	else:
		# The global RNG is shared with every autoload; re-seeding it each frame keeps
		# the fight's own rolls (bleed chance, saves) the same from run to run.
		seed(SEED + _frame())
	_flush_obj()
	_walk_and_track()
	# hit-area arm / disarm edges (gameplay: the object channel's window)
	for c: ProceduralCharacter in _chars:
		if not is_instance_valid(c):
			continue
		var nm: String = str(_names[c.get_instance_id()])
		var w: WeaponShape = c.current_main_hand_item as WeaponShape
		var armed: bool = w != null and w.hitbox != null and w.hitbox.monitoring
		if armed != bool(_armed.get(nm, false)):
			_armed[nm] = armed
			_log.append("f=%d HITBOX %s %s" % [_frame(), nm, "armed" if armed else "off"])
	if _frame() % 10 == 0:
		var row: String = "f=%d POS" % _frame()
		var wrow: String = "f=%d WTIP" % _frame()
		for c: ProceduralCharacter in _chars:
			if is_instance_valid(c):
				row += " %s %s rot=%.2f hp=%d" % [str(_names[c.get_instance_id()]), _v(c.global_position), c.rotation,
					int(c.current_health)]
				wrow += " %s %s" % [str(_names[c.get_instance_id()]), _v(c.get_weapon_tip_world_position())]
		_log.append(row)
		_wlog.append(wrow)
	for i: int in _chars.size():
		for j: int in range(i + 1, _chars.size()):
			if is_instance_valid(_chars[i]) and is_instance_valid(_chars[j]) and _clash(_chars[i], _chars[j]):
				_wlog.append("f=%d CLASH %s %s" % [_frame(),
					str(_names[_chars[i].get_instance_id()]), str(_names[_chars[j].get_instance_id()])])


## Once a frame: keep the walker walking (a new leg whenever it has arrived, the way a
## click orders a move: target_position, facing, is_moving), log the walker's and the
## gunner's gameplay state, and count what the checks at the end need.
func _walk_and_track() -> void:
	var e: ProceduralCharacter = _chars[WALKER]
	var f: ProceduralCharacter = _chars[GUNNER]
	if not is_instance_valid(e) or not is_instance_valid(f):
		return
	if e.is_alive() and not e.is_moving:
		var to: Vector2 = WALK_POINTS[_leg % WALK_POINTS.size()]
		_log.append("f=%d WALK E leg=%d from=%s to=%s" % [_frame(), _leg, _v(e.global_position), _v(to)])
		_leg += 1
		e.target_position = to
		e.target_rotation = (to - e.global_position).angle() + PI / 2
		e.is_moving = true
	_log.append("f=%d STEP E pos=(%.3f,%.3f) rot=%.3f moving=%s attacking=%s | F rot=%.3f attacking=%s" % [_frame(),
		e.global_position.x, e.global_position.y, e.rotation, str(e.is_moving), str(e.attack_animator.is_attacking),
		f.rotation, str(f.attack_animator.is_attacking)])
	_wlog.append("f=%d STEPTIP E tip=(%.3f,%.3f) | F tip=(%.3f,%.3f)" % [_frame(),
		e.get_weapon_tip_world_position().x, e.get_weapon_tip_world_position().y,
		f.get_weapon_tip_world_position().x, f.get_weapon_tip_world_position().y])
	# counters (not part of the log: some read the picture)
	if e.is_moving:
		_bump("e_moving")
		if e.attack_animator.is_attacking:
			_bump("e_moving_attacking")
		if e._rig_last_moving:
			_bump("e_old_rig_told")          # the old rig was told to walk (flag off AND on)
	if f.attack_animator.is_attacking and f._rig_ik_hand == "r" and f._rig_ik_owner == "attack":
		_bump("f_aiming")                    # the pistol arm is IK-aimed (old rig, flag off AND on)
	var eb: Rig2Bridge = e._rig2 as Rig2Bridge
	if eb != null and e._rig2_on:
		if eb.animator().walk_weight() >= 1.0:
			_bump("e_new_walk")
			if eb.animator().action() != "" and eb.animator().action_weight() > 0.5:
				_bump("e_new_walk_swing")
	var fb: Rig2Bridge = f._rig2 as Rig2Bridge
	if fb != null and f._rig2_on:
		if f._rig2_ik and fb.animator().arm_ik_weight("r") > 0.5 and fb.attack_clip(f) == "":
			_bump("f_new_ik")
		if fb.animator().action() == "shoot":
			_bump("f_new_shoot")             # the shot clip plays (no arm IK: f_new_ik stays 0)
		var fw: WeaponShape = f.current_main_hand_item as WeaponShape
		if fw != null and fw.sprite != null:
			var tip: Vector2 = f.get_weapon_tip_world_position()
			_st["f_pic_max"] = maxf(float(_st.get("f_pic_max", 0.0)), tip.distance_to(_drawn(f, tip)))


func _bump(key: String) -> void:
	_st[key] = int(_st.get(key, 0)) + 1


func _all_idle() -> bool:
	for c: ProceduralCharacter in _chars:
		if is_instance_valid(c) and c.attack_animator.is_attacking:
			return false
	return true


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


## One whole fight. Returns [character log, picture log, how many fighters drew rig2,
## how many different pegs were struck, the walker / gunner counters, weapon log].
func _fight(rig2: bool, paced: bool = false) -> Array:
	Rig2Bridge.force_enabled = rig2
	_paced = paced
	_log = PackedStringArray()
	_wlog = PackedStringArray()
	_pic_log = PackedStringArray()
	_peg_hits.clear()
	_obj_buf = PackedStringArray()
	_chars.clear()
	_names.clear()
	_armed.clear()
	_hit_this_swing.clear()
	_leg = 0
	_st = {}
	seed(SEED)
	for row: Array in FIGHTERS:
		var c: ProceduralCharacter = await _spawn(row)
		_chars.append(c)
		_names[c.get_instance_id()] = str(row[0])
		c.attack_animator.attack_started.connect(func(_t: String) -> void: _on_signal("STARTED", c))
		c.attack_animator.attack_hit_frame.connect(func(_h: String) -> void: _on_signal("HITFRAME", c))
		c.attack_animator.attack_finished.connect(func() -> void: _on_signal("FINISHED", c))
	var on_count: int = 0
	for c: ProceduralCharacter in _chars:
		var nm: String = str(_names[c.get_instance_id()])
		if rig2:
			_check(c._rig2 != null, "%s: flag on builds a bridge" % nm)
			_check(c._rig2_on, "%s: the new rig is the one shown (unsupported=%s)" % [nm,
				str(c._rig2.unsupported()) if c._rig2 != null else "-"])
			_check(c.character_rig != null and not c.character_rig.visible, "%s: the old rig is hidden, not freed" % nm)
			if c._rig2_on:
				on_count += 1
				_check(bool(c._rig2.get("drives_holders")) and c.main_hand_holder.z_index == Rig2Bridge.HOLDER_Z,
					"%s: the gameplay holder rides the NEW rig's hand (drives_holders, z %d)" % [nm, c.main_hand_holder.z_index])
		else:
			_check(c._rig2 == null and not c._rig2_on, "%s: flag off builds no bridge" % nm)
			_check(c.character_rig != null and c.character_rig.visible, "%s: flag off shows the old rig" % nm)
			_check(c.get_node_or_null("Rig2Bridge") == null, "%s: flag off adds no node" % nm)
	seed(SEED + 1)
	await _wait(5)
	_f0 = Engine.get_process_frames()
	_running = true
	var a: ProceduralCharacter = _chars[0]
	var b: ProceduralCharacter = _chars[1]
	var c3: ProceduralCharacter = _chars[2]
	var d: ProceduralCharacter = _chars[3]
	var e: ProceduralCharacter = _chars[WALKER]
	var f: ProceduralCharacter = _chars[GUNNER]
	var helm: Dictionary = ItemDatabase.get_item_data(NO_PACK)
	for r: int in ROUNDS:
		_log.append("f=%d ROUND %d" % [_frame(), r])
		if r == 3:
			# scripted reposition: B steps round, everyone re-faces
			b.global_position = Vector2(24, -74)
			b.rotation = PI + 0.31
			b.target_rotation = b.rotation
			a.rotation = 0.31
			a.target_rotation = a.rotation
		if a.is_alive():
			a.attack("Main", b.global_position, b)
		await _wait(4)
		# equipment mid-swing: on the new rig this flips the picture to the old rig (r 1)
		# and back (r 4) while the attack is under way
		if r == 1 and a.is_alive():
			a.equip_equipment(helm.duplicate(true))
			_log.append("f=%d EQUIP A %s attacking=%s" % [_frame(), NO_PACK, str(a.attack_animator.is_attacking)])
		elif r == 4 and a.is_alive():
			a.unequip_slot(EquipmentShape.EquipmentSlot.BACK)
			_log.append("f=%d UNEQUIP A back attacking=%s" % [_frame(), str(a.attack_animator.is_attacking)])
		await _wait(3)
		if rig2 and (r == 1 or r == 4) and a.is_alive():
			_check(a._rig2_on == (r == 4), "round %d: the picture flipped to the %s rig mid-attack" % [r, "new" if r == 4 else "old"])
			_check(a.character_rig.visible == (r == 1) and a._rig2.visible == (r == 4), "round %d: exactly one rig is shown" % r)
			_check(a._rig2.is_processing() == (r == 4), "round %d: the bridge processes only while it is the picture" % r)
			if r == 1:
				var ap: AnimationPlayer = a.character_rig.get_node_or_null("AnimationPlayer") as AnimationPlayer
				_check(ap != null and ap.is_playing() and String(ap.current_animation) == "swing_right" and ap.current_animation_position > 0.0,
					"round 1: the old rig, shown mid-attack, is already mid-swing (%s at %.3f s)" % [
					String(ap.current_animation) if ap != null else "-", ap.current_animation_position if ap != null else -1.0])
			else:
				_check(a._rig2.animator().action() == "swing_right", "round 4: the new rig, shown mid-attack, plays the swing ('%s')" % a._rig2.animator().action())
		if b.is_alive():
			b.attack("Main", a.global_position, a)
		await _wait(6)
		if c3.is_alive():
			c3.attack("Main", a.global_position, a)
		# the walker swings in mid-stride, at whatever is ahead of it
		if e.is_alive():
			e.attack("Main", e.global_position + Vector2.UP.rotated(e.rotation) * 80.0, null)
			_log.append("f=%d SWING E moving=%s attacking=%s" % [_frame(), str(e.is_moving), str(e.attack_animator.is_attacking)])
		await _wait(2)
		if d.is_alive():
			d.attack("Main", BOW_AIM, null)
		# the gunner fires at the walker: a live, moving aim node, the arm aimed by IK
		if f.is_alive():
			f.attack("Main", null, e)
			_log.append("f=%d FIRE F at E %s attacking=%s ik=%s" % [_frame(), _v(e.global_position), str(f.attack_animator.is_attacking), f._rig_ik_hand])
		var guard: int = 0
		while not _all_idle() and guard < 400:
			await get_tree().process_frame
			guard += 1
		_check(guard < 400, "round %d ends" % r)
		await _wait(12)
	_flush_obj()
	_log.append("f=%d END" % _frame())
	for c: ProceduralCharacter in _chars:
		var conds: Array = c.condition_manager.conditions.keys() if c.condition_manager != null else []
		conds.sort()
		_log.append("FINAL %s pos=%s rot=%.2f hp=%.2f conditions=%s alive=%s" % [str(_names[c.get_instance_id()]),
			_v(c.global_position), c.rotation, float(c.current_health), str(conds), str(c.is_alive())])
	_running = false
	var out: Array = [_log.duplicate(), _pic_log.duplicate(), on_count, _peg_hits.size(), _st.duplicate(), _wlog.duplicate()]
	for c: ProceduralCharacter in _chars:
		c.queue_free()
	_chars.clear()
	await _wait(5)
	return out


func _bridges(c: ProceduralCharacter) -> int:
	var n: int = 0
	for child: Node in c.get_children():
		if child is Rig2Bridge and not child.is_queued_for_deletion():
			n += 1
	return n


## z of a node as its CanvasItem ancestors add it up, from `root` down (all relative).
func _z_under(n: Node, root: Node) -> int:
	var z: int = 0
	var at: Node = n
	while at != null and at != root:
		if at is CanvasItem:
			var ci: CanvasItem = at
			z += ci.z_index
		at = at.get_parent()
	return z


## The gameplay holder is where the OLD-rig code puts it: on the old rig's grip, pushed
## out by _held_item_clearance, turned 90 degrees, at the old z (flag off, and flag on
## while the old rig is the picture).
func _check_gameplay_holder(c: ProceduralCharacter, tag: String) -> void:
	var grip: Node2D = c._rig_grip_r
	_check(grip != null and c.character_rig.is_ancestor_of(grip), "%s: _rig_grip_r is the old rig's grip node" % tag)
	if grip == null:
		return
	var holder: Node2D = c.main_hand_holder
	var push: float = c._held_item_clearance(c.current_main_hand_item, holder)
	var want: Vector2 = grip.global_position + Vector2.RIGHT.rotated(grip.global_rotation) * push
	_check(holder.global_position.distance_to(want) < 0.01,
		"%s: the gameplay holder sits on the old grip + push (%.3f px off)" % [tag, holder.global_position.distance_to(want)])
	_check(absf(angle_difference(holder.global_rotation, grip.global_rotation + PI / 2.0)) < 0.0001,
		"%s: the gameplay holder is turned to the old grip + 90 degrees" % tag)
	var hz: int = c.RIG_HOLDER_Z_FRONT if absf(wrapf(c.rotation, -PI, PI)) < PI * 0.5 else c.RIG_HOLDER_Z_BACK
	_check(holder.z_index == hz, "%s: the gameplay holder keeps the old z (%d, got %d)" % [tag, hz, holder.z_index])
	_check(c._rig_finger_reach > 0.0, "%s: the old outward push is in force (finger reach %.2f)" % [tag, c._rig_finger_reach])
	_check(c.character_rig.process_mode != Node.PROCESS_MODE_DISABLED, "%s: the old rig runs" % tag)


## Option A: with the new rig the picture, the gameplay holder sits on the new rig's grip
## anchor (Items.json grip point under the posed hand), turned 90 degrees, at z 18, with
## no push and its scale still body_size_mod; the weapon's sprite is at its own rest.
## Asked at the start of a frame (what the last frame's end placed).
func _check_rig2_holder(c: ProceduralCharacter, tag: String) -> void:
	var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
	var holder: Node2D = c.main_hand_holder
	var anchor: Node2D = bridge.grip_anchor("r")
	_check(holder.global_position.distance_to(anchor.global_position) < 0.01,
		"%s: the gameplay holder sits on the rig2 grip anchor, no push (%.3f px off)" % [tag, holder.global_position.distance_to(anchor.global_position)])
	_check(absf(angle_difference(holder.global_rotation, anchor.global_rotation + PI / 2.0)) < 0.0001,
		"%s: the gameplay holder is turned to the rig2 anchor + 90 degrees" % tag)
	_check(holder.z_index == Rig2Bridge.HOLDER_Z, "%s: the gameplay holder is at z %d (got %d)" % [tag, Rig2Bridge.HOLDER_Z, holder.z_index])
	_check(absf(holder.scale.x - float(c.body_size_mod)) < 0.0001, "%s: the holder's scale is body_size_mod (%.3f)" % [tag, holder.scale.x])
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	if w != null and w.sprite != null:
		_check(w.sprite.transform.is_equal_approx(_rest_of(w)) and w.sprite.z_index == 0,
			"%s: the weapon's sprite is at its own rest transform (the holder is on the hand)" % tag)
		_check(_z_under(w.sprite, c) == 15, "%s: the weapon draws at z 15, under the fist (got %d)" % [tag, _z_under(w.sprite, c)])
	_check(c.character_rig.process_mode == Node.PROCESS_MODE_DISABLED, "%s: the hidden old rig is stopped" % tag)


static func _rest_of(w: WeaponShape) -> Transform2D:
	return Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)


## The host's touch points, one character: gameplay holder on the new hand, fallback and
## return on an item with no pack (the old rig running again, in phase), arm IK,
## rebuild, flag off and on again at run time, death.
func _wiring() -> void:
	Rig2Bridge.force_enabled = true
	var c: ProceduralCharacter = await _spawn(FIGHTERS[0])
	_names[c.get_instance_id()] = "W"
	await _wait(3)
	var bridge: Rig2Bridge = c._rig2
	_check(c._rig2_on and bridge.visible and not c.character_rig.visible, "wiring: new rig shown, old hidden")
	_check(bridge.is_active() and bridge.is_processing(), "wiring: the bridge that is the picture processes")
	_check(bool(bridge.drives_holders) and bridge.holds_both(), "wiring: the bridge drives the holders and has a hold for both hands")
	# nothing reads the hidden old rig: it is stopped, and its grip stands still
	var ap: AnimationPlayer = c.character_rig.get_node_or_null("AnimationPlayer") as AnimationPlayer
	_check(ap != null and not c.character_rig.can_process(), "wiring: the hidden old rig does not process")
	var grip_before: Vector2 = c.to_local(c._rig_grip_r.global_position)
	var moved: float = 0.0
	var holder_moved: float = 0.0
	var holder_before: Vector2 = c.to_local(c.main_hand_holder.global_position)
	for i: int in 40:
		await get_tree().process_frame
		moved = maxf(moved, c.to_local(c._rig_grip_r.global_position).distance_to(grip_before))
		holder_moved = maxf(holder_moved, c.to_local(c.main_hand_holder.global_position).distance_to(holder_before))
	_check(moved == 0.0, "wiring: the stopped old rig's grip stands still (%.3f px)" % moved)
	_check(holder_moved > 0.01, "wiring: the gameplay holder breathes with the NEW rig's idle (%.3f px)" % holder_moved)
	_check_rig2_holder(c, "wiring")
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	var holder: Node2D = c.main_hand_holder
	var rest: Transform2D = _rest_of(w)
	_check(w.get_parent() == holder and w.hitbox != null and w.hitbox.get_parent() == w, "wiring: the WeaponShape and its hit area are in the holder")
	var drawn: Transform2D = bridge.drawn_holder_xform("r", holder.global_scale)
	_check(drawn.origin.distance_to(holder.global_position) < 0.01 and absf(angle_difference(drawn.get_rotation(), holder.global_rotation)) < 0.0001,
		"wiring: the holder is where the picture-only rule would draw it (drawn_holder_xform)")
	# z: holder 18, weapon -3 inside it, the fist above
	_check(Rig2Bridge.HOLDER_Z == 18 and bridge.holder_z() == 18, "wiring: the holder z is 18 (got %d)" % bridge.holder_z())
	var fist: Node = bridge.rig().find_child("Fist_r", true, false)
	_check(fist != null, "wiring: the sword hand has a fist")
	var fist_z: int = _z_under(fist, c) if fist != null else -999
	_check(_z_under(w.sprite, c) < fist_z, "wiring: the weapon draws below the fist (weapon %d, fist %d)" % [_z_under(w.sprite, c), fist_z])
	# facing away: the holder stays at 18 (the new rig's fist is drawn at every facing)
	c.rotation = PI
	c.target_rotation = PI
	await _wait(2)
	_check_rig2_holder(c, "wiring, facing away")
	c.rotation = 0.0
	c.target_rotation = 0.0
	await _wait(2)
	# arm IK: forwarded for a cast, not for an attack the new rig has a clip for
	c.attack("Main", c.global_position + Vector2(0, -80), null)
	await _wait(3)
	_check(c.attack_animator.is_attacking and bridge.attack_clip(c) == "swing_right", "wiring: mid-attack the new rig's clip is swing_right ('%s')" % bridge.attack_clip(c))
	_check_rig2_holder(c, "wiring, mid-attack")
	c._rig_ik_hand = "r"
	c._rig_ik_owner = "attack"       # what a race whose OLD rig lacks the clip would set
	await _wait(3)
	_check(not c._rig2_ik and bridge.animator().arm_ik_weight("r") == 0.0,
		"wiring: an attack's arm aim is not forwarded while the new rig has a clip (weight %.2f)" % bridge.animator().arm_ik_weight("r"))
	_check(bridge.animator().action() == "swing_right", "wiring: the clip plays instead")
	c._rig_ik_owner = "cast"
	await _wait(3)
	_check(c._rig2_ik and bridge.animator().arm_ik_weight("r") > 0.0, "wiring: a cast's arm aim is forwarded (weight %.2f)" % bridge.animator().arm_ik_weight("r"))
	c._rig_ik_release("")
	var guard: int = 0
	while c.attack_animator.is_attacking and guard < 400:
		await get_tree().process_frame
		guard += 1
	await _wait(12)
	_check(not c._rig2_ik and bridge.animator().arm_ik_weight("r") == 0.0, "wiring: released, the aim ramps out")
	# an item with no pack, put on mid-attack: the old rig is shown, running and in phase
	var helm: Dictionary = ItemDatabase.get_item_data(NO_PACK)
	_check(not helm.is_empty() and Rig2Bridge.rig_item_id(helm) == "", "wiring: %s is an item with no rig2 pack" % NO_PACK)
	c.attack("Main", c.global_position + Vector2(0, -80), null)
	await _wait(8)
	var t_attack: float = c.attack_animator.attack_timer
	c.equip_equipment(helm.duplicate(true))
	await _wait(2)
	_check(not c._rig2_on and not bridge.visible and c.character_rig.visible,
		"wiring: an item with no pack shows the old rig (unsupported=%s)" % str(bridge.unsupported()))
	_check(c.character_rig.can_process(), "wiring: the old rig runs again once it is the picture")
	if ap != null:
		var aa: Node = c.attack_animator
		var dur: float = aa.windup_duration + aa.strike_duration + aa.recovery_duration
		var st: int = int(aa.current_state)
		var t: float = aa.attack_timer
		if st >= 2:
			t += aa.windup_duration
		if st >= 3:
			t += aa.strike_duration
		var elapsed: float = t / dur if dur > 0.0 else -1.0
		var anim: Animation = ap.get_animation(ap.current_animation) if ap.current_animation != &"" else null
		var phase_old: float = ap.current_animation_position / anim.length if anim != null and anim.length > 0.0 else -1.0
		print("INFO wiring: flipped to the old rig mid-attack: its clip '%s' at %.2f of its length, the attack at %.2f of its time (attack timer %.3f before the flip)" % [
			String(ap.current_animation), phase_old, elapsed, t_attack])
		_check(String(ap.current_animation) == "swing_right" and absf(phase_old - elapsed) < 0.1,
			"wiring: the old rig, shown mid-attack, is in phase with the attack (clip %.2f, attack %.2f)" % [phase_old, elapsed])
	guard = 0
	while c.attack_animator.is_attacking and guard < 400:
		await get_tree().process_frame
		guard += 1
	await _wait(4)
	_check(not bridge.is_active() and not bridge.is_processing(), "wiring: the stand-by bridge does not process")
	var posed: int = bridge.animator().updates
	await _wait(10)
	_check(bridge.animator().updates == posed, "wiring: the stand-by bridge poses nothing (%d poses in 10 frames)" % (bridge.animator().updates - posed))
	_check(w.sprite.transform.is_equal_approx(rest) and w.sprite.z_index == 0, "wiring: on stand-by the weapon's sprite is as its WeaponShape lays it")
	_check_gameplay_holder(c, "wiring, old rig shown")
	c.unequip_slot(EquipmentShape.EquipmentSlot.BACK)
	await _wait(4)
	_check(c._rig2_on and bridge.visible and not c.character_rig.visible, "wiring: taking it off brings the new rig back")
	_check(bridge.is_processing(), "wiring: and the bridge processes again")
	_check_rig2_holder(c, "wiring, new rig back")
	# a weapon swap: the outgoing weapon keeps its own sprite transform
	c.inventory.unequip_hand("Main")
	_check(w.sprite.transform.is_equal_approx(rest) and w.sprite.z_index == 0, "wiring: a weapon leaving the hand has its own sprite transform")
	await _wait(2)
	c.inventory.equip_item(w, "Main")
	await _wait(3)
	_check(c.current_main_hand_item == w, "wiring: the weapon is back in the hand")
	_check_rig2_holder(c, "wiring, weapon back")
	# rebuilds leave exactly one bridge
	c.rebuild_visuals()
	_check(c._rig_grip_r != null and c.character_rig.is_ancestor_of(c._rig_grip_r), "wiring: straight after a rebuild the grips are the new old-rig's (not nulled)")
	await _wait(2)
	c.rebuild_visuals()
	await _wait(3)
	_check(_bridges(c) == 1 and c._rig2_on, "wiring: two rebuilds leave one bridge (%d)" % _bridges(c))
	_check(c.character_rig != null and not c.character_rig.visible, "wiring: old rig hidden after the rebuilds")
	_check_rig2_holder(c, "wiring, after rebuilds")
	# flag off at run time: the next rebuild is the plain old rig
	Rig2Bridge.force_enabled = false
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2 == null and not c._rig2_on and _bridges(c) == 0, "wiring: flag off + rebuild leaves no bridge")
	_check(c.character_rig != null and c.character_rig.visible, "wiring: flag off + rebuild shows the old rig")
	_check(w.sprite.transform.is_equal_approx(rest) and w.sprite.z_index == 0, "wiring: flag off + rebuild leaves the weapon's sprite as the WeaponShape lays it")
	_check_gameplay_holder(c, "wiring, flag off")
	Rig2Bridge.force_enabled = true
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2_on, "wiring: flag on + rebuild shows the new rig again")
	_check_rig2_holder(c, "wiring, flag on again")
	# a rebuild that ends with NO old rig (its rig scene is gone): the bridge parked
	# for the rebuild has nothing to stand in for and must not stay behind as a child
	var scene_path: String = c.rig_scene_path
	c.rig_scene_path = ""
	c.rebuild_visuals()
	_check(c.character_rig == null, "wiring: a rebuild without a rig scene builds no old rig")
	_check(c._rig2 == null and not c._rig2_on, "wiring: such a rebuild leaves the character no bridge")
	await _wait(2)
	_check(_bridges(c) == 0 and c.get_node_or_null("Rig2Bridge") == null, "wiring: and no parked bridge stays behind as a child (%d)" % _bridges(c))
	_check(w.sprite.transform.is_equal_approx(rest) and w.sprite.z_index == 0, "wiring: and the weapon's sprite is as the WeaponShape lays it")
	c.rig_scene_path = scene_path
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2_on and _bridges(c) == 1 and c.character_rig != null and not c.character_rig.visible, "wiring: with the rig scene back, a rebuild shows the new rig again (one bridge)")
	bridge = c._rig2
	# a hit flinches the new rig (visual only: damaged_by is read, nothing written)
	var hp_before: int = c.current_health
	c.take_damage({"slashing": 6.0}, Vector2.ZERO, null)
	_check(c.is_alive() and c.current_health < hp_before, "wiring: a sword hit landed (%d -> %d)" % [hp_before, c.current_health])
	_check(bridge.animator().flinching(), "wiring: and the new rig flinches")
	await _wait(40)
	_check(not bridge.animator().flinching(), "wiring: the flinch is over 0.4 s later")
	# death: the new rig keeps the body (Rig2Bridge.corpse_body), plays the death clip and
	# then rests; the DeathMarker is still made (hidden); the corpse physics are the flag-off ones
	c.take_damage({"slashing": 9999.0}, Vector2.ZERO, null)
	_check(not c.is_alive(), "wiring: the character died")
	var marker: Node2D = c.get_node_or_null("DeathMarker") as Node2D
	_check(marker != null and not marker.visible, "wiring: the DeathMarker exists and is hidden while the body is drawn")
	_check(bridge.visible and not c.character_rig.visible, "wiring: death: the bridge is visible, the old rig hidden")
	_check(bridge.animator().dying() and bridge.is_processing(), "wiring: the death clip plays (the bridge processes until it rests)")
	await _wait(3)
	_check(c.collision_layer == CollisionLayers.CORPSES and c.collision_mask == 0, "wiring: the corpse is on the CORPSES layer, as with the flag off")
	_check(is_instance_valid(c) and c.is_inside_tree(), "wiring: the corpse stays in the scene")
	await _wait(int(ceil((RigClips.length(RigAnimator.DEATH) + RigAnimator.DEATH_IN) * 60.0)) + 3)
	_check(bridge.animator().corpse_done() and not bridge.is_processing(), "wiring: a finished corpse's bridge does not process")
	posed = bridge.animator().updates
	await _wait(10)
	_check(bridge.animator().updates == posed, "wiring: a finished corpse's bridge poses nothing")
	if is_instance_valid(w) and w.sprite != null:
		_check(w.sprite.transform.is_equal_approx(rest) and w.sprite.z_index == 0, "wiring: a corpse's weapon has its own sprite transform")
	# a rebuild of a corpse keeps the body, snapped to the last pose (no fall again)
	c.rebuild_visuals()
	await _wait(2)
	bridge = c._rig2
	_check(bridge != null and bridge.visible and bridge.animator().corpse_done() and marker != null and not marker.visible,
		"wiring: a rebuilt corpse keeps its body at the last pose, tombstone hidden")
	_check(bridge != null and not bridge.is_processing(), "wiring: and its bridge does not process")
	c.queue_free()
	await _wait(3)
	# a corpse restored at 0 HP (map re-entry, save load: no character_died) is snapped
	var c2: ProceduralCharacter = await _spawn(FIGHTERS[0])
	await _wait(3)
	var b2: Rig2Bridge = c2._rig2
	c2.current_health = 0
	c2.restore_dead_state()
	_check(b2.visible and b2.animator().corpse_done() and absf(b2.animator().death_time() - RigClips.length(RigAnimator.DEATH)) < 1e-9,
		"wiring: restore_dead_state snaps the body to the last pose (no clip)")
	await _wait(3)
	_check(not b2.is_processing() and c2.collision_layer == CollisionLayers.CORPSES, "wiring: a restored corpse does not process and is on CORPSES")
	c2.queue_free()
	await _wait(3)


## Wall time of a frame with N standing characters, flag off and flag on (the hidden old
## rig stopped by ProceduralCharacter). tests/rig2_bench measures the old rig's share.
func _cost() -> void:
	const N: int = 12
	const FRAMES: int = 240
	var res: Dictionary = {}
	for mode: String in ["off", "on"]:
		Rig2Bridge.force_enabled = mode != "off"
		var cs: Array[ProceduralCharacter] = []
		for i: int in N:
			var row: Array = FIGHTERS[0].duplicate()
			row[4] = Vector2(400 + 60 * (i % 4), 400 + 70 * int(i / 4.0))
			cs.append(await _spawn(row))
		await _wait(20)
		var t0: int = Time.get_ticks_usec()
		await _wait(FRAMES)
		res[mode] = float(Time.get_ticks_usec() - t0) / float(FRAMES) / float(N)
		for c: ProceduralCharacter in cs:
			c.queue_free()
		await _wait(5)
	print("INFO cost, %d standing characters, us per character per frame (headless, no drawing): flag off %.1f | flag on (old rig stopped) %.1f" % [
		N, float(res["off"]), float(res["on"])])


## The weapon channel, flag off against flag on: REPORTED, not asserted (Option A moves
## the hit areas, tips and projectile origins onto the new rig's hands).
func _weapon_report(name_a: String, a: PackedStringArray, name_b: String, b: PackedStringArray) -> void:
	var lines: int = 0
	for i: int in maxi(a.size(), b.size()):
		if (a[i] if i < a.size() else "") != (b[i] if i < b.size() else ""):
			lines += 1
	var oa: Dictionary = _obj_pairs(a)
	var ob: Dictionary = _obj_pairs(b)
	var both: int = 0
	for k: String in oa:
		if ob.has(k):
			both += 1
	var by: Dictionary = {}
	for pair: Array in [[oa, 0], [ob, 1]]:
		var d: Dictionary = pair[0]
		for k: String in d:
			var who: String = k.split("->")[0]
			if not by.has(who):
				by[who] = [0, 0]
			by[who][int(pair[1])] += int(d[k])
	print("INFO weapon channel %s vs %s: %d of %d lines differ | object hits %d vs %d (structures %d vs %d, items %d vs %d) | distinct attacker->peg pairs %d vs %d, %d in both, %d only %s, %d only %s" % [
		name_a, name_b, lines, maxi(a.size(), b.size()), _count(a, "OBJ"), _count(b, "OBJ"), _count_has(a, "->S_"), _count_has(b, "->S_"),
		_count_has(a, "->I_"), _count_has(b, "->I_"), oa.size(), ob.size(), both, oa.size() - both, name_a, ob.size() - both, name_b])
	var keys: Array = by.keys()
	keys.sort()
	var row: String = ""
	for k: String in keys:
		row += " %s %d/%d" % [k, int(by[k][0]), int(by[k][1])]
	print("INFO   object hits per attacker (%s/%s):%s" % [name_a, name_b, row])
	for word: String in ["SHOT", "TIP"]:
		var pa: Array = _points(a, word)
		var pb: Array = _points(b, word)
		var n: int = mini(pa.size(), pb.size())
		var tot: float = 0.0
		var mx: float = 0.0
		for i: int in n:
			var dd: float = (pa[i] as Vector2).distance_to(pb[i])
			tot += dd
			mx = maxf(mx, dd)
		print("INFO   %s %s vs %s: %d vs %d, moved mean %.1f px, max %.1f px" % ["shot origins" if word == "SHOT" else "weapon tips at the hit frames",
			name_a, name_b, pa.size(), pb.size(), tot / float(maxi(n, 1)), mx])


## OBJ lines -> {"attacker->peg": count}
func _obj_pairs(log: PackedStringArray) -> Dictionary:
	var out: Dictionary = {}
	for l: String in log:
		var parts: PackedStringArray = l.split(" ")
		if parts.size() > 2 and parts[1] == "OBJ":
			out[parts[2]] = int(out.get(parts[2], 0)) + 1
	return out


## The first "(x,y)" of each line with ` word `, in order.
func _points(log: PackedStringArray, word: String) -> Array:
	var out: Array = []
	for l: String in log:
		if not l.contains(" " + word + " "):
			continue
		var i: int = l.find("(")
		var j: int = l.find(")", i)
		if i < 0 or j < 0:
			continue
		var xy: PackedStringArray = l.substr(i + 1, j - i - 1).split(",")
		if xy.size() == 2:
			out.append(Vector2(float(xy[0]), float(xy[1])))
	return out


func _diff(name_a: String, a: PackedStringArray, name_b: String, b: PackedStringArray, limit: int = 12) -> int:
	var n: int = 0
	for i: int in maxi(a.size(), b.size()):
		var la: String = a[i] if i < a.size() else "<nothing>"
		var lb: String = b[i] if i < b.size() else "<nothing>"
		if la != lb:
			n += 1
			if n <= limit:
				print("    line %d\n      %-4s %s\n      %-4s %s" % [i, name_a, la, name_b, lb])
	return n


func _count(log: PackedStringArray, word: String) -> int:
	var n: int = 0
	for l: String in log:
		if l.contains(" " + word + " "):
			n += 1
	return n


func _count_has(log: PackedStringArray, part: String) -> int:
	var n: int = 0
	for l: String in log:
		if l.contains(part):
			n += 1
	return n


## The flag-on run against the stored baseline (see THE STORED BASELINE at the top).
func _golden(g_on: PackedStringArray, w_on: PackedStringArray) -> void:
	for row: Array in [["character", g_on], ["weapon", w_on]]:
		var channel: String = str(row[0])
		var lines: PackedStringArray = row[1]
		var res: Dictionary = Golden.check("%s/fight_%s.txt" % [GOLDEN_DIR, channel], lines, PackedStringArray([
			"rig2_ab_fight_test, flag ON, %s channel. Recorded with `-- --record-golden`." % channel,
			"Re-record rule (docs/design/rig_retirement_plan.md K9): the weapon channel is re-recorded in the same commit as a clip,",
			"hold or hand_reach change, with the delta stated; the character channel only for a deliberate gameplay change.",
		]), 8, 0.0 if channel == "character" else GOLDEN_WEAPON_TOL)
		print("INFO golden %s channel: %s" % [channel, str(res["message"])])
		if bool(res["recorded"]):
			_check(bool(res["ok"]), "golden: the flag-on %s channel was recorded" % channel)
		elif channel == "character":
			_check(bool(res["ok"]), "golden: the flag-on CHARACTER channel is the stored one (it must not change; %d lines differ)" % int(res["n"]))
		else:
			_check(bool(res["ok"]), "golden: the flag-on WEAPON channel is the stored one (%d lines differ; after a clip, hold or hand_reach change re-record it in the same commit and state the delta)" % int(res["n"]))


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_ab_fight_test.tscn", "--", CHILD_ARG])
	for a: String in OS.get_cmdline_user_args():
		if a != CHILD_ARG:
			args.append(a)
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("\n"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "=== rig2", "INFO", "ROW", "line ", "off ", "off2 ", "on ", "stored ", "now "]:
				keep = keep or l.begins_with(head)
			if keep:
				print(line.rstrip("\r"))
	get_tree().quit(code)


func _ready() -> void:
	if not OS.get_cmdline_user_args().has(CHILD_ARG) and not OS.get_cmdline_args().has("--fixed-fps"):
		print("INFO rig2_ab_fight_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled

	_build_pegs()
	await get_tree().physics_frame
	print("=== rig2 A/B fight: off, on, off (seed %d, %d rounds, %d fighters, %d pegs) ===" % [SEED, ROUNDS, FIGHTERS.size(), _pegs.size()])
	# Warm-up: the first character of a race ever spawned in a process loads its rig
	# scene and textures, and its idle clip then starts on another frame than every
	# later one's. Spawn each fighter once, with the flag off and on, and throw them away.
	for warm: bool in [false, true]:
		Rig2Bridge.force_enabled = warm
		for row: Array in FIGHTERS:
			var tmp: ProceduralCharacter = await _spawn(row)
			tmp.queue_free()
		await _wait(5)
	var user_args: PackedStringArray = OS.get_cmdline_user_args()
	if user_args.has(PACED_ONLY_ARG):
		await _paced_fights()
		_finish(was)
		return
	var off1: Array = await _fight(false)
	var flinch0: int = Rig2Bridge.flinch_count
	var death0: int = Rig2Bridge.death_count
	var on1: Array = await _fight(true)
	print("INFO flag-on fight: %d flinches, %d deaths drawn by the new rig (visual only)" % [
		Rig2Bridge.flinch_count - flinch0, Rig2Bridge.death_count - death0])
	var off2: Array = await _fight(false)
	if not user_args.has(NO_PACED_ARG):
		await _paced_fights()
	else:
		print("INFO paced fights skipped (%s)" % NO_PACED_ARG)
	await _wiring()
	var g_off: PackedStringArray = off1[0]
	var g_on: PackedStringArray = on1[0]
	var g_off2: PackedStringArray = off2[0]
	var pic: PackedStringArray = on1[1]
	var w_off: PackedStringArray = off1[5]
	var w_on: PackedStringArray = on1[5]
	var w_off2: PackedStringArray = off2[5]

	print("INFO character log: %d lines (melee hits=%d resolves=%d hit frames=%d finished=%d shots=%d) | weapon log: %d lines (object hits=%d on %d pegs of %d | shots=%d | tips=%d | clash frames=%d)" % [
		g_off.size(), _count(g_off, "HIT"), _count(g_off, "RESOLVE"), _count(g_off, "HITFRAME"), _count(g_off, "FINISHED"), _count(g_off, "SHOT"),
		w_off.size(), _count(w_off, "OBJ"), int(off1[3]), _pegs.size(), _count(w_off, "SHOT"), _count(w_off, "TIP"), _count(w_off, "CLASH")])
	for run: Array in [["off", g_off, off1], ["on", g_on, on1], ["off2", g_off2, off2]]:
		var lg: PackedStringArray = run[1]
		var stats: Array = run[2]
		var wl: PackedStringArray = stats[5]
		print("INFO   %-4s lines=%d+%d melee hits=%d object hits=%d pegs=%d (structures=%d items=%d) shots=%d clash=%d" % [str(run[0]), lg.size(), wl.size(),
			_count(lg, "HIT"), _count(wl, "OBJ"), int(stats[3]), _count_has(wl, "->S_"), _count_has(wl, "->I_"), _count(wl, "SHOT"), _count(wl, "CLASH")])
	_check(int(on1[2]) == FIGHTERS.size(), "all %d fighters drew the new rig in the ON run (got %d)" % [FIGHTERS.size(), int(on1[2])])
	_check(_count(g_off, "HIT") >= ROUNDS, "the fight lands hits (%d)" % _count(g_off, "HIT"))
	var deaths: int = 0
	for l: String in g_off:
		if l.begins_with("FINAL") and l.ends_with("alive=false"):
			deaths += 1
	_check(deaths >= 1, "somebody dies during the fight (%d)" % deaths)
	_check(_count(g_off, "HITFRAME") >= ROUNDS * 2, "hit frames fire (%d)" % _count(g_off, "HITFRAME"))
	_check(_count_has(w_off, "->S_") >= 20 and _count_has(w_off, "->I_") >= 20,
		"the blades' hit areas strike STRUCTURES and ITEMS pegs (%d and %d)" % [_count_has(w_off, "->S_"), _count_has(w_off, "->I_")])
	_check(_count_has(w_on, "->S_") >= 20 and _count_has(w_on, "->I_") >= 20,
		"flag on: the blades' hit areas strike STRUCTURES and ITEMS pegs (%d and %d)" % [_count_has(w_on, "->S_"), _count_has(w_on, "->I_")])
	_check(_count(g_off, "SHOT") >= 1, "the bow shoots (%d)" % _count(g_off, "SHOT"))
	# the walker and the gunner really did what the log is meant to compare
	var st_off: Dictionary = off1[4]
	var st_on: Dictionary = on1[4]
	print("INFO walker / gunner, flag off: %s" % str(st_off))
	print("INFO walker / gunner, flag on:  %s" % str(st_on))
	_check(_count(g_off, "STEP") >= 300 and _count(g_off, "WALK") >= 3, "the walker's every frame is logged over several legs (%d frames, %d legs)" % [_count(g_off, "STEP"), _count(g_off, "WALK")])
	_check(int(st_off.get("e_moving", 0)) >= 300 and int(st_off.get("e_old_rig_told", 0)) >= 300,
		"flag off: the walker walks and the old rig is told (%d frames moving, %d told)" % [int(st_off.get("e_moving", 0)), int(st_off.get("e_old_rig_told", 0))])
	_check(_count_has(g_off, "SWING E moving=true attacking=true") == ROUNDS and int(st_off.get("e_moving_attacking", 0)) >= ROUNDS * 10,
		"the walker swings in mid-stride every round (%d swings, %d frames attacking while moving)" % [
		_count_has(g_off, "SWING E moving=true attacking=true"), int(st_off.get("e_moving_attacking", 0))])
	_check(_count_has(g_off, "RESOLVE E ") == ROUNDS, "each of the walker's swings reaches its hit frame (%d)" % _count_has(g_off, "RESOLVE E "))
	_check(_count_has(g_off, "FIRE F at E") == ROUNDS and _count_has(g_off, "attacking=true ik=r") == ROUNDS,
		"the gunner starts a shot every round with the arm aimed by IK (%d)" % _count_has(g_off, "attacking=true ik=r"))
	_check(_count_has(g_off, "SHOT F ") == ROUNDS and _count_has(g_off, "weapon=pistol") == ROUNDS, "every pistol shot is fired (%d)" % _count_has(g_off, "SHOT F "))
	_check(int(st_off.get("f_aiming", 0)) >= ROUNDS * 5, "flag off: the pistol arm is IK-aimed while the shot lasts (%d frames)" % int(st_off.get("f_aiming", 0)))
	_check(int(st_off.get("e_new_walk", 0)) == 0 and int(st_off.get("f_new_ik", 0)) == 0, "flag off: nothing of the new rig is counted")
	_check(int(st_on.get("e_moving", 0)) == int(st_off.get("e_moving", 0)) and int(st_on.get("e_old_rig_told", 0)) == int(st_off.get("e_old_rig_told", 0))
		and int(st_on.get("f_aiming", 0)) == int(st_off.get("f_aiming", 0)), "flag on: the same frames moving, told and aiming as with the flag off")
	_check(int(st_on.get("e_new_walk", 0)) >= 200, "flag on: the new rig plays the walk under the walker (%d frames at full walk)" % int(st_on.get("e_new_walk", 0)))
	_check(int(st_on.get("e_new_walk_swing", 0)) >= ROUNDS * 5, "flag on: the new rig swings over the walk (%d frames)" % int(st_on.get("e_new_walk_swing", 0)))
	_check(int(st_on.get("f_new_shoot", 0)) >= ROUNDS * 5 and int(st_on.get("f_new_ik", 0)) == 0,
		"flag on: the gunner plays shoot (%d frames) and the new rig's arm gets no IK (%d frames)" % [int(st_on.get("f_new_shoot", 0)), int(st_on.get("f_new_ik", 0))])
	_check(float(st_on.get("f_pic_max", 0.0)) <= 2.0, "flag on: the pistol's picture IS the gameplay pistol, every frame (up to %.3f px apart)" % float(st_on.get("f_pic_max", 0.0)))
	_check(_count(g_off, "EQUIP") == 1 and _count(g_off, "UNEQUIP") == 1 and _count_has(g_off, "EQUIP A %s attacking=true" % NO_PACK) == 1
		and _count_has(g_off, "UNEQUIP A back attacking=true") == 1,
		"the backpack goes on and comes off in the middle of an attack")

	var d_control: int = _diff("off", g_off, "off2", g_off2)
	_check(d_control == 0, "control: flag off twice gives the same character log (%d lines differ)" % d_control)
	var dw_control: int = _diff("off", w_off, "off2", w_off2)
	_check(dw_control == 0, "control: flag off twice gives the same weapon log (%d lines differ)" % dw_control)
	var d_ab: int = _diff("off", g_off, "on", g_on)
	_check(d_ab == 0, "A/B: flag on gives the identical CHARACTER log: melee resolutions and hits (MeleeReach), damage, health, hit-area arm frames, shot frames, the walker's every frame (%d lines differ)" % d_ab)
	_weapon_report("off", w_off, "on", w_on)
	_golden(g_on, w_on)

	var worst: float = 0.0
	var total: float = 0.0
	for l: String in pic:
		worst = maxf(worst, float(l))
		total += float(l)
	var mean: float = total / float(maxi(pic.size(), 1))
	print("INFO picture (flag on): drawn weapon tip to gameplay tip at the hit frames, n=%d mean=%.3f max=%.3f px" % [pic.size(), mean, worst])
	_check(pic.size() > 0 and worst <= 2.0, "Option A: the drawn weapon IS the gameplay weapon at the hit frames (max %.3f px apart)" % worst)
	await _cost()
	if OS.get_cmdline_user_args().has("--dump"):
		for l: String in g_on:
			print("    on  | " + l)
		for l: String in g_off:
			print("    off | " + l)
		for l: String in g_off2:
			print("    of2 | " + l)
	_finish(was)


## The fight three more times, off / on / off, with the global RNG seeded ONCE per
## fight and the frames paced by the wall clock (see THE RNG at the top).
func _paced_fights() -> void:
	var t0: int = Time.get_ticks_msec()
	var off1: Array = await _fight(false, true)
	var on1: Array = await _fight(true, true)
	var off2: Array = await _fight(false, true)
	var g_off: PackedStringArray = off1[0]
	var g_on: PackedStringArray = on1[0]
	var g_off2: PackedStringArray = off2[0]
	print("INFO paced fights (RNG seeded once per fight, %d ms sleep a frame; %.1f s): off lines=%d melee hits=%d object hits=%d shots=%d | on lines=%d | off2 lines=%d" % [
		PACE_MSEC, float(Time.get_ticks_msec() - t0) / 1000.0, g_off.size(), _count(g_off, "HIT"), _count(off1[5] as PackedStringArray, "OBJ"), _count(g_off, "SHOT"), g_on.size(), g_off2.size()])
	_check(int(on1[2]) == FIGHTERS.size(), "paced: all %d fighters drew the new rig in the ON run (got %d)" % [FIGHTERS.size(), int(on1[2])])
	_check(_count(g_off, "HIT") >= ROUNDS and _count(g_off, "STEP") >= 300, "paced: the fight is fought (%d melee hits, %d frames)" % [_count(g_off, "HIT"), _count(g_off, "STEP")])
	var w_off: PackedStringArray = off1[5]
	var w_on: PackedStringArray = on1[5]
	var w_off2: PackedStringArray = off2[5]
	var d_control: int = _diff("off", g_off, "off2", g_off2)
	_check(d_control == 0, "paced control: flag off twice, RNG seeded once, gives the same character log (%d lines differ)" % d_control)
	var dw_control: int = _diff("off", w_off, "off2", w_off2)
	_check(dw_control == 0, "paced control: and the same weapon log (%d lines differ)" % dw_control)
	var d_ab: int = _diff("off", g_off, "on", g_on)
	_check(d_ab == 0, "paced A/B: flag on, RNG seeded once, gives the identical character log: rig2 draws nothing from the global RNG (%d lines differ)" % d_ab)
	_weapon_report("paced off", w_off, "paced on", w_on)


func _finish(was: bool) -> void:
	Rig2Bridge.force_enabled = was
	if _failures == 0:
		print("PASS rig2_ab_fight_test checks=%d" % _checks)
	else:
		print("FAIL rig2_ab_fight_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
