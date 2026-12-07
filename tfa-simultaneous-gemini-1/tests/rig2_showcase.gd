extends Node2D
## Rig2 showcase: look at the NEW rig (Characters/rig2, Rigs/) in the engine.
##
## Open tests/rig2_showcase.tscn in the editor and press F6. Nothing here is
## gameplay: the game still draws characters with the old rig
## (RigCharacters/CharacterRig.gd). This scene only builds RigCharacter nodes in
## their bind pose (a T-pose facing south) at true game scale, so the art, the
## fit of worn items and the size of held weapons can be judged on screen.
## See docs/rig2_in_game_testing.md.
##
## Everything is discovered from disk: races and variants from Rigs/races, items
## from Rigs/items (grouped by their slot), so new packs show up with no edit here.
##
## Headless smoke run (builds every race, variant and outfit, then quits):
##   godot --headless --audio-driver Dummy --path . res://tests/rig2_showcase.tscn -- --smoke

const RACES_DIR: String = "res://Rigs/races"
const ITEMS_DIR: String = "res://Rigs/items"
const TILE: float = 64.0
## The reach ring uses MeleeReach.hand_reach_px (per race, races.json body.hand_reach)
## through a ReachProbe, so it matches the game; the pack -> race table comes from
## races.json body.rig_scene (the same link Rig2Bridge and tools/rigkit/hand_reach use).
const RACES_JSON: String = "res://data/races.json"
const CELL: Vector2 = Vector2(300.0, 270.0)
const CAST_COLUMNS: int = 9
const ZOOM_MIN: float = 0.2
const ZOOM_MAX: float = 8.0
const PAN_SPEED: float = 700.0
## Slot groups, in key order (keys 1 to 8). main_hand packs are "weapon".
const SLOTS: Array[String] = ["torso", "head", "feet", "hands", "back", "weapon", "legs", "off_hand"]
const SLOT_TITLES: Dictionary = {"torso": "Torso", "head": "Helm", "feet": "Boots", "hands": "Gloves",
	"back": "Back", "weapon": "Weapon", "legs": "Legs", "off_hand": "Off hand"}
## Whole outfits (key O). Ids that have no pack on disk are skipped.
const PRESETS: Array[Dictionary] = [
	{"name": "bare", "items": []},
	{"name": "peasant", "items": ["peasants_stained_shirt", "leather_boot"]},
	{"name": "noble", "items": ["nobles_blouse", "leather_boot", "red_cape"]},
	{"name": "traveller", "items": ["leather_armor", "leather_boot", "leather_glove", "adventurer_pack", "dark_hood", "dagger"]},
	{"name": "mage", "items": ["dark_robes", "dark_hood", "leather_boot", "spear"]},
	{"name": "soldier", "items": ["legionnaires_armor", "kettle_helm", "leather_boot", "leather_glove", "spear"]},
	{"name": "knight", "items": ["chain_shirt", "breastplate", "great_helm", "plate_gauntlet", "plate_sabaton", "longsword"]},
	{"name": "gilded", "items": ["breastplate", "golden_helm", "plate_gauntlet", "plate_sabaton", "red_cape", "longsword"]},
]
const GROUNDS: Array[Color] = [Color(0.37, 0.40, 0.34), Color(0.46, 0.44, 0.41), Color(0.17, 0.17, 0.19),
	Color(0.80, 0.80, 0.77)]
