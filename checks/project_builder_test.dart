import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:colab_super/core/storage/team_store.dart';
import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/project_builder_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sessions extends Fake implements RuntimeSessions {
  @override
  PhoneProfile get owner => PhoneProfile.one;
  final api = _Api();
  String epoch = 'epoch';
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: epoch);
}

class _Api extends Fake implements SessionApi {
  final calls = <Json>[];
  bool forged = false;
  final archive = base64Decode('UEsDBBQAAAAIAImYIV57pELTEQAAAA8AAAANAAAAbGliL21haW4uZGFydCvLz0xRyE3MzNPQVKiu5QIAUEsBAhQDFAAAAAgAiZghXnukQtMRAAAADwAAAA0AAAAAAAAAAAAAAIABAAAAAGxpYi9tYWluLmRhcnRQSwUGAAAAAAEAAQA7AAAAPAAAAAAA');
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    expect(path, 'agent/project-builder');
    final d = body!;
    calls.add(d);
    return {
      'id': d['id'],
      'project': 'P',
      'epoch': 'epoch',
      'revision': 1,
      'status': 'source_ready',
      'plan': 'a' * 32,
      'planRevision': 3,
      'name': 'my_app',
      'verified': false,
      'built': forged,
      'published': false,
      'size': archive.length,
      'sha256': sha256.convert(archive).toString(),
      if (d['op'] == 'artifact') 'bytes': base64Encode(archive),
      'files': {
        'pubspec.yaml': 'a' * 64,
        'lib/main.dart': 'a' * 64,
        'test/app_test.dart': 'a' * 64,
        'README.md': 'a' * 64,
      }
    };
  }
}

void main() {
  final plan = {'id': 'a' * 32, 'revision': 3, 'epoch': 'epoch'};
  testWidgets('explicit generation confirmation and source-only result',
      (t) async {
    final s = _Sessions();
    await t.pumpWidget(
        MaterialApp(home: ProjectBuilderPanel(s, 'lab', 'P', plan)));
    await t.pumpAndSettle();
    await t.tap(find.text('بدء التوليد'));
    await t.pumpAndSettle();
    expect(s.api.calls, isEmpty);
    await t.tap(find.text('رجوع'));
    await t.pumpAndSettle();
    expect(s.api.calls, isEmpty);
    await t.tap(find.text('بدء التوليد'));
    await t.pumpAndSettle();
    await t.tap(find.text('توليد المصدر'));
    await t.pumpAndSettle();
    expect(s.api.calls.single['op'], 'start');
    expect(s.api.calls.single['plan'], plan['id']);
    expect(s.api.calls.single['planRevision'], 3);
    expect(
        find.text('تم إنشاء ملفات المصدر (لم يتم اختبارها)'), findsOneWidget);
    expect(find.text('lib/main.dart'), findsOneWidget);
  });
  testWidgets('reject a forged build success and changed session', (t) async {
    final s = _Sessions()..api.forged = true;
    await t.pumpWidget(
        MaterialApp(home: ProjectBuilderPanel(s, 'lab', 'P', plan)));
    await t.pumpAndSettle();
    await t.tap(find.text('بدء التوليد'));
    await t.pumpAndSettle();
    await t.tap(find.text('توليد المصدر'));
    await t.pumpAndSettle();
    expect(find.textContaining('تعذر تأكيد'), findsOneWidget);
    expect(find.text('حفظ ملفات المصدر ZIP'), findsNothing);
    s.epoch = 'changed';
    await t.tap(find.text('بدء التوليد'));
    await t.pumpAndSettle();
    await t.tap(find.text('توليد المصدر'));
    await t.pumpAndSettle();
    expect(s.api.calls.length, 1);
  });
  testWidgets('share verified source archive only after explicit team selection', (t) async {
    final s = _Sessions();
    final root = Directory.systemTemp.createTempSync('team-builder');
    addTearDown(() => root.deleteSync(recursive: true));
    final store = TeamStore(root, PhoneProfile.one);
    final member = TeamStore(root, PhoneProfile.two);
    await t.runAsync(() async {
      await store.create('Source Team', TeamKind.app, {PhoneProfile.two});
      await member.respond((await member.list()).single, true);
    });
    await t.pumpWidget(MaterialApp(home: ProjectBuilderPanel(s, 'lab', 'P', plan,
        teamDirectory: () async => root)));
    await t.pumpAndSettle();
    await t.tap(find.text('بدء التوليد'));
    await t.pumpAndSettle();
    await t.tap(find.text('توليد المصدر'));
    await t.pumpAndSettle();
    Future<void> pumpIoUntil(Finder target) async {
      for (var i = 0; i < 50; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 50));
        if (target.evaluate().isNotEmpty) return;
      }
      fail('expected visible UI');
    }
    await t.ensureVisible(find.text('مشاركة مصدر ZIP مع فريق'));
    await t.tap(find.text('مشاركة مصدر ZIP مع فريق'));
    await pumpIoUntil(find.text('Source Team'));
    final before = await t.runAsync(() => member.list());
    expect(before!.single.sources, isEmpty);
    await t.tap(find.text('Source Team'));
    await pumpIoUntil(find.textContaining('تم حفظ نسخة المصدر للفريق'));
    final after = await t.runAsync(() async {
      final view = (await member.list()).single;
      return member.readSource(view, view.sources.single.sha256);
    });
    expect(after, s.api.archive);
  });
}
