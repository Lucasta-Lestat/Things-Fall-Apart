# res://tests/rig2_flag_off_test.gd
#
# With the rig2 flag OFF no script under Characters/rig2 is loaded
# (docs/rig2_in_game_testing.md 0.2: "nothing here names a rig2 class"), so an error
# in one of them cannot break a character. ProceduralCharacter reads the flag itself
# (_rig2_enabled) and load()s Characters/rig2/rig2_bridge.gd by path only when it is on.
#
# THIS FILE NAMES NO rig2 CLASS EITHER (not Rig2Bridge, not RigCharacter, ...): naming
# one would load its script when this test is compiled and the test would prove
# nothing. The test switch is therefore set through Engine meta "rig2_force_enabled",
# the place ProceduralCharacter._rig2_enabled reads it.
#
#  1. FLAG OFF  a real ProceduralCharacter is built by the character database, given a
#               sword, idles, swings, thrusts with an off-hand dagger, fires a pistol, casts a timed spell (oil_well; the cast's rig2
#               ownership flag _rig2_cast_owned stays false), has its visuals rebuilt,
#               puts a backpack on and dies. After every step: ResourceLoader.has_cached() is false for all
#               rig2 scripts (every .gd file found in Characters/rig2, at least 8),
#               and the character has no "Rig2Bridge" child.
#  2. CONTROL   the switch is turned on and a second character is built: now the
#               bridge is there and has_cached() is TRUE for every one of those
#               scripts. Without this half, part 1 would also pass if has_cached could
#               not see a script that was loaded.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_flag_off_test.tscn
# Do NOT add `-- --rig2`: the test fails at once if the flag is on at the start.
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const RIG2_DIR: String = "res://Characters/rig2"
const FORCE_META: StringName = &"rig2_force_enabled"
const NO_PACK: String = "leather_backpack"
const MIN_SCRIPTS: int = 8

var _failures: int = 0
var _checks: int = 0
var _scripts: PackedStringArray = PackedStringArray()


func can_hit_target(_a: Node2D, _t: Node2D) -> bool: return false
func register_hit(_a: Node2D, _t: Node2D) -> void: pass
func register_attack_start(_a: Node2D) -> void: pass
func register_attack_end(_a: Node2D) -> void: pass
func process_weapon_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func process_object_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func resolve_melee_swing(_attacker: Node2D, _hand: String) -> void: pass


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


## The rig2 scripts that are in the resource cache now.
func _loaded() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for path: String in _scripts:
		if ResourceLoader.has_cached(path):
			out.append(path.get_file())
	return out


func _none_loaded(step: String) -> void:
	var got: PackedStringArray = _loaded()
	_check(got.is_empty(), "flag off, %s: no rig2 script is loaded (%d of %d are: %s)" % [step, got.size(), _scripts.size(), ", ".join(got)])


func _spawn() -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	add_child(c)
	TopDownCharacterDatabase.build_character(c, "default_human", {"race": "human", "gender": "male"})
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	await _wait(20)
	c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data("longsword").duplicate(true), "Main")
	await _wait(10)
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	return c


