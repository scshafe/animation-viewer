#!/usr/bin/env python3
"""Write a placeholder feed (made-up media, in the contract's shape) for
tests, previews and screenshots. Needs ffmpeg and ffprobe.

    python3 feedtools/make_placeholder_feed.py <out dir> [--variant NAME]

Variants (for the app's error states and the validator's tests):
  bad-json, future-version, missing-file, slow-start.
Serve it for the simulator with: python3 -m http.server -d <out dir> 8080
(that server lacks Range; the app's streaming needs a real static server).
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feedlib  # noqa: E402

VARIANTS = ("bad-json", "future-version", "missing-file", "slow-start")


def run(*cmd):
    subprocess.run(cmd, check=True)


def sheet(path, size, hue):
    path.parent.mkdir(parents=True, exist_ok=True)
    run("ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", f"testsrc2=size={size}:rate=1",
        "-frames:v", "1", "-vf", f"hue=h={hue}", str(path))


def clip(path, hue, faststart=True):
    path.parent.mkdir(parents=True, exist_ok=True)
    flags = ["-movflags", "+faststart"] if faststart else []
    run("ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=4",
        "-vf", f"hue=h={hue}", "-c:v", "libx264", "-pix_fmt", "yuv420p", *flags, str(path))


def make(out, variant=None):
    out = Path(out)
    cat, shots = out / "catalogue", out / "shots"
    sheet(cat / "example-character" / "expressions-r1.png", "2048x1536", 0)
    sheet(cat / "example-character" / "expressions-r2.png", "2048x1536", 40)
    sheet(cat / "example-character" / "turnaround.png", "1536x1536", 90)
    sheet(cat / "example-style" / "palette.png", "1920x1080", 160)
    sheet(cat / "large-sheet.png", "4096x3072", 220)
    clip(shots / "example-character" / "walk-r1.mp4", 0)
    clip(shots / "example-character" / "walk-r2.mp4", 60)
    clip(shots / "example-character" / "wave.mp4", 120, faststart=variant != "slow-start")
    clip(shots / "spin.mp4", 200)
    index = feedlib.build_index(out, keep_revisions=3, generated="2026-12-04T10:00:00Z")
    feedlib.write_index(out, index)
    if variant == "bad-json":
        (out / "index.json").write_text('{"version": 1, "items": [', encoding="utf-8")
    elif variant == "future-version":
        index["version"] = 2
        feedlib.write_index(out, index)
    elif variant == "missing-file":
        (out / index["items"][0]["file"]["path"]).unlink()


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
