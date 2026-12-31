"""Configure generated Flutter runners deterministically; no signing or build."""
import argparse
import plistlib
import re
import shutil
from pathlib import Path
from xml.etree import ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID)


def android(root: Path):
    project = root / "android/app"
    manifest = project / "src/main/AndroidManifest.xml"
    tree = ET.parse(manifest)
    node = tree.getroot()
    key = f"{{{ANDROID}}}name"
    for name in ("INTERNET", "RECORD_AUDIO", "POST_NOTIFICATIONS"):
        value = "android.permission." + name
        if not any(p.get(key) == value for p in node.findall("uses-permission")):
            node.insert(0, ET.Element("uses-permission", {key: value}))
    app = node.find("application")
    if app is None:
        raise ValueError("missing Android application")
    app.set(f"{{{ANDROID}}}label", "Colab Super")
    app.set(f"{{{ANDROID}}}allowBackup", "false")
    app.set(f"{{{ANDROID}}}usesCleartextTraffic", "false")
    queries = node.find("queries")
    if queries is None:
        queries = ET.SubElement(node, "queries")
    for action in ("android.speech.RecognitionService", "android.intent.action.TTS_SERVICE"):
        if not any(a.get(key) == action for a in queries.findall("intent/action")):
            ET.SubElement(ET.SubElement(queries, "intent"), "action", {key: action})
    ET.indent(tree)
    tree.write(manifest, encoding="utf-8", xml_declaration=True)
    gradle = project / "build.gradle.kts"
    source = gradle.read_text()
    match = re.search(r'namespace\s*=\s*"(com\.colabsuper\.[\w.]+)"', source)
    if not match:
        raise ValueError("unexpected Android namespace")
    namespace = match.group(1)
    # The encrypted store and audio plugins require a modern Android API.
    source = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = maxOf(flutter.minSdkVersion, 24)", source)
    gradle.write_text(source)
    path = project / "src/main/kotlin" / Path(*namespace.split(".")) / "MainActivity.kt"
    if not path.is_file():
        raise ValueError("missing generated Kotlin activity")
    if not path.read_text().startswith(f"package {namespace}\n"):
        raise ValueError("Android activity namespace mismatch")


def ios(root: Path):
    runner = root / "ios/Runner"
    info = runner / "Info.plist"
    data = plistlib.loads(info.read_bytes())
    data.update(CFBundleDisplayName="Colab Super",
                NSMicrophoneUsageDescription="Record a short voice command when requested.",
                NSSpeechRecognitionUsageDescription="Convert a short voice command into editable text.")
    info.write_bytes(plistlib.dumps(data, sort_keys=False))
    shutil.copyfile(root / "native/AppDelegate.swift", runner / "AppDelegate.swift")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("platform", choices=("android", "ios"))
    p.add_argument("--root", type=Path, default=Path.cwd())
    ns = p.parse_args()
    globals()[ns.platform](ns.root)
