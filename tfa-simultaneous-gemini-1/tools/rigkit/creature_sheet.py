"""Offline previews of a creature pack (docs/design/rig2_creatures.md 9): a local software
rasteriser (per triangle cv2.getAffineTransform + warpAffine in premultiplied float, the
triangles in stored tier order, each grown half a pixel), the clip contact sheet, GIFs, the
paw-travel chart and the facings strip. Never on grey: grass green and dark earth.

    python -m tools.rigkit.creature_sheet wolf                 everything into out/creatures/wolf/
    python -m tools.rigkit.creature_sheet wolf --strip walk --zoom 8 --out x.png
    python -m tools.rigkit.creature_sheet wolf --final DIR     the review sheet + GIFs into DIR
    python -m tools.rigkit.creature_sheet export-corpse-fixture   tests/fixtures/creature_corpse_fixture.json
"""
import argparse
import math
import os
import sys

import cv2
import numpy as np
from PIL import Image

from . import core
from . import tree_pose as tp
from . import tree_skin as ts

OUT = os.path.join(core.ROOT, "tools", "rigkit", "out", "creatures")
GRASS = (86, 125, 70)
EARTH = (74, 58, 44)
GAME_ZOOM = 3.0
FPS = 30
HIT_PUSH = (0.7, -0.7)
TIER_COL = ((255, 255, 255), (255, 220, 60), (120, 220, 255), (255, 90, 90), (255, 140, 190))


class Rig:
    def __init__(self, pack_id, variant="default", folder=None, family=None, clips=None):
        """`folder`, `family`, `clips`: read a pack built somewhere else (gate G13's temp
        build, a before / after sheet) instead of the one under Rigs/creatures."""
        self.id = pack_id
        self.variant = variant
        if folder:
            self.pack = core.load_json(os.path.join(folder, "creature.json"))
            self.mesh = core.load_json(os.path.join(folder, self.pack["mesh"]))
        else:
            self.pack = tp.load_pack(pack_id, variant)
            self.mesh = ts.load_mesh(pack_id, variant)
        self.family = family or tp.load_family(self.pack["family"])
        self.clips = clips or tp.load_clips(self.pack["family"])
        folder = folder or tp.pack_dir(pack_id, variant)
        self.folder = folder
        self.tex = premul_png(os.path.join(folder, tp.rest_art(self.pack)))   # the rest painting
        # one texture per tier z on a layered pack (mesh version 2), else the one sheet for every tier
        art = self.mesh.get("tier_art")
        self.texs = [premul_png(os.path.join(folder, f)) if f else None for f in art] if art else None
        self.verts, self.tris, _, _ = ts.arrays(self.mesh)
        self.world_scale = float(self.pack["world_scale"])
        c = self.pack.get("corpse")
        self.corpse = premul_png(os.path.join(folder, c["art"])) if c else None

    def sample(self, clip, t, push=HIT_PUSH, base=None):
        """The sample the engine would show: an additive clip is laid over `base` (idle)."""
        if tp.additive(self.clips, clip):
            b = tp.sample(self.clips, base[0], base[1]) if base else tp.zero_sample()
            return tp.add(b, self.clips, clip, t, push, 1.0)
        return tp.sample(self.clips, clip, t)

    def pose(self, s):
        aff = tp.fk(self.family, self.pack, s)
        return aff, ts.deform(self.mesh, aff)

    def bounds(self, clips=None, margin=6):
        """Pack-px box every frame of the given clips stays inside."""
        lo = self.verts.min(axis=0)
        hi = self.verts.max(axis=0)
        for name in clips or list(self.clips["clips"]):
            length = float(self.clips["clips"][name]["length"])
            for i in range(int(length * FPS) + 2):
                _, pts = self.pose(self.sample(name, i / float(FPS)))
                lo = np.minimum(lo, pts.min(axis=0))
                hi = np.maximum(hi, pts.max(axis=0))
        return (int(math.floor(lo[0])) - margin, int(math.floor(lo[1])) - margin,
                int(math.ceil(hi[0])) + margin, int(math.ceil(hi[1])) + margin)


