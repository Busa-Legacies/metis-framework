#!/usr/bin/env python3
"""forge3d-selftest.py — verify the Forge3D toolchain end-to-end.

Transport-independent like the dashboard contract check: it asserts structure
always, and exercises the real render+export loop when OpenSCAD is installed.
Run before pushing changes to the workflow.

    python3 projects/forge3d/scripts/forge3d-selftest.py
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
FORGE = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(FORGE))

LIB = os.path.join(FORGE, "lib", "x1c.scad")
SEGMENT = os.path.join(FORGE, "lib", "segment.scad")
EXAMPLE = os.path.join(FORGE, "models", "garden-lantern", "kasuga.scad")
SPLIT_MODEL = os.path.join(FORGE, "models", "garden-lantern", "roof-pieces.scad")
RENDER = os.path.join(REPO, "scripts", "forge3d-render.sh")
BBOX = os.path.join(HERE, "stl-bbox.py")
VIEWER = os.path.join(FORGE, "viewer.html")

sys.path.insert(0, HERE)
import importlib

bboxmod = importlib.import_module("stl-bbox")


def check(label, ok, detail=""):
    print(f"  [{'PASS' if ok else 'FAIL'}] {label}" + (f" — {detail}" if detail else ""))
    return ok


def main():
    print("Forge3D selftest")
    ok = True

    # 1. Library carries the X1C constants + helpers the models depend on.
    lib = open(LIB).read()
    for token in ("X1C_BED_X = 256", "CLEARANCE", "module rbox", "module bed_report"):
        ok &= check(f"lib defines {token!r}", token in lib)

    # 2. Example model exists and pulls the shared libs in with include (not use,
    #    which would drop the constants): kasuga -> lantern-core -> lib/segment.scad
    #    (which itself includes x1c.scad). cable-clip was the old example; the owner
    #    deleted it via the Studio gallery 2026-07-13.
    ex = open(EXAMPLE).read()
    ok &= check("example includes lantern-core", "include <lantern-core.scad>" in ex)
    core = open(os.path.join(os.path.dirname(EXAMPLE), "lantern-core.scad")).read()
    ok &= check("lantern-core includes lib/segment.scad",
                "include <../../lib/segment.scad>" in core)

    # 3. Render scripts are present + executable.
    for p in (RENDER, BBOX):
        ok &= check(f"{os.path.basename(p)} is executable", os.access(p, os.X_OK))

    # 3b. Segmentation engine (#249): the split library + a model that uses the
    #     piece convention, and the render script's split mode that drives them.
    seg = open(SEGMENT).read()
    for token in ("module radial_piece", "module seam_dovetail_tongue", "module rod_bore"):
        ok &= check(f"segment.scad defines {token!r}", token in seg)
    split = open(SPLIT_MODEL).read()
    ok &= check("split model exposes the piece convention", "piece" in split and "radial_piece" in split)
    render_src = open(RENDER).read()
    for token in ("--pieces", "--piece-var", "fit-report", "assembled preview"):
        ok &= check(f"render script split mode handles {token!r}", token in render_src)
    for token in ("--turntable", "--turntable-frames", "ffmpeg", "frame-%03d.png"):
        ok &= check(f"render script turntable mode handles {token!r}", token in render_src)

    # 3c. Browser viewer (#252): structural contract for the static STL viewer.
    viewer = open(VIEWER).read()
    for token in ("STLLoader", "OrbitControls", "fileInput", "model=", "X1C bed"):
        ok &= check(f"viewer.html includes {token!r}", token in viewer)

    # 4. Live loop when OpenSCAD is available; skip cleanly otherwise.
    if shutil.which("openscad"):
        with tempfile.TemporaryDirectory() as td:
            work = os.path.join(td, "models", "garden-lantern")
            os.makedirs(work)
            for f in os.listdir(os.path.dirname(EXAMPLE)):
                if f.endswith(".scad"):
                    shutil.copy(os.path.join(os.path.dirname(EXAMPLE), f), work)
            shutil.copytree(os.path.join(FORGE, "lib"), os.path.join(td, "lib"))
            r = subprocess.run(
                ["bash", RENDER, os.path.join(work, "kasuga.scad")],
                capture_output=True, text=True,
            )
            stl = os.path.join(work, "stl", "kasuga.stl")
            png = os.path.join(work, "renders", "kasuga-iso.png")
            ok &= check("render produced an STL", os.path.exists(stl))
            ok &= check("render produced PNGs", os.path.exists(png))
            if "WARNING: Ignoring unknown variable" in r.stdout + r.stderr:
                ok &= check("no undefined-variable warnings", False, "include scope broke")
            else:
                ok &= check("no undefined-variable warnings", True)
            if os.path.exists(stl):
                dims = bboxmod.bbox(stl)
                ok &= check("STL parses (nonzero bbox)", all(d > 0 for d in dims),
                            f"{dims[0]:.0f}x{dims[1]:.0f}x{dims[2]:.0f} mm")
                # One-piece lantern intentionally exceeds the bed — that premise is
                # why split mode exists; the piece checks below prove printability.
                oversized = any(dims[i] > bboxmod.BED[i] for i in range(3))
                ok &= check("one-piece lantern exceeds the bed (split-mode premise)", oversized)

            # Split mode end-to-end: the roof splits into 3 pieces. Each piece
            # must export an STL, fit the bed, and land in the fit report.
            # (same dir as the example — all garden-lantern .scad already copied)
            lant = work
            rs = subprocess.run(
                ["bash", RENDER, os.path.join(lant, "roof-pieces.scad"), "--pieces", "3"],
                capture_output=True, text=True,
            )
            piece_stls = [os.path.join(lant, "stl", f"roof-pieces-piece{i}.stl") for i in range(3)]
            report = os.path.join(lant, "roof-pieces-fit-report.txt")
            ok &= check("split mode exported 3 piece STLs", all(os.path.exists(p) for p in piece_stls))
            ok &= check("split mode wrote a fit report", os.path.exists(report))
            if os.path.exists(report):
                rep = open(report).read()
                ok &= check("fit report has a RESULT verdict", "RESULT:" in rep)
            if all(os.path.exists(p) for p in piece_stls):
                allfit = all(
                    all(d <= b for d, b in zip(bboxmod.bbox(p), bboxmod.BED))
                    for p in piece_stls
                )
                ok &= check("every split piece fits the X1C bed", allfit)
                ok &= check("split mode exits 0 when all pieces fit", rs.returncode == 0)
    else:
        print("  [SKIP] openscad not installed — structural checks only")

    # 4. slice-qa bridge measurement: material at a lower layer counts as support by a real z compare,
    #    not a 1 mm z bucket. Two controls, one each way (2026-11-08, AMIS crown lid false 96 mm bridge):
    #    a) layer-2 line at z 0.8 over stipple pads laid at z 0.4 every 3 mm -> no open air at all
    #       (the pads hold it; the old int(z/1.0) bucket put both layers in bucket 0 and read the full run)
    #    b) a span at z 5 between two pillars 60 mm apart with nothing between -> ~56 mm of open air,
    #       so the fix has not blinded the check to a real bridge
    try:
        sq = importlib.import_module("slice-qa")
        pads = [(x, 0.0, 0.4) for x in range(0, 100, 3)]
        spans_a = sq.real_bridge_spans([(0.0, 0.0, 99.0, 0.0, 0.8)], pads, [])
        ok &= check("slice-qa: layer-2 run over layer-1 pads is supported", spans_a == [],
                    f"spans={spans_a}")
        pillars = [(0.0, 0.0, z) for z in (1.0, 2.0, 3.0, 4.0)] + [(60.0, 0.0, z) for z in (1.0, 2.0, 3.0, 4.0)]
        spans_b = sq.real_bridge_spans([(0.0, 0.0, 60.0, 0.0, 5.0)], pillars, [])
        ok &= check("slice-qa: pillar-to-pillar span still reads as a long bridge",
                    bool(spans_b) and 50.0 <= max(spans_b) <= 60.0, f"spans={spans_b}")
        bed = sq.real_bridge_spans([(0.0, 0.0, 99.0, 0.0, 0.4)], [(50.0, 0.0, 0.4)], [])
        ok &= check("slice-qa: a bridge-labelled first-layer line is held by the bed", bed == [],
                    f"spans={bed}")
    except Exception as e:  # noqa: BLE001
        ok &= check("slice-qa bridge controls ran", False, repr(e))

    print("RESULT:", "OK" if ok else "FAILURES")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