const FACINGS: Array[String] = ["south", "west", "north", "east"]
## key -> action; the buttons call the same actions.
const KEYS: Dictionary = {
	KEY_RIGHT: "race_next", KEY_LEFT: "race_prev", KEY_UP: "variant_prev", KEY_DOWN: "variant_next",
	KEY_V: "variant_next", KEY_O: "outfit", KEY_0: "strip", KEY_1: "slot_torso", KEY_2: "slot_head",
	KEY_3: "slot_feet", KEY_4: "slot_hands", KEY_5: "slot_back", KEY_6: "slot_weapon", KEY_7: "slot_legs",
	KEY_8: "slot_off_hand", KEY_C: "cast", KEY_TAB: "cast", KEY_R: "facing", KEY_M: "markers",
	KEY_G: "ground", KEY_Z: "zoom_reset", KEY_EQUAL: "zoom_in", KEY_KP_ADD: "zoom_in",
	KEY_MINUS: "zoom_out", KEY_KP_SUBTRACT: "zoom_out", KEY_F: "fit", KEY_H: "help",
}
const BUTTONS: Array[Array] = [
	["< Race", "race_prev"], ["Race >", "race_next"], ["Variant", "variant_next"], ["Outfit", "outfit"],
	["Torso", "slot_torso"], ["Helm", "slot_head"], ["Boots", "slot_feet"], ["Gloves", "slot_hands"],
	["Back", "slot_back"], ["Weapon", "slot_weapon"], ["Strip", "strip"], ["Facing", "facing"],
	["Markers", "markers"], ["Ground", "ground"], ["Zoom 1:1", "zoom_reset"], ["Fit", "fit"],
	["Cast / single", "cast"],
]
const HELP: String = "Left / Right: race    Up / Down or V: variant    O: outfit (Shift = back)    0: strip\n" \
	+ "1 torso   2 helm   3 boots   4 gloves   5 back   6 weapon   7 legs   8 off hand   (Shift = back)\n" \
	+ "C or Tab: whole cast / single    R: facing    M: grip and reach markers    G: ground tone\n" \
	+ "Wheel or + / -: zoom    Z: zoom 1:1 (game scale)    F: fit    W A S D or right-drag: pan    H: hide this"

var _races: Array[String] = []
var _variant_names: Array[String] = []          # every variant name any race has
var _choices: Dictionary = {}                   # slot -> Array[String]; "" = nothing, "a+b" = layered
var _pick: Dictionary = {}                      # slot -> int
var _race_i: int = 0
var _variant: String = "default"
var _preset_i: int = 0
var _preset_name: String = "bare"
var _cast: bool = false
var _facing: int = 0
var _markers: bool = false
var _ground_i: int = 0
var _refusals: Dictionary = {}                  # "item on race/variant: why" -> true (this build)
var _built: int = 0

var _font: SystemFont = null
var _world: Node2D = null
var _cam: Camera2D = null
var _status: Label = null
var _help: Label = null
var _dragging: bool = false
var _pack_reach: Dictionary = {}                # race pack -> races.json body.hand_reach (built once)
var _pack_reach_loaded: bool = false


## Stands in for a game character when asking MeleeReach.hand_reach_px: it reads a
## `hand_reach` property (ProceduralCharacter.hand_reach in the game); 0 = the race has
## none, so MeleeReach falls back to its HAND_REACH_PX.
class ReachProbe extends Node2D:
	var hand_reach: float = 0.0


## Draws where the game would put a held weapon: the gameplay grip point, the
## blade length Items.json gives it, and the melee reach ring. Game units.
class HoldMarkers extends Node2D:
	var hold: Vector2 = Vector2.ZERO
	var grip: Vector2 = Vector2.ZERO
	var tip: Vector2 = Vector2.ZERO
	var reach: float = 0.0
	var has_item: bool = false

	func _draw() -> void:
		if not has_item:
			return
		draw_arc(Vector2.ZERO, reach, 0.0, TAU, 96, Color(1.0, 0.85, 0.2, 0.55), 1.0, true)
		draw_line(grip, tip, Color(0.2, 0.9, 1.0, 0.9), 1.0, true)
		draw_circle(grip, 1.8, Color(0.2, 0.9, 1.0))
		draw_circle(hold, 1.8, Color(1.0, 0.3, 0.9))


