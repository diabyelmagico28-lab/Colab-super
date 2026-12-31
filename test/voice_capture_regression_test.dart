import 'dart:convert';
import 'dart:async';
import 'package:colab_super/features/voice/presentation/voice_input_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:speech_to_text_platform_interface/speech_to_text_platform_interface.dart';

class MockRecognizer extends SpeechToTextPlatform {
  bool canStart = true, autoStatus = true;
  int starts = 0, cancels = 0;
  Completer<bool>? pendingStart;
  @override
  Future<bool> initialize(
          {debugLogging = false, List<SpeechConfigOption>? options}) async =>
      true;
  @override
  Future<List<dynamic>> locales() async => ['ar_EG:Arabic Egypt'];
  @override
  Future<bool> listen(
      {String? localeId,
      partialResults = true,
      onDevice = false,
      int listenMode = 0,
      sampleRate = 0,
      SpeechListenOptions? options}) async {
    starts++;
    if (!canStart) return false;
    if (pendingStart != null) {
      final ok = await pendingStart!.future;
      if (!ok) return false;
    }
    if (autoStatus) onStatus!('listening');
    return true;
  }

  @override
  Future<void> stop() async {
    onStatus!('notListening');
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }

  void words(String text, {bool finalResult = false}) {
    onTextRecognition!(jsonEncode({
      'alternates': [
        {'recognizedWords': text, 'confidence': 0.9}
      ],
      'resultType': finalResult ? 2 : 0
    }));
  }
}

void main() {
  late MockRecognizer platform;
  late SystemVoiceCapture capture;
  setUp(() {
    platform = MockRecognizer();
    SpeechToTextPlatform.instance = platform;
    capture = SystemVoiceCapture.testing(SpeechToText.withMethodChannel());
  });
  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    await tester.pump();
    expect(platform.starts, 1);
    platform.words('مرحبا');
    await tester.pump();
  }

  testWidgets('OS notListening before final result must preserve final words',
      (tester) async {
    await start(tester);
    expect(find.text('مرحبا'), findsOneWidget);
    platform.onStatus!('notListening');
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    platform.words('مرحبا بالعالم', finalResult: true);
    platform.onStatus!('done');
    await tester.pump();
    final draft =
        tester.widget<TextField>(find.byType(TextField)).controller!.text;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(draft, 'مرحبا بالعالم',
        reason: 'notListening is not the final-result status');
  });
  testWidgets('manual stop must accept final words returned later',
      (tester) async {
    await start(tester);
    expect(find.text('مرحبا'), findsOneWidget);
    await tester.tap(find.text('إيقاف التسجيل'));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    platform.words('مرحبا بالعالم', finalResult: true);
    platform.onStatus!('done');
    await tester.pump();
    final draft =
        tester.widget<TextField>(find.byType(TextField)).controller!.text;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(draft, 'مرحبا بالعالم');
  });
  testWidgets('rejected native start must not show recording', (tester) async {
    platform.canStart = false;
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    final recordingShown = find.text('إيقاف التسجيل').evaluate().isNotEmpty;
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
    expect(find.textContaining('تعذّر التعرف'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    platform.canStart = true;
    expect(recordingShown, isFalse,
        reason: 'native listen returned false and no listening status');
  });

  testWidgets('missing final event times out without discarding partial draft',
      (tester) async {
    await start(tester);
    platform.onStatus!('notListening');
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('مرحبا'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
    expect(find.textContaining('تعذّر التعرف'), findsOneWidget);
    platform.words('stale result', finalResult: true);
    platform.onStatus!('done');
    await tester.pump();
    expect(find.text('مرحبا'), findsOneWidget);
    expect(platform.cancels, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets(
      'asynchronous listening confirmation succeeds without falsely recording early',
      (tester) async {
    platform.autoStatus = false;
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    expect(find.text('إيقاف التسجيل'), findsNothing);
    platform.onStatus!('listening');
    await tester.pump();
    expect(find.text('إيقاف التسجيل'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('no-result completion unlocks empty draft', (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    platform.onStatus!('notListening');
    platform.onStatus!('doneNoResult');
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
    expect(find.text('إيقاف التسجيل'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'dismissal while native start is pending re-cancels late microphone start',
      (tester) async {
    platform.pendingStart = Completer<bool>();
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    expect(platform.starts, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final cancellations = platform.cancels;
    expect(cancellations, greaterThan(0));
    platform.pendingStart!.complete(true);
    await tester.pump();
    await tester.pump();
    expect(platform.cancels, greaterThan(cancellations));
    expect(tester.takeException(), isNull);
  });
  testWidgets('final result without done status is retained at bounded timeout',
      (tester) async {
    await start(tester);
    platform.onStatus!('notListening');
    platform.words('مرحبا بالعالم', finalResult: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('مرحبا بالعالم'), findsOneWidget);
    expect(find.textContaining('تعذّر التعرف'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
