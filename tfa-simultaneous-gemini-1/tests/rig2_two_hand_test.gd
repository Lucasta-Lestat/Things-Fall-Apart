extends Node2D
# Rig2 second hand gate (docs/design/rig2_animation.md 5 and 8): the two-handed grip and
# the bow draw, on built characters driven by RigAnimator. Headless; no pixels.
#  A. GRIP    10 races x the 5 two-handed packs: through idle, walk, swing_2h and
#             thrust_2h the posed off fist centre stays within 1 world px of the posed
#             main hand's grip2 (KNOWN_GAPS lists the measured misses); the off hand is a
#             fist; the main hand's reach share moves it at most 20 world px; the off arm
#             stays in front of the shoulder line for human and orc. INFO rows for every
#             race pack (worst miss and share at the guard and the swing's hit).
#  B. FLAT    second_hand_flat = the dictionary second_hand; arm_hand_xform = fk_into's hand.
#  C. CACHE   a two-handed fighter's plain frames come from one shared row per
#             pack|item|held_scale; set_hold(null) goes back to the pack's own row; a
#             one-handed sword, and a greatsword with something in the off hand, pose
#             exactly as with no hold at all.
#  D. BOW     human, orc, dwarf_male (+ kobold_female, elf for the depth): bow_draw's
#             phase lock; while nocked the BowString runs nock -> off fist -> nock at the
#             under z with the painted string hidden; after the release the twang, then
#             hidden; the draw depth never goes back during WINDUP and reaches 0.9 of
#             draw_px; an aim 30 degrees off the facing turns the bow by 30, 60 clamps.
#  F. ANCHOR  every race pack with a bow: at windup_end, 0.3625 (the twang) and the hit
#             neither string half is longer than hold.string.max_draw_ratio + 0.05 times
#             half the nock spacing, and the drawing fist never goes back past the posed
#             head joint along the draw line (RigPose.bow_draw_point's clamp); goluna_male
#             is clamped (it anchors at the head, short of draw_px: its pack is still at the
#             legacy rig's uncalibrated size). naga_male was the clamped case until its pack
#             was rescaled to the cast's size (2026-12-08, world_scale 0.05916 -> 0.1401) and
#             now draws in full; if goluna_male is rescaled too, the clamp needs another case.
#  G. FEET    human, dwarf_male, orc in boots / sabatons: through bow_draw (shortbow),
#             swing_right, swing_left and thrust (longsword), swing_2h and thrust_2h
#             (greatsword) no visible node that moves with an arm (a skinned polygon with
#             arm weight: the trunk skin's shoulder band "SkinShoulder", the arm tiers and
#             the soft garments' tiers; a node bound to an arm frame: open hands, fists,
#             held items; the drawn BowString) draws before a feet node (a lower z, or
#             the same z earlier in tree order), so an
#             arm swung across the legs is never overdrawn by a boot; and "SkinTrunk"
#             (the trunk skin left at the body's z) carries no arm weight.
#  E. BRIDGE  a fake host: the attack clip table (bow_draw / "" / swing_2h), the bow's
#             sprite texture swap (strung at rest, unstrung while drawn, restored on
#             release_weapons, set_active(false) and unequip), the sprite and holder
#             transforms untouched by it.
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_two_hand_test.tscn
# Prints `PASS rig2_two_hand_test checks=<n>` or `FAIL ...`; exit code 1 on failure.

const RACES: Array[String] = ["human", "orc", "dwarf_male", "halfling_female", "kobold_female", "naga_female", "elf",
	"goblin_female", "half_elf_female", "mephistkin_female"]
const PACKS: Array[String] = ["greatsword", "glaive", "great_axe", "great_club", "maul"]
const GRIP_WPX: float = 1.0
const SHARE_MAX_WPX: float = 20.0
## race/pack/clip -> the world px the off fist may miss grip2 by there (measured: the arm
## cannot reach that far; docs/design/rig2_animation.md 11)
const KNOWN_GAPS: Dictionary = {"half_elf_female/glaive/swing_2h": 2.0}
const BOW_RACES: Array[String] = ["human", "orc", "dwarf_male"]
const DEPTH_RACES: Array[String] = ["human", "kobold_female", "elf"]
const MIN_CHECKS: int = 1500

var fails: int = 0
var checks: int = 0


class FakeAA:
	extends Node
	var current_state: int = 0
	var attack_progress: float = 0.0
	var attack_timer: float = 0.0
	var windup_duration: float = 0.35
	var strike_duration: float = 0.05
	var recovery_duration: float = 0.25
	var current_damage_type: String = "ranged_arrow"
	var is_attacking: bool = false
	var current_hand: String = "Main"


class FakeWeapon:
	extends Node2D
	var id: String = ""
	var two: bool = false
	var sprite: Sprite2D = null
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
	var aim: Variant = null
	func is_alive() -> bool:
		return true
	func get_attack_aim_point() -> Variant:
		return aim


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		if fails <= 60:
			print("FAIL " + what)


func info(line: String) -> void:
	print("INFO " + line)


func _ready() -> void:
	await get_tree().process_frame
	Rig2Bridge.force_enabled = false
	Rig2Bridge.strict_items = true
	test_grip()
	test_info()
	test_flat()
	test_cache()
	test_bow()
	test_anchor()
	test_feet_order()
	await test_bridge()
	if checks < MIN_CHECKS:
		fails += 1
		print("FAIL only %d checks ran (expected >= %d)" % [checks, MIN_CHECKS])
	if fails == 0:
		print("PASS rig2_two_hand_test checks=%d" % checks)
	else:
		print("FAIL rig2_two_hand_test fails=%d checks=%d" % [fails, checks])
	get_tree().quit(1 if fails > 0 else 0)


