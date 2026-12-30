import '../models/gpu_job.dart';
import '../models/model_sharding.dart';
import '../models/runtime_connection.dart';

/// Orchestrates 2+ independent GPU connections (same host or cross-host), sharding, and failover.
class MultiGpuPool {
  const MultiGpuPool(this.nodes);

  final List<RuntimeConnection> nodes;

  List<RuntimeConnection> get gpuNodes =>
      nodes.where((n) => !n.isModelService).toList(growable: false);

  List<RuntimeConnection> get onlineGpuNodes =>
      gpuNodes.where((n) => n.isReachable).toList(growable: false);

  int get totalOnlinePhysicalGpus =>
      onlineGpuNodes.fold(0, (sum, n) => sum + n.gpuCount);

  double get totalOnlineUsableVramGb => onlineGpuNodes
      .where((n) => n.isIdleReady)
      .fold(0.0, (sum, n) => sum + n.usableVramGb);

  RuntimeConnection? findById(String id) {
    for (final node in nodes) {
      if (node.id == id) {
        return node;
      }
    }
    return null;
  }

  /// Picks an idle chat-capable GPU first, falling back to cloud API so chat never freezes.
  RuntimeConnection? pickNodeForChat({
    ModelShardPlan? activeShardPlan,
  }) {
    if (activeShardPlan != null &&
        activeShardPlan.isActive &&
        !activeShardPlan.isDegraded &&
        activeShardPlan.slices.isNotEmpty) {
      final primary = findById(activeShardPlan.slices.first.nodeId);
      if (primary != null && primary.isIdleReady) {
        return primary;
      }
    }
    for (final node in nodes) {
      if (!node.isModelService &&
          node.isIdleReady &&
          node.role != GpuNodeRole.videoRenderOnly &&
          node.supports(RuntimeCapability.chatLlm)) {
        return node;
      }
    }
    for (final node in nodes) {
      if (node.isModelService &&
          node.isIdleReady &&
          node.supports(RuntimeCapability.chatLlm)) {
        return node;
      }
    }
    return null;
  }

  /// Picks a dedicated worker GPU for coding-agent execution without interrupting video render.
  RuntimeConnection? pickWorkerNodeForAgent() {
    for (final node in nodes) {
      if (!node.isModelService &&
          node.isIdleReady &&
          node.role != GpuNodeRole.videoRenderOnly &&
          node.supports(RuntimeCapability.codingAgent)) {
        return node;
      }
    }
    return null;
  }

  /// Returns hardware-verified GPUs free for video rendering (excluding sharded-LLM locked nodes).
  List<RuntimeConnection> availableVideoRenderNodes({
    Set<String> lockedNodeIds = const <String>{},
  }) {
    return nodes.where((node) {
      return !node.isModelService &&
          node.isIdleReady &&
          !lockedNodeIds.contains(node.id) &&
          node.hardwareAccelerationVerified &&
          node.role != GpuNodeRole.chatAndAgent &&
          node.supports(RuntimeCapability.videoRenderGpu);
    }).toList(growable: false);
  }