def premul_png(path):
    art = np.asarray(Image.open(path).convert("RGBA")).astype(np.float32) / 255.0
    return np.dstack([art[:, :, :3] * art[:, :, 3:4], art[:, :, 3]])


def raster(tex, src, dst, tris, size, tiers=None, alphas=None):
    """Premultiplied RGBA float image `size` (w, h) of the mesh drawn at `dst`. Inside a tier
    the more opaque sample wins (grown neighbours overlap, and drawing a soft edge twice must
    not thicken it); tiers are then laid over each other in stored order. `tex` is one
    texture or a list indexed by tier z (a layered pack). `alphas` ({z: 0..1}) fades whole
    tiers (the x-ray strip)."""
    w, h = size
    texs = tex if isinstance(tex, (list, tuple)) else None

    def lay(buf, out, z):
        if alphas and z in alphas:
            buf = buf * float(alphas[z])
        return buf + out * (1.0 - buf[:, :, 3:4])
    out = np.zeros((h, w, 4), np.float32)
    buf = np.zeros((h, w, 4), np.float32)
    cur = None
    for i, tri in enumerate(tris):
        z = tiers[i] if tiers is not None else 0
        if cur is not None and z != cur:
            out = lay(buf, out, cur)
            buf = np.zeros((h, w, 4), np.float32)
        cur = z
        if texs is not None:
            tex = texs[z]
        s = src[tri].astype(np.float32)
        d = dst[tri].astype(np.float32)
        x0 = max(int(math.floor(d[:, 0].min())) - 1, 0)
        y0 = max(int(math.floor(d[:, 1].min())) - 1, 0)
        x1 = min(int(math.ceil(d[:, 0].max())) + 2, w)
        y1 = min(int(math.ceil(d[:, 1].max())) + 2, h)
        if x1 <= x0 or y1 <= y0:
            continue
        dl = d - np.array([x0, y0], np.float32)
        area = (dl[1, 0] - dl[0, 0]) * (dl[2, 1] - dl[0, 1]) - (dl[2, 0] - dl[0, 0]) * (dl[1, 1] - dl[0, 1])
        if abs(area) < 1e-6:
            continue
        m = cv2.getAffineTransform(s, dl)
        patch = cv2.warpAffine(tex, m, (x1 - x0, y1 - y0), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT,
                               borderValue=0)
        c = dl.mean(axis=0)
        v = dl - c
        n = np.maximum(np.hypot(v[:, 0], v[:, 1]), 1e-6)[:, None]
        grown = dl + v / n * 0.75
        mask = np.zeros((y1 - y0, x1 - x0), np.uint8)
        cv2.fillConvexPoly(mask, np.round(grown * 16).astype(np.int32), 1, lineType=cv2.LINE_8, shift=4)
        roi = buf[y0:y1, x0:x1]
        take = (mask > 0) & (patch[:, :, 3] >= roi[:, :, 3])
        roi[take] = patch[take]
    return lay(buf, out, cur)


def render(rig, s, box, k, ss=1.0, alphas=None, texs=None):
    """(premultiplied RGBA float at scale k, affines) of sample `s`. `box` is the pack-px window
    (x0, y0, x1, y1); the mesh is rasterised at scale max(k, ss) and area-reduced to k."""
    aff, pts = rig.pose(s)
    kk = max(k, ss)
    w = int(round((box[2] - box[0]) * kk))
    h = int(round((box[3] - box[1]) * kk))
    img = raster(texs or rig.texs or rig.tex, rig.verts, (pts - np.array([box[0], box[1]])) * kk, rig.tris, (w, h),
                 rig.mesh["tri_tier"], alphas)
    if kk != k:
        img = cv2.resize(img, (max(int(round((box[2] - box[0]) * k)), 1), max(int(round((box[3] - box[1]) * k)), 1)),
                         interpolation=cv2.INTER_AREA)
    return img, aff


