import 'dart:io';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';

class ProjectReview extends StatefulWidget {
  const ProjectReview(this.sessions, this.project, {super.key});
  final RuntimeSessions sessions;
  final String project;
  @override
  State<ProjectReview> createState() => _ProjectReviewState();
}

class _ProjectReviewState extends State<ProjectReview> {
  final query = TextEditingController();
  String? notice;
  String? reviewedHost;
  Object? reviewedTarget;

  @override
  void didUpdateWidget(ProjectReview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project != widget.project ||
        (reviewedHost != null &&
            widget.sessions.lookup(reviewedHost!) != reviewedTarget)) {
      notice = null;
      reviewedHost = null;
      reviewedTarget = null;
      query.clear();
      generation++;
      waiting = false;
    }
  }

  bool waiting = false;
  int generation = 0;

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> inspect(String host) async {
    final target = widget.sessions.lookup(host);
    if (waiting || target == null) return;
    final request = ++generation;
    setState(() {
      reviewedHost = host;
      reviewedTarget = target;
      waiting = true;
      notice = null;
    });
    String result;
    try {
      final data = await target.api.request('agent/review', body: {
        'project': widget.project,
        'mode': 'review',
        'action': 'index',
        'query': query.text.trim(),
        'epoch': target.epoch
      }).timeout(const Duration(seconds: 15));
      if (data['project'] != widget.project ||
          data['mode'] != 'review' ||
          !RegExp(r'^[\p{L}\p{N}_./-]{1,120}$', unicode: true)
              .hasMatch(data['branch'] as String) ||
          !RegExp(r'^[a-f0-9]{40}$').hasMatch(data['commit'] as String) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(data['receipt'] as String)) {
        throw const FormatException();
      }
      final sources = List<String>.from(data['sources'] as List);
      final tests = List<String>.from(data['tests'] as List);
      final count = data['matches'] as int;
      final total = data['total'] as int;
      final testCount = data['testCount'] as int;
      final validPath = RegExp(r'^[\p{L}\p{N}_./ +@-]{1,240}$', unicode: true);
      if ([...sources, ...tests].any((path) =>
              !validPath.hasMatch(path) ||
              path
                  .split('/')
                  .any((part) => part.isEmpty || part.startsWith('.'))) ||
          count > total ||
          count < 0 ||
          testCount < 0 ||
          testCount > count ||
          tests.length != testCount.clamp(0, 12) ||
          sources.length != (count - testCount).clamp(0, 20)) {
        throw const FormatException();
      }
      final output = StringBuffer()
        ..writeln(
            '$host · ${data["branch"]} · ${(data["commit"] as String).substring(0, 12)}')
        ..writeln('المطابق $count من $total ملفًا • منها $testCount اختبارات');
      if (count == 0) {
        output.write('لا توجد مسارات مطابقة. جرّب كلمة أخرى.');
      } else {
        output.writeln('خطة مراجعة مقترحة من أسماء الملفات');
        if (sources.isNotEmpty)
          output.writeln(
              '١. راجع نقطة البداية ${sources.first} والملفات المرتبطة أدناه.');
        output.writeln(tests.isEmpty
            ? 'تحقق من وجود اختبارات مرتبطة قبل أي تعديل.'
            : 'راجع حالات الاختبار في ${tests.first} ثم اختبر الحالات الحدّية.');
        for (final path in [...sources, ...tests]) {
          output.writeln(path);
        }
        if (count > sources.length + tests.length)
          output.writeln('تم عرض جزء من النتائج. ضيّق البحث لعرض الباقي.');
      }
      output.write(
          '\nمرجع الفحص ${(data["receipt"] as String).substring(0, 12)}');
      result = output.toString();
    } on HttpException catch (e) {
      result = switch (e.message) {
        'HTTP 403' => 'المشروع غير مصرح به على هذا السيرفر.',
        'HTTP 409' => 'تغيّر الفرع أو الجلسة. تحقق من النسخة المثبتة.',
        'HTTP 503' => 'المستودع غير مهيأ للمراجعة على السيرفر.',
        'HTTP 429' => 'فحص آخر قيد التشغيل.',
        'HTTP 400' => 'استخدم كلمة من اسم الملف فقط.',
        _ => 'تعذّر فحص المشروع. تحقق من السيرفر والصلاحيات.'
      };
    } catch (_) {
      result = 'تعذّر إكمال المراجعة. تحقق من الاتصال وبيانات السيرفر.';
    }
    if (!mounted || request != generation) return;
    setState(() {
      waiting = false;
      notice = widget.sessions.lookup(host) == target
          ? result
          : 'تغيّر الاتصال. أعد الفحص.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final hosts = widget.sessions.hosts.toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('فهرس المشروع', style: Theme.of(context).textTheme.titleMedium),
      const Text(
          'قراءة أسماء الملفات من نسخة Git المثبّتة فقط. لا تعديل ولا إرسال لنموذج.'),
      if (hosts.isEmpty) const Text('اربط سيرفرًا موثوقًا لفحص المشروع.'),
      if (hosts.isNotEmpty) ...[
        TextField(
            controller: query,
            enabled: !waiting,
            maxLength: 80,
            onChanged: (_) => setState(() => notice = null),
            decoration: const InputDecoration(
                labelText: 'جزء من اسم الملف • اختياري', hintText: 'chat')),
        for (final h in hosts)
          OutlinedButton.icon(
              onPressed: waiting ? null : () => inspect(h),
              icon: const Icon(Icons.folder_open),
              label: Text('فحص على $h')),
        if (waiting) const LinearProgressIndicator(),
        if (notice != null) SelectableText(notice!),
      ]
    ]);
  }
}
