#!/usr/bin/env python3
"""Write a placeholder feed (made-up media, in the contract's shape) for
tests, previews and screenshots. Needs ffmpeg and ffprobe.

    python3 feedtools/make_placeholder_feed.py <out dir> [--variant NAME]

Models are made by make_placeholder_model.py (a figure with a motion, a set of two options, a loose file).

Variants (for the app's error states and the validator's tests):
  bad-json, future-version, missing-file, slow-start.
Serve it for the simulator with: python3 -m http.server -d <out dir> 8080
(that server lacks Range; the app's streaming needs a real static server).
"""

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feedlib  # noqa: E402
import make_placeholder_model  # noqa: E402

VARIANTS = ("bad-json", "future-version", "missing-file", "slow-start")


def run(*cmd):
    subprocess.run(cmd, check=True)


def sheet(path, size, hue):
    path.parent.mkdir(parents=True, exist_ok=True)
    run("ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", f"testsrc2=size={size}:rate=1",
        "-frames:v", "1", "-vf", f"hue=h={hue}", str(path))


def clip(path, hue, faststart=True, size="640x360", crf="23"):
    path.parent.mkdir(parents=True, exist_ok=True)
    flags = ["-movflags", "+faststart"] if faststart else []
    run("ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", f"testsrc2=size={size}:rate=24:duration=4",
        "-vf", f"hue=h={hue}", "-c:v", "libx264", "-crf", crf, "-pix_fmt", "yuv420p", *flags, str(path))


def tile(path, hue, size="640x480"):
    sheet(path, size, hue)


def make(out, variant=None):
    """The shapes the real library has (all made up): sheets are folders of
    tiles with some `before/` renders; shots are folders with a final clip, a
    `_preview`, variants and stills; plus loose single files."""
    out = Path(out)
    cat, shots = out / "catalogue", out / "shots"
    for n in range(1, 7):
        tile(cat / "example-sheet" / f"pose-{n:02d}.png", n * 40)
    tile(cat / "example-sheet" / "before" / "pose-02.png", 5)
    tile(cat / "example-sheet" / "before" / "pose-05.png", 15)
    (cat / "example-sheet" / "index.html").write_text("<p>layout page, ignored</p>")
    tile(cat / "second-sheet" / "face-a.png", 100, "480x480")
    tile(cat / "second-sheet" / "face-b.png", 140, "480x480")
    sheet(cat / "large-sheet" / "wide.png", "4096x3072", 220)
    sheet(cat / "loose-sheet.png", "800x600", 180)
    clip(shots / "walk-test" / "walk-test.mp4", 0)
    clip(shots / "walk-test" / "walk-test_preview.mp4", 0, size="320x180", crf="38")
    clip(shots / "walk-test" / "walk-test-alt.mp4", 60, faststart=variant != "slow-start")
    sheet(shots / "walk-test" / "frame-01.png", "640x360", 10)
    sheet(shots / "walk-test" / "frame-02.png", "640x360", 20)
    clip(shots / "spin" / "spin.mp4", 200)
    clip(shots / "loose-clip.mp4", 120)
    models = out / "models"
    # a model with a motion, a sidecar, a poster and an earlier export
    fig = models / "example-figure"
    make_placeholder_model.build(fig, name="example-figure")
    sheet(fig / "example-figure.png", "480x480", 30)
    (fig / "before").mkdir(exist_ok=True)
    old = fig / "before" / "example-figure.usdz"
    make_placeholder_model.write_usdz(old, "example-figure.usda", b"#usda 1.0\n(\n)\n")
    (fig / "item.json").write_text(
        json.dumps({"subject": "Example character", "tags": ["character"]}), encoding="utf-8")
    # a set: two options in subfolders, one sidecar for the folder
    option_set = models / "option-set"
    for letter, hue in (("a", 90), ("b", 150)):
        name = f"option-{letter}"
        make_placeholder_model.build(option_set / name, name=name, look=False)
        (option_set / name / f"{name}_swing.usdz").unlink()
        sheet(option_set / name / f"{name}.png", "480x480", hue)
    (option_set / "look.json").write_text(
        json.dumps(make_placeholder_model.sidecar(), indent=2), encoding="utf-8")
    (option_set / "item.json").write_text(json.dumps({"title": "Option set", "tags": ["head"]}), encoding="utf-8")
    # a loose file with no poster and no sidecar
    shutil.copy(option_set / "option-a" / "option-a.usdz", models / "loose-prop.usdz")
    index = feedlib.build_index(out, generated="2026-12-04T10:00:00Z")
    feedlib.write_index(out, index)
    if variant == "bad-json":
        (out / "index.json").write_text('{"version": 2, "items": [', encoding="utf-8")
    elif variant == "future-version":
        index["version"] = feedlib.VERSION + 1
        feedlib.write_index(out, index)
    elif variant == "missing-file":
        first = next(i for i in index["items"] if i.get("pages"))
        (out / first["pages"][0]["file"]["path"]).unlink()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("out", type=Path)
    ap.add_argument("--variant", choices=VARIANTS)
    args = ap.parse_args(argv)
    make(args.out, args.variant)
    n = len(json.loads((args.out / "index.json").read_text())["items"]) if args.variant != "bad-json" else 0
    print(f"placeholder feed written ({n} items)")


if __name__ == "__main__":
    main()
