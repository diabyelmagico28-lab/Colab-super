import 'package:flutter/material.dart';

import '../../../core/runtime/session_transport.dart';
import 'model_compat.dart';

String modelErrorMessage(Object? error) => switch (error) {
      'model_source_unavailable' =>
        'النموذج أو أحد ملفاته غير متاح في المصدر، أو يحتاج إذن وصول.',
      'model_source_unreachable' =>
        'تعذّر الوصول إلى مصدر النموذج. أعد الفحص عند عودة الاتصال.',
      'unverified_model_files' => 'تعذّر التأكد من ملفات النموذج وبصماتها.',
      'unsupported_model_manifest' => 'صيغة ملفات النموذج غير مدعومة حاليًا.',
      'unsupported_ollama_registry' =>
        'هذا السجل غير مدعوم. استخدم Ollama أو Hugging Face.',
      'model_not_installed' => 'النموذج غير مثبت على السيرفر.',
      'model_manifest_changed' =>
        'تغير إصدار النموذج في المصدر. أعد الفحص قبل المحاولة.',
      'insufficient_disk' => 'مساحة القرص غير كافية.',
      'insufficient_vram' => 'الذاكرة الحرة على كروت السيرفر غير كافية.',
      'operation_cancelled' =>
        'أُلغيت العملية. يمكن استكمال الملفات الجزئية المتاحة.',
      'checksum_mismatch' =>
        'ملف النموذج غير مطابق للبصمة. راجع الملفات قبل التشغيل.',
      'ollama_not_running' => 'محرك Ollama ليس جاهزًا.',
      'gpu_offload_unverified' => 'لم يتم إثبات تحميل النموذج على كرت الشاشة.',
      'ollama_stop_failed' => 'لم يثبت تحرير النموذج من الذاكرة.',
      _ => 'تعذّر التحقق أو التنفيذ. راجع الاتصال والمحرك والموارد وأعد الفحص.',
    };

/// All new transfers require authoritative server preflight, not a catalog badge.
/// Returning the actual response binds the approval to revision/digest.
class ModelPreflightDialog extends StatelessWidget {
  const ModelPreflightDialog({
    super.key,
    required this.host,
    required this.model,
    required this.actionLabel,
    required this.check,
    this.requiresStart = false,
  });

  final String host;
  final String model;
  final String actionLabel;
  final Future<Json> check;
  final bool requiresStart;

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
        future: check,
        builder: (context, snapshot) {
          final info = snapshot.data;
          final verified = info?['verified'] == true;
          final resourcesFit = info?['resourcesFit'] == true;
          final engineReady = info?['engineReady'] == true;
          final startReady = !requiresStart || info?['startReady'] != false;
          final ready = verified && resourcesFit && engineReady && startReady;
          final pending = snapshot.connectionState != ConnectionState.done;
          final size = info?['size'];
          final required = info?['requiredMiB'];
          final available = info?['availableMiB'];
          final disk = info?['diskFreeBytes'];
          final devices = info?['devices'];
          return AlertDialog(
            title: const Text('فحص النموذج قبل التنزيل أو التشغيل'),
            scrollable: true,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(model, textDirection: TextDirection.ltr),
                Text('السيرفر المختار: $host'),
                const SizedBox(height: 12),
                if (pending) ...[
                  const LinearProgressIndicator(),
                  const Text('جارٍ فحص المصدر والملفات والموارد…'),
                ] else ...[
                  Text(verified
                      ? (info?['verificationKind'] == 'local_size_manifest'
                          ? 'تمت مطابقة حجم الملفات المحلية مع بيانات المصدر؛ التحقق الكامل من البصمة عند التشغيل.'
                          : 'تم التحقق من بيانات المصدر ووجود الملفات. التحقق الكامل من المحتوى أثناء التنزيل.')
                      : modelErrorMessage(info?['error'])),
                  if (size is num) Text('حجم الملفات: ${formatBytes(size)}'),
                  if (required is num)
                    Text('VRAM تقديري مطلوب: ${formatMiB(required)}'),
                  if (available is num)
                    Text('VRAM متاح بعد الاحتياطي: ${formatMiB(available)}'),
                  if (devices is List && devices.isNotEmpty)
                    Text('كروت مقترحة على هذا السيرفر: ${devices.join("، ")}'),
                  if (disk is num)
                    Text('مساحة القرص الحرة: ${formatBytes(disk)}'),
                  if (info?['diskRequiredBytes'] is num)
                    Text(
                        'مساحة إضافية لازمة: ${formatBytes(info!['diskRequiredBytes'] as num)}'),
                  if (info?['storageKnown'] == false &&
                      info?['installed'] != true)
                    const Text(
                        'لا يمكن إثبات مسار تخزين محرك Ollama الخارجي. جهّزه على السيرفر أو حدّد OLLAMA_MODELS في بيئته.'),
                  if (info?['diskFits'] == false &&
                      info?['storageKnown'] != false)
                    const Text('القرص غير كافٍ للتنزيل.'),
                  if (info?['license'] is String)
                    Text('الترخيص: ${info!['license']}'),
                  if (verified && !engineReady)
                    const Text('جهّز المحرك على هذا السيرفر أولًا.'),
                  if (verified && !startReady)
                    const Text(
                        'التشغيل غير متاح حاليًا: راجع النموذج النشط، حجز الكروت والأدوار المسموح بها.'),
                  if (verified && !resourcesFit)
                    const Text('الموارد غير كافية أو غير مؤكدة حاليًا.'),
                  if (info?['reasonAr'] is String)
                    Text(info!['reasonAr'] as String),
                  const SizedBox(height: 8),
                  const Text(
                    'التنزيل إلى السيرفر فقط. يتم التحقق من محتوى الملفات أثناء التنزيل؛ يلزم اختبار فعلي قبل اعتبار النموذج قابلًا للتشغيل.',
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('رجوع'),
              ),
              FilledButton(
                onPressed: ready ? () => Navigator.pop(context, info) : null,
                child: Text(actionLabel),
              ),
            ],
          );
        },
      );
}
