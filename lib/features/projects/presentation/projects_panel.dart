import 'package:colab_super/features/projects/presentation/team_projects.dart';
import 'package:flutter/material.dart';
import 'project_editor.dart';

import '../../../core/state/workspace_coordinator.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/info_banner_card.dart';

/// Isolated UI panel for switching active ProjectSpace across Chat, Agent, and Video Drive paths.
class ProjectsPanel extends StatelessWidget {
  const ProjectsPanel({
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
    final activeId = coordinator.activeProjectId;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InfoBannerCard(
          text:
              'المشروع النشط يربط المحادثات ومستودع GitHub ومسار Google Drive معاً في مكان واحد.',
          cardBg: cardBg,
          border: border,
          textColor: secondaryText,
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
            onPressed: () => editProject(context, coordinator),
            icon: const Icon(Icons.add),
            label: const Text('مشروع جديد')),
        const SizedBox(height: 12),
        TeamButton(coordinator.owner),
        for (final proj in coordinator.projects)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Material(
              color: cardBg,
              shape: RoundedRectangleBorder(
                borderRadius: const BorderRadius.all(Radius.circular(18)),
                side: BorderSide(
                  color: proj.id == activeId ? AppColors.actionBlue : border,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => coordinator.setActiveProject(proj.id),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              proj.name,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: primaryText,
                              ),
                            ),
                          ),
                          IconButton(
                              tooltip: 'تعديل المشروع',
                              onPressed: () =>
                                  editProject(context, coordinator, proj),
                              icon: const Icon(Icons.edit_outlined, size: 18)),
                          if (proj.id == activeId)
                            const Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: AppColors.actionBlue,
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        proj.description,
                        style: TextStyle(fontSize: 13, color: secondaryText),
                      ),
                      if (proj.repoSlug.isNotEmpty ||
                          proj.linkedDriveFolder.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          [
                            if (proj.repoSlug.isNotEmpty)
                              'GitHub: ${proj.repoSlug}',
                            if (proj.linkedDriveFolder.isNotEmpty)
                              'Drive: ${proj.linkedDriveFolder}',
                          ].join(' · '),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.actionBlue,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
