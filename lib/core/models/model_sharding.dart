/// Contracts for splitting a large local LLM across 2+ GPU cards safely.
enum ShardingTopology {
  singleGpu,

  /// Single unified endpoint owning 2+ GPUs on one host (direct PCIe tensor split).
  sameHostTensorSplit,

  /// Two or more separate connections (CUDA:0, CUDA:1) on the SAME physical server
  /// bridged over local loopback (127.0.0.1 / PCIe) with zero internet latency.
  sameHostSplitConnections,

  /// Layer-wise pipeline sharding across different physical servers via TCP RPC mesh.
  crossNodeRpcPipeline,
}

class ShardedModelSpec {
  const ShardedModelSpec({
    required this.modelId,
    required this.displayName,
    required this.parameterBillions,
    required this.quantization,
    required this.estimatedWeightsGb,
    required this.kvCacheReserveGb,
    required this.totalLayers,
  });

  final String modelId;
  final String displayName;
  final int parameterBillions;
  final String quantization;
  final double estimatedWeightsGb;
  final double kvCacheReserveGb;
  final int totalLayers;

  double get requiredVramGb => estimatedWeightsGb + kvCacheReserveGb;
}

class NodeShardSlice {
  const NodeShardSlice({
    required this.nodeId,
    required this.nodeLabel,
    required this.hostGroupId,
    required this.deviceIndex,
    required this.gpuCardsCount,
    required this.usableVramGb,
    required this.ratioPercent,
    required this.assignedLayers,
  });

  final String nodeId;
  final String nodeLabel;
  final String hostGroupId;
  final int deviceIndex;
  final int gpuCardsCount;
  final double usableVramGb;
  final int ratioPercent;
  final int assignedLayers;
}

class ModelShardPlan {
  const ModelShardPlan({
    required this.model,
    required this.topology,
    required this.slices,
    required this.totalUsableVramGb,
    required this.fitsInCluster,
    this.isActive = false,
    this.isDegraded = false,
    this.warningsAr = const [],
  });

  final ShardedModelSpec model;
  final ShardingTopology topology;
  final List<NodeShardSlice> slices;
  final double totalUsableVramGb;
  final bool fitsInCluster;
  final bool isActive;
  final bool isDegraded;
  final List<String> warningsAr;

  Set<String> get lockedNodeIds =>
      isActive ? slices.map((s) => s.nodeId).toSet() : const <String>{};

  int get totalPhysicalGpus =>
      slices.fold(0, (sum, s) => sum + s.gpuCardsCount);

  bool get isSamePhysicalHost =>
      topology == ShardingTopology.sameHostTensorSplit ||
      topology == ShardingTopology.sameHostSplitConnections;

  /// Generates ready-to-use `--tensor-split` weights for llama.cpp / local RPC bridge.
  String get llamaCppTensorSplitArg {
    if (slices.isEmpty) {
      return '';
    }
    if (topology == ShardingTopology.sameHostTensorSplit &&
        slices.length == 1 &&
        slices.first.gpuCardsCount >= 2) {
      final count = slices.first.gpuCardsCount;
      final each = (100 / count).round();
      return List.filled(count, '$each').join(',');
    }
    return slices.map((s) => '${s.ratioPercent}').join(',');
  }

  ModelShardPlan copyWith({
    bool? isActive,
    bool? isDegraded,
    List<String>? warningsAr,
  }) {
    return ModelShardPlan(
      model: model,
      topology: topology,
      slices: slices,
      totalUsableVramGb: totalUsableVramGb,
      fitsInCluster: fitsInCluster,
      isActive: isActive ?? this.isActive,
      isDegraded: isDegraded ?? this.isDegraded,
      warningsAr: warningsAr ?? this.warningsAr,
    );
  }
}
