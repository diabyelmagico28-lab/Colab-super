import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/features/voice/presentation/voice_input_dialog.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:speech_to_text_platform_interface/speech_to_text_platform_interface.dart';

class DelayedRecognizer extends SpeechToTextPlatform {
  Completer<bool> nativeStart = Completer<bool>();
  Completer<void>? cancellation;
  bool microphoneActive = false;
  int cancelCalls = 0, listenCalls = 0;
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
    listenCalls++;
    final started = await nativeStart.future;
    microphoneActive = started;
    if (started) onStatus!('listening');
    return started;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
    if (cancellation != null) await cancellation!.future;
    microphoneActive = false;
  }

  @override
  Future<void> stop() async {
    microphoneActive = false;
    onStatus!('notListening');
  }
}

void main() {
  testWidgets(
      'native start completing after the app timeout must not leave microphone running',
      (tester) async {
    final os = DelayedRecognizer();
    SpeechToTextPlatform.instance = os;
    final capture =
        SystemVoiceCapture.testing(SpeechToText.withMethodChannel());
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(os.cancelCalls, greaterThan(0));
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isFalse);
    expect(find.text('إيقاف التسجيل'), findsNothing);
    os.nativeStart.complete(true);
    await tester.pump();
    await tester.pump();
    final activeAfterTimeout = os.microphoneActive;
    final cancelCount = os.cancelCalls;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(activeAfterTimeout, isFalse,
        reason: 'native listen completed late; cancelCalls=$cancelCount');
  });

  testWidgets(
      'retry is gated until the timed-out native start and second cancellation settle',
      (tester) async {
    final os = DelayedRecognizer();
    SpeechToTextPlatform.instance = os;
    final capture =
        SystemVoiceCapture.testing(SpeechToText.withMethodChannel());
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: VoiceInputDialog(capture: capture))));
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(os.listenCalls, 1);
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    expect(os.listenCalls, 1);
    os.cancellation = Completer<void>();
    os.nativeStart.complete(true);
    await tester.pump();
    expect(os.cancelCalls, greaterThanOrEqualTo(2));
    // Even after the UI cancellation deadline, the original command is gated.
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    // Even if the old hardware started, no new attempt overlaps its cancel.
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    expect(os.listenCalls, 1);
    os.cancellation!.complete();
    await tester.pump();
    await tester.pump();
    expect(os.microphoneActive, isFalse);
    os.cancellation = null;
    os.nativeStart = Completer<bool>()..complete(true);
    await tester.tap(find.text('بدء التسجيل'));
    await tester.pump();
    expect(os.listenCalls, 2);
    expect(os.microphoneActive, isTrue);
    expect(find.text('إيقاف التسجيل'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(os.microphoneActive, isFalse);
  });
}
