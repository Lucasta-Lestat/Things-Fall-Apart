extends Node2D
# Rig2 spell cast gate (docs/design/rig2_animation.md 4.3, 5, 6.5). Headless: reads state and
# transforms, no pixels.
#  1. CLIPS     cast / cast_left / cast_self built, the marks charge < push < windup_end <
#               hit < strike_end, cast_left the mirror; ACTIONS unchanged (no cast in it).
#  2. LAYER     RigAnimator._layered with a cast (the real animator on a real rig) against
#               pose.layered (tests/fixtures/rig2_pose_fixture.json "cast_layer"): kept
#               masks, a glaive's grip let go by the weight, the aim yaw.
#  3. MASKS     a side the keep leaves out is bit-identical to the frame without the cast
#               (a sword arm keeps idle, a glaive's main arm its guard, a bow arm idle with
#               no string drawn); the glaive's off fist lets go at full weight and is back
#               on grip2 once the cast has blended out; walking feet are the walk's.
#  4. PICKS     Rig2Bridge.cast_pick_for: every side rule and the no-clip abilities (an
#               item's free cast, multi-step, melee / physical / item_proc / martial).
#  5. PHASE     a fake host's AttackAnimator through CAST_WINDUP -> RELEASE -> RECOVERY for
#               windups of 0.3 / 1.0 / 2.0 s: the clip time is RigPose.cast_time of it every
#               frame, windup_end on the 4 -> 5 frame, hit at release 0.5; pause freezes it;
#               an interrupt to IDLE blends out holding the clip time; attack_clip is "".
#  6. BUSY      a caster out of view is posed every frame while drives_holders (busy, gp);
#               a hand holding a spell opens for the cast and grips again after it.
#  7. FLINCH    a hit during a cast at its hit moves the head only.
#  8. FLICK     an instant spell (cast_committed, cast_time 0) plays the flick for 0.5 s;
#               none for shield_bash (physical), an item proc, or a timed spell.
#  9. DEATH     a kill mid-gather drops the cast and blends from the frame shown.
#  9b. RESTART  a new cast while the last is still in CAST_RELEASE / RECOVERY or at its
#               windup's end (no IDLE frame between): the new clip is picked on its first
#               frame (also from a timed cast_committed alone) and blends from the frame
#               shown (first frame <= 4 px, then no faster than a cast itself moves); the
#               aim is held past the windup's end (no torso snap when the host lets go).
# 10. PC        the real ProceduralCharacter, flag off then on: oil_well (0.8 s), fireball
#               (a projectile), rain (self), an item's free cast and an interrupted cast;
#               the gameplay log (cast signals' frames, position, facing) is identical off
#               and on; flag on, the clip plays with no arm IK forwarded, the body still
#               turns to the target, the free cast shows no clip and no IK, and the arm is
#               at rest with no IK after the fireball's recovery until its impact; then
#               rain cast from oil_well's cast_completed: its own clip, no snap, the torso
#               never turning more than 10 degrees a frame.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_cast_test.tscn
# Prints `PASS rig2_cast_test checks=<n>` or `FAIL ...`; exit code 1 on failure.

const MIN_CHECKS: int = 300
const FIXTURE: String = "res://tests/fixtures/rig2_pose_fixture.json"
const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const DT: float = 1.0 / 60.0
const NEAR: Vector2 = Vector2(20, 20)
const FAR: Vector2 = Vector2(5000, 5000)
const TOL_DEG: float = 0.02
const TOL_UNIT: float = 1e-4
const CHILD_ARG: String = "--cast-child"

var fails: int = 0
var checks: int = 0


class FakeAA:
	extends Node
	var current_state: int = 0
	var attack_timer: float = 0.0
	var attack_progress: float = 0.0
	var windup_duration: float = 0.2
	var strike_duration: float = 0.1
	var recovery_duration: float = 0.2
	var cast_windup_duration: float = 1.0
	var cast_release_duration: float = 0.2
	var cast_recovery_duration: float = 0.3
	var current_damage_type: String = "slashing"
	var current_hand: String = "Main"
	var is_attacking: bool = false
	var is_casting: bool = false


class FakeAM:
	extends Node
	signal cast_committed(ability)
	var current_cast: Dictionary = {}


class FakeWeapon:
	extends Node2D
	var id: String = ""
	var two: bool = false
	func is_two_handed() -> bool:
		return two


class FakeSpell:
	extends Node2D
	var id: String = "fireball"
	var ability_id: String = "fireball"


class FakeHost:
	extends Node2D
	signal damaged_by(attacker, location: Vector2, total_damage: float)
	signal character_died
	var race_id: String = "human"
	var gender: String = "male"
	var rig_scene_path: String = "res://RigCharacters/human/CharacterMesh.tscn"
	var rig_variant: String = "default"
	var body_size_mod: float = 1.0
	var head_equipment: Node = null
	var torso_equipment: Node = null
	var back_equipment: Node = null
	var legs_equipment: Node = null
	var feet_equipment: Node = null
	var current_main_hand_item: Node2D = null
	var current_off_hand_item: Node2D = null
	var current_hand: String = "Main"
	var is_moving: bool = false
	var attack_animator: Node = null
	var ability_manager: Node = null
	var max_health: int = 40
	var hp: int = 40
	var _condition_tick_damage: bool = false
	var aim: Variant = null       # get_attack_aim_point (null: no aim)
	func is_alive() -> bool:
		return hp > 0
	func get_attack_aim_point() -> Variant:
		return aim


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 60:
			print("FAIL ", what)