func _ready() -> void:
	_font = SystemFont.new()
	_font.font_names = PackedStringArray(["Segoe UI", "Arial", "Helvetica", "sans-serif"])
	_scan_races()
	_scan_items()
	_world = Node2D.new()
	_world.name = "World"
	add_child(_world)
	_cam = Camera2D.new()
	_cam.name = "Camera"
	add_child(_cam)
	_cam.make_current()
	_build_ui()
	_apply_preset(0)
	_rebuild()
	if OS.get_cmdline_user_args().has("--smoke"):
		_smoke()


# ---------------------------------------------------------------- data

func _scan_races() -> void:
	var seen: Dictionary = {}
	var d: DirAccess = DirAccess.open(RACES_DIR)
	if d == null:
		push_error("rig2_showcase: cannot open %s" % RACES_DIR)
		return
	var names: PackedStringArray = d.get_directories()
	names.sort()
	for race: String in names:
		var vs: PackedStringArray = RigLibrary.variants(race)
		if vs.is_empty():
			continue
		_races.append(race)
		for v: String in vs:
			seen[v] = true
	_variant_names.append("default")
	var rest: Array = seen.keys()
	rest.sort()
	for v: Variant in rest:
		if str(v) != "default":
			_variant_names.append(str(v))
	var start: int = _races.find("orc")
	_race_i = maxi(start, 0)


func _scan_items() -> void:
	for slot: String in SLOTS:
		var none: Array[String] = [""]
		_choices[slot] = none
		_pick[slot] = 0
	var d: DirAccess = DirAccess.open(ITEMS_DIR)
	if d == null:
		push_error("rig2_showcase: cannot open %s" % ITEMS_DIR)
		return
	var names: PackedStringArray = d.get_directories()
	names.sort()
	for id: String in names:
		var item: Dictionary = RigLibrary.item(id)
		if item.is_empty():
			continue
		var slot: String = _slot_of(item)
		if not _choices.has(slot):
			continue
		var list: Array[String] = _choices[slot]
		list.append(id)
	# layered torso sets used by the presets (mail under plate)
	var torso: Array[String] = _choices["torso"]
	if torso.has("chain_shirt") and torso.has("breastplate"):
		torso.append("chain_shirt+breastplate")


func _slot_of(item: Dictionary) -> String:
	var slot: String = str(item.get("slot", ""))
	return "weapon" if slot == "main_hand" else slot


func _apply_preset(i: int) -> void:
	_preset_i = posmod(i, PRESETS.size())
	var preset: Dictionary = PRESETS[_preset_i]
	_preset_name = str(preset["name"])
	var by_slot: Dictionary = {}
	var ids: Array = preset["items"]
	for raw: Variant in ids:
		var id: String = str(raw)
		var item: Dictionary = RigLibrary.item(id)
		if item.is_empty():
			continue
		var slot: String = _slot_of(item)
		var have: String = str(by_slot.get(slot, ""))
		by_slot[slot] = id if have == "" else have + "+" + id
	for slot: String in SLOTS:
		var list: Array[String] = _choices[slot]
		var want: String = str(by_slot.get(slot, ""))
		var at: int = list.find(want)
		if at < 0 and want != "":
			list.append(want)
			at = list.size() - 1
		_pick[slot] = maxi(at, 0)


func _worn_ids() -> Array[String]:
	var out: Array[String] = []
	for slot: String in SLOTS:
		var list: Array[String] = _choices[slot]
		var choice: String = list[int(_pick[slot])]
		for id: String in choice.split("+", false):
			out.append(id)
	return out


func _variant_for(race: String) -> String:
	return _variant if RigLibrary.has_race(race, _variant) else "default"


# ---------------------------------------------------------------- building

func _rebuild() -> void:
	for child: Node in _world.get_children():
		_world.remove_child(child)
		child.queue_free()
	_refusals.clear()
	_built = 0
	if _races.is_empty():
		_refresh_status()
		return
	if _cast:
		for i: int in _races.size():
			var col: int = i % CAST_COLUMNS
			@warning_ignore("integer_division")
			var row: int = i / CAST_COLUMNS
			_spawn(_races[i], Vector2(float(col) * CELL.x, float(row) * CELL.y), i == _race_i)
	else:
		_spawn(_races[_race_i], Vector2.ZERO, false)
	_refresh_status()
	queue_redraw()


