#!/usr/bin/env python3
"""Write a placeholder 3D model ("Example figure") as USDZ, standard library only.

It has the shapes of the library's real exports, so the prototype and the checks
need nothing private: flat colours written as emission, a three-bone skeleton,
a thin fin, two flat eye discs, a small mouth ribbon with one blend shape, an
inverted-hull shell under a material named "Outline" with every mesh marked
two-sided (as Blender's exporter does), and two ground parts.

    python3 feedtools/make_placeholder_model.py <outdir>

writes placeholder-figure.usdz (rest pose), placeholder-figure_swing.usdz (the
same with a 24 fps swing) and one look.json for the folder, as the library does. Output is
deterministic, so a copy committed in the app can be compared with a fresh one.
"""
import json
import math
import struct
import sys
import zlib
from pathlib import Path

NAME = "placeholder-figure"
JOINTS = ["root", "root/spine", "root/spine/head"]
REST_LOCAL = [(0, 0, 0), (0, 0.55, 0), (0, 0.6, 0)]
BIND_WORLD = [(0, 0, 0), (0, 0.55, 0), (0, 1.15, 0)]
FPS = 24
FRAMES = 24

# One flat colour per material, as (light, shade) tones for the sidecar.
MATERIALS = {
    "Body": ("#e8b04a", "#b8832a"),
    "Head": ("#f0c9a0", "#c79a72"),
    "Fin": ("#d6504a", "#9e342f"),
    "Eye": ("#1c1c22", "#1c1c22"),
    "Mouth": ("#8a2a3a", "#6a1c2a"),
    "Ground": ("#cfd2d8", "#cfd2d8"),
    "GroundShadow": ("#a9adb6", "#a9adb6"),
    "Outline": ("#14141a", "#14141a"),
}


def rgb(hex_color):
    """The colour as sRGB channels, 0 to 1."""
    return tuple(int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5))


def linear(hex_color):
    """The same colour scene-linear (the library's files are linear)."""
    return tuple(v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in rgb(hex_color))


def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def norm(v):
    n = math.sqrt(dot(v, v)) or 1.0
    return (v[0] / n, v[1] / n, v[2] / n)


class Mesh:
    def __init__(self, name, material, joint=None):
        self.name, self.material = name, material
        self.points, self.normals, self.tris = [], [], []
        self.weights = []          # (joint indices (2), weights (2)) per point
        self.joint = joint
        self.skinned = joint is not None
        self.blend = None          # (name, offsets)

    def add_point(self, p, n, w):
        self.points.append(p)
        self.normals.append(n)
        self.weights.append(w)
        return len(self.points) - 1

    def add_tri(self, a, b, c, outward=True):
        pa, pb, pc = self.points[a], self.points[b], self.points[c]
        g = cross(sub(pb, pa), sub(pc, pa))
        if dot(g, g) < 1e-14:
            return
        avg = tuple(sum(self.normals[i][k] for i in (a, b, c)) for k in range(3))
        if (dot(g, avg) < 0) == outward:
            b, c = c, b
        self.tris.append((a, b, c))


def body_weight(y):
    t = min(max((y - 0.1) / 1.0, 0.0), 1.0)
    return ((0, 1), (1 - t, t))


def ellipsoid(mesh, centre, radii, weight_fn, rings=10, segs=16):
    base = len(mesh.points)
    for i in range(rings + 1):
        th = math.pi * i / rings
        for j in range(segs):
            ph = 2 * math.pi * j / segs
            d = (math.sin(th) * math.cos(ph), math.cos(th), math.sin(th) * math.sin(ph))
            p = (centre[0] + radii[0] * d[0], centre[1] + radii[1] * d[1], centre[2] + radii[2] * d[2])
            n = norm((d[0] / radii[0], d[1] / radii[1], d[2] / radii[2]))
            mesh.add_point(p, n, weight_fn(p[1]))
    for i in range(rings):
        for j in range(segs):
            a = base + i * segs + j
            b = base + i * segs + (j + 1) % segs
            c = base + (i + 1) * segs + j
            d = base + (i + 1) * segs + (j + 1) % segs
            mesh.add_tri(a, c, b)
            mesh.add_tri(b, c, d)


