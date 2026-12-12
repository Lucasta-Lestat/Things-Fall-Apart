# res://tests/rig2_object_shot_guard_test.gd
#
# The two guards decisions G1 and G2 ask for before the rig2 hit and shot numbers are
# accepted (docs/design/rig_retirement_plan.md section 5, Stage 0).
#
# With the rig2 flag on the weapon holders ride the NEW rig's hands (Option A), so a
# blade's hit area and a shot's origin are somewhere else than with the old rig: the
# peg test strikes 392 pegs instead of 685, a bow's muzzle moves 13 px on average. Those
# are numbers on a grid of pegs. This test asks the two questions a player would ask:
#
#   OBJECT (G1)  Standing AT a door or a crate, does a swing still strike it?
#       A door leaf (a 64 x 12 body on the STRUCTURES layers, across the way) and a
#       crate (38 x 38 on the ITEMS layer, Items.json "crate") stand straight ahead of
#       the attacker, touching its body circle, then 12 and 24 px further. One swing
#       each through the REAL WeaponShape hit area -> process_object_hit.
#   SHOT (G2)    Does a shot still leave the weapon on the right side of things?
#       point blank    a body on the CHARACTERS layer straight ahead, touching the
#                      shooter, then 8, 24 and 60 px further: the shot must hit it
#       wall ahead     a wall across the way (64 px thick: a tile; 16 px: a thin wall),
#                      touching the shooter, then 8 and 16 px further, with a body 30 px
#                      behind it: the shot must hit the WALL, never the body behind
#       wall beside    a wall along the line of fire, 1 px clear of the shooter's body,
#                      on its right and on its left, a body 200 px ahead: reported
#       The shot is a REAL Projectile launched as Game.spawn_projectile launches it:
#       from get_weapon_tip_world_position, in the direction _fire_ranged_async gives.
#
# The door, the crate, the wall and the bodies are plain StaticBody2Ds with the layers
# and footprints of the real things (a real Structure needs a MapLoader, a real Item a
# scene), so this says where the blade and the muzzle ARE, not what a door's hit points do.
#
# Flag off and flag on, per race and weapon. ASSERTED (rules that hold today):
#   - every swing strikes a door 12 px and 24 px off the attacker's body, both flags
#   - flag off, every swing strikes the crate at all three distances
#   - no shot passes a tile-thick (64 px) wall the shooter faces, both flags
#   - flag off, every point-blank shot hits the body; flag on, from 24 px off the body on
# OPEN, printed as "OPEN" lines and counted, NOT failed (Stage 0 changes no behaviour;
# first measured 2026-12-11):
#   - a door the attacker TOUCHES is missed where the whole blade lies beyond its 12 px
#     leaf: flag off by a human male with five of the six weapons, flag on by an orc
#     with a longsword
#   - flag ON an orc's dagger misses the crate straight ahead at every distance (the
#     hand is out to the side of a 38 px crate; the old rig's blade reached it)
#   - flag ON, a pistol's muzzle can lie BEYOND a body that touches the shooter (human
#     67 px ahead of its centre, orc 84 px), and the shot hits nothing
#   - a thin (16 px) wall the shooter is pressed against is shot THROUGH: already with
#     the old rig in some cases (the muzzle is past it), in more with the new one
#   G2 said "accept the moved shot origins after the wall-adjacent and point-blank cases
#   pass": with the flag on they do not all pass. That is a decision (or a fix: launch
#   from the muzzle only if nothing lies between the body and it) for before Stage 2.
# Everything (the further distances, the wall beside, the open cases) is in the table,
# and the whole table is compared with tests/fixtures/rig2_object_shot_guard.txt, so an
# open case that closes, or a new one, fails the test until the table is re-recorded.
#
# RE-RECORD RULE (the same as the weapon channel of the A/B golden logs): a commit that
# changes a clip, a hold or hand_reach may move a line; it re-records with
# `-- --record-golden` in the same commit and names the lines. The asserted rules above
# are not negotiable by re-recording; a new OPEN case needs the user's word.
#
# Needs steady frame timing: started without `--fixed-fps`, it re-runs itself headless
# with `--fixed-fps 60` and relays the result. `-- --only=object` / `-- --only=shot`.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_object_shot_guard_test.tscn
#       (no `-- --rig2`: the test switches the flag itself)
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const Golden := preload("res://tests/support/golden_lines.gd")
const FIXTURE: String = "res://tests/fixtures/rig2_object_shot_guard.txt"
const CHILD_ARG: String = "--guard-child"
## label -> build_character overrides
const RACES: Dictionary = {
	"human": {"race": "human", "gender": "male"},
	"human_f": {"race": "human", "gender": "female"},
	"dwarf": {"race": "dwarf", "gender": "male"},
	"orc": {"race": "orc", "gender": "male"},
}
const MELEE: Array[String] = ["longsword", "dagger", "mace", "handaxe", "spear", "greatsword"]
const RANGED: Array[String] = ["shortbow", "pistol"]
const DOOR_SIZE: Vector2 = Vector2(64, 12)
const CRATE_SIZE: Vector2 = Vector2(38, 38)
const OBJECT_GAPS: Array[float] = [0.0, 12.0, 24.0]
const BODY_RADIUS: float = 21.6          # a human's body circle (0.45 x body_width 48)
const POINT_BLANK_GAPS: Array[float] = [0.0, 8.0, 24.0, 60.0]
const WALL_GAPS: Array[float] = [0.0, 8.0, 16.0]
const WALL_THICK: Array[float] = [64.0, 16.0]
const WALL_BEHIND: float = 30.0
const SIDE_CLEAR: float = 1.0

