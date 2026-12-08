extends Node2D
# Rig2 hit flinch and death gate (docs/design/rig2_animation.md 4.3, 5, 6.4). Headless:
# reads state and transforms, no pixels.
#  1. CLIPS      hit_react built additive, 0.40 s, peak 0.06; death / death_mirror built,
#                hold_last.
#  2. IDLE       a flinch over idle is base + RigPose.add_flinch_flat exactly; it ends
#                after 0.40 s, the animator rests and the next frame is a cached one.
#  3. DIRECTION  an attacker in front pushes toward pack -Y (whatever the facing); push
#                (1, 0) turns the root offset by 90 degrees; ZERO is straight back, no twist.
#  4. GUARD      at an attack's hit frame (swing_right, thrust, swing_2h, thrust_2h,
#                bow_draw at STRIKE 0.5) a flinch at its peak moves the head and nothing
#                else: every other posed transform, both grip anchors and the drawn string
#                bit-identical; partly guarded slots move by exactly (1 - guard).
#  5. 2H STANCE  standing with a greatsword the root shoves and the off fist stays on grip2.
#  6. RETRIGGER  a hit before the peak keeps the clip time, after it rewinds onto the
#                rising edge at the height shown; 10 hits from turning directions move the
#                root no faster per frame than one hit does; the flinch ends at most 0.40 s
#                after the last hit.
#  7. NO FLINCH  0 damage, a DoT tick, stand-by, hidden, out of view, the death blow.
#  8. DEATH      character_died + is_alive false: the clip plays (dying, processing,
#                visible), lands on its last pose (with the twist on the rig node), then
#                the bridge rests: resting(), no _process, no pose work for 60 frames.
#  9. STATES     death while idle, walking, mid-swing, in the 2H stance, mid-draw, at a
#                flinch's peak: one final pose; grips open, no hold, no bow, no string;
#                and CONTINUOUS: the first frame after the kill moves no further than
#                3x the largest per-frame step of an idle fall (the clip is blended in
#                from the frame shown at the kill, not from a bare base pose).
# 10. SNAP       take_corpse with no character_died: the last pose at once, no process.
# 11. UNSEEN     dying out of view or hidden: exactly one pose (the last), static after.
# 12. ARMLESS    orc/ashen flinches and dies, finite transforms.
# 13. PAUSE      a paused tree freezes the flinch and the death clocks.
# 14. OLD        corpse_body false: hidden at death, as before.
# 15. REVIVAL    alive again: rig rotation 0, grips back, processing.
# (The real ProceduralCharacter, flag on, is covered in rig2_ab_fight_test's wiring block.)
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_hit_death_test.tscn
# Prints `PASS rig2_hit_death_test checks=<n>` or `FAIL ...`; exit code 1 on failure.

const MIN_CHECKS: int = 110
const DT: float = 0.015          # 4 frames = hit_react's peak (0.06 s) exactly
const NEAR: Vector2 = Vector2(20, 20)
const FAR: Vector2 = Vector2(5000, 5000)

var fails: int = 0
var checks: int = 0


class FakeAA:
	extends Node
	var current_state: int = 0
	var attack_progress: float = 0.0
	var current_damage_type: String = "slashing"
	var current_hand: String = "Main"
	var is_attacking: bool = false


class FakeWeapon:
	extends Node2D
	var id: String = ""
	var two: bool = false
	func is_two_handed() -> bool:
		return two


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
	var max_health: int = 40
	var hp: int = 40
	var _condition_tick_damage: bool = false
	func is_alive() -> bool:
		return hp > 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL ", what)


func _ready() -> void:
	await get_tree().process_frame
	Rig2Bridge.force_enabled = false
	Rig2Bridge.strict_items = true
	Rig2Bridge.corpse_body = true
	test_clips()
	test_idle()
	test_direction()
	test_guard()
	test_two_hand_stance()
	test_retrigger()
	test_no_flinch()
	await test_death()
	test_states()
	test_snap()
	await test_unseen()
	test_armless()
	test_pause()
	test_old()
	test_revival()
	if checks < MIN_CHECKS:
		fails += 1
		print("FAIL only %d checks ran (expected >= %d)" % [checks, MIN_CHECKS])
	if fails == 0:
		print("PASS rig2_hit_death_test checks=%d" % checks)
	else:
		print("FAIL rig2_hit_death_test fails=%d checks=%d" % [fails, checks])
	get_tree().quit(1 if fails > 0 else 0)


# --------------------------------------------------------------------- helpers

## A host in the tree with a bridge driven by hand (auto_sync off) unless `auto` is set.
func make(weapon_id: String = "", two: bool = false, auto: bool = false, race: String = "human",
		variant: String = "default") -> Dictionary:
	var host: FakeHost = FakeHost.new()
	host.position = NEAR
	host.race_id = race
	host.rig_scene_path = "res://RigCharacters/%s/CharacterMesh.tscn" % race
	host.rig_variant = variant
	add_child(host)
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	if weapon_id != "":
		var w: FakeWeapon = FakeWeapon.new()
		w.id = weapon_id
		w.two = two
		host.add_child(w)
		host.current_main_hand_item = w
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	if bridge != null:
		bridge.auto_sync = auto
		host.add_child(bridge)
		bridge.sync(host, 0.0)
	return {"host": host, "aa": aa, "bridge": bridge}