HEAD_W = ((2, 2), (1.0, 0.0))


def build_meshes():
    meshes = []
    body = Mesh("Body", "Body", 1)
    ellipsoid(body, (0, 0.6, 0), (0.3, 0.5, 0.22), body_weight)
    head = Mesh("Head", "Head", 1)
    ellipsoid(head, (0, 1.35, 0), (0.25, 0.25, 0.25), lambda y: HEAD_W)
    meshes += [body, head]

    # A thin fin: a plate 1 cm thick, the thin-part case for the outline.
    fin = Mesh("Fin", "Fin", 1)
    outline = [(0, 1.58, -0.04), (0, 1.9, -0.14), (0, 1.56, -0.2)]
    for side in (1, -1):
        idx = [fin.add_point((side * 0.005, p[1], p[2]), (side, 0, 0), HEAD_W) for p in outline]
        fin.add_tri(*idx, outward=True)
    meshes.append(fin)

    # Two flat eye discs laid on the head.
    eyes = Mesh("face_eyes", "Eye", 1)
    for sx in (-0.09, 0.09):
        cy = 1.38
        z = math.sqrt(0.25 ** 2 - sx ** 2 - (cy - 1.35) ** 2) + 0.004
        c = eyes.add_point((sx, cy, z), (0, 0, 1), HEAD_W)
        ring = [eyes.add_point((sx + 0.04 * math.cos(2 * math.pi * k / 12), cy + 0.04 * math.sin(2 * math.pi * k / 12), z),
                               (0, 0, 1), HEAD_W) for k in range(12)]
        for k in range(12):
            eyes.add_tri(c, ring[k], ring[(k + 1) % 12])
    meshes.append(eyes)

    # A mouth ribbon with one blend shape ("smile").
    mouth = Mesh("MouthRibbon", "Mouth", 1)
    offsets = []
    for row, y in enumerate((1.265, 1.275)):
        for k in range(5):
            x = -0.08 + 0.04 * k
            z = math.sqrt(0.25 ** 2 - x ** 2 - (y - 1.35) ** 2) + 0.004
            mouth.add_point((x, y, z), (0, 0, 1), HEAD_W)
            offsets.append((0, 0.02 * abs(k - 2) / 2, 0))
    for k in range(4):
        a, b, c, d = k, k + 1, 5 + k, 6 + k
        mouth.add_tri(a, b, c)
        mouth.add_tri(b, d, c)
    mouth.blend = ("smile", offsets)
    meshes.append(mouth)

    # The shell: a grown copy of body and head with flipped faces.
    shell = Mesh("OutlineShell", "Outline", 1)
    for src in (body, head):
        base = len(shell.points)
        for p, n, w in zip(src.points, src.normals, src.weights):
            shell.add_point(tuple(p[k] + 0.015 * n[k] for k in range(3)), n, w)
        for a, b, c in src.tris:
            shell.tris.append((base + a, base + c, base + b))
    meshes.append(shell)

    # Ground parts (not skinned): a disc and a flat contact shadow.
    for name, material, radius, y in (("ground_disc", "Ground", 0.8, 0.0), ("ground_shadow", "GroundShadow", 0.45, 0.002)):
        g = Mesh(name, material)
        c = g.add_point((0, y, 0), (0, 1, 0), None)
        ring = [g.add_point((radius * math.cos(2 * math.pi * k / 24), y, radius * math.sin(2 * math.pi * k / 24)),
                            (0, 1, 0), None) for k in range(24)]
        for k in range(24):
            g.add_tri(c, ring[(k + 1) % 24], ring[k])
        meshes.append(g)
    return meshes