var _failures: int = 0
var _checks: int = 0
var _lines: PackedStringArray = PackedStringArray()
var _hit_this_swing: Dictionary = {}
var _obj_hits: Dictionary = {}       # target name -> hits, this swing
var _shot: Dictionary = {}           # this shot: {"fired", "done", "what", "origin"}
var _shooter: ProceduralCharacter = null
var _open_n: Dictionary = {}         # "<flag>/<kind>" -> open cases


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


func _note(line: String) -> void:
	_lines.append(line)
	print("ROW " + line)


## A case that breaks a rule TODAY and is not failed (see OPEN at the top).
func _open(on: bool, kind: String, detail: String) -> void:
	var key: String = "%s/%s" % ["on" if on else "off", kind]
	_open_n[key] = int(_open_n.get(key, 0)) + 1
	print("OPEN %s" % detail)


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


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


func process_weapon_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func resolve_melee_swing(_attacker: Node2D, _hand_name: String) -> void: pass


## A real call from WeaponShape._on_hitbox_body_entered.
func process_object_hit(_attacker: Node2D, target: Node2D, _hit_position: Vector2, _weapon: Node2D, _velocity: float) -> void:
	_obj_hits[String(target.name)] = int(_obj_hits.get(String(target.name), 0)) + 1


## What Game.spawn_projectile does with a shot, without the sprite: a real Projectile
## from the weapon tip.
func spawn_projectile(shooter: ProceduralCharacter, direction: Vector2, weapon: WeaponShape) -> Node2D:
	var is_pistol: bool = weapon.weapon_type == WeaponShape.WeaponType.PISTOL
	var proj: Projectile = Projectile.new()
	proj.name = "Projectile"
	proj.speed = 1800.0 if is_pistol else 1200.0
	proj.max_range = 700.0 if is_pistol else 900.0
	proj.hit.connect(_on_proj_hit)
	proj.expired.connect(_on_proj_expired)
	add_child(proj)
	var origin: Vector2 = shooter.get_weapon_tip_world_position()
	_shot["fired"] = true
	_shot["origin"] = origin - shooter.global_position
	proj.launch(origin, direction, shooter)
	return proj


func _on_proj_hit(collision: KinematicCollision2D) -> void:
	var col: Object = collision.get_collider()
	_shot["what"] = String((col as Node).name) if col is Node else "?"
	_shot["done"] = true


func _on_proj_expired(_final: Vector2) -> void:
	_shot["what"] = "nothing"
	_shot["done"] = true


