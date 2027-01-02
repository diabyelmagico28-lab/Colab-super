import '../storage/phone_profile.dart';
import 'dart:async';
import 'package:flutter/material.dart';

import '../models/agent_models.dart';
import '../models/browser_profile.dart';
import '../models/chat_models.dart';
import '../models/gpu_job.dart';
import '../models/model_sharding.dart';
import '../models/runtime_connection.dart';
import '../models/transport_contract.dart';
import '../models/workspace_section.dart';
import '../storage/workspace_storage.dart';
import 'default_workspace_seeds.dart';
import 'multi_gpu_pool.dart';
import 'live_pool.dart';
import 'live_chat.dart';
import '../runtime/runtime_sessions.dart';
import '../runtime/browser_session.dart';
import '../runtime/task_notices.dart';
import '../runtime/diagnostics.dart';

/// Single source of truth connecting Chat, Multi-GPU Pool, Sharded LLMs, Video, and Agent.
class WorkspaceCoordinator extends ChangeNotifier {
  WorkspaceCoordinator({
    required WorkspaceStorage storage,
    this.owner = PhoneProfile.one,
    VideoRenderManifest initialManifest =
        DefaultWorkspaceSeeds.sampleVideoManifest,
  })  : _storage = storage,
        _videoManifest = initialManifest;

  final PhoneProfile owner;
  final WorkspaceStorage _storage;
  final taskNotices = TaskNotices();
  final diagnostics = Diagnostics();
  int? _lastConnections;
  WorkspaceData get _data => _storage.data;
  ValueNotifier<String?> get storageError => _storage.error;
  Future<void> retrySave() => _storage.save();

  void _changed() {
    _storage.save();
    notifyListeners();
  }

  int _currentTab = 0;

  final ResilientTransportConfig transportConfig =
      const ResilientTransportConfig();

  late final sessions = RuntimeSessions(_syncDevices, transportConfig,
      owner: owner,
      onDiagnostic: diagnostics.record,
      onForget: (host) {
        for (final links in _clearing.values) {
          if (links.isNotEmpty && links.first.startsWith('$host:'))
            links.clear();
        }
        _data.browserDevices
            .removeWhere((_, keys) => keys.first.startsWith('$host:'));
        _data.gpuRoles.removeWhere((key, _) => key.startsWith('$host:'));
        _storage.save();
      },
      excludedDevices: () => {
            for (final n in _gpuPool.gpuNodes)
              if (n.role == GpuNodeRole.videoRenderOnly) n.id,
            for (final scene in _videoManifest.chunks)
              if (scene.status == SceneChunkStatus.rendering &&
                  scene.assignedNodeId != null)
                scene.assignedNodeId!,
          });

  late final chat = LiveChat(sessions, _storage, _changed, notifyListeners,
      () => _gpuPool.chatBlockedHosts(shardedLockedNodeIds, _videoManifest),
      onTerminal: (key, status, needsAuthentication) {
    final code = needsAuthentication
        ? DiagnosticCode.authRequired
        : switch (status) {
            ReplyStatus.done => DiagnosticCode.completed,
            ReplyStatus.failed => DiagnosticCode.generationFailed,
            ReplyStatus.interrupted => DiagnosticCode.interrupted,
            ReplyStatus.busy => DiagnosticCode.providerBusy,
            _ => null,
          };
    if (code != null) diagnostics.record(code);
    unawaited(taskNotices.terminal(key, status));
  });

  void _syncDevices() {
    final (pool, plan, manifest) = reconcilePool(
        sessions, _gpuPool, _activeShardPlan, _videoManifest, _data.gpuRoles);
    _gpuPool = pool;
    _activeShardPlan = plan;
    _videoManifest = manifest;
    chat.syncConnections();
    final count = sessions.hosts.length;
    if (_lastConnections != count) {
      if (count > (_lastConnections ?? 0))
        diagnostics.record(DiagnosticCode.connected);
      if (_lastConnections != null && count < _lastConnections!)
        diagnostics.record(DiagnosticCode.disconnected);
      _lastConnections = count;
    }
    if (sessions.warning != null)
      diagnostics.record(DiagnosticCode.restoreFailed);
    if (storageError.value != null)
      diagnostics.record(DiagnosticCode.storageFailed);
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    browserDeck.dispose();
    chatDeck.dispose();
    chat.dispose();
    sessions.dispose();
    taskNotices.dispose();
    diagnostics.dispose();
    super.dispose();
  }

  MultiGpuPool _gpuPool =
      const MultiGpuPool(DefaultWorkspaceSeeds.initialNodes);

