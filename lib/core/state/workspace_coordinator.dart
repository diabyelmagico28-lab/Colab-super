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

/// Single source of truth connecting Chat, Multi-GPU Pool, Sharded LLMs, Video, and Agent.
class WorkspaceCoordinator extends ChangeNotifier {
  WorkspaceCoordinator({
    required WorkspaceStorage storage,
  }) : _storage = storage {
    _themeMode = _storage.loadThemeMode();
    _pinnedModuleIds = _storage.loadPinnedModuleIds();
    _activeProjectId = _storage.loadActiveProjectId();
  }

  final WorkspaceStorage _storage;

  late ThemeMode _themeMode;
  late Set<String> _pinnedModuleIds;
  late String _activeProjectId;
  int _currentTab = 0;

  final ResilientTransportConfig transportConfig =
      const ResilientTransportConfig();

  MultiGpuPool _gpuPool =
      const MultiGpuPool(DefaultWorkspaceSeeds.initialNodes);

  ShardedModelSpec _selectedShardedModel =
      DefaultWorkspaceSeeds.shardedModelPresets.first;
  ModelShardPlan? _activeShardPlan;

  VideoRenderManifest _videoManifest =
      DefaultWorkspaceSeeds.sampleVideoManifest;

  HybridAgentConfig _agentConfig = const HybridAgentConfig(
    plannerNodeId: 'cloud-gemini',
    workerNodeId: 'gpu-host1-card0',
    executionMode: AgentExecutionMode.reviewReadOnly,
  );

  final List<PreviewMessage> _homeMessages = [];
  final List<PreviewMessage> _agentMessages =
      List<PreviewMessage>.from(DefaultWorkspaceSeeds.initialAgentMessages);

  List<BrowserSessionProfile> get browserProfiles =>
      DefaultWorkspaceSeeds.browserProfiles;
  List<ShardedModelSpec> get shardedModelPresets =>
      DefaultWorkspaceSeeds.shardedModelPresets;
  List<ProjectSpace> get projects => DefaultWorkspaceSeeds.projects;
  List<ConversationPreview> get conversations =>
      DefaultWorkspaceSeeds.conversations;

  ThemeMode get themeMode => _themeMode;
  bool get isDarkMode => _themeMode == ThemeMode.dark;
  int get currentTab => _currentTab;
  MultiGpuPool get gpuPool => _gpuPool;
  ShardedModelSpec get selectedShardedModel => _selectedShardedModel;
  ModelShardPlan? get activeShardPlan => _activeShardPlan;
  VideoRenderManifest get videoManifest => _videoManifest;
  HybridAgentConfig get agentConfig => _agentConfig;
  List<PreviewMessage> get homeMessages => List.unmodifiable(_homeMessages);
  List<PreviewMessage> get agentMessages => List.unmodifiable(_agentMessages);
  Set<String> get pinnedModuleIds => Set.unmodifiable(_pinnedModuleIds);
  String get activeProjectId => _activeProjectId;

  ProjectSpace get activeProject {
    for (final p in projects) {
      if (p.id == _activeProjectId) {
        return p;
      }
    }
    return projects.first;
  }

  void setActiveProject(String projectId) {
    if (_activeProjectId == projectId) {
      return;
    }
    _activeProjectId = projectId;
    _storage.saveActiveProjectId(projectId);
    notifyListeners();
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
    return _gpuPool.buildModelShardPlan(_selectedShardedModel);
  }

  List<WorkspaceModuleItem> get pinnedModules {
    return WorkspaceRegistry.modules
        .where((m) => _pinnedModuleIds.contains(m.id.name))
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
    _themeMode =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _storage.saveThemeMode(_themeMode);
    notifyListeners();
  }

  bool togglePinModule(WorkspaceModuleItem module) {
    final key = module.id.name;
    final added = !_pinnedModuleIds.contains(key);
    if (added) {
      _pinnedModuleIds.add(key);
    } else {
      _pinnedModuleIds.remove(key);
    }
    _storage.savePinnedModuleIds(_pinnedModuleIds);
    notifyListeners();
    return added;
  }

