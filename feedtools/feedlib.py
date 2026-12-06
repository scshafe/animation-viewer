"""Feed contract helpers (docs/design.md section 2 and docs/design-3d.md part 7,
contract version 3, which reads as version 2 plus `model` items):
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
- models/: see docs/feed-setup.md. A `.usdz` is a model; `<model>_<motion>.usdz`
  beside it is one of its motions; a folder is an item and a set when it holds
  several models (loose or one subfolder each); `<model>.png` is the poster;
  `look.json` is the sidecar; `item.json` gives a title, subject and tags.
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
import struct
import subprocess
import zipfile
from pathlib import Path

VERSION = 3
READ_VERSIONS = (2, 3)
STATE_NAME = "index-state.json"
IMAGE_EXT = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".heic": "image/heic"}
VIDEO_EXT = {".mp4": "video/mp4", ".mov": "video/quicktime", ".m4v": "video/x-m4v"}
KINDS = ("sheet", "shot")
MODEL_KIND = "model"
MODEL_EXT = {".usdz": "model/vnd.usdz+zip"}
JSON_TYPE = "application/json"
MOTION_SPLIT = re.compile(r"[_-]")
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



# ---- USDZ ------------------------------------------------------------------

def _first_layer(path):
    try:
        with zipfile.ZipFile(path) as z:
            first = z.infolist()[0]
            if first.filename.lower().endswith(".usda"):
                return z.read(first)[:200_000].decode("utf-8", "replace")
    except (OSError, zipfile.BadZipFile, IndexError):
        pass
    return ""


def usd_timing(path):
    """duration and fps from a USD text layer (.usda) inside the USDZ, when
    the first layer is text; {} for a binary layer (the sidecar then says)."""
    text = _first_layer(path)
    def number(name):
        m = re.search(rf"\b{name}\s*=\s*([0-9.eE+-]+)", text)
        return float(m.group(1)) if m else None
    start, end = number("startTimeCode"), number("endTimeCode")
    fps = number("timeCodesPerSecond") or number("framesPerSecond")
    if start is None or end is None or not fps or end <= start:
        return {}
    return {"duration": (end - start) / fps, "fps": fps}


def usdz_problem(data):
    """Why bytes are not a valid USDZ, or None: a zip whose entries are stored
    (not compressed), with data starting on a 64-byte boundary, and a USD layer
    first."""
    import io
    try:
        z = zipfile.ZipFile(io.BytesIO(data))
        infos = z.infolist()
    except (zipfile.BadZipFile, ValueError):
        return "not a zip file"
    if not infos:
        return "empty"
    if not infos[0].filename.lower().endswith((".usd", ".usda", ".usdc")):
        return "first entry is not a USD layer"
    for info in infos:
        if info.compress_type != zipfile.ZIP_STORED:
            return "an entry is compressed"
        header = data[info.header_offset:info.header_offset + 30]
        if len(header) < 30 or header[:4] != b"PK\x03\x04":
            return "unreadable entry header"
        name_len, extra_len = struct.unpack("<HH", header[26:30])
        if (info.header_offset + 30 + name_len + extra_len) % 64:
            return "an entry's data is not on a 64-byte boundary"
    return None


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

    def file(self, rel, path, probing=True):
        """The state entry for a file, updated for what is on disk now.
        `probing` is False for files ffprobe cannot read (models, JSON)."""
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
        if probing and "probe" not in entry:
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


    # ---- models ----------------------------------------------------------

    def plain_file_object(self, path, entry, mime):
        return {"path": self.rel(path), "type": mime, "bytes": Path(path).stat().st_size,
                "version": entry["hash"][:12]}

    def model_file(self, path):
        entry = self.state.file(self.rel(path), path, probing=False)
        return self.plain_file_object(path, entry, MODEL_EXT[path.suffix.lower()]), entry["revision"]

    def json_file(self, path):
        if path is None or not path.is_file():
            return None, 0
        entry = self.state.file(self.rel(path), path, probing=False)
        return self.plain_file_object(path, entry, JSON_TYPE), entry["revision"]

    @staticmethod
    def read_json(path):
        try:
            doc = json.loads(Path(path).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}
        return doc if isinstance(doc, dict) else {}

    @staticmethod
    def split_models(files):
        """(rest file, [motion files]) pairs for the .usdz files of one
        folder: a file whose name continues another's with `_` or `-` is that
        one's motion."""
        stems = {f: f.stem for f in files}
        owner = {}
        for f in files:
            for g in files:
                if g is not f and len(stems[g]) < len(stems[f]) and \
                        stems[f].lower().startswith(stems[g].lower()) and \
                        MOTION_SPLIT.fullmatch(stems[f][len(stems[g])]):
                    best = owner.get(f)
                    if best is None or len(stems[g]) > len(stems[best]):
                        owner[f] = g
        rests = [f for f in files if f not in owner]
        return [(r, [f for f in files if owner.get(f) == r]) for r in rests]

    def poster_for(self, folder, rest):
        for name in (rest.stem, "poster"):
            for ext in IMAGE_EXT:
                for cand in (folder / (name + ext), folder / (name + ext.upper())):
                    if cand.is_file():
                        return cand
        return None

    def timing(self, folder, rest, motion, look):
        """duration, fps and loops for a motion: `motions.json` or the
        sidecar's `motions` map first, else the USD text if it is readable."""
        key = motion.stem[len(rest.stem) + 1:]
        table = look.get("motions") if isinstance(look.get("motions"), dict) else {}
        own = self.read_json(folder / "motions.json")
        table = {**table, **(own.get("motions") if isinstance(own.get("motions"), dict) else own)}
        given = table.get(key) if isinstance(table.get(key), dict) else {}
        out = {}
        found = usd_timing(motion)
        for field in ("duration", "fps"):
            value = given.get(field, found.get(field))
            if isinstance(value, (int, float)) and not isinstance(value, bool) and value > 0:
                out[field] = round(float(value), 3)
        if isinstance(given.get("loops"), bool):
            out["loops"] = given["loops"]
        return out

    def model_entry(self, folder, rest, motions, item_look_path):
        file_obj, revision = self.model_file(rest)
        revisions = [revision]
        # the model's own sidecar: <model>.json, else the folder's look.json
        # when that is not the item's (a set's option with its own look)
        look_path = None
        for cand in (folder / f"{rest.stem}.json", folder / "look.json"):
            if cand.is_file() and cand != item_look_path:
                look_path = cand
                break
        look_obj, rev = self.json_file(look_path)
        if look_obj:
            revisions.append(rev)
        look_doc = self.read_json(look_path or item_look_path or folder / "look.json")
        out_motions = []
        for motion in sorted(motions, key=natural):
            mfile, mrev = self.model_file(motion)
            revisions.append(mrev)
            title = motion.stem[len(rest.stem) + 1:]
            out_motions.append({"id": short_hash(self.rel(motion)), "title": pretty(title),
                                **self.timing(folder, rest, motion, look_doc), "file": mfile})
        before = folder / BEFORE / rest.name
        previous = []
        if before.is_file():
            old, old_rev = self.model_file(before)
            revisions.append(old_rev + 1)
            previous = [{"revision": revision, "created": iso(before.stat().st_mtime), "file": old}]
            revision += 1
        poster = self.poster_for(folder, rest)
        entry = {
            "id": short_hash(self.rel(rest)), "title": pretty(rest.stem),
            "created": iso(rest.stat().st_mtime), "revision": revision,
            "file": file_obj, "motions": out_motions, "previous": previous,
        }
        if poster is not None:
            pentry = self.state.file(self.rel(poster), poster)
            entry["thumb"] = self.thumb_object(poster, pentry)
            revisions.append(pentry["revision"])
        if look_obj:
            entry["look"] = look_obj
        return entry, sum(revisions)

    def model_item(self, key, title, parts):
        """parts: [(folder, rest, motions)] -> one item (a set when several)."""
        item_id = short_hash("model", key)
        top = self.root / "models" / key.split("/", 1)[1].split("/")[0]
        item_look_path = top / "look.json" if top.is_dir() else None
        look_obj, look_rev = self.json_file(item_look_path)
        models, total = [], look_rev
        for folder, rest, motions in parts:
            entry, rev = self.model_entry(folder, rest, motions, item_look_path)
            models.append(entry)
            total += rev
        meta = self.read_json(top / "item.json") if top.is_dir() else {}
        thumbs = [m["thumb"] for m in models if "thumb" in m]
        item = {
            "id": item_id, "kind": MODEL_KIND,
            "title": meta["title"] if isinstance(meta.get("title"), str) and meta["title"] else title,
            "tags": [t for t in meta.get("tags", []) if isinstance(t, str)]
                    if isinstance(meta.get("tags"), list) else [],
            "created": max(m["created"] for m in models),
            "revision": self.state.item_revision(item_id, total),
            "models": models, "pages": [],
        }
        if isinstance(meta.get("subject"), str) and meta["subject"]:
            item["subject"] = meta["subject"]
        if look_obj:
            item["look"] = look_obj
        if len(thumbs) == 1 or (thumbs and len(models) == 1):
            item["thumb"] = thumbs[0]
        elif thumbs:
            first = thumbs[:4]
            tag = short_hash(*[t["path"] for t in first])
            rel = f"thumbs/{item_id}-cover-{tag}.jpg"
            make_contact([self.root / t["path"] for t in first], self.root / rel)
            self.thumbs.add(rel)
            t = probe(self.root / rel)
            item["thumb"] = {"path": rel, "width": t["width"], "height": t["height"]}
        return item

    def models(self):
        top = self.root / "models"
        if not top.is_dir():
            return
        loose = [f for f in sorted(top.iterdir(), key=natural)
                 if f.is_file() and f.suffix.lower() in MODEL_EXT]
        for rest, motions in self.split_models(loose):
            yield self.model_item(f"models/{rest.name}", pretty(rest.stem), [(top, rest, motions)])
        for entry in sorted(top.iterdir(), key=natural):
            if not entry.is_dir() or entry.name.lower() == BEFORE:
                continue
            parts = []
            here = [f for f in sorted(entry.iterdir(), key=natural)
                    if f.is_file() and f.suffix.lower() in MODEL_EXT]
            parts += [(entry, r, m) for r, m in self.split_models(here)]
            for sub in sorted(entry.iterdir(), key=natural):
                if sub.is_dir() and sub.name.lower() != BEFORE:
                    files = [f for f in sorted(sub.iterdir(), key=natural)
                             if f.is_file() and f.suffix.lower() in MODEL_EXT]
                    parts += [(sub, r, m) for r, m in self.split_models(files)]
            if parts:
                yield self.model_item(f"models/{entry.name}", pretty(entry.name), parts)

    def drop_unused_thumbs(self):
        folder = self.root / "thumbs"
        if folder.is_dir():
            for f in folder.glob("*.jpg"):
                if f.relative_to(self.root).as_posix() not in self.thumbs:
                    f.unlink()