  /// Builds a VRAM & layer sharding plan preferring same-host connections before cross-host RPC.
  ModelShardPlan buildModelShardPlan(
    ShardedModelSpec model, {
    bool allowCrossNodeRpc = true,
  }) {
    final llmGpus = onlineGpuNodes
        .where((n) =>
            n.isIdleReady &&
            n.hardwareAccelerationVerified &&
            n.role != GpuNodeRole.videoRenderOnly &&
            n.supports(RuntimeCapability.chatLlm))
        .toList(growable: false);

    if (llmGpus.isEmpty) {
      return ModelShardPlan(
        model: model,
        topology: ShardingTopology.singleGpu,
        slices: const [],
        totalUsableVramGb: 0.0,
        fitsInCluster: false,
        warningsAr: const [
          'لا توجد كروت GPU متصلة ومسموح لها بتشغيل النماذج حالياً.',
        ],
      );
    }

    // 1) Single connection already fits (1x GPU or single unified multi-GPU endpoint)
    for (final node in llmGpus) {
      if (node.usableVramGb >= model.requiredVramGb) {
        final topology = node.hasMultiGpuOnSameHost &&
                node.supports(RuntimeCapability.sameHostTensorSplit)
            ? ShardingTopology.sameHostTensorSplit
            : ShardingTopology.singleGpu;
        return ModelShardPlan(
          model: model,
          topology: topology,
          slices: [
            NodeShardSlice(
              nodeId: node.id,
              nodeLabel: node.label,
              hostGroupId: node.hostGroupId,
              deviceIndex: node.deviceIndex,
              gpuCardsCount: node.gpuCount,
              usableVramGb: node.usableVramGb,
              ratioPercent: 100,
              assignedLayers: model.totalLayers,
            ),
          ],
          totalUsableVramGb: node.usableVramGb,
          fitsInCluster: true,
          warningsAr: topology == ShardingTopology.sameHostTensorSplit
              ? const [
                  'تقسيم سريع داخل نفس السيرفر (PCIe Tensor Split) بدون تأخير شبكة.',
                ]
              : const [],
        );
      }
    }

    // 2) Two or more SEPARATE connections on the SAME physical host (e.g., CUDA:0 + CUDA:1)
    final byHost = <String, List<RuntimeConnection>>{};
    for (final node in llmGpus) {
      if (node.hostGroupId.isNotEmpty) {
        byHost.putIfAbsent(node.hostGroupId, () => []).add(node);
      }
    }
    for (final entry in byHost.entries) {
      final group = entry.value;
      if (group.length >= 2) {
        final groupUsable = group.fold(0.0, (sum, n) => sum + n.usableVramGb);
        if (groupUsable >= model.requiredVramGb) {
          return _buildMultiConnectionPlan(
            model: model,
            poolNodes: group,
            topology: ShardingTopology.sameHostSplitConnections,
            totalUsable: groupUsable,
            fits: true,
            warnings: [
              'اتصالان منفصلان على نفس السيرفر (${entry.key}) — تقسيم محلي سريع عبر 127.0.0.1 / PCIe بدون تأخير إنترنت.',
            ],
          );
        }
      }
    }

    // 3) Combine across all eligible nodes (same-host group or cross-host RPC pipeline)
    final rpcNodes = allowCrossNodeRpc
        ? llmGpus
            .where((n) => n.supports(RuntimeCapability.crossNodeRpcWorker))
            .toList(growable: false)
        : const <RuntimeConnection>[];

    final poolForSplit = rpcNodes.length >= 2 ? rpcNodes : llmGpus;
    final totalUsable =
        poolForSplit.fold(0.0, (sum, n) => sum + n.usableVramGb);
    final fits = totalUsable >= model.requiredVramGb;

    final distinctHosts = poolForSplit
        .map((n) => n.hostGroupId.isNotEmpty ? n.hostGroupId : n.id)
        .toSet();
    final allShareSameHost =
        poolForSplit.length >= 2 && distinctHosts.length == 1;

    final ShardingTopology topology;
    if (allShareSameHost) {
      topology = ShardingTopology.sameHostSplitConnections;
    } else if (poolForSplit.length >= 2) {
      topology = ShardingTopology.crossNodeRpcPipeline;
    } else {
      topology = ShardingTopology.singleGpu;
    }

    final warnings = <String>[];
    if (topology == ShardingTopology.sameHostSplitConnections) {
      warnings.add(
        'الكروت على نفس السيرفر (${distinctHosts.first}) باتصالات منفصلة — ربط محلي بدون تأخير إنترنت.',
      );
    } else if (topology == ShardingTopology.crossNodeRpcPipeline) {
      warnings.add(
        'التقسيم عبر سيرفرات مختلفة (llama.cpp RPC) يتطلب نفق TCP مستقر (Tailscale/wstunnel) وسرعته أبطأ من كرتين على نفس السيرفر.',
      );
    }
    if (!fits) {
      final need = model.requiredVramGb.toStringAsFixed(1);
      final have = totalUsable.toStringAsFixed(1);
      warnings.add(
        'الـ VRAM الصافية المتاحة (${have}GB) أقل من المطلوب للنموذج (${need}GB) — فعّل كرتاً إضافياً أو اختر ضغطاً أصغر.',
      );
    }

    return _buildMultiConnectionPlan(
      model: model,
      poolNodes: poolForSplit,
      topology: topology,
      totalUsable: totalUsable,
      fits: fits,
      warnings: warnings,
    );
  }

