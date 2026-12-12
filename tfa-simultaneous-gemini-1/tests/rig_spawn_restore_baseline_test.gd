# res://tests/rig_spawn_restore_baseline_test.gd
#
# Four baselines Stage 4 of the old-rig retirement needs (docs/design/rig_retirement_plan.md
# Stage 0, blockers K2, K4, K7 and the corpse work of Stage 4). Stage 4 builds the new rig
# WITHOUT the old one; four side effects of the old rig's setup then have to come from
# somewhere else, and nothing tested them. Each is measured here on real
# ProceduralCharacters, with the rig2 flag off and on, as the game behaves TODAY:
#
#   1 FACING   a rigged race spawns facing SOUTH (rotation = target_rotation = PI), set by
#              _setup_character_rig; an unrigged race spawns at rotation 0. Every one of
#              the 52 race x gender rigs is spawned once per flag.
#   2 ICONS    the flat inventory-icon sprite of a worn item (EquipmentShape) is HIDDEN
#              on a rigged character (the rig draws the garment), flag off and on, also
#              for an item with no rig2 pack; it is SHOWN on an unrigged race; a rebuild
#              from a rigged race to an unrigged one brings the icons back, and the way
#              back hides them again.
#   3 CORPSE   a character killed and then restored from its snapshot (a warp, or a
#              revisit of the map: Game._serialize_character -> respawn ->
#              _deserialize_character -> restore_dead_state) is a corpse again: flag off
#              the tombstone, flag on the new rig's body at rest with the tombstone hidden.
#              Recorded as they are today, not as they should be: the restored corpse
#              wears nothing (see _corpse), and with the flag off a rebuild_visuals of a
#              corpse shows the old rig again beside the tombstone.
#   4 CLOTHE   an NPC restored through Game._maybe_restore_npc_state from a snapshot that
#              has no torso item and no "clothing_pass" stamp is dressed once
#              (TopDownCharacterDatabase.clothe_if_bare); a stamped snapshot, a dead NPC
#              and an unrigged race are left as they are.
#
# Every observation is one line; the lines are ASSERTED where the rule is clear and the
# whole list is compared with tests/fixtures/rig_spawn_restore_baseline.txt, so a change
# nobody asserted is still seen. `-- --record-golden` re-records it: only for a change
# that MEANS to alter one of the four (Stage 3 removes the stand-by line of section 2;
# Stage 4 changes what "old_rig" says), and the commit says which lines moved and why.
#
# Game is a bare Game.gd instance, never added to the tree (as npc_race_persistence_check).
#
# Run:  godot --headless --audio-driver Dummy --path . res://tests/rig_spawn_restore_baseline_test.tscn
#       (no `-- --rig2`: the test switches the flag itself)
extends Node2D

const CHAR_SCENE: PackedScene = preload("res://Characters/ProceduralCharacter.tscn")
const GAME_SCRIPT: GDScript = preload("res://Game.gd")
const Golden := preload("res://tests/support/golden_lines.gd")
const FIXTURE: String = "res://tests/fixtures/rig_spawn_restore_baseline.txt"
const RACES_JSON: String = "res://data/races.json"
## [template, overrides] of races with no rig on either side.
const UNRIGGED: Array = [["carapacian_hermit", {}], ["wild_wolf", {}], ["centaur_druid", {}]]
const WORN: Array[String] = ["kettle_helm", "leather_armor", "red_travel_cape", "leather_boots"]
const NO_PACK: String = "leather_backpack"
const SLOTS: Array[String] = ["head", "torso", "back", "legs", "feet"]

var _failures: int = 0
var _checks: int = 0
var _lines: PackedStringArray = PackedStringArray()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("    FAIL %s" % label)


func _note(line: String) -> void:
	_lines.append(line)
	print("ROW " + line)


func _wait(frames: int) -> void:
	for i: int in frames:
		await get_tree().process_frame


func _spawn(template_id: String, overrides: Dictionary = {}) -> ProceduralCharacter:
	var c: ProceduralCharacter = CHAR_SCENE.instantiate()
	c.position = Vector2(400, 400)
	add_child(c)                       # _ready first, like Game._spawn_character
	TopDownCharacterDatabase.build_character(c, template_id, overrides.duplicate(true))
	var ai: Node = c.get_node_or_null("AI")
	if ai != null:
		ai.set_process(false)
		ai.set_physics_process(false)
	c.AI_enabled = false
	return c


