import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'account_panel.dart' show patErrorMessageAr;
import 'factory_build_panel.dart';

/// From an approved chat specification to a verified external build.
class FactoryFlowPanel extends StatefulWidget {
  const FactoryFlowPanel(
    this.sessions,
    this.host,
    this.project,
    this.plan, {
    super.key,
  });
  final RuntimeSessions sessions;
  final String host, project;
  final Json plan;
  @override
  State<FactoryFlowPanel> createState() => _FactoryFlowPanelState();
}

class _FactoryFlowPanelState extends State<FactoryFlowPanel> {
  final name = TextEditingController(text: 'my_app');
  late final ({SessionApi api, String epoch})? target;
  List<Json> repos = [];
  Json? row, state;
  String? id, notice, patError;
  bool busy = false, consent = false;
  bool? patConfigured, githubAppConfigured;
  int repairs = 2;
  Timer? timer;
  static const labels = {
    'generating': 'النموذج يكتب المشروع واختباراته',
    'independent': 'جارٍ تجهيز الاختبارات المستقلة',
    'preview': 'جارٍ تجهيز معاينة النشر',
    'awaiting_publish': 'المشروع جاهز لمراجعة إذن النشر العام',
    'submit': 'جارٍ تسجيل إذن النشر',
    'delivery': 'GitHub يفحص ويبني التطبيق',
    'repairing': 'النموذج يصلح الكود مع الحفاظ على الاختبارات',
    'validating': 'جارٍ تنزيل الملفين والتحقق من البصمات',
    'complete': 'تم التحقق من APK وIPA غير الموقّع',
    'blocked': 'توقف التنفيذ بسبب مشكلة؛ لم يتم اعتماد ناتج ناقص',
    'paused': 'متوقف مؤقتًا؛ راجع الاتصال ثم استأنف',
  };

  @override
  void initState() {
    super.initState();
    target = widget.sessions.lookup(widget.host);
    WidgetsBinding.instance.addPostFrameCallback((_) => call('repos'));
  }

  bool get active =>
      mounted &&
      target != null &&
      widget.sessions.lookup(widget.host) == target &&
      target!.epoch == widget.plan['epoch'];

  @override
  void dispose() {
    timer?.cancel();
    name.dispose();
    super.dispose();
  }

