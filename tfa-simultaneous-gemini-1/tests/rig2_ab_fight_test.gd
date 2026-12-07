# res://tests/rig2_ab_fight_test.gd
#
# Gameplay-identity guard for the rig2 switch (docs/design/rig2_animation.md 8, 10;
# package M1-H). The same seeded, scripted melee fight is run three times in one
# process: flag OFF, flag ON, flag OFF again. Fresh characters and the same seed
# each time.
#
#   GAMEPLAY log (must be IDENTICAL off / on / off): attack_started, attack_hit_frame
#   and attack_finished with their frame index, every melee resolution (who hit
#   whom, contact point, limb, damage, health after), the frames each blade's hit
#   area arms and disarms, and every fighter's position and facing, to 0.01.
#
#   RIG-DEPENDENT log (reported, never asserted): the weapon tip at each hit frame
#   and the blade-clash sample (a copy of Game.check_weapon_weapon_collision, which
#   nothing calls in the game today). Both read the weapon holders, which follow the
#   drawn hand, so they are EXPECTED to differ between rigs. The second OFF run shows how much of that is noise.
#
# The stage is the one the melee_* guards use: this node is the "game" (group and
# current_scene) and stubs the combat manager. resolve_melee_swing below is a copy
# of Game.resolve_melee_swing's target loop; damage is weapon.damage x DAMAGE_SCALE straight into
# take_damage (no attacker mods, no penetration, no procs: those never read a rig).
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
]

var _failures: int = 0
var _checks: int = 0
var _log: PackedStringArray = PackedStringArray()       # gameplay
var _rig_log: PackedStringArray = PackedStringArray()   # rig-dependent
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


func process_object_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v2: Variant) -> void:
	pass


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
	# rig-dependent: where the drawn tip is once the holders have followed the hand
	_tip_later.call_deferred(a)


func _tip_later(a: ProceduralCharacter) -> void:
	if is_instance_valid(a):
		_rig_log.append("f=%d TIP %s %s" % [_frame(), str(_names[a.get_instance_id()]),
			_v(a.to_local(a.get_weapon_tip_world_position()))])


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
	c.inventory.equip_weapon_from_data(data.duplicate(true), "Main")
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
				row += " %s %s rot=%.2f hp=%d" % [str(_names[c.get_instance_id()]), _v(c.global_position), c.rotation, int(c.current_health)]
		_log.append(row)
	for i: int in _chars.size():
		for j: int in range(i + 1, _chars.size()):
			if is_instance_valid(_chars[i]) and is_instance_valid(_chars[j]) and _clash(_chars[i], _chars[j]):
				_rig_log.append("f=%d CLASH %s %s" % [_frame(),
					str(_names[_chars[i].get_instance_id()]), str(_names[_chars[j].get_instance_id()])])


func _all_idle() -> bool:
	for c: ProceduralCharacter in _chars:
		if is_instance_valid(c) and c.attack_animator.is_attacking:
			return false
	return true


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


## One whole fight. Returns [gameplay log, rig log, how many fighters drew rig2].
func _fight(rig2: bool) -> Array:
	Rig2Bridge.force_enabled = rig2
	_log = PackedStringArray()
	_rig_log = PackedStringArray()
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
				_check(c._rig_grip_r == c._rig2.grip_anchor("r"), "%s: main holder follows the rig2 anchor" % nm)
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
		await _wait(7)
		if b.is_alive():
			b.attack("Main", a.global_position, a)
		await _wait(6)
		if c3.is_alive():
			c3.attack("Main", a.global_position, a)
		var guard: int = 0
		while not _all_idle() and guard < 400:
			await get_tree().process_frame
			guard += 1
		_check(guard < 400, "round %d ends" % r)
		await _wait(12)
	_log.append("f=%d END" % _frame())
	for c: ProceduralCharacter in _chars:
		var conds: Array = c.condition_manager.conditions.keys() if c.condition_manager != null else []
		conds.sort()
		_log.append("FINAL %s pos=%s rot=%.2f hp=%.2f conditions=%s alive=%s" % [str(_names[c.get_instance_id()]),
			_v(c.global_position), c.rotation, float(c.current_health), str(conds), str(c.is_alive())])
	_running = false
	var out: Array = [_log.duplicate(), _rig_log.duplicate(), on_count]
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


