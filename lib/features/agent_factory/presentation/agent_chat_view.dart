import 'package:flutter/material.dart';
import '../../../core/widgets/message_body.dart';

import '../../../core/models/agent_models.dart';
import '../../../core/models/chat_models.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/circle_icon_button.dart';
import '../../../core/widgets/floating_composer_bar.dart';

/// Middle tab: clean Agent Companion view (Super) connected to HybridAgentConfig.
class AgentChatView extends StatelessWidget {
  const AgentChatView({
    super.key,
    required this.messages,
    required this.executionMode,
    required this.onOpenMenu,
    required this.onOpenAgentPanel,
    required this.onSendMessage,
    required this.onQuickNotice,
  });

  final List<PreviewMessage> messages;
  final AgentExecutionMode executionMode;
  final VoidCallback onOpenMenu;
  final VoidCallback onOpenAgentPanel;
  final ValueChanged<String> onSendMessage;
  final ValueChanged<String> onQuickNotice;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryText =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final secondaryText =
        isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;
    final cardColor = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final bubbleColor = isDark ? AppColors.darkBubble : AppColors.lightBubble;
    final borderColor = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final shadowColor = isDark ? AppColors.darkShadow : AppColors.lightShadow;

    final isExecuteMode =
        executionMode == AgentExecutionMode.executeWithApproval;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TwoLineMenuButton(onTap: onOpenMenu),
              const SizedBox(width: 8),
              Flexible(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: const BorderRadius.all(Radius.circular(20)),
                    boxShadow: [
                      BoxShadow(
                        color: shadowColor,
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Material(
                    color: cardColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: const BorderRadius.all(Radius.circular(20)),
                      side: BorderSide(color: borderColor),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onOpenAgentPanel,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 16,
                              color: isExecuteMode
                                  ? AppColors.statusGreen
                                  : AppColors.actionBlue,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                isExecuteMode
                                    ? 'Super · تنفيذ'
                                    : 'Super · مراجعة',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: primaryText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              CircleIconButton(
                icon: Icons.dns_outlined,
                tooltip: 'لوحة الوكيل وفحص الجاهزية',
                onTap: onOpenAgentPanel,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            physics: const BouncingScrollPhysics(),
            reverse: true,
            itemCount: messages.length,
            itemBuilder: (context, index) {
              final msg = messages[messages.length - 1 - index];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (msg.timestampLabel != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        msg.timestampLabel!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: secondaryText,
                        ),
                      ),
                    ),
                  Align(
                    alignment: msg.isUser
                        ? AlignmentDirectional.centerStart
                        : AlignmentDirectional.centerEnd,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      constraints: const BoxConstraints(maxWidth: 330),
                      decoration: BoxDecoration(
                        color: msg.isUser ? bubbleColor : cardColor,
                        borderRadius:
                            const BorderRadius.all(Radius.circular(22)),
                        border:
                            msg.isUser ? null : Border.all(color: borderColor),
                      ),
                      child: MessageBody(
                        msg.text,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.55,
                          color: primaryText,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        FloatingComposerBar(
          hintText: 'مراسلة Super',
          onSubmitted: onSendMessage,
          onAddTap: onOpenAgentPanel,
          onVoiceTap: () => onQuickNotice(
            'الإدخال الصوتي للوكيل في المرحلة 8.',
          ),
        ),
      ],
    );
  }
}
