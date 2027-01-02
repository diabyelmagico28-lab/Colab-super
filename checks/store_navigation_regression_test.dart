import 'package:colab_super/core/models/workspace_section.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('new stores do not move the eight original More modules', () {
    final ids = WorkspaceRegistry.modules.map((m) => m.id).toList();
    expect(ids.take(8), [
      WorkspaceModuleId.projects,
      WorkspaceModuleId.gpuSessions,
      WorkspaceModuleId.videoStudio,
      WorkspaceModuleId.agentFactory,
      WorkspaceModuleId.chatBrowser,
      WorkspaceModuleId.isolatedBrowser,
      WorkspaceModuleId.scheduledTasks,
      WorkspaceModuleId.customize,
    ]);
    expect(ids.skip(8), [
      WorkspaceModuleId.modelStore,
      WorkspaceModuleId.extensions,
    ]);
    expect(ids.toSet().length, ids.length);
  });
}
