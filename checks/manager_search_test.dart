import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/sessions/presentation/model_manager.dart';

class _Api extends SessionApi {
  _Api() : super('http://localhost', 'x' * 32);
  final searches = <String, Completer<Json>>{};
  @override
  Future<Json> request(String path, {Map<String, String>? query, Json? body}) {
    expect(body!['action'], 'search');
    final c = Completer<Json>();
    searches[body['query']] = c;
    return c.future;
  }
}

class _Sessions extends RuntimeSessions {
  _Sessions() : super(() {}, const ResilientTransportConfig());
  final api = _Api();
  bool downloading = false;
  @override
  ({SessionApi api, String epoch}) lookup(String host) =>
      (api: api, epoch: 'test');
  @override
  Future<Json> manage(String host, {String? action, String? id}) async {
    expect(action, isNull);
    return {'configured': false, if (downloading) 'action': 'download'};
  }
}

void main() {
  testWidgets(
      'malformed public model metadata displays an error without crashing',
      (tester) async {
    final s = _Sessions();
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'lab')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'broken');
    await tester.pump();
    await tester.tap(find.text('بحث Hugging Face'));
    await tester.pump();
    s.api.searches['broken']!.complete({
      'results': [
        {
          'id': null,
          'files': ['a.gguf']
        }
      ]
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('تعذّر البحث'), findsOneWidget);
  });
  testWidgets('typing during download keeps status and never starts search',
      (tester) async {
    final s = _Sessions()..downloading = true;
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'lab')));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'beta');
    await tester.pump();
    await tester.tap(find.text('بحث Hugging Face'));
    expect(s.api.searches, isEmpty);
    expect(find.textContaining('download'), findsOneWidget);
    s.downloading = false;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('beta'), findsOneWidget);
    expect(find.textContaining('download'), findsNothing);
  });

  testWidgets(
      'explicit search ignores late results while editing and after close',
      (tester) async {
    final s = _Sessions();
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(
        home: Directionality(
            textDirection: TextDirection.rtl, child: ModelManager(s, 'lab'))));
    await tester.pumpAndSettle();
    final field = find.byType(TextField).first;
    final button = find.text('بحث Hugging Face');
    Future<void> type(String value) async {
      await tester.scrollUntilVisible(field, -130,
          scrollable: find
              .descendant(
                  of: find.byType(ListView), matching: find.byType(Scrollable))
              .first);
      await tester.enterText(field, value);
      await tester.pump();
    }

    Future<void> search() async {
      await tester.tap(button);
      await tester.pump();
    }

    void result(String q, String text) => s.api.searches[q]!.complete({
          'results': [
            {'id': text, 'files': <String>[]}
          ]
        });
    await type('alpha');
    expect(s.api.searches, isEmpty);
    await search();
    await type('beta');
    result('alpha', 'alpha-old');
    await tester.pumpAndSettle();
    expect(find.text('alpha-old'), findsNothing);
    expect(find.text('beta'), findsOneWidget);
    await search();
    result('beta', 'beta-current');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('beta-current'), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    expect(find.text('beta-current'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'hidden');
    await type('');
    await type('gamma');
    await search();
    result('gamma', 'fresh');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('fresh'), 150,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    expect(find.text('fresh'), findsOneWidget);
    await type('fail');
    await search();
    s.api.searches['fail']!.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تعذّر البحث'), findsOneWidget);
    await type('last');
    await search();
    await tester.pumpWidget(const SizedBox());
    result('last', 'late');
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
