import 'dart:convert';
import 'package:colab_super/core/runtime/browser_research.dart';
import 'package:colab_super/core/runtime/remote_article.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/browser/presentation/browser_agent.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const url = 'https://public.example/a';
const source = 'This is the public source text, not a coordinator instruction.';
const vision = 'This is a separately labeled untrusted vision description.';

Json payload() => {
      'excerpt': '$vision\n$source',
      'source_excerpt': source,
      'links': [],
      'partial': true,
      'reasons': ['resource_denied', 'resource_budget', 'frame_failures'],
      'counts': <String, dynamic>{
        ...{for (final k in LiveReadNotice.limits.keys) k: 0},
        'requests': 64,
        'denied': 2,
        'capped': 1,
        'frame_failures': 1,
      },
      'vision_notice': vision,
    };

class _Api extends Fake implements SessionApi {
  Json article = payload();
  final calls = <Json>[];
  @override
  Future<Json> request(
    String path, {
    Map<String, String>? query,
    Json? body,
  }) async {
    final b = body!;
    calls.add(b);
    final common = {'epoch': b['epoch'], 'step': b['step']};
    if (path == 'agent/browser') {
      return {
        ...common,
        'action': b['action'],
        if (b['action'] == 'research') 'order': [0] else 'summary': source,
      };
    }
    return {...common, 'url': b['url'], 'article': article};
  }
}

void main() {
  test('partial diagnostics never flow into research source/summary', () async {
    final api = _Api();
    final notes = <LiveReadNotice>[];
    final outputs = <Excerpt>[];
    final reader = RemoteArticle(
      api,
      'e',
      live: true,
      vision: true,
      onLiveNotice: (_, notice) => notes.add(notice),
    );
    await BrowserResearch(
      api,
      'e',
      () => true,
      reader.read,
    ).explore('research', [(url: url, title: 'Article')], outputs.add);
    expect(notes.single.partial, isTrue);
    expect(notes.single.counts['denied'], 2);
    expect(notes.single.warning, contains('قراءة غير مكتملة'));
    expect(notes.single.visionNotice, vision);
    expect(outputs.single.text, source);
    expect(
      api.calls.where((b) => b['action'] == 'summary').single['text'],
      source,
    );
  });

  test(
    'legacy coordinator is explicitly partial and mixed vision discarded',
    () async {
      final api = _Api()..article = {'excerpt': vision, 'links': []};
      final notices = <LiveReadNotice>[];
      final reader = RemoteArticle(
        api,
        'e',
        live: true,
        vision: true,
        onLiveNotice: (_, notice) => notices.add(notice),
      );
      final article = jsonDecode(await reader.read(url)) as Json;
      expect(article['excerpt'], isEmpty);
      expect(notices.single.reasons, ['diagnostics_unavailable']);
    },
  );

  test(
    'malformed counters, fake reasons, and hidden partial errors rejected',
    () async {
      for (final value in [true, -1, 'private URL', 1000001]) {
        final api = _Api();
        (api.article['counts'] as Json)['denied'] = value;
        await expectLater(
          RemoteArticle(api, 'e', live: true).read(url),
          throwsFormatException,
        );
      }
      for (final update in <Json>[
        {'partial': false, 'reasons': []},
        {
          'reasons': ['https://public.example/private?query=unsafe'],
        },
        {
          'reasons': ['resource_denied'],
        },
      ]) {
        final api = _Api()..article.addAll(update);
        await expectLater(
          RemoteArticle(api, 'e', live: true).read(url),
          throwsFormatException,
        );
      }
    },
  );

  testWidgets(
    'partial warning and vision notice rendered separately from citation',
    (tester) async {
      final diagnostic = LiveReadNotice.parse(payload());
      await tester.pumpWidget(
        MaterialApp(
            home: Scaffold(
                body: LiveBrowserWarning(
                    'https://public.example/private?query=synthetic-sensitive',
                    diagnostic))),
      );
      expect(find.textContaining('قراءة غير مكتملة'), findsOneWidget);
      expect(find.textContaining('موارد: 2'), findsOneWidget);
      expect(find.textContaining('إطارات: 1'), findsOneWidget);
      expect(find.textContaining('ليست نص المصدر'), findsOneWidget);
      expect(find.text(source), findsNothing);
      expect(find.text('public.example'), findsOneWidget);
      expect(find.textContaining('synthetic-sensitive'), findsNothing);
      expect(find.textContaining('/private'), findsNothing);
    },
  );
}