def corpse_image(rig, box, k, flip=False):
    """The painted corpse (premultiplied RGBA float) in the window `box` at scale k: the sprite
    sits at root - anchor, as M1b draws it. `flip` mirrors it about the root's x (a fall to the
    other side)."""
    c = rig.pack["corpse"]
    root = rig.pack["frames"]["root"]["o"]
    tex = rig.corpse
    ax = float(c["anchor"][0])
    if flip:
        tex = tex[:, ::-1]
        ax = tex.shape[1] - ax
    m = np.array([[k, 0.0, (float(root[0]) - ax - box[0]) * k], [0.0, k, (float(root[1]) - float(c["anchor"][1]) - box[1]) * k]])
    w = int(round((box[2] - box[0]) * k))
    h = int(round((box[3] - box[1]) * k))
    src = np.ascontiguousarray(tex)
    if k < 1.0:
        src = cv2.GaussianBlur(src, (0, 0), max(0.5 * (1.0 / k - 1.0), 0.3))
    return np.clip(cv2.warpAffine(src, m, (w, h), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT, borderValue=0), 0.0, 1.0)


CORPSE_IN = 0.5      # the corpse is fully in by this fraction of the fade
BODY_OUT = 0.3       # the skinned body starts to go at this fraction of the fade
HANDOFF_RULE = ("u = clamp((t - from) / fade, 0, 1), sm(x) = x*x*(3 - 2x) on clamp(x, 0, 1); corpse alpha = sm(u / %.1f) "
                "(0 before `from`), drawn UNDER the skinned body; body alpha = 1 - sm((u - %.1f) / %.1f); from from + fade "
                "only the sprite remains. Body alpha fades the FLATTENED body as ONE group (all tiers composited first, "
                "then faded: a CanvasGroup), never each tier polygon on its own: per-tier fading would show the hidden "
                "under-paint and the jaw through the tiers above them" % (CORPSE_IN, BODY_OUT, 1.0 - BODY_OUT))


def _sm(x):
    x = min(max(x, 0.0), 1.0)
    return x * x * (3.0 - 2.0 * x)


def handoff_alphas(h, t):
    """(body alpha, corpse alpha) at clip time t for a pack's `handoff` block: HANDOFF_RULE.
    The corpse fades IN first (its legs and tail lie outside the body: at full alpha from the
    first frame they would pop), then the body fades out over it."""
    if t < float(h["from"]) - 1e-9:
        return 1.0, 0.0
    u = min(max((t - float(h["from"])) / max(float(h["fade"]), 1e-6), 0.0), 1.0)
    return 1.0 - _sm((u - BODY_OUT) / (1.0 - BODY_OUT)), _sm(u / CORPSE_IN)


def handoff_alpha(rig, name, t):
    """(body alpha, corpse alpha) of clip `name` at t, or None when it has no hand-off there."""
    c = rig.pack.get("corpse")
    if c is None or name != "death" or rig.corpse is None or t < float(c["handoff"]["from"]) - 1e-9:
        return None
    return handoff_alphas(c["handoff"], t)


def frame(rig, name, t, box, k, mirror=False, base=("idle", 0.0), corpse=True):
    """What the engine shows of clip `name` at t: the skinned body and, from the death
    hand-off on, the painted corpse UNDER the fading body (HANDOFF_RULE, which M1b twins).
    `mirror` plays the left-right mirror (tree_pose.mirror + a flipped corpse)."""
    s = rig.sample(name, t, base=base)
    if mirror:
        s = tp.mirror(s, rig.family)
    a = handoff_alpha(rig, name, t) if corpse else None
    if a is not None and a[0] <= 0.0:
        return corpse_image(rig, box, k, mirror), tp.fk(rig.family, rig.pack, s)
    img, aff = render(rig, s, box, k)
    if a is not None:
        body = img * a[0]
        img = body + corpse_image(rig, box, k, mirror) * a[1] * (1.0 - body[:, :, 3:4])
    return img, aff