func new_rig(pack: String) -> RigCharacter:
	var rig: RigCharacter = RigCharacter.new()
	rig.set_animated(true)
	if not rig.setup(pack):
		rig.free()
		return null
	add_child(rig)
	return rig


## Posed off fist centre and the main hand's carried point, node space.
func fists(rig: RigCharacter, spec: RigPose.HoldSpec, point: Vector2) -> Array[Vector2]:
	var o: Vector2 = rig.origin()
	var xm: Transform2D = rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * spec.main + 2)
	var xo: Transform2D = rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * spec.off + 2)
	return [xo * (spec.off_centre - o), xm * (point - o)]


## Put the animator in pose `pz` = [label, clip, kind, a, b].
func set_pose(an: RigAnimator, pz: Array) -> void:
	an.reset()
	var kind: String = str(pz[2])
	if kind == "idle":
		an.update(float(pz[3]), true)
	elif kind == "walk":
		an.set_speed(60.0)
		an.update(float(pz[3]), true)
	else:
		an.set_attack(str(pz[1]), int(pz[3]), float(pz[4]))
		an.update(0.2, true)


func grip_poses() -> Array:
	var out: Array = []
	for t: float in [0.0, 1.4]:
		out.append(["idle@%.1f" % t, "", "idle", t, 0.0])
	for k: int in 4:
		out.append(["walk@%.1f" % (0.2 * k), "", "walk", 0.2 + 0.2 * k, 0.0])
	for clip: String in ["swing_2h", "thrust_2h"]:
		for ph: Array in [[RigPose.PHASE_WINDUP, 0.0], [RigPose.PHASE_WINDUP, 0.5], [RigPose.PHASE_WINDUP, 1.0],
				[RigPose.PHASE_STRIKE, 0.25], [RigPose.PHASE_STRIKE, 0.5], [RigPose.PHASE_STRIKE, 1.0],
				[RigPose.PHASE_RECOVERY, 0.5], [RigPose.PHASE_RECOVERY, 1.0]]:
			out.append(["%s %d@%.2f" % [clip, int(ph[0]), float(ph[1])], clip, "attack", int(ph[0]), float(ph[1])])
	return out


# ---------------------------------------------------------------------- A grip

func test_grip() -> void:
	var poses: Array = grip_poses()
	var worst_all: float = 0.0
	for race_id: String in RACES:
		var rig: RigCharacter = new_rig(race_id)
		check(rig != null, "grip: %s builds" % race_id)
		if rig == null:
			continue
		var ws: float = rig.world_scale()
		var an: RigAnimator = RigAnimator.new(rig)
		for pack: String in PACKS:
			rig.wear(pack)
			var spec: RigPose.HoldSpec = rig.two_hand_spec(pack)
			check(spec != null, "grip: %s/%s has a two-hand spec" % [race_id, pack])
			if spec == null:
				rig.remove(pack)
				continue
			check(rig.hand_pose("l") == "grip", "grip: %s/%s the off hand is a fist" % [race_id, pack])
			an.set_hold(spec)
			var worst: float = 0.0
			var worst_at: String = ""
			var share: float = 0.0
			for pz: Array in poses:
				set_pose(an, pz)
				var f: Array[Vector2] = fists(rig, spec, spec.point)
				var miss: float = f[0].distance_to(f[1]) * ws
				var gap_key: String = "%s/%s/%s" % [race_id, pack, str(pz[1])]
				var allow: float = float(KNOWN_GAPS.get(gap_key, GRIP_WPX))
				check(miss <= allow, "grip: %s/%s %s off fist %.2f wpx from grip2 (allowed %.1f)" % [race_id, pack, pz[0], miss, allow])
				if miss > worst:
					worst = miss
					worst_at = str(pz[0])
				share = maxf(share, main_shift(rig, an, spec) * ws)
			check(share <= SHARE_MAX_WPX, "grip: %s/%s the main hand moves %.1f wpx to help (max %.0f)" % [race_id, pack, share, SHARE_MAX_WPX])
			if race_id == "human" or race_id == "orc":
				set_pose(an, ["guard", "", "idle", 0.0, 0.0])
				check(not rig.arm_under("l"), "grip: %s/%s off arm in front at the guard" % [race_id, pack])
				set_pose(an, ["hit", "swing_2h", "attack", RigPose.PHASE_STRIKE, 0.5])
				check(not rig.arm_under("l"), "grip: %s/%s off arm in front at the swing's hit" % [race_id, pack])
			worst_all = maxf(worst_all, worst)
			info("grip %-18s %-11s worst %.2f wpx at %s, share %.1f wpx" % [race_id, pack, worst, worst_at, share])
			an.set_hold(null)
			rig.remove(pack)
		rig.free()
	info("grip: worst miss over the test races %.2f wpx" % worst_all)


## How far (pack px) the second hand moved the main fist in the frame last applied.
func main_shift(rig: RigCharacter, an: RigAnimator, spec: RigPose.HoldSpec) -> float:
	var s: PackedFloat64Array = pre_second(an)
	var fp: RigPose.FkPlan = rig.pack_fk_plan()
	var before: Vector2 = RigPose.arm_hand_xform(fp, s, spec.main) * spec.main_centre
	var solved: PackedFloat64Array = RigPose.second_hand_flat(fp, rig.pack_ik_plan(), s, spec, spec.point)
	var after: Vector2 = RigPose.arm_hand_xform(fp, solved, spec.main) * spec.main_centre
	return before.distance_to(after)


