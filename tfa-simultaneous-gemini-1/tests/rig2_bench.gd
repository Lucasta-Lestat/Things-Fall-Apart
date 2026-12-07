extends Node2D
# Rig2 animation cost (docs/design/rig2_skinning.md 8.1, 10): 60 animated, dressed
# characters, every one posed every frame (clip sample -> RigPose.fk -> apply_pose).
# Headless-safe: nothing is rendered, so this is the SCRIPT cost of pose + skin update;
# what the GPU does with the result is not measured here.
#
#   BENCH rig2 60 chars: <x> ms/frame      the default mode ("bones": the engine skins;
#                                          the skin update is seven bone transforms),
#                                          timed inside _process over real frames
# and, for information:
#   the split (clip sample / fk / apply_pose) timed back to back, the same in "cpu"
#   mode (apply_pose also rewrites every skinned polygon's vertices), the build cost
#   per character against static mode, and the cost of one draw-order change (an arm
#   crossing the shoulder line).
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_bench.tscn
# Exit code 1 only if the scene could not be built; the 2 ms target is reported, not
# enforced (a busy machine must not fail a build).
const COUNT: int = 60
const FRAMES: int = 240
const WARMUP: int = 20
const TARGET_MS: float = 2.0
const RACES: Array[String] = ["human", "orc", "dwarf_male", "elf", "naga_male", "half_elf_female"]
const OUTFITS: Array = [
	["peasants_stained_shirt", "leather_boot", "longsword"],
	["nobles_blouse", "chain_shirt", "plate_gauntlet", "leather_boot", "kettle_helm", "longsword"],
	["dark_robes", "dark_hood", "dagger"],
	["padded_vest", "breastplate", "plate_sabaton", "great_helm", "red_cape", "spear"],
	["legionnaires_armor", "leather_glove", "leather_boot", "golden_helm", "longsword"],
	["leather_armor", "adventurer_pack", "leather_boot", "dagger"],
]
const CLIPS: Array[String] = ["walk", "swing_right", "thrust", "idle", "walk", "swing_left"]

var rigs: Array[RigCharacter] = []
var clip_of: PackedStringArray = PackedStringArray()
var phase_of: PackedFloat64Array = PackedFloat64Array()
var posing: bool = false
var clock: float = 0.0
var frame_us: int = 0


func _ready() -> void:
	var bones: Dictionary = _run("bones")
	var cpu: Dictionary = _run("cpu")
	if bones.is_empty() or cpu.is_empty():
		print("FAIL rig2_bench: could not build the characters")
		get_tree().quit(1)
		return
	# the headline: the same work done once per real frame from _process, default mode
	# (transform notifications are flushed between frames, as in the game)
	_build("bones", true)
	await _frames()
	var total: float = float(frame_us) / 1000.0 / float(FRAMES)
	_clear()
	print("BENCH rig2 60 chars: %.3f ms/frame" % total)
	print("BENCH rig2 detail: %s the %.1f ms target; %d nodes, %d skinned polygons, %d skinned vertices; timed in _process over %d real frames" % [
		"under" if total < TARGET_MS else "OVER", TARGET_MS, int(bones["nodes"]), int(bones["skinned"]), int(bones["verts"]), FRAMES])
	print("BENCH rig2 detail bones, back to back: clip sample %.3f + fk %.3f + apply_pose %.3f = %.3f ms/frame" % [
		float(bones["sample"]), float(bones["fk"]), float(bones["apply"]), float(bones["total"])])
	print("BENCH rig2 detail cpu,   back to back: clip sample %.3f + fk %.3f + apply_pose %.3f = %.3f ms/frame (apply_pose rewrites %d vertices in GDScript)" % [
		float(cpu["sample"]), float(cpu["fk"]), float(cpu["apply"]), float(cpu["total"]), int(cpu["verts"])])
	var t0: int = Time.get_ticks_usec()
	_build("bones", false)
	var static_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(COUNT)
	_clear()
	print("BENCH rig2 detail build: %.2f ms per dressed character animated (bones), %.2f cpu, %.2f static mode (once, at setup + wear); a draw-order change %.1f us" % [
		float(bones["build"]), float(cpu["build"]), static_ms, float(bones["reorder_us"])])
	get_tree().quit(0)


