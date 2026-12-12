"""Generated paint for creature packs (docs/design/rig2_creatures.md 3): the ONLY creature
module that calls an art model. It writes SOURCE files only, into <pack>/paint/ (install),
and candidates, guides, prompts and the call log into tools/rigkit/out/creatures/<id>/paint/.
creature_build turns the sources into the pack (creature_art); nothing here edits built files.

    python -m tools.rigkit.creature_paint probe                      key check, 0 generations
    python -m tools.rigkit.creature_paint guide <job> [--pack wolf]  write the job's guide images
    python -m tools.rigkit.creature_paint gen <job> --n 3 --tag a [--prompt A] [--note "..."]
    python -m tools.rigkit.creature_paint fix <job> <candidate.png> --tag f --note "one change"
    python -m tools.rigkit.creature_paint fit <job> <candidate.png>  preview the fitted result
    python -m tools.rigkit.creature_paint install <job> <candidate.png>
    python -m tools.rigkit.creature_paint corpse-fit [<candidate.png>]   measure and print `place`
    python -m tools.rigkit.creature_paint sheet <job>                contact sheet of candidates
    python -m tools.rigkit.creature_paint review <asset> [--unset]   mark an asset reviewed by the user
    python -m tools.rigkit.creature_paint count

Jobs: jaw, legs, trunk, corpse. Prompts are POSITIVE ONLY (an image model latches onto
anything a sentence tries to rule out). The painting is always sent as the style reference.
The model call is gen_overhead.generate (gemini-3-pro-image, 16:9, key from the environment);
this module imports `generate` and `_part` from it and carries its own retry ladder (importing
gen_plan would pull in the humanoid planner). The key is never printed, logged or written.
Every HTTP attempt that could return an image is counted in calls.json, failed ones included;
BUDGET is the hard stop.
"""
import argparse
import hashlib
import json
import math
import os
import re
import sys
import time
import urllib.error
import urllib.request

import cv2
import numpy as np
from PIL import Image

from . import core
from . import creature_art as ca
from . import tree_pose as tp
from . import tree_skin as ts
from .gen_overhead import MODELS, _part, generate

OUT = os.path.join(core.ROOT, "tools", "rigkit", "out", "creatures")
BUDGET = 40
CAPS = {"jaw": 8, "legs": 7, "trunk": 5, "corpse": 14}
RETRY_CODES = (402, 429, 500, 502, 503, 504)
RETRY_WAITS = (5, 20, 60)
GROUND = (140, 140, 140)
GUIDE = (1376, 774)          # 16:9, the long side the references are sent at
MAX_SIDE = 1376
LEG_ZOOM = 3.5
GUIDE_HIDDEN = 0.9           # units of upright hidden leg the legs guide asks for (the build may use less, and lean it)
PLACEHOLDER = (86, 140, 204)
RIM_PX = 2.5                 # pack px of ink laid on a fitted leg's silhouette edge
RIM_INK = 0.9                # its strength at the edge
LEG_EDGE = 0.07              # units the fitted leg may reach past the guide shape (its outline)
TONE_BLEND_PX = 12.0         # pack px over which the foot's tone shift hands over to the upper leg's
ASSETS = {"jaw": "jaw_src.png", "legs": "legs_under.png", "trunk": "trunk_under.png", "corpse": "corpse_src.png"}

# Every prompt is a TEMPLATE: the animal comes from the pack's build.json `paint` block, never
# from this file. PAINT_KEYS lists what a pack must supply (see doc 12.7); a missing key stops
# the run before any call. Templates stay POSITIVE ONLY.
PAINT_KEYS = {
    "subject": "the animal with its article and colour, e.g. 'a grey wolf'",
    "palette": "the palette in two or three words, e.g. 'cool grey'",
    "coat": "what covers it, e.g. 'grey fur'",
    "strokes": "how the painting draws the coat, e.g. 'short layered fur strokes'",
    "spine_strokes": "the strokes along the back, e.g. 'layered chevron fur strokes'",
    "foot": "one extremity, e.g. 'paw' or 'hoof'",
    "feet": "its plural, e.g. 'paws'",
    "feet_tone": "the extremities' colour, e.g. 'light cream'",
    "mouth": "what the open mouth shows, tongue to teeth, as one clause",
    "chin": "what frames the open mouth, e.g. 'a rim of dark grey chin fur'",
}

