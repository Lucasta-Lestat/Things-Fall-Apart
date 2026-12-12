# res://tests/rig2_worn_item_sweep_test.gd
#
# Worn-item data sweep (docs/design/rig_retirement_plan.md Stage 0, decision G6): every
# item a character can WEAR must have a Rigs/items pack, or be named below as a known
# exception. Once the old rig is gone a packless worn item draws nothing at all, and
# this sweep is the only thing that notices. A HARD gate: exit code 1 on
#
#   - a worn item with no pack that is not in KNOWN_PACKLESS
#   - a KNOWN_PACKLESS entry that has a pack now, or is no longer an item (stale list)
#   - a KNOWN_PACKLESS item that became reachable from somewhere new (or stopped being)
#   - a pack filed under another slot than the item's (a helmet pack for boots)
#   - a worn item the bridge does not put in the slot it belongs to
#
# WHAT IS SWEPT. "Worn" = Items.json equip_slot Head, Torso, Back, Cape, Legs or Feet
# (TopDownCharacterDatabase.WEARABLE_SLOTS). A Cape is worn in the BACK slot on the
# character (ProceduralCharacter: "Cape": EquipmentSlot.BACK) and the new rig has one
# `back` slot for both, so Cape items are swept as back items. The whole catalogue is
# swept (anything in Items.json can end up on the player), and for each item the sweep
# says where the data can hand it out:
#
#   template:<id>          a template's explicit equipment list or extra_items
#   faction_roll:<id>      the "from_faction" loadout pool of a faction (the item
#                          passes its trait and tier filter in a slot the roll fills)
#   faction_default:<id>   a faction's default_clothing list
#   default_clothing       TopDownCharacterDatabase.DEFAULT_CLOTHING
#   data:<file>            any other data/*.json names the item by id or display name
#                          (map item spawns, containers, quest rewards, dialogue gifts,
#                          backgrounds, character creation: the "loot" side)
#
# The pack is resolved the way the game does it: Rig2Bridge.rig_item_id on the item's
# own data (its pack's "item_ids", then Rig2Bridge.ITEM_ALIASES), and then end to end
# through Rig2Bridge.describe on a dressed character.
#
# Not swept: held items (a packless weapon gets a generic fist hold; not a blocker),
# "Shoulders" (no rig draws that slot; listed as INFO) and the hands slot (no item row).
# Only data under res://data and the packs RigLibrary finds under Rigs/items are read:
# Rigs/creatures, Rigs/skeletons and tools/ are never opened.
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig2_worn_item_sweep_test.tscn
extends Node

const ITEMS_JSON: String = "res://data/Items.json"
const TEMPLATES_JSON: String = "res://data/TopDownCharacters.json"
const FACTIONS_JSON: String = "res://data/factions.json"
const DATA_DIR: String = "res://data"
## Items.json equip_slot -> the rig slot the item is drawn in.
const WORN_SLOTS: Dictionary = {"Head": "head", "Torso": "torso", "Back": "back", "Cape": "back", "Legs": "legs", "Feet": "feet"}
## equip_slot labels of wearables that no rig draws (INFO only).
const UNDRAWN_SLOTS: Array[String] = ["Shoulders", "Hands"]
## data/*.json files that are not "loot": the catalogue itself, the flat-icon table, and
## the two files swept by their own rules above.
const NOT_LOOT: Array[String] = ["Items.json", "equipment_shapes.json", "TopDownCharacters.json", "factions.json"]
## The worn items with NO pack today (rig_retirement_plan.md Appendix A), and every
## place the data can hand each one out. All five are in the catalogue only: no
## template, faction or other data file gives one to anybody. Stage 3 (G6) makes
## packs for steel_greaves, shadow_cloak and leather_backpack; the two legs items wait
## for a first legs pack. Take an item OUT of this list in the commit that lands its pack.
const KNOWN_PACKLESS: Dictionary = {
	"leather_backpack": [],
	"shadow_cloak": [],
	"steel_greaves": [],
	"leather_pants": [],
	"armored_leggings": [],
}

var _failures: int = 0
var _checks: int = 0


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


static func _json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))


static func _key(s: String) -> String:
	return s.to_lower().replace(" ", "_")


## Every item row of Items.json (a row has "equip_slot" or "display_name").
static func _item_rows(node: Variant, out: Array) -> void:
	if node is Dictionary:
		var d: Dictionary = node
		if d.has("id") and (d.has("equip_slot") or d.has("display_name")):
			out.append(d)
			return
		for v: Variant in d.values():
			_item_rows(v, out)
	elif node is Array:
		var a: Array = node
		for v: Variant in a:
			_item_rows(v, out)


## Every string in a JSON tree, keys included.
static func _strings(node: Variant, out: Dictionary) -> void:
	if node is String:
		out[_key(str(node))] = true
	elif node is Dictionary:
		var d: Dictionary = node
		for k: Variant in d:
			out[_key(str(k))] = true
			_strings(d[k], out)
	elif node is Array:
		var a: Array = node
		for v: Variant in a:
			_strings(v, out)


