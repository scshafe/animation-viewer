# animation-viewer: design

Status: **accepted by the owner (2026-12-04), every decision as recommended; milestones 0 to 6 are built** (captions and iPad are not, by decision 5 and 8). `docs/brief.md` is the requirement; this
document answers it. Every real choice is listed in [Owner decisions](#owner-decisions)
with a recommendation; the rest of the document assumes those recommendations
and says where a different answer would change it.

No item from the library appears here. Examples use made-up names; the feed's
address is written `<tailnet>`.

## 1. Approach in one paragraph

A static, read-only feed on the tailnet (plain files plus one `index.json`)
is read by a thin SwiftUI app. The app downloads the small index, shows
thumbnails first, fetches a full sheet or a clip only when opened (clips by HTTP
range, so playback starts early), and keeps a bounded on-phone cache so it can
still show what it has when the feed is out of reach. No server code lives in
this repository: a static file host that supports range requests and ETags is
enough. All logic (index decoding, "new" tracking, grouping, cache policy,
feed-state classification) is in `AnimationViewerKit` and unit tested; the app
target is views only.

## 2. The feed contract

This is what the owner session must publish. It is deliberately small.

### 2.1 Hosting requirements

- Plain HTTP(S) file serving of the published tree, read-only, on the tailnet
  (for example `tailscale serve` in front of a static file server).
- `Range` requests answered with `206` and `Accept-Ranges: bytes` (needed for
  clip start-up and seeking).
- `ETag` or `Last-Modified` on every file, so the app can revalidate cheaply.
- Correct `Content-Type` (`image/png`, `image/jpeg`, `image/heic`, `video/mp4`,
  `video/quicktime`, `application/json`).
- No directory listing is relied on. The app reads **only** `index.json` and the
  paths it names.

### 2.2 Layout

```
<feed root>/
  index.json            the one file the app always fetches
  catalogue/...         sheets (stills), at the paths index.json names
  shots/...             clips, at the paths index.json names
  thumbs/...            small previews, one per item (and per revision)
```

The owner session may keep any folder structure under `catalogue/` and
`shots/`; the app never infers meaning from paths, only from `index.json`.

### 2.3 `index.json` (version 1)

```json
{
  "version": 1,
  "generated": "2026-12-04T10:00:00Z",
  "items": [
    {
      "id": "stable-opaque-id",
      "kind": "sheet",
      "title": "Expression sheet, walk-cycle test",
      "subject": "Example Character",
      "tags": ["expression"],
      "created": "2026-12-03T18:20:00Z",
      "revision": 2,
      "file": {
        "path": "catalogue/example/expressions-r2.png",
        "type": "image/png",
        "bytes": 5321876,
        "width": 4096,
        "height": 3072
      },
      "thumb": { "path": "thumbs/stable-opaque-id-r2.jpg", "width": 480, "height": 360 },
      "clip": null,
      "captions": null,
      "previous": [
        { "revision": 1, "created": "2026-12-02T09:00:00Z",
          "file": { "path": "catalogue/example/expressions-r1.png",
                    "type": "image/png", "bytes": 4980112,
                    "width": 4096, "height": 3072 },
          "thumb": { "path": "thumbs/stable-opaque-id-r1.jpg",
                     "width": 480, "height": 360 } }
      ]
    },
    {
      "id": "another-stable-id",
      "kind": "shot",
      "title": "Walk, three-quarter view",
      "subject": "Example Character",
      "tags": ["walk"],
      "created": "2026-12-04T08:00:00Z",
      "revision": 1,
      "file": { "path": "shots/example/walk-r1.mp4", "type": "video/mp4",
                "bytes": 18400221, "width": 1280, "height": 720 },
      "thumb": { "path": "thumbs/another-stable-id-r1.jpg", "width": 480, "height": 270 },
      "clip": { "duration": 4.0, "fps": 24 },
      "captions": "shots/example/walk-r1.vtt",
      "previous": []
    }
  ]
}
```

Rules:

| Field | Required | Notes |
|---|---|---|
| `version` | yes | Integer. The app refuses a higher major version it does not know and says so, rather than guessing. |
| `generated` | yes | UTC, ISO 8601. Shown as "feed updated ...". |
| `items[].id` | yes | Stable across revisions of the same piece of work; opaque; never reused. This is the identity "new" and "before/after" hang on. |
| `kind` | yes | `sheet` or `shot`. Unknown kinds are skipped, not fatal. |
| `title` | yes | Display text. |
| `subject` | no | The character or subject the item belongs to; the grouping key. Absent means "Ungrouped". |
| `tags` | no | Short free-form strings (for example `expression`, `style`, `walk`); used for filtering, not required. |
| `created` | yes | When **this revision** appeared. Drives sort order and "new". |
| `revision` | yes | Integer, 1 for first render, rises with each replacement. |
| `file` | yes | `path` relative to the feed root, `type`, `bytes`, and `width`/`height` (the app lays out and sizes the zoom view before download). |
| `thumb` | yes | A JPEG about 480 px on the long edge. The only thing fetched to draw a grid. |
| `clip` | shots | `duration` seconds, `fps`. Absent for sheets. Frame stepping needs `fps`; the app falls back to the track's own rate if missing. |
| `captions` | no | Path to a WebVTT file for clips that have captions. |
| `previous` | no | Earlier revisions of the same `id`, newest first, each with `file` and `thumb`. Present only if the owner session keeps replaced renders (Decision 6). |

All paths are relative, URL-safe after percent-encoding, and contain no `..`.
Unknown fields are ignored, so the owner session can add information without
breaking the app. Items may be listed in any order; the app sorts.

`index.json` stays small: roughly 1 KB per item, so a library of a few thousand
items is a few megabytes at worst, well within one request even on a slow link
(and the app asks with `If-None-Match`, so an unchanged feed costs a `304`).

### 2.4 What the owner session has to do

1. Generate `thumbs/` (480 px JPEG per item and revision). The thumbnail is the
   single biggest lever on a slow connection.
2. Generate `index.json` from the library, assigning each piece of work a stable
   `id`. This needs a small script on the owner side; I can write it to a spec
   and the owner session runs it, since it reads the private library. I
   recommend **it is regenerated whenever the library changes** (a file watcher
   or a step at the end of a render) so "new" is timely.
3. Serve the tree read-only with range and ETag support (2.1).
4. For clips: H.264/HEVC in an MP4 or MOV with the `moov` atom at the front
   (`ffmpeg -movflags +faststart`), otherwise a range read cannot start playing
   until the whole file is fetched. This is the one hard requirement on the
   clips themselves.
5. Optionally (Decision 6) keep replaced renders at stable paths and list them
   under `previous`.

If a static feed turns out not to be possible, the fallback is a small server
that serves the same JSON; the contract above does not change, so the app is
unaffected. I do not propose building one.

## 3. Finding the feed and protecting it

- The app has one setting: the feed's base URL, entered once on the phone
  (Settings screen) and stored in the app's own settings, **never
  in git or in the built app**. First launch shows a short "Add your feed" screen
  with `https://<tailnet-host>/` as the placeholder text.
- Protection is the tailnet itself: the address only resolves and routes when the
  phone is on it. No accounts, no tokens, no login in v1. The brief says no
  account system unless the design finds one is needed; it does not.
- The app talks to the feed only, over HTTPS when the owner serves it that way
  (`tailscale serve` provides certificates), and uses no third-party service, no
  analytics and no crash reporter. If the owner serves plain HTTP inside the
  tailnet, the app needs an App Transport Security exception scoped to that one
  host; I recommend HTTPS to avoid it (Decision 2).
- If the owner later wants more than network membership (for example tailnet ACLs
  limiting which devices reach the feed), that is configured on the tailnet and
  needs nothing from the app.

## 4. Screens

All screens use Sui tokens and components from `scshafe-ios` where one exists.
The app is a `TabView` with two tabs (Sheets, Shots) plus a Settings sheet; I
recommend two tabs over one mixed stream because the two kinds are judged
differently (Decision 4).

1. **Library grid** (per tab). Thumbnail grid, lazy loaded, grouped by subject
   (section headers) with sort by newest. A filter bar offers tags and "New
   only". Pull to refresh re-reads `index.json`. A banner at the top shows feed
   state (3.1 below); the grid never goes blank when the feed is unreachable.
2. **Sheet viewer.** Full screen, black background. Shows the cached thumbnail at
   once, then swaps in the full image. Pinch to zoom, double tap to jump
   between fit and 100 %, pan, momentum. Large sheets are drawn **tiled** (see
   5.2) so zoom stays sharp and memory stays bounded. Swipe left/right to the
   next or previous sheet in the current grid ordering. An info drawer shows
   title, subject, date, revision, size in pixels and bytes.
3. **Shot player.** Described fully in section 6.
4. **Compare** (if Decision 6 is accepted): see section 7.
5. **Settings.** Feed address, cache size limit and "Clear cache", "Mark all as
   seen", and the feed's `generated` time and version for diagnosis. Nothing
   else.

### 4.1 Feed state, stated plainly

The Kit classifies each refresh into one state and the UI says it in words:

- **Up to date**: the feed answered; shows "updated <time>".
- **Not on the tailnet / feed not answering**: no route, DNS failure, connection
  refused or timeout. The banner says "Can't reach the feed. Are you on the
  tailnet? Showing what's on this phone from <time>." and the grid shows the last
  index and the cached thumbnails. Items whose full file is not on the phone are
  marked with a small cloud icon and open to a clear "not available offline"
  message instead of a spinner.
- **Feed answered but wrong**: bad status, unreadable JSON, unknown version. The
  banner says so and names what was wrong, still showing the cache.
- **Nothing cached yet and unreachable**: the only empty screen, and it explains
  what to check.

Requests have short timeouts (a few seconds to connect) so the app decides
quickly rather than hanging.

## 5. Slow connections and the cache

### 5.1 Order of fetching

1. `index.json` (conditional request).
2. Thumbnails for items on screen, plus a small look-ahead. Cached with their
   ETag.
3. Full sheet or clip **only on open**. Opening a sheet starts the download of
   its tiles/file and shows the thumbnail meanwhile with a progress ring. Nothing
   large is prefetched on cellular.
4. Optional, off by default: "Keep new items on this phone" (Wi-Fi/tailnet only)
   prefetches newly listed full files, newest first, up to the cache limit.

### 5.2 Sheets stay sharp when zoomed

Sheets can be much larger than the screen (the example is 4096 × 3072). Decoding
those full-size repeatedly is costly and can exceed memory. The app uses
ImageIO to decode in downsampled tiles (`CGImageSourceCreateThumbnailAtIndex`
for the fit view; a tiled `CATiledLayer`-style view hosted in SwiftUI for
zoomed levels), so the visible region is always decoded at screen resolution.
It displays the original pixels at 100 % and beyond, never an upscaled
thumbnail. PNG/JPEG/HEIC are all decoded by the system. Because tiling decodes
from a file on disk, a sheet being viewed is saved to the cache first.

### 5.3 Clips start without the whole file

`AVPlayer` over a plain HTTP URL uses range requests itself when the file is
fast-start MP4/MOV (2.4 item 4). The app therefore needs no custom
downloader for streaming. Two refinements:

- Clips are short (seconds), so for **looping and frame stepping** the app
  downloads the clip to the cache in the background once it starts playing and
  switches to the local file for the next loop. Scrubbing a local file is exact
  and frame stepping needs it.
- If the user leaves before the download completes, the partial file is
  discarded (never kept half-written; written to a temp name and moved on
  completion).

### 5.4 What is kept, how long, how much

| Kind | Kept | Evicted |
|---|---|---|
| `index.json` (latest good copy) | always | replaced on each good fetch |
| Thumbnails | all that were shown, for as long as the item is in the index | when the item leaves the index, or at the size limit |
| Full sheets and clips | those opened, plus (opt-in) prefetched new ones | least recently opened first when over the limit |
| "Pinned" items | until unpinned (Decision 7) | never automatically |

- Default limit **2 GB** for full files, adjustable (500 MB to 10 GB) in
  Settings; thumbnails and the index count separately (small, and are what make
  the offline grid work). A thumbnail set for a few thousand items is tens of
  megabytes.
- Stored under the app's Caches directory (iOS may purge it under storage
  pressure, which is acceptable: it re-downloads) except pinned items, which go
  in Application Support and are excluded from iCloud backup.
