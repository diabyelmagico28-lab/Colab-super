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
            self.assertIn('minSdk = 29',(root/'android/app/build.gradle.kts').read_text())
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
    def test_ios_pairing_scanner_main_actor_dispatch(self):
        # Source-level regression only; VisionKit type checking still requires Xcode.
        source = Path('native/AppDelegate.swift').read_text()
        handler = source.split('if call.method == "scanPairingQR" {', 1)[1].split(
            'if call.method == "safari" {', 1)[0]
        self.assertIn('DispatchQueue.main.async { self.scanPairingQR(reply) }', handler)
        self.assertNotIn('DataScannerViewController.', handler)
        scanner = source.split('@MainActor\n  private func scanPairingQR(', 1)[1].split(
            'func createArgsCodec()', 1)[0]
        self.assertIn('@MainActor func presentScanner()', scanner)
        self.assertIn('DataScannerViewController.isSupported', scanner)
        self.assertIn('DataScannerViewController.isAvailable', scanner)
        self.assertIn('case .authorized: presentScanner()', scanner)
        self.assertIn('AVCaptureDevice.requestAccess(for: .video)', scanner)
        self.assertIn('DispatchQueue.main.async {\n          if allowed { presentScanner() }', scanner)
        self.assertIn('default: reply(browserError("camera_unavailable"))', scanner)
        self.assertIn('root.presentedViewController == nil', scanner)
