import 'package:flutter/material.dart';

import '../../../core/models/runtime_connection.dart';
import '../../../core/state/workspace_coordinator.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/info_banner_card.dart';
import 'model_sharding_card.dart';
import 'model_library.dart';
import 'server_controls.dart';

/// Isolated UI panel for independent GPU connections (same host or separate servers).
class GpuSessionsPanel extends StatelessWidget {
  const GpuSessionsPanel({
    super.key,
    required this.coordinator,
    required this.cardBg,
    required this.border,
    required this.primaryText,
    required this.secondaryText,
  });

  final WorkspaceCoordinator coordinator;
  final Color cardBg;
  final Color border;
  final Color primaryText;
  final Color secondaryText;

  String _roleLabel(GpuNodeRole role) {
    switch (role) {
      case GpuNodeRole.autoShared:
        return 'تلقائي للجميع';
      case GpuNodeRole.chatAndAgent:
        return 'شات ووكيل';
      case GpuNodeRole.videoRenderOnly:
        return 'رندر فيديو';
      case GpuNodeRole.cloudPlanner:
        return 'تخطيط API';
    }
  }

  @override
  Widget build(BuildContext context) {
    final live = coordinator.sessions.active;
    final lockedIds = coordinator.shardedLockedNodeIds;
    final totalPhysical = coordinator.gpuPool.totalOnlinePhysicalGpus;
    final totalUsable = coordinator.gpuPool.totalOnlineUsableVramGb;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InfoBannerCard(
          text:
              '${live ? 'جلسات السيرفر' : 'وضع المعاينة'} · الكروت النشطة: $totalPhysical GPU · صافي الـ VRAM المدمج: ${totalUsable.toStringAsFixed(1)}GB.\nالذاكرة المتاحة تستبعد الكروت المشغولة واحتياطي التشغيل.',
          cardBg: cardBg,
          border: border,
          textColor: secondaryText,
        ),
        const SizedBox(height: 12),
        ServerControls(coordinator.sessions),
        OutlinedButton.icon(
          icon: const Icon(Icons.library_books_outlined),
          label: const Text('مكتبة النماذج المحلية'),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => ModelLibrary(coordinator.sessions),
          ),
        ),
        for (final node in coordinator.gpuPool.nodes)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: const BorderRadius.all(Radius.circular(18)),
              border: Border.all(
                color:
                    lockedIds.contains(node.id) ? AppColors.actionBlue : border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.circle,
                      size: 10,
                      color: node.isReachable
                          ? AppColors.statusGreen
                          : secondaryText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        node.label,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: primaryText,
                        ),
                      ),
                    ),
                    if (live)
                      TextButton(
                        onPressed: () => coordinator.sessions.toggle(node.id),
                        child: Text(coordinator.sessions.paused(node.id)
                            ? 'استئناف'
                            : 'فصل'),
                      )
                    else
                      TextButton(
                        onPressed: () =>
                            coordinator.toggleNodePreviewOnline(node.id),
                        child: Text(node.isReachable ? 'فصل' : 'تفعيل معاينة'),
                      ),
                  ],
                ),
                if (live) LiveStatus(coordinator.sessions, node),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        node.totalVramGb > 0
                            ? '${node.gpuName} · ${node.totalVramGb.toStringAsFixed(0)}GB · ${node.hostGroupId}${lockedIds.contains(node.id) ? ' · محجوز لنموذج مقسّم' : ''}'
                            : node.isCloudApi
                                ? 'خدمة سحابية'
                                : 'نموذج محلي',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: secondaryText),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!node.isModelService)
                      ActionChip(
                        label: Text(
                          _roleLabel(node.role),
                          style: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () => coordinator.cycleNodeRole(node.id),
                      )
                    else
                      Text(
                        node.provider == RuntimeProvider.llama
                            ? 'llama.cpp'
                            : node.provider == RuntimeProvider.ollama
                                ? 'Ollama'
                                : _roleLabel(node.role),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.actionBlue,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        const SizedBox(height: 6),
        ModelShardingCard(
          coordinator: coordinator,
          cardBg: cardBg,
          border: border,
          primaryText: primaryText,
          secondaryText: secondaryText,
        ),
      ],
    );
  }
}
