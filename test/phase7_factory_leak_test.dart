import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:colab_super/features/agent_factory/presentation/factory_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';

void main() {
  testWidgets('isolated repair factory disposes its new input controllers',
      (tester) async {
    final store = InMemoryWorkspaceStorage();
    final c = WorkspaceCoordinator(storage: store);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FactoryPanel(c))));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    c.dispose();
    // The fixture owns injected storage; release its own notifier too.
    store.error.dispose();
  }, experimentalLeakTesting: LeakTesting.settings.withTrackedAll());
}