  ShardedModelSpec _selectedShardedModel =
      DefaultWorkspaceSeeds.shardedModelPresets.first;
  ModelShardPlan? _activeShardPlan;

  VideoRenderManifest _videoManifest;

  HybridAgentConfig _agentConfig = const HybridAgentConfig(
    plannerNodeId: 'cloud-gemini',
    workerNodeId: 'gpu-host1-card0',
    executionMode: AgentExecutionMode.reviewReadOnly,
  );

  List<BrowserSessionProfile> get browserProfiles =>
      DefaultWorkspaceSeeds.browserProfiles;
  Set<String> browserDevices(String id) =>
      Set.unmodifiable(_data.browserDevices[id] ?? <String>{});
  late final chatDeck = BrowserDeck(
      _storage, browserProfiles.where((p) => !p.isIsolated).toList(),
      chatOnly: true, owner: owner);
  late final browserDeck = BrowserDeck(_storage, browserProfiles, owner: owner);
  bool _closed = false;
  final _clearing = <String, Set<String>>{};
  Future<void> clearProfile(String id, Future<void> Function() erase) async {
    if (_closed ||
        browserDeck.has(id) ||
        chatDeck.has(id) ||
        _clearing.containsKey(id)) throw StateError('Busy');
    final previous = _data.browserDevices.remove(id)?.toSet() ?? <String>{};
    _clearing[id] = previous;
    Future<void> persist() async {
      if (!_closed) notifyListeners();
      await _storage.save();
      if (_storage.error.value != null) throw StateError('Link save failed');
    }

    try {
      // A process death between deletion and saving must not pair a new
      // browser login with the previous account's runtime.
      if (previous.isNotEmpty) await persist();
      await erase();
    } on TimeoutException {
      // The native operation may still succeed. Leave the profile detached.
      rethrow;
    } catch (_) {
      if (previous.isNotEmpty) {
        _data.browserDevices[id] = previous;
        await persist();
      }
      rethrow;
    } finally {
      _clearing.remove(id);
    }
  }

  bool setBrowserDevices(String id, Set<String> devices) {
    if (_closed || _clearing.containsKey(id)) return false;
    if (!browserProfiles.any((p) => p.id == id && p.isIsolated)) return false;
    if (devices.isEmpty) {
      _data.browserDevices.remove(id);
    } else {
      final host = devices.first.split(':').first;
      final online = sessions.nodes
          .where((n) =>
              n.hostGroupId == host && n.isReachable && !n.isModelService)
          .map(sessions.roleKey)
          .toSet();
      if (!online.containsAll(devices) ||
          _clearing.values.any(
              (keys) => keys.isNotEmpty && keys.first.startsWith('$host:')) ||
          _data.browserDevices.entries
              .any((e) => e.key != id && e.value.first.startsWith('$host:')))
        return false;
      _data.browserDevices[id] = Set.of(devices);
    }
    _changed();
    return true;
  }

  List<ShardedModelSpec> get shardedModelPresets =>
      DefaultWorkspaceSeeds.shardedModelPresets;
  List<ProjectSpace> get projects => List.unmodifiable(_data.projects);
  List<ConversationPreview> get conversations =>
      List.unmodifiable(_data.ordered);

  ThemeMode get themeMode => _data.theme;
  bool get isDarkMode => _data.theme == ThemeMode.dark;
  int get currentTab => _currentTab;
  MultiGpuPool get gpuPool => _gpuPool;
  ShardedModelSpec get selectedShardedModel => _selectedShardedModel;
  ModelShardPlan? get activeShardPlan => _activeShardPlan;
  VideoRenderManifest get videoManifest => _videoManifest;
  HybridAgentConfig get agentConfig => _agentConfig;
  List<PreviewMessage> get homeMessages => chat.visibleMessages;
  List<PreviewMessage> get legacyAgentMessages =>
      List.unmodifiable(_data.legacyAgent);
  List<PreviewMessage> get agentMessages => List.unmodifiable(_data.agent);
  Set<String> get pinnedModuleIds => Set.unmodifiable(_data.pins);
  String get activeProjectId => _data.project;

  ProjectSpace get activeProject {
    for (final p in projects) {
      if (p.id == _data.project) {
        return p;
      }
    }
    return projects.first;
  }

  void setActiveProject(String projectId) {
    if (_data.project == projectId || !projects.any((p) => p.id == projectId)) {
      return;
    }
    _data.project = projectId;
    _data.current = null;
    _changed();
  }

  int _draftRevision = 0;
  int get draftRevision => _draftRevision;
  String? get currentChatId => _data.current;
  bool isPinned(String id) => _data.pinnedChats.contains(id);
  List<PreviewMessage> history(String id) =>
      List.unmodifiable(_data.threads[id] ?? const <PreviewMessage>[]);