- Revalidation uses ETag; a changed ETag at the same path drops the cached copy.
- Offline: anything cached opens off the tailnet. Pinning (Decision 7) is how the
  owner guarantees a few items are available on a plane.

## 6. The player

Built on `AVPlayer` with a custom control layer (system `VideoPlayer` does not
do frame stepping or loop control well enough for judging motion).

- **Loop**: on by default for shots (a walk cycle is judged by repeating it);
  toggle in the control bar. Optional A-B loop range set on the scrubber.
- **Replay**: one tap at the end if not looping; tapping the video toggles
  play/pause.
- **Scrub**: a scrubber with frame-accurate seeking (`toleranceBefore/After:
  .zero`) while paused, tolerant while playing, and a time/frame readout
  (`00:01.08 f26`).
- **Frame step**: ◀︎ ▶︎ buttons step one frame (`AVPlayerItem.step(byCount:)`);
  press-and-hold repeats. Needs the local file for reliability (5.3), so it is
  available once the background download finishes; until then the buttons show
  a small progress indicator.
- **Speed**: 0.1×, 0.25×, 0.5×, 1×, 2×. Slow speeds are for judging a walk;
  the audio is muted at those speeds (as AVPlayer does).
- **Orientation**: portrait and landscape both supported; landscape hides
  chrome and fills the screen, controls reappear on tap. Pinch zooms the frame
  for looking at a face; double-tap resets. Video gravity is aspect-fit.
