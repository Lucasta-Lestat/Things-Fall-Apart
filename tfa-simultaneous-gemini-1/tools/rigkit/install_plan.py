"""Install a guide paint-over (gen_plan candidate) as a race pack.

    python -m tools.rigkit.install_plan <painting.png> --race orc --variant tilt15
    python -m tools.rigkit.install_plan --race orc          the painting and options recorded in the race spec
                                    ("install" in tools/rigkit/races_td/<race>.json, see spec_install); the
                                    variant is `default` once the race has a `legacy` variant, else `tilt15`
        [--guide PREFIX]            default: the painting's own tag, "<tag>_<i>.png" -> "<tag>.guide"
        [--match orc/legacy]        pack whose in-game size the new pack must have (default: <race>/legacy
                                    when it exists, else <race>/default)
        [--match-by span]           span | shoulders | head | arm   (see MEASURES)
        [--world-scale X]           skip the match and set it
        [--keep-legs] [--keep-shoulder-cut] [--no-head-snap] [--hair paint] [--snap-symmetric] [--debug DIR]
                                    (each overrides the spec's "install" block)
    python -m tools.rigkit.install_plan --sheet OUT.jpg --race orc --variant tilt15 [--match orc/default]
        side-by-side contact sheet, matched pack | new pack, one outfit per row (no install)

Writes Rigs/races/<race>/<variant>/{body.png, labels.png, race.json} and runs
build_race on it (which adds head.png and the derived frames).

What it does, in order:

  key      the flat grey ground becomes alpha from the painting's OWN silhouette. Grey,
           soft, outline-free pixels reachable from the ground (the contact shadow) are
           peeled off, ground between the fingers is cut out, and each rim pixel gets the
           alpha and colour of the paint it is a mix with (the contour line where there
           is one), so no grey survives in the edge and no thin line is lost (see key).
  labels   the guide's label map is the starting point (same canvas as the painting),
           then three corrections, each a property of paint-overs in general:
             * shoulder: the guide draws the deltoid as trunk with the arm capsule
               ending inside it. Trunk pixels outboard of the capsule's inner end become
               upper arm, so the shoulder seam is the armpit line, as in the legacy packs.
             * legs: a tilted guide shows a sliver of thigh beside the belly. Too small
               to carry a leg frame, so the leg label is dropped and those pixels go to
               the nearest remaining label (trunk or foot). derive.py then reports "legs
               not visible from above" by its ordinary rule.
             * head: the model paints the head a little larger than the guide's (the jaw
               drops past it). The face/trunk boundary is re-found on the painting's own
               contour line by a watershed between a core of the guide head and the
               trunk well away from it (snap_head). The head keeps its own rim where it
               stands clear of the trunk.
             * hair (option "hair": "paint"): the hair label is cut again on the painted
               hair's colour (recut_hair); guide hair painted as skin becomes face, trunk
               or upper arm.
           Finally every pixel takes the label of the nearest labelled pixel and the map
           is cut to the opaque silhouette: labels cover alpha >= 128 and nothing else.
  resample crop to the silhouette + PACK_MARGIN, long side PACK_SIDE (section 4.1).
  scale    world_scale is solved so one measure (default: fingertip span) is the same
           number of world px as on --match. The other measures are printed, because a
           new camera cannot match all of them at once.

This tool imports from gen_plan but never edits it.
"""
import argparse
import os
import re
import sys

import cv2
import numpy as np
from PIL import Image
from scipy import ndimage as ndi

from . import build_race, core
from .derive import PALETTE, LabelError, derive_frames, label_masks

PACK_SIDE = 1024
PACK_MARGIN = 9           # px of clear canvas around the silhouette, as in the legacy packs
NAMES = [None] + list(PALETTE)          # label index 0 = background
RGB = np.array([(0, 0, 0)] + [PALETTE[n] for n in PALETTE], np.uint8)
IDX = {n: i for i, n in enumerate(NAMES)}
SHADOW_REACH = 6          # px the contact-shadow peel may reach inside the guide's silhouette
HEAD_BAND = 0.55          # head snap: search this share of the skull radius either side of the guide's edge


# ---------------------------------------------------------------- key

CONTOUR_INK = (45, 42, 48)    # option "contour": "darken": the charcoal a grey contour is inked over with


def darken_contour(rgb, grow=1):
    """Option "contour": "darken" (spec "install"). A painting whose contour is a warm grey about as
    light as the ground (dhampir_female r2_2: line lum ~87 on a 126 ground) reads faint over bright
    floors. The near-neutral dark pixels within 4 px of the silhouette edge are inked charcoal, and the
    line is grown `grow` px outward so a thin line keeps three dark pixels. Nothing else is touched.
    rgb: HxWx3 uint8. Returns the new uint8 array and the number of pixels inked."""
    a = rgb.astype(np.float32)
    bg = np.median(a[:24, :24].reshape(-1, 3), 0)
    d = np.abs(a - bg).max(-1)
    ch = a.max(-1) - a.min(-1)
    lum = a @ np.array([0.299, 0.587, 0.114], np.float32)
    sil = _largest(d > 12)
    sil = ndi.binary_fill_holes(ndi.binary_closing(sil, iterations=1))
    band = sil & ~ndi.binary_erosion(sil, iterations=4)
    t = np.clip((120.0 - lum) / 8.0, 0.0, 1.0) * (band & (ch < 30))
    line = t > 0.5
    ring = ndi.binary_dilation(sil, iterations=grow) & ~sil & ndi.binary_dilation(line, iterations=grow + 1)
    t = np.maximum(t, ring.astype(np.float32))
    out = a * (1 - t[:, :, None]) + np.array(CONTOUR_INK, np.float32) * t[:, :, None]
    return np.clip(np.round(out), 0, 255).astype(np.uint8), int((t > 0.5).sum())


GROUND_TOL = 10           # a pixel this close to the ground colour (max channel) and colourless IS ground
POCKET_REACH = 10         # px that ground may be followed inside the guide's silhouette (anywhere in its hands)
LINE_DROP = 14            # a pixel this much darker than its 2.5 px surroundings is a drawn line, never shadow
GUIDE_SLACK = 14          # px past the guide's edge where enclosed grey paint is still taken for paint
THIN_D = 10               # a drawn line differs from the ground by more than this (max channel)
TINT_CHROMA = 5.5         # at the hands: smoothed chroma at or above this is tinted paint (claws, nails), not ground
WEB_REACH = 5             # px: a closing this deep fills the notch between two fingers
WEB_MAX_PX = 40           # largest patch of ground tone at a finger web that is taken for ground
FLAT_CHROMA = 5           # mean chroma of an enclosed patch below which it is flat ground, not grey paint
MATTE_TOL = 14            # largest residual (max channel) for a rim pixel to count as ground + one paint colour


def _largest(m):
    lab, n = ndi.label(m)
    if n <= 1:
        return m
    return lab == (1 + int(np.argmax(ndi.sum(m, lab, range(1, n + 1)))))


