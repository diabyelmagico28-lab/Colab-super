import 'dart:io';
import 'verified_download.dart';
import 'account_panel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../core/runtime/session_transport.dart';
import '../../../core/state/workspace_coordinator.dart';

class GithubPanel extends StatefulWidget {
  const GithubPanel(this.c, this.host, this.project, this.target, {super.key});
  final WorkspaceCoordinator c;
  final String host, project;
  final ({SessionApi api, String epoch}) target;
  @override
  State<GithubPanel> createState() => _GithubPanelState();
}

class _GithubPanelState extends State<GithubPanel> {
  Json? link, plan, result;
  bool busy = false, push = false, buildOk = false;
  String? message;
  String filter = '';
  final selected = <String>{};
  bool get active =>
      mounted &&
      widget.c.activeProjectId == widget.project &&
      widget.c.sessions.lookup(widget.host) == widget.target;
  Future<Json> call(String op, Json fields) async {
    if (!active) throw const FormatException();
    final r = await widget.target.api.request('agent/factory', body: {
      'project': widget.project,
      'epoch': widget.target.epoch,
      'op': 'github$op',
      ...fields
    });
    if (!active) throw const FormatException();
    return r;
  }

  Future<void> perform(String op, [Json fields = const {}]) async {
    if (busy || !active) return;
    setState(() {
      busy = true;
      message = null;
      plan = null;
      result = null;
      push = false;
      buildOk = false;
    });
    try {
      final r = await call(op, fields);
      if (op == 'Unlink') {
        if (r['revoked'] != true) throw const FormatException();
        link = null;
        message = 'تم إلغاء رموز التثبيت على السيرفر.';
        return;
      }
      if (r['project'] != widget.project ||
          (op != 'Status' &&
              op != 'Send' &&
              r['epoch'] != widget.target.epoch) ||
          !RegExp(r'^[a-f0-9]{40}$').hasMatch(r['base'] as String))
        throw const FormatException();
      if (op == 'Link') {
        List<Json>.from(r['tasks']);
        List<String>.from(r['requests']);
        List<String>.from(r['permissions']);
        selected.clear();
        link = r;
        return;
      }
      if (['account', 'repoId', 'repo', 'branch', 'base']
              .any((k) => r[k] != link?[k]) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(r['request'] as String))
        throw const FormatException();
      if (op == 'Preview') {
        final isPush = fields['action'] == 'push';
        if (r['action'] != fields['action'] ||
            !listEquals([
              if (r['id'] is List) ...r['id'] else r['id']
            ], [
              if (fields['id'] is List) ...fields['id'] else fields['id']
            ]) ||
            (isPush &&
                ((r['diff'] as String).isEmpty ||
                    (r['push'] as String).length != 64)) ||
            ((!isPush || r['auto'] == true) &&
                (r['build'] as String).length != 64))
          throw const FormatException();
        plan = r;
      } else {
        if (r['request'] != fields['request']) throw const FormatException();
        result = r;
      }
    } catch (_) {
      if (!mounted) return;
      if (op == 'Link' || op == 'Unlink') link = null;
      message = op == 'Send'
          ? 'النتيجة غير محسومة. أعد الربط لمتابعة الطلب دون تكراره.'
          : op == 'Unlink'
              ? 'تعذر تأكيد الإلغاء. راجع صلاحيات التثبيت في GitHub.'
              : 'تعذر التحقق. راجع صلاحيات التثبيت والفرع والإصدار ثم أعد الربط.';
    } finally {
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  Future<void> download(Json r) async {
    if (busy || !active) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      message = await verifiedDownload(
          r, (fields) => call('Download', fields), () => active,
          owner: widget.c.owner);
    } on FileSystemException {
      message = 'تعذر تنظيف الملف المؤقت.';
    } finally {
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = link, p = plan, r = result;
    Widget button(String title, VoidCallback onTap) =>
        OutlinedButton(onPressed: busy ? null : onTap, child: Text(title));
    const states = {
      'rejected': 'رفض GitHub الطلب. راجع الصلاحيات أو حدود الاستخدام.',
      'uncertain': 'النتيجة غير محسومة. لن يتكرر الإرسال تلقائيًا.',
      'committed': 'تم تسجيل التغيير',
      'waiting': 'بانتظار نتيجة التشغيل',
      'failed': 'فشل التشغيل',
      'success': 'نجح التشغيل'
    };
    return Column(children: [
      const Divider(),
      AccountPanel(call),
      const Text('يتطلب تثبيت GitHub App مخصصًا لمستودع واحد على السيرفر.'),
      button('ربط تثبيت GitHub App', () => perform('Link')),
      if (busy) const LinearProgressIndicator(),
      if (message != null) SelectableText(message!),
      if (l != null) ...[
        SelectableText(
            '${l["repo"]} · ${l["account"]}\n${l["branch"]} · ${l["base"]}\n${l["permissions"].join(" · ")}',
            textDirection: TextDirection.ltr),
        button('فصل وإلغاء رموز هذا التثبيت', () => perform('Unlink')),
        if ((l['tasks'] as List).isNotEmpty)
          TextField(
              enabled: !busy,
              decoration:
                  const InputDecoration(labelText: 'بحث في الملفات المعتمدة'),
              onChanged: (v) => setState(() {
                    filter = v;
                    plan = null;
                  })),
        for (final t in List<Json>.from(l['tasks']))
          if (t['path'].toString().contains(filter) &&
              l['permissions'].contains('contents'))
            button(
                'معاينة رفع ${t["path"]}',
                () => perform('Preview', {
                      'action': 'push',
                      'id': t['id'],
                      'receipt': t['receipt']
                    })),
        if (l['tasks'].length > 1 && l['permissions'].contains('contents')) ...[
          for (final t in List<Json>.from(l['tasks']))
            CheckboxListTile(
                title: Text('ضم ${t["path"]}'),
                value: selected.contains(t['id']),
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                          plan = null;
                          if (v == true) {
                            selected.add(t['id']);
                          } else {
                            selected.remove(t['id']);
                          }
                        })),
          if (selected.length >= 2 && selected.length <= 12)
            button(
                'مراجعة الملفات المحددة',
                () => perform('Preview', {
                      'action': 'push',
                      'id': selected.toList(),
                      'receipt': [
                        for (final id in selected)
                          List<Json>.from(l['tasks'])
                              .firstWhere((t) => t['id'] == id)['receipt']
                      ]
                    }))
        ],
        if (l['permissions'].contains('actions'))
          button(
              'معاينة تشغيل يدوي للإصدار المثبت فقط',
              () => perform(
                  'Preview', {'action': 'dispatch', 'id': '', 'receipt': ''})),
        for (final key in List<String>.from(l['requests']))
          button(
              'استعادة الطلب $key', () => perform('Status', {'request': key})),
      ],
      if (p != null) ...[
        SelectableText('طلب ${p["request"]}\n${p["diff"]}',
            textDirection: TextDirection.ltr),
        const Text(
            'تمت مطابقة الفرع والإيصال. لا حذف. لم تُشغّل اختبارات المشروع هنا.'),
        for (final check in p['checks'])
          Text(
              '${check["check"]} · ${check["ok"] == true ? "نجح" : "غير مؤكد"}'),
        if (p['push'] != '')
          CheckboxListTile(
              title: const Text('أوافق على رفع التغيير'),
              value: push,
              onChanged: (v) => setState(() => push = v!)),
        if (p['build'] != '')
          CheckboxListTile(
              title: Text(p['auto'] == true
                  ? 'أوافق على البناء التلقائي'
                  : 'أوافق على التشغيل اليدوي للإصدار المثبت'),
              value: buildOk,
              onChanged: (v) => setState(() => buildOk = v!)),
        FilledButton(
            onPressed:
                (p['push'] == '' || push) && (p['build'] == '' || buildOk)
                    ? () => perform('Send', {
                          for (final k in ['request', 'push', 'build']) k: p[k]
                        })
                    : null,
            child: const Text('إرسال الطلب'))
      ],
      if (r != null) ...[
        SelectableText(
            '${states[r["state"]] ?? "حالة غير معروفة"}\n${r["request"]}\n${r["sha"]}\nRun ${r["run"] ?? "—"} · Job ${r["job"] ?? "—"}'),
        for (final step in r['steps'] ?? [])
          Text('${step["name"]} · ${step["ok"] ? "نجح" : "لم ينجح بعد"}'),
        button(
            'متابعة الطلب', () => perform('Status', {'request': r['request']})),
        if (r['state'] == 'success')
          button('تنزيل IPA متحقق منه', () => download(r))
      ]
    ]);
  }
}
