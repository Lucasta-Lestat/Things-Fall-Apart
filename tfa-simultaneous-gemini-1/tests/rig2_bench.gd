extends Node2D
# Rig2 animation cost (docs/design/rig2_skinning.md 8.1, 10): 60 animated, dressed
# characters, every one posed every frame. Headless-safe: nothing is rendered, so this
# is the SCRIPT cost of pose + skin update; what the GPU does with the result is not
# measured here.
#
#   BENCH rig2 60 chars: <x> ms/frame      every character sampled at its exact clip
#                                          time and posed (RigClips.sample_flat ->
#                                          RigCharacter.pose_flat), default "bones" mode,
#                                          timed inside _process over real frames
#   BENCH rig2 60 chars via RigAnimator.update: <x> ms/frame
#                                          the path the game uses (Rig2Bridge calls
#                                          RigAnimator.update): a third standing, a
#                                          third walking, a third attacking on a loop
# and, for information:
#   the split of the first line timed back to back; the same poses through the
#   dictionary API (RigPose.sample -> RigCharacter.fk -> apply_pose: what the tests and
#   tools call, and what this bench measured before the flat path existed); the animator
#   with everyone walking, everyone attacking, and at LOD 3; "cpu" skin mode; the build
#   cost per character; one draw-order change.
#   BENCH rig2 check: the flat path against the dictionary path on every character
#   (clip samples must be equal to the last bit, node transforms within CHECK_TOL).
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_bench.tscn
# Exit code 1 if the scene could not be built or the flat path disagrees with the
# dictionary path; the 2 ms target is reported, not enforced (a busy machine must not
# fail a build).
const COUNT: int = 60
const FRAMES: int = 240
const WARMUP: int = 20
const TARGET_MS: float = 2.0
const CHECK_TOL: float = 0.002      # tests/rig2_posed_test.gd's TOL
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
## One gameplay attack as the animator is fed it: [state, seconds]; then a rest.
const ATTACK: Array = [[RigPose.PHASE_WINDUP, 0.25], [RigPose.PHASE_STRIKE, 0.25], [RigPose.PHASE_RECOVERY, 0.3], [RigPose.PHASE_IDLE, 0.3]]

var rigs: Array[RigCharacter] = []
var anims: Array[RigAnimator] = []
var clip_of: PackedStringArray = PackedStringArray()
var phase_of: PackedFloat64Array = PackedFloat64Array()
var mode_now: String = ""      # what _process does: "" nothing, "flat", "dict", "anim"
var mix_now: String = "mixed"
var clock: float = 0.0
var frame_us: int = 0


func _ready() -> void:
	var bones: Dictionary = _run("bones")
	var cpu: Dictionary = _run("cpu")
	if bones.is_empty() or cpu.is_empty():
		print("FAIL rig2_bench: could not build the characters")
		get_tree().quit(1)
		return
	_build("bones", true)
	var worst: PackedFloat64Array = _check()
	# the headlines: the same work done once per real frame from _process, default mode
	# (transform notifications are flushed between frames, as in the game)
	var total: float = await _frames("flat")
	var dict_ms: float = await _frames("dict")
	var anim_ms: float = await _frames("anim", "mixed")
	var walk_ms: float = await _frames("anim", "walk")
	var idle_ms: float = await _frames("anim", "idle")
	var attack_ms: float = await _frames("anim", "attack")
	var lod_ms: float = await _frames("anim", "mixed", 3)
	_clear()
	print("BENCH rig2 60 chars: %.3f ms/frame" % total)
	print("BENCH rig2 60 chars via RigAnimator.update: %.3f ms/frame" % anim_ms)
	print("BENCH rig2 detail: %s the %.1f ms target (animator: %s); %d nodes, %d skinned polygons, %d skinned vertices; timed in _process over %d real frames" % [
		"under" if total < TARGET_MS else "OVER", TARGET_MS, "under" if anim_ms < TARGET_MS else "OVER",
		int(bones["nodes"]), int(bones["skinned"]), int(bones["verts"]), FRAMES])
	print("BENCH rig2 detail flat, back to back: clip sample %.3f + pose_flat %.3f = %.3f ms/frame (of pose_flat, the fk alone is about %.3f)" % [
		float(bones["sample"]), float(bones["pose"]), float(bones["sample"]) + float(bones["pose"]), float(bones["fk"])])
	print("BENCH rig2 detail dictionary API, the same poses: %.3f ms/frame in _process; back to back clip sample %.3f + fk %.3f + apply_pose %.3f = %.3f" % [
		dict_ms, float(bones["d_sample"]), float(bones["d_fk"]), float(bones["d_apply"]),
		float(bones["d_sample"]) + float(bones["d_fk"]) + float(bones["d_apply"])])
	print("BENCH rig2 detail animator: mixed %.3f (20 idle, 20 walking, 20 attacking), all idle %.3f, all walking %.3f, all attacking %.3f, mixed at LOD 3 %.3f ms/frame" % [
		anim_ms, idle_ms, walk_ms, attack_ms, lod_ms])
	print("BENCH rig2 detail cpu skin mode, back to back: clip sample %.3f + pose_flat %.3f = %.3f ms/frame (rewrites %d vertices in GDScript)" % [
		float(cpu["sample"]), float(cpu["pose"]), float(cpu["sample"]) + float(cpu["pose"]), int(cpu["verts"])])
	var t0: int = Time.get_ticks_usec()
	_build("bones", false)
	var static_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(COUNT)
	_clear()
	print("BENCH rig2 detail build: %.2f ms per dressed character animated (bones), %.2f cpu, %.2f static mode (once, at setup + wear); a draw-order change %.1f us" % [
		float(bones["build"]), float(cpu["build"]), static_ms, float(bones["reorder_us"])])
	var ok: bool = worst[0] == 0.0 and worst[1] <= CHECK_TOL
	print("BENCH rig2 check: %s; flat clip samples differ from RigPose.sample by %.12f (must be 0), node transforms flat vs dictionary path differ by at most %.6f px (limit %.3f), %d compared" % [
		"ok" if ok else "FAIL", worst[0], worst[1], CHECK_TOL, int(worst[2])])
	get_tree().quit(0 if ok else 1)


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
		anims.append(RigAnimator.new(rc))
		clip_of.append(CLIPS[(i * 7) % CLIPS.size()])
		phase_of.append(float(i) * 0.137)
	RigCharacter.skin_mode = "bones"
	return true


