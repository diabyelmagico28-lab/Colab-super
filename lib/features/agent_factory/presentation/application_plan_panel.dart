import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'agent_tasks.dart' show newTaskId;

/// A project-specific planning workspace. A reviewed specification is not
/// permission to run tools, publish code or start a build.
class ApplicationPlanPanel extends StatefulWidget {
  const ApplicationPlanPanel(this.sessions, this.project,
      {super.key, this.note});
  final RuntimeSessions sessions;
  final String project;
  final String? note;
  @override
  State<ApplicationPlanPanel> createState() => _ApplicationPlanPanelState();
}

class _ApplicationPlanPanelState extends State<ApplicationPlanPanel> {
  final idea = TextEditingController(), answer = TextEditingController();
  String? host, selectedId, error;
  Object? target;
  Json? plan;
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
    } else if (const {'review', 'needs_clarification', 'approved', 'paused'}
        .contains(r['status'])) {
      throw const FormatException();
    }
    if (r['status'] != 'review' && r['approval'] != null)
      throw const FormatException();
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
      final r = await t.api.request('agent/application-plan', body: {
        'project': widget.project,
        'epoch': t.epoch,
        'op': op,
        ...fields
      });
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
            rows.any((p) =>
                !validId(p['id']) ||
                !states.containsKey(p['status']) ||
                p['revision'] is! int)) {
          throw const FormatException();
        }
        recent = rows;
      } else {
        final id = fields['id'];
        if (id is! String) throw const FormatException();
        plan = validate(r, id);
        selectedId = id;
      }
    } catch (_) {
      if (mounted && generation == current) {
        // Keep selected identity for status recovery; discard stale approval.
        plan = null;
        error =
            'تعذّر تأكيد الطلب. تحقق من نفس معرّف الخطة قبل إعادة المحاولة.';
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
            'قبل اعتمادها. إعداد COLAB_AGENT_ACCESS=write ومعرّف المشروع على السيرفر مطلوب.'),
        SelectableText('المشروع: ${widget.project}'),
        Wrap(children: [
          for (final h in widget.sessions.hosts)
            ChoiceChip(
                label: Text('خطة $h'),
                selected: h == host,
                onSelected: busy ? null : (_) => selectHost(h)),
        ]),
        if (host != null) ...[
          if (selectedId == null) ...[
            TextField(
                controller: idea,
                enabled: !busy,
                maxLines: 4,
                decoration:
                    const InputDecoration(labelText: 'فكرة التطبيق ومواصفاته')),
            if (widget.note != null)
              TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => idea.text = widget.note!),
                  child: const Text('استخدم آخر رسالة من Super')),
            FilledButton(
                onPressed: busy ? null : create,
                child: const Text('خطّط بالفهم المحلي')),
          ],
          if (selectedId != null) ...[
            SelectableText('معرّف الخطة: $selectedId'),
            OutlinedButton(
                onPressed:
                    busy ? null : () => run('status', {'id': selectedId}),
                child: const Text('تحديث حالة الخطة')),
          ],
          if (p != null) ...[
            Text(states[state]!),
            if (p['model'] is String) Text('النموذج: ${p["model"]}'),
            if (spec != null) ...[
              Text(spec['title'] as String,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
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
              'review_required'
            }.contains(state)) ...[
              TextField(
                  controller: answer,
                  enabled: !busy,
                  maxLines: 3,
                  decoration: const InputDecoration(
                      labelText: 'إجابة أو تعديل المواصفات')),
              TextButton(
                  onPressed: busy
                      ? null
                      : () {
                          if (answer.text.trim().isNotEmpty) {
                            transition(
                                'revise', {'answer': answer.text.trim()});
                            answer.clear();
                          }
                        },
                  child: const Text('راجع الخطة من جديد')),
            ],
            if (state == 'review_required' &&
                spec != null &&
                (spec['questions'] as List).isEmpty)
              TextButton(
                  onPressed: busy ? null : () => transition('review'),
                  child: const Text('جدّد مراجعة المواصفات')),
            if (state == 'review')
              FilledButton(
                  onPressed: busy
                      ? null
                      : () =>
                          transition('approve', {'approval': p['approval']}),
                  child: const Text('أوافق على المواصفات فقط')),
            if (state == 'approved')
              TextButton(
                  onPressed: busy ? null : () => transition('pause'),
                  child: const Text('إيقاف مؤقت')),
            if (state == 'paused')
              TextButton(
                  onPressed: busy ? null : () => transition('resume'),
                  child: const Text('استئناف الخطة')),
            if (state != 'cancelled')
              TextButton(
                  onPressed: busy ? null : () => transition('cancel'),
                  child: const Text('إلغاء الخطة')),
            for (final row in p['steps'] as List)
              Text(
                  '${stages[row["id"]]}: ${row["status"] == "accepted" ? "معتمدة" : row["status"] == "ready" ? "بانتظار تنفيذ فعلي" : "لم تبدأ"}'),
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
                child: const Text('رجوع لقائمة الخطط')),
          TextButton(
              onPressed: busy ? null : () => run('list'),
              child: const Text('استعادة الخطط السابقة')),
          for (final row in recent)
            TextButton(
                onPressed: busy
                    ? null
                    : () {
                        selectedId = row['id'] as String;
                        run('status', {'id': selectedId});
                      },
                child: Text('${row["id"]} · ${states[row["status"]]}')),
        ],
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
      ],
    );
  }
}