## The animator's frame before its second-hand layer (base + guard + action), rebuilt
## from its public state.
func pre_second(an: RigAnimator) -> PackedFloat64Array:
	var s: PackedFloat64Array
	if an.walk_weight() >= 1.0:
		s = RigClips.sample_flat("walk", float(RigAnimator.loop_index("walk", an.walk_time())) / RigAnimator.CACHE_HZ)
	else:
		s = RigClips.sample_flat("idle", float(RigAnimator.loop_index("idle", an.idle_time())) / RigAnimator.CACHE_HZ)
	var over: PackedFloat64Array = RigClips.sample_flat("guard_2h", 0.0)
	for k: int in RigAnimator.mask_slots("guard_2h"):
		s[k] = over[k]
	if an.action() != "" and an.action_weight() >= 1.0:
		var act: PackedFloat64Array = RigClips.sample_flat(an.action(), an.action_time())
		for k: int in RigAnimator.mask_slots(an.action()):
			s[k] = act[k]
	return s


func race_list() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var d: DirAccess = DirAccess.open(RigLibrary.ROOT + "/races")
	if d == null:
		return out
	for r: String in d.get_directories():
		if RigLibrary.has_race(r):
			out.append(r)
	out.sort()
	return out


## INFO for every race pack: miss and share at the guard and at the swing's hit.
func test_info() -> void:
	var rows: int = 0
	var gaps: int = 0
	for race_id: String in race_list():
		var rig: RigCharacter = new_rig(race_id)
		if rig == null:
			continue
		var ws: float = rig.world_scale()
		var an: RigAnimator = RigAnimator.new(rig)
		for pack: String in PACKS:
			var spec: RigPose.HoldSpec = rig.two_hand_spec(pack)
			if spec == null:
				info("all %-20s %-11s no second hand (%s)" % [race_id, pack, rig.cannot_grip("l")])
				continue
			an.set_hold(spec)
			var line: String = ""
			var worst: float = 0.0
			for pz: Array in [["guard", "", "idle", 0.0, 0.0], ["hit", "swing_2h", "attack", RigPose.PHASE_STRIKE, 0.5]]:
				set_pose(an, pz)
				var f: Array[Vector2] = fists(rig, spec, spec.point)
				var miss: float = f[0].distance_to(f[1]) * ws
				worst = maxf(worst, miss)
				line += " %s %.2f/%.1f" % [pz[0], miss, main_shift(rig, an, spec) * ws]
			rows += 1
			if worst > GRIP_WPX:
				gaps += 1
			info("all %-20s %-11s miss/share wpx:%s%s" % [race_id, pack, line, "  GAP" if worst > GRIP_WPX else ""])
			an.set_hold(null)
		rig.free()
	info("all: %d race/pack rows, %d with a miss over %.1f wpx" % [rows, gaps, GRIP_WPX])
	check(rows >= 200, "info: the second hand runs on most race packs (%d rows)" % rows)


# ---------------------------------------------------------------------- B flat

func test_flat() -> void:
	var clips: Dictionary = RigClips.data()
	var skel: Dictionary = RigLibrary.skeleton()
	for race_id: String in ["human", "orc", "dwarf_male", "kobold_female"]:
		var race: Dictionary = RigLibrary.race(race_id)
		var frames: Dictionary = race["frames"]
		var fp: RigPose.FkPlan = RigLibrary.fk_plan(race)
		var ip: RigPose.IkPlan = RigLibrary.ik_plan(race)
		var xs: Array[Transform2D] = []
		xs.resize(RigPose.POSED.size())
		for ct: Array in [["idle", 0.4], ["walk", 0.3], ["swing_2h", 0.32], ["thrust_2h", 0.3], ["bow_draw", 0.35]]:
			var f: PackedFloat64Array = RigClips.sample_flat(str(ct[0]), float(ct[1]))
			RigPose.fk_into(fp, f, xs)
			for i: int in 2:
				var a: Transform2D = RigPose.arm_hand_xform(fp, f, i)
				var b: Transform2D = xs[RigPose.X_SIDE + RigPose.X_PER_SIDE * i + 2]
				check(a == b, "flat: arm_hand_xform = fk_into hand %s %s side %d" % [race_id, ct[0], i])
		for pack: String in ["greatsword", "glaive"]:
			var item: Dictionary = RigLibrary.item(pack)
			var tf: Dictionary = RigFit.two_hand_frames(item, skel, race, "r")
			var d: Dictionary = {"main": "r", "off": "l", "point": tf["g2"], "heading": tf["main_dir"],
				"off_centre": tf["off_centre"], "off_dir": tf["off_dir"], "main_centre": tf["main_centre"],
				"main_dir": tf["main_dir"], "share": true, "bend": RigPose.TWO_HAND_BEND["l"]}
			for ct: Array in [["guard_2h", 0.0], ["swing_2h", 0.15], ["swing_2h", 0.48], ["thrust_2h", 0.3]]:
				var s_in: Dictionary = RigPose.sample(clips, str(ct[0]), float(ct[1]))
				var got: Dictionary = RigPose.second_hand(frames, s_in, d)
				var spec: RigPose.HoldSpec = RigPose.hold_spec_of(d)
				var flat_in: PackedFloat64Array = RigPose.flat_of(s_in)
				var keep: PackedFloat64Array = flat_in.duplicate()
				var ff: PackedFloat64Array = RigPose.second_hand_flat(fp, ip, flat_in, spec, spec.point)
				check(flat_in == keep, "flat: second_hand_flat leaves its input alone")
				var dict_aff: Dictionary = RigPose.fk(frames, got["sample"])
				RigPose.fk_into(fp, ff, xs)
				var off: float = 0.0
				for n: String in ["hand_l", "hand_r", "forearm_l", "upperarm_l"]:
					var gx: Transform2D = dict_aff[n]
					var fx: Transform2D = xs[RigPose.POSED.find(n)]
					for p: Vector2 in [Vector2.ZERO, Vector2(500, 400)]:
						off = maxf(off, (gx * p).distance_to(fx * p))
				check(off <= 1e-3, "flat: flat = dict %s %s %s@%.2f (%.5f px)" % [race_id, pack, ct[0], float(ct[1]), off])
				var reached: Vector2 = got["reached"]
				check(reached.distance_to(spec.reached) <= 1e-3, "flat: reached agrees %s %s" % [race_id, pack])


