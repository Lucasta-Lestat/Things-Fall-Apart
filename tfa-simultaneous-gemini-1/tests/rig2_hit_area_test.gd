# res://tests/rig2_hit_area_test.gd
#
# Option A (docs/rigging_rewrite.md 3.6, decided by the user, done 2026-12-07): with the
# rig2 flag on, the WeaponShape HOLDER and with it the weapon's hit area, tip and
# projectile origin ride the new rig's hand (Rig2Bridge.place_holders), shifted by the
# pack's hold_offset so the point the hand holds is Items.json grip_position. The drawn
# weapon and the hit area must therefore COINCIDE. This test asserts it on real
# ProceduralCharacters, race x weapon, main hand, off hand and ranged:
#
#   drawn tip     the weapon's tip as DRAWN: carried through the weapon's own Sprite2D's
#                 global transform (the node a player sees), not through the holder
#   hit-area tip  the far end of the blade's real CollisionShape2D (WeaponShape.hitbox_shape)
#   rig2 tip      where the tip must be by the new rig alone: its posed hand x the pack's
#                 hold pose (RigCharacter.posed_at / hold_pose), holder turned 90 degrees,
#                 not the bridge's own grip numbers
#   gameplay tip  ProceduralCharacter.get_weapon_tip_world_position (projectile origin,
#                 the aim correction; it reads the hand of the last attack, current_hand)
#
# Asserted, at every hit frame (melee) and at every shot (ranged): drawn tip, rig2 tip
# and gameplay tip within TOL_PX (2 px) of the hit-area tip; the weapon's sprite at its own
# rest transform; the holder at z 18 (Rig2Bridge.HOLDER_Z) with its scale body_size_mod.
# Measured at the START of the frame after the hit frame: physics has run against what
# the end of the hit frame placed, and nothing has moved since.
#
# Reported, not asserted (INFO / ROW): how far the hit area moved against the flag-off
# run (the old rig's hand plus its push), the outward push the old rig would have given
# (_held_item_clearance; Option A does not apply it), and whether the hit-area rectangle
# overlaps the character's OWN body shape (at rest and at the hit frame, flag off and on).
#
# Needs steady frame timing: started without `--fixed-fps`, it re-runs itself headless
# with `--fixed-fps 60` and relays the result.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_hit_area_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const CHILD_ARG: String = "--hit-area-child"
const TOL_PX: float = 2.0
## [label, build_character overrides]
const RACES: Dictionary = {
	"human": {"race": "human", "gender": "male"},
	"human_f": {"race": "human", "gender": "female"},
	"dwarf_male": {"race": "dwarf", "gender": "male"},
	"orc": {"race": "orc", "gender": "male"},
}
## [race, main weapon, off-hand weapon ("" = none), hand that attacks]
const CASES: Array = [
	["human", "longsword", "", "Main"],
	["human", "spear", "", "Main"],
	["human", "dagger", "", "Main"],
	["human", "mace", "", "Main"],
	["human_f", "rapier", "", "Main"],
	["dwarf_male", "longsword", "", "Main"],
	["dwarf_male", "dagger", "", "Main"],
	["dwarf_male", "handaxe", "", "Main"],
	["orc", "longsword", "", "Main"],
	["orc", "spear", "", "Main"],
	["orc", "dagger", "", "Main"],
	# off hand: the second weapon attacks (swing_left on the new rig; a dagger, piercing:
	# thrust_left)
	["human", "longsword", "handaxe", "Off"],
	["dwarf_male", "mace", "dagger", "Off"],
	["orc", "handaxe", "dagger", "Off"],
	["human", "longsword", "stilleto", "Off"],
	# ranged: the projectile origin is the drawn muzzle / bow (pistols: shoot / shoot_left)
	["dwarf_male", "pistol", "", "Main"],
	["human", "shortbow", "", "Main"],
	["orc", "pistol", "", "Main"],
	["human", "longsword", "pistol", "Off"],
	["dwarf_male", "pistol", "pistol", "Off"],
]
const ROUNDS: int = 2

var _failures: int = 0
var _checks: int = 0
var _subject: ProceduralCharacter = null
var _hand: String = "Main"
var _pending: bool = false           # a hit frame fired: measure at the start of the next frame
var _samples: Array = []             # one Dictionary per hit frame / shot


func can_hit_target(_a: Node2D, _t: Node2D) -> bool: return false
func register_hit(_a: Node2D, _t: Node2D) -> void: pass
func register_attack_start(_a: Node2D) -> void: pass
func register_attack_end(_a: Node2D) -> void: pass
func process_weapon_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func process_object_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func resolve_melee_swing(_attacker: Node2D, _hand_name: String) -> void: pass


