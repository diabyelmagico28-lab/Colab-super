import 'factory_panel.dart';
import '../../extensions/extension_page.dart';
import '../../extensions/extension_backend.dart';
import 'agent_tasks.dart';
import 'application_plan_panel.dart';
import 'package:flutter/material.dart';

import 'project_review.dart';
import '../../../core/models/agent_models.dart';
import '../../../core/state/workspace_coordinator.dart';
import '../../../core/widgets/info_banner_card.dart';

/// Isolated control panel for Hybrid Coding Agent mode, templates, routing, and Preflight checks.
class AgentControlPanel extends StatelessWidget {
  const AgentControlPanel({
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

  String _templateLabel(AppTemplateTarget target) {
    switch (target) {
      case AppTemplateTarget.flutterCrossPlatform:
        return 'Flutter (iOS + Android)';
      case AppTemplateTarget.kotlinCompose:
        return 'Kotlin Compose';
      case AppTemplateTarget.swiftUiIos:
        return 'SwiftUI (iOS)';
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = coordinator.agentConfig;
    final preflight = coordinator.evaluateAgentPreflight();
    final isExecute =
        config.executionMode == AgentExecutionMode.executeWithApproval;
    final reasonsText = preflight.blockingReasonsAr.join('\n• ');

    return Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InfoBannerCard(
              text:
                  'التخطيط محلي على السيرفر الموثوق أو يدوي\nالمشروع النشط: ${coordinator.activeProject.name} · أدوات الفيديو معزولة تماماً عن الوكيل.',
              cardBg: cardBg,
              border: border,
              textColor: secondaryText,
            ),
            const SizedBox(height: 12),
            Container(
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
                    'قالب مصنع التطبيقات (Template-First CI)',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: primaryText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final target in AppTemplateTarget.values)
                        ChoiceChip(
                          label: Text(
                            _templateLabel(target),
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: config.defaultTemplate == target,
                          onSelected: (_) =>
                              coordinator.selectAgentTemplate(target),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Material(
              color: cardBg,
              shape: RoundedRectangleBorder(
                borderRadius: const BorderRadius.all(Radius.circular(18)),
                side: BorderSide(color: border),
              ),
              clipBehavior: Clip.antiAlias,
              child: SwitchListTile(
                value: isExecute,
                onChanged: (_) => coordinator.toggleAgentExecutionMode(),
                title: Text(
                  isExecute
                      ? 'وضع التنفيذ والموافقة'
                      : 'وضع المراجعة (عرض فقط)',
                  style: TextStyle(
                    color: primaryText,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                subtitle: Text(
                  'يمنع أي تعديل عشوائي قبل فحص الجاهزية (Preflight)',
                  style: TextStyle(color: secondaryText, fontSize: 12.5),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (!isExecute) ...[
              SelectableText('معرّف المشروع ${coordinator.activeProjectId}'),
              ProjectReview(coordinator.sessions, coordinator.activeProjectId,
                  key: ValueKey(coordinator.activeProjectId)),
              const SizedBox(height: 12),
            ] else
              AgentTasksPanel(coordinator.sessions, coordinator.activeProjectId,
                  note: coordinator.agentMessages
                      .where((m) => m.isUser)
                      .lastOrNull
                      ?.text,
                  key: ValueKey(coordinator.activeProjectId)),
            if (isExecute)
              ApplicationPlanPanel(
                  coordinator.sessions, coordinator.activeProjectId,
                  note: coordinator.agentMessages
                      .where((m) => m.isUser)
                      .lastOrNull
                      ?.text,
                  key: ValueKey(
                      ('application-plan', coordinator.activeProjectId))),
            if (isExecute)
              OutlinedButton.icon(
                icon: const Icon(Icons.extension_outlined),
                label: const Text('متجر ومصنع الإضافات'),
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => ExtensionPage(
                            RuntimeExtensionBackend(coordinator.sessions)))),
              ),
            if (isExecute)
              FactoryPanel(coordinator,
                  key: ValueKey(
                      (coordinator.activeProjectId, config.defaultTemplate))),
            if (coordinator.legacyAgentMessages.isNotEmpty)
              ExpansionTile(
                  title: const Text('أرشيف قديم غير منسوب لمشروع'),
                  children: [
                    for (final m in coordinator.legacyAgentMessages)
                      SelectableText(m.text)
                  ]),
            InfoBannerCard(
              text: 'متطلبات النشر الخارجي:\n• $reasonsText',
              cardBg: cardBg,
              border: border,
              textColor: secondaryText,
            ),
          ],
        ));
  }
}
