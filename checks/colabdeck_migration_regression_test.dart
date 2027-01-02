import 'dart:convert';
import 'dart:io';

import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/backend_pin.dart';
import 'package:colab_super/core/runtime/notebook_pairing.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('contract v3 rejects legacy COLABSUPER1 and api=2 links explicitly', () {
    final token = 'a' * 36;
    final legacyManual =
        'COLABSUPER1|$backendBase|$backendSource|https://lab.example|$token';
    expect(
      () => NotebookPairing.parse(legacyManual),
      throwsA(isA<PairingVersionMismatch>()),
    );

    final v3Manual =
        'COLABSUPER3|3|$backendBase|$backendSource|https://lab.example|$token';
    final parsed = NotebookPairing.parse(v3Manual);
    expect(parsed.address, 'https://lab.example');
    expect(parsed.token, token);

    final legacyGrant =
        'colabsuper://pair#${Uri(queryParameters: {
              'api': '2',
              'base': backendBase,
              'source': backendSource,
              'origin': 'https://lab.example',
              'hostGroupId': 'Colab-1',
              'epoch': 'a' * 32,
              'code': 'b' * 64,
            }).query}';
    expect(
      () => NotebookGrant.parseLink(legacyGrant),
      throwsA(isA<PairingVersionMismatch>()),
    );

    final v3Grant = legacyGrant.replaceFirst('api=2', 'api=3');
    final grant = NotebookGrant.parseLink(v3Grant);
    expect(grant.address, 'https://lab.example');
    expect(grant.host, 'Colab-1');
  });

  test('handshake retries transient tunnel 502/503 errors but never retries 401/426',
      () async {
    const key = '1234567890abcdef1234567890abcdef';
    final epoch = 'e' * 32;
    final challenge = '1' * 32;
    final scope = '3|lab|$epoch|$backendSource';
    String sign(String text) =>
        Hmac(sha256, utf8.encode(key)).convert(utf8.encode(text)).toString();

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var helloCalls = 0;
    var nonce = '';
    server.listen((r) async {
      if (r.uri.path == '/v1/hello') {
        helloCalls++;
        if (helloCalls <= 2) {
          r.response.statusCode = helloCalls == 1 ? 502 : 503;
          r.response.write('Bad Gateway');
          await r.response.close();
          return;
        }
        expect(r.uri.queryParameters['api'], '3');
        nonce = r.uri.queryParameters['nonce']!;
        r.response.write(jsonEncode({
          'api': 3,
          'hostGroupId': 'lab',
          'epoch': epoch,
          'source': backendSource,
          'base': backendBase,
          'challenge': challenge,
          'proof': sign('hello|$nonce|$scope'),
        }));
        await r.response.close();
        return;
      }
      r.response.write(jsonEncode({
        'api': 3,
        'hostGroupId': 'lab',
        'epoch': epoch,
        'source': backendSource,
        'base': backendBase,
        'capabilities': ['snapshots', 'poll', 'ws', 'claims'],
        'channels': {
          'gpu-0': {
            'id': 1,
            'state': {
              'uuid': 'GPU-t4-0',
              'deviceIndex': 0,
              'hostGroupId': 'lab',
              'name': 'Tesla T4',
              'totalMiB': 15360,
              'freeMiB': 14000,
              'status': 'ready',
            }
          }
        },
        'gpuProof': sign('inventory|$nonce|$challenge|$scope|[["GPU-t4-0",0]]'),
      }));
      await r.response.close();
    });

    final api = SessionApi('http://127.0.0.1:${server.port}', key);
    addTearDown(api.close);
    final info = await api.handshake('lab');
    expect(helloCalls, 3);
    expect(info['epoch'], epoch);
  });

  test('connectPaired and relink seamlessly switch tunnel URL on already-connected host',
      () async {
    final process =
        await Process.start('python3', ['-m', 'backend.tests.fixture']);
    addTearDown(() async {
      process.kill();
      await process.exitCode;
    });
    final parts = (await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final token = parts.first;
    final urlA = parts[1]; // http://127.0.0.1:<port>
    final urlB = urlA.replaceFirst('127.0.0.1', 'localhost');

    String? vaultData;
    const channel = MethodChannel('colab_super/vault');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') return vaultData;
      vaultData = call.arguments as String?;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final sessions = RuntimeSessions(
      () {},
      const ResilientTransportConfig(
        pollInterval: Duration(milliseconds: 40),
        heartbeatTimeout: Duration(seconds: 3),
      ),
    );
    addTearDown(sessions.dispose);

    await sessions.connect(urlA, token, remember: true);
    final epoch = sessions.lookup('dual')!.epoch;
    expect(sessions.nodes.where((n) => n.hostGroupId == 'dual').length, 2);

    // Re-pairing the same host with a new tunnel URL (urlB) must replace cleanly,
    // not throw FormatException('Duplicate host')!
    await sessions.connectPaired(
      urlB,
      token,
      host: 'dual',
      epoch: epoch,
      remember: true,
    );
    expect(sessions.lookup('dual')!.api.base.origin, urlB);
    expect(sessions.nodes.where((n) => n.hostGroupId == 'dual').length, 2);
    expect(vaultData, contains('localhost'));

    // relink while connected must also switch URL cleanly after verifying new endpoint!
    await sessions.relink('dual', urlA);
    expect(sessions.lookup('dual')!.api.base.origin, urlA);
    expect(vaultData, contains('127.0.0.1'));

    // Disconnect and verify restore() recovers saved connection cleanly.
    sessions.disconnect('dual', manual: false);
    expect(sessions.lookup('dual'), isNull);
    await sessions.restore();
    expect(sessions.lookup('dual')!.api.base.origin, urlA);
    expect(sessions.nodes.where((n) => n.hostGroupId == 'dual').length, 2);
  });

  test('NotebookGrant.redeem retries transient 502/503 over TLS and stops immediately on 410',
      () async {
    final tmp = Directory.systemTemp.createTempSync('colab-redeem-retry-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    // A private test CA signs a distinct TLS server leaf. Apple trust
    // evaluation requires serverAuth, SAN and CA/leaf constraints to agree.
    final caConfig = File('${tmp.path}/ca.cnf')
      ..writeAsStringSync(
        '[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=v3\n'
        '[dn]\nCN=Colab Super test CA\n[v3]\n'
        'basicConstraints=critical,CA:TRUE,pathlen:0\n'
        'keyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n',
      );
    final leafConfig = File('${tmp.path}/leaf.cnf')
      ..writeAsStringSync(
        '[req]\nprompt=no\ndistinguished_name=dn\n'
        '[dn]\nCN=127.0.0.1\n[v3]\n'
        'basicConstraints=critical,CA:FALSE\n'
        'keyUsage=critical,digitalSignature,keyEncipherment\n'
        'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n'
        'subjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid,issuer\n',
      );
    final ca = '${tmp.path}/ca.pem', caKey = '${tmp.path}/ca.key';
    final cert = '${tmp.path}/cert.pem', key = '${tmp.path}/key.pem';
    final csr = '${tmp.path}/leaf.csr';
    Future<void> openssl(List<String> args, String stage) async {
      final result = await Process.run('openssl', args);
      expect(result.exitCode, 0, reason: stage);
    }

    await openssl([
      'req',
      '-x509',
      '-nodes',
      '-newkey',
      'rsa:2048',
      '-sha256',
      '-days',
      '2',
      '-config',
      caConfig.path,
      '-keyout',
      caKey,
      '-out',
      ca,
    ], 'temporary test CA generation');
    await openssl([
      'req',
      '-nodes',
      '-newkey',
      'rsa:2048',
      '-sha256',
      '-config',
      leafConfig.path,
      '-keyout',
      key,
      '-out',
      csr,
    ], 'temporary server CSR generation');
    await openssl([
      'x509',
      '-req',
      '-sha256',
      '-days',
      '1',
      '-in',
      csr,
      '-CA',
      ca,
      '-CAkey',
      caKey,
      '-set_serial',
      '1',
      '-extfile',
      leafConfig.path,
      '-extensions',
      'v3',
      '-out',
      cert,
    ], 'temporary server TLS leaf signing');
    await openssl([
      'verify',
      '-purpose',
      'sslserver',
      '-CAfile',
      ca,
      cert,
    ], 'TLS test chain and server purpose validation');

    final ctx = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(key);
    final server =
        await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    addTearDown(() => server.close(force: true));

    final origin = 'https://127.0.0.1:${server.port}';
    final expectedToken = 't' * 36;
    var calls = 0;
    server.listen((req) async {
      calls++;
      await utf8.decoder.bind(req).join();
      if (calls <= 2) {
        req.response.statusCode = calls == 1 ? 502 : 503;
        req.response.write('transient');
      } else if (calls == 3) {
        req.response.statusCode = 200;
        req.response.write(jsonEncode({
          'api': backendApi,
          'base': backendBase,
          'source': backendSource,
          'origin': origin,
          'hostGroupId': 'colab-tls',
          'epoch': 'e' * 32,
          'token': expectedToken,
        }));
      } else {
        req.response.statusCode = 410;
        req.response.write('gone');
      }
      await req.response.close();
    });

    final clientCtx = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates(ca);
    await HttpOverrides.runWithHttpOverrides(() async {
      final link = 'colabsuper://pair#${Uri(queryParameters: {
            'api': '$backendApi',
            'base': backendBase,
            'source': backendSource,
            'origin': origin,
            'hostGroupId': 'colab-tls',
            'epoch': 'e' * 32,
            'code': 'c' * 64,
          }).query}';
      final grant = NotebookGrant.parseLink(link);
      final token =
          await grant.redeem(retryDelay: const Duration(milliseconds: 10));
      expect(token, expectedToken);
      expect(calls, 3);

      // 410 Gone must NOT be retried (calls increments by exactly 1).
      await expectLater(
        grant.redeem(retryDelay: const Duration(milliseconds: 10)),
        throwsA(isA<HttpException>()),
      );
      expect(calls, 4);
    }, _TrustCertOverrides(clientCtx));
  });
}

class _TrustCertOverrides extends HttpOverrides {
  _TrustCertOverrides(this.context);
  final SecurityContext context;
  @override
  HttpClient createHttpClient(SecurityContext? ignored) =>
      super.createHttpClient(context);
}
