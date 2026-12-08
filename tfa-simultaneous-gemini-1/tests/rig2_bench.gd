extends Node2D
# Rig2 animation cost. Headless-safe: nothing is rendered, so everything here is SCRIPT
# and engine-bookkeeping cost; what the GPU does with the result is not measured.
#
# PART 1, the rig alone (docs/design/rig2_skinning.md 8.1, 10): 60 animated, dressed
# RigCharacters, every one posed every frame.
#   BENCH rig2 60 chars: <x> ms/frame      every character sampled at its exact clip
#                                          time and posed (RigClips.sample_flat ->
#                                          RigCharacter.pose_flat), default "bones" mode,
#                                          timed inside _process over real frames
#   BENCH rig2 60 chars via RigAnimator.update: <x> ms/frame
#                                          a third standing, a third walking, a third
#                                          attacking on a loop, each posed EVERY frame
#   and, for information: the split of the first line timed back to back; the same
#   poses through the dictionary API; the animator with everyone walking, everyone
#   attacking, and at LOD 3; "cpu" skin mode; the build cost per character; one
#   draw-order change; the second hand; spell casts (all casting, and mixed).
#   BENCH rig2 check: the flat path against the dictionary path on every character
#   (clip samples must be equal to the last bit, node transforms within CHECK_TOL).
#
# PART 2, the game (docs/rig2_in_game_testing.md 0.3 "Cost"): 60 real
# ProceduralCharacters with the flag off and on, through ProceduralCharacter's own
# _rig2_tick, Rig2Bridge's own _process and the end-of-frame draw_weapons. THIS is the
# number that says what the flag costs; part 1 leaves out the bridge and the owner.
#   BENCH rig2 game flag off / on: wall ms per frame, idle and attacking
#   BENCH rig2 game overhead of the flag: on minus off, per 60 characters
#   BENCH rig2 game detail: script time per part, wall time with one part switched off
#   at a time, everyone out of view, build and rebuild cost, how far the idle moves
#   between two poses at the rate the game poses it.
#
# Run (both parts, about 5 minutes; the frame times need the fixed step):
#   godot --headless --audio-driver Dummy --fixed-fps 60 --path . res://tests/rig2_bench.tscn
#   ... -- --no-game     part 1 only (about 40 s)
#   ... -- --game-only   part 2 only;  -- --game-only --n=12  a quick look with 12
# Exit code 1 if a scene could not be built, a finished corpse is posed again, the flat path disagrees with the
# dictionary path, or the flag did not put every bench character on the new rig; the
# time targets are reported, not enforced (a busy machine must not fail a build).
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
## One timed spell cast as the bridge feeds it (AttackAnimator's cast states, a 1 s windup,
## mapped to phases 1..3 by RigPose.cast_phase); then a rest.
const CAST: Array = [[RigPose.PHASE_WINDUP, 1.0], [RigPose.PHASE_STRIKE, 0.2], [RigPose.PHASE_RECOVERY, 0.3], [RigPose.PHASE_IDLE, 0.3]]
const CAST_WINDUP_S: float = 1.0
## [clip, keep] by character: both hands, the off hand (a weapon kept), on oneself.
const CAST_PICKS: Array = [["cast", RigPose.KEEP_BOTH], ["cast_left", RigPose.KEEP_L], ["cast_self", RigPose.KEEP_BOTH]]

var rigs: Array[RigCharacter] = []
var anims: Array[RigAnimator] = []
var clip_of: PackedStringArray = PackedStringArray()
var phase_of: PackedFloat64Array = PackedFloat64Array()
var mode_now: String = ""      # what _process does: "" nothing, "flat", "dict", "anim"
var _flinches: int = 0
var _corpse_snaps: int = 0
var mix_now: String = "mixed"
var clock: float = 0.0
var frame_us: int = 0
var attack_clip: String = ""   # "anim" mode: every attacker plays this clip ("" = its own)
var cast_on: bool = false      # "anim" mode: the attackers cast spells instead (CAST, CAST_PICKS)


