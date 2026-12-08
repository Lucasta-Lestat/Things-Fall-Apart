# res://tests/rig2_weapon_tip_test.gd
#
# Does the picture agree with the rule? (docs/rig2_in_game_testing.md 0.4, 0.6;
# docs/design/rig2_animation.md 8.) Character melee is decided by MeleeReach: a hit
# lands when the target is within reach_px of the attacker's centre and inside the
# weapon's arc about its facing. With the flag on the gameplay weapon (hit area, tip,
# projectile origin) rides the new rig's hand (Option A, docs/rigging_rewrite.md 3.6,
# 2026-12-07), so the drawn tip IS the gameplay tip: asserted within TOL_SPRITE_PX, with
# the weapon's sprite at its own rest transform. This test measures where the DRAWN
# weapon tip is at the attack's hit frame and compares it with where MeleeReach says
# the reach ends: centre + facing * reach_px. The drawn tip is read off the weapon's own
# Sprite2D, not off a second copy of the formula; the formula (the holder on
# grip_anchor turned 90 degrees, Rig2Bridge.drawn_holder_xform) is only checked against it.
#
# Per row (race x weapon), in world px and degrees:
#   reach     MeleeReach.reach_px
#   tip r     distance from the character's centre to the drawn tip at the hit frame
#   dr        tip r - reach  (+ = the picture pokes past the rule, - = falls short)
#   bearing   angle of the tip off the facing (+ = the character's right)
#   end       distance from the tip to the reach end point straight ahead
#   max r     the furthest the drawn tip gets from the centre at any frame of the attack
#   old ...   the gameplay tip with the flag OFF (old rig), for comparison
#   arm       the painting's own reach: centre to grip point in the rest pose, world px
#   rule      what MeleeReach allows the hand: hand_reach_px (races.json body.hand_reach) x body_size_mod
#
# TOLERANCE (stated, not tuned): |dr| <= TOL_RADIAL_PX and |bearing| <= the weapon's
# half arc (MeleeReach.half_arc_rad). A row outside it FAILS the test, unless it is
# in KNOWN_GAPS: a finding that is written down and waiting for a decision. A known
# row must stay within KNOWN_BAND_PX of its recorded dr (so it cannot drift
# unnoticed) and is reported as "known gap"; if it comes inside the tolerance the
# test says so and FAILS until the row is taken out of the table. Nothing here
# edits gameplay: a finding is NOT a reason to change reach, Items.json or MeleeReach.
#
# Needs steady frame timing: started without `--fixed-fps`, it re-runs itself
# headless with `--fixed-fps 60` and relays the result.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_weapon_tip_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const CHILD_ARG: String = "--tip-child"
const TOL_RADIAL_PX: float = 12.0
## The tip measured on the weapon's sprite against the tip the documented rule gives.
const TOL_SPRITE_PX: float = 0.05
## [label, expected rig2 pack, build_character overrides]
const RACES: Array = [
	["human", "human", {"race": "human", "gender": "male"}],
	["dwarf_male", "dwarf_male", {"race": "dwarf", "gender": "male"}],
	["orc", "orc", {"race": "orc", "gender": "male"}],
]
const WEAPONS: Array[String] = ["longsword", "spear", "dagger"]
## Off-hand rows: [the off-hand weapon that attacks (thrust_left), the main-hand weapon held].
const OFF_WEAPONS: Array = [["dagger", "longsword"], ["stilleto", "mace"]]
## Documented findings: "race/weapon" -> the dr recorded (world px). Empty since
## 2026-12-07: the three orc rows (recorded +19.1 / +15.6 / +28.7 on 2026-12-06, the orc
## drawn 1.37x a human at the same body_size_mod while its hand reach was the human's 48)
## closed when hand reach became a per-race number (races.json body.hand_reach, measured
## by tools/rigkit/hand_reach.py; docs/rig2_in_game_testing.md 0.6, option 3).
const KNOWN_GAPS: Dictionary = {}
const KNOWN_BAND_PX: float = 4.0

