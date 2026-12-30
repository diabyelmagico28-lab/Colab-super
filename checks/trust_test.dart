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
}
