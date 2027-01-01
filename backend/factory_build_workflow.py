"""Trusted workflow and exact generated-project file manifest (no model YAML)."""
import base64
import hashlib
import io
import json
import re
import zipfile
from aiohttp import web
from .project_verifier import _BASE_FILES, _TEST_FILE, digest
from .flutter_sdk_knowledge import SDK_VERSION

WORKFLOW_PATH=".github/workflows/factory-build.yml"
PREFIX="factory-project/"
MANIFEST=PREFIX+"source-manifest.json"
CHECKOUT="11d5960a326750d5838078e36cf38b85af677262"
JAVA="c5195efecf7bdfc987ee8bae7a71cb8b11521c00"
FLUTTER="65e5822761c45b7f5db6a348c78e39e77e3ff2dc"
UPLOAD="ea165f8d65b6e75b540449e92b4886f43607fa02"
APK="Factory-test.apk"
IPA="Factory-unsigned.ipa"
FILES=_BASE_FILES|{_TEST_FILE}

# A branch is only created after explicit public-source + standard runner approval.
# No PR triggers, repository secrets, credential persistence, cache/storage uploads
# beyond the two short-retention artifacts, or workflow from the model.
WORKFLOW = r"""name: Colab Factory Verified Build
on:
  push:
    branches:
      - 'factory/run-*'
  workflow_dispatch:
permissions:
  contents: read
concurrency:
  group: factory-${{ github.ref }}
  cancel-in-progress: false
jobs:
  verify:
    if: startsWith(github.ref, 'refs/heads/factory/run-')
    runs-on: ubuntu-24.04
    timeout-minutes: 15
    steps:
      - name: Checkout exact source
        uses: actions/checkout@CHECKOUT
        with:
          persist-credentials: false
      - name: Verify source manifest
        run: |
          test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
          python3 - <<'PY'
          import hashlib,json,pathlib,re
          root=pathlib.Path('factory-project')
          m=json.loads((root/'source-manifest.json').read_text())
          expected={'README.md','pubspec.yaml','lib/main.dart','test/app_test.dart','test/independent_acceptance_test.dart'}
          assert set(m['files'])==expected and re.fullmatch(r'[a-z][a-z0-9_]{2,35}',m['name'])
          assert re.fullmatch(r'[0-9a-f]{64}',m['verificationSha'])
          for n,h in m['files'].items():
              p=root/n
              assert p.is_file() and not p.is_symlink() and hashlib.sha256(p.read_bytes()).hexdigest()==h
          assert {str(p.relative_to(root)) for p in root.rglob('*') if p.is_file()}==expected|{'source-manifest.json'}
          assert m['files']['test/independent_acceptance_test.dart']==m['independentSha']
          PY
      - name: Setup pinned Flutter
        uses: subosito/flutter-action@FLUTTER
        with:
          flutter-version: 'FACTORY_SDK_VERSION'
          channel: stable
          cache: false
      - name: Resolve approved SDK dependencies
        working-directory: factory-project
        run: flutter pub get
      - name: Analyze generated application
        working-directory: factory-project
        run: flutter analyze --no-pub
      - name: Run original widget tests
        working-directory: factory-project
        run: |
          flutter test --no-pub --machine test/app_test.dart > "$RUNNER_TEMP/factory-original.jsonl"
          python3 - "$RUNNER_TEMP/factory-original.jsonl" <<'PY'
          import json,sys,pathlib
          rows=[]
          for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
              try: row=json.loads(line)
              except ValueError: continue
              if isinstance(row,dict): rows.append(row)
          done=[r.get('success') for r in rows if r.get('type')=='done']
          tests=[r for r in rows if r.get('type')=='testDone' and not r.get('hidden',False)]
          assert done==[True] and tests and all(r.get('result')=='success' and r.get('skipped') is False for r in tests)
          print('Actual test count:',len(tests),'skipped: 0, success: true')
          PY
      - name: Run independent acceptance tests
        working-directory: factory-project
        run: |
          flutter test --no-pub --machine test/independent_acceptance_test.dart > "$RUNNER_TEMP/factory-independent.jsonl"
          python3 - "$RUNNER_TEMP/factory-independent.jsonl" <<'PY'
          import json,sys,pathlib
          rows=[]
          for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
              try: row=json.loads(line)
              except ValueError: continue
              if isinstance(row,dict): rows.append(row)
          done=[r.get('success') for r in rows if r.get('type')=='done']
          tests=[r for r in rows if r.get('type')=='testDone' and not r.get('hidden',False)]
          assert done==[True] and tests and all(r.get('result')=='success' and r.get('skipped') is False for r in tests)
          print('Actual test count:',len(tests),'skipped: 0, success: true')
          PY
      - name: Confirm unchanged source
        run: git diff --exit-code -- factory-project
  build_android:
    needs: verify
    runs-on: ubuntu-24.04
    timeout-minutes: 20
    steps:
      - name: Checkout exact source
        uses: actions/checkout@CHECKOUT
        with:
          persist-credentials: false
      - name: Setup Java
        uses: actions/setup-java@JAVA
        with:
          distribution: temurin
          java-version: '17'
      - name: Setup pinned Flutter
        uses: subosito/flutter-action@FLUTTER
        with:
          flutter-version: 'FACTORY_SDK_VERSION'
          channel: stable
          cache: false
      - name: Generate separate Android runner
        run: |
          test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
          NAME=$(python3 -c "import json,re; n=json.load(open('factory-project/source-manifest.json'))['name']; assert re.fullmatch(r'[a-z][a-z0-9_]{2,35}',n); print(n)")
          TMP=$(mktemp -d)
          flutter create --no-pub --platforms=android --org dev.colabfactory --project-name "$NAME" "$TMP/app"
          test ! -e factory-project/android
          cp -R "$TMP/app/android" factory-project/android
          rm -rf "$TMP"
          git diff --exit-code -- factory-project
      - name: Build test APK
        working-directory: factory-project
        run: |
          flutter pub get
          flutter build apk --release
      - name: Verify APK and package evidence
        run: |
          cp factory-project/build/app/outputs/flutter-apk/app-release.apk Factory-test.apk
          unzip -tq Factory-test.apk
          unzip -l Factory-test.apk | grep -F AndroidManifest.xml
          APKSIGNER=$(find "$ANDROID_HOME/build-tools" -type f -name apksigner | sort -V | tail -n 1)
          test -x "$APKSIGNER"
          "$APKSIGNER" verify Factory-test.apk
          sha256sum Factory-test.apk > Factory-test.apk.sha256
          sha256sum -c Factory-test.apk.sha256
          printf '%s\n' "$GITHUB_SHA" > source-commit.txt
          cp factory-project/source-manifest.json source-manifest.json
          git diff --exit-code -- factory-project
      - name: Upload APK artifact
        uses: actions/upload-artifact@UPLOAD
        with:
          name: Factory-test-apk
          if-no-files-found: error
          retention-days: 3
          path: |
            Factory-test.apk
            Factory-test.apk.sha256
            source-commit.txt
            source-manifest.json
  build_ios:
    needs: verify
    runs-on: macos-15-intel
    timeout-minutes: 25
    steps:
      - name: Checkout exact source
        uses: actions/checkout@CHECKOUT
        with:
          persist-credentials: false
      - name: Setup pinned Flutter
        uses: subosito/flutter-action@FLUTTER
        with:
          flutter-version: 'FACTORY_SDK_VERSION'
          channel: stable
          cache: false
      - name: Generate separate iOS runner
        run: |
          test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
          NAME=$(python3 -c "import json,re; n=json.load(open('factory-project/source-manifest.json'))['name']; assert re.fullmatch(r'[a-z][a-z0-9_]{2,35}',n); print(n)")
          TMP=$(mktemp -d)
          flutter create --no-pub --platforms=ios --org dev.colabfactory --project-name "$NAME" "$TMP/app"
          test ! -e factory-project/ios
          cp -R "$TMP/app/ios" factory-project/ios
          rm -rf "$TMP"
          git diff --exit-code -- factory-project
      - name: Build unsigned iOS app
        working-directory: factory-project
        run: |
          flutter pub get
          flutter build ios --release --no-codesign
      - name: Verify arm64 and package IPA
        run: |
          RUNNER=factory-project/build/ios/iphoneos/Runner.app
          test -f "$RUNNER/Runner"
          lipo "$RUNNER/Runner" -archs
          lipo "$RUNNER/Runner" -verify_arch arm64
          mkdir -p package/Payload
          ditto "$RUNNER" package/Payload/Runner.app
          (cd package && zip -qry ../Factory-unsigned.ipa Payload)
          unzip -tq Factory-unsigned.ipa
          shasum -a 256 Factory-unsigned.ipa > Factory-unsigned.ipa.sha256
          shasum -a 256 -c Factory-unsigned.ipa.sha256
          printf '%s\n' "$GITHUB_SHA" > source-commit.txt
          cp factory-project/source-manifest.json source-manifest.json
          git diff --exit-code -- factory-project
      - name: Upload IPA artifact
        uses: actions/upload-artifact@UPLOAD
        with:
          name: Factory-unsigned-ipa
          if-no-files-found: error
          retention-days: 3
          path: |
            Factory-unsigned.ipa
            Factory-unsigned.ipa.sha256
            source-commit.txt
            source-manifest.json
""".replace("FACTORY_SDK_VERSION",SDK_VERSION).replace("@CHECKOUT","@"+CHECKOUT).replace("@JAVA","@"+JAVA).replace("@FLUTTER","@"+FLUTTER).replace("@UPLOAD","@"+UPLOAD)


