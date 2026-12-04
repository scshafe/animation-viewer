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

Naming conventions `build_index.py` reads:

- The first folder under `catalogue/` or `shots/` is the item's **subject**
  (grouping in the app). A file directly in `catalogue/` or `shots/` has none.
- `<name>-r<N>.<ext>` is revision N of `<name>`; a file with no `-r<N>` is
  revision 1. The newest `--keep-revisions` (default 3) are listed, the
  rest are left out of the index, so keep the older files where they are if
  you want them in Compare.
- The item id is a hash of its folder and name (without the revision), so it
  stays the same when a new revision appears. **Renaming or moving a file
  makes it a new item** (and "new" on the phone).
- `created` is the file's modification time.

If the library's real names do not fit, change the grouping rules in
`feedtools/feedlib.py` (`scan`) or tell me what the library does and I will.

## 2. Build the index

Needs `python3`, `ffmpeg` and `ffprobe` on the machine that holds the library.

```sh
python3 feedtools/build_index.py <feed root>
```

It writes `<feed root>/thumbs/` and `<feed root>/index.json` atomically and
prints counts only. Run it again whenever the library changes (it reuses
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
