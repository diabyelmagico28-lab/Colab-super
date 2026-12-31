"""Original starter sources. Never invoke a compiler or a project script."""

import hashlib
import json
import re
import shutil
from xml.etree import ElementTree
from aiohttp import web


def templates(kind, name):
    if not isinstance(name, str) or not re.fullmatch("[a-z][a-z0-9_]{2,35}", name):
        raise web.HTTPBadRequest()
    if kind == "flutter":
        return {
            "pubspec.yaml": f"""name: {name}
publish_to: none
version: 1.0.0+1
environment:
  sdk: '>=3.3.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
dev_dependencies:
  flutter_test:
    sdk: flutter
flutter:
  uses-material-design: true
""",
            "lib/main.dart": """import 'package:flutter/material.dart';

void main() => runApp(const MaterialApp(home: Scaffold(body: Center(
  child: Text('مرحبًا', textDirection: TextDirection.rtl),
))));
""",
            "test/app_test.dart": """import 'package:flutter_test/flutter_test.dart';
import 'package:NAME/main.dart' as app;

void main() {
  testWidgets('welcome', (tester) async {
    app.main();
    await tester.pumpAndSettle();
    expect(find.text('مرحبًا'), findsOneWidget);
  });
}
""".replace(
                "NAME", name
            ),
        }
    if kind == "kotlin":
        return {
            "settings.gradle.kts": """pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "NAME"
include(":app")
""".replace(
                "NAME", name
            ),
            "gradle.properties": "android.useAndroidX=true\n",
            "app/build.gradle.kts": """plugins {
    id("com.android.application") version "8.9.1"
    id("org.jetbrains.kotlin.android") version "2.1.20"
    id("org.jetbrains.kotlin.plugin.compose") version "2.1.20"
}
android {
    namespace = "dev.superapp.NAME"
    compileSdk = 35
    defaultConfig {
        applicationId = "dev.superapp.NAME"
        minSdk = 24
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
    }
    buildFeatures { compose = true }
}
dependencies {
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3:1.3.2")
}
""".replace(
                "NAME", name
            ),
            "app/src/main/AndroidManifest.xml": """<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <application android:label="NAME">
    <activity android:name=".MainActivity" android:exported="true">
      <intent-filter>
        <action android:name="android.intent.action.MAIN"/>
        <category android:name="android.intent.category.LAUNCHER"/>
      </intent-filter>
    </activity>
  </application>
</manifest>
""".replace(
                "NAME", name
            ),
            "app/src/main/java/MainActivity.kt": """package dev.superapp.NAME
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.material3.Text

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { Text("مرحبًا") }
    }
}
""".replace(
                "NAME", name
            ),
        }
    if kind == "swift":
        return {
            "project.yml": """name: NAME
targets:
  Starter:
    type: application
    platform: iOS
    deploymentTarget: "17.0"
    sources: [Sources]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: dev.superapp.IDENTIFIER
        GENERATE_INFOPLIST_FILE: YES
        SWIFT_VERSION: "5.0"
""".replace(
                "NAME", name
            ).replace(
                "IDENTIFIER", name.replace("_", "-")
            ),
            "Sources/Starter.swift": """import SwiftUI

@main
struct Starter: App {
    var body: some Scene {
        WindowGroup { Text("مرحبًا") }
    }
}
""",
        }
    raise web.HTTPForbidden()


def preflight(kind, name):
    files = templates(kind, name)
    if kind == "kotlin":
        ElementTree.fromstring(files["app/src/main/AndroidManifest.xml"])
        if name in {
            "class",
            "object",
            "fun",
            "val",
            "var",
            "if",
            "when",
            "for",
            "package",
            "private",
            "public",
            "int",
            "void",
            "import",
            "return",
            "try",
            "catch",
            "switch",
            "while",
            "default",
            "new",
            "final",
            "interface",
            "static",
            "super",
            "this",
            "true",
            "false",
            "null",
            "enum",
            "extends",
            "break",
            "continue",
            "throw",
            "else",
            "typealias",
            "as",
            "is",
            "in",
            "do",
            "typeof",
        }:
            raise web.HTTPBadRequest()
    tools = {
        "flutter": ["flutter", "dart"],
        "kotlin": ["java", "gradle", "sdkmanager"],
        "swift": ["xcodegen", "xcodebuild"],
    }[kind]
    return dict(
        files=files,
        missing=[tool for tool in tools if not shutil.which(tool)],
        hash=hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest(),
    )
