"""kobold_female/tilt15: clear stray alpha specks the key leaves off the figure (run AFTER install).

    python -m tools.rigkit.install_plan --race kobold_female
    python tools/rigkit/out/plan/kobold_female/polish_pack.py
    python -m tools.rigkit.build_race kobold_female/tilt15

p2a_2.png keys with a few faint grey-brown dots just off the right hand's top finger. In the pack,
any pixel with alpha > 0 that lies more than REACH px from the opaque figure (alpha >= 128), and any
alpha island smaller than MIN_PX, is cleared, and so is any opaque blob under MIN_ISLAND px that
touches the figure only through faint alpha (with its faint halo). The labels of those few opaque
pixels are zeroed too, so labels.png keeps matching the opaque art.
"""
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage as ndi

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "..", ".."))
PACK = os.path.join(ROOT, "Rigs", "races", "kobold_female", "tilt15", "body.png")
REACH = 2
MIN_PX = 10       # alpha islands smaller than this go
# paint bumps fused by faint alpha on the right hand's top finger: two above it (finger edge at y 136-137),
# a dot and a drip under its claw
BOXES = [(970, 120, 991, 136), (993, 143, 996, 146), (987, 147, 990, 150)]   # x0, y0, x1, y1 (exclusive), pack px: cleared outright
MIN_ISLAND = 20   # opaque blobs off the figure (paint specks fused to it by faint alpha) go


def main():
    im = np.asarray(Image.open(PACK).convert("RGBA")).copy()
    a = im[:, :, 3]
    opaque = a >= 128
    lab, n = ndi.label(opaque, structure=np.ones((3, 3), bool))
    sizes = ndi.sum(opaque, lab, range(1, n + 1))
    biggest = 1 + int(np.argmax(sizes))
    islands = opaque & np.isin(lab, [i + 1 for i, s in enumerate(sizes) if s < MIN_ISLAND and i + 1 != biggest])
    for x0, y0, x1, y1 in BOXES:
        islands[y0:y1, x0:x1] |= opaque[y0:y1, x0:x1]
    main = opaque & ~islands
    stray = islands | ((a > 0) & ~ndi.binary_dilation(main, iterations=REACH))
    # the faint halo round a cleared island, unless it is the figure's own edge fringe
    stray |= (a > 0) & ~opaque & ndi.binary_dilation(islands, iterations=REACH) &         ~ndi.binary_dilation(main, iterations=1)
    for x0, y0, x1, y1 in BOXES:
        stray[y0:y1, x0:x1] |= a[y0:y1, x0:x1] > 0
    tl, tn = ndi.label((a > 0) & ~stray, structure=np.ones((3, 3), bool))
    if tn > 1:
        ts = ndi.sum((a > 0) & ~stray, tl, range(1, tn + 1))
        stray |= np.isin(tl, [i + 1 for i, s in enumerate(ts) if s < MIN_PX])
    im[stray, 3] = 0
    ys, xs = np.nonzero(stray)
    print("cleared %d stray px%s" % (len(xs), "" if not len(xs) else ": " + ", ".join(
        "(%d,%d)" % p for p in zip(xs.tolist(), ys.tolist()))))
    Image.fromarray(im, "RGBA").save(PACK, optimize=True)
    lp = os.path.join(os.path.dirname(PACK), "labels.png")
    lab_rgb = np.asarray(Image.open(lp).convert("RGB")).copy()
    gone = islands & (lab_rgb.sum(axis=2) > 0)
    if gone.any():
        lab_rgb[gone] = 0
        Image.fromarray(lab_rgb, "RGB").save(lp, optimize=True)
        print("labels: %d px of cleared specks unlabelled" % int(gone.sum()))


if __name__ == "__main__":
    sys.exit(main())
