import 'package:colab_super/features/sessions/presentation/kaggle_jobs_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('direct link starts CPU only and clears rejected input',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: OfficialNotebookPanel()))));
    expect(find.textContaining('للاختبار اختر CPU فقط'), findsOneWidget);
    await tester.tap(find.text('Kaggle · اختبار الربط المباشر'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Accelerator = None (CPU فقط)'), findsOneWidget);
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, 'invalid-input');
    await tester.tap(find.text('تحقق من اتصال الدفتر'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.textContaining('الصق رابط'), findsOneWidget);
    expect(
        tester
            .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'نفّذ اختبار خلية'))
            .onPressed,
        isNull);
  });
  testWidgets('one tap imports clipboard only after explicit gesture', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        reads++;
        return {'text': 'not-an-official-link'};
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: OfficialNotebookPanel()),
        ),
      ),
    );
    await tester.tap(find.text('Kaggle · اختبار الربط المباشر'));
    await tester.pumpAndSettle();
    expect(reads, 0);
    await tester.tap(find.text('استيراد الرابط المنسوخ وربطه'));
    await tester.pumpAndSettle();
    expect(reads, 1);
    expect(find.textContaining('الصق رابط'), findsOneWidget);
    expect(find.text('not-an-official-link'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'نفّذ اختبار خلية'),
          )
          .onPressed,
      isNull,
    );
  });
}
