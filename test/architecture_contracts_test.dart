import 'package:colab_super/core/models/agent_models.dart';
import 'package:colab_super/core/models/model_sharding.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/models/workspace_section.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'Two separate connections on the SAME server run parallel video & independent role split',
      () {
    final coordinator = WorkspaceCoordinator(
      storage: InMemoryWorkspaceStorage(),
    );

    // Connect CUDA:0 and CUDA:1 as TWO SEPARATE connections on 'server-dual-a'
    coordinator.toggleNodePreviewOnline('gpu-host1-card0');
    coordinator.toggleNodePreviewOnline('gpu-host1-card1');

    final card0 = coordinator.gpuPool.findById('gpu-host1-card0')!;
    final card1 = coordinator.gpuPool.findById('gpu-host1-card1')!;
    expect(card0.sharesPhysicalHostWith(card1), isTrue);
    expect(card0.deviceIndex, 0);
    expect(card1.deviceIndex, 1);
    expect(coordinator.gpuPool.onlineGpuNodes.length, 2);

    // Parallel 12-minute video render across both separate connections (6 + 6)
    coordinator.simulateParallelVideoDistribution();
    final chunks = coordinator.videoManifest.chunks;
    expect(coordinator.videoManifest.totalDurationSeconds, 720);
    expect(
      chunks.where((c) => c.assignedNodeId == 'gpu-host1-card0').length,
      6,
    );
    expect(
      chunks.where((c) => c.assignedNodeId == 'gpu-host1-card1').length,
      6,
    );

    // Dedicate Connection 1 (CUDA:0) to Chat/Agent -> Connection 2 (CUDA:1) takes all 12 video scenes
    coordinator.cycleNodeRole('gpu-host1-card0');
    expect(
      coordinator.videoManifest.chunks
          .every((c) => c.assignedNodeId == 'gpu-host1-card1'),
      isTrue,
    );
    expect(coordinator.gpuPool.pickNodeForChat()?.id, 'gpu-host1-card0');

    // Disconnect Connection 2 -> Connection 1 (still online for chat) doesn't lose chat
    coordinator.toggleNodePreviewOnline('gpu-host1-card1');
    expect(coordinator.gpuPool.pickNodeForChat()?.id, 'gpu-host1-card0');
  });

  test(
      'Model sharding recognizes two separate connections on SAME host as fast local split, and separate server as RPC',
      () {
    final coordinator = WorkspaceCoordinator(
      storage: InMemoryWorkspaceStorage(),
    );

    // Activate both separate connections from the SAME server (12.75GB + 12.75GB = 25.5GB usable)
    coordinator.toggleNodePreviewOnline('gpu-host1-card0');
    coordinator.toggleNodePreviewOnline('gpu-host1-card1');

    // 32B Q4 (~22.5GB) fits on the two separate connections of the SAME server -> fast local split!
    final plan32b = coordinator.currentShardPlanPreview;
    expect(plan32b.fitsInCluster, isTrue);
    expect(plan32b.topology, ShardingTopology.sameHostSplitConnections);
    expect(plan32b.isSamePhysicalHost, isTrue);
    expect(plan32b.slices.length, 2);
    expect(plan32b.llamaCppTensorSplitArg, '50,50');

    // Activate 32B sharding -> locks CUDA:0 and CUDA:1, while extra Colab GPU remains free for video!
    expect(coordinator.toggleActivateShardedModel(), isTrue);
    coordinator.toggleNodePreviewOnline('gpu-colab-extra');
    final freeVideoNodes = coordinator.gpuPool.availableVideoRenderNodes(
      lockedNodeIds: coordinator.shardedLockedNodeIds,
    );
    expect(freeVideoNodes.map((n) => n.id).toList(), ['gpu-colab-extra']);

    // Release 32B, allow extra Colab GPU into LLM pool, and plan 70B (~35GB) across 2 different hosts -> RPC
    coordinator.toggleActivateShardedModel();
    coordinator.cycleNodeRole('gpu-colab-extra'); // videoRenderOnly -> autoShared
    final model70b = coordinator.shardedModelPresets
        .firstWhere((m) => m.parameterBillions == 70);
    coordinator.selectShardedModelPreset(model70b);

    final plan70b = coordinator.currentShardPlanPreview;
    expect(plan70b.fitsInCluster, isTrue);
    expect(plan70b.topology, ShardingTopology.crossNodeRpcPipeline);
    expect(plan70b.slices.length, 3);
    expect(
      plan70b.slices.fold(0, (sum, s) => sum + s.assignedLayers),
      model70b.totalLayers,
    );

    // Activate 70B then drop one connection -> cluster stops safely & chat falls back to surviving GPU
    expect(coordinator.toggleActivateShardedModel(), isTrue);
    coordinator.toggleNodePreviewOnline('gpu-host1-card0');
    expect(coordinator.activeShardPlan?.isActive, isFalse);
    expect(coordinator.activeShardPlan?.isDegraded, isTrue);
    expect(
      coordinator.gpuPool
          .pickNodeForChat(activeShardPlan: coordinator.activeShardPlan),
      isNotNull,
    );
  });

  test('Isolated multi-account browsers keep cookies separate and bind to GPUs',
      () {
    final coordinator = WorkspaceCoordinator(
      storage: InMemoryWorkspaceStorage(),
    );
    final profiles = coordinator.browserProfiles;

    final chatBrowser = profiles.firstWhere((p) => !p.isIsolated);
    final isolated = profiles.where((p) => p.isIsolated).toList();
    expect(isolated.length, 2);

    final partitions = profiles.map((p) => p.cookiePartitionKey).toSet();
    expect(partitions.length, profiles.length);
    expect(chatBrowser.linkedNodeIds, isEmpty);
    expect(
      isolated[0].linkedNodeIds,
      ['gpu-host1-card0', 'gpu-host1-card1'],
    );
    expect(isolated[1].linkedNodeIds, ['gpu-colab-extra']);
  });

  test('Agent preflight, tool isolation, and JSON-leak guard enforce safety',
      () {
    final chatTools =
        WorkspaceRegistry.allowedToolNamespacesFor(PromptDomain.chatGeneral);
    final agentTools =
        WorkspaceRegistry.allowedToolNamespacesFor(PromptDomain.codingAgent);
    final videoTools =
        WorkspaceRegistry.allowedToolNamespacesFor(PromptDomain.videoStudio);

    expect(agentTools.intersection(videoTools), isEmpty);
    expect(chatTools.contains('scene_render_gpu'), isFalse);

    expect(
      ToolInvocationGuard.canMarkStepCompleted(
        responseText: '{"tool_call": "git_status_diff"}',
        toolsActuallyExecuted: false,
      ),
      isFalse,
    );
    expect(
      ToolInvocationGuard.canMarkStepCompleted(
        responseText: 'تم تشغيل الاختبارات بنجاح.',
        toolsActuallyExecuted: true,
      ),
      isTrue,
    );

    final coordinator = WorkspaceCoordinator(
      storage: InMemoryWorkspaceStorage(),
    );
    final preflight = coordinator.evaluateAgentPreflight();
    expect(preflight.canRunMutatingTools, isFalse);
    expect(preflight.blockingReasonsAr, isNotEmpty);

    // Active project & template selection stay synced in coordinator
    coordinator.setActiveProject('proj-video-series');
    expect(coordinator.activeProject.id, 'proj-video-series');
    coordinator.selectAgentTemplate(AppTemplateTarget.swiftUiIos);
    expect(coordinator.agentConfig.defaultTemplate, AppTemplateTarget.swiftUiIos);
  });

  test('Resilient transport cursor advances monotonically without SSE', () {
    const config = ResilientTransportConfig();
    expect(config.primaryMode, TransportMode.webSocket);
    expect(config.fallbackMode, TransportMode.resumablePolling);

    const cursor = StreamCursor(jobId: 'job-1');
    final next = cursor.advance(14, mode: TransportMode.resumablePolling);
    expect(next.lastEventId, 14);
    expect(next.activeMode, TransportMode.resumablePolling);
    expect(next.advance(9).lastEventId, 14);
  });
}
