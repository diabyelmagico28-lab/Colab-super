import 'package:flutter/material.dart';

import '../../../core/models/workspace_section.dart';
import '../../../core/state/workspace_coordinator.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/circle_icon_button.dart';
import '../../../core/widgets/info_banner_card.dart';
import '../../agent_factory/presentation/agent_control_panel.dart';
import '../../browser/presentation/browser_profiles_panel.dart';
import '../../extensions/extension_page.dart';
import '../../extensions/extension_backend.dart';
import '../../projects/presentation/projects_panel.dart';
import '../../sessions/presentation/gpu_sessions_panel.dart';
import '../../sessions/presentation/model_library.dart';
import '../../video_studio/presentation/video_studio_panel.dart';

/// Thin container sheet routing each module to its own isolated feature panel.
class ModulePreviewSheet extends StatelessWidget {
  const ModulePreviewSheet({
    super.key,
    required this.module,
    required this.coordinator,
  });

  final WorkspaceModuleItem module;
  final WorkspaceCoordinator coordinator;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: coordinator,
      builder: (context, _) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final sheetBg = isDark ? AppColors.darkSheetBg : AppColors.lightSheetBg;
        final cardBg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
        final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
        final primaryText =
            isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
        final secondaryText =
            isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

        return Container(
          height: MediaQuery.of(context).size.height * 0.80,
          decoration: BoxDecoration(
            color: sheetBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      CircleIconButton(
                        icon: Icons.close_rounded,
                        tooltip: 'إغلاق القسم',
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Text(
                          module.titleAr,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: primaryText,
                          ),
                        ),
                      ),
                      Icon(module.icon, color: module.iconColor, size: 24),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    physics: const BouncingScrollPhysics(),
                    child: _buildPanel(
                      cardBg: cardBg,
                      border: border,
                      primaryText: primaryText,
                      secondaryText: secondaryText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPanel({
    required Color cardBg,
    required Color border,
    required Color primaryText,
    required Color secondaryText,
  }) {
    switch (module.id) {
      case WorkspaceModuleId.gpuSessions:
        return GpuSessionsPanel(
          coordinator: coordinator,
          cardBg: cardBg,
          border: border,
          primaryText: primaryText,
          secondaryText: secondaryText,
        );
      case WorkspaceModuleId.modelStore:
        return Builder(
            builder: (context) => FilledButton.icon(
                  onPressed: () =>
                      ModelLibrary.open(context, coordinator.sessions),
                  icon: const Icon(Icons.storefront_outlined),
                  label: const Text('فتح متجر النماذج'),
                ));
      case WorkspaceModuleId.videoStudio:
        return VideoStudioPanel(
          coordinator: coordinator,
          cardBg: cardBg,
          border: border,
          primaryText: primaryText,
          secondaryText: secondaryText,
        );
      case WorkspaceModuleId.isolatedBrowser:
      case WorkspaceModuleId.chatBrowser:
        return BrowserProfilesPanel(
          coordinator: coordinator,
          showIsolated: module.id == WorkspaceModuleId.isolatedBrowser,
          cardBg: cardBg,
          border: border,
          primaryText: primaryText,
          secondaryText: secondaryText,
        );
      case WorkspaceModuleId.agentFactory:
        return AgentControlPanel(
          coordinator: coordinator,
          cardBg: cardBg,
          border: border,
          primaryText: primaryText,
          secondaryText: secondaryText,
        );
      case WorkspaceModuleId.projects:
        return ProjectsPanel(
          coordinator: coordinator,
          cardBg: cardBg,
          border: border,
          primaryText: primaryText,
          secondaryText: secondaryText,
        );
      case WorkspaceModuleId.extensions:
        return Builder(
            builder: (context) => FilledButton(
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => ExtensionPage(
                            RuntimeExtensionBackend(coordinator.sessions)))),
                child: const Text('فتح الإضافات')));
      case WorkspaceModuleId.scheduledTasks:
      case WorkspaceModuleId.customize:
        return InfoBannerCard(
          text:
              '${module.subtitleAr}\nهذا القسم جاهز معمارياً وسيُفعّل في مرحلته المحددة.',
          cardBg: cardBg,
          border: border,
          textColor: secondaryText,
        );
    }
  }
}
