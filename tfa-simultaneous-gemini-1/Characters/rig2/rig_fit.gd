class_name RigFit
extends RefCounted
## The frame-to-frame fit: the engine-side mirror of tools/rigkit/core.py.
##
## A FRAME is {o, ax, lx, ly[, ly_neg]}: an origin, a unit axis, a scale along the
## axis and a scale across it. Races and items both describe themselves as named
## frames; fitting an item to a race maps each mesh vertex from the item's frame
## to the race's frame of the same name, blended across joints for skinned slots.
##
## Keep this file and core.py in step: tests/rig2_parity_test.tscn compares the
## vertices they produce.

const BLEND_FRAC: float = 0.22
const CHAINS: Dictionary = {
	"torso": [["upperarm_l", "forearm_l"], ["upperarm_r", "forearm_r"]],
	"legs": [["leg_l"], ["leg_r"]],
}
## Item frame names not anchored to a race frame, so a race need not have them
## (mirror of core.ITEM_ONLY_FRAMES). grip2 belongs in hold.grip2; an older or
## hand-edited pack that still carries it as a frame must stay wearable.
const ITEM_ONLY_FRAMES: Array[String] = ["grip2"]


static func _v(a: Variant) -> Vector2:
	var arr: Array = a
	return Vector2(float(arr[0]), float(arr[1]))


static func _perp(f: Dictionary) -> Vector2:
	var ax: Vector2 = _v(f["ax"])
	return Vector2(-ax.y, ax.x)


static func _ly_neg(f: Dictionary) -> float:
	if f.has("ly_neg"):
		return float(f["ly_neg"])
	return float(f["ly"])


## Point -> normalised (U, V) in frame f.
static func frame_local(f: Dictionary, p: Vector2) -> Vector2:
	var d: Vector2 = p - _v(f["o"])
	var u: float = d.dot(_v(f["ax"]))
	var v: float = d.dot(_perp(f))
	var vn: float = v / float(f["ly"]) if v >= 0.0 else v / _ly_neg(f)
	return Vector2(u / float(f["lx"]), vn)


static func frame_world(f: Dictionary, uv: Vector2, ease_x: float, ease_y: float) -> Vector2:
	var u: float = uv.x * float(f["lx"]) * ease_x
	var v: float = (uv.y * float(f["ly"]) if uv.y >= 0.0 else uv.y * _ly_neg(f)) * ease_y
	return _v(f["o"]) + _v(f["ax"]) * u + _perp(f) * v


