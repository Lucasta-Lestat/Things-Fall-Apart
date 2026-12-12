# TopDownCharacterDatabase.gd
# Autoload singleton - add to Project > AutoLoad as "TopDownCharacterDatabase"
#
# Depends on: RaceDatabase, BackgroundDatabase, FactionDatabase,
#             AbilityDatabase, ItemDatabase (item_database.gd)
# (all must be loaded as autoloads above this one)
#
# ItemDatabase is accessed via its .weapons and .equipment dicts directly,
# and via get_weapon_data(name) for full item lookup.
extends Node

var _templates: Dictionary = {}
var _chess_sets: Dictionary = {} # character id -> {peasants, nobles, royals}

func _ready() -> void:
	_load_database()
	_load_chess_sets()

func _load_database() -> void:
	var file_path = "res://data/TopDownCharacters.json"
	if not FileAccess.file_exists(file_path):
		push_error("Character Database not found at: " + file_path)
		return

	var file = FileAccess.open(file_path, FileAccess.READ)
	var json_text = file.get_as_text()
	var json = JSON.new()
	var error = json.parse(json_text)
	print("====== Character Database =======")
	if error == OK:
		var data = json.get_data()
		for entry in data.get("characters", []):
			_templates[entry["id"]] = entry
		print("Loaded %d character templates" % _templates.size())
	else:
		push_error("Failed to parse Character JSON: " + json.get_error_message())
	print("====== End Character Database ======")

# ---------------------------------------------------------------------------
# Lookup
# ---------------------------------------------------------------------------

func get_template(template_id: String) -> Dictionary:
	if _templates.has(template_id):
		return _templates[template_id]
	push_error("Character template not found: " + template_id)
	return {}

func get_all_template_ids() -> Array:
	return _templates.keys()

# ---------------------------------------------------------------------------
# Fairy chess sets (the character's army in the chess minigame)
# ---------------------------------------------------------------------------
# Sets are generated offline by tools/generate_fairy_chess.py from each
# character's faction / traits / stats and stored in data/fairy_chess_sets.json,
# keyed by character id. Each set is {peasants, nobles, royals} where each is a
# {piece_type: count} dict.

func _load_chess_sets() -> void:
	var file_path = "res://data/fairy_chess_sets.json"
	if not FileAccess.file_exists(file_path):
		push_warning("Fairy chess sets not found at: " + file_path)
		return
	var file = FileAccess.open(file_path, FileAccess.READ)
	var json = JSON.new()
	if json.parse(file.get_as_text()) == OK:
		_chess_sets = json.get_data()
		print("Loaded %d fairy chess sets" % _chess_sets.size())
	else:
		push_error("Failed to parse fairy chess sets: " + json.get_error_message())

# Returns the character's chess army, or an empty dict if none is defined.
func get_chess_set(template_id: String) -> Dictionary:
	return _chess_sets.get(template_id, {})

func has_chess_set(template_id: String) -> bool:
	return _chess_sets.has(template_id)

# ---------------------------------------------------------------------------
# Spawn a fully resolved character from a template
# ---------------------------------------------------------------------------
# `character` is the character node to populate.
# `template_id` is the key into characters.json.
# `overrides` lets the caller force specific values:
#   "race"       : override the race_id
#   "background" : override the background_id
#   "gender"     : "male" / "female"
#   "options"    : passed through to RaceDatabase/BackgroundDatabase apply

