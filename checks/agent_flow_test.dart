import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/agent_factory/presentation/agent_tasks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Sessions extends Fake implements RuntimeSessions {
  final _Api api = _Api();
  @override
  Iterable<String> get hosts => ['lab'];
  @override
  ({SessionApi api, String epoch})? lookup(String host) =>
      (api: api, epoch: 'e');
}

class _Api extends Fake implements SessionApi {
  Json overridePlan = {};
  final calls = <String>[];
  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    final op = body!['op'] as String;
    calls.add(op);
    return {
      'project': 'A',
      'branch': 'main',
      'commit': 'a' * 40,
      'path': 'file.py',
      'id': body['id'],
      'tasks': <Json>[],
      'source': 'before',
      'base': 'b' * 64,
      'approval': 'c' * 64,
      'diff': '-before\n+after',
      'status': op == 'apply' ? 'applied' : 'pending',
      'receipt': 'd' * 64,
      if (op == 'plan') ...overridePlan
    };
  }
}

void main() {
  for (final field in ['path', 'branch', 'approval', 'commit', 'diff']) {
    testWidgets('reject mismatched proposal $field before approval', (t) async {
      final s = _Sessions();
      s.api.overridePlan = {
        field: field == 'commit'
            ? 'f' * 40
            : field == 'diff'
                ? ''
                : 'other'
      };
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(child: AgentTasksPanel(s, 'A')))));
      Future<void> tap(String text) async {
        await t.ensureVisible(find.text(text));
        await t.tap(find.text(text));
        await t.pumpAndSettle();
      }

      await tap('مهام lab');
      await t.enterText(find.byType(TextField).first, 'file.py');
      await tap('قراءة الملف أو تجهيز إنشائه');
      await t.enterText(find.byType(TextField).at(1), 'after');
      await tap('عرض فرق التعديل اليدوي');
      expect(s.api.calls, ['list', 'read', 'plan']);
      expect(find.text('أوافق على تطبيق هذا الفرق فقط'), findsNothing);
      expect(find.textContaining('تعذّر تأكيد'), findsOneWidget);
    });
  }

  testWidgets('a diff needs a separate user gesture to apply', (t) async {
    final s = _Sessions();
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: AgentTasksPanel(s, 'A')))));
    Future<void> tap(String text) async {
      await t.ensureVisible(find.text(text));
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    await tap('مهام lab');
    await t.enterText(find.byType(TextField).first, 'file.py');
    await tap('قراءة الملف أو تجهيز إنشائه');
    await t.enterText(find.byType(TextField).at(1), 'after');
    await tap('عرض فرق التعديل اليدوي');
    expect(s.api.calls, ['list', 'read', 'plan']);
    expect(find.text('-before\n+after'), findsOneWidget);
    await tap('أوافق على تطبيق هذا الفرق فقط');
    expect(s.api.calls, ['list', 'read', 'plan', 'apply']);
    expect(find.textContaining('إيصال'), findsOneWidget);
  });

  test(
      'Flutter and Python use a single scoped task through read, approval, retry, undo',
      () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final work = await Directory.systemTemp.createTemp('agent-server');
    addTearDown(() => work.delete(recursive: true));
    final root = work.resolveSymbolicLinksSync();
    final head = (await Process.run('git', ['rev-parse', 'HEAD']))
        .stdout
        .toString()
        .trim();
    expect(
        (await Process.run(
                'git', ['clone', '--no-checkout', '--no-hardlinks', '.', root]))
            .exitCode,
        0);
    expect(
        (await Process.run('git', ['branch', 'fixture', head],
                workingDirectory: root))
            .exitCode,
        0);
    final proc = await Process.start('python3', [
      '-m',
      'backend.tests.fixture'
    ], environment: {
      'COLAB_REVIEW_ROOT': root,
      'COLAB_REVIEW_COMMIT': head,
      'COLAB_REVIEW_BRANCH': 'fixture',
      'COLAB_REVIEW_PROJECT': 'A',
      'COLAB_AGENT_ACCESS': 'write'
    });
    addTearDown(() async {
      proc.kill();
      await proc.exitCode;
    });
    final args = (await proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final api = SessionApi(args[1], args.first);
    addTearDown(api.close);
    final epoch = (await api.handshake('dual'))['epoch'];
    Future<Json> call(String op, Json fields) => api.request('agent/task',
        body: {'project': 'A', 'epoch': epoch, 'op': op, ...fields});
    const file = {'path': 'lib/hello.dart'};
    final read = await call('read', file);
    final id = newTaskId();
    final plan = await call('plan', {
      ...file,
      'id': id,
      'base': read['base'],
      'instruction': '',
      'content': 'int x = 2;'
    });
    expect(plan['status'], 'pending');
    final approval = {'id': id, 'approval': plan['approval']};
    final result = await call('apply', approval);
    expect(await call('apply', approval), result);
    expect((await call('read', file))['source'], 'int x = 2;');
    await call('undo', {'id': id, 'receipt': result['receipt']});
    expect((await call('read', file))['source'], isNull);
  });
}
