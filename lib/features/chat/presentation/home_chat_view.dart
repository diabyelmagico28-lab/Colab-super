import 'package:flutter/material.dart';
import '../../../core/state/workspace_coordinator.dart';
import 'chat_model_sheet.dart';
import 'chat_reply.dart';
import '../../voice/presentation/voice_read_dialog.dart';

import '../../../core/models/chat_models.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/circle_icon_button.dart';
import '../../../core/widgets/floating_composer_bar.dart';

/// Main Home tab: quiet centered greeting transitioning cleanly into chat bubbles.
class HomeChatView extends StatelessWidget {
  const HomeChatView({
    super.key,
    required this.workspace,
    required this.messages,
    required this.activeGpuCount,
    required this.onOpenMenu,
    required this.onOpenGpuHub,
    required this.onQuickNotice,
  });

  final WorkspaceCoordinator workspace;
  final List<PreviewMessage> messages;
  final int activeGpuCount;
  final VoidCallback onOpenMenu;
  final VoidCallback onOpenGpuHub;
  final ValueChanged<String> onQuickNotice;

  @override
  Widget build(BuildContext context) {
    final chat = workspace.chat;
    void chooseModel() => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (_) => ChatModelSheet(chat, onOpenGpuHub, workspace));
    final title = chat.running
        ? messages.last.sourceNodeLabel
        : chat.route?.label ?? (chat.isLive ? 'اختيار نموذج' : null);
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
                    onTap: chooseModel,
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
                            color: chat.running ||
                                    chat.route != null ||
                                    activeGpuCount > 0
                                ? AppColors.statusGreen
                                : secondaryText,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              title ??
                                  (activeGpuCount == 0
                                      ? 'Colab Super'
                                      : '$activeGpuCount GPU متصل'),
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
                tooltip: 'سماع آخر رد مكتمل',
                onTap: () {
                  final replies = messages.where((m) =>
                      !m.isUser &&
                      m.replyStatus == ReplyStatus.done &&
                      m.text.isNotEmpty);
                  if (replies.isEmpty) {
                    onQuickNotice('لا يوجد رد مكتمل لسماعه.');
                    return;
                  }
                  openVoiceRead(context, replies.last.text);
                },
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
                  reverse: true,
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final msg = messages[messages.length - 1 - index];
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
                        child: ChatReply(msg,
                            color: primaryText,
                            note: index == 0 ? chat.note : null,
                            retry: index == 0 && chat.canRetry
                                ? () {
                                    final error = chat.retry();
                                    if (error != null) {
                                      onQuickNotice(error);
                                      chooseModel();
                                    }
                                  }
                                : null),
                      ),
                    );
                  },
                ),
        ),
        if (chat.unresolved case final String key)
          Wrap(alignment: WrapAlignment.center, children: [
            TextButton(
                onPressed: onOpenGpuHub,
                child: const Text('ربط السيرفر لاستكمال الرد')),
            TextButton(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                              title: const Text('إلغاء استعادة الرد؟'),
                              content: const Text(
                                  'هيفضل النص الحالي محفوظ. ممكن يكون السيرفر لسه شغال، وإعادة المحاولة هتبدأ طلب جديد.'),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('رجوع')),
                                FilledButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text('إلغاء الاستعادة'))
                              ]));
                  if (ok == true && context.mounted) chat.abandonRecovery(key);
                },
                child: const Text('إلغاء الاستعادة'))
          ]),
        FloatingComposerBar(
          hintText: 'اسأل عن أي شيء',
          onStop: chat.running ? chat.stop : null,
          onSubmitChecked: (text) {
            if (!chat.isLive) {
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(SnackBar(
                    behavior: SnackBarBehavior.floating,
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 92),
                    content: const Text('لا يوجد اتصال. احتفظنا بالمسودة.'),
                    action: SnackBarAction(
                        label: 'ربط سيرفر', onPressed: onOpenGpuHub)));
              return false;
            }
            final error = chat.send(text);
            if (error != null) {
              onQuickNotice(error);
              if (chat.route == null) chooseModel();
              return false;
            }
            return true;
          },
          onAddTap: onOpenGpuHub,
          voiceEnabled: true,
        ),
      ],
    );
  }
}
