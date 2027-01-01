import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'agent_tasks.dart' show newTaskId;
import 'project_builder_panel.dart';
import 'factory_flow_panel.dart';

/// A project-specific planning workspace. A reviewed specification is not
/// permission to run tools, publish code or start a build.
class ApplicationPlanPanel extends StatefulWidget {
  const ApplicationPlanPanel(
    this.sessions,
    this.project, {
    super.key,
    this.note,
  });
  final RuntimeSessions sessions;
  final String project;
  final String? note;
  @override
  State<ApplicationPlanPanel> createState() => _ApplicationPlanPanelState();
}

class _ApplicationPlanPanelState extends State<ApplicationPlanPanel> {
  final idea = TextEditingController(), answer = TextEditingController();
  final memoryQuery = TextEditingController();
  String? host, selectedId, error;
  Object? target;
  Json? plan, memory;
  List<Json> recent = [];
  bool busy = false;
  int generation = 0;
  static const stages = {
    'spec': 'المواصفات',
    'design': 'التصميم',
    'implement': 'التطوير',
    'verify': 'الاختبارات',
    'publish': 'GitHub',
    'build': 'البناء',
    'retrieve': 'استلام الملفات',
  };
  static const states = {
    'planning': 'جارٍ تحليل الفكرة بالنموذج المحلي',
    'needs_clarification': 'محتاج توضيح من صاحب المشروع',
    'review': 'بانتظار مراجعة المواصفات',
    'review_required': 'انتهت الموافقة أو تغيرت الجلسة',
    'approved': 'المواصفات معتمدة؛ التنفيذ لم يبدأ',
    'paused': 'الخطة متوقفة مؤقتًا',
    'cancelled': 'أُلغيت الخطة',
    'interrupted': 'انقطع التخطيط. لم يُعَد تلقائيًا',
    'failed': 'فشل التخطيط؛ راجع النموذج أو المدخلات',
  };
  bool validId(Object? value) =>
      value is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(value);
  bool validHash(Object? value) =>
      value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

  @override
  void initState() {
    super.initState();
    idea.text = widget.note ?? '';
  }

  void reset() {
    generation++;
    busy = false;
    plan = null;
    memory = null;
    memoryQuery.clear();
    recent = [];
    selectedId = null;
    error = null;
    answer.clear();
  }