def build_index(root, generated=None, sheets=True):
    """Scans the tree, writes thumbs/ and the state file, returns the index.

    sheets=False leaves catalogue/ alone: the index, the thumbnails and the
    state file then carry only models and shots (the app no longer shows sheets)."""
    builder = Builder(root)
    items = (list(builder.sheets()) if sheets else []) + list(builder.shots()) + list(builder.models())
    builder.state.save({i["id"] for i in items})
    builder.drop_unused_thumbs()
    items.sort(key=lambda i: (i["created"], i["id"]), reverse=True)
    # Version 3 only when there are models, so a feed without them stays
    # readable by an app that has not learned version 3 yet.
    has_models = any(i["kind"] == MODEL_KIND for i in items)
    return {
        "version": VERSION if has_models else 2,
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


def _check_file(errs, where, f, dims=True):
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
    for dim in ("width", "height") if dims else ():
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


def _check_model_item(errs, w, it, seen_items, seen_ids):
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
    if it.get("thumb") is not None:  # no poster is allowed: a flat tile is shown
        _check_thumb(errs, f"{w}.thumb", it["thumb"])
    if it.get("look") is not None:
        _check_file(errs, f"{w}.look", it["look"], dims=False)
    models = it.get("models")
    if not isinstance(models, list):
        errs.append(f"{w}.models: not a list")
        models = []
    for j, m in enumerate(models):  # an empty list is "no model yet"
        mw = f"{w}.models[{j}]"
        if not isinstance(m, dict):
            errs.append(f"{mw}: not an object")
            continue
        mid = m.get("id")
        if not isinstance(mid, str) or not mid:
            errs.append(f"{mw}.id: missing")
        elif mid in seen_ids:
            errs.append(f"{mw}.id: duplicate")
        else:
            seen_ids.add(mid)
        if not isinstance(m.get("title"), str) or not m["title"]:
            errs.append(f"{mw}.title: missing")
        if not _is_int(m.get("revision")) or m["revision"] < 1:
            errs.append(f"{mw}.revision: not a positive integer")
        _check_file(errs, f"{mw}.file", m.get("file"), dims=False)
        if m.get("thumb") is not None:
            _check_thumb(errs, f"{mw}.thumb", m["thumb"])
        if m.get("look") is not None:
            _check_file(errs, f"{mw}.look", m["look"], dims=False)
        view = m.get("view")
        if view is not None and not (isinstance(view, dict) and all(
                _is_num(view.get(k)) for k in ("yaw", "pitch") if k in view)):
            errs.append(f"{mw}.view: yaw and pitch must be numbers")
        motions = m.get("motions") or []
        if not isinstance(motions, list):
            errs.append(f"{mw}.motions: not a list")
            motions = []
        for k, mo in enumerate(motions):
            ow = f"{mw}.motions[{k}]"
            if not isinstance(mo, dict):
                errs.append(f"{ow}: not an object")
                continue
            if not isinstance(mo.get("id"), str) or not mo["id"]:
                errs.append(f"{ow}.id: missing")
            elif mo["id"] in seen_ids:
                errs.append(f"{ow}.id: duplicate")
            else:
                seen_ids.add(mo["id"])
            if not isinstance(mo.get("title"), str) or not mo["title"]:
                errs.append(f"{ow}.title: missing")
            for field in ("duration", "fps"):
                if mo.get(field) is not None and (not _is_num(mo[field]) or mo[field] <= 0):
                    errs.append(f"{ow}.{field}: not a positive number")
            if mo.get("loops") is not None and not isinstance(mo["loops"], bool):
                errs.append(f"{ow}.loops: not true or false")
            _check_file(errs, f"{ow}.file", mo.get("file"), dims=False)
        prev = m.get("previous") or []
        if not isinstance(prev, list):
            errs.append(f"{mw}.previous: not a list")
            prev = []
        for k, p in enumerate(prev):
            pw = f"{mw}.previous[{k}]"
            if not isinstance(p, dict):
                errs.append(f"{pw}: not an object")
                continue
            if not _is_int(p.get("revision")) or p["revision"] < 1:
                errs.append(f"{pw}.revision: not a positive integer")
            _check_time(errs, f"{pw}.created", p.get("created"))
            _check_file(errs, f"{pw}.file", p.get("file"), dims=False)
    for j, page in enumerate(it.get("pages") or []):
        _check_page(errs, f"{w}.pages[{j}]", page, False, seen_ids)



def validate_index(doc):
    """Contract problems as strings naming only positions and fields, never
    values, so a report about a private feed is safe to paste."""
    errs = []
    if not isinstance(doc, dict):
        return ["index: not a JSON object"]
    if doc.get("version") not in READ_VERSIONS:
        errs.append(f"version: expected one of {list(READ_VERSIONS)}")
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
        if kind == MODEL_KIND and doc.get("version") == 3:
            _check_model_item(errs, w, it, seen_items, seen_pages)
            continue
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
    """Every (what, file-or-thumb dict, is_video) the index points at. `what`
    is "thumb", "file" (a picture, clip or JSON file) or "model" (a USDZ)."""
    for it in doc.get("items", []):
        kind = it.get("kind")
        if kind == MODEL_KIND and doc.get("version") == 3:
            if it.get("thumb"):
                yield "thumb", it["thumb"], False
            if it.get("look"):
                yield "file", it["look"], False
            for m in it.get("models") or []:
                yield "model", m["file"], False
                if m.get("thumb"):
                    yield "thumb", m["thumb"], False
                if m.get("look"):
                    yield "file", m["look"], False
                for mo in m.get("motions") or []:
                    yield "model", mo["file"], False
                for p in m.get("previous") or []:
                    yield "model", p["file"], False
            for page in it.get("pages") or []:
                yield "file", page["file"], False
                yield "thumb", page["thumb"], False
            continue
        if kind not in KINDS:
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
