import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/sessions/presentation/model_manager.dart';

class _ModelSession extends RuntimeSessions {
  _ModelSession() : super(() {}, const ResilientTransportConfig());
  final actions = <String>[];
  bool active = false;
  @override
  Future<Json> manage(String host, {String? action, String? id}) async {
    if (action != null) {
      actions.add(action);
      expect(id, 'demo');
      if (action == 'install_start') active = true;
    }
    return {
      'configured': true,
      'action': null,
      'active': active ? 'demo' : null,
      'metrics': {},
      'models': [
        {
          'id': 'demo',
          'name': 'Fixture model',
          'repo': 'fixture/fixture',
          'license': 'mit',
          'revision': 'fixture-revision',
          'quant': 'Q4',
          'language': 'multi',
          'received': active ? 1024 : 0,
          'size': 1024,
          'speed': 0,
          'present': active,
          'devices': [0],
        }
      ],
    };
  }
}

void main() {
  testWidgets('one approved install-and-start request, no optimistic action',
      (tester) async {
    final s = _ModelSession();
    addTearDown(s.dispose);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ModelManager(s, 'fixture'))));
    await tester.pumpAndSettle();
    expect(s.actions, isEmpty);
    await tester.tap(find.text('تثبيت وتشغيل'));
    await tester.pumpAndSettle();
    expect(s.actions, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'تثبيت وتشغيل').last);
    await tester.pumpAndSettle();
    expect(s.actions, ['install_start']);
    expect(find.textContaining('نشط'), findsOneWidget);
  });
}
