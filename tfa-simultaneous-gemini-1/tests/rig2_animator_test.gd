extends Node2D
# RigAnimator + Rig2Bridge gate (docs/design/rig2_animation.md 5, 6, 8). Headless-safe:
# reads state, transforms and node counts, no pixels.
#  1. FLAG       Rig2Bridge.flag_value on argument lists; enabled() through the test
#                switch and ProjectSettings "rig2/enabled".
#  2. IDS        game id / item_data -> Rigs/items id, with "" for no pack; character
#                -> Rigs/races pack; build() falls back to null (race without a pack,
#                a host without a rig scene, strict item without a pack).
#  3. LOCOMOTION idle / walk by speed, 0.12 s cross-blend, distance-driven walk clock.
#  4. ATTACK     for the five gameplay duration sets a stub AttackAnimator is stepped
#                through WINDUP / STRIKE / RECOVERY: the clip time is RigPose.phase_time
#                of the phase, the "hit" mark lands exactly at STRIKE 0.5 (the melee
#                contact frame), and the pose applied there IS the clip's hit pose on
#                the channels it drives. A stale attack_progress on a phase's first
#                frame does not leak. Interrupt returns to base inside 0.2 s.
#  5. LAYERING   a swing over a walk keeps the feet walking; unknown action = no-op.
#  6. BRIDGE     worn items follow the host, the held weapon is never drawn by the rig,
#                fists close, anchors carry no scale or skew and move in a swing,
#                holder z 18, facing offset, death hides, pause freezes the clocks.
#  7. IK         a world target moves the hand onto it; release ramps out.
#  8. LOD        set_lod(n) poses every n-th update and keeps real time.
#  9. LEAK       rebuild and free leave no node behind.
# 14. VIEW       (auto_lod, the game's mode) out of view: death is noticed at once,
#                equipment on the first frame back in view, before the pose.
# 15. SHOWN      a hidden character is right the instant it is shown: pose, weapon.
# 16. RATES      standing 1 in IDLE_LOD; every frame while walking, blending back to
#                idle, attacking; a turning character's weapon turns every frame;
#                zoomed out below FAR_ZOOM every rate is halved.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_animator_test.tscn
# Prints `PASS rig2_animator_test checks=<n>` or `FAIL ...`; exit code 1 on failure.

const DURATIONS: Dictionary = {
	"slashing": [0.18, 0.10, 0.22],
	"piercing": [0.22, 0.06, 0.25],
	"bludgeoning": [0.28, 0.08, 0.30],
	"ranged_arrow": [0.35, 0.05, 0.25],
	"ranged_bullet": [0.20, 0.06, 0.20],
}
const METHODS: Array[String] = ["set_moving", "actions", "play_action", "set_arm_ik", "clear_arm_ik", "garments",
	"set_garment", "equipment", "set_equipment", "grip_anchor", "holder_z", "rig", "animator", "sync", "build",
	"set_lod", "unsupported"]
const MIN_CHECKS: int = 830
const EPS: float = 1e-9

var fails: int = 0
var checks: int = 0
var finished_count: int = 0


class FakeAA:
	extends Node
	var current_state: int = 0
	var attack_progress: float = 0.0
	var attack_timer: float = 0.0
	var windup_duration: float = 0.18
	var strike_duration: float = 0.10
	var recovery_duration: float = 0.22
	var current_damage_type: String = "slashing"
	var is_attacking: bool = false


class FakeAAOld:   # an animator that only publishes state + progress
	extends Node
	var current_state: int = 0
	var attack_progress: float = 0.0
	var current_damage_type: String = "slashing"


class FakeWeapon:
	extends Node2D
	var id: String = ""
	var two: bool = false
	var sprite: Sprite2D = null      # the picture, as WeaponShape has it
	func is_two_handed() -> bool:
		return two


class FakeHost:
	extends Node2D
	var race_id: String = "human"
	var gender: String = "male"
	var rig_scene_path: String = "res://RigCharacters/human/CharacterMesh.tscn"
	var body_size_mod: float = 1.0
	var head_equipment: Node = null
	var torso_equipment: Node = null
	var back_equipment: Node = null
	var legs_equipment: Node = null
	var feet_equipment: Node = null
	var current_main_hand_item: Node2D = null
	var current_off_hand_item: Node2D = null
	var main_hand_holder: Node2D = null
	var off_hand_holder: Node2D = null
	var current_hand: String = "Main"
	var is_moving: bool = false
	var attack_animator: Node = null
	var hp: int = 10
	func is_alive() -> bool:
		return hp > 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL ", what)


func near(a: float, b: float, tol: float = 1e-6) -> bool:
	return absf(a - b) <= tol


func shape(owner_node: Node, game_id: String, display: String = "") -> Node:
	var n: Node = Node.new()
	n.set_meta("item_data", {"id": game_id, "display_name": display})
	owner_node.add_child(n)
	return n


func weapon(owner_node: Node, game_id: String, two: bool = false) -> FakeWeapon:
	var w: FakeWeapon = FakeWeapon.new()
	w.id = game_id
	w.two = two
	owner_node.add_child(w)
	return w


func _ready() -> void:
	await get_tree().process_frame
	Rig2Bridge.force_enabled = false
	Rig2Bridge.strict_items = true
	test_flag()
	test_ids()
	test_locomotion()
	test_attack()
	test_layering()
	test_bridge()
	test_ik()
	test_lod()
	test_flat()
	test_setup_reset()
	test_weapon_picture()
	test_standby_before_tree()
	await test_view_death_equipment()
	await test_hidden_then_shown()
	await test_pose_rates()
	await test_leak()
	if checks < MIN_CHECKS:
		fails += 1
		print("FAIL only %d checks ran (expected >= %d)" % [checks, MIN_CHECKS])
	if fails == 0:
		print("PASS rig2_animator_test checks=%d" % checks)
	else:
		print("FAIL rig2_animator_test fails=%d checks=%d" % [fails, checks])
	get_tree().quit(1 if fails > 0 else 0)


# ------------------------------------------------------------------------ 1 flag

func test_flag() -> void:
	check(Rig2Bridge.flag_value(PackedStringArray()) == -1, "flag: no args says nothing")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2"])) == 1, "flag: --rig2 is on")
	check(Rig2Bridge.flag_value(PackedStringArray(["--smoke", " --rig2 "])) == 1, "flag: --rig2 among others")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2x", "rig2", "--rig", "-rig2"])) == -1, "flag: near misses say nothing")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2=1"])) == 1, "flag: --rig2=1")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2=TRUE"])) == 1, "flag: --rig2=TRUE")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2=0"])) == 0, "flag: --rig2=0 is off")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2=banana"])) == -1, "flag: junk value says nothing")
	check(Rig2Bridge.flag_value(PackedStringArray(["--no-rig2"])) == 0, "flag: --no-rig2 is off")
	check(Rig2Bridge.flag_value(PackedStringArray(["--rig2", "--no-rig2"])) == 0, "flag: last one wins (off)")
	check(Rig2Bridge.flag_value(PackedStringArray(["--no-rig2", "--rig2"])) == 1, "flag: last one wins (on)")
	# this run has no --rig2 and no override.cfg setting, unless the caller passed one
	var cmd: int = Rig2Bridge.flag_value(OS.get_cmdline_user_args())
	var had: Variant = ProjectSettings.get_setting(Rig2Bridge.SETTING, null)
	ProjectSettings.set_setting(Rig2Bridge.SETTING, null)
	check(Rig2Bridge.enabled() == (cmd == 1), "enabled(): default follows the command line only")
	Rig2Bridge.force_enabled = true
	check(Rig2Bridge.enabled() == (cmd != 0), "enabled(): the test switch turns it on")
	Rig2Bridge.force_enabled = false
	ProjectSettings.set_setting(Rig2Bridge.SETTING, true)
	check(Rig2Bridge.enabled() == (cmd != 0), "enabled(): ProjectSettings rig2/enabled turns it on")
	ProjectSettings.set_setting(Rig2Bridge.SETTING, false)
	check(Rig2Bridge.enabled() == (cmd == 1), "enabled(): rig2/enabled=false is off")
	ProjectSettings.set_setting(Rig2Bridge.SETTING, had)


# ------------------------------------------------------------------------- 2 ids

func test_ids() -> void:
	check(Rig2Bridge.rig_item_id("peasant's_stained_shirt") == "peasants_stained_shirt", "id: apostrophe shirt")
	check(Rig2Bridge.rig_item_id("breastplate_2") == "breastplate", "id: breastplate_2")
	check(Rig2Bridge.rig_item_id("leather_boots") == "leather_boot", "id: leather_boots")
	check(Rig2Bridge.rig_item_id("golden_crown_helm") == "golden_helm", "id: golden_crown_helm")
	check(Rig2Bridge.rig_item_id("chain_shirt") == "chain_shirt", "id: a pack named as the game id")
	check(Rig2Bridge.rig_item_id("longsword") == "longsword", "id: longsword")
	check(Rig2Bridge.rig_item_id("no_such_item_xyz") == "", "id: unknown -> \"\"")
	check(Rig2Bridge.rig_item_id("") == "", "id: empty -> \"\"")
	check(Rig2Bridge.rig_item_id(null) == "", "id: null -> \"\"")
	check(Rig2Bridge.rig_item_id({"id": "zz_unknown", "display_name": "Leather Armor"}) == "leather_armor", "id: falls to the display name")
	check(Rig2Bridge.rig_item_id({"id": "zz_unknown", "name": "Nothing Like It"}) == "", "id: item_data with no pack")
	# packs
	check(Rig2Bridge.pack_id({"race_id": "human", "gender": "male"}) == "human", "pack: human male")
	check(Rig2Bridge.pack_id({"race_id": "human", "gender": "female"}) == "human_female", "pack: human female")
	check(Rig2Bridge.pack_id({"race_id": "high_elf", "gender": "male"}) == "elf", "pack: high_elf male is `elf` (races.json)")
	check(Rig2Bridge.pack_id({"race_id": "dwarf", "gender": "female"}) == "dwarf_female", "pack: dwarf female")
	check(Rig2Bridge.pack_id({"race_id": "troll", "gender": "male"}) == "", "pack: troll has none")
	check(Rig2Bridge.pack_id({"race_id": "", "gender": "male"}) == "", "pack: no race")
	check(Rig2Bridge.pack_id({"rig_pack": "orc"}) == "orc", "pack: named")
	check(Rig2Bridge.pack_id({"rig_pack": "nope"}) == "", "pack: named but missing")
	check(Rig2Bridge.pack_id({"rig_scene_path": "res://RigCharacters/naga_male/CharacterMesh.tscn"}) == "naga_male", "pack: from the rig scene folder")
	check(Rig2Bridge.pack_id({"race_id": "human", "rig_scene_path": ""}) == "", "pack: a host with an empty rig scene keeps the old path")
	# fallbacks
	check(Rig2Bridge.create({"race_id": "troll", "gender": "male"}) == null, "build: no race pack -> null")
	check(Rig2Bridge.create({"race_id": "human", "equipment": {"torso": "zz_unknown"}}) == null, "build: strict, item without a pack -> null")
	var info: Dictionary = Rig2Bridge.describe({"race_id": "human", "equipment": {"torso": "zz_unknown", "feet": "leather_boots"},
		"held": {"Main": "longsword", "Off": "zz_club"}})
	var wear: Dictionary = info["wear"]
	var missing: PackedStringArray = info["missing"]
	var held: Dictionary = info["held"]
	var grip: Dictionary = info["grip"]
	check(wear == {"feet": "leather_boot"}, "describe: wear maps the boots only")
	check(missing == PackedStringArray(["zz_unknown"]), "describe: the unknown torso is missing")
	check(held == {"l": "", "r": "longsword"}, "describe: held packs (a weapon without one is \"\")")
	check(grip == {"l": true, "r": true}, "describe: both hands hold something")
	Rig2Bridge.strict_items = false
	var data: Dictionary = {"race_id": "human", "equipment": {"torso": "zz_unknown", "feet": "leather_boots"}}
	var loose: Rig2Bridge = Rig2Bridge.create(data)
	check(loose != null, "build: not strict, the unknown item is skipped")
	if loose != null:
		check(loose.rig().worn() == PackedStringArray(["leather_boot"]), "build: not strict wears what has a pack")
		check(loose.unsupported() == PackedStringArray(["zz_unknown"]), "build: not strict lists the undrawn item")
		check(loose.sync(data, 0.016), "sync: not strict stays true")
		loose.free()
	Rig2Bridge.strict_items = true