## What Game.spawn_projectile is given: the origin it reads, measured at once.
func spawn_projectile(shooter: ProceduralCharacter, _direction: Vector2, _weapon: Variant) -> Node2D:
	if shooter == _subject:
		var s: Dictionary = _measure(shooter, false)
		s["kind"] = "shot"
		s["origin_err"] = shooter.get_weapon_tip_world_position().distance_to(s["drawn"])
		_samples.append(s)
	return null


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


func _process(_delta: float) -> void:
	if _pending and is_instance_valid(_subject):
		_pending = false
		var s: Dictionary = _measure(_subject, true)
		s["kind"] = "hit"
		_samples.append(s)


func _on_hit_frame(_h: String) -> void:
	_pending = true


func _weapon(c: ProceduralCharacter) -> WeaponShape:
	return (c.current_off_hand_item if _hand == "Off" else c.current_main_hand_item) as WeaponShape


static func _rest(w: WeaponShape) -> Transform2D:
	return Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)


## The far end of the blade's real collision rectangle, world.
static func _hit_tip(w: WeaponShape) -> Vector2:
	var cs: CollisionShape2D = w.hitbox_shape
	var r: RectangleShape2D = cs.shape as RectangleShape2D
	return cs.global_transform * Vector2(0.0, -r.size.y * 0.5)


static func _own_shape(c: ProceduralCharacter) -> CollisionShape2D:
	for ch: Node in c.get_children():
		if ch is CollisionShape2D and (ch as CollisionShape2D).shape != null and not (ch as CollisionShape2D).disabled:
			return ch
	return null


## Does the blade's hit-area rectangle overlap the character's own body shape?
static func _overlaps_own_body(c: ProceduralCharacter, w: WeaponShape) -> bool:
	var own: CollisionShape2D = _own_shape(c)
	if own == null or w.hitbox_shape == null:
		return false
	return w.hitbox_shape.shape.collide(w.hitbox_shape.global_transform, own.shape, own.global_transform)


## One sample of the current weapon. `rig2_check`: also work out the tip from the new
## rig's posed hand (only valid when nothing posed since the holders were placed).
func _measure(c: ProceduralCharacter, rig2_check: bool) -> Dictionary:
	var w: WeaponShape = _weapon(c)
	var out: Dictionary = {"ok": w != null and w.sprite != null and w.hitbox_shape != null}
	if not bool(out["ok"]):
		return out
	var side: String = "l" if _hand == "Off" else "r"
	var holder: Node2D = c.off_hand_holder if _hand == "Off" else c.main_hand_holder
	var tip_local: Vector2 = w.get_tip_local_position()
	var hit: Vector2 = _hit_tip(w)
	var drawn: Vector2 = w.sprite.get_global_transform() * (_rest(w).affine_inverse() * tip_local)
	out["hit"] = hit
	out["hit_local"] = c.to_local(hit)
	out["drawn"] = drawn
	out["drawn_err"] = drawn.distance_to(hit)
	# get_weapon_tip_world_position reads the hand of the LAST attack (current_hand)
	out["gameplay_err"] = c.get_weapon_tip_world_position().distance_to(hit) if str(c.current_hand) == _hand else 0.0
	out["at_rest"] = w.sprite.transform.is_equal_approx(_rest(w)) and w.sprite.z_index == 0
	out["holder_z"] = holder.z_index
	out["holder_scale"] = holder.scale.x
	out["armed"] = w.hitbox.monitoring
	out["push"] = c._held_item_clearance(w, holder)
	out["own_body"] = _overlaps_own_body(c, w)
	out["rig2_err"] = -1.0
	var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
	if rig2_check and bridge != null and c._rig2_on:
		var rig: RigCharacter = bridge.rig()
		var rid: String = Rig2Bridge.rig_item_id(w.id)
		if rid != "" and not RigFit.is_held(RigLibrary.item(rid)):
			rid = ""
		var hp: Dictionary = rig.hold_pose(side, rid)
		if not hp.is_empty():
			var hand: Transform2D = rig.posed_at(RigPose.POSED.find("hand_" + side))
			var hp_pos: Vector2 = hp["position"]
			var hp_dir: Vector2 = hp["direction"]
			var anchor: Transform2D = bridge.global_transform * Transform2D(hand.basis_xform(hp_dir).angle(),
				hand * (hp_pos + hp_dir * float(hp["hold_offset_px"])))
			var want_holder: Transform2D = Transform2D(anchor.get_rotation() + PI / 2.0, holder.global_scale, 0.0, anchor.origin)
			out["rig2_err"] = (want_holder * w.transform * tip_local).distance_to(hit)
	return out


