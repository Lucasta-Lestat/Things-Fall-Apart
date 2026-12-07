# res://tests/rig2_ab_fight_test.gd
#
# Gameplay-identity guard for the rig2 switch (docs/rig2_in_game_testing.md 0.2, 0.4;
# docs/design/rig2_animation.md 8, 10). The same seeded, scripted fight is run three
# times in one process: flag OFF, flag ON, flag OFF again. Fresh characters and the
# same seed each time. With the flag on ONLY THE PICTURE may differ, so the whole
# log below must be IDENTICAL off / on / off:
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
#   equipment    one fighter puts on a helm the new rig has no pack for in the middle
#                of an attack (the picture flips to the old rig mid-swing) and takes
#                it off in the middle of a later one
#
#   PICTURE log (flag on, reported): how far the DRAWN weapon tip is from the
#   gameplay tip. It must not be zero: the picture really is on the new rig's hand.
#
# The stage is the one the melee_* guards use: this node is the "game" (group and
# current_scene) and stands in for the combat manager. resolve_melee_swing below is a
# copy of Game.resolve_melee_swing's target loop; damage is weapon.damage x
# DAMAGE_SCALE straight into take_damage (no attacker mods, no penetration, no procs:
# those never read a rig). process_object_hit and spawn_projectile only log.
#
# Then one character checks the wiring (gameplay holder on the old rig's grip, the
# weapon's sprite on the new rig's hand at z 15 under the fist, stand-by and corpse
# bridges not processing, arm IK only where the new rig has no clip, rebuilds), and
# the cost of the hidden old rig is timed (INFO only).
#
# Frame timing must be the same in every run, so the test needs `--fixed-fps 60`.
# Started without it, it re-runs itself headless with it and relays the result.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_ab_fight_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const CHILD_ARG: String = "--ab-child"
const SEED: int = 20261206
const ROUNDS: int = 6
## Weapon damage is scaled down in this test's stub so the first death comes late.
const DAMAGE_SCALE: float = 0.3
## [name, template, overrides, weapon, position, facing]
const FIGHTERS: Array = [
	["A", "default_human", {"race": "human", "gender": "male"}, "longsword", Vector2(0, 0), 0.0],
	["B", "default_human", {"race": "orc", "gender": "male"}, "spear", Vector2(0, -78), PI],
	["C", "default_human", {"race": "dwarf", "gender": "male"}, "dagger", Vector2(52, -6), -PI * 0.5],
	["D", "default_human", {"race": "human", "gender": "male"}, "shortbow", Vector2(0, 190), 0.0],
]
## The archer's aim: a little off its facing, so the shot's direction is worked out
## from the weapon tip (ProceduralCharacter._fire_ranged_async).
const BOW_AIM: Vector2 = Vector2(18, -40)
const HELM: String = "full_face_helmet"     # an item with no rig2 pack
## Peg grid: spacing, radius, the cells it spans, and how close to a fighter's feet
## a peg may stand.
const PEG_STEP: float = 12.0
const PEG_RADIUS: float = 3.0
const PEG_CELLS: Rect2i = Rect2i(-11, -15, 24, 25)
const PEG_CLEAR: float = 20.0
const PEG_KEEP_OUT: Array[Vector2] = [Vector2(0, 0), Vector2(0, -78), Vector2(52, -6), Vector2(24, -74), Vector2(0, 190)]

var _failures: int = 0
var _checks: int = 0
var _log: PackedStringArray = PackedStringArray()       # gameplay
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
	_log.append_array(_obj_buf)
	_obj_buf = PackedStringArray()


## What Game.spawn_projectile is given, and the origin it reads.
func spawn_projectile(shooter: ProceduralCharacter, direction: Vector2, weapon: WeaponShape) -> Node2D:
	_log.append("f=%d SHOT %s origin=%s dir=(%.4f,%.4f) weapon=%s" % [_frame(), str(_names[shooter.get_instance_id()]),
		_v(shooter.get_weapon_tip_world_position()), direction.x, direction.y, weapon.id])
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
	_log.append("f=%d TIP %s %s" % [_frame(), str(_names[a.get_instance_id()]), _v(a.to_local(tip))])
	if a._rig2_on:
		_pic_log.append("%.3f" % tip.distance_to(_drawn(a, tip)))