func _free(c: Node) -> void:
	if is_instance_valid(c):
		c.queue_free()
	await _wait(2)


## What draws the body: "rig2" (the new rig is the picture), "old_rig" (a CharacterRig
## scene, shown), "old_rig_hidden", "sprites" (legacy part sprites), "skeletal", "lines".
func _mode(c: ProceduralCharacter) -> String:
	if c._rig2_on and is_instance_valid(c._rig2) and c._rig2.visible:
		return "rig2"
	if c.character_rig != null and is_instance_valid(c.character_rig):
		return "old_rig" if c.character_rig.visible else "old_rig_hidden"
	if c.skeletal_rig != null:
		return "skeletal"
	if c.body_part_sprites != null:
		return "sprites"
	return "lines"


func _shape(c: ProceduralCharacter, slot: String) -> EquipmentShape:
	return c.get(slot + "_equipment") as EquipmentShape


## "head=hidden torso=hidden back=- ..." for the flat icons of the worn slots.
func _icons(c: ProceduralCharacter) -> String:
	var out: PackedStringArray = PackedStringArray()
	for slot: String in SLOTS:
		var s: EquipmentShape = _shape(c, slot)
		out.append("%s=%s" % [slot, "-" if s == null or not is_instance_valid(s) else ("shown" if s.visible else "hidden")])
	return " ".join(out)


func _icon_count(c: ProceduralCharacter, shown: bool) -> int:
	var n: int = 0
	for slot: String in SLOTS:
		var s: EquipmentShape = _shape(c, slot)
		if s != null and is_instance_valid(s) and s.visible == shown:
			n += 1
	return n


func _flag(on: bool) -> String:
	return "on " if on else "off"


func _rigged_pairs() -> Array:
	var out: Array = []
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(RACES_JSON))
	if not (parsed is Dictionary):
		return out
	var rows: Array = (parsed as Dictionary).get("races", [])
	for r: Variant in rows:
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var body: Dictionary = rd.get("body", {})
		var scenes: Variant = body.get("rig_scene", body.get("rig_pack", ""))
		if scenes is Dictionary:
			var by_gender: Dictionary = scenes
			for g: String in ["male", "female"]:
				if str(by_gender.get(g, "")) != "":
					out.append([str(rd.get("id", "")), g])
		elif scenes != null and str(scenes) != "":
			out.append([str(rd.get("id", "")), "male"])
			out.append([str(rd.get("id", "")), "female"])
	return out


# ------------------------------------------------------------------ 1 FACING

func _facing(on: bool) -> void:
	var pairs: Array = _rigged_pairs()
	var south: int = 0
	var drawn: int = 0
	var bad: PackedStringArray = PackedStringArray()
	for p: Array in pairs:
		var c: ProceduralCharacter = _spawn("default_human", {"race": str(p[0]), "gender": str(p[1])})
		await _wait(2)
		var ok: bool = is_equal_approx(c.rotation, PI) and is_equal_approx(c.target_rotation, PI)
		if ok:
			south += 1
		else:
			bad.append("%s/%s rot=%.3f target=%.3f" % [str(p[0]), str(p[1]), c.rotation, c.target_rotation])
		if _mode(c) == ("rig2" if on else "old_rig"):
			drawn += 1
		else:
			bad.append("%s/%s mode=%s" % [str(p[0]), str(p[1]), _mode(c)])
		await _free(c)
	_note("FACING flag=%s rigged race x gender: %d spawned, %d face south (rotation = target_rotation = PI), %d drawn by the %s" % [
		_flag(on), pairs.size(), south, drawn, "new rig" if on else "old rig"])
	_check(pairs.size() == 52, "facing, flag %s: all 52 race x gender rigs are spawned (%d)" % [_flag(on), pairs.size()])
	_check(south == pairs.size() and drawn == pairs.size(), "facing, flag %s: every rigged spawn faces south on the expected rig (%s)" % [_flag(on), ", ".join(bad.slice(0, 6))])
	for row: Array in UNRIGGED:
		var tid: String = str(row[0])
		if TopDownCharacterDatabase.get_template(tid).is_empty():
			_note("FACING flag=%s %s: no such template" % [_flag(on), tid])
			continue
		var c: ProceduralCharacter = _spawn(tid, row[1] as Dictionary)
		await _wait(2)
		_note("FACING flag=%s unrigged %s (%s): rotation=%.3f target_rotation=%.3f body=%s" % [_flag(on), tid, c.race_id, c.rotation, c.target_rotation, _mode(c)])
		_check(is_zero_approx(c.rotation) and is_zero_approx(c.target_rotation), "facing, flag %s: unrigged %s spawns at rotation 0 (%.3f)" % [_flag(on), tid, c.rotation])
		_check(c._rig2 == null and c.character_rig == null, "facing, flag %s: unrigged %s has no rig of either kind" % [_flag(on), tid])
		await _free(c)