func steps(g: Dictionary, n: int, dt: float = DT) -> void:
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	for i: int in n:
		bridge.sync(host, dt)


func posed_all(rig: RigCharacter) -> Array[Transform2D]:
	var out: Array[Transform2D] = []
	for i: int in RigPose.POSED.size():
		out.append(rig.posed_at(i))
	return out


func xf_same(a: Transform2D, b: Transform2D, tol: float) -> bool:
	return a.x.distance_to(b.x) <= tol and a.y.distance_to(b.y) <= tol and a.origin.distance_to(b.origin) <= tol


func xf_finite(x: Transform2D) -> bool:
	return is_finite(x.x.x) and is_finite(x.x.y) and is_finite(x.y.x) and is_finite(x.y.y) \
		and is_finite(x.origin.x) and is_finite(x.origin.y)


func root_of(f: PackedFloat64Array) -> Vector2:
	return Vector2(f[RigPose.F_POS], f[RigPose.F_POS + 1])


## pos.root of the frame last applied (a plain cached frame included).
func root_now(an: RigAnimator) -> Vector2:
	var s: Dictionary = an.current_sample()
	var pos: Dictionary = s["pos"]
	var r: Vector2 = pos["root"]
	return r


func free_host(g: Dictionary) -> void:
	var host: FakeHost = g["host"]
	host.free()


## Kill a host as ProceduralCharacter does: health first, then character_died.
func kill(host: FakeHost) -> void:
	host.hp = 0
	host.character_died.emit()


## The last pose of the death clip the animator plays, as the rig would show it.
func final_pose(bridge: Rig2Bridge) -> Array[Transform2D]:
	var an: RigAnimator = bridge.animator()
	return bridge.rig().fk_flat(RigClips.sample_flat(an.death_clip(), RigClips.length(an.death_clip())))


func pose_off(a: Array[Transform2D], b: Array[Transform2D]) -> float:
	var off: float = 0.0
	for i: int in mini(a.size(), b.size()):
		off = maxf(off, a[i].origin.distance_to(b[i].origin) + a[i].x.distance_to(b[i].x) + a[i].y.distance_to(b[i].y))
	return off


# ------------------------------------------------------------------------ 1 clips

func test_clips() -> void:
	check(RigClips.has(RigAnimator.HIT_REACT) and RigClips.additive(RigAnimator.HIT_REACT), "clips: hit_react built, additive")
	check(absf(RigClips.length(RigAnimator.HIT_REACT) - 0.4) < 1e-9, "clips: hit_react 0.40 s")
	check(absf(RigAnimator.additive_peak(RigAnimator.HIT_REACT) - 0.06) < 1e-9, "clips: hit_react peaks at 0.06 s")
	check(not RigClips.loops(RigAnimator.HIT_REACT) and not RigClips.holds_last(RigAnimator.HIT_REACT), "clips: hit_react is a plain one-shot")
	for n: String in [RigAnimator.DEATH, RigAnimator.DEATH_MIRROR]:
		check(RigClips.has(n) and RigClips.holds_last(n) and not RigClips.loops(n) and not RigClips.additive(n), "clips: %s built, hold_last" % n)
		check(RigClips.marks(n).is_empty(), "clips: %s has no marks" % n)
	check(not RigAnimator.ACTIONS.has(RigAnimator.DEATH) and not RigAnimator.ACTIONS.has(RigAnimator.HIT_REACT), "clips: neither is an action")


# ------------------------------------------------------------------------- 2 idle

func test_idle() -> void:
	var g: Dictionary = make()
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	steps(g, 3)
	an.flinch(Vector2(0.0, -1.0), 1.0)
	check(an.flinching() and an.flinch_time() == 0.0, "idle: a flinch starts at clip time 0")
	check(not an.resting(), "idle: a flinching character is not resting")
	steps(g, 4)
	check(absf(an.flinch_time() - 0.06) < 1e-9, "idle: 4 frames of 0.015 s reach the peak (%.4f)" % an.flinch_time())
	var base: PackedFloat64Array = RigAnimator._flat_slot(RigAnimator.IDLE, RigAnimator.loop_index(RigAnimator.IDLE, an.idle_time())).duplicate()
	RigPose.add_flinch_flat(base, RigClips.sample_flat(RigAnimator.HIT_REACT, an.flinch_time()),
		RigAnimator.mask_slots(RigAnimator.HIT_REACT), Vector2(0.0, -1.0), 1.0, 0.0)
	var got: PackedFloat64Array = an._flat
	var off: float = 0.0
	for i: int in RigPose.F_SIZE:
		off = maxf(off, absf(got[i] - base[i]))
	check(off == 0.0, "idle: the applied frame is idle + add_flinch_flat exactly (off %.9f)" % off)
	check(root_of(got).y < -0.12, "idle: the root is shoved back (%.3f lx)" % root_of(got).y)
	steps(g, 23)    # 0.06 + 23 x 0.015 = 0.405
	check(not an.flinching() and an.resting(), "idle: over after 0.40 s, resting again")
	steps(g, 1)
	check(an._last_step >= 0, "idle: and the next frame is a plain cached one")
	free_host(g)


