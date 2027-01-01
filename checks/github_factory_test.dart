import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/core/models/agent_models.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/features/agent_factory/presentation/factory_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Loopback extends HttpOverrides {}

class _Sessions extends Fake implements RuntimeSessions {
  late SessionApi api;
  late String epoch;
  @override
  Iterable<String> get hosts => ['lab'];
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: epoch);
}

class _Coordinator extends Fake implements WorkspaceCoordinator {
  @override
  PhoneProfile get owner => PhoneProfile.one;
  @override
  final _Sessions sessions = _Sessions();
  @override
  String get activeProjectId => 'A';
  @override
  HybridAgentConfig get agentConfig => const HybridAgentConfig(
      plannerNodeId: 'lab',
      workerNodeId: 'lab',
      executionMode: AgentExecutionMode.executeWithApproval);
}

void main() {
  testWidgets(
      'Factory click to Python and fake GitHub recovers one push without dispatch',
      (t) async {
    final c = _Coordinator(), s = c.sessions;
    await t.runAsync(() async {
      final p = await Process.start(
          'python3', ['-m', 'backend.tests.delivery_fixture']);
      addTearDown(() async {
        p.kill();
        await p.exitCode;
      });
      final args = (await p.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first)
          .split(' ');
      s.api = HttpOverrides.runWithHttpOverrides(
          () => SessionApi(args[1], args[0]), _Loopback());
      addTearDown(s.api.close);
      s.epoch = (await s.api.handshake('lab'))['epoch'];
      Future<Json> call(String op, Json fields) => s.api.request('agent/task',
          body: {'project': 'A', 'epoch': s.epoch, 'op': op, ...fields});
      final file = {'path': 'a.py'};
      final read = await call('read', file);
      final plan = await call('plan', {
        ...file,
        'id': 'a' * 32,
        'instruction': '',
        'base': read['base'],
        'content': 'new'
      });
      await call('apply', {'id': plan['id'], 'approval': plan['approval']});
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: FactoryPanel(c)))));
    Future<void> click(String name) async {
      final f = find.text(name);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pump();
      for (int i = 0;
          i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
          i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 30));
      }
      await t.pumpAndSettle();
    }

    await click('المصنع وفحص GitHub');
    await click('lab');
    await click('ربط تثبيت GitHub App');
    await click('معاينة رفع a.py');
    expect(find.textContaining('-old'), findsOneWidget);
    await click('أوافق على رفع التغيير');
    expect(
        t
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'إرسال الطلب'))
            .onPressed,
        isNull);
    await click('أوافق على البناء التلقائي');
    await click('إرسال الطلب');
    expect(find.textContaining('غير محسومة'), findsOneWidget);
    await click('متابعة الطلب');
    expect(find.textContaining('نجح التشغيل'), findsOneWidget);
    expect(find.text('تنزيل IPA متحقق منه'), findsOneWidget);
    final dir = Directory.systemTemp.createTempSync('fixture-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => dir.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await click('تنزيل IPA متحقق منه');
    expect(find.textContaining('تم التحقق والحفظ'), findsOneWidget);
    expect(dir.listSync().single.path, endsWith('.ipa'));
    s.api.close();
    await t.pump();
  });
  testWidgets(
      'Device authorization, selection, logic example and preview through real factory endpoint',
      (t) async {
    final c = _Coordinator(), s = c.sessions;
    await t.runAsync(() async {
      final p = await Process.start(
          'python3', ['-m', 'backend.tests.delivery_fixture']);
      addTearDown(() async {
        p.kill();
        await p.exitCode;
      });
      final args = (await p.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first)
          .split(' ');
      s.api = HttpOverrides.runWithHttpOverrides(
          () => SessionApi(args[1], args[0]), _Loopback());
      addTearDown(s.api.close);
      s.epoch = (await s.api.handshake('lab'))['epoch'];
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: FactoryPanel(c)))));
    Future<void> click(String name) async {
      final f = find.text(name);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pump();
      for (int i = 0;
          i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
          i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 30));
      }
      await t.pumpAndSettle();
    }

    await click('المصنع وفحص GitHub');
    await click('lab');

    await click('ربط حساب GitHub');
    expect(find.textContaining('TEST-ABCD'), findsOneWidget);
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await click('تحقق من التفويض');
    await click('عرض التثبيتات');
    await click('حساب lab');
    await click('مستودع lab/fixture');
    await click('فرع main');
    await click('ملف limit.py');
    await t.enterText(find.byKey(const ValueKey('cases')),
        '17 -> false\n18 -> true\n19 -> true');
    await click('اختبار واقتراح إصلاح منطقي');
    expect(find.textContaining('فشل 1 قبل الإصلاح'), findsOneWidget);
    await click('اعتماد المسودة محليًا');
    await click('معاينة كل التغييرات');
    expect(find.textContaining('+    return x >= 18'), findsOneWidget);
    await click('فصل حساب GitHub');
    expect(find.text('ربط حساب GitHub'), findsOneWidget);
    s.api.close();
    await t.pump();
  });
  testWidgets(
      'Factory creates a Flutter project only after preview and explicit approval',
      (t) async {
    final c = _Coordinator(), s = c.sessions;
    await t.runAsync(() async {
      final p = await Process.start(
          'python3', ['-m', 'backend.tests.delivery_fixture', 'project']);
      addTearDown(() async {
        p.kill();
        await p.exitCode;
      });
      final args = (await p.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first)
          .split(' ');
      s.api = HttpOverrides.runWithHttpOverrides(
          () => SessionApi(args[1], args[0]), _Loopback());
      addTearDown(s.api.close);
      s.epoch = (await s.api.handshake('lab'))['epoch'];
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: FactoryPanel(c)))));
    Future<void> click(String name) async {
      final f = find.text(name);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pump();
      for (int i = 0;
          i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
          i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 30));
      }
      await t.pumpAndSettle();
    }

    await click('المصنع وفحص GitHub');
    await click('lab');

    await t.enterText(find.byType(TextField).first, 'sample_factory');
    await click('فحص القالب ومعاينة الملفات');
    expect(find.text('lib/main.dart'), findsOneWidget);
    expect(find.text('test/app_test.dart'), findsOneWidget);
    expect(find.text('pubspec.yaml'), findsOneWidget);
    await click('أوافق على إنشاء ملفات القالب فقط');
    expect(find.textContaining('تم التحقق من ملفات القالب'), findsOneWidget);
    await click('ربط حساب GitHub');
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await click('تحقق من التفويض');
    await click('عرض التثبيتات');
    await click('حساب lab');
    await click('مستودع lab/fixture');
    await click('فرع main');
    await click('ملف lib/main.dart');
    final field =
        find.byWidgetPredicate((w) => w is TextField && w.maxLines == 14);
    final original = t.widget<TextField>(field).controller!.text.trimRight();
    expect(original.endsWith(';'), isTrue);
    await t.enterText(field, original.substring(0, original.length - 1));
    Future<void> submit() async {
      await click('اعتماد المسودة محليًا');
      await click('معاينة كل التغييرات');
      await click('أوافق على رفع الفرق بالكامل');
      expect(find.text('إرسال التغييرات'), findsNothing);
      await click('أوافق على البناء التلقائي');
      await click('إرسال التغييرات');
      final follow = find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').startsWith('متابعة '));
      await click(t.widget<Text>(follow.first).data!);
    }

    await submit();
    expect(find.textContaining('فشل التشغيل'), findsOneWidget);
    await click('تحديث الفرع وفحص التعارضات');
    final follow = find.byWidgetPredicate(
        (w) => w is Text && (w.data ?? '').startsWith('متابعة '));
    await click(t.widget<Text>(follow.first).data!);
    await click('تحليل فشل التشغيل');
    await click('اقتراح وفحص lib/main.dart');
    expect(t.widget<TextField>(field).controller!.text.trimRight(), original);
    await submit();
    expect(find.textContaining('نجح التشغيل'), findsOneWidget);
    final directory = Directory.systemTemp.createTempSync('simulation-');
    addTearDown(() => directory.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => directory.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await click('تنزيل الملف بعد التحقق');
    expect(find.textContaining('تم التحقق والحفظ'), findsOneWidget);
    expect(directory.listSync().single.path, endsWith('.ipa'));
    s.api.close();
    await t.pump();
  });
}
