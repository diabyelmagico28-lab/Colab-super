import 'dart:io';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/models/runtime_connection.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'live_chat_test.dart' show waitFor;

void main() {
  test('managed model flows from verified CLI through chat to release',
      () async {
    final process =
        await Process.start('python3', ['-m', 'backend.tests.manager_fixture']);
    final errors = process.stderr.transform(utf8.decoder).join();
    addTearDown(() async {
      await process.stdin.close();
      expect(await process.exitCode, 0);
      expect(await errors, isNot(contains('Traceback')));
    });
    final args = (await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final c = WorkspaceCoordinator(storage: InMemoryWorkspaceStorage());
    addTearDown(c.dispose);
    await c.sessions.connect(args.first, args.last);

    Future<Json> manage([String? action]) async {
      var result = await c.sessions.manage('pair', action: action, id: 'demo');
      for (int i = 0; i < 100 && result['action'] != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 70));
        result = await c.sessions.manage('pair');
      }
      expect(result['error'], isNull);
      expect(result['action'], isNull);
      return result;
    }

    expect(c.chat.route, isNull);
    expect((await manage())['models'].first['devices'], hasLength(2));
    c.cycleNodeRole('pair:gpu-0');
    c.cycleNodeRole('pair:gpu-0');
    expect((await manage())['models'].first['devices'], isEmpty);
    await expectLater(manage('start'), throwsA(isA<HttpException>()));
    final snapshot = encodeWorkspace(c.chat.data);
    expect(snapshot, isNot(contains(args.last)));
    expect(snapshot, isNot(contains('GPU-a')));
    c.sessions.disconnect('pair');
    await c.sessions.connect(args.first, args.last);
    expect((await manage())['models'].first['devices'], isEmpty);
    await expectLater(manage('start'), throwsA(isA<HttpException>()));
    c.sessions.disconnect('pair');
    c.chat.data.gpuRoles.clear();
    c.chat.data.gpuRoles.addAll(decodeWorkspace(snapshot).gpuRoles);
    await c.sessions.connect(args.first, args.last);
    expect((await manage())['models'].first['devices'], isEmpty);
    c.cycleNodeRole('pair:gpu-0');
    expect(c.chat.data.gpuRoles, isEmpty);
    final loaded = await manage('start');
    expect(loaded['active'], 'demo');
    expect(loaded['metrics']['gpuMiB'], hasLength(2));
    await waitFor(
        () => c.chat.route?.provider == RuntimeProvider.llama, 'chat route');
    expect(c.gpuPool.availableVideoRenderNodes(), isEmpty);
    c.sessions.toggle('pair:gpu-0');
    expect(c.chat.route, isNull);
    await expectLater(manage('benchmark'), throwsStateError);
    c.sessions.toggle('pair:gpu-0');
    await waitFor(() => c.chat.route != null, 'resume after GPU unpaused');
    expect(c.chat.send('عربي 🚀 "Hello"\ncode'), isNull);
    await waitFor(() => !c.chat.running, 'stream');
    expect(c.homeMessages.last.text, 'answer عربي 🚀 "Hello"\ncode');
    expect((await manage('benchmark'))['metrics']['tokensPerSecond'], 6.5);
    c.cycleNodeRole('pair:gpu-0');
    c.cycleNodeRole('pair:gpu-0');
    expect(c.chat.route, isNull);
    await expectLater(manage('benchmark'), throwsStateError);
    c.cycleNodeRole('pair:gpu-0');
    expect((await manage('benchmark'))['metrics']['tokensPerSecond'], 6.5);
    expect((await manage('stop'))['active'], isNull);
    await waitFor(
        () =>
            c.chat.route == null &&
            c.gpuPool.availableVideoRenderNodes().length == 2,
        'release');
    expect((await manage('delete'))['models'].first['present'], isFalse);
  });
}
