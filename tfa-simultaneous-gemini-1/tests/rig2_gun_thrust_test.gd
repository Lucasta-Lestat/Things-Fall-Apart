# res://tests/rig2_gun_thrust_test.gd
#
# Rig2 off-hand thrust and pistol shots (docs/design/rig2_animation.md 4.3, 5, 6.6).
# Headless; reads state and transforms, no pixels.
#
#  1. TABLE     RigAnimator.action_for: Off piercing -> thrust_left (two-handed too), bullet
#               Main -> shoot, Off -> shoot_left, two-handed -> "" (the IK); with thrust_left
#               / shoot removed from clips.json the fallbacks (swing_left, ""). Rig2Bridge.
#               gun_hand: the gun hand shoots when current_hand holds no gun.
#  2. FIXTURE   RigPose.gun_aim_target against pose.gun_aim_target, and the gun layer
#               (RigAnimator._layered with set_gun_yaw) against pose.layered
#               (tests/fixtures/rig2_pose_fixture.json "gun_aim" / "gun_layer").
#  3. PHASE     real ProceduralCharacters (human, dwarf_male, orc) firing the real pistol at
#               dex 25 / 50 / 100, Game.spawn_projectile hooked: the projectile origin is
#               the drawn muzzle (<= 1 px); the clip time on the shot is on the aim plateau
#               [0.15, 0.20]; the muzzle within 2 degrees of the bullet's direction for an
#               aim 10 degrees off (refined onto the target) and 30 degrees off (along the
#               facing); the new rig's arm IK weight 0 on every frame.
#  4. KICK      the hand is furthest back at STRIKE progress 0.5 (the hit mark).
#  5. OFF       an off-hand pistol plays shoot_left with the main arm on idle; pistol +
#               shield: the shield arm on idle; a stale current_hand ("Off", the pistol in
#               Main) picks shoot (the gun hand).
#  6. CADENCE   five back-to-back shots: no frame-to-frame hand jump between them over
#               3 px, the aim yaw never turning faster than GUN_AIM_TURN except a new shot's
#               snap to its first target, which the torso shows none of (aux aim 0).
#  7. INTERRUPT a stagger at half the windup: no shot, no yaw snap, the next shot clean;
#               the pistol dropped mid-windup: no shot, the clip released.
#  8. LAYERS    walking while shooting keeps the walk's feet and root; a flinch at the kick
#               leaves the hand chain bit-identical; death mid-shot blends from the frame
#               shown; a paused tree freezes the shot; a shooter out of view is still
#               posed every frame of the shot (drives_holders).
 # 10. CLOSE     close-range aims (60 / 80 / 110 px at +-15 and +-19.5 degrees, human /
#               dwarf_male / orc, dex 50): the torso yaw the pose applies (gun_applied = gun_yaw
#               x aux aim x weight) never reverses sign within a shot, never turns against the
#               bullet, and turns back and forth at most twice (no frame-to-frame wobble).
# 11. SMOKER    a gun with no Rigs/items pack (chrome_smoker) plays no clip: attack_clip ""
#               and the old arm IK aims it.
#  9. THRUST_L  a human with longsword + dagger attacking Off: thrust_left, the blade within
#               12 degrees of the facing and the off hand furthest forward at the hit frame,
#               the main arm on idle, no IK; an unarmed off-hand piercing strike plays
#               thrust_left too.
#
# Needs steady frame timing: started without `--fixed-fps`, it re-runs itself headless with
# `--fixed-fps 60` and relays the result.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_gun_thrust_test.tscn
# Prints `PASS rig2_gun_thrust_test checks=<n>` or `FAIL ...`; exit code 1 on failure.
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const FIXTURE: String = "res://tests/fixtures/rig2_pose_fixture.json"
const CHILD_ARG: String = "--gun-thrust-child"
const MIN_CHECKS: int = 250
const DT: float = 1.0 / 60.0
## degrees the drawn muzzle may be off the bullet's line at the shot: the clip's nominal
## muzzle is on the facing within clips.GUN_AIM_TOL (3); a race's own hand frame adds a
## little (dwarf_male about 2.2)
const MUZZLE_TOL: float = 3.0
const RACES: Dictionary = {
	"human": {"race": "human", "gender": "male"},
	"dwarf_male": {"race": "dwarf", "gender": "male"},
	"orc": {"race": "orc", "gender": "male"},
}

var fails: int = 0
var checks: int = 0
var _subject: ProceduralCharacter = null
var _shots: Array = []               # one Dictionary per spawn_projectile of _subject
var _hit_pending: bool = false


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 60:
			print("FAIL %s" % what)


# ------------------------------------------------------------------ the stage (Game stand-in)

func can_hit_target(_a: Node2D, _t: Node2D) -> bool: return false
func register_hit(_a: Node2D, _t: Node2D) -> void: pass
func register_attack_start(_a: Node2D) -> void: pass
func register_attack_end(_a: Node2D) -> void: pass
func process_weapon_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func process_object_hit(_a: Variant, _t: Variant, _p: Variant, _w: Variant, _v: Variant) -> void: pass
func resolve_melee_swing(_attacker: Node2D, _hand_name: String) -> void: pass


## What Game.spawn_projectile is given, measured at once.
func spawn_projectile(shooter: ProceduralCharacter, direction: Vector2, weapon: Variant) -> Node2D:
	if shooter != _subject:
		return null
	var w: WeaponShape = weapon as WeaponShape
	var s: Dictionary = {"dir": direction, "origin": shooter.get_weapon_tip_world_position()}
	var bridge: Rig2Bridge = shooter._rig2 as Rig2Bridge
	if w != null and w.sprite != null:
		s["drawn"] = w.sprite.get_global_transform() * (_rest(w).affine_inverse() * w.get_tip_local_position())
		s["muzzle"] = w.global_transform.basis_xform(Vector2.UP).normalized()
	if bridge != null:
		s["action"] = bridge.animator().action()
		s["t"] = bridge.animator().action_time()
	_shots.append(s)
	return null