## Where the PICTURE of a point of the main-hand weapon is: the same point with the
## weapon holder moved onto the new rig's hand (Rig2Bridge.draw_weapons).
func _drawn(c: ProceduralCharacter, world_point: Vector2) -> Vector2:
	var holder: Node2D = c.main_hand_holder
	return c._rig2.drawn_holder_xform("r", holder.global_scale) * (holder.global_transform.affine_inverse() * world_point)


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
	# The global RNG is shared with every autoload; re-seeding it each frame keeps
	# the fight's own rolls (bleed chance, saves) the same from run to run.
	seed(SEED + _frame())
	_flush_obj()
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
		for c: ProceduralCharacter in _chars:
			if is_instance_valid(c):
				row += " %s %s rot=%.2f hp=%d tip=%s" % [str(_names[c.get_instance_id()]), _v(c.global_position), c.rotation,
					int(c.current_health), _v(c.get_weapon_tip_world_position())]
		_log.append(row)
	for i: int in _chars.size():
		for j: int in range(i + 1, _chars.size()):
			if is_instance_valid(_chars[i]) and is_instance_valid(_chars[j]) and _clash(_chars[i], _chars[j]):
				_log.append("f=%d CLASH %s %s" % [_frame(),
					str(_names[_chars[i].get_instance_id()]), str(_names[_chars[j].get_instance_id()])])


func _all_idle() -> bool:
	for c: ProceduralCharacter in _chars:
		if is_instance_valid(c) and c.attack_animator.is_attacking:
			return false
	return true


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


## One whole fight. Returns [gameplay log, picture log, how many fighters drew rig2,
## how many different pegs were struck].
func _fight(rig2: bool) -> Array:
	Rig2Bridge.force_enabled = rig2
	_log = PackedStringArray()
	_pic_log = PackedStringArray()
	_peg_hits.clear()
	_obj_buf = PackedStringArray()
	_chars.clear()
	_names.clear()
	_armed.clear()
	_hit_this_swing.clear()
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
				_check(c._rig_grip_r != null and c.character_rig.is_ancestor_of(c._rig_grip_r),
					"%s: the gameplay holder still follows the OLD rig's grip" % nm)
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
	var helm: Dictionary = ItemDatabase.get_item_data(HELM)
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
			_log.append("f=%d EQUIP A %s attacking=%s" % [_frame(), HELM, str(a.attack_animator.is_attacking)])
		elif r == 4 and a.is_alive():
			a.unequip_slot(EquipmentShape.EquipmentSlot.HEAD)
			_log.append("f=%d UNEQUIP A head attacking=%s" % [_frame(), str(a.attack_animator.is_attacking)])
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
		await _wait(2)
		if d.is_alive():
			d.attack("Main", BOW_AIM, null)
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
	var out: Array = [_log.duplicate(), _pic_log.duplicate(), on_count, _peg_hits.size()]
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


## The gameplay holder is where the flag-off code puts it: on the OLD rig's grip,
## pushed out by _held_item_clearance, turned 90 degrees, at the old z.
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


