"""Sleeve sweep: bare upper-arm skin showing inside a sleeve's span, every default race x
{peasants_stained_shirt, dark_robes} x every sampled pose of every clip. Reported only; no gate.

    python -m tools.rigkit.sleeve_check [--races a,b] [--poses rest,windup] [--out file.json] [--jobs N]

Poses: rest, then per clip 8 evenly spaced times plus every mark (49 poses with today's clips).
Each rig carries a longsword, as pose_check's do. About 25 minutes on 14 processes.

Per row (pack px counts, and the same in GAME px squared = pack px * world_scale ** 2):

    bare_r, bare_l      visible skin-mesh pixels whose texel is UPPER ARM INSIDE THE SLEEVE'S SPAN on
                        that side (r = the sword arm). The span: texels of the upper-arm label (or
                        of skin.shoulder_capsule on that side) with 0 <= t <= hem - 3 px along the
                        upper-arm axis; hem = the furthest t at which the garment's BIND picture
                        covers at least half of the arm's painted column. Whether the garment
                        covered the texel at bind does not matter (pose_check's skin_through_px
                        only counts texels it did cover), so cloth that is fitted too narrow for
                        the arm counts here and not there.
    fore_over_sleeve    visible forearm or hand texels that lie over a drawn sleeve pixel
    hem_r, hem_l        the hem, pack px along the upper-arm axis

A bare FOREARM beside a short sleeve is not counted: it is past the hem (both garments are
"sleeve": "short"). At thrust windup_end that forearm folds back along the sleeve and is what reads
as a bare band beside it (docs/design/rig2_skinning.md section 10).
"""
import sys, os, json, numpy as np, cv2
from . import anim_parts, anim_sheet, core, pose, skin
from .anim_sheet import PosedRig, MeshPiece, draw_mesh
from .derive import label_masks
OP = 128
ITEMS = (("shirt", "peasants_stained_shirt"), ("robes", "dark_robes"))

def all_poses(clips):
    out = [("rest", pose.rest_sample(clips))]
    for cn, c in clips["clips"].items():
        L = float(c["length"])
        ts = set(round(L * k / 8.0, 4) for k in range(8))
        marks = {round(float(v), 4): k for k, v in (c.get("marks") or {}).items() if isinstance(v, (int, float))}
        ts |= set(marks)
        for t in sorted(ts):
            out.append(("%s@%.3f%s" % (cn, t, ("/" + marks[t]) if t in marks else ""), pose.sample(clips, cn, t)))
    return out

def span_texture(rig):
    """attr texture, pack px: R = upper-arm texel inside the sleeve's span (side r), G = same side l,
    B = forearm/hand texel; A = body alpha. Sleeve span on a side: 0 <= t <= t_hem along the
    upper-arm axis, t_hem = the furthest t at which the soft garment's bind picture covers at least
    half of the arm's painted column."""
    c = rig.canvas; h, w = c.body.shape[:2]; H, W = c.size
    cover = np.zeros((H, W, 4), np.float32)
    zero = pose.fk(rig.frames, pose.zero_sample())
    for p in rig.pieces:
        if isinstance(p, MeshPiece) and p.soft:
            draw_mesh(cover, p.tex, p.uvs, p.posed(zero) + rig.pad, p.tris)
    cov = cover[c.pad:c.pad + h, c.pad:c.pad + w, 3] >= OP
    lab = anim_sheet._image(core.race_file(rig.data, "labels"))[:, :, :3]
    masks = label_masks(lab)
    idx, dist, names = anim_parts._nearest_label(masks)
    a = c.body[:, :, 3].astype(np.float32)
    solid = a >= OP
    cap = skin.shoulder_capsule(rig.frames, masks, (h, w))
    yy, xx = np.mgrid[0:h, 0:w]
    tex = np.zeros((h, w, 4), np.float32); tex[:, :, 3] = 255.0
    hems = {}
    for ch, s in ((0, "r"), (1, "l")):
        f = rig.frames["upperarm_" + s]
        t = (xx + 0.5 - f["o"][0]) * f["ax"][0] + (yy + 0.5 - f["o"][1]) * f["ax"][1]
        v = (yy + 0.5 - f["o"][1]) * f["ax"][0] - (xx + 0.5 - f["o"][0]) * f["ax"][1]
        arm = (idx == names.index("upperarm_" + s)) & (dist <= 6)
        tor = rig.frames["torso"]
        side_ok = ((xx + 0.5 - tor["o"][0]) * tor["ax"][0] + (yy + 0.5 - tor["o"][1]) * tor["ax"][1] >= 0) == (s == "r")
        region = (arm | (cap & side_ok & (np.abs(v) <= 3 * f["ly"]))) & (t >= 0) & (t <= f["lx"])
        tq = np.clip(np.round(t).astype(int), 0, int(f["lx"]) + 1)
        n_arm = np.bincount(tq[region & solid], minlength=int(f["lx"]) + 2).astype(float)
        n_cov = np.bincount(tq[region & solid & cov], minlength=int(f["lx"]) + 2).astype(float)
        ok = (n_arm > 0) & (n_cov >= 0.5 * n_arm)
        hem = float(np.nonzero(ok)[0].max()) if ok.any() else 0.0
        hems[s] = hem
        tex[:, :, ch] = np.where(region & (t <= hem - 3.0), 255.0, 0.0)
    fore = np.isin(idx, [names.index(n) for n in names if n.startswith(("forearm_", "hand_"))]) & (dist <= 6)
    tex[:, :, 2] = np.where(fore, 255.0, 0.0)
    return tex, hems