func build_character(character, template_id: String, overrides: Dictionary = {}) -> void:
	var template = get_template(template_id)
	if template.is_empty():
		return

	var faction_id: String = overrides.get("faction", template.get("faction", "neutral"))
	var faction_data: Dictionary = FactionDatabase.get_faction_data(faction_id)

	# --- Set faction ---
	character.faction_id = faction_id
	# --- Resolve and apply default alertness (AT_EASE for civilian factions) ---
	# Cascade: spawn override > template default > faction default > "unaware".
	var alertness_str: String = String(overrides.get(
		"default_alertness",
		template.get("default_alertness",
			FactionDatabase.get_default_alertness(faction_id))))
	character.default_alertness = alertness_str
	var ai_node = character.get_node_or_null("AI")
	if ai_node and ai_node.has_method("apply_default_alertness"):
		ai_node.apply_default_alertness(alertness_str)
	# Stable template id (from data/TopDownCharacters.json) for QuestManager
	# and PartySidePanel icon lookup. Set before display_name so any code that
	# observes either field sees a consistent identity.
	character.template_id = template_id
	# Per-spawn unique_name override > template name. Lets one template back
	# many uniquely-named NPCs (e.g. "Reverend Mother Liana").
	var unique_name: String = str(overrides.get("unique_name", ""))
	if not unique_name.is_empty():
		character.display_name = unique_name
	else:
		character.display_name = template.get("name", "Unknown")
	# Log lines, crime reports, door/trade text and soul records read the
	# legacy Name field; keep it in step so they don't print a blank where the
	# name should be (character creation passes the chosen name as unique_name).
	character.Name = character.display_name

	# --- Titles (per-spawn override wins, else template) ---
	var override_titles: Array = overrides.get("titles", [])
	var template_titles: Array = template.get("titles", [])
	character.titles = (override_titles if not override_titles.is_empty() else template_titles).duplicate()

	# --- Resolve race ---
	var race_id: String = _resolve_race(template, faction_data, overrides)

	# --- Resolve background ---
	var bg_id: String = _resolve_background(template, faction_data, overrides)

	# --- Apply base stats (before race/background modifiers) ---
	# A caller-supplied "stats" override wins per key, so character creation can
	# hand over a rolled block without having to restate the template's others.
	var stats: Dictionary = template.get("stats", {}).duplicate()
	for stat_name in overrides.get("stats", {}):
		stats[String(stat_name)] = overrides["stats"][stat_name]
	_apply_base_stats(character, stats)

	# --- Portrait override (character creation picks one per character) ---
	var icon_override: String = String(overrides.get("icon", ""))
	if not icon_override.is_empty():
		_set_if_exists(character, "icon_path", icon_override)

	# --- Apply race (if not a pure creature) ---
	var race_options: Dictionary = overrides.get("options", {})
	if not overrides.get("gender", "").is_empty():
		race_options["gender"] = overrides["gender"]
	elif not str(template.get("gender", "")).is_empty():
		# Template-authored gender was silently ignored — a character declared
		# "gender": "female" got the MALE rig/sprites every spawn (review find:
		# surgeon_captain_federica). Spawn overrides still win.
		race_options["gender"] = str(template["gender"])
	elif not race_options.has("gender"):
		# Nothing authored a gender, and RaceDatabase defaults every such spawn to
		# "male" (RaceDatabase.gd:85) -- which is why 98 of 100 templates read male
		# and any gender-aware mechanic had nothing to bite on. Roll from the
		# faction's own ratio instead. Fighting orders and criminal outfits carry a
		# male skew; civilian and mystical groups sit near even.
		var female_chance: float = float(faction_data.get("female_chance", 0.5))
		race_options["gender"] = "female" if randf() < female_chance else "male"

	if not race_id.is_empty():
		RaceDatabase.apply_race_to_character(character, race_id, race_options)

	# --- Apply background ---
	if not bg_id.is_empty():
		var bg_options: Dictionary = overrides.get("bg_options", {})
		BackgroundDatabase.apply_background_to_character(character, bg_id, bg_options)

	# --- Sensory (creature senses; 100 = human baseline) ---
	# After race/background so template senses win; before Game adds the cone
	# lights, which are fitted from these.
	var sensory: Dictionary = template.get("sensory", {})
	if sensory.has("sight"):
		character.sight = float(sensory["sight"]) / 100.0
	if sensory.has("hearing"):
		character.hearing = float(sensory["hearing"]) / 100.0
	if sensory.has("fov_angle_degrees"):
		character.fov_angle_degrees = clampf(float(sensory["fov_angle_degrees"]), 1.0, 360.0)
	# Re-derive condition modifiers against the new bases.
	if not sensory.is_empty() and character.get("condition_manager") != null:
		character._on_stats_recalculated()

	# --- Natural weapons (a wolf's bite, a skeleton's claws) ---
	# The template's combat block overrides the race's unarmed strike (most
	# races have no "unarmed_strike" entry and leave the 5 bludgeoning punch).
	# combat.bonus_damage is not applied here: _on_stats_recalculated rebuilds
	# bonus_damage from conditions and would overwrite it.
	var combat = template.get("combat", {})
	if combat is Dictionary:
		if combat.has("unarmed_strike_damage"):
			_set_if_exists(character, "unarmed_strike_damage", int(combat["unarmed_strike_damage"]))
		if combat.get("unarmed_strike_damage_type") != null:
			_set_if_exists(character, "unarmed_strike_damage_type", str(combat["unarmed_strike_damage_type"]))
		# A "neutral" (civilian) NPC panics when attacked unless the template
		# says it fights (ai.gd is_noncombatant).
		if bool(combat.get("retaliates", false)):
			character.set_meta("retaliates", true)

	# --- Resolve and grant equipment ---
	var equipment = _resolve_equipment(template, faction_data, overrides)
	# Append any caller-supplied extra equipment (used by combat test mode for
	# drag-dropped item loadouts that should auto-equip).
	for ov_eq_id in overrides.get("extra_equipment", []):
		var ov_data = ItemDatabase.get_item_data(ov_eq_id)
		if ov_data.is_empty():
			push_warning("extra_equipment: item '%s' not found in ItemDatabase" % str(ov_eq_id))
			continue
		equipment.append({
			"id": ov_eq_id,
			"quantity": 1,
			"equip_slot": ov_data.get("equip_slot", ""),
		})
	_ensure_clothed(equipment, template, template_id, faction_data, race_id)
	_grant_equipment(character, equipment)

	# --- Appearance overrides (skeleton bones, wolf fur, etc.) ---
	# Applied LAST so they stomp race defaults when needed
	var appearance: Dictionary = template.get("appearance_override", {})
	_apply_appearance_overrides(character, appearance)

	# --- Body part sprite overlays (bespoke art over procedural animation) ---
	var body_sprites: Dictionary = template.get("body_sprites", {})
	if body_sprites.is_empty():
		# Fall back to race-level body sprites if the template doesn't define any
		var race_data = RaceDatabase.get_race_data(race_id) if not race_id.is_empty() else {}
		body_sprites = race_data.get("body_sprites", {})
	# If body_sprites has gendered sub-keys (male/female), resolve to the right one
	if body_sprites.has("male") or body_sprites.has("female"):
		var gender: String = overrides.get("gender", race_options.get("gender", "male"))
		body_sprites = body_sprites.get(gender, body_sprites.get("male", {}))
	if not body_sprites.is_empty():
		_set_if_exists(character, "body_sprite_data", body_sprites)

	# --- Rebuild visuals now that race + appearance data is set ---
	if character.has_method("rebuild_visuals"):
		character.rebuild_visuals()

	# --- Dialogue and interaction ---
	var dialogue_id = template.get("dialogue", "")
	if dialogue_id and dialogue_id is String and not dialogue_id.is_empty():
		_set_if_exists(character, "dialogues", [dialogue_id])
	var interact_opts = template.get("interact_options", [])
	if not interact_opts.is_empty():
		_set_if_exists(character, "interact_options", interact_opts)

	# --- Merge template + override extras ---
	var _tpl_items = template.get("extra_items", {})
	var extra_items
	if _tpl_items is Dictionary:
		extra_items = _tpl_items.duplicate()
	elif _tpl_items is Array:
		extra_items = _tpl_items.duplicate()
	else:
		extra_items = []
	for ov_item in overrides.get("extra_items", []):
		if extra_items is Array:
			extra_items.append(ov_item)
		elif extra_items is Dictionary:
			extra_items[ov_item] = int(extra_items.get(ov_item, 0)) + 1

	# --- Extra inventory items (non-equipment) ---
	if not extra_items.is_empty():
		var inv = _find_child_by_name(character, "Inventory")
		if inv:
			if extra_items is Dictionary:
				for item_id in extra_items:
					var count = int(extra_items[item_id])
					var item_data = ItemDatabase.get_item_data(item_id)
					if not item_data.is_empty():
						var entry = item_data.duplicate()
						if count > 1:
							entry["is_stackable"] = true
							entry["num_stacks"] = count
							entry["max_stack_size"] = max(count, int(entry.get("max_stack_size", 20)))
						inv.add_item(entry)
					else:
						push_warning("extra_items: item '%s' not found in ItemDatabase" % str(item_id))
			elif extra_items is Array:
				for item_id in extra_items:
					var item_data = ItemDatabase.get_item_data(item_id)
					if not item_data.is_empty():
						inv.add_item(item_data)
					else:
						push_warning("extra_items: item '%s' not found in ItemDatabase" % str(item_id))

	# --- Extra abilities (directly equipped) ---
	var extra_abilities = template.get("extra_abilities", []).duplicate()
	for ov_ab in overrides.get("extra_abilities", []):
		extra_abilities.append(ov_ab)
	if not extra_abilities.is_empty():
		var inv = _find_child_by_name(character, "Inventory")
		if inv:
			for ability_id in extra_abilities:
				inv.add_ability_by_id(ability_id)

	# --- Creature flag ---
	if template.get("is_creature", false):
		_set_if_exists(character, "is_creature", true)

	# --- School trait tiers (Martial/Arcane/Occult/Holy/Primal) ---
	# Merge any extra_traits dict from the template into character.traits, so a
	# template can grant school tiers (e.g. {"Martial": 2, "Arcane": 1}).
	var extra_traits: Dictionary = template.get("extra_traits", {})
	if not extra_traits.is_empty() and "traits" in character:
		for k in extra_traits.keys():
			character.traits[String(k)] = int(extra_traits[k])

	# --- School resources: initialize current = max so a fresh fighter spawns
	# with full adrenaline (it would otherwise have to wait to be hit).
	_init_school_resources(character)

	# --- Vitals: a freshly built character starts at full health ---
	# ProceduralCharacter._ready already does current_health = max_health, but
	# that runs at add_child — BEFORE this function applies the template's
	# stats, the race, the background and the school traits above. max_health is
	# derived (20 + CON/5 + Martial * 2), so every one of those moves it and
	# current_health was left behind at whatever the @export defaults implied.
	# The protagonist spawned at 30/34 on its Martial 2 alone; a rolled
	# constitution widens the gap, and a low-CON template like djargo spawned
	# ABOVE its own maximum. Must stay after the traits merge.
	# A live_state restore still wins: Game applies it after _spawn_character
	# returns, and _deserialize_character clamps to the final max_health.
	if "current_health" in character and "max_health" in character:
		character.current_health = character.max_health
		if character.has_signal("health_changed"):
			character.health_changed.emit(
					character.current_health, character.max_health, character)

	# --- NPC opt-out for the school-resource cost gate ---
	# Templates that opt in (via "use_school_resources": true) play by the new
	# rules. Everyone else (legacy NPCs without school tiers) keeps casting
	# their existing kit without resource gating.
	var use_schools: bool = bool(template.get("use_school_resources", false))
	if not use_schools and "npc_unlimited_resources" in character:
		character.npc_unlimited_resources = true

	# Patron pact (Occult): templates may declare their devotion.
	var patron_id: String = String(template.get("patron_id", ""))
	if not patron_id.is_empty() and "patron_id" in character:
		character.patron_id = patron_id

	# Starting vows (rare — templates can declare default vows).
	var starting_vows: Array = template.get("active_vows", [])
	if not starting_vows.is_empty() and "active_vows" in character:
		for vow_id in starting_vows:
			character.active_vows[String(vow_id)] = {"days_maintained": 0, "broken": false}