func _ready() -> void:
	var user_args: PackedStringArray = OS.get_cmdline_user_args()
	if user_args.has("--game-only"):
		var g_ok: bool = await _game()
		get_tree().quit(0 if g_ok else 1)
		return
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
	var flinch_ms: float = await _frames("anim", "flinch")
	var flinch_n: int = _flinches
	var u0: int = _updates_sum()
	var corpse_ms: float = await _frames("anim", "corpse")
	var corpse_updates: int = _updates_sum() - u0 - _corpse_snaps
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
	print("BENCH rig2 detail hits and death (INFO): 60 standing and flinching (a new hit as each flinch ends, %d hits) %.3f ms/frame; 60 finished corpses %.3f ms/frame, %d updates posed over %d frames (must be 0)" % [
		flinch_n, flinch_ms, corpse_ms, corpse_updates, FRAMES + WARMUP])
	if corpse_updates != 0:
		print("BENCH rig2 FAIL: a finished corpse was posed again")
	print("BENCH rig2 detail cpu skin mode, back to back: clip sample %.3f + pose_flat %.3f = %.3f ms/frame (rewrites %d vertices in GDScript)" % [
		float(cpu["sample"]), float(cpu["pose"]), float(cpu["sample"]) + float(cpu["pose"]), int(cpu["verts"])])
	var t0: int = Time.get_ticks_usec()
	_build("bones", false)
	var static_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(COUNT)
	_clear()
	print("BENCH rig2 detail build: %.2f ms per dressed character animated (bones), %.2f cpu, %.2f static mode (once, at setup + wear); a draw-order change %.1f us" % [
		float(bones["build"]), float(cpu["build"]), static_ms, float(bones["reorder_us"])])
	await _second_hand_bench()
	await _cast_bench()
	await _gun_bench(attack_ms)
	var ok: bool = worst[0] == 0.0 and worst[1] <= CHECK_TOL and corpse_updates == 0
	print("BENCH rig2 check: %s; flat clip samples differ from RigPose.sample by %.12f (must be 0), node transforms flat vs dictionary path differ by at most %.6f px (limit %.3f), %d compared" % [
		"ok" if ok else "FAIL", worst[0], worst[1], CHECK_TOL, int(worst[2])])
	if not user_args.has("--no-game"):
		ok = await _game() and ok
	get_tree().quit(0 if ok else 1)


## INFO: the second hand's cost (docs/design/rig2_animation.md 5). The same 60 characters
## with their weapon swapped for a greatsword held in both hands (standing and walking
## come from the shared hold row; swing_2h solves every frame) and for a shortbow
## (bow_draw, the string hand solved and the string drawn every frame).
func _second_hand_bench() -> void:
	if not _build("bones", true):
		return
	for i: int in rigs.size():
		var rc: RigCharacter = rigs[i]
		for item_id: String in ["longsword", "dagger", "spear"]:
			if rc.worn().has(item_id):
				rc.remove(item_id)
		rc.wear("greatsword")
		anims[i].set_hold(rc.two_hand_spec("greatsword"))
	attack_clip = "swing_2h"
	var idle_2h: float = await _frames("anim", "idle")
	var walk_2h: float = await _frames("anim", "walk")
	var attack_2h: float = await _frames("anim", "attack")
	var mixed_2h: float = await _frames("anim", "mixed")
	for i: int in rigs.size():
		var rc: RigCharacter = rigs[i]
		rc.remove("greatsword")
		rc.wear("shortbow")
		anims[i].set_hold(null)
		anims[i].reset()
		anims[i].set_bow(rc.bow_spec("shortbow"))
	attack_clip = "bow_draw"
	var draw_ms: float = await _frames("anim", "attack")
	attack_clip = ""
	_clear()
	print("BENCH rig2 detail second hand (INFO): greatsword in both hands all idle %.3f, all walking %.3f, all swing_2h %.3f, mixed %.3f; archers all drawing (bow_draw, string) %.3f ms/frame" % [
		idle_2h, walk_2h, attack_2h, mixed_2h, draw_ms])


## INFO: the spell cast's cost (docs/design/rig2_animation.md 4.3). The same 60 dressed
## characters casting on a loop (a third "cast" with both hands, a third "cast_left" with
## the weapon arm kept, a third "cast_self"), each posed every frame; and a mix of 20
## standing, 20 walking and 20 casting while they walk or stand.
func _cast_bench() -> void:
	if not _build("bones", true):
		return
	cast_on = true
	var all_ms: float = await _frames("anim", "attack")
	var mixed_ms: float = await _frames("anim", "mixed")
	cast_on = false
	_clear()
	print("BENCH rig2 detail casts (INFO): 60 characters all casting (cast / cast_left / cast_self, posed every frame) %.3f ms/frame, mixed (20 idle, 20 walking, 20 casting) %.3f ms/frame" % [
		all_ms, mixed_ms])


