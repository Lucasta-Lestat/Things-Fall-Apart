"""Automated fit gate: every item on every race, measured against the label map.

    python -m tools.rigkit.check [--races a,b] [--items x,y] [--json report.json]

For each (race, item) it renders the fitted item alone and compares its pixels
with the race's labels:

  cover    share of the anatomy the item is supposed to hide that it does hide
           (low = skin showing / item cut off / item too small)
  spill    share of the item that lies well outside the silhouette it belongs
           to (high = floating / too big)
  stretch  along:across distortion the fit applied to the art
  clipped  the item ran off the canvas
  helm_w   rigid headwear: the helm's size as DRAWN, in half shoulder spans (the torso frame's
           lx): the drawn half-width, divided by the art's own width per head radius, so a
           brimmed kettle helm and a great helm give the same number. Measured from the pixels,
           not from the frame the item was fitted to. Too big: above 0.70 (WARN) / 0.85 (FAIL)
           on a pack with a hair label (a bald head cannot be sized for hair: a cerebral's or a
           goblin's head really is that wide). Too small: `helm_hair`, the same size over the
           head frame (the largest circle in face + hair), below 0.70 (WARN) / 0.62 (FAIL): a
           helm lost in the hair; and under 0.36 / 0.30 half spans on any pack
  void     enclosing headwear: share of the head art (face + hair) that the item hides but
           leaves neither covered nor painted: holes and notches in the finished picture
           where the head used to be (the body under a mane was never painted). Measured on
           the composite the engine draws. WARN above 1 %, FAIL above 3 %
  patch    enclosing headwear: share of the head art where hidden HAIR bares the `bare`
           overlay's plain-skin fill (never-painted trunk in view round a helm smaller than
           the mane). Same bands. `snout` is the same under the hidden FACE (a muzzle that
           hung over the chest): WARN above 15 %, never FAIL
  flank    sleeved torso garments: share of the OUTER CHEST the garment leaves bare at bind: the
           body label (head excluded) further than FLANK_BAND[0] half shoulder spans from the
           centre line and FLANK_BAND[1]..[2] of the torso frame's front depth below the shoulder
           line, i.e. the sides of the chest under the armpits, between the sleeve and the waist.
           The dark robes were painted cinched in under the sleeves there, inside their own guide,
           and bared 12 % of that band on the proxy race (11 % on average over the default packs). A race
           pack has its own share no garment covers (a hip under the hem, an old pack's odd
           label), so the gate is `flank_x`: the garment's flank minus the MEDIAN flank of the
           race's other sleeved torso garments in Rigs/items. WARN above 5 %, FAIL above 12 %.
           A sleeveless piece's arm holes bare that band by design: not measured
  toe_peek feet items: share of the bare foot that is still drawn outside the boot
           (toes, claws, webbing showing past it). Enclosing footwear (item.json
           "encloses", docs 3.7) hides the foot cut-outs, so only a pack without
           them, or footwear without the flag, can score above zero

Hands (docs/rigging_rewrite.md 3.6). A glove gets one row per side per POSE (open,
grip): cover is measured against the hand that is showing. A held item also gets
  gripped  share of its handle hidden inside the closed hand
  visible  share of the whole item that still shows
  tip/butt share of the item ahead of / behind the fist that shows (both ends visible)
  under    share of its tail hidden under the body
  scale    the race's held scale (gameplay's races.json body_size_mod): the item is
           drawn at its authored world size times this, like the game's weapon
           holder; lengths in the WARN text are game world px at that scale

Exit code 1 if anything FAILs. WARN is for a human to look at on the contact
sheet. The thresholds live in THRESHOLDS so tightening the gate is one edit.
"""
import argparse
import os
import sys

import cv2
import numpy as np

from . import core
from .derive import SKULL_MIN_HAIR
from .render import RaceCanvas, _image, compose, hair_layer, hand_layer, held_reach, item_layers, part_mask

