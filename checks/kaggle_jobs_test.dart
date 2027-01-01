import 'dart:convert';

import 'package:colab_super/core/runtime/kaggle_jobs.dart';
import 'package:colab_super/app/app.dart';
import 'package:colab_super/features/sessions/presentation/kaggle_jobs_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final fixtureToken = List.filled(5, 'fixture_').join();
const owner = 'test-user';

class FakeVault extends KaggleJobVault {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String text) async => value = text;
  @override
  Future<void> clear() async => value = null;
}

class Fixture {
  final calls = <(String, KaggleJson)>[];
  String status = 'QUEUED';
  bool auth = true;
  bool timeout = false;
  bool wrongVersion = false;
  List<Map<String, String>> files = [
    {
      'fileName': 'result.json',
      'url':
          'https://storage.googleapis.com/kaggle-results/result.json?signature=fixture',
    },
  ];
  final downloads = <Uri>[];
  late final api = KaggleJobsApi(
    rpc: (method, token, payload) async {
      expect(token, fixtureToken);
      calls.add((method, payload));
      if (method.endsWith('/IntrospectToken')) {
        return {'active': auth, 'username': owner};
      }
      if (method.endsWith('/SaveKernel')) {
        if (timeout) throw const KaggleFailure('timeout');
        return {'ref': payload['slug'], 'versionNumber': wrongVersion ? 2 : 1};
      }
      if (method.endsWith('/GetKernelSessionStatus')) return {'status': status};
      if (method.endsWith('/ListKernelSessionOutput')) return {'files': files};
      throw StateError('Unexpected fixture method');
    },
    readFile: (uri) async {
      downloads.add(uri);
      return '{"ok":true}';
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('official endpoints fixed to api.kaggle.com and reject new method', () {
    expect(
      KaggleJobsApi.endpoint('kernels.KernelsApiService/SaveKernel').toString(),
      'https://api.kaggle.com/v1/kernels.KernelsApiService/SaveKernel',
    );
    expect(
      () => KaggleJobsApi.endpoint('https://outside.invalid'),
      throwsA(isA<KaggleFailure>()),
    );
  });

  test(
    'auth introspection binds real account before a private bounded write',
    () async {
      final f = Fixture();
      expect(await f.api.authenticate(fixtureToken), owner);
      final job = KaggleJobsApi.newJob(owner);
      expect(job.ref, startsWith('$owner/colab-super-job-'));
      expect(KaggleJobsApi.newJob(owner).ref, isNot(job.ref));
      await f.api.submit(fixtureToken, job, 'print(1)', gpu: true);
      final payload = f.calls.last.$2;
      expect(payload, {
        'slug': job.ref,
        'newTitle': job.slug,
        'text': 'print(1)',
        'language': 'python',
        'kernelType': 'script',
        'isPrivate': true,
        'enableGpu': true,
        'enableTpu': false,
        'machineShape': 'NvidiaTeslaT4',
        'enableInternet': false,
        'kernelExecutionType': 'SAVE_AND_RUN_ALL',
        'sessionTimeoutSeconds': 1200,
      });
      expect(jsonEncode(payload), isNot(contains(fixtureToken)));
      expect(f.calls.length, 3);
    },
  );

  test(
    'inactive identity, other owner, invalid script or embedded credential deny writes',
    () async {
      final f = Fixture();
      f.auth = false;
      final job = KaggleJobsApi.newJob(owner);
      await expectLater(
        f.api.submit(fixtureToken, job, 'print(1)', gpu: false),
        throwsA(isA<KaggleFailure>()),
      );
      f.auth = true;
      await expectLater(
        f.api.submit(
          fixtureToken,
          KaggleJobsApi.newJob('other'),
          'print(1)',
          gpu: false,
        ),
        throwsA(isA<KaggleFailure>()),
      );
      for (final code in ['', 'x' * 65537, 'print("$fixtureToken")']) {
        await expectLater(
          f.api.submit(fixtureToken, job, code, gpu: false),
          throwsA(isA<KaggleFailure>()),
        );
      }
      expect(f.calls.where((c) => c.$1.endsWith('/SaveKernel')), isEmpty);
    },
  );

  test(
    'timeout or conflicting version remains unconfirmed, never retries write',
    () async {
      final f = Fixture();
      f.timeout = true;
      final job = KaggleJobsApi.newJob(owner);
      await expectLater(
        f.api.submit(fixtureToken, job, 'print(1)', gpu: false),
        throwsA(isA<KaggleFailure>()),
      );
      expect(f.calls.where((c) => c.$1.endsWith('/SaveKernel')).length, 1);
      f.timeout = false;
      f.wrongVersion = true;
      await expectLater(
        f.api.submit(
          fixtureToken,
          KaggleJobsApi.newJob(owner),
          'print(1)',
          gpu: false,
        ),
        throwsA(isA<KaggleFailure>()),
      );
      expect(f.calls.where((c) => c.$1.endsWith('/SaveKernel')).length, 2);
    },
  );

  test(
    'unknown is never success; output listing pinned to exact version',
    () async {
      final f = Fixture();
      final job = KaggleJobsApi.newJob(owner);
      f.status = 'NONSENSE';
      expect(await f.api.status(fixtureToken, job), KaggleJobState.unknown);
      await expectLater(
        f.api.outputs(fixtureToken, job),
        throwsA(isA<KaggleFailure>()),
      );
      f.status = 'COMPLETE';
      final output = await f.api.outputs(fixtureToken, job);
      expect(f.calls.last.$2['versionLabel'], 'v1');
      expect(output.files.single.name, 'result.json');
      expect(await f.api.preview(output.files.single), '{"ok":true}');
      expect(f.downloads.single.host, 'storage.googleapis.com');
    },
  );

  test(
    'reject private addresses, attacker domains, traversal, and wrong schemes',
    () async {
      final f = Fixture();
      f.status = 'COMPLETE';
      f.files = [
        ...f.files,
        for (final url in [
          'http://storage.googleapis.com/a',
          'https://storage.googleapis.com.attacker.invalid/a',
          'https://storage.googleapis.com@127.0.0.1/a',
          'https://localhost/a',
          'https://storage.googleapis.com:8888/a',
          'https://storage.googleapis.com/a#bad',
        ])
          {'fileName': 'bad.json', 'url': url},
        {
          'fileName': '../secret.txt',
          'url': 'https://storage.googleapis.com/a',
        },
      ];
      final out = await f.api.outputs(
        fixtureToken,
        KaggleJobsApi.newJob(owner),
      );
      expect(out.files.length, 1);
      expect(out.more, isTrue);
    },
  );

  testWidgets(
    'one button after identity check, success only from status and result',
    (tester) async {
      final f = Fixture();
      final vault = FakeVault();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KaggleJobsDialog(api: f.api, vault: vault),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, fixtureToken);
      await tester.tap(find.text('حفظ الربط في التخزين الآمن'));
      await tester.tap(find.text('ربط حساب Kaggle'));
      await tester.pumpAndSettle();
      expect(find.textContaining('الحساب: test-user'), findsOneWidget);
      expect(vault.value, contains(owner));
      await tester.ensureVisible(find.text('تشغيل مهمة خاصة'));
      await tester.tap(find.text('تشغيل مهمة خاصة'));
      await tester.pumpAndSettle();
      expect(f.calls.where((c) => c.$1.endsWith('/SaveKernel')).length, 1);
      expect(find.text('الحالة: في قائمة الانتظار'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'تشغيل مهمة خاصة'),
            )
            .onPressed,
        isNull,
      );
      expect(vault.value, contains('colab-super-job-'));
      f.status = 'COMPLETE';
      await tester.ensureVisible(find.text('تحديث حالة المهمة'));
      await tester.tap(find.text('تحديث حالة المهمة'));
      await tester.pumpAndSettle();
      expect(find.text('الحالة: اكتملت المهمة'), findsOneWidget);
      await tester.ensureVisible(find.text('معاينة'));
      await tester.tap(find.text('معاينة'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('kaggle-output-preview')), findsOneWidget);
      await tester.ensureVisible(find.text('فصل الحساب ومسح الربط'));
      await tester.tap(find.text('فصل الحساب ومسح الربط'));
      await tester.pumpAndSettle();
      expect(vault.value, isNull);
    },
  );

