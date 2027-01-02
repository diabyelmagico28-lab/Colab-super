import 'dart:io';

import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/backend_pin.dart';
import 'package:colab_super/core/runtime/browser_session.dart';
import 'package:colab_super/core/runtime/notebook_pairing.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/features/sessions/presentation/server_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final fixtureSecret = 'fixture-' * 5;
String payload({String? api, String? base, String? source, String? url, String? token}) =>
    'COLABSUPER3|${api ?? backendApi}|${base ?? backendBase}|${source ?? backendSource}|'
    '${url ?? 'https://server.fixture.invalid'}|${token ?? fixtureSecret}';

class _Sessions extends RuntimeSessions {
  _Sessions() : super(() {}, const ResilientTransportConfig());
  final calls = <(String, String, bool)>[];

  @override
  Future<void> connect(
    String address,
    String token, {
    bool remember = false,
    String? expected,
    String? hardware,
  }) async {
    calls.add((address, token, remember));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('one pairing code normalizes the trusted HTTPS origin', () {
    final result = NotebookPairing.parse(
      ' ${payload(url: 'https://server.fixture.invalid:8443/')}\n',
    );
    expect(result.address, 'https://server.fixture.invalid:8443');
    expect(result.token, fixtureSecret);
  });

  test('reject mismatched app/server pins before any connection', () {
    for (final value in [payload(base: '0' * 40), payload(source: '0' * 64)]) {
      expect(
        () => NotebookPairing.parse(value),
        throwsA(isA<PairingVersionMismatch>()),
      );
    }
  });

  test(
    'reject malformed credentials, URLs, injections and excessive input',
    () {
      for (final uri in [
        'http://server.fixture.invalid',
        'https://user:pass@server.fixture.invalid',
        'https://server.fixture.invalid/path',
        'https://server.fixture.invalid/?key=secret',
        'https://server.fixture.invalid/#fragment',
        'https://server.fixture.invalid:99999',
        'https://server.fixture.invalid:0',
        'https://server.fixture.invalid\\@other.invalid',
        'https://server.fixture.invalid\n',
      ]) {
        expect(
          () => NotebookPairing.parse(payload(url: uri)),
          throwsFormatException,
        );
      }
      for (final value in [
        null,
        '',
        'random',
        payload(token: 'short'),
        payload(token: 'x|y'),
        payload(token: 'x' * 257),
        '${payload()}|extra',
        'z' * 2049,
      ]) {
        expect(() => NotebookPairing.parse(value), throwsFormatException);
      }
    },
  );

  test('native notebook shortcuts use the identical immutable revision', () {
    const revision = '64b8b40474772915d59857a35370be39394027e7';
    final colab = 'https://colab.research.google.com/github/'
        'diabyelmagico28-lab/Colab-super/blob/$revision/notebooks/ColabSuper_Compact.ipynb';
    final kaggle = 'https://raw.githubusercontent.com/'
        'diabyelmagico28-lab/Colab-super/$revision/notebooks/KaggleSuper_Compact.ipynb';
    final owned = 'https://raw.githubusercontent.com/'
        'diabyelmagico28-lab/Colab-super/$revision/notebooks/SelfHosted_QuickConnect.ipynb';
    for (final path in [
      'native/AppDelegate.swift',
      'android/app/src/main/kotlin/com/colabsuper/colab_super/MainActivity.kt',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, contains(colab));
      expect(source, contains(kaggle));
      expect(source, contains(owned));
    }
  });

  Future<void> open(WidgetTester t, _Sessions sessions) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ServerControls.connectDialog(context, sessions),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(BrowserBridge.control, null);
  });

  testWidgets('source switch clears pairing and uses public import only',
      (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final sessions = _Sessions();
    addTearDown(sessions.dispose);
    final writes = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': payload()};
      if (call.method == 'Clipboard.setData')
        writes.add(call.arguments['text'] as String);
      return null;
    });
    await open(t, sessions);
    Future<void> tap(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('لصق رمز الربط');
    expect(t.widget<TextField>(find.byType(TextField).last).controller!.text,
        fixtureSecret);
    await tap('Kaggle');
    for (final field in t.widgetList<TextField>(find.byType(TextField))) {
      expect(field.controller!.text, isEmpty);
    }
    await tap('نسخ رابط الدفتر العام');
    expect(writes, [
      'https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/64b8b40474772915d59857a35370be39394027e7/notebooks/KaggleSuper_Compact.ipynb'
    ]);
    await tap('نسخ رابط دفتر Kaggle CPU');
    expect(writes.last,
        'https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/64b8b40474772915d59857a35370be39394027e7/notebooks/KaggleSuper_CPU.ipynb');
    await tap('اختبار اتصال Kaggle عبر CPU');
    expect(find.textContaining('Accelerator = None'), findsOneWidget);
    await tap('إغلاق');
    await tap('محلي');
    expect(find.text('اختبار اتصال Kaggle عبر CPU'), findsNothing);
    expect(find.text('نسخ رابط دفتر Kaggle CPU'), findsNothing);
    expect(find.text('فتح دفتر Colab'), findsNothing);
    expect(sessions.calls, isEmpty);
  });

  testWidgets(
    'paste reviews origin without connecting or persisting until tap',
    (t) async {
      final sessions = _Sessions();
      addTearDown(sessions.dispose);
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        return call.method == 'Clipboard.getData' ? {'text': payload()} : null;
      });
      await open(t, sessions);
      await t.ensureVisible(find.text('لصق رمز الربط'));
      await t.tap(find.text('لصق رمز الربط'));
      await t.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(
        t.widget<TextField>(fields.first).controller!.text,
        'https://server.fixture.invalid',
      );
      expect(t.widget<TextField>(fields.last).obscureText, isTrue);
      expect(sessions.calls, isEmpty);
      expect(
        t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      await t.tap(find.text('اتصال'));
      await t.pumpAndSettle();
      expect(sessions.calls.single, (
        'https://server.fixture.invalid',
        fixtureSecret,
        false,
      ));
    },
  );

  testWidgets('invalid clipboard is rejected with no new data or connection', (
    t,
  ) async {
    final sessions = _Sessions();
    addTearDown(sessions.dispose);
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? {'text': payload(source: '0' * 64)}
          : null,
    );
    await open(t, sessions);
    await t.ensureVisible(find.text('لصق رمز الربط'));
    await t.tap(find.text('لصق رمز الربط'));
    await t.pumpAndSettle();
    expect(find.textContaining('دفتر غير مطابق'), findsOneWidget);
    expect(find.textContaining(fixtureSecret), findsNothing);
    expect(sessions.calls, isEmpty);
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      isEmpty,
    );
  });

  testWidgets(
    'notebook buttons dispatch fixed selectors, not clipboard contents',
    (t) async {
      final sessions = _Sessions();
      addTearDown(sessions.dispose);
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(BrowserBridge.control, (call) async {
        calls.add(call);
        return true;
      });
      await open(t, sessions);
      for (final label in [
        'تحميل دفتر الربط التلقائي للسيرفر المملوك',
        'فتح دفتر Colab',
        'تحميل دفتر Kaggle',
        'فتح Kaggle',
      ]) {
        await t.ensureVisible(find.text(label));
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }
      expect(
          calls.map((c) => c.method), ['safari', 'safari', 'safari', 'safari']);
      expect(calls.map((c) => c.arguments), [
        'owned-notebook',
        'colab-notebook',
        'kaggle-notebook',
        'kaggle',
      ]);
      expect(sessions.calls, isEmpty);
    },
  );
}
