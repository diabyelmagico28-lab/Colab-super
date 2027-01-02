import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:colab_super/core/runtime/backend_pin.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/core/runtime/session_transport.dart';

void main() {
  test('mismatched host version never receives bearer', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final headers = <String?>[];
    server.listen((r) async {
      headers.add(r.headers.value(HttpHeaders.authorizationHeader));
      r.response.write('{"api":1}');
      await r.response.close();
    });
    final api = SessionApi('http://127.0.0.1:${server.port}', 'x' * 32);
    addTearDown(() async {
      api.close();
      await server.close(force: true);
    });
    await expectLater(api.handshake(null), throwsA(isA<IncompatibleServer>()));
    await expectLater(api.request('sessions'), throwsStateError);
    expect(headers, [null]);
  });
  test('signed host cannot substitute an unsigned or altered GPU inventory',
      () async {
    const key = '1234567890abcdef1234567890abcdef';
    final epoch = 'e' * 32;
    final challenge = '1' * 32;
    final scope = '$backendApi|lab|$epoch|$backendSource';
    String sign(String text) =>
        Hmac(sha256, utf8.encode(key)).convert(utf8.encode(text)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var nonce = '', mode = '';
    server.listen((r) async {
      final data = <String, dynamic>{
        'api': backendApi,
        'hostGroupId': 'lab',
        'epoch': epoch,
        'source': backendSource,
        'base': backendBase
      };
      if (r.uri.path.endsWith('/hello')) {
        nonce = r.uri.queryParameters['nonce']!;
        data['challenge'] = challenge;
        data['proof'] = sign('hello|$nonce|$scope');
      } else {
        data['capabilities'] = ['snapshots', 'poll', 'ws', 'claims'];
        data['channels'] = {
          'gpu-0': {
            'state': {'uuid': 'GPU-a', 'deviceIndex': 0, 'hostGroupId': 'lab'}
          }
        };
        final attested = mode == 'uuid' ? 'GPU-b' : 'GPU-a';
        final bound = mode == 'epoch' ? 'old' : scope;
        final fresh = mode == 'replay' ? 'old' : nonce;
        if (mode != 'missing')
          data['gpuProof'] =
              sign('inventory|$fresh|$challenge|$bound|${jsonEncode([
                [attested, 0]
              ])}');
      }
      r.response.write(jsonEncode(data));
      await r.response.close();
    });
    final api = SessionApi('http://127.0.0.1:${server.port}', key);
    addTearDown(api.close);
    for (final fault in ['missing', 'uuid', 'epoch', 'replay']) {
      mode = fault;
      await expectLater(api.handshake('lab'), throwsFormatException,
          reason: mode);
      await expectLater(api.request('sessions'), throwsStateError);
    }
    mode = 'valid';
    expect((await api.handshake('lab'))['epoch'], epoch);
  });
}
