# res://tests/rig2_capture.gd
#
# Engine pictures of the new rig (docs/design/rig2_animation.md 11; package M1-I).
# Everything is drawn into a SubViewport and saved as PNG; the window itself is a
# 64x64 borderless, unfocusable square parked off-screen, the master audio bus is
# muted, and the run quits by itself (hard timeout HARD_TIMEOUT_S, exit code 3).
#
# A REAL RENDERER IS NEEDED, so the capture run is NOT headless. Run it once, on
# purpose (one small off-screen window exists for a few seconds, no sound):
#
#   Godot_v4.6-stable_win64_console.exe --audio-driver Dummy --windowed --resolution 64x64 --position -20000,-20000 --path . res://tests/rig2_capture.tscn
#
# RIG MODE (default). One sheet per race x outfit:
#   races    human, orc, dwarf_male, half_elf_female, mephistkin_female
#   outfits  shirt (peasants_stained_shirt), robes (dark_robes), breastplate
#   columns  rest, walk a, walk b, swing windup, swing hit, swing end, thrust hit
#   rows     skin_mode "bones" (top) and "cpu" (bottom), side by side for comparing
# RigCharacter nodes posed straight from Rigs/clips at the clip marks; a longsword
# (swings) or spear (thrust) pack is put in the right hand where the race can hold
# it. Files: <out>/rig_<race>_<outfit>.png.
#
# GAME MODE (`-- --game`). Loads the real game scene with the rig2 flag forced on
# and character creation skipped, lets it run GAME_SECONDS, and saves two frames of
# the game world through a SubViewport that shares the game's World2D with its own
# camera on a rig2 character: <out>/game_0.png, game_1.png. The game's CanvasLayer
# UI is not in those frames. It also prints how many characters drew the new rig
# and which fell back, with the item that caused it.
#
# OUTPUT. `-- --out=<folder>`; default res://tools/rigkit/out/anim/engine/.
#
# DRY RUN (`-- --dry`, headless is fine): walks the same code, builds the same
# characters (or boots the same game), saves nothing, and prints
# `PASS rig2_capture dry checks=<n>`:
#
#   ... --headless --audio-driver Dummy --path . res://tests/rig2_capture.tscn -- --dry
#   ... --headless --audio-driver Dummy --path . res://tests/rig2_capture.tscn -- --game --dry
extends Node

const HARD_TIMEOUT_S: float = 90.0
const GAME_SCENE: String = "res://game.tscn"
const GAME_SECONDS: float = 3.0
const GAME_SHOT_SIZE: Vector2i = Vector2i(1280, 720)
const GAME_ZOOM: float = 2.0
const DEFAULT_OUT: String = "res://tools/rigkit/out/anim/engine"
const RACES: Array[String] = ["human", "orc", "dwarf_male", "half_elf_female", "mephistkin_female"]
## [label, rig item ids]
const OUTFITS: Array = [
	["shirt", ["peasants_stained_shirt"]],
	["robes", ["dark_robes"]],
	["breastplate", ["breastplate"]],
]
## [label, clip ("" = the rest pose), time (a number, or the name of a clip mark), held item]
const POSES: Array = [
	["rest", "", 0.0, ""],
	["walk a", "walk", 0.2, ""],
	["walk b", "walk", 0.6, ""],
	["swing windup", "swing_right", "windup_end", "longsword"],
	["swing hit", "swing_right", "hit", "longsword"],
	["swing end", "swing_right", "strike_end", "longsword"],
	["thrust hit", "thrust", "hit", "spear"],
]
const MODES: Array[String] = ["bones", "cpu"]
const CELL: Vector2 = Vector2(240, 250)
const MARGIN: Vector2 = Vector2(70, 34)
const ZOOM: float = 2.5
const GROUND: Color = Color(0.36, 0.40, 0.33)

## true on the helper that outlives the scene change in game mode
var game_helper: bool = false
var dry: bool = false
var out_dir: String = ""