# ------------------------------------------------------------------- 2 ICONS

func _wear(c: ProceduralCharacter, ids: Array) -> void:
	var entries: Array = []
	for id: Variant in ids:
		entries.append({"id": str(id), "quantity": 1})
	TopDownCharacterDatabase._grant_equipment(c, entries)


func _icons_section(on: bool) -> void:
	var want_mode: String = "rig2" if on else "old_rig"
	# a rigged character in four worn slots, every item with a pack
	var c: ProceduralCharacter = _spawn("default_human", {"race": "human", "gender": "male"})
	await _wait(2)
	_wear(c, WORN)
	await _wait(3)
	_note("ICONS flag=%s rigged human, %s: %s body=%s" % [_flag(on), "+".join(PackedStringArray(WORN)), _icons(c), _mode(c)])
	_check(_icon_count(c, false) == 4 and _icon_count(c, true) == 0, "icons, flag %s: a rigged character shows no flat icon (%s)" % [_flag(on), _icons(c)])
	_check(_mode(c) == want_mode, "icons, flag %s: drawn by the expected rig (%s)" % [_flag(on), _mode(c)])
	# an item with no rig2 pack: today the picture goes to the old rig (stand-by)
	_wear(c, [NO_PACK])
	await _wait(3)
	_note("ICONS flag=%s rigged human, + %s (no rig2 pack): %s body=%s" % [_flag(on), NO_PACK, _icons(c), _mode(c)])
	_check(_icon_count(c, true) == 0 and _shape(c, "back") != null, "icons, flag %s: a packless worn item shows no flat icon either (%s)" % [_flag(on), _icons(c)])
	_check(_mode(c) == "old_rig", "icons, flag %s: with a packless worn item the OLD rig is the picture (stand-by; Stage 3 changes this line) (%s)" % [_flag(on), _mode(c)])
	# rigged -> unrigged rebuild: the icons come back; and the way back hides them
	RaceDatabase.apply_race_to_character(c, "carapacians", {"gender": "male"})
	c.rebuild_visuals()
	await _wait(3)
	_note("ICONS flag=%s rebuilt as carapacians (no rig): %s body=%s" % [_flag(on), _icons(c), _mode(c)])
	_check(_icon_count(c, true) == 4 and _icon_count(c, false) == 0, "icons, flag %s: a rebuild to an unrigged race restores the flat icons (%s)" % [_flag(on), _icons(c)])
	_check(c.character_rig == null and c._rig2 == null, "icons, flag %s: and leaves no rig of either kind" % _flag(on))
	RaceDatabase.apply_race_to_character(c, "human", {"gender": "male"})
	c.rebuild_visuals()
	await _wait(3)
	_note("ICONS flag=%s rebuilt as human again: %s body=%s" % [_flag(on), _icons(c), _mode(c)])
	_check(_icon_count(c, true) == 0 and _icon_count(c, false) == 4, "icons, flag %s: a rebuild back to a rigged race hides them again (%s)" % [_flag(on), _icons(c)])
	await _free(c)
	# an unrigged race wearing a helmet: the flat icon IS the picture
	var u: ProceduralCharacter = _spawn("carapacian_hermit")
	await _wait(2)
	_wear(u, ["kettle_helm"])
	await _wait(3)
	_note("ICONS flag=%s unrigged carapacian_hermit, kettle_helm: %s body=%s" % [_flag(on), _icons(u), _mode(u)])
	_check(_shape(u, "head") != null and _shape(u, "head").visible, "icons, flag %s: an unrigged race shows the flat icon (%s)" % [_flag(on), _icons(u)])
	await _free(u)


