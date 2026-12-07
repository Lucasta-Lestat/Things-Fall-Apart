# res://tests/rig2_weapon_tip_test.gd
#
# Does the picture agree with the rule? (docs/design/rig2_animation.md 8; M1-H.)
# Character melee is decided by MeleeReach: a hit lands when the target is within
# reach_px of the attacker's centre and inside the weapon's arc about its facing.
# The new rig only draws. This test measures, with the flag ON, where the DRAWN
# weapon tip is at the attack's hit frame (AttackAnimator.attack_hit_frame, after
# the holders have followed the hand) and compares it with where MeleeReach says
# the reach ends: centre + facing * reach_px.
#
# Per row (race x weapon), in world px and degrees:
#   reach     MeleeReach.reach_px
#   tip r     distance from the character's centre to the drawn tip at the hit frame
#   dr        tip r - reach  (+ = the picture pokes past the rule, - = falls short)
#   bearing   angle of the tip off the facing (+ = the character's right)
#   end       distance from the tip to the reach end point straight ahead
#   max r     the furthest the tip gets from the centre at any frame of the attack
#   old ...   the same three numbers with the flag OFF (old rig), for comparison
#
# TOLERANCE (stated, not tuned): |dr| <= TOL_RADIAL_PX and |bearing| <= the weapon's
# half arc (MeleeReach.half_arc_rad). A row outside it prints FAIL and the test exits
# 1. That is a finding about the clips or the hold, NOT a reason to change reach,
# Items.json or MeleeReach: nothing here edits gameplay.
#
# Needs steady frame timing: started without `--fixed-fps`, it re-runs itself
# headless with `--fixed-fps 60` and relays the result.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_weapon_tip_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const CHILD_ARG: String = "--tip-child"
const TOL_RADIAL_PX: float = 12.0
## [label, expected rig2 pack, build_character overrides]
const RACES: Array = [
	["human", "human", {"race": "human", "gender": "male"}],
	["dwarf_male", "dwarf_male", {"race": "dwarf", "gender": "male"}],
	["orc", "orc", {"race": "orc", "gender": "male"}],
]
const WEAPONS: Array[String] = ["longsword", "spear", "dagger"]

var _failures: int = 0
var _checks: int = 0
var _hit_tip: Vector2 = Vector2.ZERO
var _hit_seen: bool = false
var _hit_action: String = ""
var _subject: ProceduralCharacter = null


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


func _spawn(overrides: Dictionary, weapon_id: String) -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	add_child(c)
	TopDownCharacterDatabase.build_character(c, "default_human", overrides.duplicate(true))
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	for i: int in 20:
		await get_tree().process_frame
	var data: Dictionary = ItemDatabase.get_item_data(weapon_id)
	c.inventory.equip_weapon_from_data(data.duplicate(true), "Main")
	for i: int in 10:
		await get_tree().process_frame
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	return c


func _on_hit_frame(_hand: String) -> void:
	_measure_hit.call_deferred()


func _measure_hit() -> void:
	if not is_instance_valid(_subject):
		return
	_hit_tip = _subject.to_local(_subject.get_weapon_tip_world_position())
	_hit_seen = true
	if _subject._rig2 != null:
		_hit_action = _subject._rig2.animator().action()


## One attack straight ahead. Returns {"tip": local tip at the hit frame, "max_r",
## "action", "reach", "half_arc_deg", "rig2": the new rig was the one drawn}.
func _swing(overrides: Dictionary, weapon_id: String, rig2: bool) -> Dictionary:
	Rig2Bridge.force_enabled = rig2
	var c: ProceduralCharacter = await _spawn(overrides, weapon_id)
	_subject = c
	_hit_seen = false
	_hit_action = ""
	var w: WeaponShape = c.current_main_hand_item as WeaponShape
	var out: Dictionary = {"ok": w != null, "rig2": c._rig2 != null and c._rig2_on,
		"pack": c._rig2.rig().race_id if (c._rig2 != null and c._rig2.rig() != null) else ""}
	if w == null:
		c.queue_free()
		return out
	out["reach"] = MeleeReach.reach_px(c, w)
	out["half_arc_deg"] = rad_to_deg(MeleeReach.half_arc_rad(w, String(w.primary_damage_type)))
	out["type"] = String(w.primary_damage_type)
	out["size_mod"] = float(c.body_size_mod)
	c.attack_animator.attack_hit_frame.connect(_on_hit_frame)
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	var max_r: float = 0.0
	var frames: int = 0
	while c.attack_animator.is_attacking and frames < 400:
		await get_tree().process_frame
		frames += 1
		# rotation is forced back each frame so "straight ahead" stays -Y
		max_r = maxf(max_r, c.to_local(c.get_weapon_tip_world_position()).length())
	out["facing"] = c.rotation
	out["frames"] = frames
	out["hit_seen"] = _hit_seen
	out["tip"] = _hit_tip
	out["max_r"] = max_r
	out["action"] = _hit_action
	_subject = null
	c.queue_free()
	for i: int in 3:
		await get_tree().process_frame
	return out