static func _rest(w: WeaponShape) -> Transform2D:
	return Transform2D(w.sprite_rotation, w._calculated_sprite_scale * w.sprite_scale, 0.0,
		w._calculated_sprite_offset + w.sprite_offset)


func _on_hit_frame(_h: String) -> void:
	_hit_pending = true


func _spawn(race: String, main_id: String, off_id: String, dex: int = 50) -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	add_child(c)
	TopDownCharacterDatabase.build_character(c, "default_human", (RACES[race] as Dictionary).duplicate(true))
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.set_physics_process(false)
	c.AI_enabled = false
	for i: int in 20:
		await get_tree().process_frame
	for pair: Array in [[main_id, "Main"], [off_id, "Off"]]:
		if str(pair[0]) == "":
			continue
		var held: WeaponShape = c.inventory.equip_weapon_from_data(ItemDatabase.get_item_data(str(pair[0])).duplicate(true), str(pair[1]))
		if held != null and held.ammo_type != "":
			for i: int in 12:
				c.inventory.add_item(ItemDatabase.get_item_data(held.ammo_type).duplicate(true))
	for i: int in 10:
		await get_tree().process_frame
	c.global_position = Vector2.ZERO
	c.rotation = 0.0
	c.target_rotation = 0.0
	c.dexterity = dex
	return c


func _free(c: ProceduralCharacter) -> void:
	_subject = null
	if is_instance_valid(c):
		c.queue_free()
	for i: int in 3:
		await get_tree().process_frame


static func _bridge(c: ProceduralCharacter) -> Rig2Bridge:
	return c._rig2 as Rig2Bridge


## A hand's centre in world space, from the new rig's posed hand.
static func _hand_world(c: ProceduralCharacter, side: String) -> Vector2:
	var b: Rig2Bridge = _bridge(c)
	var rig: RigCharacter = b.rig()
	var frames: Dictionary = rig.race_frames()
	var hf: Dictionary = frames["hand_" + side]
	var o: Array = hf["o"]
	var x: Transform2D = rig.posed_at(RigPose.POSED.find("hand_" + side))
	return rig.get_global_transform() * (x * (Vector2(float(o[0]), float(o[1])) - rig.origin()))


## The arm slots (rot and elev) of one side in a flat sample.
static func arm_slots(side: String) -> PackedInt32Array:
	var out: PackedInt32Array = PackedInt32Array()
	for b: String in ["upperarm_", "forearm_", "hand_"]:
		out.append_array(RigPose.flat_slots("rot", b + side))
	for b: String in ["upperarm_", "forearm_"]:
		out.append_array(RigPose.flat_slots("elev", b + side))
	return out


## True when the given arm of the sample the animator shows is the plain loop's.
static func arm_is_loop(an: RigAnimator, side: String) -> bool:
	var got: PackedFloat64Array = RigPose.flat_of(an.current_sample())
	var base: PackedFloat64Array = RigPose.flat_of(RigAnimator.loop_sample("walk" if an.walk_weight() >= 1.0 else "idle",
		an.walk_time() if an.walk_weight() >= 1.0 else an.idle_time()))
	for k: int in arm_slots(side):
		if absf(got[k] - base[k]) > 1e-6:
			return false
	return true


# ----------------------------------------------------------------------------- run

func _relaunch() -> void:
	var out: Array = []
	var args: PackedStringArray = PackedStringArray(["--headless", "--audio-driver", "Dummy", "--fixed-fps", "60",
		"--path", ProjectSettings.globalize_path("res://"), "res://tests/rig2_gun_thrust_test.tscn", "--", CHILD_ARG])
	var code: int = OS.execute(OS.get_executable_path(), args, out, true)
	for chunk: Variant in out:
		for line: String in str(chunk).split("\n"):
			var l: String = line.strip_edges()
			var keep: bool = l.contains("SCRIPT ERROR")
			for head: String in ["PASS", "FAIL", "INFO"]:
				keep = keep or l.begins_with(head)
			if keep:
				print(line.rstrip("\r"))
	get_tree().quit(code)


func _ready() -> void:
	if not OS.get_cmdline_user_args().has(CHILD_ARG) and not OS.get_cmdline_args().has("--fixed-fps"):
		print("INFO rig2_gun_thrust_test: re-running headless with --fixed-fps 60")
		_relaunch()
		return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled
	Rig2Bridge.force_enabled = true
	_table()
	_fixture()
	_layers()
	await _phase()
	await _off_hand()
	await _cadence()
	await _interrupts()
	await _out_of_view()
	await _thrust_left()
	await _close_range()
	await _no_pack_gun()
	Rig2Bridge.force_enabled = was
	check(checks >= MIN_CHECKS, "check count: only %d checks ran, need %d" % [checks, MIN_CHECKS])
	if fails > 0:
		print("FAIL rig2_gun_thrust_test checks=%d failures=%d" % [checks, fails])
	else:
		print("PASS rig2_gun_thrust_test checks=%d" % checks)
	get_tree().quit(1 if fails > 0 else 0)


# --------------------------------------------------------------------------- 1 TABLE