# ------------------------------------------------------------------ 3 CORPSE

func _corpse_line(c: ProceduralCharacter) -> String:
	var marker: bool = c._death_marker != null and is_instance_valid(c._death_marker) and c._death_marker.visible
	var bridge: String = "none"
	if is_instance_valid(c._rig2):
		bridge = "%s%s" % ["shown" if c._rig2.visible else "hidden", "+processing" if c._rig2.is_processing() else ""]
	var old: String = "none"
	if c.character_rig != null and is_instance_valid(c.character_rig):
		old = "shown" if c.character_rig.visible else "hidden"
	return "alive=%s tombstone=%s old_rig=%s new_rig=%s rig2_on=%s holders=%s torso_worn=%s on_corpse_layer=%s processing=%s" % [
		str(c.is_alive()), "shown" if marker else "hidden", old, bridge, str(c._rig2_on),
		"shown" if (c.main_hand_holder != null and c.main_hand_holder.visible) else "hidden",
		str(c.torso_equipment != null and is_instance_valid(c.torso_equipment)),
		str((c.collision_layer & CollisionLayers.CORPSES) != 0), str(c.is_processing())]


func _check_corpse(c: ProceduralCharacter, on: bool, tag: String) -> void:
	var marker: bool = c._death_marker != null and is_instance_valid(c._death_marker) and c._death_marker.visible
	_check(not c.is_alive(), "corpse, flag %s, %s: dead" % [_flag(on), tag])
	_check(c.character_rig != null and not c.character_rig.visible, "corpse, flag %s, %s: the old rig is hidden" % [_flag(on), tag])
	_check((c.collision_layer & CollisionLayers.CORPSES) != 0 and (c.collision_layer & CollisionLayers.CHARACTERS) == 0,
		"corpse, flag %s, %s: the body is on the CORPSES layer only (%d)" % [_flag(on), tag, c.collision_layer])
	if on:
		_check(not marker, "corpse, flag on, %s: the tombstone is hidden" % tag)
		_check(is_instance_valid(c._rig2) and c._rig2.visible and c._rig2_on, "corpse, flag on, %s: the new rig draws the body" % tag)
		_check(is_instance_valid(c._rig2) and not c._rig2.is_processing(), "corpse, flag on, %s: and rests (no processing)" % tag)
	else:
		_check(marker, "corpse, flag off, %s: the tombstone is shown" % tag)
		_check(c._rig2 == null, "corpse, flag off, %s: no bridge" % tag)


func _corpse(on: bool) -> void:
	var game: Node = GAME_SCRIPT.new()
	var a: ProceduralCharacter = _spawn("default_human", {"race": "human", "gender": "male"})
	await _wait(5)
	a.take_damage({"slashing": 100000.0}, Vector2.ZERO, null)
	# the death clip is 1 s or so; a finished corpse rests
	await _wait(150)
	_note("CORPSE flag=%s killed:   %s" % [_flag(on), _corpse_line(a)])
	_check_corpse(a, on, "killed")
	_check(a.torso_equipment != null and is_instance_valid(a.torso_equipment), "corpse, flag %s: a freshly killed character still wears its armour" % _flag(on))
	var snap: Dictionary = game.call("_serialize_character", a)
	_check(int(snap.get("current_health", 1)) <= 0, "corpse, flag %s: the snapshot is of a dead character" % _flag(on))
	await _free(a)
	# the revisit: respawn the way Game._spawn_npcs does (the snapshot's race wins), restore
	var b: ProceduralCharacter = _spawn("default_human", {"race": str(snap.get("race_id", "human")), "gender": str(snap.get("gender", "male"))})
	game.call("_deserialize_character", b, snap)
	_note("CORPSE flag=%s restored, same frame: %s" % [_flag(on), _corpse_line(b)])
	await _wait(3)
	_note("CORPSE flag=%s restored, 3 frames:   %s" % [_flag(on), _corpse_line(b)])
	_check_corpse(b, on, "restored")
	await _wait(60)
	_note("CORPSE flag=%s restored, 63 frames:  %s" % [_flag(on), _corpse_line(b)])
	_check_corpse(b, on, "restored, later")
	# TODAY a restored corpse wears NOTHING: _enter_corpse_state strips the "_equipped"
	# marks from the corpse's inventory (so looted armour does not auto-equip on the
	# looter), and the restore re-dresses from those marks. Killed in front of the
	# player the body keeps its EquipmentShapes; after a warp it has none. Flag off
	# that is invisible (a tombstone either way). Flag on the new rig draws the body,
	# so the same corpse lies dressed before a warp and bare after it: a decision for
	# Stage 2 / G7, recorded here, not fixed.
	_check(b.torso_equipment == null, "corpse, flag %s: a restored corpse wears nothing (today's behaviour: the equipped marks are stripped at death)" % _flag(on))
	# a rebuild of a corpse's visuals (appearance data applied late) keeps it a corpse
	b.rebuild_visuals()
	await _wait(3)
	_note("CORPSE flag=%s restored, rebuilt:    %s" % [_flag(on), _corpse_line(b)])
	await _free(b)
	game.free()