static func _bearing_deg(tip: Vector2) -> float:
	# character space: forward is -Y, the character's right is +X
	return rad_to_deg(Vector2.UP.angle_to(tip))


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_weapon_tip_test.tscn", "--", CHILD_ARG])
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
		print("INFO rig2_weapon_tip_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled

	print("=== rig2 weapon tip at the hit frame vs MeleeReach (tolerance: |dr| <= %.0f px, |bearing| <= half arc) ===" % TOL_RADIAL_PX)
	print("INFO %-11s %-10s %-11s %6s | %6s %6s %7s %6s %6s | %6s %6s %7s | %s" % ["race", "weapon", "clip",
		"reach", "tip r", "dr", "bearing", "end", "max r", "old r", "old dr", "old brg", "verdict"])
	var sum_dr: Dictionary = {}
	var n_dr: Dictionary = {}
	for race: Array in RACES:
		for weapon_id: String in WEAPONS:
			var label: String = "%s/%s" % [str(race[0]), weapon_id]
			var overrides: Dictionary = race[2]
			var on: Dictionary = await _swing(overrides, weapon_id, true)
			var off: Dictionary = await _swing(overrides, weapon_id, false)
			_check(bool(on["ok"]), "%s: a WeaponShape is held" % label)
			_check(bool(on["rig2"]), "%s: the new rig is the one drawn" % label)
			_check(str(on["pack"]) == str(race[1]), "%s: rig2 pack is %s (got '%s')" % [label, str(race[1]), str(on["pack"])])
			_check(not bool(off["rig2"]), "%s: flag off draws the old rig" % label)
			if not bool(on["ok"]) or not bool(on["rig2"]):
				continue
			_check(bool(on["hit_seen"]), "%s: the hit frame fired" % label)
			var reach: float = float(on["reach"])
			var tip: Vector2 = on["tip"]
			var r: float = tip.length()
			var dr: float = r - reach
			var brg: float = _bearing_deg(tip)
			var end: float = tip.distance_to(Vector2(0, -reach))
			var old_tip: Vector2 = off["tip"]
			var half_arc: float = float(on["half_arc_deg"])
			var ok: bool = absf(dr) <= TOL_RADIAL_PX and absf(brg) <= half_arc
			_check(absf(float(off["reach"]) - reach) < 0.01, "%s: reach is the same number with the flag off and on" % label)
			_checks += 1
			if not ok:
				_failures += 1
			var clip: String = str(on["action"])
			sum_dr[clip] = float(sum_dr.get(clip, 0.0)) + dr
			n_dr[clip] = int(n_dr.get(clip, 0)) + 1
			print("ROW  %-11s %-10s %-11s %6.1f | %6.1f %+6.1f %+7.1f %6.1f %6.1f | %6.1f %+6.1f %+7.1f | %s" % [
				str(race[0]), weapon_id, clip if clip != "" else "(none)", reach, r, dr, brg, end, float(on["max_r"]),
				old_tip.length(), old_tip.length() - reach, _bearing_deg(old_tip),
				"ok" if ok else "FAIL (half arc %.0f)" % half_arc])
	Rig2Bridge.force_enabled = was
	for clip: String in sum_dr:
		print("INFO mean dr for clip '%s': %+.1f px over %d rows" % [clip, float(sum_dr[clip]) / float(n_dr[clip]), int(n_dr[clip])])

	if _failures == 0:
		print("PASS rig2_weapon_tip_test checks=%d" % _checks)
	else:
		print("FAIL rig2_weapon_tip_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