# slot -> (cover fail, cover warn, spill warn, spill fail)
THRESHOLDS = {
    "torso": (0.70, 0.86, 0.10, 0.22),
    "head": (0.60, 0.80, None, None),
    "feet": (0.55, 0.75, 0.35, 0.60),
    "hands": (0.45, 0.65, 0.40, 0.65),
    "back": (None, None, None, None),
    "main_hand": (None, None, None, None),
    "off_hand": (None, None, None, None),
    "legs": (0.55, 0.75, 0.25, 0.45),
}
STRETCH_WARN = (0.60, 1.70)
STRETCH_FAIL = (0.40, 2.50)
# the hand rig (docs 3.6): a glove is the hand itself in another material, so it must
# cover it; a held item's handle must be inside the closed hand
GLOVE_COVER = (0.92, 0.97)          # fail below, warn below
GRIPPED = (0.50, 0.75)              # share of the handle hidden by the hand: fail below, warn below
VISIBLE_WARN = 0.35                 # share of a held item still visible
HANDLE_VS_FIST = 0.90               # handle wider than this share of the fist: WARN
UNDER_FAIL = 0.25                   # share of a held item's tail hidden under the body: FAIL
BACK_RISE, BACK_RISE_FAIL = 0.35, 1.0   # back items: head radii above the head beyond the item's own `rise`
TOE_PEEK = (0.05, 0.02)             # feet items: share of the bare foot showing past the boot: fail above, warn above
EYE_OFF = (0.45, 0.30)       # |eye_off| of open-faced headwear, head radii: FAIL above, WARN above
HELM_BIG = (0.85, 0.70)      # rigid headwear on a haired pack: drawn size, half shoulder spans: FAIL above, WARN above
HELM_SMALL = (0.30, 0.36)    # rigid headwear, any pack: drawn size, half shoulder spans: FAIL below, WARN below
HELM_HAIR = (0.62, 0.70)     # rigid headwear: drawn size / the head frame (hair included): FAIL below, WARN below
VOID = (0.03, 0.01)          # enclosing headwear: share of the head art left as a hole: FAIL above, WARN above
PATCH = (0.03, 0.01)         # enclosing headwear: share of the head art, hidden hair, bared as the plain-skin patch
SNOUT = (9.99, 0.15)         # the same under the hidden face (a muzzle over the chest): WARN only
VOID_REACH = 0.15            # a hole is a gap narrower than twice this many head radii
FLANK_BAND = (0.50, 0.05, 0.75)     # outer chest: |u| above x half spans; v between y0 and y1 front depths
FLANK_X = (0.12, 0.05)              # sleeved torso garments: flank over the race's median: FAIL above, WARN above
BACK_LOW = 0.30                     # back items: share shown beside the trunk below the shoulder line: WARN


def _disc(shape, o, r):
    m = np.zeros(shape, np.uint8)
    cv2.circle(m, (int(round(o[0])), int(round(o[1]))), int(round(r)), 1, -1)
    return m > 0


def _target(canvas, item, side):
    """The anatomy this item should cover, and the silhouette it must stay near."""
    slot = item["slot"]
    f = canvas.data["frames"]
    pad = canvas.pad
    if slot == "torso":
        head = canvas.mask("face", "hair")
        tgt = canvas.mask("body") & ~head
        near = canvas.mask("body", "over_garment", "face", "hair", "upperarm_l", "upperarm_r")
        if item.get("sleeve") == "long":
            near |= canvas.mask("forearm_l", "forearm_r")
        return tgt, near
    if slot == "head":
        h = core.head_fit(item, canvas.data)          # what a helm is fitted to (docs 3.7)
        disc = _disc(canvas.size, (h["o"][0] + pad, h["o"][1] + pad), h["lx"])
        return disc, None
    if slot == "feet":
        m = canvas.mask("foot_" + side)
        return m, m
    if slot == "hands":
        m = canvas.mask("hand_" + side)
        return m, m | canvas.mask("forearm_" + side)
    if slot == "legs":
        m = canvas.mask("leg_l", "leg_r")
        return m, m | canvas.mask("body")
    return None, None


def flank_band(canvas):
    """Bool map (canvas size) of the outer chest band (FLANK_BAND) of a race: see `flank`."""
    f = canvas.data["frames"]["torso"]
    tgt = canvas.mask("body") & ~canvas.mask("face", "hair")
    yy, xx = np.nonzero(tgt)
    ax = np.asarray(f["ax"], float)
    dx, dy = xx - (float(f["o"][0]) + canvas.pad), yy - (float(f["o"][1]) + canvas.pad)
    u = (dx * ax[0] + dy * ax[1]) / float(f["lx"])
    v = (-dx * ax[1] + dy * ax[0]) / float(f["ly"])
    keep = (np.abs(u) > FLANK_BAND[0]) & (v > FLANK_BAND[1]) & (v < FLANK_BAND[2])
    band = np.zeros(canvas.size, bool)
    band[yy[keep], xx[keep]] = True
    return band


