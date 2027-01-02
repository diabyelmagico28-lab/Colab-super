import 'package:flutter/material.dart';

String formatBytes(num bytes) {
  if (bytes <= 0) return '0 MiB';
  final gib = bytes / 1073741824;
  if (gib >= 1.0) return '${gib.toStringAsFixed(2)} GiB';
  return '${(bytes / 1048576).toStringAsFixed(1)} MiB';
}

String formatMiB(num mib) {
  if (mib <= 0) return '0.0 GiB';
  return '${(mib / 1024).toStringAsFixed(1)} GiB';
}

String formatSpeed(num bytesPerSec) {
  if (bytesPerSec <= 0) return '0.0 MiB/s';
  return '${(bytesPerSec / 1048576).toStringAsFixed(1)} MiB/s';
}

String formatEta(num? seconds) {
  if (seconds == null || seconds < 0) return '';
  final s = seconds.round();
  if (s == 0) return 'لحظات';
  if (s < 60) return '$s ث';
  final mins = s ~/ 60;
  final rem = s % 60;
  if (mins >= 60) {
    final hrs = mins ~/ 60;
    final mRem = mins % 60;
    return '$hrs س $mRem د';
  }
  return rem > 0 ? '$mins د $rem ث' : '$mins د';
}

String classifyRequiredMiB(int requiredMiB) {
  if (requiredMiB <= 4096) return 'cpu_small';
  if (requiredMiB <= 15872) return 't4_16g';
  if (requiredMiB <= 24064) return 'l4_24g';
  if (requiredMiB <= 30720) return 'dual_t4_30g';
  return 'a100_40g';
}

const gpuTierLabels = <String, String>{
  'all': 'كل الكروت',
  'compatible': 'المتوافق مع كرتي',
  'cpu_small': 'خفيف ≤4GB',
  't4_16g': 'T4 16GB',
  'l4_24g': 'L4 24GB',
  'dual_t4_30g': 'T4×2 30GB',
  'a100_40g': 'A100 40GB+',
};

String gpuTierLabel(String tier) {
  switch (tier) {
    case 'cpu_small':
      return 'خفيف / CPU (≤4GB)';
    case 't4_16g':
      return 'T4 واحد (≤16GB)';
    case 'l4_24g':
      return 'L4 (24GB)';
    case 'dual_t4_30g':
      return 'ذاكرة مجمعة تقديرية ≤30GB';
    case 'a100_40g':
      return 'A100 (40–80GB)';
    default:
      return gpuTierLabels[tier] ?? tier;
  }
}

const taskCategoryLabels = <String, String>{
  'all': 'الكل',
  'coding': 'برمجة',
  'chat': 'محادثة',
  'reasoning': 'تفكير',
  'vision': 'رؤية',
  'fast': 'سريع',
};

({String label, Color color, IconData icon}) compatibilityMeta(String status) {
  switch (status) {
    case 'optimal':
      return (
        label: 'تقدير مناسب لكرتك',
        color: const Color(0xFF1F9D63),
        icon: Icons.check_circle_outline,
      );
    case 'tight':
      return (
        label: 'تقدير VRAM ضيق',
        color: const Color(0xFFD98A00),
        icon: Icons.warning_amber_rounded,
      );
    case 'multi_gpu':
      return (
        label: 'تقدير تقسيم على نفس السيرفر',
        color: const Color(0xFF2563EB),
        icon: Icons.memory_rounded,
      );
    case 'incompatible':
      return (
        label: 'لا يكفي VRAM',
        color: const Color(0xFFDC2626),
        icon: Icons.block_rounded,
      );
    default:
      return (
        label: 'غير محدد',
        color: const Color(0xFF6B7280),
        icon: Icons.help_outline,
      );
  }
}

const modelSizeLabels = <String, String>{
  'all': 'كل الأحجام',
  'under4': 'أقل من 4 GiB',
  'under8': 'أقل من 8 GiB',
  'under16': 'أقل من 16 GiB',
  'large': '16 GiB فأكثر',
};

bool matchesModelSize(String filter, num size) {
  if (filter == 'all') return true;
  if (size <= 0) return false;
  final gib = size / 1073741824;
  return switch (filter) {
    'under4' => gib < 4,
    'under8' => gib < 8,
    'under16' => gib < 16,
    'large' => gib >= 16,
    _ => false,
  };
}

/// Source metadata categorization; not proof of engine capability.
String modelCategory(Map<String, dynamic> row) {
  final text = [row['id'], row['task'], row['tags']].join(' ').toLowerCase();
  if (text.contains('image-text') || text.contains('vision')) return 'vision';
  if (text.contains('coder') ||
      text.contains('coding') ||
      text.contains('code')) return 'coding';
  if (text.contains('reasoning') || text.contains('deepseek-r1'))
    return 'reasoning';
  return 'chat';
}
