import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/project_verifier_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sessions extends Fake implements RuntimeSessions {
  @override
  PhoneProfile get owner => PhoneProfile.one;
  final api = _Api();
  String epoch = 'epoch';
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: epoch);
}

class _Api extends Fake implements SessionApi {
  bool forged = false, wrongHash = false;
  final calls = <Json>[];
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    expect(path, 'agent/project-verifier');
    final d = body!;
    calls.add(d);
    return {
      'id': d['id'],
      'project': 'P',
      'epoch': 'epoch',
      'revision': 1,
      'builder': 'a' * 32,
      'builderRevision': 3,
      'status': 'prepared',
      'verified': forged,
      'built': false,
      'published': false,
      'sourceSha': wrongHash ? 'c' * 64 : 'b' * 64,
      'independentSha': 'd' * 64,
      'sha256': 'e' * 64,
      'size': 1024
    };
  }
}

void main() {
  final job = {
    'id': 'a' * 32,
    'revision': 3,
    'epoch': 'epoch',
    'sha256': 'b' * 64
  };
  testWidgets('prepare binds source revision and never says verified',
      (t) async {
    final s = _Sessions();
    await t.pumpWidget(
        MaterialApp(home: ProjectVerifierPanel(s, 'lab', 'P', job)));
    await t.pumpAndSettle();
    expect(s.api.calls, isEmpty);
    await t.tap(find.text('تجهيز اختبار مستقل'));
    await t.pumpAndSettle();
    expect(s.api.calls.single['builder'], job['id']);
    expect(s.api.calls.single['builderRevision'], 3);
    expect(find.text('تم تجهيز حزمة التحقق؛ الاختبارات لم تُشغّل بعد'),
        findsOneWidget);
    expect(find.text('حفظ ZIP للتحقق الخارجي'), findsOneWidget);
  });
  testWidgets('reject forged pass and incorrect source hash', (t) async {
    final s = _Sessions()..api.forged = true;
    await t.pumpWidget(
        MaterialApp(home: ProjectVerifierPanel(s, 'lab', 'P', job)));
    await t.pumpAndSettle();
    await t.tap(find.text('تجهيز اختبار مستقل'));
    await t.pumpAndSettle();
    expect(find.textContaining('تعذر تأكيد'), findsOneWidget);
    expect(find.text('حفظ ZIP للتحقق الخارجي'), findsNothing);
    s.api.forged = false;
    s.api.wrongHash = true;
    await t.tap(find.text('تجهيز اختبار مستقل'));
    await t.pumpAndSettle();
    expect(find.textContaining('تعذر تأكيد'), findsOneWidget);
    expect(find.text('حفظ ZIP للتحقق الخارجي'), findsNothing);
  });
}