## INFO: gun fire's cost (docs/design/rig2_animation.md 6.x). The same 60 dressed characters
## all shooting on a loop (half "shoot", half "shoot_left"), each with an aim yaw of
## -15..+15 degrees layered on the torso; compared with "all attacking" (within 5 %).
func _gun_bench(attack_ms: float) -> void:
	if not _build("bones", true):
		return
	attack_clip = "gun"
	var gun_ms: float = await _frames("anim", "attack")
	attack_clip = ""
	_clear()
	var pct: float = (gun_ms / attack_ms - 1.0) * 100.0 if attack_ms > 0.0 else 0.0
	print("BENCH rig2 detail guns (INFO): 60 shooting (shoot / shoot_left, aim yaw) %.3f ms/frame, %+.1f %% of all attacking (%.3f; within 5 %% expected)" % [
		gun_ms, pct, attack_ms])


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
	# one draw-order change: the swing's wind-up puts the right arm behind the shoulder
	var rc0: RigCharacter = rigs[1]
	var marks: Dictionary = RigClips.marks("swing_right")
	var windup: Dictionary = RigPose.fk(rc0.race_frames(), RigPose.sample(clips, "swing_right", float(marks["windup_end"])))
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
	_flinches = 0
	_corpse_snaps = 0
	for i: int in COUNT:
		var an: RigAnimator = anims[i]
		an.reset()
		an.set_lod(lod)
		# stagger the LOD so the same number update every frame
		for k: int in i % lod:
			an.update(0.0)
		if mix == "corpse":
			# a finished corpse, as Rig2Bridge leaves it: one snapped pose, then nothing
			an.set_dead(true, true, i % 2 == 1)
			an.update(0.0, true)
			_corpse_snaps += 1
	mode_now = what
	for k: int in WARMUP:
		await get_tree().process_frame
	frame_us = 0
	for k: int in FRAMES:
		await get_tree().process_frame
	mode_now = ""
	return float(frame_us) / 1000.0 / float(FRAMES)


func _updates_sum() -> int:
	var n: int = 0
	for an: RigAnimator in anims:
		n += an.updates
	return n


## What character i does in an animator run: 0 stands, 1 walks, 2 attacks (standing or
## walking, by turns); "flinch" and "corpse" stand.
func _role(i: int) -> int:
	if mix_now == "walk":
		return 1
	if mix_now == "idle" or mix_now == "flinch" or mix_now == "corpse":
		return 0
	if mix_now == "attack":
		return 2
	return i % 3


func _process(_delta: float) -> void:
	if _g_mode != "":
		_g_process(_delta)
		return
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
			if role == 2 and cast_on:
				var ct: float = fposmod(clock + phase_of[i], 1.8)
				var cstate: int = RigPose.PHASE_IDLE
				var cprog: float = 0.0
				for part: Array in CAST:
					var cspan: float = part[1]
					if ct < cspan:
						cstate = part[0]
						cprog = ct / cspan
						break
					ct -= cspan
				var pick: Array = CAST_PICKS[i % CAST_PICKS.size()]
				an.set_cast(str(pick[0]), cstate, cprog, CAST_WINDUP_S, int(pick[1]))      # IDLE: blends out
			elif role == 2:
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
				var ac: String = attack_clip
				if ac == "gun":
					ac = "shoot" if i % 2 == 0 else "shoot_left"
					an.set_gun_yaw(float(i % 7 - 3) * 5.0)      # -15..+15, rate limited
				elif ac == "":
					ac = clip_of[i] if clip_of[i] != "walk" and clip_of[i] != "idle" else "swing_right"
					if ac == "swing_left" and i % 2 == 0:
						ac = "thrust_left"      # the off hand thrusts as often as it swings
				an.set_attack(ac, state, progress)
			elif mix_now == "flinch" and not an.flinching():
				an.flinch(Vector2(0.6, -0.8) if i % 2 == 0 else Vector2(-0.8, 0.6), 0.7 + 0.1 * float(i % 7))
				_flinches += 1
			an.update(1.0 / 60.0)
	frame_us += Time.get_ticks_usec() - t0


# ----------------------------------------------------------- the real game path
# COUNT real ProceduralCharacters (human / orc / dwarf, the default_human template:
# leather armour; a longsword put in the main hand), AI and physics off, standing in
# view of the viewport. They are spawned ONCE; the flag is switched with
# Rig2Bridge.force_enabled + rebuild_visuals(), so every number comes from the same
# characters in the same process.
#   wall ms/frame   time between two process_frame signals: everything the engine does
#                   in a frame (headless: no drawing)
#   script us       parts timed by calling them from here
const G_CHAR_SCENE: String = "res://Characters/ProceduralCharacter.tscn"
const G_RACES: Array[String] = ["human", "orc", "dwarf"]
const G_FRAMES: int = 240
const G_WARMUP: int = 40
const G_TARGET_MS: float = 2.5

