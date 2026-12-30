import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Clean 3-tab bottom navigation bar with soft pill highlight on active tab.
class AppBottomNav extends StatelessWidget {
  const AppBottomNav({
    super.key,
    required this.currentIndex,
    required this.onSelectTab,
  });

  final int currentIndex;
  final ValueChanged<int> onSelectTab;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activePill = isDark ? AppColors.darkPill : AppColors.lightPill;
    final activeIcon =
        isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final inactiveIcon =
        isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 8, 32, 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _NavTabItem(
            tooltip: 'الرئيسية',
            isSelected: currentIndex == 0,
            activePill: activePill,
            activeColor: activeIcon,
            inactiveColor: inactiveIcon,
            icon: currentIndex == 0 ? Icons.home_rounded : Icons.home_outlined,
            onTap: () => onSelectTab(0),
          ),
          _NavTabItem(
            tooltip: 'الوكيل Super',
            isSelected: currentIndex == 1,
            activePill: activePill,
            activeColor: activeIcon,
            inactiveColor: inactiveIcon,
            icon: currentIndex == 1
                ? Icons.auto_awesome_rounded
                : Icons.auto_awesome_outlined,
            showBadgeDot: currentIndex != 1,
            onTap: () => onSelectTab(1),
          ),
          _NavTabItem(
            tooltip: 'المزيد',
            isSelected: currentIndex == 2,
            activePill: activePill,
            activeColor: activeIcon,
            inactiveColor: inactiveIcon,
            icon: Icons.grid_view_rounded,
            onTap: () => onSelectTab(2),
          ),
        ],
      ),
    );
  }
}

class _NavTabItem extends StatelessWidget {
  const _NavTabItem({
    required this.tooltip,
    required this.isSelected,
    required this.activePill,
    required this.activeColor,
    required this.inactiveColor,
    required this.icon,
    required this.onTap,
    this.showBadgeDot = false,
  });

  final String tooltip;
  final bool isSelected;
  final Color activePill;
  final Color activeColor;
  final Color inactiveColor;
  final IconData icon;
  final VoidCallback onTap;
  final bool showBadgeDot;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: const BorderRadius.all(Radius.circular(22)),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 64,
            height: 40,
            decoration: BoxDecoration(
              color: isSelected ? activePill : Colors.transparent,
              borderRadius: const BorderRadius.all(Radius.circular(22)),
            ),
            alignment: Alignment.center,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  icon,
                  size: 24,
                  color: isSelected ? activeColor : inactiveColor,
                ),
                if (showBadgeDot)
                  const Positioned(
                    top: -2,
                    right: -3,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.actionBlue,
                        shape: BoxShape.circle,
                      ),
                      child: SizedBox(width: 7, height: 7),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
