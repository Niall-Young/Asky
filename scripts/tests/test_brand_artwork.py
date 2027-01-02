"""The launcher and menu bar use the Icon Composer silhouette at different optical sizes."""
import json
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET


APP = Path(__file__).resolve().parents[2] / "App"


class BrandArtworkTests(unittest.TestCase):
    def test_template_paths_match_app_icon(self):
        mark = ET.parse(APP / "Branding/AskyNative.icon/Assets/Mark.svg").getroot()
        paths = [node.attrib["d"] for node in mark]
        self.assertEqual(len(paths), 4)
        for name, size in (("AskyLauncherMark", 22), ("StatusIcon", 18)):
            with self.subTest(asset=name):
                folder = APP / "Assets.xcassets" / f"{name}.imageset"
                catalog = json.loads((folder / "Contents.json").read_text())
                self.assertEqual(catalog["properties"]["template-rendering-intent"], "template")
                self.assertTrue(catalog["properties"]["preserves-vector-representation"])
                svg = ET.parse(folder / catalog["images"][0]["filename"]).getroot()
                self.assertEqual((svg.get("width"), svg.get("height")), (str(size), str(size)))
                self.assertEqual([node.attrib["d"] for node in svg], paths)