# ------------------------------------------------------------------ 3 locomotion

func new_rig(pack: String = "human") -> RigCharacter:
	var rig: RigCharacter = RigCharacter.new()
	rig.set_animated(true)
	check(rig.setup(pack), "setup %s" % pack)
	add_child(rig)
	return rig


func test_locomotion() -> void:
	var rig: RigCharacter = new_rig()
	var an: RigAnimator = RigAnimator.new(rig)
	var walk_len: float = RigClips.length("walk")
	check(an.locomotion() == "idle", "loco: starts idle")
	check(an.update(0.016), "loco: update poses")
	check(an.walk_weight() == 0.0, "loco: idle weight 0")
	check(near(an.idle_time(), 0.016), "loco: idle clock runs on time")
	an.set_speed(an.walk_speed_min)
	check(an.locomotion() == "idle", "loco: at the threshold still idle")
	an.set_speed(an.walk_speed_min + 0.01)
	check(an.locomotion() == "walk", "loco: over the threshold walks")
	an.set_speed(90.0)
	an.update(0.06)
	check(near(an.walk_weight(), 0.5), "loco: half-way through the 0.12 s blend (%f)" % an.walk_weight())
	# mid-blend the pose is the mean of the two clips (smoothstep(0.5) = 0.5)
	var mid: Dictionary = an.current_sample()
	var idle_s: Dictionary = RigAnimator.loop_sample("idle", an.idle_time())
	var walk_s: Dictionary = RigAnimator.loop_sample("walk", an.walk_time())
	var m_pos: Dictionary = mid["pos"]
	var i_pos: Dictionary = idle_s["pos"]
	var w_pos: Dictionary = walk_s["pos"]
	var mf: Vector2 = m_pos["foot_l"]
	var i_f: Vector2 = i_pos["foot_l"]
	var wf: Vector2 = w_pos["foot_l"]
	check(wf != i_f, "loco: the two clips differ at this instant")
	check(mf.is_equal_approx((i_f + wf) * 0.5), "loco: the half-way sample is the mean of idle and walk")
	an.update(0.06)
	check(an.walk_weight() == 1.0, "loco: fully walk after 0.12 s")
	var t0: float = an.walk_time()
	an.update(0.1)
	var want: float = fposmod(t0 + 90.0 * 0.1 / an.stride_world * walk_len, walk_len)
	check(near(an.walk_time(), want), "loco: the walk clock advances by distance / stride")
	var full: Dictionary = an.current_sample()
	var f_pos: Dictionary = full["pos"]
	var ws: Dictionary = RigAnimator.loop_sample("walk", an.walk_time())
	var ws_pos: Dictionary = ws["pos"]
	check(f_pos["foot_r"] == ws_pos["foot_r"], "loco: the applied sample is the walk clip")
	# the grid sample is the clip at most one grid step early, and is shared
	var exact: Dictionary = RigClips.sample("walk", floorf(an.walk_time() * RigAnimator.CACHE_HZ) / RigAnimator.CACHE_HZ)
	var e_pos: Dictionary = exact["pos"]
	check(ws_pos["foot_r"] == e_pos["foot_r"], "loco: the cached sample is the clip at its grid step")
	check(is_same(RigAnimator.loop_sample("walk", an.walk_time()), ws), "loco: loop samples are cached")
	check(RigAnimator.loop_index("walk", walk_len) == 0 and RigAnimator.loop_index("walk", walk_len - 0.001) == 47, "loco: the grid wraps with the loop")
	var fk_ref: Dictionary = rig.fk(ws)
	var hx: Transform2D = fk_ref["hand_l"]
	var ro: Vector2 = rig.origin()
	check(rig.posed_xform("hand_l").is_equal_approx(Transform2D(hx.x, hx.y, hx.basis_xform(ro) + hx.origin - ro)), "loco: the cached pose is the FK of that sample")
	# a slower character takes the same stride with slower steps
	var t1: float = an.walk_time()
	an.set_speed(45.0)
	an.update(0.1)
	check(near(fposmod(an.walk_time() - t1, walk_len), 45.0 * 0.1 / an.stride_world * walk_len), "loco: half speed, half the phase")
	an.set_speed(0.0)
	check(an.locomotion() == "idle", "loco: speed 0 selects idle")
	var tw: float = an.walk_time()
	an.update(0.2)
	check(an.walk_weight() == 0.0, "loco: back to idle after the blend")
	check(an.walk_time() == tw, "loco: standing still, the walk clock stands still")
	an.reset()
	check(an.idle_time() == 0.0 and an.walk_time() == 0.0 and an.speed() == 0.0, "loco: reset")
	rig.free()


# ---------------------------------------------------------------------- 4 attack

func test_attack() -> void:
	var host: FakeHost = FakeHost.new()
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	add_child(host)
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	check(bridge != null, "attack: bridge built")
	if bridge == null:
		return
	bridge.auto_sync = false
	bridge.action_finished.connect(func() -> void: finished_count += 1)
	host.add_child(bridge)
	var an: RigAnimator = bridge.animator()
	for hand: String in ["Main", "Off"]:
		host.current_hand = hand
		for dmg: String in DURATIONS:
			var d: Array = DURATIONS[dmg]
			# the speed multipliers the game allows (0.4 .. 3.0) scale the three alike
			for mult: float in [0.4, 1.0, 3.0]:
				aa.current_damage_type = dmg
				aa.windup_duration = float(d[0]) / mult
				aa.strike_duration = float(d[1]) / mult
				aa.recovery_duration = float(d[2]) / mult
				attack_case(host, aa, bridge, an, dmg, hand, "%s/%s x%.1f" % [dmg, hand, mult])
	# interrupt mid-windup
	host.current_hand = "Main"
	aa.current_damage_type = "slashing"
	aa.current_state = RigPose.PHASE_WINDUP
	aa.attack_timer = aa.windup_duration * 0.4
	bridge.sync(host, 0.1)
	var held_t: float = an.action_time()
	check(an.action_weight() == 1.0 and held_t > 0.0, "interrupt: swinging")
	aa.current_state = RigPose.PHASE_IDLE
	bridge.sync(host, 0.06)
	check(an.action_weight() > 0.0 and an.action_weight() < 1.0, "interrupt: blending out")
	check(an.action_time() == held_t, "interrupt: the clip time is held, never advanced by a clock")
	bridge.sync(host, 0.14)
	check(an.action_weight() == 0.0, "interrupt: back to base within 0.2 s")
	var s: Dictionary = an.current_sample()
	var rot: Dictionary = s["rot"]
	var base: Dictionary = RigAnimator.loop_sample("idle", an.idle_time())
	var base_rot: Dictionary = base["rot"]
	check(rot["upperarm_r"] == base_rot["upperarm_r"], "interrupt: the pose is the idle pose again")
	# cast states (4..6) are not melee phases: they play a cast clip (round 3), never a swing
	aa.current_state = 4
	aa.attack_timer = 0.05
	bridge.sync(host, 0.016)
	check(not RigAnimator.ACTIONS.has(an.action()) and RigAnimator.CASTS.has(an.action()),
		"attack: a cast state plays a cast clip, no swing (%s)" % an.action())
	check(RigAnimator.ACTIONS.size() == 9 and not bridge.actions().has("cast") and not bridge.actions().has("cast_self"),
		"attack: the casts are not in ACTIONS / actions() (the old rig's attack list)")
	aa.current_state = RigPose.PHASE_IDLE
	bridge.sync(host, 0.016)
	check(not bridge.casting(), "attack: the cast is over when the state leaves CAST_*")
	bridge.sync(host, 0.2)
	# an animator that only has attack_progress
	var old: FakeAAOld = FakeAAOld.new()
	host.add_child(old)
	host.attack_animator = old
	old.current_state = RigPose.PHASE_STRIKE
	old.attack_progress = 0.5
	bridge.sync(host, 0.016)
	var sm: Dictionary = RigClips.marks("swing_right")
	check(near(an.action_time(), float(sm["hit"]), EPS), "attack: progress-only animator still lands on hit")
	var ph: Array = Rig2Bridge.attack_phase(old)
	check(int(ph[0]) == RigPose.PHASE_STRIKE and float(ph[1]) == 0.5, "attack_phase: state and progress")
	old.current_state = RigPose.PHASE_IDLE
	bridge.sync(host, 0.3)
	# the animator alone: straight phase mapping, and the no-ops
	check(near(an.set_attack("swing_right", RigPose.PHASE_STRIKE, 0.5), float(sm["hit"]), EPS), "set_attack returns the hit time")
	check(near(an.set_attack("thrust", RigPose.PHASE_RECOVERY, 1.0), RigClips.length("thrust"), EPS), "set_attack: recovery ends at the clip's end")
	check(an.set_attack("no_such_clip", RigPose.PHASE_STRIKE, 0.5) == RigPose.NO_PHASE, "set_attack: unknown clip is a no-op")
	check(an.action() == "", "set_attack: unknown clip releases")
	check(an.set_attack("swing_right", 5, 0.5) == RigPose.NO_PHASE, "set_attack: a non-melee state is a no-op")
	check(RigAnimator.action_for("acid", "Main") == "" and RigAnimator.action_for("", "Main") == "", "action_for: clipless types")
	# the clip table, two-handed included
	var table: Array = [
		["slashing", "Main", false, "swing_right"], ["slashing", "Off", false, "swing_left"],
		["bludgeoning", "Main", false, "swing_right"], ["piercing", "Main", false, "thrust"],
		["piercing", "Off", false, "thrust_left"], ["ranged_arrow", "Main", false, "bow_draw"],
		["ranged_arrow", "Off", false, ""], ["ranged_bullet", "Main", false, "shoot"],
		["ranged_bullet", "Off", false, "shoot_left"],
		["slashing", "Main", true, "swing_2h"], ["bludgeoning", "Main", true, "swing_2h"],
		["piercing", "Main", true, "thrust_2h"], ["slashing", "Off", true, "swing_left"],
		["piercing", "Off", true, "thrust_left"], ["ranged_arrow", "Main", true, "bow_draw"],
		["ranged_bullet", "Main", true, ""], ["acid", "Main", true, ""]]
	for row: Array in table:
		var got: String = RigAnimator.action_for(str(row[0]), str(row[1]), bool(row[2]))
		check(got == str(row[3]), "action_for(%s, %s, two_handed %s) = %s (got %s)" % [row[0], row[1], row[2], row[3], got])
	host.queue_free()
	test_stance()


