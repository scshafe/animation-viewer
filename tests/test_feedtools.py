"""The feed contract's tooling (feedtools/), on placeholder media made here.
Tests that need media skip when ffmpeg is missing."""

import contextlib
import io
import json
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

from tests.test_layout import ROOT, git_files

sys.path.insert(0, str(ROOT / "feedtools"))
import check_feed  # noqa: E402
import feedlib  # noqa: E402
import make_placeholder_feed  # noqa: E402

HAVE_FFMPEG = bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))

GOOD = {
    "version": 1,
    "generated": "2026-12-04T10:00:00Z",
    "items": [
        {
            "id": "a1", "kind": "sheet", "title": "Sheet", "created": "2026-12-03T18:20:00Z",
            "revision": 2,
            "file": {"path": "catalogue/a-r2.png", "type": "image/png", "bytes": 10, "width": 4, "height": 3},
            "thumb": {"path": "thumbs/a1-r2.jpg", "width": 4, "height": 3},
            "previous": [{
                "revision": 1, "created": "2026-12-02T09:00:00Z",
                "file": {"path": "catalogue/a-r1.png", "type": "image/png", "bytes": 9, "width": 4, "height": 3},
                "thumb": {"path": "thumbs/a1-r1.jpg", "width": 4, "height": 3},
            }],
        },
        {
            "id": "b2", "kind": "shot", "title": "Shot", "created": "2026-12-04T08:00:00Z",
            "revision": 1,
            "file": {"path": "shots/b.mp4", "type": "video/mp4", "bytes": 10, "width": 4, "height": 3},
            "thumb": {"path": "thumbs/b2-r1.jpg", "width": 4, "height": 3},
            "clip": {"duration": 4.0, "fps": 24},
        },
        {"id": "c3", "kind": "hologram", "future": True},
    ],
}


def mutated(fn):
    doc = json.loads(json.dumps(GOOD))
    fn(doc)
    return doc


class Validate(unittest.TestCase):
    def test_good_index(self):
        self.assertEqual(feedlib.validate_index(GOOD), [])

    def test_problems_are_found(self):
        cases = {
            "version": lambda d: d.update(version=2),
            "generated": lambda d: d.update(generated="yesterday"),
            "path escape": lambda d: d["items"][0]["file"].update(path="../x.png"),
            "absolute path": lambda d: d["items"][0]["thumb"].update(path="/thumbs/x.jpg"),
            "no thumb": lambda d: d["items"][0].pop("thumb"),
            "duplicate id": lambda d: d["items"][1].update(id="a1"),
            "shot without clip": lambda d: d["items"][1].update(clip=None),
            "sheet with clip": lambda d: d["items"][0].update(clip={"duration": 1}),
            "older-first order": lambda d: d["items"][0]["previous"][0].update(revision=3),
            "bad revision": lambda d: d["items"][0].update(revision=0),
        }
        for name, change in cases.items():
            with self.subTest(name):
                self.assertTrue(feedlib.validate_index(mutated(change)), name)

    def test_messages_hold_no_values(self):
        doc = mutated(lambda d: d["items"][0]["file"].update(path="../secret-name.png"))
        self.assertNotIn("secret-name", " ".join(feedlib.validate_index(doc)))

    def test_faststart(self):
        def reader(blob):
            return lambda off, n: blob[off:off + n]
        ftyp = (24).to_bytes(4, "big") + b"ftyp" + b"\0" * 16
        moov = (16).to_bytes(4, "big") + b"moov" + b"\0" * 8
        mdat = (16).to_bytes(4, "big") + b"mdat" + b"\0" * 8
        self.assertIs(feedlib.faststart(reader(ftyp + moov + mdat)), True)
        self.assertIs(feedlib.faststart(reader(ftyp + mdat + moov)), False)
        self.assertIsNone(feedlib.faststart(reader(b"")))


def run_check(path):
    out = io.StringIO()
    check_feed.results.clear()
    with contextlib.redirect_stdout(out):
        rc = check_feed.main([str(path)])
    return rc, out.getvalue()


@unittest.skipUnless(HAVE_FFMPEG, "ffmpeg not installed")
class PlaceholderFeed(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix="feed-"))
        cls.addClassCleanup(shutil.rmtree, cls.tmp, ignore_errors=True)

    def make(self, variant=None):
        out = self.tmp / (variant or "ok")
        make_placeholder_feed.make(out, variant)
        return out

    def test_good_feed_passes(self):
        out = self.make()
        rc, text = run_check(out)
        self.assertEqual(rc, 0, text)
        doc = json.loads((out / "index.json").read_text())
        kinds = {i["kind"] for i in doc["items"]}
        self.assertEqual(kinds, {"sheet", "shot"})
        self.assertTrue(any(i["previous"] for i in doc["items"]))
        self.assertTrue(any("subject" not in i for i in doc["items"]))

    def test_report_names_nothing(self):
        out = self.make()
        _, text = run_check(out)
        self.assertNotIn("walk", text)
        self.assertNotIn("catalogue", text)

    def test_broken_variants_fail(self):
        for variant in make_placeholder_feed.VARIANTS:
            with self.subTest(variant):
                rc, text = run_check(self.make(variant))
                self.assertEqual(rc, 1, text)


class WhatGitHolds(unittest.TestCase):
    def test_no_media_in_git(self):
        media = re.compile(r"\.(png|jpe?g|heic|gif|webp|mp4|mov|m4v|webm)$", re.I)
        self.assertEqual([f for f in git_files() if media.search(f)], [])

    def test_no_addresses_in_git(self):
        ip = re.compile(r"\b\d{1,3}(\.\d{1,3}){3}\b")
        hits = []
        for f in git_files():
            path = ROOT / f
            if not path.is_file():
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            if ip.search(text):
                hits.append(f)
        self.assertEqual(hits, [])

    def test_schema_is_json(self):
        schema = json.loads((ROOT / "docs" / "feed-schema.json").read_text())
        self.assertEqual(schema["properties"]["version"]["const"], feedlib.VERSION)


if __name__ == "__main__":
    unittest.main()
