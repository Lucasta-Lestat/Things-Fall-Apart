"""Writes naga_male's front tail into tools/rigkit/races_td/naga_male.json as a chain of body-space
"rod" features (the shared "tail" preset always leaves out past the back, which at the 15 degree
camera shows NORTH of the shoulders, framing the head; the legacy tail lies in FRONT of the body).

The tail comes out from under the belly beside the character's left foot (image right), lies on the
floor and sweeps down to the image right in a tapering S-curve that ends below the feet.
Run from the project folder:  python tools/rigkit/out/plan/naga_male/tail_s_curve.py
"""
import json
import sys

import numpy as np

SPEC = "tools/rigkit/races_td/naga_male.json"
FLOOR = 0.70

# control points on the floor plan (x image right, y toward the front / image bottom), half-span units
CTRL = [(0.19, 0.00), (0.31, 0.10), (0.39, 0.22), (0.40, 0.35), (0.36, 0.46),
        (0.29, 0.54), (0.25, 0.62), (0.27, 0.69), (0.32, 0.73)]
R0, R1, TAPER, N = 0.078, 0.014, 1.5, 22


def catmull(pts, n):
    p = [pts[0]] + list(pts) + [pts[-1]]
    p = np.array(p, float)
    seg = len(pts) - 1
    out = []
    for i in range(n + 1):
        u = i / float(n) * seg
        k = min(int(u), seg - 1)
        t = u - k
        p0, p1, p2, p3 = p[k], p[k + 1], p[k + 2], p[k + 3]
        out.append(0.5 * ((2 * p1) + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t
                          + (-p0 + 3 * p1 - 3 * p2 + p3) * t ** 3))
    return out


def main():
    spec = json.load(open(SPEC))
    feats = {k: v for k, v in spec.get("features", {}).items() if not k.startswith("tail")}
    pts = catmull(CTRL, N)
    rad = [R0 + (R1 - R0) * (i / float(N)) ** TAPER for i in range(N + 1)]
    # the root starts up under the belly and drops to the floor
    z = [FLOOR + r * 0.9 for r in rad]
    z[0] = FLOOR + 0.22
    z[1] = FLOOR + max(rad[1] * 0.9, 0.12)
    for i in range(N):
        f = {"kind": "rod", "space": "body", "label": "over_garment", "colour": "skin", "core": False,
             "a": [round(float(pts[i][0]), 4), round(float(pts[i][1]), 4), round(z[i], 4)],
             "b": [round(float(pts[i + 1][0]), 4), round(float(pts[i + 1][1]), 4), round(z[i + 1], 4)],
             "r": [round(rad[i], 4), round(rad[i + 1], 4)], "kz": 1.0}
        if i == 0:
            f["guide"] = ("In front of the character a thick serpent tail lies on the floor: it comes out from under "
                          "the belly beside the foot on the right of the picture and sweeps down toward the bottom "
                          "right of the picture in a long tapering S-curve that ends below the feet.")
            f["paint"] = ("the tail as a long thick tapering serpent tail in the same lavender scales, lying on the "
                          "floor in front of the body")
        feats["tail_%02d" % i] = f
    spec["features"] = feats
    json.dump(spec, open(SPEC, "w"), indent=1)
    print("wrote", N, "tail rods into", SPEC)


if __name__ == "__main__":
    sys.exit(main())
