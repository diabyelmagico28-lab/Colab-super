import 'package:flutter/material.dart';

import '../../../core/models/workspace_section.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/circle_icon_button.dart';

/// Rounded grouped Settings modal sheet wired directly to theme and workspace modules.
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.isDarkMode,
    required this.activeGpuCount,
    required this.onToggleTheme,
    required this.onOpenModule,
    this.onOpenNotices,
    this.onOpenDiagnostics,
  });

  final bool isDarkMode;
  final int activeGpuCount;
  final VoidCallback onToggleTheme;
  final ValueChanged<WorkspaceModuleId> onOpenModule;
  final VoidCallback? onOpenNotices, onOpenDiagnostics;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  String? _statusMessage;

  void _showInlineNotice(String message) {
    setState(() {
      _statusMessage = message;
    });
  }

  void _openModuleAndClose(WorkspaceModuleId id) {
    Navigator.of(context).pop();
    widget.onOpenModule(id);
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = widget.isDarkMode;
    final sheetBg = isDarkMode ? AppColors.darkSheetBg : AppColors.lightSheetBg;
    final cardBg = isDarkMode ? AppColors.darkSurface : AppColors.lightSurface;
    final border = isDarkMode ? AppColors.darkBorder : AppColors.lightBorder;
    final primaryText =
        isDarkMode ? AppColors.darkTextPrimary : AppColors.lightTextPrimary;
    final secondaryText =
        isDarkMode ? AppColors.darkTextSecondary : AppColors.lightTextSecondary;

    return Container(
      height: MediaQuery.of(context).size.height * 0.90,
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
                    tooltip: 'إغلاق',
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  Text(
                    'الإعدادات',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: primaryText,
                    ),
                  ),
                  CircleIconButton(
                    icon: Icons.info_outline_rounded,
                    tooltip: 'عن التطبيق',
                    onTap: () => _showInlineNotice(
                      'Colab Super v0.2 — نواة مترابطة متعددة الكروت (Multi-GPU).',
                    ),
                  ),
                ],
              ),
            ),
            if (_statusMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: const BorderRadius.all(Radius.circular(14)),
                    border: Border.all(color: border),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: AppColors.actionBlue,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _statusMessage!,
                          style: TextStyle(fontSize: 13, color: primaryText),
                        ),
                      ),
                      InkWell(
                        onTap: () => setState(() {
                          _statusMessage = null;
                        }),
                        borderRadius:
                            const BorderRadius.all(Radius.circular(12)),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: secondaryText,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                physics: const BouncingScrollPhysics(),
                children: [
                  _SettingsCard(
                    cardBg: cardBg,
                    border: border,
                    child: _SettingsRow(
                      icon: Icons.tune_rounded,
                      title: 'تخصيص Colab Super',
                      subtitle: 'الشخصية، الذاكرة، وتوزيع الكروت والمزيد',
                      primaryText: primaryText,
                      secondaryText: secondaryText,
                      onTap: () =>
                          _showInlineNotice('تخصيص Colab Super (المرحلة 2)'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _SettingsCard(
                    cardBg: cardBg,
                    border: border,
                    child: Column(
                      children: [
                        _SettingsRow(
                          icon: isDarkMode
                              ? Icons.light_mode_outlined
                              : Icons.dark_mode_outlined,
                          title: 'المظهر العام',
                          trailingLabel: isDarkMode ? 'داكن' : 'فاتح',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: widget.onToggleTheme,
                        ),
                        const Divider(indent: 52),
                        _SettingsRow(
                          icon: Icons.layers_outlined,
                          title: 'السيرفرات وجلسات GPU',
                          trailingLabel: '${widget.activeGpuCount} متصل',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: () => _openModuleAndClose(
                              WorkspaceModuleId.gpuSessions),
                        ),
                        const Divider(indent: 52),
                        _SettingsRow(
                          icon: Icons.shield_outlined,
                          title: 'المتصفحات المعزولة والدفاتر',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: () => _openModuleAndClose(
                            WorkspaceModuleId.isolatedBrowser,
                          ),
                        ),
                        const Divider(indent: 52),
                        _SettingsRow(
                          icon: Icons.movie_creation_outlined,
                          title: 'استوديو الفيديو (GPU Render)',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: () => _openModuleAndClose(
                              WorkspaceModuleId.videoStudio),
                        ),
                        const Divider(indent: 52),
                        _SettingsRow(
                          icon: Icons.terminal_rounded,
                          title: 'الوكيل ومصنع التطبيقات',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: () => _openModuleAndClose(
                            WorkspaceModuleId.agentFactory,
                          ),
                        ),
                        const Divider(indent: 52),
                        _SettingsRow(
                          icon: Icons.notifications_none_rounded,
                          title: 'الإشعارات',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: widget.onOpenNotices ??
                              () => _showInlineNotice(
                                  'الإشعارات المحلية غير متاحة في هذا العرض'),
                        ),
                        const Divider(indent: 52),
                        _SettingsRow(
                          icon: Icons.lock_outline_rounded,
                          title: 'الأمان والاتصال',
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                          onTap: widget.onOpenDiagnostics ??
                              () => _showInlineNotice(
                                    'WebSocket + Polling قابل للاستكمال (بدون SSE)',
                                  ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _SettingsCard(
                    cardBg: cardBg,
                    border: border,
                    child: InkWell(
                      onTap: () => _showInlineNotice(
                        widget.activeGpuCount == 0
                            ? 'لا توجد جلسة سيرفر متصلة حالياً.'
                            : 'يمكنك فصل أي كرت من شاشة جلسات GPU.',
                      ),
                      borderRadius: const BorderRadius.all(Radius.circular(22)),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 16,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.logout_rounded,
                              size: 20,
                              color: AppColors.dangerRed,
                            ),
                            SizedBox(width: 14),
                            Text(
                              'قطع اتصال السيرفر',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: AppColors.dangerRed,
                              ),
                            ),
                          ],
                        ),
                      ),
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

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({
    required this.cardBg,
    required this.border,
    required this.child,
  });

  final Color cardBg;
  final Color border;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(22)),
        side: BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.title,
    required this.primaryText,
    required this.secondaryText,
    required this.onTap,
    this.subtitle,
    this.trailingLabel,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? trailingLabel;
  final Color primaryText;
  final Color secondaryText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        child: Row(
          children: [
            Icon(icon, size: 21, color: primaryText),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: primaryText,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: secondaryText,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailingLabel != null) ...[
              Text(
                trailingLabel!,
                style: TextStyle(fontSize: 13.5, color: secondaryText),
              ),
              const SizedBox(width: 6),
            ],
            Icon(
              Icons.chevron_left_rounded,
              size: 20,
              color: secondaryText,
            ),
          ],
        ),
      ),
    );
  }
}