def flank_gated(item, skel):
    """True for the garments `flank` is measured on: torso slot, with sleeves."""
    return item.get("slot") == "torso" and item.get("sleeve", "sleeveless") != "sleeveless"


def flank_share(canvas, item, skel, mask=None):
    """Share of the race's outer chest band that `item` leaves bare at bind (None: no band)."""
    band = flank_band(canvas)
    n = int(band.sum())
    if n == 0:
        return None
    if mask is None:
        mask = np.zeros(canvas.size, bool)
        for _, layer, _s in item_layers(canvas, item, skel):
            mask |= layer[:, :, 3] > 24
    return float((band & ~mask).sum()) / float(n)


def flank_others(canvas, skel):
    """{item id: flank} of every sleeved torso garment in Rigs/items that fits this race: the
    reference `flank_x` is taken from. Kept on the canvas (one race, many rows)."""
    got = getattr(canvas, "_flank_others", None)
    if got is None:
        got = {}
        for iid in core.list_items():
            it = core.load_item(iid)
            if flank_gated(it, skel) and not core.missing_frames(it, skel, canvas.data):
                v = flank_share(canvas, it, skel)
                if v is not None:
                    got[iid] = v
        canvas._flank_others = got
    return got


def check_glove(canvas, item, skel, base):
    """Hand-rig rows for a glove: one per side per pose. cover = share of the SHOWING
    hand (the hand label when open, the fist when gripping) the glove hides; spill as
    for any item; stretch = along:across distortion of the back-of-hand piece."""
    race = canvas.data
    hs = core.race_hand_set(race, skel)
    half = float(race["frames"]["torso"]["lx"])
    tol = max(2, int(0.14 * half))
    kern = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * tol + 1, 2 * tol + 1))
    _, _, sw, sf = THRESHOLDS["hands"]
    rows = []
    for pose in ("open", "grip"):
        layers = item_layers(canvas, item, skel, {"l": pose, "r": pose})
        for side in core.slot_sides(item, skel):
            mask = np.zeros(canvas.size, bool)
            for _, layer, s in layers:
                if s == side:
                    mask |= layer[:, :, 3] > 24
            row = dict(base, side=side, pose=pose, status="ok", why=[])
            if pose == "open":
                tgt = canvas.mask("hand_" + side)
            else:
                tgt = hand_layer(canvas, skel, side, "grip", item["hand"]["ramp"])[:, :, 3] > 127
            near = tgt | canvas.mask("forearm_" + side, "hand_" + side)
            row["cover"] = round(float((mask & tgt).sum()) / max(float(tgt.sum()), 1.0), 3)
            if row["cover"] < GLOVE_COVER[0]:
                row["status"] = "FAIL"
                row["why"].append("covers only %d%% of the %s hand" % (100 * row["cover"], pose))
            elif row["cover"] < GLOVE_COVER[1]:
                row["status"] = "WARN"
                row["why"].append("covers %d%% of the %s hand" % (100 * row["cover"], pose))
            grown = cv2.dilate(near.astype(np.uint8), kern) > 0
            row["spill"] = round(float((mask & ~grown).sum()) / max(float(mask.sum()), 1.0), 3)
            if row["spill"] > sf:
                row["status"] = "FAIL"
                row["why"].append("%d%% floats off the arm" % (100 * row["spill"]))
            elif row["spill"] > sw and row["status"] == "ok":
                row["status"] = "WARN"
                row["why"].append("%d%% off the arm" % (100 * row["spill"]))
            row["stretch"] = 1.0
            for piece in item["hand"]["pieces"]:
                if piece["frame"] != "palm":
                    continue
                fi = piece["frames"]["palm"]
                fr = core.pose_palm(race, hs, side, pose)
                ratio = (float(fr["lx"]) / float(fi["lx"])) / (float(fr["ly"]) / float(fi["ly"]))
                row["stretch"] = round(ratio, 2)
                if not (STRETCH_FAIL[0] <= ratio <= STRETCH_FAIL[1]):
                    row["status"] = "FAIL"
                    row["why"].append("back of hand distorted x%.2f" % ratio)
                elif not (STRETCH_WARN[0] <= ratio <= STRETCH_WARN[1]) and row["status"] == "ok":
                    row["status"] = "WARN"
                    row["why"].append("back of hand stretched x%.2f" % ratio)
            row["why"] = "; ".join(row["why"])
            rows.append(row)
    return rows


