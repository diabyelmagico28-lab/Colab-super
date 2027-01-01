import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/factory_flow_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sessions extends Fake implements RuntimeSessions {
  final api = _Api();
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: 'epoch');
}

class _Api extends Fake implements SessionApi {
  bool forged = false;
  final calls = <Json>[];
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    final d = body!;
    calls.add(d);
    if (path == 'agent/factory-build') {
      return {
        'project': 'P',
        'epoch': 'epoch',
        'rows': [
          {'repo': 'owner/lab', 'workspace': 'ws'}
        ]
      };
    }
    expect(path, 'agent/factory-flow');
    return {
      'id': d['id'],
      'project': 'P',
      'epoch': 'epoch',
      'revision': 1,
      'plan': 'a' * 32,
      'planRevision': 3,
      'attempt': 0,
      'maxRepairs': 0,
      'verificationSha': 'e' * 64,
      'status': d['op'] == 'approve' ? 'delivery' : 'awaiting_publish',
      'approval': 'fixture',
      'published': false,
      'verified': false,
      'built': forged,
      'delivery': {
        'repo': 'owner/lab',
        'branch': 'factory/run-${'a' * 32}',
        'verificationSha': 'e' * 64
      },
    };
  }
}

void main() {
  final plan = {'id': 'a' * 32, 'revision': 3, 'epoch': 'epoch'};
  testWidgets('one flow start, public repair approval bound to plan',
      (t) async {
    final s = _Sessions();
    await t.pumpWidget(MaterialApp(home: FactoryFlowPanel(s, 'h', 'P', plan)));
    await t.pumpAndSettle();
    await t.tap(find.text('ابدأ مع owner/lab'));
    await t.pumpAndSettle();
    expect(s.api.calls.last['planRevision'], 3);
    final approve = find.widgetWithText(FilledButton, 'وافق وشغّل المصنع');
    expect(t.widget<FilledButton>(approve).onPressed, isNull);
    await t.ensureVisible(find.byType(Checkbox));
    await t.tap(find.byType(Checkbox));
    await t.pumpAndSettle();
    await t.ensureVisible(approve);
    await t.tap(approve);
    await t.pumpAndSettle();
    expect(s.api.calls.last['maxRepairs'], 2);
    expect(s.api.calls.last['public'], true);
    expect(s.api.calls.last['build'], true);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('reject a forged built claim before verifying artifacts',
      (t) async {
    final s = _Sessions()..api.forged = true;
    await t.pumpWidget(MaterialApp(home: FactoryFlowPanel(s, 'h', 'P', plan)));
    await t.pumpAndSettle();
    await t.tap(find.text('ابدأ مع owner/lab'));
    await t.pumpAndSettle();
    expect(find.textContaining('تعذر تأكيد الحالة'), findsOneWidget);
    expect(find.text('تنزيل APK وIPA المحققين'), findsNothing);
  });
}
