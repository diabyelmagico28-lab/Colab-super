import 'dart:async';

import 'package:colab_super/app/app.dart';
import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/core/runtime/notebook_pairing.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/features/sessions/presentation/notebook_pair_dialog.dart';
import 'package:colab_super/features/shell/presentation/workspace_shell.dart';
import 'package:colab_super/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../checks/notebook_grant_test.dart' show FakePairSessions, link;
import '../tools/test_profile_pairing.dart' show profileCases;

Future<void> tap(WidgetTester t, String text) async {
  await t.tap(find.text(text));
  await t.pumpAndSettle();
}

Widget home() => ProfileHome(open: (_) async => InMemoryWorkspaceStorage());

void main() {
  for (final entry in profileCases.entries) {
    test(entry.key, entry.value);
  }
  testWidgets('external notebook button opens review for the active profile', (
    t,
  ) async {
    await t.pumpWidget(home());
    await tap(t, 'مستخدم 2');
    expect(await t.binding.handlePushRoute(link()), isTrue);
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsOneWidget);
    final dialog = t.widget<NotebookPairDialog>(
      find.byType(NotebookPairDialog),
    );
    expect(dialog.sessions.owner, PhoneProfile.two);
    expect(find.text('سيتم الربط بالمستخدم 2'), findsOneWidget);
    expect(dialog.sessions.hosts, isEmpty);
    expect(find.text('b' * 64), findsNothing);
    await tap(t, 'إلغاء');
    expect(await t.binding.handlePushRoute(link()), isTrue);
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsNothing);
    await tap(t, 'مستخدم 2 · تبديل');
    await tap(t, 'مستخدم 1');
    expect(await t.binding.handlePushRoute(link()), isTrue);
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsNothing);
    expect(
      t
          .widget<WorkspaceShell>(find.byType(WorkspaceShell))
          .coordinator
          .sessions
          .hosts,
      isEmpty,
    );
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cold notebook link waits for an explicit profile selection', (
    t,
  ) async {
    t.binding.platformDispatcher.defaultRouteNameTestValue = link();
    addTearDown(t.binding.platformDispatcher.clearDefaultRouteNameTestValue);
    await t.pumpWidget(home());
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsNothing);
    await tap(t, 'مستخدم 3');
    expect(find.byType(NotebookPairDialog), findsOneWidget);
    expect(
      t
          .widget<NotebookPairDialog>(find.byType(NotebookPairDialog))
          .sessions
          .owner,
      PhoneProfile.three,
    );
    expect(find.text('سيتم الربط بالمستخدم 3'), findsOneWidget);
    await tap(t, 'إلغاء');
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('link during workspace loading never migrates to a new profile', (
    t,
  ) async {
    final pending = Completer<WorkspaceStorage>();
    await t.pumpWidget(
      ProfileHome(
        open: (owner) => owner == PhoneProfile.one
            ? pending.future
            : Future.value(InMemoryWorkspaceStorage()),
      ),
    );
    await t.tap(find.text('مستخدم 1'));
    await t.pump();
    expect(await t.binding.handlePushRoute(link()), isTrue);
    await t.pump();
    pending.completeError(const FormatException());
    await t.pumpAndSettle();
    await tap(t, 'اختيار مستخدم آخر');
    await tap(t, 'مستخدم 2');
    expect(find.byType(ColabSuperApp), findsOneWidget);
    expect(find.byType(NotebookPairDialog), findsNothing);
    expect(await t.binding.handlePushRoute(link()), isTrue);
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('malformed external route is consumed without a pairing review', (
    t,
  ) async {
    await t.pumpWidget(home());
    await tap(t, 'مستخدم 1');
    expect(
      await t.binding.handlePushRoute('colabsuper://pair#invalid'),
      isTrue,
    );
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsNothing);
    expect(find.byType(WorkspaceShell), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('a profile change while redeem is in flight does not connect',
      (t) async {
    final sessions = FakePairSessions();
    addTearDown(sessions.dispose);
    final exchange = Completer<String>();
    var current = true;
    int called = 0;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: NotebookPairDialog(sessions, NotebookGrant.parseLink(link()),
                confirmProfile: true,
                canRedeem: () => current,
                exchange: (_) {
                  called++;
                  return exchange.future;
                }))));
    await t.pumpAndSettle();
    await t.tap(find.text('اتصل الآن'));
    await t.pump();
    expect(called, 1);
    current = false;
    exchange.complete('fixture-' * 5);
    await t.pumpAndSettle();
    expect(sessions.calls, isEmpty);
    expect(find.textContaining('تغيّر المستخدم'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
