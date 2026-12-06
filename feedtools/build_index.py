#!/usr/bin/env python3
"""Build the feed's thumbnails and index.json inside a library tree.

Run this where the library is (the owner's side), never from this repository's
CI. It reads <root>/models, <root>/catalogue and <root>/shots, writes <root>/thumbs/ and
<root>/index.json, and prints counts only (no names, no paths).

    python3 feedtools/build_index.py <root> [--no-sheets]

--no-sheets skips catalogue/ entirely (the app shows models and shots only), so the
index and thumbs/ carry nothing of the sheets and the phone stops downloading them.

Needs ffmpeg and ffprobe on PATH. Conventions: see feedlib (docs/feed-setup.md). Also writes
<root>/index-state.json, which must be kept between runs: it is how a
re-render that overwrites a file is noticed.
"""

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feedlib  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("root", type=Path)
    ap.add_argument("--no-sheets", action="store_true",
                    help="leave catalogue/ out: no sheet items, no sheet thumbnails")
    args = ap.parse_args(argv)
    index = feedlib.build_index(args.root, sheets=not args.no_sheets)
    problems = feedlib.validate_index(index)
    slow = sum(
        1 for kind, ref, video in feedlib.all_refs(index)
        if kind == "file" and video and feedlib.file_faststart(args.root / ref["path"]) is not True
    )
    feedlib.write_index(args.root, index)
    count = lambda kind: sum(1 for i in index["items"] if i["kind"] == kind)  # noqa: E731
    pages = sum(len(i["pages"]) + len(i.get("stills", [])) for i in index["items"])
    models = sum(len(i["models"]) for i in index["items"] if i["kind"] == "model")
    print(f"index.json written: {count('model')} model items ({models} models), "
          f"{count('sheet')} sheets, {count('shot')} shots, {pages} pages")
    if slow:
        print(f"warning: {slow} clips are not fast-start "
              "(re-mux with: ffmpeg -i in.mp4 -c copy -movflags +faststart out.mp4)")
    if problems:
        print(f"contract problems: {len(problems)}")
        for p in problems[:20]:
            print("  " + p)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
