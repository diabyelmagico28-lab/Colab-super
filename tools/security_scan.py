"""Scan a temporary native source tree with SDK values from tracked Gradle.

This is a source-only review, not a merged manifest or APK scan. Unknown SDK
expressions fail closed rather than allowing MobSFScan to assume target API 26.
"""
import argparse
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from xml.etree import ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID)
MINIMUM = 29


def sdk_policy(gradle: Path):
    source = gradle.read_text()
    values = []
    for field in ("minSdk", "targetSdk"):
        assignments = re.findall(rf"(?m)^\s*{field}\s*=\s*([^\n]+)", source)
        if len(assignments) != 1 or not re.fullmatch(r"[0-9]+", assignments[0].strip()):
            raise ValueError(f"One explicit integer {field} required")
        values.append(int(assignments[0].strip()))
    minimum, target = values
    if minimum < MINIMUM or target < minimum:
        raise ValueError("Android security policy requires API 29 or newer")
    return minimum, target


def prepare_source(root: Path, destination: Path):
    app = root / "android/app"
    minimum, target = sdk_policy(app / "build.gradle.kts")
    android = destination / "android/app/src/main"
    shutil.copytree(app / "src/main", android)
    shutil.copytree(root / "native", destination / "native")
    manifest = android / "AndroidManifest.xml"
    tree = ET.parse(manifest)
    node = tree.getroot()
    existing = node.findall("uses-sdk")
    if len(existing) > 1:
        raise ValueError("Ambiguous uses-sdk")
    sdk = existing[0] if existing else ET.Element("uses-sdk")
    for field, value in (("minSdkVersion", minimum), ("targetSdkVersion", target)):
        key = f"{{{ANDROID}}}{field}"
        if sdk.get(key) not in (None, str(value)):
            raise ValueError(f"Manifest and Gradle disagree on {field}")
        sdk.set(key, str(value))
    if not existing:
        node.insert(0, sdk)
    ET.indent(tree)
    tree.write(manifest, encoding="utf-8", xml_declaration=True)
    return minimum, target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="colab-native-source-") as tmp:
        stage = Path(tmp)
        minimum, target = prepare_source(args.root.resolve(), stage)
        print(f"MobSF native SOURCE scan: minSdk={minimum}, targetSdk={target}; not a merged APK", flush=True)
        command = ["mobsfscan"]
        if args.report:
            command += ["--json", "-o", str(args.report.resolve())]
        command += ["native", "android/app/src/main"]
        return subprocess.run(command, cwd=stage, check=False).returncode


if __name__ == "__main__":
    raise SystemExit(main())