var _g_chars: Array = []
var _g_mode: String = ""
var _g_us: Dictionary = {}
var _g_n: int = COUNT
var _g_rate_fails: int = 0
var _g_detail_attack: bool = false


# what the game node answers for an attack (the characters find it by the group "game")
func can_hit_target(_a: Node2D, _t: Node2D) -> bool:
	return false


func register_hit(_a: Node2D, _t: Node2D) -> void:
	pass


func register_attack_start(_a: Node2D) -> void:
	pass


func register_attack_end(_a: Node2D) -> void:
	pass


func process_object_hit(_attacker: Node2D, _target: Node2D, _hit_position: Vector2, _weapon: Node2D, _velocity: float) -> void:
	pass


func resolve_melee_swing(_attacker: Node2D, _hand: String) -> void:
	pass


func _g_spawn(n: int) -> void:
	var scene: PackedScene = load(G_CHAR_SCENE)
	for i: int in n:
		var c: Node2D = scene.instantiate()
		c.position = Vector2(100.0 + 70.0 * float(i % 10), 100.0 + 80.0 * floorf(float(i) / 10.0))
		add_child(c)
		TopDownCharacterDatabase.build_character(c, "default_human", {"race": G_RACES[i % G_RACES.size()], "gender": "male"})
		var ai: Node = c.get_node_or_null("AI")
		if ai != null:
			ai.set_process(false)
			ai.set_physics_process(false)
		c.set_physics_process(false)
		c.set("AI_enabled", false)
		_g_chars.append(c)
	for i: int in 20:
		await get_tree().process_frame
	var data: Dictionary = ItemDatabase.get_item_data("longsword")
	for c: Node2D in _g_chars:
		c.get("inventory").equip_weapon_from_data(data.duplicate(true), "Main")
	for i: int in 10:
		await get_tree().process_frame


func _g_wait(frames: int) -> void:
	for k: int in frames:
		await get_tree().process_frame


## Wall ms of a frame: the MEDIAN of `frames` frames (a busy machine's bursts do not
## move it the way they move a mean).
func _g_wall(frames: int = G_FRAMES) -> float:
	await _g_wait(G_WARMUP)
	var times: PackedInt64Array = PackedInt64Array()
	var last: int = Time.get_ticks_usec()
	for k: int in frames:
		await get_tree().process_frame
		var now: int = Time.get_ticks_usec()
		times.append(now - last)
		last = now
	times.sort()
	@warning_ignore("integer_division")
	return float(times[times.size() / 2]) / 1000.0


## Switch the flag on every character; returns ms per rebuild_visuals().
func _g_flag(on: bool) -> float:
	Rig2Bridge.force_enabled = on
	var t0: int = Time.get_ticks_usec()
	for c: Node2D in _g_chars:
		c.call("rebuild_visuals")
	var ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(_g_chars.size())
	await _g_wait(10)
	return ms


func _g_attack_all() -> void:
	for c: Node2D in _g_chars:
		var aa: Variant = c.get("attack_animator")
		if aa != null and not bool(aa.get("is_attacking")):
			c.call("attack", "Main", c.global_position + Vector2(0, 60), null)


func _g_on_count() -> int:
	var n: int = 0
	for c: Node2D in _g_chars:
		if bool(c.get("_rig2_on")):
			n += 1
	return n


