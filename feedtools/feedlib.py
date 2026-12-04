"""Feed contract helpers (docs/design.md section 2): build `index.json` from a
media tree, validate an index, and test whether an MP4 starts fast.

Standard library only; media probing and thumbnails use ffmpeg/ffprobe.
Nothing here prints item names, titles or paths: callers report counts.
"""

import datetime
import hashlib
import json
import os
import posixpath
import re
import subprocess
from pathlib import Path

VERSION = 1
SHEET_EXT = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".heic": "image/heic"}
SHOT_EXT = {".mp4": "video/mp4", ".mov": "video/quicktime", ".m4v": "video/x-m4v"}
KINDS = {"sheet": ("catalogue", SHEET_EXT), "shot": ("shots", SHOT_EXT)}
REVISION_NAME = re.compile(r"^(?P<stem>.+)-r(?P<rev>[0-9]+)$")
THUMB_EDGE = 480


def iso(ts):
    return datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---- building ------------------------------------------------------------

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
    if dest.exists() and dest.stat().st_mtime >= Path(src).stat().st_mtime:
        return
    subprocess.run(
        ["ffmpeg", "-y", "-v", "error", "-i", str(src), "-frames:v", "1",
         "-vf", f"scale={THUMB_EDGE}:{THUMB_EDGE}:force_original_aspect_ratio=decrease",
         "-q:v", "4", str(dest)],
        check=True,
    )


def scan(root):
    """Group media files into pieces of work: {(kind, dir, stem): {rev: path}}.

    Convention: `<stem>-r<N>.<ext>` is revision N of `<stem>`; a file without
    the suffix is revision 1. The first folder under catalogue/ or shots/ is
    the subject; files directly in them have none. Other files are ignored.
    """
    root = Path(root)
    groups = {}
    for kind, (top, exts) in KINDS.items():
        for dirpath, dirs, files in os.walk(root / top):
            dirs.sort()
            for name in sorted(files):
                stem, ext = os.path.splitext(name)
                if ext.lower() not in exts:
                    continue
                m = REVISION_NAME.match(stem)
                base, rev = (m["stem"], int(m["rev"])) if m else (stem, 1)
                rel_dir = Path(dirpath).relative_to(root / top).as_posix()
                rel_dir = "" if rel_dir == "." else rel_dir
                groups.setdefault((kind, rel_dir, base), {})[rev] = Path(dirpath) / name
    return groups


def build_index(root, keep_revisions=3, generated=None):
    root = Path(root)
    items = []
    for (kind, rel_dir, base), revs in scan(root).items():
        top, exts = KINDS[kind]
        item_id = hashlib.sha256(f"{top}/{rel_dir}/{base}".encode()).hexdigest()[:16]
        numbers = sorted(revs, reverse=True)[:max(keep_revisions, 1)]
        entries = []
        for n in numbers:
            src = revs[n]
            info = probe(src)
            thumb_rel = f"thumbs/{item_id}-r{n}.jpg"
            make_thumb(src, root / thumb_rel)
            tprobe = probe(root / thumb_rel)
            entries.append({
                "revision": n,
                "created": iso(src.stat().st_mtime),
                "file": {
                    "path": src.relative_to(root).as_posix(),
                    "type": exts[src.suffix.lower()],
                    "bytes": src.stat().st_size,
                    "width": info["width"], "height": info["height"],
                },
                "thumb": {"path": thumb_rel, "width": tprobe["width"], "height": tprobe["height"]},
                "_clip": {"duration": info["duration"], "fps": info["fps"]},
            })
        current, previous = entries[0], entries[1:]
        item = {
            "id": item_id,
            "kind": kind,
            "title": base.replace("_", " ").replace("-", " ").strip() or base,
            "tags": [],
            "created": current["created"],
            "revision": current["revision"],
            "file": current["file"],
            "thumb": current["thumb"],
            "clip": current["_clip"] if kind == "shot" else None,
            "captions": None,
            "previous": [{k: v for k, v in p.items() if k != "_clip"} for p in previous],
        }
        if rel_dir:
            item["subject"] = rel_dir.split("/")[0].replace("_", " ").replace("-", " ")
        items.append(item)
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


