import 'dart:convert';
import 'dart:io';

import 'package:colab_super/core/models/gpu_job.dart';
import 'package:colab_super/core/models/runtime_connection.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/state/default_workspace_seeds.dart';
import 'package:colab_super/core/state/workspace_coordinator.dart';
import 'package:colab_super/core/storage/workspace_storage.dart';
import 'package:flutter_test/flutter_test.dart';

String node(int index) => 'pair:gpu-$index';

Future<void> until(bool Function() predicate, String description) async {
  for (var i = 0; i < 160; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail(description);
}

Future<(WorkspaceCoordinator, File)> start(int dropped) async {
  final dir = await Directory.systemTemp.createTemp('pair-');
  addTearDown(() => dir.delete(recursive: true));
  final marker = File('${dir.path}/$dropped');
  final process = await Process.start(
      'python3', ['-m', 'backend.tests.failover_fixture', marker.path]);
  final errors = process.stderr.transform(utf8.decoder).join();
  addTearDown(() async {
    process.kill();
    await process.exitCode;
    expect(await errors, isNot(contains('Traceback')));
  });
  final info = (await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first)
      .split(' ');
  const sample = DefaultWorkspaceSeeds.sampleVideoManifest;
  final half = sample.copyWith(chunks: [
    for (final x in sample.chunks)
      if (x.sceneIndex <= 6)
        x.copyWith(
          status: SceneChunkStatus.savedOnDrive,
          assignedNodeId: node((x.sceneIndex - 1) % 2),
          driveCheckpointPath: 'saved/${x.sceneIndex}',
        )
      else
        x,
  ]);
  final c = WorkspaceCoordinator(
      storage: InMemoryWorkspaceStorage(), initialManifest: half);
  addTearDown(c.dispose);
  await c.sessions.connect(info.first, info.last);
  await until(
      () => [0, 1]
          .every((i) => c.sessions.mode(node(i)) == TransportMode.webSocket),
      'two live sockets');
  expect(c.videoManifest, same(half));
  c.simulateParallelVideoDistribution();
  for (final i in [0, 1]) {
    expect(
        c.videoManifest.chunks
            .where((s) => !s.isDone && s.assignedNodeId == node(i)),
        hasLength(3));
  }
  return (c, marker);
}

void main() {
  for (final dropped in [0, 1]) {
    test(
        'CUDA:$dropped disappears while peer is busy, peer resumes each pending scene once',
        () async {
      final (c, marker) = await start(dropped);
      final peer = 1 - dropped;
      final original = c.videoManifest.chunks;
      await c.sessions.reserve('pair', [peer]);
      await until(
          () => c.gpuPool.findById(node(peer))?.status == NodeStatus.busy,
          'peer busy');
      await marker.create();
      await until(
          () => c.gpuPool.onlineGpuNodes.length == 1, 'device disappeared');
      expect(c.gpuPool.onlineGpuNodes.single.id, node(peer));
      expect(c.videoManifest.chunks.where((x) => x.awaitingGpu), hasLength(6));
      var previous = c.videoManifest.chunks;
      final starts = <int>[];
      void record() {
        final current = c.videoManifest.chunks;
        for (var i = 0; i < current.length; i++) {
          if (!identical(previous[i], current[i]) &&
              current[i].status == SceneChunkStatus.rendering) {
            starts.add(current[i].sceneIndex);
          }
        }
        previous = current;
      }

      c.addListener(record);
      await c.sessions.release('pair');
      await until(
          () => c.gpuPool.findById(node(peer))!.isIdleReady, 'peer free');
      expect(c.videoManifest.chunks.where((s) => s.awaitingGpu), isEmpty);
      expect(
          c.videoManifest.chunks
              .where((s) => !s.isDone && s.assignedNodeId == node(peer)),
          hasLength(6));
      expect(c.videoManifest.completedCount, 6);
      final resumed = c.videoManifest.chunks;
      await marker.delete();
      await until(
          () => c.gpuPool.onlineGpuNodes.length == 2, 'device reappeared');
      c.removeListener(record);
      expect(starts, [7, 8, 9, 10, 11, 12]);
      for (var i = 0; i < 12; i++) {
        expect(c.videoManifest.chunks[i], same(resumed[i]));
        if (i < 6) expect(resumed[i], same(original[i]));
      }
      expect(c.videoManifest.chunks.map((x) => x.sceneIndex).toSet(),
          hasLength(12));
    });
  }
  test('manual disconnect during peer reservation also resumes after release',
      () async {
    final (c, _) = await start(0);
    await c.sessions.reserve('pair', [1]);
    await until(
        () => c.gpuPool.findById(node(1))?.status == NodeStatus.busy, 'busy');
    c.sessions.toggle(node(0));
    expect(c.videoManifest.chunks.where((s) => s.awaitingGpu), hasLength(6));
    await c.sessions.release('pair');
    await until(() => c.gpuPool.findById(node(1))!.isIdleReady, 'release');
    expect(
        c.videoManifest.chunks
            .where((s) => !s.isDone && s.assignedNodeId == node(1)),
        hasLength(6));
    final result = c.videoManifest.chunks;
    c.sessions.toggle(node(0));
    await until(() => c.gpuPool.onlineGpuNodes.length == 2, 'resume first');
    for (var i = 0; i < 12; i++) {
      expect(c.videoManifest.chunks[i], same(result[i]));
    }
  });
}
