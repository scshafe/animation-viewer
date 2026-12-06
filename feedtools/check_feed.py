#!/usr/bin/env python3
"""Check a feed against the contract in docs/design.md section 2.

    python3 feedtools/check_feed.py <feed directory | feed URL>

Prints pass/fail lines and counts only: no titles, names or paths, so the
output is safe to paste into a PR or issue. Exit 0 if every check passes.
For a URL it also checks what the phone relies on: HTTP 200s, ETag or
Last-Modified, Range answered with 206, and fast-start clips. The URL is
used to fetch and is never printed.
"""

import json
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feedlib  # noqa: E402

results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(f"{'ok  ' if ok else 'FAIL'} {name}" + (f" ({detail})" if detail else ""))
    return ok


class DirFeed:
    def __init__(self, root):
        self.root = Path(root)

    def index_bytes(self):
        return (self.root / "index.json").read_bytes()

    def exists_size(self, rel):
        p = self.root / rel
        return (p.stat().st_size, True) if p.is_file() else (None, False)

    def read(self, rel):
        try:
            return (self.root / rel).read_bytes()
        except OSError:
            return None

    def faststart(self, rel):
        try:
            return feedlib.file_faststart(self.root / rel)
        except OSError:
            return None

    def http_checks(self, doc):
        pass