func _spawn(race: String, at: Vector2, highlight: bool) -> void:
	var v: String = _variant_for(race)
	var holder: Node2D = Node2D.new()
	holder.name = "%s_%s" % [race, v]
	holder.position = at
	_world.add_child(holder)
	var pose: Node2D = Node2D.new()             # carries the facing, like the game's body node
	pose.name = "Pose"
	pose.rotation = float(_facing) * PI * 0.5
	holder.add_child(pose)
	var rig: RigCharacter = RigCharacter.new()
	rig.name = "Rig"
	pose.add_child(rig)
	var ok: bool = RigLibrary.has_race(race, v) and rig.setup(race, v)
	var ws: float = 1.0
	var refused: int = 0
	if ok:
		_built += 1
		ws = rig.world_scale()
		rig.scale = Vector2(ws, ws)             # pack pixels -> game units: true game size
		for id: String in _worn_ids():
			var why: String = rig.cannot_wear(id)
			if why == "":
				var item: Dictionary = RigLibrary.item(id)
				if not ResourceLoader.exists("%s/%s" % [item["_dir"], item["art"]]):
					why = "art is not imported"
			if why != "" or not rig.wear(id):
				refused += 1
				_refusals["%s on %s/%s: %s" % [id, race, v, why if why != "" else "wear() refused"]] = true
		if _markers:
			_add_markers(pose, rig, ws)
	var label: Label = Label.new()
	var settings: LabelSettings = LabelSettings.new()
	settings.font = _font
	settings.font_size = 13 if _cast else 11
	settings.font_color = Color(1.0, 0.9, 0.5) if highlight else Color(1, 1, 1)
	settings.outline_size = 4
	settings.outline_color = Color(0, 0, 0, 0.85)
	label.label_settings = settings
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.text = _label_text(race, v, rig, ok, ws, refused)
	label.size = Vector2(CELL.x, 40.0)
	label.position = Vector2(-CELL.x * 0.5, CELL.y * 0.5 - 62.0)
	label.z_index = 50
	holder.add_child(label)


func _label_text(race: String, v: String, rig: RigCharacter, ok: bool, ws: float, refused: int) -> String:
	if not ok:
		return "%s / %s\nNO PACK" % [race, v]
	var text: String = "%s / %s" % [race, v]
	if refused > 0:
		text += "   (%d not worn)" % refused
	var data: Dictionary = RigLibrary.race(race, v)
	var size_arr: Array = data.get("size", [0, 0])
	var span: float = float(size_arr[0]) * ws
	text += "\npainting %d px wide in game (%.1f tiles), weapons x%.2f" % [roundi(span), span / TILE, rig.held_scale()]
	return text


func _add_markers(pose: Node2D, rig: RigCharacter, ws: float) -> void:
	var list: Array[String] = _choices["weapon"]
	var id: String = list[int(_pick["weapon"])]
	if id == "" or not rig.worn().has(id):
		return
	var hf: Dictionary = rig.held_frame(id, "r")
	if hf.is_empty():
		return
	var item: Dictionary = RigLibrary.item(id)
	var s: float = float(hf.get("scale", 1.0))
	var dir: Vector2 = Vector2.RIGHT.rotated(float(hf["rotation"]))
	var pos: Vector2 = hf["position"]
	var forward: float = float(item.get("total_length", 0.0)) * float(item.get("grip_position", 0.0))
	var m: HoldMarkers = HoldMarkers.new()
	m.name = "Markers"
	m.z_index = 60
	m.has_item = true
	m.hold = pos * ws
	m.grip = m.hold + dir * float(hf.get("hold_offset", 0.0))
	m.tip = m.grip + dir * forward * s
	m.reach = (_hand_reach_for(rig.race_id) + forward) * s
	pose.add_child(m)


