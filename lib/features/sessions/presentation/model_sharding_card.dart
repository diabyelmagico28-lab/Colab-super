import 'package:flutter/material.dart';

import '../../../core/models/model_sharding.dart';
import '../../../core/state/workspace_coordinator.dart';
import '../../../core/theme/app_colors.dart';

/// Isolated panel card for planning & activating multi-GPU local model sharding.
class ModelShardingCard extends StatelessWidget {
  const ModelShardingCard({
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

  String _topologyLabel(ShardingTopology topology) {
    switch (topology) {
      case ShardingTopology.singleGpu:
        return 'كرت واحد (بدون تقسيم)';
      case ShardingTopology.sameHostTensorSplit:
        return 'تقسيم سريع داخل نفس السيرفر (اتصال موحّد)';
      case ShardingTopology.sameHostSplitConnections:
        return 'اتصالان منفصلان على نفس السيرفر (ربط محلي 127.0.0.1)';
      case ShardingTopology.crossNodeRpcPipeline:
        return 'تقسيم طبقي عبر سيرفرات مختلفة (llama.cpp RPC)';
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = coordinator.currentShardPlanPreview;
    final selected = coordinator.selectedShardedModel;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: const BorderRadius.all(Radius.circular(18)),
        border: Border.all(
          color: plan.isActive ? AppColors.statusGreen : border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (coordinator.sessions.active)
            const Text(
                'معاينة توزيع الذاكرة فقط. لا يتم تحميل النموذج على السيرفر.'),
          Row(
            children: [
              const Icon(
                Icons.hub_outlined,
                size: 18,
                color: AppColors.actionBlue,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'تقسيم نموذج محلي كبير على أكثر من كارت',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in coordinator.shardedModelPresets)
                ChoiceChip(
                  label: Text(
                    '${preset.parameterBillions}B · ${preset.quantization}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  selected: preset.modelId == selected.modelId,
                  onSelected: (_) =>
                      coordinator.selectShardedModelPreset(preset),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '${selected.displayName} — يحتاج ~${selected.requiredVramGb.toStringAsFixed(1)}GB · المتاح صافي: ${plan.totalUsableVramGb.toStringAsFixed(1)}GB',
            style: TextStyle(fontSize: 12.5, color: secondaryText),
          ),
          const SizedBox(height: 4),
          Text(
            'الوضع: ${_topologyLabel(plan.topology)}',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: plan.fitsInCluster ? primaryText : AppColors.statusAmber,
            ),
          ),
          if (plan.slices.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final slice in plan.slices)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '• ${slice.nodeLabel}: ${slice.assignedLayers} طبقة (${slice.ratioPercent}%) · ${slice.usableVramGb.toStringAsFixed(1)}GB',
                  style: TextStyle(fontSize: 12.5, color: secondaryText),
                ),
              ),
            if (plan.llamaCppTensorSplitArg.contains(','))
              Text(
                'معامل التقسيم: --tensor-split ${plan.llamaCppTensorSplitArg}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.actionBlue,
                ),
              ),
          ],
          if (plan.warningsAr.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final w in plan.warningsAr)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '• $w',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: plan.isDegraded || !plan.fitsInCluster
                        ? AppColors.statusAmber
                        : secondaryText,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: !coordinator.sessions.active &&
                    (plan.fitsInCluster || plan.isActive)
                ? coordinator.toggleActivateShardedModel
                : null,
            icon: Icon(
              plan.isActive ? Icons.stop_rounded : Icons.memory_rounded,
              size: 18,
            ),
            label: Text(
              plan.isActive
                  ? 'إيقاف التقسيم وتحرير الكروت'
                  : coordinator.sessions.active
                      ? 'التشغيل من مدير النماذج فقط'
                      : 'محاكاة التقسيم على الكروت التجريبية',
            ),
          ),
        ],
      ),
    );
  }
}