  void toggleChatPin(String id) {
    if (!_data.chats.any((c) => c.id == id)) return;
    if (!_data.pinnedChats.remove(id)) _data.pinnedChats.add(id);
    _changed();
  }

  void openChat(ConversationPreview chat) {
    if (!_data.chats.contains(chat)) return;
    _data.current = chat.id;
    _data.project = chat.projectId!;
    _currentTab = 0;
    _changed();
  }

  bool saveProject(String name, String description, {ProjectSpace? original}) {
    name = name.trim();
    if (name.isEmpty ||
        projects.any((p) =>
            p.id != original?.id &&
            p.name.toLowerCase() == name.toLowerCase())) {
      return false;
    }
    final project = ProjectSpace(
      id: original?.id ?? _data.newId('project'),
      name: name,
      description: description.trim(),
      repoSlug: original?.repoSlug ?? '',
      linkedDriveFolder: original?.linkedDriveFolder ?? '',
    );
    if (original == null) {
      _data.projects.add(project);
      _data.project = project.id;
      _data.current = null;
    } else {
      final index = _data.projects.indexOf(original);
      if (index < 0) return false;
      _data.projects[index] = project;
    }
    _changed();
    return true;
  }

  void selectAgentTemplate(AppTemplateTarget target) {
    if (_agentConfig.defaultTemplate == target) {
      return;
    }
    _agentConfig = _agentConfig.copyWith(defaultTemplate: target);
    notifyListeners();
  }

  Set<String> get shardedLockedNodeIds =>
      _activeShardPlan?.lockedNodeIds ?? const <String>{};

  ModelShardPlan get currentShardPlanPreview {
    if (_activeShardPlan != null &&
        _activeShardPlan!.model.modelId == _selectedShardedModel.modelId) {
      return _activeShardPlan!;
    }
    return _gpuPool.buildModelShardPlan(_selectedShardedModel,
        allowCrossNodeRpc: !sessions.active);
  }

  List<WorkspaceModuleItem> get pinnedModules {
    return WorkspaceRegistry.modules
        .where((m) => _data.pins.contains(m.id.name))
        .toList(growable: false);
  }

  AgentPreflightReport evaluateAgentPreflight({
    bool hasOpenRepository = false,
    bool hasGithubLinked = false,
    bool planApprovedByUser = false,
  }) {
    final planner = _gpuPool.findById(_agentConfig.plannerNodeId);
    final worker = _gpuPool.pickWorkerNodeForAgent();
    final hasShardedModel =
        _activeShardPlan != null && _activeShardPlan!.isActive;
    return AgentPreflightReport(
      hasOpenRepository: hasOpenRepository,
      hasGithubLinked: hasGithubLinked,
      hasReachablePlannerOrWorker:
          (planner?.isReachable ?? false) || worker != null || hasShardedModel,
      planApprovedByUser: planApprovedByUser,
    );
  }

  void setTab(int index) {
    if (_currentTab == index) {
      return;
    }
    _currentTab = index;
    notifyListeners();
  }

  void toggleTheme() {
    _data.theme =
        _data.theme == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _changed();
  }

  bool togglePinModule(WorkspaceModuleItem module) {
    final key = module.id.name;
    final added = !_data.pins.contains(key);
    if (added) {
      _data.pins.add(key);
    } else {
      _data.pins.remove(key);
    }
    _changed();
    return added;
  }

  void _moveScenesFrom(String nodeId) {
    _videoManifest = _gpuPool.failoverDisconnectedNode(
      manifest: _videoManifest,
      failedNodeId: nodeId,
      lockedNodeIds: shardedLockedNodeIds,
    );
  }

  void _poolChanged() {
    _videoManifest = _gpuPool.resumeInterrupted(_videoManifest,
        lockedNodeIds: shardedLockedNodeIds);
    notifyListeners();
  }

  void selectShardedModelPreset(ShardedModelSpec model) {
    _selectedShardedModel = model;
    if (_activeShardPlan != null &&
        _activeShardPlan!.model.modelId != model.modelId) {
      _activeShardPlan = null;
    }
    _poolChanged();
  }

