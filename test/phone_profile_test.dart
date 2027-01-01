import 'package:colab_super/app/app.dart';
import 'dart:async';
import 'dart:io';
import 'package:colab_super/main.dart';
import 'package:colab_super/core/runtime/session_vault.dart';
import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/core/storage/file_workspace_storage.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/features/sessions/presentation/kaggle_jobs_panel.dart';
import 'package:colab_super/features/shell/presentation/workspace_shell.dart';
import 'package:colab_super/features/sessions/presentation/notebook_pair_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import '../checks/notebook_grant_test.dart' show link;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('unreadable workspace does not block other profiles', (t) async {
    await t.pumpWidget(ProfileHome(open: (p) async {
      if (p == PhoneProfile.one) throw const FormatException();
      return InMemoryWorkspaceStorage();
    }));
    await t.tap(find.text('مستخدم 1'));
    await t.pumpAndSettle();
    await t.tap(find.text('اختيار مستخدم آخر'));
    await t.pumpAndSettle();
    await t.tap(find.text('مستخدم 2'));
    await t.pumpAndSettle();
    expect(find.text('مستخدم 2 · تبديل'), findsOneWidget);
  });

  testWidgets(
      'late pairing callback and private project never enter second profile',
      (t) async {
    final stores = {
      for (final p in PhoneProfile.values) p: InMemoryWorkspaceStorage()
    };
    Widget home() => ProfileHome(open: (p) async => stores[p]!);
    await t.pumpWidget(home());
    Future<void> tap(String name) async {
      await t.tap(find.text(name));
      await t.pumpAndSettle();
    }

    for (final p in PhoneProfile.values) {
      expect(find.text('مستخدم ${p.number}'), findsOneWidget);
    }
    WorkspaceCoordinator coordinator() =>
        t.widget<WorkspaceShell>(find.byType(WorkspaceShell)).coordinator;
    await tap('مستخدم 1');
    final first = coordinator();
    expect(first.saveProject('مشروع أول', 'خاص'), isTrue);
    first.sendHomePreviewMessage('محادثة أولى');
    final response = Completer<String>();
    final pending = response.future.then((url) =>
        (t.state(find.byType(ColabSuperApp)) as WidgetsBindingObserver)
            .didPushRouteInformation(RouteInformation(uri: Uri.parse(url))));
    await t.pumpAndSettle();
    await tap('مستخدم 1 · تبديل');
    await tap('مستخدم 2');
    final second = coordinator();
    expect(second.owner, PhoneProfile.two);
    expect(second.sessions.owner, PhoneProfile.two);
    response.complete(link());
    await pending;
    await t.pumpAndSettle();
    expect(find.byType(NotebookPairDialog), findsNothing);
    expect(find.textContaining('trusted.fixture'), findsNothing);
    expect(second.sessions.hosts, isEmpty);
    expect(second.projects.any((p) => p.name == 'مشروع أول'), isFalse);
    expect(find.text('محادثة أولى'), findsNothing);
    await tap('مستخدم 2 · تبديل');
    await tap('مستخدم 1');
    expect(coordinator().projects.any((p) => p.name == 'مشروع أول'), isTrue);
    expect(find.text('محادثة أولى'), findsWidgets);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(home());
    await t.pumpAndSettle();
    expect(find.text('محادثة أولى'), findsNothing);
    expect(find.text('مستخدم 2'), findsOneWidget);
  });

  test(
      'delayed secure session write after switching stays with original account',
      () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final wait = Completer<void>();
    final started = Completer<void>();
    final records = <String, String>{};
    messenger.setMockMethodCallHandler(SessionVault.channel, (call) async {
      final parts = call.method.split('.');
      final key = parts.length == 1 ? 'p1' : parts.first;
      if (call.method == 'read' && !started.isCompleted) {
        started.complete();
        await wait.future;
      }
      if (parts.last == 'read') return records[key];
      if (parts.last == 'write') records[key] = call.arguments as String;
      if (parts.last == 'clear') records.remove(key);
      return null;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(SessionVault.channel, null));
    final first = SessionVault(owner: PhoneProfile.one, useAndroid: false);
    final second = SessionVault(owner: PhoneProfile.two, useAndroid: false);
    final request = first.set('same', {'fixture': 'one'});
    await started.future;
    await second.set('same', {'fixture': 'two'});
    wait.complete();
    await request;
    expect((await second.read())['same']['fixture'], 'two');
    expect((await first.read())['same']['fixture'], 'one');
    await second.set('same', null);
    expect(await second.read(), isEmpty);
    expect(await first.read(), isNotEmpty);
  });

  test('five vaults and fifteen browser partitions stay distinct', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keys = <String>{};
    for (final p in PhoneProfile.values) {
      await KaggleJobVault(owner: p).write('fixture-${p.number}');
      await SessionVault(owner: p, useAndroid: true)
          .set('same', {'fixture': p.number});
      for (final name in [
        'browser-chat',
        'browser-isolated-1',
        'browser-isolated-2'
      ]) {
        keys.add(p.key(name));
      }
    }
    expect(keys.length, 15);
    final native = File('native/AppDelegate.swift').readAsStringSync();
    final ids = <String>{};
    for (final k in keys) {
      final match =
          RegExp('"${RegExp.escape(k)}": "([0-9A-F-]{36})"').firstMatch(native);
      expect(match, isNotNull);
      ids.add(match!.group(1)!);
    }
    expect(ids.length, 15);
    for (final p in PhoneProfile.values) {
      expect(await KaggleJobVault(owner: p).read(), 'fixture-${p.number}');
      expect(
          (await SessionVault(owner: p, useAndroid: true).read())['same']
              ['fixture'],
          p.number);
    }
  });

  test('reopen and backup recovery use only owner files', () async {
    final root = await Directory.systemTemp.createTemp('profiles-test-');
    addTearDown(() => root.delete(recursive: true));
    for (final p in PhoneProfile.values) {
      final storage = await FileWorkspaceStorage.open(p.directory(root));
      final c = WorkspaceCoordinator(storage: storage, owner: p);
      c.saveProject('private-${p.number}', '');
      c.sendHomePreviewMessage('chat-${p.number}');
      await storage.save();
      await storage.save();
      expect(storage.error.value, isNull);
      c.dispose();
    }
    await File('${PhoneProfile.two.directory(root).path}/workspace.json')
        .writeAsString('broken');
    for (final p in PhoneProfile.values) {
      final storage = await FileWorkspaceStorage.open(p.directory(root));
      expect(
          storage.data.projects
              .where((v) => v.name.startsWith('private-'))
              .single
              .name,
          'private-${p.number}');
      expect(storage.data.messages.first.text, 'chat-${p.number}');
      expect(storage.error.value != null, p == PhoneProfile.two);
    }
  });
}
