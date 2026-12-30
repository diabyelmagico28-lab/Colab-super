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

Future<WorkspaceCoordinator> connect({String? offlineMarker}) async {
  final p = await Process.start('python3', [
    '-m',
    'backend.tests.chat_fixture'
  ], environment: {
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
