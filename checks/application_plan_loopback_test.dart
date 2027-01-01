import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'real local signed app-server route recovers lost plan acknowledgment without a duplicate',
      () async {
    final proc = await Process.start(
        'python3', ['-m', 'backend.tests.app_plan_fixture']);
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
    final epoch = (await api.handshake('phase9-fixture'))['epoch'];
    final id = 'a' * 32;
    Future<Json> call(String op, [Json fields = const {}]) =>
        api.request('agent/application-plan', body: {
          'epoch': epoch,
          'project': 'fixture-project',
          'op': op,
          ...fields
        });
    await expectLater(call('create', {'id': id, 'idea': 'offline calculator'}),
        throwsA(anyOf(isA<HttpException>(), isA<SocketException>())));
    Json p = {};
    for (var i = 0; i < 30; i++) {
      p = await call('status', {'id': id});
      if (p['status'] != 'planning') break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(p['status'], 'review');
    expect(p['executionEnabled'], false);
    expect((await call('list'))['plans'], hasLength(1));
    expect(await call('create', {'id': id, 'idea': 'offline calculator'}), p);
    final accepted = await call('approve',
        {'id': id, 'revision': p['revision'], 'approval': p['approval']});
    expect(accepted['status'], 'approved');
    expect(accepted['externalApproval'], false);
    expect((accepted['steps'] as List)[1]['status'], 'ready');
    await expectLater(
        call('approve',
            {'id': id, 'revision': p['revision'], 'approval': p['approval']}),
        throwsA(isA<HttpException>()));
  });
}
