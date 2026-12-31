import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:colab_super/core/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/runtime/task_notices.dart';
import 'package:colab_super/features/settings/presentation/stage8_panels.dart';
import 'package:colab_super/features/voice/presentation/voice_read_dialog.dart';

class _Reader implements VoiceReader {
  int plays = 0;
  @override
  Future<void> speak(String text, String locale) async {
    plays++;
  }

  @override
  Future<void> stop() async {}
}

void main() {
  Future<void> open(WidgetTester tester,
      Future<void> Function(BuildContext) dialog, double scale) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate
        ],
        theme: AppTheme.light(),
        builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: Builder(
            builder: (ctx) => Scaffold(
                body: TextButton(
                    onPressed: () {
                      dialog(ctx);
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('notification settings fit small phone at $scale text size',
        (tester) async {
      const channel = MethodChannel('layout-notices');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => true);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final notices = TaskNotices(channel: channel);
      await open(tester, (ctx) => showTaskNotices(ctx, notices), scale);
      expect(tester.takeException(), isNull);
      final toggle = find.byType(Switch);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(notices.enabled.value, isTrue);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
      notices.dispose();
    });
    testWidgets('TTS controls fit small phone at $scale text size',
        (tester) async {
      final reader = _Reader();
      await open(
          tester, (ctx) => openVoiceRead(ctx, 'مرحبا', reader: reader), scale);
      expect(tester.takeException(), isNull);
      final play = find.text('تشغيل الصوت');
      await tester.ensureVisible(play);
      await tester.pumpAndSettle();
      await tester.tap(play);
      await tester.pumpAndSettle();
      expect(reader.plays, 1);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
    });
  }
}
