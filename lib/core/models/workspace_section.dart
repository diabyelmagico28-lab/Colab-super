import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Strict domain boundaries so prompts and tools never bleed across features.
enum PromptDomain {
  chatGeneral,
  codingAgent,
  videoStudio,
}

/// Top-level modules accessible from the "More" hub and sidebar pins.
enum WorkspaceModuleId {
  projects,
  gpuSessions,
  modelStore,
  videoStudio,
  agentFactory,
  chatBrowser,
  isolatedBrowser,
  scheduledTasks,
  customize,
  extensions,
}

class WorkspaceModuleItem {
  const WorkspaceModuleItem({
    required this.id,
    required this.titleAr,
    required this.subtitleAr,
    required this.icon,
    required this.iconColor,
    required this.domain,
  });

  final WorkspaceModuleId id;
  final String titleAr;
  final String subtitleAr;
  final IconData icon;
  final Color iconColor;
  final PromptDomain domain;
}

abstract final class WorkspaceRegistry {
  static const List<WorkspaceModuleItem> modules = [
    WorkspaceModuleItem(
      id: WorkspaceModuleId.projects,
      titleAr: 'المشروعات',
      subtitleAr: 'تنظيم المحادثات والمستودعات وملفات كل مشروع',
      icon: Icons.folder_rounded,
      iconColor: AppColors.iconBlue,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.gpuSessions,
      titleAr: 'جلسات GPU',
      subtitleAr: 'ربط كرتين GPU معاً (Colab / Kaggle / Ollama / APIs)',
      icon: Icons.layers_rounded,
      iconColor: AppColors.iconAmber,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.videoStudio,
      titleAr: 'استوديو الفيديو',
      subtitleAr: 'رندر فيديوهات +10 دقائق متوازي على الكرتين وحفظ Drive',
      icon: Icons.movie_creation_outlined,
      iconColor: AppColors.iconPurple,
      domain: PromptDomain.videoStudio,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.agentFactory,
      titleAr: 'الوكيل والمصنع',
      subtitleAr: 'بناء تطبيقات كاملة بعقل هجين وفحص CI تلقائي',
      icon: Icons.terminal_rounded,
      iconColor: AppColors.iconIndigo,
      domain: PromptDomain.codingAgent,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.chatBrowser,
      titleAr: 'متصفح الشات',
      subtitleAr: 'تصفح وبحث سريع مرتبط بالمحادثة الحالية',
      icon: Icons.public_rounded,
      iconColor: AppColors.iconTeal,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.isolatedBrowser,
      titleAr: 'المتصفح المعزول',
      subtitleAr: 'حسابان معزولان لربط دفتري Colab وKaggle بدون تداخل',
      icon: Icons.shield_outlined,
      iconColor: AppColors.iconEmerald,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.scheduledTasks,
      titleAr: 'مجدولة',
      subtitleAr: 'تنبيهات انتهاء الرندر وبناء GitHub Actions',
      icon: Icons.calendar_today_rounded,
      iconColor: AppColors.iconBlue,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.customize,
      titleAr: 'تخصيص',
      subtitleAr: 'الشخصية، الذاكرة، الثيم، وتفضيلات العمل',
      icon: Icons.tune_rounded,
      iconColor: AppColors.iconPurple,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.modelStore,
      titleAr: 'متجر النماذج',
      subtitleAr: 'استكشف النماذج وافحص التوافق ونزّلها على السيرفر',
      icon: Icons.storefront_outlined,
      iconColor: AppColors.iconTeal,
      domain: PromptDomain.chatGeneral,
    ),
    WorkspaceModuleItem(
      id: WorkspaceModuleId.extensions,
      titleAr: 'الإضافات',
      subtitleAr: 'إضافات MCP معزولة على السيرفر',
      icon: Icons.extension_outlined,
      iconColor: AppColors.iconPurple,
      domain: PromptDomain.codingAgent,
    ),
  ];

  static Set<String> allowedToolNamespacesFor(PromptDomain domain) {
    switch (domain) {
      case PromptDomain.chatGeneral:
        return const {'web_preview', 'memory_read'};
      case PromptDomain.codingAgent:
        return const {'workspace_fs', 'git_github', 'ci_logs', 'shell_test'};
      case PromptDomain.videoStudio:
        return const {
          'audio_tts',
          'scene_render_gpu',
          'ffmpeg_mux',
          'drive_sync'
        };
    }
  }
}