class UrlFeed:
    def __init__(self, base):
        self.base = base if base.endswith("/") else base + "/"

    def url(self, rel):
        return self.base + urllib.parse.quote(rel, safe="/")

    def req(self, rel, method="GET", headers=None):
        r = urllib.request.Request(self.url(rel), method=method, headers=headers or {})
        try:
            with urllib.request.urlopen(r, timeout=15) as resp:
                return resp.status, dict(resp.headers), (resp.read() if method == "GET" else b"")
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers), b""
        except (urllib.error.URLError, TimeoutError, OSError):
            return None, {}, b""

    def index_bytes(self):
        status, _, body = self.req("index.json")
        if status != 200:
            raise OSError("index.json not served with 200")
        return body

    def read(self, rel):
        status, _, body = self.req(rel)
        return body if status == 200 else None

    def exists_size(self, rel):
        status, headers, _ = self.req(rel, "HEAD")
        length = headers.get("Content-Length")
        return (int(length) if length and length.isdigit() else None), status == 200

    def faststart(self, rel):
        def read_at(off, n):
            status, _, body = self.req(rel, "GET", {"Range": f"bytes={off}-{off + n - 1}"})
            return body[:n] if status == 206 else b""
        return feedlib.faststart(read_at)

    def http_checks(self, doc):
        status, headers, _ = self.req("index.json", "HEAD")
        check("index.json has ETag or Last-Modified",
              "ETag" in headers or "Last-Modified" in headers)
        items = [i for i in doc.get("items", []) if i.get("kind") in feedlib.KINDS]
        sample_model = next((m for i in doc.get("items", []) if i.get("kind") == feedlib.MODEL_KIND
                             for m in i.get("models") or []), None)
        if sample_model:
            status, headers, _ = self.req(sample_model["file"]["path"], "HEAD")
            check("model files have ETag or Last-Modified", status == 200 and
                  ("ETag" in headers or "Last-Modified" in headers))
            check("model files are served with a USDZ or binary type",
                  headers.get("Content-Type", "").split(";")[0].strip() in (
                      "model/vnd.usdz+zip", "application/octet-stream", "application/zip"),
                  headers.get("Content-Type", "").split(";")[0] if status == 200 else "")
        for kind in ("sheet", "shot"):
            sample = next((i for i in items if i["kind"] == kind), None)
            if sample is None:
                continue
            status, headers, body = self.req(sample["pages"][0]["file"]["path"], "GET", {"Range": "bytes=0-15"})
            check(f"{kind} files answer Range with 206",
                  status == 206 and "Content-Range" in headers and len(body) == 16)
        if items:
            status, headers, _ = self.req(items[0]["thumb"]["path"], "HEAD")
            check("thumbnails have ETag or Last-Modified",
                  "ETag" in headers or "Last-Modified" in headers)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1:
        print(__doc__)
        return 2
    target = argv[0]
    feed = UrlFeed(target) if target.startswith(("http://", "https://")) else DirFeed(target)
    try:
        doc = json.loads(feed.index_bytes())
    except (OSError, ValueError):
        check("index.json is served and is JSON", False)
        return 1
    check("index.json is served and is JSON", True)
    problems = feedlib.validate_index(doc)
    check("index.json follows the contract", not problems, f"{len(problems)} problems" if problems else "")
    for p in problems[:20]:
        print("     " + p)
    if problems:
        return 1
    items = [i for i in doc["items"] if i["kind"] in feedlib.KINDS]
    models = [i for i in doc["items"] if i["kind"] == feedlib.MODEL_KIND and doc["version"] == 3]
    sheets = sum(1 for i in items if i["kind"] == "sheet")
    pages = sum(len(i["pages"]) + len(i.get("stills") or []) for i in items)
    previous = sum(len(p.get("previous") or []) for i in items for p in i["pages"] + (i.get("stills") or []))
    print(f"info {sheets} sheets (not shown by the app), {len(items) - sheets} shots, {pages} pages, "
          f"{previous} previous renders")
    if doc["version"] == 3:
        files = [m for i in models for m in i["models"]]
        motions = sum(len(m.get("motions") or []) for m in files)
        sets = sum(1 for i in models if len(i["models"]) > 1)
        empty = sum(1 for i in models if not i["models"])
        print(f"info {len(models)} model items ({sets} sets, {empty} without a model yet), "
              f"{len(files)} models, {motions} motions")

    refs = list(feedlib.all_refs(doc))
    missing = mismatched = 0
    for what, ref, _video in refs:
        size, ok = feed.exists_size(ref["path"])
        if not ok:
            missing += 1
        elif what == "file" and size is not None and size != ref.get("bytes", size):
            mismatched += 1
    check("every listed file and thumbnail exists", missing == 0, f"{missing} missing of {len(refs)}" if missing else "")
    check("listed sizes match the files", mismatched == 0, f"{mismatched} differ" if mismatched else "")

    bad_usdz = 0
    model_refs = [r for w, r, _ in refs if w == "model"]
    unreadable = 0
    total = 0
    for ref in model_refs:
        data = feed.read(ref["path"])
        if data is None:
            unreadable += 1
            continue
        total += len(data)
        if feedlib.usdz_problem(data):
            bad_usdz += 1
    if model_refs:
        check("every model file is a valid USDZ (stored zip, 64-byte aligned, USD layer first)",
              bad_usdz == 0 and unreadable == 0,
              f"{bad_usdz} invalid, {unreadable} unreadable of {len(model_refs)}"
              if (bad_usdz or unreadable) else "")
        print(f"info model files total {total / 1e6:.1f} MB, largest "
              f"{max(r.get('bytes', 0) for r in model_refs) / 1e6:.1f} MB")
        missing_look = sum(1 for i in models for m in i["models"]
                           if not (m.get("look") or i.get("look")))
        no_poster = sum(1 for i in models for m in i["models"] if not m.get("thumb"))
        no_motion_time = sum(1 for i in models for m in i["models"] for mo in m.get("motions") or []
                             if not mo.get("duration"))
        if missing_look:
            print(f"warn {missing_look} models have no sidecar (shown as the file is)")
        if no_poster:
            print(f"warn {no_poster} models have no poster (a flat tile is shown)")
        if no_motion_time:
            print(f"warn {no_motion_time} motions have no duration (the player reads it from the file)")

    slow = 0
    shots = [r for w, r, video in refs if w == "file" and video]
    for ref in shots:
        if feed.faststart(ref["path"]) is not True:
            slow += 1
    check("every clip is fast-start (moov before mdat)", slow == 0, f"{slow} of {len(shots)} are not" if slow else "")
    feed.http_checks(doc)
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
