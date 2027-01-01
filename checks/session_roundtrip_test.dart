import 'dart:convert';
import 'dart:io';

import 'package:colab_super/core/models/model_sharding.dart';
import 'package:colab_super/core/models/runtime_connection.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/core/runtime/diagnostics.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> until(bool Function() ready, String label) async {
  for (var i = 0; i < 120; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail(label);
}

void main() {
  test('revoked host session reports auth required and leaves peer usable',
      () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/revoked');
    final process = await Process.start('python3', ['-m', 'backend.tests.fixture'],
        environment: {'AUTH_REVOKE_TEST': marker.path});
    addTearDown(() async {
      process.kill();
      await process.exitCode;
    });
    final parts = (await process.stdout.transform(utf8.decoder)
        .transform(const LineSplitter()).first).split(' ');
    final diagnostics = <DiagnosticCode>[];
    final sessions = RuntimeSessions(() {},
        const ResilientTransportConfig(
            pollInterval: Duration(milliseconds: 40),
            heartbeatTimeout: Duration(seconds: 2)),
        onDiagnostic: diagnostics.add);
    addTearDown(sessions.dispose);
    await sessions.connect(parts[1], parts.first);
    await sessions.connect(parts[2], parts.first);
    await until(() => sessions.mode('dual:gpu-0') == TransportMode.webSocket &&
        sessions.mode('remote:gpu-0') == TransportMode.webSocket, 'initial sockets');
    marker.createSync();
    // Force a reconnect for only one stream; HTTP 401 must invalidate the
    // affected host's credentials, not restart a generation or other host.
    sessions.toggle('dual:gpu-0');
    sessions.toggle('dual:gpu-0');
    await until(() => diagnostics.contains(DiagnosticCode.authRequired),
        'explicit reauthentication required');
    expect(sessions.lookup('dual'), isNull);
    expect(sessions.lookup('remote'), isNotNull);
    expect(sessions.mode('remote:gpu-0'), TransportMode.webSocket);
    expect(sessions.warning, contains('الربط'));
    expect(diagnostics.where((x) => x == DiagnosticCode.authRequired), hasLength(1));
    marker.deleteSync();
    await sessions.connect(parts[1], parts.first);
    expect(sessions.lookup('dual'), isNotNull);
    expect(sessions.lookup('remote'), isNotNull);
  });

  test('live inventory requires trust, returns and detects replacement',
      () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/extra')..createSync();
    final p = await Process.start('python3', ['-m', 'backend.tests.fixture'],
        environment: {'CARD_TEST': marker.path});
    addTearDown(() async {
      p.kill();
      await p.exitCode;
    });
    final args = (await p.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final c = WorkspaceCoordinator(storage: InMemoryWorkspaceStorage());
    addTearDown(c.dispose);
    final s = c.sessions;
    await s.connect(args[1], args.first);
    expect(c.gpuPool.totalOnlinePhysicalGpus, 1);
    marker.writeAsStringSync('second');
    await until(() => s.offers('dual').isNotEmpty, 'trust request for GPU1');
    expect(c.gpuPool.totalOnlinePhysicalGpus, 1);
    await s.approveGpu('dual', 'gpu-1', 'GPU-second');
    await until(
        () => s.mode('dual:gpu-1') == TransportMode.webSocket, 'second socket');
    expect(c.gpuPool.totalOnlinePhysicalGpus, 2);
    marker.writeAsStringSync('');
    await until(() => c.gpuPool.totalOnlinePhysicalGpus == 1, 'disappear');
    marker.writeAsStringSync('second');
    await until(() => c.gpuPool.totalOnlinePhysicalGpus == 2, 'return');
    marker.writeAsStringSync('changed');
    await until(
        () => s.offers('dual')['gpu-1'] == 'GPU-changed', 'replacement');
    expect(s.nodes.length, 2);
    expect(c.gpuPool.totalOnlinePhysicalGpus, 1);
    await s.approveGpu('dual', 'gpu-1', 'GPU-changed');
    expect(s.nodes.length, 2);
    expect(c.gpuPool.totalOnlinePhysicalGpus, 2);
  });

  test(
      'Flutter coordinator and Python server: independent sockets, busy guard, resume and HTTP fallback',
      () async {
    final process =
        await Process.start('python3', ['-m', 'backend.tests.fixture']);
    final errors = process.stderr.transform(utf8.decoder).join();
    addTearDown(() async {
      process.kill();
      await process.exitCode;
      expect(await errors, isNot(contains('Traceback')));
    });

    final parts = (await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final token = parts.first;
    final c = WorkspaceCoordinator(storage: InMemoryWorkspaceStorage());
    addTearDown(c.dispose);
    final sessions = c.sessions;
    await sessions.connect(parts[1], token);
    const first = 'dual:gpu-0', second = 'dual:gpu-1', third = 'remote:gpu-0';
    await until(
        () =>
            sessions.mode(first) == TransportMode.webSocket &&
            sessions.mode(second) == TransportMode.webSocket,
        'two sockets');
    expect(c.gpuPool.totalOnlinePhysicalGpus, 2);
    expect(c.currentShardPlanPreview.topology,
        ShardingTopology.sameHostSplitConnections);
    expect(c.toggleActivateShardedModel(), isFalse);
    await expectLater(sessions.connect(parts[3], token), throwsFormatException);
    expect(c.gpuPool.nodes.length, 2);
    sessions.toggle(first);
    expect(c.activeShardPlan, isNull);
    expect(c.gpuPool.pickNodeForChat()?.id, second);
    final api = SessionApi(parts[1], token);
    addTearDown(api.close);
    await api.handshake('dual');
    final lease = await api.request('reserve', body: {
      'devices': [0, 1]
    });
    await until(() => c.gpuPool.findById(second)?.status == NodeStatus.busy,
        'busy card');
    expect(c.gpuPool.availableVideoRenderNodes(), isEmpty);
    expect(c.gpuPool.totalOnlineUsableVramGb, 0);
    expect(sessions.lastEventId(first), 1);
    await api.request('release', body: {'ticket': lease['ticket']});
    sessions.toggle(first);
    await until(
        () =>
            sessions.lastEventId(first) == 3 &&
            sessions.lastEventId(second) == 3,
        'missed busy/ready replay');
    expect(c.gpuPool.onlineGpuNodes.length, 2);
    await sessions.reserve('dual', [0, 1]);
    await until(
        () =>
            c.gpuPool.onlineGpuNodes.every((n) => n.status == NodeStatus.busy),
        'manual reservation');
    expect(sessions.reserved('dual'), isTrue);
    sessions.disconnect('dual');
    await sessions.connect(parts[1], token);
    expect(sessions.reserved('dual'), isTrue);
    await sessions.release('dual');
    await until(() => c.gpuPool.onlineGpuNodes.every((n) => n.isIdleReady),
        'manual release');
    await sessions.connect(parts[2], token);
    await until(
        () => sessions.mode(third) == TransportMode.webSocket, 'remote socket');
    await sessions.reserve('remote', [0]);
    await until(
        () =>
            sessions.mode(third) == TransportMode.resumablePolling &&
            sessions.lastEventId(third) == 2 &&
            c.gpuPool.findById(third)?.status == NodeStatus.busy,
        'polling after unexpected socket loss');
    await sessions.release('remote');
    await until(
        () =>
            sessions.lastEventId(third) == 3 &&
            c.gpuPool.findById(third)?.isIdleReady == true,
        'polling release');
    c.selectShardedModelPreset(
        c.shardedModelPresets.firstWhere((m) => m.parameterBillions == 70));
    expect(c.currentShardPlanPreview.fitsInCluster, isFalse);
    expect(c.currentShardPlanPreview.slices, isEmpty);
    c.simulateParallelVideoDistribution();
    sessions.disconnect('dual');
    expect(
        c.videoManifest.chunks.every((m) => m.assignedNodeId == third), isTrue);
    sessions.disconnect('remote');
    expect(c.gpuPool.totalOnlinePhysicalGpus, 0);
    expect(sessions.active, isFalse);
  });
}