## MeleeReach.hand_reach_px for a character drawn with race pack `pack`.
func _hand_reach_for(pack: String) -> float:
	if not _pack_reach_loaded:
		_pack_reach_loaded = true
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(RACES_JSON)) 			if FileAccess.file_exists(RACES_JSON) else null
		if parsed is Dictionary:
			var root: Dictionary = parsed
			var races: Array = root.get("races", [])
			for r: Variant in races:
				if not (r is Dictionary):
					continue
				var rd: Dictionary = r
				var body: Dictionary = rd.get("body", {})
				var scenes: Variant = body.get("rig_scene", "")
				var paths: Array = []
				if scenes is Dictionary:
					var by_gender: Dictionary = scenes
					paths = by_gender.values()
				else:
					paths = [scenes]
				for path: Variant in paths:
					var pk: String = Rig2Bridge._pack_of_scene(str(path))
					if pk != "" and not _pack_reach.has(pk):
						_pack_reach[pk] = float(body.get("hand_reach", 0.0))
	var probe: ReachProbe = ReachProbe.new()
	probe.hand_reach = float(_pack_reach.get(pack, 0.0))
	var v: float = MeleeReach.hand_reach_px(probe)
	probe.free()
	return v


# ---------------------------------------------------------------- view

func _draw() -> void:
	var ground: Color = GROUNDS[_ground_i]
	var lo: Vector2 = Vector2(-60.0 * TILE, -60.0 * TILE)
	var hi: Vector2 = Vector2(110.0 * TILE, 90.0 * TILE)
	draw_rect(Rect2(lo, hi - lo), ground)
	var line: Color = ground.lightened(0.10) if ground.v < 0.5 else ground.darkened(0.10)
	var x: float = lo.x
	while x <= hi.x:
		draw_line(Vector2(x, lo.y), Vector2(x, hi.y), line, 1.0)
		x += TILE
	var y: float = lo.y
	while y <= hi.y:
		draw_line(Vector2(lo.x, y), Vector2(hi.x, y), line, 1.0)
		y += TILE


func _set_zoom(z: float) -> void:
	var c: float = clampf(z, ZOOM_MIN, ZOOM_MAX)
	_cam.zoom = Vector2(c, c)
	_refresh_status()


func _fit() -> void:
	var view: Vector2 = get_viewport_rect().size
	if not _cast:
		_cam.position = Vector2.ZERO
		_set_zoom(1.0)
		return
	@warning_ignore("integer_division")
	var rows: int = (_races.size() + CAST_COLUMNS - 1) / CAST_COLUMNS
	var area: Vector2 = Vector2(float(CAST_COLUMNS) * CELL.x, float(rows) * CELL.y)
	_cam.position = area * 0.5 - CELL * 0.5 - Vector2(0.0, 70.0)
	_set_zoom(minf(view.x / area.x, (view.y - 150.0) / area.y))


func _process(delta: float) -> void:
	var move: Vector2 = Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_A):
		move.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D):
		move.x += 1.0
	if Input.is_physical_key_pressed(KEY_W):
		move.y -= 1.0
	if Input.is_physical_key_pressed(KEY_S):
		move.y += 1.0
	if move != Vector2.ZERO:
		_cam.position += move * PAN_SPEED * delta / _cam.zoom.x


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key: InputEventKey = event
		if key.pressed and not key.echo and KEYS.has(key.keycode):
			_act(str(KEYS[key.keycode]), -1 if key.shift_pressed else 1)
			get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_set_zoom(_cam.zoom.x * 1.1)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_set_zoom(_cam.zoom.x / 1.1)
		elif mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			_dragging = mb.pressed
	elif event is InputEventMouseMotion and _dragging:
		var mm: InputEventMouseMotion = event
		_cam.position -= mm.relative / _cam.zoom.x