def key(rgb, gmask=None, hands=None):
    """rgb: HxWx3 uint8 painting on flat grey. Returns (rgb float HxWx3 with the ground
    replaced by bled paint, alpha float HxW in 0..1, info).

    gmask: the guide's silhouette, when there is one. It makes the key safe for pale grey paint
    (white feathers, silver hair, ashen skin), which is as grey as the ground: paint enclosed by the
    contour line is kept wherever the guide has figure, and the contact-shadow peel never reaches
    more than SHADOW_REACH px inside the guide's silhouette.
    hands: the guide's hand region (grown a little). Fingers are never painted where the guide has
    them, so there plain ground is ground however deep inside the guide's silhouette it lies.

    Three rules keep the edge honest:
      * ground is ground: flat ground-coloured pixels that connect to the outside (the V between
        two fingers, which a morphological closing fills) are cut out again;
      * a drawn line is never contact shadow: the peel skips pixels darker than their surroundings,
        so a grey contour on pale skin survives it;
      * the rim is matted per pixel against the paint it is a mix WITH: a rim pixel takes the alpha
        that explains it as ground + one neighbouring paint colour, and that colour. A thin dark
        contour on pale skin is its own colour (alpha 1), not a failed mix of ground and skin."""
    a = rgb.astype(np.float32)
    k = 24
    corners = np.concatenate([a[:k, :k].reshape(-1, 3), a[:k, -k:].reshape(-1, 3),
                              a[-k:, :k].reshape(-1, 3), a[-k:, -k:].reshape(-1, 3)])
    bg = np.median(corners, 0)
    d = np.abs(a - bg).max(-1)
    chroma = a.max(-1) - a.min(-1)
    lum = a @ np.array([0.299, 0.587, 0.114], np.float32)
    fg = (chroma > 14) | (d > 45)
    fg0 = fg.copy()
    # a thin contour line is paler than its ink where it is one or two pixels wide (it is half
    # ground already): a drawn line that touches the figure belongs to it
    relief = lum - ndi.gaussian_filter(lum, 2.5)
    line = relief < -LINE_DROP
    thin = line & (d > THIN_D) & ~fg & ndi.binary_dilation(fg, iterations=3)
    fg |= ndi.binary_propagation(ndi.binary_dilation(fg, iterations=1) & thin, mask=thin)
    outlined = np.zeros(d.shape, bool)
    if hands is not None:
        # grey claws and nails at the fingertips are the ground's own tone, but tinted by the paint:
        # the ground's chroma is noise (0 to 3), theirs a steady 6 to 10. There it is figure.
        tint = (ndi.gaussian_filter(chroma, 1.0) >= TINT_CHROMA) & hands & ~fg
        tint = ndi.binary_propagation(ndi.binary_dilation(fg, iterations=1) & tint, mask=tint)
        tint = ndi.binary_opening(tint, iterations=1)
        # a claw sticks out of the figure; a tinted wedge of web shadow sits in a notch between two
        # fingers, which a closing of the figure fills: only the protruding patches are claws
        notch = ndi.binary_closing(ndi.binary_opening(fg0, iterations=2), iterations=WEB_REACH)
        tl, tn = ndi.label(tint)
        if tn:
            out_share = np.asarray(ndi.mean(~notch, tl, np.arange(1, tn + 1)))
            tint = np.isin(tl, 1 + np.nonzero(out_share >= 0.5)[0])
        fg |= tint
        outlined |= tint
    ground = (d < GROUND_TOL) & (chroma < 8) & ~outlined
    if gmask is not None:
        # grey paint inside a contour: fill what the line encloses BEFORE the opening can break a thin
        # line. Where the guide has figure; and, a little past its edge (a painting is never exactly on
        # the guide), wherever the enclosed patch is paint, not flat ground.
        # A patch is flat ground only when it is as colourless as the ground itself: grey claws and
        # nails carry a faint tint of the paint (chroma 6 to 10 against the ground's 0 to 3).
        enc = ndi.binary_fill_holes(ndi.binary_closing(fg, iterations=1)) & ~fg
        wide = ndi.binary_dilation(gmask, iterations=GUIDE_SLACK)
        el, en = ndi.label(enc & wide)
        if en:
            ids = np.arange(1, en + 1)
            paintlike = ((np.asarray(ndi.mean(chroma, el, ids)) >= FLAT_CHROMA)
                         | (np.asarray(ndi.mean(d, el, ids)) >= GROUND_TOL + 2))
            painted = np.isin(el, 1 + np.nonzero(paintlike)[0])
            enc &= gmask | painted
            # drawn shapes of paint past the guide or at the hands (a claw, a nail) are never ground
            # or contact shadow, whatever their tone
            outlined |= painted & (~gmask if hands is None else (~gmask | hands))
        else:
            enc &= gmask
        fg = fg | enc
    fg = ndi.binary_opening(fg, iterations=1)
    if not fg.any():
        raise ValueError("nothing but ground in the painting")
    fg = _largest(fg)
    closed = ndi.binary_closing(fg, iterations=2)
    filled = ndi.binary_fill_holes(closed)
    # an enclosed patch of plain ground (between an arm and the trunk, say) stays a hole,
    # unless the guide has figure there (then it is grey paint); between fingers it is always a hole
    holes, hn = ndi.label(filled & ~closed)
    for i in range(1, hn + 1):
        m = holes == i
        if int(m.sum()) >= 40 and float(d[m].mean()) < 12 and (gmask is None or float(gmask[m].mean()) < 0.5):
            filled &= ~m
        elif hands is not None and int(m.sum()) >= 6 and float(hands[m].mean()) > 0.5 and float(ground[m].mean()) > 0.8:
            filled &= ~m
    fg = filled
    # ground the closing swallowed: flat ground colour, connected to the outside
    # (in a narrow gap the ground takes a little colour from the paint either side: there it is told
    # by its tone, the ground's, standing lighter than the lines that wall it in)
    bl = float(bg @ np.array([0.299, 0.587, 0.114], np.float32))
    gap = (np.abs(lum - bl) < 10) & (chroma < 22) & (d < 20) & (relief > 15)
    may = fg & (ground | gap) & ~outlined
    if gmask is not None:
        deep = ndi.binary_erosion(gmask, iterations=POCKET_REACH)
        may &= ~deep if hands is None else (~deep | hands)
    pocket = ndi.binary_propagation(ndi.binary_dilation(~fg, iterations=1) & may, mask=may)
    lab, n = ndi.label(pocket)
    if n:
        sizes = ndi.sum(pocket, lab, range(1, n + 1))
        pocket = np.isin(lab, 1 + np.nonzero(sizes >= 4)[0])
    fg &= ~pocket
    # contact shadow: grey (no chroma), lighter than the contour line, soft, and connected to
    # the ground. Peeling stops at the dark outline and at any drawn line, so paint is never eaten.
    shadowlike = fg & (chroma < 12) & (lum > 72) & (lum < float(bg.mean()) + 6) & ~line & ~outlined
    if gmask is not None:
        near = ~ndi.binary_erosion(gmask, iterations=SHADOW_REACH)
        shadowlike &= near if hands is None else (near | hands)
    seed = ndi.binary_dilation(~fg, iterations=1) & shadowlike
    shadow = ndi.binary_propagation(seed, mask=shadowlike)
    fg &= ~shadow
    web = np.zeros_like(fg)
    if hands is not None:
        # the far end of a narrow finger web: a few pixels of ground tinted by the paint either side
        # (too coloured for the pocket rule), left on the open side of the web. Small patches of the
        # ground's tone touching the outside are ground; a grey hand is one large patch and stays.
        webby = fg & hands & ~outlined & (np.abs(lum - bl) < 12) & (chroma < 20) & (d < 22)
        wl, wn = ndi.label(webby)
        if wn:
            ids = np.arange(1, wn + 1)
            sizes = np.asarray(ndi.sum(webby, wl, ids))
            touch = np.asarray(ndi.maximum(ndi.binary_dilation(~fg, iterations=2), wl, ids)) > 0
            web = np.isin(wl, 1 + np.nonzero((sizes <= WEB_MAX_PX) & touch)[0])
            fg &= ~web
    fg = _largest(ndi.binary_opening(fg, iterations=1))

    # matte the rim. A rim pixel is  alpha * F + (1 - alpha) * ground  for ONE paint colour F, and F
    # is whichever deeper neighbour explains it: the contour line for a line pixel, skin for skin.
    depth = ndi.distance_transform_edt(fg)
    band = ndi.binary_dilation(fg, iterations=1) & (depth < 2.5)        # one px outside, two inside
    va = a - bg
    own = (va * va).sum(-1)
    best = np.zeros(fg.shape, np.float32)
    alpha = fg.astype(np.float32)
    out = a.copy()
    for dy in range(-2, 3):
        for dx in range(-2, 3):
            if (dy == 0 and dx == 0) or dy * dy + dx * dx > 8:
                continue
            Fk = np.roll(a, (dy, dx), (0, 1))
            dk = np.roll(depth, (dy, dx), (0, 1))
            vF = Fk - bg
            n2 = (vF * vF).sum(-1)
            al = np.clip((va * vF).sum(-1) / np.maximum(n2, 1.0), 0.0, 1.0)
            res = np.abs(va - al[:, :, None] * vF).max(-1)
            ok = band & (dk >= np.maximum(depth + 0.9, 1.9)) & (res < MATTE_TOL) & (n2 > best) & (n2 > own * 1.02)
            best[ok] = n2[ok]
            alpha[ok] = al[ok]
            out[ok] = Fk[ok]
    # the second pixel in is only a mix when the first one is: behind an opaque line it is plain paint
    # (pale grey paint lies on the grey axis, where "a mix with the ground" explains anything)
    second = band & (depth >= 1.9)
    first = np.where(fg & ~second, alpha, 1.0).astype(np.float32)
    alpha[second] = np.maximum(alpha, np.minimum(ndi.minimum_filter(first, size=3) + 0.45, 1.0))[second]
    out[second & (alpha >= 0.99)] = a[second & (alpha >= 0.99)]
    lone = band & ~fg & (best == 0)             # outside, and no paint explains it: ground
    alpha[lone] = 0.0
    solid = fg & ~(band & (alpha < 0.99))
    if not solid.any():
        solid = fg
    _, (iy, ix) = ndi.distance_transform_edt(~solid, return_indices=True)
    clear = ~fg & ~(band & (alpha > 0))
    out[clear] = a[iy, ix][clear]               # the ground carries clean paint colour (bleed)
    info = {"ground_rgb": [int(round(v)) for v in bg], "shadow_px": int(shadow.sum()),
            "pocket_px": int(pocket.sum()), "web_px": int(web.sum()), "silhouette_px": int(fg.sum())}
    return out, alpha, info


