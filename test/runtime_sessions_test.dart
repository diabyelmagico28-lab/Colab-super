import 'package:colab_super/app/app.dart';
import 'package:colab_super/core/models/runtime_connection.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/state/multi_gpu_pool.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only HTTPS outside loopback, no embedded secrets or short tokens', () {
    for (final address in [
      'http://example.org',
      'https://a:b@example.org',
      'https://example.org?token=X',
      'https://example.org/path'
    ]) {
      expect(() => SessionApi(address, 'a' * 32), throwsFormatException);
    }
    expect(
        () => SessionApi('https://example.org', 'bad'), throwsFormatException);
  });

  test('resumable cursor rejects gaps, skips duplicates and resets on new boot',
      () {
    final api = SessionApi('http://127.0.0.1:1234', 'x' * 32);
    addTearDown(api.close);
    final observed = <int>[];
    final stream = DeviceStream(api, 'gpu-0', 'a', 1, (state, mode) {
      if (state != null) observed.add(state['value'] as int);
    }, () {});
    void emit(int id, {String epoch = 'a', bool reset = false}) {
      stream.accept({
        'epoch': epoch,
        'channel': 'gpu-0',
        'reset': reset,
        'events': [
          {
            'id': id,
            'state': {'value': id}
          }
        ]
      }, TransportMode.resumablePolling);
    }

    emit(2);
    emit(2);
    expect(() => emit(4), throwsFormatException);
    expect(() => emit(3, epoch: 'b'), throwsFormatException);
    expect(stream.cursor.lastEventId, 2);
    emit(1, epoch: 'b', reset: true);
    stream.close();
    emit(2, epoch: 'b');
    expect(observed, [2, 1]);
  });

  test(
      'busy GPUs excluded from all new work; available memory uses actual free VRAM',
      () {
    final device = DefaultWorkspaceSeeds.initialNodes.first
        .copyWith(status: NodeStatus.busy);
    final pool = MultiGpuPool([device]);
    expect(pool.pickWorkerNodeForAgent(), isNull);
    expect(pool.pickNodeForChat(), isNull);
    expect(pool.availableVideoRenderNodes(), isEmpty);
    expect(
        pool
            .buildModelShardPlan(
                DefaultWorkspaceSeeds.shardedModelPresets.first)
            .fitsInCluster,
        isFalse);
    const partial = RuntimeConnection(
        id: 'n',
        label: 'test',
        provider: RuntimeProvider.customServer,
        vramGb: 16,
        freeVramGb: 6);
    expect(partial.usableVramGb, closeTo(3.6, 0.01));
    expect(partial.copyWith(role: GpuNodeRole.videoRenderOnly).freeVramGb, 6);
  });

  testWidgets(
      'Arabic server dialog rejects nonsecure remote address and masks token',
      (t) async {
    await t.pumpWidget(const ColabSuperApp());
    await t.tap(find.byTooltip('المزيد'));
    await t.pumpAndSettle();
    await t.tap(find.text('جلسات GPU'));
    await t.pumpAndSettle();
    await t.tap(find.text('ربط سيرفر'));
    await t.pumpAndSettle();
    final fields = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField));
    expect(t.widget<TextField>(fields.last).obscureText, isTrue);
    await t.enterText(fields.first, 'http://example.org');
    await t.enterText(fields.last, 't' * 32);
    await t.tap(find.text('اتصال'));
    await t.pumpAndSettle();
    expect(find.textContaining('راجع عنوان HTTPS'), findsOneWidget);
  });
}