## The two-handed stance: snapped before the first pose, ramped after; resting() is
## false only while it ramps; the plain frames move to the hold's cache row.
func test_stance() -> void:
	var rig: RigCharacter = new_rig("human")
	rig.wear("greatsword")
	var an: RigAnimator = RigAnimator.new(rig)
	var spec: RigPose.HoldSpec = rig.two_hand_spec("greatsword")
	check(spec != null, "stance: human greatsword has a two-hand spec")
	if spec == null:
		rig.free()
		return
	an.set_hold(spec)
	check(an.stance_weight() == 1.0, "stance: set before the first update snaps")
	an.update(0.016)
	check(an.resting(), "stance: a two-handed fighter at full stance rests")
	var guard: Dictionary = RigClips.sample("guard_2h", 0.0)
	var g_rot: Dictionary = guard["rot"]
	var xs: Array[Transform2D] = rig.posed_xforms()
	var want: PackedFloat64Array = RigPose.second_hand_flat(rig.pack_fk_plan(), rig.pack_ik_plan(),
		_with_guard(RigClips.sample_flat("idle", float(RigAnimator.loop_index("idle", an.idle_time())) / RigAnimator.CACHE_HZ)),
		spec, spec.point)
	var wx: Array[Transform2D] = rig.fk_flat(want)
	var hi: int = RigPose.X_SIDE + RigPose.X_PER_SIDE * 1 + 2
	check(xs[hi].is_equal_approx(wx[hi]) and xs[hi - RigPose.X_PER_SIDE].is_equal_approx(wx[hi - RigPose.X_PER_SIDE]),
		"stance: the plain frame is the guard + second hand (cache row filled with the solve)")
	check(not g_rot.is_empty(), "stance: guard_2h exists")
	an.set_hold(null)
	an.update(0.05)
	check(an.stance_weight() > 0.0 and an.stance_weight() < 1.0, "stance: ramps out after a release")
	check(not an.resting(), "stance: not resting while it ramps")
	an.update(0.2)
	check(an.stance_weight() == 0.0 and an.resting(), "stance: out within STANCE_BLEND, resting again")
	an.set_hold(spec)
	an.update(0.05)
	check(an.stance_weight() > 0.0 and an.stance_weight() < 1.0, "stance: ramps in")
	an.update(0.2)
	check(an.stance_weight() == 1.0, "stance: in within STANCE_BLEND")
	an.reset()
	check(an.stance_weight() == 1.0, "stance: reset keeps the equipment's stance")
	rig.free()


static func _with_guard(f: PackedFloat64Array) -> PackedFloat64Array:
	var s: PackedFloat64Array = f.duplicate()
	var over: PackedFloat64Array = RigClips.sample_flat("guard_2h", 0.0)
	for k: int in RigAnimator.mask_slots("guard_2h"):
		s[k] = over[k]
	return s


func attack_case(host: FakeHost, aa: FakeAA, bridge: Rig2Bridge, an: RigAnimator, dmg: String, hand: String, tag: String) -> void:
	var clip: String = RigAnimator.action_for(dmg, hand)
	if dmg == "ranged_arrow" and hand == "Off":
		check(clip == "", "attack %s: no clip (arm IK instead)" % tag)
		aa.current_state = RigPose.PHASE_STRIKE
		aa.attack_timer = aa.strike_duration * 0.5
		bridge.sync(host, 0.016)
		check(an.action() == "" and an.action_weight() == 0.0, "attack %s: nothing plays" % tag)
		aa.current_state = RigPose.PHASE_IDLE
		bridge.sync(host, 0.5)
		return
	var want_clip: String = "swing_right"
	if dmg == "ranged_arrow":
		want_clip = "bow_draw"     # (Main; the archer holds no bow pack here: the clip's own fallback pose)
	elif dmg == "ranged_bullet":
		want_clip = "shoot_left" if hand == "Off" else "shoot"
	elif hand == "Off":
		want_clip = "thrust_left" if dmg == "piercing" else "swing_left"
	elif dmg == "piercing":
		want_clip = "thrust"
	check(clip == want_clip, "attack %s: clip %s (got %s)" % [tag, want_clip, clip])
	var marks: Dictionary = RigClips.marks(clip)
	var length: float = RigClips.length(clip)
	var before: int = finished_count
	# windup
	aa.current_state = RigPose.PHASE_WINDUP
	aa.attack_progress = 7.0       # deliberately stale: the timer is the truth
	aa.attack_timer = 0.0
	bridge.sync(host, 0.0)
	check(an.action() == clip and an.action_time() == 0.0, "attack %s: windup starts at 0" % tag)
	aa.attack_timer = aa.windup_duration * 0.5
	bridge.sync(host, 0.3)
	check(near(an.action_time(), float(marks["windup_end"]) * 0.5, EPS), "attack %s: mid windup" % tag)
	check(an.action_weight() == 1.0, "attack %s: blended in" % tag)
	# the frame the strike begins: timer 0, attack_progress still > 1 from windup
	aa.current_state = RigPose.PHASE_STRIKE
	aa.attack_timer = 0.0
	aa.attack_progress = 1.04
	bridge.sync(host, 0.016)
	check(near(an.action_time(), float(marks["windup_end"]), EPS), "attack %s: strike begins at windup_end, not strike_end (%f)" % [tag, an.action_time()])
	# CONTACT: gameplay fires the melee hit at strike progress 0.5
	aa.attack_timer = aa.strike_duration * 0.5
	bridge.sync(host, 0.016)
	check(near(an.action_time(), float(marks["hit"]), EPS), "attack %s: contact is the hit mark (%f vs %f)" % [tag, an.action_time(), float(marks["hit"])])
	check_hit_pose(an, clip, float(marks["hit"]), tag)
	aa.attack_timer = aa.strike_duration
	bridge.sync(host, 0.016)
	check(near(an.action_time(), float(marks["strike_end"]), EPS), "attack %s: strike ends at strike_end" % tag)
	aa.current_state = RigPose.PHASE_RECOVERY
	aa.attack_timer = aa.recovery_duration * 0.5
	bridge.sync(host, 0.016)
	check(near(an.action_time(), (float(marks["strike_end"]) + length) * 0.5, EPS), "attack %s: mid recovery" % tag)
	check(finished_count == before, "attack %s: not finished yet" % tag)
	aa.current_state = RigPose.PHASE_IDLE
	aa.attack_timer = 0.0
	bridge.sync(host, 0.016)
	check(an.action() == "" and finished_count == before + 1, "attack %s: IDLE releases, action_finished once" % tag)
	bridge.sync(host, 0.2)
	check(an.action_weight() == 0.0, "attack %s: blended out inside 0.2 s" % tag)
	check(finished_count == before + 1, "attack %s: action_finished not repeated" % tag)


func check_hit_pose(an: RigAnimator, clip: String, hit: float, tag: String) -> void:
	var got: Dictionary = an.current_sample()
	var ref: Dictionary = RigClips.sample(clip, hit)
	var m: Dictionary = RigAnimator.mask(clip)
	var ok: bool = true
	var n: int = 0
	for g: String in ["rot", "elev", "pos"]:
		var chans: Array = m[g]
		var gg: Dictionary = got[g]
		var rg: Dictionary = ref[g]
		for c: Variant in chans:
			n += 1
			if g == "pos":
				var a: Vector2 = gg[c]
				var b: Vector2 = rg[c]
				ok = ok and a.is_equal_approx(b)
			else:
				ok = ok and near(float(gg[c]), float(rg[c]), 1e-6)
	check(ok and n >= 6, "attack %s: the applied pose is the clip's hit pose on its %d channels" % [tag, n])
	# and the rig was posed with exactly that sample
	var rig: RigCharacter = an.rig()
	var fk: Dictionary = rig.fk(got)
	var hand: String = "hand_l" if clip.ends_with("_left") else "hand_r"
	var x: Transform2D = fk[hand]
	var o: Vector2 = rig.origin()
	var want: Transform2D = Transform2D(x.x, x.y, x.basis_xform(o) + x.origin - o)
	check(rig.posed_xform(hand).is_equal_approx(want), "attack %s: the rig carries the hit pose" % tag)


# -------------------------------------------------------------------- 5 layering