  Future<void> call(String op) async {
    if (!active || busy) return;
    timer?.cancel();
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final r = await target!.api.request(
        op == 'repos' ? 'agent/factory-build' : 'agent/factory-flow',
        body: {
          'op': op,
          'project': widget.project,
          'epoch': target!.epoch,
          if (op != 'repos') 'id': id,
          if (op == 'start') ...{
            'plan': widget.plan['id'],
            'planRevision': widget.plan['revision'],
            'name': name.text.trim(),
            'workspace': row!['workspace'],
          },
          if (op == 'approve') ...{
            'revision': state!['revision'],
            'approval': state!['approval'],
            'public': true,
            'build': true,
            'maxRepairs': repairs,
          },
        },
      );
      if (!active ||
          r['epoch'] != target!.epoch ||
          r['project'] != widget.project) {
        throw const FormatException();
      }
      if (op == 'repos') {
        repos = (r['rows'] as List).whereType<Json>().toList();
        patError = r['patError'] as String?;
        patConfigured = r['patConfigured'] as bool?;
        githubAppConfigured = r['githubAppConfigured'] as bool?;
      } else {
        if (r['id'] != id ||
            r['plan'] != widget.plan['id'] ||
            r['planRevision'] != widget.plan['revision'] ||
            r['revision'] is! int ||
            !labels.containsKey(r['status']) ||
            r['attempt'] is! int ||
            (r['attempt'] as int) < 0 ||
            (r['attempt'] as int) > 3)
          throw const FormatException();
        final delivery = r['delivery'];
        if (delivery != null &&
            (delivery is! Json ||
                delivery['repo'] != row?['repo'] ||
                delivery['verificationSha'] != r['verificationSha'] ||
                delivery['branch'] is! String ||
                !RegExp(
                  r'^factory/run-[0-9a-f]{32}$',
                ).hasMatch(delivery['branch']))) {
          throw const FormatException();
        }
        if (r['status'] == 'complete') {
          if (r['verified'] != true ||
              r['built'] != true ||
              r['published'] != true ||
              delivery is! Json ||
              delivery['built'] != true ||
              delivery['payloads'] is! Json ||
              !(delivery['payloads'] as Json).keys.toSet().containsAll([
                'apk',
                'ipa',
              ])) {
            throw const FormatException();
          }
          for (final kind in ['apk', 'ipa']) {
            final meta = (delivery['payloads'] as Json)[kind] as Json;
            if (meta['size'] is! int ||
                (meta['size'] as int) <= 0 ||
                meta['sha256'] is! String ||
                !RegExp(r'^[0-9a-f]{64}$').hasMatch(meta['sha256'])) {
              throw const FormatException();
            }
          }
        } else if (r['verified'] != false || r['built'] != false) {
          throw const FormatException();
        }
        state = r;
        if (!const {
          'complete',
          'blocked',
          'paused',
          'awaiting_publish',
        }.contains(r['status'])) {
          timer = Timer(const Duration(seconds: 5), () => call('status'));
        }
      }
    } catch (_) {
      if (active) notice = 'تعذر تأكيد الحالة؛ حدّثها ولا تكرر النشر.';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  void start(Json item) {
    if (!RegExp(r'^[a-z][a-z0-9_]{2,35}$').hasMatch(name.text.trim())) {
      setState(() => notice = 'اكتب اسم حزمة إنجليزيًا صالحًا مثل my_app');
      return;
    }
    row = item;
    id = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              widget.project,
              widget.plan['id'],
              widget.plan['revision'],
              name.text.trim(),
              item['repo'],
              target?.epoch,
            ]),
          ),
        )
        .toString()
        .substring(0, 32);
    call('start');
  }

  @override
  Widget build(BuildContext context) {
    final s = state;
    final delivery = s?['delivery'] as Json?;
    return AlertDialog(
      title: const Text('مصنع التطبيقات التلقائي'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'بعد الموافقة على المواصفات، يكتب النموذج الكود والاختبارات ثم يدير GitHub البناء. يمكنك إغلاق هذه النافذة أثناء العمل.',
          ),
          if (busy) const LinearProgressIndicator(),
          if (s == null) ...[
            TextField(
              controller: name,
              enabled: !busy,
              decoration: const InputDecoration(labelText: 'اسم الحزمة'),
            ),
            if (patError != null) Text(patErrorMessageAr(patError)),
            if (repos.isEmpty && !busy && patError == null)
              Text(
                patConfigured == false && githubAppConfigured == false
                    ? 'لربط البناء على GitHub: أضف COLAB_GITHUB_PAT وCOLAB_GITHUB_BUILD_REPO في أسرار Colab/Kaggle، أو سجّل عبر GitHub App من لوحة GitHub.'
                    : 'اختر مستودع مختبر عام منفصل في قسم حساب GitHub أولًا.',
              ),
            for (final item in repos)
              TextButton(
                onPressed: busy ? null : () => start(item),
                child: Text('ابدأ مع ${item['repo']}'),
              ),
          ] else ...[
            Text(labels[s['status']]!),
            Text('محاولة إصلاح: ${s['attempt']} / ${s['maxRepairs']}'),
            if (s['reason'] != null) SelectableText('الحالة: ${s['reason']}'),
            if (delivery != null) ...[
              SelectableText('${delivery['repo']}\n${delivery['branch']}'),
              if (delivery['run'] is int)
                SelectableText(
                  'https://github.com/${delivery['repo']}/actions/runs/${delivery['run']}',
                ),
            ],
            if (s['status'] == 'awaiting_publish') ...[
              SelectableText('SHA256: ${s['verificationSha']}'),
              const Text(
                'النشر في المستودع العام يجعل الكود والاختبارات مرئية للجميع. يسمح الإذن بإصلاحات محدودة لنفس المواصفات فقط، دون لمس main أو تغيير الاختبارات.',
              ),
              DropdownButton<int>(
                value: repairs,
                onChanged: busy ? null : (n) => setState(() => repairs = n!),
                items: [
                  for (var i = 0; i <= 3; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text('$i محاولات إصلاح تلقائي'),
                    ),
                ],
              ),
              CheckboxListTile(
                value: consent,
                onChanged: busy
                    ? null
                    : (v) => setState(() => consent = v == true),
                title: const Text(
                  'أوافق على النشر العام وبناء النسختين والإصلاحات المحددة',
                ),
              ),
              FilledButton(
                onPressed: busy || !consent || s['approval'] == null
                    ? null
                    : () => call('approve'),
                child: const Text('وافق وشغّل المصنع'),
              ),
            ],
            if (s['status'] == 'paused')
              FilledButton(
                onPressed: busy ? null : () => call('resume'),
                child: const Text('استئناف آمن'),
              ),
            if (!const {
              'complete',
              'blocked',
              'paused',
              'awaiting_publish',
            }.contains(s['status']))
              TextButton(
                onPressed: busy ? null : () => call('pause'),
                child: const Text(
                  'إيقاف المتابعة (لا يلغي تشغيل GitHub الجاري)',
                ),
              ),
            if (s['status'] == 'complete' && delivery != null)
              FilledButton(
                onPressed: busy
                    ? null
                    : () => showDialog<void>(
                        context: context,
                        builder: (_) => FactoryBuildPanel(
                          widget.sessions,
                          widget.host,
                          widget.project,
                          {
                            'epoch': target!.epoch,
                            'sha256': s['verificationSha'],
                          },
                          existingDelivery: delivery,
                        ),
                      ),
                child: const Text('تنزيل APK وIPA المحققين'),
              ),
          ],
          TextButton(
            onPressed: busy ? null : () => call(s == null ? 'repos' : 'status'),
            child: const Text('تحديث'),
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
}
