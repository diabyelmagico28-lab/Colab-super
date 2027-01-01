import 'package:colab_super/features/projects/presentation/team_projects.dart';
import '../../../core/storage/team_store.dart';
import 'github_panel.dart';
import 'package:flutter/material.dart';
import '../../../core/models/agent_models.dart';
import '../../../core/runtime/session_transport.dart';
import '../../../core/state/workspace_coordinator.dart';

class FactoryPanel extends StatefulWidget {
  const FactoryPanel(this.c, {super.key});
  final WorkspaceCoordinator c;
  @override
  State<FactoryPanel> createState() => _FactoryPanelState();
}

class _FactoryPanelState extends State<FactoryPanel> {
  late final project = widget.c.activeProjectId;
  late final kind = const {
    AppTemplateTarget.flutterCrossPlatform: 'flutter',
    AppTemplateTarget.kotlinCompose: 'kotlin',
    AppTemplateTarget.swiftUiIos: 'swift'
  }[widget.c.agentConfig.defaultTemplate]!;
  final name = TextEditingController(),
      repo = TextEditingController(),
      job = TextEditingController(),
      sources = TextEditingController(),
      tests = TextEditingController(),
      verificationTests = TextEditingController(),
      repairReport = TextEditingController();
  String? host, notice;
  Object? target;
  bool busy = false;
  Json? preview;
  Map<String, String> repairDiff = {};
  List<Json> issues = [];
  void reset() {
    preview = null;
    repairDiff = {};
    issues = [];
    notice = null;
  }

  @override
  void didUpdateWidget(FactoryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (host != null && target != widget.c.sessions.lookup(host!)) {
      reset();
      host = null;
      target = null;
    }
  }

