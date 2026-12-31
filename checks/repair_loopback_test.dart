import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'real Dart and Python syntax repair replays after lost acknowledgment without writing the project',
      () async {
    final proc =
        await Process.start('python3', ['-m', 'backend.tests.repair_fixture']);
    addTearDown(() async {
      proc.kill();
      await proc.exitCode;
    });
    final args = (await proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final api = SessionApi(args[1], args[0]);
    addTearDown(api.close);
    final epoch = (await api.handshake('lab'))['epoch'];
    Future<Json> call(String endpoint, String op, [Json args = const {}]) =>
        api.request('agent/$endpoint',
            body: {'op': op, 'epoch': epoch, 'project': 'test', ...args});
    Future<Json> auto() =>
        call('factory', 'auto', {'job': '123', 'repo': 'lab/fixture'});
    await expectLater(
        auto(), throwsA(anyOf(isA<HttpException>(), isA<SocketException>())));
    final r = await auto();
    expect(await auto(), r);
    final rows = List<Json>.from(r['results']);
    expect(rows.map((e) => e['path']), ['view.dart', 'data.py']);
    expect(rows.map((e) => e['status']), ['pending', 'pending']);
    expect((await call('task', 'list'))['tasks'], hasLength(2));
    for (final row in rows) {
      final id = row['id'];
      final t = await call('task', 'status', {'id': id});
      expect(t['checks'].single['ok'], true);
      final file = {'path': row['path']};
      final before = await call('task', 'read', file);
      expect(before['revision'], 0);
      final grant = {'id': id, 'approval': t['approval']};
      final saved = await call('task', 'apply', grant);
      expect(await call('task', 'apply', grant), saved);
      final after = await call('task', 'read', file);
      expect(after['revision'], 1);
      if (row['path'] == 'view.dart') {
        expect(after['source'], contains("print('test');"));
      } else {
        expect(after['source'], 'if first:\n    pass\nif second:\n    pass\n');
      }
    }
    final replay = await auto();
    expect(List<Json>.from(replay['results']).map((e) => e['status']),
        ['applied', 'applied']);
  });
}