## Every control goes through here. `step` is -1 with Shift held.
func _act(action: String, step: int = 1) -> void:
	if action.begins_with("slot_"):
		var slot: String = action.substr(5)
		var list: Array[String] = _choices[slot]
		_pick[slot] = posmod(int(_pick[slot]) + step, list.size())
		_preset_name = "custom"
		_rebuild()
		return
	match action:
		"race_next", "race_prev":
			if _races.is_empty():
				return
			_race_i = posmod(_race_i + (1 if action == "race_next" else -1), _races.size())
			_rebuild()
		"variant_next", "variant_prev":
			_cycle_variant(1 if action == "variant_next" else -1)
			_rebuild()
		"outfit":
			_apply_preset(_preset_i + step)
			_rebuild()
		"strip":
			_apply_preset(0)
			_rebuild()
		"cast":
			_cast = not _cast
			_rebuild()
			_fit()
		"facing":
			_facing = posmod(_facing + step, FACINGS.size())
			_rebuild()
		"markers":
			_markers = not _markers
			_rebuild()
		"ground":
			_ground_i = posmod(_ground_i + step, GROUNDS.size())
			queue_redraw()
			_refresh_status()
		"zoom_reset":
			_set_zoom(1.0)
		"zoom_in":
			_set_zoom(_cam.zoom.x * 1.25)
		"zoom_out":
			_set_zoom(_cam.zoom.x / 1.25)
		"fit":
			_fit()
		"help":
			_help.visible = not _help.visible


## Single view: the variants this race has. Cast view: every variant name any race
## has (a race without it shows its default).
func _cycle_variant(step: int) -> void:
	var names: Array[String] = []
	if _cast or _races.is_empty():
		names = _variant_names
	else:
		for v: String in RigLibrary.variants(_races[_race_i]):
			names.append(v)
		names.sort()
		if names.has("default"):
			names.erase("default")
			names.push_front("default")
	if names.is_empty():
		return
	var at: int = names.find(_variant)
	_variant = names[posmod(at + step, names.size())] if at >= 0 else names[0]


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	var layer: CanvasLayer = CanvasLayer.new()
	layer.name = "UI"
	add_child(layer)
	var root: Control = Control.new()
	root.name = "Root"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var theme: Theme = Theme.new()              # the project theme font is all-caps Cinzel
	theme.default_font = _font
	theme.default_font_size = 14
	root.theme = theme
	layer.add_child(root)

	var panel: PanelContainer = PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_TOP_WIDE)
	panel.self_modulate = Color(1, 1, 1, 0.9)
	root.add_child(panel)
	var box: VBoxContainer = VBoxContainer.new()
	panel.add_child(box)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_status)
	var row: HFlowContainer = HFlowContainer.new()
	box.add_child(row)
	for pair: Array in BUTTONS:
		var b: Button = Button.new()
		b.text = str(pair[0])
		b.focus_mode = Control.FOCUS_NONE       # the keyboard stays with the scene
		b.set_meta("sfx_silent", true)
		b.pressed.connect(_on_button.bind(str(pair[1])))
		row.add_child(b)

	_help = Label.new()
	_help.text = HELP
	_help.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_help.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_help.position += Vector2(10.0, -10.0)
	_help.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var hs: LabelSettings = LabelSettings.new()
	hs.font = _font
	hs.font_size = 13
	hs.outline_size = 4
	hs.outline_color = Color(0, 0, 0, 0.85)
	_help.label_settings = hs
	root.add_child(_help)


func _on_button(action: String) -> void:
	_act(action, -1 if Input.is_key_pressed(KEY_SHIFT) else 1)


