import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('authenticated review of pinned repository survives reconnect',
      () async {
    final sha = (await Process.run('git', ['rev-parse', 'HEAD']))
        .stdout
        .toString()
        .trim();
    final root = await Directory.systemTemp.createTemp('agent-review');
    addTearDown(() => root.delete(recursive: true));
    const branch = 'fixture';
    final copy = await Process.run(
        'git', ['clone', '--no-checkout', '--no-hardlinks', '.', root.path]);
    expect(copy.exitCode, 0);
    final pin = await Process.run('git', ['branch', branch, sha],
        workingDirectory: root.path);
    expect(pin.exitCode, 0);
    final p = await Process.start('python3', [
      '-m',
      'backend.tests.fixture'
    ], environment: {
      'COLAB_REVIEW_PROJECT': 'proj-colab-super',
      'COLAB_REVIEW_ROOT': root.resolveSymbolicLinksSync(),
      'COLAB_REVIEW_BRANCH': branch,
      'COLAB_REVIEW_COMMIT': sha,
    });
    addTearDown(() async {
      p.kill();
      await p.exitCode;
    });
    final args = (await p.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    Future<Json> inspect() async {
      final api = SessionApi(args[1], args.first);
      try {
        final info = await api.handshake('dual');
        return await api.request('agent/review', body: {
          'project': 'proj-colab-super',
          'mode': 'review',
          'action': 'index',
          'epoch': info['epoch'],
          'query': 'live_chat'
        });
      } finally {
        api.close();
      }
    }

    final result = await inspect();
    expect(result['commit'], sha);
    expect(result['sources'], contains('lib/core/state/live_chat.dart'));
    expect(result['tests'], contains('checks/live_chat_test.dart'));
    expect(await inspect(), result);
  });
}