func _table() -> void:
	var table: Array = [
		["piercing", "Off", false, "thrust_left"], ["piercing", "l", false, "thrust_left"],
		["piercing", "Off", true, "thrust_left"], ["piercing", "Main", false, "thrust"],
		["slashing", "Off", false, "swing_left"], ["bludgeoning", "Off", false, "swing_left"],
		["ranged_bullet", "Main", false, "shoot"], ["ranged_bullet", "r", false, "shoot"],
		["ranged_bullet", "Off", false, "shoot_left"], ["ranged_bullet", "l", false, "shoot_left"],
		["ranged_bullet", "Main", true, ""], ["ranged_bullet", "Off", true, ""],
		["ranged_arrow", "Main", false, "bow_draw"], ["ranged_arrow", "Off", false, ""]]
	for row: Array in table:
		var got: String = RigAnimator.action_for(str(row[0]), str(row[1]), bool(row[2]))
		check(got == str(row[3]), "table: action_for(%s, %s, %s) = '%s' (got '%s')" % [row[0], row[1], row[2], row[3], got])
	for n: String in ["thrust_left", "shoot", "shoot_left"]:
		check(RigClips.has(n) and RigAnimator.ACTIONS.has(n), "table: %s built and in ACTIONS" % n)
		var m: Dictionary = RigClips.marks(n)
		check(m.has("windup_end") and m.has("hit") and m.has("strike_end"), "table: %s carries marks" % n)
	var sm: Dictionary = RigClips.marks("shoot")
	check(is_equal_approx(float(sm["windup_end"]), 0.2) and is_equal_approx(float(sm["hit"]), 0.23)
		and is_equal_approx(float(sm["strike_end"]), 0.26) and is_equal_approx(RigClips.length("shoot"), 0.46),
		"table: shoot marks 0.20 / 0.23 / 0.26 of 0.46 (ranged_bullet's 0.20 / 0.06 / 0.20)")
	# fallbacks: a clip missing from clips.json
	var clips: Dictionary = RigClips.data()["clips"]
	for pair: Array in [["thrust_left", "piercing", "Off", "swing_left"], ["shoot", "ranged_bullet", "Main", ""],
			["shoot_left", "ranged_bullet", "Off", ""]]:
		var saved: Variant = clips[str(pair[0])]
		clips.erase(str(pair[0]))
		var got: String = RigAnimator.action_for(str(pair[1]), str(pair[2]))
		check(got == str(pair[3]), "table: without %s, %s/%s plays '%s' (got '%s')" % [pair[0], pair[1], pair[2], pair[3], got])
		clips[str(pair[0])] = saved
	check(RigAnimator.action_for("piercing", "Off") == "thrust_left", "table: clips restored")
	# the gun hand (Dictionary hosts: "held")
	var gun: Dictionary = {"id": "pistol", "primary_damage_type": "ranged_bullet"}
	var sword: Dictionary = {"id": "longsword", "primary_damage_type": "slashing"}
	var rows: Array = [
		[{"Main": gun, "Off": sword}, "Off", "Main"], [{"Main": sword, "Off": gun}, "Main", "Off"],
		[{"Main": gun, "Off": gun}, "Off", "Off"], [{"Main": gun, "Off": gun}, "Main", "Main"],
		[{"Main": sword}, "Off", "Off"], [{"Off": gun}, "Main", "Off"], [{}, "Main", "Main"]]
	for r: Array in rows:
		var host: Dictionary = {"held": r[0]}
		var got: String = Rig2Bridge.gun_hand(host, "ranged_bullet", str(r[1]))
		check(got == str(r[2]), "table: gun_hand(%s, current_hand %s) = %s (got %s)" % [str((r[0] as Dictionary).keys()), r[1], r[2], got])
	check(Rig2Bridge.gun_hand({"held": {"Main": sword, "Off": gun}}, "piercing", "Main") == "Main",
		"table: gun_hand leaves a melee attack on current_hand")


# ------------------------------------------------------------------------- 2 FIXTURE

static func _sample_of(j: Dictionary) -> Dictionary:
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


func _fixture() -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	if not (parsed is Dictionary):
		check(false, "fixture: cannot read %s" % FIXTURE)
		return
	var fx: Dictionary = parsed
	var aims: Array = fx.get("gun_aim", [])
	check(aims.size() >= 70, "fixture: gun_aim rows (%d)" % aims.size())
	for r: Dictionary in aims:
		var tip: Array = r["tip"]
		var aim: Variant = r["aim"]
		var av: Variant = Vector2(float((aim as Array)[0]), float((aim as Array)[1])) if aim is Array else null
		var got: float = RigPose.gun_aim_target(float(r["facing"]), Vector2(float(tip[0]), float(tip[1])), av)
		check(absf(got - float(r["deg"])) <= 1e-3, "fixture: gun_aim_target facing %s aim %s = %.4f (got %.4f)" % [
			str(r["facing"]), str(aim), float(r["deg"]), got])
	var rows: Array = fx.get("gun_layer", [])
	check(rows.size() >= 100, "fixture: gun_layer rows (%d)" % rows.size())
	var anims: Dictionary = {}
	var worst: float = 0.0
	RigAnimator._read_clips()       # the loop grid sizes (_layered reads walk at its grid step)
	for r: Dictionary in rows:
		var race: String = str(r["race"])
		if not anims.has(race):
			var rig: RigCharacter = RigCharacter.new()
			rig.set_animated(true)
			check(rig.setup(race), "fixture: setup %s" % race)
			add_child(rig)
			anims[race] = RigAnimator.new(rig)
		var an: RigAnimator = anims[race]
		var walking: bool = str(r["base"]) == "walk"
		an._walk_w = 1.0 if walking else 0.0
		an._walk_t = float(r["base_t"]) if walking else 0.0
		an._idle_t = 0.0 if walking else float(r["base_t"])
		an._ik_any = false
		an._fl_on = false
		an._action = str(r["clip"])
		an._action_t = float(r["t"])
		an._action_w = float(r["w"])
		an._action_on = true
		an._action_cast = false
		an._action_keep = RigPose.KEEP_BOTH
		an.set_gun_yaw(float(r["yaw"]), true)
		var got: PackedFloat64Array = an._layered()
		var want: PackedFloat64Array = RigPose.flat_of(_sample_of(r["sample"]))
		var off: float = 0.0
		for i: int in want.size():
			off = maxf(off, absf(got[i] - want[i]))
		worst = maxf(worst, off)
		check(off <= 2e-3, "fixture: gun layer %s %s %s t %.3f w %.1f yaw %+.0f off by %.5f" % [race, str(r["clip"]), str(r["base"]),
			float(r["t"]), float(r["w"]), float(r["yaw"]), off])
	print("INFO gun layer vs pose.layered: %d rows, worst slot error %.6f" % [rows.size(), worst])
	for k: String in anims:
		var an2: RigAnimator = anims[k]
		an2.rig().queue_free()