func test_layering() -> void:
	var rig: RigCharacter = new_rig("orc")
	var an: RigAnimator = RigAnimator.new(rig)
	an.set_speed(80.0)
	an.update(0.2)
	an.update(0.13)
	an.set_attack("swing_right", RigPose.PHASE_STRIKE, 0.5)
	an.update(0.1)
	var s: Dictionary = an.current_sample()
	var walk: Dictionary = RigAnimator.loop_sample("walk", an.walk_time())
	var swing: Dictionary = RigClips.sample("swing_right", an.action_time())
	var s_pos: Dictionary = s["pos"]
	var w_pos: Dictionary = walk["pos"]
	var s_rot: Dictionary = s["rot"]
	var w_rot: Dictionary = walk["rot"]
	var a_rot: Dictionary = swing["rot"]
	var sf: Vector2 = s_pos["foot_l"]
	var wf: Vector2 = w_pos["foot_l"]
	check(sf == wf and sf != Vector2.ZERO, "layer: the feet keep walking under a swing")
	check(s_rot["upperarm_l"] == w_rot["upperarm_l"], "layer: the other arm keeps its walk swing")
	check(near(float(s_rot["upperarm_r"]), float(a_rot["upperarm_r"])), "layer: the striking arm is the clip's")
	check(near(float(s_rot["torso"]), float(a_rot["torso"])), "layer: the torso twist is the clip's")
	var m: Dictionary = RigAnimator.mask("swing_right")
	var m_rot: Array = m["rot"]
	var m_pos: Array = m["pos"]
	check(m_rot.has("upperarm_r") and not m_rot.has("upperarm_l") and not m_pos.has("foot_l"), "layer: mask of swing_right")
	# the overlay worked on a copy: the shared walk sample still is the clip
	var clean: Dictionary = RigClips.sample("walk", float(RigAnimator.loop_index("walk", an.walk_time())) / RigAnimator.CACHE_HZ)
	var c_rot: Dictionary = clean["rot"]
	check(w_rot["upperarm_r"] == c_rot["upperarm_r"] and w_rot["torso"] == c_rot["torso"], "layer: the cached walk sample is not written to")
	# static mode / no rig: update refuses, nothing throws
	var bare: RigAnimator = RigAnimator.new()
	check(not bare.update(0.016), "layer: no rig, no pose")
	rig.set_animated(false)
	check(not an.update(0.016), "layer: a static-mode rig is not posed")
	rig.free()


# ---------------------------------------------------------------------- 6 bridge

func test_bridge() -> void:
	var host: FakeHost = FakeHost.new()
	host.race_id = "orc"
	host.rig_scene_path = "res://RigCharacters/orc/CharacterMesh.tscn"
	host.torso_equipment = shape(host, "peasant's_stained_shirt")
	host.feet_equipment = shape(host, "leather_boots")
	host.head_equipment = shape(host, "kettle_helm")
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	host.position = Vector2(300, 200)
	host.rotation = 0.7
	add_child(host)
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	check(bridge != null, "bridge: built for an orc")
	if bridge == null:
		return
	for m: String in METHODS:
		check(bridge.has_method(m), "bridge: has %s()" % m)
	check(bridge.has_signal("action_finished"), "bridge: signal action_finished")
	check(bridge.name == "CharacterRig", "bridge: named CharacterRig")
	bridge.auto_sync = false
	host.add_child(bridge)
	var rig: RigCharacter = bridge.rig()
	check(rig.get_parent() == bridge and rig.is_animated() and rig.race_id == "orc", "bridge: owns an animated orc RigCharacter")
	var worn: Array = Array(rig.worn())
	worn.sort()
	check(worn == ["kettle_helm", "leather_boot", "peasants_stained_shirt"], "bridge: wears the mapped items (%s)" % str(worn))
	check(bridge.scale.is_equal_approx(Vector2.ONE * rig.world_scale()), "bridge: scaled to world units")
	check(near(bridge.rotation, PI), "bridge: constant facing offset")
	check(near(wrapf(bridge.global_rotation - (0.7 + PI), -PI, PI), 0.0, 1e-5), "bridge: the host's rotation is the facing")
	check(bridge.holder_z() == 18, "bridge: holder z 18 (weapon at 15, under the fist at 16)")
	check(bridge.actions() == PackedStringArray(["swing_right", "swing_left", "thrust", "swing_2h", "thrust_2h", "bow_draw",
		"thrust_left", "shoot", "shoot_left"]),
		"bridge: actions()")
	check(rig.hand_pose("r") == "open" and rig.hand_pose("l") == "open", "bridge: empty hands are open")
	check(bridge.sync(host, 0.016), "bridge: sync ok")
	# equipment change: swap the torso, drop the helm, draw a sword
	host.torso_equipment = shape(host, "leather_armor")
	host.head_equipment = null
	host.current_main_hand_item = weapon(host, "longsword")
	check(bridge.sync(host, 0.016), "bridge: sync after an equipment change")
	worn = Array(rig.worn())
	worn.sort()
	check(worn == ["leather_armor", "leather_boot"], "bridge: equipment follows the host (%s)" % str(worn))
	check(not rig.worn().has("longsword"), "bridge: the rig never draws the held weapon")
	check(rig.hand_pose("r") == "grip" and rig.hand_pose("l") == "open", "bridge: the sword hand closes")
	# z: a weapon sits at -3 inside a holder at the literal 18, so it draws at 15, below the fist
	var fist: Node2D = rig.find_child("Fist_r", true, false) as Node2D
	check(fist != null, "bridge: the closed hand has a Fist_r node")
	if fist != null:
		var fist_z: int = 0
		var at: Node = fist
		while at != null and at != host:
			if at is CanvasItem:
				var ci: CanvasItem = at
				fist_z += ci.z_index
			at = at.get_parent()
		check(Rig2Bridge.HOLDER_Z == 18, "bridge: HOLDER_Z is the literal 18 (%d)" % Rig2Bridge.HOLDER_Z)
		check(18 - 3 < fist_z, "bridge: holder z 18 puts the weapon (15) below the fist (%d)" % fist_z)
		check(18 - 3 > 0, "bridge: and above the body at z 0")
	# the anchor: the hold pose under the posed hand, no scale, no skew
	var a: Node2D = bridge.grip_anchor("r")
	var hp: Dictionary = rig.hold_pose("r", "longsword")
	var hp_pos: Vector2 = hp["position"]
	var hp_dir: Vector2 = hp["direction"]
	var x: Transform2D = rig.posed_xform("hand_r")
	check(float(hp["hold_offset_px"]) != 0.0, "anchor: the longsword pack has a hold offset")
	check(a.position.is_equal_approx(x * (hp_pos + hp_dir * float(hp["hold_offset_px"]))), "anchor: at the gameplay grip point under the hand")
	check(near(wrapf(a.rotation - x.basis_xform(hp_dir).angle(), -PI, PI), 0.0, 1e-5), "anchor: +X is the blade direction")
	check(a.scale == Vector2.ONE and a.skew == 0.0, "anchor: no scale, no skew")
	check(a.get_parent() == bridge and bridge.grip_anchor("l").get_parent() == bridge, "anchor: children of the bridge")
	var at_rest: Vector2 = a.position
	aa.current_state = RigPose.PHASE_STRIKE
	aa.attack_timer = aa.strike_duration * 0.5
	bridge.sync(host, 0.2)
	check(a.position.distance_to(at_rest) > 2.0, "anchor: moves with the swinging hand (%.1f px)" % a.position.distance_to(at_rest))
	check(a.scale == Vector2.ONE and a.skew == 0.0, "anchor: still no scale or skew mid-swing")
	aa.current_state = RigPose.PHASE_IDLE
	bridge.sync(host, 0.3)
	# a weapon with no pack: fist, default hold, offset 0; two-handed closes both
	host.current_main_hand_item = weapon(host, "zz_club", true)
	bridge.sync(host, 0.016)
	check(rig.hand_pose("r") == "grip" and rig.hand_pose("l") == "grip", "bridge: a two-handed weapon closes both fists")
	var dflt: Dictionary = rig.hold_pose("r", "")
	var d_pos: Vector2 = dflt["position"]
	check(a.position.is_equal_approx(rig.posed_xform("hand_r") * d_pos), "anchor: a weapon without a pack sits at the default hold")
	host.current_main_hand_item = null
	bridge.sync(host, 0.016)
	check(rig.hand_pose("r") == "open" and rig.hand_pose("l") == "open", "bridge: sheathed, the hands open")
	# an item with no pack arrives at runtime (strict): sync says so, nothing breaks
	host.back_equipment = shape(host, "zz_unknown_cloak")
	check(not bridge.sync(host, 0.016), "bridge: strict sync returns false for an undrawable item")
	check(bridge.unsupported() == PackedStringArray(["zz_unknown_cloak"]), "bridge: names it")
	host.back_equipment = shape(host, "red_travel_cape")
	check(bridge.sync(host, 0.016) and rig.worn().has("red_cape"), "bridge: recovers when it is swapped for one with a pack")
	# movement from the host's displacement
	var an: RigAnimator = bridge.animator()
	host.is_moving = true
	host.position += Vector2(8, 0)
	bridge.sync(host, 0.1)
	check(near(an.speed(), 80.0, 0.01) and an.locomotion() == "walk", "bridge: 8 px in 0.1 s is 80 px/s, walking (%f)" % an.speed())
	host.is_moving = false
	host.position += Vector2(30, 0)        # a shove
	bridge.sync(host, 0.1)
	check(an.speed() == 0.0 and an.locomotion() == "idle", "bridge: displaced but not moving is idle")
	# pause: clocks stand still, the pose is still applied
	host.is_moving = true
	host.position += Vector2(8, 0)
	bridge.sync(host, 0.1)
	var it: float = an.idle_time()
	var wt: float = an.walk_time()
	var n: int = an.updates
	get_tree().paused = true
	bridge.sync(host, 0.1)
	get_tree().paused = false
	check(an.idle_time() == it and an.walk_time() == wt, "pause: the clocks stand still")
	check(an.updates == n + 1, "pause: the pose is still applied")
	# hidden: no pose work
	host.visible = false
	n = an.updates
	bridge.sync(host, 0.1)
	check(an.updates == n, "hidden: no pose applied")
	host.visible = true
	# death and revival (corpse_body off: the old semantics; tests/rig2_hit_death_test
	# covers the body that stays)
	Rig2Bridge.corpse_body = false
	host.hp = 0
	bridge.sync(host, 0.016)
	check(not bridge.visible, "death: the bridge hides")
	n = an.updates
	bridge.sync(host, 0.016)
	check(an.updates == n, "death: no pose work on a corpse")
	host.hp = 5
	bridge.sync(host, 0.016)
	check(bridge.visible, "death: revival shows it again")
	Rig2Bridge.corpse_body = true
	# auto sync: the bridge drives itself from _process
	bridge.auto_sync = true
	bridge._synced_frame = -1      # the manual syncs above already claimed this frame
	n = an.updates
	bridge._process(0.016)
	check(an.updates == n + 1, "auto_sync: _process syncs against the build host")
	bridge._process(0.016)
	check(an.updates == n + 1, "auto_sync: at most once a frame")
	# a Dictionary character, not parented
	var loose: Rig2Bridge = Rig2Bridge.new()
	var data: Dictionary = {"race_id": "dwarf", "gender": "female", "body_size_mod": 0.7,
		"equipment": {"torso": "chain_shirt"}, "held": {"Main": "dagger"}, "speed": 70.0}
	var built: RigCharacter = loose.build(data)
	check(built != null and built.race_id == "dwarf_female", "dict: builds dwarf_female")
	if built != null:
		add_child(loose)
		check(built.worn() == PackedStringArray(["chain_shirt"]) and built.hand_pose("r") == "grip", "dict: wears and grips")
		check(near(built.held_scale(), 0.7), "dict: held scale is the body_size_mod")
		check(loose.sync(data, 0.2) and loose.animator().locomotion() == "walk", "dict: speed key drives the walk")
		data["equipment"] = {}
		loose.sync(data, 0.016)
		check(built.worn().is_empty(), "dict: undressed")
		check(loose.build({"race_id": "troll"}) == null and loose.rig() == null, "dict: rebuild to a race without a pack clears the rig")
		check(not loose.sync(data, 0.016), "dict: sync without a rig is false")
	loose.queue_free()
	host.queue_free()


