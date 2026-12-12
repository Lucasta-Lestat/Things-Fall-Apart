# res://tests/rig_pack_key_test.gd
#
# races.json body.rig_pack (docs/design/rig_retirement_plan.md K1, Stage 0): the key
# that names a race's Rigs/races pack WITHOUT naming the old rig scene. It was added
# beside body.rig_scene; the rig2 readers (Rig2Bridge, tools/rigkit/hand_reach.py, the
# showcase) and the default-clothing gate (K2) read it; the old rig still reads
# rig_scene. Until the old rig is deleted (Stage 6) the two keys must say the same
# thing, or the flag would change WHICH body a character gets. This test pins that:
#
#   data     every race has both keys or neither, with the same genders; each rig_pack
#            is the folder of the matching rig_scene (res://RigCharacters/<pack>/...),
#            a pack RigLibrary can load, and the scene exists. 26 races, 52 packs, each
#            Rigs/races folder named exactly once.
#   game     a real ProceduralCharacter of every race x gender: RaceDatabase sets
#            rig_pack to the folder of rig_scene_path; Rig2Bridge.pack_id answers the
#            same for the character (rig_pack), for a host that has only the scene path
#            (the folder rule), and for a bare {race_id, gender} Dictionary (races.json);
#            a race with no rig has an empty rig_pack and no pack.
#   clothing TopDownCharacterDatabase._default_clothing_entry dresses exactly the biped
#            races that have rig_pack (the full template x race table is
#            tests/default_clothing_gate_test).
#
# Only data/races.json and the folder names under Rigs/races are read; Rigs/creatures
# and Rigs/skeletons are never opened.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig_pack_key_test.tscn
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const RACES_JSON: String = "res://data/races.json"
const PACKS_DIR: String = "res://Rigs/races"
const GENDERS: Array[String] = ["male", "female"]

var _failures: int = 0
var _checks: int = 0


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


## A host that has the old scene path and nothing else (the fake hosts of the rig2 tests).
class SceneOnlyHost extends RefCounted:
	var race_id: String = ""
	var gender: String = "male"
	var rig_scene_path: String = ""


static func _folder(scene_path: String) -> String:
	return scene_path.get_base_dir().get_file() if scene_path != "" else ""


## {gender: value} for a key that is a String (both genders) or a {male, female} Dictionary.
static func _by_gender(v: Variant) -> Dictionary:
	var out: Dictionary = {}
	if v is Dictionary:
		var d: Dictionary = v
		for g: Variant in d:
			if str(d[g]) != "":
				out[str(g)] = str(d[g])
	elif v != null and str(v) != "":
		for g: String in GENDERS:
			out[g] = str(v)
	return out