func _clear() -> void:
	for rc: RigCharacter in rigs:
		remove_child(rc)
		rc.free()
	rigs.clear()
	anims.clear()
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
	var us: PackedInt64Array = PackedInt64Array([0, 0, 0, 0, 0, 0])   # sample, pose_flat, fk alone, dict sample, dict fk, dict apply
	for f: int in FRAMES + WARMUP:
		var t: float = float(f) / 60.0
		var got: PackedInt64Array = PackedInt64Array([0, 0, 0, 0, 0, 0])
		for i: int in COUNT:
			var rc: RigCharacter = rigs[i]
			var name_i: String = clip_of[i]
			var ti: float = _time_of(i, t)
			var u0: int = Time.get_ticks_usec()
			var flat: PackedFloat64Array = RigClips.sample_flat(name_i, ti)
			var u1: int = Time.get_ticks_usec()
			rc.pose_flat(flat)
			var u2: int = Time.get_ticks_usec()
			rc.fk_flat(flat)
			var u3: int = Time.get_ticks_usec()
			var s: Dictionary = RigPose.sample(clips, name_i, ti)
			var u4: int = Time.get_ticks_usec()
			var fk: Dictionary = rc.fk(s)
			var u5: int = Time.get_ticks_usec()
			rc.apply_pose(fk)
			var u6: int = Time.get_ticks_usec()
			got[0] += u1 - u0
			got[1] += u2 - u1
			got[2] += u3 - u2
			got[3] += u4 - u3
			got[4] += u5 - u4
			got[5] += u6 - u5
		if f >= WARMUP:
			for k: int in 6:
				us[k] += got[k]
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
	var out: Dictionary = {"sample": float(us[0]) * k_ms, "pose": float(us[1]) * k_ms, "fk": float(us[2]) * k_ms,
		"d_sample": float(us[3]) * k_ms, "d_fk": float(us[4]) * k_ms, "d_apply": float(us[5]) * k_ms,
		"build": build_ms, "nodes": nodes, "skinned": skinned, "verts": verts,
		"reorder_us": maxf(two_ways - plain, 0.0)}
	_clear()
	return out


static func _xform_gap(a: Transform2D, b: Transform2D) -> float:
	var d: Vector2 = (a.x - b.x).abs().max((a.y - b.y).abs()).max((a.origin - b.origin).abs())
	return maxf(d.x, d.y)


