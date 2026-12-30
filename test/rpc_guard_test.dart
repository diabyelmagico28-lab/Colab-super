import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/state/multi_gpu_pool.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/models/runtime_connection.dart';

void main() {
  test('RPC disabled and unsupported', () {
    final c = WorkspaceCoordinator(storage: InMemoryWorkspaceStorage());
    for (final id in [
      'gpu-host1-card0',
      'gpu-host1-card1',
      'gpu-colab-extra'
    ]) {
      c.toggleNodePreviewOnline(id);
    }
    c.cycleNodeRole('gpu-colab-extra');
    final m =
        c.shardedModelPresets.firstWhere((x) => x.parameterBillions == 70);
    for (final allowed in [false, true]) {
      final pool = allowed
          ? MultiGpuPool(c.gpuPool.nodes
              .map((x) => x.copyWith(capabilities: {RuntimeCapability.chatLlm}))
              .toList())
          : c.gpuPool;
      final p = pool.buildModelShardPlan(m, allowCrossNodeRpc: allowed);
      expect(p.fitsInCluster, isFalse);
      expect(p.slices, isEmpty);
    }
    c.dispose();
  });
}
