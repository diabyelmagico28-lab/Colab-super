import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'factory_build_panel.dart';

/// Prepares a protected independent acceptance bundle; it cannot set PASS.
class ProjectVerifierPanel extends StatefulWidget {
  const ProjectVerifierPanel(
      this.sessions, this.host, this.project, this.builder,
      {super.key});
  final RuntimeSessions sessions;
  final String host, project;
  final Json builder;

  @override
  State<ProjectVerifierPanel> createState() => _ProjectVerifierPanelState();
}

class _ProjectVerifierPanelState extends State<ProjectVerifierPanel> {
  late final ({SessionApi api, String epoch})? target;
  late final String id;
  Json? verification;
  String? notice;
  bool busy = false;
  Timer? timer;
  static const labels = {
    'preparing': 'جارٍ كتابة اختبارات مستقلة',
    'prepared': 'تم تجهيز حزمة التحقق؛ الاختبارات لم تُشغّل بعد',
    'failed': 'فشل تجهيز اختبار مستقل',
    'cancelled': 'تم الإلغاء',
    'interrupted': 'انقطع تجهيز الاختبارات',
  };

  @override
  void initState() {
    super.initState();
    target = widget.sessions.lookup(widget.host);
    id = sha256
        .convert(utf8.encode(jsonEncode([
          widget.project,
          widget.builder['id'],
          widget.builder['revision'],
          target?.epoch
        ])))
        .toString()
        .substring(0, 32);
  }

  bool get active =>
      mounted &&
      target != null &&
      widget.sessions.lookup(widget.host) == target &&
      target!.epoch == widget.builder['epoch'];

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  bool hash(Object? v) => v is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(v);

  Future<void> call(String op) async {
    if (!active || busy) return;
    timer?.cancel();
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final r = await target!.api.request('agent/project-verifier', body: {
        'op': op,
        'project': widget.project,
        'epoch': target!.epoch,
        'id': id,
        if (op == 'prepare') ...{
          'builder': widget.builder['id'],
          'builderRevision': widget.builder['revision'],
        },
        if (op == 'cancel' || op == 'artifact')
          'revision': verification?['revision'],
      });
      if (!active) return;
      if (r['id'] != id ||
          r['project'] != widget.project ||
          r['epoch'] != target!.epoch ||
          r['revision'] is! int ||
          r['verified'] != false ||
          r['built'] != false ||
          r['published'] != false) {
        throw const FormatException();
      }
      if (op == 'artifact') {
        if (r['sourceSha'] != widget.builder['sha256'] ||
            r['sha256'] != verification?['sha256'] ||
            r['independentSha'] != verification?['independentSha'] ||
            r['revision'] != verification?['revision'] ||
            r['size'] != verification?['size'] ||
            r['bytes'] is! String ||
            (r['bytes'] as String).length > 110000)
          throw const FormatException();
        final bytes = base64Decode(r['bytes']);
        if (bytes.length != r['size'] ||
            bytes.length > 82000 ||
            sha256.convert(bytes).toString() != r['sha256'])
          throw const FormatException();
        final dir = await widget.sessions.owner.documents();
        if (!active) return;
        final tmp = await dir.createTemp('verification-');
        try {
          final part = await File('${tmp.path}/check.part').writeAsBytes(bytes);
          if (!active) return;
          final dest = File('${dir.path}/ColabSuper-verify-$id.zip');
          if (await dest.exists()) {
            if (sha256.convert(await dest.readAsBytes()).toString() !=
                r['sha256']) throw const FormatException();
          } else {
            await part.rename(dest.path);
          }
          notice = 'تم حفظ حزمة التحقق ZIP مع بصمتها. لم يتم تشغيل الاختبارات.';
        } finally {
          await tmp.delete(recursive: true);
        }
      } else {
        if (!labels.containsKey(r['status']) ||
            r['builder'] != widget.builder['id'] ||
            r['builderRevision'] != widget.builder['revision'])
          throw const FormatException();
        if (r['status'] == 'prepared' &&
            (r['sourceSha'] != widget.builder['sha256'] ||
                !hash(r['independentSha']) ||
                !hash(r['sha256']) ||
                r['size'] is! int ||
                (r['size'] as int) <= 0 ||
                (r['size'] as int) > 82000)) throw const FormatException();
        verification = r;
        if (r['status'] == 'preparing')
          timer = Timer(const Duration(seconds: 2), () => call('status'));
      }
    } catch (_) {
      if (active)
        notice = 'تعذر تأكيد حزمة التحقق. افحص الحالة قبل إعادة الطلب.';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('الاختبار المستقل'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'يكتب النموذج اختبارًا من المواصفات فقط، دون الاطلاع على اختبار التطبيق. لا يُعلن نجاحه قبل تنفيذ الاختبار الحقيقي.'),
          if (busy) const LinearProgressIndicator(),
          if (verification != null) Text(labels[verification!['status']]!),
          if (verification?['status'] == 'prepared') ...[
            SelectableText('SHA256: ${verification!['sha256']}'),
            FilledButton(
                onPressed: busy ? null : () => call('artifact'),
                child: const Text('حفظ ZIP للتحقق الخارجي')),
            FilledButton(
                onPressed: busy
                    ? null
                    : () => showDialog<void>(
                        context: context,
                        builder: (_) => FactoryBuildPanel(widget.sessions,
                            widget.host, widget.project, verification!)),
                child: const Text('تحقق وابنِ عبر GitHub')),
          ] else if (verification?['status'] != 'preparing')
            FilledButton(
                onPressed: busy ? null : () => call('prepare'),
                child: const Text('تجهيز اختبار مستقل')),
          TextButton(
              onPressed: busy ? null : () => call('status'),
              child: const Text('تحديث الحالة')),
          if (verification?['status'] == 'preparing')
            TextButton(
                onPressed: busy ? null : () => call('cancel'),
                child: const Text('إلغاء')),
          if (notice != null) Text(notice!),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'))
        ],
      );
}
