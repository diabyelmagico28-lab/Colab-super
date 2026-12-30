import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/models/chat_models.dart';
import 'live_chat_test.dart' show connect, waitFor;

void main() {
  test('deleting during streaming cannot resurrect the removed thread',
      () async {
    final c = await connect();
    c.chat.send('delete');
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    final id = c.currentChatId!;
    c.chat.deleteThread(id);
    expect(c.homeMessages, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 850));
    expect(c.history(id), isEmpty);
    expect(c.conversations.where((x) => x.id == id), isEmpty);
  });
  test('stop and immediate send isolate final result', () async {
    final c = await connect();
    c.chat.send('stop');
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    c.chat.stop();
    await waitFor(() => !c.chat.running, 'stop confirmation');
    expect(c.chat.send('next'), isNull);
    await waitFor(() => !c.chat.running, 'second');
    expect(c.homeMessages.last.replyStatus, ReplyStatus.done);
    expect(c.homeMessages.last.text, 'البداية next #1 history=0');
  });
}