var _failures: int = 0
var _known: int = 0
var _checks: int = 0
var _hit_tip: Vector2 = Vector2.ZERO
var _hit_seen: bool = false
var _hit_action: String = ""
var _hit_gameplay: Vector2 = Vector2.ZERO   # the gameplay tip at the hit frame
var _hit_rule: Vector2 = Vector2.ZERO       # the drawn tip by the documented rule
var _hit_moved: bool = false                # the weapon's sprite is off its own rest transform
var _subject: ProceduralCharacter = null
var _hand: String = "Main"                  # the hand that attacks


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


func _spawn(overrides: Dictionary, weapon_id: String, off_id: String = "") -> ProceduralCharacter:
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
	if off_id != "":
		c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(off_id).duplicate(true), "Off")
	for i: int in 10:
		await get_tree().process_frame
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	return c


func _on_hit_frame(_hand: String) -> void:
	_measure_hit.call_deferred()


## The transform a WeaponShape gives its own sprite (WeaponShape._update_sprite_transform),
## worked out from the weapon's fields: nothing is asked of the bridge.
static func _sprite_rest(w: WeaponShape) -> Transform2D:
	return Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)


## The weapon tip in character space: the DRAWN one while the new rig is the picture,
## else the gameplay tip. The drawn tip is MEASURED on the weapon's own Sprite2D, the
## node Rig2Bridge.draw_weapons really moves: the gameplay tip is put into the sprite's
## own space (through the transform its WeaponShape gave it) and carried out again
## through the sprite's global transform as it stands now. A weapon picture turned or
## pushed along the blade therefore moves this number.
func _tip(c: ProceduralCharacter) -> Vector2:
	var world: Vector2 = c.get_weapon_tip_world_position()
	if c._rig2 != null and c._rig2_on:
		var w: WeaponShape = _weapon(c)
		if w != null and w.sprite != null:
			var gameplay_sprite: Transform2D = w.global_transform * _sprite_rest(w)
			world = w.sprite.get_global_transform() * (gameplay_sprite.affine_inverse() * world)
	return c.to_local(world)


## The same tip by the documented rule instead (the gameplay tip with its holder moved
## onto grip_anchor turned 90 degrees: Rig2Bridge.drawn_holder_xform). Only compared
## with _tip: the two must agree, or the sprite is not where the rule says.
func _rule_tip(c: ProceduralCharacter) -> Vector2:
	var world: Vector2 = c.get_weapon_tip_world_position()
	var holder: Node2D = c.off_hand_holder if _hand == "Off" else c.main_hand_holder
	world = c._rig2.drawn_holder_xform("l" if _hand == "Off" else "r", holder.global_scale) * (holder.global_transform.affine_inverse() * world)
	return c.to_local(world)


func _measure_hit() -> void:
	if not is_instance_valid(_subject):
		return
	_hit_tip = _tip(_subject)
	_hit_seen = true
	_hit_gameplay = _subject.to_local(_subject.get_weapon_tip_world_position())
	_hit_rule = _hit_tip
	_hit_moved = false
	if _subject._rig2 != null:
		_hit_action = _subject._rig2.animator().action()
		if _subject._rig2_on:
			_hit_rule = _rule_tip(_subject)
			var w: WeaponShape = _weapon(_subject)
			_hit_moved = w != null and w.sprite != null and w.sprite.transform != _sprite_rest(w)


func _weapon(c: ProceduralCharacter) -> WeaponShape:
	return (c.current_off_hand_item if _hand == "Off" else c.current_main_hand_item) as WeaponShape


