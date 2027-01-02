import 'dart:typed_data';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/extensions/extension_backend.dart';
import 'package:colab_super/features/extensions/extension_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class StoreFixture implements ExtensionBackend {
  final List<String> actions = [];
  final List<Json> rows = [];
  @override
  List<String> get hosts => ['lab'];
  Json preview(String origin) => {
        'ticket': 't',
        'preview': {
          'kind': 'bundle',
          'name': 'test',
          'displayName': 'Test tool',
          'origin': origin,
          'sha256': 'd' * 64,
          'runnable': true,
          'version': '1.0.0',
          'bytes': 200,
        }
      };
  @override
  Future<Json> call(String host, String action,
      [Json payload = const {}]) async {
    actions.add(action);
    switch (action) {
      case 'list':
        return {
          'extensions': rows,
          'sandboxConfigured': false,
          'serverImport': true
        };
      case 'registry_search':
        return {
          'catalog': 'cat',
          'hasMore': false,
          'results': [
            {
              'title': 'Public Fixture',
              'name': 'example/tool',
              'version': '1.0.0',
              'description': 'metadata',
              'options': [
                {
                  'kind': 'bundle',
                  'url': 'https://example.org/test.mcpb',
                  'label': 'MCPB'
                }
              ],
              'blocked': [],
              'status': 'metadata_only'
            }
          ]
        };
      case 'registry_preview':
        expect(payload['catalog'], 'cat');
        return preview('registry');
      case 'factory_preview':
        expect(payload['name'], 'our-tool');
        expect(payload['tool'], 'word_count');
        return preview('factory');
      case 'install':
        final meta = preview('factory')['preview'] as Json;
        rows.add({
          ...meta,
          'id': 'one',
          'revision': 'rev',
          'enabled': false,
          'tools': [],
          'allowedTools': []
        });
        return {};
      default:
        return {};
    }
  }

  @override
  Future<Json> upload(
          String host, Uint8List bytes, void Function(double) progress) async =>
      throw UnimplementedError();
}

void main() {
  testWidgets(
      'registry results are metadata; preview then explicit disabled install',
      (tester) async {
    final fixture = StoreFixture();
    await tester.pumpWidget(MaterialApp(home: ExtensionPage(fixture)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('متجر الإضافات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('بحث في المتجر'));
    await tester.pumpAndSettle();
    expect(find.text('Public Fixture'), findsOneWidget);
    expect(fixture.actions, isNot(contains('install')));
    await tester.tap(find.text('تحقق من الحزمة'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('معاينة الإضافة'), findsOneWidget);
    expect(fixture.actions, isNot(contains('install')));
    await tester.tap(find.text('تثبيت معطّل'));
    await tester.pumpAndSettle();
    expect(fixture.actions, contains('install'));
    expect(fixture.rows.single['enabled'], false);
  });
  testWidgets('factory creates a preview but cancellation does not install',
      (tester) async {
    final fixture = StoreFixture();
    await tester.pumpWidget(MaterialApp(home: ExtensionPage(fixture)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('متجر الإضافات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('المصنع'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'اسم الحزمة بالإنجليزية'), 'our-tool');
    await tester.ensureVisible(find.text('إنشاء ومعاينة MCPB'));
    await tester.tap(find.text('إنشاء ومعاينة MCPB'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('معاينة الإضافة'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(fixture.actions, contains('factory_preview'));
    expect(fixture.actions, isNot(contains('install')));
  });
}