func _add(sources: Dictionary, item_key: String, source: String) -> void:
	if not sources.has(item_key):
		return
	var s: Dictionary = sources[item_key]
	s[source] = true


func _ready() -> void:
	await get_tree().process_frame
	# ---- the catalogue: every wearable row
	var rows: Array = []
	_item_rows(_json(ITEMS_JSON), rows)
	var worn: Dictionary = {}        # item key -> row
	var names: Dictionary = {}       # display-name key -> item key
	var undrawn: PackedStringArray = PackedStringArray()
	for r: Variant in rows:
		var row: Dictionary = r
		var slot: String = str(row.get("equip_slot", "")) if row.get("equip_slot") != null else ""
		var id: String = str(row.get("id", ""))
		if UNDRAWN_SLOTS.has(slot):
			undrawn.append("%s (%s)" % [id, slot])
		if not WORN_SLOTS.has(slot) or id == "":
			continue
		worn[_key(id)] = row
		var dn: Variant = row.get("display_name", row.get("name", ""))
		if dn != null and str(dn) != "":
			names[_key(str(dn))] = _key(id)
	print("=== rig2 worn-item sweep: %d item rows, %d worn ===" % [rows.size(), worn.size()])
	_check(worn.size() >= 20, "the catalogue has its wearables (%d)" % worn.size())
	for slot: String in TopDownCharacterDatabase.WEARABLE_SLOTS:
		_check(WORN_SLOTS.has(slot), "the sweep knows the game's wearable slot '%s'" % slot)
	var sources: Dictionary = {}     # item key -> {source: true}
	for k: String in worn:
		sources[k] = {}

	# ---- templates: explicit equipment and extra_items
	var troot: Variant = _json(TEMPLATES_JSON)
	var templates: Array = (troot as Dictionary).get("characters", []) if troot is Dictionary else []
	_check(templates.size() >= 50, "templates are read (%d)" % templates.size())
	var from_faction: Dictionary = {}    # faction id -> a template rolls its loadout from it
	for t: Variant in templates:
		if not (t is Dictionary):
			continue
		var tpl: Dictionary = t
		var tid: String = str(tpl.get("id", ""))
		var eq: Variant = tpl.get("equipment", [])
		if eq is String and str(eq) == "from_faction":
			from_faction[str(tpl.get("faction", ""))] = true
		elif eq is Array:
			var list: Array = eq
			for e: Variant in list:
				var eid: String = ""
				if e is Dictionary:
					var ed: Dictionary = e
					eid = str(ed.get("id", ""))
				else:
					eid = str(e)
				_add(sources, _key(eid), "template:" + tid)
				if names.has(_key(eid)):
					_add(sources, str(names[_key(eid)]), "template:" + tid)
		var extra: Variant = tpl.get("extra_items", [])
		var extra_ids: Array = []
		if extra is Dictionary:
			var xd: Dictionary = extra
			extra_ids = xd.keys()
		elif extra is Array:
			extra_ids = extra
		for x: Variant in extra_ids:
			_add(sources, _key(str(x)), "template:" + tid)

	# ---- factions: the loadout roll's pools and default clothing
	var froot: Variant = _json(FACTIONS_JSON)
	var factions: Array = (froot as Dictionary).get("factions", []) if froot is Dictionary else []
	_check(factions.size() >= 10, "factions are read (%d)" % factions.size())
	for f: Variant in factions:
		if not (f is Dictionary):
			continue
		var fac: Dictionary = f
		var fid: String = str(fac.get("id", ""))
		var traits: Dictionary = fac.get("equipment_traits", {})
		var required: Dictionary = traits.get("required", {})
		var forbidden: Dictionary = traits.get("forbidden", {})
		var tier: int = int(fac.get("tier", 0))
		for ename: Variant in ItemDatabase.equipment:
			var item: Dictionary = ItemDatabase.equipment[ename]
			if not TopDownCharacterDatabase._item_passes_trait_filter(item, required, forbidden):
				continue
			if tier > 0 and int(item.get("tier", 0)) > tier:
				continue
			var cat: String = str(TopDownCharacterDatabase._get_slot_category(item))
			if cat == "" or not TopDownCharacterDatabase.LOADOUT_SLOTS.has(cat):
				continue
			_add(sources, _key(str(item.get("id", ename))), "faction_roll:" + fid)
		var dc: Array = fac.get("default_clothing", [])
		for c: Variant in dc:
			_add(sources, _key(str(c)), "faction_default:" + fid)
	for c: String in TopDownCharacterDatabase.DEFAULT_CLOTHING:
		_add(sources, _key(c), "default_clothing")

	# ---- everything else under data/: map spawns, containers, quests, dialogue, ...
	var loot_files: PackedStringArray = PackedStringArray()
	var dir: DirAccess = DirAccess.open(DATA_DIR)
	if dir != null:
		for fname: String in dir.get_files():
			if fname.get_extension() == "json" and not NOT_LOOT.has(fname):
				loot_files.append(fname)
	loot_files.sort()
	_check(loot_files.has("Maps.json") and loot_files.has("Quests.json"), "the loot side is read (%d files)" % loot_files.size())
	for fname: String in loot_files:
		var strings: Dictionary = {}
		_strings(_json(DATA_DIR + "/" + fname), strings)
		for k: String in worn:
			if strings.has(k):
				_add(sources, k, "data:" + fname)
		for nk: String in names:
			if strings.has(nk) and nk != str(names[nk]):
				_add(sources, str(names[nk]), "data:" + fname)

	# ---- resolve every worn item
	var ids: Array = worn.keys()
	ids.sort()
	var packless: PackedStringArray = PackedStringArray()
	var with_pack: int = 0
	var handed_out: int = 0
	var capes: int = 0
	print("ROW %-26s %-6s %-5s %-24s %s" % ["item", "slot", "rig", "pack", "handed out by"])
	for k: Variant in ids:
		var key: String = str(k)
		var row: Dictionary = worn[key]
		var id: String = str(row.get("id", ""))
		var slot: String = str(row.get("equip_slot", ""))
		var rig_slot: String = str(WORN_SLOTS[slot])
		var data: Dictionary = ItemDatabase.get_item_data(id)
		_check(not data.is_empty(), "%s: ItemDatabase knows the item" % id)
		var pack: String = Rig2Bridge.rig_item_id(data if not data.is_empty() else row)
		var src: Dictionary = sources[key]
		var src_list: Array = src.keys()
		src_list.sort()
		if not src_list.is_empty():
			handed_out += 1
		if slot == "Cape":
			capes += 1
		print("ROW %-26s %-6s %-5s %-24s %s" % [id, slot, rig_slot, pack if pack != "" else "-- NONE --",
			", ".join(PackedStringArray(src_list)) if not src_list.is_empty() else "(catalogue only)"])
		# end to end: a character wearing it, as the bridge reads one
		var host: Dictionary = {"race_id": "human", "gender": "male", "equipment": {rig_slot: data if not data.is_empty() else row}}
		var desc: Dictionary = Rig2Bridge.describe(host)
		var wear: Dictionary = desc.get("wear", {})
		var missing: PackedStringArray = desc.get("missing", PackedStringArray())
		if pack == "":
			packless.append(id)
			_check(KNOWN_PACKLESS.has(id), "%s (%s) has NO Rigs/items pack and is not a known exception: it would draw nothing on the new rig%s" % [
				id, slot, (" (handed out by %s)" % ", ".join(PackedStringArray(src_list))) if not src_list.is_empty() else ""])
			_check(missing.has(id) and not wear.has(rig_slot), "%s: the bridge reports it as worn with no pack (missing=%s)" % [id, str(missing)])
			if KNOWN_PACKLESS.has(id):
				var want: Array = (KNOWN_PACKLESS[id] as Array).duplicate()
				want.sort()
				_check(want == src_list, "%s: a known packless item is handed out exactly where recorded (recorded %s, now %s)" % [id, str(want), str(src_list)])
			continue
		with_pack += 1
		_check(not KNOWN_PACKLESS.has(id), "%s is listed as packless but resolves to pack '%s': take it out of KNOWN_PACKLESS" % [id, pack])
		var pdata: Dictionary = RigLibrary.item(pack)
		_check(not pdata.is_empty(), "%s: pack '%s' loads" % [id, pack])
		_check(str(pdata.get("slot", "")) == rig_slot, "%s (%s): pack '%s' is a %s pack, the item is worn in %s" % [id, slot, pack, str(pdata.get("slot", "")), rig_slot])
		_check(str(wear.get(rig_slot, "")) == pack and missing.is_empty(), "%s: a character wearing it is dressed in '%s' in the %s slot (wear=%s missing=%s)" % [
			id, pack, rig_slot, str(wear), str(missing)])
	for id: String in KNOWN_PACKLESS:
		_check(worn.has(_key(id)), "known packless item '%s' is still a wearable in Items.json (stale entry otherwise)" % id)
	_check(capes >= 1, "the Cape slot is swept (%d items)" % capes)
	_check(packless.size() == KNOWN_PACKLESS.size(), "packless worn items are exactly the known exceptions (%d now, %d known)" % [packless.size(), KNOWN_PACKLESS.size()])
	print("INFO %d worn items: %d with a pack, %d without (known exceptions: %s)" % [worn.size(), with_pack, packless.size(), ", ".join(packless)])
	print("INFO %d worn items are handed out by a template, a faction or other data; %d templates roll their loadout from %d factions" % [
		handed_out, _count_from_faction(templates), from_faction.size()])
	if not undrawn.is_empty():
		print("INFO wearables in a slot no rig draws (not swept, not a blocker): %s" % ", ".join(undrawn))
	if _failures == 0:
		print("PASS rig2_worn_item_sweep_test checks=%d" % _checks)
	else:
		print("FAIL rig2_worn_item_sweep_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)


func _count_from_faction(templates: Array) -> int:
	var n: int = 0
	for t: Variant in templates:
		if t is Dictionary:
			var tpl: Dictionary = t
			var eq: Variant = tpl.get("equipment", [])
			if eq is String and str(eq) == "from_faction":
				n += 1
	return n