PROMPTS = {
    "jaw": {
        "P2": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead, nose pointing down. "
            "Image 2 shows its head from the same overhead camera, with a flat blue placeholder where the open lower jaw "
            "slides forward from under the muzzle during a bite. Paint that lower jaw as its own sprite piece by the same "
            "artist, alone, large and centred, seen from directly overhead and pointing straight down: a long narrow "
            "tapering lower jaw with its rounded tip at the bottom, widest at the top where it ends in a flat straight cut. "
            "The inside of the open mouth faces the camera: {mouth}, all framed by {chin}. Use the same thick dark outline, "
            "the same {strokes}, the same {palette} palette and the same soft even overhead light as image 1. Flat uniform "
            "mid-grey background, RGB 140 140 140, filling the whole canvas edge to edge, with a clear band of background "
            "all around the piece."),
        "P1": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead, nose pointing down. "
            "Image 2 is a close view of its head with a flat blue placeholder under the muzzle. Repaint image 2 with the "
            "animal biting: keep the head, ears, eyes and muzzle exactly as they are, and replace the blue placeholder with "
            "its open lower jaw pushed forward past the nose: a narrow tapering jaw showing {mouth}, rimmed with {chin}. "
            "Same thick dark outline, same {strokes}, same {palette} palette, same soft even "
            "overhead light, same flat mid-grey background RGB 140 140 140."),
    },
    "legs": {
        "A": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead. Image 2 is a parts sheet "
            "cut from the same painting: its four {feet} with their lower legs, each one below a flat blue placeholder bar "
            "that marks the upper leg normally tucked under the body. Repaint image 2 keeping its layout, scale and all "
            "four painted {feet} exactly where they are, and turn every blue bar into the painted upper leg that continues "
            "that limb: a furry leg of the same width as the bar, seen from directly overhead, covered in the same {coat} "
            "with {strokes} running down the limb toward the {foot}, the same thick dark outline along "
            "both sides, a softly rounded top end, the same {palette} palette and the same soft even overhead light as "
            "image 1, joining the {foot} below it smoothly. Keep the flat uniform mid-grey background, RGB 140 140 140, "
            "everywhere around the four legs."),
        "C": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead. Image 2 is a parts sheet "
            "cut from the same painting: its four {feet}, each one joined to a flat blue placeholder shape that marks the "
            "rest of that leg, normally tucked under the body. Repaint image 2 keeping its layout, scale and all four "
            "painted {feet} exactly where they are, and turn every blue shape into the painted leg that continues that "
            "limb, filling the blue shape exactly: a leg seen from directly overhead, thicker at its top end and narrowing "
            "toward the {foot}, covered in {coat} painted as crisp separate locks with thin dark lines between them, the "
            "locks pointing down the limb toward the {foot}, exactly like the coat in image 1, with the same thick dark "
            "outline along both sides and around the rounded top end, the same {palette} palette and the same soft even "
            "overhead light as image 1. Where a blue shape runs beside a {foot}, paint the hidden side of that {foot} in "
            "the {foot}'s own {feet_tone} colour, so the {foot} and its leg read as one continuous limb. Keep the flat "
            "uniform mid-grey background, RGB 140 140 140, everywhere around the four legs."),
    },
    "trunk": {
        "B": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead, nose pointing down. "
            "Image 2 is its body from the same painting, turned so the neck is at the right, with the head and the tail "
            "lifted away, leaving flat blue placeholder areas at the neck and at the rump. Repaint image 2 keeping the "
            "painted body exactly as it is and turn the blue areas into the {coat} that continues underneath: the neck "
            "narrowing toward the right, the rump rounding off at the left, in the same {coat} with {spine_strokes} "
            "following the spine, the same thick dark outline, the same {palette} palette and soft even overhead "
            "light as image 1. Keep the flat uniform mid-grey background, RGB 140 140 140."),
    },
    "corpse": {
        "A": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead. Paint the same animal, by the "
            "same artist, lying dead on its side on the ground, seen from the same directly-overhead camera. Image 2 is "
            "the layout: match its position, size and where the head, legs and tail fall. The animal lies flat on its side: "
            "its flank faces the camera, the spine runs along the top edge of the body, the pale belly and the inner "
            "sides of the legs face the bottom of the picture. All four legs lie stretched toward the bottom, relaxed, in "
            "two loose pairs, {feet} {feet_tone} like image 1. The head rests on its cheek in profile at the right, pointing "
            "to the lower right, the visible eye gently closed as a soft dark line, one ear in profile, the mouth resting "
            "slightly open. The tail lies limp at the left, curving upward. Use the same thick dark outline, the same "
            "{spine_strokes}, the {palette} palette of image 3, the same soft even overhead light. Flat "
            "uniform mid-grey background, RGB 140 140 140, filling the whole canvas edge to edge, the animal whole and "
            "centred with a clear band of background on every side. Peaceful, still, intact coat."),
        "B": (
            "Image 1 is a hand-painted game sprite of {subject} seen from directly overhead. Image 2 shows the same "
            "sprite collapsed on the ground. Repaint image 2 as a finished painting by the same artist of this animal lying "
            "dead on its side, seen from the same directly-overhead camera, keeping the position and size of image 2. The "
            "animal lies flat on its side: its flank faces the camera, the spine runs along the top edge of the body, the "
            "pale belly and the inner sides of the legs face the bottom of the picture. All four legs lie stretched "
            "toward the bottom, relaxed, in two loose pairs, {feet} {feet_tone} like image 1. The head rests on its cheek in "
            "profile at the right, pointing to the lower right, the visible eye gently closed as a soft dark line, one ear "
            "in profile, the mouth resting slightly open. The tail lies limp at the left, curving upward. Use the same "
            "thick dark outline, the same {spine_strokes}, the same {palette} palette and soft even overhead "
            "light as image 1. Flat uniform mid-grey background, RGB 140 140 140, filling the whole canvas edge to edge, "
            "the animal whole and centred with a clear band of background on every side. Peaceful, still, intact coat."),
    },
}
FIX_PROMPT = ("Image 1 is a hand-painted game sprite of {subject} seen from directly overhead. Image 2 is a painting by "
              "the same artist. Repaint image 2 exactly as it is, same layout, size, style, outline and flat mid-grey "
              "background RGB 140 140 140, with this one change: ")


def paint_words(pack_id, variant="default"):
    """The pack's `paint` block (build.json). Raises SystemExit naming what is missing: a prompt
    is never sent with another animal's words in it."""
    b = core.load_json(os.path.join(tp.pack_dir(pack_id, variant), "build.json"))
    words = b.get("paint", {})
    missing = [k for k in PAINT_KEYS if not str(words.get(k, "")).strip()]
    if missing:
        raise SystemExit("FAIL %s/%s build.json has no `paint.%s`: the prompts take the animal from the pack.\n%s"
                         % (pack_id, variant, "`, `paint.".join(missing),
                            "\n".join("  paint.%s: %s" % (k, PAINT_KEYS[k]) for k in missing)))
    return {k: str(words[k]).strip() for k in PAINT_KEYS}


def prompt_text(pack_id, job, name):
    return PROMPTS[job][name].format(**paint_words(pack_id))


# ------------------------------------------------------------------------------- paths

def out_dir(pack_id):
    d = os.path.join(OUT, pack_id, "paint")
    os.makedirs(d, exist_ok=True)
    return d


def paint_dir(pack_id, variant="default"):
    d = os.path.join(tp.pack_dir(pack_id, variant), ca.PAINT_DIR)
    os.makedirs(d, exist_ok=True)
    return d


def calls_path(pack_id):
    return os.path.join(out_dir(pack_id), "calls.json")


def load_calls(pack_id):
    p = calls_path(pack_id)
    return core.load_json(p) if os.path.exists(p) else {"budget": BUDGET, "calls": []}


def save_calls(pack_id, data):
    tp.write_text(calls_path(pack_id), json.dumps(data, indent=1) + "\n")


def spent(data, job=None):
    return sum(int(c.get("attempts", 1)) for c in data["calls"] if job is None or c["job"] == job)


def sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]


def http_code(err):
    m = re.search(r"HTTP (\d{3})", str(err or ""))
    return int(m.group(1)) if m else None


def safe_error(err):
    """An error for the log: the HTTP code or the first words, never a header."""
    s = str(err or "")
    code = http_code(s)
    return ("HTTP %d" % code) if code else s[:80]


# -------------------------------------------------------------------------------- probe

def probe():
    """GET /v1beta/models with the key in a header: 0 generations. Prints the status only."""
    key = os.environ.get("GEMINI_API_KEY")
    if not key:
        print("FAIL GEMINI_API_KEY is not set: stop (no other provider is used)")
        return 1
    req = urllib.request.Request("https://generativelanguage.googleapis.com/v1beta/models?pageSize=200",
                                 headers={"x-goog-api-key": key})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            data = json.load(r)
    except urllib.error.HTTPError as e:
        print("FAIL models list: HTTP %d" % e.code)
        return 1
    except Exception as e:  # network
        print("FAIL models list: %s" % type(e).__name__)
        return 1
    names = [m.get("name", "").split("/")[-1] for m in data.get("models", [])]
    have = [m for m in MODELS if m in names]
    print("ok   key accepted, %d models listed, image models present: %s" % (len(names), ", ".join(have) or "none of %s" % (MODELS,)))
    return 0 if have else 1


# ------------------------------------------------------------------------------- guides

def _canvas():
    return np.full((GUIDE[1], GUIDE[0], 3), GROUND, np.uint8)


def _over_ground(rgba, ground=GROUND):
    a = rgba[:, :, 3:4].astype(np.float32) / 255.0
    return np.clip(np.round(rgba[:, :, :3] * a + np.array(ground, np.float32) * (1 - a)), 0, 255).astype(np.uint8)


def _save(pack_id, name, img):
    p = os.path.join(out_dir(pack_id), name)
    Image.fromarray(img).save(p)
    return p


