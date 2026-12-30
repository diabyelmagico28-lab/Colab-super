import 'package:flutter/material.dart';
import '../../../core/widgets/arabic_menu.dart';

import '../../../core/models/workspace_section.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/circle_icon_button.dart';

/// Left tab ("المزيد"): clean 2-column card hub for all Colab Super modules + search pill.
class MoreGridView extends StatefulWidget {
  const MoreGridView({
    super.key,
    required this.pinnedModuleIds,
    required this.onOpenMenu,
    required this.onOpenSettings,
    required this.onSelectModule,
    required this.onPinModule,
  });

  final Set<String> pinnedModuleIds;
  final VoidCallback onOpenMenu;
  final VoidCallback onOpenSettings;
  final ValueChanged<WorkspaceModuleItem> onSelectModule;
  final ValueChanged<WorkspaceModuleItem> onPinModule;

  @override
  State<MoreGridView> createState() => _MoreGridViewState();
}

class _MoreGridViewState extends State<MoreGridView> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final shadow = isDark ? AppColors.darkShadow : AppColors.lightShadow;
    final primaryText =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final secondaryText =
        isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

    final filtered = WorkspaceRegistry.modules.where((item) {
      if (_query.isEmpty) {
        return true;
      }
      return item.titleAr.contains(_query) || item.subtitleAr.contains(_query);
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TwoLineMenuButton(onTap: widget.onOpenMenu),
              CircleIconButton(
                icon: Icons.settings_outlined,
                tooltip: 'الإعدادات',
                onTap: widget.onOpenSettings,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
          child: Text(
            'اضغط باستمرار على عنصر لتثبيته في القائمة الجانبية',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: secondaryText,
            ),
          ),
        ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            physics: const BouncingScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 1.42,
            ),
            itemCount: filtered.length,
            itemBuilder: (context, index) {
              final item = filtered[index];
              final isPinned = widget.pinnedModuleIds.contains(item.id.name);
              return Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => widget.onSelectModule(item),
                  onLongPress: () => widget.onPinModule(item),
                  borderRadius: const BorderRadius.all(Radius.circular(22)),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: const BorderRadius.all(Radius.circular(22)),
                      border: Border.all(color: border),
                      boxShadow: [
                        BoxShadow(
                          color: shadow,
                          blurRadius: 10,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.titleAr,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: primaryText,
                                ),
                              ),
                            ),
                            if (isPinned)
                              const Icon(
                                Icons.push_pin_rounded,
                                size: 14,
                                color: AppColors.actionBlue,
                              ),
                          ],
                        ),
                        Align(
                          alignment: AlignmentDirectional.bottomEnd,
                          child: Icon(
                            item.icon,
                            size: 28,
                            color: item.iconColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: const BorderRadius.all(Radius.circular(28)),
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
            children: [
              Icon(Icons.search_rounded, color: primaryText, size: 22),
              Expanded(
                child: TextField(
                  contextMenuBuilder: arabicMenu,
                  controller: _searchController,
                  textAlign: TextAlign.center,
                  onChanged: (value) {
                    setState(() {
                      _query = value.trim();
                    });
                  },
                  style: TextStyle(color: primaryText, fontSize: 15),
                  decoration: InputDecoration(
                    hintText: 'البحث',
                    hintStyle: TextStyle(color: secondaryText, fontSize: 15),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
              Icon(Icons.mic_none_rounded, color: primaryText, size: 21),
            ],
          ),
        ),
      ],
    );
  }
}