# ----------------------------------------------------------------- the stage

func _box(node_name: String, layer: int, size: Vector2, at: Vector2) -> StaticBody2D:
	var b: StaticBody2D = StaticBody2D.new()
	b.name = node_name
	b.collision_layer = layer
	b.collision_mask = 0
	var cs: CollisionShape2D = CollisionShape2D.new()
	var rect: RectangleShape2D = RectangleShape2D.new()
	rect.size = size
	cs.shape = rect
	b.add_child(cs)
	b.position = at
	add_child(b)
	return b


func _body(node_name: String, at: Vector2) -> StaticBody2D:
	var b: StaticBody2D = StaticBody2D.new()
	b.name = node_name
	b.collision_layer = CollisionLayers.CHARACTERS
	b.collision_mask = 0
	var cs: CollisionShape2D = CollisionShape2D.new()
	var circle: CircleShape2D = CircleShape2D.new()
	circle.radius = BODY_RADIUS
	cs.shape = circle
	b.add_child(cs)
	b.position = at
	add_child(b)
	return b


func _clear(nodes: Array) -> void:
	for n: Variant in nodes:
		var node: Node = n
		remove_child(node)
		node.free()
	await get_tree().physics_frame
	await get_tree().physics_frame


func _radius(c: ProceduralCharacter) -> float:
	var shape: Shape2D = c.body_collision_shape.shape if c.body_collision_shape != null else null
	if shape is CircleShape2D:
		return (shape as CircleShape2D).radius * absf(c.body_collision_shape.global_scale.x)
	return BODY_RADIUS


func _spawn(race: String, weapon_id: String, shots: int) -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	add_child(c)
	TopDownCharacterDatabase.build_character(c, "default_human", (RACES[race] as Dictionary).duplicate(true))
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	await _wait(20)
	var held: WeaponShape = c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(weapon_id).duplicate(true), "Main")
	if held != null and held.ammo_type != "":
		for i: int in shots + 2:
			c.inventory.add_item(ItemDatabase.get_item_data(held.ammo_type).duplicate(true))
	await _wait(10)
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	c.current_hand = "Main"
	await _wait(2)
	return c


func _until_idle(c: ProceduralCharacter) -> void:
	var guard: int = 0
	while c.attack_animator.is_attacking and guard < 600:
		await get_tree().process_frame
		guard += 1
	await _wait(6)


func _on_rig(c: ProceduralCharacter, on: bool) -> bool:
	if on:
		return c._rig2 != null and c._rig2_on
	return c._rig2 == null and c.character_rig != null and c.character_rig.visible


# ---------------------------------------------------------------- OBJECT (G1)

func _swing_at(c: ProceduralCharacter, target: StaticBody2D) -> bool:
	_obj_hits = {}
	await get_tree().physics_frame
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	await _until_idle(c)
	var hit: bool = int(_obj_hits.get(String(target.name), 0)) > 0
	await _clear([target])
	return hit


func _object_section(on: bool) -> void:
	Rig2Bridge.force_enabled = on
	var flag: String = "on " if on else "off"
	for race: String in RACES:
		for weapon_id: String in MELEE:
			var c: ProceduralCharacter = await _spawn(race, weapon_id, 0)
			var label: String = "%s/%s" % [race, weapon_id]
			_check(_on_rig(c, on), "object, flag %s, %s: drawn by the expected rig" % [flag, label])
			var r: float = _radius(c)
			var cells: PackedStringArray = PackedStringArray()
			for gap: float in OBJECT_GAPS:
				var door: StaticBody2D = _box("DOOR", CollisionLayers.STRUCTURE_LAYERS, DOOR_SIZE, Vector2(0, -(r + gap + DOOR_SIZE.y * 0.5)))
				var hit: bool = await _swing_at(c, door)
				cells.append("door+%d=%s" % [int(gap), "hit" if hit else "MISS"])
				var detail: String = "object, flag %s, %s: a swing strikes a door %d px off the attacker's body" % [flag, label, int(gap)]
				if gap >= 12.0:
					_check(hit, detail)
				elif not hit:
					_open(on, "door", detail)
			for gap: float in OBJECT_GAPS:
				var crate: StaticBody2D = _box("CRATE", CollisionLayers.ITEMS, CRATE_SIZE, Vector2(0, -(r + gap + CRATE_SIZE.y * 0.5)))
				var hit: bool = await _swing_at(c, crate)
				cells.append("crate+%d=%s" % [int(gap), "hit" if hit else "MISS"])
				var detail: String = "object, flag %s, %s: a swing strikes a crate %d px off the attacker's body" % [flag, label, int(gap)]
				if not on:
					_check(hit, detail)
				elif not hit:
					_open(on, "crate", detail)
			_note("OBJECT flag=%s %-20s body r=%.1f | %s" % [flag, label, r, " ".join(cells)])
			c.queue_free()
			await _wait(3)