# -------------------------------------------------------------------------- 7 ik

func wrist_world(rig: RigCharacter, wrist: Vector2) -> Vector2:
	return rig.get_global_transform() * (rig.posed_xform("hand_r") * wrist)


func test_ik() -> void:
	var host: FakeHost = FakeHost.new()
	host.position = Vector2(100, 100)
	add_child(host)
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	check(bridge != null, "ik: bridge built")
	if bridge == null:
		return
	bridge.auto_sync = false
	host.add_child(bridge)
	var rig: RigCharacter = bridge.rig()
	bridge.sync(host, 0.016)
	var frames: Dictionary = rig.race_frames()
	var f_hand: Dictionary = frames["hand_r"]
	var f_upper: Dictionary = frames["upperarm_r"]
	var wrist: Vector2 = RigFit._v(f_hand["o"]) - rig.origin()
	var shoulder: Vector2 = RigFit._v(f_upper["o"]) - rig.origin()
	var reach: float = RigPose.chain_length(frames, "r") * RigPose.IK_REACH_K
	var rest_world: Vector2 = wrist_world(rig, wrist)
	# a point in front of the shoulder, well inside reach
	var target: Vector2 = rig.get_global_transform() * (shoulder + Vector2(0.3, 0.9).normalized() * reach * 0.8)
	var was: float = rest_world.distance_to(target) / rig.world_scale()
	bridge.set_arm_ik("r", target)
	bridge.sync(host, 0.06)
	check(near(bridge.animator().arm_ik_weight("r"), 0.5), "ik: ramping in")
	bridge.sync(host, 0.06)
	check(bridge.animator().arm_ik_weight("r") == 1.0, "ik: engaged after 0.12 s")
	var off: float = wrist_world(rig, wrist).distance_to(target) / rig.world_scale()
	check(was > 5.0 and off < 0.5, "ik: the wrist is on the world target (%.3f pack px off, was %.1f)" % [off, was])
	check(bridge.animator().arm_ik_weight("l") == 0.0, "ik: the other arm is untouched")
	# the host moves: the same world point is re-aimed
	host.position += Vector2(1.5, -1.0)
	bridge.sync(host, 0.0)
	off = wrist_world(rig, wrist).distance_to(target) / rig.world_scale()
	check(off < 0.5, "ik: follows the world point when the host moves (%.3f)" % off)
	bridge.set_arm_ik("r", null)
	bridge.sync(host, 0.2)
	check(bridge.animator().arm_ik_weight("r") == 0.0, "ik: released")
	bridge.set_arm_ik("l", target)
	bridge.set_arm_ik("x", target)
	bridge.clear_arm_ik()
	bridge.sync(host, 0.2)
	check(bridge.animator().arm_ik_weight("l") == 0.0, "ik: clear_arm_ik")
	host.queue_free()


# ------------------------------------------------------------------------- 8 lod

func test_lod() -> void:
	var rig: RigCharacter = new_rig()
	var an: RigAnimator = RigAnimator.new(rig)
	an.set_lod(3)
	check(an.lod() == 3, "lod: set")
	var applied: int = 0
	for i: int in 6:
		if an.update(0.01):
			applied += 1
	check(applied == 2 and an.updates == 2, "lod 3: 2 poses in 6 updates (%d)" % applied)
	check(near(an.idle_time(), 0.06), "lod: the skipped deltas are kept (%f)" % an.idle_time())
	check(an.update(0.01, true), "lod: force poses now")
	an.set_lod(0)
	check(an.lod() == 1 and an.update(0.01), "lod: clamps to 1")
	rig.free()


# ------------------------------------------------- 9 flat path == dictionary path

func xf_near(a: Transform2D, b: Transform2D, tol: float = 1e-4) -> bool:
	return a.x.distance_to(b.x) < tol and a.y.distance_to(b.y) < tol and a.origin.distance_to(b.origin) < tol * 10.0


func nodes_match(a: Node, b: Node, tol: float = 1e-3) -> int:
	# how many Node2D under two rigs built alike differ in transform (or polygon)
	var bad: int = 0
	if a.get_child_count() != b.get_child_count():
		return 1000
	for i: int in a.get_child_count():
		var ca: Node = a.get_child(i)
		var cb: Node = b.get_child(i)
		if ca is Node2D and cb is Node2D:
			var na: Node2D = ca
			var nb: Node2D = cb
			if not xf_near(na.transform, nb.transform, tol):
				bad += 1
		bad += nodes_match(ca, cb, tol)
	return bad


## RigPose.sample_flat and RigCharacter.pose_flat / fk_flat / pose_xforms (the paths the
## game runs every frame) against the dictionary path (RigClips.sample, RigPose.fk,
## apply_pose) they were written from.
func test_flat() -> void:
	var by_dict: RigCharacter = new_rig("orc")
	var by_flat: RigCharacter = new_rig("orc")
	var by_xf: RigCharacter = new_rig("orc")
	for r: RigCharacter in [by_dict, by_flat, by_xf]:
		r.wear("leather_armor")
		r.set_hand_pose("r", "grip")
	var frames: Dictionary = by_dict.race_frames()
	var worst_sample: float = 0.0
	var worst_frame: float = 0.0
	var bad_nodes: int = 0
	var cases: int = 0
	for clip: String in RigClips.names():
		var length: float = RigClips.length(clip)
		for k: int in 7:
			var t: float = length * float(k) / 6.0 * 0.999 + 0.0007 * float(k)
			var s: Dictionary = RigClips.sample(clip, t)
			var want: PackedFloat64Array = RigPose.flat_of(s)
			var got: PackedFloat64Array = RigPose.sample_flat(RigClips.plan(clip), t)
			var same_size: bool = got.size() == want.size() and got.size() == RigPose.F_SIZE
			check(same_size, "flat: %s t=%.3f sample has %d slots" % [clip, t, RigPose.F_SIZE])
			if not same_size:
				continue
			for i: int in got.size():
				worst_sample = maxf(worst_sample, absf(got[i] - want[i]))
			var back: PackedFloat64Array = RigPose.flat_of(RigPose.sample_of(got))
			var trip: float = 0.0
			for i: int in got.size():
				trip = maxf(trip, absf(back[i] - got[i]))
			check(trip < 1e-4, "flat: %s t=%.3f round-trips through sample_of / flat_of (worst %.7f)" % [clip, t, trip])
			# pose three rigs: dictionary, flat, shared transforms
			by_dict.apply_pose(RigPose.fk(frames, s))
			by_flat.pose_flat(got)
			var xs: Array[Transform2D] = by_xf.fk_flat(got)
			check(xs.size() >= RigPose.POSED.size(), "flat: %s fk_flat answers one transform per posed frame" % clip)
			by_xf.pose_xforms(xs)
			for f: String in RigPose.POSED:
				var a: Transform2D = by_dict.posed_xform(f)
				for other: RigCharacter in [by_flat, by_xf]:
					var b: Transform2D = other.posed_xform(f)
					worst_frame = maxf(worst_frame, maxf(a.origin.distance_to(b.origin), maxf(a.x.distance_to(b.x), a.y.distance_to(b.y))))
			bad_nodes += nodes_match(by_dict, by_flat) + nodes_match(by_dict, by_xf)
			cases += 1
	check(cases >= 5 * 7, "flat: every clip at 7 times (%d cases)" % cases)
	print("INFO flat path vs dictionary path, %d cases: worst sample slot %.9f, worst posed frame %.9f, nodes that differ %d" % [cases, worst_sample, worst_frame, bad_nodes])
	# positions and scales pass through Vector2 (32-bit) on the dictionary path
	check(worst_sample < 1e-4, "flat: RigPose.sample_flat equals flat_of(sample) (worst %.9f)" % worst_sample)
	check(worst_frame < 1e-3, "flat: pose_flat and pose_xforms give apply_pose(fk)'s frames (worst %.9f)" % worst_frame)
	check(bad_nodes == 0, "flat: every node sits where the dictionary path puts it (%d differ)" % bad_nodes)
	# pose_xforms after pose_flat after apply_pose on ONE rig: no path leaves a stale frame behind
	var s2: Dictionary = RigClips.sample("thrust", RigClips.length("thrust") * 0.5)
	by_xf.apply_pose(RigPose.fk(frames, RigClips.sample("walk", 0.2)))
	by_xf.pose_flat(RigPose.flat_of(RigClips.sample("swing_left", 0.1)))
	by_xf.pose_xforms(by_xf.fk_flat(RigPose.flat_of(s2)))
	by_dict.apply_pose(RigPose.fk(frames, s2))
	check(nodes_match(by_dict, by_xf) == 0 and xf_near(by_dict.posed_xform("hand_r"), by_xf.posed_xform("hand_r")),
		"flat: the three calls mixed on one rig end on the last pose")
	by_dict.free()
	by_flat.free()
	by_xf.free()


# ------------------------------------------------------------- 10 setup() resets

