import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/state/live_chat.dart';
import 'package:colab_super/core/models/chat_models.dart';
import 'live_chat_test.dart' show connect;

void main() {
  test('trusted host survives address change and excludes other providers',
      () async {
    final c = await connect();
    final n = c.chat.route!;
    final key = c.chat.key(n);
    final changed =
        c.chat.key(n.copyWith(endpointUrl: 'https://changed.invalid'));
    final other = c.chat.key(c.chat.models.firstWhere((m) => m.isCloudApi));
    expect(key, changed);
    expect(key, isNot(other));
    final t = <PreviewMessage>[];
    for (int i = 0; i < 14; i++) {
      t.add(PreviewMessage(id: 'u$i', text: 'question', isUser: true));
      t.add(PreviewMessage(
          id: 'a$i',
          text: 'answer',
          isUser: false,
          replyStatus: ReplyStatus.done,
          modelKey: key));
    }
    expect(chatHistory(t, 'next', changed, 36000), hasLength(21));
    expect(chatHistory(t, 'next', other, 36000), hasLength(1));
  });
}