# Set each school resource to its current maximum so newly-built characters
# don't have to wait an entire combat to fill their pools.
func _init_school_resources(character) -> void:
	if "adrenaline" in character and "max_adrenaline" in character:
		character.adrenaline = int(character.max_adrenaline)
	if "focus" in character and "max_focus" in character:
		character.focus = int(character.max_focus)
	if "harmony" in character and "max_harmony" in character:
		character.harmony = int(character.max_harmony)
	if "devotion" in character and "max_devotion" in character:
		character.devotion = int(character.max_devotion)
	# Souls don't refill automatically — they start at 0 always.

# ---------------------------------------------------------------------------
# Race resolution
# ---------------------------------------------------------------------------

func _resolve_race(template: Dictionary, faction_data: Dictionary, overrides: Dictionary) -> String:
	# Explicit override from caller
	if overrides.has("race") and overrides["race"] != "from_faction":
		return overrides["race"]

	# Template specifies a concrete race
	var template_race = template.get("race", "")
	if template_race is String and template_race != "from_faction" and not template_race.is_empty():
		return template_race

	# Roll from faction race_weights
	return _weighted_pick(faction_data.get("race_weights", {}))

func _weighted_pick(weights: Dictionary) -> String:
	if weights.is_empty():
		return ""
	var total: float = 0.0
	for w in weights.values():
		total += float(w)
	if total <= 0:
		return ""

	var roll: float = randf() * total
	var cumulative: float = 0.0
	for key in weights:
		cumulative += float(weights[key])
		if roll <= cumulative:
			return key
	# Fallback to last key
	return weights.keys().back()

