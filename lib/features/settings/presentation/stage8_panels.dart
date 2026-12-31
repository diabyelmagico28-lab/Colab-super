import 'package:flutter/material.dart';
import '../../../core/runtime/diagnostics.dart';
import '../../../core/runtime/task_notices.dart';
import '../../../core/runtime/remote_notice_status.dart';
import '../../../core/state/workspace_coordinator.dart';

Future<void> showTaskNotices(BuildContext context, TaskNotices notices,
        {WorkspaceCoordinator? coordinator}) =>
    showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('إشعارات المهام'),
              scrollable: true,
              content: ListenableBuilder(
                  listenable: Listenable.merge([
                    notices.enabled,
                    notices.error,
                    if (coordinator != null) coordinator
                  ]),
                  builder: (context, child) =>
                      Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text(
                            'الإشعارات المحلية تعمل عند استقبال التطبيق للحدث. لتنبيه عند الإغلاق استخدم ntfy الخارجي بعد إعداد السيرفر. لا APNs داخل Colab Super.'),
                        SwitchListTile(
                            value: notices.enabled.value,
                            title: const Text('السماح بإشعارات هذه الجلسة'),
                            onChanged: (value) async {
                              if (value) {
                                await notices.enable();
                              } else {
                                notices.disable();
                              }
                            }),
                        if (notices.error.value != null)
                          Text(notices.error.value!),
                        if (coordinator != null)
                          RemoteNoticePanel(
                              statuses: coordinator.sessions.remoteNotices),
                      ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));

/// A compact non-modal warning; disabled and healthy servers add no layout.
class RemoteNoticeWarning extends StatelessWidget {
  const RemoteNoticeWarning(
      {super.key, required this.statuses, required this.open});
  final Map<String, RemoteNoticeStatus?> statuses;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    if (!statuses.values.any((s) => const {
          'invalid_config',
          'delivery_failed',
          'queue_full',
          'unavailable'
        }.contains(s?.state))) {
      return const SizedBox.shrink();
    }
    return TextButton(
      onPressed: open,
      child: const Text('تنبيه: إشعارات ntfy تحتاج مراجعة',
          textAlign: TextAlign.center),
    );
  }
}

/// The external publisher is distinct from OS-local notification permission.
class RemoteNoticePanel extends StatelessWidget {
  const RemoteNoticePanel({super.key, required this.statuses});
  final Map<String, RemoteNoticeStatus?> statuses;
  static const _states = {
    'disabled': 'الإشعارات الخارجية غير مفعلة',
    'invalid_config': 'إعداد ntfy غير صالح؛ راجع إعدادات وأسرار السيرفر',
    'unavailable': 'ناشر ntfy غير متاح',
    'ready': 'ntfy مفعّل؛ في انتظار مهمة',
    'delivered': 'تم إرسال آخر إشعار إلى ntfy',
    'delivery_failed': 'تعذّر إرسال آخر إشعار إلى ntfy',
    'queue_full': 'طابور ntfy ممتلئ؛ تم إسقاط إشعار',
  };
  static const _errors = {
    'auth': 'رفض خدمة ntfy المصادقة (راجع التوكن)',
    'rate_limited': 'خدمة ntfy تحد من الطلبات',
    'redirect': 'تم رفض إعادة توجيه الإشعار',
    'remote': 'خدمة ntfy رفضت الطلب',
    'network': 'تعذّر الاتصال بخدمة ntfy',
    'timeout': 'انتهت مهلة اتصال ntfy',
  };
  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          const Text('حالة إشعارات ntfy على السيرفر'),
          if (statuses.isEmpty) const Text('لا يوجد سيرفر متصل.'),
          for (final entry in statuses.entries) ...[
            Text(entry.key),
            Text(_states[entry.value?.state] ??
                'حالة ntfy غير متاحة؛ تحقق من الاتصال'),
            if (entry.value != null) ...[
              if (_errors[entry.value!.lastError] != null)
                Text(_errors[entry.value!.lastError]!),
              Text(
                  'مرسلة: ${entry.value!.delivered} · فاشلة: ${entry.value!.failed} · مسقطة: ${entry.value!.dropped}'),
              if (entry.value!.failed > 0 || entry.value!.dropped > 0)
                const Text(
                    'حدث إخفاق في إرسال إشعار أو إسقاطه منذ بدء السيرفر.'),
            ],
          ],
        ],
      );
}

const _labels = {
  DiagnosticCode.connected: 'اتصل السيرفر',
  DiagnosticCode.disconnected: 'انقطع الاتصال',
  DiagnosticCode.authRequired: 'المصادقة مطلوبة',
  DiagnosticCode.apiIncompatible: 'عدم توافق إصدار API أو بصمة السيرفر',
  DiagnosticCode.connectionFailed: 'خطأ اتصال أو انتهاء مهلة',
  DiagnosticCode.runtimeUnavailable: 'السيرفر أو المهمة غير متاحة',
  DiagnosticCode.identityMismatch: 'تغيّرت هوية السيرفر أو الكروت',
  DiagnosticCode.invalidConnection: 'عنوان أو بيانات اتصال غير صحيحة',
  DiagnosticCode.restoreFailed: 'تعذّر استعادة الاتصال أو التخزين الآمن',
  DiagnosticCode.storageFailed: 'تعذّر حفظ التغييرات',
  DiagnosticCode.completed: 'انتهت مهمة',
  DiagnosticCode.generationFailed: 'فشل التوليد: راجع المزود أو النموذج',
  DiagnosticCode.interrupted: 'انقطع الرد: راجع الاتصال',
  DiagnosticCode.providerBusy: 'المزود مشغول',
  DiagnosticCode.gpuUnavailable: 'GPU غير متاح',
  DiagnosticCode.noticeUnavailable: 'تعذّر الإشعار',
};
Future<void> showDiagnostics(BuildContext context, WorkspaceCoordinator c) =>
    showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('تشخيص الاتصال والأداء'),
              scrollable: true,
              content: ListenableBuilder(
                  listenable: Listenable.merge([c, c.diagnostics]),
                  builder: (context, child) => Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                'السيرفرات المتصلة: ${c.sessions.hosts.length} · GPU المتصلة: ${c.gpuPool.onlineGpuNodes.length}'),
                            Text(c.sessions.warning == null
                                ? 'لا يوجد تحذير استعادة حالي.'
                                : 'يوجد تحذير استعادة؛ راجع جلسات GPU.'),
                            Text(c.storageError.value == null
                                ? 'لا توجد مشكلة حفظ ظاهرة.'
                                : 'يوجد خطأ حفظ محلي.'),
                            SwitchListTile(
                                title: const Text('سجل التشخيص المحلي'),
                                value: c.diagnostics.enabled,
                                onChanged: c.diagnostics.toggle),
                            const Text(
                                'سجل مؤقت محدود دون مفاتيح أو روابط أو محتوى محادثات.'),
                            RemoteNoticePanel(
                                statuses: c.sessions.remoteNotices),
                            for (final entry in c.diagnostics.entries.reversed)
                              Text(
                                  '${entry.time.toLocal().toIso8601String().substring(11, 19)} · ${_labels[entry.code]}'),
                          ])),
              actions: [
                TextButton(
                    onPressed: c.diagnostics.clear,
                    child: const Text('مسح السجل')),
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));
