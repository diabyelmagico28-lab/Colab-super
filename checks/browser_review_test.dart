import 'package:flutter/services.dart';
import 'package:colab_super/core/runtime/browser_session.dart';
import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const profiles = DefaultWorkspaceSeeds.browserProfiles;
  test('checkpoint chooses the host, never a domain in a query', () {
    final storage = InMemoryWorkspaceStorage();
    final deck = BrowserDeck(storage, profiles);
    addTearDown(deck.dispose);
    deck.add(profiles[1], 'https://colab.research.google.com/?q=kaggle.com');
    final restored = BrowserDeck(storage, profiles);
    addTearDown(restored.dispose);
    expect(restored.current.url, BrowserDeck.sites['colab']);
  });

  test('a repeated close after the last tab is harmless', () {
    final deck = BrowserDeck(InMemoryWorkspaceStorage(), profiles);
    addTearDown(deck.dispose);
    deck.add(profiles[1], BrowserDeck.sites['kaggle']!);
    deck.close();
    deck.close();
    expect(deck.tabs, isEmpty);
    expect(deck.visible, isFalse);
  });

  test('Kaggle apex navigation survives eviction from a Colab tab', () async {
    final tab = BrowserTab(profiles[1], BrowserDeck.sites['colab']!);
    addTearDown(tab.dispose);
    const channelId = 912;
    const channel = MethodChannel('colab_super/tab/912');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tab.attach(channelId);
    await tab.command('load', 'https://kaggle.com/code');
    tab.evict();
    expect(tab.url, BrowserDeck.sites['kaggle']);
  });
}
