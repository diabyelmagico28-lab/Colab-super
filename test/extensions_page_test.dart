import 'dart:typed_data';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/extensions/extension_backend.dart';
import 'package:colab_super/features/extensions/extension_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class Fake implements ExtensionBackend {
  final List<String> actions = [];
  @override
  List<String> get hosts => ['lab'];
  bool installed = false;
  Json get meta => {
        'name': 'test',
        'displayName': 'Test bundle',
        'kind': 'bundle',
        'origin': 'manual',
        'sha256': 'a' * 64,
        'runnable': true,
        'bytes': 3,
        'id': 'id',
        'enabled': false,
        'tools': [],
        'allowedTools': [],
      };
  @override
  Future<Json> call(String host, String action,
      [Json payload = const {}]) async {
    actions.add(action);
    if (action == 'list')
      return {
        'extensions': [if (installed) meta],
        'sandboxConfigured': false,
        'serverImport': false
      };
    if (action == 'install') installed = true;
    return {};
  }

  @override
  Future<Json> upload(
      String host, Uint8List bytes, void Function(double) progress) async {
    actions.add('upload');
    progress(1);
    return {'ticket': 'ticket', 'preview': meta};
  }
}

void main() {
  testWidgets(
      'phone bundle requires preview confirmation and never auto-enables',
      (tester) async {
    final backend = Fake();
    await tester.pumpWidget(MaterialApp(
        home: ExtensionPage(backend,
            pick: () async => Uint8List.fromList([1, 2, 3]))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('من الهاتف'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('معاينة الإضافة'), findsOneWidget);
    expect(backend.actions, isNot(contains('install')));
    await tester.tap(find.text('تثبيت معطّل'));
    await tester.pumpAndSettle();
    expect(backend.actions, contains('install'));
    expect(backend.actions, isNot(contains('enable')));
    expect(find.text('معطّلة'), findsOneWidget);
    final enable =
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'تفعيل'));
    expect(enable.onPressed, isNull);
  });
}