def vec(v):
    return "(" + ", ".join(f"{x:.4f}".rstrip("0").rstrip(".") if abs(x) > 1e-9 else "0" for x in v) + ")"


def vec_list(vs):
    return "[" + ", ".join(vec(v) for v in vs) + "]"


def matrix(t):
    return f"( (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), ({t[0]}, {t[1]}, {t[2]}, 1) )"


def mesh_text(m, skeleton_path):
    out = [f'    def Mesh "{m.name}" (', '        prepend apiSchemas = ["MaterialBindingAPI", "SkelBindingAPI"]', "    )", "    {"]
    out.append(f"        int[] faceVertexCounts = [{', '.join('3' for _ in m.tris)}]")
    out.append(f"        int[] faceVertexIndices = [{', '.join(str(i) for t in m.tris for i in t)}]")
    out.append(f"        point3f[] points = {vec_list(m.points)}")
    out.append(f"        normal3f[] normals = {vec_list(m.normals)} (")
    out.append('            interpolation = "vertex"')
    out.append("        )")
    out.append('        uniform token subdivisionScheme = "none"')
    out.append("        uniform bool doubleSided = true")
    out.append(f"        rel material:binding = </Figure/Materials/{m.material}>")
    if m.skinned:
        idx = ", ".join(str(i) for w in m.weights for i in w[0])
        wts = ", ".join(f"{x:.4f}" for w in m.weights for x in w[1])
        meta = ["        (", "            elementSize = 2", '            interpolation = "vertex"', "        )"]
        out.append(f"        int[] primvars:skel:jointIndices = [{idx}] (")
        out += meta[1:]
        out.append(f"        float[] primvars:skel:jointWeights = [{wts}] (")
        out += meta[1:]
        out.append(f"        matrix4d primvars:skel:geomBindTransform = {matrix((0, 0, 0))}")
        out.append(f"        rel skel:skeleton = <{skeleton_path}>")
    if m.blend:
        name, offsets = m.blend
        out.append(f'        uniform token[] skel:blendShapes = ["{name}"]')
        out.append(f"        rel skel:blendShapeTargets = </Figure/{m.name}/{name}>")
    if m.blend:
        out.append(f'        def BlendShape "{m.blend[0]}"')
        out.append("        {")
        out.append(f"            uniform vector3f[] offsets = {vec_list(m.blend[1])}")
        out.append("        }")
    out.append("    }")
    return out


def anim_text():
    rot, wts = [], []
    for f in range(0, FRAMES + 1, 4):
        a = math.sin(2 * math.pi * f / FRAMES)
        sz, hx = math.radians(8) * a / 2, math.radians(10) * a / 2
        q_spine = (math.cos(sz), 0, 0, math.sin(sz))        # about Z
        q_head = (math.cos(hx), math.sin(hx), 0, 0)         # about X
        qs = [(1, 0, 0, 0), q_spine, q_head]
        rot.append(f"            {f}: [" + ", ".join("(" + ", ".join(f"{x:.5f}" for x in q) + ")" for q in qs) + "],")
        wts.append(f"            {f}: [{max(0.0, a):.4f}],")
    return [
        '        def SkelAnimation "Anim"', "        {",
        "            uniform token[] joints = [" + ", ".join(f'"{j}"' for j in JOINTS) + "]",
        f"            float3[] translations = {vec_list(REST_LOCAL)}",
        "            quatf[] rotations.timeSamples = {", *rot, "            }",
        "            half3[] scales = [(1, 1, 1), (1, 1, 1), (1, 1, 1)]",
        '            uniform token[] blendShapes = ["smile"]',
        "            float[] blendShapeWeights.timeSamples = {", *wts, "            }",
        "        }",
    ]