- **Captions**: if `captions` is set, the VTT is fetched with the clip and
  shown as a toggled subtitle track (`AVMediaSelection`); the button is absent
  if there are none. If the owner's clips have none, nothing is built (Decision
  5 asks whether to build it at all).
- Audio: plays on the silent switch as media playback (the owner is judging
  animation, and clips may have sound), respecting headphones/route changes.
- Swipe to the next/previous shot in the grid ordering without leaving the
  player.

## 7. "New" and "before and after"

### 7.1 What "new" means

"New" is **an item (or a new revision of an item) with `created` later than
when the owner last looked at it.** The app records, locally, per item `id`,
the highest `revision` the owner has *opened*. An item is new if it has never
been opened, or its current `revision` is higher than the last opened one.
This beats a single "last visit" timestamp: opening the app and glancing at the
grid doesn't wipe out "new" for things he never actually looked at. Rules:

- A dot badge on each new thumbnail; a "New" filter; section counts ("3 new").
- Opening an item marks it seen. "Mark all as seen" in Settings.
- State is stored on the phone only (the app writes nothing to the library).
  First launch marks nothing new, so a 2,000-item library does not light up;
  only items that appear in later refreshes do. (An alternative: treat the last
  N days as new; Decision 3.)
- App-icon badge or push notifications are possible only with background
  refresh or a server pushing; neither is available to a static, tailnet-only
  feed without extra machinery (background fetch on the tailnet is unreliable
  because the VPN may not be up, and APNs needs a server and the Apple account).
  I recommend **in-app only**: the badge and filter show when opened. Decision 3
  lists the optional "check on launch + local notification when backgrounded"
  which iOS does not guarantee.

