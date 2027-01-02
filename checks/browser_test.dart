import 'dart:async';
import 'package:colab_super/app/app.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/storage/workspace_codec.dart';
import 'package:colab_super/features/browser/presentation/browser_tabs.dart';
import 'package:colab_super/features/browser/presentation/browser_profiles_panel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const profiles = DefaultWorkspaceSeeds.browserProfiles;
  const channel = MethodChannel('colab_super/tab/82');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late BrowserTab tab;
  late InMemoryWorkspaceStorage storage;
  late WorkspaceCoordinator c;
  setUp(() {
    storage = InMemoryWorkspaceStorage();
    c = WorkspaceCoordinator(storage: storage);
    tab = BrowserTab(profiles[1], profiles[1].initialUrl);
  });
  tearDown(() {
    if (!tab.closed) tab.dispose();
    c.dispose();
    for (final m in [
      BrowserBridge.control,
      channel,
      SystemChannels.platform_views
    ]) {
      messenger.setMockMethodCallHandler(m, null);
    }
  });
  Future<void> event(Object? args) async {
    final bytes = channel.codec.encodeMethodCall(MethodCall('state', args));
    await messenger.handlePlatformMessage(channel.name, bytes, null);
  }

  Map<String, dynamic> state(String status) =>
      {'host': 'example.com', 'status': status, 'back': true, 'forward': false};
  Future<void> panel(WidgetTester t, {bool isolated = true}) async {
    await t.pumpWidget(MaterialApp(
        home: BrowserHost(
            coordinator: c,
            child: Scaffold(
                body: SingleChildScrollView(
                    child: BrowserProfilesPanel(
                        coordinator: c,
                        showIsolated: isolated,
                        cardBg: Colors.white,
                        border: Colors.grey,
                        primaryText: Colors.black,
                        secondaryText: Colors.black))))));
    await t.pumpAndSettle();
  }

  test('reject unsafe URLs and interactive Google login before dispatch', () {
    expect(BrowserBridge.valid('https://www.kaggle.com/code'), isTrue);
    for (final url in [
      '',
      'file:///tmp',
      'http://example.org',
      'https://a:b@x.com',
      'javascript:void(0)',
      'https://accounts.google.com/signin',
      'https://accounts.google.com./o/oauth2/auth'
    ]) {
      expect(BrowserBridge.valid(url), isFalse, reason: url);
    }
  });
  testWidgets('duplicate in-flight navigation is coalesced', (t) async {
    final reply = Completer<bool>();
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (m) async {
      calls++;
      return reply.future;
    });
    tab.attach(82);
    final second = tab.command('load', tab.url);
    reply.complete(true);
    await second;
    await t.pump();
    expect(calls, 1);
  });
  testWidgets(
      'timeout, malformed callback, HTTP error and process loss stay visible',
      (t) async {
    final reply = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (m) async => reply.future);
    tab.attach(82);
    await t.pump(const Duration(seconds: 11));
    expect(tab.status, 'timeout');
    reply.complete(true);
    await t.pump();
    for (final input in [null, {}, [], state('unknown')]) {
      await event(input);
      expect(tab.status, 'failed');
    }
    for (final value in ['http', 'failed', 'terminated', 'stopped']) {
      await event(state(value));
      expect(tab.status, value);
    }
    tab.dispose();
    await event(state('ready'));
    expect(tab.status, 'stopped');
  });
  testWidgets('late acknowledgement cannot overwrite terminated state',
      (t) async {
    final reply = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (m) async => reply.future);
    tab.attach(82);
    await event(state('terminated'));
    reply.complete(false);
    await t.pump();
    expect(tab.status, 'terminated');
  });
  testWidgets('close during clear still revokes only selected runtime link',
      (t) async {
    final a = profiles[1].id, b = profiles[2].id;
    storage.data.browserDevices[a] = {'dual:${'a' * 64}'};
    storage.data.browserDevices[b] = {'remote:${'b' * 64}'};
    final reply = Completer<bool>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(BrowserBridge.control, (m) async {
      calls.add(m);
      return reply.future;
    });
    await panel(t);
    await t.tap(find.text('مسح بيانات المتصفح').first);
    await t.pumpAndSettle();
    await t.tap(find.text('مسح'));
    await t.pumpAndSettle();
    expect(calls.single.arguments, a);
    await t.pumpWidget(const SizedBox());
    reply.complete(true);
    await t.pump();
    expect(c.browserDevices(a), isEmpty);
    expect(c.browserDevices(b), isNotEmpty);
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'unsupported device fails closed and system browser uses fixed site',
      (t) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(BrowserBridge.control, (m) async {
      calls.add(m);
      if (m.method == 'available') throw PlatformException(code: 'unsupported');
      return true;
    });
    await panel(t, isolated: false);
    await t.tap(find.text('فتح المتصفح'));
    await t.pumpAndSettle();
    expect(find.textContaining('يتطلب iOS'), findsOneWidget);
    expect(find.byType(UiKitView), findsNothing);
    await t.tap(find.text('Safari داخل التطبيق · chat'));
    await t.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(find.textContaining('Done'), findsOneWidget);
    await t.tap(find.text('متابعة في Safari'));
    await t.pumpAndSettle();
    expect(calls.map((m) => m.arguments), [profiles.first.id, 'chat']);
    expect(calls.last.method, 'safari');
  });
  test('malformed and conflicting saved links never merge profiles', () {
    final data = jsonDecode(encodeWorkspace(storage.data));
    for (final links in [
      null,
      [],
      {
        'browser-chat': ['dual:${'a' * 64}']
      },
      {
        profiles[1].id: [1]
      },
      {
        profiles[1].id: ['dual:${'a' * 64}'],
        profiles[2].id: ['dual:${'b' * 64}']
      }
    ]) {
      data['browserDevices'] = links;
      expect(decodeWorkspace(jsonEncode(data)).browserDevices, isEmpty);
    }
  });
  testWidgets(
      'panel opens the requested iOS storage profile and manages two tabs',
      (t) async {
    final created = <String>[];
    final loads = <String>[];
    final released = <int>[];
    final channels = <MethodChannel>[];
    addTearDown(() {
      for (final m in channels) {
        messenger.setMockMethodCallHandler(m, null);
      }
    });
    messenger.setMockMethodCallHandler(
        BrowserBridge.control, (m) async => m.method == 'available');
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (m) async {
      if (m.method == 'create') {
        final args = m.arguments;
        expect(args['viewType'], 'colab_super/page');
        final params = const StandardMessageCodec().decodeMessage(
            ByteData.sublistView(args['params'] as Uint8List)) as Map;
        expect(params.keys,
            unorderedEquals(['profile', 'checkpoint', 'restore']));
        expect(params['checkpoint'], matches(r'^[a-f0-9]{32}$'));
        expect(params['restore'], isFalse);
        created.add(params['profile'] as String);
        final page = MethodChannel('colab_super/tab/${args['id']}');
        channels.add(page);
        messenger.setMockMethodCallHandler(page, (call) async {
          if (call.method == 'load') loads.add(call.arguments as String);
          return true;
        });
      } else if (m.method == 'dispose') {
        released.add(m.arguments as int);
      }
      return null;
    });
    await panel(t);
    await t.tap(find.text('فتح Colab هنا').first);
    await t.pumpAndSettle();
    expect(created, [profiles[1].id]);
    await messenger.handlePlatformMessage(
        SystemChannels.navigation.name,
        SystemChannels.navigation.codec
            .encodeMethodCall(const MethodCall('popRoute')),
        null);
    await t.pumpAndSettle();
    expect(released, isEmpty,
        reason: 'Back must keep the same native view alive');
    expect(find.byTooltip('استعادة المتصفح'), findsOneWidget);
    await t.tap(find.byTooltip('استعادة المتصفح'));
    await t.pumpAndSettle();
    expect(find.textContaining('الرجوع يصغّر'), findsOneWidget);
    expect(created, [profiles[1].id]);
    expect(loads.single, 'https://colab.research.google.com/');
    await t.tap(find.text('Kaggle'));
    await t.pumpAndSettle();
    expect(loads.last, 'https://www.kaggle.com/code');
    await t.tap(find.byTooltip('تبويب جديد'));
    await t.pumpAndSettle();
    await t.tap(find.text(profiles[2].label));
    await t.pumpAndSettle();
    expect(created, [profiles[1].id, profiles[2].id]);
    await t.tap(find.byTooltip('تصغير'));
    await t.pumpAndSettle();
    expect(released, isEmpty);
    await t.tap(find.byTooltip('استعادة المتصفح'));
    await t.pumpAndSettle();
    expect(created, hasLength(2));
    await t.tap(find.byTooltip('إغلاق التبويب'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('إغلاق التبويب'));
    await t.pumpAndSettle();
    expect(released.toSet(), hasLength(2));
    expect(t.takeException(), isNull);
  });
  test('clear is exclusive and failure keeps the previous mapping', () async {
    final id = profiles[1].id;
    storage.data.browserDevices[id] = {'dual:${'a' * 64}'};
    final pending = Completer<void>();
    final first = c.clearProfile(id, () => pending.future);
    await expectLater(c.clearProfile(id, () async {}), throwsStateError);
    expect(c.setBrowserDevices(id, {}), isFalse);
    pending.completeError(StateError('busy'));
    await expectLater(first, throwsStateError);
    expect(c.browserDevices(id), isNotEmpty);
  });
  test(
      'verified GPU links survive endpoint changes and reject another server with same label',
      () async {
    Future<List<String>> fixture({String? reuse, String? marker}) async {
      final p = await Process.start('python3', [
        '-m',
        'backend.tests.fixture'
      ], environment: {
        if (reuse != null) 'BROWSER_TEST_SECRET': reuse,
        if (marker != null) 'CARD_TEST': marker
      });
      final errors = p.stderr.transform(utf8.decoder).join();
      addTearDown(() async {
        p.kill();
        await p.exitCode;
        expect(await errors, isNot(contains('Traceback')));
      });
      return (await p.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first)
          .split(' ');
    }

    final a = await fixture(), b = await fixture();
    final sessions = c.sessions;
    final one = profiles[1].id, two = profiles[2].id;
    Set<String> keys(String host) => sessions.nodes
        .where((n) => n.hostGroupId == host)
        .map((n) => sessions.roleKey(n)!)
        .toSet();
    await sessions.connect(a[1], a[0]);
    await sessions.connect(a[2], a[0]);
    final originalEpoch = sessions.lookup('dual')!.epoch;
    final pair = keys('dual'), remote = keys('remote');
    expect(pair, hasLength(2));
    expect(c.setBrowserDevices(profiles.first.id, pair), isFalse);
    expect(c.setBrowserDevices(one, {...pair, ...remote}), isFalse);
    expect(c.setBrowserDevices(one, pair), isTrue);
    expect(c.setBrowserDevices(two, pair), isFalse);
    expect(c.setBrowserDevices(two, remote), isTrue);
    final saved = encodeWorkspace(storage.data);
    for (final private in [a.first, a[1], 'GPU-first']) {
      expect(saved.contains(private), isFalse);
    }
    expect(decodeWorkspace(saved).browserDevices[one], pair);
    sessions.disconnect('dual');
    await expectLater(
        sessions.connect(b[1], a[0], expected: 'dual'), throwsFormatException);
    expect(sessions.lookup('dual'), isNull);
    await sessions.connect(b[1], b[0]);
    expect(keys('dual').intersection(c.browserDevices(one)), isEmpty);
    expect(c.setBrowserDevices(one, pair), isFalse);
    sessions.disconnect('dual');
    await sessions.connect(a[1].replaceFirst('127.0.0.1', 'localhost'), a[0]);
    expect(keys('dual'), c.browserDevices(one));
    expect(sessions.lookup('dual')!.epoch, originalEpoch);
    sessions.disconnect('dual');
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/hardware')
      ..writeAsStringSync('replacement');
    final replacement = await fixture(reuse: a.first, marker: marker.path);
    await sessions.connect(replacement[1], a.first, expected: 'dual');
    expect(keys('dual').intersection(pair), hasLength(1));
    expect(c.setBrowserDevices(one, pair), isFalse);
    expect(c.browserDevices(one), pair);
    sessions.disconnect('dual');
    final restarted = await fixture(reuse: a.first);
    await sessions.connect(restarted[1], a.first, expected: 'dual');
    expect(sessions.lookup('dual')!.epoch, isNot(originalEpoch));
    expect(keys('dual'), pair);
    expect(c.browserDevices(one), pair);
    await sessions.reserve('dual', [0]);
    expect(sessions.reserved('dual'), isTrue);
    await sessions.release('dual');
    expect(c.setBrowserDevices(one, {}), isTrue);
    expect(c.browserDevices(two), remote);
    expect(sessions.hosts, contains('remote'));
  });
  test('server disconnect, malformed hello and HTTP failure create no binding',
      () async {
    for (final mode in ['empty', 'invalid', '503', 'drop']) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      try {
        server.listen((r) async {
          expect(r.headers.value('authorization'), isNull);
          if (mode == 'drop') {
            final socket = await r.response.detachSocket(writeHeaders: false);
            socket.destroy();
            return;
          }
          if (mode == '503') r.response.statusCode = 503;
          if (mode == 'invalid') r.response.write('{');
          await r.response.close();
        });
        await expectLater(
            c.sessions.connect('http://127.0.0.1:${server.port}', 'x' * 32),
            throwsA(anyOf(isA<FormatException>(), isA<HttpException>(),
                isA<SocketException>())));
        expect(c.sessions.active, isFalse);
        expect(c.browserDevices(profiles[1].id), isEmpty);
      } finally {
        await server.close(force: true);
      }
    }
  });
  test(
      'native browser stays in app and partitions each WebKit profile before construction',
      () {
    final swift = File('native/AppDelegate.swift').readAsStringSync();
    final ids = RegExp(r'"browser-(?:chat|isolated-[12])": "([A-F0-9-]{36})"')
        .allMatches(swift)
        .map((m) => m[1])
        .toSet();
    expect(ids, hasLength(3));
    final config = swift.indexOf(
        'config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)');
    expect(config, greaterThan(0));
    expect(swift.indexOf('web = WKWebView(frame:'), greaterThan(config));
    expect(swift, contains('WKWebsiteDataStore.remove(forIdentifier: id)'));
    expect(swift.contains('UIApplication.shared.open('), isFalse);
    expect(swift, isNot(contains('nonPersistent(')));
    expect(swift, isNot(contains('httpCookieStore')));
    expect(swift, contains('guard #available(iOS 17.0, *)'));
    expect(swift, contains('SFSafariViewController(url: url)'));
    expect(swift, isNot(contains('evaluateJavaScript')));
    expect(swift, isNot(contains('WKWebsiteDataStore.default')));
  });
  testWidgets('a rebuilt platform view starts even while the old handle waits',
      (t) async {
    final reply = Completer<bool>();
    const replacement = MethodChannel('colab_super/tab/83');
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async => reply.future);
    messenger.setMockMethodCallHandler(replacement, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(replacement, null));
    tab.attach(82);
    tab.attach(83);
    reply.complete(false);
    await t.pump();
    expect(calls, hasLength(1));
    expect(tab.status, 'loading');
  });
  test(
      'device binding is durably detached before native deletion can be interrupted',
      () async {
    final id = profiles[1].id;
    storage.data.browserDevices[id] = {'dual:${'a' * 64}'};
    late WorkspaceData checkpoint;
    await c.clearProfile(id, () async {
      checkpoint = decodeWorkspace(encodeWorkspace(storage.data));
    });
    expect(checkpoint.browserDevices.containsKey(id), isFalse);
  });
  test('unknown clear outcome cannot leave new login paired to old GPU',
      () async {
    final id = profiles[1].id;
    storage.data.browserDevices[id] = {'dual:${'a' * 64}'};
    await expectLater(
        c.clearProfile(id, () async {
          throw TimeoutException('unknown');
        }),
        throwsA(isA<TimeoutException>()));
    expect(c.browserDevices(id), isEmpty);
  });
  testWidgets(
      'Safari warns before Colab and cancellation never starts a shared session',
      (t) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(BrowserBridge.control, (m) async {
      calls.add(m);
      return true;
    });
    await panel(t);
    final button = find.text('Safari داخل التطبيق · colab');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.textContaining('مشتركة'), findsOneWidget);
    expect(find.textContaining('الرابط والرمز'), findsWidgets);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
    expect(calls, isEmpty);
  });
  testWidgets(
      'RTL app minimizes to chat, survives memory pressure and restores after process termination',
      (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final pages = <MethodChannel>[], actions = <String>[], released = <int>[];
    addTearDown(() {
      for (final page in pages) {
        messenger.setMockMethodCallHandler(page, null);
      }
    });
    messenger.setMockMethodCallHandler(
        BrowserBridge.control, (m) async => true);
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (m) async {
      if (m.method == 'create') {
        final page = MethodChannel('colab_super/tab/${m.arguments['id']}');
        pages.add(page);
        messenger.setMockMethodCallHandler(page, (call) async {
          actions.add(call.method);
          return true;
        });
      } else if (m.method == 'dispose') {
        released.add(m.arguments as int);
      }
      return null;
    });
    Future<void> press(Finder finder) async {
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    await t.pumpWidget(ColabSuperApp(storage: storage));
    await t.pumpAndSettle();
    await press(find.byTooltip('المزيد'));
    await press(find.text('المتصفح المعزول'));
    await press(find.text('فتح Colab هنا').first);
    await press(find.byTooltip('تبويب جديد'));
    await press(find.text(profiles[2].label));
    await press(find.byTooltip('تصغير'));
    expect(find.text('كيف يمكنني مساعدتك؟'), findsOneWidget);
    expect(released, isEmpty);
    await messenger.handlePlatformMessage(
        SystemChannels.system.name,
        SystemChannels.system.codec.encodeMessage({'type': 'memoryPressure'}),
        null);
    await t.pumpAndSettle();
    expect(released, hasLength(1));
    expect(pages.last.name, isNot('colab_super/tab/${released.single}'));
    await messenger.handlePlatformMessage(
        pages.last.name,
        pages.last.codec
            .encodeMethodCall(MethodCall('state', state('terminated'))),
        null);
    await press(find.byTooltip('استعادة المتصفح'));
    expect(actions, ['load', 'load', 'recover']);
    expect(pages, hasLength(2));
    await press(find.byTooltip('تصغير'));
    final saved = encodeWorkspace(storage.data);
    expect(saved, isNot(contains('https://colab.research.google.com')));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(released, hasLength(2));
    final reopened = InMemoryWorkspaceStorage();
    reopened.data.browserTabs.addAll(decodeWorkspace(saved).browserTabs);
    await t.pumpWidget(ColabSuperApp(storage: reopened));
    await t.pumpAndSettle();
    expect(pages, hasLength(2));
    await press(find.byTooltip('استعادة المتصفح'));
    expect(pages, hasLength(3));
    expect(actions.last, 'restore');
    expect(find.text(profiles[2].label.split(' · ').first), findsOneWidget);
    await press(find.byTooltip('إغلاق التبويب'));
    await press(find.byTooltip('إغلاق التبويب'));
    expect(reopened.data.browserTabs, isEmpty);
    expect(t.takeException(), isNull);
  });
  testWidgets('termination overrides pending acknowledgement on resume',
      (t) async {
    final deck = c.browserDeck;
    final ack = Completer<bool>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (m) async {
      calls.add(m.method);
      if (m.method == 'load') return ack.future;
      return true;
    });
    deck.add(profiles[1], profiles[1].initialUrl);
    deck.current.attach(82);
    deck.minimize();
    await event(state('terminated'));
    deck.select(0);
    ack.complete(false);
    await t.pump();
    expect(calls, ['load', 'recover']);
    expect(deck.current.status, isNot('failed'));
  });
  test(
      'native clear checks removal before success and only addresses the selected store',
      () {
    final source = File('native/AppDelegate.swift').readAsStringSync();
    final block = source.substring(
        source.indexOf(
            'case "clear":', source.indexOf('class ProfileBrowserFactory')),
        source.indexOf('  func createArgsCodec'));
    expect('WKWebsiteDataStore.remove(forIdentifier: id)'.allMatches(block),
        hasLength(1));
    expect(block.lastIndexOf('allDataStoreIdentifiers'),
        greaterThan(block.indexOf('remove(forIdentifier: id)')));
    expect(block.lastIndexOf('allDataStoreIdentifiers'),
        lessThan(block.lastIndexOf('reply(true)')));
    expect(block, isNot(contains('removeData(')));
  });
  test(
      'minimized tabs must close before wiping their store and cannot block another account',
      () async {
    c.browserDeck.add(profiles[1], profiles[1].initialUrl);
    c.browserDeck.minimize();
    var count = 0;
    Future<void> clear() async {
      count++;
    }

    await expectLater(c.clearProfile(profiles[1].id, clear), throwsStateError);
    await c.clearProfile(profiles[2].id, clear);
    expect(count, 1);
    c.browserDeck.close();
    await c.clearProfile(profiles[1].id, clear);
    expect(count, 2);
  });
  testWidgets(
      'memory pressure with same-frame tab selection reattaches the released channel',
      (t) async {
    final pages = <MethodChannel>[];
    addTearDown(() {
      for (final m in pages) {
        messenger.setMockMethodCallHandler(m, null);
      }
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (m) async {
      if (m.method == 'create') {
        final page = MethodChannel('colab_super/tab/${m.arguments['id']}');
        pages.add(page);
        messenger.setMockMethodCallHandler(page, (call) async => true);
      }
      return null;
    });
    await panel(t);
    final deck = c.browserDeck;
    deck.add(profiles[1], profiles[1].initialUrl);
    deck.add(profiles[2], profiles[2].initialUrl);
    await t.pumpAndSettle();
    expect(pages, hasLength(2));
    final stale = deck.tabs.first.attachCurrent;
    deck.pressure();
    deck.select(0);
    await t.pumpAndSettle();
    stale(9981);
    await deck.current.command('reload');
    expect(deck.current.status, isNot('failed'));
    expect(pages, hasLength(3));
  });
  test(
      'only site selector is checkpointed, never private notebook URL or form state',
      () async {
    final deck = c.browserDeck;
    expect(deck.add(profiles.first, profiles.first.initialUrl), isFalse);
    expect(
        deck.add(profiles[1],
            'https://colab.research.google.com/drive/private-note?q=private-form'),
        isTrue);
    for (var i = 1; i < 6; i++) {
      expect(deck.add(profiles[2], profiles[2].initialUrl), isTrue);
    }
    expect(deck.add(profiles[2], profiles[2].initialUrl), isFalse);
    final snapshot = encodeWorkspace(storage.data);
    expect(snapshot.contains('private-note'), isFalse);
    expect(snapshot.contains('private-form'), isFalse);
    final decoded = decodeWorkspace(snapshot);
    expect(decoded.browserTabs.first['site'], 'colab');
    expect(decoded.browserTabs, hasLength(6));
  });
  testWidgets('app resume recovers a terminated minimized view exactly once', (
    t,
  ) async {
    final deck = c.browserDeck;
    final pages = <MethodChannel>[], calls = <String>[];
    addTearDown(() {
      for (final page in pages) {
        messenger.setMockMethodCallHandler(page, null);
      }
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      m,
    ) async {
      if (m.method == 'create') {
        final page = MethodChannel('colab_super/tab/${m.arguments['id']}');
        pages.add(page);
        messenger.setMockMethodCallHandler(page, (call) async {
          calls.add(call.method);
          return true;
        });
      }
      return null;
    });
    await panel(t);
    deck.add(profiles[1], BrowserDeck.sites['colab']!);
    await t.pumpAndSettle();
    deck.minimize();
    await t.pumpAndSettle();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final page = pages.single;
    await messenger.handlePlatformMessage(
      page.name,
      page.codec.encodeMethodCall(MethodCall('state', state('terminated'))),
      null,
    );
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(deck.visible, isFalse);
    expect(calls, ['load', 'recover']);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(calls, ['load', 'recover']);
    expect(pages, hasLength(1));
  });
}
