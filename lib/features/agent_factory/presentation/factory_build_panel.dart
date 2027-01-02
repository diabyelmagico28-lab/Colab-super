import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'account_panel.dart' show patErrorMessageAr;

/// Publishes only a reviewed source bundle, after explicit public/free build consent.
class FactoryBuildPanel extends StatefulWidget {
  const FactoryBuildPanel(
    this.sessions,
    this.host,
    this.project,
    this.verification, {
    this.existingDelivery,
    super.key,
  });
  final RuntimeSessions sessions;
  final String host, project;
  final Json verification;
  final Json? existingDelivery;
  @override
  State<FactoryBuildPanel> createState() => _FactoryBuildPanelState();
}

class _FactoryBuildPanelState extends State<FactoryBuildPanel> {
  late final ({SessionApi api, String epoch})? target;
  List<Json> repos = [];
  Json? row, job;
  String? id, notice, patError;
  bool busy = false;
  bool accepted = false;
  bool? patConfigured, githubAppConfigured;
  Timer? timer;
  static const labels = {
    'preview': 'مراجعة النشر قبل الموافقة',
    'publishing': 'جارٍ تجهيز فرع مستقل',
    'ref_uncertain': 'لم يتأكد الرفع بعد، تحقق دون تكرار النشر',
    'waiting': 'تم الرفع؛ في انتظار GitHub Actions',
    'running': 'GitHub ينفذ الفحص والبناء',
    'artifacts_pending': 'نجحت إجراءات البناء؛ يجب التحقق من الملفين',
    'built': 'تم التحقق من ملفي APK وIPA غير الموقّع',
    'failed': 'فشلت العملية؛ راجع تشغيل GitHub قبل اتخاذ أي إجراء',
  };

