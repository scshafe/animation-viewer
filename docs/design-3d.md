# animation-viewer: 3D models (design)

Status: **proposed, not accepted** (issue #16). No app code goes on `main`
until the owner accepts it. Revised after the library's findings (Part 9); a
throwaway prototype of milestone 0 is on the branch `proto-3d`, never to be
merged. It extends
[design.md](design.md) (the feed contract, the cache, the player) and does not
change what is built.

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

## 1. Approach in one paragraph

A model is a third kind of item beside sheets and shots: a **USDZ file in the
feed** (with a skeleton animation inside, when it has one, and a small sidecar
JSON beside it), shown by a SceneKit view the app owns. The app shows the file
as the library made it (flat colours, the shell outline drawn one-sided, the
ground parts), and can instead draw the look itself: two-tone toon shading that
follows a light fixed to the view, and an outline of constant screen width. One
finger orbits, a pinch zooms, two fingers pan, a double tap resets. A model with
a motion gets the same scrub, step, speed and loop controls as the clip player.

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

Additive, and honest about the version: a feed with models says `"version": 3`;
the app reads **2 and 3** (a v2 feed has no models and works as today). (Old
apps skip unknown kinds, so a model kind inside v2 would be tolerated, but the
shape of the index is changing, so the number changes with it.)

```json
{
  "id": "folder-hash", "kind": "model", "title": "Example figure",
  "created": "2026-12-05T10:00:00Z", "revision": 2,
  "thumb": { "path": "thumbs/<id>-<hash>.jpg", "width": 480, "height": 480 },
  "model": {
    "file":  { "path": "models/example-figure/example-figure.usdz",
               "type": "model/vnd.usdz+zip", "bytes": 4210000, "version": "9f2c41aa07be" },
    "sidecar": { "path": "models/example-figure/example-figure.json",
                 "type": "application/json", "bytes": 1800, "version": "5d0e77a1c2b9" },
    "view":  { "yaw": 30, "pitch": 10 },
    "motions": [
      { "id": "walk", "title": "Walk", "duration": 1.0, "fps": 24, "loops": true,
        "file": { "path": "models/example-figure/example-figure_walk.usdz",
                  "type": "model/vnd.usdz+zip", "bytes": 4290000, "version": "1a7be0c3d455" } }
    ]
  },
  "subject": "…", "tags": ["…"]
}
```

- `file` is the static model (rest pose). Each **motion is a complete USDZ**
  (mesh, materials and that one animation), because one USD stage binds one
  animation to a skeleton and merging animations in the app is not reliable.
  The cost is the mesh bytes repeated per motion; if that hurts, the library can
  ship fewer motions. `motions` may be empty.
- `sidecar` and `view` are optional. The **sidecar** is the library's small
  JSON beside the model: per-material tones, light direction, switch point,
  page and ground colours, outline width. Its real name and shape are still
  to be confirmed; the prototype reads a guess (below) leniently, ignoring
  what it does not know, and the schema will follow what the library writes.
  The poster `thumb` is rendered by the library; a placeholder icon is used if
  it is absent.
- `file.version` and `revision` work exactly as for sheets (design.md 2.3): a
  re-exported model in place gets a new version, the item's revision rises, it
  is "new" again, and the phone fetches the file again.
- **Folder convention** for the generator (to be confirmed against what the
  library exports): `models/<name>/` is one item; the `.usdz` named like the
  folder is the rest file; `<name>_<motion>.usdz` are its motions; `poster.png`
  or `poster.jpg` is the poster; `look.json` is the sidecar for the folder. Loose `.usdz` files are items of
  their own.
- **Caching:** a model is fetched **whole** (USDZ is a zip and cannot start
  from a range read), with a progress bar, then kept under the same full-file
  cache as sheets and clips and the same 2 GB limit, keyed by path and version.
  Tapping a model shows the poster at once and the model when ready. Motions are
  fetched when chosen. At 1.2 to 1.5 MB per character (about 30k triangles) the
  size is small; the limits below are cheap insurance. **Pinning** works as for clips (the model and the
  motions that were fetched). **Prefetch** of new items skips models over a size
  limit (default 25 MB, a setting) and never fetches them on a metered
  connection. **New** is the same revision rule and badge as everywhere.
- **Tools:** `feedlib.py` builds `model` items (poster thumbnails by the same
  hashing rule), `check_feed.py` learns version 3: file exists, size and
  version match, the file is a valid USDZ (an uncompressed zip, entries aligned
  to 64 bytes, a USD layer first), motions have durations, the poster exists,
  plus the existing ETag and range checks on a URL. `docs/feed-schema.json`
  gains the model definition behind `version: 3`.

**The sidecar (the library's real shape):** one `look.json` per folder, beside
the models (not one per model). Top level: `style` (text), `background` and
`ground` (`[r, g, b]`, 0 to 1), `outline_width` (the shell's width, in model
units), `light_towards` (`[x, y, z]`), `light_dot_step` (about 0.0714), `note`
(text), and `materials`: `{ "<material name>": { "base": [r, g, b], "shade":
[r, g, b], "light_dot": number } }`, where `base` is the lit tone and `shade` the
shadow tone. Still open with the library: whether the colour triples are linear
or sRGB, and which space `light_towards` is in. The reader (in the Kit, with
tests) ignores unknown fields, derives a shade when one is missing, and also
still accepts my earlier guessed shape; the prototype has switches for both open
questions (sRGB or as given; light fixed to the view or a world direction).
The app looks for `<model>.json` first, then `look.json` in the model's folder.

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

Each is its own PR, as before; "check" is what needs the owner on the phone.

0. **Throwaway prototype**, built, on the branch `proto-3d`, never merged: a
   debug screen (Settings, "3D prototype") that loads one USDZ from a pasted
   URL, or the bundled placeholder, plus its sidecar if present; orbit, zoom,
   reset; play, scrub and step; switches for the outline (file shell one-sided /
   the other side / app constant-width hull / none), the shading (as in the file / app toon) and the ground. It
   answers: does the outline hold at zoom and on thin parts, does the toon look
   right turning, can a motion be scrubbed and stepped, does SceneKit see the
   blend shapes. *Check:* install with
   `scripts/phone-install-helper.sh run --ref <branch>`; say what it looks like.
1. **Contract and fixtures**, no screens: schema v3, generator, placeholder
   model, `check_feed.py`, the Kit's model types and tests, the SceneKit load
   check in CI. *Check:* the owner session runs `check_feed.py` on a feed with a
   placeholder model.
2. **The viewer**: a model opened from a hard-wired list, USDZ loaded from the
   cache, orbit, zoom, pan, reset, background and disc, shading and outline as
   decided, the Look menu. *Check:* the look on a real model once the library has
   one in the feed.
3. **Motions**: picker, play, loop, scrub, step, speed, sharing the clip
   player's control bar through the existing `PlaybackControlling`. *Check:* a
   walk cycle scrubs and steps on the phone.
4. **In the app**: the Models tab (or section), badges, "new", pin, prefetch
   rules, cache accounting, offline open. *Check:* open a pinned model with no
   connection.
5. **Polish from what the real models show**: decal fade, line tuning, the
   system viewer button, iPad layout if accepted.

## Owner decisions

Each has my recommendation first. Each can be answered "agreed" or changed.

1. **How the app draws a model.** Recommend: our own SceneKit view behind a
   small protocol (so RealityKit can replace it), not the system viewer.
   *Alternatives:* the system viewer (least code, but the whole look must be in
   the file and it cannot scrub); RealityKit now (not deprecated, more to build
   and I am less sure of its scrubbing).
2. **File format.** Recommend: USDZ only, one complete file per motion.
   *Alternatives:* glTF (SceneKit cannot read it; the library would convert);
   one file with all motions (not reliable to play).
3. **Outline.** Recommend: support both and decide after the prototype: the
   file's shell drawn one-sided by the app, and the same shell at a constant
   screen width (no `.metal` file), plus "none". A true screen pass would make
   the Metal Toolchain a build requirement on the Mac: **your call, only if the
   hull is not good enough.** *Alternative:* only the file's
   shell (works with the library as it is; width shifts with zoom).
4. **Shading.** Recommend: as the library suggests, the baked file by default,
   with the app's toon shader for models that carry a sidecar, and a Look menu to
   compare on the same file. *Alternative:* toon only (shade follows the view,
   needs the sidecar for every model).
5. **Faces and heads.** Recommend: nothing face-specific in the app; they are
   ordinary skinned parts. Add a depth bias or fade only if the prototype shows
   flicker. *Alternative:* the two name suffixes I first proposed.
6. **Background.** Recommend: the sidecar's page colour (else the system's), the
   library's two ground parts shown or hidden by a switch, orbit with limited
   pitch. *Alternatives:* a disc drawn by the app; a floor plane with a real
   shadow.
7. **The feed.** Recommend: contract version 3 with kind `model`, optional
   `sidecar`, `view` and `motions`, the app reading 2 and 3, a folder convention
   (`models/<name>/`, motions as `<name>_<motion>.usdz`, `poster.png`, one
   `look.json` for the folder). *Alternative:* keep version 2 with the new kind (old apps would
   skip it, but the shape changes, so I would rather say so).
8. **Size and cache.** Recommend: whole-file fetch with progress, under the
   existing 2 GB cache, pinning as for clips, no automatic prefetch above 25 MB
   or on a metered connection. *Alternative:* never prefetch models.
9. **Where it lives in the app.** Recommend: a third tab, Models, with the same
   grouping, search, "new" and pinning. *Alternative:* models inside the sheet
   or shot an item belongs to (needs a link between them the feed does not have).
10. **Prototype first.** Done (branch `proto-3d`): the owner judges the look on
    the phone before the contract is built. After it, the decisions above are
    confirmed or changed, and milestone 1 starts.
11. **Blend shapes.** Recommend: keep SceneKit (it imported the placeholder's
    blend shape, part 2) unless the prototype shows it drops a real model's
    mouth-ribbon shapes *and* the owner wants them; then move to RealityKit. *Alternative:* RealityKit from the start.