func _game() -> bool:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--n="):
			_g_n = maxi(int(a.substr(4)), 1)
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	# headless, the root viewport is 64 x 64: give it the project's size, so the
	# characters stand IN VIEW (Rig2Bridge.auto_lod does not pose what is out of view)
	get_tree().root.size = Vector2i(1900, 1080)
	await get_tree().process_frame
	print("BENCH rig2 game: viewport ", get_viewport().get_visible_rect())
	var d0: float = get_process_delta_time()
	await get_tree().process_frame
	var fixed: bool = is_equal_approx(d0, 1.0 / 60.0) and is_equal_approx(get_process_delta_time(), 1.0 / 60.0)
	print("BENCH rig2 game: %d real characters (%s), default_human + longsword, AI and physics off, in view%s" % [
		_g_n, ", ".join(G_RACES), "" if fixed else "; NOTE run with --fixed-fps 60 for steady frame deltas"])
	var was: bool = Rig2Bridge.force_enabled
	var was_cull: bool = Rig2Bridge.view_cull
	Rig2Bridge.force_enabled = false
	Rig2Bridge.view_cull = true       # as in a windowed game (headless it is off by default)
	await _g_spawn(_g_n)
	var res: Dictionary = {"off": [], "on": []}
	for mode: String in ["off", "on", "off", "on"]:
		var rebuild_ms: float = await _g_flag(mode == "on")
		var on_n: int = _g_on_count()
		var idle: float = await _g_wall()
		_g_mode = "attack"
		var attack: float = await _g_wall()
		_g_mode = ""
		await _g_wait(90)
		var rows: Array = res[mode]
		rows.append([idle, attack, rebuild_ms, on_n])
		if mode == "on" and rows.size() == 2:
			await _g_detail()
			await _g_rates()
	for mode: String in ["off", "on"]:
		var rows: Array = res[mode]
		for r: Array in rows:
			print("BENCH rig2 game flag %s: idle %.2f ms/frame, attacking %.2f ms/frame (wall, median of %d frames); rebuild_visuals %.1f ms per character; %d of %d on the new rig" % [
				mode, float(r[0]), float(r[1]), G_FRAMES, float(r[2]), int(r[3]), _g_n])
	var off_rows: Array = res["off"]
	var on_rows: Array = res["on"]
	var d_idle: float = minf(float(on_rows[0][0]), float(on_rows[1][0])) - minf(float(off_rows[0][0]), float(off_rows[1][0]))
	var d_att: float = minf(float(on_rows[0][1]), float(on_rows[1][1])) - minf(float(off_rows[0][1]), float(off_rows[1][1]))
	var scale: float = float(COUNT) / float(_g_n)
	print("BENCH rig2 game overhead of the flag (best of 2 each), per %d characters: idle %+.2f ms/frame (%s the %.1f ms target), attacking %+.2f ms/frame" % [
		COUNT, d_idle * scale, "under" if d_idle * scale < G_TARGET_MS else "OVER", G_TARGET_MS, d_att * scale])
	var ok: bool = int(on_rows[0][3]) == _g_n and int(off_rows[0][3]) == 0
	if not ok:
		print("BENCH rig2 game FAIL: expected every character on the new rig with the flag on and none with it off")
	if _g_rate_fails > 0:
		ok = false
	for c: Node2D in _g_chars:
		c.queue_free()
	_g_chars.clear()
	Rig2Bridge.force_enabled = was
	Rig2Bridge.view_cull = was_cull
	await _g_wait(3)
	return ok