# ---------------------------------------------------------------------------
# Background resolution
# ---------------------------------------------------------------------------

func _resolve_background(template: Dictionary, faction_data: Dictionary, overrides: Dictionary) -> String:
	if overrides.has("background") and overrides["background"] != "from_faction":
		return overrides["background"]

	var template_bg = template.get("background", "")
	if template_bg is String and template_bg != "from_faction" and not template_bg.is_empty():
		return template_bg

	# Pick random from faction defaults
	var defaults: Array = faction_data.get("default_backgrounds", [])
	if defaults.is_empty():
		return ""
	return defaults[randi() % defaults.size()]

# ---------------------------------------------------------------------------
# Equipment resolution
# ---------------------------------------------------------------------------
# Maps the equip_slot strings from Items.json to loadout categories.
# Items use "Main Hand", "Off Hand", "Head", "Torso", etc.
const SLOT_TO_CATEGORY: Dictionary = {
	"Main Hand": "main_hand",
	"Off Hand": "off_hand",
	"Head": "head",
	"Torso": "torso",
	"Back": "back",
	"Legs": "legs",
	"Feet": "feet",
}
# Which categories we try to fill when rolling a random loadout
const LOADOUT_SLOTS: Array = ["main_hand", "torso", "head"]
# Items.json equip_slot labels that auto-equip as worn gear.
const WEARABLE_SLOTS: Array[String] = ["Head", "Torso", "Back", "Legs", "Feet", "Cape"]
# Template "slot" spellings that mean a worn slot but don't capitalize to one.
# "slot": "body" became "Body", matched nothing and left the wearer naked.
const TEMPLATE_SLOT_ALIASES: Dictionary = {
	"body": "Torso", "chest": "Torso", "armor": "Torso", "cloak": "Cape"}
