import 'dart:io';
import 'package:colab_super/core/storage/team_store.dart';
import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/features/projects/presentation/team_projects.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  TeamStore store(PhoneProfile p) => TeamStore(dir, p);
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('team-test');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  for (final kind in TeamKind.values) {
    test(
        'five users edit ${kind.name}, no read before acceptance, no stale writes',
        () async {
      final owner = store(PhoneProfile.one);
      await owner.create('first', kind, PhoneProfile.values.toSet());
      await owner.publish((await owner.list()).single, 'first draft');
      for (final p in PhoneProfile.values.skip(1)) {
        final member = store(p);
        final invitation = (await member.list()).single;
        expect(invitation.history, isEmpty);
        await expectLater(member.publish(invitation, 'forbidden'),
            throwsA(isA<TeamConflict>()));
        await member.respond(invitation, true);
        final joined = (await member.list()).single;
        expect(joined.history.first.text, 'first draft');
        await member.publish(joined, 'revision by ${p.number}');
      }
      final shared = (await owner.list()).single;
      expect(shared.history.map((e) => e.author), [1, 2, 3, 4, 5]);
      final two = store(PhoneProfile.two);
      await expectLater(two.membership(shared, PhoneProfile.five, false),
          throwsA(isA<TeamConflict>()));
      final save = owner.publish(shared, 'updated');
      final stale = two.publish(shared, 'stale');
      await save;
      await expectLater(stale, throwsA(isA<TeamConflict>()));
      final latest = (await owner.list()).single;
      await owner.membership(latest, PhoneProfile.two, false);
      expect(await two.list(), isEmpty);
      await expectLater(
          two.publish(latest, 'after removal'), throwsA(isA<TeamConflict>()));
      expect((await owner.list()).single.history.last.text, 'updated');
    });
  }
  test('uninvited profiles never see project or private workspace contents',
      () async {
    await File('${dir.path}/workspace.json').writeAsString('private marker');
    final one = store(PhoneProfile.one);
    await one.create('first', TeamKind.video, {PhoneProfile.two});
    final two = store(PhoneProfile.two);
    expect(await store(PhoneProfile.five).list(), isEmpty);
    await two.respond((await two.list()).single, false);
    expect(await two.list(), isEmpty);
    final file = File('${dir.path}/teams-v1.json');
    expect(await file.readAsString(), isNot(contains('private marker')));
    await file.writeAsString('broken');
    await expectLater(one.list(), throwsFormatException);
    expect(await file.readAsString(), 'broken');
  });
  testWidgets(
      'phone creates a video invitation and accepts it from profile two',
      (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> settle() async {
      for (int i = 0; i < 30; i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 100));
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
            find.byType(AlertDialog).evaluate().isEmpty) break;
      }
      await t.pumpAndSettle();
    }

    Future<void> open(PhoneProfile p) async {
      await t.pumpWidget(
          MaterialApp(home: TeamProjects(store(p), key: ValueKey(p))));
      await settle();
    }

    Future<void> tap(String s) async {
      await t.tap(find.text(s).last);
      await t.pump(const Duration(milliseconds: 350));
      if (!['إرسال دعوات محلية', 'قبول الدعوة', 'حفظ للفريق'].contains(s))
        await t.pumpAndSettle();
    }

    await open(PhoneProfile.one);
    await tap('مشروع مشترك جديد');
    await t.enterText(find.byType(TextField), 'Demo');
    await tap('فيديو');
    await tap('مستخدم 2');
    await tap('إرسال دعوات محلية');
    await settle();
    expect(find.text('Demo'), findsOneWidget);
    await open(PhoneProfile.two);
    expect(find.text('تحرير المسودة'), findsNothing);
    await tap('قبول الدعوة');
    await settle();
    await tap('تحرير المسودة');
    await t.enterText(find.byType(TextField), 'مشهد 1');
    await tap('حفظ للفريق');
    await settle();
    await open(PhoneProfile.one);
    expect(find.text('مشهد 1'), findsOneWidget);
  });
}