# ------------------------------------------------------------------ 4 CLOTHE

## The NPC's snapshot with every torso item taken out of its saved inventory.
func _bare_snapshot(game: Node, c: ProceduralCharacter) -> Dictionary:
	var snap: Dictionary = (game.call("_serialize_character", c) as Dictionary).duplicate(true)
	var kept: Array = []
	var items: Array = snap.get("inventory_items", [])
	for it: Variant in items:
		if it is Dictionary and str((it as Dictionary).get("equip_slot", "")) == "Torso":
			continue
		kept.append(it)
	snap["inventory_items"] = kept
	return snap


func _restore(game: Node, template_id: String, overrides: Dictionary, snap: Dictionary) -> ProceduralCharacter:
	var npc: ProceduralCharacter = _spawn(template_id, overrides)
	npc.set_meta("spawn_ordinal", 0)
	var uid: String = "%s#0" % template_id
	if bool(game.call("_uses_named_uid", npc)):
		uid = str(game.call("_build_npc_uid", template_id, ""))
	var store: Dictionary = game.get("npc_state_per_region")
	store[str(game.call("_npc_bucket_key"))] = {uid: snap}
	game.call("_maybe_restore_npc_state", npc, template_id, "")
	return npc


func _torso_id(c: ProceduralCharacter) -> String:
	if c.torso_equipment == null or not is_instance_valid(c.torso_equipment) or not c.torso_equipment.has_meta("item_data"):
		return "-"
	return str((c.torso_equipment.get_meta("item_data") as Dictionary).get("id", "?"))