# What a clothed-by-design humanoid wears when its template and faction give it
# no torso item (a faction's "default_clothing" list wins when it has one).
const DEFAULT_CLOTHING: Array[String] = ["peasant's_stained_shirt", "padded_vest"]

## The equip_slot a template entry resolves to. Hand slots follow the entry; a
## wearable keeps the slot Items.json gave it (an entry cannot move a shirt to
## the head); anything else maps through TEMPLATE_SLOT_ALIASES.
func _entry_equip_slot(entry: Dictionary, item_data: Dictionary) -> String:
	var own_raw: Variant = item_data.get("equip_slot", "")
	var own: String = "" if own_raw == null else str(own_raw)
	if not entry.has("slot"):
		var given: Variant = entry.get("equip_slot", own)
		return own if given == null or str(given).is_empty() else str(given)
	var want: String = String(entry["slot"]).to_lower()
	if want == "main_hand" or want == "off_hand":
		return want.capitalize()
	if WEARABLE_SLOTS.has(own):
		return own
	if TEMPLATE_SLOT_ALIASES.has(want):
		return String(TEMPLATE_SLOT_ALIASES[want])
	return String(entry["slot"]).capitalize()

## Quiet existence test (ItemDatabase.get_item_data push_warns on a miss).
func _item_exists(item_id: String) -> bool:
	var key: String = Globals.name_to_id(item_id)
	return ItemDatabase.items.has(key) or ItemDatabase.weapons.has(key) \
		or ItemDatabase.equipment.has(key)