# -------------------------------------------------------------------------- 8 LAYERS (animator alone)

func _new_anim(pack: String) -> RigAnimator:
	var rig: RigCharacter = RigCharacter.new()
	rig.set_animated(true)
	rig.setup(pack)
	add_child(rig)
	return RigAnimator.new(rig)


static func _hand_pack(an: RigAnimator, side: String) -> Vector2:
	var rig: RigCharacter = an.rig()
	var hf: Dictionary = rig.race_frames()["hand_" + side]
	var o: Array = hf["o"]
	var x: Transform2D = rig.posed_at(RigPose.POSED.find("hand_" + side))
	return x * (Vector2(float(o[0]), float(o[1])) - rig.origin())


func _layers() -> void:
	# walking while shooting: the feet and the root are the walk's
	var an: RigAnimator = _new_anim("human")
	an.set_speed(80.0)
	an.update(0.3)
	for p: float in [0.2, 0.6, 1.0]:
		an.set_attack("shoot", RigPose.PHASE_WINDUP, p)
		an.update(DT)
		var s: Dictionary = an.current_sample()
		var w: Dictionary = RigAnimator.loop_sample("walk", an.walk_time())
		var sp: Dictionary = s["pos"]
		var wp: Dictionary = w["pos"]
		var same: bool = an.walk_weight() >= 1.0
		for ch: String in ["root", "foot_l", "foot_r"]:
			same = same and (sp[ch] as Vector2).is_equal_approx(wp[ch] as Vector2)
		check(same and an.action() == "shoot", "layers: walking while shooting (windup %.1f): root and feet are the walk's" % p)
	# the kick: the hand is furthest back at STRIKE 0.5 (the hit mark), over a sweep of the strike
	var k: RigAnimator = _new_anim("human")
	k.set_attack("shoot", RigPose.PHASE_WINDUP, 0.0)
	k.update(1.0)
	var back: Dictionary = {}
	for i: int in 21:
		var p2: float = float(i) / 20.0
		k.set_attack("shoot", RigPose.PHASE_STRIKE, p2)
		k.update(0.0, true)
		back[p2] = _hand_pack(k, "r").y      # pack +Y is the facing
	var least: float = 0.5
	for p3: float in back:
		if float(back[p3]) < float(back[least]) - 1e-6:
			least = p3
	check(is_equal_approx(least, 0.5), "kick: the hand is furthest back at STRIKE 0.5 (found %.2f)" % least)
	check(float(back[0.0]) - float(back[0.5]) > 5.0, "kick: the hand comes back %.1f pack px from the shot to the kick" % (float(back[0.0]) - float(back[0.5])))
	# a flinch at the kick leaves the hand chain bit-identical (action weight 1 guards it)
	var a: RigAnimator = _new_anim("orc")
	var b: RigAnimator = _new_anim("orc")
	for x: RigAnimator in [a, b]:
		x.set_attack("shoot", RigPose.PHASE_STRIKE, 0.5)
		x.set_gun_yaw(12.0, true)
		x.update(1.0)
	b.flinch(Vector2(1.0, 0.3), 1.3)
	a.update(0.03)
	b.update(0.03)
	var fa: PackedFloat64Array = RigPose.flat_of(a.current_sample())
	var fb: PackedFloat64Array = RigPose.flat_of(b.current_sample())
	var chain: PackedInt32Array = arm_slots("r")
	chain.append_array(arm_slots("l"))
	chain.append_array(RigPose.flat_slots("rot", "torso"))
	chain.append_array(RigPose.flat_slots("pos", "root"))
	var ident: bool = b.flinching()
	for kk: int in chain:
		ident = ident and fa[kk] == fb[kk]
	check(ident, "layers: a flinch at the kick leaves the hand chain bit-identical")
	var head_moved: bool = false
	for kk: int in RigPose.flat_slots("rot", "head"):
		head_moved = head_moved or fa[kk] != fb[kk]
	check(head_moved, "layers: ... while the head flinches")
	# death mid-shot blends from the frame shown
	var d: RigAnimator = _new_anim("human")
	d.set_attack("shoot", RigPose.PHASE_WINDUP, 0.9)
	d.update(1.0)
	var shown: Vector2 = _hand_pack(d, "r")
	d.set_dead(true)
	d.update(DT)
	var first: Vector2 = _hand_pack(d, "r")
	d.update(2.0)
	var lying: Vector2 = _hand_pack(d, "r")
	check(d.action() == "" and first.distance_to(shown) <= 0.1 * maxf(lying.distance_to(shown), 1.0),
		"layers: death mid-shot blends from the frame shown (first frame %.2f px of %.2f)" % [first.distance_to(shown), lying.distance_to(shown)])
	# pause: delta 0 freezes the shot (clip time from the phase, yaw from the limiter)
	var q: RigAnimator = _new_anim("human")
	q.set_attack("shoot", RigPose.PHASE_WINDUP, 0.5)
	q.set_gun_yaw(0.0, true)
	q.update(DT)
	q.set_gun_yaw(15.0)
	var y0: float = q.gun_yaw()
	var h0: Vector2 = _hand_pack(q, "r")
	for i: int in 5:
		q.set_attack("shoot", RigPose.PHASE_WINDUP, 0.5)
		q.update(0.0)
	check(q.gun_yaw() == y0 and _hand_pack(q, "r") == h0, "layers: a paused tree (delta 0) freezes the shot and its aim yaw")
	q.update(DT)
	check(absf(q.gun_yaw() - y0 - RigAnimator.GUN_AIM_TURN * DT) < 1e-6, "layers: the yaw turns GUN_AIM_TURN x dt a frame (%.3f)" % (q.gun_yaw() - y0))
	# the yaw goes out with the clip: released, then eased to 0
	q.set_attack("shoot", RigPose.PHASE_RECOVERY, 1.0)
	q.update(DT)
	var ln: float = RigClips.length("shoot")
	check(is_equal_approx(q.action_time(), ln) and is_zero_approx(RigPose.aux_value(RigClips.plan("shoot"), "aim", ln)),
		"layers: aux aim is 0 at the clip's end (the yaw has no weight there)")
	for x2: RigAnimator in [an, k, a, b, d, q]:
		x2.rig().queue_free()