  ModelShardPlan _buildMultiConnectionPlan({
    required ShardedModelSpec model,
    required List<RuntimeConnection> poolNodes,
    required ShardingTopology topology,
    required double totalUsable,
    required bool fits,
    required List<String> warnings,
  }) {
    final slices = <NodeShardSlice>[];
    var assignedLayersSoFar = 0;
    var assignedPercentSoFar = 0;

    for (var i = 0; i < poolNodes.length; i++) {
      final node = poolNodes[i];
      final isLast = i == poolNodes.length - 1;
      final share = totalUsable > 0 ? node.usableVramGb / totalUsable : 0.0;

      final pct = isLast
          ? (100 - assignedPercentSoFar).clamp(0, 100)
          : (share * 100).round();
      final layers = isLast
          ? (model.totalLayers - assignedLayersSoFar)
              .clamp(0, model.totalLayers)
          : (share * model.totalLayers).round();

      assignedPercentSoFar += pct;
      assignedLayersSoFar += layers;

      slices.add(
        NodeShardSlice(
          nodeId: node.id,
          nodeLabel: node.label,
          hostGroupId: node.hostGroupId,
          deviceIndex: node.deviceIndex,
          gpuCardsCount: node.gpuCount,
          usableVramGb: node.usableVramGb,
          ratioPercent: pct,
          assignedLayers: layers,
        ),
      );
    }

    return ModelShardPlan(
      model: model,
      topology: topology,
      slices: slices,
      totalUsableVramGb: totalUsable,
      fitsInCluster: fits,
      warningsAr: warnings,
    );
  }

  /// Round-robin assigns unfinished scene chunks across active unlocked video GPUs.
  VideoRenderManifest distributeVideoChunks(
    VideoRenderManifest manifest, {
    Set<String> lockedNodeIds = const <String>{},
  }) {
    return _assign(manifest, lockedNodeIds, (chunk) => !chunk.isDone);
  }

  /// Repeated ready notifications must not move work already in progress.
  VideoRenderManifest resumeInterrupted(VideoRenderManifest manifest,
      {Set<String> lockedNodeIds = const <String>{}}) {
    if (!manifest.chunks.any((c) => c.awaitingGpu)) return manifest;
    return _assign(manifest, lockedNodeIds, (chunk) => chunk.awaitingGpu);
  }

  VideoRenderManifest _assign(VideoRenderManifest manifest,
      Set<String> lockedNodeIds, bool Function(VideoSceneChunk) eligible) {
    final renderNodes = availableVideoRenderNodes(lockedNodeIds: lockedNodeIds);
    if (renderNodes.isEmpty) {
      return manifest;
    }

    var cursor = 0;
    final updated = manifest.chunks.map((chunk) {
      if (!eligible(chunk)) {
        return chunk;
      }
      final targetNode = renderNodes[cursor % renderNodes.length];
      cursor++;
      return chunk.copyWith(
        assignedNodeId: targetNode.id,
        status: SceneChunkStatus.rendering,
      );
    }).toList(growable: false);

    return manifest.copyWith(chunks: updated);
  }

  /// Auto-failover: when one GPU disconnects or is locked, reassign its unfinished scenes.
  VideoRenderManifest failoverDisconnectedNode({
    required VideoRenderManifest manifest,
    required String failedNodeId,
    Set<String> lockedNodeIds = const <String>{},
  }) {
    final blocked = {...lockedNodeIds, failedNodeId};
    final survivors = availableVideoRenderNodes(lockedNodeIds: blocked);

    var cursor = 0;
    final updated = manifest.chunks.map((chunk) {
      if (chunk.status != SceneChunkStatus.rendering ||
          chunk.assignedNodeId != failedNodeId) {
        return chunk;
      }
      if (survivors.isEmpty) {
        return chunk.copyWith(
          clearAssignedNode: true,
          interrupted: true,
          status: SceneChunkStatus.pending,
        );
      }
      final fallbackNode = survivors[cursor % survivors.length];
      cursor++;
      return chunk.copyWith(
        assignedNodeId: fallbackNode.id,
        status: SceneChunkStatus.rendering,
      );
    }).toList(growable: false);

    return manifest.copyWith(chunks: updated);
  }

  // Ollama owns its device placement, so protect every GPU on a busy host.
  Set<String> chatBlockedHosts(
      Set<String> locks, VideoRenderManifest manifest) {
    final occupied = {
      ...locks,
      for (final scene in manifest.chunks)
        if (scene.status == SceneChunkStatus.rendering) scene.assignedNodeId,
    };
    return {
      for (final n in gpuNodes)
        if (occupied.contains(n.id) || n.role == GpuNodeRole.videoRenderOnly)
          n.hostGroupId
    };
  }

  MultiGpuPool updateNode(RuntimeConnection updated) {
    final next = nodes
        .map((n) => n.id == updated.id ? updated : n)
        .toList(growable: false);
    return MultiGpuPool(next);
  }
}
