import 'package:flutter/material.dart';

import '../../../core/models/chat_models.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/circle_icon_button.dart';
import '../../../core/widgets/floating_composer_bar.dart';

/// Main Home tab: quiet centered greeting transitioning cleanly into chat bubbles.
class HomeChatView extends StatelessWidget {
  const HomeChatView({
    super.key,
    required this.messages,
    required this.activeGpuCount,
    required this.onOpenMenu,
    required this.onOpenGpuHub,
    required this.onSendMessage,
    required this.onQuickNotice,
  });

  final List<PreviewMessage> messages;
  final int activeGpuCount;
  final VoidCallback onOpenMenu;
  final VoidCallback onOpenGpuHub;
  final ValueChanged<String> onSendMessage;
  final ValueChanged<String> onQuickNotice;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryText =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final secondaryText =
        isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;
    final bubbleColor = isDark ? AppColors.darkBubble : AppColors.lightBubble;
    final cardColor = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final borderColor = isDark ? AppColors.darkBorder : AppColors.lightBorder;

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
                child: Material(
                  color: cardColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: const BorderRadius.all(Radius.circular(20)),
                    side: BorderSide(color: borderColor),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onOpenGpuHub,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.circle,
                            size: 8,
                            color: activeGpuCount > 0
                                ? AppColors.statusGreen
                                : secondaryText,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              activeGpuCount == 0
                                  ? 'Colab Super'
                                  : '$activeGpuCount GPU متصل',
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
              const SizedBox(width: 8),
              CircleIconButton(
                icon: Icons.graphic_eq_rounded,
                tooltip: 'المحادثة الصوتية (المرحلة 8)',
                onTap: () => onQuickNotice(
                  'المحادثة الصوتية ستُفعّل في المرحلة 8 بعد ربط السيرفر.',
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: messages.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 28,
                      vertical: 12,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'مساء الخير',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w600,
                            color: primaryText,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'كيف يمكنني مساعدتك؟',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w400,
                            color: secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  physics: const BouncingScrollPhysics(),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final msg = messages[index];
                    return Align(
                      alignment: msg.isUser
                          ? AlignmentDirectional.centerStart
                          : AlignmentDirectional.centerEnd,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        constraints: const BoxConstraints(maxWidth: 320),
                        decoration: BoxDecoration(
                          color: msg.isUser ? bubbleColor : cardColor,
                          borderRadius:
                              const BorderRadius.all(Radius.circular(20)),
                          border: msg.isUser
                              ? null
                              : Border.all(color: borderColor),
                        ),
                        child: Text(
                          msg.text,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.5,
                            color: primaryText,
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        FloatingComposerBar(
          hintText: 'اسأل عن أي شيء',
          onSubmitted: onSendMessage,
          onAddTap: onOpenGpuHub,
          onVoiceTap: () => onQuickNotice(
            'الإدخال الصوتي سيُربط في المرحلة 8.',
          ),
        ),
      ],
    );
  }
}