# -------------------------------------------------------------------- 3 direction

func test_direction() -> void:
	var attacker: Node2D = Node2D.new()
	add_child(attacker)
	for facing: float in [0.0, PI * 0.5, -2.2]:
		var g: Dictionary = make()
		var host: FakeHost = g["host"]
		var bridge: Rig2Bridge = g["bridge"]
		host.rotation = facing
		steps(g, 2)
		# the game's forward is -Y world turned by the host's rotation: an attacker in front
		attacker.global_position = host.global_position + Vector2(0, -60).rotated(facing)
		host.damaged_by.emit(attacker, Vector2.ZERO, 5.0)
		var an: RigAnimator = bridge.animator()
		check(an.flinching(), "direction %.1f: damaged_by flinches" % facing)
		check(an.flinch_push().distance_to(Vector2(0.0, -1.0)) < 1e-4,
			"direction %.1f: an attacker in front pushes toward pack -Y (%s)" % [facing, str(an.flinch_push())])
		free_host(g)
	# no attacker node: away from where it struck
	var g2: Dictionary = make()
	var h2: FakeHost = g2["host"]
	steps(g2, 1)
	h2.damaged_by.emit(null, h2.global_position + Vector2(-50, 0), 5.0)
	var p2: Vector2 = (g2["bridge"] as Rig2Bridge).animator().flinch_push()
	check(p2.distance_to(Vector2(-1.0, 0.0)) < 1e-4, "direction: from the hit point when there is no attacker (%s)" % str(p2))
	free_host(g2)
	attacker.free()
	# the maths: (1, 0) turns the root offset by 90 degrees; ZERO = (0, -1), no twist
	var idle0: PackedFloat64Array = RigClips.sample_flat(RigAnimator.IDLE, 0.0)
	var over: PackedFloat64Array = RigClips.sample_flat(RigAnimator.HIT_REACT, 0.06)
	var slots: PackedInt32Array = RigAnimator.mask_slots(RigAnimator.HIT_REACT)
	var a: PackedFloat64Array = idle0.duplicate()
	var b: PackedFloat64Array = idle0.duplicate()
	var z: PackedFloat64Array = idle0.duplicate()
	RigPose.add_flinch_flat(a, over, slots, Vector2(0.0, -1.0), 1.0, 0.0)
	RigPose.add_flinch_flat(b, over, slots, Vector2(1.0, 0.0), 1.0, 0.0)
	RigPose.add_flinch_flat(z, over, slots, Vector2.ZERO, 1.0, 0.0)
	var da: Vector2 = root_of(a) - root_of(idle0)
	var db: Vector2 = root_of(b) - root_of(idle0)
	check(absf(rad_to_deg(da.angle_to(db)) - 90.0) < 1e-4 and absf(da.length() - db.length()) < 1e-6,
		"direction: push (1, 0) turns the root offset by 90 degrees")
	check(db.x > 0.1, "direction: and shoves it toward +x (%.3f)" % db.x)
	check(b[RigPose.F_ROT_TORSO] > idle0[RigPose.F_ROT_TORSO] + 5.0, "direction: a push from the side twists the torso")
	check(z == a, "direction: ZERO is straight back, (0, -1)")
	check(a[RigPose.F_ROT_TORSO] == idle0[RigPose.F_ROT_TORSO] and a[RigPose.F_ROT_HEAD] == idle0[RigPose.F_ROT_HEAD],
		"direction: straight back has no twist")


# ------------------------------------------------------------------------ 4 guard