func _ready() -> void:
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(RACES_JSON))
	var rows: Array = (parsed as Dictionary).get("races", []) if parsed is Dictionary else []
	print("=== races.json body.rig_pack against body.rig_scene (%d races) ===" % rows.size())
	_check(rows.size() >= 30, "races.json is read (%d races)" % rows.size())

	# ---- data
	var named: Dictionary = {}       # pack -> "race/gender" that names it
	var rigged: Array = []           # [race id, gender, pack, scene]
	var unrigged: Array[String] = []
	var rigged_races: int = 0
	for r: Variant in rows:
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var rid: String = str(rd.get("id", ""))
		var body: Dictionary = rd.get("body", {})
		var scenes: Dictionary = _by_gender(body.get("rig_scene"))
		var packs: Dictionary = _by_gender(body.get("rig_pack"))
		_check(scenes.is_empty() == packs.is_empty(), "%s: rig_scene and rig_pack are both there or both absent (scene %s, pack %s)" % [rid, str(scenes), str(packs)])
		if packs.is_empty():
			unrigged.append(rid)
			continue
		rigged_races += 1
		var sk: Array = scenes.keys()
		var pk: Array = packs.keys()
		sk.sort()
		pk.sort()
		_check(sk == pk, "%s: rig_pack has the genders rig_scene has (%s / %s)" % [rid, str(pk), str(sk)])
		_check((body.get("rig_pack") is Dictionary) == (body.get("rig_scene") is Dictionary), "%s: rig_pack has the shape of rig_scene (String or {male, female})" % rid)
		for g: Variant in pk:
			var pack: String = str(packs[g])
			var scene: String = str(scenes.get(g, ""))
			_check(pack == _folder(scene), "%s/%s: rig_pack '%s' is the folder of rig_scene '%s'" % [rid, str(g), pack, scene])
			_check(RigLibrary.has_race(pack), "%s/%s: Rigs/races/%s is a pack" % [rid, str(g), pack])
			_check(ResourceLoader.exists(scene), "%s/%s: the old rig scene exists (%s)" % [rid, str(g), scene])
			if not named.has(pack):
				named[pack] = "%s/%s" % [rid, str(g)]
				rigged.append([rid, str(g), pack, scene])
			else:
				_check(false, "pack '%s' is named twice (%s and %s/%s)" % [pack, str(named[pack]), rid, str(g)])
	var folders: PackedStringArray = PackedStringArray()
	var dir: DirAccess = DirAccess.open(PACKS_DIR)
	if dir != null:
		folders = dir.get_directories()
	var orphans: PackedStringArray = PackedStringArray()
	for f: String in folders:
		if not named.has(f):
			orphans.append(f)
	_check(rigged_races == 26 and named.size() == 52, "26 races name 52 packs (%d races, %d packs)" % [rigged_races, named.size()])
	_check(orphans.is_empty(), "every Rigs/races folder is some race's rig_pack (%d folders; not named: %s)" % [folders.size(), ", ".join(orphans)])
	print("INFO %d rigged races, %d packs, %d Rigs/races folders; %d races with no rig: %s" % [rigged_races, named.size(), folders.size(), unrigged.size(), ", ".join(PackedStringArray(unrigged))])

	# ---- game: every race x gender on a real character
	var agree: int = 0
	for row: Array in rigged:
		var rid: String = str(row[0])
		var g: String = str(row[1])
		var pack: String = str(row[2])
		var c: ProceduralCharacter = CHAR_SCENE.instantiate()
		add_child(c)
		TopDownCharacterDatabase.build_character(c, "default_human", {"race": rid, "gender": g})
		var tag: String = "%s/%s" % [rid, g]
		var ok: bool = c.rig_pack == pack and c.rig_scene_path == str(row[3])
		_check(ok, "%s: RaceDatabase sets rig_pack '%s' (got '%s') beside rig_scene_path" % [tag, pack, c.rig_pack])
		var by_field: String = Rig2Bridge.pack_id(c)
		var host: SceneOnlyHost = SceneOnlyHost.new()
		host.race_id = rid
		host.gender = g
		host.rig_scene_path = c.rig_scene_path
		var by_scene: String = Rig2Bridge.pack_id(host)
		var by_data: String = Rig2Bridge.pack_id({"race_id": rid, "gender": g})
		_check(by_field == pack and by_scene == pack and by_data == pack, "%s: Rig2Bridge.pack_id is '%s' by rig_pack, by the scene folder and by races.json (%s / %s / %s)" % [
			tag, pack, by_field, by_scene, by_data])
		if ok and by_field == pack and by_scene == pack and by_data == pack:
			agree += 1
		c.queue_free()
		await get_tree().process_frame
	print("INFO %d of %d race x gender characters: rig_pack, the scene folder and races.json name the same pack" % [agree, rigged.size()])
	# a rigged race changed to an unrigged one loses the key again
	var ch: ProceduralCharacter = CHAR_SCENE.instantiate()
	add_child(ch)
	TopDownCharacterDatabase.build_character(ch, "default_human", {"race": "human", "gender": "female"})
	_check(ch.rig_pack == "human_female", "a human woman has rig_pack human_female ('%s')" % ch.rig_pack)
	for rid: String in unrigged:
		RaceDatabase.apply_race_to_character(ch, rid, {"gender": "male"})
		_check(ch.rig_pack == "" and ch.rig_scene_path == "", "%s (no rig): rig_pack and rig_scene_path are empty ('%s', '%s')" % [rid, ch.rig_pack, ch.rig_scene_path])
		_check(Rig2Bridge.pack_id(ch) == "", "%s (no rig): no rig2 pack for the character ('%s')" % [rid, Rig2Bridge.pack_id(ch)])
	ch.queue_free()

	# ---- clothing: the gate is "the race has rig_pack"
	var tpl: Dictionary = {"id": "rig_pack_key_probe"}
	var dressed_wrong: PackedStringArray = PackedStringArray()
	for r: Variant in rows:
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var rid: String = str(rd.get("id", ""))
		var body: Dictionary = rd.get("body", {})
		var has_pack: bool = not _by_gender(body.get("rig_pack")).is_empty()
		var biped: bool = str(body.get("body_type", "bipedal")) != "quadruped"
		var entry: Dictionary = TopDownCharacterDatabase._default_clothing_entry(tpl, "rig_pack_key_probe", {}, rid)
		if (not entry.is_empty()) != (has_pack and biped):
			dressed_wrong.append(rid)
	_check(dressed_wrong.is_empty(), "default clothing is given exactly to the biped races with rig_pack (%s)" % ", ".join(dressed_wrong))

	if _failures == 0:
		print("PASS rig_pack_key_test checks=%d" % _checks)
	else:
		print("FAIL rig_pack_key_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