func _has_torso_entry(equipment: Array) -> bool:
	for entry in equipment:
		if not (entry is Dictionary):
			continue
		var id: String = str(entry.get("id", ""))
		if not _item_exists(id):
			continue
		var data: Dictionary = ItemDatabase.get_item_data(id)
		if _entry_equip_slot(entry, data) == "Torso":
			return true
	return false

## Nobody spawns naked by accident. The rig's base mesh is bare skin and only
## an equipped torso item shows a garment, so a template with an empty list, an
## item id that does not exist, or a loadout roll that found nothing left the
## NPC nude (5 of the 7 on the launch map). Returns the torso entry to add, or
## {} when none applies: creatures, quadrupeds, templates marked
## "unclothed": true, and races with no rig (their legacy sprites are painted
## bodies, and a garment there is a flat icon over the art) are left alone.
## The pick is stable per template, so a named NPC keeps one outfit across
## map reloads; a faction's "default_clothing" list wins over DEFAULT_CLOTHING.
func _default_clothing_entry(template: Dictionary, template_id: String, faction_data: Dictionary, race_id: String) -> Dictionary:
	if template.get("is_creature", false) or template.get("unclothed", false):
		return {}
	if not RaceDatabase.has_race(race_id):
		return {}
	var body: Dictionary = RaceDatabase.get_race_data(race_id).get("body", {})
	if str(body.get("body_type", "bipedal")) == "quadruped":
		return {}
	# "the race has a rig" = it names a rig pack. (Until Stage 0 of the old-rig
	# retirement this read body.rig_scene; every race has both keys or neither:
	# tests/rig_pack_key_test, tests/default_clothing_gate_test.)
	var rig: Variant = body.get("rig_pack", "")
	if rig == null or (rig is String and (rig as String).is_empty()) \
			or (rig is Dictionary and (rig as Dictionary).is_empty()):
		return {}
	var pool: Array[String] = []
	for raw_id in faction_data.get("default_clothing", []):
		if _item_exists(str(raw_id)):
			pool.append(str(raw_id))
	if pool.is_empty():
		for fallback_id in DEFAULT_CLOTHING:
			if _item_exists(fallback_id):
				pool.append(fallback_id)
	if pool.is_empty():
		return {}
	var pick: int = posmod(hash(template_id), pool.size())
	return {"id": pool[pick], "quantity": 1, "equip_slot": "Torso"}

func _ensure_clothed(equipment: Array, template: Dictionary, template_id: String, faction_data: Dictionary, race_id: String) -> void:
	if _has_torso_entry(equipment):
		return
	var entry: Dictionary = _default_clothing_entry(template, template_id, faction_data, race_id)
	if not entry.is_empty():
		equipment.append(entry)

## One-time pass for an NPC restored from a snapshot written before default
## clothing existed: its saved inventory replaced what build_character granted,
## so it would stay naked for the life of that save. Dresses a living character
## that wears no torso item; Game stamps the snapshot so a later strip sticks.
func clothe_if_bare(character) -> void:
	if character == null or character.get("torso_equipment") != null:
		return
	if character.has_method("is_alive") and not character.is_alive():
		return
	var template_id: String = str(character.get("template_id"))
	var template: Dictionary = get_template(template_id)
	if template.is_empty():
		return
	var faction_data: Dictionary = FactionDatabase.get_faction_data(str(character.get("faction_id")))
	var entry: Dictionary = _default_clothing_entry(template, template_id, faction_data, str(character.get("race_id")))
	if not entry.is_empty():
		_grant_equipment(character, [entry])

func _resolve_equipment(template: Dictionary, faction_data: Dictionary, overrides: Dictionary) -> Array:
	# Explicit equipment list on the template
	var equip = template.get("equipment", [])

	# "from_faction" - build a random loadout from ItemDatabase
	if equip is String and equip == "from_faction":
		return _roll_faction_loadout(faction_data)

	if equip is Array:
		# Normalize: support both simple ID strings and full dict entries.
		# e.g. ["longsword", "breastplate_2"] or [{"id": "longsword", "slot": "Main Hand"}]
		var normalized: Array = []
		for entry in equip:
			if entry is String:
				# Simple ID string — look up equip_slot from the item database
				var item_data = ItemDatabase.get_item_data(entry)
				normalized.append({
					"id": entry,
					"quantity": 1,
					"equip_slot": item_data.get("equip_slot", "") if not item_data.is_empty() else ""
				})
			elif entry is Dictionary:
				normalized.append(entry)
		return normalized

	return []