func test_guard() -> void:
	# [weapon, two-handed item, damage type, the clip it must choose]
	var cases: Array = [["longsword", false, "slashing", "swing_right"], ["longsword", false, "piercing", "thrust"],
		["greatsword", true, "slashing", "swing_2h"], ["greatsword", true, "piercing", "thrust_2h"],
		["shortbow", true, "ranged_arrow", "bow_draw"]]
	for c: Array in cases:
		var pair: Array = []
		for j: int in 2:
			var g: Dictionary = make(str(c[0]), bool(c[1]))
			var aa: FakeAA = g["aa"]
			aa.current_damage_type = str(c[2])
			aa.is_attacking = true
			aa.current_state = RigPose.PHASE_STRIKE
			aa.attack_progress = 0.5
			pair.append(g)
		var ga: Dictionary = pair[0]
		var gb: Dictionary = pair[1]
		var ba: Rig2Bridge = ga["bridge"]
		var bb: Rig2Bridge = gb["bridge"]
		var tag: String = "guard %s:" % str(c[3])
		if ba == null or bb == null:
			check(false, tag + " bridges built")
			continue
		steps(ga, 8)
		steps(gb, 8)
		check(ba.animator().action() == str(c[3]) and ba.animator().action_weight() >= 1.0,
			tag + " the attack plays at full weight (%s)" % ba.animator().action())
		var hb: FakeHost = gb["host"]
		hb.damaged_by.emit(null, hb.global_position + Vector2(40, -30), 8.0)
		check(bb.animator().flinching(), tag + " flinching")
		steps(ga, 4)
		steps(gb, 4)
		var xa: Array[Transform2D] = posed_all(ba.rig())
		var xb: Array[Transform2D] = posed_all(bb.rig())
		var moved: String = ""
		for i: int in xa.size():
			if i == RigPose.X_HEAD:
				continue
			if not xf_same(xa[i], xb[i], 1e-9):
				moved += " " + RigPose.POSED[i]
		check(moved == "", tag + " every posed transform but the head is bit-identical at the hit frame%s" % moved)
		var dh: float = xa[RigPose.X_HEAD].origin.distance_to(xb[RigPose.X_HEAD].origin)
		check(dh > 0.5, tag + " the head reacts (%.2f px)" % dh)
		for side: String in ["r", "l"]:
			var a1: Node2D = ba.grip_anchor(side)
			var a2: Node2D = bb.grip_anchor(side)
			check(xf_same(a1.transform, a2.transform, 1e-9), tag + " grip anchor %s (the hit area) unchanged" % side)
		check(ba.rig().bow_string_points() == bb.rig().bow_string_points(), tag + " the drawn string unchanged")
		free_host(ga)
		free_host(gb)
	# mid-ramp: a partly guarded slot moves by exactly (1 - guard) of the unguarded offset
	var base: PackedFloat64Array = RigClips.sample_flat(RigAnimator.IDLE, 0.0)
	var over: PackedFloat64Array = RigClips.sample_flat(RigAnimator.HIT_REACT, 0.06)
	var slots: PackedInt32Array = RigAnimator.mask_slots(RigAnimator.HIT_REACT)
	var full: PackedFloat64Array = base.duplicate()
	RigPose.add_flinch_flat(full, over, slots, Vector2(0.6, -0.8), 1.0, 0.0)
	for guard: float in [0.25, 0.5, 0.9]:
		var part: PackedFloat64Array = base.duplicate()
		RigPose.add_flinch_flat(part, over, slots, Vector2(0.6, -0.8), 1.0, guard)
		var worst: float = 0.0
		for i: int in slots:
			if i == RigPose.F_ROT_HEAD or i == RigPose.F_POS + 2 or i == RigPose.F_POS + 3:
				continue
			worst = maxf(worst, absf((part[i] - base[i]) - (1.0 - guard) * (full[i] - base[i])))
		check(worst < 1e-9, "guard %.2f: the hand chain moves by (1 - guard) of the unguarded offset (off %.9f)" % [guard, worst])


# ---------------------------------------------------------------- 5 2H stance

func test_two_hand_stance() -> void:
	var g: Dictionary = make("greatsword", true)
	var bridge: Rig2Bridge = g["bridge"]
	var host: FakeHost = g["host"]
	var an: RigAnimator = bridge.animator()
	var rig: RigCharacter = bridge.rig()
	steps(g, 3)
	check(an.hold() != null and an.stance_weight() >= 1.0, "2h: standing in the two-handed stance")
	if an.hold() == null:
		free_host(g)
		return
	host.damaged_by.emit(null, host.global_position + Vector2(-50, 0), 8.0)
	steps(g, 4)
	var spec: RigPose.HoldSpec = an.hold()
	var org: Vector2 = rig.origin()
	var xm: Transform2D = rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * spec.main + 2)
	var xo: Transform2D = rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * spec.off + 2)
	var miss: float = (xm * (spec.point - org)).distance_to(xo * (spec.off_centre - org)) * rig.world_scale()
	check(miss <= 1.0, "2h: at the flinch's peak the off fist is on grip2 (%.3f world px)" % miss)
	check(root_of(an._flat).length() >= 0.1, "2h: and the root is shoved (%.3f lx)" % root_of(an._flat).length())
	free_host(g)


# ------------------------------------------------------------------ 6 retrigger