## Where the flag-on time goes, with the flag-on characters standing.
func _g_detail() -> void:
	var n: int = _g_chars.size()
	var base: float = await _g_wall()
	# script time of each part. The bench is the characters' parent, so its _process
	# runs first: the bridge's _process called from here does the frame's real work
	# (the engine's own call then finds the frame done), the other two are extra calls.
	var shift: Vector2 = Vector2(50000, 50000)
	for where: String in ["standing in view", "standing out of view", "attacking in view"]:
		if where == "standing out of view":
			for c: Node2D in _g_chars:
				c.global_position += shift
			await _g_wait(G_WARMUP)
		_g_detail_attack = where == "attacking in view"
		_g_us = {"tick": 0, "sync": 0, "draw": 0, "n": 0}
		_g_mode = "detail"
		if _g_detail_attack:
			await _g_wait(G_WARMUP)
			_g_us = {"tick": 0, "sync": 0, "draw": 0, "n": 0}
		await _g_wait(G_FRAMES)
		_g_mode = ""
		_g_detail_attack = false
		var f: float = float(int(_g_us["n"]))
		var t_tick: float = float(int(_g_us["tick"])) / f
		var t_sync: float = float(int(_g_us["sync"])) / f
		var t_draw: float = float(int(_g_us["draw"])) / f
		print("BENCH rig2 game detail, script us per frame for %d %s: owner's poll %.0f + bridge _process (sync and pose) %.0f + draw_weapons %.0f = %.0f (%.1f us per character)" % [
			n, where, t_tick, t_sync, t_draw, t_tick + t_sync + t_draw, (t_tick + t_sync + t_draw) / float(n)])
		if where == "standing out of view":
			for c: Node2D in _g_chars:
				c.global_position -= shift
			await _g_wait(G_WARMUP)
		elif _g_mode == "" and where == "attacking in view":
			await _g_wait(90)
	# wall time with one thing switched off at a time
	for c: Node2D in _g_chars:
		c.get("_rig2").set("auto_sync", false)
	var no_bridge: float = await _g_wall()
	for c: Node2D in _g_chars:
		c.get("_rig2").set("auto_sync", true)
		var old: Node = c.get("character_rig")
		old.process_mode = Node.PROCESS_MODE_DISABLED
	var no_old: float = await _g_wall()
	for c: Node2D in _g_chars:
		var old: Node = c.get("character_rig")
		old.process_mode = Node.PROCESS_MODE_INHERIT
	# everyone out of the viewport
	for c: Node2D in _g_chars:
		c.global_position += shift
	var away: float = await _g_wall()
	for c: Node2D in _g_chars:
		c.global_position -= shift
	print("BENCH rig2 game detail, wall ms/frame flag on: all %.2f | bridge sync off %.2f (so the bridge's sync and what it makes the engine do = %.2f) | old rig frozen %.2f (the hidden old rig = %.2f; it runs with the flag off too) | everyone out of view %.2f" % [
		base, no_bridge, base - no_bridge, no_old, base - no_old, away])
	# the bridge left in the tree but unknown to its owner and not processing: what
	# is left is what the extra nodes and the HIDDEN old rig cost the engine
	var kept: Array = []
	for c: Node2D in _g_chars:
		var b: Node = c.get("_rig2")
		kept.append(b)
		b.set_process(false)
		c.set("_rig2", null)
		c.set("_rig2_on", false)
	var inert: float = await _g_wall()
	for i: int in n:
		var c: Node2D = _g_chars[i]
		c.get("character_rig").set("visible", true)
		kept[i].set("visible", false)
	var inert_shown: float = await _g_wall()
	for i: int in n:
		var c: Node2D = _g_chars[i]
		c.get("character_rig").set("visible", false)
		kept[i].set("visible", true)
		c.set("_rig2", kept[i])
		c.set("_rig2_on", true)
		kept[i].set_process(true)
	print("BENCH rig2 game detail, wall ms/frame with the bridges inert (in the tree, no script of theirs runs): %.2f; the same with the old rig shown and the new one hidden: %.2f" % [inert, inert_shown])
	_g_idle_step()
	# building: the bridge alone
	var t0: int = Time.get_ticks_usec()
	for c: Node2D in _g_chars:
		var b: Node = Rig2Bridge.create(c)
		if b != null:
			b.free()
	var create_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(n)
	# rebuild_visuals with the flag on and the same race: the owner keeps its bridge
	t0 = Time.get_ticks_usec()
	for c: Node2D in _g_chars:
		c.call("_rig2_park")
		c.call("_rig2_attach")
	var refit_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0 / float(n)
	# and with no other character of the race left to keep its textures loaded
	var held: Dictionary = RigLibrary._tex_keep
	RigLibrary._tex_keep = {}
	var lone: Dictionary = {"race_id": "elf", "gender": "male", "equipment": {"torso": "leather_armor"}, "held": {"Main": "longsword"}}
	var cold: PackedFloat64Array = PackedFloat64Array()
	for pinned: bool in [false, false, true, true]:
		t0 = Time.get_ticks_usec()
		var b: Rig2Bridge = Rig2Bridge.create(lone)
		cold.append(float(Time.get_ticks_usec() - t0) / 1000.0)
		if b != null:
			b.free()
		if not pinned:
			RigLibrary._tex_keep = {}
	RigLibrary._tex_keep = held
	print("BENCH rig2 game detail, build: Rig2Bridge.create on a dressed character %.2f ms; the owner's park + attach on a rebuild of the same race (the bridge is kept) %.2f ms; a race nobody else in the scene has: %.1f ms the first time ever, %.1f with its textures let go, then %.1f and %.1f with RigLibrary.keep_textures" % [
		create_ms, refit_ms, cold[0], cold[1], cold[2], cold[3]])


func _g_process(delta: float) -> void:
	if _g_mode == "attack":
		_g_attack_all()
	elif _g_mode == "detail":
		if _g_detail_attack:
			_g_attack_all()
		var t: Array[int] = [0, 0, 0]
		for c: Node2D in _g_chars:
			var b: Node2D = c.get("_rig2")
			if b == null:
				continue
			var u0: int = Time.get_ticks_usec()
			b.call("poll", c)
			var u1: int = Time.get_ticks_usec()
			b.call("_process", delta)
			var u2: int = Time.get_ticks_usec()
			b.call("draw_weapons", c)
			var u3: int = Time.get_ticks_usec()
			t[0] += u1 - u0
			t[1] += u2 - u1
			t[2] += u3 - u2
		_g_us["tick"] = int(_g_us["tick"]) + t[0]
		_g_us["sync"] = int(_g_us["sync"]) + t[1]
		_g_us["draw"] = int(_g_us["draw"]) + t[2]
		_g_us["n"] = int(_g_us["n"]) + 1


