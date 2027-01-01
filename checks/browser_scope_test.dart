import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/core/runtime/browser_session.dart';
import 'package:colab_super/core/models/browser_profile.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/browser/presentation/browser_agent.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Tab extends BrowserTab {
  _Tab()
      : super(
            const BrowserSessionProfile(
                id: 'browser-chat',
                label: 'chat',
                mode: BrowserMode.chatBrowser,
                cookiePartitionKey: 'chat'),
            'https://example.org');
  @override
  int pageVersion = 2;
}

class _Deck extends Fake implements BrowserDeck {
  @override
  bool visible = true;
  @override
  final List<_Tab> tabs = [_Tab()..status = 'ready'];
  @override
  _Tab get current => tabs.first;
}

class _Server extends Fake implements RuntimeSessions, SessionApi {
  @override
  Iterable<String> get hosts => ['lab'];
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: this, epoch: 'e');
  int requests = 0;
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    requests++;
    return {};
  }
}

class _Workspace extends Fake implements WorkspaceCoordinator {
  @override
  PhoneProfile get owner => PhoneProfile.one;
  @override
  final _Deck chatDeck = _Deck();
  @override
  final _Server sessions = _Server();
  @override
  String activeProjectId = 'A';
}

void main() {
  for (final change in ['none', 'project', 'document']) {
    testWidgets('first browser approval is bound when opened ($change)',
        (t) async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final c = _Workspace();
      final tab = c.chatDeck.current;
      await t
          .pumpWidget(MaterialApp(home: Scaffold(body: BrowserAgent(c, tab))));
      await t.pumpAndSettle();
      await t.tap(find.text('lab'));
      await t.pumpAndSettle();
      if (change == 'project') c.activeProjectId = 'B';
      if (change == 'document') tab.pageVersion++;
      await t.tap(find.text('أوافق على الخطوة'));
      await t.pumpAndSettle();
      expect(c.sessions.requests, change == 'none' ? 1 : 0);
    });
  }
}