func test_retrigger() -> void:
	var g: Dictionary = make()
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	steps(g, 2)
	an.flinch(Vector2(0.0, -1.0), 1.0)
	steps(g, 2)
	an.flinch(Vector2(0.0, -1.0), 1.0)
	check(absf(an.flinch_time() - 0.03) < 1e-9, "retrigger: a hit before the peak keeps the clip time (%.4f)" % an.flinch_time())
	steps(g, 15)    # 0.255
	var before: float = an.flinch_amplitude() * an._fl_root(an.flinch_time())
	an.flinch(Vector2(0.0, -1.0), 1.0)
	check(an.flinch_time() <= 0.06 + 1e-9, "retrigger: a hit after the peak rewinds onto the rising edge (%.4f)" % an.flinch_time())
	check(absf(an.flinch_amplitude() * an._fl_root(an.flinch_time()) - before) < 1e-4, "retrigger: at the height the root shows now")
	# a harder hit mid-rise: the amplitude grows, the height shown is kept
	steps(g, 1)
	var shown: float = an.flinch_amplitude() * an._fl_root(an.flinch_time())
	an.flinch(Vector2(0.0, -1.0), 1.3)
	check(an.flinch_amplitude() == 1.3 and absf(an.flinch_amplitude() * an._fl_root(an.flinch_time()) - shown) < 1e-4,
		"retrigger: a harder hit raises the amplitude from the height shown")
	free_host(g)
	# one hit's own fastest per-frame root move, at 60 Hz, then ten hits 0.1 s apart from
	# directions turning by 70 degrees each time
	for k: float in [0.7, 1.3]:
		var one: float = _root_speed([0.0], [Vector2(0.0, -1.0)], k)
		var times: Array = []
		var pushes: Array = []
		for i: int in 10:
			times.append(0.1 * i)
			pushes.append(Vector2.from_angle(deg_to_rad(-90.0 + 70.0 * i)))
		var many: float = _root_speed(times, pushes, k)
		# the turning push adds a little to the clip's own rise (FLINCH_TURN); no jump
		check(many <= one * 1.1, "retrigger k %.1f: 10 hits move the root at most 10 %% faster per frame than one hit (%.4f vs %.4f lx)" % [k, many, one])
		if k < 1.0:
			check(many <= 0.05, "retrigger k 0.7: at most 0.05 lx per 60 Hz frame (%.4f)" % many)
	# the flinch ends hit_react's length after the last rewind: at most 0.40 s after the last hit
	var g2: Dictionary = make()
	var an2: RigAnimator = (g2["bridge"] as Rig2Bridge).animator()
	steps(g2, 1, 1.0 / 60.0)
	an2.flinch(Vector2(0.0, -1.0), 1.0)
	steps(g2, 12, 1.0 / 60.0)
	an2.flinch(Vector2(1.0, 0.0), 1.0)
	var n: int = 0
	while an2.flinching() and n < 100:
		steps(g2, 1, 1.0 / 60.0)
		n += 1
	check(n <= 24 and n >= 18, "retrigger: over %.3f s after the last hit (<= 0.40)" % (n / 60.0))
	free_host(g2)


## The largest per-frame (60 Hz) change of pos.root over a run with hits at `times`.
func _root_speed(times: Array, pushes: Array, k: float) -> float:
	var g: Dictionary = make()
	var an: RigAnimator = (g["bridge"] as Rig2Bridge).animator()
	steps(g, 1, 1.0 / 60.0)
	var last: Vector2 = root_now(an)
	var worst: float = 0.0
	var next: int = 0
	var t: float = 0.0
	for f: int in 120:
		while next < times.size() and float(times[next]) <= t + 1e-9:
			var p: Vector2 = pushes[next]
			an.flinch(p, k)
			next += 1
		steps(g, 1, 1.0 / 60.0)
		t += 1.0 / 60.0
		var r: Vector2 = root_now(an)
		worst = maxf(worst, r.distance_to(last))
		last = r
	free_host(g)
	return worst


# ----------------------------------------------------------------- 7 no flinch

func test_no_flinch() -> void:
	var g: Dictionary = make()
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	steps(g, 2)
	var n0: int = Rig2Bridge.flinch_count
	host.damaged_by.emit(null, Vector2.ZERO, 0.0)
	check(not an.flinching(), "no flinch: 0 damage")
	host._condition_tick_damage = true
	host.damaged_by.emit(null, Vector2.ZERO, 5.0)
	host._condition_tick_damage = false
	check(not an.flinching(), "no flinch: a damage-over-time tick")
	bridge.set_active(false)
	host.damaged_by.emit(null, Vector2.ZERO, 5.0)
	check(not an.flinching(), "no flinch: on stand-by")
	bridge.set_active(true)
	host.visible = false
	host.damaged_by.emit(null, Vector2.ZERO, 5.0)
	check(not an.flinching(), "no flinch: hidden")
	host.visible = true
	bridge._unseen = true
	host.damaged_by.emit(null, Vector2.ZERO, 5.0)
	check(not an.flinching(), "no flinch: out of view")
	bridge._unseen = false
	check(Rig2Bridge.flinch_count == n0, "no flinch: none counted")
	host.damaged_by.emit(null, Vector2.ZERO, 5.0)
	check(an.flinching() and Rig2Bridge.flinch_count == n0 + 1, "no flinch: control, a plain hit flinches")
	steps(g, 30)
	# the death blow: is_alive() is already false while damaged_by runs
	host.hp = 0
	host.damaged_by.emit(null, host.global_position + Vector2(-30, 0), 99.0)
	check(not an.flinching(), "no flinch: the death blow (death takes over)")
	host.character_died.emit()
	bridge.sync(host, DT)
	check(an.dying() and not an.flinching(), "no flinch: dying, and no flinch on top")
	an.flinch(Vector2(1.0, 0.0), 1.0)
	check(not an.flinching(), "no flinch: flinch() is ignored while dead")
	free_host(g)