func test_setup_reset() -> void:
	var a: RigCharacter = new_rig("human")
	var b: RigCharacter = new_rig("human")
	var an: RigAnimator = RigAnimator.new(a)
	check(an.update(0.7) and a.pose_serial > 0, "setup: the first rig is posed (idle at 0.7 s)")
	# The trap: b's pose_serial equals the serial the animator remembers and the grid
	# step has not moved, so without the reset in setup() the animator believes b
	# already shows the pose and leaves it in bind.
	var bind_hand: Transform2D = b.posed_xform("hand_r")
	while b.pose_serial < a.pose_serial:
		b.apply_pose({})
	check(b.pose_serial == a.pose_serial, "setup: the second rig has the serial the animator remembers (%d)" % b.pose_serial)
	check(not xf_near(a.posed_xform("hand_r"), bind_hand, 1e-6), "setup: idle at 0.7 s is not the bind pose")
	var serial_b: int = b.pose_serial
	an.setup(b)
	check(an.rig() == b, "setup: takes the new rig")
	check(an.update(0.0), "setup: update after setup answers true")
	check(b.pose_serial > serial_b, "setup: the new rig really is posed (serial %d -> %d)" % [serial_b, b.pose_serial])
	check(xf_near(b.posed_xform("hand_r"), a.posed_xform("hand_r")), "setup: at the pose the first rig shows")
	# another pack, same trap: the cached loop poses of the old pack must not be reused
	var orc: RigCharacter = new_rig("orc")
	var orc_ref: RigCharacter = new_rig("orc")
	var fresh: RigAnimator = RigAnimator.new(orc_ref)
	fresh.update(0.7)
	while orc.pose_serial < b.pose_serial:
		orc.apply_pose({})
	check(orc.pose_serial == b.pose_serial, "setup: the orc has the remembered serial too")
	an.setup(orc)
	an.update(0.0)
	check(nodes_match(orc, orc_ref) == 0 and xf_near(orc.posed_xform("hand_r"), orc_ref.posed_xform("hand_r")),
		"setup: a rig of another pack gets ITS pose, not the last pack's and not none")
	# and when the first frames after setup() are LAYERED ones (the walk blend): they
	# store the rig's serial, so only setup() can make the first plain walk frame fetch
	# the new pack's rows. Without that it reads the old pack's rows and writes this
	# rig's poses into them, for every character of the old pack.
	var dwarf: RigCharacter = new_rig("dwarf_male")
	var dwarf_ref: RigCharacter = new_rig("dwarf_male")
	var orc_next: RigCharacter = new_rig("orc")
	an.setup(orc)
	an.reset()
	an.update(0.0)                     # a plain frame: the animator holds the orc's rows
	an.setup(dwarf)
	an.reset()
	an.set_speed(100.0)
	fresh.setup(dwarf_ref)
	fresh.reset()
	fresh.set_speed(100.0)
	for i: int in 40:
		an.update(1.0 / 60.0)
		fresh.update(1.0 / 60.0)
	check(nodes_match(dwarf, dwarf_ref) == 0, "setup: another pack, blended into a walk straight away, walks ITS poses")
	# the orc pack's shared walk row must still be the orc's: the next orc to walk
	var later: RigAnimator = RigAnimator.new(orc_next)
	fresh.setup(orc_ref)
	fresh.reset()
	fresh.set_speed(100.0)
	later.set_speed(100.0)
	for i: int in 40:
		later.update(1.0 / 60.0)
		fresh.update(1.0 / 60.0)
	var walk_orc: Array[Transform2D] = orc_next.posed_xforms()
	RigAnimator.clear_cache()
	later.reset()
	later.set_speed(100.0)
	for i: int in 40:
		later.update(1.0 / 60.0)
	var clean_orc: Array[Transform2D] = orc_next.posed_xforms()
	var worst_orc: float = 0.0
	for i: int in mini(walk_orc.size(), clean_orc.size()):
		worst_orc = maxf(worst_orc, (walk_orc[i].origin - clean_orc[i].origin).length())
	check(worst_orc < 1e-4, "setup: the old pack's shared walk poses are untouched (off by %.3f px)" % worst_orc)
	an.setup(null)
	check(not an.update(0.0), "setup(null): nothing to pose")
	for r: RigCharacter in [a, b, orc, orc_ref, dwarf, dwarf_ref, orc_next]:
		r.free()


# ------------------------------------------------------- 11 the weapon's picture

## Rig2Bridge.draw_weapons / release_weapons / set_active / poll on a fake host: the
## gameplay holder and weapon are never moved, only the weapon's sprite.
func test_weapon_picture() -> void:
	var host: FakeHost = FakeHost.new()
	host.position = Vector2(120, 80)
	host.rotation = -0.4
	add_child(host)
	var holder: Node2D = Node2D.new()
	holder.position = Vector2(14, -9)
	holder.rotation = 0.9
	holder.scale = Vector2(0.7, 0.7)
	holder.z_index = 21
	host.add_child(holder)
	host.main_hand_holder = holder
	var w: FakeWeapon = FakeWeapon.new()
	w.id = "longsword"
	w.position = Vector2(1.5, -2.0)
	w.z_index = -3
	holder.add_child(w)
	var spr: Sprite2D = Sprite2D.new()
	spr.position = Vector2(0, -12.5)
	spr.rotation = 0.25
	spr.scale = Vector2(0.31, 0.31)
	w.add_child(spr)
	w.sprite = spr
	host.current_main_hand_item = w
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	check(bridge != null, "picture: bridge built")
	if bridge == null:
		host.free()
		return
	bridge.auto_sync = false
	host.add_child(bridge)
	bridge.sync(host, 0.016)
	var rest: Transform2D = spr.transform
	var holder_g: Transform2D = holder.global_transform
	var weapon_g: Transform2D = w.global_transform
	bridge.draw_weapons(host)
	var anchor: Node2D = bridge.grip_anchor("r")
	var drawn: Transform2D = bridge.drawn_holder_xform("r", holder.global_scale)
	check(drawn.origin.distance_to(anchor.global_position) < 1e-3, "picture: the drawn holder sits on the anchor")
	check(near(wrapf(drawn.get_rotation() - (anchor.global_rotation + PI / 2.0), -PI, PI), 0.0, 1e-4), "picture: turned 90 degrees from the blade direction")
	check(drawn.get_scale().distance_to(holder.global_scale) < 1e-4, "picture: at the gameplay holder's scale")
	check(xf_near(spr.get_global_transform(), drawn * w.transform * rest, 1e-3), "picture: the sprite is where it would be with its holder on the anchor")
	check(holder.global_transform == holder_g and w.global_transform == weapon_g, "picture: the holder and the weapon did not move")
	check(holder.z_index + w.z_index + spr.z_index == 15, "picture: drawn at z 18 - 3 = 15 (%d)" % (holder.z_index + w.z_index + spr.z_index))
	holder.z_index = -7      # the gameplay holder behind the body (facing away)
	bridge.draw_weapons(host)
	check(holder.z_index + w.z_index + spr.z_index == 15, "picture: still z 15 when the gameplay holder's z flips")
	# the weapon re-lays its own sprite (a new texture): that becomes the rest
	spr.position = Vector2(0, -20)
	spr.rotation = 0.0
	spr.scale = Vector2(0.5, 0.5)
	var rest2: Transform2D = spr.transform
	bridge.draw_weapons(host)
	check(xf_near(spr.get_global_transform(), drawn * w.transform * rest2, 1e-3), "picture: follows a sprite the weapon laid out again")
	bridge.release_weapons()
	check(xf_near(spr.transform, rest2, 1e-6) and spr.z_index == 0, "picture: release gives the sprite its own transform and z back")
	bridge.release_weapons()
	check(xf_near(spr.transform, rest2, 1e-6), "picture: releasing twice is harmless")
	# the weapon leaves the hand
	bridge.draw_weapons(host)
	check(not xf_near(spr.transform, rest2, 1e-6), "picture: taken again")
	host.current_main_hand_item = null
	bridge.draw_weapons(host)
	check(xf_near(spr.transform, rest2, 1e-6) and spr.z_index == 0, "picture: a weapon that left the hand is put back")
	host.current_main_hand_item = w
	# stand-by: nothing posed, nothing processed, sprite back
	bridge.sync(host, 0.016)
	bridge.draw_weapons(host)
	var posed: int = bridge.animator().updates
	bridge.set_active(false)
	check(not bridge.is_active() and not bridge.is_processing(), "stand-by: no _process")
	check(xf_near(spr.transform, rest2, 1e-6) and spr.z_index == 0, "stand-by: the sprite is back")
	bridge.sync(host, 0.016)
	bridge.draw_weapons(host)
	check(bridge.animator().updates == posed, "stand-by: sync poses nothing")
	check(xf_near(spr.transform, rest2, 1e-6), "stand-by: draw_weapons moves nothing")
	host.head_equipment = shape(host, "zz_unknown_helm")
	check(not bridge.poll(host), "stand-by: poll still reads the equipment (an item with no pack)")
	host.head_equipment = null
	check(bridge.poll(host), "stand-by: and its removal")
	bridge.set_active(true)
	check(bridge.is_processing(), "active again: _process on")
	bridge.sync(host, 0.016)
	bridge.draw_weapons(host)
	check(bridge.animator().updates > posed and not xf_near(spr.transform, rest2, 1e-6), "active again: posed and drawn")
	# death: one poll releases the sprite and stops the bridge; a corpse is not posed
	Rig2Bridge.corpse_body = false
	host.hp = 0
	bridge.poll(host)
	check(not bridge.visible and not bridge.is_processing(), "corpse: hidden, no _process")
	check(xf_near(spr.transform, rest2, 1e-6) and spr.z_index == 0, "corpse: the sprite is back")
	posed = bridge.animator().updates
	bridge.sync(host, 0.016)
	bridge.draw_weapons(host)
	check(bridge.animator().updates == posed and xf_near(spr.transform, rest2, 1e-6), "corpse: sync and draw_weapons do nothing")
	host.hp = 10
	bridge.poll(host)
	check(bridge.visible and bridge.is_processing(), "revived: shown and processing again")
	Rig2Bridge.corpse_body = true
	# the attack clip the host is in (what decides whether an arm aim is forwarded)
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	check(bridge.attack_clip(host) == "", "attack_clip: none while not attacking")
	aa.set("is_attacking", true)
	check(bridge.attack_clip(host) == ("swing_right" if "is_attacking" in aa else ""), "attack_clip: swing_right for a main-hand slash")
	host.free()


# ------------------------------------- 12 stand-by or dead BEFORE entering the tree

## Entering the tree switches a node's _process back on (Node does that for every
## script that has one), so a bridge that was put on stand-by, or whose character was
## found dead, before add_child must switch it off again in _ready.
func test_standby_before_tree() -> void:
	# control: a plain bridge processes once it is in the tree
	var host: FakeHost = FakeHost.new()
	add_child(host)
	var plain: Rig2Bridge = Rig2Bridge.create(host)
	check(plain != null, "before tree: bridge built")
	if plain == null:
		host.free()
		return
	check(not plain.is_inside_tree(), "before tree: create() leaves the bridge out of the tree")
	host.add_child(plain)
	check(plain.is_inside_tree() and plain.is_active() and plain.is_processing(), "before tree, control: an active bridge processes once added")
	host.remove_child(plain)
	plain.free()
	# stand-by first (what an owner does for an item with no pack), then into the tree
	var standby: Rig2Bridge = Rig2Bridge.create(host)
	standby.set_active(false)
	host.add_child(standby)
	check(standby.is_inside_tree() and not standby.is_active(), "before tree: the stand-by bridge is in the tree, still on stand-by")
	check(not standby.is_processing(), "before tree: a bridge put on stand-by before add_child does not process")
	var posed: int = standby.animator().updates
	standby._process(0.016)
	standby.sync(host, 0.016)
	check(standby.animator().updates == posed, "before tree: and poses nothing")
	# out of the tree and in again (a reparent): still off, and on again when resumed
	host.remove_child(standby)
	host.add_child(standby)
	check(not standby.is_processing(), "before tree: re-entering the tree leaves a stand-by bridge off")
	standby.set_active(true)
	check(standby.is_processing(), "before tree: set_active(true) switches it on")
	host.remove_child(standby)
	standby.free()
	# a character already dead when its bridge is polled, before the bridge is added
	Rig2Bridge.corpse_body = false
	host.hp = 0
	var corpse: Rig2Bridge = Rig2Bridge.create(host)
	check(corpse != null, "before tree: a bridge for a dead character is built")
	corpse.poll(host)
	check(not corpse.visible, "before tree: poll on a dead host hides the bridge")
	host.add_child(corpse)
	check(corpse.is_inside_tree() and not corpse.is_processing(), "before tree: a dead character's bridge does not process once added")
	host.hp = 10
	corpse.poll(host)
	check(corpse.visible and corpse.is_processing(), "before tree: revived, it is shown and processes")
	Rig2Bridge.corpse_body = true
	host.free()