  @override
  void initState() {
    super.initState();
    target = widget.sessions.lookup(widget.host);
    final existing = widget.existingDelivery;
    if (existing != null) {
      id = existing['id'] as String;
      row = {'repo': existing['repo']};
      job = existing;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => call('repos'));
    }
  }

  bool get active =>
      mounted &&
      target != null &&
      widget.sessions.lookup(widget.host) == target &&
      target!.epoch == widget.verification['epoch'];

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<Json> ask(String op, Json extra) async {
    if (!active) throw StateError('session changed');
    final r = await target!.api.request(
      'agent/factory-build',
      body: {
        'op': op,
        'project': widget.project,
        'epoch': target!.epoch,
        ...extra,
      },
    );
    if (!active ||
        r['project'] != widget.project ||
        r['epoch'] != target!.epoch) throw const FormatException();
    if (op != 'repos' &&
        (r['id'] != id ||
            r['verificationSha'] != widget.verification['sha256'] ||
            r['repo'] != row?['repo'] ||
            !labels.containsKey(r['status']) ||
            r['revision'] is! int ||
            r['branch'] is! String ||
            !RegExp(r'^factory/run-[0-9a-f]{32}$').hasMatch(r['branch']))) {
      throw const FormatException();
    }
    return r;
  }

  Future<void> call(String op) async {
    if (!active || busy) return;
    timer?.cancel();
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      if (op == 'repos') {
        final r = await ask(op, {});
        repos = (r['rows'] as List).whereType<Json>().toList();
        patError = r['patError'] as String?;
        patConfigured = r['patConfigured'] as bool?;
        githubAppConfigured = r['githubAppConfigured'] as bool?;
      } else {
        final r = await ask(op, {
          'id': id,
          if (op == 'preview') ...{
            'verification': widget.verification['id'],
            'verificationRevision': widget.verification['revision'],
            'workspace': row!['workspace'],
          },
          if (op == 'start') ...{
            'revision': job!['revision'],
            'approval': job!['approval'],
            'publish': true,
            'build': true,
          },
        });
        job = r;
        if (const {
          'publishing',
          'ref_uncertain',
          'waiting',
          'running',
        }.contains(r['status'])) {
          timer = Timer(const Duration(seconds: 15), () => call('status'));
        }
      }
    } catch (_) {
      if (active) notice = 'تعذر تأكيد الحالة. حدّثها ولا تكرر الرفع.';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> download(String kind) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    Directory? tmp;
    IOSink? sink;
    try {
      final dir = await widget.sessions.owner.documents();
      tmp = await dir.createTemp('factory-');
      final part = File('${tmp.path}/download.part');
      sink = part.openWrite();
      int offset = 0;
      int? total;
      String? expected;
      while (total == null || offset < total) {
        final r = await ask('artifact', {
          'id': id,
          'kind': kind,
          'offset': offset,
        });
        final payload = (r['payloads'] as Json)[kind] as Json;
        final size = payload['size'];
        final hash = payload['sha256'];
        if (size is! int ||
            size <= 0 ||
            size > 96 * 1024 * 1024 ||
            hash is! String ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
            (total != null && (total != size || expected != hash)) ||
            r['kind'] != kind ||
            r['offset'] != offset ||
            r['chunk'] is! String ||
            (r['chunk'] as String).length > 350000)
          throw const FormatException();
        total = size;
        expected = hash;
        final bytes = base64Decode(r['chunk']);
        if (bytes.length !=
            (total - offset < 262144 ? total - offset : 262144)) {
          throw const FormatException();
        }
        sink.add(bytes);
        await sink.flush();
        offset += bytes.length;
        job = r;
      }
      await sink.close();
      sink = null;
      if (!active ||
          (await sha256.bind(part.openRead()).first).toString() != expected) {
        throw const FormatException();
      }
      final name = kind == 'apk' ? 'Factory-test.apk' : 'Factory-unsigned.ipa';
      final dest = File('${dir.path}/$id-$name');
      if (await dest.exists()) {
        if ((await sha256.bind(dest.openRead()).first).toString() != expected) {
          throw const FormatException();
        }
      } else {
        await part.rename(dest.path);
      }
      notice = 'تم حفظ $name ببصمته المطابقة. IPA يحتاج توقيعًا قبل التثبيت.';
    } catch (_) {
      if (active) notice = 'لم يكتمل التحقق أو التنزيل؛ لم يُعتمد ملف ناقص.';
    } finally {
      await sink?.close();
      if (tmp != null) await tmp.delete(recursive: true);
      if (active) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('مصنع التطبيقات: GitHub'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'اختر مستودعًا عامًا مخصصًا للبناء من حساب GitHub المرتبط. لن يتم لمس الفرع الرئيسي، ولن يحدث بناء على Colab.',
            ),
            if (busy) const LinearProgressIndicator(),
            if (patError != null) Text(patErrorMessageAr(patError)),
            if (repos.isEmpty && !busy && patError == null)
              Text(
                patConfigured == false && githubAppConfigured == false
                    ? 'لربط البناء على GitHub: أضف COLAB_GITHUB_PAT وCOLAB_GITHUB_BUILD_REPO في أسرار Colab/Kaggle، أو سجّل عبر GitHub App من لوحة GitHub.'
                    : 'اربط حساب GitHub واختر مستودع مختبر منفصلًا أولًا.',
              ),
            if (job == null)
              for (final item in repos)
                TextButton(
                  onPressed: busy
                      ? null
                      : () {
                          row = item;
                          id = sha256
                              .convert(
                                utf8.encode(
                                  jsonEncode([
                                    widget.verification['id'],
                                    widget.verification['revision'],
                                    item['repo'],
                                    target?.epoch,
                                  ]),
                                ),
                              )
                              .toString()
                              .substring(0, 32);
                          call('preview');
                        },
                  child: Text(item['repo'] as String),
                ),
            if (job != null) ...[
              Text(labels[job!['status']]!),
              SelectableText(
                '${job!['repo']}\n${job!['branch']}\nSHA256: ${job!['verificationSha']}',
              ),
              if (job!['status'] == 'preview') ...[
                const Text(
                  'سيصبح كود المشروع والاختبارات متاحًا للجميع. التشغيل القياسي المجاني فقط، والـIPA غير موقعة.',
                ),
                CheckboxListTile(
                  value: accepted,
                  onChanged:
                      busy ? null : (v) => setState(() => accepted = v == true),
                  title:
                      const Text('أوافق على النشر العام والفحص وبناء النسختين'),
                ),
                FilledButton(
                  onPressed: busy || !accepted || job!['approval'] == null
                      ? null
                      : () => call('start'),
                  child: const Text('ارفع وافحص وابنِ'),
                ),
              ],
              if (job!['run'] is int)
                SelectableText(
                  'https://github.com/${job!['repo']}/actions/runs/${job!['run']}',
                ),
              if (const {
                'artifacts_pending',
                'built',
              }.contains(job!['status'])) ...[
                FilledButton(
                  onPressed: busy ? null : () => download('apk'),
                  child: const Text('تحقق ونزّل APK'),
                ),
                FilledButton(
                  onPressed: busy ? null : () => download('ipa'),
                  child: const Text('تحقق ونزّل IPA غير موقّع'),
                ),
              ],
            ],
            TextButton(
              onPressed:
                  busy ? null : () => call(job == null ? 'repos' : 'status'),
              child: const Text('تحديث الحالة'),
            ),
            if (notice != null) Text(notice!),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      );
}