# --------------------------------------------------------------------- 8 death

func test_death() -> void:
	var g: Dictionary = make("longsword", false, true)
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	var rig: RigCharacter = bridge.rig()
	for i: int in 3:
		await get_tree().process_frame
	check(rig.hand_pose("r") == "grip", "death: the sword hand grips while alive")
	kill(host)
	await get_tree().process_frame
	await get_tree().process_frame
	check(an.dying() and bridge.is_processing() and bridge.visible, "death: dying, processing, visible")
	check(rig.hand_pose("r") == "open", "death: the sword hand opens (%s)" % rig.hand_pose("r"))
	check(an.death_clip() == RigAnimator.DEATH, "death: no push, the plain clip")
	var mid: Array[Transform2D] = posed_all(rig)
	var t0: int = Time.get_ticks_msec()
	while not an.corpse_done() and Time.get_ticks_msec() - t0 < 4000:
		await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
	check(an.corpse_done() and an.resting(), "death: the clip lands and the animator rests")
	var final: Array[Transform2D] = final_pose(bridge)
	var now: Array[Transform2D] = posed_all(rig)
	check(pose_off(now, final) < 1e-4, "death: posed = the clip's last pose (off %.9f)" % pose_off(now, final))
	check(pose_off(mid, final) > 5.0, "death: and the mid-clip pose was another (%.1f)" % pose_off(mid, final))
	check(is_equal_approx(rig.rotation, deg_to_rad(bridge._twist)), "death: the twist is on the rig node (%.1f deg)" % bridge._twist)
	check(absf(bridge._twist) <= Rig2Bridge.DEATH_TWIST_MAX, "death: the twist is at most 45 degrees")
	check(not bridge.is_processing(), "death: a finished corpse does not process")
	var posed: int = an.updates
	var xs: Array[Transform2D] = posed_all(rig)
	for i: int in 60:
		await get_tree().process_frame
		bridge.sync(host, DT)
	check(an.updates == posed and posed_all(rig) == xs, "death: 60 more frames, no pose work, nothing moves")
	free_host(g)
	# a blow from -x pushes +x: the mirrored fall, the node turned toward the push
	var g2: Dictionary = make()
	var h2: FakeHost = g2["host"]
	var b2: Rig2Bridge = g2["bridge"]
	steps(g2, 2)
	h2.hp = 0
	# (the art faces +Y, the game -Y: the rig is turned by PI, so world +x is pack -x and a
	# blow from world +x pushes toward pack +x)
	h2.damaged_by.emit(null, h2.global_position + Vector2(40, -10), 60.0)
	h2.character_died.emit()
	b2.sync(h2, DT)
	check(b2.animator().death_clip() == RigAnimator.DEATH_MIRROR, "death: a push toward +x falls the mirrored way")
	check(absf(b2._twist) <= Rig2Bridge.DEATH_TWIST_MAX + 1e-6 and absf(b2._twist) > 1.0, "death: turned toward the push (%.1f deg)" % b2._twist)
	steps(g2, 2)
	check(absf(b2.rig().rotation) < absf(deg_to_rad(b2._twist)), "death: the twist eases in (no pop at the start)")
	steps(g2, 90)
	check(is_equal_approx(b2.rig().rotation, deg_to_rad(b2._twist)), "death: and is whole once it lies")
	free_host(g2)


# -------------------------------------------------------------------- 9 states