def _pack_stuff(pack_id, variant="default"):
    from . import creature_build as cb
    _, info = cb.build(pack_id, variant, write=False, verbose=False)
    return info


def guide_ref(pack_id, info):
    """The painting itself, sent as the style reference."""
    return _save(pack_id, "guide_ref.png", info["rgb"])


def guide_jaw(pack_id, info):
    pack = info["pack"]
    rgba = info["rgba"]
    spec = info["build"]["layers"]["jaw"]
    y0 = 540
    z = 4
    pad = 60
    crop = np.pad(rgba[y0:], ((0, pad), (0, 0), (0, 0)))
    big = np.clip(cv2.resize(ca._premul(crop), None, fx=z, fy=z, interpolation=cv2.INTER_CUBIC), 0.0, 1.0)
    # the flat placeholder jaw, slid 46 px forward of its tucked place, drawn UNDER the head
    tip = np.array([spec["tip"][0] - pack["crop"][0], spec["tip"][1] - pack["crop"][1] - y0 + 46.0])
    w2 = float(spec["width_px"]) / 2.0
    poly = np.array([[tip[0] - w2 - 3, tip[1] - 90], [tip[0] + w2 + 3, tip[1] - 90], [tip[0] + w2, tip[1] - 30],
                     [tip[0] + 7, tip[1] - 3], [tip[0], tip[1]], [tip[0] - 7, tip[1] - 3], [tip[0] - w2, tip[1] - 30]]) * z
    under = np.full(big.shape[:2] + (3,), GROUND, np.uint8)
    cv2.fillPoly(under, [poly.astype(np.int32)], PLACEHOLDER, cv2.LINE_AA)
    img = np.clip(np.round(big[:, :, :3] * 255.0 + under * (1.0 - big[:, :, 3:4])), 0, 255).astype(np.uint8)
    h, w = img.shape[:2]
    cw = int(round(h * 16 / 9.0))
    canvas = np.full((h, cw, 3), GROUND, np.uint8)
    x = (cw - w) // 2
    canvas[:, x:x + w] = img
    return [guide_ref(pack_id, info), _save(pack_id, "guide_jaw_head.png", canvas)]


def guide_capsule(pack, lab_idx, flab, bone, u, spec=None):
    """The upright shape the legs guide shows: its rounded top ends at least GUIDE_HIDDEN units
    behind the paint (a little past the build's own hidden length), with the build's taper and
    the widening beside the paw."""
    sp = ca.leg_spec(spec or {}, bone)
    hw = ca.leg_capsule(pack, lab_idx, flab, bone, 1.0)["hw"]
    hidden = max(GUIDE_HIDDEN, float(sp.get("hidden_len", 0.0)) + 0.1) * u
    return ca.leg_capsule(pack, lab_idx, flab, bone, hidden - hw, 0.0, float(sp.get("taper", 1.0)), float(sp.get("paw_in", 0.0)) * u)


def layout_path(pack_id, job, candidate=None, tag=None):
    """The layout a candidate was generated from: saved per tag at gen time (the guide of the
    day may since have changed with the build's polygons)."""
    if candidate:
        tag = re.sub(r"_\d+$", "", os.path.splitext(os.path.basename(candidate))[0])[len(job) + 1:]
    return os.path.join(out_dir(pack_id), "%s_%s.layout.json" % (job, tag))


def legs_layout(info):
    """Per leg: the pack-px box of its painted part plus its hidden bar, and where that box
    sits (scaled LEG_ZOOM) on the guide canvas."""
    pack, family = info["pack"], info["family"]
    idx = ts.label_index(family)
    flab = ca.full_labels(info["rgba"], info["labc"])
    spec = info["build"]["layers"]["legs"]
    u = float(pack["unit"])
    legs = [b["name"] for b in family["bones"] if b.get("tier") == "legs" and b["name"] in pack["frames"]]
    order = sorted(legs, key=lambda n: (0 if n[4] == "r" else 1, pack["frames"][n]["o"][0]))
    cells = []
    cw = GUIDE[0] // len(order)
    for i, n in enumerate(order):
        cap = guide_capsule(pack, idx[n], flab, n, u, spec)              # upright: fit_legs leans the repaint
        m, _, _ = ca.capsule_mask(flab.shape, cap)
        own = flab == idx[n]
        ys, xs = np.nonzero(m | own)
        box = [int(xs.min()) - 6, int(ys.min()) - 6, int(xs.max()) + 7, int(ys.max()) + 7]
        bw, bh = (box[2] - box[0]) * LEG_ZOOM, (box[3] - box[1]) * LEG_ZOOM
        at = [int(round(i * cw + (cw - bw) / 2.0)), int(round((GUIDE[1] - bh) / 2.0))]
        cells.append({"bone": n, "box": box, "at": at, "zoom": LEG_ZOOM})
    return cells


def guide_legs(pack_id, info):
    pack, family = info["pack"], info["family"]
    idx = ts.label_index(family)
    rgba = info["rgba"]
    flab = ca.full_labels(rgba, info["labc"])
    spec = info["build"]["layers"]["legs"]
    u = float(pack["unit"])
    canvas = _canvas().astype(np.float32)
    cells = legs_layout(info)
    for c in cells:
        n = c["bone"]
        x0, y0, x1, y1 = c["box"]
        cap = guide_capsule(pack, idx[n], flab, n, u, spec)
        m, _, _ = ca.capsule_mask(flab.shape, cap)
        own = flab == idx[n]
        tile = np.zeros((y1 - y0, x1 - x0, 4), np.uint8)
        bar = (m & ~own)[y0:y1, x0:x1]
        tile[bar] = PLACEHOLDER + (255,)
        o = own[y0:y1, x0:x1]
        tile[o] = rgba[y0:y1, x0:x1][o]
        z = c["zoom"]
        big = cv2.resize(ca._premul(tile), None, fx=z, fy=z, interpolation=cv2.INTER_CUBIC)
        big = np.clip(big, 0.0, 1.0)
        h, w = big.shape[:2]
        ax, ay = c["at"]
        roi = canvas[ay:ay + h, ax:ax + w]
        roi[:] = big[:, :, :3] * 255.0 + roi * (1.0 - big[:, :, 3:4])
    tp.write_text(os.path.join(out_dir(pack_id), "guide_legs.json"), json.dumps({"size": list(GUIDE), "cells": cells}, indent=1) + "\n")
    return [guide_ref(pack_id, info), _save(pack_id, "guide_legs.png", np.clip(np.round(canvas), 0, 255).astype(np.uint8))]


