from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET
import shutil
import unittest

from tools.security_scan import ANDROID, prepare_source, sdk_policy


class SourceSecurityPolicy(unittest.TestCase):
    def test_actual_gradle_and_scan_view_agree_without_editing_manifest(self):
        root = Path.cwd()
        gradle = root / "android/app/build.gradle.kts"
        source = root / "android/app/src/main/AndroidManifest.xml"
        before = source.read_bytes()
        self.assertEqual(sdk_policy(gradle), (29, 36))
        with TemporaryDirectory() as tmp:
            stage = Path(tmp)
            self.assertEqual(prepare_source(root, stage), (29, 36))
            manifest = ET.parse(stage / "android/app/src/main/AndroidManifest.xml").getroot()
            sdk = manifest.find("uses-sdk")
            self.assertEqual(sdk.get(f"{{{ANDROID}}}minSdkVersion"), "29")
            self.assertEqual(sdk.get(f"{{{ANDROID}}}targetSdkVersion"), "36")
            self.assertEqual(manifest.find("application").get(f"{{{ANDROID}}}allowBackup"), "false")
            self.assertEqual((stage / "native/AppDelegate.swift").read_bytes(),
                             (root / "native/AppDelegate.swift").read_bytes())
        self.assertEqual(source.read_bytes(), before)

    def test_old_or_ambiguous_sdk_policy_fails_closed(self):
        with TemporaryDirectory() as tmp:
            gradle = Path(tmp) / "build.gradle.kts"
            for settings in ("minSdk = 24\ntargetSdk = 36", "minSdk = 29\ntargetSdk = flutter.targetSdkVersion",
                             "minSdk = 29\nminSdk = 24\ntargetSdk = 36", "minSdk = 29\ntargetSdk = 28"):
                with self.subTest(settings=settings):
                    gradle.write_text(settings)
                    with self.assertRaises(ValueError):
                        sdk_policy(gradle)

    def test_conflicting_manifest_is_not_overwritten(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp) / "source"
            shutil.copytree("android/app", root / "android/app")
            shutil.copytree("native", root / "native")
            path = root / "android/app/src/main/AndroidManifest.xml"
            tree = ET.parse(path)
            ET.SubElement(tree.getroot(), "uses-sdk", {f"{{{ANDROID}}}minSdkVersion": "24"})
            tree.write(path)
            with self.assertRaises(ValueError):
                prepare_source(root, Path(tmp) / "scan")
