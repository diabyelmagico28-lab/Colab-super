import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/sessions/presentation/model_manager.dart';

class _ModelSession extends RuntimeSessions {
  _ModelSession() : super(() {}, const ResilientTransportConfig());
  final actions = <String>[];
  final api = SessionApi('http://localhost', 'x' * 32);
  bool verified = true;
  String epoch = 'fixture-epoch';
  @override
  ({SessionApi api, String epoch}) lookup(String host) =>
      (api: api, epoch: epoch);

  @override
  Future<Json> modelRequest(String host, Json payload) async {
    expect(host, 'fixture');
    expect(payload, {'action': 'model_preflight', 'id': 'demo'});
    return {
      'verified': verified,
      'resourcesFit': verified,
      'engineReady': true,
      'size': 1024,
      'requiredMiB': 1024,
      'availableMiB': 4096,
      if (!verified) 'error': 'model_source_unavailable'
    };
  }

  bool active = false;
  @override
  Future<Json> manage(String host, {String? action, String? id}) async {
    if (action != null) {
      actions.add(action);
      expect(id, 'demo');
      if (action == 'install_start') active = true;
    }
    return {
      'configured': true,
      'action': null,
      'active': active ? 'demo' : null,
      'metrics': {},
      'models': [
        {
          'id': 'demo',
          'name': 'Fixture model',
          'repo': 'fixture/fixture',
          'license': 'mit',
          'revision': 'fixture-revision',
          'quant': 'Q4',
          'language': 'multi',
          'received': active ? 1024 : 0,
          'size': 1024,
          'speed': 0,
          'present': active,
          'devices': [0],
        }
      ],
    };
  }
}

void main() {
  testWidgets('one approved install-and-start request, no optimistic action',
      (tester) async {
    final s = _ModelSession();
    addTearDown(s.dispose);
    addTearDown(s.api.close);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ModelManager(s, 'fixture'))));
    await tester.pumpAndSettle();
    expect(s.actions, isEmpty);
    await tester.scrollUntilVisible(
        find.text('تثبيت وتشغيل').hitTestable(), 160,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    expect(find.text('تثبيت وتشغيل').hitTestable(), findsOneWidget);
    await tester.tap(find.text('تثبيت وتشغيل').hitTestable());
    await tester.pumpAndSettle();
    expect(s.actions, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'تثبيت وتشغيل').last);
    await tester.pumpAndSettle();
    expect(s.actions, ['install_start']);
    expect(find.textContaining('نشط'), findsOneWidget);
  });
  testWidgets('unavailable model never enables transfer; dark phone viewport',
      (tester) async {
    final s = _ModelSession()..verified = false;
    addTearDown(s.dispose);
    addTearDown(s.api.close);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
        MaterialApp(theme: ThemeData.dark(), home: ModelManager(s, 'fixture')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.text('تثبيت وتشغيل').hitTestable(), 160,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    expect(find.text('تثبيت وتشغيل').hitTestable(), findsOneWidget);
    await tester.tap(find.text('تثبيت وتشغيل').hitTestable());
    await tester.pumpAndSettle();
    expect(find.textContaining('غير متاح في المصدر'), findsOneWidget);
    final approval = find.widgetWithText(FilledButton, 'تثبيت وتشغيل').last;
    expect(tester.widget<FilledButton>(approval).onPressed, isNull);
    expect(s.actions, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('approval cannot submit to a reconnected epoch', (tester) async {
    final s = _ModelSession();
    addTearDown(s.dispose);
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'fixture')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.text('تثبيت وتشغيل').hitTestable(), 160,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    expect(find.text('تثبيت وتشغيل').hitTestable(), findsOneWidget);
    await tester.tap(find.text('تثبيت وتشغيل').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('فحص النموذج قبل التنزيل أو التشغيل'), findsOneWidget);
    s.epoch = 'changed-epoch';
    await tester.tap(find.widgetWithText(FilledButton, 'تثبيت وتشغيل').last);
    await tester.pumpAndSettle();
    expect(s.actions, isEmpty);
  });
}
