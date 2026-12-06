# animation-viewer: 3D models (design)

Status: **sheets removed** (issue #29, by the owner's decision: "get rid of all
the 2d slideshows. I only want to see the 3d images", then "It should just be
3d viewable models"). Part 1's "No model yet" tiles, the sheet viewer and a
model's picture companions are gone: the Models home lists only items that have
a model, the Shots tab stays, and `build_index.py --no-sheets` leaves sheets out
of the feed. Where the text below still describes them, this line wins.

Earlier status: **accepted** (issues #16 and #20), and built on `main` as the
milestones in Part 10. The owner's answer to decision 1 is A: 3D for objects,
video for finished shots. Built so far: milestones 1 to 6 (contract and tools,
the viewer, the Models home, motions, Compare, the Shots tab as the second
tab); none of it has run on a phone yet, so Part 9's open questions are still
open and milestone 7 (polish) waits on what real models show. The prototype of
milestone 0 stays on the branch `proto-3d` and is not merged. This document
extends [design.md](design.md) (the cache, the player, the v2 feed).

The owner's request: turn a character with a finger and see it from every
side, still looking like the library's flat-colour, dark-outline cartoon style,
on a sensible background. He raised two worries about the look: the **outline
and flat two-tone shading** may not travel with a model file, and the **faces
are flat shapes on the front of the head**.

No model, picture or name from the library appears here. Examples are made up
("Example figure"). What the library can export and how much of the look it can
bake in has now been measured on the owner side; Part 9 records it. Everything below about Apple's frameworks is from my knowledge of them, not
from running them (no Swift on this machine); where I am unsure I say so, and
milestone 0 is a throwaway prototype that settles those points on the phone
before anything is built for real.

## 1. The app is the 3D viewer

The owner's words (issue #20): "Can we make the 3D viewing the only method for
the app?" My reading, which he has been told and has one question left on
(decision 1): everything that is an **object or a motion is shown as a model**
(characters, heads, hands, props, a character doing a motion), and **finished
shots stay video**, because a shot is a composed picture (camera, set,
several characters, timing) and its sets alone are bigger than a character.
Stills remain only as posters and thumbnails.

**How a model is drawn** (Parts 2 to 6, unchanged): a USDZ file from the feed,
shown by a SceneKit view the app owns, the file's own look by default (flat
colours, its shell outline drawn one-sided, optional ground parts), the app's
toon shading and constant-width outline as alternatives kept behind a debug
switch until the owner has seen both. One finger orbits, a pinch zooms, two
fingers pan, a double tap resets; a model with a motion gets the clip player's
scrub, step, speed and loop controls.

### 1.1 What the screens become

- **Home is Models.** The app opens on a grid of posters (the library's
  rendered thumbnail of each item), grouped by subject, newest first, with the
  tag chips, "New" filter and search of design.md 8 as they are. Tapping a tile
  shows the poster at once and the model when it has arrived (Part 7 on size).
- **A set is what a sheet was.** A sheet showed several options, or several
  angles, of one thing. Angles stop being a thing (you turn the model).
  Options become **a set: one tile, several models**. The viewer swipes
  between them, as it swiped between a sheet's pages, with a small title strip
  and a dot row; the camera angle you settled on carries over to the next model
  so they are judged from the same side.
- **Compare keeps its place, for models.** Two models side by side (stacked
  in portrait), picked from the set (or two revisions, below), with **one
  shared camera** (turn one, both turn), one shared clock (play, scrub, step
  and speed drive both) and the same loop switch. This replaces the sheet wipe
  and the clip pair. Both are loaded whole, so it is two files of 1 to 5 MB, no
  more than a clip pair was. Two revisions of one model are compared the way
  design.md 7.2 compares renders, if the library keeps old exports under
  `previous` (optional, decision 5).
- **What happens to Sheets and Shots, under each answer to decision 1:**

| | A: 3D for everything except finished shots (recommended) | B: nothing but 3D |
|---|---|---|
| Home | Models | Models |
| Sheets tab | gone: a v2 sheet appears in the Models grid as a poster tile "No model yet" and opens in the existing zoomable picture viewer; the sheet viewer's code is kept for that, and for a model's picture companions | the same |
| Shots tab | stays, second tab, as built (player, prefetch, Compare for clips, the saved-copy cache) | leaves the app. v2 shot items are not shown (Settings says how many are hidden); the clip player, its prefetch and clip Compare are deleted in a last cleanup PR, once the library can export scenes (a set plus camera as USDZ) |
| A model's companion video | a "Shot" strip in the model's viewer opens the existing player | not offered |

- **"New" and the cache for models.** *New* is unchanged: an item is new when
  its `revision` is higher than the last one opened (design.md 7.1); the badge
  and filter are the same, and a set is new if any of its models changed. The
  cache is the same full-file cache, one file per model and per motion, kept
  under its path and version, with the file's `.usdz` ending (the saved copy's
  name must keep it: that was the shot failure of issue #19, and SceneKit and
  the system viewer pick a file's type from its name). A model is fetched whole
  (USDZ is a zip and cannot start from a range read) with a progress bar, a
  motion when chosen. **Pinning** an item pins its models and the motions already
  fetched, with a "Pin all motions" choice for the ones not yet fetched. The
  prefetch of new items fetches **rest files only** (never motions, never above
  25 MB, never on a metered connection). At 1.2 to 1.5 MB per rest file and
  per motion the whole hand-picked set of a project fits in the 2 GB default;
  the Settings screen already shows the use.
- **Before the library has published a model for an item.** The tile and the
  viewer show the poster (or, with none, a flat tile with the title) and the
  words "No model yet"; nothing is blank, and a v2 feed (no models at all) still
  fills the grid with posters of its sheets and shots. The grid's filter chip
  "Has model" lets the owner look at only what turns.
- **Settings.** The feed address, the cache, "Mark all as seen", the last
  playback problem (issue #19) as now, and a **Look (debug)** section: the
  outline route (file shell / flipped / app hull / none), the shading (as in the
  file / app toon), the tone-colour reading and the ground switch from the
  prototype. It stays until the owner has seen both routes on a real model,
  then goes with the losing options.

## 2. How the app draws a model

| | A. System viewer (`QLPreviewController`) | B. Our SceneKit view | C. Our RealityKit view | D. Our own Metal renderer |
|---|---|---|---|---|
| Code | ~50 lines | ~600 (view, camera, shaders, controls) | ~700 (adds our own orbit camera) | thousands (file loader, skinning) |
| Orbit / zoom / pan | Yes (system gestures) | `allowsCameraControl`: one finger orbit, pinch zoom, two-finger pan, double tap resets | We write them (small) | We write them |
| Reset | Not sure it has one | Double tap (built in) | Ours | Ours |
| Plays a skeletal animation | Plays it; I believe only play/pause | Yes (`SCNAnimationPlayer`) | Yes (`AnimationPlaybackController`) | We write skinning |
| Scrub and step like the clip player | No | Expected yes (drive the scene time while paused); settled by the prototype | Unsure it can seek; settled by the prototype | Yes, it is ours |
| Our background | No (system's) | Yes (clear view over SwiftUI) | Yes | Yes |
| Toon shading in the app | No: the look must be entirely in the file | Yes: shader modifiers (Metal) on the materials | Yes: `CustomMaterial` surface shader | Yes |
| Outline in the app | No (only a baked shell) | Yes: a hull node with a shader modifier (no `.metal` file), or an `SCNTechnique` screen pass (needs a `.metal` file) | Possible, less trodden (post-process callback) | Yes |
| Needs from the file | Everything baked: unlit colours, a baked outline shell | USDZ with mesh, materials, optional skeleton and animation | Same | Whatever we parse |
| iOS floor | 12+ | 26 here; fine | 26 here; fine | fine |
| Risk | Low, but nothing we ask for can be done | **SceneKit is deprecated by Apple as of iOS 26** (maintenance only, still works); we keep it behind one small protocol so it can be swapped | Future-proof, but more of the camera, scrubbing and the pass are ours to build and I am least sure of it | Large |

**Recommendation: B**, kept behind a `ModelRenderer` protocol in the app
target so C can replace it if Apple removes SceneKit. A is the cheapest and
right only if the library bakes the whole look, and it cannot scrub a motion;
it can be offered as an "Open in system viewer" button later (it also gives AR)
at almost no cost. D is not worth it for one viewer. A turntable *clip* (a shot
of the model turning) already works in the app today and is the fallback if
nothing here pans out, but it cannot be dragged.

**Blend shapes** (new, from the library's findings: shape keys on the small
mouth ribbon of each head): RealityKit plays blend shapes from a USDZ
explicitly. For SceneKit I now have one data point: CI loaded the placeholder
model (a mouth ribbon with one blend shape, animated) with SceneKit on macOS,
and it came in as a morpher with one target plus an animation player for the
weights, next to the player for the skeleton. That is the placeholder, not a
real export, so the prototype also reports the morphers it finds in whatever
model it is given. The jaw bone
opens the mouth, so the face works without blend shapes; if SceneKit drops
them and the owner wants them, that is the reason to move to C.

**The file format is USDZ**: it is what SceneKit, RealityKit and Quick Look
all read, and the library measured it: the shapes, the whole skeleton (36
bones, face and hand bones included), one baked animation per file (a held
prop moves with the hand) and a held expression all survive, where glTF lost
the expression and split a carried prop into a second animation. (SceneKit does
not read glTF anyway.) One file per character per motion, plus a rest file.

## 3. The outline

What the library found: its outline is already an **inverted-hull shell** (a
grown copy with flipped faces and a dark material). It travels as geometry
under a **fixed, known material name**, but it only looks right if the viewer
hides the shell's front faces. Blender's USD export marks every mesh two-sided,
so a stock viewer draws the shell over the whole model in black; with that
material drawn **one-sided** the result matches the normal render. The shell's
width is fixed in the world: heavy close up, gone far away, as wide as the part
on thin parts.

| | The file's shell, drawn one-sided by the app | A screen pass drawn by the app |
|---|---|---|
| Needs from the file | the shell mesh under its known material name | nothing |
| What the app does | finds the material by name and turns two-sided off | dilates the model's silhouette in the finished picture |
| At different zooms | width in model units: heavy close, a flickering hairline far away | constant width in screen pixels |
| Thin parts | as wide as the part, swallows it | a part thinner than the line becomes line |
| Inner lines | none (silhouette only) | none either (silhouette only) in the prototype |
| With the skeleton | moves with the body | free: it reads the picture |
| In a stock viewer | black unless the file is changed | n/a |

I dropped my earlier idea of a depth-and-normals pass: in SceneKit a pass that
draws the scene with its own shader does not get the skeleton's skinning, so it
would show the rest pose over a moving body. The pass in the prototype reads
only the finished picture (the model against a known page colour), which skinning
does not touch, and draws a line of constant pixel width around the silhouette.
It gives the same kind of line as the shell (silhouette only), so the two
routes are directly comparable. Inner lines would need a second pass and are
left for later.

**A requirement to decide knowingly:** the screen pass is a Metal shader that
SceneKit can only run from the app's compiled shader library; SceneKit gives an
app no way to hand a technique a library built at run time. So a `.metal` file in
the app target is needed, and with it **the Metal Toolchain becomes a build
requirement on the owner's Mac** (`xcodebuild -downloadComponent MetalToolchain`;
his Mac's Xcode does not have it, which stopped the first prototype build). The
prototype therefore dropped the screen pass and tries a different app-drawn
outline that needs no `.metal` file: **the file's own shell, with its fixed width
replaced by a constant screen width** by a small shader modifier that SceneKit
compiles on the device (the sidecar says the shell's width, so the app can
subtract it). That keeps the library's shell as the only geometry, and the width
stays the same on screen at any zoom; it cannot outline a model that has no
shell, and I do not know yet whether SceneKit applies such a modifier after
skinning (the prototype answers it). If the screen pass is wanted later, the
cost is that toolchain download.

**Recommendation:** support both per model and compare on the phone: the
file's shell (one-sided) when the model has one, and the app-drawn
constant-width version of it (no `.metal` file), with the screen pass kept as an
option only if the owner accepts the toolchain. The prototype has both, and "none". Which is
the default is the owner's call after he has seen them; I expect the pass to
look steadier when zooming and the shell to look truer to the normal render.

## 4. The shading

The library has made two prototypes of the two-tone shade:

1. **Baked into the file** as a tiny two-colour texture per material, shown
   unlit. It matches the normal render from the front, but the shade is fixed to
   the model and turns with it.
2. **Flat colours plus a small sidecar JSON per model**: each material's two
   tones, the light direction, the switch point (normal · light crosses 0.071),
   the page and ground colours and the outline width. The app's own shader uses
   a light fixed to the view, so the lit side always faces the viewer.

The library recommends shipping the baked file by default, with the sidecar
beside it, and moving to the app's shader if the owner wants the shade to
follow the view. I agree and changed my default: **the app shows the file as
it is by default, and has its own toon shader for models that come with a
sidecar**. A model's colours come in as emission (one plain colour per
material), which the app shows unlit; the toon shader replaces that with two
flat tones split where normal · light crosses the switch point, antialiased by a
hair. A Look menu in the viewer switches between them on the same file (not
saved anywhere). Without a sidecar the app derives the dark tone by darkening
the colour. In the prototype the sidecar's name and shape are my guess (Part 7).

## 5. The face and head shapes

The worry was flat face shapes on the head. The library's heads are being
sculpted with flat planes; eyes, brows and mouth stay separate flat parts on
face bones, laid on those planes; a jaw bone opens the mouth; shape keys sit
only on the small mouth ribbon. So faces arrive as ordinary skinned geometry,
which every route above draws and animates. What this means for the app:

- Nothing face-specific is needed to draw them. The shell is a grown copy of
  the whole mesh, so features laid on planes sit inside it.
- The two name suffixes I proposed (`_nooutline`, `_decal`) are **not built**;
  the prototype will show whether features flicker against the head from
  grazing angles or poke through the shell, and only then is a depth bias or a
  fade worth adding.
- Blend shapes on the mouth ribbon are the one risk (Part 2): the prototype
  reports whether SceneKit sees them.

## 6. The background

- **Page colour:** from the sidecar (`page`) when there is one, else the system
  background, in light and dark. Dark appearance uses the sidecar's colour as
  given; the owner judges it on the phone. The outline colour is a fixed
  near-black unless the sidecar sets one.
- **Ground:** the library offers an optional ground disc and a flat contact
  shadow as **two named parts** (about 300 triangles together). The app does not
  draw its own disc: it shows or hides those parts (a switch in the Look menu,
  and a setting later). A model without them has no ground. (Whole sets are too
  heavy to ship, the library found.)
- **Camera:** orbits around the model's centre with the up axis fixed and the
  pitch limited, so the ground parts stay below; double tap or a button resets.
  The view is transparent over the page colour.

## 7. The feed: contract version 3

Version 3 is the main contract, with **models first**: a feed says
`"version": 3`, and the app reads **2 and 3**, so it does not go blank while
the library catches up. A v3 feed is a v2 feed plus a new item kind, `model`;
`sheet` and `shot` items keep their v2 shape unchanged, so the library can
publish models folder by folder and leave the rest as it is. A v2 feed (no
models) shows posters with "No model yet". (The index's shape is changing, so
the number changes with it.)

```json
{
  "id": "folder-hash", "kind": "model", "title": "Example figure",
  "created": "2026-12-05T10:00:00Z", "revision": 2,
  "subject": "Example character", "tags": ["character"],
  "thumb": { "path": "thumbs/<id>-<hash>.jpg", "width": 480, "height": 480 },
  "look": { "path": "models/example-figure/look.json",
            "type": "application/json", "bytes": 1800, "version": "5d0e77a1c2b9" },
  "models": [
    {
      "id": "file-hash", "title": "Example figure", "revision": 2,
      "file": { "path": "models/example-figure/example-figure.usdz",
                "type": "model/vnd.usdz+zip", "bytes": 1400000, "version": "9f2c41aa07be" },
      "thumb": { "path": "thumbs/<id>-<hash>.jpg", "width": 480, "height": 480 },
      "view": { "yaw": 30, "pitch": 10 },
      "look": null,
      "motions": [
        { "id": "walk", "title": "Walk", "duration": 1.0, "fps": 24, "loops": true,
          "file": { "path": "models/example-figure/example-figure_walk.usdz",
                    "type": "model/vnd.usdz+zip", "bytes": 1450000, "version": "1a7be0c3d455" } }
      ],
      "previous": []
    }
  ],
  "pages": []
}
```

- An **item** is a tile: one model, or a **set** of related models (options
  to compare), with a cover `thumb`, a `revision` that rises with anything in it,
  and optional `subject` and `tags` for grouping (design.md 8). `models` may be
  empty: the item is then a poster with "No model yet".
- A **model** is one USDZ rest file (the static pose). Each **motion is a
  complete USDZ** (mesh, materials and that one animation) because one USD stage
  binds one animation to a skeleton and merging animations in the app is not
  reliable; the cost is the mesh bytes repeated per motion. `motions` may be
  empty. `view` is the optional starting camera. `previous` lists earlier
  exports for Compare (optional; as in v2, newest first).
- **`look`** is the sidecar (below): on the item (one `look.json` for the
  folder) or on a model, which overrides it. Both optional: a model without
  one is shown as the file is.
- **`pages`** are optional companions in the v2 shape: stills (a contact sheet)
  and, under decision 1 answer A, clips (a finished shot of this character).
  They open in the picture viewer and the clip player the app already has.
- `file.version` and `revision` work exactly as for sheets (design.md 2.3): a
  re-exported model in place gets a new version, the item's revision rises, it is
  "new" again, and the phone fetches the file again.
- **Tools:** `feedlib.py` builds `model` items (posters by the same hashing
  rule), `check_feed.py` learns version 3: files exist, size and version match,
  each file is a valid USDZ (an uncompressed zip, entries aligned to 64 bytes, a
  USD layer first), motions have durations, posters exist, plus the existing ETag
  and range checks on a URL. `docs/feed-schema.json` gains the model definition
  behind `version: 3`.

**The sidecar (the library's real shape):** one `look.json` per folder, beside
the models (not one per model). Top level: `style` (text), `background` and
`ground` (`[r, g, b]`, 0 to 1, **linear**: `colour_space` says so), `outline_width`
(the shell's width, in model units), `light_towards_view` (`[x, y, z]`, a
direction in **view space**, which is what the app uses; `light_space` says
`view`), `light_towards` (the authoring world's direction, Z up, for
reference only), `light_dot_step` (about 0.0714), `note` (text), and
`materials`: `{ "<material name>": { "base": [r, g, b], "shade": [r, g, b],
"light_dot": number } }`, where `base` is the lit tone and `shade` the shadow
tone. The reader (in the Kit, with tests) ignores unknown fields, derives a
shade when one is missing, and still accepts my earlier guessed shape. The
app looks for the model's own `look`, then the item's, and, for a loose URL,
`<model>.json` then `look.json` in the folder.

## 8. The placeholder model

A script (`feedtools/make_placeholder_model.py`, standard library only; it
writes the files itself, no Blender or USD tools) makes **Example figure**, in
the shape the library's exports have: a body and a head, a thin fin on the
head (the thin-part case), two flat discs on the head as eyes, flat colours
written as emission, a three-bone skeleton, one 24 fps swing, a small mouth
ribbon with a blend shape, a shell mesh under a material named `Outline` with
every mesh marked two-sided (as Blender's exporter does), and two ground parts
(`ground_disc`, `ground_shadow`). It writes the rest file, a motion file and a
sidecar. Tests check the zip (uncompressed, entries aligned to 64 bytes, the
USD layer first) and the USD text on Linux; a macOS CI step loads the file with
SceneKit and prints what it found (meshes, animation players, morphers,
materials). The prototype bundles the motion file and its sidecar so it needs
nothing private. The real shell, ground and sidecar names the library uses are
to be confirmed; the prototype matches names loosely (below) and reports what it
matched.

## 9. What the library measured (and what is still open)

Measured with Blender's own exporters, re-imported and rendered beside the
normal render: USDZ carries the shapes, the 36-bone skeleton, one baked
animation per file and a held expression; glTF does not. A material's shader
network does not travel in either format (everything arrives white); one plain
flat colour per material written as emission does. The outline is an
inverted-hull shell under a known material name that needs one-sided drawing. A
character is about 30k triangles and 1.2 to 1.5 MB per USDZ. Heads are moving to
sculpted flat planes with separate face parts on face bones, a jaw bone and
shape keys on the mouth ribbon only. The library recommends shipping the baked
file by default, with the sidecar beside it.

Still open, and needed before milestone 1 is final: the real names of the shell
material, the ground parts and the sidecar, and its exact shape; whether the
baked two-colour texture arrives as an image the app can use; whether
SceneKit shows the blend shapes (the prototype answers).

## 10. Milestones

Done on `main`, each its own PR (1: #22 and #23, 2: #24, 3: #25, 4: #26,
5: #27; 6 needed no code beyond 3: the Shots tab is second and a model item's
`pages` open from its menu).
"Check" is what needs the owner on the phone. Milestone 0 is done, on `proto-3d`:
the prototype (Settings, "3D prototype") with the switches for the outline and
shading routes; it is waiting for the owner's report from the phone, which can
change the defaults below.

1. **Contract and fixtures**, no screens: schema v3 (models, sets, `look`,
   `pages`), the Kit's feed types reading 2 and 3 (a v2 feed unchanged), the
   placeholder generator extended to a set of two models with a motion each and a
   v2 feed beside it, `check_feed.py`, the SceneKit load check in CI (kept from
   the prototype). *Check:* the owner session runs `check_feed.py` on a feed with
   placeholder models.
2. **The viewer, promoted from the prototype**: the controller and look types
   move into the Kit and the app target as the model viewer, opened from the
   cache by a file's path and version; defaults taken from the library's
   recommendation unless the phone shows otherwise (the file's shell one-sided,
   shade as in the file, ground optional); the prototype's other routes behind
   **Look (debug)** in Settings; the throwaway screen goes. *Check:* the look on a
   real model once the library has one in the feed.
3. **Models home**: the grid as the first tab, posters, grouping, "New", "Has
   model", "No model yet" tiles for v2 sheets and shots, the Sheets tab removed,
   sets (swipe between, camera carried over), pinning, prefetch rules, cache
   accounting, open offline. *Check:* open a pinned model with no connection; a v2
   feed still fills the grid.
4. **Motions**: picker, play, loop, scrub, step, speed, sharing the clip
   player's control bar through `PlaybackControlling`. *Check:* a walk cycle
   scrubs and steps on the phone (the prototype's open question).
5. **Compare for models**: two models or two revisions, one camera, one clock.
   *Check:* two options of a set turned and stepped together.
6. **Shots, as decision 1 says.** A: the Shots tab moves to second place and gets
   its "Shot" companion link from models. B: the shot and clip code is removed.
7. **Polish from what the real models show**: decal fade, line tuning, the system
   viewer button, iPad layout if accepted, the loser of the debug routes deleted.

## 11. What the library has to publish for the first real version

For the library project; the owner session carries it. The owner has seen a
test folder; the first real version needs **every character, head, hand and
prop** and their motions.

1. **Per item, a folder under `models/<name>/`** with the rest file
   `<name>.usdz` and a poster `<name>.png` (rendered with the look, 480 px or
   larger, the model's default angle). One model in the folder is a single
   model. A **set** is a folder with **one subfolder per model**
   (`models/<name>/<option>/<option>.usdz`, `<option>.png`), the subfolder
   names being the options' titles.
2. **Motions** as `<model>_<motion>.usdz` beside the rest file (what the test
   folder does): the same skeleton and mesh as the rest file, one baked
   animation, at 24 fps or whatever it is, with the duration and loop flag
   readable by the feed generator (in `look.json` as a `motions` map
   `{ "walk": { "duration": 1.0, "fps": 24, "loops": true } }`, or in a
   `motions.json`; the library's choice, tell me which).
3. **One `look.json` per folder**, the real shape above including
   `colour_space`, `light_space` and `light_towards_view`; plus the **names the
   app should match**: the shell's material name, the two ground parts' names
   (the prototype guesses "outline" or "shell" in the material name, and
   "ground" or "shadow" in a node or material name, and reports what it matched).
4. **Grouping facts** in whatever the generator reads: `subject` (the character,
   so a character's body, head, hand and props sit under one heading), `tags`
   (`character`, `head`, `hand`, `prop`, `motion`), `created`. A set is simply a
   folder with several models.
5. **Sizes and a total.** The phone fetches only what is opened, but I need the
   number: how many models, how many motions, total megabytes. At 1.4 MB a file,
   1,000 files is 1.4 GB, which the cache's 2 GB default can hold but should not
   have to; if it is large, ship rest files and common motions first.
6. **Optional:** `before/` exports for Compare (decision 5); a companion contact
   sheet or shot of the same character (becomes `pages`).
7. **Shots:** under answer A nothing changes. Under B they go; later, a "scene"
   export (set, camera, characters, timing as USDZ) would bring them back as
   models.

## Owner decisions

Most of the first list are taken as recommended; they stay open to be changed.
Only the second list needs an answer to proceed.

**Open:**

1. **Finished shots.** Recommend A: 3D for everything except finished shots,
   which stay video in a second tab. *Alternative B:* nothing but 3D, shots leave
   the app until the library can export scenes (Part 1.1).
2. **Sheets tab.** Recommend: it goes in both cases; sheets appear as "No model
   yet" tiles in the Models grid until they become models.
3. **Outline.** Recommend: the file's shell drawn one-sided by default; the
   constant-width app hull stays behind the debug switch until you have seen both
   on the phone. A true screen pass would make the Metal Toolchain a build
   requirement on the Mac: **your call, only if the hull is not good enough.**
4. **Library's folder convention** (Part 11): set = folder of subfolders; motions
   beside the rest file; one `look.json` per folder. Tell me if the library
   prefers another and I will read that.
5. **Before and after for models** (Compare of two revisions): needs the library
   to keep `before/` exports. Recommend: yes if it is cheap, never required.
6. **Blend shapes.** Recommend: SceneKit unless the phone shows it drops a real
   mouth ribbon *and* you want it; then RealityKit.

**Taken as recommended** (change any of them): SceneKit behind a small protocol
(RealityKit can replace it); USDZ only, one file per motion; baked file as the
default with the app's toon look as an option; faces and heads as ordinary
skinned parts; background the sidecar's page colour, ground parts optional,
orbit with limited pitch; whole-file fetch under the 2 GB cache, pinning as for
clips, no prefetch of models above 25 MB or on a metered connection.
