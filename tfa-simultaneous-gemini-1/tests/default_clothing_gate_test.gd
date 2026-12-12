# res://tests/default_clothing_gate_test.gd
#
# Who gets default clothing (docs/design/rig_retirement_plan.md K2, Stage 0).
#
# TopDownCharacterDatabase._default_clothing_entry decides, for spawn
# (_ensure_clothed) and for NPC restore (clothe_if_bare), whether a character
# with no torso item is given one and which. The gate is "the race has a rig":
# keyed on races.json body.rig_scene until Stage 0, on body.rig_pack since.
# This test asks the function for EVERY template x EVERY race and compares the
# answers with a stored dump, so re-keying the gate (or any later change to it)
# cannot dress or undress anybody unnoticed.
#
#   one line per template:  <template> | <faction> | <race>=<item id or -> ...
#
# The stored dump (tests/fixtures/default_clothing_gate.txt) was recorded at
# HEAD 12951479, BEFORE the gate was re-keyed. Re-record (`-- --record-golden`)
# only for a change that means to alter who is dressed: a new template, race or
# faction, a new default_clothing list. Say so in the commit.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/default_clothing_gate_test.tscn
extends Node

const Golden := preload("res://tests/support/golden_lines.gd")
const FIXTURE: String = "res://tests/fixtures/default_clothing_gate.txt"
const RACES_JSON: String = "res://data/races.json"

var _failures: int = 0
var _checks: int = 0


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


func _race_rows() -> Array:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(RACES_JSON))
	if parsed is Dictionary:
		var root: Dictionary = parsed
		var rows: Array = root.get("races", [])
		return rows
	return []


static func _has_value(v: Variant) -> bool:
	if v == null:
		return false
	if v is String:
		return not str(v).is_empty()
	if v is Dictionary:
		var d: Dictionary = v
		return not d.is_empty()
	return false


func _ready() -> void:
	await get_tree().process_frame
	var race_ids: Array[String] = []
	var rigged: Dictionary = {}      # race id -> the race has a rig (either key)
	for r: Variant in _race_rows():
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var rid: String = str(rd.get("id", ""))
		if rid == "":
			continue
		race_ids.append(rid)
		var body: Dictionary = rd.get("body", {})
		rigged[rid] = _has_value(body.get("rig_scene")) or _has_value(body.get("rig_pack"))
	race_ids.sort()
	var template_ids: Array[String] = []
	for tid: Variant in TopDownCharacterDatabase.get_all_template_ids():
		template_ids.append(str(tid))
	template_ids.sort()
	print("=== default clothing gate: %d templates x %d races ===" % [template_ids.size(), race_ids.size()])
	_check(template_ids.size() >= 50 and race_ids.size() >= 30, "the data is loaded (%d templates, %d races)" % [template_ids.size(), race_ids.size()])

	var lines: PackedStringArray = PackedStringArray()
	var dressed: Dictionary = {}     # race id -> templates that would dress it
	var wrong: PackedStringArray = PackedStringArray()
	for tid: String in template_ids:
		var tpl: Dictionary = TopDownCharacterDatabase.get_template(tid)
		var faction_id: String = str(tpl.get("faction", "neutral"))
		var fac: Dictionary = FactionDatabase.get_faction_data(faction_id) if FactionDatabase.has_faction(faction_id) else {}
		var cells: PackedStringArray = PackedStringArray()
		for rid: String in race_ids:
			var entry: Dictionary = TopDownCharacterDatabase._default_clothing_entry(tpl, tid, fac, rid)
			var item_id: String = str(entry.get("id", "-")) if not entry.is_empty() else "-"
			cells.append("%s=%s" % [rid, item_id])
			if item_id != "-":
				dressed[rid] = int(dressed.get(rid, 0)) + 1
				if not bool(rigged.get(rid, false)):
					wrong.append("%s/%s" % [tid, rid])
				if str(entry.get("equip_slot", "")) != "Torso":
					wrong.append("%s/%s slot %s" % [tid, rid, str(entry.get("equip_slot", ""))])
		lines.append("%s | %s | %s" % [tid, faction_id, " ".join(cells)])
	# the rule itself, whatever the stored dump says
	_check(wrong.is_empty(), "only a race with a rig is ever given default clothing, and always a Torso item (%s)" % ", ".join(wrong.slice(0, 8)))
	var rigged_n: int = 0
	var never: PackedStringArray = PackedStringArray()
	for rid: String in race_ids:
		if bool(rigged.get(rid, false)):
			rigged_n += 1
			var body_type: String = str((RaceDatabase.get_race_data(rid).get("body", {}) as Dictionary).get("body_type", "bipedal"))
			if int(dressed.get(rid, 0)) == 0 and body_type != "quadruped":
				never.append(rid)
	_check(never.is_empty(), "every rigged biped race is dressed by at least one template (%s)" % ", ".join(never))
	print("INFO %d of %d races have a rig; %d races are dressed by some template" % [rigged_n, race_ids.size(), dressed.size()])

	var res: Dictionary = Golden.check(FIXTURE, lines, PackedStringArray([
		"default clothing gate: TopDownCharacterDatabase._default_clothing_entry for every template x race.",
		"Recorded by tests/default_clothing_gate_test.gd -- --record-golden. First recorded at HEAD 12951479,",
		"before the gate was re-keyed from body.rig_scene to body.rig_pack (rig_retirement_plan.md K2).",
		"Re-record only for a change that means to alter who is dressed, and say so in the commit.",
	]))
	print("INFO %s" % str(res["message"]))
	_check(bool(res["ok"]), "the answers are the stored ones")
	if _failures == 0:
		print("PASS default_clothing_gate_test checks=%d" % _checks)
	else:
		print("FAIL default_clothing_gate_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