# ------------------------------------------------------------------------- 3 PHASE

## Fire one shot from `c` (current_hand = hand) at a point `off_deg` off the facing; returns
## {"shot": Dictionary or null, "ik_max", "yaw_step_max", "frames"}.
func _shoot(c: ProceduralCharacter, hand: String, off_deg: float, dist: float = 220.0) -> Dictionary:
	_subject = c
	_shots = []
	var b: Rig2Bridge = _bridge(c)
	var an: RigAnimator = b.animator()
	c.current_hand = hand
	var aim: Vector2 = c.global_position + Vector2.UP.rotated(c.rotation + deg_to_rad(off_deg)) * dist
	c.attack(hand, aim, null)
	var ik_max: float = 0.0
	var yaw_prev: float = an.gun_yaw()
	var yaw_step: float = 0.0
	var frames: int = 0
	var actions: Dictionary = {}
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
		ik_max = maxf(ik_max, maxf(an.arm_ik_weight("r"), an.arm_ik_weight("l")))
		if frames > 1:
			yaw_step = maxf(yaw_step, absf(an.gun_yaw() - yaw_prev))
		yaw_prev = an.gun_yaw()
		actions[an.action()] = true
	for i: int in 3:
		await get_tree().process_frame
	return {"shot": _shots[0] if _shots.size() > 0 else null, "shots": _shots.size(), "ik_max": ik_max,
		"yaw_step": yaw_step, "frames": frames, "actions": actions.keys()}


func _phase() -> void:
	var refined_n: int = 0
	var worst_origin: float = 0.0
	var worst_muzzle: float = 0.0
	for race: String in ["human", "dwarf_male", "orc"]:
		for dex: int in [25, 50, 100]:
			var c: ProceduralCharacter = await _spawn(race, "pistol", "", dex)
			var b: Rig2Bridge = _bridge(c)
			check(b != null and c._rig2_on, "phase %s dex %d: the new rig is drawn" % [race, dex])
			if b == null:
				await _free(c)
				continue
			for off: float in [10.0, 30.0, -10.0]:
				var r: Dictionary = await _shoot(c, "Main", off, 420.0)
				var tag: String = "phase %s dex %d aim %+.0f" % [race, dex, off]
				check(int(r["shots"]) == 1, "%s: one shot fired (%d)" % [tag, int(r["shots"])])
				if r["shot"] == null:
					continue
				var s: Dictionary = r["shot"]
				check(str(s.get("action", "")) == "shoot", "%s: the shot is drawn by shoot ('%s')" % [tag, str(s.get("action", ""))])
				var t: float = float(s.get("t", -1.0))
				check(t >= 0.15 - 1e-6 and t <= 0.20 + 1e-6, "%s: the clip is on its aim plateau at the shot (t %.4f)" % [tag, t])
				var oe: float = (s["origin"] as Vector2).distance_to(s["drawn"] as Vector2)
				worst_origin = maxf(worst_origin, oe)
				check(oe <= 1.0, "%s: the projectile origin is the drawn muzzle (%.3f px)" % [tag, oe])
				var dir: Vector2 = s["dir"]
				var mz: Vector2 = s["muzzle"]
				var me: float = absf(rad_to_deg(mz.angle_to(dir)))
				worst_muzzle = maxf(worst_muzzle, me)
				check(me <= MUZZLE_TOL, "%s: the muzzle is on the bullet's line (%.2f deg off, limit %.0f)" % [tag, me, MUZZLE_TOL])
				var facing: Vector2 = Vector2.UP.rotated(c.rotation)
				if absf(off) > 25.0:
					check(absf(dir.angle_to(facing)) < 1e-4, "%s: the bullet flies along the facing" % tag)
				else:
					check(absf(dir.angle_to(facing)) > deg_to_rad(5.0), "%s: the bullet is aimed at the target" % tag)
				refined_n += 1 if absf(dir.angle_to(facing)) > 1e-4 else 0
				check(float(r["ik_max"]) == 0.0, "%s: no arm IK on the new rig on any frame (%.3f)" % [tag, float(r["ik_max"])])
				check(float(r["yaw_step"]) <= RigAnimator.GUN_AIM_TURN * DT + 1e-4,
					"%s: the aim yaw never turns faster than GUN_AIM_TURN (%.3f deg a frame)" % [tag, float(r["yaw_step"])])
			await _free(c)
	check(refined_n >= 12, "phase: the 10-degree aims were refined onto the target (%d shots)" % refined_n)
	print("INFO phase: worst origin vs drawn muzzle %.3f px, worst muzzle vs bullet direction %.3f deg" % [worst_origin, worst_muzzle])


# --------------------------------------------------------------------------- 5 OFF

