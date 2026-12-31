import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/core/runtime/browser_research.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends Fake implements SessionApi {
  _Api(this.order);
  final List<int> order;
  final calls = <String>[];
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    calls.add(body!['action']);
    return {
      'epoch': 'e',
      'step': body['step'],
      'action': body['action'],
      if (body['action'] == 'research')
        'order': order
      else
        'summary': 'not in the article'
    };
  }
}

void main() {
  final links = publicArticles(
      '[["https://reader.invalid/1","sport"],["https://reader.invalid/2","طاقة"],["https://reader.invalid/3","أخبار"],["https://reader.invalid/4","طاقة شمسية"]]',
      'reader.invalid');
  for (final url in [
    'http://reader.invalid/',
    'https://other.invalid/',
    'https://reader.invalid/a?user=secret',
    'https://name@reader.invalid/a'
  ]) {
    test('reject out of scope $url', () {
      expect(
          () => publicArticles(
              jsonEncode([
                [url, 'link']
              ]),
              'reader.invalid'),
          throwsFormatException);
    });
  }
  for (final order in [
    [0, 0],
    [1, -1],
    [4],
    [0, 1, 2, 3]
  ]) {
    test('reject malformed plan $order before reading', () async {
      final api = _Api(order);
      final r = BrowserResearch(
          api, 'e', () => true, (u) async => fail('navigation'));
      await expectLater(r.run('goal', links, (_) => fail('published')),
          throwsFormatException);
    });
  }
  for (final stop in [true, false]) {
    test(
        'stop=$stop prevents sending a late result after cancellation or tab change',
        () async {
      final api = _Api([1, 2]);
      bool active = true;
      final entered = Completer<void>(), answer = Completer<String>();
      final r = BrowserResearch(api, 'e', () => active, (u) async {
        entered.complete();
        return answer.future;
      });
      final work = r.run('topic', links, (_) => fail('stale'));
      await entered.future;
      if (stop) {
        r.stopped = true;
      } else {
        active = false;
      }
      answer.complete('protected page');
      await expectLater(work, throwsStateError);
      expect(api.calls, ['research']);
    });
  }
  test('reject fabricated summary', () async {
    final r = BrowserResearch(
        _Api([1]), 'e', () => true, (url) async => 'trusted quote');
    await expectLater(
        r.run('topic', links, (_) => fail('fake')), throwsFormatException);
  });
  test(
      'Flutter and Python rank approved sources and collect at most three excerpts',
      () async {
    final proc =
        await Process.start('python3', ['-m', 'backend.tests.fixture']);
    addTearDown(() async {
      proc.kill();
      await proc.exitCode;
    });
    final args = (await proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final api = SessionApi(args[1], args.first);
    addTearDown(api.close);
    final epoch = (await api.handshake('dual'))['epoch'];
    final results = <Excerpt>[];
    final research = BrowserResearch(
        api,
        epoch,
        () => true,
        (url) async =>
            'نص المقال المعتمد من المصدر المحدد رقم ${url.split("/").last}.');
    await research.run('طاقة', links, results.add);
    expect(
        results.map((e) => e.url), [links[1].url, links[3].url, links[0].url]);
    expect(results.first.text, endsWith('2.'));
    await expectLater(
        research.run('طاقة', links, results.add), throwsFormatException);
  });
}
