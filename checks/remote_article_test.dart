import 'dart:async';
import 'dart:convert';
import 'package:colab_super/core/runtime/remote_article.dart';
import 'package:colab_super/core/runtime/browser_research.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

const url = 'https://news.example/start';
const text = 'This is a sufficiently long article about solar power.';

class _Api extends Fake implements SessionApi {
  final requests = <Json>[];
  Json overrides = {};
  Completer<void>? gate;
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    final b = body!;
    requests.add(b);
    final common = {'epoch': b['epoch'], 'step': b['step']};
    if (path == 'agent/browser') {
      return {
        ...common,
        'action': b['action'],
        if (b['action'] == 'research') 'order': [0] else 'summary': text
      };
    }
    expect(path, 'agent/browser-use');
    if (b['action'] == 'stop') return {'stopped': true};
    expect(b.keys.toSet(), {
      'url',
      'profile',
      'step',
      'epoch',
      'action',
      if (b['action'] == 'interactive') 'ocr'
    });
    expect(b['profile'], 'browser-chat');
    await gate?.future;
    return {
      ...common,
      'url': b['url'],
      'article': {'excerpt': text, 'links': []},
      ...overrides
    };
  }
}

void main() {
  for (final enabled in [true, false]) {
    test('interactive OCR choice stays explicit $enabled', () async {
      final api = _Api();
      await RemoteArticle(api, 'e', interactive: true, ocr: enabled).read(url);
      expect(api.requests.single['action'], 'interactive');
      expect(api.requests.single['ocr'], enabled);
    });
  }
  test('static browser never enables OCR', () async {
    final api = _Api();
    await RemoteArticle(api, 'e', ocr: true).read(url);
    expect(api.requests.single['action'], 'read');
    expect(api.requests.single.containsKey('ocr'), isFalse);
  });

  test('remote reader feeds bounded mission and preserves source', () async {
    final api = _Api();
    final reader = RemoteArticle(api, 'e');
    final out = <Excerpt>[];
    await BrowserResearch(api, 'e', () => true, reader.read)
        .explore('solar', [(url: url, title: 'solar')], out.add);
    expect(out.single, (url: url, text: text));
    expect(
        api.requests.map((r) => r['action']), ['research', 'read', 'summary']);
    await reader.stop();
    await expectLater(reader.read(url), throwsStateError);
  });
  for (final field in ['step', 'epoch', 'url', 'extra', 'article']) {
    test('reject mismatched remote $field', () async {
      final api = _Api()..overrides = {field: 'different'};
      await expectLater(
          RemoteArticle(api, 'e').read(url), throwsFormatException);
    });
  }
  test('concurrent read denied and late response discarded after stop',
      () async {
    final api = _Api()..gate = Completer<void>();
    final reader = RemoteArticle(api, 'e');
    final read = reader.read(url);
    await expectLater(reader.read(url), throwsStateError);
    await reader.stop();
    await reader.stop();
    expect(api.requests.length, 2);
    expect(api.requests.last['step'], api.requests.first['step']);
    expect(api.requests.last['action'], 'stop');
    api.gate!.complete();
    await expectLater(read, throwsStateError);
  });
  test('JSON is passed as data', () async {
    expect(jsonDecode(await RemoteArticle(_Api(), 'e').read(url))['excerpt'],
        text);
  });
}
