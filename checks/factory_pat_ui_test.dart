import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/account_panel.dart';
import 'package:colab_super/features/agent_factory/presentation/factory_flow_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FlowApi extends SessionApi {
  _FlowApi(this.response) : super('http://localhost', 'x' * 32);
  final Json response;

  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    expect(path, 'agent/factory-build');
    expect(body?['op'], 'repos');
    return {
      'project': 'proj-colab-super',
      'epoch': 'ep-1',
      ...response,
    };
  }
}

class _FlowSessions extends RuntimeSessions {
  _FlowSessions(this.api) : super(() {}, const ResilientTransportConfig());
  final SessionApi api;

  @override
  ({SessionApi api, String epoch}) lookup(String host) =>
      (api: api, epoch: 'ep-1');
}

void main() {
  testWidgets('AccountPanel connects via GitHub PAT without device code',
      (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AccountPanel((op, fields) async {
            calls.add(op);
            return {
              'connected': true,
              'handle': 'h1',
              'login': 'owner',
              'user': 42,
              'mode': 'pat',
              'workspace': {
                'workspace': 'ws1',
                'repo': 'owner/factory-builds',
                'branch': 'main',
                'base': 'a' * 40,
                'paths': ['README.md'],
                'changed': <String>[],
                'conflicts': <String>[],
                'writable': true,
              },
            };
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('ربط سريع بـ GitHub PAT'), findsOneWidget);
    await tester.tap(find.text('ربط سريع بـ GitHub PAT'));
    await tester.pumpAndSettle();

    expect(calls, ['Pat']);
    expect(find.text('GitHub · owner'), findsOneWidget);
    expect(find.textContaining('owner/factory-builds'), findsOneWidget);
    expect(find.textContaining('تم الربط عبر GitHub PAT'), findsOneWidget);
  });

  testWidgets('AccountPanel shows clear Arabic guidance on PAT error',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AccountPanel((op, fields) async => {
                'connected': false,
                'error': 'build_repo_empty_init_readme',
              }),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ربط سريع بـ GitHub PAT'));
    await tester.pumpAndSettle();

    expect(find.textContaining('README.md'), findsOneWidget);
  });

  testWidgets('FactoryFlowPanel shows PAT error, setup hint, and ready repo',
      (tester) async {
    final plan = {'id': 'a' * 32, 'revision': 1, 'epoch': 'ep-1'};

    // 1. PAT error
    final errSessions = _FlowSessions(_FlowApi({
      'rows': <Json>[],
      'patConfigured': true,
      'githubAppConfigured': false,
      'patError': 'build_repo_not_public_writable',
    }));
    addTearDown(errSessions.api.close);
    await tester.pumpWidget(MaterialApp(
      home: FactoryFlowPanel(errSessions, 'h', 'proj-colab-super', plan,
          key: const ValueKey('err')),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Public'), findsOneWidget);

    // 2. Neither PAT nor App configured
    final hintSessions = _FlowSessions(_FlowApi({
      'rows': <Json>[],
      'patConfigured': false,
      'githubAppConfigured': false,
      'patError': null,
    }));
    addTearDown(hintSessions.api.close);
    await tester.pumpWidget(MaterialApp(
      home: FactoryFlowPanel(hintSessions, 'h', 'proj-colab-super', plan,
          key: const ValueKey('hint')),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('COLAB_GITHUB_PAT'), findsOneWidget);
    expect(find.textContaining('COLAB_GITHUB_BUILD_REPO'), findsOneWidget);

    // 3. PAT repo ready
    final okSessions = _FlowSessions(_FlowApi({
      'rows': [
        {'workspace': 'ws1', 'repo': 'owner/factory-builds', 'mode': 'pat'}
      ],
      'patConfigured': true,
      'githubAppConfigured': false,
      'patError': null,
    }));
    addTearDown(okSessions.api.close);
    await tester.pumpWidget(MaterialApp(
      home: FactoryFlowPanel(okSessions, 'h', 'proj-colab-super', plan,
          key: const ValueKey('ok')),
    ));
    await tester.pumpAndSettle();
    expect(find.text('ابدأ مع owner/factory-builds'), findsOneWidget);
  });
}
