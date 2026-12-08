class_name RigLibrary
extends RefCounted
## Loads and caches the data under res://Rigs: the canonical skeleton, race
## packs (with variant inheritance) and item packs. Pure data, no nodes.

const ROOT: String = "res://Rigs"

static var _skeleton: Dictionary = {}
static var _races: Dictionary = {}
static var _items: Dictionary = {}
static var _item_ids: Dictionary = {}
static var _hand_sets: Dictionary = {}
static var _body_size: Dictionary = {}
static var _body_skins: Dictionary = {}
static var _garment_skins: Dictionary = {}
static var _fk_plans: Dictionary = {}
static var _ik_plans: Dictionary = {}       # pack folder -> RigPose.IkPlan
static var _hold_specs: Dictionary = {}     # pack folder|kind|item|held_scale -> RigPose.HoldSpec (or null)
static var _tex_keep: Dictionary = {}       # texture path -> Texture2D, oldest use first

## How many rig textures keep_textures holds on to at most.
const TEX_KEEP_MAX: int = 64

## Gameplay's race data. body.body_size_mod there is the one source of truth for how
## big a race's held weapons are drawn (see body_size_mod).
const RACES_JSON: String = "res://data/races.json"


static func _read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary:
		var d: Dictionary = parsed
		return d
	push_warning("RigLibrary: %s is not a JSON object" % path)
	return {}


static func skeleton() -> Dictionary:
	if _skeleton.is_empty():
		_skeleton = _read(ROOT + "/skeleton.json")
	return _skeleton


static func race_dir(race: String, variant: String = "default") -> String:
	return "%s/races/%s/%s" % [ROOT, race, variant]


static func has_race(race: String, variant: String = "default") -> bool:
	return FileAccess.file_exists(race_dir(race, variant) + "/race.json")


## Keys a pack measures from its OWN label map (mirror of core.DERIVED_KEYS).
## "anim" (joint-cap sizes and the labels hash the arm cut-outs in "parts" were made
## from, docs/design/rig2_animation.md 2.3) travels with "parts". "skinning" (the weight
## field and skin mesh of animated mode, docs/design/rig2_skinning.md 9.1) is baked from
## the label map too.
const DERIVED_KEYS: Array[String] = ["frames", "parts", "overlays", "notes", "size", "pinned", "auto_pinned", "face", "anim", "skinning"]


## A variant's data over its parent's (mirror of core.merge_variant). A re-skin (no
## "labels" of its own) takes every missing key and frame from the parent. A new
## build (own "labels") inherits identity and scale only: the DERIVED_KEYS are its
## own or absent, so a child whose camera hides the legs has no leg frames.
static func merge_variant(base: Dictionary, own: Dictionary) -> Dictionary:
	var merged: Dictionary = base.duplicate(true)
	var own_frames: Dictionary = own.get("frames", {})
	var frames: Dictionary = {}
	if own.has("labels"):
		for k: String in DERIVED_KEYS:
			merged.erase(k)
	else:
		var base_frames: Dictionary = merged.get("frames", {})
		frames = base_frames
	for k: String in own.keys():
		merged[k] = own[k]
	frames.merge(own_frames.duplicate(true), true)
	merged["frames"] = frames
	return merged


## A race pack. A variant holding only art inherits everything else from the
## variant named in "inherits"; "_dirs" lists the folders to look for files in.
static func race(race_id: String, variant: String = "default") -> Dictionary:
	var key: String = race_id + "/" + variant
	if _races.has(key):
		var cached: Dictionary = _races[key]
		return cached
	var dir: String = race_dir(race_id, variant)
	var data: Dictionary = _read(dir + "/race.json")
	if data.is_empty():
		return {}
	var dirs: Array[String] = [dir]
	if data.has("inherits"):
		var base: Dictionary = race(race_id, str(data["inherits"]))
		if base.is_empty():
			push_warning("RigLibrary: %s inherits a missing variant" % key)
			return {}
		var merged: Dictionary = merge_variant(base, data)
		var base_dirs: Array = base["_dirs"]
		for d: String in base_dirs:
			dirs.append(d)
		data = merged
	data["_dirs"] = dirs
	_races[key] = data
	return data