def build_usda(animated):
    head = ["#usda 1.0", "(", '    defaultPrim = "Figure"', "    metersPerUnit = 1", '    upAxis = "Y"',
            "    startTimeCode = 0", f"    endTimeCode = {FRAMES if animated else 0}", f"    timeCodesPerSecond = {FPS}", ")", "",
            'def SkelRoot "Figure"', "{"]
    skel = ['    def Skeleton "Skel"', "    {",
            "        uniform token[] joints = [" + ", ".join(f'"{j}"' for j in JOINTS) + "]",
            f"        uniform matrix4d[] bindTransforms = [{', '.join(matrix(t) for t in BIND_WORLD)}]",
            f"        uniform matrix4d[] restTransforms = [{', '.join(matrix(t) for t in REST_LOCAL)}]"]
    if animated:
        skel.append("        rel skel:animationSource = </Figure/Skel/Anim>")
        skel += anim_text()
    skel.append("    }")
    mats = ['    def Scope "Materials"', "    {"]
    for name, (light, _shade) in MATERIALS.items():
        r, g, b = linear(light)
        mats += [f'        def Material "{name}"', "        {",
                 f"            token outputs:surface.connect = </Figure/Materials/{name}/Surface.outputs:surface>",
                 '            def Shader "Surface"', "            {",
                 '                uniform token info:id = "UsdPreviewSurface"',
                 "                color3f inputs:diffuseColor = (0, 0, 0)",
                 f"                color3f inputs:emissiveColor = ({r:.5f}, {g:.5f}, {b:.5f})",
                 "                float inputs:roughness = 1",
                 "                token outputs:surface", "            }", "        }"]
    mats.append("    }")
    body = []
    for m in build_meshes():
        body += mesh_text(m, "/Figure/Skel")
    return "\n".join(head + skel + mats + body + ["}", ""])


def sidecar():
    """The folder's look.json, in the shape the library writes."""
    def triple(hex_color):
        return [round(v, 5) for v in linear(hex_color)]
    return {
        "style": "placeholder flat two-tone",
        "background": triple("#f2f2f7"),
        "ground": triple(MATERIALS["Ground"][0]),
        "outline_width": 0.015,
        "colour_space": "linear",
        "light_space": "view",
        "light_towards_view": [0.4, 0.55, 0.73],
        "light_towards": [0.4, -0.73, 0.55],
        "light_dot_step": 0.0714,
        "note": "made by feedtools/make_placeholder_model.py",
        "materials": {k: {"base": triple(v[0]), "shade": triple(v[1]), "light_dot": 0.0714}
                      for k, v in MATERIALS.items() if k != "Outline"},
    }


def write_usdz(path, name, data):
    """An uncompressed zip whose file data starts on a 64-byte boundary (what USDZ asks)."""
    nb = name.encode()
    pad = (-(30 + len(nb))) % 64
    if 0 < pad < 4:
        pad += 64
    extra = struct.pack("<HH", 0x6666, pad - 4) + b"\0" * (pad - 4) if pad else b""
    crc = zlib.crc32(data) & 0xFFFFFFFF
    local = struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, 0, 0, 0, 0x21, crc, len(data), len(data), len(nb), len(extra))
    central = struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, 20, 20, 0, 0, 0, 0x21, crc, len(data), len(data),
                          len(nb), 0, 0, 0, 0, 0, 0)
    blob = local + nb + extra + data
    cd = central + nb
    end = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, 1, 1, len(cd), len(blob), 0)
    Path(path).write_bytes(blob + cd + end)


def build(outdir, name=NAME, look=True):
    out = Path(outdir)
    out.mkdir(parents=True, exist_ok=True)
    written = []
    for suffix, animated in (("", False), ("_swing", True)):
        stem = name + suffix
        write_usdz(out / f"{stem}.usdz", f"{stem}.usda", build_usda(animated).encode())
        written.append(out / f"{stem}.usdz")
    if look:
        (out / "look.json").write_text(json.dumps(sidecar(), indent=2, sort_keys=True) + "\n")
        written.append(out / "look.json")
    return written


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    for f in build(sys.argv[1]):
        print(f.name, f.stat().st_size)
