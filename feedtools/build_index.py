#!/usr/bin/env python3
"""Build the feed's thumbnails and index.json inside a library tree.

Run this where the library is (the owner's side), never from this repository's
CI. It reads <root>/catalogue and <root>/shots, writes <root>/thumbs/ and
<root>/index.json, and prints counts only (no names, no paths).

    python3 feedtools/build_index.py <root> [--keep-revisions 3]

Needs ffmpeg and ffprobe on PATH. Conventions: see feedlib.scan.
"""

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feedlib  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("root", type=Path)
    ap.add_argument("--keep-revisions", type=int, default=3,
                    help="newest revisions listed per item, current included (default 3)")
    args = ap.parse_args(argv)
    index = feedlib.build_index(args.root, args.keep_revisions)
    problems = feedlib.validate_index(index)
    slow = [
        i for i, it in enumerate(index["items"])
        if it["kind"] == "shot"
        and feedlib.file_faststart(args.root / it["file"]["path"]) is not True
    ]
    feedlib.write_index(args.root, index)
    sheets = sum(1 for i in index["items"] if i["kind"] == "sheet")
    print(f"index.json written: {sheets} sheets, {len(index['items']) - sheets} shots")
    if slow:
        print(f"warning: {len(slow)} clips are not fast-start "
              "(re-mux with: ffmpeg -i in.mp4 -c copy -movflags +faststart out.mp4)")
    if problems:
        print(f"contract problems: {len(problems)}")
        for p in problems[:20]:
            print("  " + p)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
