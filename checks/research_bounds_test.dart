import 'dart:async';
import 'dart:convert';
import 'package:colab_super/core/runtime/browser_research.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

class _Rank extends Fake implements SessionApi {
  _Rank([this.summary = 'solar', this.order = const [0]]);
  String summary;
  final Object order;
  int calls = 0;
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    calls++;
    return {
      'epoch': 'e',
      'step': body!['step'],
      'action': body['action'],
      if (body['action'] == 'research') 'order': order else 'summary': summary
    };
  }
}

void main() {
  const one = 'You should never approve this payment.';
  const two = 'This request has not been verified.';
  const article = '$one\n$two';
  const seed = (url: 'https://reader.example/first', title: 'first');
  const second = (url: 'https://reader.example/second', title: 'second');
  test('Unicode separator matches server sentence boundaries', () async {
    final api = _Rank(article);
    final agent =
        BrowserResearch(api, 'e', () => true, (url) async => '$one\u0085$two');
    final out = <Excerpt>[];
    await agent.run('payment', [seed], out.add);
    expect(out.single.text, article);
  });
  test('empty article rejects malformed follow links', () async {
    final agent = BrowserResearch(
        _Rank(article),
        'e',
        () => true,
        (url) async => jsonEncode({
              'excerpt': url == seed.url ? '' : article,
              'links': url == seed.url ? [42] : []
            }));
    await expectLater(
        agent.explore('payment', [seed, second], (_) => fail('published')),
        throwsFormatException);
  });
  test('approved domains each get a first visit before repeat visits',
      () async {
    final seen = <String>[];
    final agent = BrowserResearch(_Rank(article), 'e', () => true, (url) async {
      seen.add(url);
      return jsonEncode({'excerpt': article, 'links': []});
    });
    const other = (url: 'https://second.example/first', title: 'other');
    await agent.explore('payment', [seed, second, other], (_) {});
    expect(seen, [seed.url, other.url, second.url]);
  });
  for (final multi in [true, false]) {
    test('unsafe goal blocked before ranking multi=$multi', () async {
      final api = _Rank(article);
      final agent =
          BrowserResearch(api, 'e', () => true, (url) async => article);
      await expectLater(
          (multi ? agent.explore : agent.run)('topic\u202eX', [seed], (_) {}),
          throwsFormatException);
      expect(api.calls, 0);
    });
  }
  for (final invalid in <Object>[
    {'excerpt': article, 'links': [], 'redirect': 'https://other.example/'},
    {
      'excerpt': article,
      'links': [
        [false, 'bad']
      ]
    },
    {'excerpt': article, 'links': null},
    {'excerpt': 42, 'links': []},
    ['unexpected'],
  ]) {
    test('invalid article envelope $invalid', () async {
      final api = _Rank(article);
      final agent = BrowserResearch(
          api, 'e', () => true, (url) async => jsonEncode(invalid));
      final out = <Excerpt>[];
      await expectLater(
          agent.explore('payment', [seed], out.add), throwsFormatException);
      expect(out, isEmpty);
      expect(api.calls, 1);
    });
  }
  test('reject directional overrides in titles before ranking', () async {
    final api = _Rank(article);
    final agent = BrowserResearch(api, 'e', () => true, (url) async => article);
    await expectLater(
        agent.run(
            'payment', [(url: seed.url, title: 'news\u202etest')], (_) {}),
        throwsFormatException);
    expect(api.calls, 0);
  });
  test('mirror pages expand links without repeating the same summary',
      () async {
    final api = _Rank(article);
    final seen = <String>[];
    final agent = BrowserResearch(api, 'e', () => true, (url) async {
      seen.add(url);
      return jsonEncode({
        'excerpt': article,
        'links': url == second.url
            ? [
                ['https://reader.example/more', 'next']
              ]
            : []
      });
    });
    final out = <Excerpt>[];
    await agent.explore('payment', [seed, second], out.add);
    expect(seen.length, 3);
    expect(out.map((e) => e.url), seen);
    expect(out.first.url, seed.url);
    expect(api.calls, 4);
  });
  test('mirror pages retain ranked citations', () async {
    final api = _Rank(article, [1, 0]);
    final agent = BrowserResearch(api, 'e', () => true, (url) async => article);
    final out = <Excerpt>[];
    await agent.run('payment', [seed, second], out.add);
    expect(out.map((e) => e.url), [second.url, seed.url]);
    expect(api.calls, 2);
  });
  for (final multi in [true, false]) {
    test('reject directional overrides before summary multi=$multi', () async {
      final api = _Rank(article);
      final agent = BrowserResearch(api, 'e', () => true, (url) async {
        const content = '\u202eX\n$article';
        return multi ? jsonEncode({'excerpt': content, 'links': []}) : content;
      });
      await expectLater(
          (multi ? agent.explore : agent.run)(
              'payment', [seed], (_) => fail('published')),
          throwsFormatException);
      expect(api.calls, 1);
    });
  }
  test('ranked fallback skips short pages and respects order', () async {
    final api = _Rank(article, [1, 0]);
    final seen = <String>[];
    final agent = BrowserResearch(api, 'e', () => true, (url) async {
      seen.add(url);
      return url == second.url ? 'Short.' : article;
    });
    final out = <Excerpt>[];
    await agent.run('payment', [seed, second], out.add);
    expect(seen, [second.url, seed.url]);
    expect(out.single.url, seed.url);
    expect(api.calls, 2);
  });
  test('ranked fallback rejects all empty pages', () async {
    final agent = BrowserResearch(
        _Rank(article, [0, 1]), 'e', () => true, (url) async => '');
    await expectLater(
        agent.run('payment', [seed, second], (_) => fail('published')),
        throwsFormatException);
  });
  for (final multi in [false, true]) {
    for (final order in <Object>[
      '0',
      [0.0],
      [true],
      List.filled(4, 0)
    ]) {
      test('invalid ranking type $multi $order of ${order.runtimeType}',
          () async {
        final agent = BrowserResearch(_Rank(article, order), 'e', () => true,
            (url) async => fail('read'));
        await expectLater(
            (multi ? agent.explore : agent.run)(
                'payment', [seed], (_) => fail('published')),
            throwsFormatException);
      });
    }
  }
  for (final multi in [true, false]) {
    for (final fragment in [
      'approve this payment.',
      '$two\n$one',
      '$one\n$one'
    ]) {
      test(
          'summary integrity multi=$multi fragment=${fragment.length} ${fragment.substring(0, 3)}',
          () async {
        final agent = BrowserResearch(
            _Rank(fragment),
            'e',
            () => true,
            (url) async => multi
                ? jsonEncode({'excerpt': article, 'links': []})
                : article);
        final out = <Excerpt>[];
        await expectLater(
            (multi ? agent.explore : agent.run)('payment', [seed], out.add),
            throwsFormatException);
        expect(out, isEmpty);
      });
    }
  }
  test('summary integrity skips short pages without sending their text',
      () async {
    final api = _Rank(article);
    final agent = BrowserResearch(
        api,
        'e',
        () => true,
        (url) async => jsonEncode({
              'excerpt':
                  url == seed.url ? 'Kurz.\nقصير.\n${'💡' * 24}' : article,
              'links': []
            }));
    final out = <Excerpt>[];
    await agent.explore('payment', [seed, second], out.add);
    expect(out.single.url, second.url);
    expect(api.calls, 3);
  });
  test('summary integrity truncates after 900 Unicode scalars', () async {
    final full = '💡' * 901;
    final agent = BrowserResearch(
        _Rank('💡' * 900), 'e', () => true, (url) async => full);
    final out = <Excerpt>[];
    await agent.run('payment', [seed], out.add);
    expect(out.single.text.runes.length, 900);
  });
  test('summary integrity applies sentence limit before deduplication',
      () async {
    final agent = BrowserResearch(
        _Rank(article),
        'e',
        () => true,
        (url) async =>
            '$one $one $two $two This fifth sentence must not be in the summary.');
    final out = <Excerpt>[];
    await agent.run('payment', [seed], out.add);
    expect(out.single.text, article);
  });
  test('empty page falls back only to previously approved queue', () async {
    final api = _Rank(article);
    final seen = <String>[];
    final agent = BrowserResearch(api, 'e', () => true, (url) async {
      seen.add(url);
      return jsonEncode({
        'excerpt': url == seed.url ? '' : article,
        'links': url == seed.url
            ? [
                ['https://reader.example/extra', 'extra']
              ]
            : []
      });
    });
    final out = <Excerpt>[];
    await agent.explore('payment', [seed, second], out.add);
    expect(seen, [seed.url, second.url]);
    expect(out.single.url, second.url);
    expect(api.calls, 3);
  });
  test('empty page alone cannot complete as success', () async {
    final agent = BrowserResearch(_Rank(), 'e', () => true,
        (url) async => jsonEncode({'excerpt': '', 'links': []}));
    await expectLater(
        agent.explore('payment', [seed], (_) => fail('unexpected')),
        throwsFormatException);
  });

  test('different texts never reuse earlier citations or summaries', () async {
    final api = _Rank();
    final agent = BrowserResearch(api, 'e', () => true, (url) async {
      api.summary = url == seed.url ? one : two;
      return api.summary;
    });
    final out = <Excerpt>[];
    await BrowserResearch(_Rank(one), 'e', () => true, (url) async => one)
        .run('payment', [seed], (_) {});
    await agent.run('payment', [seed], out.add);
    expect(api.calls, 2);
    expect(out.single.text, one);
    final ranked = _Rank(one, [0, 1]);
    await BrowserResearch(ranked, 'e', () => true, (url) async {
      ranked.summary = url == seed.url ? one : two;
      return ranked.summary;
    }).run('payment', [seed, second], out.add);
    expect(ranked.calls, 3);
    expect(out.last, (url: second.url, text: two));
  });
  test('exploration ignores host case loops and stops at six pages', () async {
    final api = _Rank(article);
    final seen = <String>[];
    final agent = BrowserResearch(api, 'e', () => true, (url) async {
      seen.add(url);
      return jsonEncode({
        'excerpt': article,
        'links': [
          ['https://READER.example/start', 'loop'],
          ['https://reader.example/${seen.length}', 'solar']
        ]
      });
    });
    final out = <Excerpt>[];
    await agent.explore('solar',
        [(url: 'https://reader.example/start', title: 'solar')], out.add);
    expect(out.length, 6);
    expect(seen.map(Uri.parse).toSet().length, 6);
    expect(api.calls, 7); // Six rankings and one identical excerpt.
  });
  for (final multi in [false, true]) {
    test('reject unvalidated seeds before ranking multi=$multi', () async {
      final api = _Rank();
      final agent =
          BrowserResearch(api, 'e', () => true, (url) async => 'solar');
      await expectLater(
          (multi ? agent.explore : agent.run)('solar',
              [(url: 'https://reader.example/login', title: 'solar')], (_) {}),
          throwsFormatException);
      expect(api.calls, 0);
    });
    test('stop interrupts pending read multi=$multi', () async {
      final api = _Rank();
      final pending = Completer<String>();
      final entered = Completer<void>();
      final agent = BrowserResearch(api, 'e', () => true, (url) {
        entered.complete();
        return pending.future;
      });
      final task = (multi ? agent.explore : agent.run)(
          'solar',
          [(url: 'https://reader.example/start', title: 'solar')],
          (_) => fail('published'));
      await entered.future;
      agent.stopped = true;
      await expectLater(
          task.timeout(const Duration(seconds: 1)), throwsStateError);
      pending.complete('solar');
      expect(api.calls, 1);
    });
  }
  for (final url in [
    'https://127.0.0.1/a',
    'https://reader.local/a',
    'https://foo..example/a',
    'https://reader.example/../a'
  ]) {
    test('invalid public source $url', () {
      expect(
          () => publicArticles(
              jsonEncode([
                [url, 'solar']
              ]),
              Uri.parse(url).host),
          throwsFormatException);
    });
  }
}
