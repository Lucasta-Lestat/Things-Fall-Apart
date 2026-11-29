"""Label guide for installing p2b_4.png (human_undead_female/tilt15).

The painting's face (eyes, nose cavity, teeth) is much larger than the guide's face strip, and the
painted hair stays on the head where the guide spreads a hair_long mantle over the shoulders.
install_plan's hair re-cut cannot separate this race's hair from its skin (same grey-olive), so this
script writes p2bfix_labels.png from p2b.guide_labels.png: face = the painted face, hair = the
painted hair, guide hair outside the painted hair = trunk. Install with
  python -m tools.rigkit.install_plan --race human_undead_female   (spec "install" block)
"""
import os, shutil
import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
FACE, HAIR, TRUNK = (230, 25, 75), (245, 130, 48), (60, 180, 75)
HAIR_POLY = [(690, 175), (620, 191), (587, 225), (572, 260), (568, 300), (571, 347), (581, 393),
             (595, 433), (615, 482), (640, 470), (690, 476), (742, 468), (768, 462), (778, 433),
             (789, 393), (801, 347), (805, 300), (805, 270), (799, 227), (769, 188)]
FACE_BOX = (618, 336, 762, 474)  # ellipse: forehead under the fringe to the chin, cheek to cheek


def main():
    src = os.path.join(HERE, "p2b.guide")
    lab = np.asarray(Image.open(src + "_labels.png").convert("RGB")).copy()
    h, w = lab.shape[:2]
    hp = Image.new("L", (w, h), 0); ImageDraw.Draw(hp).polygon(HAIR_POLY, fill=255)
    fe = Image.new("L", (w, h), 0); ImageDraw.Draw(fe).ellipse(FACE_BOX, fill=255)
    hp = np.asarray(hp) > 0; fe = np.asarray(fe) > 0
    is_ = lambda c: np.all(lab == c, axis=2)
    head = is_(HAIR) | is_(FACE)
    fig = np.any(lab != 0, axis=2)
    lab[head & ~hp & ~fe] = TRUNK          # hair mantle on the shoulders -> trunk
    lab[fig & hp & ~fe & ~head & is_(TRUNK)] = HAIR   # painted hair over guide trunk
    lab[fig & hp & ~fe & head] = HAIR
    lab[fig & fe] = FACE
    out = os.path.join(HERE, "p2bfix")
    Image.fromarray(lab).save(out + "_labels.png")
    shutil.copyfile(src + "_mask.png", out + "_mask.png")
    shutil.copyfile(src + ".json", out + ".json")
    if os.path.exists(src + "_core.png"):
        shutil.copyfile(src + "_core.png", out + "_core.png")
    print("wrote", out + "_labels.png")


if __name__ == "__main__":
    main()
