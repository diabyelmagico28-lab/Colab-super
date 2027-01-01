import 'dart:io';

import 'package:colab_super/core/runtime/official_notebook.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('actual local Jupyter HTTP and websocket kernel execution', () async {
    final env = Platform.environment;
    expect(env['RUN_LIVE_TESTS'], '1');
    final base = Uri.parse(env['CS_JUPYTER_LAB_URL']!);
    final client =
        OfficialNotebookKernel.localLab(base, env['CS_JUPYTER_LAB_TOKEN']!);
    final bad =
        OfficialNotebookKernel.localLab(base, 'synthetic-incorrect-token');
    try {
      await expectLater(bad.kernels(), throwsA(isA<NotebookTransportError>()));
      final ids = await client.kernels();
      expect(ids, contains(env['CS_JUPYTER_LAB_KERNEL']));
      await client.probe(env['CS_JUPYTER_LAB_KERNEL']!);
      // A second genuine execution must independently answer a fresh nonce.
      await client.probe(env['CS_JUPYTER_LAB_KERNEL']!);
      await expectLater(client.probe('missing-kernel'),
          throwsA(isA<NotebookTransportError>()));
    } finally {
      bad.close();
      client.close();
    }
  }, timeout: const Timeout(Duration(seconds: 90)));
}
