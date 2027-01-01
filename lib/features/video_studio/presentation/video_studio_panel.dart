import 'package:colab_super/features/projects/presentation/team_projects.dart';
import '../../../core/storage/team_store.dart';
import 'package:flutter/material.dart';

import '../../../core/state/workspace_coordinator.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/info_banner_card.dart';

/// Isolated UI panel for 10+ minute chunked video rendering across parallel GPUs.
class VideoStudioPanel extends StatelessWidget {
  const VideoStudioPanel({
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

  @override
  Widget build(BuildContext context) {
    final manifest = coordinator.videoManifest;
    final lockedIds = coordinator.shardedLockedNodeIds;
    final renderNodes = coordinator.gpuPool.availableVideoRenderNodes(
      lockedNodeIds: lockedIds,
    );
    final minutes = manifest.totalDurationSeconds ~/ 60;

    final countsByNode = <String, int>{};
    for (final chunk in manifest.chunks) {
      final assigned = chunk.assignedNodeId;
      if (assigned != null) {
        countsByNode[assigned] = (countsByNode[assigned] ?? 0) + 1;
      }
    }
    final distributionSummary = countsByNode.isEmpty
        ? 'لم يبدأ التوزيع بعد'
        : countsByNode.entries.map((e) {
            final node = coordinator.gpuPool.findById(e.key);
            final name = node?.cudaBadge.isNotEmpty == true
                ? '${node!.label} (${e.value} مشهد)'
                : '${e.key} (${e.value} مشهد)';
            return name;
          }).join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InfoBannerCard(
          text:
              '${manifest.title} ($minutes دقيقة) — الكروت الحرة للرندر المتوازي: ${renderNodes.length}${lockedIds.isNotEmpty ? ' (محجوز لنموذج مقسّم: ${lockedIds.length})' : ''}.\nالتوزيع الحالي: $distributionSummary.',
          cardBg: cardBg,
          border: border,
          textColor: primaryText,
        ),
        TeamButton(coordinator.owner,kind:TeamKind.video),
        const SizedBox(height: 10),
        InfoBannerCard(
          text: 'مسار الحفظ اللحظي على Drive:\n${manifest.driveOutputFolder}',
          cardBg: cardBg,
          border: border,
          textColor: secondaryText,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: renderNodes.isEmpty
              ? null
              : coordinator.simulateParallelVideoDistribution,
          icon: const Icon(Icons.bolt_rounded, size: 18),
          label: const Text('توزيع الـ 12 مشهد بالتوازي على الكروت النشطة'),
        ),
        const SizedBox(height: 12),
        for (final chunk in manifest.chunks)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: const BorderRadius.all(Radius.circular(14)),
              border: Border.all(color: border),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    'مشهد ${chunk.sceneIndex} (${chunk.durationSeconds} ث)',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: primaryText, fontSize: 14),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  chunk.assignedNodeId ?? 'بانتظار كرت GPU',
                  style: TextStyle(
                    color: chunk.assignedNodeId != null
                        ? AppColors.statusGreen
                        : secondaryText,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
