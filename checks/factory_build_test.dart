import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/factory_build_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sessions extends Fake implements RuntimeSessions {
  @override
  PhoneProfile get owner => PhoneProfile.one;
  final api = _Api();
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: 'epoch');
}

class _Api extends Fake implements SessionApi {
  final calls = <Json>[];
  bool forged = false;
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    expect(path, 'agent/factory-build');
    final d = body!;
    calls.add(d);
    if (d['op'] == 'repos') {
      return {
        'project': 'P',
        'epoch': 'epoch',
        'rows': [
          {'repo': 'owner/lab', 'workspace': 'ws'}
        ],
      };
    }
    return {
      'id': d['id'],
      'project': 'P',
      'epoch': 'epoch',
      'revision': 1,
      'repo': 'owner/lab',
      'branch': forged ? 'main' : 'factory/run-${'a' * 32}',
      'verificationSha': 'e' * 64,
      'status': d['op'] == 'start' ? 'publishing' : 'preview',
      'approval': 'fixture',
      'verified': false,
      'published': false,
      'built': false,
    };
  }
}

void main() {
  final verification = {
    'id': 'c' * 32,
    'epoch': 'epoch',
    'revision': 2,
    'sha256': 'e' * 64
  };
  testWidgets('explicit public consent before publish or build', (t) async {
    final s = _Sessions();
    await t.pumpWidget(
        MaterialApp(home: FactoryBuildPanel(s, 'h', 'P', verification)));
    await t.pumpAndSettle();
    await t.tap(find.text('owner/lab'));
    await t.pumpAndSettle();
    final go = find.widgetWithText(FilledButton, 'ارفع وافحص وابنِ');
    expect(t.widget<FilledButton>(go).onPressed, isNull);
    await t.tap(find.byType(Checkbox));
    await t.pumpAndSettle();
    await t.ensureVisible(go);
    await t.tap(go);
    await t.pumpAndSettle();
    expect(s.api.calls.last['op'], 'start');
    expect(s.api.calls.last['publish'], isTrue);
    expect(s.api.calls.last['build'], isTrue);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('server cannot substitute the main branch', (t) async {
    final s = _Sessions()..api.forged = true;
    await t.pumpWidget(
        MaterialApp(home: FactoryBuildPanel(s, 'h', 'P', verification)));
    await t.pumpAndSettle();
    await t.tap(find.text('owner/lab'));
    await t.pumpAndSettle();
    expect(find.textContaining('تعذر تأكيد'), findsOneWidget);
    expect(find.text('ارفع وافحص وابنِ'), findsNothing);
    expect(s.api.calls.where((d) => d['op'] == 'start'), isEmpty);
  });
}