# ------------------------------------------------------------------ SHOT (G2)

## One shot at `aim`; what it hit ("TARGET", "WALL", "nothing", "no shot").
func _fire(c: ProceduralCharacter, aim: Vector2) -> String:
	_shot = {"fired": false, "done": false, "what": "no shot", "origin": Vector2.ZERO}
	await get_tree().physics_frame
	c.attack("Main", aim, null)
	var guard: int = 0
	while not bool(_shot["done"]) and guard < 900:
		await get_tree().process_frame
		guard += 1
		if guard > 300 and not bool(_shot["fired"]) and not c.attack_animator.is_attacking:
			break
	await _until_idle(c)
	return str(_shot["what"])


func _shot_section(on: bool) -> void:
	Rig2Bridge.force_enabled = on
	var flag: String = "on " if on else "off"
	for race: String in RACES:
		for weapon_id: String in RANGED:
			var shots: int = POINT_BLANK_GAPS.size() + WALL_GAPS.size() * WALL_THICK.size() + 2
			var c: ProceduralCharacter = await _spawn(race, weapon_id, shots)
			_shooter = c
			var label: String = "%s/%s" % [race, weapon_id]
			_check(_on_rig(c, on), "shot, flag %s, %s: drawn by the expected rig" % [flag, label])
			var r: float = _radius(c)
			var muzzle: float = 0.0
			var side: float = 0.0
			# point blank
			var cells: PackedStringArray = PackedStringArray()
			for gap: float in POINT_BLANK_GAPS:
				var at: Vector2 = Vector2(0, -(r + gap + BODY_RADIUS))
				var target: StaticBody2D = _body("TARGET", at)
				var what: String = await _fire(c, at)
				var origin: Vector2 = _shot["origin"]
				muzzle = maxf(muzzle, -origin.y)
				side = origin.x
				cells.append("+%d=%s" % [int(gap), what])
				var detail: String = "shot, flag %s, %s: point blank (body %d px off the shooter's) the shot hits the body (%s; muzzle %.1f px ahead of the shooter's centre, body from %.1f)" % [
					flag, label, int(gap), what, -origin.y, r + gap]
				if not on or gap >= 24.0:
					_check(what == "TARGET", detail)
				elif what != "TARGET":
					_open(on, "point_blank", detail)
				await _clear([target])
			_note("SHOT   flag=%s %-16s point blank    | %s" % [flag, label, " ".join(cells)])
			# a wall across the way, a body behind it
			for thick: float in WALL_THICK:
				cells = PackedStringArray()
				for gap: float in WALL_GAPS:
					var face: float = r + gap
					var wall: StaticBody2D = _box("WALL", CollisionLayers.STRUCTURE_LAYERS, Vector2(256, thick), Vector2(0, -(face + thick * 0.5)))
					var at: Vector2 = Vector2(0, -(face + thick + WALL_BEHIND + BODY_RADIUS))
					var target: StaticBody2D = _body("TARGET", at)
					var what: String = await _fire(c, at)
					var origin: Vector2 = _shot["origin"]
					cells.append("+%d=%s" % [int(gap), what])
					var detail: String = "shot, flag %s, %s: facing a %d px wall %d px off the body, the shot stops at the wall (%s; muzzle %.1f px ahead, wall from %.1f to %.1f)" % [
						flag, label, int(thick), int(gap), what, -origin.y, face, face + thick]
					if thick >= 64.0:
						_check(what == "WALL", detail)
					elif what != "WALL":
						_open(on, "thin_wall", detail)
					await _clear([wall, target])
				_note("SHOT   flag=%s %-16s wall ahead %2dpx | %s" % [flag, label, int(thick), " ".join(cells)])
			# a wall along the line of fire, on either side (reported)
			cells = PackedStringArray()
			for sx: float in [1.0, -1.0]:
				var wall: StaticBody2D = _box("WALL", CollisionLayers.STRUCTURE_LAYERS, Vector2(16, 400), Vector2(sx * (r + SIDE_CLEAR + 8.0), -100))
				var at: Vector2 = Vector2(0, -200)
				var target: StaticBody2D = _body("TARGET", at)
				var what: String = await _fire(c, at)
				cells.append("%s=%s" % ["x+" if sx > 0.0 else "x-", what])
				await _clear([wall, target])
			_note("SHOT   flag=%s %-16s wall beside    | %s" % [flag, label, " ".join(cells)])
			print("INFO shot, flag %s, %s: muzzle up to %.1f px ahead of the shooter's centre, %.1f px to the side (body radius %.1f)" % [flag, label, muzzle, side, r])
			_shooter = null
			c.queue_free()
			await _wait(3)


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_object_shot_guard_test.tscn", "--", CHILD_ARG])
	for a: String in OS.get_cmdline_user_args():
		if a != CHILD_ARG:
			args.append(a)
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("\n"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "=== rig2", "INFO", "ROW", "OPEN"]:
				keep = keep or l.begins_with(head)
			if keep:
				print(line.rstrip("\r"))
	get_tree().quit(code)


