import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/file_workspace_storage.dart';
import 'package:colab_super/core/models/chat_models.dart';
import 'live_chat_test.dart' show waitFor, connect;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global =
      null; // Exercise loopback while mocking only the Keychain channel.
  test('cold reopen resumes same accepted turn using GET only', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final process =
        await Process.start('python3', ['-m', 'backend.tests.chat_fixture']);
    addTearDown(() async {
      process.kill();
      await process.exitCode;
    });
    final args = (await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    String? saved;
    const channel = MethodChannel('colab_super/vault');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return saved;
      saved = call.arguments as String?;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = await FileWorkspaceStorage.open(dir);
    final c = WorkspaceCoordinator(storage: store);
    await c.sessions.connect(args.first, args.last, remember: true);
    await c.sessions.verify('lab:ollama');
    await waitFor(() => c.chat.route != null, 'verify');
    c.chat.choose(c.chat.route);
    final chosen = c.chat.selection!;
    expect(c.chat.send('cold'), isNull);
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    final id = c.homeMessages.last.id;
    await store.save();
    c.dispose();
    expect(await File('${dir.path}/workspace.json').readAsString(),
        isNot(contains(args.last)));
    final next =
        WorkspaceCoordinator(storage: await FileWorkspaceStorage.open(dir));
    addTearDown(next.dispose);
    final other = <String>[];
    await connect(credentials: other);
    await next.sessions.connect(other.first, other.last);
    expect(next.chat.unresolved, id);
    next.sessions.disconnect('lab', manual: false);
    await next.sessions.restore();
    await waitFor(() => next.homeMessages.last.replyStatus == ReplyStatus.done,
        'recovery');
    expect(next.homeMessages, hasLength(2));
    expect(next.chat.selection, chosen);
    expect(next.homeMessages.last.id, id);
    expect(next.homeMessages.last.text, 'البداية cold #1 history=0');
    expect(next.chat.retry(), isNull);
    await waitFor(
        () => next.homeMessages.last.text.isNotEmpty, 'partial retry');
    await next.chat.storage.save();
    final reopened = await FileWorkspaceStorage.open(dir);
    expect(reopened.data.pending.values.single['partial'], 'البداية ');
    expect(reopened.data.messages.last.id, id);
    expect(reopened.data.messages.last.replyStatus, ReplyStatus.done);
    next.sessions.disconnect('lab');
    final resumed = WorkspaceCoordinator(storage: reopened);
    addTearDown(resumed.dispose);
    await resumed.sessions.restore();
    await waitFor(() => resumed.chat.data.pending.isEmpty, 'retry recovered');
    expect(resumed.homeMessages.last.text, 'البداية cold #2 history=0');
    expect(resumed.homeMessages, hasLength(2));
    resumed.sessions.disconnect('lab');
    // Drain the resumed fixture before the older controller writes to the
    // same directory again. This test intentionally uses multiple instances.
    await resumed.retrySave();
    expect(resumed.storageError.value, isNull);
    final before = saved;
    await expectLater(next.sessions.relink('lab', 'http://invalid.example'),
        throwsFormatException);
    expect(saved, before);
    await next.sessions
        .relink('lab', args.first.replaceFirst('127.0.0.1', 'localhost'));
    expect(next.sessions.hosts, contains('lab'));
    expect(saved, contains('localhost'));
    await next.sessions.forget('lab');
    expect(saved, isNull);
    // forget() schedules an asynchronous file save. Do not remove the
    // temporary directory while an atomic rename is still in flight.
    await next.retrySave();
    expect(next.storageError.value, isNull);
  });
}