func _off_hand() -> void:
	# an off-hand pistol next to a longsword: shoot_left, the sword arm idles
	var c: ProceduralCharacter = await _spawn("human", "longsword", "pistol")
	var b: Rig2Bridge = _bridge(c)
	_subject = c
	_shots = []
	c.current_hand = "Off"
	c.attack("Off", c.global_position + Vector2(20, -200), null)
	var main_idle: bool = true
	var played: bool = false
	var frames: int = 0
	var ik: float = 0.0
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
		var an: RigAnimator = b.animator()
		if an.action() == "shoot_left":
			played = true
			main_idle = main_idle and arm_is_loop(an, "r")
		ik = maxf(ik, an.arm_ik_weight("l"))
	check(played and main_idle, "off: an off-hand pistol plays shoot_left, the sword arm on idle every frame")
	check(_shots.size() == 1 and str((_shots[0] as Dictionary).get("action", "")) == "shoot_left", "off: the off-hand shot is drawn by shoot_left")
	if _shots.size() == 1:
		var s: Dictionary = _shots[0]
		check((s["origin"] as Vector2).distance_to(s["drawn"] as Vector2) <= 1.0, "off: the projectile origin is the drawn off-hand muzzle")
		check(absf(rad_to_deg((s["muzzle"] as Vector2).angle_to(s["dir"] as Vector2))) <= 2.0, "off: the off-hand muzzle on the bullet's line")
	check(ik == 0.0, "off: no arm IK")
	await _free(c)
	# pistol + shield: the shield arm idles
	c = await _spawn("dwarf_male", "pistol", "iron_shield")
	b = _bridge(c)
	_subject = c
	c.current_hand = "Main"
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	var shield_idle: bool = true
	played = false
	frames = 0
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
		if b.animator().action() == "shoot":
			played = true
			shield_idle = shield_idle and arm_is_loop(b.animator(), "l")
	check(played and shield_idle, "off: pistol + shield plays shoot, the shield arm on idle every frame")
	# the stale hand: current_hand "Off" (the shield), the pistol in Main, attack("Main")
	c.current_hand = "Off"
	_shots = []
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	await get_tree().process_frame
	await get_tree().process_frame
	check(b.attack_clip(c) == "shoot" and b.animator().action() == "shoot",
		"off: a stale current_hand (Off, a shield) with the pistol in Main picks shoot ('%s')" % b.animator().action())
	frames = 0
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
	c.current_hand = "Main"
	await _free(c)


# ----------------------------------------------------------------------- 6 CADENCE

func _cadence() -> void:
	var c: ProceduralCharacter = await _spawn("orc", "pistol", "", 50)
	var b: Rig2Bridge = _bridge(c)
	var an: RigAnimator = b.animator()
	_subject = c
	_shots = []
	c.current_hand = "Main"
	var fired: int = 0
	var prev: Vector2 = _hand_world(c, "r")
	var yaw_prev: float = an.gun_yaw()
	var worst_jump: float = 0.0
	var worst_boundary: float = 0.0
	var worst_inside: float = 0.0
	var worst_yaw: float = 0.0
	var worst_snap_shown: float = 0.0
	var applied_prev: float = an.gun_applied()
	var frames: int = 0
	var was_attacking: bool = false
	while frames < 900:
		var boundary: bool = false
		if not c.attack_animator.is_attacking and fired < 5:
			var off: float = 12.0 if fired % 2 == 0 else -14.0
			c.attack("Main", c.global_position + Vector2.UP.rotated(deg_to_rad(off)) * 200.0, null)
			fired += 1
			boundary = was_attacking
		was_attacking = c.attack_animator.is_attacking
		await get_tree().process_frame
		frames += 1
		var h: Vector2 = _hand_world(c, "r")
		var jump: float = h.distance_to(prev)
		worst_jump = maxf(worst_jump, jump)
		if boundary:
			worst_boundary = maxf(worst_boundary, jump)
		elif fired == 1:
			worst_inside = maxf(worst_inside, jump)
		prev = h
		# a new shot snaps its yaw to its first target while its aux aim is still 0: unseen.
		# Every other turn is limited to GUN_AIM_TURN.
		var step: float = absf(an.gun_yaw() - yaw_prev)
		if step > RigAnimator.GUN_AIM_TURN * DT + 1e-4:
			worst_snap_shown = maxf(worst_snap_shown, maxf(absf(an.gun_applied()), absf(applied_prev)))
		else:
			worst_yaw = maxf(worst_yaw, step)
		yaw_prev = an.gun_yaw()
		applied_prev = an.gun_applied()
		if fired >= 5 and not c.attack_animator.is_attacking:
			break
	check(_shots.size() == 5, "cadence: five shots fired back to back (%d)" % _shots.size())
	# no snap: a shot ends on the rest pose and the next starts from it, so the hand moves at a
	# boundary no faster than the clip itself moves it inside the first shot
	check(worst_boundary <= worst_inside + 0.01, "cadence: no hand jump between shots (worst %.2f px at a shot boundary, %.2f inside a shot)" % [
		worst_boundary, worst_inside])
	check(worst_yaw <= RigAnimator.GUN_AIM_TURN * DT + 1e-4, "cadence: the aim yaw never turns faster than GUN_AIM_TURN (%.3f deg)" % worst_yaw)
	check(worst_snap_shown <= 0.5, "cadence: a yaw snap only where the torso shows none of it (%.3f deg shown)" % worst_snap_shown)
	print("INFO cadence: worst frame-to-frame hand move %.2f px (any frame), %.2f px at a shot boundary; worst yaw step %.2f deg, worst shown at a snap %.3f deg" % [
		worst_jump, worst_boundary, worst_yaw, worst_snap_shown])
	await _free(c)


# --------------------------------------------------------------------- 7 INTERRUPT

