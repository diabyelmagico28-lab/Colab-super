import 'dart:convert';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'dart:io';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/file_workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('legacy notes survive without implicit project assignment', () {
    final raw =
        jsonDecode(encodeWorkspace(WorkspaceData())) as Map<String, dynamic>;
    raw.remove('agentThreads');
    raw['agent'] = [
      {'id': 'old', 'text': 'legacy note', 'user': true, 'reply': 'preview'}
    ];
    final saved =
        decodeWorkspace(encodeWorkspace(decodeWorkspace(jsonEncode(raw))));
    expect(saved.legacyAgent.single.text, 'legacy note');
    expect(saved.agent, isEmpty);
  });
  for (final reopen in [false, true]) {
    test('agent history stays in project A, reopen=$reopen', () async {
      final dir = await Directory.systemTemp.createTemp('scope');
      addTearDown(() => dir.delete(recursive: true));
      Future<WorkspaceCoordinator> open() async =>
          WorkspaceCoordinator(storage: await FileWorkspaceStorage.open(dir));
      var c = await open();
      final a = c.activeProjectId;
      c.sendAgentPreviewMessage('only-project-A');
      expect(c.saveProject('Project B', ''), isTrue);
      final b = c.activeProjectId;
      expect(a, isNot(b));
      await c.retrySave();
      expect(c.storageError.value, isNull);
      if (reopen) c = await open();
      expect(c.activeProjectId, b);
      expect(c.agentMessages.map((m) => m.text),
          isNot(contains('only-project-A')));
      c.setActiveProject(a);
      expect(c.agentMessages.last.text, 'only-project-A');
      await c.retrySave();
    });
  }
  test('fresh workspace has no fabricated user turns', () async {
    final dir = await Directory.systemTemp.createTemp('empty');
    addTearDown(() => dir.delete(recursive: true));
    final c =
        WorkspaceCoordinator(storage: await FileWorkspaceStorage.open(dir));
    expect(c.agentMessages.where((m) => m.isUser), isEmpty);
  });
}