def project_files(bundle,name):
    if not isinstance(name,str) or not re.fullmatch(r"[a-z][a-z0-9_]{2,35}",name):
        raise web.HTTPBadRequest()
    try:
        raw=base64.b64decode(bundle["bytes"],validate=True)
        if len(raw)!=bundle["size"] or len(raw)>82000 or digest(raw)!=bundle["sha256"] or set(bundle["files"])!=FILES:
            raise ValueError()
        files={}
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            rows=z.infolist()
            if len(rows)!=len(FILES) or {x.filename for x in rows}!=FILES:
                raise ValueError()
            for row in rows:
                if not 0<row.file_size<=16000 or row.is_dir() or ((row.external_attr>>16)&0o170000) not in (0,0o100000):
                    raise ValueError()
                data=z.read(row)
                if digest(data)!=bundle["files"][row.filename]:raise ValueError()
                files[PREFIX+row.filename]=data
        if digest(files[PREFIX+_TEST_FILE])!=bundle["independentSha"]:raise ValueError()
        from .project_builder import seal
        original=seal({p:files[PREFIX+p].decode() for p in _BASE_FILES})
        if original["sha256"]!=bundle["sourceSha"]:raise ValueError()
        manifest={"name":name,"verificationSha":bundle["sha256"],"sourceSha":bundle["sourceSha"],
                  "independentSha":bundle["independentSha"],"files":bundle["files"]}
        files[MANIFEST]=json.dumps(manifest,sort_keys=True,separators=(",",":")).encode()+b"\n"
        files[WORKFLOW_PATH]=WORKFLOW.encode()
        return files,manifest
    except (KeyError,TypeError,ValueError,UnicodeError,zipfile.BadZipFile):
        raise web.HTTPConflict() from None