## The host's three touch points, one character: fallback and return on an item with
## no pack, rebuild, flag off and on again at run time, death.
func _wiring() -> void:
	Rig2Bridge.force_enabled = true
	var c: ProceduralCharacter = await _spawn(FIGHTERS[0])
	_names[c.get_instance_id()] = "W"
	await _wait(3)
	_check(c._rig2_on and c._rig2.visible and not c.character_rig.visible, "wiring: new rig shown, old hidden")
	var anchor: Node2D = c._rig2.grip_anchor("r")
	_check(c.main_hand_holder.global_position.distance_to(anchor.global_position) < 0.5,
		"wiring: the main holder sits on the rig2 anchor (%.2f px)" % c.main_hand_holder.global_position.distance_to(anchor.global_position))
	_check(absf(angle_difference(c.main_hand_holder.global_rotation, anchor.global_rotation + PI / 2.0)) < 0.001,
		"wiring: the holder is turned to the anchor + 90 degrees")
	_check(c.main_hand_holder.z_index == Rig2Bridge.HOLDER_Z, "wiring: holder z is %d (got %d)" % [Rig2Bridge.HOLDER_Z, c.main_hand_holder.z_index])
	_check(c._rig_finger_reach == 0.0, "wiring: no outward push under the new rig")
	# an item with no pack: back to the old rig, with its own grips and push
	var helm: Dictionary = ItemDatabase.get_item_data("full_face_helmet")
	_check(not helm.is_empty() and Rig2Bridge.rig_item_id(helm) == "", "wiring: full_face_helmet is an item with no rig2 pack")
	c.equip_equipment(helm.duplicate(true))
	await _wait(4)
	_check(not c._rig2_on and not c._rig2.visible and c.character_rig.visible,
		"wiring: an item with no pack shows the old rig (unsupported=%s)" % str(c._rig2.unsupported()))
	_check(c._rig_grip_r != anchor and c._rig_grip_r != null and c.character_rig.is_ancestor_of(c._rig_grip_r),
		"wiring: the holders are back on the old rig's grips")
	_check(c._rig_finger_reach > 0.0, "wiring: the old outward push is back")
	_check(c.character_rig.process_mode == Node.PROCESS_MODE_INHERIT, "wiring: the old rig animates again")
	c.unequip_slot(EquipmentShape.EquipmentSlot.HEAD)
	await _wait(4)
	_check(c._rig2_on and c._rig2.visible and not c.character_rig.visible, "wiring: taking it off brings the new rig back")
	# rebuilds leave exactly one bridge
	c.rebuild_visuals()
	await _wait(2)
	c.rebuild_visuals()
	await _wait(3)
	_check(_bridges(c) == 1 and c._rig2_on, "wiring: two rebuilds leave one bridge (%d)" % _bridges(c))
	_check(c.character_rig != null and not c.character_rig.visible, "wiring: old rig hidden after the rebuilds")
	# flag off at run time: the next rebuild is the plain old rig
	Rig2Bridge.force_enabled = false
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2 == null and not c._rig2_on and _bridges(c) == 0, "wiring: flag off + rebuild leaves no bridge")
	_check(c.character_rig != null and c.character_rig.visible, "wiring: flag off + rebuild shows the old rig")
	_check(c._rig_grip_r != null and c.character_rig.is_ancestor_of(c._rig_grip_r), "wiring: flag off + rebuild uses the old grips")
	Rig2Bridge.force_enabled = true
	c.rebuild_visuals()
	await _wait(3)
	_check(c._rig2_on, "wiring: flag on + rebuild shows the new rig again")
	# death hides both rigs
	c.take_damage({"slashing": 9999.0}, Vector2.ZERO, null)
	await _wait(3)
	_check(not c.is_alive(), "wiring: the character died")
	_check(not c._rig2.visible and not c.character_rig.visible, "wiring: death hides both rigs")
	c.queue_free()
	await _wait(3)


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


