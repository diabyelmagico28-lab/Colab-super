import 'dart:io';

import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/file_workspace_storage.dart';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('super-test-');
  });
  tearDown(() => directory.delete(recursive: true));

  test('rapid changes survive reopening with independent projects and threads',
      () async {
    final storage = await FileWorkspaceStorage.open(directory);
    final c = WorkspaceCoordinator(storage: storage);
    c.sendHomePreviewMessage('البداية');
    final first = c.currentChatId!;
    c.toggleChatPin(first);
    c.startNewHomeChat();
    expect(c.homeMessages, isEmpty);
    c.sendHomePreviewMessage('الثانية');
    expect(c.currentChatId, isNot(first));
    expect(c.saveProject('اختبار', 'وصف'), isTrue);
    expect(c.saveProject(' اختبار ', ''), isFalse);
    expect(c.homeMessages, isEmpty);
    c.saveProject('تعديل', 'جديد', original: c.activeProject);
    c.sendHomePreviewMessage('الثالثة');
    c.sendAgentPreviewMessage('رسالة الوكيل');
    c.toggleTheme();
    final pin = c.pinnedModules.first;
    c.togglePinModule(pin);
    await c.retrySave();
    expect(storage.error.value, isNull);
    final restored = WorkspaceCoordinator(
        storage: await FileWorkspaceStorage.open(directory));
    expect(restored.activeProject.name, 'تعديل');
    expect(restored.homeMessages.first.text, 'الثالثة');
    expect(restored.agentMessages.last.text, 'رسالة الوكيل');
    expect(restored.isDarkMode, isTrue);
    expect(restored.pinnedModuleIds, isNot(contains(pin.id.name)));
    expect(restored.conversations.first.id, first);
    restored.openChat(restored.conversations.first);
    expect(restored.activeProjectId, 'proj-colab-super');
    expect(restored.homeMessages.singleWhere((m) => m.isUser).text, 'البداية');
    await restored.retrySave();
  });

  test('damaged latest write recovers backup and preserves broken file',
      () async {
    final store = await FileWorkspaceStorage.open(directory);
    final c = WorkspaceCoordinator(storage: store);
    c.sendHomePreviewMessage('محفوظ');
    await c.retrySave();
    await File('${directory.path}/workspace.json').writeAsString('{');
    final recovered = await FileWorkspaceStorage.open(directory);
    expect(recovered.data.messages.first.text, 'محفوظ');
    expect(recovered.error.value, isNotNull);
    expect(
        directory.listSync().any((f) => f.path.contains('.damaged-')), isTrue);
  });

  test('unknown version is never replaced by an empty session', () async {
    final file = File('${directory.path}/workspace.json');
    await file.writeAsString('{"version":2}');
    await expectLater(FileWorkspaceStorage.open(directory),
        throwsA(isA<UnsupportedWorkspaceVersion>()));
    expect(await file.readAsString(), '{"version":2}');
  });

  test('failed write is visible and retry saves pending changes', () async {
    final store = await FileWorkspaceStorage.open(directory);
    final block =
        await Directory('${directory.path}/workspace.json.tmp').create();
    final c = WorkspaceCoordinator(storage: store);
    c.sendHomePreviewMessage('مؤقت');
    await c.retrySave();
    expect(store.error.value, isNotNull);
    await block.delete();
    await c.retrySave();
    expect(store.error.value, isNull);
    expect(
        (await FileWorkspaceStorage.open(directory)).data.messages.first.text,
        'مؤقت');
  });
}