func _roll_faction_loadout(faction_data: Dictionary) -> Array:
	## Queries ItemDatabase for every weapon and equipment piece, filters by
	## the faction's required/forbidden trait rules, groups by slot category,
	## and picks one random item per loadout slot.
	var required: Dictionary = faction_data.get("equipment_traits", {}).get("required", {})
	var forbidden: Dictionary = faction_data.get("equipment_traits", {}).get("forbidden", {})
	var faction_tier: int = int(faction_data.get("tier", 0))

	# Build per-category pools of eligible items
	var slot_pools: Dictionary = {}  # category -> Array of item dicts

	# Scan weapons
	for weapon_name in ItemDatabase.weapons:
		var item: Dictionary = ItemDatabase.weapons[weapon_name]
		if not _item_passes_trait_filter(item, required, forbidden):
			continue
		if faction_tier > 0 and item.get("tier", 0) > faction_tier:
			continue
		var category = _get_slot_category(item)
		if category.is_empty():
			continue
		if not slot_pools.has(category):
			slot_pools[category] = []
		slot_pools[category].append(item)

	# Scan equipment (armor, etc.)
	for equip_name in ItemDatabase.equipment:
		var item: Dictionary = ItemDatabase.equipment[equip_name]
		if not _item_passes_trait_filter(item, required, forbidden):
			continue
		if faction_tier > 0 and item.get("tier", 0) > faction_tier:
			continue
		var category = _get_slot_category(item)
		if category.is_empty():
			continue
		if not slot_pools.has(category):
			slot_pools[category] = []
		slot_pools[category].append(item)

	# Pick one item per loadout slot
	var loadout: Array = []
	for category in LOADOUT_SLOTS:
		var pool: Array = slot_pools.get(category, [])
		if pool.is_empty():
			continue
		var picked: Dictionary = pool[randi() % pool.size()]
		loadout.append({
			"id": picked.get("id", picked.get("display_name", "")),
			"display_name": picked.get("display_name", ""),
			"equip_slot": picked.get("equip_slot", ""),
			"quantity": 1
		})

	# 60% chance to also roll an off-hand item if the pool exists
	var off_pool: Array = slot_pools.get("off_hand", [])
	if not off_pool.is_empty() and randf() > 0.4:
		var picked: Dictionary = off_pool[randi() % off_pool.size()]
		loadout.append({
			"id": picked.get("id", picked.get("display_name", "")),
			"display_name": picked.get("display_name", ""),
			"equip_slot": "Off Hand",
			"quantity": 1
		})

	return loadout

func _get_slot_category(item: Dictionary) -> String:
	## Maps an item's equip_slot to our internal category string.
	var equip_slot: String = item.get("equip_slot", "")
	return SLOT_TO_CATEGORY.get(equip_slot, "")

func _item_passes_trait_filter(item: Dictionary, required: Dictionary, forbidden: Dictionary) -> bool:
	## Checks if an item's traits satisfy faction equipment requirements.
	var item_traits: Dictionary = item.get("traits", {})

	# Must have all required traits at >= the required tier
	for req_trait in required:
		var req_tier: int = int(required[req_trait])
		var item_tier: int = int(item_traits.get(req_trait, 0))
		if item_tier < req_tier:
			return false

	# Must NOT have any forbidden traits at >= the forbidden tier
	for forb_trait in forbidden:
		var forb_tier: int = int(forbidden[forb_trait])
		var item_tier: int = int(item_traits.get(forb_trait, 0))
		if item_tier >= forb_tier:
			return false

	return true

# ---------------------------------------------------------------------------
# Apply base stats
# ---------------------------------------------------------------------------

func _apply_base_stats(character, stats: Dictionary) -> void:
	for stat_name in stats:
		_set_if_exists(character, stat_name, stats[stat_name])

