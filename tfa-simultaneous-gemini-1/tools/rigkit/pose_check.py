"""The posed gate: numbers for every race at four key poses, before anyone looks at pictures
(docs/design/rig2_animation.md sections 2.3, 10 and 14).

    python -m tools.rigkit.pose_check [--races a,b] [--variant default] [--no-suggest]

For every race x pose (rest, swing_right windup_end, swing_right hit, thrust hit) x outfit
(bare, chain = chain_shirt, plate = legionnaires_armor) it draws the animated-mode pieces with
tools/rigkit/anim_sheet.PosedRig (pose.py arithmetic, design z order) and writes one row to
tools/rigkit/out/anim/pose_check.json (and .csv):

    shoulder_gap_px, elbow_gap_px     transparent pixels inside the joint discs (radius cap * ly
                                      round the posed joint) that were opaque at bind, i.e. where
                                      the joint patch carried there has painting and nothing draws
    shoulder_notch_px, elbow_notch_px slits and wedges next to the joint: transparent pixels within
                                      NOTCH_REACH radii of it that a morphological closing of the
                                      silhouette (kernel NOTCH_KERNEL radii) fills. A narrow armpit
                                      counts too: it is the same thing to the eye.
    shoulder_notch_share              the above over the disc's area
    patch_on_garment_px               bare-skin joint patch pixels left visible on top of a torso
                                      garment (the patches draw at z 10, garments at 6-9)
    arm_over_head_px                  arm, hand and sleeve pixels that lie under the head
    head_uncovered_px                 at bind: pixels of the head label (face, hair) that Bare plus
                                      Head do not cover (the HeadBox replacement check)
    head_edge_px                      at bind: head-label pixels Bare plus Head draw fainter than
                                      the painting (the feathered Head edge over nothing)
    hand_outside                      sides whose hand centre leaves the padded canvas

Exit code: non-zero only on HARD failures: a pack without the cut-outs, or a head that Bare plus
Head do not cover (more than HEAD_MAX_SHARE of the head label). Everything else is reported.

When a bare shoulder or elbow notch is over NOTCH_WARN of its disc, larger joint caps are tried
and the smallest that brings it under is printed as a SUGGESTED race.json anim.cap. Nothing is
written to race.json (it belongs to anim_parts).
"""
import argparse
import csv
import json
import math
import os
import sys
import time

import cv2
import numpy as np

from . import core, pose
from .anim_sheet import OUT, PosedRig, PoseRenderError

OUTFITS = (("bare", []), ("chain", ["chain_shirt"]), ("plate", ["legionnaires_armor"]))
NOTCH_REACH = 1.6        # joint radii round the posed joint that are searched for slits
NOTCH_KERNEL = 0.3       # closing kernel radius, in joint radii
NOTCH_WARN = 0.06        # a notch above this share of the disc's area asks for a larger cap
CAP_TRIES = (1.15, 1.3, 1.5, 1.75, 2.0)
HEAD_MAX_SHARE = 0.01    # hard failure: more of the head label than this is not covered
OPAQUE = 128
JOINTS = (("shoulder", "upperarm"), ("elbow", "forearm"))


def key_poses(clips):
    sw = clips["clips"]["swing_right"]["marks"]
    th = clips["clips"]["thrust"]["marks"]
    return (("rest", pose.rest_sample(clips)),
            ("swing_right_windup_end", pose.sample(clips, "swing_right", float(sw["windup_end"]))),
            ("swing_right_hit", pose.sample(clips, "swing_right", float(sw["hit"]))),
            ("thrust_hit", pose.sample(clips, "thrust", float(th["hit"]))))


