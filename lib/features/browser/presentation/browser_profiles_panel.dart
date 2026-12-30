import 'package:flutter/material.dart';

import '../../../core/state/workspace_coordinator.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/info_banner_card.dart';

/// Isolated UI panel distinguishing Chat Browser from multi-account GPU Session Browsers.
class BrowserProfilesPanel extends StatelessWidget {
  const BrowserProfilesPanel({
    super.key,
    required this.coordinator,
    required this.showIsolated,
    required this.cardBg,
    required this.border,
    required this.primaryText,
    required this.secondaryText,
  });

  final WorkspaceCoordinator coordinator;
  final bool showIsolated;
  final Color cardBg;
  final Color border;
  final Color primaryText;
  final Color secondaryText;

  @override
  Widget build(BuildContext context) {
    final profiles = coordinator.browserProfiles
        .where((p) => p.isIsolated == showIsolated)
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InfoBannerCard(
          text: showIsolated
              ? 'كل جلسة لها مخزن كوكيز مستقل (cookiePartitionKey) ومربوطة باتصالات الـ GPU الخاصة بها دون تداخل.'
              : 'متصفح الشات منفصل تماماً عن كوكيز الحسابات وجلسات Colab وKaggle.',
          cardBg: cardBg,
          border: border,
          textColor: secondaryText,
        ),
        const SizedBox(height: 12),
        for (final profile in profiles)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: const BorderRadius.all(Radius.circular(18)),
              border: Border.all(color: border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile.label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: primaryText,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'المعزل: ${profile.cookiePartitionKey}',
                  style: TextStyle(fontSize: 12.5, color: secondaryText),
                ),
                if (profile.linkedNodeIds.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'الاتصالات المربوطة: ${profile.linkedNodeIds.join(' · ')}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.actionBlue,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
