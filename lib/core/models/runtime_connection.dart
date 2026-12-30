/// Multi-GPU & API runtime node contract supporting separate connections per GPU card.
enum RuntimeProvider {
  colab,
  kaggle,
  ollama,
  geminiApi,
  openRouterApi,
  customServer,
}

enum RuntimeCapability {
  chatLlm,
  codingAgent,
  toolCallingVerified,
  videoRenderGpu,
  notebookBridge,
  sameHostTensorSplit,
  crossNodeRpcWorker,
}

/// Role assignment for independent GPU connections without VRAM contention.
enum GpuNodeRole {
  autoShared,
  chatAndAgent,
  videoRenderOnly,
  cloudPlanner,
}

enum NodeStatus {
  offline,
  ready,
  busy,
  degraded,
}

/// Capability card preventing weak/non-tool models from receiving coding-agent jobs.
class ModelCapabilityProfile {
  const ModelCapabilityProfile({
    required this.modelId,
    required this.displayName,
    this.supportsNativeTools = false,
    this.strongInArabic = true,
    this.suitableForFullAppCoding = false,
  });

  final String modelId;
  final String displayName;
  final bool supportsNativeTools;
  final bool strongInArabic;
  final bool suitableForFullAppCoding;
}

class RuntimeConnection {
  const RuntimeConnection({
    required this.id,
    required this.label,
    required this.provider,
    this.endpointUrl = '',
    this.notebookId = '',
    this.hostGroupId = '',
    this.deviceIndex = 0,
    this.gpuName = '',
    this.vramGb = 0.0,
    this.gpuCount = 1,
    this.hardwareAccelerationVerified = false,
    this.role = GpuNodeRole.autoShared,
    this.status = NodeStatus.offline,
    this.capabilities = const {RuntimeCapability.chatLlm},
    this.activeModel,
  });

  final String id;
  final String label;
  final RuntimeProvider provider;

  /// Independent endpoint URL for this GPU worker (even when sharing one physical host).
  final String endpointUrl;
  final String notebookId;

  /// Shared physical host identifier so two separate connections on the same server
  /// (e.g., Kaggle CUDA:0 and CUDA:1) are recognized as local peers.
  final String hostGroupId;

  /// Physical CUDA device index bound to this connection (e.g., 0 or 1).
  final int deviceIndex;
  final String gpuName;

  /// VRAM per GPU card on this connection (e.g., 15GB per T4).
  final double vramGb;

  /// Number of physical GPU cards owned by this single connection (1 when split per card).
  final int gpuCount;
  final bool hardwareAccelerationVerified;
  final GpuNodeRole role;
  final NodeStatus status;
  final Set<RuntimeCapability> capabilities;
  final ModelCapabilityProfile? activeModel;

  double get totalVramGb => vramGb * gpuCount;

  /// Realistic usable VRAM reserving ~15% for CUDA kernels & runtime overhead.
  double get usableVramGb => totalVramGb * 0.85;

  String get cudaBadge => isCloudApi ? '' : 'CUDA:$deviceIndex';

  bool get isConfigured => endpointUrl.trim().isNotEmpty;

  bool get isReachable =>
      status == NodeStatus.ready || status == NodeStatus.busy;

  bool get isIdleReady => status == NodeStatus.ready;

  bool get isCloudApi =>
      provider == RuntimeProvider.geminiApi ||
      provider == RuntimeProvider.openRouterApi;

  bool get hasMultiGpuOnSameHost => !isCloudApi && gpuCount >= 2;

  bool sharesPhysicalHostWith(RuntimeConnection other) {
    return !isCloudApi &&
        !other.isCloudApi &&
        hostGroupId.isNotEmpty &&
        hostGroupId == other.hostGroupId;
  }

  bool supports(RuntimeCapability capability) =>
      capabilities.contains(capability);

  RuntimeConnection copyWith({
    String? endpointUrl,
    String? notebookId,
    String? hostGroupId,
    int? deviceIndex,
    String? gpuName,
    double? vramGb,
    int? gpuCount,
    bool? hardwareAccelerationVerified,
    GpuNodeRole? role,
    NodeStatus? status,
    Set<RuntimeCapability>? capabilities,
    ModelCapabilityProfile? activeModel,
  }) {
    return RuntimeConnection(
      id: id,
      label: label,
      provider: provider,
      endpointUrl: endpointUrl ?? this.endpointUrl,
      notebookId: notebookId ?? this.notebookId,
      hostGroupId: hostGroupId ?? this.hostGroupId,
      deviceIndex: deviceIndex ?? this.deviceIndex,
      gpuName: gpuName ?? this.gpuName,
      vramGb: vramGb ?? this.vramGb,
      gpuCount: gpuCount ?? this.gpuCount,
      hardwareAccelerationVerified:
          hardwareAccelerationVerified ?? this.hardwareAccelerationVerified,
      role: role ?? this.role,
      status: status ?? this.status,
      capabilities: capabilities ?? this.capabilities,
      activeModel: activeModel ?? this.activeModel,
    );
  }
}