CORPSE_FIXTURE = os.path.join(core.ROOT, "tests", "fixtures", "creature_corpse_fixture.json")
CORPSE_FIXTURE_TIMES = (0.0, 0.5, 0.79, 0.8, 0.83, 0.86, 0.9, 0.95, 1.0, 1.05, 1.1, 1.3)


def build_corpse_fixture(family_name="quadruped"):
    """The corpse hand-off contract for M1b's twin: per pack with a painted corpse, where the
    sprite sits (pack px, the top-left corner = root - anchor, and the same for a mirrored fall:
    the sprite flipped about the root's x), and the skinned body's alpha at sample times."""
    import json
    fx = {"version": 1, "key": "creature_corpse", "tol": 1e-6, "family": family_name,
          "rule": HANDOFF_RULE,
          "packs": {}}
    clips = tp.load_clips(family_name)
    for pid, var in tp.list_packs():
        pack = tp.load_pack(pid, var)
        c = pack.get("corpse")
        if pack["family"] != family_name or c is None:
            continue
        root = pack["frames"]["root"]["o"]
        h = c["handoff"]
        alphas = []
        for t in CORPSE_FIXTURE_TIMES:
            ba, ca_ = handoff_alphas(h, t)
            alphas.append([t, round(ba, 6), round(ca_, 6)])
        fp = c["footprint"]
        fx["packs"]["%s/%s" % (pid, var)] = {
            "sha": c["sha"], "size": c["size"], "anchor": c["anchor"], "handoff": h, "clip": "death",
            "clip_length": clips["clips"]["death"]["length"],
            "sprite_at": [round(root[0] - c["anchor"][0], 4), round(root[1] - c["anchor"][1], 4)],
            "sprite_at_mirrored": [round(root[0] - (c["size"][0] - c["anchor"][0]), 4), round(root[1] - c["anchor"][1], 4)],
            "world_scale": pack["world_scale"],
            "body_corpse_alpha": alphas,
            "footprint_center": fp["center"], "footprint_center_mirrored": [round(-fp["center"][0], 4), fp["center"][1]],
            "footprint_hull": fp["hull"], "footprint_hull_mirrored": [[-p[0], p[1]] for p in fp["hull"]]}
    return fx


def corpse_fixture_text(fx):
    import json
    lines = ["{"]
    for k in fx:
        if k == "packs":
            continue
        lines.append(' "%s": %s,' % (k, json.dumps(fx[k])))
    lines.append(' "packs": {')
    packs = list(fx["packs"])
    for i, k in enumerate(packs):
        lines.append('  "%s": {' % k)
        ks = list(fx["packs"][k])
        for j, x in enumerate(ks):
            lines.append('   "%s": %s%s' % (x, json.dumps(fx["packs"][k][x], separators=(",", ":")), "," if j < len(ks) - 1 else ""))
        lines.append("  }" + ("," if i < len(packs) - 1 else ""))
    lines += [" }", "}"]
    return "\n".join(lines) + "\n"


def export_corpse_fixture():
    fx = build_corpse_fixture()
    tp.write_text(CORPSE_FIXTURE, corpse_fixture_text(fx))
    print("wrote %s: %d pack(s) with a painted corpse" % (tp.rel(CORPSE_FIXTURE), len(fx["packs"])))
    return 0


def over(img, bg):
    """Premultiplied RGBA float over a flat colour -> uint8 RGB."""
    out = img[:, :, :3] * 255.0 + (1.0 - img[:, :, 3:4]) * np.array(bg, np.float32)
    return np.clip(np.round(out), 0, 255).astype(np.uint8)


