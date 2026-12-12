# res://tests/support/golden_lines.gd
#
# Stored line logs ("golden logs") for tests: a test hands over the lines it
# produced and they are compared with a text file under tests/fixtures/, or
# written to it when the test is started with `-- --record-golden`.
#
# A fixture is plain text, one line per log line. Lines that start with "## "
# are a header (what recorded it, when to re-record) and are skipped on read.
# Carriage returns are stripped on read, so a checkout that converts line ends
# compares the same.
#
# Used by rig2_ab_fight_test and rig2_ab_cull_test (the flag-on gameplay
# baseline, docs/design/rig_retirement_plan.md K9) and by the Stage 0 guards.
extends RefCounted

const RECORD_ARG: String = "--record-golden"
const HEADER: String = "## "


static func recording() -> bool:
	return OS.get_cmdline_user_args().has(RECORD_ARG)


static func exists(path: String) -> bool:
	return FileAccess.file_exists(path)


static func write(path: String, lines: PackedStringArray, header: PackedStringArray = PackedStringArray()) -> bool:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	var buf: PackedStringArray = PackedStringArray()
	for h: String in header:
		buf.append(HEADER + h)
	buf.append_array(lines)
	f.store_string("\n".join(buf) + "\n")
	f.close()
	return true


static func read(path: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	if not FileAccess.file_exists(path):
		return out
	var text: String = FileAccess.get_file_as_string(path)
	for raw: String in text.split("\n"):
		var line: String = raw.rstrip("\r")
		if line.begins_with(HEADER) or line == "##":
			continue
		out.append(line)
	# the file ends with one newline: drop the empty last piece
	if out.size() > 0 and out[out.size() - 1] == "":
		out.remove_at(out.size() - 1)
	return out


## {"n": lines that differ (a missing line counts), "first": up to `limit`
## "line i\n  stored ...\n  now    ..." strings, "stored": count, "now": count,
## "max_dev": the largest difference between two decimal numbers that was let pass}
##
## tol = 0: the lines must be equal. tol > 0: two lines are also the same when they
## differ ONLY in decimal numbers ("12.34", "-0.5") and each pair is within tol; whole
## numbers (frame counts, the cells in a peg's name) and all other text must be equal.
static func diff(stored: PackedStringArray, now: PackedStringArray, limit: int = 8, tol: float = 0.0) -> Dictionary:
	var n: int = 0
	var max_dev: float = 0.0
	var first: PackedStringArray = PackedStringArray()
	var number: RegEx = null
	if tol > 0.0:
		number = RegEx.create_from_string("-?\\d+\\.\\d+")
	for i: int in maxi(stored.size(), now.size()):
		var a: String = stored[i] if i < stored.size() else "<no line>"
		var b: String = now[i] if i < now.size() else "<no line>"
		if a == b:
			continue
		var same: bool = false
		if number != null and number.sub(a, "#", true) == number.sub(b, "#", true):
			var ma: Array[RegExMatch] = number.search_all(a)
			var mb: Array[RegExMatch] = number.search_all(b)
			same = ma.size() == mb.size()
			var line_dev: float = 0.0
			if same:
				for k: int in ma.size():
					line_dev = maxf(line_dev, absf(float(ma[k].get_string()) - float(mb[k].get_string())))
				same = line_dev <= tol
			if same:
				max_dev = maxf(max_dev, line_dev)
		if not same:
			n += 1
			if first.size() < limit:
				first.append("line %d\n      stored %s\n      now    %s" % [i + 1, a, b])
	return {"n": n, "first": first, "stored": stored.size(), "now": now.size(), "max_dev": max_dev}


## Compare `lines` with the fixture, or write it when recording.
## {"ok": bool, "recorded": bool, "n": int, "max_dev": float, "message": String}
static func check(path: String, lines: PackedStringArray, header: PackedStringArray = PackedStringArray(), limit: int = 8, tol: float = 0.0) -> Dictionary:
	if recording():
		var done: bool = write(path, lines, header)
		return {"ok": done, "recorded": true, "n": 0, "max_dev": 0.0,
			"message": ("recorded %d lines to %s" % [lines.size(), path]) if done else ("could not write %s" % path)}
	if not exists(path):
		return {"ok": false, "recorded": false, "n": lines.size(), "max_dev": 0.0,
			"message": "no stored log at %s (record one with `-- %s`)" % [path, RECORD_ARG]}
	var d: Dictionary = diff(read(path), lines, limit, tol)
	var n: int = int(d["n"])
	var msg: String = "%d of %d lines as stored in %s" % [lines.size() - n if n <= lines.size() else 0, lines.size(), path.get_file()]
	if tol > 0.0:
		msg += " (decimal numbers within %.2f; largest difference %.4f)" % [tol, float(d["max_dev"])]
	if n > 0:
		var first: PackedStringArray = d["first"]
		msg = "%d lines differ from %s (stored %d, now %d)\n    %s" % [n, path.get_file(), int(d["stored"]), int(d["now"]), "\n    ".join(first)]
	return {"ok": n == 0, "recorded": false, "n": n, "max_dev": float(d["max_dev"]), "message": msg}