  void selectShardedModelPreset(ShardedModelSpec model) {
    _selectedShardedModel = model;
    if (_activeShardPlan != null &&
        _activeShardPlan!.model.modelId != model.modelId) {
      _activeShardPlan = null;
    }
    notifyListeners();
  }

  /// Activates or releases large-model sharding, automatically protecting VRAM from video jobs.
  bool toggleActivateShardedModel() {
    if (_activeShardPlan != null && _activeShardPlan!.isActive) {
      _activeShardPlan = null;
      notifyListeners();
      return false;
    }

    final plan = _gpuPool.buildModelShardPlan(_selectedShardedModel);
    if (!plan.fitsInCluster) {
      _activeShardPlan = plan.copyWith(isActive: false);
      notifyListeners();
      return false;
    }

    final activated = plan.copyWith(isActive: true, isDegraded: false);
    _activeShardPlan = activated;

    for (final lockedId in activated.lockedNodeIds) {
      _videoManifest = _gpuPool.failoverDisconnectedNode(
        manifest: _videoManifest,
        failedNodeId: lockedId,
        lockedNodeIds: activated.lockedNodeIds,
      );
    }
    notifyListeners();
    return true;
  }

  void toggleNodePreviewOnline(String nodeId) {
    final node = _gpuPool.findById(nodeId);
    if (node == null) {
      return;
    }
    final nextStatus =
        node.isReachable ? NodeStatus.offline : NodeStatus.ready;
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
      _videoManifest = _gpuPool.failoverDisconnectedNode(
        manifest: _videoManifest,
        failedNodeId: nodeId,
        lockedNodeIds: shardedLockedNodeIds,
      );
    }
    notifyListeners();
  }

  void cycleNodeRole(String nodeId) {
    final node = _gpuPool.findById(nodeId);
    if (node == null || node.isCloudApi) {
      return;
    }
    const roles = [
      GpuNodeRole.autoShared,
      GpuNodeRole.chatAndAgent,
      GpuNodeRole.videoRenderOnly,
    ];
    final nextRole = roles[(roles.indexOf(node.role) + 1) % roles.length];
    _gpuPool = _gpuPool.updateNode(node.copyWith(role: nextRole));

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
      _videoManifest = _gpuPool.failoverDisconnectedNode(
        manifest: _videoManifest,
        failedNodeId: nodeId,
        lockedNodeIds: shardedLockedNodeIds,
      );
    }
    notifyListeners();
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
    _homeMessages.clear();
    _currentTab = 0;
    notifyListeners();
  }

  void sendHomePreviewMessage(String text) {
    final routeNode = _gpuPool.pickNodeForChat(
      activeShardPlan: _activeShardPlan,
    );
    final shardedLabel =
        (_activeShardPlan != null && _activeShardPlan!.isActive)
            ? '${_activeShardPlan!.model.displayName} (مقسّم على ${_activeShardPlan!.totalPhysicalGpus} GPU)'
            : null;
    final routeLabel =
        shardedLabel ?? routeNode?.label ?? 'معاينة محلية (بدون سيرفر)';

    _homeMessages.add(
      PreviewMessage(
        id: 'u-${_homeMessages.length}',
        text: text,
        isUser: true,
      ),
    );
    _homeMessages.add(
      PreviewMessage(
        id: 'a-${_homeMessages.length}',
        text:
            'مسار التوجيه الحالي: $routeLabel.\nفي المرحلة 3 سيصل الرد الحي عبر WebSocket أو Polling قابل للاستكمال.',
        isUser: false,
        sourceNodeLabel: routeLabel,
      ),
    );
    notifyListeners();
  }

  void sendAgentPreviewMessage(String text) {
    _agentMessages.add(
      PreviewMessage(
        id: 'au-${_agentMessages.length}',
        text: text,
        isUser: true,
      ),
    );
    notifyListeners();
  }
}