# ---------------------------------------------------------------------------
# Grant equipment to inventory
# ---------------------------------------------------------------------------

func _grant_equipment(character, equipment: Array) -> void:
	if equipment.is_empty():
		return

	var inventory = _find_child_by_name(character, "Inventory")
	if not inventory:
		push_warning("No Inventory on %s - skipping equipment" % character.name)
		return

	for entry in equipment:
		var item_id: String = entry.get("id", "")
		var item_data: Dictionary = ItemDatabase.get_item_data(item_id)
		if item_data.is_empty():
			push_warning("Equipment item '%s' not found in ItemDatabase" % item_id)
			continue

		# Merge per-character overrides from the entry. Templates write
		# "main_hand"-style slots; the auto-equip below compares Items.json's
		# "Main Hand" labels — normalize, or the override silently disables
		# equipping (orc_warrior/bandit_chief/bandit_archer fought bare-handed).
		if entry.has("slot"):
			item_data["equip_slot"] = _entry_equip_slot(entry, item_data)
		item_data["source"] = "starting_equipment"
		var quantity: int = entry.get("quantity", item_data.get("quantity", 1))

		# Auto-equip items that have an equip_slot defined.
		# Items.json fields are sometimes literal `null` (e.g. alcohol, gold) —
		# coerce to "" so the typed assignment doesn't crash.
		var equip_slot_raw = item_data.get("equip_slot", "")
		var equip_slot: String = "" if equip_slot_raw == null else str(equip_slot_raw)
		var item_name_raw = item_data.get("display_name", item_id)
		var item_name: String = str(item_id) if item_name_raw == null else str(item_name_raw)
		var hand_item: bool = equip_slot == "Main Hand" or equip_slot == "Off Hand"

		# Grant the item to inventory. A hand item's WeaponShape IS the item, as
		# for a picked-up weapon: it used to get an item dict here as well, a
		# hidden copy that every window had to skip, the carry cap had to
		# exempt, and every give, drop or trade had to clean up after.
		if not hand_item:
			for i in range(quantity):
				var single = item_data.duplicate()
				single["quantity"] = 1
				inventory.add_item(single)

		if not equip_slot.is_empty() and not item_name.is_empty():
			if hand_item:
				var hand = "Main" if equip_slot == "Main Hand" else "Off"
				if inventory.has_method("equip_weapon_from_data"):
					inventory.equip_weapon_from_data(item_data, hand)
					# A second dagger goes in the pack, ready to draw.
					for i in range(1, quantity):
						inventory.stow_weapon_from_data(item_data)
				elif inventory.has_method("equip_ability_from_id"):
					inventory.equip_ability_from_id(item_name, hand)
			elif WEARABLE_SLOTS.has(equip_slot):
				if character.has_method("equip_equipment"):
					character.equip_equipment(item_data)
					# Mark the inventory copy as equipped so the UI shows "Unequip"
					for inv_item in inventory.items:
						if inv_item.get("id", "") == item_id and not inv_item.get("_equipped", false):
							inv_item["_equipped"] = true
							break

		print("[CharDB] Granted %s x%d to %s" % [item_name, quantity, character.display_name])

# ---------------------------------------------------------------------------
# Appearance overrides (applied after race to stomp specific values)
# ---------------------------------------------------------------------------

func _apply_appearance_overrides(character, overrides: Dictionary) -> void:
	if overrides.is_empty():
		return
	if overrides.has("skin_color"):
		character.skin_color = Color(overrides["skin_color"])
		character.body_color = character.skin_color.darkened(0.15)
	if overrides.has("hair_color"):
		character.hair_color = Color(overrides["hair_color"])
	_set_if_exists(character, "body_width", overrides.get("body_width"))
	_set_if_exists(character, "body_height", overrides.get("body_height"))
	_set_if_exists(character, "head_width", overrides.get("head_width"))
	_set_if_exists(character, "head_length", overrides.get("head_length"))

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _set_if_exists(character, property: String, value) -> void:
	if value == null:
		return
	if property in character:
		character.set(property, value)

func _find_child_by_name(node: Node, child_name: String) -> Node:
	for child in node.get_children():
		if child.name == child_name:
			return child
	return null