def guide_trunk(pack_id, info):
    family = info["family"]
    rgba = info["rgba"]
    tiers = ca.tier_map(family, ca.full_labels(rgba, info["labc"]))
    tz = ca.tier_z(family)
    L = {x["name"]: x for x in info["layers"]}["trunk"]
    img = np.zeros_like(rgba)
    img[L["under"]] = PLACEHOLDER + (255,)
    own = tiers == tz["trunk"]
    img[own] = rgba[own]
    rgb = _over_ground(img)
    rot = np.rot90(rgb, k=1)                    # head right: landscape
    z = min(GUIDE[0] / float(rot.shape[1] + 40), GUIDE[1] / float(rot.shape[0] + 40))
    big = cv2.resize(np.ascontiguousarray(rot), None, fx=z, fy=z, interpolation=cv2.INTER_CUBIC)
    canvas = _canvas()
    y = (GUIDE[1] - big.shape[0]) // 2
    x = (GUIDE[0] - big.shape[1]) // 2
    canvas[y:y + big.shape[0], x:x + big.shape[1]] = big
    tp.write_text(os.path.join(out_dir(pack_id), "guide_trunk.json"),
                  json.dumps({"size": list(GUIDE), "zoom": z, "at": [x, y], "rot90": 1}, indent=1) + "\n")
    return [guide_ref(pack_id, info), _save(pack_id, "guide_trunk.png", canvas)]


def hold_render(pack_id, variant="default"):
    """The death clip's settled pose, skinned (no corpse), as straight RGBA on a pack-px box.
    Returns (rgba, box)."""
    from . import creature_sheet as cs
    rig = cs.Rig(pack_id, variant)
    clip = rig.clips["clips"]["death"]
    s = tp.sample(rig.clips, "death", float(clip["length"]))
    _, pts = rig.pose(s)
    lo = np.floor(pts.min(axis=0)).astype(int) - 40
    hi = np.ceil(pts.max(axis=0)).astype(int) + 40
    box = (int(lo[0]), int(lo[1]), int(hi[0]), int(hi[1]))
    img, _ = cs.render(rig, s, box, 1.0)
    return ca._unpremul(img), box


def palette_chips(rgba):
    op = rgba[:, :, 3] == 255
    px = rgba[op][:, :3].astype(np.float32)
    lum = px.mean(axis=1)
    return [np.median(px[(lum >= np.percentile(lum, a)) & (lum <= np.percentile(lum, b))], axis=0)
            for a, b in ((0, 6), (6, 20), (20, 35), (35, 50), (50, 65), (65, 80), (80, 93), (93, 100))]