  @override
  void didUpdateWidget(covariant ApplicationPlanPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project != widget.project ||
        (host != null && widget.sessions.lookup(host!) != target)) {
      reset();
      host = null;
      target = null;
      idea.text = widget.note ?? '';
    }
  }

  @override
  void dispose() {
    generation++;
    idea.dispose();
    answer.dispose();
    memoryQuery.dispose();
    super.dispose();
  }

  List<String> texts(Object? value, int max, {int min = 0}) {
    if (value is! List ||
        value.length < min ||
        value.length > max ||
        value.any((v) => v is! String || v.trim().isEmpty || v.length > 400)) {
      throw const FormatException();
    }
    return List<String>.from(value);
  }

  Json validate(Json r, String id) {
    if (r['id'] != id ||
        !validId(id) ||
        r['revision'] is! int ||
        (r['revision'] as int) < 1 ||
        !states.containsKey(r['status']) ||
        r['executionEnabled'] != false ||
        r['externalApproval'] != false ||
        r['idea'] is! String ||
        (r['idea'] as String).length > 3200 ||
        r['steps'] is! List ||
        (r['steps'] as List).length != stages.length) {
      throw const FormatException();
    }
    final rows = List<Json>.from(r['steps'] as List);
    final ids = stages.keys.toList();
    final accepted = r['status'] == 'approved' || r['status'] == 'paused';
    for (var i = 0; i < ids.length; i++) {
      final row = rows[i];
      final deps = row['dependsOn'];
      final expected = accepted
          ? (i == 0
              ? 'accepted'
              : i == 1
                  ? 'ready'
                  : 'pending')
          : 'pending';
      if (row['id'] != ids[i] ||
          deps is! List ||
          (i == 0
              ? deps.isNotEmpty
              : deps.length != 1 || deps.first != ids[i - 1]) ||
          row['status'] != expected) throw const FormatException();
    }
    final proposal = r['proposal'];
    if (proposal != null) {
      if (proposal is! Map ||
          proposal['title'] is! String ||
          (proposal['title'] as String).length > 160)
        throw const FormatException();
      final requirements = texts(proposal['requirements'], 8, min: 1);
      final criteria = texts(proposal['acceptance'], 8, min: 1);
      if (criteria.length < requirements.length ||
          criteria.any((c) {
            final parts = c.split(' => ');
            return parts.length != 2 ||
                parts.any((part) => part.trim().length < 4);
          })) throw const FormatException();
      final questions = texts(proposal['questions'], 4);
      if (r['status'] == 'review' &&
          (questions.isNotEmpty || !validHash(r['approval']))) {
        throw const FormatException();
      }
      if (r['status'] == 'needs_clarification' && questions.isEmpty) {
        throw const FormatException();
      }
    } else if (const {
      'review',
      'needs_clarification',
      'approved',
      'paused',
    }.contains(r['status'])) {
      throw const FormatException();
    }
    if (r['status'] != 'review' && r['approval'] != null)
      throw const FormatException();
    final summary = r['memory'];
    if (summary != null) {
      if (summary is! Map ||
          summary['sources'] is! int ||
          summary['decisions'] is! int ||
          (summary['sources'] as int) < 0 ||
          (summary['sources'] as int) > 5 ||
          (summary['decisions'] as int) < 0 ||
          (summary['decisions'] as int) > 5 ||
          summary['truncated'] is! bool) {
        throw const FormatException();
      }
    }
    if (r['memoryStatus'] != null &&
        !const {'recorded', 'redaction_skipped'}.contains(r['memoryStatus'])) {
      throw const FormatException();
    }
    return r;
  }

  Json validateMemory(Json r) {
    final commit = r['commit'];
    if (commit != null &&
        (commit is! String || !RegExp(r'^[0-9a-f]{40}$').hasMatch(commit))) {
      throw const FormatException();
    }
    if (r['scanned'] is! int ||
        (r['scanned'] as int) < 0 ||
        (r['scanned'] as int) > 48 ||
        r['skipped'] is! int ||
        (r['skipped'] as int) < 0 ||
        (r['skipped'] as int) > 48 ||
        r['truncated'] is! bool ||
        r['bytes'] is! int ||
        (r['bytes'] as int) < 0 ||
        (r['bytes'] as int) > 4200 ||
        r['hits'] is! List ||
        (r['hits'] as List).length > 5 ||
        r['decisions'] is! List ||
        (r['decisions'] as List).length > 5 ||
        (r['reason'] != null && r['reason'] != 'new_project_no_repository')) {
      throw const FormatException();
    }
    final hits = List<Json>.from(r['hits'] as List);
    for (final hit in hits) {
      if (hit['path'] is! String ||
          (hit['path'] as String).length > 240 ||
          !validHash(hit['sha256']) ||
          hit['line'] is! int ||
          (hit['line'] as int) < 1 ||
          hit['excerpt'] is! String ||
          (hit['excerpt'] as String).length > 520 ||
          hit['score'] is! int ||
          hit['symbols'] is! List ||
          (hit['symbols'] as List).length > 3) {
        throw const FormatException();
      }
      for (final symbol in List<Json>.from(hit['symbols'] as List)) {
        if (symbol['name'] is! String ||
            (symbol['name'] as String).length > 80 ||
            symbol['line'] is! int ||
            (symbol['line'] as int) < 1) {
          throw const FormatException();
        }
      }
      texts(hit['dependencies'], 6);
    }
    for (final decision in List<Json>.from(r['decisions'] as List)) {
      if (!validId(decision['id']) ||
          decision['updated'] is! int ||
          decision['title'] is! String ||
          (decision['title'] as String).length > 160 ||
          decision['source'] != 'owner_approved_spec' ||
          decision['authorization'] != false ||
          decision['score'] is! int) {
        throw const FormatException();
      }
      texts(decision['requirements'], 4, min: 1);
    }
    if (commit == null && hits.isNotEmpty) throw const FormatException();
    return r;
  }

  Future<void> run(String op, [Json fields = const {}]) async {
    final h = host;
    if (busy || h == null) return;
    final t = widget.sessions.lookup(h);
    if (t == null || t != target) {
      setState(() {
        reset();
        host = null;
        target = null;
      });
      return;
    }
    final current = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final r = await t.api.request(
        'agent/application-plan',
        body: {
          'project': widget.project,
          'epoch': t.epoch,
          'op': op,
          ...fields,
        },
      );
      if (!mounted ||
          current != generation ||
          host != h ||
          widget.sessions.lookup(h) != t) return;
      if (r['project'] != widget.project || r['epoch'] != t.epoch) {
        throw const FormatException();
      }
      if (op == 'list') {
        final rows = List<Json>.from(r['plans'] as List);
        if (rows.length > 20 ||
            rows.any(
              (p) =>
                  !validId(p['id']) ||
                  !states.containsKey(p['status']) ||
                  p['revision'] is! int,
            )) {
          throw const FormatException();
        }
        recent = rows;
      } else if (op == 'memory') {
        memory = validateMemory(r);
      } else {
        final id = fields['id'];
        if (id is! String) throw const FormatException();
        plan = validate(r, id);
        selectedId = id;
      }
    } catch (_) {
      if (mounted && generation == current) {
        // Keep selected identity for status recovery; discard stale approval.
        if (op == 'memory') {
          memory = null;
          error = 'تعذّر قراءة ذاكرة المشروع. تحقق من السيرفر والنسخة المثبتة.';
        } else {
          plan = null;
          error =
              'تعذّر تأكيد الطلب. تحقق من نفس معرّف الخطة قبل إعادة المحاولة.';
        }
      }
    } finally {
      if (mounted && current == generation) setState(() => busy = false);
    }
  }

  void selectHost(String h) {
    setState(() {
      reset();
      host = h;
      target = widget.sessions.lookup(h);
    });
    run('list');
  }

  void create() {
    if (host == null || busy || selectedId != null || idea.text.trim().isEmpty)
      return;
    selectedId = newTaskId();
    run('create', {'id': selectedId, 'idea': idea.text.trim()});
  }

  void transition(String op, [Json more = const {}]) {
    final p = plan;
    if (p == null) return;
    run(op, {'id': p['id'], 'revision': p['revision'], ...more});
  }

  @override
  Widget build(BuildContext context) {
    final p = plan;
    final state = p?['status'];
    final spec = p?['proposal'] as Map?;
    return ExpansionTile(
      title: const Text('مصنع من الفكرة · خطة المشروع'),
      children: [
        const Text(
          'اختيار السيرفر الخاص الموثوق. التخطيط محلي فقط؛ راجع المواصفات '
          'قبل اعتمادها. إعداد COLAB_AGENT_ACCESS=write ومعرّف المشروع على السيرفر مطلوب.',
        ),
        SelectableText('المشروع: ${widget.project}'),
        Wrap(
          children: [
            for (final h in widget.sessions.hosts)
              ChoiceChip(
                label: Text('خطة $h'),
                selected: h == host,
                onSelected: busy ? null : (_) => selectHost(h),
              ),
          ],
        ),
        if (host != null) ...[
          TextField(
            controller: memoryQuery,
            enabled: !busy,
            maxLines: 1,
            decoration: const InputDecoration(
              labelText: 'بحث في ذاكرة المشروع',
            ),
          ),
          OutlinedButton(
            onPressed: busy
                ? null
                : () {
                    final q = memoryQuery.text.trim().isEmpty
                        ? idea.text.trim()
                        : memoryQuery.text.trim();
                    if (q.isNotEmpty) run('memory', {'query': q});
                  },
            child: const Text('اعرض ذاكرة المشروع'),
          ),
          if (memory != null) ...[
            Text(
              'الذاكرة: ${memory!["scanned"]} ملفًا مفحوصًا · ${memory!["bytes"]} بايت',
            ),
            if (memory!['commit'] != null)
              SelectableText('النسخة: ${memory!["commit"]}'),
            if (memory!['reason'] == 'new_project_no_repository')
              const Text(
                'لا يوجد مستودع مثبت بعد؛ تُعرض القرارات المحفوظة فقط.',
              ),
            if (memory!['truncated'] == true)
              const Text('النتائج محدودة بميزانية السياق، وليست فحصًا شاملًا.'),
            for (final hit in List<Json>.from(memory!['hits'] as List))
              ExpansionTile(
                title: Text('${hit["path"]}:${hit["line"]}'),
                subtitle: Text(
                  'الرموز: ${List<Json>.from(hit["symbols"] as List).map((s) => s["name"]).join(", ")}',
                ),
                children: [
                  SelectableText(hit['excerpt'] as String),
                  Text(
                    'الاعتماديات: ${(hit["dependencies"] as List).join(", ")}',
                  ),
                ],
              ),
            for (final decision in List<Json>.from(
              memory!['decisions'] as List,
            ))
              ExpansionTile(
                title: Text('قرار سابق: ${decision["title"]}'),
                children: [
                  for (final req in decision['requirements'] as List)
                    Text('• $req'),
                ],
              ),
            const Text('الذاكرة مرجع فقط؛ لا تمنح صلاحيات تنفيذ أو رفع.'),
          ],
          if (selectedId == null) ...[
            TextField(
              controller: idea,
              enabled: !busy,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'فكرة التطبيق ومواصفاته',
              ),
            ),
            if (widget.note != null)
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() => idea.text = widget.note!),
                child: const Text('استخدم آخر رسالة من Super'),
              ),
            FilledButton(
              onPressed: busy ? null : create,
              child: const Text('خطّط بالفهم المحلي'),
            ),
          ],
          if (selectedId != null) ...[
            SelectableText('معرّف الخطة: $selectedId'),
            OutlinedButton(
              onPressed: busy ? null : () => run('status', {'id': selectedId}),
              child: const Text('تحديث حالة الخطة'),
            ),
          ],
          if (p != null) ...[
            Text(states[state]!),
            if (p['model'] is String) Text('النموذج: ${p["model"]}'),
            if (p['memory'] is Map)
              Text(
                'مراجع مختارة: ${p["memory"]["sources"]} ملفات، ${p["memory"]["decisions"]} قرارات',
              ),
            if (p['memoryStatus'] == 'redaction_skipped')
              const Text('لم تُحفظ المواصفات في الذاكرة بسبب فحص الخصوصية.'),
            if (spec != null) ...[
              Text(
                spec['title'] as String,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const Text('المتطلبات'),
              for (final line in spec['requirements'] as List) Text('• $line'),
              const Text('معايير القبول القابلة للاختبار'),
              for (final line in spec['acceptance'] as List) Text('• $line'),
              if ((spec['questions'] as List).isNotEmpty)
                const Text('أسئلة للتوضيح'),
              for (final line in spec['questions'] as List) Text('• $line'),
            ],
            if (const {
              'needs_clarification',
              'failed',
              'interrupted',
              'review',
              'review_required',
            }.contains(state)) ...[
              TextField(
                controller: answer,
                enabled: !busy,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'إجابة أو تعديل المواصفات',
                ),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () {
                        if (answer.text.trim().isNotEmpty) {
                          transition('revise', {'answer': answer.text.trim()});
                          answer.clear();
                        }
                      },
                child: const Text('راجع الخطة من جديد'),
              ),
            ],
            if (state == 'review_required' &&
                spec != null &&
                (spec['questions'] as List).isEmpty)
              TextButton(
                onPressed: busy ? null : () => transition('review'),
                child: const Text('جدّد مراجعة المواصفات'),
              ),
            if (state == 'review')
              FilledButton(
                onPressed: busy
                    ? null
                    : () => transition('approve', {'approval': p['approval']}),
                child: const Text('أوافق على المواصفات فقط'),
              ),
            if (state == 'approved' && host != null)
              FilledButton(
                onPressed: busy ? null : () => showDialog<void>(
                  context: context,
                  builder: (_) => ProjectBuilderPanel(widget.sessions, host!, widget.project, p),
                ),
                child: const Text('توليد مشروع Flutter معزول'),
              ),
            if (state == 'approved' && host != null)
              FilledButton(
                onPressed: busy ? null : () => showDialog<void>(
                  context: context,
                  builder: (_) => FactoryFlowPanel(widget.sessions, host!, widget.project, p),
                ),
                child: const Text('نفّذ مصنع التطبيقات التلقائي'),
              ),
            if (state == 'approved')
              TextButton(
                onPressed: busy ? null : () => transition('pause'),
                child: const Text('إيقاف مؤقت'),
              ),
            if (state == 'paused')
              TextButton(
                onPressed: busy ? null : () => transition('resume'),
                child: const Text('استئناف الخطة'),
              ),
            if (state != 'cancelled')
              TextButton(
                onPressed: busy ? null : () => transition('cancel'),
                child: const Text('إلغاء الخطة'),
              ),
            for (final row in p['steps'] as List)
              Text(
                '${stages[row["id"]]}: ${row["status"] == "accepted" ? "معتمدة" : row["status"] == "ready" ? "بانتظار تنفيذ فعلي" : "لم تبدأ"}',
              ),
            const Text('اعتماد المواصفات لا يشغّل أدوات أو يرفع أو يبني.'),
          ],
          if (selectedId != null)
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                        plan = null;
                        selectedId = null;
                        error = null;
                      }),
              child: const Text('رجوع لقائمة الخطط'),
            ),
          TextButton(
            onPressed: busy ? null : () => run('list'),
            child: const Text('استعادة الخطط السابقة'),
          ),
          for (final row in recent)
            TextButton(
              onPressed: busy
                  ? null
                  : () {
                      selectedId = row['id'] as String;
                      run('status', {'id': selectedId});
                    },
              child: Text('${row["id"]} · ${states[row["status"]]}'),
            ),
        ],
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
      ],
    );
  }
}
