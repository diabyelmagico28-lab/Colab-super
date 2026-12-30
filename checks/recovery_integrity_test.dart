import 'package:colab_super/core/state/live_chat.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'package:colab_super/core/models/chat_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'live_chat_test.dart' show connect, waitFor;

void main() {
  test('invalid pending metadata never breaks opening a saved thread', () {
    final d = WorkspaceData();
    d
        .beginTurn('saved')
        .add(const PreviewMessage(id: 'u', text: 'saved', isUser: true));
    d.pending[d.current!] = {'host': 42, 'key': 'broken', 'cursor': -1};
    final restored = decodeWorkspace(encodeWorkspace(d));
    expect(restored.pending, isEmpty);
    expect(restored.messages.single.text, 'saved');
  });
  test('a different request fingerprint cannot replace an interrupted reply',
      () async {
    final c = await connect();
    c.chat.send('original');
    await waitFor(() => c.homeMessages.last.text.isNotEmpty, 'partial');
    final api = c.sessions.lookup('lab')!;
    final model = c.chat.route!;
    final store = InMemoryWorkspaceStorage();
    final data = store.data;
    final id = c.homeMessages.last.id;
    data.beginTurn('mismatch').addAll([
      const PreviewMessage(id: 'u', text: 'different', isUser: true),
      PreviewMessage(
          id: id,
          text: '',
          isUser: false,
          replyStatus: ReplyStatus.interrupted,
          modelKey: c.chat.key(model))
    ]);
    data.pending[data.current!] = {
      'host': 'lab',
      'identity': api.api.identity('lab'),
      'epoch': api.epoch,
      'cursor': 0,
      'key': id,
      'slot': id,
      'model': c.chat.key(model),
      'label': model.label,
      'fingerprint': '0' * 64
    };
    final copy = LiveChat(c.sessions, store, () {}, () {}, () => {});
    addTearDown(copy.dispose);
    copy.syncConnections();
    await waitFor(() => data.pending.isEmpty, 'settled');
    expect(data.messages.last.replyStatus, ReplyStatus.interrupted);
    expect(data.messages.last.text, isEmpty);
  });
  test('a new host cannot overwrite an unresolved turn', () async {
    final c = await connect();
    final data = c.chat.data;
    data.beginTurn('unresolved').addAll([
      const PreviewMessage(id: 'u', text: 'unresolved', isUser: true),
      const PreviewMessage(
          id: 'old',
          text: 'partial',
          isUser: false,
          replyStatus: ReplyStatus.interrupted)
    ]);
    data.pending[data.current!] = {'key': 'old', 'host': 'other'};
    expect(c.chat.send('next'), isNotNull);
    expect(c.chat.canRetry, isFalse);
    expect(data.pending[data.current!]!['key'], 'old');
    expect(c.homeMessages, hasLength(2));
    c.chat.abandonRecovery('another');
    expect(c.chat.unresolved, 'old');
    c.chat.abandonRecovery('old');
    expect(c.chat.unresolved, isNull);
    expect(c.homeMessages.last.text, 'partial');
  });
}