# --------------------------------------------------------------------- C cache

func test_cache() -> void:
	var a: RigCharacter = new_rig("human")
	var b: RigCharacter = new_rig("human")
	var plain: RigCharacter = new_rig("human")
	a.wear("greatsword")
	b.wear("greatsword")
	var an_a: RigAnimator = RigAnimator.new(a)
	var an_b: RigAnimator = RigAnimator.new(b)
	var an_p: RigAnimator = RigAnimator.new(plain)
	var spec: RigPose.HoldSpec = a.two_hand_spec("greatsword")
	check(spec != null and spec.key == "greatsword|%.4f" % a.held_scale(), "cache: the hold key is item|held_scale")
	check(spec == b.two_hand_spec("greatsword"), "cache: one spec per pack, item and scale (RigLibrary)")
	an_a.set_hold(spec)
	an_b.set_hold(b.two_hand_spec("greatsword"))
	var key: String = "human/default|" + spec.key
	an_a.update(0.3, true)
	an_b.update(0.3, true)
	an_p.update(0.3, true)
	check(RigAnimator._loop_poses.has(key), "cache: the hold's own row exists (%s)" % key)
	var row: Dictionary = RigAnimator._loop_poses.get(key, {})
	var idle_row: Array = row.get("idle", [])
	var step: int = RigAnimator.loop_index("idle", an_a.idle_time())
	check(idle_row.size() > step and idle_row[step] != null, "cache: the plain frame filled the hold row")
	check(a.posed_xforms() == b.posed_xforms(), "cache: two fighters of one pack and item share the posed frame")
	var filled: int = 0
	for v: Variant in idle_row:
		if v != null:
			filled += 1
	an_b.update(0.0, true)
	var filled2: int = 0
	for v: Variant in idle_row:
		if v != null:
			filled2 += 1
	check(filled == filled2, "cache: a second plain frame at the step solves nothing new")
	check(a.posed_xforms() != plain.posed_xforms(), "cache: the hold row is not the pack's plain row")
	# another item, another scale: other rows
	b.remove("greatsword")
	b.wear("maul")
	var maul: RigPose.HoldSpec = b.two_hand_spec("maul")
	an_b.set_hold(maul)
	an_b.update(0.0, true)
	check(RigAnimator._loop_poses.has("human/default|" + maul.key), "cache: another item, another row")
	b.set_held_scale(1.25)
	var big: RigPose.HoldSpec = b.two_hand_spec("maul")
	check(big != null and big.key == "maul|1.2500", "cache: the scale is in the key")
	an_b.set_hold(big)
	an_b.update(0.0, true)
	check(RigAnimator._loop_poses.has("human/default|maul|1.2500"), "cache: another scale, another row")
	# let go: back to the pack's own row, the same pose as a character with no hold
	an_a.set_hold(null)
	an_a.update(0.3, true)
	check(an_a.stance_weight() == 0.0, "cache: the stance is out after STANCE_BLEND")
	an_a.reset()
	an_p.reset()
	an_a.update(0.5, true)
	an_p.update(0.5, true)
	check(a.posed_xforms() == plain.posed_xforms(), "cache: set_hold(null) gives the plain pack row again")
	# a one-handed sword: no hold, plain poses
	var one: RigCharacter = new_rig("human")
	one.wear("longsword")
	var an_one: RigAnimator = RigAnimator.new(one)
	check(one.two_hand_spec("longsword") == null, "cache: a one-handed sword has no hold")
	an_one.update(0.5, true)
	check(one.posed_xforms() == plain.posed_xforms(), "cache: a one-handed sword poses as before")
	# a greatsword with something in the off hand is held in one hand
	var info_d: Dictionary = Rig2Bridge.describe({"race_id": "human", "gender": "male",
		"held": {"Main": {"id": "greatsword", "two_handed": true}, "Off": "buckler"}})
	check(not bool(info_d.get("two_hand", true)), "cache: a greatsword with an off-hand item is not two-handed")
	var info_2: Dictionary = Rig2Bridge.describe({"race_id": "human", "gender": "male",
		"held": {"Main": {"id": "greatsword", "two_handed": true}}})
	check(bool(info_2.get("two_hand", false)), "cache: a greatsword alone is two-handed")
	for r: RigCharacter in [a, b, plain, one]:
		r.free()


# ----------------------------------------------------------------------- D bow

