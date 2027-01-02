import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:colab_super/app/app.dart';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/backend_pin.dart';
import 'package:colab_super/core/runtime/notebook_pairing.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/sessions/presentation/notebook_pair_dialog.dart';

String link(
    {String origin = 'https://trusted.fixture.invalid:8443',
    String code = '',
    String host = 'fixture',
    String epoch = '',
    String? source}) {
  final p = {
    'api': '$backendApi',
    'base': backendBase,
    'source': source ?? backendSource,
    'origin': origin,
    'hostGroupId': host,
    'epoch': epoch.isEmpty ? 'a' * 32 : epoch,
    'code': code.isEmpty ? 'b' * 64 : code
  };
  return 'colabsuper://pair#${Uri(queryParameters: p).query}';
}

class FakePairSessions extends RuntimeSessions {
  FakePairSessions() : super(() {}, const ResilientTransportConfig());
  final calls = <Map<String, Object>>[];
  @override
  Future<void> connectPaired(String address, String token,
      {required String host,
      required String epoch,
      bool remember = false}) async {
    calls.add({
      'address': address,
      'token': token,
      'host': host,
      'epoch': epoch,
      'remember': remember
    });
  }
}

class TrustFixture extends HttpOverrides {
  TrustFixture(this.context);
  final SecurityContext context;
  @override
  HttpClient createHttpClient(SecurityContext? ignored) =>
      super.createHttpClient(context);
}

void main() {
  test(
      'pairing fragment validates exact pins, rejects injection, fake schemes and duplicate keys',
      () {
    final p = NotebookGrant.parseLink(link());
    expect(p.address, 'https://trusted.fixture.invalid:8443');
    expect(p.host, 'fixture');
    expect(p.epoch, 'a' * 32);
    expect(p.code, 'b' * 64);
    for (final bad in [
      link(origin: 'http://trusted.fixture.invalid'),
      link(origin: 'https://x@y.invalid'),
      link(origin: 'https://trusted.fixture.invalid/?a=b'),
      link(code: 'bad'),
      link(epoch: '1'),
      '${link()}&code=${'c' * 64}',
      link().replaceFirst('colabsuper:', 'https:'),
      link().replaceFirst('pair#', 'pair?token=x#'),
      link().replaceFirst('pair#', 'pair/other#')
    ]) {
      expect(() => NotebookGrant.parseLink(bad), throwsFormatException);
    }
    expect(() => NotebookGrant.parseLink(link(source: '0' * 64)),
        throwsA(isA<PairingVersionMismatch>()));
  });

  testWidgets(
      'deep-link dialog only redeems after explicit origin confirmation',
      (t) async {
    final s = FakePairSessions();
    addTearDown(s.dispose);
    int exchanges = 0;
    final p = NotebookGrant.parseLink(link());
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) =>
                            NotebookPairDialog(s, p, exchange: (_) async {
                              exchanges++;
                              return 'fixture-' * 5;
                            })),
                    child: const Text('open'))))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('https://trusted.fixture.invalid:8443'), findsOneWidget);
    expect(find.text('b' * 64), findsNothing);
    expect(exchanges, 0);
    expect(s.calls, isEmpty);
    expect(
        t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, false);
    await t.tap(find.text('اتصل الآن'));
    await t.pumpAndSettle();
    expect(exchanges, 1);
    expect(s.calls.single['host'], 'fixture');
    expect(s.calls.single['epoch'], 'a' * 32);
    expect(s.calls.single['remember'], false);
  });

  testWidgets('warm app link consumed once and not treated as navigator route',
      (t) async {
    await t.pumpWidget(const ColabSuperApp());
    await t.pumpAndSettle();
    final observer =
        t.state(find.byType(ColabSuperApp)) as WidgetsBindingObserver;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(
        await observer
            .didPushRouteInformation(RouteInformation(uri: Uri.parse(link()))),
        true);
    await t.pump();
    expect(find.text('تأكيد الربط من الدفتر'), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('تأكيد الربط من الدفتر'), findsOneWidget);
    expect(find.text('b' * 64), findsNothing);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
    expect(
        await observer
            .didPushRouteInformation(RouteInformation(uri: Uri.parse(link()))),
        true);
    await t.pumpAndSettle();
    expect(find.text('تأكيد الربط من الدفتر'), findsNothing);
    expect(
        await observer.didPushRouteInformation(
            RouteInformation(uri: Uri.parse('colabsuper://pair#invalid'))),
        true);
    await t.pumpAndSettle();
    expect(find.text('تأكيد الربط من الدفتر'), findsNothing);
  });

  testWidgets('cold app link uses home and presents a single confirmation',
      (t) async {
    t.binding.platformDispatcher.defaultRouteNameTestValue = link();
    addTearDown(t.binding.platformDispatcher.clearDefaultRouteNameTestValue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpWidget(const ColabSuperApp());
    await t.pumpAndSettle();
    expect(find.text('تأكيد الربط من الدفتر'), findsOneWidget);
    expect(find.text('b' * 64), findsNothing);
    await t.tap(find.text('إلغاء'));
    await t.pumpAndSettle();
  });

  test(
      'actual trusted TLS one-time HTTP grant and signed app-server connection',
      () async {
    final tmp = Directory.systemTemp.createTempSync('colab-pair-test-');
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
    final proc = await Process.start(
        'python3', ['-m', 'backend.tests.notebook_grant_fixture'],
        environment: {'PAIR_TEST_CERT': cert, 'PAIR_TEST_KEY': key});
    final errors = proc.stderr.transform(utf8.decoder).join();
    addTearDown(() async {
      proc.kill();
      await proc.exitCode;
      expect(await errors, isNot(contains('Traceback')));
    });
    final parts = (await proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    // A real connection must fail when the test CA has not been trusted.
    await HttpOverrides.runWithHttpOverrides(() async {
      final untrusted = SessionApi(parts[1], parts[0]);
      try {
        await expectLater(
          untrusted.handshake('pair-fixture'),
          throwsA(isA<HandshakeException>()),
        );
      } finally {
        untrusted.close();
      }
    }, TrustFixture(SecurityContext(withTrustedRoots: false)));
    final ctx = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates(ca);
    await HttpOverrides.runWithHttpOverrides(() async {
      final owner = SessionApi(parts[1], parts[0]);
      addTearDown(owner.close);
      final info = await owner.handshake('pair-fixture');
      final grantInfo = await owner
          .request('notebook/pair/issue', body: {'origin': parts[1]});
      final grant = NotebookGrant.parseLink(link(
          origin: parts[1],
          code: grantInfo['code'] as String,
          host: 'pair-fixture',
          epoch: info['epoch'] as String));
      final token = await grant.redeem();
      expect(token, parts[0]);
      final s = RuntimeSessions(() {}, const ResilientTransportConfig());
      addTearDown(s.dispose);
      await s.connectPaired(grant.address, token,
          host: grant.host, epoch: grant.epoch);
      expect(s.hosts, contains('pair-fixture'));
      expect(s.nodes, isNotEmpty);
      await expectLater(grant.redeem(), throwsA(isA<HttpException>()));
      await expectLater(
          s.connectPaired(grant.address, token,
              host: grant.host, epoch: 'b' * 32),
          throwsFormatException);
    }, TrustFixture(ctx));
  });
}