# ---------------------------------------------------------------- labels

def label_index(labels_rgb):
    """Guide label map -> index image (0 = background), nearest palette colour within tolerance."""
    img = labels_rgb.astype(np.int32)
    dist = np.abs(img[:, :, None, :] - RGB[None, None].astype(np.int32)).sum(-1)
    idx = dist.argmin(-1)
    idx[dist.min(-1) > 60] = 0
    return idx.astype(np.int32)


def hands_zone(glab, grow=12):
    """The guide's hands, grown: where key() treats plain ground as ground at any depth."""
    idx = label_index(glab)
    return ndi.binary_dilation((idx == IDX["hand_l"]) | (idx == IDX["hand_r"]), iterations=grow)


def fix_shoulders(idx, notes, inner_x=None, sides="lr"):
    """Deltoid -> upper arm: trunk pixels outboard of the arm capsule's inner end.

    inner_x: {"l": x, "r": x}, the capsule's inner end as the guide renderer saw it with the head
    taken away (guide JSON "arm_inner_x"). Without it the end is read off the visible upper-arm
    label, which a thick horn or a mane lying over the shoulder hides: the cut then lands under the
    horn and the arm loses the trunk. Either way a move that leaves the arm clear of the trunk is
    undone, and the two sides are kept mirror images when only one of them can be read."""
    body = IDX["body"]
    ys, xs = np.nonzero(idx > 0)
    cx = (xs.min() + xs.max()) / 2.0
    xx = np.arange(idx.shape[1])[None, :]
    seen = {}
    for s, sign in (("l", -1), ("r", 1)):
        up = idx == IDX["upperarm_" + s]
        if up.any():
            cols = np.nonzero(up.any(0))[0]
            seen[s] = float(cols.max() if sign < 0 else cols.min())
    if inner_x is None and len(seen) == 2:
        # the figure is symmetric: a side whose arm starts further out than the other's has its
        # inner end hidden (a horn, a lock of hair); it takes the other side's, mirrored
        dl, dr = cx - seen["l"], seen["r"] - cx
        if abs(dl - dr) > 6:
            near = min(dl, dr)
            seen = {"l": cx - near, "r": cx + near}
            notes.append("shoulder: one arm's inner end is hidden; both cut at the nearer one, mirrored")
    for s, sign in (("l", -1), ("r", 1)):
        up = idx == IDX["upperarm_" + s]
        if not up.any() or s not in sides:
            continue
        inner = float(inner_x[s]) if inner_x and s in inner_x else seen[s]
        out = (idx == body) & ((xx < inner) if sign < 0 else (xx > inner))
        # only the mass attached to the arm, never a far hip or a foot-side sliver
        lab, n = ndi.label(out | up)
        keep = np.zeros_like(out)
        for i in np.unique(lab[up]):
            keep |= lab == i
        moved = out & keep
        new_up = up | moved
        if not (ndi.binary_dilation(new_up, iterations=3) & (idx == body) & ~moved).any():
            notes.append("shoulder %s: cut left where the guide has it (moved to x=%d the arm would lose the trunk)"
                         % (s, int(inner)))
            continue
        idx[moved] = IDX["upperarm_" + s]
        notes.append("shoulder %s: %d px of trunk outboard of x=%d relabelled upper arm (cut was inside the deltoid)"
                     % (s, int(moved.sum()), int(inner)))
    return idx


def drop_legs(idx, notes):
    n = 0
    for s in ("l", "r"):
        m = idx == IDX["leg_" + s]
        n += int(m.sum())
        idx[m] = 0
    if n:
        notes.append("legs: %d px of thigh sliver folded into the nearest label (no leg frame from this camera)" % n)
    return idx


def voronoi(idx):
    """Every pixel takes the label of the nearest labelled pixel."""
    _, (iy, ix) = ndi.distance_transform_edt(idx == 0, return_indices=True)
    return idx[iy, ix]


RING_SOLID = 9            # px: trunk narrower than this, made of pixels the guide called head, is head rim


def snap_head(idx, rgb, alpha, skull_r, notes, symmetric=False):
    """Move the head/trunk boundary onto the painted contour. `idx` must be full-coverage.

    The contest is between head and trunk only, and only where they meet:
      * the head's own contour line, where the head stands clear of the trunk (a bald cranium, a
        hat, a horn over open ground), goes to neither marker. It stays head: a thin rim of trunk
        label round the head would stretch the torso frame to the top of the head;
      * a patch of trunk the guide's head ENCLOSES (shoulder seen through the curl of a horn,
        between an ear and the skull) stays trunk;
      * symmetric=True (spec "install": {"snap_symmetric": true}): trunk the head gains on one side
        only goes back, for a head whose watershed leaks down the chest on one side."""
    head_ids = [IDX[n] for n in ("face", "hair") if (idx == IDX[n]).any()]
    if not head_ids:
        return idx
    fg = alpha >= 0.5
    head = np.isin(idx, head_ids) & fg
    band = max(4, int(round(HEAD_BAND * skull_r)))
    inner = max(2, int(round(0.10 * skull_r)))
    sure_head = ndi.binary_erosion(head, iterations=inner)
    near = ndi.binary_dilation(head, iterations=band)
    trunk = fg & (idx == IDX["body"])
    windows = ndi.binary_erosion(ndi.binary_fill_holes(head) & trunk, iterations=2)
    sure_trunk = (trunk & ~near) | windows
    markers = np.zeros(idx.shape, np.int32)
    markers[~fg] = 1
    markers[fg & ~trunk & ~head] = 1          # arms, feet: never part of this contest
    markers[sure_trunk] = 2
    markers[sure_head] = 3
    img = cv2.GaussianBlur(np.clip(rgb, 0, 255).astype(np.uint8), (0, 0), 1.2)
    cv2.watershed(img, markers)
    won = (markers == 3) | ((markers == -1) & ndi.binary_dilation(markers == 3, iterations=1))
    new_head = (ndi.binary_opening(won, iterations=1) | sure_head) & fg
    # close pinholes only: trunk seen through a horn's curl or between a lock and the neck stays trunk
    gaps, gn = ndi.label(ndi.binary_fill_holes(new_head) & ~new_head)
    for i in range(1, gn + 1):
        g = gaps == i
        if int(g.sum()) < 0.02 * float(head.sum()) or not (trunk & g).any():
            new_head |= g & fg
    if windows.any():
        new_head &= ~(ndi.binary_dilation(windows, iterations=2) & trunk)
    if symmetric:
        gain = new_head & trunk
        leak = ndi.binary_opening(gain & ~gain[:, ::-1] & trunk[:, ::-1], iterations=2)
        new_head &= ~leak
    # the rim: head pixels the head lost that do not make solid trunk
    lost = head & ~new_head
    trunk_new = (trunk | lost) & ~new_head
    solid = ndi.binary_opening(trunk_new, structure=np.ones((RING_SOLID, RING_SOLID), bool))
    rim = lost & ~ndi.binary_dilation(solid, iterations=2)
    rim |= lost & ~ndi.binary_dilation(trunk, iterations=band + 2)
    new_head |= rim
    # guard: a watershed that leaks down the chest is worse than the guide's own cut
    grow = float(new_head.sum()) / max(float(head.sum()), 1.0)
    if not (0.8 <= grow <= 1.6):
        notes.append("head snap rejected (area x%.2f); kept the guide's head label" % grow)
        return idx
    main = max(head_ids, key=lambda i: int((idx == i).sum()))
    out = idx.copy()
    out[np.isin(idx, head_ids) & ~new_head & (trunk | head)] = IDX["body"]
    out[new_head & (idx == IDX["body"])] = main
    notes.append("head: label snapped to the painted contour (area x%.2f of the guide's head%s)" % (
        grow, "; %d px of head rim kept" % int(rim.sum()) if rim.any() else ""))
    return out