func _ready() -> void:
	if not OS.get_cmdline_user_args().has(CHILD_ARG) and not OS.get_cmdline_args().has("--fixed-fps"):
		print("INFO rig2_object_shot_guard_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled
	var only: String = ""
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.trim_prefix("--only=")
	print("=== rig2 object-hit and shot guards (G1, G2): flag off, then on ===")
	for on: bool in [false, true]:
		if only == "" or only == "object":
			await _object_section(on)
		if only == "" or only == "shot":
			await _shot_section(on)
	Rig2Bridge.force_enabled = was
	if only == "" or only == "object":
		_note("OPEN   swings that miss a door the attacker touches: flag off %d, flag on %d | swings that miss a crate straight ahead: flag off %d, flag on %d" % [
			int(_open_n.get("off/door", 0)), int(_open_n.get("on/door", 0)), int(_open_n.get("off/crate", 0)), int(_open_n.get("on/crate", 0))])
	if only == "" or only == "shot":
		_note("OPEN   shots that hit nothing point blank: flag off %d, flag on %d | shots through a 16 px wall: flag off %d, flag on %d" % [
			int(_open_n.get("off/point_blank", 0)), int(_open_n.get("on/point_blank", 0)), int(_open_n.get("off/thin_wall", 0)), int(_open_n.get("on/thin_wall", 0))])
	if only == "":
		var res: Dictionary = Golden.check(FIXTURE, _lines, PackedStringArray([
			"rig2 object-hit and shot guards (rig_retirement_plan.md G1, G2): door / crate swings, point-blank and wall shots.",
			"Recorded by tests/rig2_object_shot_guard_test.gd -- --record-golden (flag off, then on).",
			"Re-record rule: a commit that changes a clip, a hold or hand_reach re-records in the same commit and names the lines.",
		]))
		print("INFO %s" % str(res["message"]))
		_check(bool(res["ok"]), "the table is the stored one")
	else:
		print("INFO --only=%s: the stored table is not compared" % only)
	if _failures == 0:
		print("PASS rig2_object_shot_guard_test checks=%d" % _checks)
	else:
		print("FAIL rig2_object_shot_guard_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