func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_cast_test.tscn", "--", CHILD_ARG])
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("
"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "INFO", "  off:", "  on:"]:
				keep = keep or l.begins_with(head)
			if keep:
				print(line.rstrip("
"))
	get_tree().quit(code)


func _ready() -> void:
	# The PC section compares frame numbers between runs: frame timing must be the same in
	# every run, so the test re-runs itself with `--fixed-fps 60` (as rig2_ab_fight_test).
	if not OS.get_cmdline_user_args().has(CHILD_ARG) and not OS.get_cmdline_args().has("--fixed-fps"):
		print("INFO rig2_cast_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled
	Rig2Bridge.force_enabled = false
	Rig2Bridge.strict_items = true
	Rig2Bridge.corpse_body = true
	test_clips()
	test_layer()
	test_masks()
	test_picks()
	test_phase()
	test_pause_interrupt()
	test_busy()
	test_open_hand()
	test_flinch()
	test_flick()
	test_death()
	test_restart()
	await test_pc()
	Rig2Bridge.force_enabled = was
	if checks < MIN_CHECKS:
		fails += 1
		print("FAIL only %d checks ran (expected >= %d)" % [checks, MIN_CHECKS])
	if fails == 0:
		print("PASS rig2_cast_test checks=%d" % checks)
	else:
		print("FAIL rig2_cast_test fails=%d checks=%d" % [fails, checks])
	get_tree().quit(1 if fails > 0 else 0)


# --------------------------------------------------------------------- helpers

## A host in the tree (a fake animator and ability manager) with a bridge driven by hand.
## `main` / `off`: a rig item id, "spell" (an AbilityShape) or "".
func make(main: String = "", two: bool = false, off: String = "", race: String = "human") -> Dictionary:
	var host: FakeHost = FakeHost.new()
	host.position = NEAR
	host.race_id = race
	host.rig_scene_path = "res://RigCharacters/%s/CharacterMesh.tscn" % race
	add_child(host)
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	var am: FakeAM = FakeAM.new()
	host.ability_manager = am
	host.add_child(am)
	host.current_main_hand_item = _held(host, main, two)
	host.current_off_hand_item = _held(host, off, false)
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	if bridge != null:
		bridge.auto_sync = false
		host.add_child(bridge)
		bridge.sync(host, 0.0)
	return {"host": host, "aa": aa, "am": am, "bridge": bridge}


func _held(host: Node2D, what: String, two: bool) -> Node2D:
	if what == "":
		return null
	if what == "spell":
		var s: FakeSpell = FakeSpell.new()
		host.add_child(s)
		return s
	var w: FakeWeapon = FakeWeapon.new()
	w.id = what
	w.two = two
	host.add_child(w)
	return w


func steps(g: Dictionary, n: int, dt: float = DT) -> void:
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	for i: int in n:
		bridge.sync(host, dt)


func free_host(g: Dictionary) -> void:
	var host: FakeHost = g["host"]
	host.free()


## A timed spell as a Dictionary (cast_pick_for reads these keys).
func spell(kind: String = "point", cast_time: float = 1.0, traits: Dictionary = {"spell": 1}) -> Dictionary:
	return {"id": "test_spell", "targeting": {"type": kind}, "traits": traits, "cast_time": cast_time}


## Start a cast on a fake host: AbilityManager's current_cast, then the animator's CAST_WINDUP.
func begin_cast(g: Dictionary, ability: Dictionary, windup: float, target: Vector2 = Vector2(0, -100)) -> void:
	var host: FakeHost = g["host"]
	var aa: FakeAA = g["aa"]
	var am: FakeAM = g["am"]
	am.current_cast = {"ability": ability, "target_position": host.global_position + target}
	aa.cast_windup_duration = windup
	aa.current_state = RigPose.PHASE_CAST_WINDUP
	aa.attack_timer = 0.0
	aa.is_attacking = true
	aa.is_casting = true


func set_state(g: Dictionary, state: int, timer: float) -> void:
	var aa: FakeAA = g["aa"]
	aa.current_state = state
	aa.attack_timer = timer
	if state == RigPose.PHASE_IDLE:
		aa.is_attacking = false
		aa.is_casting = false


func posed_all(rig: RigCharacter) -> Array[Transform2D]:
	var out: Array[Transform2D] = []
	for i: int in RigPose.POSED.size():
		out.append(rig.posed_at(i))
	return out


func xf_same(a: Transform2D, b: Transform2D, tol: float) -> bool:
	return a.x.distance_to(b.x) <= tol and a.y.distance_to(b.y) <= tol and a.origin.distance_to(b.origin) <= tol


func _sample_of(j: Dictionary) -> Dictionary:
	var rot: Dictionary = j["rot"]
	var elev: Dictionary = j["elev"]
	var out: Dictionary = {"rot": rot.duplicate(), "elev": elev.duplicate(), "pos": {}, "scale": {}}
	for group: String in ["pos", "scale"]:
		var src: Dictionary = j[group]
		var dst: Dictionary = out[group]
		for c: String in src:
			var v: Array = src[c]
			dst[c] = Vector2(float(v[0]), float(v[1]))
	return out


## The arm slots (rot and elev) of one side in a flat sample.
func arm_slots(side: String) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	for b: String in ["upperarm_", "forearm_", "hand_"]:
		out.append_array(RigPose.flat_slots("rot", b + side))
	for b: String in ["upperarm_", "forearm_"]:
		out.append_array(RigPose.flat_slots("elev", b + side))
	return out


## The off fist's miss from grip2 in world px (the two-handed grip).
func grip_miss(bridge: Rig2Bridge) -> float:
	var an: RigAnimator = bridge.animator()
	var rig: RigCharacter = bridge.rig()
	var spec: RigPose.HoldSpec = an.hold()
	var org: Vector2 = rig.origin()
	var xm: Transform2D = rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * spec.main + 2)
	var xo: Transform2D = rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * spec.off + 2)
	return (xm * (spec.point - org)).distance_to(xo * (spec.off_centre - org)) * rig.world_scale()


# ------------------------------------------------------------------------ 1 clips

func test_clips() -> void:
	for n: String in RigAnimator.CASTS:
		check(RigClips.has(n), "clips: %s built" % n)
		var m: Dictionary = RigClips.marks(n)
		var order: Array = [0.0, float(m.get("charge", -1)), float(m.get("push", -1)), float(m.get("windup_end", -1)),
			float(m.get("hit", -1)), float(m.get("strike_end", -1)), RigClips.length(n)]
		var ok: bool = true
		for i: int in order.size() - 1:
			ok = ok and float(order[i]) < float(order[i + 1])
		check(ok, "clips: %s marks 0 < charge < push < windup_end < hit < strike_end < length %s" % [n, str(order)])
		check(not RigClips.loops(n) and not RigClips.holds_last(n) and not RigClips.additive(n), "clips: %s is a plain one-shot" % n)
		check(not RigAnimator.ACTIONS.has(n), "clips: %s is not in ACTIONS" % n)
	check(RigAnimator.ACTIONS.size() == 9, "clips: ACTIONS = the six attacks + thrust_left, shoot, shoot_left (%d)" % RigAnimator.ACTIONS.size())
	var a: PackedFloat64Array = RigClips.sample_flat("cast", 0.5)
	var b: PackedFloat64Array = RigClips.sample_flat("cast_left", 0.5)
	check(absf(a[RigPose.F_ROT + 3] + b[RigPose.F_ROT + 0]) < 1e-9 and absf(a[RigPose.F_ROT_TORSO] + b[RigPose.F_ROT_TORSO]) < 1e-9,
		"clips: cast_left mirrors cast (upperarm_r = -upperarm_l, torso negated)")
	for n: String in RigAnimator.CASTS:
		var mk: PackedInt32Array = RigAnimator.mask_slots(n)
		check(not mk.has(RigPose.F_POS + 4) and not mk.has(RigPose.F_POS + 6), "clips: %s drives no foot" % n)


# ------------------------------------------------------------------------ 2 layer

func test_layer() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	if not (parsed is Dictionary):
		check(false, "layer: fixture readable")
		return
	var fx: Dictionary = parsed
	var rows: Array = fx.get("cast_layer", [])
	check(rows.size() >= 200, "layer: fixture has cast_layer rows (%d)" % rows.size())
	var hosts: Dictionary = {}
	var worst_deg: float = 0.0
	var worst_unit: float = 0.0
	for r: Dictionary in rows:
		var race: String = str(r["race"])
		if not hosts.has(race):
			hosts[race] = make("", false, "", race)
		var g: Dictionary = hosts[race]
		var bridge: Rig2Bridge = g["bridge"]
		if bridge == null:
			check(false, "layer: a bridge for %s" % race)
			continue
		var an: RigAnimator = bridge.animator()
		var spec: Variant = r["spec"]
		an.set_hold(RigPose.hold_spec_of(spec) if spec is Dictionary else null)
		an._stance_w = 1.0 if spec is Dictionary else 0.0
		an._walk_w = 0.0
		an._idle_t = 0.0
		an._ik_any = false
		an._fl_on = false
		an._action = str(r["clip"])
		an._action_t = float(r["t"])
		an._action_w = float(r["w"])
		an._action_on = true
		an._action_keep = int(r["keep"])
		an._action_cast = true
		var aim: Variant = r["aim"]
		an.set_aim(Vector2(float(aim[0]), float(aim[1])) if aim is Array else null)
		var got: PackedFloat64Array = an._layered()
		var want: PackedFloat64Array = RigPose.flat_of(_sample_of(r["sample"]))
		var off_deg: float = 0.0
		var off_unit: float = 0.0
		for i: int in RigPose.F_POS:
			off_deg = maxf(off_deg, absf(got[i] - want[i]))
		for i: int in range(RigPose.F_POS, RigPose.F_ARM):
			off_unit = maxf(off_unit, absf(got[i] - want[i]))
		worst_deg = maxf(worst_deg, off_deg)
		worst_unit = maxf(worst_unit, off_unit)
		check(off_deg <= TOL_DEG and off_unit <= TOL_UNIT, "layer %s %s %s keep %d t %.2f w %.1f aim %s: as pose.layered (%.5f deg, %.6f)" % [
			race, str(r["item"]), str(r["clip"]), int(r["keep"]), float(r["t"]), float(r["w"]), str(aim), off_deg, off_unit])
	print("INFO layer: %d rows, worst %.5f deg, %.7f lx" % [rows.size(), worst_deg, worst_unit])
	for k: String in hosts:
		free_host(hosts[k])


# ------------------------------------------------------------------------ 3 masks

func test_masks() -> void:
	# a sword in the main hand: the off hand casts (cast_left, keep l); the sword arm is idle's
	for item: Array in [["longsword", false], ["shortbow", true]]:
		var g: Dictionary = make(str(item[0]), bool(item[1]))
		var bridge: Rig2Bridge = g["bridge"]
		var an: RigAnimator = bridge.animator()
		begin_cast(g, spell(), 1.0)
		steps(g, 1)
		check(bridge.cast_clip() == "cast_left" and bridge.cast_keep() == RigPose.KEEP_L,
			"masks %s: the off hand casts (%s keep %d)" % [str(item[0]), bridge.cast_clip(), bridge.cast_keep()])
		set_state(g, RigPose.PHASE_CAST_RELEASE, 0.1)
		steps(g, 10)
		check(an.action() == "cast_left" and an.action_weight() >= 1.0, "masks %s: cast_left at full weight" % str(item[0]))
		var base: PackedFloat64Array = RigAnimator._flat_slot(RigAnimator.IDLE, RigAnimator.loop_index(RigAnimator.IDLE, an.idle_time()))
		var worst: float = 0.0
		for k: int in arm_slots("r"):
			worst = maxf(worst, absf(an._flat[k] - base[k]))
		var moved: float = 0.0
		for k: int in arm_slots("l"):
			moved = maxf(moved, absf(an._flat[k] - base[k]))
		check(worst == 0.0, "masks %s: the main arm is idle's, bit-identical (off %.9f)" % [str(item[0]), worst])
		check(moved > 20.0, "masks %s: the off arm casts (%.1f deg from idle)" % [str(item[0]), moved])
		if str(item[0]) == "shortbow":
			check(bridge.rig().bow_string_points().is_empty(), "masks shortbow: no drawn string during a cast")
		free_host(g)
	# a glaive: the main arm keeps its guard, the off hand lets go of grip2 and takes it again
	var g2: Dictionary = make("glaive", true)
	var b2: Rig2Bridge = g2["bridge"]
	var an2: RigAnimator = b2.animator()
	steps(g2, 3)
	check(an2.hold() != null and an2.stance_weight() >= 1.0, "masks glaive: in the two-handed stance")
	if an2.hold() != null:
		check(grip_miss(b2) <= 1.0, "masks glaive: the off fist on grip2 before (%.3f px)" % grip_miss(b2))
		var guard: PackedFloat64Array = RigAnimator._flat_slot(RigAnimator.IDLE, 0).duplicate()
		RigAnimator._overlay_stance(guard, 1.0)
		begin_cast(g2, spell(), 1.0)
		steps(g2, 1)
		check(b2.cast_clip() == "cast_left" and b2.cast_keep() == RigPose.KEEP_L, "masks glaive: the off hand casts (%s)" % b2.cast_clip())
		set_state(g2, RigPose.PHASE_CAST_RELEASE, 0.1)
		steps(g2, 10)
		var worst2: float = 0.0
		for k: int in arm_slots("r"):
			worst2 = maxf(worst2, absf(an2._flat[k] - guard[k]))
		check(worst2 < 1e-6, "masks glaive: the main arm keeps the guard (off %.9f)" % worst2)
		check(grip_miss(b2) > 3.0, "masks glaive: at full cast weight the off fist has let go of grip2 (%.1f px)" % grip_miss(b2))
		set_state(g2, RigPose.PHASE_CAST_RECOVERY, 0.29)
		steps(g2, 1)
		set_state(g2, RigPose.PHASE_IDLE, 0.0)
		steps(g2, 20)
		check(an2.action_weight() == 0.0 and grip_miss(b2) <= 1.0, "masks glaive: after the cast the off fist is back on grip2 (%.3f px)" % grip_miss(b2))
	free_host(g2)
	# walking: the cast drives no foot, the feet are the walk's
	var g3: Dictionary = make()
	var h3: FakeHost = g3["host"]
	var b3: Rig2Bridge = g3["bridge"]
	var an3: RigAnimator = b3.animator()
	h3.is_moving = true
	for i: int in 30:
		h3.position += Vector2(0, -1.2)
		b3.sync(h3, DT)
	begin_cast(g3, spell(), 1.0)
	set_state(g3, RigPose.PHASE_CAST_RELEASE, 0.1)
	for i: int in 12:
		h3.position += Vector2(0, -1.2)
		b3.sync(h3, DT)
	check(an3.walk_weight() >= 1.0 and an3.action() == "cast" and an3.action_weight() >= 1.0, "masks walk: casting at full walk")
	var wf: PackedFloat64Array = RigAnimator._flat_slot(RigAnimator.WALK, RigAnimator.loop_index(RigAnimator.WALK, an3.walk_time()))
	var fo: float = 0.0
	for k: int in range(RigPose.F_POS + 4, RigPose.F_POS + 8):
		fo = maxf(fo, absf(an3._flat[k] - wf[k]))
	check(fo == 0.0, "masks walk: the feet are the walk's, bit-identical (off %.9f)" % fo)
	free_host(g3)


# ------------------------------------------------------------------------ 4 picks

func test_picks() -> void:
	# [main, two-handed, off, current_hand, ability, target offset, want clip, want keep]
	var cases: Array = [
		["", false, "", "Main", spell(), Vector2(0, -100), "cast", 3],
		["", false, "", "Off", spell(), Vector2(0, -100), "cast_left", 3],
		["spell", false, "", "Main", spell(), Vector2(0, -100), "cast", 3],
		["", false, "spell", "Off", spell(), Vector2(0, -100), "cast_left", 3],
		["longsword", false, "", "Main", spell(), Vector2(0, -100), "cast_left", 1],
		["longsword", false, "spell", "Off", spell(), Vector2(0, -100), "cast_left", 1],
		["glaive", true, "", "Main", spell(), Vector2(0, -100), "cast_left", 1],
		["shortbow", true, "", "Main", spell(), Vector2(0, -100), "cast_left", 1],
		["longsword", false, "iron_shield", "Main", spell(), Vector2(0, -100), "cast", 2],
		["longsword", false, "iron_shield", "Off", spell(), Vector2(0, -100), "cast_left", 1],
		["spell", false, "iron_shield", "Main", spell(), Vector2(0, -100), "cast", 2],
		["", false, "", "Main", spell("self"), Vector2(0, -100), "cast_self", 3],
		["", false, "", "Main", spell(), Vector2(3, 4), "cast_self", 3],
		["glaive", true, "", "Main", spell("self"), Vector2(0, -100), "cast_self", 1],
		["longsword", false, "iron_shield", "Main", spell("self"), Vector2(0, -100), "cast_self", 3],
		["", false, "", "Main", spell("point", 1.0, {"physical": 2, "melee": 2}), Vector2(0, -100), "", 0],
		["", false, "", "Main", spell("point", 1.0, {"spell": 1, "item_proc": 1}), Vector2(0, -100), "", 0],
		["", false, "", "Main", spell("point", 1.0, {"Martial": 1}), Vector2(0, -100), "", 0],
		["", false, "", "Main", spell("point", 1.0, {"natural_weapon": 1}), Vector2(0, -100), "", 0],
	]
	for c: Array in cases:
		var g: Dictionary = make(str(c[0]), bool(c[1]), str(c[2]))
		var host: FakeHost = g["host"]
		host.current_hand = str(c[3])
		var tgt: Vector2 = c[5]
		var pk: Dictionary = Rig2Bridge.cast_pick_for(host, c[4], host.global_position + tgt)
		var tag: String = "pick main=%s off=%s hand=%s %s: " % [str(c[0]), str(c[2]), str(c[3]), str((c[4] as Dictionary)["traits"])]
		if str(c[6]) == "":
			check(pk.is_empty(), tag + "no clip (%s)" % str(pk))
		else:
			check(str(pk.get("clip", "")) == str(c[6]) and int(pk.get("keep", -1)) == int(c[7]),
				tag + "%s keep %d (got %s)" % [str(c[6]), int(c[7]), str(pk)])
		free_host(g)
	var gf: Dictionary = make()
	var free_ab: Dictionary = spell()
	free_ab["free_cast"] = true
	check(Rig2Bridge.cast_pick_for(gf["host"], free_ab).is_empty(), "pick: an item's free cast has no clip")
	var multi: Dictionary = spell()
	multi["multi_step"] = true
	check(Rig2Bridge.cast_pick_for(gf["host"], multi).is_empty(), "pick: a multi-step ability has no clip")
	# real abilities: an Ability object's free_cast meta, its traits Dictionary
	var fb: Ability = Ability.from_dict(AbilityDatabase.get_ability_data("fireball"))
	check(str(Rig2Bridge.cast_pick_for(gf["host"], fb).get("clip", "")) == "cast", "pick: fireball (Ability) casts")
	fb.set_meta("free_cast", true)
	check(Rig2Bridge.cast_pick_for(gf["host"], fb).is_empty(), "pick: fireball with free_cast meta: no clip")
	var rain: Ability = Ability.from_dict(AbilityDatabase.get_ability_data("rain"))
	check(str(Rig2Bridge.cast_pick_for(gf["host"], rain).get("clip", "")) == "cast_self", "pick: rain (targeting self) is cast_self")
	var bash: Ability = Ability.from_dict(AbilityDatabase.get_ability_data("shield_bash"))
	check(Rig2Bridge.cast_pick_for(gf["host"], bash).is_empty(), "pick: shield_bash (physical, melee) has no clip")
	check(str(Rig2Bridge.cast_pick_for(gf["host"], null).get("clip", "")) == "cast", "pick: no ability (adopted mid-cast): cast on the current hand")
	free_host(gf)


# ------------------------------------------------------------------------ 5 phase

func test_phase() -> void:
	for d: float in [0.3, 1.0, 2.0]:
		var g: Dictionary = make()
		var bridge: Rig2Bridge = g["bridge"]
		var an: RigAnimator = bridge.animator()
		var aa: FakeAA = g["aa"]
		var host: FakeHost = g["host"]
		var mk: Dictionary = RigClips.marks("cast")
		var ln: float = RigClips.length("cast")
		var tag: String = "phase D %.1f:" % d
		begin_cast(g, spell("point", d), d)
		aa.is_attacking = true
		check(bridge.attack_clip(host) == "", tag + " attack_clip is \"\" during a cast")
		var worst: float = 0.0
		var n: int = int(ceil(d / DT))
		for i: int in n:
			aa.attack_timer = minf(float(i) * DT, d)
			bridge.sync(host, DT)
			var want: float = RigPose.cast_time(mk, ln, RigPose.PHASE_WINDUP, aa.attack_timer / d, d)
			worst = maxf(worst, absf(an.action_time() - want))
		check(bridge.casting() and an.action() == "cast", tag + " the cast clip plays (%s)" % an.action())
		check(worst < 1e-9, tag + " every windup frame is cast_time of the animator's timer (off %.9f)" % worst)
		set_state(g, RigPose.PHASE_CAST_RELEASE, 0.0)
		aa.is_attacking = true
		aa.is_casting = true
		bridge.sync(host, DT)
		check(absf(an.action_time() - float(mk["windup_end"])) < 1e-9, tag + " the 4 -> 5 frame is windup_end (%.4f)" % an.action_time())
		aa.attack_timer = 0.1
		bridge.sync(host, DT)
		check(absf(an.action_time() - float(mk["hit"])) < 1e-9, tag + " release 0.5 is hit (%.4f)" % an.action_time())
		set_state(g, RigPose.PHASE_CAST_RECOVERY, 0.15)
		aa.is_attacking = true
		aa.is_casting = true
		bridge.sync(host, DT)
		var se: float = float(mk["strike_end"])
		check(absf(an.action_time() - (se + (ln - se) * 0.5)) < 1e-9, tag + " recovery 0.5 is halfway to the end")
		set_state(g, RigPose.PHASE_IDLE, 0.0)
		bridge.sync(host, DT)
		check(not bridge.casting() and an.action() == "", tag + " over at IDLE")
		steps(g, 12)
		check(an.action_weight() == 0.0 and an.resting(), tag + " blended out and resting")
		free_host(g)


func test_pause_interrupt() -> void:
	var g: Dictionary = make()
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	begin_cast(g, spell(), 1.0)
	var aa: FakeAA = g["aa"]
	aa.attack_timer = 0.5
	steps(g, 10)
	var t: float = an.action_time()
	var w: float = an.action_weight()
	get_tree().paused = true
	steps(g, 6, 0.1)
	check(an.action_time() == t and an.action_weight() == w, "pause: the cast holds still (%.4f, %.3f)" % [an.action_time(), an.action_weight()])
	get_tree().paused = false
	set_state(g, RigPose.PHASE_IDLE, 0.0)
	steps(g, 1, 0.06)
	check(an.action_weight() > 0.0 and an.action_weight() < 1.0 and an.action_time() == t, "interrupt: blending out, the clip time held")
	steps(g, 1, 0.14)
	check(an.action_weight() == 0.0 and not bridge.casting(), "interrupt: back to the base pose within 0.2 s")
	free_host(g)


# ------------------------------------------------------------------------- 6 busy

func test_busy() -> void:
	var was_cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.view_cull = true
	var g: Dictionary = make("longsword")
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	bridge.auto_lod = true
	bridge.drives_holders = true
	steps(g, 3)
	host.position = FAR
	steps(g, 3)
	var u0: int = an.updates
	steps(g, 5)
	check(an.updates == u0 and not bridge.in_view(), "busy: idle out of view, nothing posed (%d)" % (an.updates - u0))
	begin_cast(g, spell(), 1.0)
	check(bridge._busy(host), "busy: a CAST_* state is busy")
	u0 = an.updates
	steps(g, 10)
	check(an.updates == u0 + 10, "busy: casting out of view, posed every frame (drives_holders: gameplay) (%d)" % (an.updates - u0))
	check(an.action() == "cast_left", "busy: and the clip plays (%s)" % an.action())
	set_state(g, RigPose.PHASE_IDLE, 0.0)
	steps(g, 20)
	check(not bridge._busy(host), "busy: not after the cast")
	free_host(g)
	Rig2Bridge.view_cull = was_cull


func test_open_hand() -> void:
	var g: Dictionary = make("spell")
	var bridge: Rig2Bridge = g["bridge"]
	var rig: RigCharacter = bridge.rig()
	steps(g, 2)
	check(rig.hand_pose("r") == "grip", "open hand: a hand holding a spell grips (%s)" % rig.hand_pose("r"))
	begin_cast(g, spell(), 1.0)
	steps(g, 2)
	check(bridge.cast_clip() == "cast" and rig.hand_pose("r") == "open", "open hand: it opens while the cast plays (%s)" % rig.hand_pose("r"))
	set_state(g, RigPose.PHASE_IDLE, 0.0)
	steps(g, 2)
	check(rig.hand_pose("r") == "grip", "open hand: and grips again after (%s)" % rig.hand_pose("r"))
	free_host(g)
	var g2: Dictionary = make("longsword")
	var r2: RigCharacter = (g2["bridge"] as Rig2Bridge).rig()
	begin_cast(g2, spell(), 1.0)
	steps(g2, 2)
	check(r2.hand_pose("r") == "grip", "open hand: the sword hand stays closed while the off hand casts")
	free_host(g2)


# ----------------------------------------------------------------------- 7 flinch

func test_flinch() -> void:
	var pair: Array = []
	for j: int in 2:
		var g: Dictionary = make()
		begin_cast(g, spell(), 1.0)
		steps(g, 2)
		set_state(g, RigPose.PHASE_CAST_RELEASE, 0.1)
		var aa: FakeAA = g["aa"]
		aa.is_attacking = true
		aa.is_casting = true
		steps(g, 8)
		pair.append(g)
	var ga: Dictionary = pair[0]
	var gb: Dictionary = pair[1]
	var ba: Rig2Bridge = ga["bridge"]
	var bb: Rig2Bridge = gb["bridge"]
	var hb: FakeHost = gb["host"]
	hb.damaged_by.emit(null, hb.global_position + Vector2(40, -30), 8.0)
	check(bb.animator().flinching(), "flinch: a hit during a cast flinches")
	steps(ga, 4)
	steps(gb, 4)
	var xa: Array[Transform2D] = posed_all(ba.rig())
	var xb: Array[Transform2D] = posed_all(bb.rig())
	var moved: String = ""
	for i: int in xa.size():
		if i != RigPose.X_HEAD and not xf_same(xa[i], xb[i], 1e-9):
			moved += " " + RigPose.POSED[i]
	check(moved == "", "flinch: at the cast's hit everything but the head is bit-identical%s" % moved)
	check(xa[RigPose.X_HEAD].origin.distance_to(xb[RigPose.X_HEAD].origin) > 0.5, "flinch: the head reacts")
	free_host(ga)
	free_host(gb)


# ------------------------------------------------------------------------ 8 flick

func test_flick() -> void:
	var g: Dictionary = make()
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	var am: FakeAM = g["am"]
	steps(g, 2)
	var n0: int = Rig2Bridge.flick_count
	am.cast_committed.emit(spell("point", 0.0, {"spell": 1, "charm": 1, "Occult": 1}))
	check(bridge.flicking() and Rig2Bridge.flick_count == n0 + 1, "flick: an instant spell starts the flick")
	steps(g, 6)
	check(an.action() == "cast" and an.action_weight() > 0.5, "flick: the cast clip plays (%s %.2f)" % [an.action(), an.action_weight()])
	check(bridge._busy(g["host"]), "flick: busy while it plays")
	var t0: float = an.action_time()
	check(t0 >= float(RigClips.marks("cast")["windup_end"]) - 1e-9, "flick: from the release on (t %.3f)" % t0)
	steps(g, 30)
	check(not bridge.flicking(), "flick: over after 0.5 s")
	steps(g, 12)
	check(an.action_weight() == 0.0, "flick: blended out")
	am.cast_committed.emit(spell("point", 0.0, {"physical": 2, "melee": 2, "Martial": 1}))
	check(not bridge.flicking(), "flick: none for shield_bash-like (physical, melee)")
	am.cast_committed.emit(spell("point", 0.0, {"spell": 1, "item_proc": 1}))
	check(not bridge.flicking(), "flick: none for an item proc")
	am.cast_committed.emit(spell("point", 1.0))
	check(not bridge.flicking(), "flick: none for a timed spell (its CAST_* states drive it)")
	# a timed cast overrides a flick
	am.cast_committed.emit(spell("point", 0.0))
	steps(g, 2)
	begin_cast(g, spell(), 1.0)
	steps(g, 1)
	check(not bridge.flicking() and bridge.casting(), "flick: a timed cast takes over")
	free_host(g)


# ------------------------------------------------------------------------ 9 death

func test_death() -> void:
	var g: Dictionary = make("spell")
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	var host: FakeHost = g["host"]
	begin_cast(g, spell(), 1.0)
	var aa: FakeAA = g["aa"]
	aa.attack_timer = 0.1
	steps(g, 8)
	var shown: PackedFloat64Array = an._flat.duplicate()
	check(an.action() == "cast", "death: mid-gather")
	host.hp = 0
	host.character_died.emit()
	steps(g, 1, 0.0)
	check(an.dying() and not bridge.casting() and not bridge.flicking(), "death: the cast is dropped, the death clip plays")
	check(an._death_w >= 1.0 or an._death_from == shown, "death: blended in from the cast frame shown")
	free_host(g)


# ---------------------------------------------------------------------- 9b restart

## The biggest move of any posed bone's origin between two frames, in world px.
func posed_jump(rig: RigCharacter, a: Array[Transform2D], b: Array[Transform2D]) -> float:
	var worst: float = 0.0
	for i: int in mini(a.size(), b.size()):
		worst = maxf(worst, a[i].origin.distance_to(b[i].origin))
	return worst * rig.world_scale()


## A new cast while the last one is still in its CAST_RELEASE / RECOVERY (AbilityManager
## lets it start once current_cast clears at the windup's end): the animator never leaves
## its CAST_* states. The bridge picks the new cast's clip, mask and hands, and the arm
## blends to it from the frame on screen instead of snapping to the clip's start.
func test_restart() -> void:
	# the reference: the biggest one-frame move of a whole cast played straight through
	var g0: Dictionary = make()
	steps(g0, 3)
	begin_cast(g0, spell(), 0.6)
	var aa0: FakeAA = g0["aa"]
	var ref: float = 0.0
	var bridge0: Rig2Bridge = g0["bridge"]
	var rig0: RigCharacter = bridge0.rig()
	var prev0: Array[Transform2D] = posed_all(rig0)
	for i: int in 66:
		var tt: float = float(i) * DT
		if tt < 0.6:
			set_state(g0, RigPose.PHASE_CAST_WINDUP, tt)
		elif tt < 0.8:
			set_state(g0, RigPose.PHASE_CAST_RELEASE, tt - 0.6)
		else:
			set_state(g0, RigPose.PHASE_CAST_RECOVERY, minf(tt - 0.8, 0.3))
		aa0.is_attacking = true
		aa0.is_casting = true
		steps(g0, 1)
		var now0: Array[Transform2D] = posed_all(rig0)
		ref = maxf(ref, posed_jump(rig0, prev0, now0))
		prev0 = now0
	free_host(g0)
	var lim: float = ref
	print("INFO restart: a straight cast moves at most %.2f px a frame; the restart's limit" % ref)
	# a self cast at its hit, then a targeted cast: cast_self -> cast, back to CAST_WINDUP
	for case: Array in [["self -> point (release)", "self", RigPose.PHASE_CAST_RELEASE, 0.1, "point", "cast"],
			["point -> point (recovery)", "point", RigPose.PHASE_CAST_RECOVERY, 0.05, "point", "cast"],
			["point -> self (windup end)", "point", RigPose.PHASE_CAST_WINDUP, 0.6, "self", "cast_self"]]:
		var g: Dictionary = make()
		var bridge: Rig2Bridge = g["bridge"]
		var an: RigAnimator = bridge.animator()
		var aa: FakeAA = g["aa"]
		var tag: String = "restart %s:" % str(case[0])
		steps(g, 3)
		begin_cast(g, spell(str(case[1]), 0.6), 0.6)
		for i: int in 36:
			aa.attack_timer = minf(float(i) * DT, 0.6)
			steps(g, 1)
		if int(case[2]) != RigPose.PHASE_CAST_WINDUP:
			set_state(g, int(case[2]), float(case[3]))
			aa.is_attacking = true
			aa.is_casting = true
			steps(g, 4)
		var old_clip: String = bridge.cast_clip()
		var n0: int = Rig2Bridge.cast_count
		var r0: int = an.restarts
		begin_cast(g, spell(str(case[4]), 0.6), 0.6)
		var jump: float = 0.0
		var first: float = 0.0
		var rig: RigCharacter = bridge.rig()
		var prev: Array[Transform2D] = posed_all(rig)
		for i: int in 30:
			aa.attack_timer = minf(float(i) * DT, 0.6)
			steps(g, 1)
			if i == 0:
				check(bridge.cast_clip() == str(case[5]) and an.action() == str(case[5]),
					tag + " the new cast's clip is picked on its first frame (%s -> %s, animator %s)" % [old_clip, bridge.cast_clip(), an.action()])
				check(Rig2Bridge.cast_count == n0 + 1, tag + " counted as a new cast (%d)" % (Rig2Bridge.cast_count - n0))
				check(an.restarts == r0 + 1 and an.restarting(), tag + " it blends from the frame shown")
			var now: Array[Transform2D] = posed_all(rig)
			var j: float = posed_jump(rig, prev, now)
			if i == 0:
				first = j
			jump = maxf(jump, j)
			prev = now
		print("INFO %s first frame %.2f px, worst %.2f px" % [tag, first, jump])
		check(first <= 4.0, tag + " no snap: the first frame of the new cast moves %.2f px (limit 4)" % first)
		check(jump <= lim, tag + " then no faster than a cast itself moves: %.2f px a frame (limit %.2f)" % [jump, lim])
		check(not an.restarting(), tag + " the blend is over within %.2f s" % RigAnimator.CAST_RESTART)
		free_host(g)
	# the aim: held once the host lets go of it at the windup's end, out with the clip
	var ga: Dictionary = make()
	var ba: Rig2Bridge = ga["bridge"]
	var ha: FakeHost = ga["host"]
	var aaa: FakeAA = ga["aa"]
	var ra: RigCharacter = ba.rig()
	steps(ga, 3)
	ha.aim = ha.global_position + Vector2(0, -100).rotated(deg_to_rad(-35.0))
	begin_cast(ga, spell(), 0.6)
	var worst_turn: float = 0.0
	var most: float = 0.0
	var prev_r: float = ra.posed_at(RigPose.X_TORSO).get_rotation()
	var r_idle: float = prev_r
	for i: int in 80:
		var tt: float = float(i) * DT
		if tt < 0.6:
			set_state(ga, RigPose.PHASE_CAST_WINDUP, tt)
		elif tt < 0.8:
			ha.aim = null        # AbilityManager's cast_completed: _rig_ik_release
			set_state(ga, RigPose.PHASE_CAST_RELEASE, tt - 0.6)
		elif tt < 1.1:
			set_state(ga, RigPose.PHASE_CAST_RECOVERY, tt - 0.8)
		else:
			set_state(ga, RigPose.PHASE_IDLE, 0.0)
		if tt < 1.1:
			aaa.is_attacking = true
			aaa.is_casting = true
		steps(ga, 1)
		var r: float = ra.posed_at(RigPose.X_TORSO).get_rotation()
		if tt >= 0.55:       # from the end of the windup on (the windup's own turn-in is the clip's)
			worst_turn = maxf(worst_turn, absf(rad_to_deg(angle_difference(prev_r, r))))
		most = maxf(most, absf(rad_to_deg(angle_difference(r_idle, r))))
		prev_r = r
	check(most > 20.0, "restart aim: the torso turned toward the target (%.1f deg)" % most)
	check(worst_turn <= 8.0, "restart aim: no snap back when the aim point goes at the windup's end (%.1f deg a frame from then on)" % worst_turn)
	check(absf(rad_to_deg(angle_difference(r_idle, prev_r))) < 0.5, "restart aim: back to facing after the cast")
	free_host(ga)
	# the same clip, the windup again with no later state and no timer gone back:
	# only ability_manager's cast_committed (a timed spell) tells it is a new cast
	var g2: Dictionary = make()
	var b2: Rig2Bridge = g2["bridge"]
	var am2: FakeAM = g2["am"]
	var host2: FakeHost = g2["host"]
	begin_cast(g2, spell("self", 1.0), 1.0)
	steps(g2, 3)
	check(b2.cast_clip() == "cast_self", "restart committed: the first cast is cast_self (%s)" % b2.cast_clip())
	am2.cast_committed.emit(spell("point", 1.0))
	am2.current_cast = {"ability": spell("point", 1.0), "target_position": host2.global_position + Vector2(0, -100)}
	steps(g2, 1)
	check(b2.cast_clip() == "cast", "restart committed: a timed cast_committed re-picks (%s)" % b2.cast_clip())
	var n2: int = Rig2Bridge.cast_count
	steps(g2, 5)
	check(Rig2Bridge.cast_count == n2 and b2.cast_clip() == "cast", "restart committed: once, not every frame")
	am2.cast_committed.emit(spell("point", 0.0))
	steps(g2, 1)
	check(Rig2Bridge.cast_count == n2, "restart committed: an instant spell does not restart a timed cast")
	free_host(g2)


# --------------------------------------------------------------------------- 10 PC

var _pc_log: PackedStringArray = PackedStringArray()
var _pc_f0: int = 0


func _pc_sig(what: String, c: ProceduralCharacter, ability: Variant) -> void:
	var aid: String = str((ability as Ability).id) if ability is Ability else "?"
	_pc_log.append("f=%d %s %s pos=%s rot=%.4f hp=%d" % [Engine.get_process_frames() - _pc_f0, what, aid,
		str(c.global_position.round()), c.rotation, int(c.current_health) if "current_health" in c else 0])


func _spawn_pc() -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	c.position = Vector2.ZERO
	add_child(c)
	TopDownCharacterDatabase.build_character(c, "default_human", {"race": "human", "gender": "male"})
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	c.npc_unlimited_resources = true
	for i: int in 20:
		await get_tree().process_frame
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	return c


## Cast and wait for the cast to end (completed / interrupted / failed) or `frames` frames,
## watching the flag-on picture each frame. Returns the per-cast stats.
func _pc_cast(c: ProceduralCharacter, id: String, target: Vector2, free: bool, frames: int, interrupt_at: int = -1) -> Dictionary:
	var st: Dictionary = {"clip": 0, "ik_fwd": 0, "ik_world": 0, "held_ik": 0, "cast_frames": 0, "clip_name": "",
		"rot0": c.rotation, "after_ik": 0, "after_w": 0.0, "done": false, "arm_w": 0.0}
	var ab: Ability = Ability.from_dict(AbilityDatabase.get_ability_data(id))
	var done: Array = [false]
	var cb := func(_a: Variant, _b: Variant) -> void: done[0] = true
	c.cast_completed.connect(cb)
	c.cast_interrupted.connect(cb)
	c.cast_failed.connect(cb)
	_pc_log.append("f=%d CAST %s at %s free=%s" % [Engine.get_process_frames() - _pc_f0, id, str(target), str(free)])
	if free:
		c.ability_manager.use_ability(ab, {"position": target, "free": true})
	else:
		c.use_ability(ab, {"position": target})
	for i: int in frames:
		await get_tree().process_frame
		if i == interrupt_at:
			c.ability_manager.cancel_cast("test")
		var state: int = int(c.attack_animator.current_state)
		var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
		if i % 5 == 0:
			_pc_log.append("f=%d %s pos=%s rot=%.4f state=%d" % [Engine.get_process_frames() - _pc_f0, id,
				str(c.global_position.round()), c.rotation, state])
		if bridge != null and c._rig2_on:
			var an: RigAnimator = bridge.animator()
			if state >= RigPose.PHASE_CAST_WINDUP and state <= RigPose.PHASE_CAST_RECOVERY:
				st["cast_frames"] = int(st["cast_frames"]) + 1
				if RigAnimator.CASTS.has(an.action()):
					st["clip"] = int(st["clip"]) + 1
					st["clip_name"] = an.action()
				if c._rig2_ik:
					st["ik_fwd"] = int(st["ik_fwd"]) + 1
				if not bridge._ik_world.is_empty():
					st["ik_world"] = int(st["ik_world"]) + 1
				if c._rig_ik_hand != "":
					st["held_ik"] = int(st["held_ik"]) + 1
				st["arm_w"] = maxf(float(st["arm_w"]), maxf(an.arm_ik_weight("l"), an.arm_ik_weight("r")))
			elif state == RigPose.PHASE_IDLE and not done[0] and int(st["cast_frames"]) > 0:
				# after the recovery, before the impact (a projectile): no IK pops the arm up
				if c._rig2_ik or not bridge._ik_world.is_empty():
					st["after_ik"] = int(st["after_ik"]) + 1
				st["after_w"] = maxf(float(st["after_w"]), maxf(an.arm_ik_weight("l"), an.arm_ik_weight("r")))
		if done[0] and state == RigPose.PHASE_IDLE:
			break
	st["done"] = done[0]
	st["rot1"] = c.rotation
	c.cast_completed.disconnect(cb)
	c.cast_interrupted.disconnect(cb)
	c.cast_failed.disconnect(cb)
	for i: int in 30:
		await get_tree().process_frame
	return st


## oil_well, and rain cast from the cast_completed of it (the animator is still in the
## first cast's CAST_RELEASE: it goes back to CAST_WINDUP with no IDLE frame between).
## With the flag on: the clips shown, the casts the bridge counted, the biggest one-frame
## move of the posed bones and of the torso's rotation.
func _pc_chain(c: ProceduralCharacter) -> Dictionary:
	var st: Dictionary = {"clips": PackedStringArray(), "casts": 0, "restarts": 0, "jump": 0.0,
		"torso": 0.0, "idle_between": false, "done": 0, "restart_jump": -1.0}
	var a1: Ability = Ability.from_dict(AbilityDatabase.get_ability_data("oil_well"))
	var a2: Ability = Ability.from_dict(AbilityDatabase.get_ability_data("rain"))
	var done: Array = [0]
	var second: Array = [false]
	var cb := func(a: Variant, _r: Variant) -> void:
		done[0] = int(done[0]) + 1
		if a == a1 and not bool(second[0]):
			second[0] = true
			_pc_log.append("f=%d CHAIN rain ok=%s state=%d" % [Engine.get_process_frames() - _pc_f0,
				str(c.use_ability(a2, {"position": Vector2(0, -50)})), int(c.attack_animator.current_state)])
	c.cast_completed.connect(cb)
	_pc_log.append("f=%d CAST oil_well chain" % (Engine.get_process_frames() - _pc_f0))
	c.use_ability(a1, {"position": Vector2(-70, -40)})
	var bridge: Rig2Bridge = c._rig2 as Rig2Bridge
	var on: bool = bridge != null and c._rig2_on
	var n0: int = Rig2Bridge.cast_count
	var r0: int = bridge.animator().restarts if on else 0
	var rig: RigCharacter = bridge.rig() if on else null
	var prev: Array[Transform2D] = []
	if on:
		prev = posed_all(rig)
	var prev_rot: float = rig.posed_at(RigPose.X_TORSO).get_rotation() if on else 0.0
	var seen_cast: bool = false
	for i: int in 300:
		await get_tree().process_frame
		var state: int = int(c.attack_animator.current_state)
		if i % 5 == 0:
			_pc_log.append("f=%d chain pos=%s rot=%.4f state=%d" % [Engine.get_process_frames() - _pc_f0,
				str(c.global_position.round()), c.rotation, state])
		var in_cast: bool = state >= RigPose.PHASE_CAST_WINDUP and state <= RigPose.PHASE_CAST_RECOVERY
		if in_cast:
			seen_cast = true
		elif seen_cast and int(done[0]) < 2:
			st["idle_between"] = true
		if on:
			var an: RigAnimator = bridge.animator()
			var clips: PackedStringArray = st["clips"]
			if an.action() != "" and (clips.is_empty() or clips[clips.size() - 1] != an.action()):
				clips.append(an.action())
				st["clips"] = clips
			var now: Array[Transform2D] = posed_all(rig)
			st["jump"] = maxf(float(st["jump"]), posed_jump(rig, prev, now))
			var rot: float = rig.posed_at(RigPose.X_TORSO).get_rotation()
			st["torso"] = maxf(float(st["torso"]), absf(rad_to_deg(angle_difference(prev_rot, rot))))
			if an.restarts - r0 == 2 and float(st["restart_jump"]) < 0.0:
				st["restart_jump"] = posed_jump(rig, prev, now)
			prev = now
			prev_rot = rot
		if int(done[0]) >= 2 and state == RigPose.PHASE_IDLE:
			break
	st["done"] = int(done[0])
	st["casts"] = Rig2Bridge.cast_count - n0
	st["restarts"] = (bridge.animator().restarts - r0) if on else 0
	c.cast_completed.disconnect(cb)
	for i: int in 30:
		await get_tree().process_frame
	return st


func _pc_run(on: bool) -> Dictionary:
	Rig2Bridge.force_enabled = on
	_pc_log = PackedStringArray()
	var c: ProceduralCharacter = await _spawn_pc()
	_pc_f0 = Engine.get_process_frames()
	c.cast_started.connect(func(a: Variant, _p: Variant) -> void: _pc_sig("STARTED", c, a))
	c.cast_completed.connect(func(a: Variant, _r: Variant) -> void: _pc_sig("COMPLETED", c, a))
	c.cast_interrupted.connect(func(a: Variant, _r: Variant) -> void: _pc_sig("INTERRUPTED", c, a))
	c.cast_failed.connect(func(a: Variant, _r: Variant) -> void: _pc_sig("FAILED", c, a))
	var out: Dictionary = {"on": c._rig2_on}
	out["oil"] = await _pc_cast(c, "oil_well", Vector2(70, -40), false, 150)
	out["fire"] = await _pc_cast(c, "fireball", Vector2(-40, -160), false, 400)
	out["rain"] = await _pc_cast(c, "rain", Vector2(0, -50), false, 200)
	out["free"] = await _pc_cast(c, "oil_well", Vector2(-60, -60), true, 150)
	out["cut"] = await _pc_cast(c, "oil_well", Vector2(60, 60), false, 150, 20)
	var fl0: int = Rig2Bridge.flick_count
	out["instant"] = await _pc_cast(c, "magnetic_pull", Vector2(0, -80), false, 60)
	out["flicks"] = Rig2Bridge.flick_count - fl0
	out["chain"] = await _pc_chain(c)
	out["log"] = _pc_log.duplicate()
	c.queue_free()
	await get_tree().process_frame
	return out


func test_pc() -> void:
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	# warm-up: the first character of a race loads its rig scene on another frame
	for warm: bool in [false, true]:
		Rig2Bridge.force_enabled = warm
		var tmp: ProceduralCharacter = await _spawn_pc()
		tmp.queue_free()
		for i: int in 5:
			await get_tree().process_frame
	var off: Dictionary = await _pc_run(false)
	var on: Dictionary = await _pc_run(true)
	var off2: Dictionary = await _pc_run(false)
	var lo: PackedStringArray = off["log"]
	var ln: PackedStringArray = on["log"]
	var lo2: PackedStringArray = off2["log"]
	var diff: int = 0
	for i: int in maxi(lo.size(), ln.size()):
		var a: String = lo[i] if i < lo.size() else "<none>"
		var b: String = ln[i] if i < ln.size() else "<none>"
		if a != b:
			diff += 1
			if diff <= 6:
				print("  off: %s\n  on:  %s" % [a, b])
	var ctl: int = 0
	for i: int in maxi(lo.size(), lo2.size()):
		if (lo[i] if i < lo.size() else "") != (lo2[i] if i < lo2.size() else ""):
			ctl += 1
	print("INFO pc: %d gameplay log lines; COMPLETED %d, INTERRUPTED %d" % [lo.size(), _count(lo, "COMPLETED"), _count(lo, "INTERRUPTED")])
	check(ctl == 0, "pc control: flag off twice gives the same gameplay log (%d lines differ)" % ctl)
	check(diff == 0, "pc A/B: flag on gives the identical gameplay log: cast signal frames, position, facing (%d lines differ)" % diff)
	check(_count(lo, "COMPLETED") >= 4 and _count(lo, "INTERRUPTED") >= 1, "pc: the casts complete and one is interrupted")
	check(bool(on["on"]), "pc: flag on, the new rig is the picture")
	var oil: Dictionary = on["oil"]
	print("INFO pc on: oil %s | fire %s | rain %s | free %s | cut %s | instant %s flicks=%d" % [str(oil), str(on["fire"]), str(on["rain"]),
		str(on["free"]), str(on["cut"]), str(on["instant"]), int(on["flicks"])])
	for key: String in ["oil", "fire", "rain", "cut"]:
		var st: Dictionary = on[key]
		var cf: int = int(st["cast_frames"])
		check(cf > 10, "pc %s: the animator went through its cast states (%d frames)" % [key, cf])
		check(int(st["clip"]) >= cf - 2, "pc %s: the cast clip plays through them (%d of %d, %s)" % [key, int(st["clip"]), cf, str(st["clip_name"])])
		check(int(st["ik_fwd"]) == 0 and int(st["ik_world"]) == 0 and float(st["arm_w"]) == 0.0,
			"pc %s: no arm IK forwarded during the clip (%d frames, world %d, weight %.2f)" % [key, int(st["ik_fwd"]), int(st["ik_world"]), float(st["arm_w"])])
		check(int(st["held_ik"]) > 0, "pc %s: the game still holds its cast arm (_rig_ik_hand, %d frames) for the facing" % [key, int(st["held_ik"])])
	check(str((on["rain"] as Dictionary)["clip_name"]) == "cast_self", "pc rain: cast_self (%s)" % str((on["rain"] as Dictionary)["clip_name"]))
	check(str(oil["clip_name"]) == "cast", "pc oil_well: cast (%s)" % str(oil["clip_name"]))
	check(absf(angle_difference(float(oil["rot0"]), float(oil["rot1"]))) > 0.3, "pc oil_well: the body turned to the target (%.2f -> %.2f)" % [float(oil["rot0"]), float(oil["rot1"])])
	var fire: Dictionary = on["fire"]
	check(int(fire["after_ik"]) == 0 and float(fire["after_w"]) == 0.0, "pc fireball: after the recovery, until the impact, no IK pops the arm (%d frames, weight %.2f)" % [int(fire["after_ik"]), float(fire["after_w"])])
	var fr: Dictionary = on["free"]
	check(int(fr["cast_frames"]) > 10 and int(fr["clip"]) == 0 and int(fr["ik_fwd"]) == 0 and float(fr["arm_w"]) == 0.0,
		"pc free cast: no clip and no IK (%d frames, clip %d, ik %d)" % [int(fr["cast_frames"]), int(fr["clip"]), int(fr["ik_fwd"])])
	var ch: Dictionary = on["chain"]
	print("INFO pc chain: %s" % str(ch))
	check(int(ch["done"]) == 2 and not bool(ch["idle_between"]), "pc chain: rain cast from oil_well's cast_completed, no IDLE frame between (done %d)" % int(ch["done"]))
	check(str(ch["clips"]) == str(PackedStringArray(["cast", "cast_self"])), "pc chain: the second cast plays its own clip (%s)" % str(ch["clips"]))
	# (the first restart: oil_well starts while the instant spell's flick still blends out)
	check(int(ch["casts"]) == 2 and int(ch["restarts"]) == 2, "pc chain: two casts picked, each blended from the frame shown (%d, %d)" % [int(ch["casts"]), int(ch["restarts"])])
	check(float(ch["restart_jump"]) >= 0.0 and float(ch["restart_jump"]) <= 4.0, "pc chain: no snap when rain takes over (%.2f px on that frame)" % float(ch["restart_jump"]))
	check(float(ch["torso"]) <= 10.0, "pc chain: the torso never turns more than 10 degrees a frame (%.1f; the aim is held past the windup)" % float(ch["torso"]))
	check(int(on["flicks"]) == 1 and int(off["flicks"]) == 0, "pc instant magnetic_pull: one flick with the flag on, none off (%d / %d)" % [int(on["flicks"]), int(off["flicks"])])


func _count(log: PackedStringArray, word: String) -> int:
	var n: int = 0
	for l: String in log:
		if l.contains(" " + word + " "):
			n += 1
	return n