func _clothe(on: bool) -> void:
	var game: Node = GAME_SCRIPT.new()
	var ov: Dictionary = {"race": "human", "gender": "male"}
	var first: ProceduralCharacter = _spawn("cheese_monger", ov)
	await _wait(3)
	var spawned_in: String = _torso_id(first)
	var bare: Dictionary = _bare_snapshot(game, first)
	_check(bool(bare.get("clothing_pass", false)), "clothe, flag %s: a snapshot written today carries the clothing_pass stamp" % _flag(on))
	await _free(first)
	var want: Dictionary = TopDownCharacterDatabase._default_clothing_entry(TopDownCharacterDatabase.get_template("cheese_monger"),
		"cheese_monger", FactionDatabase.get_faction_data("neutral"), "human")
	# (a) an OLD snapshot: bare, no stamp -> dressed once
	var old_snap: Dictionary = bare.duplicate(true)
	old_snap.erase("clothing_pass")
	var a: ProceduralCharacter = _restore(game, "cheese_monger", ov, old_snap)
	await _wait(3)
	_note("CLOTHE flag=%s old snapshot (bare, no stamp), human: spawned in %s, restored wearing %s; icons %s; body=%s" % [
		_flag(on), spawned_in, _torso_id(a), _icons(a), _mode(a)])
	_check(_torso_id(a) == str(want.get("id", "?")), "clothe, flag %s: restored from an old bare snapshot, the NPC is dressed in the template's stable pick (%s, want %s)" % [
		_flag(on), _torso_id(a), str(want.get("id", "?"))])
	_check(_mode(a) == ("rig2" if on else "old_rig"), "clothe, flag %s: and drawn by the expected rig (%s)" % [_flag(on), _mode(a)])
	if on:
		var wear: Dictionary = (a._rig2.get_script() as GDScript).call("describe", a).get("wear", {})
		_check(str(wear.get("torso", "")) != "", "clothe, flag on: the new rig is dressed in it (%s)" % str(wear))
	await _free(a)
	# (b) a snapshot written since: the stamp says a bare torso is the player's doing
	var b: ProceduralCharacter = _restore(game, "cheese_monger", ov, bare.duplicate(true))
	await _wait(3)
	_note("CLOTHE flag=%s stamped snapshot (bare), human: restored wearing %s" % [_flag(on), _torso_id(b)])
	_check(_torso_id(b) == "-", "clothe, flag %s: a stamped bare snapshot stays bare (%s)" % [_flag(on), _torso_id(b)])
	await _free(b)
	# (c) an old snapshot of a DEAD NPC: a corpse is not dressed
	var dead_snap: Dictionary = old_snap.duplicate(true)
	dead_snap["current_health"] = 0
	var d: ProceduralCharacter = _restore(game, "cheese_monger", ov, dead_snap)
	await _wait(3)
	_note("CLOTHE flag=%s old snapshot of a dead NPC: alive=%s, wearing %s" % [_flag(on), str(d.is_alive()), _torso_id(d)])
	_check(not d.is_alive() and _torso_id(d) == "-", "clothe, flag %s: a restored corpse is not dressed (%s)" % [_flag(on), _torso_id(d)])
	await _free(d)
	# (d) an old snapshot of an unrigged race: its painted body is left alone
	var hermit: ProceduralCharacter = _spawn("carapacian_hermit")
	await _wait(3)
	var hsnap: Dictionary = _bare_snapshot(game, hermit)
	hsnap.erase("clothing_pass")
	await _free(hermit)
	var h: ProceduralCharacter = _restore(game, "carapacian_hermit", {}, hsnap)
	await _wait(3)
	_note("CLOTHE flag=%s old snapshot of an unrigged race (carapacian_hermit): wearing %s, body=%s" % [_flag(on), _torso_id(h), _mode(h)])
	_check(_torso_id(h) == "-", "clothe, flag %s: an unrigged race is not dressed on restore (%s)" % [_flag(on), _torso_id(h)])
	await _free(h)
	game.free()


func _ready() -> void:
	# A rig2 switch on the command line beats Rig2Bridge.force_enabled, so the flag-off
	# half would not be off. Refuse it with a clear message instead of failing oddly.
	for raw: String in OS.get_cmdline_user_args():
		var a: String = raw.strip_edges()
		if a == "--rig2" or a == "--no-rig2" or a.begins_with("--rig2="):
			print("FAIL rig_spawn_restore_baseline_test: run it WITHOUT '%s' (the test switches the flag itself; the command line overrides it)" % a)
			get_tree().quit(1)
			return
	add_to_group("game")
	GridManager.TILE_SIZE = 64
	GridManager.initialize(2048, 2048)
	await get_tree().process_frame
	var was: bool = Rig2Bridge.force_enabled
	print("=== spawn / restore baselines for Stage 4 (flag off, then on) ===")
	seed(20261211)
	for on: bool in [false, true]:
		Rig2Bridge.force_enabled = on
		await _facing(on)
		await _icons_section(on)
		await _corpse(on)
		await _clothe(on)
	Rig2Bridge.force_enabled = was
	var res: Dictionary = Golden.check(FIXTURE, _lines, PackedStringArray([
		"spawn / restore baselines: spawn facing, flat icons, restored corpse, clothe_if_bare on restore.",
		"Recorded by tests/rig_spawn_restore_baseline_test.gd -- --record-golden (flag off, then on).",
		"Re-record only for a change that means to alter one of the four, and name the lines in the commit.",
	]))
	print("INFO %s" % str(res["message"]))
	_check(bool(res["ok"]), "the observations are the stored ones")
	if _failures == 0:
		print("PASS rig_spawn_restore_baseline_test checks=%d" % _checks)
	else:
		print("FAIL rig_spawn_restore_baseline_test failures=%d checks=%d" % [_failures, _checks])
	get_tree().quit(1 if _failures > 0 else 0)
