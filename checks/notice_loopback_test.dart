import 'package:colab_super/core/models/chat_models.dart';
import 'package:colab_super/core/runtime/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'live_chat_test.dart' show connect, waitFor;

void main() {
  test('invalid optional ntfy configuration is visible without blocking chat',
      () async {
    final c = await connect(extraEnvironment: {
      'COLAB_NTFY_ENABLED': '1',
      'COLAB_NTFY_URL': 'https://notice.fixture.invalid/short',
      'COLAB_NTFY_TOKEN': 'fixture-only-placeholder-token',
    });
    expect(c.sessions.remoteNotices['lab']?.state, 'invalid_config');
    expect(
        c.diagnostics.entries
            .any((x) => x.code == DiagnosticCode.noticeUnavailable),
        isTrue);
    expect(c.chat.send('invalid-notice'), isNull);
    await waitFor(() => !c.chat.running, 'chat still completes');
    expect(c.homeMessages.last.replyStatus, ReplyStatus.done);
    expect(c.sessions.remoteNotices['lab']?.state, 'invalid_config');
    c.sessions.disconnect('lab');
    expect(c.sessions.remoteNotices, isEmpty);
  });

  test('actual local TLS rejection reaches Flutter via existing device stream',
      () async {
    final c = await connect(fixture: 'backend.tests.notice_fixture');
    expect(c.sessions.remoteNotices['lab']?.state, 'ready');
    expect(c.chat.send('notice-check'), isNull);
    await waitFor(() => !c.chat.running, 'chat still completes');
    expect(c.homeMessages.last.replyStatus, ReplyStatus.done);
    expect(c.homeMessages.last.text, 'البداية notice-check #1 history=0');
    await waitFor(
        () => c.sessions.remoteNotices['lab']?.state == 'delivery_failed',
        'notice status update');
    final notice = c.sessions.remoteNotices['lab']!;
    expect(notice.lastError, 'auth');
    expect(notice.failed, 1);
    expect(notice.delivered, 0);
    expect(
        c.diagnostics.entries
            .any((x) => x.code == DiagnosticCode.noticeUnavailable),
        isTrue);
    c.sessions.disconnect('lab');
    expect(c.sessions.remoteNotices, isEmpty);
  });
}
