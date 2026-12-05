"""Feed contract helpers (docs/design.md section 2, contract version 2):
build `index.json` from a media tree, validate an index, and test whether an
MP4 starts fast.

Standard library only; media probing and thumbnails use ffmpeg/ffprobe.
Nothing here prints item names, titles or paths: callers report counts.

Conventions read from the library (see docs/feed-setup.md):
- catalogue/: each first-level folder is one sheet; its image files are the
  pages. `before/<name>` next to a page is that page's previous render.
- shots/: each first-level folder is one shot; the clip named like the folder
  is the shot, `<name>_preview` clips are the low-data version of `<name>`,
  other clips are variants, images are stills.
- A file directly in catalogue/ or shots/ is an item of its own.
- Re-renders overwrite files in place, so revisions come from a state file
  (`index-state.json`, next to index.json) that remembers each file's content
  hash and counts a revision whenever it changes.
"""

import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

VERSION = 2
STATE_NAME = "index-state.json"
IMAGE_EXT = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".heic": "image/heic"}
VIDEO_EXT = {".mp4": "video/mp4", ".mov": "video/quicktime", ".m4v": "video/x-m4v"}
KINDS = ("sheet", "shot")
THUMB_EDGE = 480
PREVIEW_SUFFIX = re.compile(r"[_-]preview$", re.I)
BEFORE = "before"


def iso(ts):
    return datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def pretty(stem):
    return re.sub(r"[_-]+", " ", stem).strip() or stem


def norm(text):
    return re.sub(r"[^a-z0-9]", "", text.lower())


def natural(path):
    return [int(t) if t.isdigit() else t.lower() for t in re.split(r"(\d+)", str(path))]


def short_hash(*parts):
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()[:16]


# ---- probing and thumbnails ------------------------------------------------

def probe(path):
    """width, height, duration, fps of the first video/image stream (ffprobe)."""
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0",
         "-show_entries", "stream=width,height,r_frame_rate:format=duration",
         "-of", "json", str(path)],
        check=True, capture_output=True, text=True,
    ).stdout
    doc = json.loads(out)
    stream = doc["streams"][0]
    num, _, den = stream.get("r_frame_rate", "0/1").partition("/")
    fps = float(num) / float(den or 1) if float(den or 1) else 0.0
    duration = doc.get("format", {}).get("duration")
    return {
        "width": int(stream["width"]),
        "height": int(stream["height"]),
        "fps": round(fps, 3),
        "duration": round(float(duration), 3) if duration else None,
    }


def make_thumb(src, dest):
    """A JPEG about THUMB_EDGE px on the long edge (first frame of a clip)."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        return
    subprocess.run(
        ["ffmpeg", "-y", "-v", "error", "-i", str(src), "-frames:v", "1",
         "-vf", f"scale={THUMB_EDGE}:{THUMB_EDGE}:force_original_aspect_ratio=decrease",
         "-q:v", "4", str(dest)],
        check=True,
    )


def make_contact(thumbs, dest):
    """A contact sheet of up to four thumbnails: side by side for two or three,
    a 2 x 2 grid for four or more."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        return
    cell = THUMB_EDGE // 2
    n = 2 if len(thumbs) < 4 else 4
    cells = ";".join(
        f"[{i}]scale={cell}:{cell}:force_original_aspect_ratio=decrease,"
        f"pad={cell}:{cell}:(ow-iw)/2:(oh-ih)/2[c{i}]" for i in range(n))
    labels = "".join(f"[c{i}]" for i in range(n))
    stack = (f"{labels}hstack=inputs=2" if n == 2
             else f"{labels}xstack=inputs=4:layout=0_0|{cell}_0|0_{cell}|{cell}_{cell}")
    cmd = ["ffmpeg", "-y", "-v", "error"]
    for t in thumbs[:n]:
        cmd += ["-i", str(t)]
    cmd += ["-filter_complex", f"{cells};{stack}", "-frames:v", "1", "-q:v", "4", str(dest)]
    subprocess.run(cmd, check=True)


# ---- state: what changed since the last build ------------------------------