def _disc(shape, centre, radius):
    """(window slices, bool disc inside the window)."""
    h, w = shape
    x0, x1 = max(int(centre[0] - radius) - 1, 0), min(int(centre[0] + radius) + 2, w)
    y0, y1 = max(int(centre[1] - radius) - 1, 0), min(int(centre[1] + radius) + 2, h)
    if x1 <= x0 or y1 <= y0:
        return (slice(0, 0), slice(0, 0)), np.zeros((0, 0), bool), (0, 0)
    yy, xx = np.mgrid[y0:y1, x0:x1]
    return (slice(y0, y1), slice(x0, x1)), (xx + 0.5 - centre[0]) ** 2 + (yy + 0.5 - centre[1]) ** 2 <= radius * radius, (x0, y0)


def joint_numbers(rig, opaque, aff, cap):
    """{shoulder_gap_px, elbow_gap_px, shoulder_notch_px, elbow_notch_px, *_share} summed over
    both sides. `opaque` = the posed picture's alpha >= OPAQUE on the padded canvas."""
    out = {}
    bind = rig.painting[:, :, 3] >= OPAQUE
    H, W = opaque.shape
    for joint, child in JOINTS:
        gap = notch = 0
        area = 0.0
        for side in "lr":
            f = rig.frames[child + "_" + side]
            r = float(cap[joint]) * float(f["ly"])
            a = aff[joint + "_" + side]
            p = rig.to_canvas(pose.apply(a, (float(f["o"][0]), float(f["o"][1]))))
            area += math.pi * r * r
            # gap: where the patch, carried to the pose, has painting and the picture is empty
            win, disc, (x0, y0) = _disc((H, W), p, r)
            if disc.size:
                ys, xs = np.nonzero(disc & ~opaque[win])
                if len(xs):
                    # back through the patch's (rigid) transform to the bind picture
                    qx = xs + x0 + 0.5 - rig.pad
                    qy = ys + y0 + 0.5 - rig.pad
                    det = a[0] * a[3] - a[2] * a[1]
                    dx, dy = qx - a[4], qy - a[5]
                    bx = np.floor((a[3] * dx - a[2] * dy) / det + rig.pad).astype(int)
                    by = np.floor((-a[1] * dx + a[0] * dy) / det + rig.pad).astype(int)
                    ok = (bx >= 0) & (bx < W) & (by >= 0) & (by < H)
                    gap += int(bind[by[ok], bx[ok]].sum())
            # notch: what a closing of the silhouette fills next to the joint
            kr = max(int(round(NOTCH_KERNEL * r)), 1)
            win, disc, _ = _disc((H, W), p, NOTCH_REACH * r + kr + 2)
            if disc.size:
                sil = opaque[win].astype(np.uint8)
                k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * kr + 1, 2 * kr + 1))
                closed = cv2.morphologyEx(np.pad(sil, kr + 1), cv2.MORPH_CLOSE, k)[kr + 1:-kr - 1, kr + 1:-kr - 1]
                _, near, _ = _disc((H, W), p, NOTCH_REACH * r)
                inner = np.zeros(disc.shape, bool)
                # the search disc sits centred in the (larger) window
                oy, ox = (disc.shape[0] - near.shape[0]) // 2, (disc.shape[1] - near.shape[1]) // 2
                inner[oy:oy + near.shape[0], ox:ox + near.shape[1]] = near
                notch += int(((closed > 0) & (sil == 0) & inner).sum())
        out[joint + "_gap_px"] = gap
        out[joint + "_notch_px"] = notch
        out[joint + "_notch_share"] = round(notch / max(area, 1.0), 4)
    return out


def head_numbers(rig):
    """(uncovered px, fainter px, head label px) at bind: Bare + Head against the painting."""
    c = rig.canvas
    label = c.mask("face", "hair")
    img = rig.render(pose.zero_sample(), only=("body", "bare", "head"))
    paint = rig.painting[:, :, 3]
    drawn = img[:, :, 3].astype(np.float32)
    inside = label & (paint >= OPAQUE)
    uncovered = int((inside & (drawn < OPAQUE)).sum())
    fainter = int((inside & (drawn < paint - 40)).sum())
    return uncovered, fainter, int(label.sum())


