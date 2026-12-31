import 'dart:math';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';

String newTaskId() {
  final random = Random.secure();
  return List.generate(
      16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

class AgentTasksPanel extends StatefulWidget {
  const AgentTasksPanel(this.sessions, this.project, {super.key, this.note});
  final String? note;
  final RuntimeSessions sessions;
  final String project;
  @override
  State<AgentTasksPanel> createState() => _AgentTasksPanelState();
}

class _AgentTasksPanelState extends State<AgentTasksPanel> {
  final path = TextEditingController(),
      content = TextEditingController(),
      instruction = TextEditingController();
  Json? task;
  String? base, host, error;
  Object? target;
  (String, String)? snapshot;
  bool validHash(dynamic value) =>
      value is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(value);
  bool validPath(dynamic value) =>
      value is String &&
      RegExp(r'^[a-zA-Z0-9_./-]{1,180}$').hasMatch(value) &&
      !value.split('/').any((p) => p.isEmpty || p.startsWith('.'));
  bool busy = false;
  int generation = 0;
  List<Json> recent = [];
  static const states = {
    'expired': 'انتهت الموافقة. راجع نسخة جديدة.',
    'planning': 'يجري إعداد الاقتراح',
    'pending': 'بانتظار الموافقة',
    'failed': 'فشل التخطيط. تحقق من النموذج المحلي والموارد.',
    'cancelled': 'ألغيت المهمة',
    'applied': 'حُفظ في نسخة السيرفر المعزولة',
    'restored': 'تم استرجاع النسخة السابقة',
    'interrupted': 'انقطع التخطيط. لم تتم إعادة التنفيذ.'
  };
  void reset() {
    snapshot = null;
    generation++;
    busy = false;
    task = null;
    base = null;
    recent = [];
    error = null;
    for (final c in [path, content, instruction]) {
      c.clear();
    }
  }

  @override
  void didUpdateWidget(AgentTasksPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.project != oldWidget.project ||
        (host != null && widget.sessions.lookup(host!) != target)) {
      reset();
      host = null;
      target = null;
    }
  }

  @override
  void dispose() {
    for (final c in [path, content, instruction]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> request(String op, [Json fields = const {}]) async {
    final h = host;
    if (busy || h == null) return;
    final t = widget.sessions.lookup(h);
    if (t == null || t != target) {
      setState(reset);
      return;
    }
    final n = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final r = await t.api.request('agent/task', body: {
        'project': widget.project,
        'epoch': t.epoch,
        'op': op,
        ...fields
      }).timeout(const Duration(seconds: 25));
      if (!mounted || generation != n) return;
      if (widget.sessions.lookup(h) != t ||
          r['project'] != widget.project ||
          !RegExp(r'^[a-f0-9]{40}$').hasMatch(r['commit'] as String))
        throw const FormatException();
      final pin = (r['branch'] as String, r['commit'] as String);
      if (!RegExp(r'^[\p{L}\p{N}_./-]{1,120}$', unicode: true)
              .hasMatch(pin.$1) ||
          (snapshot != null && snapshot != pin)) throw const FormatException();
      snapshot = pin;
      if (op == 'list') {
        final rows = List<Json>.from(r['tasks'] as List);
        if (rows.any((e) =>
            !validPath(e['path']) ||
            !RegExp(r'^[0-9a-f]{32}$').hasMatch(e['id'] as String) ||
            !states.containsKey(e['status']))) throw const FormatException();
        recent = rows;
      } else if (op == 'read') {
        if (!validHash(r['base']) ||
            !validPath(r['path']) ||
            r['path'] != fields['path']) throw const FormatException();
        content.text = r['source'] as String? ?? '';
        base = r['base'] as String;
        task = null;
      } else {
        final expectedPath = fields['path'] ??
            task?['path'] ??
            recent.where((e) => e['id'] == fields['id']).firstOrNull?['path'];
        if (!validPath(r['path']) ||
            expectedPath != r['path'] ||
            (op == 'plan' &&
                (r['base'] != base ||
                    !['planning', 'pending', 'failed']
                        .contains(r['status']))) ||
            (op == 'apply' &&
                (r['status'] != 'applied' ||
                    r['approval'] != fields['approval'] ||
                    r['diff'] != task?['diff'])) ||
            (op == 'undo' && r['status'] != 'restored') ||
            (op == 'export' &&
                (r['receipt'] != fields['receipt'] ||
                    r['output'] != '${r["receipt"]}/${r["path"]}')) ||
            fields['id'] != r['id'] ||
            !states.containsKey(r['status']) ||
            r['path'] is! String ||
            r['branch'] is! String ||
            (r['status'] == 'pending' &&
                (r['diff'] is! String ||
                    (r['diff'] as String).trim().isEmpty ||
                    !validHash(r['approval']))) ||
            (r['status'] == 'applied' && !validHash(r['receipt'])))
          throw const FormatException();
        task = r;
        base = null;
        recent = [];
      }
    } catch (_) {
      if (mounted && generation == n) {
        task = null;
        base = null;
        recent = [];
        error =
            'تعذّر تأكيد النتيجة. راجع سجل المهام والصلاحيات قبل تكرار الطلب.';
      }
    } finally {
      if (mounted && generation == n)
        setState(() {
          busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = task;
    Widget button(String label, VoidCallback action) =>
        OutlinedButton(onPressed: busy ? null : action, child: Text(label));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('مساحة عمل معزولة على السيرفر • لا تعديل على فرع Git'),
      if (widget.sessions.hosts.isEmpty)
        const Text('اربط سيرفرًا موثوقًا أولًا.'),
      for (final h in widget.sessions.hosts)
        button('مهام $h', () {
          setState(() {
            reset();
            host = h;
            target = widget.sessions.lookup(h);
          });
          request('list');
        }),
      if (host != null) ...[
        Text('السيرفر $host • المشروع ${widget.project}'),
        for (final r in recent)
          button('${r["path"]} · ${states[r["status"]]}',
              () => request('status', {'id': r['id']})),
        if (t == null) ...[
          TextField(
              controller: path,
              enabled: !busy,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'مسار الملف'),
              onChanged: (_) => setState(() {
                    base = null;
                    content.clear();
                    instruction.clear();
                  })),
          button('قراءة الملف أو تجهيز إنشائه',
              () => request('read', {'path': path.text})),
          if (base != null) ...[
            TextField(
                controller: content,
                enabled: !busy,
                minLines: 3,
                maxLines: 10,
                textDirection: TextDirection.ltr,
                decoration:
                    const InputDecoration(labelText: 'المحتوى المقترح')),
            button(
                'عرض فرق التعديل اليدوي',
                () => request('plan', {
                      'path': path.text,
                      'id': newTaskId(),
                      'base': base,
                      'content': content.text,
                      'instruction': ''
                    })),
            TextField(
                controller: instruction,
                enabled: !busy,
                decoration: const InputDecoration(
                    labelText: 'تعليمات للنموذج المحلي على السيرفر')),
            if (widget.note != null)
              button('استخدام آخر رسالة من هذا المشروع كتعليمات',
                  () => instruction.text = widget.note!),
            button(
                'اقتراح من الملف الأصلي',
                () => request('plan', {
                      'path': path.text,
                      'id': newTaskId(),
                      'base': base,
                      'content': '',
                      'instruction': instruction.text
                    })),
          ]
        ] else ...[
          SelectableText(
              '${t["branch"]} · ${t["commit"]}\n${t["path"]} · ${t["model"] ?? ""}\n${states[t["status"]]}'),
          if (t['lines'] is List && (t['lines'] as List).isNotEmpty)
            Text(
                'أسطر التعريفات في المصدر: ${(t["lines"] as List).whereType<int>().join("، ")}'),
          if (t['checks'] is List)
            for (final check in (t['checks'] as List).whereType<Json>())
              Text(
                  '${check["check"] == "dart-parse" ? "صياغة Dart" : "صياغة Python"} • ${check["ok"] == true ? "نجح الفحص" : "فشل الفحص"}'),
          if (t['diff'] is String)
            SelectableText(t['diff'], textDirection: TextDirection.ltr),
          if (t['status'] == 'pending')
            button(
                'أوافق على تطبيق هذا الفرق فقط',
                () => request(
                    'apply', {'id': t['id'], 'approval': t['approval']})),
          if (t['status'] == 'applied') ...[
            SelectableText('إيصال ${t["receipt"]}'),
            if (t['output'] is String)
              SelectableText('ملف مُصدّر على السيرفر: ${t["output"]}')
            else
              button(
                  'تصدير الملف المعتمد إلى مجلد منفصل',
                  () => request(
                      'export', {'id': t['id'], 'receipt': t['receipt']})),
            button('استعادة النسخة السابقة لهذا الملف',
                () => request('undo', {'id': t['id'], 'receipt': t['receipt']}))
          ],
          if (['pending', 'planning'].contains(t['status']))
            button('إلغاء المهمة', () => request('cancel', {'id': t['id']})),
          button('تحديث الحالة', () => request('status', {'id': t['id']})),
        ],
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
      ]
    ]);
  }
}