  /// Activates or releases large-model sharding, automatically protecting VRAM from video jobs.
  bool toggleActivateShardedModel() {
    if (sessions.active) return false;
    if (_activeShardPlan != null && _activeShardPlan!.isActive) {
      _activeShardPlan = null;
      _poolChanged();
      return false;
    }

    final plan = _gpuPool.buildModelShardPlan(_selectedShardedModel,
        allowCrossNodeRpc: !sessions.active);
    if (!plan.fitsInCluster) {
      _activeShardPlan = plan.copyWith(isActive: false);
      _poolChanged();
      return false;
    }

    final activated = plan.copyWith(isActive: true, isDegraded: false);
    _activeShardPlan = activated;

    for (final lockedId in activated.lockedNodeIds) {
      _moveScenesFrom(lockedId);
    }
    _poolChanged();
    return true;
  }

  void toggleNodePreviewOnline(String nodeId) {
    if (sessions.active) return;
    final node = _gpuPool.findById(nodeId);
    if (node == null) {
      return;
    }
    final nextStatus = node.isReachable ? NodeStatus.offline : NodeStatus.ready;
    _gpuPool = _gpuPool.updateNode(node.copyWith(status: nextStatus));

    if (nextStatus == NodeStatus.offline) {
      if (_activeShardPlan != null &&
          _activeShardPlan!.lockedNodeIds.contains(nodeId)) {
        _activeShardPlan = _activeShardPlan!.copyWith(
          isActive: false,
          isDegraded: true,
          warningsAr: [
            'فصل الكرت ($nodeId) فأوقف النموذج المقسّم مؤقتاً — تم التحويل تلقائياً إلى المسار البديل.',
          ],
        );
      }
      _moveScenesFrom(nodeId);
    }
    _poolChanged();
  }

  void cycleNodeRole(String nodeId) {
    final node = _gpuPool.findById(nodeId);
    if (node == null || node.isModelService) {
      return;
    }
    const roles = [
      GpuNodeRole.autoShared,
      GpuNodeRole.chatAndAgent,
      GpuNodeRole.videoRenderOnly,
    ];
    final nextRole = roles[(roles.indexOf(node.role) + 1) % roles.length];
    _gpuPool = _gpuPool.updateNode(node.copyWith(role: nextRole));
    final key = sessions.roleKey(node);
    if (key != null) {
      if (nextRole == GpuNodeRole.autoShared) {
        _data.gpuRoles.remove(key);
      } else {
        _data.gpuRoles[key] = nextRole;
      }
      _storage.save();
    }

    if (nextRole == GpuNodeRole.videoRenderOnly &&
        _activeShardPlan != null &&
        _activeShardPlan!.lockedNodeIds.contains(nodeId)) {
      _activeShardPlan = _activeShardPlan!.copyWith(
        isActive: false,
        isDegraded: true,
        warningsAr: const [
          'تم تخصيص أحد كروت العنقود لرندر الفيديو فأُغلق تقسيم النموذج لحماية الـ VRAM.',
        ],
      );
    }
    if (nextRole == GpuNodeRole.chatAndAgent) {
      _moveScenesFrom(nodeId);
    }
    _poolChanged();
  }

  void simulateParallelVideoDistribution() {
    _videoManifest = _gpuPool.distributeVideoChunks(
      _videoManifest,
      lockedNodeIds: shardedLockedNodeIds,
    );
    notifyListeners();
  }

  void toggleAgentExecutionMode() {
    final nextMode =
        _agentConfig.executionMode == AgentExecutionMode.reviewReadOnly
            ? AgentExecutionMode.executeWithApproval
            : AgentExecutionMode.reviewReadOnly;
    _agentConfig = _agentConfig.copyWith(executionMode: nextMode);
    notifyListeners();
  }

  void startNewHomeChat() {
    chat.resetDraftChoice();
    _draftRevision++;
    _data.current = null;
    _currentTab = 0;
    _changed();
  }

  void sendHomePreviewMessage(String text) {
    if (text.trim().isEmpty || chat.running) return;

    final routeNode = _gpuPool.pickNodeForChat(
      activeShardPlan: _activeShardPlan,
    );
    final shardedLabel = (_activeShardPlan != null &&
            _activeShardPlan!.isActive)
        ? '${_activeShardPlan!.model.displayName} (مقسّم على ${_activeShardPlan!.totalPhysicalGpus} GPU)'
        : null;
    final routeLabel =
        shardedLabel ?? routeNode?.label ?? 'معاينة محلية (بدون سيرفر)';

    chat.preview(text, routeLabel);
  }

  Future<bool> sendAgentPreviewMessage(String text) async {
    _data.agent.add(
      PreviewMessage(
        id: 'au-${_data.agent.length}',
        text: text,
        isUser: true,
      ),
    );
    notifyListeners();
    try {
      await _storage.save();
      return storageError.value == null;
    } catch (_) {
      storageError.value = 'تعذّر حفظ رسالة الوكيل. أعد الحفظ.';
      return false;
    }
  }
}
