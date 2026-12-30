import 'package:colab_super/core/models/gpu_job.dart';
import 'package:colab_super/core/models/runtime_connection.dart';
import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/state/multi_gpu_pool.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const sample = DefaultWorkspaceSeeds.sampleVideoManifest;
  final ready =
      DefaultWorkspaceSeeds.initialNodes[1].copyWith(status: NodeStatus.ready);
  final pool = MultiGpuPool([ready]);
  test('only interrupted scenes resume, even after 100 readiness notifications',
      () {
    final mixed = sample.copyWith(chunks: [
      for (final x in sample.chunks)
        switch (x.sceneIndex) {
          1 => x.copyWith(
              status: SceneChunkStatus.failed, assignedNodeId: 'removed'),
          2 => x.copyWith(
              status: SceneChunkStatus.savedOnDrive,
              assignedNodeId: 'removed',
              driveCheckpointPath: 'ok'),
          3 => x.copyWith(
              status: SceneChunkStatus.rendering, assignedNodeId: ready.id),
          4 => x,
          _ => x.copyWith(
              status: SceneChunkStatus.rendering, assignedNodeId: 'removed'),
        }
    ]);
    final stalled = pool.failoverDisconnectedNode(
        manifest: mixed, failedNodeId: 'removed', lockedNodeIds: {ready.id});
    expect(stalled.chunks.where((x) => x.awaitingGpu), hasLength(8));
    final resumed = pool.resumeInterrupted(stalled);
    for (var i = 0; i < 4; i++) {
      expect(resumed.chunks[i], same(mixed.chunks[i]));
    }
    expect(
        resumed.chunks.skip(4).every((x) =>
            x.assignedNodeId == ready.id &&
            !x.interrupted &&
            x.status == SceneChunkStatus.rendering),
        isTrue);
    for (var n = 0; n < 100; n++) {
      expect(pool.resumeInterrupted(resumed), same(resumed));
    }
  });
  test(
      'unavailable cards, VRAM locks and role restrictions keep interrupted scenes waiting',
      () {
    final started = pool.distributeVideoChunks(sample);
    final stalled = pool.failoverDisconnectedNode(
        manifest: started, failedNodeId: ready.id);
    for (final blocked in [
      ready.copyWith(status: NodeStatus.busy),
      ready.copyWith(status: NodeStatus.offline),
      ready.copyWith(hardwareAccelerationVerified: false),
      ready.copyWith(role: GpuNodeRole.chatAndAgent),
    ]) {
      expect(MultiGpuPool([blocked]).resumeInterrupted(stalled), same(stalled));
    }
    expect(pool.resumeInterrupted(stalled, lockedNodeIds: {ready.id}),
        same(stalled));
    expect(pool.resumeInterrupted(sample), same(sample));
    expect(
        pool
            .resumeInterrupted(stalled)
            .chunks
            .every((x) => x.assignedNodeId == ready.id),
        isTrue);
  });
  test('automatic recovery after role change and release of model locks', () {
    final c = WorkspaceCoordinator(storage: InMemoryWorkspaceStorage());
    addTearDown(c.dispose);
    final first = DefaultWorkspaceSeeds.initialNodes.first.id;
    c.toggleNodePreviewOnline(first);
    c.toggleNodePreviewOnline(ready.id);
    expect(c.videoManifest, same(sample));
    c.simulateParallelVideoDistribution();
    expect(c.toggleActivateShardedModel(), isTrue);
    expect(c.videoManifest.chunks.every((x) => x.awaitingGpu), isTrue);
    c.toggleActivateShardedModel();
    expect(c.videoManifest.chunks.where((x) => x.assignedNodeId == first),
        hasLength(6));
    c.toggleNodePreviewOnline(first);
    c.cycleNodeRole(ready.id);
    expect(c.videoManifest.chunks.every((x) => x.awaitingGpu), isTrue);
    c.cycleNodeRole(ready.id);
    expect(c.videoManifest.chunks.every((x) => x.assignedNodeId == ready.id),
        isTrue);
  });
}