def draw_bones(rgb, rig, aff, box, k):
    fam = rig.family
    for name, fr in rig.pack["frames"].items():
        if name == "root" or name not in aff:
            continue
        o = tp.apply(aff[name], fr["o"])
        e = tp.tip(rig.pack, aff, name)
        p0 = (int(round((o[0] - box[0]) * k)), int(round((o[1] - box[1]) * k)))
        p1 = (int(round((e[0] - box[0]) * k)), int(round((e[1] - box[1]) * k)))
        cv2.line(rgb, p0, p1, (0, 0, 0), 3, cv2.LINE_AA)
        cv2.line(rgb, p0, p1, (255, 235, 80), 1, cv2.LINE_AA)
        cv2.circle(rgb, p0, 3, (0, 0, 0), -1, cv2.LINE_AA)
        cv2.circle(rgb, p0, 2, (255, 255, 255), -1, cv2.LINE_AA)
    for an in fam.get("attach", {}):
        pt, _ = tp.attach_point(fam, rig.pack, aff, an)
        if pt is not None:
            p = (int(round((pt[0] - box[0]) * k)), int(round((pt[1] - box[1]) * k)))
            cv2.circle(rgb, p, 4, (0, 0, 0), -1, cv2.LINE_AA)
            cv2.circle(rgb, p, 3, (0, 255, 255), -1, cv2.LINE_AA)
    return rgb


def text(img, s, at, col=(255, 255, 255), scale=0.42):
    cv2.putText(img, s, at, cv2.FONT_HERSHEY_SIMPLEX, scale, (0, 0, 0), 3, cv2.LINE_AA)
    cv2.putText(img, s, at, cv2.FONT_HERSHEY_SIMPLEX, scale, col, 1, cv2.LINE_AA)
    return img


def frame_times(clip, n):
    """n times across a clip: a loop leaves out its (repeated) end, an action includes both
    ends and every mark."""
    length = float(clip["length"])
    if clip.get("loop", False):
        return [length * i / n for i in range(n)]
    ts_ = [length * i / (n - 1) for i in range(n)]
    for m in clip.get("marks", {}).values():
        j = min(range(1, n - 1), key=lambda i: abs(ts_[i] - m))
        ts_[j] = float(m)
    return sorted(ts_)


def strip(rig, name, box, k, bg, n=10, bones=False, labels=True, idle_base=True):
    clip = rig.clips["clips"][name]
    cells = []
    hit = clip.get("marks", {}).get("hit")
    for t in frame_times(clip, n):
        img, aff = frame(rig, name, t, box, k, base=("idle", 0.0) if idle_base else None)
        rgb = over(img, bg)
        if bones:
            draw_bones(rgb, rig, aff, box, k)
        if labels:
            text(rgb, "%.2f" % t, (3, 12), scale=0.36)
        if hit is not None and abs(t - hit) < 1e-9:
            cv2.rectangle(rgb, (0, 0), (rgb.shape[1] - 1, rgb.shape[0] - 1), (255, 60, 60), 2)
            if labels:
                text(rgb, "hit", (3, 26), (255, 120, 120), 0.36)
        cells.append(rgb)
    return np.concatenate(cells, axis=1)


def clip_block(rig, name, box, n=10):
    """One clip: grass at x3, dark earth at x3 with the bone overlay, a x1 row."""
    k3 = rig.world_scale * GAME_ZOOM
    a = strip(rig, name, box, k3, GRASS, n)
    b = strip(rig, name, box, k3, EARTH, n, bones=True)
    c = strip(rig, name, box, rig.world_scale, GRASS, n, labels=False)
    c = np.pad(c, ((4, 4), (0, a.shape[1] - c.shape[1]), (0, 0)), constant_values=30)
    head = np.full((20, a.shape[1], 3), 30, np.uint8)
    clip = rig.clips["clips"][name]
    tag = "%s  %.2f s%s%s" % (name, clip["length"], "  loop" if clip["loop"] else "", "  hold_last" if clip["hold_last"] else "")
    if tp.additive(rig.clips, name):
        tag += "  ADDITIVE over idle, push (%.1f, %.1f)" % HIT_PUSH
    text(head, tag + "   rows: x3 grass | x3 dark earth + bones | x1 game size", (4, 14))
    return np.concatenate([head, a, b, c], axis=0)