def measure(rig, sample, cap):
    img, tags, aff = rig.render(sample, want_tags=True)
    opaque = img[:, :, 3] >= OPAQUE
    row = joint_numbers(rig, opaque, aff, cap)
    arm = np.zeros(opaque.shape, bool)
    for t in ("arm_l", "arm_r", "sleeve_l", "sleeve_r"):
        if t in tags:
            arm |= tags[t] >= OPAQUE
    head = tags.get("head")
    row["arm_over_head_px"] = int((arm & (head >= OPAQUE)).sum()) if head is not None else 0
    patch = tags.get("patch")
    garment = tags.get("garment")
    row["patch_on_garment_px"] = (int(((patch >= OPAQUE) & (garment >= OPAQUE) & ~arm).sum())
                                  if patch is not None and garment is not None else 0)
    H, W = opaque.shape
    outside = []
    for side in "lr":
        f = rig.frames["hand_" + side]
        centre = (f["o"][0] + f["ax"][0] * f["lx"] * 0.5, f["o"][1] + f["ax"][1] * f["lx"] * 0.5)
        x, y = rig.to_canvas(pose.apply(aff["hand_" + side], centre))
        if not (0 <= x < W and 0 <= y < H):
            outside.append(side)
    row["hand_outside"] = "".join(outside)
    return row