def ring_to_head(idx, alpha, notes):
    """Trunk label in a thin ring round the top of the head is the head's own contour (or, behind a
    mane, a sliver of the guide's upper back): it goes to the head label it borders. Left as trunk it
    stretches the torso frame to the top of the head and garments bulge up behind it. Thin = not part
    of any RING_SOLID-wide piece of trunk; top = above the head's centre. `idx` must be full-coverage."""
    fg = alpha >= 0.5
    head = np.isin(idx, [IDX["face"], IDX["hair"]]) & fg
    if not head.any():
        return idx
    body = (idx == IDX["body"]) & fg
    solid = ndi.binary_opening(body, structure=np.ones((RING_SOLID, RING_SOLID), bool))
    thin = body & ~ndi.binary_dilation(solid, iterations=2)
    ys = np.nonzero(head.any(1))[0]
    top = np.zeros_like(head)
    top[: int(round(ys.mean()))] = True
    ring = thin & top & ndi.binary_dilation(head, iterations=6)
    # keep only pieces that touch the head
    rl, rn = ndi.label(ring)
    if rn:
        touch = np.asarray(ndi.maximum(ndi.binary_dilation(head, iterations=1), rl, np.arange(1, rn + 1))) > 0
        ring = np.isin(rl, 1 + np.nonzero(touch)[0])
    if not ring.any():
        return idx
    src = np.where(head, idx, 0)
    _, (iy, ix) = ndi.distance_transform_edt(src == 0, return_indices=True)
    out = idx.copy()
    out[ring] = src[iy, ix][ring]
    notes.append("head ring: %d px of thin trunk label round the top of the head given to the head" % int(ring.sum()))
    return out


# ---------------------------------------------------------------- hair

BROW_PX = 5               # hair on the face narrower than 2 x this (a brow, a strand) is face
HAIR_MIN_SPLIT = 0.35     # share of the guide's hair core that must be unlike skin for the re-cut to run