# ------------------------------------------- 14 - 16: the game's mode (auto_lod)

## A host as the game has it: a holder with a sword whose sprite the bridge moves, an
## attack animator, and an auto_lod bridge that drives itself from _process. The test
## plays the owner: poll() at the start of a frame (PC._rig2_tick), draw_weapons() at
## its end (PC._rig_sync_holders). In view = inside the headless root viewport (64 x 64
## grown by VIEW_MARGIN); FAR is well outside it.
const NEAR: Vector2 = Vector2(20, 20)
const FAR: Vector2 = Vector2(5000, 5000)

func game_host() -> Dictionary:
	var host: FakeHost = FakeHost.new()
	host.position = NEAR
	add_child(host)
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	var holder: Node2D = Node2D.new()
	holder.position = Vector2(14, -9)
	holder.rotation = 0.9
	holder.scale = Vector2(0.7, 0.7)
	holder.z_index = 21
	host.add_child(holder)
	host.main_hand_holder = holder
	var w: FakeWeapon = FakeWeapon.new()
	w.id = "longsword"
	w.position = Vector2(1.5, -2.0)
	w.z_index = -3
	holder.add_child(w)
	var spr: Sprite2D = Sprite2D.new()
	spr.position = Vector2(0, -12.5)
	spr.rotation = 0.25
	spr.scale = Vector2(0.31, 0.31)
	w.add_child(spr)
	w.sprite = spr
	host.current_main_hand_item = w
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	if bridge != null:
		bridge.auto_lod = true
		host.add_child(bridge)
	return {"host": host, "aa": aa, "holder": holder, "w": w, "spr": spr, "rest": spr.transform, "bridge": bridge}


## One frame of the game: the owner's poll, the engine's _process (the bridge syncs
## itself), the owner's end-of-frame draw_weapons.
func game_frame(host: FakeHost, bridge: Rig2Bridge, polled: bool = true) -> void:
	if polled:
		bridge.poll(host)
	await get_tree().process_frame
	bridge.draw_weapons(host)


## Frames until the bridge reports the wanted in_view() (0 = already; -1 = never).
func until_view(host: FakeHost, bridge: Rig2Bridge, want: bool, polled: bool = true) -> int:
	for i: int in 12:
		if bridge.in_view() == want:
			return i
		await game_frame(host, bridge, polled)
	return 0 if bridge.in_view() == want else -1


## Wait for a frame on which a self-driving bridge out of view does NOT look
## (Rig2Bridge._process: (frame + host id) % UNSEEN_EVERY != 0).
func until_no_look_frame(host: FakeHost) -> void:
	for i: int in 8:
		if (Engine.get_process_frames() + host.get_instance_id()) % Rig2Bridge.UNSEEN_EVERY != 0:
			return
		await get_tree().process_frame


## Where a main-hand weapon's sprite must be, worked out here from the rig's posed hand
## and the item's hold pose (none of the bridge's own anchor code is used): the holder
## as if it sat on the grip point, turned 90 degrees, times the weapon, times the
## sprite's own transform `rest`.
func picture_want(bridge: Rig2Bridge, host: FakeHost, game_id: String, rest: Transform2D) -> Transform2D:
	var holder: Node2D = host.main_hand_holder
	var w: Node2D = host.current_main_hand_item
	var rig: RigCharacter = bridge.rig()
	var hp: Dictionary = rig.hold_pose("r", Rig2Bridge.rig_item_id(game_id))
	var hp_pos: Vector2 = hp["position"]
	var hp_dir: Vector2 = hp["direction"]
	var x: Transform2D = rig.posed_xform("hand_r")
	var at: Vector2 = bridge.global_transform * (x * (hp_pos + hp_dir * float(hp["hold_offset_px"])))
	var rot: float = bridge.global_rotation + x.basis_xform(hp_dir).angle() + PI / 2.0
	return Transform2D(rot, holder.global_scale, 0.0, at) * w.transform * rest


func picture_ok(g: Dictionary) -> bool:
	var bridge: Rig2Bridge = g["bridge"]
	var holder: Node2D = g["holder"]
	var w: FakeWeapon = g["w"]
	var spr: Sprite2D = g["spr"]
	var rest: Transform2D = g["rest"]
	return xf_near(spr.get_global_transform(), bridge.drawn_holder_xform("r", holder.global_scale) * w.transform * rest, 1e-3)


## True when the rig shows what a full pose made this instant would show: posing again
## with no time passed moves neither grip anchor.
func pose_is_current(bridge: Rig2Bridge) -> bool:
	var a: Node2D = bridge.grip_anchor("r")
	var was: Transform2D = a.transform
	bridge.animator().update(0.0, true)
	bridge._place_anchors()
	return xf_near(a.transform, was, 1e-5)


func test_view_death_equipment() -> void:
	var was_cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.view_cull = true
	var g: Dictionary = game_host()
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	check(bridge != null, "view: bridge built")
	if bridge == null:
		host.free()
		Rig2Bridge.view_cull = was_cull
		return
	var rig: RigCharacter = bridge.rig()
	var an: RigAnimator = bridge.animator()
	for i: int in 4:
		await game_frame(host, bridge)
	check(bridge.in_view() and an.updates > 0 and picture_ok(g), "view: in view it is posed and the weapon drawn")
	# out of view: not posed
	host.position = FAR
	check(await until_view(host, bridge, false) >= 0, "view: moved away, it is out of view")
	var posed: int = an.updates
	for i: int in 8:
		await game_frame(host, bridge)
	check(an.updates == posed and not bridge.in_view(), "view: out of view nothing is posed (%d poses in 8 frames)" % (an.updates - posed))
	# equipment changed out of view: it may wait ...
	host.torso_equipment = shape(host, "leather_armor")
	for i: int in 6:
		await game_frame(host, bridge)
	check(not rig.worn().has("leather_armor"), "view: an equipment change out of view waits")
	# ... until the first frame back in view: dressed by the owner's poll, posed by the
	# bridge's own _process in that same frame, on a frame the bridge would not have looked
	await until_no_look_frame(host)
	host.position = NEAR
	posed = an.updates
	bridge.poll(host)
	check(rig.worn().has("leather_armor"), "view: back in view, the owner's poll dresses it at once")
	check(bridge.in_view(), "view: and it is in view again at that poll")
	await get_tree().process_frame
	bridge.draw_weapons(host)
	check(an.updates > posed, "view: and it is posed in that same frame (%d poses)" % (an.updates - posed))
	check(pose_is_current(bridge) and picture_ok(g), "view: with the weapon on the posed hand")
	# death out of view: the owner's poll sees it at once (corpse_body off: the old
	# semantics; tests/rig2_hit_death_test covers a body dying out of view)
	Rig2Bridge.corpse_body = false
	host.position = FAR
	check(await until_view(host, bridge, false) >= 0, "view: away again")
	check(bridge.is_processing() and bridge.visible, "view: out of view the bridge still processes (it must look again)")
	host.hp = 0
	bridge.poll(host)
	check(not bridge.visible and not bridge.is_processing(), "view: death out of view is noticed by the next poll: hidden, no _process")
	posed = an.updates
	for i: int in 6:
		await game_frame(host, bridge)
	check(an.updates == posed and not bridge.is_processing(), "view: a corpse out of view is not posed and does not process")
	host.hp = 10
	bridge.poll(host)
	check(bridge.visible and bridge.is_processing(), "view: revived out of view, it processes again")
	check(await until_view(host, bridge, false) >= 0, "view: and is out of view again")
	# death out of view with NO owner polling (a bridge that drives itself): the very
	# next frame, also on a frame it does not look at the view
	await until_no_look_frame(host)
	host.hp = 0
	await get_tree().process_frame
	check(not bridge.visible and not bridge.is_processing(), "view: death out of view is noticed by a self-driving bridge within the frame")
	Rig2Bridge.corpse_body = true
	host.free()
	Rig2Bridge.view_cull = was_cull


func test_hidden_then_shown() -> void:
	var was_cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.view_cull = true
	# 1. hidden while OUT of view, back in view still hidden, then shown mid-attack
	# 2. hidden IN view at the standing rate, then shown mid-attack
	for case: String in ["out of view then back", "in view"]:
		for polled: bool in [true, false]:
			var tag: String = "shown (%s, %s)" % [case, "owner polls" if polled else "self-driving"]
			var g: Dictionary = game_host()
			var host: FakeHost = g["host"]
			var bridge: Rig2Bridge = g["bridge"]
			var aa: FakeAA = g["aa"]
			check(bridge != null, tag + ": bridge built")
			if bridge == null:
				host.free()
				continue
			var an: RigAnimator = bridge.animator()
			var anchor: Node2D = bridge.grip_anchor("r")
			for i: int in 7:
				await game_frame(host, bridge, polled)
			var at_rest: Vector2 = anchor.position
			if case == "in view":
				host.visible = false
			else:
				host.position = FAR
				check(await until_view(host, bridge, false, polled) >= 0, tag + ": out of view")
				host.visible = false
				for i: int in 3:
					await game_frame(host, bridge, polled)
				host.position = NEAR
			var posed: int = an.updates
			for i: int in 6:
				await game_frame(host, bridge, polled)
			check(an.updates == posed, tag + ": hidden, nothing is posed (%d)" % (an.updates - posed))
			check(bridge.in_view(), tag + ": a hidden character that is in view does not count as out of view")
			# the attack begins while it is hidden
			aa.current_state = RigPose.PHASE_STRIKE
			aa.attack_timer = aa.strike_duration * 0.5
			aa.is_attacking = true
			for i: int in 6:
				await game_frame(host, bridge, polled)
			if polled:
				bridge.poll(host)
			posed = an.updates
			host.visible = true
			# no frame has passed: this is what the first visible frame draws
			check(an.updates == posed + 1, tag + ": shown, it is posed at once (%d poses)" % (an.updates - posed))
			check(an.action() == "swing_right", tag + ": in the attack it is making ('%s')" % an.action())
			check(anchor.position.distance_to(at_rest) > 2.0, tag + ": the hand is where the swing has it (%.1f px from rest)" % anchor.position.distance_to(at_rest))
			check(picture_ok(g), tag + ": the weapon picture is on that hand")
			check(pose_is_current(bridge), tag + ": and a fresh full pose changes nothing")
			host.free()
	Rig2Bridge.view_cull = was_cull


