import 'package:colab_super/core/runtime/remote_article.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends Fake implements SessionApi {
  final requests = <Json>[];
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    expect(path, 'agent/browser-use');
    requests.add(body!);
    return {
      'epoch': body['epoch'],
      'step': body['step'],
      'url': body['url'],
      'article': {'excerpt': 'public text', 'links': []}
    };
  }
}

void main() {
  test('live request has explicit vision opt-in and max two requests',
      () async {
    final api = _Api();
    // Use a new per-mission reader with the actual fake endpoint.
    final live = RemoteArticle(api, 'e', live: true, vision: true);
    for (var i = 0; i < 3; i++) {
      await live.read('https://public.example/a');
    }
    expect(api.requests.map((b) => b['action']), ['live', 'live', 'live']);
    expect(api.requests.map((b) => b['vision']), [true, true, false]);
    expect(api.requests.every((b) => !b.containsKey('ocr')), isTrue);
  });
  test('vision is off by default in live mode', () async {
    final api = _Api();
    await RemoteArticle(api, 'e', live: true).read('https://public.example/a');
    expect(api.requests.single['vision'], false);
  });
}