  @override
  void dispose() {
    for (final c in [name, repo, job, sources, tests, verificationTests, repairReport]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> run(String op, [Json fields = const {}]) async {
    if (busy || host == null) return;
    final h = host!, t = widget.c.sessions.lookup(host!);
    if (t == null || target != t) return;
    final previous = preview;
    setState(() {
      busy = true;
      reset();
    });
    try {
      final r = await t.api.request('agent/factory', body: {
        'op': op,
        'project': project,
        'epoch': t.epoch,
        if (op == 'create' || op == 'preview') ...{
          'kind': kind,
          'name': name.text.trim()
        } else if (op != 'complex' && op != 'complexReport') ...{
          'repo': repo.text.trim(),
          'job': job.text.trim()
        },
        ...fields
      });
      if (!mounted) return;
      if (host != h ||
          widget.c.sessions.lookup(h) != t ||
          widget.c.activeProjectId != project) throw const FormatException();
      if (op == 'preview') {
        final files = Map<String, String>.from(r['files'] as Map);
        if (files.isEmpty ||
            r['approval'] is! String ||
            r['hash'] is! String ||
            r['missing'] is! List) throw const FormatException();
        preview = r;
        final missing = List<String>.from(r['missing']);
        notice =
            '${r["branch"]} · ${r["commit"]}\n${files.length} ملفات • فحص بنية فقط\n${missing.isEmpty ? "أدوات المسار موجودة. لم يُختبر البناء." : "أدوات ناقصة على السيرفر: ${missing.join(", ")}"}${r["configured"] == true ? "" : "\nمجلد المصنع غير مهيأ للإنشاء."}';
      } else if (op == 'create') {
        if (previous == null ||
            r['created'] != true ||
            r['folder'] != previous['folder'] ||
            r['hash'] != previous['hash']) throw const FormatException();
        notice =
            'تم التحقق من ملفات القالب داخل مجلد السيرفر\n${r["folder"]}\nلم يُشغّل بناء.';
      } else if (op == 'complex' || op == 'complexReport') {
        if (r['project'] != project || r['epoch'] != t.epoch ||
            !['review', 'blocked'].contains(r['status']) ||
            r['attempts'] is! List || (r['attempts'] as List).length > 3) {
          throw const FormatException();
        }
        String reason(Object? value) => const {
          'sandbox_unavailable', 'runner_unavailable', 'test_timeout',
          'test_output_limit', 'invalid_test_result', 'baseline_not_reproduced',
          'test_set_changed', 'invalid_selection', 'snapshot_limit',
          'invalid_patch', 'empty_or_deleted_file', 'invalid_syntax', 'unsafe_patch',
          'assertion_changes', 'test_specific_patch', 'patch_limit', 'unsafe_content',
          'repeated_patch', 'attempt_limit', 'proposal_timeout', 'proposal_unavailable',
          'invalid_model_response', 'deadline', 'tests_failed',
          'independent_verification_required', 'independent_baseline_invalid',
          'independent_test_set_changed', 'independent_verification_failed',
          'independent_duplicate_tests'
        }.contains(value) ? value.toString() : 'blocked';
        final baseline = r['baseline'];
        final rows = List<Json>.from(r['attempts'] as List);
        final summary = [
          if (baseline is Map && baseline['tests'] is int &&
              baseline['failures'] is int && baseline['errors'] is int)
            'قبل الإصلاح: اختبارات ${baseline["tests"]}، إخفاق ${baseline["failures"]}، أخطاء ${baseline["errors"]}',
          for (final row in rows)
            'محاولة ${row["attempt"] is int ? row["attempt"] : "؟"}: ${row["reason"] == null ? "تم التحقق" : reason(row["reason"])}',
        ];
        if (r['status'] == 'review') {
          if (r['independentlyVerified'] != true) throw const FormatException();
          repairDiff = Map<String, String>.from(r['diff'] as Map);
          if (repairDiff.isEmpty || repairDiff.length > 5 ||
              repairDiff.keys.any((p) => !(fields['sources'] as List).contains(p)) ||
              repairDiff.values.fold<int>(0, (sum, p) => sum + p.length) > 150000) {
            throw const FormatException();
          }
          summary.add('اقتراح اجتاز الاختبارات المحددة والتحقق المستقل في العزل. راجع الفرق يدويًا؛ لم يُطبَّق أو يُرفع.');
        } else {
          if ((r['diff'] as Map).isNotEmpty) throw const FormatException();
          final reportId = r['reportId'];
          if (reportId is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(reportId)) {
            throw const FormatException();
          }
          if (op == 'complexReport' && reportId != fields['id']) throw const FormatException();
          repairReport.text = reportId;
          summary.add('تعذّر الإصلاح المعزول: ${reason(r["reason"])}. لم تُحفظ تغييرات.');
          summary.add('تقرير التشخيص محفوظ حتى 24 ساعة: $reportId');
        }
        notice = summary.join('\n');
      } else if (op == 'auto') {
        if (r['repo'] != repo.text.trim() || r['job'] != job.text.trim())
          throw const FormatException();
        final rows = List<Json>.from(r['results'] as List);
        if (rows.length > 2 ||
            rows.any((e) => e['path'] is! String || e['line'] is! int))
          throw const FormatException();
        final info = <String>[];
        for (final row in rows) {
          final msg = switch (row['status']) {
            'pending' => 'اقتراح متحقق نحويًا بانتظار مراجعتك',
            'applied' => 'سبق تطبيقه',
            'restored' => 'سبق التراجع عنه',
            'cancelled' => 'أُلغي',
            'expired' => 'انتهت الموافقة',
            'blocked' => switch (row['code']) {
                503 => 'تحقق من وجود أداة الفحص على السيرفر',
                429 => 'وصلت لحد الإصلاحات',
                409 => 'تغيّر الملف أو الإصدار',
                _ => 'لا يوجد إصلاح آلي موثوق لهذا الموضع'
              },
            _ => throw const FormatException()
          };
          info.add('${row["path"]} · ${row["line"]} — $msg');
        }
        notice = info.isEmpty
            ? 'لا توجد أخطاء Dart أو Python مدعومة.'
            : '${info.join("\n")}\nراجع الفرق في مهام $h. لا تطبيق أو بناء تلقائي.';
      } else if (op == 'inspect') {
        if (r['repo'] != repo.text.trim()) throw const FormatException();
        final rows = List<Json>.from(r['issues'] as List);
        if (rows.any((e) => e['path'] is! String || e['line'] is! int))
          throw const FormatException();
        issues = rows;
        notice =
            '${r["branch"]} · ${r["commit"]}\n${issues.isEmpty ? "لم يُحدّد موقع خطأ مدعوم." : "مواضع محتملة من سجل المهمة الفاشلة"}';
      } else {
        if (!['pending', 'planning'].contains(r['status']) ||
            r['path'] != fields['path']) throw const FormatException();
        notice = op == 'suggest'
            ? 'راجع حالة اقتراح النموذج المحلي في مهام $h. لا تطبيق أو بناء تلقائي.\n${r["id"]}'
            : 'اقتراح اجتاز فحص صياغة Python فقط. راجع الفرق من مهام $h قبل الموافقة.\n${r["id"]}';
      }
    } catch (_) {
      reset();
      notice =
          'تعذّر التأكيد. راجع الصلاحية والنسخة المثبّتة ومعرّف المهمة أو القالب.';
    } finally {
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget field(TextEditingController c, String label) => TextField(
        controller: c,
        enabled: !busy,
        decoration: InputDecoration(labelText: label),
        textDirection: TextDirection.ltr,
        onChanged: (_) => setState(reset));
    final p = preview;
    return ExpansionTile(title: const Text('المصنع وفحص GitHub'), children: [
      TeamButton(widget.c.owner,kind:TeamKind.app),
      for (final h in widget.c.sessions.hosts)
        ChoiceChip(
            label: Text(h),
            selected: h == host,
            onSelected: busy
                ? null
                : (_) => setState(() {
                      reset();
                      host = h;
                      target = widget.c.sessions.lookup(h);
                    })),
      if (host == null) const Text('اختر سيرفرًا موثوقًا.'),
      if (host != null) ...[
        field(name, 'اسم التطبيق بالإنجليزية • $kind'),
        OutlinedButton(
            onPressed: busy ? null : () => run('preview'),
            child: const Text('فحص القالب ومعاينة الملفات')),
        field(repo, 'المستودع owner/repo'),
        if (widget.c.agentConfig.executionMode ==
                AgentExecutionMode.executeWithApproval &&
            target == widget.c.sessions.lookup(host!) &&
            target != null)
          GithubPanel(
              widget.c, host!, project, widget.c.sessions.lookup(host!)!,
              key: ObjectKey(target)),
        field(job, 'رقم Job فاشل في GitHub Actions'),
        OutlinedButton(
            onPressed: busy ? null : () => run('inspect'),
            child: const Text('قراءة السجل المحدد فقط')),
        OutlinedButton(
            onPressed: busy ? null : () => run('auto'),
            child: const Text('تشخيص وإصلاح تلقائي • معاينة فقط')),
        if (widget.c.agentConfig.executionMode ==
            AgentExecutionMode.executeWithApproval) ...[
          field(sources, 'ملفات Python المحددة (افصل بفاصلة؛ الحد 5)'),
          field(tests, 'اختبارات unittest الموجهة (افصل بفاصلة)'),
          field(verificationTests, 'اختبارات مستقلة مخفية عن مولّد الإصلاح (الحد الإجمالي 12)'),
          OutlinedButton(
              onPressed: busy ? null : () => run('complex', {
                'sources': sources.text.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList(),
                'tests': tests.text.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList(),
                'verificationTests': verificationTests.text.split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList(),
              }),
              child: const Text('إصلاح متعدد الملفات في عزل نظامي • معاينة فقط')),
          field(repairReport, 'معرّف تقرير التشخيص السابق'),
          OutlinedButton(
              onPressed: busy ? null : () => run('complexReport', {'id': repairReport.text.trim()}),
              child: const Text('قراءة تقرير التشخيص المحفوظ')),
        ],
        if (busy) const LinearProgressIndicator(),
        if (notice != null) SelectableText(notice!),
        for (final entry in repairDiff.entries)
          ExpansionTile(title: Text(entry.key), children: [
            SelectableText(entry.value, textDirection: TextDirection.ltr)
          ]),
        if (p != null) ...[
          for (final e in (p['files'] as Map).entries)
            ExpansionTile(title: Text(e.key), children: [
              SelectableText(e.value, textDirection: TextDirection.ltr)
            ]),
          if (p['configured'] == true)
            FilledButton(
                onPressed: () => run('create', {'approval': p['approval']}),
                child: const Text('أوافق على إنشاء ملفات القالب فقط'))
        ],
        for (final issue in issues)
          ListTile(
              title: Text('${issue["path"]} · ${issue["line"]}'),
              subtitle: Wrap(children: [
                TextButton(
                    onPressed: () => run('suggest', issue),
                    child: const Text('طلب اقتراح من نموذج السيرفر')),
                if ((issue['path'] as String).endsWith('.py'))
                  TextButton(
                      onPressed: () => run('repair', issue),
                      child: const Text('اقتراح إصلاح صياغة محدود'))
              ]))
      ]
    ]);
  }
}
