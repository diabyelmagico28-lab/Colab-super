import 'package:colab_super/app/app.dart';
import 'package:colab_super/features/shell/presentation/workspace_shell.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FailedStorage extends InMemoryWorkspaceStorage {
  @override
  Future<void> save() async {
    error.value = 'فشل حفظ الاختبار';
  }
}

void main() {
  testWidgets('Super composer does not carry draft across project change',
      (t) async {
    await t.pumpWidget(const ColabSuperApp());
    await t.tap(find.byTooltip('الوكيل Super'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'DRAFT-A');
    final c = t.widget<WorkspaceShell>(find.byType(WorkspaceShell)).coordinator;
    expect(c.saveProject('B', ''), isTrue);
    await t.pumpAndSettle();
    expect(c.activeProject.name, 'B');
    expect(find.text('DRAFT-A'), findsNothing);
  });
  testWidgets('Super does not confirm a failed save', (t) async {
    final store = FailedStorage();
    await t.pumpWidget(ColabSuperApp(storage: store));
    await t.tap(find.byTooltip('الوكيل Super'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'MESSAGE');
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pumpAndSettle();
    expect(find.text('فشل حفظ الاختبار'), findsOneWidget);
    expect(find.textContaining('تم تسجيل الرسالة محليًا'), findsNothing);
  });
}