## The host's touch points, one character: gameplay holder and picture, fallback and
## return on an item with no pack, arm IK, rebuild, flag off and on again at run
## time, death.
func _wiring() -> void:
	Rig2Bridge.force_enabled = true
	var c: ProceduralCharacter = await _spawn(FIGHTERS[0])
	_names[c.get_instance_id()] = "W"
	await _wait(3)
	var bridge: Rig2Bridge = c._rig2
	_check(c._rig2_on and bridge.visible and not c.character_rig.visible, "wiring: new rig shown, old hidden")
	_check(bridge.is_active() and bridge.is_processing(), "wiring: the bridge that is the picture processes")
	# the old rig keeps animating while hidden: gameplay reads its grips
	var ap: AnimationPlayer = c.character_rig.get_node_or_null("AnimationPlayer") as AnimationPlayer
	_check(c.character_rig.process_mode == Node.PROCESS_MODE_INHERIT and c.character_rig.can_process(), "wiring: the hidden old rig still processes")
	_check(ap != null and ap.is_playing(), "wiring: the hidden old rig's clip is playing")
	var grip_before: Vector2 = c.to_local(c._rig_grip_r.global_position)
	var moved: float = 0.0
	for i: int in 40:
		await get_tree().process_frame
		moved = maxf(moved, c.to_local(c._rig_grip_r.global_position).distance_to(grip_before))
	_check(moved > 0.01, "wiring: the hidden old rig's grip moves with its idle clip (%.3f px)" % moved)
	_check_gameplay_holder(c, "wiring")
	# the picture: the weapon's own sprite, moved onto the new rig's hand
	var anchor: Node2D = bridge.grip_anchor("r")
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	var holder: Node2D = c.main_hand_holder
	var drawn: Transform2D = bridge.drawn_holder_xform("r", holder.global_scale)
	_check(drawn.origin.distance_to(anchor.global_position) < 0.001 and absf(angle_difference(drawn.get_rotation(), anchor.global_rotation + PI / 2.0)) < 0.0001,
		"wiring: the drawn holder is the rig2 anchor turned 90 degrees")
	var shown: Transform2D = w.sprite.get_global_transform()
	bridge.release_weapons()
	var rest: Transform2D = w.sprite.transform
	var rest_z: int = w.sprite.z_index
	w._update_sprite_transform()
	_check(w.sprite.transform == rest and w.sprite.skew == 0.0 and rest_z == 0, "wiring: release_weapons puts the sprite back exactly as the WeaponShape lays it")
	var want: Transform2D = drawn * w.transform * rest
	_check(shown.origin.distance_to(want.origin) < 0.01 and shown.x.distance_to(want.x) < 0.001 and shown.y.distance_to(want.y) < 0.001,
		"wiring: the weapon's sprite is drawn as if its holder sat on the rig2 anchor (%.3f px off)" % shown.origin.distance_to(want.origin))
	var apart: float = shown.origin.distance_to((holder.global_transform * w.transform * rest).origin)
	_check(apart > 1.0, "wiring: that is somewhere else than the gameplay weapon (%.2f px apart)" % apart)
	_check(w.global_transform == holder.global_transform * w.transform and w.get_parent() == holder,
		"wiring: the WeaponShape and its hit area stay in the gameplay holder")
	await _wait(2)
	_check(w.sprite.transform != rest, "wiring: the next frame draws the weapon on the new hand again")
	# z: the holder z of the picture is the literal 18, so the weapon (at -3) draws at 15, under the fist
	_check(Rig2Bridge.HOLDER_Z == 18 and bridge.holder_z() == 18, "wiring: the drawn holder z is 18 (got %d)" % bridge.holder_z())
	var weapon_z: int = _z_under(w.sprite, c)
	var fist: Node = bridge.rig().find_child("Fist_r", true, false)
	_check(fist != null, "wiring: the sword hand has a fist")
	var fist_z: int = _z_under(fist, c) if fist != null else -999
	_check(weapon_z == 15, "wiring: the weapon's picture draws at z 15 (got %d)" % weapon_z)
	_check(weapon_z < fist_z, "wiring: the weapon draws below the fist (weapon %d, fist %d)" % [weapon_z, fist_z])
	_check(18 < fist_z + 3, "wiring: holder z 18 is below the fist z + 3 (fist %d)" % fist_z)
	# facing away: the gameplay holder drops to the back z, the picture stays at 15
	c.rotation = 0.0
	c.target_rotation = 0.0
	await _wait(2)
	var z_front: int = holder.z_index
	c.rotation = PI
	c.target_rotation = PI
	await _wait(2)
	_check(holder.z_index != z_front, "wiring: the gameplay holder's z flips with the facing (%d / %d)" % [z_front, holder.z_index])
	_check(_z_under(w.sprite, c) == 15, "wiring: the picture stays at z 15 at the other facing (got %d)" % _z_under(w.sprite, c))
	_check_gameplay_holder(c, "wiring, facing south")
	c.rotation = 0.0
	c.target_rotation = 0.0
	await _wait(2)
	# arm IK: forwarded for a cast, not for an attack the new rig has a clip for
	c.attack("Main", c.global_position + Vector2(0, -80), null)
	await _wait(3)
	_check(c.attack_animator.is_attacking and bridge.attack_clip(c) == "swing_right", "wiring: mid-attack the new rig's clip is swing_right ('%s')" % bridge.attack_clip(c))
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
	# an item with no pack: the old rig is shown, the bridge stands by
	var helm: Dictionary = ItemDatabase.get_item_data(HELM)
	_check(not helm.is_empty() and Rig2Bridge.rig_item_id(helm) == "", "wiring: %s is an item with no rig2 pack" % HELM)
	c.equip_equipment(helm.duplicate(true))
	await _wait(4)
	_check(not c._rig2_on and not bridge.visible and c.character_rig.visible,
		"wiring: an item with no pack shows the old rig (unsupported=%s)" % str(bridge.unsupported()))
	_check(not bridge.is_active() and not bridge.is_processing(), "wiring: the stand-by bridge does not process")
	var posed: int = bridge.animator().updates
	await _wait(10)
	_check(bridge.animator().updates == posed, "wiring: the stand-by bridge poses nothing (%d poses in 10 frames)" % (bridge.animator().updates - posed))
	_check(w.sprite.transform == rest and w.sprite.z_index == 0, "wiring: on stand-by the weapon's sprite is back in the gameplay holder")
	_check_gameplay_holder(c, "wiring, old rig shown")
	c.unequip_slot(EquipmentShape.EquipmentSlot.HEAD)
	await _wait(4)
	_check(c._rig2_on and bridge.visible and not c.character_rig.visible, "wiring: taking it off brings the new rig back")
	_check(bridge.is_processing() and w.sprite.transform != rest, "wiring: and the bridge processes and draws the weapon again")
	# a weapon swap hands the outgoing weapon its sprite back at once
	c.inventory.unequip_hand("Main")
	_check(w.sprite.transform == rest and w.sprite.z_index == 0, "wiring: a weapon leaving the hand has its own sprite transform back at once")
	await _wait(2)
	c.inventory.equip_item(w, "Main")
	await _wait(3)
	_check(c.current_main_hand_item == w and w.sprite.transform != rest, "wiring: drawn on the new hand again when it is back")
	# rebuilds leave exactly one bridge and never touch the old grips
	c.rebuild_visuals()
	_check(c._rig_grip_r != null and c.character_rig.is_ancestor_of(c._rig_grip_r), "wiring: straight after a rebuild the grips are the new old-rig's (not nulled)")
	await _wait(2)
	c.rebuild_visuals()
	await _wait(3)
	_check(_bridges(c) == 1 and c._rig2_on, "wiring: two rebuilds leave one bridge (%d)" % _bridges(c))
	_check(c.character_rig != null and not c.character_rig.visible, "wiring: old rig hidden after the rebuilds")
	_check_gameplay_holder(c, "wiring, after rebuilds")
	# flag off at run time: the next rebuild is the plain old rig
	Rig2Bridge.force_enabled = false
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2 == null and not c._rig2_on and _bridges(c) == 0, "wiring: flag off + rebuild leaves no bridge")
	_check(c.character_rig != null and c.character_rig.visible, "wiring: flag off + rebuild shows the old rig")
	_check(w.sprite.transform == rest and w.sprite.z_index == 0, "wiring: flag off + rebuild leaves the weapon's sprite as the WeaponShape lays it")
	_check_gameplay_holder(c, "wiring, flag off")
	Rig2Bridge.force_enabled = true
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2_on, "wiring: flag on + rebuild shows the new rig again")
	bridge = c._rig2
	# death hides both rigs and stops the bridge
	c.take_damage({"slashing": 9999.0}, Vector2.ZERO, null)
	await _wait(3)
	_check(not c.is_alive(), "wiring: the character died")
	_check(not bridge.visible and not c.character_rig.visible, "wiring: death hides both rigs")
	_check(not bridge.is_processing(), "wiring: a corpse's bridge does not process")
	posed = bridge.animator().updates
	await _wait(10)
	_check(bridge.animator().updates == posed, "wiring: a corpse's bridge poses nothing")
	if is_instance_valid(w) and w.sprite != null:
		_check(w.sprite.transform == rest and w.sprite.z_index == 0, "wiring: a corpse's weapon has its own sprite transform")
	c.queue_free()
	await _wait(3)