def measure(rig, sample, tex):
    H, W = rig.canvas.size
    top = np.full((H, W), -1, np.int32)
    img, tags, aff = rig.render(sample, want_tags=True, top=top)
    a = rig.render_skin_attr(aff, tex)
    vis = np.isin(top, rig.skin_pieces()) & (a[:, :, 3] >= OP)
    gar = np.zeros((H, W), bool)
    for t in ("garment", "sleeve"):
        if t in tags: gar |= tags[t] >= OP
    sl = (tags.get("sleeve", np.zeros((H, W), np.uint8)) >= OP)
    ws2 = rig.world_scale ** 2
    r = int((vis & (a[:, :, 0] >= OP)).sum()); l = int((vis & (a[:, :, 1] >= OP)).sum())
    fo = int((vis & (a[:, :, 2] >= OP) & sl).sum())
    return {"bare_r": r, "bare_l": l, "fore_over_sleeve": fo, "bare_r_game": round(r * ws2, 2), "bare_l_game": round(l * ws2, 2),
            "fore_over_sleeve_game": round(fo * ws2, 2)}


def job(a):
    race, oname, iid, only_poses = a
    clips = pose.load_clips()
    skel = core.skeleton()
    poses = all_poses(clips)
    if only_poses:
        poses = [p for p in poses if any(k in p[0] for k in only_poses)]
    try:
        rig = PosedRig(race, "default", [iid, "longsword"], skel)
    except Exception as e:
        return [], "SKIP %s %s %s" % (race, oname, e)
    tex, hems = span_texture(rig)
    rows = []
    for pn, s in poses:
        row = {"race": race, "outfit": oname, "pose": pn, "hem_r": hems["r"], "hem_l": hems["l"]}
        row.update(measure(rig, s, tex))
        rows.append(row)
    mx = max(rows, key=lambda r: r["bare_r_game"])
    return rows, "%-22s %-5s sword arm worst %.1f game px2 at %s; off arm worst %.1f; forearm over sleeve %.1f" % (
        race, oname, mx["bare_r_game"], mx["pose"], max(r["bare_l_game"] for r in rows),
        max(r["fore_over_sleeve_game"] for r in rows))


def main(argv=None):
    import argparse
    import multiprocessing as mp
    ap = argparse.ArgumentParser(description="bare upper arm inside the sleeve span, every race and pose")
    ap.add_argument("--races", default="")
    ap.add_argument("--poses", default="", help="comma separated substrings of pose names")
    ap.add_argument("--out", default=os.path.join(anim_sheet.OUT, "sleeve_check.json"))
    ap.add_argument("--jobs", type=int, default=14)
    a = ap.parse_args(argv)
    want = [r for r in a.races.split(",") if r]
    only = [p for p in a.poses.split(",") if p] or None
    jobs = [(race, on, iid, only) for race, v in core.list_races() if v == "default" and (not want or race in want)
            for on, iid in ITEMS]
    rows = []
    with mp.Pool(max(a.jobs, 1)) as pool:
        for r, msg in pool.imap(job, jobs):
            rows += r
            print(msg)
            sys.stdout.flush()
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        json.dump({"version": 1, "rows": rows}, f, separators=(",", ":"))
        f.write("\n")
    print("sleeve_check: %d rows, %d rigs; worst sword arm %.1f, worst off arm %.1f game px2; wrote %s" % (
        len(rows), len(jobs), max([r["bare_r_game"] for r in rows] or [0]), max([r["bare_l_game"] for r in rows] or [0]),
        os.path.relpath(a.out, core.ROOT).replace("\\", "/")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