func _spawn(overrides: Dictionary, main_id: String, off_id: String) -> ProceduralCharacter:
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
	var held: WeaponShape = c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(main_id).duplicate(true), "Main")
	if held != null and held.ammo_type != "":
		for i: int in ROUNDS + 2:
			c.inventory.add_item(ItemDatabase.get_item_data(held.ammo_type).duplicate(true))
	if off_id != "":
		var off_held: WeaponShape = c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(off_id).duplicate(true), "Off")
		if off_held != null and off_held.ammo_type != "":
			for i: int in ROUNDS + 2:
				c.inventory.add_item(ItemDatabase.get_item_data(off_held.ammo_type).duplicate(true))
	for i: int in 10:
		await get_tree().process_frame
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	return c


## One case: ROUNDS attacks. Returns {"samples", "rest": the sample standing, "rig2", ...}.
func _run_case(case: Array, rig2: bool) -> Dictionary:
	Rig2Bridge.force_enabled = rig2
	_hand = str(case[3])
	var c: ProceduralCharacter = await _spawn(RACES[str(case[0])], str(case[1]), str(case[2]))
	_subject = c
	_samples = []
	_pending = false
	var out: Dictionary = {"rig2": c._rig2 != null and c._rig2_on, "has_weapon": _weapon(c) != null}
	await get_tree().process_frame
	out["rest"] = _measure(c, true)
	var frames_off: float = 0.0      # the most the drawn tip is off the hit-area tip on any frame of the attacks
	c.attack_animator.attack_hit_frame.connect(_on_hit_frame)
	# the hand that attacks, as the game's action queue sets it before an attack (an off-hand
	# gun's projectile origin and the clip both read current_hand)
	c.current_hand = _hand
	for r: int in ROUNDS:
		c.attack(_hand, c.global_position + Vector2(10 * r, -200), null)
		var guard: int = 0
		while c.attack_animator.is_attacking and guard < 400:
			await get_tree().process_frame
			guard += 1
			var s: Dictionary = _measure(c, false)
			if bool(s["ok"]):
				frames_off = maxf(frames_off, float(s["drawn_err"]))
		for i: int in 8:
			await get_tree().process_frame
	out["frames_off"] = frames_off
	out["samples"] = _samples.duplicate()
	out["reach"] = MeleeReach.reach_px(c, _weapon(c)) if _weapon(c) != null else 0.0
	_subject = null
	c.queue_free()
	for i: int in 3:
		await get_tree().process_frame
	return out


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_hit_area_test.tscn", "--", CHILD_ARG])
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("\n"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "=== rig2", "INFO", "ROW"]:
				keep = keep or l.begins_with(head)
			if keep:
				print(line.rstrip("\r"))
	get_tree().quit(code)