## [worst sample difference, worst node transform difference, comparisons]: the flat
## path against the dictionary path, on every character, over each clip.
func _check() -> PackedFloat64Array:
	var clips: Dictionary = RigClips.data()
	var worst_s: float = 0.0
	var worst_x: float = 0.0
	var n: int = 0
	for clip_name: String in RigClips.names():
		var length: float = RigClips.length(clip_name)
		for k: int in 61:
			var t: float = -0.2 + (length + 0.4) * float(k) / 60.0
			var want: PackedFloat64Array = RigPose.flat_of(RigPose.sample(clips, clip_name, t))
			var got: PackedFloat64Array = RigClips.sample_flat(clip_name, t)
			for j: int in RigPose.F_SIZE:
				# pos and scale: the dictionary sample holds 32-bit vectors
				var g: float = got[j]
				if j >= RigPose.F_POS and j < RigPose.F_ARM:
					g = Vector2(g, 0.0).x
				worst_s = maxf(worst_s, absf(g - want[j]))
			n += 1
		for keyed: Array in [["hit", 0.0], ["windup_end", 0.0], ["", length * 0.37], ["", length * 0.81]]:
			var marks: Dictionary = RigClips.marks(clip_name)
			var t: float = float(marks.get(str(keyed[0]), keyed[1]))
			var s: Dictionary = RigPose.sample(clips, clip_name, t)
			var flat: PackedFloat64Array = RigClips.sample_flat(clip_name, t)
			for rc: RigCharacter in rigs:
				rc.apply_pose(rc.fk(s))
				var ref: Array[Transform2D] = []
				for child: Node in rc.get_children():
					var n2: Node2D = child as Node2D
					ref.append(n2.transform)
				var ref_bones: Array[Transform2D] = []
				var skel: Node = rc.get_node_or_null("Skel")
				if skel != null:
					for bone: Node in skel.get_children():
						var b2: Node2D = bone as Node2D
						ref_bones.append(b2.transform)
				var ref_under: Array[bool] = [rc.arm_under("l"), rc.arm_under("r")]
				var ref_hand: Transform2D = rc.posed_xform("grip_r")
				rc.apply_pose({})
				rc.pose_flat(flat)
				var i: int = 0
				for child: Node in rc.get_children():
					var n2: Node2D = child as Node2D
					worst_x = maxf(worst_x, _xform_gap(n2.transform, ref[i]))
					i += 1
					n += 1
				if skel != null:
					i = 0
					for bone: Node in skel.get_children():
						var b2: Node2D = bone as Node2D
						worst_x = maxf(worst_x, _xform_gap(b2.transform, ref_bones[i]))
						i += 1
						n += 1
				worst_x = maxf(worst_x, _xform_gap(rc.posed_xform("grip_r"), ref_hand))
				if ref_under[0] != rc.arm_under("l") or ref_under[1] != rc.arm_under("r"):
					worst_x = INF
				# and the shared-pose entry point gives the same again
				var xs: Array[Transform2D] = rc.fk_flat(flat)
				rc.apply_pose({})
				rc.pose_xforms(xs)
				i = 0
				for child: Node in rc.get_children():
					var n2: Node2D = child as Node2D
					worst_x = maxf(worst_x, _xform_gap(n2.transform, ref[i]))
					i += 1
					n += 1
	return PackedFloat64Array([worst_s, worst_x, float(n)])


## ms per frame of `what` ("flat", "dict", "anim") over FRAMES real frames.
func _frames(what: String, mix: String = "mixed", lod: int = 1) -> float:
	clock = 0.0
	mix_now = mix
	for i: int in COUNT:
		var an: RigAnimator = anims[i]
		an.reset()
		an.set_lod(lod)
		# stagger the LOD so the same number update every frame
		for k: int in i % lod:
			an.update(0.0)
	mode_now = what
	for k: int in WARMUP:
		await get_tree().process_frame
	frame_us = 0
	for k: int in FRAMES:
		await get_tree().process_frame
	mode_now = ""
	return float(frame_us) / 1000.0 / float(FRAMES)


## What character i does in an animator run: 0 stands, 1 walks, 2 attacks (standing or
## walking, by turns).
func _role(i: int) -> int:
	if mix_now == "walk":
		return 1
	if mix_now == "idle":
		return 0
	if mix_now == "attack":
		return 2
	return i % 3


func _process(_delta: float) -> void:
	if mode_now == "":
		return
	clock += 1.0 / 60.0
	var t0: int = Time.get_ticks_usec()
	if mode_now == "flat":
		for i: int in rigs.size():
			rigs[i].pose_flat(RigClips.sample_flat(clip_of[i], _time_of(i, clock)))
	elif mode_now == "dict":
		var clips: Dictionary = RigClips.data()
		for i: int in rigs.size():
			var rc: RigCharacter = rigs[i]
			rc.apply_pose(rc.fk(RigPose.sample(clips, clip_of[i], _time_of(i, clock))))
	else:
		# as Rig2Bridge.sync feeds it: speed, then the attack phase, then update
		for i: int in anims.size():
			var an: RigAnimator = anims[i]
			var role: int = _role(i)
			an.set_speed(70.0 + float(i % 7) * 5.0 if role == 1 or (role == 2 and i % 2 == 1) else 0.0)
			if role == 2:
				var at: float = fposmod(clock + phase_of[i], 1.1)
				var state: int = RigPose.PHASE_IDLE
				var progress: float = 0.0
				for part: Array in ATTACK:
					var span: float = part[1]
					if at < span:
						state = part[0]
						progress = at / span
						break
					at -= span
				an.set_attack(clip_of[i] if clip_of[i] != "walk" and clip_of[i] != "idle" else "swing_right", state, progress)
			an.update(1.0 / 60.0)
	frame_us += Time.get_ticks_usec() - t0
