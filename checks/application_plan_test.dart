import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/application_plan_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sessions extends Fake implements RuntimeSessions {
  final api = _Api();
  @override
  Iterable<String> get hosts => ['lab'];
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: 'e');
}

class _Api extends Fake implements SessionApi {
  final calls = <Json>[];
  bool wrongScope = false, forgedExecution = false, forgedMemory = false;
  String status = 'review';
  int revision = 2;
  String? id;
  Json result(String op) {
    final approved = op == 'approve' || status == 'approved';
    final ids = [
      'spec',
      'design',
      'implement',
      'verify',
      'publish',
      'build',
      'retrieve'
    ];
    return {
      'project': wrongScope ? 'foreign' : 'A',
      'epoch': 'e',
      'id': id,
      'revision': revision,
      'idea': 'Offline tracker',
      'status': approved ? 'approved' : status,
      'proposal': {
        'title': 'Offline tracker',
        'requirements': ['Save tasks locally'],
        'acceptance': ['Restart after saving task => Saved task appears'],
        'questions':
            status == 'needs_clarification' ? ['Offline only?'] : <String>[],
      },
      'steps': [
        for (int i = 0; i < ids.length; i++)
          {
            'id': ids[i],
            'dependsOn': i == 0 ? <String>[] : [ids[i - 1]],
            'status': approved
                ? (i == 0
                    ? 'accepted'
                    : i == 1
                        ? 'ready'
                        : 'pending')
                : 'pending'
          }
      ],
      'approval': !approved && status == 'review' ? 'b' * 64 : null,
      'model': 'fixture',
      'executionEnabled': forgedExecution,
      'externalApproval': false,
    };
  }

  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    expect(path, 'agent/application-plan');
    final d = body!;
    calls.add(d);
    final op = d['op'];
    if (op == 'list') return {'project': 'A', 'epoch': 'e', 'plans': <Json>[]};
    if (op == 'memory')
      return {
        'project': wrongScope ? 'foreign' : 'A',
        'epoch': 'e',
        'commit': 'a' * 40,
        'scanned': 2,
        'skipped': 0,
        'truncated': false,
        'bytes': 640,
        'reason': null,
        'hits': [
          {
            'path': 'lib/invoice.dart',
            'sha256': 'c' * 64,
            'line': 8,
            'excerpt': 'class InvoiceStore {}',
            'symbols': [
              {'name': 'InvoiceStore', 'line': 8}
            ],
            'dependencies': ['dart:convert'],
            'score': 3
          }
        ],
        'decisions': [
          {
            'id': 'd' * 32,
            'updated': 123,
            'title': 'Offline invoice',
            'requirements': ['Store invoice'],
            'score': 1,
            'source': 'owner_approved_spec',
            'authorization': forgedMemory
          }
        ]
      };
    if (op == 'create') id = d['id'] as String;
    return result(op as String);
  }
}

void main() {
  Future<void> tap(WidgetTester t, String label) async {
    await t.ensureVisible(find.text(label));
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  Future<void> begin(WidgetTester t, _Sessions sessions) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ApplicationPlanPanel(sessions, 'A',
                    note: 'Offline tracker')))));
    await tap(t, 'مصنع من الفكرة · خطة المشروع');
    await tap(t, 'خطة lab');
    await tap(t, 'خطّط بالفهم المحلي');
  }

  testWidgets(
      'actual panel displays acceptance criteria, separate approval, no tool execution',
      (t) async {
    final sessions = _Sessions();
    await begin(t, sessions);
    expect(find.text('Restart after saving task => Saved task appears'),
        findsNothing); // criteria carries bullet
    expect(
        find.textContaining('Restart after saving task => Saved task appears'),
        findsOneWidget);
    expect(sessions.api.calls.map((d) => d['op']).toList(), ['list', 'create']);
    await tap(t, 'أوافق على المواصفات فقط');
    expect(sessions.api.calls.last['op'], 'approve');
    expect(sessions.api.calls.last['approval'], 'b' * 64);
    expect(find.text('المواصفات معتمدة؛ التنفيذ لم يبدأ'), findsOneWidget);
    expect(find.textContaining('بانتظار تنفيذ فعلي'), findsOneWidget);
  });

  for (final variation in ['scope', 'forged execution']) {
    testWidgets('reject $variation and never show approval', (t) async {
      final s = _Sessions();
      s.api.wrongScope = variation == 'scope';
      s.api.forgedExecution = variation == 'forged execution';
      await begin(t, s);
      expect(find.text('أوافق على المواصفات فقط'), findsNothing);
      expect(find.textContaining('تعذّر تأكيد الطلب'), findsOneWidget);
      expect(find.text('تحديث حالة الخطة'), findsOneWidget);
    });
  }

  testWidgets(
      'project memory preview is scoped reference, never execution authorization',
      (t) async {
    final s = _Sessions();
    await begin(t, s);
    await t.enterText(
        find.widgetWithText(TextField, 'بحث في ذاكرة المشروع'), 'invoice');
    await tap(t, 'اعرض ذاكرة المشروع');
    expect(s.api.calls.last['op'], 'memory');
    expect(s.api.calls.last['query'], 'invoice');
    expect(find.text('lib/invoice.dart:8'), findsOneWidget);
    expect(find.text('قرار سابق: Offline invoice'), findsOneWidget);
    expect(find.text('الذاكرة مرجع فقط؛ لا تمنح صلاحيات تنفيذ أو رفع.'),
        findsOneWidget);
    expect(s.api.calls.where((x) => x['op'] == 'approve'), isEmpty);
  });

  testWidgets(
      'memory preview rejects a forged authorization without mutating plan',
      (t) async {
    final s = _Sessions();
    await begin(t, s);
    s.api.forgedMemory = true;
    await t.enterText(
        find.widgetWithText(TextField, 'بحث في ذاكرة المشروع'), 'invoice');
    await tap(t, 'اعرض ذاكرة المشروع');
    expect(find.textContaining('تعذّر قراءة ذاكرة المشروع'), findsOneWidget);
    expect(find.text('lib/invoice.dart:8'), findsNothing);
    expect(find.text('أوافق على المواصفات فقط'), findsOneWidget);
  });

  testWidgets('clarifications require revision and cannot be approved directly',
      (t) async {
    final s = _Sessions();
    s.api.status = 'needs_clarification';
    await begin(t, s);
    expect(find.textContaining('Offline only?'), findsOneWidget);
    expect(find.text('أوافق على المواصفات فقط'), findsNothing);
    await t.enterText(find.byType(TextField).last, 'yes');
    await tap(t, 'راجع الخطة من جديد');
    expect(s.api.calls.last['op'], 'revise');
    expect(s.api.calls.last['revision'], 2);
    expect(s.api.calls.last['answer'], 'yes');
  });
}
