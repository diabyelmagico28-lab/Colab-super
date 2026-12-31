import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/core/runtime/browser_research.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('multi-site browser ranks on real server, deduplicates and stops at six',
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
    final seeds = publicArticles(
        '[["https://one.example/a","solar"],["https://two.example/b","solar energy"]]',
        'one.example',
        multiple: true);
    final seen = <String>[];
    final agent = BrowserResearch(api, epoch, () => true, (url) async {
      seen.add(url);
      return jsonEncode({
        'excerpt': 'A sufficiently long source sentence about solar energy.',
        'links': [
          [url, 'loop'],
          ['https://${Uri.parse(url).host}/${seen.length}', 'solar']
        ]
      });
    });
    final out = <Excerpt>[];
    await agent.explore('solar energy', seeds, out.add);
    expect(seen.first, seeds.last.url);
    expect(seen, contains(seeds.first.url));
    expect(out.length, 6);
    expect(seen.toSet().length, 6);
    await expectLater(
        agent.explore('solar', seeds, out.add), throwsFormatException);
    final bad = BrowserResearch(
        api,
        epoch,
        () => true,
        (url) async => jsonEncode({
              'excerpt': 'test',
              'links': [
                ['https://other.example/new', 'escape']
              ]
            }));
    await expectLater(
        bad.explore('solar', seeds, out.add), throwsFormatException);
    expect(out.length, 6);
  });
}
