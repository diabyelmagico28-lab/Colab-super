import 'dart:async';
import 'package:colab_super/app/app.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/project_review.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends Fake implements SessionApi {
  final reply = Completer<Json>();
  @override
  Future<Json> request(String path, {Map<String, String>? query, Json? body}) {
    expect(path, 'agent/review');
    expect(body?['mode'], 'review');
    return reply.future;
  }
}

class _Sessions extends Fake implements RuntimeSessions {
  _Api api = _Api();
  @override
  Iterable<String> get hosts => ['lab'];
  @override
  ({SessionApi api, String epoch}) lookup(String host) =>
      (api: api, epoch: 'e');
}

void main() {
  testWidgets('Super review opens through More and remains read only',
      (tester) async {
    await tester.pumpWidget(const ColabSuperApp());
    await tester.tap(find.byTooltip('المزيد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الوكيل والمصنع'));
    await tester.pumpAndSettle();
    expect(find.text('فهرس المشروع'), findsOneWidget);
    expect(find.textContaining('اربط سيرفرًا موثوقًا'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('فهرس المشروع'), findsNothing);
  });

  testWidgets('review discards stale host and malformed responses',
      (tester) async {
    final s = _Sessions();
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ProjectReview(s, 'project'))));
    final button = find.text('فحص على lab');
    await tester.tap(button);
    final old = s.api;
    s.api = _Api();
    old.reply.complete({});
    await tester.pumpAndSettle();
    expect(find.textContaining('تغيّر الاتصال'), findsOneWidget);
    await tester.tap(button);
    s.api.reply.complete(
        {'mode': 'review', 'project': 'other', 'secret': 'DO_NOT_SHOW'});
    await tester.pumpAndSettle();
    expect(find.textContaining('تعذّر إكمال'), findsOneWidget);
    expect(find.textContaining('DO_NOT_SHOW'), findsNothing);
  });
  for (final invalid in [false, true]) {
    testWidgets(
        invalid
            ? 'reject path with forged lines'
            : 'clear result when same label reconnects', (tester) async {
      final s = _Sessions();
      Future<void> show() async {
        await tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: ProjectReview(s, 'project')))));
        await tester.pumpAndSettle();
      }

      await show();
      await tester.tap(find.text('فحص على lab'));
      s.api.reply.complete({
        'project': 'project',
        'branch': 'main',
        'mode': 'review',
        'commit': 'a' * 40,
        'receipt': 'b' * 64,
        'total': 1,
        'matches': 1,
        'testCount': 0,
        'tests': <String>[],
        'sources': [invalid ? 'lib/a.dart\nFORGED' : 'lib/first.dart']
      });
      await tester.pumpAndSettle();
      if (invalid) {
        expect(find.textContaining('FORGED'), findsNothing);
        expect(find.textContaining('تعذّر إكمال'), findsOneWidget);
      } else {
        expect(find.textContaining('lib/first.dart'), findsOneWidget);
        s.api = _Api();
        await show();
        expect(find.textContaining('lib/first.dart'), findsNothing);
      }
    });
  }
}