def _palette(px, k):
    px = np.ascontiguousarray(px, np.float32)
    if len(px) > 20000:
        px = px[np.random.RandomState(7).choice(len(px), 20000, replace=False)]
    k = max(1, min(k, len(px) // 50))
    crit = (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 30, 0.5)
    cv2.setRNGSeed(7)
    _, _, cen = cv2.kmeans(px, k, None, crit, 3, cv2.KMEANS_PP_CENTERS)
    return cen


def _pal_dist(labimg, cen):
    d = None
    for c in cen:
        e = np.sqrt(((labimg - c) ** 2).sum(-1))
        d = e if d is None else np.minimum(d, e)
    return d


def recut_hair(idx, rgb, alpha, skull_r, notes):
    """Re-cut the hair label on the PAINTING (spec "install": {"hair": "paint"}).

    The guide's hair is a few stiff forms; the painted hair is its own shape, usually smaller, and
    the painted face is larger than the guide's strip. Hair the guide has and the painting does not
    is bare skin that would rotate with the head and be drawn above collars. So:
      1. colour models. Skin: what the painting has on the arms and in the core of the face. Hair:
         what it has in the core of the guide's hair that is unlike skin. No clear difference (fur
         the colour of the mane, a bald head), no re-cut;
      2. a graph cut (cv2.grabCut) over the head and its surroundings splits hair from everything
         else along the painted edges;
      3. guide hair that is not painted hair becomes face where the face's own contour encloses it
         (the forehead under a fringe, the chin) and trunk or upper arm elsewhere, by a watershed
         from the sure face, the sure trunk and the arms; painted hair outside the guide's becomes
         hair. Hair-coloured specks apart from the mass (brows) stay what they were.
    `idx` must be full-coverage. Returns the new index map."""
    if not (idx == IDX["hair"]).any():
        return idx
    fg = alpha >= 0.5
    hair0 = (idx == IDX["hair"]) & fg
    face0 = (idx == IDX["face"]) & fg
    img8 = np.clip(rgb, 0, 255).astype(np.uint8)
    lab = cv2.cvtColor(cv2.GaussianBlur(img8, (0, 0), 0.8), cv2.COLOR_RGB2LAB).astype(np.float32)
    arms = np.zeros_like(fg)
    for n in ("upperarm_l", "upperarm_r", "forearm_l", "forearm_r"):
        arms |= idx == IDX[n]
    skin_px = ndi.binary_erosion(arms & fg, iterations=4)
    if face0.any() and int(skin_px.sum()) < 4000:
        # the face only when the arms are too small to model: a fringe painted over the guide's face
        # strip would teach the skin model the hair's colour
        skin_px |= ndi.binary_erosion(face0, iterations=max(2, int(0.08 * skull_r)))
    if int(skin_px.sum()) < 400:
        notes.append("hair: too little skin to model; the guide's hair label kept")
        return idx
    skin_c = _palette(lab[skin_px], 8)
    d_skin = _pal_dist(lab, skin_c)
    T = max(12.0, float(np.percentile(d_skin[skin_px], 99)) * 1.6)
    core = ndi.binary_erosion(hair0, iterations=max(2, int(0.06 * skull_r)))
    if not core.any():
        core = hair0
    unlike = core & (d_skin > T)
    split = float(unlike.sum()) / float(core.sum())
    if split < HAIR_MIN_SPLIT:
        notes.append("hair: paint under the guide's hair is like the skin (%.0f %% unlike): label kept" % (100 * split))
        return idx
    hair_c = _palette(lab[unlike], 8)
    d_hair = _pal_dist(lab, hair_c)
    reach = max(6, int(round(0.45 * skull_r)))
    zone = fg & ndi.binary_dilation(hair0 | face0, iterations=reach)
    likely = d_hair < d_skin
    mask = np.full(idx.shape, cv2.GC_BGD, np.uint8)
    mask[zone] = np.where(likely[zone], cv2.GC_PR_FGD, cv2.GC_PR_BGD)
    mask[unlike & (d_hair < 0.5 * d_skin)] = cv2.GC_FGD
    sure_skin = zone & (d_skin < 0.35 * T) & (d_hair > 2.0 * T) & ~ndi.binary_dilation(hair0, iterations=2)
    mask[sure_skin] = cv2.GC_BGD
    ys, xs = np.nonzero(zone)
    pad = 8
    y0, y1 = max(ys.min() - pad, 0), min(ys.max() + pad + 1, idx.shape[0])
    x0, x1 = max(xs.min() - pad, 0), min(xs.max() + pad + 1, idx.shape[1])
    sub = np.ascontiguousarray(mask[y0:y1, x0:x1])
    if not ((sub == cv2.GC_FGD).any() and ((sub == cv2.GC_BGD) | (sub == cv2.GC_PR_BGD)).any()):
        notes.append("hair: no seeds for the cut; the guide's hair label kept")
        return idx
    cv2.setRNGSeed(7)
    cv2.grabCut(np.ascontiguousarray(img8[y0:y1, x0:x1][:, :, ::-1]), sub,
                None, np.zeros((1, 65)), np.zeros((1, 65)), 4, cv2.GC_INIT_WITH_MASK)
    hair = np.zeros_like(fg)
    hair[y0:y1, x0:x1] = (sub == cv2.GC_FGD) | (sub == cv2.GC_PR_FGD)
    hair &= zone
    hair = ndi.binary_closing(hair, iterations=2) & zone      # strand lines inside the mass
    hair = ndi.binary_opening(hair, iterations=1)
    hl, hn = ndi.label(hair)
    if hn:
        sizes = np.asarray(ndi.sum(hair, hl, range(1, hn + 1)))
        touch = np.asarray(ndi.maximum(core, hl, range(1, hn + 1))) > 0
        keep = 1 + np.nonzero((sizes >= 0.04 * sizes.max()) & (touch | (sizes >= 0.25 * sizes.max())))[0]
        hair = np.isin(hl, keep)
    holes = ndi.binary_fill_holes(hair) & ~hair
    gl, gn = ndi.label(holes)
    if gn:
        gs = np.asarray(ndi.sum(holes, gl, range(1, gn + 1)))
        hair |= np.isin(gl, 1 + np.nonzero(gs < 0.004 * float(hair.sum()))[0])   # pinholes; a face stays a hole
    # the painted contour round the hair goes with the hair
    lum = rgb @ np.array([0.299, 0.587, 0.114], np.float32)
    dark = (lum - ndi.gaussian_filter(lum, 2.5)) < -LINE_DROP
    hair |= ndi.binary_dilation(hair, iterations=2) & dark & zone & ~sure_skin
    # brows and lash lines joined to a fringe by a strand: thin hair-coloured lines on the face are face
    thin = hair & ~ndi.binary_dilation(ndi.binary_opening(hair, iterations=BROW_PX), iterations=1)
    tl, tn = ndi.label(thin)
    if tn and face0.any():
        near = ndi.binary_dilation(face0, iterations=BROW_PX + 1)
        share = np.asarray(ndi.mean(near, tl, np.arange(1, tn + 1)))
        hair &= ~np.isin(tl, 1 + np.nonzero(share >= 0.5)[0])
        hl, hn = ndi.label(hair)                # what a brow leaves behind: a speck apart from the mass
        if hn > 1:
            ids = np.arange(1, hn + 1)
            sizes = np.asarray(ndi.sum(hair, hl, ids))
            share = np.asarray(ndi.mean(near, hl, ids))
            hair &= ~np.isin(hl, 1 + np.nonzero((sizes < 0.02 * sizes.max()) & (share >= 0.5))[0])
    grow = float(hair.sum()) / max(float(hair0.sum()), 1.0)
    if not (0.25 <= grow <= 1.8):
        notes.append("hair re-cut rejected (area x%.2f); kept the guide's hair label" % grow)
        return idx
    # what the guide called hair and is not: face, trunk or arm, along the painted lines
    lost = hair0 & ~hair
    markers = np.zeros(idx.shape, np.int32)
    markers[~fg] = 1
    markers[hair] = 1
    others = fg & ~hair & ~lost
    seeds = {}
    for n in ("face", "body", "upperarm_l", "upperarm_r"):
        seeds[IDX[n]] = ndi.binary_erosion(others & (idx == IDX[n]), iterations=2)
    for i, m in seeds.items():
        markers[m] = 10 + i
    markers[others & (markers == 0)] = 1
    if lost.any():
        cv2.watershed(cv2.GaussianBlur(img8, (0, 0), 1.2), markers)
    out = idx.copy()
    out[hair & np.isin(idx, [IDX["face"], IDX["body"], IDX["upperarm_l"], IDX["upperarm_r"]])] = IDX["hair"]
    todo = lost.copy()
    for i in seeds:
        m = lost & (markers == 10 + i)
        out[m] = i
        todo &= ~m
    if todo.any():                              # watershed lines and unreached specks: nearest decided label
        src = np.where(todo | hair | ~fg, 0, out)
        _, (iy, ix) = ndi.distance_transform_edt(src == 0, return_indices=True)
        out[todo] = src[iy, ix][todo]
    notes.append("hair: label re-cut on the painted hair (area x%.2f of the guide's hair; %d px of guide hair "
                 "became skin labels)" % (grow, int(lost.sum())))
    return out


TIDY_FREE = ("over_garment", "hair", "face")   # labels that are honestly several blobs


def tidy(idx, min_keep=0.25):
    """A label is one blob: stray islands of a label go to the label around them. Not for
    over-garment anatomy (a tail shows on both sides of the trunk, wings come in pairs), nor for the
    head's labels (locks, braids, horns and ears stand apart from the skull); those only lose specks."""
    out = idx.copy()
    for i in np.unique(idx):
        if i == 0:
            continue
        lab, n = ndi.label(idx == i)
        if NAMES[i] in TIDY_FREE:
            if n > 1:
                sizes = ndi.sum(idx == i, lab, range(1, n + 1))
                for j, sz in enumerate(sizes, 1):
                    if sz < 30:
                        out[lab == j] = -1
            continue
        if n <= 1:
            continue
        sizes = ndi.sum(idx == i, lab, range(1, n + 1))
        big = sizes.max()
        for j, sz in enumerate(sizes, 1):
            if sz < min_keep * big:
                # a real patch of trunk inside the head's outline (shoulder seen through a horn's
                # curl) is trunk: only specks and slivers are folded away
                if NAMES[i] == "body" and sz >= 150 and ndi.binary_erosion(lab == j, iterations=3).any():
                    continue
                out[lab == j] = -1
    if (out == -1).any():
        hole = out == -1
        tmp = out.copy()
        tmp[hole] = 0
        _, (iy, ix) = ndi.distance_transform_edt((tmp == 0), return_indices=True)
        fill = tmp[iy, ix]
        out[hole] = fill[hole]
    return out


def shoulder_pins(lab, frames, notes, reach=6, tol=1.5):
    """derive.py finds the shoulder seam where the upper arm touches the trunk OR over-garment
    anatomy. A tail or a wing that passes behind an upper arm in the picture drags that seam (and
    with it the torso frame every garment hangs on) toward itself. When that happens the torso, back
    and upper-arm frames are measured again with the over-garment pixels near the arms left out, and
    pinned, so build_race keeps them. Returns {frame name: frame} (empty when nothing touches)."""
    og = np.abs(lab.astype(np.int32) - np.array(PALETTE["over_garment"], np.int32)).sum(2) <= 40
    if not og.any():
        return {}
    arms = np.zeros(og.shape, bool)
    for s in "lr":
        arms |= np.abs(lab.astype(np.int32) - np.array(PALETTE["upperarm_" + s], np.int32)).sum(2) <= 40
    near = og & ndi.binary_dilation(arms, iterations=reach)
    if not near.any():
        return {}
    clean = lab.copy()
    clean[near] = 0
    try:
        f2, _ = derive_frames(clean, 1.0)
    except Exception as e:                       # the arm hangs on the over-garment form alone: keep derive's answer
        notes.append("over-garment anatomy touches an upper arm and the seam could not be re-measured (%s)" % e)
        return {}
    names = ("torso", "back", "upperarm_l", "upperarm_r")
    moved = max(float(np.hypot(*(np.array(frames[n]["o"]) - np.array(f2[n]["o"])))) for n in names)
    if moved <= tol:
        return {}
    notes.append("over-garment anatomy touches an upper arm: torso, back and upper-arm frames pinned to the "
                 "trunk's own seam (it had moved %.1f px)" % moved)
    return {n: f2[n] for n in names}


# ---------------------------------------------------------------- scale

LABEL_FIX = "labels_fix.png"


def label_patch(folder):
    """A pack's stored label fix (`labels_fix.png` in the pack's folder), or None: (bool mask,
    RGB labels, note). The file is an RGBA picture on the pack's canvas; every opaque pixel says
    "this pixel has this label", in the label map's own colours. It holds what a person corrected
    in labels.png by hand after an install (hair-coloured paint the guide gave to an arm, skin it
    gave to the hair), so that a re-install from the source painting gives the corrected map
    again. Its PNG text field "note" is the line recorded in race.json install.label_fixes.

    Write one with `python -m tools.rigkit.install_plan --race R --save-label-fix "what and why"`
    after editing labels.png: it stores the pixels where labels.png differs from what the install
    itself derives."""
    path = os.path.join(folder, LABEL_FIX)
    if not os.path.exists(path):
        return None
    im = Image.open(path)
    note = (getattr(im, "text", None) or {}).get("note", "")
    px = np.asarray(im.convert("RGBA"))
    return px[:, :, 3] >= 128, px[:, :, :3], note


def apply_label_patch(lab, patch, opaque, notes=None):
    """`lab` with the patch's pixels set (only where the body is painted). Returns the new map."""
    mask, rgb, note = patch
    if mask.shape != lab.shape[:2]:
        raise ValueError("%s is %s, the pack is %s: the painting or its crop changed, redo the label fix"
                         % (LABEL_FIX, mask.shape[1::-1], lab.shape[1::-1]))
    sel = mask & opaque
    changed = int((sel & (lab != rgb).any(axis=2)).sum())
    out = lab.copy()
    out[sel] = rgb[sel]
    if notes is not None:
        notes.append(note or "%s: %d px relabelled by the pack's stored label fix" % (LABEL_FIX, changed))
    return out


def save_label_patch(folder, derived, note):
    """Store the pixels where the pack's labels.png differs from `derived` (the map the install
    makes on its own) as labels_fix.png. Returns the pixel count (0: nothing written)."""
    cur = np.asarray(Image.open(os.path.join(folder, "labels.png")).convert("RGB"))
    if cur.shape != derived.shape:
        raise ValueError("labels.png is %s, the install derives %s" % (cur.shape[1::-1], derived.shape[1::-1]))
    diff = (cur != derived).any(axis=2)
    path = os.path.join(folder, LABEL_FIX)
    if not diff.any():
        return 0
    from PIL import PngImagePlugin
    meta = PngImagePlugin.PngInfo()
    meta.add_text("note", note)
    px = np.zeros(cur.shape[:2] + (4,), np.uint8)
    px[diff, :3] = cur[diff]
    px[diff, 3] = 255
    Image.fromarray(px, "RGBA").save(path, optimize=True, pnginfo=meta)
    return int(diff.sum())


def measures(frames):
    """World-comparable lengths of a pack, in pack px."""
    tips = []
    for s in ("l", "r"):
        h = frames["hand_" + s]
        tips.append(np.array(h["o"]) + np.array(h["ax"]) * h["lx"])
    arm = np.mean([frames[p + s]["lx"] for s in ("_l", "_r") for p in ("upperarm", "forearm", "hand")]) * 3
    return {"span": float(np.hypot(*(tips[1] - tips[0]))),       # fingertip to fingertip
            "shoulders": 2.0 * float(frames["torso"]["lx"]),     # shoulder seam to shoulder seam
            "head": 2.0 * float(frames["head"]["lx"]),           # skull diameter
            "arm": float(arm)}                                   # shoulder seam -> fingertip, along the bones


# ---------------------------------------------------------------- install

def guide_prefix_for(painting):
    d, name = os.path.split(painting)
    m = re.match(r"(.+)_\d+(?:_dome)?\.png$", name)
    if not m:
        raise ValueError("cannot tell the guide from %r: pass --guide PREFIX" % name)
    return os.path.join(d, m.group(1) + ".guide")


OPTIONS = {"head_snap": True, "hair": "guide", "keep_legs": False, "keep_shoulder_cut": False,
           "snap_symmetric": False, "contour": "paint"}


def spec_install(race):
    """The race spec's "install" block (tools/rigkit/races_td/<race>.json), or {}: the painting a
    pack is made from and the label options it needs, so `install_plan --race R` alone rebuilds it.

        "install": {"painting": "r3_3.png",         file in tools/rigkit/out/plan/<race>/
                    "guide": "r3.guide",            optional guide prefix (default: the painting's tag)
                    "head_snap": true,              false = keep the guide's head / trunk boundary
                    "hair": "guide" | "paint",      "paint" re-cuts the hair label on the painted hair
                    "contour": "paint" | "darken",  "darken" inks a grey contour charcoal (darken_contour)
                    "keep_shoulder_cut": false, "keep_legs": false, "snap_symmetric": false,
                    "match_by": "span",
                    "world_scale": 0.1401}           a fixed size instead of matching <race>/legacy
                                                     (naga_male: its legacy art was never calibrated)"""
    from . import gen_plan
    try:
        return dict(gen_plan.RACES[race].get("install") or {})
    except KeyError:
        return {}


def install(painting, race, variant, guide=None, match=None, match_by="span", world_scale=None,
            keep_legs=False, keep_shoulder_cut=False, head_snap=True, debug=None, hair="guide",
            snap_symmetric=False, contour="paint", save_label_fix=None):
    """Make a race pack from a painting and its guide. A labels_fix.png in the pack's folder is
    applied to the derived label map (label_patch). Its under_fill.png and over_patch.png (stored
    paint, build_race.stored_paint) are kept and applied by the build. `save_label_fix` = a note: do not install;
    store the difference between the pack's hand-edited labels.png and the map this install
    derives as labels_fix.png."""
    guide = guide or guide_prefix_for(painting)
    stats = core.load_json(guide + ".json")
    rgb = np.asarray(Image.open(painting).convert("RGB"))
    glab = np.asarray(Image.open(guide + "_labels.png").convert("RGB"))
    gmask = np.asarray(Image.open(guide + "_mask.png").convert("L")) > 127
    if rgb.shape[:2] != glab.shape[:2]:
        rgb = np.asarray(Image.fromarray(rgb).resize(glab.shape[1::-1], Image.LANCZOS))
    notes = []
    if contour == "darken":
        rgb, n_ink = darken_contour(rgb)
        notes.append("contour: %d px of grey contour inked charcoal" % n_ink)
    paint, alpha, kinfo = key(rgb, gmask, hands_zone(glab))
    sil = alpha >= 0.5
    iou = float((sil & gmask).sum()) / float((sil | gmask).sum())
    if iou < 0.85:
        raise ValueError("painting and guide silhouettes overlap only %.2f: wrong guide?" % iou)

    skull_r = float(stats.get("skull_r_px", 60.0))

    def label_map(move_sides):
        nts = []
        ix = label_index(glab)
        if move_sides:
            ix = fix_shoulders(ix, nts, stats.get("arm_inner_x"), move_sides)
        if not keep_legs:
            ix = drop_legs(ix, nts)
        ix = voronoi(ix)
        if head_snap:
            ix = snap_head(ix, paint, alpha, skull_r, nts, snap_symmetric)
        if hair == "paint":
            ix = recut_hair(ix, paint, alpha, skull_r, nts)
        ix = ring_to_head(ix, alpha, nts)
        return ix, nts

    # crop + resample to the pack convention
    ys, xs = np.nonzero(alpha > 0)
    x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    k = float(PACK_SIDE - 2 * PACK_MARGIN) / float(max(x1 - x0, y1 - y0))
    m = int(round(PACK_MARGIN / k))
    x0, y0 = max(x0 - m, 0), max(y0 - m, 0)
    x1, y1 = min(x1 + m, alpha.shape[1]), min(y1 + m, alpha.shape[0])
    k = min(k, float(PACK_SIDE) / float(max(x1 - x0, y1 - y0)))
    w, h = int(round((x1 - x0) * k)), int(round((y1 - y0) * k))
    interp = cv2.INTER_AREA if k < 1.0 else cv2.INTER_CUBIC
    pa = cv2.resize(alpha[y0:y1, x0:x1], (w, h), interpolation=interp)
    pm = cv2.resize(paint[y0:y1, x0:x1] * alpha[y0:y1, x0:x1, None], (w, h), interpolation=interp)
    bleed = cv2.resize(paint[y0:y1, x0:x1], (w, h), interpolation=interp)
    col = np.where(pa[:, :, None] > 1e-3, pm / np.maximum(pa[:, :, None], 1e-3), bleed)
    a8 = np.clip(np.round(pa * 255.0), 0, 255).astype(np.uint8)
    a8[a8 < 6] = 0
    body = np.dstack([np.clip(np.round(col), 0, 255).astype(np.uint8), a8])
    opaque = a8 >= 128
    def resampled(ix):
        li = cv2.resize(ix[y0:y1, x0:x1].astype(np.uint8), (w, h), interpolation=cv2.INTER_NEAREST).astype(np.int32)
        li[~opaque] = 0
        li = tidy(li)
        li[~opaque] = 0
        assert ((li > 0) == opaque).all()
        return RGB[li]

    out = core.race_dir(race, variant)

    def derived(patch):
        """(label map, label_map's notes, fallback notes): the map this install makes, with
        `patch` (a stored label fix or None) applied before the frames are tried."""
        sides = "" if keep_shoulder_cut else "lr"
        fell = []
        while True:
            idx, more = label_map(sides)
            lab = resampled(idx)
            if patch is not None:
                lab = apply_label_patch(lab, patch, opaque)
            try:
                derive_frames(lab, 1.0)
                return lab, more, fell
            except LabelError as e:
                # the moved cut ended under a thick horn or a mane that the head label then took: the
                # arm no longer meets the trunk. That side keeps the guide's own cut.
                m_ = re.match(r"arm ([lr]):", str(e))
                if not sides or not m_ or m_.group(1) not in sides:
                    raise
                sides = sides.replace(m_.group(1), "")
                fell.append("shoulder %s: the moved cut left the arm without trunk; the guide's cut kept" % m_.group(1))

    if save_label_fix is not None:
        # the fix is what labels.png differs by from the map the install derives ON ITS OWN, shoulder
        # fallback included (goblin_female: the left side keeps the guide's cut)
        own, _, _ = derived(None)
        n = save_label_patch(out, own, save_label_fix)
        if n:
            # ... and a re-install with that fix must give labels.png back: the fallback is decided
            # on the patched map, which a fix could in principle steer differently
            again, _, _ = derived(label_patch(out))
            cur = np.asarray(Image.open(os.path.join(out, "labels.png")).convert("RGB"))
            if (again != cur)[opaque].any():
                raise ValueError("--save-label-fix: a re-install with the stored fix does not reproduce labels.png "
                                 "(%d px differ)" % int((again != cur).any(axis=2)[opaque].sum()))
        return {"label_fix_px": n, "dir": out}
    patch = label_patch(out)
    lab, more, fell = derived(patch)
    notes.extend(fell)
    notes.extend(more)
    if patch is not None:
        apply_label_patch(lab, patch, opaque, notes)        # the note only: the pixels are in already
    # the pack's stored paint (build_race.stored_paint) is a source file like the label fix: nothing
    # here removes it, build_race.build below lays it into trunk.png / over.png again (it refuses a
    # file that is not on the new canvas), and `pack_check paint` fails if it was not applied
    for name in (build_race.UNDER_FILL, build_race.OVER_PATCH):
        if os.path.exists(os.path.join(out, name)):
            notes.append("%s: the pack's stored paint, kept and applied by build_race" % name)

    os.makedirs(out, exist_ok=True)
    Image.fromarray(body, "RGBA").save(os.path.join(out, "body.png"), optimize=True)
    Image.fromarray(lab, "RGB").save(os.path.join(out, "labels.png"), optimize=True)

    # world scale: same in-game size as the matched pack, by one stated measure
    frames, _ = derive_frames(lab, 1.0)
    pins = shoulder_pins(lab, frames, notes)
    frames.update(pins)
    mine = measures(frames)
    ratios = {}
    ref_ws = None
    if match:
        mr, mv = (match.split("/") + ["default"])[:2]
        ref = core.load_race(mr, mv)
        ref_ws = float(ref["world_scale"])
        theirs = measures(ref["frames"])
        ratios = {name: theirs[name] * ref_ws / mine[name] for name in mine}
    if world_scale is None:
        if not ratios:
            raise ValueError("need --match or --world-scale")
        world_scale = ratios[match_by]
    path = os.path.join(out, "race.json")
    old = core.load_json(path) if os.path.exists(path) else {}
    data = {"id": race, "variant": variant, "art": "body.png", "labels": "labels.png",
            "size": [w, h], "world_scale": round(float(world_scale), 5), "facing": "south"}
    if match:
        data.update({k_: ref[k_] for k_ in ("race", "gender") if k_ in ref})
    else:
        # a fixed world_scale (no pack matched): the race and gender stay as they were, or
        # core.held_scale / RigFit would look body_size_mod up by the pack id
        data.update({k_: old[k_] for k_ in ("race", "gender") if k_ in old})
    data["source"] = "gen_plan paint-over: %s (guide %s, tilt %s deg)" % (
        os.path.basename(painting), os.path.basename(guide), stats.get("tilt_deg", "?"))
    data["install"] = {"match": match, "match_by": match_by, "guide_iou": round(iou, 4),
                       "px_per_source_px": round(k, 5), "key": kinfo, "label_fixes": notes,
                       "options": {"head_snap": bool(head_snap), "hair": hair, "keep_legs": bool(keep_legs),
                                   "keep_shoulder_cut": bool(keep_shoulder_cut),
                                   "snap_symmetric": bool(snap_symmetric), "contour": contour}}
    if old.get("promoted_from") and variant == "default":
        data["promoted_from"] = old["promoted_from"]
    if old.get("shoulder_joint"):                 # a hand decision (build_race.SHOULDER_MODES): kept
        data["shoulder_joint"] = old["shoulder_joint"]
    hand = [n for n in old.get("pinned", []) if n not in old.get("auto_pinned", [])]    # set by a person: kept
    kept = {n: old["frames"][n] for n in hand}
    kept.update({n: f for n, f in pins.items() if n not in kept})
    if kept:
        data["pinned"] = sorted(kept)
        data["frames"] = kept
    if pins:
        data["auto_pinned"] = sorted(n for n in pins if n not in hand)
    core.save_json(path, data)
    _, msg = build_race.build(race, variant)

    if debug:
        os.makedirs(debug, exist_ok=True)
        ov = (body[:, :, :3] * 0.45 + lab * 0.55).astype(np.uint8)
        ov[~opaque] = (40, 40, 40)
        Image.fromarray(ov).save(os.path.join(debug, "%s_%s_labels_over.png" % (race, variant)))
        for name, bgc in (("white", 255), ("black", 0), ("magenta", None)):
            c = np.array([255, 0, 255] if bgc is None else [bgc] * 3, np.float32)
            af = a8[:, :, None] / 255.0
            comp = (body[:, :, :3] * af + c * (1 - af)).astype(np.uint8)
            Image.fromarray(comp).save(os.path.join(debug, "%s_%s_on_%s.png" % (race, variant, name)))

    report = {"dir": out, "size": [w, h], "world_scale": data["world_scale"], "guide_iou": iou,
              "measures_px": mine, "match_ratios": ratios, "ref_world_scale": ref_ws,
              "notes": notes, "key": kinfo, "build": msg}
    return report


SHEET_OUTFITS = [
    ("bare", []),
    ("shirt (torso garment)", ["peasants_stained_shirt"]),
    ("blouse (torso garment)", ["nobles_blouse"]),
    ("breastplate (body armour)", ["breastplate"]),
    ("legionnaire + kettle helm", ["legionnaires_armor", "kettle_helm"]),
    ("great helm", ["great_helm"]),
    ("leather boots + gloves", ["leather_boot", "leather_glove"]),
    ("sabatons + gauntlets", ["plate_sabaton", "plate_gauntlet"]),
    ("longsword (held)", ["longsword"]),
    ("pack (back)", ["adventurer_pack"]),
    ("robes + hood + cape", ["dark_robes", "dark_hood", "red_cape"]),
    ("knight, everything", ["breastplate", "great_helm", "plate_sabaton", "plate_gauntlet", "longsword"]),
]


def compare_sheet(packs, out_path, outfits=None, px_per_world=3.0, tile=(760, 300)):
    """One column per pack, one row per outfit, every tile at the SAME world scale
    (px_per_world sheet px per world px), so a size mismatch between packs is visible."""
    from PIL import ImageDraw
    from .render import compose
    from .sheet import BG
    outfits = outfits or SHEET_OUTFITS
    skel = core.skeleton()
    side, head = 190, 24
    sheet = Image.new("RGB", (side + tile[0] * len(packs), head + tile[1] * len(outfits)), (30, 32, 30))
    dr = ImageDraw.Draw(sheet)
    for j, (race, variant) in enumerate(packs):
        dr.text((side + j * tile[0] + 6, 6), "%s/%s" % (race, variant), fill=(230, 230, 220))
    for i, (name, items) in enumerate(outfits):
        dr.text((6, head + i * tile[1] + 6), name, fill=(230, 230, 220))
        dr.text((6, head + i * tile[1] + 22), "\n".join(items), fill=(170, 170, 160))
        for j, (race, variant) in enumerate(packs):
            img, _, canvas = compose(race, items, variant, skel, background=BG)
            k = px_per_world * float(canvas.data["world_scale"])
            small = cv2.resize(img[:, :, :3], None, fx=k, fy=k, interpolation=cv2.INTER_AREA)
            # centre the tile on the torso origin, a little above the tile's middle
            o = (np.array(canvas.data["frames"]["torso"]["o"]) + canvas.pad) * k
            t = np.zeros((tile[1], tile[0], 3), np.uint8)
            t[:] = BG
            x0, y0 = int(round(o[0] - tile[0] / 2.0)), int(round(o[1] - tile[1] * 0.38))
            sx0, sy0 = max(x0, 0), max(y0, 0)
            sx1, sy1 = min(x0 + tile[0], small.shape[1]), min(y0 + tile[1], small.shape[0])
            t[sy0 - y0:sy1 - y0, sx0 - x0:sx1 - x0] = small[sy0:sy1, sx0:sx1]
            sheet.paste(Image.fromarray(t), (side + j * tile[0], head + i * tile[1]))
            for n, (iid, miss) in enumerate(canvas.skipped):
                dr.text((side + j * tile[0] + 6, head + (i + 1) * tile[1] - 18 - 14 * n),
                        "%s not worn: no %s" % (iid, ", ".join(miss)), fill=(255, 190, 120))
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    sheet.save(out_path, quality=90)
    return out_path


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("painting", nargs="?", help="default: the race spec's \"install\": {\"painting\": ...}")
    ap.add_argument("--sheet", default=None, help="write a matched-pack | new-pack contact sheet here")
    ap.add_argument("--race", required=True)
    ap.add_argument("--variant", default=None, help="default: tilt15, or default once the race has a legacy variant")
    ap.add_argument("--guide", default=None, help="guide prefix: <prefix>_labels.png, _mask.png, .json")
    ap.add_argument("--match", default=None, help="race[/variant] to match in-game size with (default <race>/legacy if it exists, else <race>/default)")
    ap.add_argument("--match-by", default=None, choices=["span", "shoulders", "head", "arm"])
    ap.add_argument("--world-scale", type=float, default=None)
    ap.add_argument("--keep-legs", action="store_true", default=None)
    ap.add_argument("--keep-shoulder-cut", action="store_true", default=None)
    ap.add_argument("--no-head-snap", action="store_true", default=None)
    ap.add_argument("--head-snap", action="store_true", default=None, help="force the head snap on (over the spec)")
    ap.add_argument("--hair", default=None, choices=["guide", "paint"],
                    help="paint: re-cut the hair label on the painted hair (recut_hair)")
    ap.add_argument("--snap-symmetric", action="store_true", default=None)
    ap.add_argument("--contour", default=None, choices=["paint", "darken"],
                    help="darken: ink a grey contour charcoal before keying (darken_contour)")
    ap.add_argument("--debug", default=None, help="folder for label-overlay and matte previews")
    ap.add_argument("--save-label-fix", default=None, metavar="NOTE",
                    help="do not install: store what was changed by hand in the pack's labels.png as labels_fix.png "
                         "(re-applied by every later install); NOTE says what and why")
    a = ap.parse_args(argv)
    has_legacy = os.path.exists(os.path.join(core.race_dir(a.race, "legacy"), "race.json"))
    variant = a.variant or ("default" if has_legacy else "tilt15")
    spec = spec_install(a.race)
    opt = dict(OPTIONS, **{k_: spec[k_] for k_ in OPTIONS if k_ in spec})
    if a.keep_legs:
        opt["keep_legs"] = True
    if a.keep_shoulder_cut:
        opt["keep_shoulder_cut"] = True
    if a.no_head_snap:
        opt["head_snap"] = False
    if a.head_snap:
        opt["head_snap"] = True
    if a.hair:
        opt["hair"] = a.hair
    if a.snap_symmetric:
        opt["snap_symmetric"] = True
    if a.contour:
        opt["contour"] = a.contour
    match_by = a.match_by or spec.get("match_by", "span")
    world_scale = a.world_scale if a.world_scale is not None else spec.get("world_scale")
    match = a.match
    if match is None and world_scale is None:
        # the legacy painting sets the in-game size: <race>/legacy once a repaint has been promoted
        match = a.race + ("/legacy" if has_legacy and variant != "legacy" else "/default")
    if match and (a.race, variant) == tuple((match.split("/") + ["default"])[:2]):
        ap.error("--match is the pack being written")
    painting, guide = a.painting, a.guide
    if painting is None and not a.sheet:
        if not spec.get("painting"):
            ap.error("give a painting to install (or set \"install\": {\"painting\": ...} in the race spec), or --sheet")
        from . import gen_plan
        painting = os.path.join(gen_plan.OUT, a.race, spec["painting"])
    if painting is not None and guide is None and spec.get("guide") and \
            os.path.basename(painting) == os.path.basename(spec.get("painting", "")):
        guide = os.path.join(os.path.dirname(painting), spec["guide"])
    if painting is None:
        ref = tuple(((match or a.race + "/default").split("/") + ["default"])[:2])
        print("wrote", compare_sheet([ref, (a.race, variant)], a.sheet))
        return 0
    r = install(painting, a.race, variant, guide=guide, match=match, match_by=match_by,
                world_scale=world_scale, debug=a.debug, save_label_fix=a.save_label_fix, **opt)
    if a.save_label_fix is not None:
        print("[ok ] %s/%s  %s: %d px" % (a.race, variant, LABEL_FIX, r["label_fix_px"]))
        return 0
    print("[ok ] %s/%s  %dx%d  world_scale %.5f  guide IoU %.3f  (%s)" % (
        a.race, variant, r["size"][0], r["size"][1], r["world_scale"], r["guide_iou"], r["build"]))
    print("      options: " + ", ".join("%s=%s" % kv for kv in sorted(opt.items())))
    for n in r["notes"]:
        print("      " + n)
    print("      key: ground %s, contact shadow %d px peeled, %d px of ground cut from gaps" % (
        r["key"]["ground_rgb"], r["key"]["shadow_px"], r["key"].get("pocket_px", 0)))
    if r["match_ratios"]:
        print("      world_scale each measure would ask for (chosen: %s):" % match_by)
        for name, v in r["match_ratios"].items():
            print("        %-10s %.5f   (%.1f pack px)" % (name, v, r["measures_px"][name]))
    if a.sheet and match:
        print("wrote", compare_sheet([tuple((match.split("/") + ["default"])[:2]), (a.race, variant)], a.sheet))
    return 0


if __name__ == "__main__":
    sys.exit(main())