func _refresh_status() -> void:
	if _status == null:
		return
	var parts: PackedStringArray = PackedStringArray()
	if _races.is_empty():
		_status.text = "No race packs found under %s" % RACES_DIR
		return
	if _cast:
		parts.append("CAST: %d of %d races built, variant '%s' where a race has it" % [_built, _races.size(), _variant])
	else:
		var race: String = _races[_race_i]
		parts.append("Race %d / %d: %s    variant: %s (has: %s)" % [_race_i + 1, _races.size(), race,
			_variant_for(race), ", ".join(RigLibrary.variants(race))])
	var wear: PackedStringArray = PackedStringArray()
	for slot: String in SLOTS:
		var list: Array[String] = _choices[slot]
		var choice: String = list[int(_pick[slot])]
		if choice != "":
			wear.append("%s: %s" % [str(SLOT_TITLES[slot]).to_lower(), choice.replace("+", " + ")])
	parts.append("outfit '%s': %s" % [_preset_name, ", ".join(wear) if not wear.is_empty() else "nothing"])
	var z: float = _cam.zoom.x if _cam != null else 1.0
	parts.append("facing %s    zoom %.2fx%s    bind pose (T-pose), not animated" % [FACINGS[_facing], z,
		" (game scale)" if is_equal_approx(z, 1.0) else ""])
	if _markers:
		parts.append("markers: pink = where the rig holds the item, cyan = the game's grip point and blade length (Items.json), yellow ring = melee reach")
	if not _refusals.is_empty():
		var keys: Array = _refusals.keys()
		var shown: PackedStringArray = PackedStringArray()
		for i: int in mini(keys.size(), 3):
			shown.append(str(keys[i]))
		var more: String = "" if keys.size() <= 3 else "  (+%d more)" % (keys.size() - 3)
		parts.append("NOT WORN: " + "; ".join(shown) + more)
	_status.text = "\n".join(parts)


# ---------------------------------------------------------------- headless smoke

## Builds every race and variant in every preset, each item alone, the whole cast in
## every preset and facing, with markers on, then quits. Exit code 1 if a pack failed
## to build. Items a race cannot wear (no legs, ...) are reported, not failures.
func _smoke() -> void:
	var built: int = 0
	var failed: PackedStringArray = PackedStringArray()
	var refusals: Dictionary = {}
	_markers = true
	_cast = false
	for i: int in _races.size():
		_race_i = i
		for v: String in RigLibrary.variants(_races[i]):
			_variant = v
			for p: int in PRESETS.size():
				_apply_preset(p)
				_rebuild()
				built += _built
				if _built != 1:
					failed.append("%s/%s" % [_races[i], v])
				refusals.merge(_refusals)
		await get_tree().process_frame
	_variant = "default"
	_apply_preset(0)
	for slot: String in SLOTS:
		var list: Array[String] = _choices[slot]
		for n: int in list.size():
			_act("slot_" + slot)
			refusals.merge(_refusals)
		await get_tree().process_frame
	_act("cast")
	for name_v: String in _variant_names:
		_variant = name_v
		for p: int in PRESETS.size():
			_apply_preset(p)
			_act("facing")
			built += _built
			if _built != _races.size():
				failed.append("cast %s preset %d: %d of %d" % [name_v, p, _built, _races.size()])
			refusals.merge(_refusals)
			await get_tree().process_frame
	for action: String in ["ground", "zoom_in", "zoom_out", "zoom_reset", "fit", "help", "markers", "cast",
			"race_next", "race_prev", "variant_next", "variant_prev", "outfit", "strip"]:
		_act(action)
		await get_tree().process_frame
	var reasons: Dictionary = {}
	for k: Variant in refusals.keys():
		var text: String = str(k)
		var reason: String = text.substr(text.find(": ") + 2)
		var item_id: String = text.substr(0, text.find(" on "))
		var key: String = "%s: %s" % [item_id, reason]
		reasons[key] = int(reasons.get(key, 0)) + 1
	print("rig2_showcase smoke: %d races, %d variant names, %d characters built, %d failed, %d item refusals" % [
		_races.size(), _variant_names.size(), built, failed.size(), refusals.size()])
	for f: String in failed:
		print("  FAILED %s" % f)
	var rk: Array = reasons.keys()
	rk.sort()
	for k: Variant in rk:
		print("  refused x%d  %s" % [int(reasons[k]), str(k)])
	get_tree().quit(1 if not failed.is_empty() or built == 0 else 0)
