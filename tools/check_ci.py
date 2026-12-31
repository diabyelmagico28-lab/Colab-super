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
    "python3 -m tools.configure_mobile ios",
):
    assert text.index(step) < text.index("flutter build ios"), step
assert "shasum -a 256" in text and "GITHUB_SHA" in text

android = Path(".github/workflows/build-apk.yml").read_text()
assert "workflow_dispatch:" in android and "push:" not in android
assert "contents: read" in android and "contents: write" not in android
assert "python3 -m tools.configure_mobile android" in android
assert "flutter build apk --release" in android and "sha256sum -c" in android
security = Path(".github/workflows/security-review.yml").read_text()
assert "on: workflow_dispatch" in security and "push:" not in security
assert "GITLEAKS_ENABLE_COMMENTS: 'false'" in security
assert "python -m tools.security_scan" in security
assert "test/voice_capture_regression_test.dart" in android
assert "test/stage8_layout_regression_test.dart" in android
assert "test/voice_native_timeout_regression_test.dart" in android
assert "test/remote_notice_status_test.dart" in android
from tools.security_scan import sdk_policy
assert sdk_policy(Path("android/app/build.gradle.kts")) == (29, 36)
assert "languages: python" in security
