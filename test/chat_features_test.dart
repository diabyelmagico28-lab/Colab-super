import 'package:colab_super/main.dart' show WorkspaceBootstrap;
import 'package:colab_super/app/app.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/widgets/message_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'startup retries safely, opens stored chat and pins it from drawer',
      (tester) async {
    final storage = InMemoryWorkspaceStorage();
    final c = WorkspaceCoordinator(storage: storage);
    c.sendHomePreviewMessage('نص محفوظ');
    var attempts = 0;
    await tester.pumpWidget(WorkspaceBootstrap(open: () async {
      if (++attempts == 1) throw const FormatException();
      return storage;
    }));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إعادة المحاولة'));
    await tester.pumpAndSettle();
    expect(find.text('نص محفوظ'), findsOneWidget);
    await tester.tap(find.byTooltip('القائمة'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('تثبيت المحادثة').first);
    await tester.pumpAndSettle();
    expect(storage.data.pinnedChats, contains(c.currentChatId));
    expect(find.byTooltip('إلغاء تثبيت المحادثة'), findsOneWidget);
  });
  testWidgets(
      'drawer search finds Arabic message body, restores its project and chat',
      (tester) async {
    final storage = InMemoryWorkspaceStorage();
    final c = WorkspaceCoordinator(storage: storage);
    c.sendHomePreviewMessage('عنوان قديم');
    c.sendHomePreviewMessage('إعْداد المشروع');
    c.saveProject('تجربة', '');
    await tester.pumpWidget(ColabSuperApp(storage: storage));
    await tester.tap(find.byTooltip('القائمة'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('بحث'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'اعداد');
    await tester.pumpAndSettle();
    await tester.tap(find.text('عنوان قديم'));
    await tester.pumpAndSettle();
    expect(storage.data.project, 'proj-colab-super');
    expect(find.text('إعْداد المشروع'), findsOneWidget);
  });

  testWidgets('Markdown preserves code operators, LTR and clipboard contents',
      (tester) async {
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    const code = 'if (a < b && c > d) {\n  print("أ");\n}';
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: Directionality(
      textDirection: TextDirection.rtl,
      child: MessageBody('## عنوان\n**سطر**\n\n~~~dart\n$code\n~~~',
          style: TextStyle()),
    ))));
    expect(find.text('عنوان', findRichText: true), findsOneWidget);
    expect(
        tester.widget<Text>(find.text(code)).textDirection, TextDirection.ltr);
    await tester.tap(find.byTooltip('نسخ الكود'));
    await tester.pump();
    expect(copied, code);
  });

  testWidgets('iOS editing uses Arabic actions', (tester) async {
    await tester.pumpWidget(const ColabSuperApp());
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'نص عربي');
    final editable =
        tester.state<EditableTextState>(find.byType(EditableText).first);
    editable.selectAll(SelectionChangedCause.longPress);
    editable.showToolbar();
    await tester.pumpAndSettle();
    expect(find.text('نسخ'), findsOneWidget);
    expect(find.text('قص'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
