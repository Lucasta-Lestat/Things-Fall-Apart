"""The game-sprite textures of a bow pack, for the new rig (docs/design/rig2_animation.md 8).

    python -m tools.rigkit.unstring shortbow

Why. The game draws a held weapon as its WeaponShape's Sprite2D on the weapon holder;
with the flag on the holder rides the new rig's hand (Option A), so that sprite IS the
drawn weapon. For every upright weapon the sprite and the item pack coincide. The bow
does not: Items/shortbow.png is drawn sideways (stave across the weapon axis, arc toward
the tip, no sprite_rotation in Items.json), while the pack (Rigs/items/shortbow) stands
the stave ALONG the axis with the grip on the stave. On the new rig the two pictures are
90 degrees apart, so a string drawn to the pack's nocks would float off the sprite.

What it writes. Two textures laid out like the PACK in the sprite's own space, so that
the unchanged sprite transform (centred on the holder, scale total_length / 128 game
px, WeaponShape._auto_scale_sprite) draws exactly what the pack draws:

    Rigs/items/<id>/game_strung.png      art.png + under.png (the straight string)
    Rigs/items/<id>/game_unstrung.png    art.png with the string's stubs past the nocks
                                         erased (only the stave): the bridge shows this one
                                         while RigCharacter.set_bow_string draws the string
                                         from nock to nock through the drawing fingers

A pack pixel p lands on canvas pixel C + (p - grip.o) / k, k = grip.lx / (128 /
total_length) (8 for the shortbow), C the canvas centre. The canvas is the smallest
even-sized box holding the whole pack art around C. Rigs/items/<id>/item.json
hold.string names both files (game_strung, game_unstrung) and the game sprite they
stand in for (game_sprite). Also writes tools/rigkit/out/items_td/<id>/unstrung_check.png.
Run `Godot --headless --import` afterwards.
"""
import math
import os
import sys

import numpy as np
from PIL import Image

from . import core

GAME_SPAN_PX = 128.0   # WeaponShape scales the sprite's longest side to total_length


def _premul(im):
    a = np.asarray(im.convert("RGBA"), np.float64) / 255.0
    a[:, :, :3] *= a[:, :, 3:4]
    return a


def _unpremul(a):
    out = a.copy()
    al = out[:, :, 3:4]
    out[:, :, :3] = np.where(al > 1e-6, out[:, :, :3] / np.maximum(al, 1e-6), 0.0)
    return Image.fromarray(np.clip(np.rint(out * 255.0), 0, 255).astype(np.uint8), "RGBA")


def _over(top, bottom):
    return top + bottom * (1.0 - top[:, :, 3:4])


def erase_stubs(im, nocks, margin=3):
    """art.png without the short string ends it carries past the nocks: in the rows
    between each nock and the under piece, every neutral (grey / near-black) pixel more
    than `margin` px right of that row's last stave (brown) pixel. Stave pixels are
    never touched."""
    a = np.asarray(im.convert("RGBA")).copy()
    r, g, b, al = (a[:, :, i].astype(int) for i in range(4))
    brown = (al > 24) & (r > g + 15)
    neutral = (abs(r - g) < 14) & (abs(g - b) < 14)
    h = a.shape[0]
    top = int(round(nocks[0][1]))
    bot = int(round(nocks[1][1]))
    for y in list(range(0, min(top + 60, h // 2))) + list(range(max(bot - 60, h // 2), h)):
        xb = np.nonzero(brown[y])[0]
        if not len(xb):
            continue
        kill = neutral[y].copy()
        kill[: xb.max() + margin + 1] = False
        a[y, kill, 3] = 0
    return Image.fromarray(a, "RGBA")


def layout(item):
    """(k, canvas (w, h), centre (cx, cy)) of the game textures for a pack."""
    g = item["frames"]["grip"]
    k = float(g["lx"]) / (GAME_SPAN_PX / float(item["total_length"]))
    w, h = item["size"]
    ox, oy = float(g["o"][0]), float(g["o"][1])
    half_w = max(ox, w - ox) / k
    half_h = max(oy, h - oy) / k
    cw = 2 * int(math.ceil(half_w))
    ch = 2 * int(math.ceil(half_h))
    return k, (cw, ch), (cw / 2.0, ch / 2.0)


def _place(pm, item, k, size, centre):
    """A premultiplied pack image resampled onto the game canvas."""
    g = item["frames"]["grip"]
    ox, oy = float(g["o"][0]), float(g["o"][1])
    cw, ch = size
    big = (int(round(cw * k)), int(round(ch * k)))
    # pack px -> big canvas px: big = centre * k + (p - o)
    dx = centre[0] * k - ox
    dy = centre[1] * k - oy
    chans = []
    for c in range(4):
        im = Image.fromarray(pm[:, :, c].astype(np.float32), "F")
        im = im.transform(big, Image.AFFINE, (1, 0, -dx, 0, 1, -dy), resample=Image.BILINEAR)
        im = im.resize((cw, ch), Image.BOX)
        chans.append(np.asarray(im, np.float64))
    return np.stack(chans, axis=2)


def run(item_id):
    item = core.load_item(item_id)
    d = os.path.join(core.RIGS, "items", item_id)
    string = item.get("hold", {}).get("string")
    if not string or "under" not in item:
        print("FAIL unstring %s: the pack has no hold.string or no under piece" % item_id)
        return 1
    k, size, centre = layout(item)
    art = _premul(Image.open(os.path.join(d, item["art"])))
    under = _premul(Image.open(os.path.join(d, item["under"]["art"])))
    strung = _place(_over(art, under), item, k, size, centre)
    bare = _place(_premul(erase_stubs(Image.open(os.path.join(d, item["art"])), string["nocks"])),
                  item, k, size, centre)
    out_s = os.path.join(d, os.path.basename(string["game_strung"]))
    out_u = os.path.join(d, os.path.basename(string["game_unstrung"]))
    _unpremul(strung).save(out_s)
    _unpremul(bare).save(out_u)
    # check picture: the game sprite, the two new textures, x6
    chk_dir = os.path.join(core.ROOT, "tools", "rigkit", "out", "items_td", item_id)
    os.makedirs(chk_dir, exist_ok=True)
    game_path = os.path.join(core.ROOT, string["game_sprite"].replace("res://", ""))
    tiles = [Image.open(game_path).convert("RGBA"), _unpremul(strung), _unpremul(bare)]
    sc = 6
    hmax = max(t.size[1] for t in tiles) * sc
    sheet = Image.new("RGBA", (sum(t.size[0] * sc + 12 for t in tiles), hmax), (90, 110, 90, 255))
    x = 0
    for t in tiles:
        big = t.resize((t.size[0] * sc, t.size[1] * sc), Image.NEAREST)
        sheet.alpha_composite(big, (x, 0))
        x += big.size[0] + 12
    sheet.save(os.path.join(chk_dir, "unstrung_check.png"))
    print("wrote %s, %s: %dx%d, pack px per game px %.3f, centre %s"
          % (os.path.relpath(out_s, core.ROOT), os.path.relpath(out_u, core.ROOT), size[0], size[1], k, centre))
    return 0


def main(argv):
    if len(argv) != 1:
        print(__doc__)
        return 2
    return run(argv[0])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