def clips_sheet(rig, path, n=8):
    box = rig.bounds()
    blocks = [clip_block(rig, name, box, n) for name in rig.clips["clips"]]
    img = np.concatenate(blocks, axis=0)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    Image.fromarray(img).save(path, quality=92)
    return path


def gif(rig, name, path, k, bg=GRASS, box=None, fps=FPS, hold=0.6):
    clip = rig.clips["clips"][name]
    box = box or rig.bounds([name])
    length = float(clip["length"])
    n = max(int(round(length * fps)), 1)
    frames = []
    for i in range(n if clip["loop"] else n + 1):
        img, _ = frame(rig, name, i / float(fps), box, k)
        frames.append(Image.fromarray(over(img, bg)))
    durs = [int(round(1000.0 / fps))] * len(frames)
    if not clip["loop"]:
        durs[-1] = int(hold * 1000)
        if not clip["hold_last"]:
            durs[0] = int(hold * 500)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    pal = frames[len(frames) // 2].quantize(colors=255, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    frames = [f.quantize(palette=pal, dither=Image.Dither.NONE) for f in frames]
    frames[0].save(path, save_all=True, append_images=frames[1:], duration=durs, loop=0, disposal=1)
    return path


def walk_feet(rig, path):
    """Paw travel against time: each leg tip's forward offset from bind (units), stance shaded."""
    clip = rig.clips["clips"]["walk"]
    length = float(clip["length"])
    legs = [n for n in rig.mesh["bones"] if n.startswith("leg_")]
    w, rh = 640, 90
    img = np.full((rh * len(legs) + 30, w, 3), 30, np.uint8)
    for r, leg in enumerate(legs):
        y0 = 20 + r * rh
        mid = y0 + rh // 2
        cv2.line(img, (60, mid), (w - 10, mid), (90, 90, 90), 1)
        text(img, leg, (4, mid + 4))
        prev = None
        ys = []
        for i in range(161):
            t = length * 2 * i / 160.0
            py = tp.key_value(clip["pos"][leg], tp.clip_time(clip, t), 2)[1]
            ys.append(py)
        for i in range(161):
            x = 60 + int((w - 70) * i / 160.0)
            y = mid - int(ys[i] * 65)
            stance = ys[(i + 1) % 160] < ys[i] if i < 160 else ys[1] < ys[0]
            if stance:
                cv2.line(img, (x, y0 + rh - 8), (x, y0 + rh - 4), (90, 200, 110), 2)
            if prev is not None:
                cv2.line(img, prev, (x, y), (255, 220, 80), 1, cv2.LINE_AA)
            prev = (x, y)
    text(img, "walk: paw pos.y (units, forward up) over two cycles; green = stance", (4, 14))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    Image.fromarray(img).save(path)
    return path


def facings(rig, path, t=0.15):
    k = rig.world_scale * GAME_ZOOM
    box = rig.bounds(["walk"])
    img, _ = render(rig, rig.sample("walk", t), box, k)
    h, w = img.shape[:2]
    side = int(math.ceil(math.hypot(w, h))) + 4
    big = np.zeros((side, side, 4), np.float32)
    oy, ox = (side - h) // 2, (side - w) // 2
    big[oy:oy + h, ox:ox + w] = img
    cells = []
    for i in range(8):
        m = cv2.getRotationMatrix2D((side / 2.0, side / 2.0), -45.0 * i, 1.0)
        rot = cv2.warpAffine(big, m, (side, side), flags=cv2.INTER_LINEAR)
        rgb = over(rot, GRASS if i % 2 == 0 else EARTH)
        text(rgb, "%d deg" % (45 * i), (3, 12), scale=0.36)
        cells.append(rgb)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    Image.fromarray(np.concatenate(cells, axis=1)).save(path, quality=92)
    return path


# ------------------------------------------------------------------ the review sheet

def _fit(img, w):
    if img.shape[1] < w:
        return np.pad(img, ((0, 0), (0, w - img.shape[1]), (0, 0)), constant_values=30)
    return img


def human_reference(rig, race="human", variant="default"):
    """The wolf at bind beside an existing race's bind art, both at x3 game size from their own
    world_scale. The race pack is only READ here (its body.png and race.json)."""
    folder = os.path.join(core.RIGS, "races", race, variant)
    rj = core.load_json(os.path.join(folder, "race.json"))
    body = np.asarray(Image.open(os.path.join(folder, rj.get("art", "body.png"))).convert("RGBA")).astype(np.float32) / 255.0
    hk = float(rj["world_scale"]) * GAME_ZOOM
    hb = cv2.resize(np.dstack([body[:, :, :3] * body[:, :, 3:4], body[:, :, 3]]),
                    (int(round(body.shape[1] * hk)), int(round(body.shape[0] * hk))), interpolation=cv2.INTER_AREA)
    wk = rig.world_scale * GAME_ZOOM
    box = (0, 0, rig.pack["size"][0], rig.pack["size"][1])
    wb, _ = render(rig, tp.zero_sample(), box, wk)
    h = max(hb.shape[0], wb.shape[0]) + 40
    w = hb.shape[1] + wb.shape[1] + 30
    out = np.zeros((h, w, 4), np.float32)
    out[20:20 + wb.shape[0], 10:10 + wb.shape[1]] = wb
    hy = 20 + (wb.shape[0] - hb.shape[0]) // 2
    out[hy:hy + hb.shape[0], 20 + wb.shape[1]:20 + wb.shape[1] + hb.shape[1]] = hb
    rgb = over(out, GRASS)
    races = core.load_json(os.path.join(core.ROOT, "data", "races.json"))
    rl = races if isinstance(races, list) else races.get("races", races)
    rl = list(rl.values()) if isinstance(rl, dict) else rl
    wolf = next((r for r in rl if r.get("id") == rig.pack.get("race")), {})
    b = wolf.get("body", {})
    text(rgb, "scale check, both x3 game size", (4, 13), scale=0.38)
    text(rgb, "%s: body_length %s x body_size_mod %s = %.1f world px nose to tail base (world_scale %.3f)"
         % (rig.id, b.get("body_length"), b.get("body_size_mod"),
            float(b.get("body_length", 0)) * float(b.get("body_size_mod", 0)), rig.world_scale), (4, h - 18), scale=0.34)
    text(rgb, "%s bind pose (race.json world_scale %.3f)" % (race, float(rj["world_scale"])), (4, h - 5), scale=0.34)
    return rgb


def final_sheet(rig, path, n=10):
    """One PNG for sign-off: bind, labels, the scale check, then every clip."""
    box = rig.bounds()
    k3 = rig.world_scale * GAME_ZOOM
    kb = 0.75
    full = (0, 0, rig.pack["size"][0], rig.pack["size"][1])
    bind, aff = render(rig, tp.zero_sample(), full, kb)
    b1 = text(over(bind, GRASS), "bind (keyed art), grass", (4, 14))
    b2 = text(over(bind, EARTH), "bind, dark earth", (4, 14))
    lab = ts.load_labels(rig.id, rig.variant)
    from .creature_build import PALETTE
    col = np.array(PALETTE, np.float32)[lab]
    art = rig.tex[:, :, :3] / np.maximum(rig.tex[:, :, 3:4], 1e-6) * 255.0
    mix = np.where((lab > 0)[:, :, None], art * 0.45 + col * 0.55, np.array(GRASS, np.float32))
    b3 = cv2.resize(mix.astype(np.uint8), (b1.shape[1], b1.shape[0]), interpolation=cv2.INTER_AREA)
    draw_bones(b3, rig, aff, full, kb)
    for name, fr in rig.pack["frames"].items():
        text(b3, name, (int(fr["o"][0] * kb) + 5, int(fr["o"][1] * kb) - 3), scale=0.34)
    text(b3, "labels, frames, attach (cyan)", (4, 14))
    ref = human_reference(rig)
    top = np.concatenate([b1, b2, b3], axis=1)
    ref = np.pad(ref, ((0, max(top.shape[0] - ref.shape[0], 0)), (10, 0), (0, 0)), constant_values=30)[:max(top.shape[0], ref.shape[0])]
    top = np.pad(top, ((0, ref.shape[0] - top.shape[0]), (0, 0), (0, 0)), constant_values=30)
    top = np.concatenate([top, ref], axis=1)
    blocks = [clip_block(rig, name, box, n) for name in rig.clips["clips"]]
    w = max([top.shape[1]] + [b.shape[1] for b in blocks])
    head = np.full((26, w, 3), 30, np.uint8)
    text(head, "%s/%s  family %s  %d bones  %d verts  %d tris   (M1a offline preview; clips at x%d game size)"
         % (rig.id, rig.variant, rig.pack["family"], len(rig.mesh["bones"]), len(rig.verts), len(rig.tris), int(GAME_ZOOM)),
         (4, 17), scale=0.5)
    img = np.concatenate([head, _fit(top, w)] + [_fit(b, w) for b in blocks], axis=0)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    Image.fromarray(img).save(path)
    return path, img.shape


def main(argv=None):
    ap = argparse.ArgumentParser(description="creature previews: contact sheet, GIFs, paw chart, facings")
    ap.add_argument("pack")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--strip", help="one clip as a strip (use with --zoom, --out)")
    ap.add_argument("--zoom", type=float, default=GAME_ZOOM, help="multiple of game size")
    ap.add_argument("--frames", type=int, default=10)
    ap.add_argument("--bones", action="store_true")
    ap.add_argument("--out")
    ap.add_argument("--final", help="write <pack>_sheet.png and the walk / bite / death GIFs into this folder")
    a = ap.parse_args(argv)
    if a.pack == "export-corpse-fixture":
        return export_corpse_fixture()
    rig = Rig(a.pack, a.variant)
    out = os.path.join(OUT, a.pack)
    if a.strip:
        box = rig.bounds([a.strip])
        img = strip(rig, a.strip, box, rig.world_scale * a.zoom, GRASS, a.frames, bones=a.bones)
        path = a.out or os.path.join(out, "strip_%s.png" % a.strip)
        Image.fromarray(img).save(path)
        print("wrote %s %s" % (path, img.shape))
        return 0
    if a.final:
        path, shape = final_sheet(rig, os.path.join(a.final, "%s_sheet.png" % a.pack), a.frames)
        print("wrote %s (%d x %d)" % (path, shape[1], shape[0]))
        for name in ("walk", "bite", "death"):
            print("wrote " + gif(rig, name, os.path.join(a.final, "%s_%s.gif" % (a.pack, name)), rig.world_scale * GAME_ZOOM))
        return 0
    print("wrote " + tp.rel(clips_sheet(rig, os.path.join(out, "clips.jpg"))))
    for name in rig.clips["clips"]:
        print("wrote " + tp.rel(gif(rig, name, os.path.join(out, "%s.gif" % name), rig.world_scale * GAME_ZOOM)))
        print("wrote " + tp.rel(gif(rig, name, os.path.join(out, "%s_x1.gif" % name), rig.world_scale)))
    print("wrote " + tp.rel(walk_feet(rig, os.path.join(out, "walk_feet.png"))))
    print("wrote " + tp.rel(facings(rig, os.path.join(out, "facings.jpg"))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