## What the hidden old rig costs: wall time of a frame with N standing characters,
## flag off, flag on, and flag on with the old rigs' processing switched off (the
## previous wiring; gameplay then reads frozen grips, so it is only a yardstick).
func _cost() -> void:
	const N: int = 12
	const FRAMES: int = 240
	var res: Dictionary = {}
	for mode: String in ["off", "on", "on_frozen"]:
		Rig2Bridge.force_enabled = mode != "off"
		var cs: Array[ProceduralCharacter] = []
		for i: int in N:
			var row: Array = FIGHTERS[0].duplicate()
			row[4] = Vector2(400 + 60 * (i % 4), 400 + 70 * int(i / 4.0))
			cs.append(await _spawn(row))
		if mode == "on_frozen":
			for c: ProceduralCharacter in cs:
				c.character_rig.process_mode = Node.PROCESS_MODE_DISABLED
		await _wait(20)
		var t0: int = Time.get_ticks_usec()
		await _wait(FRAMES)
		res[mode] = float(Time.get_ticks_usec() - t0) / float(FRAMES) / float(N)
		for c: ProceduralCharacter in cs:
			c.queue_free()
		await _wait(5)
	print("INFO cost, %d standing characters, us per character per frame (headless, no drawing): flag off %.1f | flag on %.1f | flag on with the old rig frozen %.1f" % [
		N, float(res["off"]), float(res["on"]), float(res["on_frozen"])])
	print("INFO cost of keeping the old rig posing under the new one: %.1f us per character per frame" % (float(res["on"]) - float(res["on_frozen"])))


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


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_ab_fight_test.tscn", "--", CHILD_ARG])
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("\n"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "=== rig2", "INFO", "ROW", "line ", "off ", "off2 ", "on "]:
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
	var off1: Array = await _fight(false)
	var on1: Array = await _fight(true)
	var off2: Array = await _fight(false)
	await _wiring()
	var g_off: PackedStringArray = off1[0]
	var g_on: PackedStringArray = on1[0]
	var g_off2: PackedStringArray = off2[0]
	var pic: PackedStringArray = on1[1]

	print("INFO gameplay log: %d lines (melee hits=%d resolves=%d hit frames=%d finished=%d | object hits=%d on %d pegs of %d | shots=%d | tips=%d | clash frames=%d)" % [
		g_off.size(), _count(g_off, "HIT"), _count(g_off, "RESOLVE"), _count(g_off, "HITFRAME"), _count(g_off, "FINISHED"),
		_count(g_off, "OBJ"), int(off1[3]), _pegs.size(), _count(g_off, "SHOT"), _count(g_off, "TIP"), _count(g_off, "CLASH")])
	for run: Array in [["off", g_off, off1], ["on", g_on, on1], ["off2", g_off2, off2]]:
		var lg: PackedStringArray = run[1]
		var stats: Array = run[2]
		print("INFO   %-4s lines=%d melee hits=%d object hits=%d pegs=%d (structures=%d items=%d) shots=%d clash=%d" % [str(run[0]), lg.size(),
			_count(lg, "HIT"), _count(lg, "OBJ"), int(stats[3]), _count_has(lg, "->S_"), _count_has(lg, "->I_"), _count(lg, "SHOT"), _count(lg, "CLASH")])
	_check(int(on1[2]) == FIGHTERS.size(), "all %d fighters drew the new rig in the ON run (got %d)" % [FIGHTERS.size(), int(on1[2])])
	_check(_count(g_off, "HIT") >= ROUNDS, "the fight lands hits (%d)" % _count(g_off, "HIT"))
	var deaths: int = 0
	for l: String in g_off:
		if l.begins_with("FINAL") and l.ends_with("alive=false"):
			deaths += 1
	_check(deaths >= 1, "somebody dies during the fight (%d)" % deaths)
	_check(_count(g_off, "HITFRAME") >= ROUNDS * 2, "hit frames fire (%d)" % _count(g_off, "HITFRAME"))
	_check(_count_has(g_off, "->S_") >= 20 and _count_has(g_off, "->I_") >= 20,
		"the blades' hit areas strike STRUCTURES and ITEMS pegs (%d and %d)" % [_count_has(g_off, "->S_"), _count_has(g_off, "->I_")])
	_check(_count(g_off, "SHOT") >= 1, "the bow shoots (%d)" % _count(g_off, "SHOT"))
	_check(_count(g_off, "EQUIP") == 1 and _count(g_off, "UNEQUIP") == 1 and _count_has(g_off, "attacking=true") == 2,
		"the helm goes on and comes off in the middle of an attack")

	var d_control: int = _diff("off", g_off, "off2", g_off2)
	_check(d_control == 0, "control: flag off twice gives the same gameplay log (%d lines differ)" % d_control)
	var d_ab: int = _diff("off", g_off, "on", g_on)
	_check(d_ab == 0, "A/B: flag on gives the identical gameplay log, object hits, shots, tips and clash included (%d lines differ)" % d_ab)

	var worst: float = 0.0
	var total: float = 0.0
	for l: String in pic:
		worst = maxf(worst, float(l))
		total += float(l)
	var mean: float = total / float(maxi(pic.size(), 1))
	print("INFO picture (flag on): drawn weapon tip to gameplay tip at the hit frames, n=%d mean=%.2f max=%.2f px" % [pic.size(), mean, worst])
	_check(pic.size() > 0 and mean > 1.0, "the picture is not the gameplay weapon: the drawn tip is on the new rig's hand (mean %.2f px away)" % mean)
	await _cost()
	Rig2Bridge.force_enabled = was
	if OS.get_cmdline_user_args().has("--dump"):
		for l: String in g_on:
			print("    on  | " + l)
		for l: String in g_off:
			print("    off | " + l)
		for l: String in g_off2:
			print("    of2 | " + l)

	if _failures == 0:
		print("PASS rig2_ab_fight_test checks=%d" % _checks)
	else:
		print("FAIL rig2_ab_fight_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
