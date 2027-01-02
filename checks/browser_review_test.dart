import 'package:flutter/services.dart';
import 'package:colab_super/core/runtime/browser_session.dart';
import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'package:colab_super/core/storage/phone_profile.dart';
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

  test('independent tabs retain only opaque restoration identifiers', () {
    final storage = InMemoryWorkspaceStorage();
    final deck = BrowserDeck(storage, profiles);
    addTearDown(deck.dispose);
    deck.add(profiles[1], 'https://colab.research.google.com/drive/First');
    deck.add(profiles[1], 'https://colab.research.google.com/drive/Second');
    final rows = storage.data.browserTabs;
    final ids = rows.map((r) => r['routeId']).toList();
    expect(ids, everyElement(matches(r'^[a-f0-9]{32}$')));
    expect(ids.toSet(), hasLength(2));
    final restored = BrowserDeck(storage, profiles);
    addTearDown(restored.dispose);
    restored.checkpoint();
    expect(storage.data.browserTabs.map((r) => r['routeId']), ids);
    expect(rows.toString(), isNot(contains('First')));
    expect(rows.toString(), isNot(contains('Second')));
  });

  test(
    'old, malformed and duplicate checkpoint IDs never select another tab',
    () {
      final store = InMemoryWorkspaceStorage();
      const duplicate = '1234567890abcdef1234567890abcdef';
      store.data.browserTabs.addAll([
        {'profile': profiles[1].id, 'site': 'colab', 'routeId': duplicate},
        {'profile': profiles[1].id, 'site': 'kaggle', 'routeId': duplicate},
        {'profile': profiles[2].id, 'site': 'colab', 'routeId': '../invalid'},
        {'profile': profiles[2].id, 'site': 'kaggle'},
      ]);
      final copy = InMemoryWorkspaceStorage();
      copy.data.browserTabs.addAll(
        decodeWorkspace(encodeWorkspace(store.data)).browserTabs,
      );
      final deck = BrowserDeck(copy, profiles, owner: PhoneProfile.two);
      addTearDown(deck.dispose);
      final args = deck.tabs
          .map((tab) => tab.pageArguments(PhoneProfile.two) as Map)
          .toList();
      expect(args.map((v) => v['profile']), [
        'p2.browser-isolated-1',
        'p2.browser-isolated-1',
        'p2.browser-isolated-2',
        'p2.browser-isolated-2',
      ]);
      expect(args.map((v) => v['checkpoint']).toSet(), hasLength(4));
      expect(args.map((v) => v['restore']), [true, false, false, false]);
    },
  );

  test(
    'a native provider redirect is checkpointed and eviction retains its ID',
    () async {
      final storage = InMemoryWorkspaceStorage();
      final deck = BrowserDeck(storage, profiles);
      addTearDown(deck.dispose);
      deck.add(profiles[1], BrowserDeck.sites['colab']!);
      final tab = deck.current;
      const id = 931;
      const channel = MethodChannel('colab_super/tab/931');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => true);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tab.attach(id);
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          const MethodCall('state', {
            'status': 'ready',
            'host': 'www.kaggle.com',
            'back': true,
            'forward': false,
          }),
        ),
        null,
      );
      expect(storage.data.browserTabs.single['site'], 'kaggle');
      final checkpoint = tab.routeId;
      deck.add(profiles[2], BrowserDeck.sites['colab']!);
      deck.pressure();
      expect(tab.resident, isFalse);
      expect(tab.pageArguments(PhoneProfile.one), {
        'profile': profiles[1].id,
        'checkpoint': checkpoint,
        'restore': true,
      });
      expect(tab.url, BrowserDeck.sites['kaggle']!);
    },
  );

  test('explicit close revokes only the selected partition and route ID',
      () async {
    final store = InMemoryWorkspaceStorage();
    final deck = BrowserDeck(store, profiles, owner: PhoneProfile.three);
    addTearDown(deck.dispose);
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(BrowserBridge.control, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(BrowserBridge.control, null));
    deck.add(profiles[1], BrowserDeck.sites['colab']!);
    final first = deck.current.routeId;
    deck.add(profiles[2], BrowserDeck.sites['kaggle']!);
    final second = deck.current.routeId;
    deck.close();
    await Future<void>.delayed(Duration.zero);
    expect(calls.single.method, 'forgetCheckpoint');
    expect(calls.single.arguments, {
      'profile': 'p3.browser-isolated-2', 'checkpoint': second
    });
    expect(store.data.browserTabs.single['routeId'], first);
  });

  test('explicit navigation sent to an evicted tab wins over stored route',
      () async {
    final tab = BrowserTab(profiles[1], BrowserDeck.sites['colab']!);
    addTearDown(tab.dispose);
    tab.evict();
    // Explicit navigation was requested before the view could remount.
    const address = 'https://colab.research.google.com/drive/new-note';
    await tab.command('load', address);
    expect(tab.restoreCheckpoint, isFalse);
    tab.resident = true;
    const channel = MethodChannel('colab_super/tab/932');
    final sent = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (m) async {
      sent.add(m);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tab.attach(932);
    await Future<void>.delayed(Duration.zero);
    expect(sent.single.method, 'load');
    expect(sent.single.arguments, address);
  });
}