func _build(mode: String, animated: bool = true) -> bool:
	_clear()
	RigCharacter.skin_mode = mode
	for i: int in COUNT:
		var rc: RigCharacter = RigCharacter.new()
		add_child(rc)
		if not rc.setup(RACES[i % RACES.size()]):
			RigCharacter.skin_mode = "bones"
			return false
		rc.set_animated(animated)
		@warning_ignore("integer_division")
		var outfit: Array = OUTFITS[(i + i / RACES.size()) % OUTFITS.size()]      # every race in every outfit
		for item_id: String in outfit:
			rc.wear(item_id)
		rc.position = Vector2(float(i % 10) * 80.0, floorf(float(i) / 10.0) * 80.0)
		rc.scale = Vector2.ONE * rc.world_scale()
		rigs.append(rc)
		clip_of.append(CLIPS[(i * 7) % CLIPS.size()])
		phase_of.append(float(i) * 0.137)
	RigCharacter.skin_mode = "bones"
	return true


func _clear() -> void:
	for rc: RigCharacter in rigs:
		remove_child(rc)
		rc.free()
	rigs.clear()
	clip_of.clear()
	phase_of.clear()


func _time_of(i: int, t: float) -> float:
	var length: float = RigClips.length(clip_of[i])
	return fposmod(t + phase_of[i], length)


func _run(mode: String) -> Dictionary:
	var t0: int = Time.get_ticks_usec()
	if not _build(mode, true):
		return {}
	var build_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(COUNT)
	var clips: Dictionary = RigClips.data()
	var nodes: int = 0
	var skinned: int = 0
	var verts: int = 0
	for rc: RigCharacter in rigs:
		nodes += rc.get_child_count()
		for poly: Polygon2D in rc.skinned_nodes():
			skinned += 1
			verts += poly.polygon.size()
	var us_sample: int = 0
	var us_fk: int = 0
	var us_apply: int = 0
	for f: int in FRAMES + WARMUP:
		var t: float = float(f) / 60.0
		var a: int = 0
		var b: int = 0
		var c: int = 0
		for i: int in COUNT:
			var rc: RigCharacter = rigs[i]
			var u0: int = Time.get_ticks_usec()
			var s: Dictionary = RigPose.sample(clips, clip_of[i], _time_of(i, t))
			var u1: int = Time.get_ticks_usec()
			var fk: Dictionary = rc.fk(s)
			var u2: int = Time.get_ticks_usec()
			rc.apply_pose(fk)
			var u3: int = Time.get_ticks_usec()
			a += u1 - u0
			b += u2 - u1
			c += u3 - u2
		if f >= WARMUP:
			us_sample += a
			us_fk += b
			us_apply += c
	# one draw-order change: the thrust's wind-up puts the right arm behind the shoulder
	var rc0: RigCharacter = rigs[1]
	var marks: Dictionary = RigClips.marks("thrust")
	var windup: Dictionary = RigPose.fk(rc0.race_frames(), RigPose.sample(clips, "thrust", float(marks["windup_end"])))
	var rest: Dictionary = RigPose.fk(rc0.race_frames(), RigClips.rest())
	rc0.apply_pose(rest)
	var flips: int = 0
	var r0: int = Time.get_ticks_usec()
	for k: int in 50:
		rc0.apply_pose(windup)
		if rc0.arm_under("r"):
			flips += 1
		rc0.apply_pose(rest)
	var two_ways: float = float(Time.get_ticks_usec() - r0) / 100.0
	var plain0: int = Time.get_ticks_usec()
	for k: int in 100:
		rc0.apply_pose(rest)
	var plain: float = float(Time.get_ticks_usec() - plain0) / 100.0
	if flips != 50:
		print("BENCH rig2 note: the wind-up did not put the arm behind (%d of 50)" % flips)
	var k_ms: float = 1.0 / 1000.0 / float(FRAMES)
	var out: Dictionary = {"sample": float(us_sample) * k_ms, "fk": float(us_fk) * k_ms, "apply": float(us_apply) * k_ms,
		"total": float(us_sample + us_fk + us_apply) * k_ms, "build": build_ms, "nodes": nodes, "skinned": skinned, "verts": verts,
		"reorder_us": maxf(two_ways - plain, 0.0)}
	_clear()
	return out


func _frames() -> void:
	clock = 0.0
	posing = true
	for k: int in WARMUP:
		await get_tree().process_frame
	frame_us = 0
	for k: int in FRAMES:
		await get_tree().process_frame
	posing = false


func _process(_delta: float) -> void:
	if not posing:
		return
	clock += 1.0 / 60.0
	var clips: Dictionary = RigClips.data()
	var t0: int = Time.get_ticks_usec()
	for i: int in rigs.size():
		var rc: RigCharacter = rigs[i]
		rc.apply_pose(rc.fk(RigPose.sample(clips, clip_of[i], _time_of(i, clock))))
	frame_us += Time.get_ticks_usec() - t0