def check_held(canvas, item, skel, row, side, layers):
    """Hand-rig measures for a held item (the hand is closed on it, the item crosses the
    fist at its hold angle, core.hold_frame):

      gripped   share of the handle round the hold centre hidden by the fist
      visible   share of the whole item that still shows
      tip       share of the item ahead of the fist that shows (the blade, the spear head)
      butt      share of the item behind the fist that shows (pommel, spear butt);
                None when the item has nothing behind the fist
      under     share of the tail hidden under the body (the old hold's fault)
    """
    race = canvas.data
    hold = item.get("hold", {})
    if hold.get("layer") == "over":
        return
    fist = hand_layer(canvas, skel, side, "grip")[:, :, 3] > 127
    c = core.hold_centre(skel, race, side, bool(hold.get("guard", True))) + canvas.pad
    if not fist[int(round(c[1])), int(round(c[0]))]:
        row["status"] = "FAIL"
        row["why"].append("hold centre is outside the fist")
    hf = core.hold_frame(item, skel, race, side)
    d = np.asarray(hf["ax"], float)
    k = float(hf["lx"])                                  # pack px per authored world px (held scale in)
    sc = core.held_scale(race)
    row["scale"] = round(sc, 3)
    body = canvas.place(canvas.body.astype(np.float32))[:, :, 3] > 127
    front = np.zeros(canvas.size, bool)
    tail = np.zeros(canvas.size, bool)
    zf, zt = core.held_layers(item, skel, race, side)
    # a held item's `under` piece (a bow's string, core.under_z) is not the item the hand closes
    # on: left out of every grip measure, or the string beside the grip counts as bare handle
    zu = core.under_z(item, skel) if item.get("under") else None
    for z, layer, s in layers:
        if zu is not None and z == zu and z not in (zf, zt):
            continue
        if s == side:
            if zt is not None and z == zt and zt != zf:
                tail |= layer[:, :, 3] > 24
            else:
                front |= layer[:, :, 3] > 24
    whole = front | tail
    under = tail & body if (zt is not None and zt < skel["body_layers"]["body"]) else np.zeros(canvas.size, bool)
    hidden = (whole & fist) | under
    yy, xx = np.nonzero(whole)
    u = ((xx - c[0]) * d[0] + (yy - c[1]) * d[1]) / k        # authored world px along the item from the hold centre
    half_w = float(race["frames"]["palm_" + side]["ly"]) / k  # the fist's half-width in authored world px
    band = np.abs(u) <= 0.35 * half_w                      # the handle where it crosses the fist
    if band.any():
        row["gripped"] = round(float(hidden[yy[band], xx[band]].mean()), 3)
        if row["gripped"] < GRIPPED[0]:
            row["status"] = "FAIL"
            row["why"].append("only %d%% of the handle is inside the hand" % (100 * row["gripped"]))
        elif row["gripped"] < GRIPPED[1] and row["status"] == "ok":
            row["status"] = "WARN"
            row["why"].append("%d%% of the handle is inside the hand" % (100 * row["gripped"]))
    row["visible"] = round(float((whole & ~hidden).sum()) / max(float(whole.sum()), 1.0), 3)
    grown = cv2.dilate(fist.astype(np.uint8), np.ones((3, 3), np.uint8)) > 0
    out = ~grown[yy, xx]                                   # item pixels clear of the fist
    vis = ~hidden[yy, xx]
    ahead, behind = out & (u > 0), out & (u < 0)
    row["tip"] = round(float(vis[ahead].mean()), 3) if ahead.any() else 0.0
    row["butt"] = round(float(vis[behind].mean()), 3) if behind.sum() > 4 else None
    row["under"] = round(float(under.sum()) / max(float(tail.sum()), 1.0), 3)
    if row["tip"] < 0.5:
        row["status"] = "FAIL"
        row["why"].append("nothing shows beyond the fist")
    if row["under"] > UNDER_FAIL:
        row["status"] = "FAIL"
        row["why"].append("%d%% of the tail is hidden under the body" % (100 * row["under"]))
    if row["butt"] is not None and row["butt"] < 0.5:
        row["status"] = "FAIL"
        row["why"].append("the pommel/butt is hidden")
    if row["visible"] < VISIBLE_WARN and row["status"] == "ok":
        row["status"] = "WARN"
        row["why"].append("only %d%% of the item shows" % (100 * row["visible"]))
    behind_len = float(item.get("total_length", 0.0)) * (1.0 - float(hold.get("at", 1.0)))
    if row["butt"] is None and behind_len > 2.5 and row["status"] == "ok":
        row["status"] = "WARN"
        row["why"].append("%.1f world px behind the hold point, all inside the fist" % (behind_len * sc))
    fist_w = 2.0 * half_w
    if hold.get("width") and hold["width"] > HANDLE_VS_FIST * fist_w and row["status"] == "ok":
        row["status"] = "WARN"
        row["why"].append("handle %.1f wide, fist %.1f" % (hold["width"] * sc, fist_w * sc))


