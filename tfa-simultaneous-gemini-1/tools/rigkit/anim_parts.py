"""Arm cut-outs and joint patches for the animated rig (docs/design/rig2_animation.md 2.3).

    python -m tools.rigkit.anim_parts --all                  every variant with its own labels.png
    python -m tools.rigkit.anim_parts <race>[/<variant>] ...  only these
    python -m tools.rigkit.anim_parts --check [targets]      verify, write nothing

Adds to a pack's race.json, and touches nothing else in it:

    parts.upperarm_<s>, parts.forearm_<s>   the arm label's cells of body.png. One mask is both
                                            the arm piece's draw mask and the hole cut in `Body`.
    parts.shoulder_<s>, parts.elbow_<s>     joint patches: a disc of body.png on the joint (the
                                            child frame's origin), radius cap * child ly, clipped
                                            to the silhouette. Holds pixels from both sides of the
                                            seam, so a turned arm opens no wedge.
    anim   {"version": 1, "labels_sha": <sha1 of labels.png>, "cap": {"shoulder": 1.0, "elbow": 1.0}}
           `cap` is the per-race tuning knob: edit it in the file and re-run; it is kept.
           `labels_sha` lets --check catch cut-outs that are stale after a relabel.

Same {"step", "runs"} format and PART_STEP grid as the hand and foot cut-outs (derive.hand_parts).
Variants without their own labels.png are skipped: they inherit `parts` and `anim` from their
parent. build_race.py calls `apply` at the end of a pack rebuild (then skin.apply), so a rebuild
keeps these keys; `anim` and the "skinning" block stay the file's last two keys, in that order
(build_race.tail_last), which is what --check compares bytes against.

SUPERSEDED for drawing by mesh skinning (docs/design/rig2_skinning.md, tools/rigkit/skin.py).
Who still reads what:
    the arm cut-outs and joint patches   only anim_sheet's `--cutout` mode (the before picture).
                                         The engine does not: RigCharacter builds no Arm_* or
                                         Joint_* node any more (tests/rig2_posed_test asserts it).
    this module's helpers                skin.py: _nearest_label, _runs, labels_path, labels_sha,
                                         _read_labels, _dump. They stay when the cut-outs go.
    anim.labels_sha                      --check here; the skinning block carries its own copy.
The parts.* arm keys, anim.cap and the --cutout path can be deleted together in one change.
"""
import hashlib
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import core
from .derive import PART_REACH, PART_STEP, hand_parts, label_masks

VERSION = 1
SIDES = ("l", "r")
ARM_LABELS = ("upperarm_l", "upperarm_r", "forearm_l", "forearm_r")
# joint patch -> (the child frame whose origin is the joint, the key in anim.cap)
JOINTS = {"shoulder_l": ("upperarm_l", "shoulder"), "shoulder_r": ("upperarm_r", "shoulder"),
          "elbow_l": ("forearm_l", "elbow"), "elbow_r": ("forearm_r", "elbow")}
PART_NAMES = ARM_LABELS + tuple(JOINTS)
DEFAULT_CAP = {"shoulder": 1.0, "elbow": 1.0}
SKIN_KEY = "skinning"      # race.json key of the skinning block (skin.KEY)
MIN_COVER = 0.97          # --check: share of an arm label's pixels its cut-out must hold


class AnimPartsError(Exception):
    pass


# ---------------------------------------------------------------- cell grids

