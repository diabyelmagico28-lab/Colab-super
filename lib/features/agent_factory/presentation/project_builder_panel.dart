import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../../../core/storage/team_store.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'project_verifier_panel.dart';

/// Explicit approval to generate a source snapshot, not to run/publish/build it.
class ProjectBuilderPanel extends StatefulWidget {
  const ProjectBuilderPanel(this.sessions, this.host, this.project, this.plan,
      {super.key, this.teamDirectory});
  final Future<Directory> Function()? teamDirectory;
  final RuntimeSessions sessions;
  final String host, project;
  final Json plan;

  @override
  State<ProjectBuilderPanel> createState() => _ProjectBuilderPanelState();
}

class _ProjectBuilderPanelState extends State<ProjectBuilderPanel> {
  final name = TextEditingController(text: 'my_app');
  late final Object? target;

  @override
  void initState() {
    super.initState();
    target = widget.sessions.lookup(widget.host);
  }

  Json? job;
  String? id, notice;
  bool busy = false;
  Timer? timer;
  int generation = 0;
  static const states = {
    'generating': 'جارٍ توليد ملفات Dart',
    'source_ready': 'تم إنشاء ملفات المصدر (لم يتم اختبارها)',
    'failed': 'فشل التوليد؛ لم يُنتج مشروع معتمد',
    'interrupted': 'انقطع التوليد؛ لم تُعَد المهمة تلقائيًا',
    'cancelled': 'تم إلغاء التوليد',
  };

  bool active() =>
      mounted &&
      widget.sessions.lookup(widget.host) == target &&
      target != null &&
      widget.sessions.lookup(widget.host)?.epoch == widget.plan["epoch"];

  String? keyForName() {
    final v = name.text.trim();
    if (!RegExp(r'^[a-z][a-z0-9_]{2,35}$').hasMatch(v)) return null;
    return sha256
        .convert(utf8.encode(jsonEncode([
          widget.project,
          widget.host,
          widget.plan['id'],
          widget.plan['revision'],
          v,
          widget.sessions.lookup(widget.host)?.epoch,
        ])))
        .toString()
        .substring(0, 32);
  }

  @override
  void dispose() {
    generation++;
    timer?.cancel();
    name.dispose();
    super.dispose();
  }