def check_back(canvas, item, skel, row, layers):
    """Measures for a back item (cape, pack), on the item as it SHOWS on the bare race: its
    whole art under the body, its `over` piece (if any) over the body, the head over both.

      rise    how far the shown item stands above the top of the head, inside the head's
              columns, in head radii. Above the item's own `rise` (item.json: what the guide
              proxy's geometry gives, e.g. a pack's box behind the head) + BACK_RISE: WARN;
              + BACK_RISE_FAIL: FAIL. The old front-view cape stood its collar above the head.
      low     share of the shown item that is its under-body part (the hanging cape, the bag)
              showing south of the shoulder line beside the trunk: at the race camera a back
              item's body hangs behind the trunk, so little of it should show there
      shown   share of the item's pixels that show
    """
    race = canvas.data
    head = canvas.mask("face", "hair")
    body = canvas.place(canvas.body.astype(np.float32))[:, :, 3] > 127
    zb = skel["body_layers"]["body"]
    shown = np.zeros(canvas.size, bool)
    whole = np.zeros(canvas.size, bool)
    hung = np.zeros(canvas.size, bool)              # what shows of the part drawn under the body
    for z, layer, _ in layers:
        m = layer[:, :, 3] > 24
        whole |= m
        shown |= m & ~head & (~body if z < zb else True)
        if z < zb:
            hung |= m & ~head & ~body
    for z, layer, _ in layers:
        if z >= zb:
            hung &= ~(layer[:, :, 3] > 24)              # the over piece (mantle, straps) is not hanging
    row["shown"] = round(float(shown.sum()) / max(float(whole.sum()), 1.0), 3)
    hy, hx = np.nonzero(head)
    if len(hy):
        cols = shown[:, hx.min():hx.max() + 1]
        top = int(np.nonzero(cols.any(1))[0].min()) if cols.any() else canvas.size[0]
        hr = max((hy.max() - hy.min()) / 2.0, 1.0)
        row["rise"] = round(max(0.0, float(hy.min() - top)) / hr, 3)
        own = float(item.get("rise", 0.0))
        if row["rise"] > own + BACK_RISE_FAIL:
            row["status"] = "FAIL"
            row["why"].append("stands %.2f head radii above the head" % row["rise"])
        elif row["rise"] > own + BACK_RISE and row["status"] == "ok":
            row["status"] = "WARN"
            row["why"].append("stands %.2f head radii above the head" % row["rise"])
    t = race["frames"]["torso"]
    south = np.zeros(canvas.size, bool)
    south[int(round(t["o"][1] + canvas.pad)):, :] = True
    if shown.any():
        row["low"] = round(float((hung & south).sum()) / float(shown.sum()), 3)
        if row["low"] > BACK_LOW and row["status"] == "ok":
            row["status"] = "WARN"
            row["why"].append("%d%% shows beside the trunk below the shoulders" % (100 * row["low"]))


def toe_peek(canvas, item, side, mask, enclosing=None):
    """Share of one bare foot (label `foot_<side>`, painted pixels only) that is still drawn and
    not under the fitted boot `mask`. With enclosing footwear the pack's foot cut-out is not
    drawn at all, so only foot pixels outside the cut-out count. `enclosing` overrides the
    item's own flag (False = measure as if the bare foot stayed)."""
    body = canvas.place(canvas.body[:, :, 3:4].astype(np.float32))[:, :, 0] > 24
    foot = canvas.mask("foot_" + side) & body
    total = int(foot.sum())
    if total == 0:
        return None
    if enclosing is None:
        enclosing = core.encloses([item], "feet")
    if enclosing and "foot_" + side in dict(core.foot_parts(canvas.data)):
        foot = foot & ~part_mask(canvas, "foot_" + side)
    return float((foot & ~mask).sum()) / float(total)


def eye_off(item, race):
    """How far an open-faced head item's eye slots end up from the wearer's eye line, in head
    radii of the frame it is fitted to (core.head_fit; + = the slots sit too far forward, toward
    the chin), after core.face_slide. None when the item pack has no `face.eye` or the race pack
    has no eye line."""
    fi = item.get("face") or {}
    eye = core.race_eye(race, core.head_fit(item, race))
    if fi.get("eye") is None or eye is None:
        return None
    return float(fi["eye"]) + core.face_slide(item, race) - eye


