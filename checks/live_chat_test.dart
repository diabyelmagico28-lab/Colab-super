import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/models/chat_models.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> waitFor(bool Function() ok, String message) async {
  for (int i = 0; i < 240; i++) {
    if (ok()) return;
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  fail(message);
}

Future<WorkspaceCoordinator> connect(
    {String? offlineMarker,
    List<String>? credentials,
    String fixture = "backend.tests.chat_fixture",
    Map<String, String> extraEnvironment = const {}}) async {
  final p = await Process.start('python3', [
    '-m',
    fixture
  ], environment: {
    "COLAB_NTFY_ENABLED": "0",
    ...extraEnvironment,
    if (offlineMarker != null) 'CHAT_TEST_OFFLINE': offlineMarker
  });
  final errors = p.stderr.transform(utf8.decoder).join();
  addTearDown(() async {
    p.kill();
    await p.exitCode;
    expect(await errors, isNot(contains('Traceback')));
  });
  final parts = (await p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first)
      .split(' ');
  credentials?.addAll(parts);
  final c = WorkspaceCoordinator(storage: InMemoryWorkspaceStorage());
  addTearDown(c.dispose);
  await c.sessions.connect(parts.first, parts.last);
  expect(c.chat.route, isNull);
  expect(c.chat.send('no paid fallback'), isNotNull);
  expect(c.homeMessages, isEmpty);
  await c.sessions.verify('lab:ollama');
  await waitFor(() => c.chat.route != null, 'Ollama verification');
  expect(c.chat.route!.activeModel!.contextTokens, 8192);
  expect(c.gpuPool.totalOnlinePhysicalGpus, 0);
  return c;
}

void main() {
  test('same label different identity leaves A untouched', () async {
    final a = <String>[], b = <String>[];
    final c = await connect(credentials: a);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = '${dir.path}/audit';
    await connect(credentials: b, offlineMarker: marker);
    expect(c.chat.send('identity'), isNull);
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    final key = c.chat.current!.key;
    c.sessions.disconnect('lab');
    await c.sessions.connect(b.first, b.last);
    await waitFor(() => c.sessions.mode('lab:ollama') != null, 'B online');
    expect(File('$marker.events').existsSync(), isFalse);
    expect(c.chat.unresolved, key);
    expect(c.chat.retry(), isNotNull);
    c.sessions.disconnect('lab');
    await c.sessions
        .connect(a.first.replaceFirst('127.0.0.1', 'localhost'), a.last);
    await waitFor(() => c.chat.data.pending.isEmpty, 'restore A');
    expect(c.homeMessages.last.id, key);
    expect(c.homeMessages.last.text, 'البداية identity #1 history=0');
  });
  test('partial retry failure and stop preserve completed history', () async {
    final c = await connect();
    c.chat.send('partial-fail');
    await waitFor(() => !c.chat.running, 'first');
    final old = c.homeMessages.last;
    for (final stop in [false, true]) {
      expect(c.chat.retry(), isNull);
      await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
      expect(c.history(c.currentChatId!).last, same(old));
      if (stop) c.chat.stop();
      await waitFor(() => !c.chat.running, 'failed replacement');
      expect(c.homeMessages.last, same(old));
    }
    expect(c.chat.retry(), isNull);
    await waitFor(() => !c.chat.running, 'replacement');
    expect(c.homeMessages, hasLength(2));
    expect(c.homeMessages.last.text, 'البداية partial-fail #4 history=0');
  });
  test('401 waits for authenticated reconnect without another start', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/auth')..createSync();
    final args = <String>[];
    final c = await connect(offlineMarker: marker.path, credentials: args);
    expect(c.chat.send('auth'), isNull);
    final id = c.chat.current!.key;
    await waitFor(() => !c.chat.running, 'auth pause');
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(c.chat.unresolved, id);
    expect(c.chat.canRetry, isFalse);
    expect(File('${marker.path}.events').readAsStringSync(), '11');
    marker.deleteSync();
    c.sessions.disconnect('lab');
    await c.sessions.connect(args.first, args.last);
    await waitFor(() => c.chat.data.pending.isEmpty, 'resume');
    expect(c.homeMessages, hasLength(2));
    expect(c.homeMessages.last.id, id);
    expect(c.homeMessages.last.text, 'البداية auth #1 history=0');
    expect(File('${marker.path}.starts').readAsStringSync(), '1');
  });

  test(
      'real HTTP stream, per-chat isolation, explicit cloud only and conversation context',
      () async {
    final c = await connect();
    c.sendAgentPreviewMessage('private-agent');
    expect(c.chat.send('first'), isNull);
    expect(c.chat.send('blocked'), isNotNull);
    await waitFor(
        () => c.homeMessages.last.text == 'البداية ', 'partial response');
    final thread = c.conversations.first;
    c.startNewHomeChat();
    expect(c.chat.running, isFalse);
    await waitFor(
        () => c.history(thread.id).last.replyStatus == ReplyStatus.done,
        'background completion');
    expect(c.homeMessages, isEmpty);
    c.openChat(thread);
    expect(c.homeMessages.last.text, 'البداية first #1 history=0');
    expect(c.chat.send('second'), isNull);
    await waitFor(() => !c.chat.running, 'second response');
    expect(c.homeMessages.last.text, 'البداية second #1 history=2');
    c.chat.choose(c.chat.models.firstWhere((n) => n.isCloudApi));
    expect(c.chat.route!.isCloudApi, isTrue);
    c.startNewHomeChat();
    expect(c.chat.route!.isCloudApi, isFalse);
  });
  test(
      'stop retains partial answer; retry sends one fresh request without repeating user',
      () async {
    final c = await connect();
    c.chat.send('stop');
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    final old = c.homeMessages.last.id;
    c.chat.stop();
    await waitFor(() => !c.chat.running, 'stop');
    expect(c.homeMessages.last.replyStatus, ReplyStatus.stopped);
    expect(c.homeMessages.last.text, 'البداية ');
    expect(c.chat.retry(), isNull);
    await waitFor(() => !c.chat.running, 'retry');
    expect(c.homeMessages, hasLength(2));
    expect(c.homeMessages.last.id, isNot(old));
    expect(c.homeMessages.last.text, 'البداية stop #2 history=0');
    expect(c.homeMessages.last.replyStatus, ReplyStatus.done);
  });
  test('failed retry keeps the previous answer without adding a user message',
      () async {
    final c = await connect();
    c.chat.send('preserve');
    await waitFor(() => !c.chat.running, 'first answer');
    final prior = c.homeMessages.last;
    expect(prior.replyStatus, ReplyStatus.done);
    expect(c.chat.retry(), isNull);
    expect(c.history(c.currentChatId!).last, same(prior));
    await waitFor(() => !c.chat.running, 'failed retry');
    expect(c.homeMessages, hasLength(2));
    expect(c.homeMessages.last, same(prior));
    expect(c.chat.note, contains('السابق'));
  });
  test('explicit disconnect preserves partial and ends spinner', () async {
    final c = await connect();
    c.chat.send('stop');
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    c.sessions.disconnect('lab');
    expect(c.chat.running, isFalse);
    expect(c.homeMessages.last.replyStatus, ReplyStatus.interrupted);
    expect(c.homeMessages.last.text, 'البداية ');
    expect(c.chat.retry(), isNotNull);
  });
  for (final fault in ['drop', 'ack', 'all-acks']) {
    test('recover $fault without duplicate prompt, text or generation',
        () async {
      final c = await connect();
      final notes = <String>{};
      c.addListener(() {
        final note = c.chat.current?.note;
        if (note != null) notes.add(note);
      });
      c.chat.send(fault);
      await waitFor(() => !c.chat.running, 'recovery');
      expect(c.homeMessages, hasLength(2));
      expect(c.homeMessages.last.replyStatus, ReplyStatus.done);
      expect(c.homeMessages.last.text, 'البداية $fault #1 history=0');
      expect(notes.join(), contains(fault == 'drop' ? 'HTTP' : 'تأكيد'));
    });
  }
}