  Future<void> request(String op, {String? key, bool share = false}) async {
    if (!active() || busy) return;
    final connection = widget.sessions.lookup(widget.host)!;
    final selected = key ?? id;
    if (selected == null) return;
    timer?.cancel();
    final g = ++generation;
    setState(() {
      busy = true;
      notice = null;
      if (id != selected) job = null;
      id = selected;
    });
    try {
      final r = await connection.api.request('agent/project-builder', body: {
        'op': op,
        'project': widget.project,
        'epoch': connection.epoch,
        'id': selected,
        if (op == 'start') ...{
          'plan': widget.plan['id'],
          'planRevision': widget.plan['revision'],
          'name': name.text.trim(),
        },
        if (op == 'cancel' || op == 'artifact' || op == 'retry')
          'revision': job?['revision'],
      });
      if (!active() || g != generation) return;
      if (r['id'] != selected ||
          r['project'] != widget.project ||
          r['epoch'] != connection.epoch ||
          r['revision'] is! int ||
          r['verified'] != false ||
          r['published'] != false ||
          r['built'] != false) {
        throw const FormatException();
      }
      if (op == 'artifact') {
        final previous = job;
        if (previous == null ||
            r['revision'] != previous['revision'] ||
            r['size'] != previous['size'] ||
            r['sha256'] != previous['sha256'] ||
            r['bytes'] is! String ||
            (r['bytes'] as String).length > 86000)
          throw const FormatException();
        final bytes = base64Decode(r['bytes']);
        if (bytes.isEmpty ||
            bytes.length > 64000 ||
            bytes.length != r['size'] ||
            sha256.convert(bytes).toString() != r['sha256'])
          throw const FormatException();
        if (share) {
          final root = await (widget.teamDirectory?.call() ??
              getApplicationSupportDirectory());
          if (!active() || g != generation) return;
          final store = TeamStore(root, widget.sessions.owner);
          final teams = (await store.list()).where((team) =>
              team.kind == TeamKind.app && !team.invited &&
              team.members.contains(store.profile.number)).toList();
          if (!active() || g != generation) return;
          if (teams.isEmpty) {
            notice = 'أنشئ أو اقبل مشروع فريق للتطبيق أولًا.';
            return;
          }
          final selectedTeam = await showDialog<TeamView>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('مشاركة ملفات المصدر ZIP'),
                scrollable: true,
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('شارك نسخة المصدر فقط بعد مراجعتها. لا تشارك بيانات خاصة أو مفاتيح. الأعضاء يستطيعون حفظ نسخة مستقلة.'),
                  for (final team in teams)
                    ListTile(
                      title: Text(team.name),
                      subtitle: Text('الأعضاء: ${team.members.join("، ")}'),
                      onTap: () => Navigator.pop(c, team),
                    ),
                ]),
                actions: [TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('إلغاء'))],
              ));
          if (!active() || g != generation || selectedTeam == null) return;
          await store.publishSource(selectedTeam, '${name.text.trim()}.zip',
              bytes, r['sha256'] as String);
          if (active() && g == generation) {
            notice = 'تم حفظ نسخة المصدر للفريق المحدد. لم تُرفع إلى الإنترنت.';
          }
          return;
        }
        final dir = await widget.sessions.owner.documents();
        if (!active() || g != generation) return;
        final temp = await dir.createTemp('verified-source-');
        try {
          final part =
              await File('${temp.path}/source.part').writeAsBytes(bytes);
          if (!active() || g != generation) return;
          final destination =
              File('${dir.path}/ColabSuper-source-$selected.zip');
          if (await destination.exists()) {
            if (sha256.convert(await destination.readAsBytes()).toString() !=
                r['sha256']) {
              throw const FormatException();
            }
          } else {
            await part.rename(destination.path);
          }
          notice =
              'تم حفظ مصدر المشروع والتحقق من SHA256: ColabSuper-source-$selected.zip. لم يتم البناء.';
        } finally {
          await temp.delete(recursive: true);
        }
      } else {
        if (!states.containsKey(r['status']) ||
            r['plan'] != widget.plan['id'] ||
            r['planRevision'] != widget.plan['revision'] ||
            r['name'] != name.text.trim()) {
          throw const FormatException();
        }
        if (r['status'] == 'source_ready') {
          final files = r['files'];
          if (files is! Map ||
              files.length != 4 ||
              !const {
                'pubspec.yaml',
                'lib/main.dart',
                'test/app_test.dart',
                'README.md'
              }.containsAll(files.keys) ||
              files.values.any((x) =>
                  x is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(x)) ||
              r['size'] is! int ||
              (r['size'] as int) <= 0 ||
              (r['size'] as int) > 64000 ||
              r['sha256'] is! String ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(r['sha256']))
            throw const FormatException();
        }
        job = r;
        if (r['status'] == 'generating') {
          timer = Timer(const Duration(seconds: 2), () => request('status'));
        }
      }
    } catch (_) {
      if (active() && g == generation) {
        notice = 'تعذر تأكيد حالة المصدر. افحص نفس المعرف قبل تكرار العملية.';
      }
    } finally {
      if (active() && g == generation) setState(() => busy = false);
    }
  }

  Future<void> start() async {
    final key = keyForName();
    if (key == null) {
      setState(() => notice = 'اكتب اسم حزمة إنجليزيًا يبدأ بحرف صغير.');
      return;
    }
    final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('تأكيد توليد المصدر'),
                content: const Text(
                    'ينشئ النموذج ملفات مشروع Flutter معزولة. لا ينفذها على السيرفر، ولا يرفعها أو يبنيها.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('رجوع')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('توليد المصدر')),
                ]));
    if (yes == true && active()) {
      final retry = job != null &&
          id == key &&
          const {'failed', 'interrupted', 'cancelled'}.contains(job!['status']);
      await request(retry ? 'retry' : 'start', key: key);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('توليد مشروع Flutter معزول'),
        scrollable: true,
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                  'المواصفات معتمدة. التوليد خطوة منفصلة؛ الاختبار وGitHub والبناء لاحقًا.'),
              TextField(
                  controller: name,
                  onChanged: (_) => setState(() {
                        job = null;
                        id = null;
                        notice = null;
                      }),
                  enabled: !busy &&
                      job?['status'] != 'generating' &&
                      job?['status'] != 'source_ready',
                  decoration: const InputDecoration(
                      labelText: 'اسم الحزمة', hintText: 'my_app')),
              if (busy) const LinearProgressIndicator(),
              if (job != null) ...[
                Text(states[job!['status']]!),
                if (job!['reason'] != null) Text('الحالة: ${job!['reason']}'),
                if (job!['status'] == 'source_ready') ...[
                  for (final file in (job!['files'] as Map).keys)
                    Text(file.toString()),
                  SelectableText('SHA256: ${job!['sha256']}'),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => showDialog<void>(
                              context: context,
                              builder: (_) => ProjectVerifierPanel(
                                  widget.sessions,
                                  widget.host,
                                  widget.project,
                                  job!),
                            ),
                    child: const Text('تجهيز الاختبار المستقل'),
                  ),
                  FilledButton(
                      onPressed: busy ? null : () => request('artifact'),
                      child: const Text('حفظ ملفات المصدر ZIP')),
                  OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => request('artifact', share: true),
                      child: const Text('مشاركة مصدر ZIP مع فريق')),
                ],
              ],
              if (notice != null) Text(notice!),
              if (job?['status'] != 'generating' &&
                  job?['status'] != 'source_ready')
                FilledButton(
                    onPressed: busy ? null : start,
                    child: const Text('بدء التوليد')),
              TextButton(
                  onPressed: busy
                      ? null
                      : () {
                          final key = keyForName();
                          if (key != null) request('status', key: key);
                        },
                  child: const Text('استعادة حالة المشروع')),
              if (job?['status'] == 'generating')
                TextButton(
                    onPressed: busy ? null : () => request('cancel'),
                    child: const Text('إلغاء التوليد')),
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'))
        ],
      );
}