func test_states() -> void:
	var finals: Array = []
	var idle_step: float = 0.0
	for state: String in ["idle", "walking", "swinging", "two_hand", "drawing", "flinch"]:
		var weapon: String = str({"idle": "", "walking": "", "swinging": "longsword", "two_hand": "greatsword",
			"drawing": "shortbow", "flinch": "longsword"}[state])
		var g: Dictionary = make(weapon, state == "two_hand" or state == "drawing")
		var host: FakeHost = g["host"]
		var aa: FakeAA = g["aa"]
		var bridge: Rig2Bridge = g["bridge"]
		var an: RigAnimator = bridge.animator()
		if state == "swinging" or state == "drawing":
			aa.current_damage_type = "slashing" if state == "swinging" else "ranged_arrow"
			aa.is_attacking = true
			aa.current_state = RigPose.PHASE_STRIKE if state == "swinging" else RigPose.PHASE_WINDUP
			aa.attack_progress = 0.3 if state == "swinging" else 0.95
		host.is_moving = state == "walking"
		for i: int in 10:
			if state == "walking":
				host.position += Vector2(0, -1.5)
			bridge.sync(host, DT)
		if state == "walking":
			check(an.walk_weight() > 0.5, "states: walking")
		if state == "two_hand":
			check(an.hold() != null, "states: in the 2H stance")
		if state == "drawing":
			check(an.string_shown(), "states: mid-draw the string is drawn")
		if state == "flinch":
			host.damaged_by.emit(null, host.global_position + Vector2(0, -40), 5.0)
			for i: int in 4:
				bridge.sync(host, DT)
			check(an.flinching(), "states: mid-flinch")
		var before: Array[Transform2D] = posed_all(bridge.rig())
		kill(host)
		bridge.sync(host, DT)
		var first: float = pose_off(before, posed_all(bridge.rig()))
		var worst: float = 0.0
		for i: int in 89:
			var prev: Array[Transform2D] = posed_all(bridge.rig())
			bridge.sync(host, DT)
			worst = maxf(worst, pose_off(prev, posed_all(bridge.rig())))
		if state == "idle":
			idle_step = maxf(worst, first)
		check(first <= 3.0 * idle_step + 1e-6,
			"states %s: no pop on the first death frame (%.2f vs idle fall's largest step %.2f)" % [state, first, idle_step])
		check(an.corpse_done(), "states %s: landed" % state)
		check(an.hold() == null and an.bow() == null and not an.string_shown() and an.action() == "",
			"states %s: no hold, no bow, no string, no action" % state)
		check(not bool(bridge._gripping["r"]) and not bool(bridge._gripping["l"]), "states %s: both fists open" % state)
		check(bridge.rig().bow_string_points().is_empty(), "states %s: no drawn string on the rig" % state)
		finals.append(posed_all(bridge.rig()))
		free_host(g)
	var a: Array[Transform2D] = finals[0]
	for j: int in range(1, finals.size()):
		var b: Array[Transform2D] = finals[j]
		check(pose_off(a, b) < 1e-6, "states: one final pose whatever it was doing (state %d off %.9f)" % [j, pose_off(a, b)])


# ---------------------------------------------------------------------- 10 snap

func test_snap() -> void:
	var g: Dictionary = make("longsword")
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	steps(g, 3)
	host.hp = 0            # no character_died: a corpse restored or rebuilt
	check(bridge.take_corpse(host), "snap: take_corpse draws the corpse")
	check(an.corpse_done() and absf(an.death_time() - RigClips.length(RigAnimator.DEATH)) < 1e-9, "snap: at the last pose at once")
	check(not bridge.is_processing() and bridge.visible, "snap: visible, nothing processes")
	check(pose_off(posed_all(bridge.rig()), final_pose(bridge)) < 1e-4, "snap: posed")
	check(is_equal_approx(bridge.rig().rotation, deg_to_rad(bridge._twist)), "snap: with the whole twist")
	var posed: int = an.updates
	steps(g, 5)
	check(an.updates == posed, "snap: no more pose work")
	check(bridge.take_corpse(host) and an.updates == posed, "snap: a second take_corpse changes nothing")
	free_host(g)


# -------------------------------------------------------------------- 11 unseen

func test_unseen() -> void:
	var was_cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.view_cull = true
	for how: String in ["out of view", "hidden"]:
		var g: Dictionary = make("longsword", false, true)
		var host: FakeHost = g["host"]
		var bridge: Rig2Bridge = g["bridge"]
		bridge.auto_lod = true
		var an: RigAnimator = bridge.animator()
		for i: int in 3:
			await get_tree().process_frame
		if how == "hidden":
			host.visible = false
		else:
			host.position = FAR
		for i: int in 6:
			await get_tree().process_frame
		var posed: int = an.updates
		kill(host)
		var t0: int = Time.get_ticks_msec()
		while not an.corpse_done() and Time.get_ticks_msec() - t0 < 4000:
			await get_tree().process_frame
		await get_tree().process_frame
		check(an.corpse_done() and an.updates == posed + 1, "unseen (%s): exactly one pose, the last (%d)" % [how, an.updates - posed])
		check(not bridge.is_processing(), "unseen (%s): then nothing processes" % how)
		check(pose_off(posed_all(bridge.rig()), final_pose(bridge)) < 1e-4, "unseen (%s): on the last pose" % how)
		check(is_equal_approx(bridge.rig().rotation, deg_to_rad(bridge._twist)), "unseen (%s): with the whole twist" % how)
		host.visible = true
		host.position = NEAR
		posed = an.updates
		for i: int in 5:
			await get_tree().process_frame
		check(an.updates == posed and not bridge.is_processing(), "unseen (%s): seen again, static" % how)
		free_host(g)
	Rig2Bridge.view_cull = was_cull


# ------------------------------------------------------------------- 12 armless

