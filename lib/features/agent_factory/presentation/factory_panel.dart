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
      job = TextEditingController();
  String? host, notice;
  Object? target;
  bool busy = false;
  Json? preview;
  List<Json> issues = [];
  void reset() {
    preview = null;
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
    for (final c in [name, repo, job]) {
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
        } else ...{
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
        if (busy) const LinearProgressIndicator(),
        if (notice != null) SelectableText(notice!),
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