# ---- validating ----------------------------------------------------------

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


def _check_file(errs, where, f, need_dims=True):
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


def validate_index(doc):
    """Contract problems as strings naming only positions and fields, never
    values, so a report about a private feed is safe to paste."""
    errs = []
    if not isinstance(doc, dict):
        return ["index: not a JSON object"]
    if doc.get("version") != VERSION:
        errs.append(f"version: expected {VERSION}")
    if not isinstance(doc.get("generated"), str) or not ISO_UTC.match(doc["generated"]):
        errs.append("generated: not an ISO 8601 UTC time")
    items = doc.get("items")
    if not isinstance(items, list):
        return errs + ["items: not a list"]
    seen = set()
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
        elif it["id"] in seen:
            errs.append(f"{w}.id: duplicate")
        else:
            seen.add(it["id"])
        if not isinstance(it.get("title"), str) or not it["title"]:
            errs.append(f"{w}.title: missing")
        for opt in ("subject", "captions"):
            if it.get(opt) is not None and not isinstance(it[opt], str):
                errs.append(f"{w}.{opt}: not a string")
        if it.get("tags") is not None and not (
            isinstance(it["tags"], list) and all(isinstance(t, str) for t in it["tags"])
        ):
            errs.append(f"{w}.tags: not a list of strings")
        if not isinstance(it.get("created"), str) or not ISO_UTC.match(it["created"]):
            errs.append(f"{w}.created: not an ISO 8601 UTC time")
        if not _is_int(it.get("revision")) or it["revision"] < 1:
            errs.append(f"{w}.revision: not a positive integer")
        _check_file(errs, f"{w}.file", it.get("file"))
        _check_thumb(errs, f"{w}.thumb", it.get("thumb"))
        clip = it.get("clip")
        if kind == "shot":
            if not isinstance(clip, dict) or not _is_num(clip.get("duration")) or clip["duration"] <= 0:
                errs.append(f"{w}.clip.duration: missing for a shot")
            elif clip.get("fps") is not None and (not _is_num(clip["fps"]) or clip["fps"] <= 0):
                errs.append(f"{w}.clip.fps: not a positive number")
        elif clip is not None:
            errs.append(f"{w}.clip: only shots have a clip")
        if it.get("captions") is not None:
            why = path_problem(it["captions"])
            if why:
                errs.append(f"{w}.captions: {why}")
        prev = it.get("previous") or []
        if not isinstance(prev, list):
            errs.append(f"{w}.previous: not a list")
            continue
        last = it.get("revision") if _is_int(it.get("revision")) else None
        for j, p in enumerate(prev):
            pw = f"{w}.previous[{j}]"
            if not isinstance(p, dict):
                errs.append(f"{pw}: not an object")
                continue
            if not _is_int(p.get("revision")) or p["revision"] < 1:
                errs.append(f"{pw}.revision: not a positive integer")
            elif last is not None and p["revision"] >= last:
                errs.append(f"{pw}.revision: not older than the one before (newest first)")
            else:
                last = p["revision"]
            if not isinstance(p.get("created"), str) or not ISO_UTC.match(p["created"]):
                errs.append(f"{pw}.created: not an ISO 8601 UTC time")
            _check_file(errs, f"{pw}.file", p.get("file"))
            _check_thumb(errs, f"{pw}.thumb", p.get("thumb"))
    return errs


def all_refs(doc):
    """Every (kind_of_ref, file/thumb dict, item kind) the index points at."""
    for it in doc.get("items", []):
        if it.get("kind") not in KINDS:
            continue
        entries = [it] + list(it.get("previous") or [])
        for e in entries:
            yield "file", e["file"], it["kind"]
            yield "thumb", e["thumb"], it["kind"]
        if it.get("captions"):
            yield "captions", {"path": it["captions"]}, it["kind"]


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