  testWidgets('Colab button opens only the official interactive site', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const channel = MethodChannel('colab_super/browser');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: OfficialNotebookPanel())),
    );
    await tester.tap(find.text('فتح Colab المجاني'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'safari');
    expect(calls.single.arguments, 'colab');
  });
  testWidgets('Kaggle notebook editor opens only the fixed official site', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const channel = MethodChannel('colab_super/browser');
    messenger.setMockMethodCallHandler(channel, (call) async { calls.add(call); return true; });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: OfficialNotebookPanel())));
    await tester.tap(find.text('Kaggle · محرر الدفتر'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'safari');
    expect(calls.single.arguments, 'kaggle');
  });
  testWidgets(
      'official notebooks reachable at the actual GPU screen on a phone',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ColabSuperApp());
    await tester.tap(find.byTooltip('المزيد'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('جلسات GPU'));
    await tester.pumpAndSettle();
    expect(find.text('ربط سيرفر'), findsOneWidget);
    await tester.tap(find.text('دفاتر مجانية'));
    await tester.pumpAndSettle();
    expect(find.text('Kaggle · تشغيل مهمة'), findsOneWidget);
    expect(find.text('فتح Colab المجاني'), findsOneWidget);
  });

  testWidgets(
      'unconfirmed submission cannot be repeated and is restored without a write',
      (tester) async {
    final f = Fixture()..timeout = true;
    final vault = FakeVault();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: KaggleJobsDialog(api: f.api, vault: vault))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, fixtureToken);
    await tester.tap(find.text('حفظ الربط في التخزين الآمن'));
    await tester.tap(find.text('ربط حساب Kaggle'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('تشغيل مهمة خاصة'));
    await tester.tap(find.text('تشغيل مهمة خاصة'));
    await tester.pumpAndSettle();
    expect(find.textContaining('لم نتأكد من نتيجة الطلب'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'تشغيل مهمة خاصة'))
            .onPressed,
        isNull);
    expect(f.calls.where((c) => c.$1.endsWith('/SaveKernel')).length, 1);
    expect(vault.value, contains('colab-super-job-'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    f.status = 'RUNNING';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: KaggleJobsDialog(api: f.api, vault: vault))));
    await tester.pumpAndSettle();
    expect(find.text('الحالة: جارٍ التنفيذ'), findsOneWidget);
    expect(f.calls.where((c) => c.$1.endsWith('/SaveKernel')).length, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
