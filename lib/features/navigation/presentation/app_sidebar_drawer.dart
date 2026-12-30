import 'package:flutter/material.dart';

import '../../../core/models/chat_models.dart';
import '../../../core/models/workspace_section.dart';
import '../../../core/theme/app_colors.dart';

/// Clean right-side drawer dynamically connected to pinned modules and conversations.
class AppSidebarDrawer extends StatelessWidget {
  const AppSidebarDrawer({
    super.key,
    required this.pinnedModules,
    required this.conversations,
    required this.onPin,
    required this.onDelete,
    required this.isPinned,
    required this.onSelectTab,
    required this.onNewChat,
    required this.onOpenSettings,
    required this.onOpenSearch,
    required this.onSelectConversation,
    required this.onSelectPinnedModule,
  });

  final List<WorkspaceModuleItem> pinnedModules;
  final List<ConversationPreview> conversations;
  final ValueChanged<String> onPin, onDelete;
  final bool Function(String) isPinned;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onNewChat;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenSearch;
  final ValueChanged<ConversationPreview> onSelectConversation;
  final ValueChanged<WorkspaceModuleItem> onSelectPinnedModule;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? AppColors.darkSheetBg : AppColors.lightBackground;
    final surface = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final shadow = isDark ? AppColors.darkShadow : AppColors.lightShadow;
    final primaryText =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final secondaryText =
        isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

    return Drawer(
      width: 310,
      backgroundColor: bgColor,
      child: SafeArea(
        child: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 96),
              physics: const BouncingScrollPhysics(),
              children: [
                _SidebarPrimaryItem(
                  icon: Icons.home_outlined,
                  label: 'الرئيسية',
                  textColor: primaryText,
                  onTap: () {
                    Navigator.of(context).pop();
                    onSelectTab(0);
                  },
                ),
                _SidebarPrimaryItem(
                  icon: Icons.auto_awesome_outlined,
                  label: 'Super',
                  textColor: primaryText,
                  onTap: () {
                    Navigator.of(context).pop();
                    onSelectTab(1);
                  },
                ),
                _SidebarPrimaryItem(
                  icon: Icons.grid_view_rounded,
                  label: 'المزيد',
                  textColor: primaryText,
                  onTap: () {
                    Navigator.of(context).pop();
                    onSelectTab(2);
                  },
                ),
                if (pinnedModules.isNotEmpty) ...[
                  const SizedBox(height: 22),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    child: Text(
                      'مثبت',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: secondaryText,
                      ),
                    ),
                  ),
                  for (final module in pinnedModules)
                    _SidebarPinnedItem(
                      icon: module.icon,
                      label: module.titleAr,
                      textColor: primaryText,
                      onTap: () {
                        Navigator.of(context).pop();
                        onSelectPinnedModule(module);
                      },
                    ),
                ],
                const SizedBox(height: 22),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Text(
                    'الدردشات',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: secondaryText,
                    ),
                  ),
                ),
                for (final chat in conversations)
                  InkWell(
                    onLongPress: () async {
                      final ok = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                                  title: const Text('حذف المحادثة؟'),
                                  content: const Text(
                                      'سيُحذف السجل من التطبيق وسنطلب إيقاف أي رد جارٍ. قد يستمر التنفيذ إذا انقطع الاتصال.'),
                                  actions: [
                                    TextButton(
                                        onPressed: () =>
                                            Navigator.pop(c, false),
                                        child: const Text('إلغاء')),
                                    FilledButton(
                                        onPressed: () => Navigator.pop(c, true),
                                        child: const Text('حذف المحادثة'))
                                  ]));
                      if (ok == true && context.mounted) onDelete(chat.id);
                    },
                    onTap: () {
                      Navigator.of(context).pop();
                      onSelectConversation(chat);
                    },
                    borderRadius: const BorderRadius.all(Radius.circular(12)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 0,
                      ),
                      child: Row(children: [
                        Expanded(
                            child: Text(
                          chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            color: primaryText,
                          ),
                        )),
                        IconButton(
                          tooltip: isPinned(chat.id)
                              ? 'إلغاء تثبيت المحادثة'
                              : 'تثبيت المحادثة',
                          onPressed: () => onPin(chat.id),
                          icon: Icon(
                              isPinned(chat.id)
                                  ? Icons.push_pin
                                  : Icons.push_pin_outlined,
                              size: 17,
                              color: isPinned(chat.id)
                                  ? AppColors.actionBlue
                                  : secondaryText),
                        ),
                      ]),
                    ),
                  ),
              ],
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: 14,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Material(
                    color: AppColors.actionBlue,
                    borderRadius: const BorderRadius.all(Radius.circular(24)),
                    child: InkWell(
                      onTap: () {
                        Navigator.of(context).pop();
                        onNewChat();
                      },
                      borderRadius: const BorderRadius.all(Radius.circular(24)),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.edit_outlined,
                              size: 18,
                              color: Colors.white,
                            ),
                            SizedBox(width: 8),
                            Text(
                              'جديد',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: surface,
                      borderRadius: const BorderRadius.all(Radius.circular(24)),
                      border: Border.all(color: border),
                      boxShadow: [
                        BoxShadow(
                          color: shadow,
                          blurRadius: 12,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'بحث',
                          onPressed: () {
                            Navigator.of(context).pop();
                            onOpenSearch();
                          },
                          icon: Icon(
                            Icons.search_rounded,
                            size: 21,
                            color: primaryText,
                          ),
                        ),
                        IconButton(
                          tooltip: 'الإعدادات',
                          onPressed: () {
                            Navigator.of(context).pop();
                            onOpenSettings();
                          },
                          icon: Icon(
                            Icons.settings_outlined,
                            size: 21,
                            color: primaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarPrimaryItem extends StatelessWidget {
  const _SidebarPrimaryItem({
    required this.icon,
    required this.label,
    required this.textColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color textColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: const BorderRadius.all(Radius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 22, color: textColor),
            const SizedBox(width: 14),
            Text(
              label,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w500,
                color: textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarPinnedItem extends StatelessWidget {
  const _SidebarPinnedItem({
    required this.icon,
    required this.label,
    required this.textColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color textColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: const BorderRadius.all(Radius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 19, color: textColor),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: textColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
