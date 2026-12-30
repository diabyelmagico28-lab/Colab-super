import 'package:colab_super/app/app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'Colab Super renders RTL, dual split connections on same host, sharding, video, agent, and settings',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const ColabSuperApp());

    final greetingFinder = find.text('مساء الخير');
    expect(greetingFinder, findsOneWidget);
    expect(find.text('كيف يمكنني مساعدتك؟'), findsOneWidget);

    final context = tester.element(greetingFinder);
    expect(Directionality.of(context), TextDirection.rtl);

    // Offline submit preserves the draft and never appends a simulated reply.
    await tester.enterText(find.byType(TextField).first, 'مرحباً Colab Super');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    expect(find.textContaining('معاينة التوجيه'), findsNothing);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'مرحباً Colab Super');
    expect(find.text('كيف يمكنني مساعدتك؟'), findsOneWidget);

    // Switch to Agent (Super) tab
    await tester.tap(find.byTooltip('الوكيل Super'));
    await tester.pumpAndSettle();
    expect(find.text('Super · مراجعة'), findsOneWidget);

    // Switch to More grid tab
    await tester.tap(find.byTooltip('المزيد'));
    await tester.pumpAndSettle();
    expect(find.text('جلسات GPU'), findsOneWidget);
    expect(find.text('استوديو الفيديو'), findsOneWidget);
    expect(find.text('المتصفح المعزول'), findsOneWidget);

    // Open GPU Sessions sheet and activate BOTH separate connections on the same server
    await tester.tap(find.text('جلسات GPU'));
    await tester.pumpAndSettle();
    expect(find.text('GPU 1 · اتصال 1 (CUDA:0)'), findsOneWidget);
    expect(find.text('GPU 2 · اتصال 2 (CUDA:1)'), findsOneWidget);

    await tester.tap(find.text('تفعيل معاينة').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('تفعيل معاينة').first);
    await tester.pumpAndSettle();
    expect(find.text('فصل'), findsNWidgets(2));

    await tester.tap(find.byTooltip('إغلاق القسم'));
    await tester.pumpAndSettle();

    // Open Video Studio panel and distribute all 12 scenes (6 + 6 across CUDA:0 and CUDA:1)
    await tester.tap(find.text('استوديو الفيديو'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('توزيع الـ 12 مشهد بالتوازي على الكروت النشطة'));
    await tester.pumpAndSettle();
    expect(find.textContaining('(6 مشهد)'), findsOneWidget);
    await tester.tap(find.byTooltip('إغلاق القسم'));
    await tester.pumpAndSettle();

    // Open Agent Factory panel and toggle execution mode
    await tester.tap(find.text('الوكيل والمصنع'));
    await tester.pumpAndSettle();
    expect(find.text('وضع المراجعة (عرض فقط)'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('وضع التنفيذ والموافقة'), findsOneWidget);
    await tester.tap(find.byTooltip('إغلاق القسم'));
    await tester.pumpAndSettle();

    // Open Settings sheet and toggle theme + verify live 2-GPU count sync
    await tester.tap(find.byTooltip('الإعدادات'));
    await tester.pumpAndSettle();
    expect(find.text('الإعدادات'), findsOneWidget);
    expect(find.text('فاتح'), findsOneWidget);
    expect(find.text('2 متصل'), findsOneWidget);

    await tester.tap(find.text('المظهر العام'));
    await tester.pumpAndSettle();
    expect(find.text('داكن'), findsOneWidget);

    await tester.tap(find.byTooltip('إغلاق'));
    await tester.pumpAndSettle();

    // Open Sidebar drawer
    await tester.tap(find.byTooltip('القائمة'));
    await tester.pumpAndSettle();
    expect(find.text('جديد'), findsOneWidget);
    expect(find.text('الدردشات'), findsOneWidget);
  });
}