### 7.2 Before and after

If the owner session lists replaced renders under `previous` (2.3), the viewer
has a **Compare** mode for sheets and shots:

- **Sheets**: a slider wipe and a toggle (flip between old and new in the same
  place at the same zoom, which is the best test for small changes) with pan and
  zoom shared between the two.
- **Shots**: two players side by side (stacked in portrait) with shared scrubber,
  frame stepping, speed and loop, so a walk can be compared frame for frame.
  Needs both files local (it downloads both first).
- A revision picker chooses any two revisions; the default is previous vs
  current.

What it needs from the feed: old files kept at stable paths and listed under
`previous`. That costs disk on the owner session's side and is a choice
(Decision 6). If declined, the app still shows revision numbers and "updated"
but cannot compare, and the Compare screen is not built.

## 8. Browsing and grouping

The feed says, per item: `kind`, `subject`, `tags`, `created`. That supports:

- **Tabs by kind**: Sheets, Shots.
- **Sections by subject** within a tab, subjects ordered by their newest item;
  items inside a section newest first. Ungrouped goes last.
- **Sort toggle**: by date (flat list, newest first, section headers by day)
  instead of by subject.
- **Filter chips**: tags, "New".
- **Search**: title/subject/tag substring, local to the index.

Anything richer (a character's whole record, style families) needs more
metadata from the owner session. The contract is open to it (unknown fields are
ignored), so the app can adopt it later. I recommend not requiring it for v1.

## 9. iPad and Mac

iPhone only in v1 (brief: "iPhone"). The SwiftUI is written with adaptive
layouts (`LazyVGrid` with adaptive columns, no hard-coded widths) so an iPad
build is cheap later; "Designed for iPhone" on iPad and Mac works as a fallback
without work. A real iPad layout (sidebar, larger comparison) and Mac Catalyst
are a v2 decision. (Decision 8.)

## 10. Architecture

```
AnimationViewerKit (Swift package, swift test)
  Feed          Codable models for index.json, validation, version check
  FeedClient    URLSession wrapper (protocol, so tests use a stub), ETag, timeouts
  FeedState     classifies a refresh result into the states in 4.1
  Library       items -> tabs, sections, filters, search, sorting
  SeenStore     per-id highest-opened-revision (protocol + file-backed impl)
  Cache         paths, size accounting, LRU eviction, atomic writes, pinning
  PlayerModel   loop/speed/step state machine, independent of AVPlayer
  Compare       pairs revisions, shared zoom/scrub state
AnimationViewer (app target, views only)
  Grid, SheetViewer (tiled), ShotPlayer (AVPlayer host), Compare, Settings
```

- No third-party dependencies beyond `scshafe-ios`. Concurrency with Swift
  structured concurrency; `@Observable` models.
- Everything that can be tested without UIKit/AVFoundation is in the Kit and
  works against protocols (`FeedClient`, `Clock`, `FileStore`).
- The app writes nothing to the library: the HTTP client issues only `GET` and
  `HEAD` (a test asserts this), which also keeps picking in a later version a
  deliberate addition rather than an accident.

### 10.1 Room for a later "picking"

Picking would need a write channel the feed does not have. The design keeps it
possible without building it: `id` is stable across revisions (a pick can name
an item and revision), item identity and revision are already first-class in
the model, and the Kit's client is behind a protocol that could gain a write
method. A write path would need an authenticated endpoint, which is the owner
session's decision at that time. v1 has no such code.

## 11. Testing with placeholder media

The library is private, so everything runs on made-up media:

- `feedtools/make_placeholder_feed.py` (milestone 0, stdlib only plus `ffmpeg`;
  in `feedtools/` rather than `scripts/` because `./scripts/verify` shell-checks every file in `scripts/`) writes a feed tree under a git-ignored directory: gradient/text
  PNG "sheets" at 4096 × 3072 and small ones, JPEG thumbnails, short MP4 clips of
  a moving shape with a frame counter burned in (so frame stepping and loops are
  visibly checkable), a WebVTT, an `index.json` in the exact contract with
  revisions and `previous`, and deliberately broken variants (bad JSON, unknown
  version, missing file) for error-state tests. Nothing generated is committed.
  The Kit tests use small checked-in JSON fixtures (index only, no media,
  invented names).
- `./scripts/verify` (Swift-free, runs on the PC) gains: the generator runs and
  its `index.json` is valid against the contract (`feedtools/check_feed.py`, the executable form of the contract; `docs/feed-schema.json`
  is the same shape as a JSON Schema); the repository contains no media files outside an
  allow-list of small generated test assets; no hostnames or addresses.
- CI's macOS job runs `swift test` and a simulator build. It can also serve the
  placeholder feed with a local static server and run a UI smoke test, using
  only the generated media.
- Screenshots in the PR and README come from the placeholder feed.
- The owner session checks the real feed against the same schema: the schema is
  the contract, and `feedtools/check_feed.py <url-or-dir>` (milestone 0) validates
  a real one without printing item names or paths, only counts and
  pass/fail, so its output is safe to paste anywhere.

## 12. Milestones

0. **Contract and fixtures** *(small, no app work)*: `docs/feed-schema.json`,
   the placeholder feed generator, `check_feed.py`, the Kit's `Feed` models and
   their tests. Owner session can already run `check_feed.py` against a trial
   feed.
1. **See a real sheet** *(first thing he can open)*: Settings (feed URL), fetch
   `index.json`, Sheets grid with thumbnails, tap to a full-screen viewer with
   pinch zoom. Feed state banner (4.1). Basic cache of the index and thumbnails.
   This is the first build to put on the phone; it needs the real feed
   published (owner steps below).
2. **Zoom that stays sharp**: tiled decode, full-file cache, offline open,
   cache limits and Clear cache.
3. **Shots**: grid, `AVPlayer` with loop, scrub, speed, background download,
   frame step, landscape.
4. **New**: seen-store, badges, filter, "mark all seen", grouping and search.
5. **Compare** (if accepted): sheets then shots.
6. Polish: captions (if accepted), pinning, prefetch, iPad layout (if accepted).

Each milestone is its own PR, with "needs his check on the phone" items listed.
Milestone 1 is deliberately small enough to land quickly.

## 13. What I need from the owner session

1. Decisions below.
2. Publish the feed (section 2) at a tailnet address; tell me when something
   is live and to what spec version. I will not need the address; the owner
   types it into the app.
3. Run `check_feed.py` on it (after milestone 0) and tell me pass/fail only.
4. Everything about getting a build onto the phone (signing in
   `project.local.yml`, Apple developer account, install from the Mac).

## Owner decisions

Each has my recommendation first. Each can be answered "agreed" or changed.

1. **The feed contract.** Recommend: static files plus `index.json` version 1 as
   in 2.3, with 480 px JPEG thumbnails, range support, ETags and fast-start MP4
   clips; regenerated whenever the library changes by a script the owner
   session runs. *Alternatives:* a small server (more to maintain, not needed);
   no index and listing the folders (the app would have to guess kinds, dates
   and thumbnails, and be slow). Also needs you to confirm the owner session
   can generate stable `id`s and thumbnails.
2. **Finding and protecting the feed.** Recommend: base URL typed once on the
   phone, HTTPS from `tailscale serve`, protection is tailnet membership only,
   no accounts. *Alternatives:* plain HTTP in the tailnet (needs a scoped ATS
   exception); an access token in the app (extra secret to handle, not needed
   unless the tailnet is shared with people who shouldn't see the library).
3. **What "new" means and whether the app tells you.** Recommend: new = never
   opened or a higher revision than last opened, tracked on the phone;
   first launch marks nothing new; shown in-app only (dot badge, "New" filter),
   with no notifications or app-icon badge. *Alternatives:* "created in the last
   7 days"; a local notification on app launch/refresh (only fires if the
   app runs; iOS gives no reliable background run on a tailnet); true push
   (needs a server and the Apple account, not recommended).
4. **Browsing.** Recommend: two tabs (Sheets, Shots), sections by `subject`
   newest first, sort-by-date toggle, tag filters and search. *Alternatives:*
   one mixed timeline; richer grouping, which needs more fields from the
   owner session (character, style family).
5. **The player.** Recommend: custom controls on `AVPlayer` with loop (on by
   default), scrub with frame readout, frame step, 0.1x/0.25x/0.5x/1x/2x,
   landscape, zoom, background download for exact stepping; captions only if
   his clips have any. *Question:* do any clips have captions or audio? If not,
   I skip captions entirely.
6. **Before and after.** Recommend: keep replaced renders at stable paths,
   list them in `previous`, and build Compare (flip/wipe for sheets, synced
   side-by-side for shots) at milestone 5. *Alternative:* don't keep old
   renders (saves disk; no compare, only revision numbers). This needs the
   owner session to retain old files; how many revisions to keep is yours
   (recommend the last 3).
7. **On the phone.** Recommend: thumbnails and index always cached; full files
   cached on open with a 2 GB LRU limit (adjustable 500 MB to 10 GB); a
   "pin for offline" action on any item; opt-in prefetch of new items on
   Wi-Fi. *Alternatives:* no pinning (simpler); a smaller default limit.
   Question: how large is the library and typical clip? (It sets whether 2 GB
   is generous or tight.)
8. **iPad and Mac.** Recommend: iPhone only in v1, with adaptive layouts so a
   later iPad version is cheap; no Mac. *Alternative:* build iPad layout now
   (extra milestone).
9. **Milestones.** Recommend the order in section 12, with milestone 1 ("see a
   real sheet") as the first build to put on the phone. *Alternative:* shots
   before sheets, if clips are what he wants to see first.
10. **File formats** *(technical, confirm only if
    different)*: assume sheets are PNG, JPEG or HEIC and clips are H.264/HEVC
    in MP4/MOV. If the library holds other formats (WebM, GIF, WebP, EXR), the
    owner session must transcode them for the feed, since AVPlayer and ImageIO
    will not play all of them.
11. **Owner-session work** *(a yes/no)*: can the owner session write and run
    the index and thumbnail generator, and serve the feed over HTTPS with
    range support? I can draft it to the spec; it has to run where the library
    is.
