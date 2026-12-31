import 'package:colab_super/core/models/chat_models.dart';
import 'package:colab_super/core/runtime/diagnostics.dart';
import 'package:colab_super/core/runtime/session_vault.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:colab_super/core/runtime/task_notices.dart';
import 'package:colab_super/features/voice/presentation/voice_input_dialog.dart';
import 'package:colab_super/features/voice/presentation/voice_read_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'dart:async';
import 'dart:io';
import 'package:colab_super/core/runtime/session_transport.dart';

class FakeCapture implements VoiceCapture {
  ValueChanged<String>? result;
  VoidCallback? finished, failed;
  bool available = true;
  int starts = 0, stops = 0, cancels = 0;
  @override
  Future<bool> start(String locale, ValueChanged<String> text,
      VoidCallback done, VoidCallback error) async {
    starts++;
    result = text;
    finished = done;
    failed = error;
    return available;
  }

  @override
  Future<void> stop() async {
    stops++;
    finished?.call();
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

class FakeReader implements VoiceReader {
  int starts = 0, stops = 0;
  String? text, locale;
  final completion = Completer<void>();
  @override
  Future<void> speak(String text, String locale) {
    starts++;
    this.text = text;
    this.locale = locale;
    return completion.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (!completion.isCompleted) completion.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('voice input only starts explicitly and returns reviewed draft',
      experimentalLeakTesting: LeakTesting.settings.withTrackedAll(),
      (tester) async {
    final capture = FakeCapture();
    String? output;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      output = await openVoiceInput(c, capture: capture);
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(capture.starts, 0);
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pumpAndSettle();
    expect(capture.starts, 1);
    capture.result!('نص تجريبي');
    await tester.pump();
    expect(find.text('نص تجريبي'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'استخدام النص'))
            .onPressed,
        isNull);
    await tester.tap(find.text('إيقاف التسجيل'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'نص موافق عليه');
    await tester.tap(find.text('استخدام النص'));
    await tester.pumpAndSettle();
    expect(output, 'نص موافق عليه');
    expect(capture.cancels, 1);
  });
  testWidgets(
      'denied microphone leaves editable manual fallback and cancel ignores late callback',
      (tester) async {
    final capture = FakeCapture()..available = false;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => Scaffold(
                body: TextButton(
                    onPressed: () {
                      openVoiceInput(c, capture: capture);
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pumpAndSettle();
    expect(find.textContaining('غير متاحين'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'بديل مكتوب');
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    capture.result!('late');
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  testWidgets('read dialog does not auto play and stop is effective',
      (tester) async {
    final reader = FakeReader();
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => Scaffold(
                body: TextButton(
                    onPressed: () {
                      openVoiceRead(c, 'مرحبا', reader: reader);
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(reader.starts, 0);
    await tester.tap(find.text('تشغيل الصوت'));
    await tester.pumpAndSettle();
    expect(reader.text, 'مرحبا');
    expect(reader.locale, 'ar-EG');
    await tester.tap(find.text('إيقاف الصوت'));
    await tester.pumpAndSettle();
    expect(reader.stops, 1);
    await tester.tap(find.text('إغلاق'));
    await tester.pumpAndSettle();
  });
  test('local notices are opt-in, generic and deduplicate terminal events',
      () async {
    const channel = MethodChannel('stage8-test-notices');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final notices = TaskNotices(channel: channel);
    await notices.terminal('private-task', ReplyStatus.done);
    expect(calls, isEmpty);
    expect(await notices.enable(), isTrue);
    await notices.terminal('private-task', ReplyStatus.done);
    await notices.terminal('private-task', ReplyStatus.done);
    await notices.terminal('private-task', ReplyStatus.streaming);
    expect(calls.map((v) => v.method), ['request', 'show']);
    expect(calls.last.arguments, {'kind': 'completed', 'id': 1});
    notices.disable();
    await notices.terminal('other', ReplyStatus.failed);
    expect(calls.length, 2);
    notices.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  test(
      'Android vault operations isolate host records with mocked secure storage',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    final vault = SessionVault(useAndroid: true);
    await Future.wait([
      vault.set('a', {'token': 'test-a'}),
      vault.set('b', {'token': 'test-b'}),
    ]);
    final reopened = SessionVault(useAndroid: true);
    expect((await reopened.read()).keys.toSet(), {'a', 'b'});
    await reopened.set('a', null);
    expect((await vault.read()).keys, ['b']);
    await reopened.set('b', null);
    expect(await vault.read(), isEmpty);
  });
  test('notification permission denial remains disabled, no show request',
      () async {
    const channel = MethodChannel('stage8-denied-notice');
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return false;
    });
    final notices = TaskNotices(channel: channel);
    expect(await notices.enable(), isFalse);
    await notices.terminal('task', ReplyStatus.done);
    expect(calls, ['request']);
    notices.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  test('typed diagnostic errors do not store sensitive exception text', () {
    expect(connectionDiagnostic(const HttpException('HTTP 401')),
        DiagnosticCode.authRequired);
    expect(connectionDiagnostic(IncompatibleServer()),
        DiagnosticCode.apiIncompatible);
    expect(connectionDiagnostic(const SocketException('private address')),
        DiagnosticCode.connectionFailed);
    expect(connectionDiagnostic(const FormatException('Host or GPU changed')),
        DiagnosticCode.identityMismatch);
    expect(connectionDiagnostic(StateError('empty')),
        DiagnosticCode.gpuUnavailable);
  });
  test('diagnostic history is bounded and turning it off clears it', () {
    final ledger = Diagnostics(limit: 2);
    ledger.record(DiagnosticCode.connected);
    ledger.record(DiagnosticCode.connected);
    expect(ledger.entries.length, 1);
    ledger.record(DiagnosticCode.generationFailed);
    ledger.record(DiagnosticCode.interrupted);
    expect(ledger.entries.map((e) => e.code),
        [DiagnosticCode.generationFailed, DiagnosticCode.interrupted]);
    ledger.toggle(false);
    ledger.record(DiagnosticCode.connected);
    expect(ledger.entries, isEmpty);
    ledger.dispose();
  });
}