def _grid_shape(shape):
    return -(-shape[0] // PART_STEP), -(-shape[1] // PART_STEP)


def _cell_counts(mask):
    """Pixels of `mask` in each PART_STEP cell (the grid starts at (0, 0), as derive.hand_parts)."""
    h, w = mask.shape
    ny, nx = _grid_shape(mask.shape)
    pad = np.zeros((ny * PART_STEP, nx * PART_STEP), np.int32)
    pad[:h, :w] = mask
    return pad.reshape(ny, PART_STEP, nx, PART_STEP).sum(axis=(1, 3))


def _runs(occ):
    """Cell occupancy -> [[row, first column, last column + 1], ...] (derive.hand_parts' runs)."""
    runs = []
    for j in np.nonzero(occ.any(axis=1))[0]:
        row = np.concatenate([[0], occ[j].astype(np.int8), [0]])
        d = np.diff(row)
        for a, b in zip(np.nonzero(d == 1)[0], np.nonzero(d == -1)[0]):
            runs.append([int(j), int(a), int(b)])
    return runs


def part_cells(part, shape):
    """A stored cut-out as cell occupancy on the grid of an image of `shape` (h, w)."""
    if int(part.get("step", PART_STEP)) != PART_STEP:
        raise AnimPartsError("cut-out stored on a %s px grid, expected %d" % (part.get("step"), PART_STEP))
    occ = np.zeros(_grid_shape(shape), bool)
    for j, a, b in part["runs"]:
        occ[j, a:b] = True
    return occ


# ---------------------------------------------------------------- the cut-outs

def _nearest_label(masks):
    """(index of the nearest label per pixel, its distance, label names). A labelled pixel is its
    own label (distance 0); the painted outline outside every label goes to the label it touches."""
    names = list(masks)
    best = None
    idx = None
    for i, name in enumerate(names):
        d = cv2.distanceTransform((~masks[name]).astype(np.uint8), cv2.DIST_L2, 5)
        if best is None:
            best, idx = d, np.zeros(d.shape, np.int32)
        else:
            closer = d < best
            best = np.where(closer, d, best)
            idx[closer] = i
    return idx, best, names


def arm_parts(labels_rgb, frames, cap=None):
    """The eight animated-mode cut-outs of a pack: {name: {"step", "runs"}}.

    labels_rgb  HxWx3 uint8 label map (RGB)
    frames      the pack's own frames (needs upperarm_<s> and forearm_<s>)
    cap         {"shoulder": k, "elbow": k}: joint patch radius in child-frame `ly`; default 1.0

    upperarm_<s> / forearm_<s>: a pixel belongs to the label it is painted as or, when it is
    outline outside every label, to the nearest label within PART_REACH. A cell goes to the arm
    label that holds most of it; a cell that already belongs to a hand or foot cut-out
    (derive.hand_parts) stays with the hand or foot, so no cell is ever drawn or cut twice.

    shoulder_<s> / elbow_<s>: every cell touched by the disc round the joint, inside the
    silhouette (the labels grown by PART_REACH, i.e. with their painted outline). These overlap
    the arm pieces and the trunk on purpose.
    """
    cap = dict(DEFAULT_CAP, **(cap or {}))
    m = label_masks(labels_rgb)
    for need in ARM_LABELS:
        if need not in m:
            raise AnimPartsError("label map has no %r region" % need)
        if need not in frames:
            raise AnimPartsError("pack has no %r frame" % need)
    shape = labels_rgb.shape[:2]
    idx, dist, names = _nearest_label(m)
    near = dist <= PART_REACH

    taken = np.zeros(_grid_shape(shape), bool)       # cells of the hand and foot cut-outs
    for prefix in ("hand_", "foot_"):
        for part in hand_parts(labels_rgb, prefix).values():
            taken |= part_cells(part, shape)

    counts = np.stack([_cell_counts(near & (idx == names.index(n))) for n in ARM_LABELS])
    winner = counts.argmax(axis=0)                   # ties go to the first of ARM_LABELS
    free = (counts.max(axis=0) > 0) & ~taken
    out = {}
    for i, n in enumerate(ARM_LABELS):
        out[n] = {"step": PART_STEP, "runs": _runs(free & (winner == i))}

    yy, xx = np.mgrid[0:shape[0], 0:shape[1]]
    for name, (child, key) in JOINTS.items():
        f = frames[child]
        r = float(cap[key]) * float(f["ly"])
        disc = (xx + 0.5 - f["o"][0]) ** 2 + (yy + 0.5 - f["o"][1]) ** 2 <= r * r
        out[name] = {"step": PART_STEP, "runs": _runs(_cell_counts(disc & near) > 0)}
    return {n: out[n] for n in PART_NAMES}


# ---------------------------------------------------------------- race.json

def labels_path(folder, own):
    name = own.get("labels")
    if not name:
        return None
    p = os.path.join(folder, name)
    return p if os.path.exists(p) else None


def _read_labels(path):
    with open(path, "rb") as f:
        raw = f.read()
    if raw.startswith(b"version https://git-lfs"):
        raise AnimPartsError("%s is a git-lfs stub: run `git lfs checkout Rigs`" % path)
    return raw


def labels_sha(path):
    return hashlib.sha1(_read_labels(path)).hexdigest()


def apply(own, labels_rgb, path):
    """Add the eight cut-outs and the `anim` block to a pack's own race.json data, in place.
    An existing anim.cap is kept and used. The new keys always go last (in `parts`, and `anim`
    in the file), whether this runs alone or at the end of build_race.build, so both write the
    same bytes. Returns `own`."""
    old = own.get("anim") or {}
    cap = dict(DEFAULT_CAP)
    for k, v in (old.get("cap") or {}).items():
        cap[k] = float(v)
    new = arm_parts(labels_rgb, own.get("frames", {}), cap)
    parts = own.get("parts")
    if parts is None:
        parts = own["parts"] = {}
    for n in PART_NAMES:
        parts.pop(n, None)
    parts.update(new)
    own.pop("anim", None)
    own["anim"] = {"version": VERSION, "labels_sha": labels_sha(path), "cap": cap}
    if SKIN_KEY in own:
        # tools/rigkit/skin.py's block stays the file's last key, whichever tool ran last
        own[SKIN_KEY] = own.pop(SKIN_KEY)
    return own


def _dump(data):
    """The bytes core.save_json writes."""
    import json
    return (json.dumps(data, indent=1) + "\n").encode("utf-8")


def _load_pack(race, variant):
    folder = core.race_dir(race, variant)
    path = os.path.join(folder, "race.json")
    own = core.load_json(path)
    lp = labels_path(folder, own)
    if lp is None:
        return path, own, None, None
    _read_labels(lp)
    lab = np.array(Image.open(lp).convert("RGB"))
    return path, own, lp, lab


def build(race, variant):
    """Write one pack. Returns a message, or None when the variant has no labels of its own."""
    path, own, lp, lab = _load_pack(race, variant)
    if lp is None:
        return None
    apply(own, lab, lp)
    core.save_json(path, own)
    return "%d cut-outs, cap %s" % (len(PART_NAMES), own["anim"]["cap"])


def check(race, variant):
    """Problems with one pack's stored cut-outs ([] = fine; None = no labels, nothing to check)."""
    path, own, lp, lab = _load_pack(race, variant)
    if lp is None:
        return None
    bad = []
    parts = own.get("parts", {})
    anim = own.get("anim")
    shape = lab.shape[:2]
    if list(own.get("size", [])) != [shape[1], shape[0]]:
        bad.append("labels.png is %dx%d, race.json size is %s" % (shape[1], shape[0], own.get("size")))
    if not isinstance(anim, dict):
        bad.append("no anim block")
    else:
        if anim.get("version") != VERSION:
            bad.append("anim.version is %r, expected %d" % (anim.get("version"), VERSION))
        if anim.get("labels_sha") != labels_sha(lp):
            bad.append("anim.labels_sha does not match labels.png: the cut-outs are stale")
        c = anim.get("cap")
        if not isinstance(c, dict) or sorted(c) != sorted(DEFAULT_CAP) or not all(float(v) > 0 for v in c.values()):
            bad.append("anim.cap must be {shoulder, elbow} > 0, is %r" % (c,))
    cells = {}
    for n in PART_NAMES:
        if n not in parts or not parts[n].get("runs"):
            bad.append("parts.%s is missing or empty" % n)
        else:
            cells[n] = part_cells(parts[n], shape)
    if bad:
        return bad
    masks = label_masks(lab)
    other = np.zeros(_grid_shape(shape), bool)
    for n, part in parts.items():
        if n.startswith("hand_") or n.startswith("foot_"):
            hit = int((cells_any(cells, ARM_LABELS) & part_cells(part, shape)).sum())
            if hit:
                bad.append("arm cut-outs overlap parts.%s in %d cells" % (n, hit))
            other |= part_cells(part, shape)
    for i, a in enumerate(ARM_LABELS):
        for b in ARM_LABELS[i + 1:]:
            hit = int((cells[a] & cells[b]).sum())
            if hit:
                bad.append("parts.%s and parts.%s share %d cells" % (a, b, hit))
    for n in ARM_LABELS:
        # the label's pixels outside hand/foot cells and outside cells another arm label won
        px = _cell_counts(masks[n])
        rival = cells_any(cells, [o for o in ARM_LABELS if o != n]) | other
        mine = int(px[~rival].sum())
        held = int(px[cells[n]].sum())
        if mine and held < MIN_COVER * mine:
            bad.append("parts.%s holds %d of the %d %s pixels it should" % (n, held, mine, n))
        if held < 0.5 * int(px.sum()):
            bad.append("parts.%s holds under half of the %s label (%d of %d px)" % (n, n, held, int(px.sum())))
    for n, (child, _) in JOINTS.items():
        f = own["frames"][child]
        j, i = int(f["o"][1]) // PART_STEP, int(f["o"][0]) // PART_STEP
        if not (0 <= j < cells[n].shape[0] and 0 <= i < cells[n].shape[1] and cells[n][j, i]):
            bad.append("parts.%s does not cover its joint (%s origin %s)" % (n, child, f["o"]))
    # a re-run must write the very same file
    with open(path, "rb") as fh:
        raw = fh.read()
    again = apply(core.load_json(path), lab, lp)
    if _dump(again) != raw:
        bad.append("a re-run would change race.json (not byte-stable): run anim_parts for this pack")
    return bad


def cells_any(cells, names):
    out = None
    for n in names:
        out = cells[n].copy() if out is None else (out | cells[n])
    return out


def main(argv=None):
    args = list(argv if argv is not None else sys.argv[1:])
    checking = "--check" in args
    everything = "--all" in args
    args = [a for a in args if a not in ("--check", "--all")]
    unknown = [a for a in args if a.startswith("-")]
    if unknown or not (args or everything or checking):
        print(__doc__)
        return 2
    targets = [tuple(a.split("/")) if "/" in a else (a, None) for a in args]
    todo = [(r, v) for r, v in core.list_races()
            if not targets or (r, v) in targets or (r, None) in targets]
    if not todo:
        print("no pack matches %s" % " ".join(args))
        return 2
    done = skipped = failed = 0
    for r, v in todo:
        name = r + "/" + v
        try:
            res = (check if checking else build)(r, v)
        except (AnimPartsError, FileNotFoundError, KeyError) as e:
            failed += 1
            print("[FAIL] %-34s %s" % (name, e))
            continue
        if res is None:
            skipped += 1
            continue
        if checking and res:
            failed += 1
            for line in res:
                print("[FAIL] %-34s %s" % (name, line))
            continue
        done += 1
        if not checking:
            print("[ok ] %-34s %s" % (name, res))
    print("anim_parts %s: %d packs %s, %d skipped (no labels of their own), %d failed"
          % ("--check" if checking else "build", done, "ok" if checking else "written", skipped, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