func string_state(rig: RigCharacter) -> Dictionary:
	var node: Node2D = rig.bow_string_node()
	var under_shown: int = 0
	var under_n: int = 0
	for n: Variant in rig.item_nodes("shortbow"):
		var ci: CanvasItem = n
		if str(ci.get_meta("part", "")) == "under":
			under_n += 1
			if ci.visible:
				under_shown += 1
	return {"shown": node != null and node.visible, "pts": rig.bow_string_points(),
		"z": node.z_index if node != null else -1, "under_n": under_n, "under_shown": under_shown}


func hand_x(rig: RigCharacter, side: int) -> Transform2D:
	return rig.posed_at(RigPose.X_SIDE + RigPose.X_PER_SIDE * side + 2)


func test_bow() -> void:
	var races: Array[String] = BOW_RACES.duplicate()
	races.append_array(["kobold_female", "elf"])
	for race_id: String in races:
		var rig: RigCharacter = new_rig(race_id)
		if rig == null:
			check(false, "bow: %s builds" % race_id)
			continue
		rig.wear("shortbow")
		var spec: RigPose.HoldSpec = rig.bow_spec("shortbow")
		check(spec != null and spec.bow and spec.nocks.size() == 2 and spec.draw_px > 0.0, "bow: %s has a string spec" % race_id)
		if spec == null:
			rig.free()
			continue
		var an: RigAnimator = RigAnimator.new(rig)
		an.set_bow(spec)
		var o: Vector2 = rig.origin()
		var full: bool = BOW_RACES.has(race_id)
		if full:
			# phase lock: ranged_arrow's three phases onto the marks
			for p: float in [0.0, 0.25, 0.5, 1.0]:
				check(absf(an.set_attack("bow_draw", RigPose.PHASE_WINDUP, p) - 0.35 * p) < 1e-9, "bow: WINDUP %.2f -> %.4f" % [p, 0.35 * p])
				check(absf(an.set_attack("bow_draw", RigPose.PHASE_RECOVERY, p) - (0.40 + 0.25 * p)) < 1e-9, "bow: RECOVERY %.2f" % p)
			check(absf(an.set_attack("bow_draw", RigPose.PHASE_STRIKE, 0.5) - 0.375) < 1e-9, "bow: STRIKE 0.5 is the hit mark 0.375")
			check(absf(an.set_attack("bow_draw", RigPose.PHASE_STRIKE, 1.0) - 0.40) < 1e-9, "bow: STRIKE 1 is strike_end 0.40")
			an.clear_action()
			an.reset()
			an.update(0.3, true)
			var st0: Dictionary = string_state(rig)
			check(not st0["shown"] and int(st0["under_shown"]) == int(st0["under_n"]) and int(st0["under_n"]) >= 1,
				"bow: %s at rest the painted string shows" % race_id)
		an.reset()
		var last_depth: float = -1.0
		for p: float in [0.4, 0.55, 0.7, 0.85, 1.0]:
			an.set_attack("bow_draw", RigPose.PHASE_WINDUP, p)
			an.update(0.2, true)
			var st: Dictionary = string_state(rig)
			var pts: PackedVector2Array = st["pts"]
			var xm: Transform2D = hand_x(rig, spec.main)
			var fist: Vector2 = hand_x(rig, spec.off) * (spec.off_centre - o)
			var n0: Vector2 = xm * (spec.nocks[0] - o)
			var n1: Vector2 = xm * (spec.nocks[1] - o)
			var mid: Vector2 = xm * (spec.mid - o)
			var nv: Vector2 = xm.basis_xform(spec.n)
			var depth: float = (mid - fist).dot(nv) / spec.draw_px
			check(depth >= last_depth - 0.01, "bow: %s draw depth never goes back (%.3f after %.3f)" % [race_id, depth, last_depth])
			last_depth = depth
			if not full:
				continue
			check(bool(st["shown"]) and pts.size() == 3, "bow: %s WINDUP %.2f the string is drawn" % [race_id, p])
			if pts.size() == 3:
				check(pts[1].distance_to(fist) <= 0.5, "bow: %s WINDUP %.2f string meets the fingers (%.3f px)" % [race_id, p, pts[1].distance_to(fist)])
				check(pts[0].distance_to(n0) <= 0.5 and pts[2].distance_to(n1) <= 0.5, "bow: %s WINDUP %.2f string on the nocks" % [race_id, p])
			check(int(st["z"]) == spec.under_z and spec.under_z == 9, "bow: %s the string at the under z 9" % race_id)
			check(int(st["under_shown"]) == 0 and int(st["under_n"]) >= 1, "bow: %s the painted string hidden while drawn" % race_id)
		if DEPTH_RACES.has(race_id):
			check(last_depth >= 0.9, "bow: %s full draw reaches 0.9 of draw_px (%.3f)" % [race_id, last_depth])
		info("bow %-14s full draw depth %.3f of %.1f px" % [race_id, last_depth, spec.draw_px])
		if full:
			# the release: at the hit the middle has left the fingers (twang); from
			# strike_end on the string is straight (the painted one) again
			an.set_attack("bow_draw", RigPose.PHASE_STRIKE, 0.5)
			an.update(0.0, true)
			var sr: Dictionary = string_state(rig)
			var rp: PackedVector2Array = sr["pts"]
			var fist2: Vector2 = hand_x(rig, spec.off) * (spec.off_centre - o)
			check(rp.size() == 3 and rp[1].distance_to(fist2) > 1.0, "bow: %s at the hit the string has left the fingers" % race_id)
			for ph: Array in [[RigPose.PHASE_STRIKE, 1.0], [RigPose.PHASE_RECOVERY, 0.5], [RigPose.PHASE_RECOVERY, 1.0]]:
				an.set_attack("bow_draw", int(ph[0]), float(ph[1]))
				an.update(0.0, true)
				var sh: Dictionary = string_state(rig)
				check(not sh["shown"] and int(sh["under_shown"]) == int(sh["under_n"]),
					"bow: %s state %d@%.1f string straight again" % [race_id, int(ph[0]), float(ph[1])])
			an.clear_action()
			an.update(0.3, true)
			check(not string_state(rig)["shown"], "bow: %s after the attack the string is hidden" % race_id)
			# aim: 30 degrees off the facing (+y in pack space) turns the bow 30; 60 clamps
			var jt: Vector2 = rig.pack_fk_plan().jt
			var dirs: Array[float] = []
			for deg: float in [0.0, 30.0, 60.0]:
				an.reset()
				an.set_aim(jt + Vector2.from_angle(deg_to_rad(90.0 + deg)) * 200.0)
				an.set_attack("bow_draw", RigPose.PHASE_WINDUP, 1.0)
				an.update(0.2, true)
				dirs.append(hand_x(rig, spec.main).basis_xform(spec.n).angle())
			var d30: float = rad_to_deg(angle_difference(dirs[0], dirs[1]))
			var d60: float = rad_to_deg(angle_difference(dirs[0], dirs[2]))
			check(absf(d30 - 30.0) <= 3.0, "bow: %s an aim 30 deg off turns the bow %.1f deg" % [race_id, d30])
			check(absf(d60 - 30.0) <= 3.0, "bow: %s an aim 60 deg off clamps to %.1f deg" % [race_id, d60])
			an.set_aim(null)
			an.clear_action()
		an.set_bow(null)
		rig.free()


