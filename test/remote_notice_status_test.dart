import 'package:colab_super/core/runtime/remote_notice_status.dart';
import 'package:colab_super/features/settings/presentation/stage8_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> packet(
          {String state = 'delivery_failed',
          Object? error = 'auth',
          int failed = 1}) =>
      {
        'state': state,
        'lastError': error,
        'revision': 3,
        'delivered': 0,
        'failed': failed,
        'dropped': 0,
        'token': 'fixture-private-value'
      };
  test(
      'status decoder allows only safe codes, bounded counts; ignores secret extra fields',
      () {
    final parsed = parseRemoteNoticeStatus(packet())!;
    expect(parsed.lastError, 'auth');
    expect(parsed.toString(), isNot(contains('fixture-private-value')));
    for (final raw in [
      null,
      [],
      packet(error: 'https://secret.invalid/path'),
      packet(failed: -1),
      packet(state: 'disabled'),
      packet(failed: 0),
      (packet()..['revision'] = 9007199254740992),
      (packet()..['delivered'] = '1'),
    ]) {
      expect(parseRemoteNoticeStatus(raw), isNull);
    }
  });
  testWidgets(
      'external invalid and rejected states are visible without secret content',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: RemoteNoticePanel(statuses: {
        'server-a': parseRemoteNoticeStatus(packet()),
        'server-b': parseRemoteNoticeStatus(packet(
            state: 'invalid_config', error: 'invalid_config', failed: 0)),
        'server-c': null,
      }),
    ))));
    expect(find.textContaining('رفض خدمة ntfy المصادقة'), findsOneWidget);
    expect(find.textContaining('إعداد ntfy غير صالح'), findsOneWidget);
    expect(find.textContaining('فاشلة: 1'), findsOneWidget);
    expect(find.textContaining('حالة ntfy غير متاحة'), findsOneWidget);
    expect(find.textContaining('fixture-private-value'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'workspace warning is non-modal and only shown for current external failure',
      (tester) async {
    var opens = 0;
    Future<void> render(RemoteNoticeStatus? state) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: RemoteNoticeWarning(
                  statuses: {'lab': state},
                  open: () {
                    opens++;
                  }))));
    }

    await render(parseRemoteNoticeStatus(
        packet(state: 'disabled', error: null, failed: 0)));
    expect(find.textContaining('تحتاج مراجعة'), findsNothing);
    await render(parseRemoteNoticeStatus(packet()));
    final warning = find.textContaining('تحتاج مراجعة');
    expect(warning, findsOneWidget);
    await tester.tap(warning);
    expect(opens, 1);
    await render(null);
    expect(warning, findsNothing);
  });
}