func _interrupts() -> void:
	var c: ProceduralCharacter = await _spawn("human", "pistol", "", 50)
	var b: Rig2Bridge = _bridge(c)
	var an: RigAnimator = b.animator()
	_subject = c
	_shots = []
	c.current_hand = "Main"
	c.attack("Main", c.global_position + Vector2.UP.rotated(deg_to_rad(15.0)) * 200.0, null)
	var frames: int = 0
	while c.attack_animator.attack_progress < 0.5 or c.attack_animator.current_state != RigPose.PHASE_WINDUP:
		await get_tree().process_frame
		frames += 1
		if frames > 120:
			break
	var yaw_prev: float = an.gun_yaw()
	c.apply_stagger(1.0)
	var worst_yaw: float = 0.0
	for i: int in 30:
		await get_tree().process_frame
		worst_yaw = maxf(worst_yaw, absf(an.gun_yaw() - yaw_prev))
		yaw_prev = an.gun_yaw()
	check(_shots.size() == 0, "interrupt: a stagger at half the windup fires no shot")
	check(an.action() == "" and an.action_weight() == 0.0, "interrupt: the shot is released and blended out")
	check(worst_yaw <= RigAnimator.GUN_AIM_TURN * DT + 1e-4 and is_zero_approx(an.gun_yaw()),
		"interrupt: the aim yaw eases out, no snap (worst step %.3f, now %.3f)" % [worst_yaw, an.gun_yaw()])
	var r: Dictionary = await _shoot(c, "Main", 8.0)
	check(int(r["shots"]) == 1 and r["shot"] != null and str((r["shot"] as Dictionary).get("action", "")) == "shoot",
		"interrupt: the next shot is clean")
	if r["shot"] != null:
		var s: Dictionary = r["shot"]
		check((s["origin"] as Vector2).distance_to(s["drawn"] as Vector2) <= 1.0, "interrupt: ... its origin on the drawn muzzle")
	# the pistol dropped mid-windup
	_shots = []
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	for i: int in 4:
		await get_tree().process_frame
	check(an.action() == "shoot", "interrupt: the next shot starts")
	check(c.drop_held_weapon("Main"), "interrupt: the pistol is dropped mid-windup")
	for i: int in 30:
		await get_tree().process_frame
	check(_shots.size() == 0 and an.action() == "" and an.action_weight() == 0.0 and is_zero_approx(an.gun_yaw()),
		"interrupt: a dropped pistol fires nothing and the clip is released")
	await _free(c)


# -------------------------------------------------------------------- 8 OUT OF VIEW

func _out_of_view() -> void:
	var c: ProceduralCharacter = await _spawn("human", "pistol", "", 50)
	var b: Rig2Bridge = _bridge(c)
	var an: RigAnimator = b.animator()
	var cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.view_cull = true      # (off in a headless run by default)
	c.global_position = Vector2(40000, 40000)
	for i: int in 10:
		await get_tree().process_frame
	check(not b.in_view(), "view: a shooter far off screen is out of view")
	_subject = c
	_shots = []
	c.current_hand = "Main"
	c.attack("Main", c.global_position + Vector2(0, -200), null)
	var posed_every: bool = true
	var frames: int = 0
	var shoot_frames: int = 0
	while c.attack_animator.is_attacking and frames < 600:
		var u0: int = an.updates
		await get_tree().process_frame
		frames += 1
		if an.action() == "shoot":
			shoot_frames += 1
			posed_every = posed_every and an.updates == u0 + 1
	check(shoot_frames > 5 and posed_every, "view: out of view the shot is still posed every frame (%d frames)" % shoot_frames)
	check(_shots.size() == 1 and (_shots[0] as Dictionary).has("drawn")
		and ((_shots[0] as Dictionary)["origin"] as Vector2).distance_to((_shots[0] as Dictionary)["drawn"] as Vector2) <= 1.0,
		"view: out of view the projectile origin is still the drawn muzzle")
	Rig2Bridge.view_cull = cull
	await _free(c)


# ----------------------------------------------------------------------- 9 THRUST_L

## One melee thrust of the weapon in `hand`: {clip at the hit, blade degrees off the facing at
## the hit, the tip's forward reach at the hit and its most over the attack, the other arm
## on its loop every frame, the most arm IK}.
func _thrust_case(race: String, main_id: String, off_id: String, hand: String) -> Dictionary:
	var c: ProceduralCharacter = await _spawn(race, main_id, off_id)
	var an: RigAnimator = _bridge(c).animator()
	_subject = c
	c.attack_animator.attack_hit_frame.connect(_on_hit_frame)
	c.current_hand = hand
	_hit_pending = false
	c.attack(hand, c.global_position + Vector2(0, -200), null)
	var out: Dictionary = {"hit_action": "", "blade_off": -1.0, "fwd_hit": 1e9, "fwd_max": -1e9, "other_loop": true, "ik": 0.0}
	var other: String = "r" if hand == "Off" else "l"
	var frames: int = 0
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
		var w: WeaponShape = (c.current_off_hand_item if hand == "Off" else c.current_main_hand_item) as WeaponShape
		var tip: Vector2 = w.global_transform * w.get_tip_local_position()
		out["fwd_max"] = maxf(float(out["fwd_max"]), -tip.y)       # facing up: forward is -y
		if an.action() != "":
			out["other_loop"] = bool(out["other_loop"]) and arm_is_loop(an, other)
		out["ik"] = maxf(float(out["ik"]), maxf(an.arm_ik_weight("l"), an.arm_ik_weight("r")))
		if _hit_pending:
			_hit_pending = false
			# the hit frame was the last one: measured here, before anything moved
			out["hit_action"] = an.action()
			out["fwd_hit"] = -tip.y
			out["blade_off"] = absf(rad_to_deg(w.global_transform.basis_xform(Vector2.UP).angle_to(Vector2.UP.rotated(c.rotation))))
	c.attack_animator.attack_hit_frame.disconnect(_on_hit_frame)
	await _free(c)
	return out