_ART_W = {}


def helm_size(canvas, item, mask):
    """Rigid headwear: the helm's size as drawn, in half shoulder spans: the drawn mask's
    half-width over the art's own half-width per head radius (so a brim does not count). Read
    off the pixels: it does not look at the frame the item was fitted to. None for headwear that
    goes over the hair (`over_hair`: a hood) and for an item without a head frame."""
    if item.get("over_hair") or "head" not in item["frames"]:
        return None
    if item["id"] not in _ART_W:
        xs = np.nonzero((_image(os.path.join(item["_dir"], item["art"]))[:, :, 3] > 24).any(axis=0))[0]
        _ART_W[item["id"]] = (xs.max() - xs.min() + 1) / 2.0 / float(item["frames"]["head"]["lx"])
    xs = np.nonzero(mask.any(axis=0))[0]
    return (xs.max() - xs.min() + 1) / 2.0 / _ART_W[item["id"]] / float(canvas.data["frames"]["torso"]["lx"])


def haired(canvas):
    """True when the pack's head has a real hair label (derive.SKULL_MIN_HAIR of the head)."""
    face, hair = canvas.masks.get("face"), canvas.masks.get("hair")
    if hair is None:
        return False
    return float(hair.sum()) >= SKULL_MIN_HAIR * float(hair.sum() + (face.sum() if face is not None else 0))


def head_void(canvas, item, skel):
    """Enclosing headwear: what hiding the head lays bare that the painting never had, as shares
    of the head art (face + hair labels): (hole, patch).

    hole   hidden by the item's rule, not covered by the item, nothing painted under it, yet
           inside the picture's outline (its closing by VOID_REACH head radii: a notch between a
           helm and a shoulder or a lock of hair counts, an ear tip that is simply gone does not)
    patch  where HAIR was hidden and the `bare` overlay's plain-skin fill shows instead: the
           trunk under a mane, never painted, now in view round the helm
    snout  the same under the hidden FACE: the fill where a muzzle or a jaw hung over the chest

    Measured on the picture the engine draws (render.compose), with the kept `hair` overlay."""
    race = canvas.data
    img, alphas, c = compose(race["id"], [item["id"]], race.get("variant", "default"), skel)
    head = c.mask("face", "hair")
    if not head.any() or not alphas.get(item["id"]):
        return None
    solid = img[:, :, 3] > 96
    over = np.any([m for _, m in alphas[item["id"]]], axis=0)
    hair = hair_layer(c)
    if hair is not None:
        over = over | (hair[:, :, 3] > 96)
    r = max(2, int(round(VOID_REACH * float(race["frames"]["head"]["lx"]))))
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
    closed = cv2.morphologyEx(np.pad(solid, r).astype(np.uint8), cv2.MORPH_CLOSE, k)[r:-r, r:-r] > 0
    n = float(head.sum())
    bared = head & solid & ~over
    return (float((head & ~solid & closed).sum()) / n, float((bared & c.mask("hair")).sum()) / n,
            float((bared & c.mask("face")).sum()) / n)