func _ready() -> void:
	if not OS.get_cmdline_user_args().has(CHILD_ARG) and not OS.get_cmdline_args().has("--fixed-fps"):
		print("INFO rig2_hit_area_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled
	print("=== rig2 hit area vs drawn weapon (Option A; tolerance %.0f px) ===" % TOL_PX)
	print("INFO %-10s %-9s %-8s %-4s | %4s %6s %6s %6s %6s | %6s %6s | %5s | %-9s | %s" % ["race", "weapon", "off", "hand",
		"n", "drawn", "rig2", "game", "frames", "moved", "mean", "push", "own body", "kind"])
	var all_moved: PackedFloat64Array = PackedFloat64Array()
	var own_on: int = 0
	var own_off: int = 0
	var own_n: int = 0
	for case: Array in CASES:
		var label: String = "%s/%s%s/%s" % [str(case[0]), str(case[1]), ("+" + str(case[2])) if str(case[2]) != "" else "", str(case[3])]
		var on: Dictionary = await _run_case(case, true)
		var off: Dictionary = await _run_case(case, false)
		_check(bool(on["has_weapon"]), "%s: the attacking hand holds a WeaponShape" % label)
		_check(bool(on["rig2"]), "%s: the new rig is the one drawn" % label)
		_check(not bool(off["rig2"]), "%s: flag off draws the old rig" % label)
		if not bool(on["rig2"]) or not bool(on["has_weapon"]):
			continue
		var s_on: Array = on["samples"]
		var s_off: Array = off["samples"]
		var ranged: bool = str(case[2] if str(case[3]) == "Off" else case[1]) in ["pistol", "shortbow"]
		var kind: String = "shot" if ranged else "hit"
		var n: int = 0
		var worst_drawn: float = 0.0
		var worst_rig2: float = 0.0
		var worst_game: float = 0.0
		var moved_sum: float = 0.0
		var moved_max: float = 0.0
		var on_own: bool = false
		for i: int in s_on.size():
			var s: Dictionary = s_on[i]
			if str(s.get("kind", "")) != kind or not bool(s["ok"]):
				continue
			n += 1
			worst_drawn = maxf(worst_drawn, float(s["drawn_err"]))
			worst_game = maxf(worst_game, float(s["gameplay_err"]))
			if float(s["rig2_err"]) >= 0.0:
				worst_rig2 = maxf(worst_rig2, float(s["rig2_err"]))
			_check(bool(s["at_rest"]), "%s %s %d: the weapon's sprite is at its own rest transform" % [label, kind, n])
			_check(int(s["holder_z"]) == Rig2Bridge.HOLDER_Z, "%s %s %d: the holder is at z %d (got %d)" % [label, kind, n, Rig2Bridge.HOLDER_Z, int(s["holder_z"])])
			if not ranged:
				_check(bool(s["armed"]), "%s hit %d: the hit area is armed at the hit frame" % [label, n])
			if ranged:
				_check(float(s["origin_err"]) <= TOL_PX, "%s shot %d: the projectile origin is the drawn tip (%.3f px)" % [label, n, float(s["origin_err"])])
			on_own = on_own or bool(s["own_body"])
			if i < s_off.size() and bool((s_off[i] as Dictionary)["ok"]):
				var d: float = (s["hit"] as Vector2).distance_to((s_off[i] as Dictionary)["hit"])
				moved_sum += d
				moved_max = maxf(moved_max, d)
				all_moved.append(d)
		var expect: int = ROUNDS
		_check(n == expect, "%s: %d %s samples (want %d)" % [label, n, kind, expect])
		_check(worst_drawn <= TOL_PX, "%s: drawn tip vs hit-area tip at the %s frames <= %.0f px (worst %.3f)" % [label, kind, TOL_PX, worst_drawn])
		_check(worst_game <= TOL_PX, "%s: gameplay tip vs hit-area tip <= %.0f px (worst %.3f)" % [label, TOL_PX, worst_game])
		if not ranged:
			_check(worst_rig2 <= TOL_PX, "%s: the hit-area tip is where the new rig's posed hand puts it (worst %.3f px)" % [label, worst_rig2])
		_check(float(on["frames_off"]) <= TOL_PX, "%s: drawn tip vs hit-area tip on every frame of the attacks (worst %.3f px)" % [label, float(on["frames_off"])])
		var rest_on: Dictionary = on["rest"]
		var rest_off: Dictionary = off["rest"]
		_check(float(rest_on["drawn_err"]) <= TOL_PX and float(rest_on["rig2_err"]) <= TOL_PX,
			"%s: standing, drawn and rig2 tips on the hit-area tip (%.3f, %.3f px)" % [label, float(rest_on["drawn_err"]), float(rest_on["rig2_err"])])
		_check(absf(float(rest_on["holder_scale"]) - float(rest_off["holder_scale"])) < 0.0001, "%s: holder scale is body_size_mod as with the flag off" % label)
		var off_own: bool = false
		for s: Dictionary in s_off:
			off_own = off_own or (bool(s["ok"]) and bool(s["own_body"]))
		own_n += 1
		own_on += 1 if (on_own or bool(rest_on["own_body"])) else 0
		own_off += 1 if (off_own or bool(rest_off["own_body"])) else 0
		print("ROW  %-10s %-9s %-8s %-4s | %4d %6.3f %6.3f %6.3f %6.3f | %6.1f %6.1f | %5.2f | %-9s | %s" % [str(case[0]), str(case[1]),
			str(case[2]) if str(case[2]) != "" else "-", str(case[3]), n, worst_drawn, worst_rig2, worst_game, float(on["frames_off"]),
			moved_max, moved_sum / float(maxi(n, 1)), float(rest_on["push"]),
			"on %s/%s off %s/%s" % ["Y" if bool(rest_on["own_body"]) else "n", "Y" if on_own else "n", "Y" if bool(rest_off["own_body"]) else "n", "Y" if off_own else "n"],
			kind])
	Rig2Bridge.force_enabled = was
	var tot: float = 0.0
	var mx: float = 0.0
	for d: float in all_moved:
		tot += d
		mx = maxf(mx, d)
	print("INFO the hit area moved against the flag-off run (old rig hand + push) at the same hit frame / shot: n=%d mean %.1f px, max %.1f px" % [
		all_moved.size(), tot / float(maxi(all_moved.size(), 1)), mx])
	print("INFO cases whose hit area overlaps the character's own body shape (standing or at a hit frame): flag on %d of %d, flag off %d of %d (the hit area masks objects only; reported)" % [
		own_on, own_n, own_off, own_n])
	print("INFO columns: drawn / rig2 / game = worst tip error vs the hit-area tip at the %s frames; frames = worst on any frame of the attacks; moved = hit-area tip vs flag off (max, mean); push = what _held_item_clearance would add standing (not applied); own body = rest/attack overlap with own shape, flag on, flag off" % "hit / shot")
	if _failures == 0:
		print("PASS rig2_hit_area_test checks=%d" % _checks)
	else:
		print("FAIL rig2_hit_area_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
