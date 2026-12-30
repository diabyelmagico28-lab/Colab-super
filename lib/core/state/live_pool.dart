import '../models/runtime_connection.dart';
import '../models/gpu_job.dart';
import '../models/model_sharding.dart';
import '../runtime/runtime_sessions.dart';
import 'default_workspace_seeds.dart';
import 'multi_gpu_pool.dart';

/// Swap live and preview inventories as a unit, retaining user role selections.
(MultiGpuPool, ModelShardPlan?, VideoRenderManifest) reconcilePool(
    RuntimeSessions sessions,
    MultiGpuPool previous,
    ModelShardPlan? plan,
    VideoRenderManifest manifest,
    Map<String, GpuNodeRole> roles) {
  final pool = sessions.active
      ? MultiGpuPool([
          for (final node in sessions.nodes)
            node.copyWith(role: roles[sessions.roleKey(node)]),
        ])
      : const MultiGpuPool(DefaultWorkspaceSeeds.initialNodes);

  if (plan != null && plan.isActive) {
    final fraction = plan.model.requiredVramGb / plan.totalUsableVramGb;
    final lost = plan.slices.any((slice) {
      final device = pool.findById(slice.nodeId);
      return device == null ||
          !device.isIdleReady ||
          device.usableVramGb < slice.usableVramGb * fraction;
    });
    if (lost) {
      plan = plan.copyWith(
          isActive: false,
          isDegraded: true,
          warningsAr: const [
            'توقفت خطة التقسيم بعد تغيّر الأجهزة أو الذاكرة المتاحة.'
          ]);
    }
  } else {
    plan = null;
  }
  final locked = plan?.lockedNodeIds ?? const <String>{};
  for (final old in previous.onlineGpuNodes) {
    if (pool.findById(old.id)?.isIdleReady != true) {
      manifest = pool.failoverDisconnectedNode(
          manifest: manifest, failedNodeId: old.id, lockedNodeIds: locked);
    }
  }
  manifest = pool.resumeInterrupted(manifest, lockedNodeIds: locked);
  return (pool, plan, manifest);
}