class State:
    """Per-file content hash and revision, per-item revision, kept next to
    index.json so a re-render that overwrites a file still counts as new."""

    def __init__(self, root):
        self.path = Path(root) / STATE_NAME
        try:
            doc = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            doc = {}
        self.files = doc.get("files", {})
        self.items = doc.get("items", {})
        self.seen_files = set()

    def file(self, rel, path):
        """The state entry for a file, updated for what is on disk now."""
        st = os.stat(path)
        sig = [st.st_size, st.st_mtime_ns]
        entry = self.files.get(rel)
        if entry and entry.get("sig") == sig:
            pass
        else:
            digest = hashlib.sha256()
            with open(path, "rb") as fh:
                for block in iter(lambda: fh.read(1 << 20), b""):
                    digest.update(block)
            h = digest.hexdigest()
            if entry is None:
                entry = {"revision": 1}
            elif entry.get("hash") != h:
                entry["revision"] = entry.get("revision", 1) + 1
                entry.pop("probe", None)
            entry.update(hash=h, sig=sig)
            self.files[rel] = entry
        if "probe" not in entry:
            entry["probe"] = probe(path)
        self.seen_files.add(rel)
        return entry

    def item_revision(self, item_id, total):
        """1 for a new item, then one more each time the sum of its pages'
        revisions changes (a re-render, a new page, a removed page)."""
        entry = self.items.get(item_id)
        if entry is None:
            entry = {"revision": 1, "sum": total}
        elif entry["sum"] != total:
            entry = {"revision": entry["revision"] + 1, "sum": total}
        self.items[item_id] = entry
        return entry["revision"]

    def save(self, live_items):
        doc = {
            "version": 1,
            "files": {k: v for k, v in self.files.items() if k in self.seen_files},
            "items": {k: v for k, v in self.items.items() if k in live_items},
        }
        tmp = self.path.with_name(self.path.name + ".tmp")
        tmp.write_text(json.dumps(doc, indent=1, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(tmp, self.path)


# ---- building --------------------------------------------------------------

def list_media(folder, exts):
    """Media files under a folder, in natural order, skipping `before/` folders."""
    found = []
    for dirpath, dirs, files in os.walk(folder):
        dirs[:] = sorted((d for d in dirs if d.lower() != BEFORE), key=natural)
        for name in sorted(files, key=natural):
            if os.path.splitext(name)[1].lower() in exts:
                found.append(Path(dirpath) / name)
    return found


class Builder:
    def __init__(self, root):
        self.root = Path(root)
        self.state = State(root)
        self.thumbs = set()

    def rel(self, path):
        return Path(path).relative_to(self.root).as_posix()

    def file_object(self, path, entry, exts):
        p = entry["probe"]
        return {
            "path": self.rel(path),
            "type": exts[Path(path).suffix.lower()],
            "bytes": Path(path).stat().st_size,
            "width": p["width"], "height": p["height"],
            "version": entry["hash"][:12],
        }

    def thumb_object(self, src, entry, tag=""):
        rel = f"thumbs/{short_hash(self.rel(src))}-{tag}{entry['hash'][:8]}.jpg"
        make_thumb(src, self.root / rel)
        self.thumbs.add(rel)
        t = probe(self.root / rel)
        return {"path": rel, "width": t["width"], "height": t["height"]}

    def page(self, path, exts):
        entry = self.state.file(self.rel(path), path)
        before = path.parent / BEFORE / path.name
        previous = []
        revision = entry["revision"]
        if before.is_file():
            old = self.state.file(self.rel(before), before)
            revision += 1
            previous = [{
                "revision": revision - 1,
                "created": iso(before.stat().st_mtime),
                "file": self.file_object(before, old, exts),
                "thumb": self.thumb_object(before, old, "before-"),
            }]
        page = {
            "id": short_hash(self.rel(path)),
            "title": pretty(path.stem),
            "created": iso(path.stat().st_mtime),
            "revision": revision,
            "file": self.file_object(path, entry, exts),
            "thumb": self.thumb_object(path, entry),
            "previous": previous,
        }
        if exts is VIDEO_EXT:
            page["clip"] = {"duration": entry["probe"]["duration"], "fps": entry["probe"]["fps"]}
        return page

    def preview(self, path):
        entry = self.state.file(self.rel(path), path)
        return {
            "file": self.file_object(path, entry, VIDEO_EXT),
            "clip": {"duration": entry["probe"]["duration"], "fps": entry["probe"]["fps"]},
        }

    def item(self, kind, key, title, pages, stills=()):
        item_id = short_hash(kind, key)
        total = sum(p["revision"] for p in pages)
        if len(pages) == 1 or kind == "shot":
            cover = pages[0]["thumb"]
        else:
            first = pages[:4]
            tag = short_hash(*[p["thumb"]["path"] for p in first])
            rel = f"thumbs/{item_id}-cover-{tag}.jpg"
            make_contact([self.root / p["thumb"]["path"] for p in first], self.root / rel)
            self.thumbs.add(rel)
            t = probe(self.root / rel)
            cover = {"path": rel, "width": t["width"], "height": t["height"]}
        item = {
            "id": item_id, "kind": kind, "title": title, "tags": [],
            "created": max(p["created"] for p in pages),
            "revision": self.state.item_revision(item_id, total),
            "thumb": cover,
            "pages": pages,
        }
        if stills:
            item["stills"] = list(stills)
        return item

    def sheets(self):
        top = self.root / "catalogue"
        if not top.is_dir():
            return
        for entry in sorted(top.iterdir(), key=natural):
            if entry.is_dir() and entry.name.lower() != BEFORE:
                files = list_media(entry, IMAGE_EXT)
                if files:
                    yield self.item("sheet", f"catalogue/{entry.name}", pretty(entry.name),
                                    [self.page(f, IMAGE_EXT) for f in files])
            elif entry.suffix.lower() in IMAGE_EXT:
                yield self.item("sheet", f"catalogue/{entry.name}", pretty(entry.stem),
                                [self.page(entry, IMAGE_EXT)])

    def shot_folder(self, folder):
        clips = list_media(folder, VIDEO_EXT)
        finals = [c for c in clips if not PREVIEW_SUFFIX.search(c.stem)]
        previews = {c.stem: c for c in clips if PREVIEW_SUFFIX.search(c.stem)}
        if not finals:
            finals = clips
            previews = {}
        if not finals:
            return None
        finals.sort(key=lambda c: (norm(c.stem) != norm(folder.name), natural(c)))
        pages = []
        for clip in finals:
            page = self.page(clip, VIDEO_EXT)
            low = next((p for stem, p in previews.items()
                        if PREVIEW_SUFFIX.sub("", stem).lower() == clip.stem.lower()), None)
            if low is not None:
                page["preview"] = self.preview(low)
            pages.append(page)
        stills = [self.page(f, IMAGE_EXT) for f in list_media(folder, IMAGE_EXT)]
        return self.item("shot", f"shots/{folder.name}", pretty(folder.name), pages, stills)

    def shots(self):
        top = self.root / "shots"
        if not top.is_dir():
            return
        for entry in sorted(top.iterdir(), key=natural):
            if entry.is_dir() and entry.name.lower() != BEFORE:
                item = self.shot_folder(entry)
                if item:
                    yield item
            elif entry.suffix.lower() in VIDEO_EXT and not PREVIEW_SUFFIX.search(entry.stem):
                yield self.item("shot", f"shots/{entry.name}", pretty(entry.stem),
                                [self.page(entry, VIDEO_EXT)])

    def drop_unused_thumbs(self):
        folder = self.root / "thumbs"
        if folder.is_dir():
            for f in folder.glob("*.jpg"):
                if f.relative_to(self.root).as_posix() not in self.thumbs:
                    f.unlink()


def build_index(root, generated=None):
    """Scans the tree, writes thumbs/ and the state file, returns the index."""
    builder = Builder(root)
    items = list(builder.sheets()) + list(builder.shots())
    builder.state.save({i["id"] for i in items})
    builder.drop_unused_thumbs()
    items.sort(key=lambda i: (i["created"], i["id"]), reverse=True)
    return {
        "version": VERSION,
        "generated": generated or iso(datetime.datetime.now().timestamp()),
        "items": items,
    }


def write_index(root, index):
    root = Path(root)
    tmp = root / "index.json.tmp"
    tmp.write_text(json.dumps(index, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.replace(tmp, root / "index.json")


# ---- validating ------------------------------------------------------------

ISO_UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$")


def _is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def _is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def path_problem(p):
    if not isinstance(p, str) or not p:
        return "not a non-empty string"
    if p.startswith("/") or "\\" in p or re.match(r"^[A-Za-z][A-Za-z0-9+.-]*:", p):
        return "not a relative path"
    if any(seg in ("", ".", "..") for seg in p.split("/")):
        return "has an empty, '.' or '..' segment"
    return None


def _check_time(errs, where, v):
    if not isinstance(v, str) or not ISO_UTC.match(v):
        errs.append(f"{where}: not an ISO 8601 UTC time")


def _check_file(errs, where, f):
    if not isinstance(f, dict):
        errs.append(f"{where}: missing or not an object")
        return
    why = path_problem(f.get("path"))
    if why:
        errs.append(f"{where}.path: {why}")
    if not isinstance(f.get("type"), str):
        errs.append(f"{where}.type: missing")
    if not _is_int(f.get("bytes")) or f["bytes"] < 0:
        errs.append(f"{where}.bytes: not a non-negative integer")
    for dim in ("width", "height"):
        if not _is_int(f.get(dim)) or f[dim] <= 0:
            errs.append(f"{where}.{dim}: not a positive integer")
    if f.get("version") is not None and not isinstance(f["version"], str):
        errs.append(f"{where}.version: not a string")


def _check_thumb(errs, where, t):
    if not isinstance(t, dict):
        errs.append(f"{where}: missing or not an object")
        return
    why = path_problem(t.get("path"))
    if why:
        errs.append(f"{where}.path: {why}")
    for dim in ("width", "height"):
        if not _is_int(t.get(dim)) or t[dim] <= 0:
            errs.append(f"{where}.{dim}: not a positive integer")


def _check_clip(errs, where, clip, required):
    if clip is None:
        if required:
            errs.append(f"{where}: missing for a clip")
        return
    if not isinstance(clip, dict) or not _is_num(clip.get("duration")) or clip["duration"] <= 0:
        errs.append(f"{where}.duration: not a positive number")
    elif clip.get("fps") is not None and (not _is_num(clip["fps"]) or clip["fps"] <= 0):
        errs.append(f"{where}.fps: not a positive number")


def _check_page(errs, where, page, is_clip, seen_ids):
    if not isinstance(page, dict):
        errs.append(f"{where}: not an object")
        return
    pid = page.get("id")
    if not isinstance(pid, str) or not pid:
        errs.append(f"{where}.id: missing")
    elif pid in seen_ids:
        errs.append(f"{where}.id: duplicate")
    else:
        seen_ids.add(pid)
    if not isinstance(page.get("title"), str) or not page["title"]:
        errs.append(f"{where}.title: missing")
    _check_time(errs, f"{where}.created", page.get("created"))
    if not _is_int(page.get("revision")) or page["revision"] < 1:
        errs.append(f"{where}.revision: not a positive integer")
    _check_file(errs, f"{where}.file", page.get("file"))
    _check_thumb(errs, f"{where}.thumb", page.get("thumb"))
    _check_clip(errs, f"{where}.clip", page.get("clip"), is_clip)
    if not is_clip and page.get("clip") is not None:
        errs.append(f"{where}.clip: only clips have one")
    low = page.get("preview")
    if low is not None:
        if not is_clip or not isinstance(low, dict):
            errs.append(f"{where}.preview: only clips have a low-data version")
        else:
            _check_file(errs, f"{where}.preview.file", low.get("file"))
            _check_clip(errs, f"{where}.preview.clip", low.get("clip"), False)
    prev = page.get("previous") or []
    if not isinstance(prev, list):
        errs.append(f"{where}.previous: not a list")
        return
    last = page.get("revision") if _is_int(page.get("revision")) else None
    for j, p in enumerate(prev):
        pw = f"{where}.previous[{j}]"
        if not isinstance(p, dict):
            errs.append(f"{pw}: not an object")
            continue
        if not _is_int(p.get("revision")) or p["revision"] < 1:
            errs.append(f"{pw}.revision: not a positive integer")
        elif last is not None and p["revision"] >= last:
            errs.append(f"{pw}.revision: not older than the one before (newest first)")
        else:
            last = p["revision"]
        _check_time(errs, f"{pw}.created", p.get("created"))
        _check_file(errs, f"{pw}.file", p.get("file"))
        _check_thumb(errs, f"{pw}.thumb", p.get("thumb"))


def validate_index(doc):
    """Contract problems as strings naming only positions and fields, never
    values, so a report about a private feed is safe to paste."""
    errs = []
    if not isinstance(doc, dict):
        return ["index: not a JSON object"]
    if doc.get("version") != VERSION:
        errs.append(f"version: expected {VERSION}")
    _check_time(errs, "generated", doc.get("generated"))
    items = doc.get("items")
    if not isinstance(items, list):
        return errs + ["items: not a list"]
    seen_items, seen_pages = set(), set()
    for i, it in enumerate(items):
        w = f"items[{i}]"
        if not isinstance(it, dict):
            errs.append(f"{w}: not an object")
            continue
        kind = it.get("kind")
        if kind not in KINDS:
            continue  # unknown kinds are skipped by the app, not an error
        if not isinstance(it.get("id"), str) or not it["id"]:
            errs.append(f"{w}.id: missing")
        elif it["id"] in seen_items:
            errs.append(f"{w}.id: duplicate")
        else:
            seen_items.add(it["id"])
        if not isinstance(it.get("title"), str) or not it["title"]:
            errs.append(f"{w}.title: missing")
        if it.get("subject") is not None and not isinstance(it["subject"], str):
            errs.append(f"{w}.subject: not a string")
        if it.get("tags") is not None and not (
            isinstance(it["tags"], list) and all(isinstance(t, str) for t in it["tags"])
        ):
            errs.append(f"{w}.tags: not a list of strings")
        _check_time(errs, f"{w}.created", it.get("created"))
        if not _is_int(it.get("revision")) or it["revision"] < 1:
            errs.append(f"{w}.revision: not a positive integer")
        _check_thumb(errs, f"{w}.thumb", it.get("thumb"))
        pages = it.get("pages")
        if not isinstance(pages, list) or not pages:
            errs.append(f"{w}.pages: not a non-empty list")
            pages = []
        for j, page in enumerate(pages):
            _check_page(errs, f"{w}.pages[{j}]", page, kind == "shot", seen_pages)
        stills = it.get("stills") or []
        if stills and kind != "shot":
            errs.append(f"{w}.stills: only shots have stills")
        if not isinstance(stills, list):
            errs.append(f"{w}.stills: not a list")
            stills = []
        for j, page in enumerate(stills):
            _check_page(errs, f"{w}.stills[{j}]", page, False, seen_pages)
    return errs


def all_refs(doc):
    """Every (what, file-or-thumb dict, is_video) the index points at."""
    for it in doc.get("items", []):
        if it.get("kind") not in KINDS:
            continue
        yield "thumb", it["thumb"], False
        for group, video in (("pages", it["kind"] == "shot"), ("stills", False)):
            for page in it.get(group) or []:
                for entry in [page] + list(page.get("previous") or []):
                    yield "file", entry["file"], video
                    yield "thumb", entry["thumb"], False
                if page.get("preview"):
                    yield "file", page["preview"]["file"], True


# ---- fast start ----------------------------------------------------------

def faststart(read_at):
    """True if the `moov` atom precedes `mdat` (an MP4/MOV can start playing
    from a range read), False if not, None if it could not be told.
    `read_at(offset, n)` returns up to n bytes at offset."""
    off = 0
    for _ in range(64):
        head = read_at(off, 16)
        if len(head) < 8:
            return None
        size = int.from_bytes(head[:4], "big")
        kind = head[4:8]
        if size == 1:
            if len(head) < 16:
                return None
            size = int.from_bytes(head[8:16], "big")
        if kind == b"moov":
            return True
        if kind == b"mdat":
            return False
        if size < 8:
            return None
        off += size
    return None


def file_faststart(path):
    with open(path, "rb") as fh:
        def read_at(off, n):
            fh.seek(off)
            return fh.read(n)
        return faststart(read_at)
