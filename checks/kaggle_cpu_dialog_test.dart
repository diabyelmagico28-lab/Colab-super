import 'package:colab_super/features/sessions/presentation/kaggle_jobs_panel.dart';
import 'package:flutter/material.dart';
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
}
