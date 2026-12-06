"""The placeholder 3D model (feedtools/make_placeholder_model.py): a valid USDZ
container and USD text, deterministic. Loading it with SceneKit is checked in CI's macOS job."""

import json
import re
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "feedtools"))
import make_placeholder_model as pm  # noqa: E402


class PlaceholderModel(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.files = {p.name: p for p in pm.build(cls.tmp.name)}

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def entry(self, name):
        path = self.files[name]
        data = path.read_bytes()
        zf = zipfile.ZipFile(path)
        infos = zf.infolist()
        self.assertEqual(len(infos), 1)
        info = infos[0]
        self.assertEqual(info.compress_type, zipfile.ZIP_STORED)
        off = info.header_offset
        name_len, extra_len = struct.unpack("<HH", data[off + 26:off + 30])
        self.assertEqual((off + 30 + name_len + extra_len) % 64, 0, "data is not 64-byte aligned")
        self.assertTrue(info.filename.endswith(".usda"))
        return zf.read(info.filename).decode()

    def test_container_and_layer(self):
        for name in ("placeholder-figure.usdz", "placeholder-figure_swing.usdz"):
            text = self.entry(name)
            self.assertTrue(text.startswith("#usda 1.0"))
            self.assertEqual(text.count("{"), text.count("}"))
            self.assertEqual(text.count("("), text.count(")"))
            self.assertEqual(text.count("["), text.count("]"))

    def test_shapes_of_the_real_exports(self):
        text = self.entry("placeholder-figure_swing.usdz")
        self.assertEqual(len(re.findall(r'def Mesh "', text)), 8)
        self.assertEqual(text.count("uniform bool doubleSided = true"), 8)
        self.assertIn('def Material "Outline"', text)
        self.assertIn("rel material:binding = </Figure/Materials/Outline>", text)
        self.assertIn('def Mesh "ground_disc"', text)
        self.assertIn('def Mesh "ground_shadow"', text)
        self.assertIn('def BlendShape "smile"', text)
        self.assertIn("inputs:emissiveColor", text)
        self.assertIn("rotations.timeSamples", text)
        self.assertEqual(len(pm.JOINTS), 3)

    def test_rest_file_has_no_animation(self):
        self.assertNotIn("SkelAnimation", self.entry("placeholder-figure.usdz"))

    def test_indices_are_in_range(self):
        text = self.entry("placeholder-figure_swing.usdz")
        for mesh in text.split('    def Mesh "')[1:]:
            counts = re.search(r"faceVertexCounts = \[(.*?)\]", mesh).group(1).count("3")
            idx = [int(x) for x in re.search(r"faceVertexIndices = \[(.*?)\]", mesh).group(1).split(",")]
            points = len(re.findall(r"\(", re.search(r"point3f\[\] points = \[(.*?)\]\n", mesh, re.S).group(1)))
            self.assertEqual(len(idx), counts * 3)
            self.assertLess(max(idx), points)

    def test_sidecar(self):
        side = json.loads(self.files["look.json"].read_text())
        self.assertEqual(side["light_dot_step"], 0.0714)
        self.assertEqual(len(side["background"]), 3)
        self.assertEqual(set(side["materials"]["Body"]), {"base", "shade", "light_dot"})
        self.assertNotIn("Outline", side["materials"])

    def test_deterministic(self):
        with tempfile.TemporaryDirectory() as other:
            again = {p.name: p for p in pm.build(other)}
            for name, path in self.files.items():
                self.assertEqual(path.read_bytes(), again[name].read_bytes(), name)
        # the copy bundled in the app (for trying the viewer) is what the script writes
        bundled = ROOT / "AnimationViewer/Models/Placeholder"
        for name in ("placeholder-figure_swing.usdz", "look.json"):
            self.assertEqual((bundled / name).read_bytes(), self.files[name].read_bytes(),
                             f"{name}: rerun feedtools/make_placeholder_model.py AnimationViewer/Models/Placeholder")


if __name__ == "__main__":
    unittest.main()
