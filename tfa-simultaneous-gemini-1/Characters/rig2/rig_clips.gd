class_name RigClips
extends RefCounted
## Loads and caches res://Rigs/clips/clips.json (built by `python -m tools.rigkit.clips
## build`; docs/design/rig2_animation.md 4.3) and samples it through RigPose. Pure
## data, static, no nodes, no autoloads.

const PATH: String = "res://Rigs/clips/clips.json"

static var _data: Dictionary = {}
static var _loaded: bool = false


## The parsed clips.json: {"version", "rest", "clips"}. Empty if the file is missing.
static func data() -> Dictionary:
	if not _loaded:
		_loaded = true
		_data = {}
		if FileAccess.file_exists(PATH):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(PATH))
			if parsed is Dictionary:
				var d: Dictionary = parsed
				_data = d
			else:
				push_warning("RigClips: %s is not a JSON object" % PATH)
		else:
			push_warning("RigClips: %s is missing" % PATH)
	return _data


static func clear_cache() -> void:
	_data = {}
	_loaded = false


static func _clips() -> Dictionary:
	var clips: Dictionary = data().get("clips", {})
	return clips


static func _clip(clip_name: String) -> Dictionary:
	var clip: Dictionary = _clips().get(clip_name, {})
	return clip


static func has(clip_name: String) -> bool:
	return _clips().has(clip_name)


static func names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for n: String in _clips():
		out.append(n)
	return out


## Clip length in seconds; 0 for an unknown clip.
static func length(clip_name: String) -> float:
	return float(_clip(clip_name).get("length", 0.0))


static func loops(clip_name: String) -> bool:
	return bool(_clip(clip_name).get("loop", false))


## {"windup_end", "hit", "strike_end"} in clip seconds; empty for a clip with no attack.
static func marks(clip_name: String) -> Dictionary:
	var m: Dictionary = _clip(clip_name).get("marks", {})
	return m


## The section-3 sample of a clip at t seconds (RigPose.sample). An unknown clip
## gives the rest sample.
static func sample(clip_name: String, t: float) -> Dictionary:
	return RigPose.sample(data(), clip_name, t)


## The rest pose as a full sample: arms at clips.json `rest`, everything else zero.
static func rest() -> Dictionary:
	return RigPose.rest_sample(data())
