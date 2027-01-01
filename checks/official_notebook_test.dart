import 'dart:convert';
import 'dart:io';

import 'package:colab_super/core/runtime/official_notebook.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only exact official Kaggle external editor link accepted', () {
    const p = 'https://kkb-production.jupyter-proxy.kaggle.net';
    const t = 'synthetic-fixture-12345';
    final good = OfficialNotebookKernel.kaggle('$p/k/123/$t/proxy');
    good.close();
    for (final text in [
      'http://kkb-production.jupyter-proxy.kaggle.net/k/123/$t/proxy',
      'https://kkb-production.jupyter-proxy.kaggle.net.evil.test/k/123/$t/proxy',
      'https://evil.test/k/123/$t/proxy',
      '$p/k/123/$t/proxy?redirect=evil.test',
      '$p/k/123/$t/proxy/../api',
      '$p/k/123/%2F$t/proxy',
      '$p/k/notnumber/$t/proxy',
      '$p/k/123/$t/proxy#fragment',
    ]) {
      expect(() => OfficialNotebookKernel.kaggle(text),
          throwsA(isA<NotebookTransportError>()));
    }
  });

  test('Google OAuth missing or malformed fails without network', () {
    for (final token in [
      '',
      'short',
      'contains space',
      'a\nAuthorization: b'
    ]) {
      expect(() => ColabOfficialApi(token),
          throwsA(isA<NotebookTransportError>()));
    }
  });

  test(
    'Colab preflight reads tier before eligibility and refuses redirects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      var mode = 'normal';
      server.listen((request) async {
        requests.add(request.uri.path);
        expect(request.method, 'GET');
        expect(request.uri.hasQuery, isFalse);
        expect(
          request.headers.value('authorization'),
          'Bearer synthetic-colab-fixture',
        );
        final response = request.response;
        response.headers.contentType = ContentType.json;
        if (request.uri.path == '/v1beta/subscription') {
          if (mode == 'auth') {
            response.statusCode = 401;
          } else if (mode == 'redirect') {
            response.statusCode = 302;
            response.headers.set('location', '/never-follow');
          } else {
            response.write(
              jsonEncode({
                'name': 'subscription',
                'tier': mode == 'unknown'
                    ? 'SUBSCRIPTION_TIER_UNSPECIFIED'
                    : 'SUBSCRIPTION_TIER_FREE',
              }),
            );
          }
        } else if (request.uri.path == '/v1beta/runtimespecs') {
          response.write(
            jsonEncode({
              'runtimeSpecs': [
                {
                  'eligible': true,
                  'key': {
                    'variant': 'VARIANT_CPU',
                    'accelerator': 'NONE',
                    'shape': 'SHAPE_STANDARD',
                  },
                },
                {
                  'eligible': false,
                  'key': {
                    'variant': 'VARIANT_GPU',
                    'accelerator': 'T4',
                    'shape': 'SHAPE_STANDARD',
                  },
                },
              ],
            }),
          );
        } else {
          fail('Unexpected path');
        }
        await response.close();
      });
      final api = ColabOfficialApi.localLab(
        Uri.parse('http://127.0.0.1:${server.port}/'),
        'synthetic-colab-fixture',
      );
      addTearDown(api.close);
      final access = await api.preflight();
      expect(access.tier, 'SUBSCRIPTION_TIER_FREE');
      expect(access.eligible.single['variant'], 'VARIANT_CPU');
      expect(requests, ['/v1beta/subscription', '/v1beta/runtimespecs']);
      for (final scenario in ['auth', 'unknown', 'redirect']) {
        mode = scenario;
        requests.clear();
        await expectLater(
          api.preflight(),
          throwsA(isA<NotebookTransportError>()),
        );
        expect(requests, ['/v1beta/subscription']);
      }
      expect(
        () => ColabOfficialApi.localLab(
          Uri.parse('http://192.168.1.2:8888/'),
          'synthetic-colab-fixture',
        ),
        throwsA(isA<NotebookTransportError>()),
      );
    },
  );

  test('lab constructor rejects any non-loopback endpoint', () {
    expect(
        () => OfficialNotebookKernel.localLab(
            Uri.parse('http://192.168.1.2:8888/'), 'synthetic-fixture-12345'),
        throwsA(isA<NotebookTransportError>()));
  });
  test(
      'authenticated HTTP and WS fixture correlates execution and rejects false success',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var mode = 'success';
    var executions = 0;
    final tags = <String>[];
    server.listen((request) async {
      if (request.headers.value('authorization') !=
          'token synthetic-fixture-12345') {
        request.response.statusCode = 403;
        await request.response.close();
        return;
      }
      if (request.uri.path == '/api/kernels') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode([
          {'id': 'fixture-kernel'}
        ]));
        await request.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(request);
      ws.listen((raw) {
        executions++;
        final req = jsonDecode(raw as String) as Map;
        final id = req['header']['msg_id'] as String;
        final code = req['content']['code'] as String;
        final nonce = RegExp(r'CS-([a-f0-9]{32})-').firstMatch(code)!.group(1);
        tags.add(nonce!.substring(0, 8));
        expect(code, contains('str(6*7)'));
        expect(req['content']['store_history'], isFalse);
        void frame(String channel, String type, Map content, String parent) {
          ws.add(jsonEncode({
            'channel': channel,
            'header': {'msg_type': type},
            'parent_header': {'msg_id': parent},
            'content': content
          }));
        }

        // A correct-looking response for another execution must not count.
        frame('iopub', 'stream', {'name': 'stdout', 'text': 'CS-$nonce-42\n'},
            'other');
        frame(
            'iopub',
            'stream',
            {
              'name': 'stdout',
              'text': mode == 'success' ? 'CS-$nonce-42\n' : 'wrong\n'
            },
            id);
        frame('iopub', 'status', {'execution_state': 'idle'}, id);
        frame('shell', 'execute_reply', {'status': 'ok'}, id);
      });
    });
    final base = Uri.parse('http://127.0.0.1:${server.port}/');
    final valid =
        OfficialNotebookKernel.localLab(base, 'synthetic-fixture-12345');
    final invalid =
        OfficialNotebookKernel.localLab(base, 'synthetic-invalid-token');
    addTearDown(valid.close);
    addTearDown(invalid.close);
    await expectLater(
        invalid.kernels(), throwsA(isA<NotebookTransportError>()));
    expect(await valid.kernels(), ['fixture-kernel']);
    expect(await valid.probe('fixture-kernel'), tags.single);
    mode = 'incorrect';
    await expectLater(
        valid.probe('fixture-kernel'),
        throwsA(isA<NotebookTransportError>()
            .having((e) => e.code, 'code', 'incorrect_result')));
    expect(executions, 2);
    expect(tags.toSet(), hasLength(2));
  });
}
