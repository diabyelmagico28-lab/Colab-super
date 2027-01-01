import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/model_library_data.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/sessions/presentation/model_library.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _LibrarySessions extends RuntimeSessions {
  _LibrarySessions(this.serverNames)
      : super(() {}, const ResilientTransportConfig());
  final List<String> serverNames;
  final calls = <String>[];
  @override
  Iterable<String> get hosts => serverNames;
  @override
  Future<Json> manage(String host, {String? action, String? id}) async {
    calls.add('$host:$action:$id');
    return {'configured': false};
  }
}

void main() {
  testWidgets('offline library is searchable without touching any server',
      (t) async {
    final sessions = _LibrarySessions([]);
    await t.pumpWidget(MaterialApp(home: ModelLibrary(sessions)));
    await t.pumpAndSettle();
    expect(modelLibraryRows.length, greaterThanOrEqualTo(16));
    expect(find.text('لا يوجد سيرفر متصل. اتصل أولًا لإدارة النماذج.'),
        findsOneWidget);
    await t.enterText(
        find.byKey(const ValueKey('local-library-search')), 'phi-4');
    await t.pumpAndSettle();
    expect(find.text('Phi-4 14B'), findsOneWidget);
    expect(find.text('Qwen2.5-Coder-7B'), findsNothing);
    expect(sessions.calls, isEmpty);
    await t.enterText(
        find.byKey(const ValueKey('local-library-search')), 'not-a-model-xyz');
    await t.pumpAndSettle();
    expect(find.text('لا توجد نماذج مطابقة'), findsOneWidget);
  });

  testWidgets('filter by coding and estimated single-card memory; no load',
      (t) async {
    final sessions = _LibrarySessions([]);
    await t.pumpWidget(MaterialApp(home: ModelLibrary(sessions)));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ChoiceChip, 'برمجة'));
    await t.pumpAndSettle();
    expect(find.text('Phi-4 14B'), findsNothing);
    await t.tap(find.widgetWithText(FilterChip, 'تقدير يناسب كارت 16GB'));
    await t.pumpAndSettle();
    expect(find.text('Qwen2.5-Coder-32B'), findsNothing);
    await t.enterText(find.byKey(const ValueKey('local-library-search')), '7b');
    await t.pumpAndSettle();
    expect(find.text('Qwen2.5-Coder-7B'), findsOneWidget);
    expect(sessions.calls, isEmpty);
  });

  testWidgets('only chosen host opens authoritative model manager', (t) async {
    final sessions = _LibrarySessions(['a-server', 'b-server']);
    await t.pumpWidget(MaterialApp(home: ModelLibrary(sessions)));
    await t.pumpAndSettle();
    final manage =
        find.widgetWithText(FilledButton, 'إدارة النماذج على السيرفر المختار');
    await t.ensureVisible(manage);
    expect(t.widget<FilledButton>(manage).onPressed, isNull);
    await t.ensureVisible(find.byType(DropdownButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.byType(DropdownButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('b-server').last);
    await t.pumpAndSettle();
    await t.ensureVisible(manage);
    await t.pumpAndSettle();
    await t.tap(manage);
    await t.pumpAndSettle();
    expect(sessions.calls, ['b-server:null:null']);
    expect(find.textContaining('مدير النماذج · b-server'), findsOneWidget);
    expect(find.textContaining('جهّز محرك النموذج'), findsOneWidget);
  });
}
