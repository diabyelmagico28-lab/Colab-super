from pathlib import Path
from tempfile import TemporaryDirectory
import plistlib
import shutil
import unittest
from xml.etree import ElementTree as ET
from tools.configure_mobile import android, ios, ANDROID

class MobileConfig(unittest.TestCase):
    def test_android_real_source_and_repeat(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(Path('android/app'), root/'android/app')
            android(root); android(root)
            node = ET.parse(root/'android/app/src/main/AndroidManifest.xml').getroot()
            key = '{'+ANDROID+'}name'
            permissions = [p.get(key) for p in node.findall('uses-permission')]
            self.assertEqual(permissions.count('android.permission.RECORD_AUDIO'),1)
            self.assertEqual(permissions.count('android.permission.INTERNET'),1)
            self.assertEqual(node.find('application').get('{'+ANDROID+'}allowBackup'),'false')
            self.assertEqual(node.find('application').get('{'+ANDROID+'}usesCleartextTraffic'),'false')
            self.assertIn('minSdk = maxOf(flutter.minSdkVersion, 24)',(root/'android/app/build.gradle.kts').read_text())
    def test_clean_generated_ios_has_permissions_and_bridge(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp); runner=root/'ios/Runner'; runner.mkdir(parents=True)
            (runner/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'test'}))
            shutil.copytree('native',root/'native')
            ios(root); ios(root)
            values=plistlib.loads((runner/'Info.plist').read_bytes())
            self.assertIn('NSMicrophoneUsageDescription',values); self.assertIn('NSSpeechRecognitionUsageDescription',values)
            self.assertNotIn('aps-environment',values)
            self.assertEqual((runner/'AppDelegate.swift').read_bytes(),(root/'native/AppDelegate.swift').read_bytes())
