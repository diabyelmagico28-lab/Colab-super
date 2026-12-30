import 'package:flutter/material.dart';

/// Swappable local persistence contract (in-memory in Stage 1, persistent DB in Stage 2).
abstract class WorkspaceStorage {
  ThemeMode loadThemeMode();
  void saveThemeMode(ThemeMode mode);

  Set<String> loadPinnedModuleIds();
  void savePinnedModuleIds(Set<String> ids);

  String loadActiveProjectId();
  void saveActiveProjectId(String projectId);
}

class InMemoryWorkspaceStorage implements WorkspaceStorage {
  ThemeMode _themeMode = ThemeMode.light;
  Set<String> _pinnedIds = {'videoStudio', 'projects', 'gpuSessions'};
  String _activeProjectId = 'proj-colab-super';

  @override
  ThemeMode loadThemeMode() => _themeMode;

  @override
  void saveThemeMode(ThemeMode mode) {
    _themeMode = mode;
  }

  @override
  Set<String> loadPinnedModuleIds() => Set<String>.from(_pinnedIds);

  @override
  void savePinnedModuleIds(Set<String> ids) {
    _pinnedIds = Set<String>.from(ids);
  }

  @override
  String loadActiveProjectId() => _activeProjectId;

  @override
  void saveActiveProjectId(String projectId) {
    _activeProjectId = projectId;
  }
}