var _checks: int = 0
var _failures: int = 0
var _saved: int = 0
var _t0: int = 0
var _done: bool = false


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


static func _arg(args: PackedStringArray, key: String) -> String:
	for a: String in args:
		if a.begins_with(key + "="):
			return a.substr(key.length() + 1)
	return ""


## 64x64, borderless, never focused, off-screen. The command line asks for the same
## (--resolution / --position) so the window is never anywhere else, even for a frame.
func _park_window() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var w: Window = get_window()
	w.mode = Window.MODE_WINDOWED
	w.borderless = true
	w.unfocusable = true
	w.always_on_top = false
	w.size = Vector2i(64, 64)
	w.position = Vector2i(-20000, -20000)
	w.title = "rig2_capture"


func _mute() -> void:
	for i: int in AudioServer.bus_count:
		AudioServer.set_bus_mute(i, true)


func _process(_delta: float) -> void:
	# the hard timeout, on the wall clock: nothing a stuck scene does can stop it
	if not _done and float(Time.get_ticks_msec() - _t0) / 1000.0 > HARD_TIMEOUT_S:
		_done = true
		print("FAIL rig2_capture hard timeout after %.0f s" % HARD_TIMEOUT_S)
		get_tree().quit(3)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_t0 = Time.get_ticks_msec()
	if game_helper:
		_game_run()
		return
	_park_window()
	_mute()
	var args: PackedStringArray = OS.get_cmdline_user_args()
	dry = args.has("--dry")
	out_dir = _arg(args, "--out")
	if out_dir == "":
		out_dir = ProjectSettings.globalize_path(DEFAULT_OUT)
	if not dry and DisplayServer.get_name() == "headless":
		print("FAIL rig2_capture: headless cannot render. Add `-- --dry` to walk the code, or run without --headless (see the header for the exact command).")
		_done = true
		get_tree().quit(2)
		return
	if not dry:
		DirAccess.make_dir_recursive_absolute(out_dir)
	if args.has("--game"):
		_game_start()
	else:
		await _rig_run()


func _finish(what: String) -> void:
	_done = true
	if _failures == 0:
		if dry:
			print("PASS rig2_capture dry checks=%d (%s; nothing saved)" % [_checks, what])
		else:
			print("PASS rig2_capture checks=%d saved=%d into %s (%s)" % [_checks, _saved, out_dir, what])
	else:
		print("FAIL rig2_capture failures=%d checks=%d (%s)" % [_failures, _checks, what])
	get_tree().quit(1 if _failures > 0 else 0)


func _save(sv: SubViewport, file_name: String) -> void:
	if dry:
		return
	await RenderingServer.frame_post_draw
	var img: Image = sv.get_texture().get_image()
	var path: String = out_dir.path_join(file_name)
	var err: int = img.save_png(path)
	_check(err == OK, "save %s (error %d)" % [path, err])
	if err == OK:
		_saved += 1
		print("INFO saved %s (%dx%d)" % [path, img.get_width(), img.get_height()])


# ------------------------------------------------------------------- rig mode

func _label(text: String, at: Vector2, width: float, centered: bool) -> Label:
	var l: Label = Label.new()
	var settings: LabelSettings = LabelSettings.new()
	settings.font = SystemFont.new()
	settings.font_size = 14
	settings.font_color = Color(1, 1, 1)
	settings.outline_size = 4
	settings.outline_color = Color(0, 0, 0, 0.85)
	l.label_settings = settings
	l.text = text
	l.position = at
	l.size = Vector2(width, 20)
	if centered:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


static func _pose_time(clip: String, t: Variant) -> float:
	if t is String:
		var marks: Dictionary = RigClips.marks(clip)
		return float(marks.get(str(t), 0.0))
	return float(t)