def check_pair(canvas, item, skel):
    """Returns a list of result rows for one race x item."""
    race = canvas.data
    slot = item["slot"]
    rows = []
    miss = core.missing_frames(item, skel, race)
    base = {"race": race["id"], "variant": race.get("variant", "default"), "item": item["id"], "slot": slot}
    if miss:
        optional = all(m.startswith(("leg_", "foot_")) for m in miss)
        rows.append(dict(base, status="n/a" if optional else "FAIL",
                         why="race has no %s" % ", ".join(miss)))
        return rows
    half = float(race["frames"]["torso"]["lx"])
    tol = max(2, int(0.14 * half))
    kern = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * tol + 1, 2 * tol + 1))
    cf, cw, sw, sf = THRESHOLDS[slot]
    root = core.root_frame_name(item, skel)
    if slot == "hands" and all(core.glove_ok(item, race, s) for s in core.slot_sides(item, skel)):
        return check_glove(canvas, item, skel, base)
    layers = item_layers(canvas, item, skel)
    seen = set()
    for z, layer, side in layers:
        if slot in ("main_hand", "off_hand", "back"):
            if side in seen:
                continue                 # front and tail (or a back item's art and over piece) are one item: one row
            seen.add(side)
            layer = np.maximum.reduce([l for _, l, s in layers if s == side])
        mask = layer[:, :, 3] > 24
        row = dict(base, side=side or "", status="ok", why=[])
        area = int(mask.sum())
        if area == 0:
            row.update(status="FAIL", why="item drew nothing")
            rows.append(row)
            continue
        tgt, near = _target(canvas, item, side)
        if tgt is not None and int(tgt.sum()) > 0:
            row["cover"] = round(float((mask & tgt).sum()) / float(tgt.sum()), 3)
            if cf is not None and row["cover"] < cf:
                row["status"] = "FAIL"
                row["why"].append("covers only %d%%" % (100 * row["cover"]))
            elif cw is not None and row["cover"] < cw:
                row["status"] = "WARN"
                row["why"].append("covers %d%%" % (100 * row["cover"]))
        if near is not None and sw is not None:
            grown = cv2.dilate(near.astype(np.uint8), kern) > 0
            row["spill"] = round(float((mask & ~grown).sum()) / float(area), 3)
            if row["spill"] > sf:
                row["status"] = "FAIL"
                row["why"].append("%d%% floats off the body" % (100 * row["spill"]))
            elif row["spill"] > sw and row["status"] == "ok":
                row["status"] = "WARN"
                row["why"].append("%d%% off the body" % (100 * row["spill"]))
        if flank_gated(item, skel):
            fl = flank_share(canvas, item, skel, mask)
            if fl is not None:
                rest = [v for k, v in flank_others(canvas, skel).items() if k != item["id"]]
                row["flank"] = round(fl, 3)
                row["flank_x"] = round(fl - (float(np.median(rest)) if rest else 0.0), 3)
                if row["flank_x"] > FLANK_X[0]:
                    row["status"] = "FAIL"
                    row["why"].append("bares %d%% of the outer chest under the armpits (%d%% more than the race's other garments)"
                                      % (round(100 * fl), round(100 * row["flank_x"])))
                elif row["flank_x"] > FLANK_X[1]:
                    if row["status"] == "ok":
                        row["status"] = "WARN"
                    row["why"].append("bares %d%% of the outer chest under the armpits" % round(100 * fl))
        if core.scale_mode(item, skel) == "free":
            along, across = core.frame_stretch(item, skel, race, root, side)
            ratio = along / across
            row["stretch"] = round(ratio, 2)
            if not (STRETCH_FAIL[0] <= ratio <= STRETCH_FAIL[1]):
                row["status"] = "FAIL"
                row["why"].append("art distorted x%.2f" % ratio)
            elif not (STRETCH_WARN[0] <= ratio <= STRETCH_WARN[1]) and row["status"] == "ok":
                row["status"] = "WARN"
                row["why"].append("art stretched x%.2f" % ratio)
        if slot in ("main_hand", "off_hand"):
            if core.hand_rig_ok(race, side) and core.race_hand_set(race, skel) is not None:
                check_held(canvas, item, skel, row, side, layers)
            else:
                g = race["frames"]["grip_" + side]["o"]
                hand = canvas.mask("hand_" + side)
                if not hand[int(g[1]) + canvas.pad, int(g[0]) + canvas.pad]:
                    row["status"] = "FAIL"
                    row["why"].append("grip is outside the hand")
                row["why"].append("no hand rig: item lies on the open hand")
                if row["status"] == "ok":
                    row["status"] = "WARN"
        if slot == "feet":
            peek = toe_peek(canvas, item, side, mask)
            if peek is not None:
                row["toe_peek"] = round(peek, 3)
                if peek > TOE_PEEK[0]:
                    row["status"] = "FAIL"
                    row["why"].append("%d%% of the bare foot shows past it" % round(100 * peek))
                elif peek > TOE_PEEK[1]:
                    if row["status"] == "ok":
                        row["status"] = "WARN"
                    row["why"].append("%d%% of the bare foot shows past it" % round(100 * peek))
        if slot == "head":
            size = helm_size(canvas, item, mask)
            if size is not None:
                row["helm_w"] = round(size, 3)
                row["helm_hair"] = round(size * half / float(race["frames"]["head"]["lx"]), 3)
                why = None
                if size < HELM_SMALL[1] or row["helm_hair"] < HELM_HAIR[1]:
                    bad = size < HELM_SMALL[0] or row["helm_hair"] < HELM_HAIR[0]
                    why = "helm too small: %.2f half shoulder spans, x%.2f the head with its hair" % (size, row["helm_hair"])
                elif haired(canvas) and size > HELM_BIG[1]:
                    bad = size > HELM_BIG[0]
                    why = "helm too big: %.2f half shoulder spans on a head with hair" % size
                if why:
                    if bad:
                        row["status"] = "FAIL"
                    elif row["status"] == "ok":
                        row["status"] = "WARN"
                    row["why"].append(why)
            if item.get("encloses"):
                void = head_void(canvas, item, skel)
                if void is not None:
                    row["void"] = round(void[0], 4)
                    row["patch"] = round(void[1], 4)
                    row["snout"] = round(void[2], 4)
                    for v, lim, what in ((void[0], VOID, "is left as a hole round the helm"),
                                         (void[1], PATCH, "(hair) is bared as unpainted trunk round the helm"),
                                         (void[2], SNOUT, "(face) is bared as the plain-skin patch in front of the helm")):
                        if v > lim[1]:
                            if v > lim[0]:
                                row["status"] = "FAIL"
                            elif row["status"] == "ok":
                                row["status"] = "WARN"
                            row["why"].append("%.1f%% of the head art %s" % (100 * v, what))
            off = eye_off(item, race)
            if off is not None:
                row["eye_off"] = round(off, 3)
                if abs(off) > EYE_OFF[0]:
                    row["status"] = "FAIL"
                    row["why"].append("eye slots %.2f head radii off the eyes" % off)
                elif abs(off) > EYE_OFF[1]:
                    if row["status"] == "ok":
                        row["status"] = "WARN"
                    row["why"].append("eye slots %.2f head radii off the eyes" % off)
        if slot == "back":
            check_back(canvas, item, skel, row, [l for l in layers if l[2] == side])
        if mask[0].any() or mask[-1].any() or mask[:, 0].any() or mask[:, -1].any():
            if slot not in ("main_hand", "off_hand"):
                row["status"] = "FAIL"
                row["why"].append("runs off the canvas")
        row["why"] = "; ".join(row["why"])
        rows.append(row)
    return rows