func _ready() -> void:
	for f: String in DirAccess.get_files_at(RIG2_DIR):
		if f.ends_with(".gd"):
			_scripts.append(RIG2_DIR + "/" + f)
	_scripts.sort()
	_check(_scripts.size() >= MIN_SCRIPTS, "found the rig2 scripts (%d in %s, need %d)" % [_scripts.size(), RIG2_DIR, MIN_SCRIPTS])
	_check(_scripts.has(RIG2_DIR + "/rig2_bridge.gd"), "rig2_bridge.gd is one of them")
	_check(not ProceduralCharacter._rig2_enabled(), "the flag is off at the start (run this test without --rig2 and without an override.cfg that sets rig2/enabled)")
	_none_loaded("before anything is spawned")
	if _failures > 0:
		print("FAIL rig2_flag_off_test failures=%d checks=%d" % [_failures, _checks])
		get_tree().quit(1)
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame

	# ---- 1. flag off: a character's whole life
	var c: ProceduralCharacter = await _spawn()
	_check(c.character_rig != null and c.character_rig.visible, "flag off: the character is drawn by the old rig")
	_check(c.get_node_or_null("Rig2Bridge") == null and c._rig2 == null and not c._rig2_on, "flag off: no bridge")
	_none_loaded("a character built, armed and idling")
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	_check(c.attack_animator.is_attacking, "flag off: the swing started")
	var guard: int = 0
	while c.attack_animator.is_attacking and guard < 400:
		await get_tree().process_frame
		guard += 1
	_check(guard > 3 and guard < 400, "flag off: the swing ran and ended (%d frames)" % guard)
	_none_loaded("after a swing")
	# an off-hand dagger thrust (thrust_left with the flag on) and a pistol shot (shoot)
	c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data("dagger").duplicate(true), "Off")
	await _wait(5)
	c.current_hand = "Off"
	c.attack("Off", c.global_position + Vector2(0, -200), null)
	_check(c.attack_animator.is_attacking and c.attack_animator.current_damage_type == "piercing", "flag off: the off-hand dagger thrust started")
	guard = 0
	while c.attack_animator.is_attacking and guard < 400:
		await get_tree().process_frame
		guard += 1
	_check(guard > 3 and guard < 400, "flag off: the off-hand thrust ran and ended (%d frames)" % guard)
	_none_loaded("after an off-hand thrust")
	var gun: WeaponShape = c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data("pistol").duplicate(true), "Main")
	if gun != null and gun.ammo_type != "":
		c.inventory.add_item(ItemDatabase.get_item_data(gun.ammo_type).duplicate(true))
	await _wait(5)
	c.current_hand = "Main"
	c.attack("Main", c.global_position + Vector2(10, -200), null)
	_check(c.attack_animator.is_attacking and c.attack_animator.current_damage_type == "ranged_bullet", "flag off: the pistol shot started")
	guard = 0
	while c.attack_animator.is_attacking and guard < 400:
		await get_tree().process_frame
		guard += 1
	_check(guard > 3 and guard < 400, "flag off: the shot ran and ended (%d frames)" % guard)
	_none_loaded("after a pistol shot")
	c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data("longsword").duplicate(true), "Main")
	await _wait(5)
	c.npc_unlimited_resources = true
	var spell: Ability = Ability.from_dict(AbilityDatabase.get_ability_data("oil_well"))
	c.use_ability(spell, {"position": c.global_position + Vector2(60, -60)})
	var cast_seen: bool = false
	var owned: bool = false
	guard = 0
	while guard < 30 or (c.attack_animator.is_casting and guard < 400):
		await get_tree().process_frame
		cast_seen = cast_seen or c.attack_animator.is_casting
		owned = owned or c._rig2_cast_owned
		guard += 1
	_check(cast_seen and guard < 400, "flag off: the cast ran and ended (%d frames)" % guard)
	_check(not owned, "flag off: the cast never handed its arm to rig2 (_rig2_cast_owned stayed false)")
	_none_loaded("after a cast")
	c.rebuild_visuals()
	await _wait(5)
	_check(c.get_node_or_null("Rig2Bridge") == null and c._rig2 == null, "flag off: no bridge after rebuild_visuals")
	_none_loaded("after rebuild_visuals")
	c.equip_equipment(ItemDatabase.get_item_data(NO_PACK).duplicate(true))
	await _wait(5)
	c.unequip_slot(EquipmentShape.EquipmentSlot.BACK)
	await _wait(5)
	_none_loaded("after a backpack went on and off")
	c.take_damage({"slashing": 9999.0}, Vector2.ZERO, null)
	await _wait(5)
	_check(not c.is_alive(), "flag off: the character died")
	_none_loaded("after its death")
	c.queue_free()
	await _wait(3)
	_none_loaded("after it was freed")

	# ---- 2. control: flag on, the same look-up must now see every script
	Engine.set_meta(FORCE_META, true)
	_check(ProceduralCharacter._rig2_enabled(), "control: the switch turns the flag on")
	var d: ProceduralCharacter = await _spawn()
	_check(d.get_node_or_null("Rig2Bridge") != null and d._rig2 != null and d._rig2_on, "control: flag on builds the bridge and shows the new rig")
	var got: PackedStringArray = _loaded()
	_check(got.size() == _scripts.size(), "control: with the flag on every rig2 script is in the cache (%d of %d: %s)" % [got.size(), _scripts.size(), ", ".join(got)])
	d.queue_free()
	Engine.set_meta(FORCE_META, false)
	await _wait(3)

	if _failures == 0:
		print("PASS rig2_flag_off_test checks=%d scripts=%d" % [_checks, _scripts.size()])
	else:
		print("FAIL rig2_flag_off_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