## One posed character. Returns the RigCharacter, or null when the race has no pack.
func _figure(parent: Node2D, race: String, items: Array, pose: Array, mode: String, at: Vector2, label: String) -> RigCharacter:
	RigCharacter.skin_mode = mode
	var rig: RigCharacter = RigCharacter.new()
	rig.name = "Rig"
	rig.set_animated(true)
	var ok: bool = RigLibrary.has_race(race) and rig.setup(race)
	RigCharacter.skin_mode = "bones"
	_check(ok, "%s: the race pack builds (%s)" % [label, mode])
	if not ok:
		rig.free()
		return null
	parent.add_child(rig)
	rig.position = at
	rig.scale = Vector2.ONE * rig.world_scale() * ZOOM
	for id: Variant in items:
		var why: String = rig.cannot_wear(str(id))
		_check(why == "" and rig.wear(str(id)), "%s: wears %s (%s)" % [label, str(id), why])
	var held: String = str(pose[3])
	if held != "":
		rig.set_hand_pose("r", "grip")
		# a held pack the race cannot use is only reported: the pose is the subject
		if rig.cannot_wear(held) == "" and rig.wear(held):
			pass
		else:
			print("INFO %s: %s not drawn in the hand (%s)" % [label, held, rig.cannot_wear(held)])
	var clip: String = str(pose[1])
	if clip == "":
		rig.pose_flat(RigPose.flat_of(RigClips.rest()))
	else:
		_check(RigClips.has(clip), "%s: clip %s exists" % [label, clip])
		rig.pose_flat(RigClips.sample_flat(clip, _pose_time(clip, pose[2])))
	return rig


func _rig_run() -> void:
	var size: Vector2i = Vector2i(int(MARGIN.x + CELL.x * float(POSES.size())), int(MARGIN.y + CELL.y * float(MODES.size())))
	var sv: SubViewport = SubViewport.new()
	sv.size = size
	sv.disable_3d = true
	sv.transparent_bg = false
	sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(sv)
	var bg: ColorRect = ColorRect.new()
	bg.color = GROUND
	bg.size = Vector2(size)
	bg.z_index = -100
	sv.add_child(bg)
	var built: int = 0
	for race: String in RACES:
		for outfit: Array in OUTFITS:
			var sheet: Node2D = Node2D.new()
			sheet.name = "Sheet"
			sv.add_child(sheet)
			var items: Array = outfit[1]
			sheet.add_child(_label("%s / %s" % [race, str(outfit[0])], Vector2(6, 2), 400.0, false))
			for m: int in MODES.size():
				sheet.add_child(_label(MODES[m], Vector2(6, MARGIN.y + CELL.y * (float(m) + 0.5)), MARGIN.x, false))
				for p: int in POSES.size():
					var pose: Array = POSES[p]
					var cell: Vector2 = MARGIN + Vector2(CELL.x * float(p), CELL.y * float(m))
					if m == 0:
						sheet.add_child(_label(str(pose[0]), Vector2(cell.x, 16), CELL.x, true))
					var tag: String = "%s/%s/%s/%s" % [race, str(outfit[0]), str(pose[0]), MODES[m]]
					var rig: RigCharacter = _figure(sheet, race, items, pose, MODES[m], cell + CELL * Vector2(0.5, 0.42), tag)
					if rig != null:
						built += 1
			await get_tree().process_frame
			await get_tree().process_frame
			await _save(sv, "rig_%s_%s.png" % [race, str(outfit[0])])
			sv.remove_child(sheet)
			sheet.queue_free()
			await get_tree().process_frame
	var want: int = RACES.size() * OUTFITS.size() * POSES.size() * MODES.size()
	_check(built == want, "all %d figures built (got %d)" % [want, built])
	if not dry:
		_check(_saved == RACES.size() * OUTFITS.size(), "%d sheets saved (got %d)" % [RACES.size() * OUTFITS.size(), _saved])
	_finish("rig mode: %d figures on %d sheets" % [built, RACES.size() * OUTFITS.size()])


