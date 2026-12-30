"""Regression guard for the build source and test gate, no workflow dispatch."""

from pathlib import Path

text = Path(".github/workflows/build-ipa.yml").read_text()
assert "contents: read" in text and "contents: write" not in text
assert "git push" not in text and "unzip -o" not in text
for step in (
    "flutter analyze",
    "flutter test --no-pub test checks",
    "python -m unittest discover",
    "python -m tools.contract --check",
    "python -m tools.notebooks --check",
    "python -m tools.test_notebooks",
    "git rev-parse HEAD",
    "cp native/AppDelegate.swift",
):
    assert text.index(step) < text.index("flutter build ios"), step
assert "shasum -a 256" in text and "GITHUB_SHA" in text