## One attack straight ahead. Returns {"tip": local tip at the hit frame, "max_r",
## "action", "reach", "half_arc_deg", "rig2": the new rig was the one drawn}.
func _swing(overrides: Dictionary, weapon_id: String, rig2: bool, off_id: String = "") -> Dictionary:
	Rig2Bridge.force_enabled = rig2
	# an off-hand row: weapon_id attacks from the off hand, off_id is held in the main hand
	var c: ProceduralCharacter = await _spawn(overrides, off_id if _hand == "Off" else weapon_id,
		weapon_id if _hand == "Off" else "")
	_subject = c
	_hit_seen = false
	_hit_action = ""
	var w: WeaponShape = _weapon(c)
	var out: Dictionary = {"ok": w != null, "rig2": c._rig2 != null and c._rig2_on,
		"pack": c._rig2.rig().race_id if (c._rig2 != null and c._rig2.rig() != null) else ""}
	if w == null:
		c.queue_free()
		return out
	out["reach"] = MeleeReach.reach_px(c, w)
	out["half_arc_deg"] = rad_to_deg(MeleeReach.half_arc_rad(w, String(w.primary_damage_type)))
	out["type"] = String(w.primary_damage_type)
	out["size_mod"] = float(c.body_size_mod)
	out["hand_reach"] = MeleeReach.hand_reach_px(c)
	out["arm"] = 0.0
	if c._rig2 != null and c._rig2.rig() != null:
		var grip: Dictionary = c._rig2.rig().grip("l" if _hand == "Off" else "r")
		if not grip.is_empty():
			var gp: Vector2 = grip["position"]
			out["arm"] = gp.length() * c._rig2.rig().world_scale()
	c.attack_animator.attack_hit_frame.connect(_on_hit_frame)
	c.current_hand = _hand          # as the game's action queue sets it
	c.attack(_hand, c.global_position + Vector2(0, -200), null)
	var max_r: float = 0.0
	var frames: int = 0
	while c.attack_animator.is_attacking and frames < 400:
		await get_tree().process_frame
		frames += 1
		# rotation is forced back each frame so "straight ahead" stays -Y
		max_r = maxf(max_r, _tip(c).length())
	out["facing"] = c.rotation
	out["frames"] = frames
	out["hit_seen"] = _hit_seen
	out["tip"] = _hit_tip
	out["gameplay_tip"] = _hit_gameplay
	out["rule_tip"] = _hit_rule
	out["moved"] = _hit_moved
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
	print("INFO %-11s %-10s %-11s %6s | %6s %6s %7s %6s %6s | %6s %6s %7s | %5s %5s | %s" % ["race", "weapon", "clip",
		"reach", "tip r", "dr", "bearing", "end", "max r", "old r", "old dr", "old brg", "arm", "rule", "verdict"])
	var sum_dr: Dictionary = {}
	var n_dr: Dictionary = {}
	var rows: Array = []
	for race: Array in RACES:
		for weapon_id: String in WEAPONS:
			rows.append([race, weapon_id, "Main", ""])
		for pair: Array in OFF_WEAPONS:
			rows.append([race, str(pair[0]), "Off", str(pair[1])])
	for row: Array in rows:
		if true:
			var race: Array = row[0]
			var weapon_id: String = str(row[1])
			_hand = str(row[2])
			var label: String = "%s/%s%s" % [str(race[0]), weapon_id, "@l" if _hand == "Off" else ""]
			var overrides: Dictionary = race[2]
			var on: Dictionary = await _swing(overrides, weapon_id, true, str(row[3]))
			var off: Dictionary = await _swing(overrides, weapon_id, false, str(row[3]))
			_check(bool(on["ok"]), "%s: a WeaponShape is held" % label)
			_check(bool(on["rig2"]), "%s: the new rig is the one drawn" % label)
			_check(str(on["pack"]) == str(race[1]), "%s: rig2 pack is %s (got '%s')" % [label, str(race[1]), str(on["pack"])])
			_check(not bool(off["rig2"]), "%s: flag off draws the old rig" % label)
			if not bool(on["ok"]) or not bool(on["rig2"]):
				continue
			_check(bool(on["hit_seen"]), "%s: the hit frame fired" % label)
			var reach: float = float(on["reach"])
			var tip: Vector2 = on["tip"]
			# the measured sprite, the rule and the gameplay weapon
			var rule_tip: Vector2 = on["rule_tip"]
			var game_tip: Vector2 = on["gameplay_tip"]
			_check(not bool(on["moved"]), "%s: at the hit frame the weapon's sprite is at its own rest transform (Option A: the holder is on the new hand)" % label)
			_check(tip.distance_to(rule_tip) <= TOL_SPRITE_PX, "%s: the weapon's sprite is where the rule puts it (tip %.3f px off; holder on the grip anchor, turned 90 degrees)" % [
				label, tip.distance_to(rule_tip)])
			_check(tip.distance_to(game_tip) <= TOL_SPRITE_PX, "%s: the drawn tip IS the gameplay tip (%.3f px apart)" % [label, tip.distance_to(game_tip)])
			_check((off["tip"] as Vector2).distance_to(off["gameplay_tip"] as Vector2) < 0.001, "%s: flag off, the tip measured is the gameplay tip" % label)
			var r: float = tip.length()
			var dr: float = r - reach
			var brg: float = _bearing_deg(tip)
			var end: float = tip.distance_to(Vector2(0, -reach))
			var old_tip: Vector2 = off["tip"]
			var half_arc: float = float(on["half_arc_deg"])
			var ok: bool = absf(dr) <= TOL_RADIAL_PX and absf(brg) <= half_arc
			_check(absf(float(off["reach"]) - reach) < 0.01, "%s: reach is the same number with the flag off and on" % label)
			_checks += 1
			var verdict: String = "ok"
			if KNOWN_GAPS.has(label):
				var recorded: float = float(KNOWN_GAPS[label])
				if ok:
					_failures += 1
					verdict = "FAIL (known gap %+.1f is closed: take the row out of KNOWN_GAPS)" % recorded
				elif absf(dr - recorded) > KNOWN_BAND_PX or absf(brg) > half_arc:
					_failures += 1
					verdict = "FAIL (known gap moved: recorded dr %+.1f, band %.0f, half arc %.0f)" % [recorded, KNOWN_BAND_PX, half_arc]
				else:
					_known += 1
					verdict = "known gap (recorded dr %+.1f)" % recorded
			elif not ok:
				_failures += 1
				verdict = "FAIL (half arc %.0f)" % half_arc
			var clip: String = str(on["action"])
			sum_dr[clip] = float(sum_dr.get(clip, 0.0)) + dr
			n_dr[clip] = int(n_dr.get(clip, 0)) + 1
			if _hand == "Off":
				_check(str(on["action"]) == "thrust_left", "%s: the off-hand thrust plays thrust_left ('%s')" % [label, str(on["action"])])
			print("ROW  %-11s %-10s %-11s %6.1f | %6.1f %+6.1f %+7.1f %6.1f %6.1f | %6.1f %+6.1f %+7.1f | %5.1f %5.1f | %s" % [
				str(race[0]), weapon_id + ("@l" if _hand == "Off" else ""), clip if clip != "" else "(none)", reach, r, dr, brg, end, float(on["max_r"]),
				old_tip.length(), old_tip.length() - reach, _bearing_deg(old_tip),
				float(on["arm"]), float(on["hand_reach"]) * float(on["size_mod"]), verdict])
	Rig2Bridge.force_enabled = was
	for clip: String in sum_dr:
		print("INFO mean dr for clip '%s': %+.1f px over %d rows" % [clip, float(sum_dr[clip]) / float(n_dr[clip]), int(n_dr[clip])])

	if _known > 0:
		print("INFO KNOWN GAP: %d documented rows are outside the tolerance (docs/rig2_in_game_testing.md 0.6). Not a pass of those rows: a decision is pending." % _known)
	if _failures == 0:
		print("PASS rig2_weapon_tip_test checks=%d known_gaps=%d" % [_checks, _known])
	else:
		print("FAIL rig2_weapon_tip_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