# -------------------------------------------------------------------- G feet

const FEET_RACES: Array[String] = ["human", "dwarf_male", "orc"]
## [feet item, held item, clips]
const FEET_CASES: Array = [["leather_boot", "shortbow", ["bow_draw"]],
	["leather_boot", "longsword", ["swing_right", "swing_left", "thrust"]],
	["plate_sabaton", "greatsword", ["swing_2h", "thrust_2h"]]]


## True when a skinned polygon has a vertex weighted to an arm bone.
func _arm_weighted(rig: RigCharacter, node: Node) -> bool:
	var plan: Dictionary = rig.skin_bind(node)
	if plan.is_empty():
		return false
	var w: PackedFloat32Array = plan["w"]
	for i: int in range(0, w.size(), 4):
		if w[i] < 1.0:
			return true
	return false


func _on_arm(frame: String) -> bool:
	return frame.begins_with("upperarm_") or frame.begins_with("forearm_") or frame.begins_with("hand_") 		or frame.begins_with("grip") or frame.begins_with("palm_")


func test_feet_order() -> void:
	var frames_seen: int = 0
	for race_id: String in FEET_RACES:
		for case: Array in FEET_CASES:
			var rig: RigCharacter = new_rig(race_id)
			if rig == null:
				check(false, "feet: %s builds" % race_id)
				continue
			var feet_id: String = str(case[0])
			var held_id: String = str(case[1])
			rig.wear(feet_id)
			rig.wear(held_id)
			var an: RigAnimator = RigAnimator.new(rig)
			if held_id == "shortbow":
				an.set_bow(rig.bow_spec(held_id))
			elif held_id == "greatsword":
				an.set_hold(rig.two_hand_spec(held_id))
			var feet_z: int = -1000
			var feet_last: Dictionary = {}		# z -> highest tree index of a feet node at that z
			var feet_direct: bool = true
			for n: Variant in rig.item_nodes(feet_id):
				var ci: CanvasItem = n
				feet_z = maxi(feet_z, ci.z_index)
				if ci.get_parent() != rig or not ci.z_as_relative:
					feet_direct = false
				feet_last[ci.z_index] = maxi(int(feet_last.get(ci.z_index, -1)), ci.get_index())
			check(feet_z > -1000, "feet: %s wears %s" % [race_id, feet_id])
			check(feet_direct, "feet: %s %s nodes are relative-z children of the rig (draw order = z, then tree order)" % [race_id, feet_id])
			var trunk: Node = rig.get_node_or_null("SkinTrunk")
			check(trunk == null or not _arm_weighted(rig, trunk), "feet: %s SkinTrunk carries no arm weight" % race_id)
			check(rig.get_node_or_null(RigCharacter.SKIN_SHOULDER_NAME) != null, "feet: %s has a SkinShoulder" % race_id)
			var clip_names: Array = case[2]
			for clip: String in clip_names:
				for ph: Array in [[RigPose.PHASE_WINDUP, 0.0], [RigPose.PHASE_WINDUP, 0.5], [RigPose.PHASE_WINDUP, 1.0],
						[RigPose.PHASE_STRIKE, 0.5], [RigPose.PHASE_RECOVERY, 0.5], [RigPose.PHASE_RECOVERY, 1.0]]:
					an.reset()
					an.set_attack(clip, int(ph[0]), float(ph[1]))
					an.update(0.2, true)
					frames_seen += 1
					var low: PackedStringArray = PackedStringArray()
					for child: Node in rig.get_children():
						var c2: CanvasItem = child as CanvasItem
						if c2 == null or not c2.visible or not c2.z_as_relative:
							continue
						var moves: bool = _arm_weighted(rig, child) or _on_arm(rig.bound_frame(child)) or child == rig.bow_string_node()
						# drawn before a feet node: a lower z, or the same z earlier in tree order
						var before: bool = c2.z_index < feet_z
						if feet_last.has(c2.z_index) and child.get_index() < int(feet_last[c2.z_index]):
							before = true
						if moves and before:
							low.append("%s z%d #%d" % [child.name, c2.z_index, child.get_index()])
					check(low.is_empty(), "feet: %s %s+%s %s %d@%.1f nothing on the arm drawn before a feet node (z %d): %s"
						% [race_id, feet_id, held_id, clip, int(ph[0]), float(ph[1]), feet_z, low])
				an.clear_action()
			rig.free()
	check(frames_seen == FEET_RACES.size() * 6 * 6, "feet: %d frames checked" % frames_seen)