# ------------------------------------------------------------------ game mode

func _game_start() -> void:
	# The game expects to BE the current scene, so it cannot live inside a
	# SubViewport. A helper on the root survives the scene change and films the
	# game's World2D through its own SubViewport and camera.
	Rig2Bridge.force_enabled = true
	# filmed through a second viewport: the main camera must not cull the subject
	Rig2Bridge.view_cull = false
	Globals.skip_character_creation = true
	var helper: Node = (get_script() as GDScript).new()
	helper.set("game_helper", true)
	helper.set("dry", dry)
	helper.set("out_dir", out_dir)
	helper.name = "Rig2CaptureHelper"
	get_tree().root.add_child.call_deferred(helper)
	_done = true              # the helper carries the timeout from here
	get_tree().change_scene_to_file.call_deferred(GAME_SCENE)


func _game_characters() -> Array:
	var scene: Node = get_tree().current_scene
	if scene == null or not ("characters_in_scene" in scene):
		return []
	var out: Array = []
	var list: Array = scene.get("characters_in_scene")
	for c: Variant in list:
		if c is ProceduralCharacter and is_instance_valid(c):
			out.append(c)
	return out


func _game_run() -> void:
	_park_window()
	_mute()
	# wait for the game scene and its first characters (the hard timeout covers a hang)
	var waited: int = 0
	while _game_characters().is_empty() and waited < 1800:
		await get_tree().process_frame
		waited += 1
	var chars: Array = _game_characters()
	_check(not chars.is_empty(), "the game scene loaded and spawned characters")
	if chars.is_empty():
		_finish("game mode: no characters after %d frames" % waited)
		return
	_mute()
	var sv: SubViewport = null
	var cam: Camera2D = null
	if not dry:
		sv = SubViewport.new()
		sv.size = GAME_SHOT_SIZE
		sv.disable_3d = true
		sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		sv.world_2d = get_tree().root.world_2d
		add_child(sv)
		cam = Camera2D.new()
		cam.zoom = Vector2.ONE * GAME_ZOOM
		sv.add_child(cam)
		cam.make_current()
	var start: int = Time.get_ticks_msec()
	var shots: int = 0
	while float(Time.get_ticks_msec() - start) / 1000.0 < GAME_SECONDS:
		await get_tree().process_frame
		var subject: ProceduralCharacter = _game_subject()
		if cam != null and subject != null:
			cam.global_position = subject.global_position
		var elapsed: float = float(Time.get_ticks_msec() - start) / 1000.0
		if shots == 0 and elapsed >= GAME_SECONDS * 0.6:
			await _save(sv, "game_0.png")
			shots = 1
	await _save(sv, "game_1.png")
	# what the flag did, in words
	chars = _game_characters()
	var on: int = 0
	var fallback: int = 0
	var none: int = 0
	for c: ProceduralCharacter in chars:
		if c._rig2 == null:
			none += 1
			print("INFO old rig (no rig2 pack or no rig at all): %s race=%s pack=%s scene=%s" % [c.Name, c.race_id, c.rig_pack, c.rig_scene_path])
		elif c._rig2_on:
			on += 1
		else:
			fallback += 1
			print("INFO fell back to the old rig: %s race=%s cannot draw %s" % [c.Name, c.race_id, str(c._rig2.unsupported())])
	print("INFO game mode: %d characters, %d on the new rig, %d fell back (an item with no pack), %d without a bridge" % [
		chars.size(), on, fallback, none])
	_check(on + fallback > 0, "at least one character got a rig2 bridge")
	Rig2Bridge.force_enabled = false
	_finish("game mode: %d characters, %d on the new rig" % [chars.size(), on])


func _game_subject() -> ProceduralCharacter:
	var first: ProceduralCharacter = null
	for c: ProceduralCharacter in _game_characters():
		if first == null:
			first = c
		if c._rig2_on and c.is_alive():
			return c
	return first
