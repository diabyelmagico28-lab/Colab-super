import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/storage/file_workspace_storage.dart';
import 'package:flutter/services.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/widgets/message_body.dart';
import 'package:colab_super/app/app.dart';

void main() {
  Future<Directory> temp() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.delete(recursive: true));
    return d;
  }

  test('invalid JSON object with valid backup', () async {
    final d = await temp();
    final f = await FileWorkspaceStorage.open(d);
    final c = WorkspaceCoordinator(storage: f);
    c.sendHomePreviewMessage('رسالة من النسخة الاحتياطية');
    await f.save();
    await f.save();
    await File('${d.path}/workspace.json').writeAsString('{}');
    final restored = await FileWorkspaceStorage.open(d);
    expect(restored.data.projects, isNotEmpty);
    expect(restored.data.messages.first.text, 'رسالة من النسخة الاحتياطية');
    expect(restored.error.value, isNotNull);
  });
  test('interrupted very first write', () async {
    final d = await temp();
    await File('${d.path}/workspace.json.tmp').writeAsString('{"ver');
    final f = await FileWorkspaceStorage.open(d);
    expect(f.data.projects, isNotEmpty);
    expect(f.error.value, isNotNull);
    final fragment = d
        .listSync()
        .whereType<File>()
        .singleWhere((v) => v.path.contains('.tmp.damaged-'));
    expect(await fragment.readAsString(), '{"ver');
    WorkspaceCoordinator(storage: f).sendHomePreviewMessage('بعد الاستعادة');
    await f.save();
    expect((await FileWorkspaceStorage.open(d)).data.messages.first.text,
        'بعد الاستعادة');
  });
  test('100 rapid sends across 10 conversations', () async {
    final d = await temp();
    final f = await FileWorkspaceStorage.open(d);
    final c = WorkspaceCoordinator(storage: f);
    for (var i = 0; i < 100; i++) {
      if (i % 10 == 0) c.startNewHomeChat();
      c.sendHomePreviewMessage('رسالة $i');
    }
    await f.save();
    final f2 = await FileWorkspaceStorage.open(d);
    expect(
        f2.data.threads.values
            .expand((m) => m)
            .where((m) => m.isUser)
            .map((m) => m.text)
            .toSet()
            .length,
        100);
    expect(f2.data.messages.length, 20);
  });
  testWidgets('fenced code inside Markdown list has copy action', (t) async {
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: MessageBody('1. مثال\n\n   ~~~dart\n   print(1);\n   ~~~',
                style: TextStyle()))));
    expect(find.byTooltip('نسخ الكود'), findsOneWidget);
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.tap(find.byTooltip('نسخ الكود'));
    await t.pump();
    expect(copied, 'print(1);');
  });
  testWidgets('new button resets unsent text on empty thread', (t) async {
    await t.pumpWidget(const ColabSuperApp());
    await t.enterText(find.byType(TextField).first, 'مسودة');
    await t.tap(find.byTooltip('القائمة'));
    await t.pumpAndSettle();
    await t.tap(find.text('جديد'));
    await t.pumpAndSettle();
    expect(find.text('مسودة'), findsNothing);
  });
}