## Poses applied while `frames` game frames pass; `each` is called before every frame.
func count_poses(g: Dictionary, frames: int, each: Callable = Callable()) -> int:
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var p0: int = bridge.animator().updates
	for i: int in frames:
		if each.is_valid():
			each.call()
		await game_frame(host, bridge)
	return bridge.animator().updates - p0


func test_pose_rates() -> void:
	var was_cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.view_cull = true
	var g: Dictionary = game_host()
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var aa: FakeAA = g["aa"]
	var spr: Sprite2D = g["spr"]
	check(bridge != null, "rates: bridge built")
	if bridge == null:
		host.free()
		Rig2Bridge.view_cull = was_cull
		return
	var an: RigAnimator = bridge.animator()
	var lod: int = Rig2Bridge.IDLE_LOD
	for i: int in 12:
		await game_frame(host, bridge)
	# standing: 1 pose in IDLE_LOD frames
	var n: int = await count_poses(g, lod * 20)
	check(an.resting() and n == 20, "rates: standing, 1 pose in %d frames (%d in %d)" % [lod, n, lod * 20])
	# a weapon swapped in while standing, on a frame that is not posed: its picture is at
	# ITS grip point at once (the spear's hold is not the sword's), not at the next pose
	var guard0: int = 0
	while an.due() and guard0 < 10:
		await game_frame(host, bridge)
		guard0 += 1
	var sword: FakeWeapon = g["w"]
	var holder: Node2D = g["holder"]
	bridge.release_weapons()
	var spear: FakeWeapon = FakeWeapon.new()
	spear.id = "spear"
	spear.position = sword.position
	spear.z_index = -3
	var spear_spr: Sprite2D = Sprite2D.new()
	spear_spr.transform = sword.sprite.transform
	spear.add_child(spear_spr)
	spear.sprite = spear_spr
	holder.remove_child(sword)
	holder.add_child(spear)
	host.current_main_hand_item = spear
	var hold_sword: Dictionary = bridge.rig().hold_pose("r", "longsword")
	var hold_spear: Dictionary = bridge.rig().hold_pose("r", "spear")
	check(absf(float(hold_sword["hold_offset_px"]) - float(hold_spear["hold_offset_px"])) > 1.0, "rates: the spear's hold differs from the sword's")
	var swap_poses: int = an.updates
	bridge.poll(host)
	var rest_spear: Transform2D = spear_spr.transform
	bridge.draw_weapons(host)
	var want_spear: Transform2D = picture_want(bridge, host, "spear", rest_spear)
	check(an.updates == swap_poses, "rates: (the swap fell on a frame that is not posed)")
	check(xf_near(spear_spr.get_global_transform(), want_spear, 1e-3), "rates: a weapon swapped in while standing is drawn at its own grip point at once (%.3f px off)" % spear_spr.get_global_transform().origin.distance_to(want_spear.origin))
	bridge.release_weapons()
	holder.remove_child(spear)
	spear.free()
	holder.add_child(sword)
	host.current_main_hand_item = sword
	for i: int in lod * 2:
		await game_frame(host, bridge)
	check(picture_ok(g), "rates: and the sword again when it is back")
	# standing and TURNING to face something: the bridge is the character's child and
	# the weapon picture is laid from local values every frame, so both turn with the
	# character on every frame though the pose rate stays 1 in IDLE_LOD
	var turn: float = 0.04
	var steps: int = lod * 8
	var worst_face: float = 0.0
	var worst_step: float = 0.0       # on frames with no pose
	var worst_posed: float = 0.0      # on frames with a pose: the idle clip moves the hand as well
	var pictures: int = 0
	var p0: int = an.updates
	var last: float = spr.global_rotation
	for i: int in steps:
		host.rotation += turn
		var before: int = an.updates
		await game_frame(host, bridge)
		worst_face = maxf(worst_face, absf(angle_difference(bridge.global_rotation, host.rotation + PI)))
		var off: float = absf(angle_difference(last + turn, spr.global_rotation))
		if an.updates == before:
			worst_step = maxf(worst_step, off)
		else:
			worst_posed = maxf(worst_posed, off)
		last = spr.global_rotation
		if picture_ok(g):
			pictures += 1
	check(an.updates - p0 == steps / lod, "rates: turning on the spot is still posed 1 in %d (%d in %d)" % [lod, an.updates - p0, steps])
	check(worst_face < 1e-5, "rates: the body faces with the character on every frame (worst %.6f rad)" % worst_face)
	check(pictures == steps, "rates: the weapon picture is on the hand on every frame of the turn (%d of %d)" % [pictures, steps])
	check(worst_step < 1e-5, "rates: between poses the drawn weapon turns by exactly the character's step each frame (worst %.6f rad off %.2f)" % [worst_step, turn])
	check(worst_posed < turn * 0.125, "rates: on a pose frame it turns by that step plus the idle clip's own small move (worst %.5f rad off %.2f)" % [worst_posed, turn])
	# walking: every frame
	host.is_moving = true
	var walk: Callable = func() -> void: host.position += Vector2(0.5, 0.0)
	await count_poses(g, 3, walk)
	n = await count_poses(g, 12, walk)
	check(n == 12 and an.locomotion() == "walk", "rates: walking, a pose every frame (%d in 12)" % n)
	var guard: int = 0
	while an.walk_weight() < 1.0 and guard < 20000:
		host.position.x = 20.0 + fmod(host.position.x, 30.0)
		await count_poses(g, 1, walk)
		guard += 1
	check(an.walk_weight() >= 1.0, "rates: the walk blends in")
	# stopping: every frame of the walk -> idle blend, then back to 1 in IDLE_LOD
	host.is_moving = false
	var blend_frames: int = 0
	var blend_poses: int = 0
	var weights: int = 0
	var w_last: float = an.walk_weight()
	guard = 0
	while guard < 20000:
		guard += 1
		var got: int = await count_poses(g, 1)
		if an.walk_weight() <= 0.0:
			break
		blend_frames += 1
		blend_poses += got
		if an.walk_weight() < w_last:
			weights += 1
		w_last = an.walk_weight()
	check(blend_frames >= 3, "rates: the walk -> idle blend lasts several frames (%d)" % blend_frames)
	check(blend_poses == blend_frames, "rates: every frame of the walk -> idle blend is posed (%d of %d)" % [blend_poses, blend_frames])
	check(weights == blend_frames, "rates: and the blend moves on every one of them (%d of %d)" % [weights, blend_frames])
	await count_poses(g, lod * 2)
	n = await count_poses(g, lod * 10)
	check(an.resting() and n == 10, "rates: standing again, 1 pose in %d (%d in %d)" % [lod, n, lod * 10])
	# attacking: every frame
	aa.current_state = RigPose.PHASE_STRIKE
	aa.attack_timer = aa.strike_duration * 0.5
	aa.is_attacking = true
	await count_poses(g, 2)
	n = await count_poses(g, 12)
	check(n == 12, "rates: attacking, a pose every frame (%d in 12)" % n)
	# zoomed out below FAR_ZOOM: every rate is halved
	var vp: Viewport = get_viewport()
	var ct: Transform2D = vp.canvas_transform
	vp.canvas_transform = Transform2D.IDENTITY.scaled(Vector2.ONE * (Rig2Bridge.FAR_ZOOM * 0.8))
	await count_poses(g, 4)
	n = await count_poses(g, 24)
	check(bridge.in_view() and n == 12, "rates: zoomed out below %.1f an attacker is posed every 2nd frame (%d in 24)" % [Rig2Bridge.FAR_ZOOM, n])
	aa.current_state = RigPose.PHASE_IDLE
	aa.is_attacking = false
	guard = 0
	while not an.resting() and guard < 20000:
		await count_poses(g, 1)
		guard += 1
	await count_poses(g, lod * 4)
	n = await count_poses(g, lod * 2 * 10)
	check(an.resting() and n == 10, "rates: zoomed out, standing is posed 1 in %d (%d in %d)" % [lod * 2, n, lod * 2 * 10])
	check(picture_ok(g), "rates: zoomed out, the weapon picture is still on the hand")
	# exactly at FAR_ZOOM is not far; back at zoom 1 the rates are the plain ones
	vp.canvas_transform = Transform2D.IDENTITY.scaled(Vector2.ONE * Rig2Bridge.FAR_ZOOM)
	await count_poses(g, lod * 4)
	n = await count_poses(g, lod * 10)
	check(n == 10, "rates: at a zoom of exactly %.1f the rate is not halved (%d in %d)" % [Rig2Bridge.FAR_ZOOM, n, lod * 10])
	vp.canvas_transform = ct
	await count_poses(g, lod * 4)
	n = await count_poses(g, lod * 10)
	check(n == 10, "rates: zoom back at 1, standing is 1 in %d again (%d in %d)" % [lod, n, lod * 10])
	host.free()
	Rig2Bridge.view_cull = was_cull


# ----------------------------------------------------------------------- 13 leak

func node_count() -> int:
	return int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))


func test_leak() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	var nodes0: int = node_count()
	var orphans0: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var host: FakeHost = FakeHost.new()
	host.torso_equipment = shape(host, "chain_shirt")
	add_child(host)
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	check(bridge != null, "leak: built")
	if bridge == null:
		return
	host.add_child(bridge)
	await get_tree().process_frame
	await get_tree().process_frame
	var built: int = node_count()
	check(built > nodes0 + 5, "leak: the build made nodes (%d)" % (built - nodes0))
	for i: int in 5:
		var again: RigCharacter = bridge.build(host)
		check(again != null and bridge.rig() == again, "leak: rebuild %d" % i)
		bridge.sync(host, 0.016)
	var rigs: int = 0
	for c: Node in bridge.get_children():
		if c is RigCharacter:
			rigs += 1
	check(rigs == 1 and bridge.get_child_count() == 3, "leak: one RigCharacter and two anchors under the bridge (%d children)" % bridge.get_child_count())
	await get_tree().process_frame
	await get_tree().process_frame
	var rebuilt: int = node_count()
	check(rebuilt == built, "leak: 5 rebuilds leave the node count unchanged (%d -> %d)" % [built, rebuilt])
	host.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	var after: int = node_count()
	var orphans1: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	check(after == nodes0, "leak: freeing the host frees everything (%d -> %d)" % [nodes0, after])
	check(orphans1 == orphans0, "leak: no orphan nodes (%d -> %d)" % [orphans0, orphans1])