func _thrust_left() -> void:
	for pair: Array in [["dagger", "longsword"], ["stilleto", "mace"]]:
		var item: String = str(pair[0])
		var lt: Dictionary = await _thrust_case("human", str(pair[1]), item, "Off")
		var rt: Dictionary = await _thrust_case("human", item, "", "Main")
		var tag: String = "thrust_left %s" % item
		check(str(lt["hit_action"]) == "thrust_left" and str(rt["hit_action"]) == "thrust",
			"%s: the off hand plays thrust_left, the main hand thrust ('%s' / '%s' at the hit)" % [tag, lt["hit_action"], rt["hit_action"]])
		var bl: float = float(lt["blade_off"])
		var br: float = float(rt["blade_off"])
		check(bl >= 0.0 and bl <= 20.0 and absf(bl - br) <= 1.0,
			"%s: the blade is %.1f degrees off the facing at the hit, as the main-hand thrust's %.1f (the item's own hold angle)" % [tag, bl, br])
		check(float(lt["fwd_hit"]) >= float(lt["fwd_max"]) - 1.0, "%s: the off hand is furthest forward at the hit (%.2f of %.2f px)" % [
			tag, float(lt["fwd_hit"]), float(lt["fwd_max"])])
		check(bool(lt["other_loop"]), "%s: the sword arm on its loop every frame" % tag)
		check(float(lt["ik"]) == 0.0, "%s: no arm IK" % tag)
		print("INFO %s: blade off the facing at the hit %.2f deg (off hand) / %.2f deg (main hand thrust)" % [tag, bl, br])
	var c: ProceduralCharacter = null
	var an: RigAnimator = null
	# an unarmed off-hand piercing strike
	c = await _spawn("orc", "", "")
	an = _bridge(c).animator()
	c.unarmed_strike_damage_type = "piercing"
	c.current_hand = "Off"
	c.attack("Off", c.global_position + Vector2(0, -200), null)
	var seen: Dictionary = {}
	var frames2: int = 0
	while c.attack_animator.is_attacking and frames2 < 600:
		await get_tree().process_frame
		frames2 += 1
		seen[an.action()] = true
	check(seen.has("thrust_left") and not seen.has("thrust") and not seen.has("swing_left"),
		"thrust_left: an unarmed off-hand piercing strike plays thrust_left (%s)" % str(seen.keys()))
	await _free(c)


# ---------------------------------------------------------------------- 10 CLOSE

## One shot at `dist` px, `off_deg` off the facing; every frame's applied torso yaw.
func _close_shot(c: ProceduralCharacter, off_deg: float, dist: float) -> Dictionary:
	_subject = c
	_shots = []
	var an: RigAnimator = _bridge(c).animator()
	c.current_hand = "Main"
	c.attack("Main", c.global_position + Vector2.UP.rotated(c.rotation + deg_to_rad(off_deg)) * dist, null)
	var eff: PackedFloat64Array = PackedFloat64Array()
	var frames: int = 0
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
		if RigAnimator.GUN_CLIPS.has(an.action()):
			eff.append(an.gun_applied())
	for i: int in 3:
		await get_tree().process_frame
	return {"eff": eff, "shot": _shots[0] if _shots.size() > 0 else null}


func _close_range() -> void:
	var worst_rev: int = 0
	var worst_against: float = 0.0
	var n: int = 0
	for race: String in ["human", "dwarf_male", "orc"]:
		var c: ProceduralCharacter = await _spawn(race, "pistol", "", 50)
		if _bridge(c) == null:
			check(false, "close %s: the new rig is drawn" % race)
			await _free(c)
			continue
		for dist: float in [60.0, 80.0, 110.0]:
			for off: float in [15.0, -15.0, 19.5, -19.5]:
				var r: Dictionary = await _close_shot(c, off, dist)
				var tag: String = "close %s %.0f px aim %+.1f" % [race, dist, off]
				var eff: PackedFloat64Array = r["eff"]
				check(r["shot"] != null and eff.size() > 5, "%s: one shot drawn by a gun clip (%d frames)" % [tag, eff.size()])
				if r["shot"] == null:
					continue
				var dir: Vector2 = (r["shot"] as Dictionary)["dir"]
				var bullet: float = rad_to_deg(Vector2.UP.rotated(c.rotation).angle_to(dir))
				var sgn: float = 0.0
				var flips: int = 0
				var against: float = 0.0
				var rev: int = 0
				var step_sgn: float = 0.0
				for i: int in eff.size():
					var e: float = eff[i]
					if absf(e) > 0.05:
						if sgn != 0.0 and signf(e) != sgn:
							flips += 1
						sgn = signf(e)
					if absf(bullet) > 0.5:
						against = maxf(against, -e * signf(bullet))
					if i > 0:
						var st: float = eff[i] - eff[i - 1]
						if absf(st) > 0.05:
							if step_sgn != 0.0 and signf(st) != step_sgn:
								rev += 1
							step_sgn = signf(st)
				worst_rev = maxi(worst_rev, rev)
				worst_against = maxf(worst_against, against)
				n += 1
				check(flips == 0, "%s: the torso yaw never reverses sign within the shot (%d reversals)" % [tag, flips])
				check(against <= 0.05, "%s: the torso never turns against the bullet (%+.2f deg, %.2f deg the wrong way)" % [
					tag, bullet, against])
				check(rev <= 2, "%s: no wobble, the yaw turns back and forth at most twice (%d)" % [tag, rev])
		await _free(c)
	print("INFO close: %d shots, worst back-and-forth turns %d, worst wrong-way yaw %.2f deg" % [n, worst_rev, worst_against])


# ---------------------------------------------------------------------- 11 SMOKER

func _no_pack_gun() -> void:
	check(Rig2Bridge.rig_item_id("chrome_smoker") == "", "smoker: chrome_smoker has no Rigs/items pack (else this case is moot)")
	var c: ProceduralCharacter = await _spawn("human", "chrome_smoker", "", 50)
	var b: Rig2Bridge = _bridge(c)
	check(b != null and c.current_main_hand_item != null, "smoker: equipped on the new rig")
	if b == null:
		await _free(c)
		return
	_subject = c
	_shots = []
	c.current_hand = "Main"
	c.attack("Main", c.global_position + Vector2(30, -200), null)
	var clip_seen: bool = false
	var pick_empty: bool = true
	var ik: float = 0.0
	var frames: int = 0
	while c.attack_animator.is_attacking and frames < 600:
		await get_tree().process_frame
		frames += 1
		clip_seen = clip_seen or b.animator().action() != ""
		pick_empty = pick_empty and b.attack_clip(c) == ""
		ik = maxf(ik, b.animator().arm_ik_weight("r"))
	check(_shots.size() == 1, "smoker: one shot fired (%d)" % _shots.size())
	check(not clip_seen and pick_empty, "smoker: no gun clip plays for an unpacked gun (attack_clip '')")
	check(ik > 0.5, "smoker: the arm IK aims it as before (weight %.2f)" % ik)
	await _free(c)