## No installed pack lacks arms (orc/ashen inherits the default variant's arm frames), so
## an arm-less pack is made here from human's frames for the maths, and orc/ashen goes
## through the bridge like any other variant.
func test_armless() -> void:
	var src: Dictionary = RigLibrary.race("human", "default").get("frames", {})
	var frames: Dictionary = {}
	for k: String in src:
		if not (k.begins_with("upperarm") or k.begins_with("forearm") or k.begins_with("hand") or k.begins_with("palm")
				or k.begins_with("grip") or k.begins_with("wrist")):
			frames[k] = src[k]
	check(not RigPose.has_arm(frames, "r") and not RigPose.has_arm(frames, "l"), "armless: the made-up pack has no arms")
	var plan: RigPose.FkPlan = RigPose.fk_plan(frames)
	var out: Array[Transform2D] = []
	out.resize(RigPose.POSED.size() + 1)
	var s: PackedFloat64Array = RigClips.sample_flat(RigAnimator.IDLE, 0.0)
	RigPose.add_flinch_flat(s, RigClips.sample_flat(RigAnimator.HIT_REACT, 0.06), RigAnimator.mask_slots(RigAnimator.HIT_REACT),
		Vector2(0.6, -0.8), 1.3, 0.0)
	RigPose.fk_into(plan, s, out)
	var fin: bool = xf_finite(out[RigPose.X_TORSO]) and xf_finite(out[RigPose.X_HEAD])
	RigPose.fk_into(plan, RigClips.sample_flat(RigAnimator.DEATH, 1.0), out)
	fin = fin and xf_finite(out[RigPose.X_TORSO]) and xf_finite(out[RigPose.X_HEAD])
	check(fin, "armless: flinch and death poses are finite without arms")
	var g: Dictionary = make("", false, false, "orc", "ashen")
	var bridge: Rig2Bridge = g["bridge"]
	check(bridge != null, "armless: orc/ashen bridge built")
	if bridge == null:
		free_host(g)
		return
	var host: FakeHost = g["host"]
	var an: RigAnimator = bridge.animator()
	steps(g, 2)
	host.damaged_by.emit(null, host.global_position + Vector2(0, 50), 10.0)
	check(an.flinching(), "armless: flinches")
	steps(g, 4)
	var ok: bool = true
	for x: Transform2D in posed_all(bridge.rig()):
		ok = ok and xf_finite(x)
	check(ok, "armless: finite transforms mid-flinch")
	kill(host)
	steps(g, 90)
	check(an.corpse_done(), "armless: dies and lands")
	ok = true
	for x: Transform2D in posed_all(bridge.rig()):
		ok = ok and xf_finite(x)
	check(ok, "armless: finite transforms as a corpse")
	free_host(g)


# --------------------------------------------------------------------- 13 pause

func test_pause() -> void:
	var g: Dictionary = make()
	var host: FakeHost = g["host"]
	var an: RigAnimator = (g["bridge"] as Rig2Bridge).animator()
	steps(g, 2)
	an.flinch(Vector2(0.0, -1.0), 1.0)
	steps(g, 2)
	var ft: float = an.flinch_time()
	get_tree().paused = true
	steps(g, 5, 0.1)
	check(an.flinch_time() == ft and an.flinching(), "pause: the flinch clock stands still")
	get_tree().paused = false
	kill(host)
	steps(g, 3)
	var dt: float = an.death_time()
	get_tree().paused = true
	steps(g, 5, 0.1)
	check(an.death_time() == dt and an.dying(), "pause: the death clock stands still")
	get_tree().paused = false
	free_host(g)


# ----------------------------------------------------------------------- 14 old

func test_old() -> void:
	Rig2Bridge.corpse_body = false
	var g: Dictionary = make("longsword")
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	steps(g, 2)
	kill(host)
	steps(g, 1)
	check(not bridge.visible and not bridge.is_processing() and not bridge.animator().dead(), "old: corpse_body off hides the bridge at death")
	check(not bridge.take_corpse(host), "old: and take_corpse declines (the tombstone stays)")
	Rig2Bridge.corpse_body = true
	free_host(g)


# ------------------------------------------------------------------- 15 revival

func test_revival() -> void:
	var g: Dictionary = make("longsword")
	var host: FakeHost = g["host"]
	var bridge: Rig2Bridge = g["bridge"]
	var an: RigAnimator = bridge.animator()
	steps(g, 2)
	host.hp = 0
	host.damaged_by.emit(null, host.global_position + Vector2(-40, -40), 50.0)
	host.character_died.emit()
	steps(g, 90)
	check(an.corpse_done(), "revival: dead first")
	host.hp = 20
	bridge.sync(host, DT)
	check(not an.dead() and bridge.rig().rotation == 0.0, "revival: alive, rig rotation back to 0")
	check(bool(bridge._gripping["r"]) and bridge.rig().hand_pose("r") == "grip", "revival: the sword hand grips again")
	check(bridge.visible, "revival: shown")
	free_host(g)
	# a bridge driving itself processes again
	var g2: Dictionary = make("", false, true)
	var h2: FakeHost = g2["host"]
	var b2: Rig2Bridge = g2["bridge"]
	h2.hp = 0
	check(b2.take_corpse(h2) and not b2.is_processing(), "revival: a snapped corpse does not process")
	h2.hp = 10
	b2.poll(h2)
	check(b2.is_processing() and not b2.animator().dead(), "revival: alive again, it processes")
	free_host(g2)