## How far the idle clip moves anything between two poses Rig2Bridge.IDLE_LOD frames
## apart (the rate a standing character is posed at in the game): the largest move of
## either end of any posed frame, in world px, over the whole clip, per race here.
func _g_idle_step() -> void:
	var seen: Dictionary = {}
	var parts: PackedStringArray = PackedStringArray()
	var length: float = RigClips.length("idle")
	var steps: int = maxi(ceili(length * 60.0), 1)
	for c: Node2D in _g_chars:
		var b: Rig2Bridge = c.get("_rig2") as Rig2Bridge
		if b == null or b.rig() == null or seen.has(b.rig().race_id):
			continue
		var rig: RigCharacter = b.rig()
		seen[rig.race_id] = true
		var frames: Dictionary = rig.race_frames()
		var ends: Array = []      # [POSED index, point in node space]
		for fi: int in RigPose.POSED.size():
			if not frames.has(RigPose.POSED[fi]):
				continue
			var f: Dictionary = frames[RigPose.POSED[fi]]
			var o: Vector2 = RigFit._v(f["o"]) - rig.origin()
			ends.append([fi, o])
			ends.append([fi, o + RigFit._v(f["ax"]) * float(f.get("lx", 0.0))])
		var poses: Array = []
		for k: int in steps:
			poses.append(rig.fk_flat(RigClips.sample_flat("idle", float(k) / 60.0)))
		var worst: float = 0.0
		var worst1: float = 0.0
		for k: int in steps:
			var a: Array[Transform2D] = poses[k]
			var b3: Array[Transform2D] = poses[(k + Rig2Bridge.IDLE_LOD) % steps]
			var b1: Array[Transform2D] = poses[(k + 1) % steps]
			for e: Array in ends:
				var fi: int = e[0]
				var pt: Vector2 = e[1]
				worst = maxf(worst, (a[fi] * pt).distance_to(b3[fi] * pt))
				worst1 = maxf(worst1, (a[fi] * pt).distance_to(b1[fi] * pt))
		parts.append("%s %.3f (one frame: %.3f)" % [rig.race_id, worst * rig.world_scale(), worst1 * rig.world_scale()])
	print("BENCH rig2 game detail, idle posed every %d frames: the most any posed frame's end moves between two poses, world px: %s" % [
		Rig2Bridge.IDLE_LOD, ", ".join(parts)])


func _g_poses() -> int:
	var total: int = 0
	for c: Node2D in _g_chars:
		var b: Rig2Bridge = c.get("_rig2") as Rig2Bridge
		if b != null:
			total += b.animator().updates
	return total


func _g_unseen() -> int:
	var total: int = 0
	for c: Node2D in _g_chars:
		var b: Rig2Bridge = c.get("_rig2") as Rig2Bridge
		if b != null and not b.in_view():
			total += 1
	return total


func _g_rate(ok: bool, what: String) -> void:
	if not ok:
		_g_rate_fails += 1
		print("BENCH rig2 game FAIL: ", what)


