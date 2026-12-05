# animation-viewer: 3D models (design)

Status: **proposed, not accepted** (issue #16). Nothing in this document is
built; no app code goes on `main` until the owner accepts it. It extends
[design.md](design.md) (the feed contract, the cache, the player) and does not
change what is built.

The owner's request: turn a character with a finger and see it from every
side, still looking like the library's flat-colour, dark-outline cartoon style,
on a sensible background. He raised two worries about the look: the **outline
and flat two-tone shading** may not travel with a model file, and the **faces
are flat shapes on the front of the head**.

No model, picture or name from the library appears here. Examples are made up
("Example figure"). What the library can export and how much of the look it can
bake in is being measured on the owner side; Part 9 lists what I am waiting
for. Everything below about Apple's frameworks is from my knowledge of them, not
from running them (no Swift on this machine); where I am unsure I say so, and
milestone 0 is a throwaway prototype that settles those points on the phone
before anything is built for real.

## 1. Approach in one paragraph

A model is a third kind of item beside sheets and shots: a **USDZ file in the
feed** (with a skeleton animation inside, when it has one), shown by a SceneKit
view the app owns. The app draws the look itself (two-tone toon shading that
follows a light that travels with the camera, an outline drawn as a screen
pass, a plain background with a soft ground disc), so the library does not have
to bake anything, and it can still bake the look into the file and tell the app
to show it as it is. One finger orbits, a pinch zooms, two fingers pan, a double
tap resets. A model with motions gets the same scrub, step, speed and loop
controls as the clip player.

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
| Outline in the app | No (only a baked shell) | Yes: `SCNTechnique` screen pass, or a hull node | Possible, less trodden (post-process callback) | Yes |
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

**The file format is USDZ**: it is what SceneKit, RealityKit and Quick Look
all read, and a skeleton plus its animation can ride inside it. (SceneKit does
not read glTF. If the library exports glTF it has to convert; that is on the
owner side.)

## 3. The outline

| | Baked shell (library) | Hull drawn by the app | Screen pass drawn by the app |
|---|---|---|---|
| What | A second copy of the mesh, faces flipped, pushed out along its normals, black unlit, inside the file | Same shell, made by the app at load | An edge filter over the picture (depth and normals, or an object-id mask) |
| Works in any viewer | Yes (also Quick Look) | No | No |
| At different zooms | Width is in model units: a hairline (flickering) when small, fat when close | Can be made constant in screen pixels in the shader | Constant in screen pixels, easy to scale gently with zoom |
| Thin parts (hair, fingers, fins) | Shell thicker than the part swallows it; sharp edges tear unless normals were smoothed | Same, and the app must smooth normals itself | A part thinner than the line becomes line, which reads as ink; very fine parts shimmer |
| Inner lines (creases, the nose, a face shape) | No: silhouette only | No | Yes, where depth or normals jump |
| With a skeleton | Moves with it (skinned like the body) | Needs the shell skinned like the body: fiddly in SceneKit | Free: it only reads the picture |
| Extra cost | Doubles triangles and file size | Draw calls ×2 | One extra pass; antialiasing needs care |

**Recommendation:** the app draws a **screen pass** by default (it needs
nothing from the file, copes with skinned models and gives constant line width),
and the app also **shows a baked shell untouched** when the model says
`outline: "baked"`, so the library can hand-tune line weight if it prefers.
I expect the screen pass to need tuning (grazing angles can speckle; fine parts
can shimmer); that tuning is what prototype 0 is for. A model can also say
`outline: "none"`.

## 4. The shading

- **Baked, unlit**: the file carries the final flat colours; the app switches
  lighting off and shows them. The same picture in every viewer. The shadow
  side is *painted on the model*, so when you turn it the shaded side turns
  with it (like a pre-rendered turntable).
- **Computed in the app (toon)**: two flat tones from the base colour, split at
  a threshold of `normal · light` with a hard (slightly antialiased) edge. The
  light is fixed relative to the camera (up and to one side of it), so the lit
  side always faces you however you turn the model and the cartoon read stays
  put. The dark tone is the base colour darkened and a little shifted; a file
  that carries its own second tone can win later.

**Recommendation:** computed toon is the default. The app supports both, per
model (`look.shading`: `"toon"` or `"baked"`), and the viewer has a small
**Look** menu (Shading: as the file / toon; Outline: as the file / app / off)
that is only for comparing and is not saved in the feed. That is how the library
can try each, with the same file, on the phone.

## 5. The face and head shapes

The worry: faces are flat shapes laid on the front of the head. In 3D those
look wrong from the side or back (they float, cut into the head, get their own
outline, and the shading across them is wrong). Options, and who does what:

1. **Features as real geometry on the head** (a slight bump or an inset
   surface, bound to the head bone), with the head's **normals baked from a
   smooth sphere or ellipsoid** (normal transfer, a standard cartoon trick) so
   the toon boundary crosses the face cleanly. Works in every viewer. The
   library's side; the most robust.
2. **Flat decal planes**, a hair above the head. Cheapest for the library. The
   app can help: hide or fade a decal when it faces away (`_decal` in its name),
   push it toward the camera by a depth bias so it does not flicker against the
   head, and keep it out of the outline (`_nooutline`). Edges of decals still
   show from grazing angles.
3. **A texture on the head** (UV): turns correctly, but is stretched near the
   edges and loses the crisp vector look unless the texture is large.

**Recommendation:** 1 where the library can; 2 as a fallback with the app
help. The app's side is small and file-driven: **two name suffixes** on meshes
or materials, because names survive every converter: `_nooutline` (the app
draws no outline from this part) and `_decal` (fade it when facing away, bias
its depth). Nothing in the app is specific to faces.

## 6. The background

- **Page colour:** the system background (light and dark appearance follow the
  phone), so it matches the rest of the app. A model may suggest its own pair
  (`look.background.light` / `.dark`, hex) when its colours need it, for
  example a pale model that vanishes on white. The viewer's Look menu can switch
  to the model's pair or back. The outline colour is a fixed near-black; in dark
  appearance the page is a mid-dark grey, not black, so the outline stays
  visible. (To be judged on the phone.)
- **Ground:** a flat, soft **disc** under the model (a radial blob, not a real
  shadow, so it stays flat and cheap), sized from the model's bounds, and fixed
  while the camera orbits. No floor plane or grid by default.
- **Camera:** orbits around the model's centre with the up axis fixed, pitch
  limited (about -10 to 80 degrees) so the ground disc stays below; a starting
  yaw and pitch can come from the feed (`view`), else three-quarter from the front.
  The view is transparent over a SwiftUI background; nothing is drawn outside
  the model except the disc.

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
    "look":  { "shading": "toon", "outline": "app",
               "background": { "light": "#f2f2f7", "dark": "#2b2b30" } },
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
- `look`, `view` and `background` are all optional; absent means toon, app
  outline, system background, three-quarter view. The poster `thumb` is
  rendered by the library (the app cannot draw one without downloading the
  model); a placeholder icon is used if it is absent.
- `file.version` and `revision` work exactly as for sheets (design.md 2.3): a
  re-exported model in place gets a new version, the item's revision rises, it
  is "new" again, and the phone fetches the file again.
- **Folder convention** for the generator (to be confirmed against what the
  library exports): `models/<name>/` is one item; the `.usdz` named like the
  folder is the model; `<name>_<motion>.usdz` are its motions; `poster.png` or
  `poster.jpg` is the poster. The generator reads an optional `look.json` in the
  folder for `look`, `view` and `background`. Loose `.usdz` files are items of
  their own.
- **Caching:** a model is fetched **whole** (USDZ is a zip and cannot start
  from a range read), with a progress bar, then kept under the same full-file
  cache as sheets and clips and the same 2 GB limit, keyed by path and version.
  Tapping a model shows the poster at once and the model when ready. Motions are
  fetched when chosen. **Pinning** works as for clips (the model and the
  motions that were fetched). **Prefetch** of new items skips models over a size
  limit (default 25 MB, a setting) and never fetches them on a metered
  connection. **New** is the same revision rule and badge as everywhere.
- **Tools:** `feedlib.py` builds `model` items (poster thumbnails by the same
  hashing rule), `check_feed.py` learns version 3: file exists, size and
  version match, the file is a valid USDZ (an uncompressed zip, entries aligned
  to 64 bytes, a USD layer first), motions have durations, the poster exists,
  plus the existing ETag and range checks on a URL. `docs/feed-schema.json`
  gains the model definition behind `version: 3`.

## 8. The placeholder model

A script (extending `make_placeholder_feed.py`, standard library only; it
writes the files itself, no Blender or USD tools) makes **Example figure**: a
capsule body, a sphere head, a thin fin on the head (the thin-part case), two
flat discs on the head named `face_eyes_decal_nooutline` (the face case), flat
colours, a two-bone skeleton, and one 24 fps swing motion as a second USDZ,
plus a poster drawn with ffmpeg. It is a USD text layer in a hand-written,
aligned, uncompressed zip. Tests check the zip and the USD text on Linux; a
macOS CI step loads it with SceneKit and counts meshes and animations, so the
file is proved to open where it matters. A deliberately bad variant (wrong
alignment, missing file) goes in the existing broken-feed variants.

## 9. What I am waiting for from the library side

Not needed to review this, needed before milestone 1 is final: the export
format and whether a skeleton animation survives it; how colour is stored
(textures, vertex colours, materials); typical file size and motion count; what
it can bake (outline shell, flat tones, smoothed head normals); and how a face
is made today. If the answers change a recommendation above (for example, if
the library can only export glTF, or only static models), I will revise this
document before building.

## 10. Milestones

Each is its own PR, as before; "check" is what needs the owner on the phone.

0. **Throwaway prototype**, on a branch, not merged. A SceneKit view of a model
   built in code (capsule, sphere, thin fin, face discs, two bones, no file),
   with the toon shader, the screen-pass outline against a hull, the
   background and disc, and the Look menu. It answers: does the outline hold at
   zoom and on the thin fin, does the toon look right turning, can a motion be
   scrubbed and stepped. *Check:* install with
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
3. **Outline.** Recommend: a screen pass by default, a baked shell shown as it
   is when the model says so, "none" available. *Alternative:* require a baked
   shell from the library (works anywhere, but line weight shifts with zoom).
4. **Shading.** Recommend: toon computed in the app with a camera-relative
   light, and baked-unlit supported per model, with a Look menu to compare.
   *Alternative:* baked only (a fixed shadow side, nothing for the app to do).
5. **Faces and heads.** Recommend: the library builds features as geometry with
   normals baked from a smooth head, decal planes as a fallback; the app
   understands two name suffixes (`_nooutline`, `_decal`). *Alternative:* faces
   as a texture.
6. **Background.** Recommend: system page colour in light and dark, an optional
   per-model pair, a flat soft ground disc, orbit with limited pitch.
   *Alternatives:* the feed's colour only; a floor plane with a real shadow.
7. **The feed.** Recommend: contract version 3 with kind `model`, optional
   `look`, `view` and `motions`, the app reading 2 and 3, a folder convention
   (`models/<name>/`, motions as `<name>_<motion>.usdz`, `poster.png`, optional
   `look.json`). *Alternative:* keep version 2 with the new kind (old apps would
   skip it, but the shape changes, so I would rather say so).
8. **Size and cache.** Recommend: whole-file fetch with progress, under the
   existing 2 GB cache, pinning as for clips, no automatic prefetch above 25 MB
   or on a metered connection. *Alternative:* never prefetch models.
9. **Where it lives in the app.** Recommend: a third tab, Models, with the same
   grouping, search, "new" and pinning. *Alternative:* models inside the sheet
   or shot an item belongs to (needs a link between them the feed does not have).
10. **Prototype first.** Recommend: yes, milestone 0, before the contract is
    built, because the outline, the toon look and scrubbing are exactly what I
    cannot judge without a phone. *Alternative:* skip it and build milestones
    1 to 3 straight, accepting that the first look may need rework.