## Resolve a pack-relative file through the variant chain.
static func race_file(race_data: Dictionary, file_name: String) -> String:
	var dirs: Array = race_data["_dirs"]
	for d: String in dirs:
		var p: String = d + "/" + file_name
		if ResourceLoader.exists(p):
			return p
	return ""


static func variants(race_id: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var d: DirAccess = DirAccess.open("%s/races/%s" % [ROOT, race_id])
	if d != null:
		for sub: String in d.get_directories():
			if has_race(race_id, sub):
				out.append(sub)
	return out


static func item(item_id: String) -> Dictionary:
	if _items.has(item_id):
		var cached: Dictionary = _items[item_id]
		return cached
	var dir: String = "%s/items/%s" % [ROOT, item_id]
	var data: Dictionary = _read(dir + "/item.json")
	if not data.is_empty():
		data["_dir"] = dir
	_items[item_id] = data
	return data


## Rig item id for an Items.json id ("peasant's_stained_shirt" -> "peasants_stained_shirt").
## Each item pack lists the game ids it dresses in "item_ids"; an item pack whose
## folder name IS the game id needs no list.
static func item_for_game_id(game_id: String) -> String:
	if _item_ids.is_empty():
		var d: DirAccess = DirAccess.open(ROOT + "/items")
		if d != null:
			for sub: String in d.get_directories():
				var data: Dictionary = item(sub)
				if data.is_empty():
					continue
				_item_ids[sub] = sub
				var ids: Array = data.get("item_ids", [])
				for gid: Variant in ids:
					_item_ids[str(gid)] = sub
	return str(_item_ids.get(game_id, ""))


## Gameplay's body_size_mod for a races.json id (1.0 when the race or key is absent).
## The game scales the weapon holder by exactly this (ProceduralCharacter
## ._update_holder_scale) and melee reach by the same factor (MeleeReach.reach_px), so
## the rig reads it from data/races.json instead of keeping a copy. Mirrors
## core.body_size_mod.
static func body_size_mod(race_id: String) -> float:
	if _body_size.is_empty():
		var data: Dictionary = _read(RACES_JSON)
		var races: Array = data.get("races", [])
		for r: Variant in races:
			if r is Dictionary:
				var rd: Dictionary = r
				var body: Dictionary = rd.get("body", {})
				_body_size[str(rd.get("id", ""))] = float(body.get("body_size_mod", 1.0))
	return float(_body_size.get(race_id, 1.0))


static func clear_cache() -> void:
	_body_size = {}
	_skeleton = {}
	_races = {}
	_items = {}
	_item_ids = {}
	_hand_sets = {}
	_body_skins = {}
	_garment_skins = {}
	_fk_plans = {}
	_ik_plans = {}
	_hold_specs = {}
	_tex_keep = {}


## Hold on to the textures a built rig draws with (its direct Sprite2D / Polygon2D
## children), so they outlive it. ResourceLoader only caches a texture while something
## uses it: without this, the first character of a race to appear after the last one
## left loads every PNG of the pack again (measured headless: 27 ms a build instead of
## 6). The TEX_KEEP_MAX most recently used are kept; clear_cache() lets them all go.
static func keep_textures(rig: Node) -> void:
	if rig == null:
		return
	for child: Node in rig.get_children():
		var tex: Texture2D = null
		if child is Polygon2D:
			var poly: Polygon2D = child
			tex = poly.texture
		elif child is Sprite2D:
			var spr: Sprite2D = child
			tex = spr.texture
		if tex == null or tex.resource_path == "":
			continue
		var key: String = tex.resource_path
		if _tex_keep.has(key):
			_tex_keep.erase(key)      # back in at the end: most recently used
		_tex_keep[key] = tex
	while _tex_keep.size() > TEX_KEEP_MAX:
		_tex_keep.erase(_tex_keep.keys()[0])


## The body's skin mesh of a race pack for animated mode (RigSkin.body: vertices,
## weights and draw tiers), built once per pack folder. {} when the pack has no
## "skinning" block. Read only.
static func body_skin(race_data: Dictionary) -> Dictionary:
	var dirs: Array = race_data.get("_dirs", [])
	if dirs.is_empty():
		return RigSkin.body(race_data)
	var key: String = str(dirs[0])
	if not _body_skins.has(key):
		_body_skins[key] = RigSkin.body(race_data)
	var cached: Dictionary = _body_skins[key]
	return cached


## A torso garment's skin mesh on a race pack for animated mode (RigSkin.garment:
## subdivided, fitted, weighted, split into tiers), built once per pack folder and item.
## Every character of that pack wearing that item shares it. Read only.
static func garment_skin(race_data: Dictionary, item_id: String) -> Dictionary:
	var dirs: Array = race_data.get("_dirs", [])
	if dirs.is_empty():
		return RigSkin.garment(item(item_id), skeleton(), race_data)
	var key: String = str(dirs[0]) + "|" + item_id
	if not _garment_skins.has(key):
		_garment_skins[key] = RigSkin.garment(item(item_id), skeleton(), race_data)
	var cached: Dictionary = _garment_skins[key]
	return cached


## RigPose.fk's constants for a race pack (RigPose.fk_plan), read once per pack folder.
static func fk_plan(race_data: Dictionary) -> RigPose.FkPlan:
	var frames: Dictionary = race_data["frames"]
	var dirs: Array = race_data.get("_dirs", [])
	if dirs.is_empty():
		return RigPose.fk_plan(frames)
	var key: String = str(dirs[0])
	if not _fk_plans.has(key):
		_fk_plans[key] = RigPose.fk_plan(frames)
	var cached: RigPose.FkPlan = _fk_plans[key]
	return cached


## fk_plan for the character's own space (RigPose.fk_plan_shifted by the torso origin):
## what RigCharacter.pose_flat runs RigPose.fk_into on. Read once per pack folder.
static func fk_plan_node(race_data: Dictionary) -> RigPose.FkPlan:
	var frames: Dictionary = race_data["frames"]
	var torso: Dictionary = frames["torso"]
	var origin: Vector2 = RigPose.frame_origin(torso)
	var dirs: Array = race_data.get("_dirs", [])
	if dirs.is_empty():
		return RigPose.fk_plan_shifted(RigPose.fk_plan(frames), origin)
	var key: String = str(dirs[0]) + "#node"
	if not _fk_plans.has(key):
		_fk_plans[key] = RigPose.fk_plan_shifted(fk_plan(race_data), origin)
	var cached: RigPose.FkPlan = _fk_plans[key]
	return cached


## RigPose.ik_plan of a race pack (PACK space): the foreshortened arm solve's constants
## for the second hand (RigPose.second_hand_flat). Read once per pack folder.
static func ik_plan(race_data: Dictionary) -> RigPose.IkPlan:
	var frames: Dictionary = race_data["frames"]
	var dirs: Array = race_data.get("_dirs", [])
	if dirs.is_empty():
		return RigPose.ik_plan(frames)
	var key: String = str(dirs[0])
	if not _ik_plans.has(key):
		_ik_plans[key] = RigPose.ik_plan(frames)
	var cached: RigPose.IkPlan = _ik_plans[key]
	return cached


## The cache behind RigCharacter.two_hand_spec / bow_spec: `key` is the pack folder,
## the kind, the item and the held scale. has_hold_spec first (a cached null is "none").
static func has_hold_spec(key: String) -> bool:
	return _hold_specs.has(key)


static func hold_spec(key: String) -> RigPose.HoldSpec:
	var h: RigPose.HoldSpec = _hold_specs.get(key)
	return h


static func store_hold_spec(key: String, spec: RigPose.HoldSpec) -> void:
	_hold_specs[key] = spec


## A hand set (Rigs/hands/<name>/hand.json): the shared fist every race closes its
## hand into. Empty when it is not installed.
static func hand_set(set_name: String = "humanoid") -> Dictionary:
	if _hand_sets.has(set_name):
		var cached: Dictionary = _hand_sets[set_name]
		return cached
	var dir: String = "%s/hands/%s" % [ROOT, set_name]
	var data: Dictionary = _read(dir + "/hand.json")
	if not data.is_empty():
		data["_dir"] = dir
	_hand_sets[set_name] = data
	return data


static func race_hand_set(race_data: Dictionary) -> Dictionary:
	var hands: Dictionary = skeleton().get("hands", {})
	return hand_set(str(race_data.get("hand_set", hands.get("default_set", "humanoid"))))