## The rates the game poses at (Rig2Bridge.auto_lod), counted: poses applied per
## character per frame standing, attacking, out of view and back in view.
func _g_rates() -> void:
	const SPAN: int = 60
	var n: float = float(_g_chars.size())
	await _g_wait(G_WARMUP)
	var p0: int = _g_poses()
	var drift: float = 0.0
	for k: int in SPAN:
		await get_tree().process_frame
		drift = maxf(drift, _g_weapon_drift())
	var standing: float = float(_g_poses() - p0) / n / float(SPAN)
	_g_mode = "attack"
	await _g_wait(20)
	p0 = _g_poses()
	await _g_wait(SPAN)
	var attacking: float = float(_g_poses() - p0) / n / float(SPAN)
	_g_mode = ""
	await _g_wait(90)
	var shift: Vector2 = Vector2(50000, 50000)
	for c: Node2D in _g_chars:
		c.global_position += shift
	await _g_wait(10)
	var unseen: int = _g_unseen()
	p0 = _g_poses()
	await _g_wait(SPAN)
	var away: float = float(_g_poses() - p0) / n / float(SPAN)
	for c: Node2D in _g_chars:
		c.global_position -= shift
	p0 = _g_poses()
	# one frame: the owner's poll sees the character back in view and the bridge poses
	# it in that same frame, before anything could draw it
	await _g_wait(1)
	var back_poses: int = _g_poses() - p0
	var still_unseen: int = _g_unseen()
	# standing and turning on the spot (to face a target): no pose is needed for it, the
	# bridge and the weapon picture turn with the character every frame
	await _g_wait(G_WARMUP)
	const TURN_FRAMES: int = 30
	p0 = _g_poses()
	var turn_drift: float = 0.0
	var turn_face: float = 0.0
	for k: int in TURN_FRAMES:
		for c: Node2D in _g_chars:
			c.rotation += 0.03
			c.set("target_rotation", c.rotation)
		await get_tree().process_frame
		turn_drift = maxf(turn_drift, _g_weapon_drift())
		for c: Node2D in _g_chars:
			var b: Node2D = c.get("_rig2")
			turn_face = maxf(turn_face, absf(angle_difference(b.global_rotation, c.global_rotation + Rig2Bridge.FACING_OFFSET)))
	var turning: float = float(_g_poses() - p0) / n / float(TURN_FRAMES)
	for c: Node2D in _g_chars:
		c.rotation = 0.0
		c.set("target_rotation", 0.0)
	print("BENCH rig2 game rates, poses applied per character per frame: standing %.3f (1 / %d = %.3f), attacking %.3f, out of view %.3f (%d of %d out of view); back in view %d of %d posed within 1 frame" % [
		standing, Rig2Bridge.IDLE_LOD, 1.0 / float(Rig2Bridge.IDLE_LOD), attacking, away, unseen, _g_chars.size(),
		_g_chars.size() - still_unseen, _g_chars.size()])
	print("BENCH rig2 game rates, standing and turning 0.03 rad a frame: %.3f poses per character per frame; the body is off the character's facing by at most %.6f rad and the weapon picture off the new rig's hand by at most %.3f world px on any frame" % [
		turning, turn_face, turn_drift])
	_g_rate(absf(turning - 1.0 / float(Rig2Bridge.IDLE_LOD)) < 0.05, "a character turning on the spot is still posed every %d-th frame (%.3f a frame)" % [Rig2Bridge.IDLE_LOD, turning])
	_g_rate(turn_face < 1e-4 and turn_drift < 0.02, "a turning character's body and weapon picture turn with it every frame (%.6f rad, %.3f px off)" % [turn_face, turn_drift])
	print("BENCH rig2 game rates, a standing character's weapon picture is off the new rig's hand by at most %.3f world px between frames" % drift)
	_g_rate(drift < 0.02, "a standing character's weapon picture stays on the new rig's hand every frame (%.3f px off)" % drift)
	_g_rate(absf(standing - 1.0 / float(Rig2Bridge.IDLE_LOD)) < 0.05, "a standing character is posed every %d-th frame (%.3f a frame)" % [Rig2Bridge.IDLE_LOD, standing])
	_g_rate(attacking > 0.6, "an attacking character is posed (nearly) every frame (%.3f)" % attacking)
	_g_rate(unseen == _g_chars.size() and away == 0.0, "a character out of view is not posed (%d out of view, %.3f poses a frame)" % [unseen, away])
	_g_rate(still_unseen == 0 and back_poses >= _g_chars.size(), "back in view, every character is posed again in the first frame (%d still out, %d poses)" % [
		still_unseen, back_poses])


## How far any main-hand weapon sprite is from where Rig2Bridge.draw_weapons would put
## it this instant (world px): 0 as long as it runs every frame (it must: the gameplay
## holder under the sprite moves with the old rig's idle).
func _g_weapon_drift() -> float:
	var worst: float = 0.0
	for c: Node2D in _g_chars:
		var b: Rig2Bridge = c.get("_rig2") as Rig2Bridge
		var w: Node2D = c.get("current_main_hand_item")
		var holder: Node2D = c.get("main_hand_holder")
		if b == null or w == null or holder == null or b._w_id[1] == 0:
			continue
		var spr: Node2D = w.get("sprite")
		var want: Transform2D = b.drawn_holder_xform("r", holder.global_scale) * w.transform * b._w_rest[1]
		worst = maxf(worst, spr.get_global_transform().origin.distance_to(want.origin))
	return worst
