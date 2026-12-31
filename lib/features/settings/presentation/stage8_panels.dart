import 'package:flutter/material.dart';
import '../../../core/runtime/diagnostics.dart';
import '../../../core/runtime/task_notices.dart';
import '../../../core/state/workspace_coordinator.dart';

Future<void> showTaskNotices(BuildContext context, TaskNotices notices) =>
    showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('إشعارات المهام'),
              scrollable: true,
              content: ListenableBuilder(
                  listenable:
                      Listenable.merge([notices.enabled, notices.error]),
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
                      ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));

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