def suggest_cap(race, variant, skel, poses, have, worst):
    """The smallest cap per joint that brings the bare notch under NOTCH_WARN, None when the
    stored cap is fine, "none" when no size up to CAP_TRIES[-1] does it."""
    out = {}
    for joint, _ in JOINTS:
        if worst[joint] <= NOTCH_WARN:
            continue
        out[joint] = "none"
        for k in CAP_TRIES:
            if k <= float(have[joint]):
                continue
            cap = dict(have)
            cap[joint] = k
            rig = PosedRig(race, variant, [], skel, cap=cap)
            w = 0.0
            for _, s in poses:
                img, _, aff = rig.render(s, want_tags=True)
                n = joint_numbers(rig, img[:, :, 3] >= OPAQUE, aff, have)   # same disc as the stored cap
                w = max(w, n[joint + "_notch_share"])
            if w <= NOTCH_WARN:
                out[joint] = k
                break
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description="posed gate over every race")
    ap.add_argument("--races", default="", help="comma separated; default every race with labels")
    ap.add_argument("--variant", default="default")
    ap.add_argument("--no-suggest", action="store_true", help="skip the cap what-if renders")
    ap.add_argument("--out", default=os.path.join(OUT, "pose_check.json"))
    a = ap.parse_args(argv)
    clips = pose.load_clips()
    skel = core.skeleton()
    poses = key_poses(clips)
    want = [r for r in a.races.split(",") if r]
    races = [r for r, v in core.list_races() if v == a.variant and (not want or r in want)]
    if not races:
        print("no race matches")
        return 2
    rows = []
    per_race = {}
    hard = []
    t0 = time.time()
    for race in races:
        info = {"hard": [], "suggest_cap": {}, "skipped_items": []}
        per_race[race] = info
        data = core.load_race(race, a.variant)
        if not data.get("labels"):
            info["hard"].append("no labels")
            hard.append("%s: no labels.png" % race)
            continue
        cap = dict({"shoulder": 1.0, "elbow": 1.0}, **(data.get("anim", {}).get("cap") or {}))
        info["cap"] = cap
        worst = {"shoulder": 0.0, "elbow": 0.0}
        line = []
        for oname, items in OUTFITS:
            try:
                rig = PosedRig(race, a.variant, items, skel)
            except (PoseRenderError, KeyError, FileNotFoundError) as e:
                info["hard"].append(str(e))
                hard.append("%s: %s" % (race, e))
                break
            for iid, miss in rig.skipped:
                info["skipped_items"].append("%s (no %s)" % (iid, ", ".join(miss)))
            if oname == "bare":
                unc, faint, n_head = head_numbers(rig)
                info.update(head_uncovered_px=unc, head_edge_px=faint, head_label_px=n_head, notes=list(rig.notes))
                if unc > HEAD_MAX_SHARE * max(n_head, 1):
                    msg = "head not covered by Bare + Head: %d of %d head px" % (unc, n_head)
                    info["hard"].append(msg)
                    hard.append("%s: %s" % (race, msg))
            for pname, s in poses:
                row = {"race": race, "variant": a.variant, "pose": pname, "outfit": oname,
                       "items": "+".join(i["id"] for i in rig.items)}
                row.update(measure(rig, s, cap))
                row["head_uncovered_px"] = info.get("head_uncovered_px", 0)
                row["head_edge_px"] = info.get("head_edge_px", 0)
                rows.append(row)
                if oname == "bare":
                    for j in worst:
                        worst[j] = max(worst[j], row[j + "_notch_share"])
            r_rest = [r for r in rows if r["race"] == race and r["outfit"] == oname]
            line.append("%s sh-notch %4.1f%% el %4.1f%% gap %d pog %d" % (
                oname, 100 * max(r["shoulder_notch_share"] for r in r_rest),
                100 * max(r["elbow_notch_share"] for r in r_rest),
                max(r["shoulder_gap_px"] + r["elbow_gap_px"] for r in r_rest),
                max(r["patch_on_garment_px"] for r in r_rest)))
        if info["hard"]:
            print("[HARD] %-22s %s" % (race, "; ".join(info["hard"])))
            if not line:
                continue
        info["worst_bare_notch_share"] = worst
        if not a.no_suggest and not info["hard"]:
            info["suggest_cap"] = suggest_cap(race, a.variant, skel, poses, cap, worst)
        tail = ""
        if info["suggest_cap"]:
            tail = "  SUGGEST anim.cap " + json.dumps(info["suggest_cap"])
        print("[%s] %-22s %s | head uncovered %d edge %d%s" % (
            "warn" if info["suggest_cap"] else " ok ", race, " | ".join(line),
            info.get("head_uncovered_px", 0), info.get("head_edge_px", 0), tail))
        sys.stdout.flush()
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    summary = {"races": len(races), "rows": len(rows), "hard_failures": len(hard),
               "races_with_cap_suggestion": sum(1 for i in per_race.values() if i["suggest_cap"]),
               "rows_with_patch_on_garment": sum(1 for r in rows if r["patch_on_garment_px"] > 0),
               "rows_with_arm_over_head": sum(1 for r in rows if r["arm_over_head_px"] > 0),
               "rows_with_gap": sum(1 for r in rows if r["shoulder_gap_px"] + r["elbow_gap_px"] > 0),
               "rows_with_hand_outside": sum(1 for r in rows if r["hand_outside"])}
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        json.dump({"version": 1, "poses": [p for p, _ in poses], "outfits": {n: i for n, i in OUTFITS},
                   "thresholds": {"notch_warn": NOTCH_WARN, "notch_reach": NOTCH_REACH, "notch_kernel": NOTCH_KERNEL,
                                  "head_max_share": HEAD_MAX_SHARE},
                   "summary": summary, "hard": hard, "races": per_race, "rows": rows}, f, indent=1)
        f.write("\n")
    if rows:
        with open(os.path.splitext(a.out)[0] + ".csv", "w", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader()
            w.writerows(rows)
    print("pose_check: %s" % json.dumps(summary))
    print("%s pose_check: %d races, %d rows, %d hard failures, %.0f s; wrote %s" % (
        "FAIL" if hard else "PASS", len(races), len(rows), len(hard), time.time() - t0,
        os.path.relpath(a.out, core.ROOT).replace("\\", "/")))
    return 1 if hard else 0


if __name__ == "__main__":
    sys.exit(main())