# -------------------------------------------------------------------- F anchor

func test_anchor() -> void:
	var item: Dictionary = RigLibrary.item("shortbow")
	var hold: Dictionary = item.get("hold", {})
	var st: Dictionary = hold.get("string", {})
	var k: float = float(st.get("max_draw_ratio", 0.0))
	check(k > 1.0, "anchor: the shortbow has a max_draw_ratio (%.2f)" % k)
	var rows: int = 0
	var clamped: Array[String] = []
	var worst_ratio: float = 0.0
	for race_id: String in race_list():
		var rig: RigCharacter = new_rig(race_id)
		if rig == null:
			continue
		rig.wear("shortbow")
		var spec: RigPose.HoldSpec = rig.bow_spec("shortbow")
		if spec == null:
			rig.free()
			continue
		var an: RigAnimator = RigAnimator.new(rig)
		an.set_bow(spec)
		var o: Vector2 = rig.origin()
		var half: float = spec.nocks[0].distance_to(spec.nocks[1]) * 0.5
		var depth_full: float = 0.0
		var behind: float = 0.0
		for ph: Array in [[RigPose.PHASE_WINDUP, 1.0], [RigPose.PHASE_STRIKE, 0.25], [RigPose.PHASE_STRIKE, 0.5]]:
			an.reset()
			an.set_attack("bow_draw", int(ph[0]), float(ph[1]))
			an.update(0.2, true)
			var pts: PackedVector2Array = rig.bow_string_points()
			var xm: Transform2D = hand_x(rig, spec.main)
			var nv: Vector2 = xm.basis_xform(spec.n)
			if pts.size() == 3:
				var ratio: float = maxf(pts[0].distance_to(pts[1]), pts[2].distance_to(pts[1])) / half
				worst_ratio = maxf(worst_ratio, ratio)
				check(ratio <= k + 0.05, "anchor: %s state %d@%.2f string half %.3f x straight (max %.2f)"
					% [race_id, int(ph[0]), float(ph[1]), ratio, k])
			if int(ph[0]) == RigPose.PHASE_WINDUP:
				var fist: Vector2 = hand_x(rig, spec.off) * (spec.off_centre - o)
				# the posed head joint, node space: the head transform applied to its own pivot
				var hd: Vector2 = rig.posed_at(RigPose.X_HEAD) * (rig.pack_fk_plan().jhd - o)
				behind = (fist - hd).dot(nv)
				depth_full = (xm * (spec.mid - o) - fist).dot(nv) / spec.draw_px
				check(behind >= -0.5, "anchor: %s full draw fist %.2f px in front of the head joint" % [race_id, behind])
		if depth_full < 0.9:
			clamped.append(race_id)
		rows += 1
		an.set_bow(null)
		rig.free()
	info("anchor: %d bow races, worst string half %.3f x straight, clamped (full draw under 0.9): %s"
		% [rows, worst_ratio, ", ".join(clamped)])
	check(rows >= 40, "anchor: the bow runs on most race packs (%d)" % rows)
	check(clamped.has("goluna_male"), "anchor: goluna_male anchors at the head (clamped)")
	check(not clamped.has("human") and not clamped.has("orc") and not clamped.has("naga_male"),
		"anchor: human, orc and naga_male draw in full")


# -------------------------------------------------------------------- E bridge

func make_host(main_id: String, two: bool, off_id: String = "") -> Dictionary:
	var host: FakeHost = FakeHost.new()
	add_child(host)
	var aa: FakeAA = FakeAA.new()
	host.attack_animator = aa
	host.add_child(aa)
	var holder: Node2D = Node2D.new()
	holder.position = Vector2(14, -9)
	holder.rotation = 0.9
	holder.scale = Vector2(0.7, 0.7)
	host.add_child(holder)
	host.main_hand_holder = holder
	var w: FakeWeapon = FakeWeapon.new()
	w.id = main_id
	w.two = two
	holder.add_child(w)
	var spr: Sprite2D = Sprite2D.new()
	var tex_path: String = "res://Items/%s.png" % main_id
	if ResourceLoader.exists(tex_path):
		spr.texture = load(tex_path)
	spr.position = Vector2(0, -3.5)
	spr.scale = Vector2(0.31, 0.31)
	w.add_child(spr)
	w.sprite = spr
	host.current_main_hand_item = w
	if off_id != "":
		var ow: FakeWeapon = FakeWeapon.new()
		ow.id = off_id
		host.add_child(ow)
		host.current_off_hand_item = ow
	var bridge: Rig2Bridge = Rig2Bridge.create(host)
	if bridge != null:
		bridge.auto_sync = false
		host.add_child(bridge)
	return {"host": host, "aa": aa, "holder": holder, "w": w, "spr": spr, "bridge": bridge}


