import 'package:flutter/material.dart';

import '../models/runtime_connection.dart';
import '../models/chat_models.dart';
import '../state/default_workspace_seeds.dart';

/// Session data only. GPU status, credentials and execution approvals never persist.
class WorkspaceData {
  ThemeMode theme = ThemeMode.light;
  Set<String> pins = {'videoStudio', 'projects', 'gpuSessions'};
  String project = DefaultWorkspaceSeeds.projects.first.id;
  String? current;
  final projects = [...DefaultWorkspaceSeeds.projects];
  final chats = [...DefaultWorkspaceSeeds.conversations];
  final threads = <String, List<PreviewMessage>>{};
  final legacyAgent = <PreviewMessage>[];
  final agentThreads = <String, List<PreviewMessage>>{};
  List<PreviewMessage> get agent => agentThreads.putIfAbsent(
      project, () => <PreviewMessage>[]);
  final browserTabs = <Map<String, dynamic>>[];
  final browserDevices = <String, Set<String>>{};
  final gpuRoles = <String, GpuNodeRole>{};
  final localModels = <String, String>{};
  final pending = <String, Map<String, dynamic>>{};
  final pinnedChats = <String>{};

  List<PreviewMessage> get messages => threads[current] ?? const [];

  String newId(String prefix) {
    final base = '$prefix-${DateTime.now().microsecondsSinceEpoch}';
    var id = base;
    var suffix = 0;
    while (chats.any((c) => c.id == id) || projects.any((p) => p.id == id)) {
      id = '$base-${++suffix}';
    }
    return id;
  }

  List<PreviewMessage> beginTurn(String text) {
    final id = current ??= newId('chat');
    final index = chats.indexWhere((c) => c.id == id);
    chats.insert(
        0,
        index < 0
            ? ConversationPreview(
                id: id,
                title: text.split('\n').first.characters.take(55).toString(),
                projectId: project,
              )
            : chats.removeAt(index));
    return threads.putIfAbsent(id, () => []);
  }

  Iterable<ConversationPreview> get ordered sync* {
    yield* chats.where((c) => pinnedChats.contains(c.id));
    yield* chats.where((c) => !pinnedChats.contains(c.id));
  }
}

abstract class WorkspaceStorage {
  WorkspaceData get data;
  final error = ValueNotifier<String?>(null);
  Future<void> save();
}

class InMemoryWorkspaceStorage extends WorkspaceStorage {
  @override
  final data = WorkspaceData();

  @override
  Future<void> save() async {}
}