static func _smoothstep(e0: float, e1: float, x: float) -> float:
	var t: float = clampf((x - e0) / (e1 - e0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


static func slot_def(item: Dictionary, skel: Dictionary) -> Dictionary:
	var slots: Dictionary = skel["slots"]
	var slot: Dictionary = slots[item["slot"]]
	return slot


static func is_skinned(item: Dictionary, skel: Dictionary) -> bool:
	var fit: String = str(item.get("fit", slot_def(item, skel).get("fit", "rigid")))
	return fit == "skinned"


static func root_frame_name(item: Dictionary, skel: Dictionary) -> String:
	return str(item.get("root_frame", slot_def(item, skel)["frame"]))


static func ease_for(item: Dictionary, skel: Dictionary) -> float:
	return float(item.get("ease", slot_def(item, skel).get("ease", 1.0)))


static func scale_mode(item: Dictionary, skel: Dictionary) -> String:
	return str(item.get("scale", slot_def(item, skel).get("scale", "free")))


## The sides an item is drawn on: [""] for centre items, else ["l", "r"] or one side.
static func slot_sides(item: Dictionary, skel: Dictionary) -> Array[String]:
	var slot: Dictionary = slot_def(item, skel)
	var out: Array[String] = []
	if bool(slot.get("sided", false)):
		out.append("l")
		out.append("r")
	elif slot.has("side"):
		out.append(str(slot["side"]))
	else:
		out.append("")
	return out


static func is_mirrored(item: Dictionary, skel: Dictionary, side: String) -> bool:
	if not bool(slot_def(item, skel).get("sided", false)):
		return false
	return side != str(item.get("authored_side", "l"))


static func _target_name(item: Dictionary, skel: Dictionary, frame_name: String, side: String) -> String:
	if side != "" and frame_name == root_frame_name(item, skel):
		return frame_name + "_" + side
	return frame_name


## Race frames this item needs and the race does not have (empty = wearable).
static func missing_frames(item: Dictionary, skel: Dictionary, race: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var rframes: Dictionary = race["frames"]
	var iframes: Dictionary = item["frames"]
	for side: String in slot_sides(item, skel):
		for frame_name: String in iframes.keys():
			if frame_name in ITEM_ONLY_FRAMES:
				continue
			var t: String = _target_name(item, skel, frame_name, side)
			if not rframes.has(t):
				out.append(t)
	return out


## The names of the frames a skinned item blends between, root first, in the
## fixed order core.skin_weights uses.
static func weight_names(item: Dictionary, skel: Dictionary) -> Array[String]:
	var names: Array[String] = [root_frame_name(item, skel)]
	if is_skinned(item, skel):
		var iframes: Dictionary = item["frames"]
		var chains: Array = CHAINS.get(item["slot"], [])
		for chain: Array in chains:
			for link: String in chain:
				if not iframes.has(link):
					break
				names.append(link)
	return names


## Per-vertex weights over weight_names(). Returns one PackedFloat32Array per frame.
static func skin_weights(item: Dictionary, skel: Dictionary, pts: PackedVector2Array) -> Array[PackedFloat32Array]:
	var iframes: Dictionary = item["frames"]
	var n: int = pts.size()
	var root_w: PackedFloat32Array = PackedFloat32Array()
	root_w.resize(n)
	root_w.fill(1.0)
	var out: Array[PackedFloat32Array] = [root_w]
	if not is_skinned(item, skel):
		return out
	var fr: Dictionary = iframes[root_frame_name(item, skel)]
	var beta: float = BLEND_FRAC * float(fr["lx"])
	var chains: Array = CHAINS.get(item["slot"], [])
	for chain: Array in chains:
		var prev: int = 0
		for link: String in chain:
			if not iframes.has(link):
				break
			var f: Dictionary = iframes[link]
			var fo: Vector2 = _v(f["o"])
			var fax: Vector2 = _v(f["ax"])
			var side: float = (fo - _v(fr["o"])).dot(_v(fr["ax"]))
			var w: PackedFloat32Array = PackedFloat32Array()
			w.resize(n)
			for i: int in n:
				var take: float = _smoothstep(-beta, beta, (pts[i] - fo).dot(fax))
				if prev == 0 and frame_local(fr, pts[i]).x * side <= 0.0:
					take = 0.0
				var wi: float = out[prev][i] * take
				out[prev][i] -= wi
				w[i] = wi
			out.append(w)
			prev = out.size() - 1
	return out


## A cell of a skinned garment also joins its second frame's piece above this mean weight.
const SKIN_SECOND: float = 0.25


## Animated mode (docs/design/rig2_animation.md 2.4): which rigid piece(s) each mesh
## cell of a fitted skinned garment belongs to. `weights` is skin_weights() (one array
## per weight_names() frame), `tris` is mesh_from_cells()["tris"] (six indices per cell:
## a,b,c, a,c,d). A cell goes to the frame with the largest mean weight over its four
## corners, and ALSO to the frame with the second-largest when that mean is above
## `second` (overlap, so seams do not open). Returns one PackedByteArray per frame,
## 1 = the cell is in that frame's piece; every cell is in at least one.
static func skin_cells(weights: Array[PackedFloat32Array], tris: PackedInt32Array,
		second: float = SKIN_SECOND) -> Array[PackedByteArray]:
	@warning_ignore("integer_division")
	var cells: int = tris.size() / 6
	var out: Array[PackedByteArray] = []
	for _j: int in weights.size():
		var mask: PackedByteArray = PackedByteArray()
		mask.resize(cells)
		mask.fill(0)
		out.append(mask)
	for k: int in cells:
		var a: int = tris[k * 6]
		var b: int = tris[k * 6 + 1]
		var c: int = tris[k * 6 + 2]
		var d: int = tris[k * 6 + 5]
		var best: int = 0
		var best_w: float = -1.0
		var next: int = -1
		var next_w: float = -1.0
		for j: int in weights.size():
			var w: PackedFloat32Array = weights[j]
			var mean: float = (w[a] + w[b] + w[c] + w[d]) * 0.25
			if mean > best_w:
				next = best
				next_w = best_w
				best = j
				best_w = mean
			elif mean > next_w:
				next = j
				next_w = mean
		out[best][k] = 1
		if next >= 0 and next_w > second:
			out[next][k] = 1
	return out


## Default limits of face_slide, head radii [back, forward] (mirror of core.FACE_SLIDE).
const FACE_SLIDE: Array[float] = [-0.3, 0.3]


## A helm covers at most this many skull radii of hair (mirror of core.HELM_HAIR).
const HELM_HAIR: float = 1.15
## The smallest skull a helm is sized for, in half shoulder spans (mirror of core.SKULL_MIN).
const SKULL_MIN: float = 0.50


## The frame a head item is fitted to: a circle like the race's `head` frame. `head` is
## the largest circle inside the head label, hair included; a pack whose hair is much
## bigger than its skull has a `skull` frame (build_race). Rigid headwear takes the hair
## in up to a limit: the head frame's radius clamped to [skull, HELM_HAIR x skull], the
## skull never under SKULL_MIN half shoulder spans unless it is pinned; the centre moves
## from the skull's to the head frame's with the radius. An item pack with
## "over_hair": true (a hood) keeps `head`. Mirror of core.head_fit.
static func head_fit(item: Dictionary, race: Dictionary) -> Dictionary:
	var rframes: Dictionary = race.get("frames", {})
	var head: Dictionary = rframes["head"]
	if str(item.get("slot", "")) != "head" or bool(item.get("over_hair", false)) or not rframes.has("skull"):
		return head
	var sk: Dictionary = rframes["skull"]
	var big: float = float(head["lx"])
	var r0: float = float(sk["lx"])
	if r0 >= big:
		return head
	var lo: float = r0
	var pins: Array = race.get("pinned", [])
	if not pins.has("skull"):
		var torso: Dictionary = rframes["torso"]
		lo = maxf(r0, SKULL_MIN * float(torso["lx"]))
	var r: float = minf(big, HELM_HAIR * lo)
	var t: float = (r - r0) / (big - r0)
	var o: Vector2 = _v(sk["o"]).lerp(_v(head["o"]), t)
	var out: Dictionary = head.duplicate()
	out["o"] = [o.x, o.y]
	out["lx"] = r
	out["ly"] = r
	return out


## The race's eye line in radii of `frame` (head_fit's; empty = the `head` frame) in
## front of that frame's centre; NAN when the pack has none. The pack stores it in head
## radii (`face.eye`). Mirror of core.race_eye.
static func race_eye(race: Dictionary, frame: Dictionary = {}) -> float:
	if not (race.get("face") is Dictionary):
		return NAN
	var fr: Dictionary = race["face"]
	if fr.get("eye") == null:
		return NAN
	var eye: float = float(fr["eye"])
	var rframes: Dictionary = race["frames"]
	var h: Dictionary = rframes["head"]
	if frame.is_empty() or (_v(frame["o"]) == _v(h["o"]) and float(frame["lx"]) == float(h["lx"])):
		return eye
	var p: Vector2 = _v(h["o"]) + _perp(h) * (eye * float(h["lx"]))
	return (p - _v(frame["o"])).dot(_perp(frame)) / float(frame["lx"])


## How far an open-faced head item slides along the head's front-back line so that its
## eye line meets the wearer's, in radii of the frame it is fitted to (head_fit; + =
## toward the face). 0.0 when the item pack has no `face.eye` or the race pack has none.
## Mirror of core.face_slide.
static func face_slide(item: Dictionary, race: Dictionary) -> float:
	if not (item.get("face") is Dictionary):
		return 0.0
	var fi: Dictionary = item["face"]
	var eye: float = race_eye(race, head_fit(item, race))
	if fi.get("eye") == null or is_nan(eye):
		return 0.0
	var lo: float = FACE_SLIDE[0]
	var hi: float = FACE_SLIDE[1]
	if fi.get("slide") is Array:
		var lim: Array = fi["slide"]
		if lim.size() >= 2:
			lo = float(lim[0])
			hi = float(lim[1])
	return clampf(eye - float(fi["eye"]), lo, hi)


## The race frame an item frame lands on, with the item's scale mode applied.
## Returns {frame, ease_x, ease_y}.
static func target_frame(item: Dictionary, skel: Dictionary, race: Dictionary, frame_name: String, side: String) -> Dictionary:
	var iframes: Dictionary = item["frames"]
	var rframes: Dictionary = race["frames"]
	var fi: Dictionary = iframes[frame_name]
	var tname: String = _target_name(item, skel, frame_name, side)
	# rigid headwear: the skull plus a limited share of the hair, not the whole mane (head_fit)
	var src: Dictionary = rframes[tname]
	if tname == "head":
		src = head_fit(item, race)
	if frame_name == "grip" and side != "" and is_held(item) and hand_rig_ok(race, side):
		src = hold_frame(item, skel, race, side)   # the fist closes across the item (docs 3.6)
	var fr: Dictionary = src.duplicate()
	if item.get("face") is Dictionary and frame_name == root_frame_name(item, skel):
		var sl: float = face_slide(item, race)     # eye slots onto the wearer's eye line
		if sl != 0.0:
			var o: Vector2 = _v(fr["o"]) + _perp(fr) * (sl * float(fr["lx"]))
			fr["o"] = [o.x, o.y]
	var ease: float = ease_for(item, skel)
	var mode: String = scale_mode(item, skel)
	if mode == "world" and is_held(item) and not (frame_name == "grip" and side != "" and hand_rig_ok(race, side)):
		# held gear: authored world size x the race's held scale (hold_frame has it in already)
		fr["lx"] = float(fr["lx"]) * held_scale(race)
	if mode == "uniform" or mode == "world":
		var k: float = float(fr["lx"]) / float(fi["lx"])
		fr["ly"] = float(fi["ly"]) * k
		fr["ly_neg"] = _ly_neg(fi) * k
		if mode == "world":
			return {"frame": fr, "ease_x": 1.0, "ease_y": 1.0}
		return {"frame": fr, "ease_x": ease, "ease_y": ease}
	if is_skinned(item, skel):
		return {"frame": fr, "ease_x": 1.0, "ease_y": ease}
	return {"frame": fr, "ease_x": ease, "ease_y": ease}


## Map item-space points onto the race (race pack pixels).
static func fit_points(item: Dictionary, skel: Dictionary, race: Dictionary, pts: PackedVector2Array, side: String) -> PackedVector2Array:
	var names: Array[String] = weight_names(item, skel)
	var weights: Array[PackedFloat32Array] = skin_weights(item, skel, pts)
	var iframes: Dictionary = item["frames"]
	var flip: bool = is_mirrored(item, skel, side)
	var n: int = pts.size()
	var out: PackedVector2Array = PackedVector2Array()
	out.resize(n)
	out.fill(Vector2.ZERO)
	for j: int in names.size():
		var t: Dictionary = target_frame(item, skel, race, names[j], side)
		var fr: Dictionary = t["frame"]
		var ex: float = t["ease_x"]
		var ey: float = t["ease_y"]
		var fi: Dictionary = iframes[names[j]]
		var w: PackedFloat32Array = weights[j]
		for i: int in n:
			if w[i] == 0.0:
				continue
			var uv: Vector2 = frame_local(fi, pts[i])
			if flip:
				uv.y = -uv.y
			out[i] += frame_world(fr, uv, ex, ey) * w[i]
	return out


## Vertices (item pixels) and triangle indices from an item's stored cell list.
## Same numbering as core.mesh_from_cells: first use, corners clockwise from
## top-left, two triangles per cell (a,b,c) and (a,c,d).
static func mesh_from_cells(mesh: Dictionary) -> Dictionary:
	var x0: float = float(mesh["x0"])
	var y0: float = float(mesh["y0"])
	var step: float = float(mesh["step"])
	var index: Dictionary = {}
	var verts: PackedVector2Array = PackedVector2Array()
	var tris: PackedInt32Array = PackedInt32Array()
	var cells: Array = mesh["cells"]
	for cell: Array in cells:
		var ci: int = int(cell[0])
		var cj: int = int(cell[1])
		var ids: Array[int] = []
		for corner: Vector2i in [Vector2i(ci, cj), Vector2i(ci + 1, cj), Vector2i(ci + 1, cj + 1), Vector2i(ci, cj + 1)]:
			if not index.has(corner):
				index[corner] = verts.size()
				verts.append(Vector2(x0 + corner.x * step, y0 + corner.y * step))
			var id: int = index[corner]
			ids.append(id)
		tris.append_array(PackedInt32Array([ids[0], ids[1], ids[2], ids[0], ids[2], ids[3]]))
	return {"verts": verts, "tris": tris}


# ---------------------------------------------------------------- hands (docs 3.6)
#
# A hand has a POSE. "open" is the hand in the race painting; "grip" is the shared
# fist of the race's hand set, fitted to the race's palm frame and coloured through
# the race's skin ramp. Mirrors the "hands" block at the end of core.py.

const TAIL_BACK: float = 2.0
const PART_OVERLAP: float = 0.5


## True when this race side can show hand poses (built with the hand rig).
static func hand_rig_ok(race: Dictionary, side: String) -> bool:
	var frames: Dictionary = race.get("frames", {})
	var parts: Dictionary = race.get("parts", {})
	return frames.has("palm_" + side) and frames.has("wrist_" + side) and parts.has("hand_" + side) and race.has("skin")


## Map points from frame fi onto frame fr. `uniform` = "lx" or "ly" uses ONE scale,
## read off that axis; "" scales the two axes independently.
static func fit_frame(fi: Dictionary, fr: Dictionary, pts: PackedVector2Array, ease: float, flip: bool, uniform: String) -> PackedVector2Array:
	var g: Dictionary = fr.duplicate()
	if uniform == "lx":
		var k: float = float(fr["lx"]) / float(fi["lx"])
		g["ly"] = float(fi["ly"]) * k
		g["ly_neg"] = _ly_neg(fi) * k
	elif uniform == "ly":
		var k2: float = float(fr["ly"]) / float(fi["ly"])
		g["lx"] = float(fi["lx"]) * k2
		g["ly_neg"] = _ly_neg(fi) * k2
	var out: PackedVector2Array = PackedVector2Array()
	out.resize(pts.size())
	for i: int in pts.size():
		var uv: Vector2 = frame_local(fi, pts[i])
		if flip:
			uv.y = -uv.y
		out[i] = frame_world(g, uv, ease, ease)
	return out


## The palm frame a pose shows on this race side. Open: the race's own. Grip: the
## same origin, axis and half-width, with the knuckle line where the fist's is.
static func pose_palm(race: Dictionary, hs: Dictionary, side: String, pose: String) -> Dictionary:
	var frames: Dictionary = race["frames"]
	var src: Dictionary = frames["palm_" + side]
	var f: Dictionary = src.duplicate()
	if pose == "grip" and not hs.is_empty():
		var fp: Dictionary = _grip_pose(hs)["frames"]["palm"]
		f["lx"] = float(fp["lx"]) * float(f["ly"]) / float(fp["ly"])
	return f


static func _grip_pose(hs: Dictionary) -> Dictionary:
	var poses: Dictionary = hs["poses"]
	var g: Dictionary = poses["grip"]
	return g


## The hand set's fist vertices on this race side (uniform, by the half-width).
static func fist_points(race: Dictionary, hs: Dictionary, side: String, pts: PackedVector2Array) -> PackedVector2Array:
	var fp: Dictionary = _grip_pose(hs)["frames"]["palm"]
	var frames: Dictionary = race["frames"]
	var fr: Dictionary = frames["palm_" + side]
	return fit_frame(fp, fr, pts, 1.0, side != str(hs.get("authored_side", "r")), "ly")


## A glove piece's vertices on this race side in this pose: the cuff rides the wrist
## frame at one scale; the back of the hand maps wrist to wrist, knuckles to
## knuckles and edge to edge on the pose's palm frame.
static func glove_piece_points(piece: Dictionary, skel: Dictionary, race: Dictionary, hs: Dictionary, side: String,
		pose: String, pts: PackedVector2Array, authored_side: String) -> PackedVector2Array:
	var spec: Dictionary = skel["slots"]["hands"]["pieces"][piece["name"]]
	var pframes: Dictionary = piece["frames"]
	var fi: Dictionary = pframes[piece["frame"]]
	var flip: bool = side != authored_side
	var ease: float = float(spec.get("ease", 1.0))
	if str(piece["frame"]) == "wrist":
		var frames: Dictionary = race["frames"]
		var fw: Dictionary = frames["wrist_" + side]
		return fit_frame(fi, fw, pts, ease, flip, "lx")
	return fit_frame(fi, pose_palm(race, hs, side, pose), pts, ease, flip, "")


## Art x (px) left of which a GLOVED fist is not drawn: just behind the wrist line.
static func glove_cut(hs: Dictionary) -> float:
	var fp: Dictionary = _grip_pose(hs)["frames"]["palm"]
	var o: Array = fp["o"]
	return float(o[0]) - 0.12 * float(fp["ly"])


## True when a hands item can use the hand rig on this side (else the legacy
## one-image fit to the hand frame is used).
static func glove_ok(item: Dictionary, race: Dictionary, side: String) -> bool:
	return item.has("hand") and hand_rig_ok(race, side)


## A stored cut-out (race.json "parts") as quads: Rect2 per run, in pack px.
static func part_quads(part: Dictionary, overlap: float = PART_OVERLAP) -> Array[Rect2]:
	var s: float = float(part["step"])
	var out: Array[Rect2] = []
	var runs: Array = part["runs"]
	for run: Array in runs:
		var j: float = float(run[0])
		var i0: float = float(run[1])
		var i1: float = float(run[2])
		out.append(_quad(i0 * s, j * s, i1 * s, (j + 1.0) * s, overlap))
	return out


static func _quad(x0: float, y0: float, x1: float, y1: float, overlap: float) -> Rect2:
	return Rect2(x0 - overlap, y0 - overlap, x1 - x0 + 2.0 * overlap, y1 - y0 + 2.0 * overlap)


static func _part_bbox(part: Dictionary) -> Rect2:
	var s: float = float(part["step"])
	var runs: Array = part["runs"]
	var x0: float = INF
	var y0: float = INF
	var x1: float = -INF
	var y1: float = -INF
	for run: Array in runs:
		x0 = minf(x0, float(run[1]) * s)
		x1 = maxf(x1, float(run[2]) * s)
		y0 = minf(y0, float(run[0]) * s)
		y1 = maxf(y1, (float(run[0]) + 1.0) * s)
	return Rect2(x0, y0, x1 - x0, y1 - y0)


## The body with the given cut-outs removed, as quads (same construction and order
## as core.rest_quads). Empty when two cut-outs share columns: the body is then
## drawn whole and no hand can be hidden.
static func rest_quads(size: Vector2, parts: Array[Dictionary], overlap: float = PART_OVERLAP) -> Array[Rect2]:
	var out: Array[Rect2] = []
	var order: Array[Dictionary] = parts.duplicate()
	order.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return _part_bbox(a).position.x < _part_bbox(b).position.x)
	var x: float = 0.0
	for p: Dictionary in order:
		var box: Rect2 = _part_bbox(p)
		var bx0: float = box.position.x
		var by0: float = box.position.y
		var bx1: float = minf(box.end.x, size.x)
		var by1: float = box.end.y
		if bx0 < x:
			return []
		if bx0 > x:
			out.append(_quad(x, 0.0, bx0, size.y, overlap))
		if by0 > 0.0:
			out.append(_quad(bx0, 0.0, bx1, by0, overlap))
		if by1 < size.y:
			out.append(_quad(bx0, by1, bx1, size.y, overlap))
		var s: float = float(p["step"])
		var rows: Dictionary = {}
		var runs: Array = p["runs"]
		for run: Array in runs:
			var key: int = int(run[0])
			if not rows.has(key):
				rows[key] = []
			var row: Array = rows[key]
			row.append(Vector2(float(run[1]), float(run[2])))
		var j: int = roundi(by0 / s)
		while float(j) * s < by1:
			var cur: float = bx0
			var spans: Array = rows.get(j, [])
			spans.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
			for span: Vector2 in spans:
				if span.x * s > cur:
					out.append(_quad(cur, float(j) * s, span.x * s, (float(j) + 1.0) * s, overlap))
				cur = span.y * s
			if cur < bx1:
				out.append(_quad(cur, float(j) * s, bx1, (float(j) + 1.0) * s, overlap))
			j += 1
		x = bx1
	if x < size.x:
		out.append(_quad(x, 0.0, size.x, size.y, overlap))
	return out


## (x0, y0, x1, y1) of the race's `bare` overlay as a Rect2 in pack px; no area when
## the pack has none. See core.py, "head enclosure".
static func head_box(race: Dictionary) -> Rect2:
	var overlays: Dictionary = race.get("overlays", {})
	if not overlays.has("bare"):
		return Rect2()
	var b: Dictionary = overlays["bare"]
	return Rect2(_v(b["offset"]), _v(b["size"]))


const FOOT_PARTS: Array[String] = ["foot_l", "foot_r"]
## The arm cut-outs and joint patches of animated mode (race.json "parts", written by
## tools/rigkit/anim_parts.py; docs/design/rig2_animation.md 2.3), per side.
const ARM_PARTS: Array[String] = ["upperarm", "forearm", "shoulder", "elbow"]


## True when the pack can split its arms off the body on both sides: the four arm
## parts with at least one run each, and the three arm frames.
static func arm_parts_ok(race: Dictionary) -> bool:
	var parts: Dictionary = race.get("parts", {})
	var frames: Dictionary = race.get("frames", {})
	for side: String in ["l", "r"]:
		for n: String in ARM_PARTS:
			if not parts.has(n + "_" + side):
				return false
			var part: Dictionary = parts[n + "_" + side]
			var runs: Array = part.get("runs", [])
			if runs.is_empty():
				return false
		for f: String in ["upperarm_", "forearm_", "hand_"]:
			if not frames.has(f + side):
				return false
	return true


## The names of the pack's foot cut-outs (race.json "parts"), empty when it has none
## (core.foot_parts). See core.py, "enclosing footwear".
static func foot_parts(race: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var parts: Dictionary = race.get("parts", {})
	for n: String in FOOT_PARTS:
		if parts.has(n):
			var part: Dictionary = parts[n]
			var runs: Array = part["runs"]
			if not runs.is_empty():
				out.append(n)
	return out


## Quads with a stored cut-out's cells removed (same construction and order as
## core.cut_part): a quad that overlaps the cut-out's box is split into above, below,
## left, right of the box, then, row by row, the gaps between the cut-out's runs.
static func cut_part(quads: Array[Rect2], part: Dictionary, overlap: float = PART_OVERLAP) -> Array[Rect2]:
	var box: Rect2 = _part_bbox(part)
	var s: float = float(part["step"])
	var rows: Dictionary = {}
	var runs: Array = part["runs"]
	for run: Array in runs:
		var key: int = int(run[0])
		if not rows.has(key):
			rows[key] = []
		var row: Array = rows[key]
		row.append(Vector2(float(run[1]) * s, float(run[2]) * s))
	var out: Array[Rect2] = []
	for q: Rect2 in quads:
		if q.end.x <= box.position.x or q.position.x >= box.end.x or q.end.y <= box.position.y or q.position.y >= box.end.y:
			out.append(q)
			continue
		if q.position.y < box.position.y:
			out.append(Rect2(q.position.x, q.position.y, q.size.x, box.position.y - q.position.y))
		if q.end.y > box.end.y:
			out.append(Rect2(q.position.x, box.end.y, q.size.x, q.end.y - box.end.y))
		var ya: float = maxf(q.position.y, box.position.y)
		var yb: float = minf(q.end.y, box.end.y)
		if q.position.x < box.position.x:
			out.append(Rect2(q.position.x, ya, box.position.x - q.position.x, yb - ya))
		if q.end.x > box.end.x:
			out.append(Rect2(box.end.x, ya, q.end.x - box.end.x, yb - ya))
		var xa: float = maxf(q.position.x, box.position.x)
		var xb: float = minf(q.end.x, box.end.x)
		var j: int = floori(ya / s)
		while float(j) * s < yb:
			var ra: float = maxf(float(j) * s, ya)
			var rb: float = minf((float(j) + 1.0) * s, yb)
			var cur: float = xa
			var spans: Array = rows.get(j, [])
			spans.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
			for span: Vector2 in spans:
				if span.y <= cur or span.x >= xb:
					continue
				if span.x > cur:
					out.append(_quad(cur, ra, span.x, rb, overlap))
				cur = span.y
			if cur < xb:
				out.append(_quad(cur, ra, xb, rb, overlap))
			j += 1
	return out


## The quads the head's box is drawn with (core.head_box_quads): the box grown by
## `overlap`, minus the foot cut-outs. Empty = the pack has no head box.
static func head_box_quads(race: Dictionary, overlap: float = PART_OVERLAP) -> Array[Rect2]:
	var out: Array[Rect2] = []
	var box: Rect2 = head_box(race)
	if not box.has_area():
		return out
	out.append(box.grow(overlap))
	var parts: Dictionary = race.get("parts", {})
	for n: String in foot_parts(race):
		var part: Dictionary = parts[n]
		out = cut_part(out, part, overlap)
	return out


## True when a worn item pack of `slot` has "encloses": true (core.encloses): "head" =
## the head is not drawn (its hair is: the `hair` overlay), "feet" = the bare feet are
## not drawn.
static func encloses(items: Array[Dictionary], slot: String = "head") -> bool:
	for item: Dictionary in items:
		if bool(item.get("encloses", false)) and str(item.get("slot", "")) == slot:
			return true
	return false


## Quads with the rectangle `box` removed (same construction and order as
## core.cut_rect): a quad that overlaps it is split into above, below, left, right.
static func cut_rect(quads: Array[Rect2], box: Rect2) -> Array[Rect2]:
	var out: Array[Rect2] = []
	for q: Rect2 in quads:
		if q.end.x <= box.position.x or q.position.x >= box.end.x or q.end.y <= box.position.y or q.position.y >= box.end.y:
			out.append(q)
			continue
		if q.position.y < box.position.y:
			out.append(Rect2(q.position.x, q.position.y, q.size.x, box.position.y - q.position.y))
		if q.end.y > box.end.y:
			out.append(Rect2(q.position.x, box.end.y, q.size.x, q.end.y - box.end.y))
		var ya: float = maxf(q.position.y, box.position.y)
		var yb: float = minf(q.end.y, box.end.y)
		if q.position.x < box.position.x:
			out.append(Rect2(q.position.x, ya, box.position.x - q.position.x, yb - ya))
		if q.end.x > box.end.x:
			out.append(Rect2(box.end.x, ya, q.end.x - box.end.x, yb - ya))
	return out


## Quads with every rectangle of `rects` removed, one after the other (cut_rect).
## Animated mode cuts the deforming cells of the skin mesh (RigSkin.core_rects) out of
## the body and the bare patch with this (docs/design/rig2_skinning.md 5.1).
static func cut_rects(quads: Array[Rect2], rects: Array[Rect2]) -> Array[Rect2]:
	var out: Array[Rect2] = quads
	for r: Rect2 in rects:
		out = cut_rect(out, r)
	return out


## The quads the body polygon is drawn with (core.body_quads): the painting minus the
## open hands (`hand_parts`: both hands, or empty when the hand rig is off), minus the
## head box and minus the foot cut-outs, cut in that order. Empty = nothing to cut, the
## body is one sprite.
static func body_quads(race: Dictionary, hand_parts: Array[Dictionary]) -> Array[Rect2]:
	var size_arr: Array = race["size"]
	var size: Vector2 = Vector2(float(size_arr[0]), float(size_arr[1]))
	var rest: Array[Rect2] = []
	if hand_parts.size() == 2:
		rest = rest_quads(size, hand_parts)
	var box: Rect2 = head_box(race)
	var feet: Array[String] = foot_parts(race)
	if rest.is_empty() and not box.has_area() and feet.is_empty():
		return rest
	if rest.is_empty():
		rest.append(Rect2(Vector2.ZERO, size))
	if box.has_area():
		rest = cut_rect(rest, box)
	var parts: Dictionary = race.get("parts", {})
	for n: String in feet:
		var part: Dictionary = parts[n]
		rest = cut_part(rest, part)
	return rest


const HELD_SLOTS: Array[String] = ["main_hand", "off_hand"]


static func is_held(item: Dictionary) -> bool:
	return HELD_SLOTS.has(str(item.get("slot", "")))


## The item's hold style: item.json hold.style, else guessed from the hold block
## (shield = layered over the hand, two_handed, spear = no guard, dagger = short).
static func hold_style(item: Dictionary) -> String:
	var hold: Dictionary = item.get("hold", {})
	if hold.has("style") and str(hold["style"]) != "":
		return str(hold["style"])
	if str(hold.get("layer", "")) == "over":
		return "shield"
	if int(hold.get("hands", 1)) == 2:
		return "two_handed"
	if not bool(hold.get("guard", true)):
		return "spear"
	if float(item.get("total_length", 0.0)) <= 30.0:
		return "dagger"
	return "sword"


## Degrees between the forearm and the item's tip in the palm frame (positive = tip
## toward the character's front): item.json hold.angle, else the style's default.
static func hold_angle(item: Dictionary, skel: Dictionary) -> float:
	var hold: Dictionary = item.get("hold", {})
	if hold.has("angle"):
		return float(hold["angle"])
	var spec: Dictionary = _hold_spec(skel)
	var angles: Dictionary = spec.get("angles", {})
	return float(angles.get(hold_style(item), 0.0))


static func _hold_spec(skel: Dictionary) -> Dictionary:
	var hands: Dictionary = skel.get("hands", {})
	var spec: Dictionary = hands.get("hold", {})
	return spec


## Where the handle crosses the fist (pack px). A shaft (no guard) is held deeper.
static func hold_centre(skel: Dictionary, race: Dictionary, side: String, guard: bool) -> Vector2:
	var spec: Dictionary = _hold_spec(skel)
	var back: float = float(spec.get("back", 0.27)) if guard else float(spec.get("shaft_back", 0.6))
	var frames: Dictionary = race["frames"]
	var palm: Dictionary = frames["palm_" + side]
	var g: Dictionary = frames["grip_" + side]
	return _v(g["o"]) - _v(palm["ax"]) * (back * float(palm["ly"]))


## The race-side frame a held item's grip frame lands on (hand rig only): the handle
## crosses the fist at the hold centre, `angle` degrees from the forearm toward the
## front; a guard rests where that line leaves the fist ellipse. lx = ly = pack px per
## world px times held_scale (the item is drawn at its authored size x body_size_mod).
## Mirrors core.hold_frame.
static func hold_frame(item: Dictionary, skel: Dictionary, race: Dictionary, side: String) -> Dictionary:
	return hold_frame_at(item, skel, race, side, hold_angle(item, skel))


static func hold_frame_at(item: Dictionary, skel: Dictionary, race: Dictionary, side: String, angle_deg: float) -> Dictionary:
	var spec: Dictionary = _hold_spec(skel)
	var back: float = float(spec.get("back", 0.27))
	var across: float = float(spec.get("across", 0.92))
	var frames: Dictionary = race["frames"]
	var palm: Dictionary = frames["palm_" + side]
	var g: Dictionary = frames["grip_" + side]
	var ly: float = float(palm["ly"])
	var ax: Vector2 = _v(palm["ax"])
	var pp: Vector2 = _perp(palm) * (-1.0 if side == "l" else 1.0)
	var a: float = deg_to_rad(angle_deg)
	var d: Vector2 = ax * cos(a) + pp * sin(a)
	var hold: Dictionary = item.get("hold", {})
	var guard: bool = bool(hold.get("guard", true))
	var c: Vector2 = hold_centre(skel, race, side, guard)
	var e: float = 0.0
	if guard:
		e = ly / sqrt(pow(cos(a) / back, 2.0) + pow(sin(a) / across, 2.0))
	var o: Vector2 = c + d * e
	var s: float = held_scale(race)
	return {"o": [o.x, o.y], "ax": [d.x, d.y], "lx": float(g["lx"]) * s, "ly": float(g["ly"]) * s}


## The factor held items are drawn at on top of their authored world size: the race
## data's "held_scale" when set (RigCharacter.set_held_scale), else gameplay's
## body_size_mod for the pack's race (data/races.json, RigLibrary.body_size_mod), the
## factor the game scales the weapon holder and melee reach by. Mirrors core.held_scale.
static func held_scale(race: Dictionary) -> float:
	if race.has("held_scale"):
		return float(race["held_scale"])
	return RigLibrary.body_size_mod(str(race.get("race", race.get("id", ""))))


## Per mesh cell: 1 when the cell lies well behind the item's hold point (its grip
## frame origin: the back of the guard, or the middle of a shaft). Those cells are the
## tail, drawn at the slot's tail_z (under the fist, over the body and sleeves) when
## the item's hold says tail "under".
static func held_tail(item: Dictionary, mesh: Dictionary) -> PackedByteArray:
	var iframes: Dictionary = item["frames"]
	var f: Dictionary = iframes["grip"]
	var o: Vector2 = _v(f["o"])
	var ax: Vector2 = _v(f["ax"])
	var x0: float = float(mesh["x0"])
	var y0: float = float(mesh["y0"])
	var step: float = float(mesh["step"])
	var cells: Array = mesh["cells"]
	var out: PackedByteArray = PackedByteArray()
	out.resize(cells.size())
	var limit: float = -TAIL_BACK * float(f["lx"])
	for k: int in cells.size():
		var cell: Array = cells[k]
		var c: Vector2 = Vector2(x0 + (float(cell[0]) + 0.5) * step, y0 + (float(cell[1]) + 0.5) * step)
		out[k] = 1 if (c - o).dot(ax) < limit else 0
	return out


## How a held item is layered on this race side: Vector2i(front z, tail z); tail z
## equal to front z means the item is drawn in one piece.
static func held_layers(item: Dictionary, skel: Dictionary, race: Dictionary, side: String) -> Vector2i:
	var slot: Dictionary = slot_def(item, skel)
	var z: int = int(slot["z"])
	if not hand_rig_ok(race, side):
		return Vector2i(z, z)
	var hold: Dictionary = item.get("hold", {})
	if str(hold.get("layer", "")) == "over":
		var oz: int = int(slot.get("over_z", z))
		return Vector2i(oz, oz)
	if item.has("hold") and str(hold.get("tail", "under")) == "under":
		return Vector2i(z, int(slot.get("tail_z", z)))
	return Vector2i(z, z)


## The draw layer of a held item's `under` piece (item.json "under": {"art", "mesh"}): a
## second picture on the same frames, the part the bow arm passes OVER (a bow's string),
## drawn under the arms: the slot's under_z, else one below body_layers
## arms_over_garments. Twin of core.under_z.
static func under_z(item: Dictionary, skel: Dictionary) -> int:
	var slot: Dictionary = slot_def(item, skel)
	var layers: Dictionary = skel["body_layers"]
	return int(slot.get("under_z", int(layers["arms_over_garments"]) - 1))


## The pose a held item asks of the hand in its slot, and whether it needs both hands.
static func held_pose(item: Dictionary) -> String:
	var hold: Dictionary = item.get("hold", {})
	return str(hold.get("pose", "grip"))


static func held_two_handed(item: Dictionary) -> bool:
	var hold: Dictionary = item.get("hold", {})
	return int(hold.get("hands", 1)) == 2


## Where the second hand closes on a two-handed item held in `side`'s hand: race pack
## px in bind (hold.grip2's origin, or a legacy frames.grip2, through fit_points).
## Vector2.INF when the item has no grip2 or the race lacks that side's grip frame.
## Twin of core.grip2_point.
static func grip2_point(item: Dictionary, skel: Dictionary, race: Dictionary, side: String) -> Vector2:
	var hold: Dictionary = item.get("hold", {})
	var iframes: Dictionary = item.get("frames", {})
	var g2: Variant = hold.get("grip2", iframes.get("grip2"))
	var rframes: Dictionary = race.get("frames", {})
	if not (g2 is Dictionary) or not rframes.has("grip_" + side):
		return Vector2.INF
	var g2d: Dictionary = g2
	var fitted: PackedVector2Array = fit_points(item, skel, race, PackedVector2Array([_v(g2d["o"])]), side)
	return fitted[0]


## The bind constants of a second hand on an item held in `main` (race pack px, unit
## directions): g2 (grip2_point, Vector2.INF without one), main_centre (the main fist's
## hold centre, the item's guard rule), main_dir (hold_frame ax), off_centre (the off
## fist's hold centre, no guard: the deeper shaft hold), off_dir (the off side's
## hold_frame ax at the item's hold angle). Needs hand_rig_ok on both sides. Twin of
## core.two_hand_frames; RigPose.second_hand_flat uses them.
static func two_hand_frames(item: Dictionary, skel: Dictionary, race: Dictionary, main: String = "r") -> Dictionary:
	var off: String = "l" if main == "r" else "r"
	var hold: Dictionary = item.get("hold", {})
	var guard: bool = bool(hold.get("guard", true))
	var mf: Dictionary = hold_frame(item, skel, race, main)
	var of: Dictionary = hold_frame(item, skel, race, off)
	return {"g2": grip2_point(item, skel, race, main),
		"main_centre": hold_centre(skel, race, main, guard), "main_dir": _v(mf["ax"]),
		"off_centre": hold_centre(skel, race, off, false), "off_dir": _v(of["ax"])}


## A bow's string in race pack px, bind, held in `side` (item.json hold.string): nocks
## (PackedVector2Array, hold.string.nocks through fit_points), mid (their midpoint), n
## (unit normal of the nock line toward the hold point: a draw pulls the middle along
## -n), draw_px (hold.string.draw world px x the hold frame's pack px per world px,
## capped by hold.string.max_draw_ratio k > 1: draw_px <= half the nock spacing x
## sqrt(k^2 - 1), so no string half outgrows k x its straight length), edge_px / core_px (line widths: item px x pack px per item px). {} without a
## hold.string. Twin of core.string_frame.
static func string_frame(item: Dictionary, skel: Dictionary, race: Dictionary, side: String = "r") -> Dictionary:
	var hold: Dictionary = item.get("hold", {})
	var st_v: Variant = hold.get("string")
	if not (st_v is Dictionary):
		return {}
	var st: Dictionary = st_v
	var raw: Array = st["nocks"]
	var pts: PackedVector2Array = PackedVector2Array([_v(raw[0]), _v(raw[1])])
	var xy: PackedVector2Array = fit_points(item, skel, race, pts, side)
	var n0: Vector2 = xy[0]
	var n1: Vector2 = xy[1]
	var mid: Vector2 = (n0 + n1) * 0.5
	var d: Vector2 = n1 - n0
	var nv: Vector2 = Vector2(-d.y, d.x) / maxf(d.length(), 1e-9)
	var hf: Dictionary = hold_frame(item, skel, race, side)
	if nv.dot(_v(hf["o"]) - mid) < 0.0:
		nv = -nv
	var iframes: Dictionary = item["frames"]
	var ig: Dictionary = iframes["grip"]
	var per_item: float = float(hf["lx"]) / float(ig["lx"])
	var w: float = float(st.get("width", 0.0)) * per_item
	var draw_px: float = float(st.get("draw", 0.0)) * float(hf["lx"])
	var k: float = float(st.get("max_draw_ratio", 0.0))
	if k > 1.0:
		draw_px = minf(draw_px, d.length() * 0.5 * sqrt(k * k - 1.0))
	return {"nocks": PackedVector2Array([n0, n1]), "mid": mid, "n": nv,
		"draw_px": draw_px,
		"edge_px": w, "core_px": w * float(st.get("core", 0.4))}