def guide_corpse(pack_id, info):
    pack = info["pack"]
    rgba = info["rgba"]
    u = float(pack["unit"])
    # g_ref: the painting turned a quarter left (head right), so every image shares one frame
    ref = np.rot90(info["rgb"], k=1)
    p_ref = _save(pack_id, "guide_corpse_ref.png", np.ascontiguousarray(ref))
    # g_pose: the death hold pose, turned the same way
    hold, box = hold_render(pack_id)
    rot = np.ascontiguousarray(np.rot90(_over_ground(hold), k=1))
    z = min(GUIDE[0] * 0.92 / rot.shape[1], GUIDE[1] * 0.92 / rot.shape[0])
    big = cv2.resize(rot, None, fx=z, fy=z, interpolation=cv2.INTER_CUBIC)
    canvas = _canvas()
    y = (GUIDE[1] - big.shape[0]) // 2
    x = (GUIDE[0] - big.shape[1]) // 2
    canvas[y:y + big.shape[0], x:x + big.shape[1]] = big
    p_pose = _save(pack_id, "guide_corpse_pose.png", canvas)
    chips = palette_chips(rgba)
    sw = _canvas()
    cwid = GUIDE[0] // 8
    for i, c in enumerate(chips):
        sw[GUIDE[1] // 4:GUIDE[1] * 3 // 4, i * cwid + 20:(i + 1) * cwid - 20] = np.round(c).astype(np.uint8)
    p_sw = _save(pack_id, "guide_corpse_swatch.png", sw)
    # g_block: a flat side-lying layout, head right, spine on top, legs down, belly band lighter
    k = 1.56                                   # guide px per pack px
    dark, mid, light, cream, ink = chips[1], chips[3], chips[6], chips[7], chips[0]
    blk = _canvas()
    m = pack["measure"]
    body_len = float(m["nose_to_tail_base_px"]) * k            # tail base to nose
    tail_len = float(m["length_px"] - m["nose_to_tail_base_px"]) * k
    x_tail0 = (GUIDE[0] - (body_len + tail_len)) / 2.0
    xb0 = x_tail0 + tail_len                   # tail base
    trunk_len = float(pack["cuts"]["neck"] - pack["cuts"]["tail_base"]) * k
    depth = 1.9 * u * k                        # a side view is deeper than the back is wide
    top = GUIDE[1] * 0.16
    cy = top + depth / 2.0

    def col(c):
        return [int(round(float(v))) for v in c]

    def poly(pts, c):
        cv2.fillPoly(blk, [np.array(pts, np.int32)], col(c), cv2.LINE_AA)
        cv2.polylines(blk, [np.array(pts, np.int32)], True, col(ink), 5, cv2.LINE_AA)

    leg = 1.6 * u * k
    lw = 0.34 * u * k
    for fx, lean in ((0.10, -0.12), (0.24, 0.10), (0.78, -0.10), (0.93, 0.14)):
        x = xb0 + trunk_len * fx
        y0 = cy + depth * 0.2
        y1 = top + depth + leg * 0.78
        dx = lean * leg
        poly([(x - lw, y0), (x + lw, y0), (x + lw * 0.8 + dx, y1), (x - lw * 0.8 + dx, y1)], mid)
        poly([(x - lw * 0.9 + dx, y1 - lw * 0.4), (x + lw * 0.9 + dx, y1 - lw * 0.4), (x + lw + dx * 1.1, y1 + lw * 1.4),
              (x - lw + dx * 1.1, y1 + lw * 1.4)], cream)
    # tail: limp, curving up at the left
    poly([(xb0 + 10, top + depth * 0.18), (xb0 - tail_len * 0.5, top + depth * 0.05), (xb0 - tail_len * 0.95, top - depth * 0.28),
          (xb0 - tail_len * 0.6, top + depth * 0.42), (xb0 + 10, top + depth * 0.55)], dark)
    # trunk and belly band
    trunk = cv2.ellipse2Poly((int(xb0 + trunk_len / 2.0), int(cy)), (int(trunk_len / 2.0 + 14), int(depth / 2.0)), 0, 0, 360, 6)
    poly(trunk, mid)
    belly = cv2.ellipse2Poly((int(xb0 + trunk_len / 2.0), int(cy + depth * 0.30)), (int(trunk_len * 0.40), int(depth * 0.17)), 0, 0, 360, 6)
    cv2.fillPoly(blk, [belly], col(light), cv2.LINE_AA)
    # head in profile at the right, pointing lower right
    hx = xb0 + trunk_len - 6
    head_len = body_len - trunk_len
    hy = cy - depth * 0.05
    poly([(hx, hy - depth * 0.34), (hx + head_len * 0.45, hy - depth * 0.30), (hx + head_len * 0.98, hy + depth * 0.22),
          (hx + head_len * 0.93, hy + depth * 0.36), (hx + head_len * 0.40, hy + depth * 0.40), (hx, hy + depth * 0.36)], dark)
    poly([(hx + head_len * 0.14, hy - depth * 0.33), (hx + head_len * 0.26, hy - depth * 0.62), (hx + head_len * 0.40, hy - depth * 0.31)], mid)
    p_blk = _save(pack_id, "guide_corpse_block.png", blk)
    tp.write_text(os.path.join(out_dir(pack_id), "guide_corpse.json"),
                  json.dumps({"size": list(GUIDE), "px_per_pack_px": k, "pose_zoom": z, "pose_box": list(box)}, indent=1) + "\n")
    return [p_ref, p_blk, p_pose, p_sw]


GUIDES = {"jaw": guide_jaw, "legs": guide_legs, "trunk": guide_trunk, "corpse": guide_corpse}
# which guide images each prompt sends, in order (image 1, 2, ...)
SENDS = {("jaw", "P2"): (0, 1), ("jaw", "P1"): (0, 1), ("legs", "A"): (0, 1), ("legs", "C"): (0, 1), ("trunk", "B"): (0, 1),
         ("corpse", "A"): (0, 1, 3), ("corpse", "B"): (0, 2)}
DEFAULT_PROMPT = {"jaw": "P2", "legs": "C", "trunk": "B", "corpse": "A"}


# ---------------------------------------------------------------------------------- gen

def generate_counted(parts, name):
    """One candidate through the retry ladder. Returns (raw or None, model, error, attempts):
    `attempts` counts every HTTP request that could have returned an image."""
    attempts = 0
    err = None
    for k in range(len(RETRY_WAITS) + 1):
        try:
            raw, model = generate(parts)
            attempts += MODELS.index(model) + 1 if model in MODELS else 1
            return raw, model, None, attempts
        except RuntimeError as e:
            attempts += len(MODELS)
            err = e
            code = http_code(e)
            if code not in RETRY_CODES or k == len(RETRY_WAITS):
                break
            print("[wait] %s: HTTP %d, retry %d of %d in %d s" % (name, code, k + 1, len(RETRY_WAITS), RETRY_WAITS[k]))
            time.sleep(RETRY_WAITS[k])
        except KeyError:
            return None, None, "GEMINI_API_KEY is not set", attempts
        except Exception as e:  # network trouble: one request went out
            attempts += 1
            err = type(e).__name__
            break
    return None, None, err, attempts


def _guard(data, job):
    if spent(data) >= BUDGET:
        print("STOP budget: %d of %d generations used" % (spent(data), BUDGET))
        return False
    if spent(data, job) >= CAPS[job] and not os.environ.get("CREATURE_PAINT_RESERVE"):
        print("STOP cap: job %s has used %d of its %d (set CREATURE_PAINT_RESERVE=<failure mode> to draw on the reserve)"
              % (job, spent(data, job), CAPS[job]))
        return False
    return True


def _one(pack_id, data, job, tag, prompt_name, text, note, send):
    d = out_dir(pack_id)
    parts = [{"text": text}] + [_part(p, max_side=MAX_SIDE) for p in send]
    k = 1 + sum(1 for c in data["calls"] if c["job"] == job and c["tag"] == tag)
    name = "%s_%s_%d" % (job, tag, k)
    t0 = time.time()
    raw, model, err, attempts = generate_counted(parts, name)
    rec = {"job": job, "tag": tag, "name": name, "prompt": prompt_name, "prompt_sha": sha(text), "note": note,
           "images": [os.path.basename(p) for p in send], "attempts": attempts, "ok": raw is not None,
           "model": model, "seconds": round(time.time() - t0, 1), "reserve": os.environ.get("CREATURE_PAINT_RESERVE", "")}
    path = None
    if raw is not None:
        path = os.path.join(d, name + ".png")
        with open(path, "wb") as f:
            f.write(raw)
        rec["file"] = name + ".png"
        rec["file_sha"] = ca.sha16(raw)
        print("[ok ] %s via %s (%d attempt(s), %.0f s)" % (tp.rel(path), model, attempts, rec["seconds"]))
    else:
        rec["error"] = safe_error(err)
        print("[fail] %s: %s (%d attempt(s))" % (name, rec["error"], attempts))
    data["calls"].append(rec)
    save_calls(pack_id, data)
    return path, http_code(err)


def gen(pack_id, job, n, tag, prompt_name=None, note=""):
    prompt_name = prompt_name or DEFAULT_PROMPT[job]
    text = prompt_text(pack_id, job, prompt_name)
    if note:
        text = text + " " + note.strip()
    info = _pack_stuff(pack_id)
    guides = GUIDES[job](pack_id, info)
    send = [guides[i] for i in SENDS[(job, prompt_name)]]
    gj = os.path.join(out_dir(pack_id), "guide_%s.json" % job)
    if os.path.exists(gj):
        with open(gj, "r", encoding="utf-8") as f:
            tp.write_text(layout_path(pack_id, job, tag=tag), f.read())
    tp.write_text(os.path.join(out_dir(pack_id), "prompt_%s_%s%s.txt" % (job, prompt_name, ("_" + tag) if note else "")), text + "\n")
    data = load_calls(pack_id)
    made = []
    for _ in range(n):
        if not _guard(data, job):
            break
        path, code = _one(pack_id, data, job, tag, prompt_name, text, note, send)
        if path:
            made.append(path)
        elif code in (401, 402, 403):
            print("STOP: the key cannot generate (HTTP %d). No other provider is used." % code)
            break
    print("generations used: %d of %d (job %s: %d of %d)" % (spent(data), BUDGET, job, spent(data, job), CAPS[job]))
    return made


def gen_fix(pack_id, job, candidate, instruction, tag):
    """One edit of an existing candidate: a single positive instruction, the painting as the
    style reference."""
    info = _pack_stuff(pack_id)
    ref = GUIDES[job](pack_id, info)[0]
    text = FIX_PROMPT.format(**paint_words(pack_id)) + instruction.strip()
    tp.write_text(os.path.join(out_dir(pack_id), "prompt_%s_FIX_%s.txt" % (job, tag)), text + "\n")
    data = load_calls(pack_id)
    if not _guard(data, job):
        return []
    path, _ = _one(pack_id, data, job, tag, "FIX", text, instruction, [ref, candidate])
    print("generations used: %d of %d" % (spent(data), BUDGET))
    return [path] if path else []


# ------------------------------------------------------------------------- fit / install

def _to_guide(img):
    """A generated image at the guide's size (the model may answer at another resolution)."""
    if img.shape[1] != GUIDE[0] or img.shape[0] != GUIDE[1]:
        img = cv2.resize(img, GUIDE, interpolation=cv2.INTER_AREA if img.shape[1] > GUIDE[0] else cv2.INTER_CUBIC)
    return img


def key_flat(rgb, tol=16):
    """A simple key of paint on the flat ground for a parts sheet: far from the ground colour,
    or enclosed by such paint. Returns a bool mask."""
    a = rgb.astype(np.int32)
    ring = np.concatenate([a[:8].reshape(-1, 3), a[-8:].reshape(-1, 3), a[:, :8].reshape(-1, 3), a[:, -8:].reshape(-1, 3)])
    g = np.median(ring, axis=0)
    fg = np.abs(a - g).max(axis=2) > tol
    fg = cv2.morphologyEx(fg.astype(np.uint8), cv2.MORPH_CLOSE, np.ones((5, 5), np.uint8))
    ff = cv2.copyMakeBorder(1 - fg, 1, 1, 1, 1, cv2.BORDER_CONSTANT, value=1)
    cv2.floodFill(ff, np.zeros((ff.shape[0] + 2, ff.shape[1] + 2), np.uint8), (0, 0), 2)
    return ff[1:-1, 1:-1] != 2


def _window(arr, x0, y0, w, h, fill=0):
    """arr[y0:y0+h, x0:x0+w] with out-of-range parts filled."""
    out = np.full((h, w) + arr.shape[2:], fill, arr.dtype)
    sy0, sx0 = max(y0, 0), max(x0, 0)
    sy1, sx1 = min(y0 + h, arr.shape[0]), min(x0 + w, arr.shape[1])
    if sy1 > sy0 and sx1 > sx0:
        out[sy0 - y0:sy1 - y0, sx0 - x0:sx1 - x0] = arr[sy0:sy1, sx0:sx1]
    return out


def fit_legs(pack_id, candidate, info=None):
    """legs_under.png (pack canvas RGBA) from a repainted parts sheet: every cell is keyed,
    reduced by LEG_ZOOM, nudged (up to 8 px) so its paw sits on the painted paw, tone-matched
    to that paw and kept only where the cover rule allows paint. Returns (rgba, report)."""
    info = info or _pack_stuff(pack_id)
    pack, family = info["pack"], info["family"]
    rgba = info["rgba"]
    idx = ts.label_index(family)
    flab = ca.full_labels(rgba, info["labc"])
    tiers = ca.tier_map(family, flab)
    spec = info["build"]["layers"]["legs"]
    u = float(pack["unit"])
    caps = ca.leg_capsules(pack, family, flab, spec)
    allowed = ca.safe_mask(ca.layer_cover(rgba, tiers, ca.tier_z(family)["legs"], spec), float(spec.get("back", 0.0)) * u,
                           own=np.isin(flab, [idx[n] for n in caps]))
    lp = layout_path(pack_id, "legs", candidate)
    lay = core.load_json(lp if os.path.exists(lp) else os.path.join(out_dir(pack_id), "guide_legs.json"))
    img = _to_guide(np.asarray(Image.open(candidate).convert("RGB")))
    h, w = flab.shape
    out = np.zeros((h, w, 4), np.uint8)
    report = {}
    body_lum = rgba[:, :, :3].astype(np.float32).mean(axis=2)
    pad = 10
    solid = (rgba[:, :, 3] == 255) & (body_lum >= 75)
    body_ab = cv2.cvtColor(np.ascontiguousarray(rgba[:, :, :3]), cv2.COLOR_RGB2LAB).astype(np.float32)[solid][:, 1:].mean(axis=0)
    chroma = {}
    inkm = (rgba[:, :, 3] == 255) & (body_lum < 75)
    body_ink = np.median(rgba[inkm][:, :3].astype(np.float32), axis=0) if inkm.any() else np.array([30.0, 30.0, 30.0], np.float32)
    for c in lay["cells"]:
        n = c["bone"]
        x0, y0, x1, y1 = c["box"]
        z = float(c["zoom"])
        bw, bh = x1 - x0, y1 - y0
        ax, ay = c["at"]
        cell = _window(img, ax - int(round(pad * z)), ay - int(round(pad * z)), int(round((bw + 2 * pad) * z)),
                       int(round((bh + 2 * pad) * z)), GROUND[0])
        m = key_flat(cell)
        nlab, lab_, st, _ = cv2.connectedComponentsWithStats(m.astype(np.uint8), 8)
        if nlab > 1:
            m = lab_ == 1 + int(np.argmax(st[1:, 4]))
        tile = np.dstack([cell, (m * 255).astype(np.uint8)])
        small = ca._unpremul(np.clip(cv2.resize(ca._premul(tile), (bw + 2 * pad, bh + 2 * pad), interpolation=cv2.INTER_AREA), 0, 1))
        X0, Y0 = x0 - pad, y0 - pad
        own = _window(flab == idx[n], X0, Y0, bw + 2 * pad, bh + 2 * pad, False)
        bl = _window(body_lum, X0, Y0, bw + 2 * pad, bh + 2 * pad, 0.0)
        gl = small[:, :, :3].astype(np.float32).mean(axis=2)
        best = (1e18, 0, 0)
        for dy in range(-8, 9):
            for dx in range(-8, 9):
                sh = np.roll(np.roll(gl, dy, axis=0), dx, axis=1)
                sa = np.roll(np.roll(small[:, :, 3], dy, axis=0), dx, axis=1) > 127
                err = float(np.abs(sh - bl)[own & sa].sum()) + 255.0 * float((own & ~sa).sum())
                if err < best[0]:
                    best = (err, dx, dy)
        _, dx, dy = best
        small = np.roll(np.roll(small, dy, axis=0), dx, axis=1)
        o = own & (small[:, :, 3] > 200)
        shift = np.zeros(3)
        shift_up = np.zeros(3)
        cp = caps[n]
        if o.sum() > 50:
            # two tones, blended across the cut: the repainted foot goes onto the painted foot's tone, the repainted
            # upper leg onto the coat that covers it at bind (a model repaints the foot lighter than the painting has
            # it, and one shift for both leaves the leg far too dark)
            g_rgb = small[:, :, :3].astype(np.float32)
            b_rgb = _window(rgba[:, :, :3], X0, Y0, bw + 2 * pad, bh + 2 * pad, 0).astype(np.float32)
            shift = (b_rgb[o].mean(axis=0) - g_rgb[o].mean(axis=0)) * 0.8
            hh, ww = small.shape[:2]
            yy, xx = np.mgrid[0:hh, 0:ww].astype(np.float32)
            sproj = (xx + X0 - cp["o"][0]) * cp["ax"][0] + (yy + Y0 - cp["o"][1]) * cp["ax"][1]
            wgt = np.clip((cp["s_cut"] - sproj) / TONE_BLEND_PX, 0.0, 1.0)
            g_lum = g_rgb.mean(axis=2)
            up = (small[:, :, 3] > 200) & (wgt >= 1.0) & (g_lum >= 75)
            around = cv2.dilate((flab == idx[n]).astype(np.uint8), ca._ellipse(40)) > 0
            coat = around & (tiers > ca.tier_z(family)["legs"]) & (rgba[:, :, 3] == 255) & (body_lum >= 75)
            shift_up = shift
            if up.sum() > 50 and coat.sum() > 50:
                shift_up = rgba[coat][:, :3].astype(np.float32).mean(axis=0) - g_rgb[up].mean(axis=0)
            small[:, :, :3] = np.clip(np.round(g_rgb + shift[None, None, :] * (1.0 - wgt[:, :, None]) + shift_up[None, None, :] * wgt[:, :, None]),
                                      0, 255).astype(np.uint8)
        # lean: the repaint is upright; above the cut it is sheared toward the midline onto the build's leaning bar
        if cp["lean_px"] > 0:
            hh, ww = small.shape[:2]
            yy, xx = np.mgrid[0:hh, 0:ww].astype(np.float32)
            sproj = (xx + X0 - cp["o"][0]) * cp["ax"][0] + (yy + Y0 - cp["o"][1]) * cp["ax"][1]
            up = np.clip((cp["s_cut"] - sproj) / max(cp["hidden_px"], 1.0), 0.0, None)
            mapx = (xx - cp["inward"][0] * cp["lean_px"] * up).astype(np.float32)
            pm = cv2.remap(ca._premul(small), mapx, yy, cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT, borderValue=0)
            small = ca._unpremul(np.clip(pm, 0, 1))
        # the outline: a model draws it thinner than the painting's, and the reduction to pack px thins it again;
        # the repaint's own silhouette edge is inked to the painting's line weight (the body's ink, RIM_PX wide)
        sil_ = (small[:, :, 3] >= 128) | own
        dist_ = cv2.distanceTransform(sil_.astype(np.uint8), cv2.DIST_L2, 5)
        wr = np.clip((RIM_PX + 0.5 - dist_) / 1.5, 0.0, 1.0)[:, :, None] * RIM_INK * (small[:, :, 3:4] >= 128)
        small[:, :, :3] = np.clip(np.round(small[:, :, :3] * (1.0 - wr) + body_ink[None, None, :] * wr), 0, 255).astype(np.uint8)
        m_bar, _, _ = ca.capsule_mask(flab.shape, cp, LEG_EDGE * u)      # the repaint's outline lies on the shape's edge
        al = _window(allowed & m_bar, X0, Y0, bw + 2 * pad, bh + 2 * pad, False)
        keep = (small[:, :, 3] >= 128) & al & ~own
        # chroma: the placeholder's colour bleeds into the repaint; the new fur's mean a, b go to the body fur's
        if keep.sum() > 50:
            lab_ = cv2.cvtColor(small[:, :, :3], cv2.COLOR_RGB2LAB).astype(np.float32)
            fur = keep & (small[:, :, :3].astype(np.float32).mean(axis=2) >= 75)
            d_ab = body_ab - lab_[fur][:, 1:].mean(axis=0)
            lab_[:, :, 1:] += d_ab[None, None, :]
            # and no new pixel is more saturated than the painted foot's own most saturated ones
            own_lab = cv2.cvtColor(np.ascontiguousarray(_window(rgba[:, :, :3], X0, Y0, bw + 2 * pad, bh + 2 * pad, 0)), cv2.COLOR_RGB2LAB).astype(np.float32)
            if own.sum() > 50:
                cmax = float(np.percentile(np.hypot(own_lab[own][:, 1] - 128.0, own_lab[own][:, 2] - 128.0), 95))
                ch = np.hypot(lab_[:, :, 1] - 128.0, lab_[:, :, 2] - 128.0)
                kk = np.minimum(1.0, cmax / np.maximum(ch, 1e-6))
                lab_[:, :, 1] = 128.0 + (lab_[:, :, 1] - 128.0) * kk
                lab_[:, :, 2] = 128.0 + (lab_[:, :, 2] - 128.0) * kk
            small[:, :, :3] = cv2.cvtColor(np.clip(np.round(lab_), 0, 255).astype(np.uint8), cv2.COLOR_LAB2RGB)
            chroma[n] = [round(float(v), 1) for v in d_ab]
        ys, xs = np.nonzero(keep)
        out[ys + Y0, xs + X0, :3] = small[ys, xs, :3]
        out[ys + Y0, xs + X0, 3] = 255
        report[n] = {"nudge": [int(dx), int(dy)], "tone_shift": [round(float(v), 1) for v in shift],
                     "tone_shift_upper": [round(float(v), 1) for v in shift_up],
                     "paw_overlap": round(float((own & (small[:, :, 3] > 127)).sum()) / max(float(own.sum()), 1.0), 3),
                     "px": int(keep.sum()), "chroma_shift_ab": chroma.get(n, [0, 0])}
    return out, report


def fit_trunk(pack_id, candidate, info=None):
    info = info or _pack_stuff(pack_id)
    rgba = info["rgba"]
    lp = layout_path(pack_id, "trunk", candidate)
    lay = core.load_json(lp if os.path.exists(lp) else os.path.join(out_dir(pack_id), "guide_trunk.json"))
    img = _to_guide(np.asarray(Image.open(candidate).convert("RGB")))
    z = float(lay["zoom"])
    x, y = lay["at"]
    h, w = rgba.shape[:2]
    rot = img[y:y + int(round(w * z)), x:x + int(round(h * z))]
    up = np.ascontiguousarray(np.rot90(rot, k=-1))
    small = cv2.resize(up, (w, h), interpolation=cv2.INTER_AREA)
    L = {q["name"]: q for q in info["layers"]}["trunk"]
    tiers = ca.tier_map(info["family"], ca.full_labels(rgba, info["labc"]))
    allowed = ca.cover_mask(rgba, tiers, ca.tier_z(info["family"])["trunk"])
    m = L["under"] & allowed
    out = np.zeros((h, w, 4), np.uint8)
    out[m, :3] = small[m]
    out[m, 3] = 255
    return out, {"px": int(m.sum())}


def paint_json(pack_id, variant="default"):
    p = os.path.join(paint_dir(pack_id, variant), "paint.json")
    return (core.load_json(p) if os.path.exists(p) else {"version": 1, "assets": {}}), p


def install(pack_id, job, candidate, variant="default"):
    """Writes the job's stored source into <pack>/paint/ and records it in paint.json
    (`reviewed` starts false: only the user's sign-off sets it)."""
    d = paint_dir(pack_id, variant)
    dst = os.path.join(d, ASSETS[job])
    rep = {}
    if job == "legs":
        img, rep = fit_legs(pack_id, candidate)
        Image.fromarray(img, "RGBA").save(dst)
    elif job == "trunk":
        img, rep = fit_trunk(pack_id, candidate)
        Image.fromarray(img, "RGBA").save(dst)
    else:
        with open(candidate, "rb") as f:
            raw = f.read()
        with open(dst, "wb") as f:
            f.write(raw)
    data = load_calls(pack_id)
    base = os.path.basename(candidate)
    rec = next((c for c in data["calls"] if c.get("file") == base), {})
    pj, pjp = paint_json(pack_id, variant)
    with open(dst, "rb") as f:
        fsha = ca.sha16(f.read())
    pj["assets"][ASSETS[job]] = {"job": job, "tag": rec.get("name", os.path.splitext(base)[0]), "prompt": rec.get("prompt", ""),
                                 "prompt_sha": rec.get("prompt_sha", ""), "source_sha": rec.get("file_sha", ""),
                                 "file_sha": fsha, "calls": spent(data, job), "placeholder": False, "reviewed": False,
                                 "fit": rep}
    tp.write_text(pjp, json.dumps(pj, indent=1) + "\n")
    print("installed %s <- %s (reviewed: false) %s" % (tp.rel(dst), base, json.dumps(rep)))
    return dst


def review(pack_id, asset, value=True, variant="default"):
    pj, pjp = paint_json(pack_id, variant)
    if asset not in pj["assets"]:
        print("no such asset in paint.json: %s (have %s)" % (asset, ", ".join(pj["assets"])))
        return 1
    pj["assets"][asset]["reviewed"] = bool(value)
    tp.write_text(pjp, json.dumps(pj, indent=1) + "\n")
    print("%s reviewed: %s" % (asset, bool(value)))
    return 0


# --------------------------------------------------------------------------- corpse fit

def corpse_fit(pack_id, candidate=None, variant="default", verbose=True):
    """Measures the placement that lays a corpse painting over the death hold pose: the long
    axes of the two cores (trunk + head) are matched, the lengths made equal, the along-axis
    extents centred on each other. Prints the `place` block to pin in build.json; returns
    (place, key stats)."""
    folder = tp.pack_dir(pack_id, variant)
    b = core.load_json(os.path.join(folder, "build.json"))
    pack = tp.load_pack(pack_id, variant)
    u = float(pack["unit"])
    spec = dict(b.get("corpse", {}))
    spec.setdefault("key", {"ink_lum": 75, "ink_close": 5, "pockets": {}})
    if candidate:
        src = np.ascontiguousarray(np.rot90(np.asarray(Image.open(candidate).convert("RGB")), k=-1))
        rgba, stats = ca.key_source(src, spec.get("key"))
    else:
        rgba, stats = ca.corpse_source(folder, spec)
    hold, box = hold_render(pack_id, variant)
    hs = ca.core_stats(hold[:, :, 3], u)
    s = 1.0
    for _ in range(3):           # the source core is measured at the scale it will be shown at
        cs_ = ca.core_stats(rgba[:, :, 3], u / s)
        s = hs["length"] / cs_["length"]
    rot = math.degrees(math.atan2(hs["ax"][1], hs["ax"][0]) - math.atan2(cs_["ax"][1], cs_["ax"][0]))
    rot = (rot + 180.0) % 360.0 - 180.0
    a = math.radians(rot)
    rm = np.array([[math.cos(a), -math.sin(a)], [math.sin(a), math.cos(a)]]) * s
    hold_c = hs["centroid"] + np.array([box[0], box[1]])
    mid_h = hold_c + hs["ax"] * (hs["lo"] + hs["hi"]) / 2.0
    mid_c = cs_["centroid"] + cs_["ax"] * (cs_["lo"] + cs_["hi"]) / 2.0
    root = np.array(pack["frames"]["root"]["o"], np.float64)
    anchor = mid_c + np.linalg.inv(rm) @ (root - mid_h)
    place = {"scale": round(float(s), 5), "rot_deg": round(float(rot), 3), "anchor_src": [round(float(anchor[0]), 2), round(float(anchor[1]), 2)]}
    if verbose:
        print("key: %s" % json.dumps(stats))
        print("hold core: centroid %s axis %s length %.1f across sd %.1f area %d"
              % (np.round(hold_c, 1).tolist(), np.round(hs["ax"], 3).tolist(), hs["length"], hs["across_sd"], hs["area"]))
        print("source at scale %.4f: length %.1f across sd %.1f area %d" % (s, cs_["length"] * s, cs_["across_sd"] * s, int(cs_["area"] * s * s)))
        print('"place": %s' % json.dumps(place))
    return place, stats


# -------------------------------------------------------------------------------- sheet

def sheet(pack_id, job, width=420):
    d = out_dir(pack_id)
    data = load_calls(pack_id)
    cells = []
    for c in data["calls"]:
        if c["job"] != job or not c.get("file"):
            continue
        im = np.asarray(Image.open(os.path.join(d, c["file"])).convert("RGB"))
        k = width / float(im.shape[1])
        im = cv2.resize(im, (width, int(round(im.shape[0] * k))), interpolation=cv2.INTER_AREA).copy()
        cv2.putText(im, c["name"] + " " + c["prompt"], (6, 16), cv2.FONT_HERSHEY_SIMPLEX, 0.45, (0, 0, 0), 3, cv2.LINE_AA)
        cv2.putText(im, c["name"] + " " + c["prompt"], (6, 16), cv2.FONT_HERSHEY_SIMPLEX, 0.45, (255, 255, 255), 1, cv2.LINE_AA)
        cells.append(im)
    if not cells:
        print("no candidates for " + job)
        return 1
    hh = max(c.shape[0] for c in cells)
    cells = [np.pad(c, ((0, hh - c.shape[0]), (0, 0), (0, 0)), constant_values=30) for c in cells]
    cols = 3
    rows = []
    for i in range(0, len(cells), cols):
        r = cells[i:i + cols]
        while len(r) < cols:
            r.append(np.full_like(cells[0], 30))
        rows.append(np.concatenate(r, axis=1))
    p = os.path.join(d, "sheet_%s.png" % job)
    Image.fromarray(np.concatenate(rows, axis=0)).save(p)
    print("wrote " + tp.rel(p))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="generated paint for creature packs (the only module that calls the art model)")
    ap.add_argument("cmd", choices=("probe", "guide", "gen", "fix", "fit", "install", "corpse-fit", "sheet", "review", "count"))
    ap.add_argument("job", nargs="?")
    ap.add_argument("candidate", nargs="?")
    ap.add_argument("--pack", required=True, help="the pack id (Rigs/creatures/<id>); its build.json `paint` block names the animal")
    ap.add_argument("--n", type=int, default=1)
    ap.add_argument("--tag", default="a")
    ap.add_argument("--prompt")
    ap.add_argument("--note", default="", help="one positive sentence appended to the prompt")
    ap.add_argument("--unset", action="store_true")
    a = ap.parse_args(argv)
    if a.cmd == "probe":
        return probe()
    if a.cmd == "count":
        data = load_calls(a.pack)
        print("generations used: %d of %d  (%s)" % (spent(data), BUDGET, ", ".join("%s %d" % (j, spent(data, j)) for j in CAPS)))
        return 0
    if a.cmd == "guide":
        for p in GUIDES[a.job](a.pack, _pack_stuff(a.pack)):
            print("wrote " + tp.rel(p))
        return 0
    if a.cmd == "gen":
        if not os.environ.get("GEMINI_API_KEY"):
            print("FAIL GEMINI_API_KEY is not set: stop (no other provider is used)")
            return 1
        return 0 if gen(a.pack, a.job, a.n, a.tag, a.prompt, a.note) else 1
    if a.cmd == "fix":
        return 0 if gen_fix(a.pack, a.job, a.candidate, a.note, a.tag) else 1
    if a.cmd == "fit":
        if a.job == "legs":
            img, rep = fit_legs(a.pack, a.candidate)
        elif a.job == "trunk":
            img, rep = fit_trunk(a.pack, a.candidate)
        else:
            print("fit previews legs and trunk; jaw and corpse are fitted by creature_build (install, then build)")
            return 2
        p = os.path.join(out_dir(a.pack), "fit_%s_%s" % (a.job, os.path.basename(a.candidate)))
        Image.fromarray(img, "RGBA").save(p)
        print("wrote %s %s" % (tp.rel(p), json.dumps(rep)))
        return 0
    if a.cmd == "install":
        install(a.pack, a.job, a.candidate)
        return 0
    if a.cmd == "corpse-fit":
        corpse_fit(a.pack, a.job)
        return 0
    if a.cmd == "review":
        return review(a.pack, a.job, not a.unset)
    return sheet(a.pack, a.job)


if __name__ == "__main__":
    sys.exit(main())