def run(races, items):
    skel = core.skeleton()
    loaded = [core.load_item(i) for i in items]
    rows = []
    for race, variant in races:
        canvas = RaceCanvas(race, variant, held_reach(core.load_race(race, variant), items))
        need = [n for n in skel["required_frames"] if n not in canvas.data["frames"]]
        if need:
            rows.append({"race": race, "variant": variant, "item": "-", "slot": "-", "status": "FAIL",
                         "why": "race pack lacks required frames: %s" % ", ".join(need)})
            continue
        for item in loaded:
            rows.extend(check_pair(canvas, item, skel))
    return rows


def summarise(rows, out=sys.stdout):
    counts = {}
    for r in rows:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    by_item = {}
    for r in rows:
        by_item.setdefault(r["item"], {}).setdefault(r["status"], []).append(r)
    print("%-26s %5s %5s %5s %5s   worst" % ("item", "ok", "WARN", "FAIL", "n/a"), file=out)
    for item in sorted(by_item):
        d = by_item[item]
        bad = d.get("FAIL", []) + d.get("WARN", [])
        worst = ""
        if bad:
            b = bad[0]
            worst = "%s%s: %s" % (b["race"], ("/" + b["side"]) if b.get("side") else "", b["why"])
        print("%-26s %5d %5d %5d %5d   %s" % (item, len(d.get("ok", [])), len(d.get("WARN", [])),
                                             len(d.get("FAIL", [])), len(d.get("n/a", [])), worst[:70]), file=out)
    print("TOTAL  " + "  ".join("%s=%d" % kv for kv in sorted(counts.items())), file=out)
    return counts


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--races", default="")
    ap.add_argument("--items", default="")
    ap.add_argument("--json", default="")
    ap.add_argument("--list", action="store_true", help="print every WARN/FAIL row")
    a = ap.parse_args(argv)
    races = core.list_races()
    if a.races:
        want = a.races.split(",")
        races = [(r, v) for r, v in races if r in want or "%s/%s" % (r, v) in want]
    items = a.items.split(",") if a.items else core.list_items()
    rows = run(races, items)
    counts = summarise(rows)
    if a.list:
        for r in rows:
            if r["status"] in ("WARN", "FAIL"):
                print("  %-4s %-20s %-24s %s %s" % (r["status"], r["race"], r["item"], r.get("side", ""), r["why"]))
    if a.json:
        core.save_json(a.json, {"counts": counts, "rows": rows})
    return 1 if counts.get("FAIL") else 0


if __name__ == "__main__":
    sys.exit(main())
