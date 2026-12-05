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

def _file(path, kind="image/png"):
    return {"path": path, "type": kind, "bytes": 10, "width": 4, "height": 3, "version": "abc123"}


def _thumb(path):
    return {"path": path, "width": 4, "height": 3}


GOOD = {
    "version": 2,
    "generated": "2026-12-04T10:00:00Z",
    "items": [
        {
            "id": "a1", "kind": "sheet", "title": "Sheet", "created": "2026-12-03T18:20:00Z",
            "revision": 2, "thumb": _thumb("thumbs/a1.jpg"),
            "pages": [{
                "id": "p1", "title": "Pose", "created": "2026-12-03T18:20:00Z", "revision": 2,
                "file": _file("catalogue/a/p1.png"), "thumb": _thumb("thumbs/p1.jpg"),
                "previous": [{
                    "revision": 1, "created": "2026-12-02T09:00:00Z",
                    "file": _file("catalogue/a/before/p1.png"), "thumb": _thumb("thumbs/p1-b.jpg"),
                }],
            }],
        },
        {
            "id": "b2", "kind": "shot", "title": "Shot", "created": "2026-12-04T08:00:00Z",
            "revision": 1, "thumb": _thumb("thumbs/b2.jpg"),
            "pages": [{
                "id": "p2", "title": "Shot", "created": "2026-12-04T08:00:00Z", "revision": 1,
                "file": _file("shots/b/b.mp4", "video/mp4"), "thumb": _thumb("thumbs/p2.jpg"),
                "clip": {"duration": 4.0, "fps": 24},
                "preview": {"file": _file("shots/b/b_preview.mp4", "video/mp4"),
                            "clip": {"duration": 4.0, "fps": 24}},
            }],
            "stills": [{
                "id": "p3", "title": "Frame", "created": "2026-12-04T08:00:00Z", "revision": 1,
                "file": _file("shots/b/frame.png"), "thumb": _thumb("thumbs/p3.jpg"),
            }],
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
            "version": lambda d: d.update(version=1),
            "generated": lambda d: d.update(generated="yesterday"),
            "path escape": lambda d: d["items"][0]["pages"][0]["file"].update(path="../x.png"),
            "absolute path": lambda d: d["items"][0]["thumb"].update(path="/thumbs/x.jpg"),
            "no cover": lambda d: d["items"][0].pop("thumb"),
            "no pages": lambda d: d["items"][0].update(pages=[]),
            "duplicate item id": lambda d: d["items"][1].update(id="a1"),
            "duplicate page id": lambda d: d["items"][1]["pages"][0].update(id="p1"),
            "clip page without clip": lambda d: d["items"][1]["pages"][0].pop("clip"),
            "image page with clip": lambda d: d["items"][0]["pages"][0].update(clip={"duration": 1}),
            "stills on a sheet": lambda d: d["items"][0].update(stills=d["items"][1]["stills"]),
            "preview on an image": lambda d: d["items"][0]["pages"][0].update(preview={}),
            "older-first order": lambda d: d["items"][0]["pages"][0]["previous"][0].update(revision=3),
            "bad revision": lambda d: d["items"][0].update(revision=0),
        }
        for name, change in cases.items():
            with self.subTest(name):
                self.assertTrue(feedlib.validate_index(mutated(change)), name)

    def test_messages_hold_no_values(self):
        doc = mutated(lambda d: d["items"][0]["pages"][0]["file"].update(path="../secret-name.png"))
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
        self.assertEqual({i["kind"] for i in doc["items"]}, {"sheet", "shot"})
        by_title = {i["title"]: i for i in doc["items"]}
        # a sheet is a folder of tiles; before/ files are previous renders
        sheet = by_title["example sheet"]
        self.assertEqual(len(sheet["pages"]), 6)
        self.assertEqual([len(p["previous"]) for p in sheet["pages"]], [0, 1, 0, 0, 1, 0])
        self.assertEqual(sheet["pages"][1]["revision"], 2)
        self.assertEqual(sheet["pages"][1]["previous"][0]["revision"], 1)
        self.assertEqual([p["title"] for p in sheet["pages"]][:2], ["pose 01", "pose 02"])
        # a shot is a folder: the clip named like it first, the low-data
        # preview attached (not a shot of its own), variants after, stills apart
        shot = by_title["walk test"]
        self.assertEqual([p["title"] for p in shot["pages"]], ["walk test", "walk test alt"])
        self.assertIn("preview", shot["pages"][0])
        self.assertEqual(len(shot["stills"]), 2)
        self.assertEqual(len([i for i in doc["items"] if i["kind"] == "shot"]), 3)
        self.assertIn("loose sheet", by_title)
        self.assertTrue(all("subject" not in i for i in doc["items"]))

    def test_a_re_render_in_place_is_a_new_revision(self):
        out = self.tmp / "rerender"
        make_placeholder_feed.make(out)
        first = {i["title"]: i for i in json.loads((out / "index.json").read_text())["items"]}
        # same path, same name, different pixels: how the library re-renders
        make_placeholder_feed.sheet(out / "catalogue" / "second-sheet" / "face-b.png", "480x480", 77)
        again = feedlib.build_index(out, generated="2026-12-05T00:00:00Z")
        now = {i["title"]: i for i in again["items"]}
        before, after = first["second sheet"], now["second sheet"]
        self.assertEqual(after["revision"], before["revision"] + 1)
        self.assertEqual(after["pages"][1]["revision"], 2)
        self.assertEqual(after["pages"][0]["revision"], 1)
        self.assertNotEqual(after["pages"][1]["file"]["version"], before["pages"][1]["file"]["version"])
        self.assertNotEqual(after["pages"][1]["thumb"]["path"], before["pages"][1]["thumb"]["path"],
                            "a changed render must not reuse the cached thumbnail's path")
        self.assertNotEqual(after["thumb"]["path"], before["thumb"]["path"])
        untouched = "example sheet"
        self.assertEqual(now[untouched]["revision"], first[untouched]["revision"])
        # and a build with nothing changed changes nothing
        same = feedlib.build_index(out, generated="2026-12-05T00:00:00Z")
        self.assertEqual({i["title"]: i["revision"] for i in same["items"]},
                         {i["title"]: i["revision"] for i in again["items"]})
        self.assertEqual(feedlib.validate_index(again), [])

    def test_report_names_nothing(self):
        out = self.make()
        _, text = run_check(out)
        self.assertNotIn("walk", text)
        self.assertNotIn("example", text)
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