func _tip_delta(a: PackedStringArray, b: PackedStringArray) -> String:
	# the TIP rows of two runs, paired in order: largest and mean distance
	var ta: Array[Vector2] = _tips(a)
	var tb: Array[Vector2] = _tips(b)
	var n: int = mini(ta.size(), tb.size())
	if n == 0:
		return "no tips"
	var worst: float = 0.0
	var total: float = 0.0
	for i: int in n:
		var d: float = ta[i].distance_to(tb[i])
		worst = maxf(worst, d)
		total += d
	return "n=%d mean=%.2f max=%.2f px" % [n, total / float(n), worst]


func _tips(log: PackedStringArray) -> Array[Vector2]:
	var out: Array[Vector2] = []
	for l: String in log:
		if l.contains(" TIP "):
			var inner: String = l.substr(l.find("(") + 1).trim_suffix(")")
			var parts: PackedStringArray = inner.split(",")
			out.append(Vector2(float(parts[0]), float(parts[1])))
	return out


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

	print("=== rig2 A/B fight: off, on, off (seed %d, %d rounds, 3 fighters) ===" % [SEED, ROUNDS])
	var off1: Array = await _fight(false)
	var on1: Array = await _fight(true)
	var off2: Array = await _fight(false)
	await _wiring()
	Rig2Bridge.force_enabled = was
	var g_off: PackedStringArray = off1[0]
	var g_on: PackedStringArray = on1[0]
	var g_off2: PackedStringArray = off2[0]
	var r_off: PackedStringArray = off1[1]
	var r_on: PackedStringArray = on1[1]
	var r_off2: PackedStringArray = off2[1]

	print("INFO gameplay log: %d lines (hits=%d resolves=%d hit frames=%d finished=%d)" % [g_off.size(),
		_count(g_off, "HIT"), _count(g_off, "RESOLVE"), _count(g_off, "HITFRAME"), _count(g_off, "FINISHED")])
	_check(int(on1[2]) == FIGHTERS.size(), "all %d fighters drew the new rig in the ON run (got %d)" % [FIGHTERS.size(), int(on1[2])])
	_check(_count(g_off, "HIT") >= ROUNDS, "the fight lands hits (%d)" % _count(g_off, "HIT"))
	var deaths: int = 0
	for l: String in g_off:
		if l.begins_with("FINAL") and l.ends_with("alive=false"):
			deaths += 1
	_check(deaths >= 1, "somebody dies during the fight (%d)" % deaths)
	_check(_count(g_off, "HITFRAME") >= ROUNDS * 2, "hit frames fire (%d)" % _count(g_off, "HITFRAME"))

	var d_control: int = _diff("off", g_off, "off2", g_off2)
	_check(d_control == 0, "control: flag off twice gives the same gameplay log (%d lines differ)" % d_control)
	var d_ab: int = _diff("off", g_off, "on", g_on)
	_check(d_ab == 0, "A/B: flag on gives the identical gameplay log (%d lines differ)" % d_ab)

	print("INFO rig-dependent (not asserted): weapon tip at the hit frame, character space")
	print("INFO   off vs on   %s" % _tip_delta(r_off, r_on))
	print("INFO   off vs off2 %s" % _tip_delta(r_off, r_off2))
	print("INFO rig-dependent (not asserted): blade-clash sample frames off=%d on=%d off2=%d" % [
		_count(r_off, "CLASH"), _count(r_on, "CLASH"), _count(r_off2, "CLASH")])
	if OS.get_cmdline_user_args().has("--dump"):
		for l: String in g_on:
			print("    on  | " + l)
		for l: String in g_off:
			print("    off | " + l)
		for l: String in g_off2:
			print("    of2 | " + l)
		for l: String in r_off:
			print("    off rig | " + l)
		for l: String in r_on:
			print("    on  rig | " + l)

	if _failures == 0:
		print("PASS rig2_ab_fight_test checks=%d" % _checks)
	else:
		print("FAIL rig2_ab_fight_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
