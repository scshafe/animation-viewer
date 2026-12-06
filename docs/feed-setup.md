# Publishing the feed (owner session)

What to run and what the feed directory must look like. The contract is
`docs/design.md` section 2; `docs/feed-schema.json` is its schema. Nothing
here names a host: the feed's address is typed into the app and never
committed.

## 1. The directory

One directory, served read-only as the feed root:

```
<feed root>/
  index.json          written by build_index.py
  thumbs/             written by build_index.py (480 px JPEGs)
  catalogue/...       the library's sheets (PNG, JPEG or HEIC)
  shots/...           the library's clips (H.264/HEVC in MP4 or MOV)
```

Either build the index inside the library's own tree, or make a feed
directory that holds `catalogue/` and `shots/` as copies or symlinks the
static server follows. Other files (HTML pages, scripts) are ignored.

`build_index.py --no-sheets` skips `catalogue/` entirely: the index and
`thumbs/` then carry only models and shots. The app no longer shows sheets
(issue #29), so the real feed is built this way; the generator's state file
forgets the sheets it was tracking, which only matters if they come back.

What `build_index.py` reads (contract version 2, `docs/feed-schema.json`):

- **A sheet is a folder.** Each first-level folder under `catalogue/` is one
  sheet; its image files (PNG, JPEG, HEIC, in natural order, nested folders
  included) are its pages, captioned with the file name. Other files (the
  HTML layout page) are ignored. The cover in the grid is a contact sheet of
  the first pages.
- **Earlier renders** are `before/<same file name>` next to the page. They
  become that page's previous render, the pair Compare opens on.
- **A shot is a folder.** Each first-level folder under `shots/` is one shot.
  The clip named like the folder is the shot; a clip named `<clip>_preview`
  (or `-preview`) is that clip's low-data version, used on a metered
  connection and not listed as a shot; other clips are variants (swipe
  between them in the player); image files are stills (a "Frames" section).
- A file directly in `catalogue/` or `shots/` is an item of its own.
- **Re-renders overwrite files in place.** The build remembers each file's
  content hash in `<feed root>/index-state.json` and counts a new revision
  whenever it changes; the item's revision rises with it, so the phone shows
  it as new. **Keep `index-state.json` between runs** (it sits next to
  `index.json`); losing it restarts every revision at 1, which the phone does
  not show as new. The file's `version` in the index is its content hash, so
  the phone replaces its saved copy; thumbnails have the hash in their name.
- Item and page ids are hashes of folder and file paths. **Renaming or moving
  a folder or file makes it a new item.** (Moving to version 2 changed every
  id: on the phone use Settings > Mark everything as seen once.)
- There is no subject grouping any more (the folders are the items); the grid
  lists them under one heading. A `subject` or `tags` can be added to an item
  by hand-editing the builder if wanted.
- `created` is the file's modification time (an item's is its newest page's).

If the library's names still don't fit, change the rules in
`feedtools/feedlib.py` (`Builder`) or tell me what the library does.

### Models (contract version 3)

`docs/design-3d.md` parts 7 and 11 are the contract; this is how
`build_index.py` reads `models/`:

- **A `.usdz` is a model** (the rest pose). `<model>_<motion>.usdz` (or
  `-<motion>`) beside it is one of its motions: the same mesh and skeleton with
  one baked animation. A file whose name continues another's that way is a
  motion, so keep the rest file's name a prefix of its motions'.
- **A folder under `models/` is one item**; **a set** is a folder with several
  models, either loose in it or one subfolder each (`<set>/<option>/<option>.usdz`).
  A `.usdz` directly in `models/` is an item of its own.
- **Poster**: `<model>.png` (or `.jpg`) beside the model, else `poster.png` in
  the same folder. It becomes the thumbnail (480 px). No poster is allowed: the
  app shows a flat tile.
- **Sidecar**: `look.json` in the item's folder is the item's; a model's own is
  `<model>.json` (or a `look.json` in its subfolder), which overrides it.
- **Motion times**: `duration`, `fps` and `loops` per motion come from a
  `motions` map in the sidecar (or a `motions.json`), `{ "walk": { "duration": 1.0,
  "fps": 24, "loops": true } }`, else from the USD text when the file's first
  layer is `.usda`. Missing is allowed (the player reads it from the file) and
  `check_feed.py` warns.
- **Item facts**: an optional `item.json` in the item's folder:
  `{ "title": "...", "subject": "...", "tags": ["character"] }`. Otherwise the
  title is the folder or file name, no subject, no tags.
- **Earlier exports**: `before/<same name>.usdz` next to a model is its
  `previous` (for Compare).
- **The version.** An index with any model items says `"version": 3`; one
  without says 2, so the installed app keeps working until it reads 3. The app
  on the phone must be the build that reads version 3 (milestone 1 of the
  Kit) before a feed with models is published.
- **Revisions** work as for sheets: a re-exported file keeps its path and gets a
  new `version`, and the item's revision rises.
- `check_feed.py` also checks every USDZ (stored zip, entries on 64-byte
  boundaries, a USD layer first), prints counts and the total size in MB, and
  warns about models without a sidecar, poster or motion duration.

## 2. Build the index

Needs `python3`, `ffmpeg` and `ffprobe` on the machine that holds the library.

```sh
python3 feedtools/build_index.py <feed root>
```

It writes `<feed root>/thumbs/`, `<feed root>/index-state.json` and
`<feed root>/index.json` (atomically) and prints counts only. It removes
thumbnails nothing refers to any more. Run it again whenever the library changes (it reuses
thumbnails that are already newer than their source). It warns about clips
that are not fast-start; fix those with
`ffmpeg -i in.mp4 -c copy -movflags +faststart out.mp4` or ask the clip
renderer to write them that way.

## 3. Serve it

Read-only static files over HTTPS on the tailnet, with:

- `Range` requests answered with `206` (clips start without the whole file),
- `ETag` or `Last-Modified` on every file,
- correct `Content-Type` (`application/json` for `index.json`).

## 4. Check it

```sh
python3 feedtools/check_feed.py <feed root>        # the directory
python3 feedtools/check_feed.py <feed URL>         # as served
```

It prints ok/FAIL lines and counts only (no names, titles or paths), so the
output can be pasted into the PR or an issue. Please run both and report the
output: the directory check covers the contract, the URL check also covers
status codes, ETag, Range and fast start as the phone will see them.