func test_bridge() -> void:
	var g: Dictionary = make_host("shortbow", true)
	var bridge: Rig2Bridge = g["bridge"]
	check(bridge != null, "bridge: an archer builds")
	if bridge == null:
		return
	var host: FakeHost = g["host"]
	var aa: FakeAA = g["aa"]
	var spr: Sprite2D = g["spr"]
	var holder: Node2D = g["holder"]
	var orig: Texture2D = spr.texture
	check(orig != null and orig.resource_path == "res://Items/shortbow.png", "bridge: the game's bow texture loads")
	check(bridge.animator().bow() != null and bridge.animator().hold() == null, "bridge: a bow gives a string hand, no grip")
	# the clip table through the bridge
	aa.is_attacking = true
	for row: Array in [["ranged_arrow", "Main", "bow_draw"], ["ranged_arrow", "Off", ""], ["ranged_bullet", "Main", "shoot"]]:
		aa.current_damage_type = str(row[0])
		aa.current_hand = str(row[1])
		check(bridge.attack_clip(host) == str(row[2]), "bridge: %s/%s plays '%s'" % [row[0], row[1], row[2]])
	aa.current_damage_type = "ranged_arrow"
	aa.current_hand = "Main"
	# picture mode (drives_holders false): the sprite is moved, its texture swapped
	await get_tree().process_frame
	bridge.sync(host, 0.016)
	bridge.draw_weapons(host)
	var strung: Texture2D = load("res://Rigs/items/shortbow/game_strung.png")
	var unstrung: Texture2D = load("res://Rigs/items/shortbow/game_unstrung.png")
	check(strung != null and unstrung != null, "bridge: the bow pack's game textures load (import pass done)")
	check(spr.texture == strung, "bridge: at rest the bow is drawn like the pack (game_strung)")
	aa.current_state = RigPose.PHASE_WINDUP
	aa.attack_timer = aa.windup_duration * 0.8
	bridge.sync(host, 0.2)
	bridge.draw_weapons(host)
	check(bridge.animator().action() == "bow_draw" and bridge.animator().string_shown(), "bridge: WINDUP draws the string")
	check(spr.texture == unstrung, "bridge: while drawn the sprite has the unstrung texture")
	var t_draw: Transform2D = spr.transform
	bridge.release_weapons()
	check(spr.texture == orig, "bridge: release_weapons puts the game's texture back")
	bridge.draw_weapons(host)
	check(spr.texture == unstrung and spr.transform.is_equal_approx(t_draw), "bridge: swapped again, the sprite where draw_weapons puts it")
	bridge.set_active(false)
	check(spr.texture == orig, "bridge: set_active(false) restores the texture")
	bridge.set_active(true)
	aa.current_state = RigPose.PHASE_IDLE
	bridge.sync(host, 0.5)
	bridge.draw_weapons(host)
	check(spr.texture == strung and not bridge.animator().string_shown(), "bridge: after the shot, strung again")
	# drives_holders (the game): the holder is placed, the sprite's transform never touched
	bridge.release_weapons()
	bridge.drives_holders = true
	var rest: Transform2D = spr.transform
	aa.current_state = RigPose.PHASE_WINDUP
	aa.attack_timer = aa.windup_duration
	bridge.sync(host, 0.2)
	bridge.place_holders(host)
	var h1: Transform2D = holder.transform
	check(spr.texture == unstrung and spr.transform == rest, "bridge: drives_holders swaps the texture only")
	bridge._restore_bow()
	check(spr.texture == orig, "bridge: restored")
	bridge.place_holders(host)
	check(holder.transform == h1 and spr.texture == unstrung, "bridge: the holder is placed the same with or without the swap")
	# aim: bow_draw reads the host's aim point
	host.aim = host.global_position + Vector2(200, 0)
	bridge.sync(host, 0.0)
	check(bridge.animator()._aim_on, "bridge: bow_draw reads get_attack_aim_point")
	aa.current_state = RigPose.PHASE_IDLE
	bridge.sync(host, 0.5)
	check(not bridge.animator()._aim_on, "bridge: no aim outside bow_draw")
	bridge.place_holders(host)
	check(spr.texture == strung, "bridge: strung again at rest (drives_holders)")
	# unequip: the texture goes back
	host.current_main_hand_item = null
	bridge.poll(host)
	bridge.place_holders(host)
	check(spr.texture == orig, "bridge: unequipping the bow restores the texture")
	check(bridge.animator().bow() == null, "bridge: unequipped, no string hand")
	host.queue_free()
	# a two-handed fighter: grip on, 2H clips
	var g2: Dictionary = make_host("greatsword", true)
	var b2: Rig2Bridge = g2["bridge"]
	check(b2 != null, "bridge: a greatsword fighter builds")
	if b2 != null:
		var h2: FakeHost = g2["host"]
		var aa2: FakeAA = g2["aa"]
		aa2.is_attacking = true
		check(b2.animator().hold() != null, "bridge: a greatsword alone gives the animator a hold")
		for row: Array in [["slashing", "swing_2h"], ["piercing", "thrust_2h"], ["bludgeoning", "swing_2h"]]:
			aa2.current_damage_type = str(row[0])
			check(b2.attack_clip(h2) == str(row[1]), "bridge: two-handed %s plays %s" % [row[0], row[1]])
		h2.queue_free()
	var g3: Dictionary = make_host("greatsword", true, "buckler")
	var b3: Rig2Bridge = g3["bridge"]
	if b3 != null:
		var aa3: FakeAA = g3["aa"]
		aa3.is_attacking = true
		aa3.current_damage_type = "slashing"
		var h3: FakeHost = g3["host"]
		check(b3.animator().hold() == null and b3.attack_clip(h3) == "swing_right",
			"bridge: a greatsword with an off-hand item swings one-handed")
		h3.queue_free()
	await get_tree().process_frame
