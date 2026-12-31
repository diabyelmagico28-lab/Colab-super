import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/runtime/browser_session.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const profiles = DefaultWorkspaceSeeds.browserProfiles;
  test('chat pressure never opens a GPU destination or writes GPU checkpoint',
      () {
    final store = InMemoryWorkspaceStorage();
    final deck = BrowserDeck(store, [profiles.first], chatOnly: true);
    expect(deck.add(profiles[1], profiles[1].initialUrl), isFalse);
    deck.add(profiles.first, 'https://example.org/private');
    deck.add(profiles.first, profiles.first.initialUrl);
    deck.pressure();
    expect(store.data.browserTabs, isEmpty);
    expect(deck.tabs.first.url, profiles.first.initialUrl);
    deck.dispose();
  });
  test('agent rejects isolated accounts and closed tabs', () async {
    for (final p in profiles) {
      final tab = BrowserTab(p, p.initialUrl);
      if (p.isIsolated)
        await expectLater(tab.agent('read', '', 0), throwsStateError);
      tab.dispose();
      await expectLater(tab.agent('click', '', 0), throwsStateError);
    }
  });
}
