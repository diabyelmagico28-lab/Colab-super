import 'dart:convert';
import 'dart:io';
import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/storage/phone_profile.dart';
import 'package:colab_super/features/extensions/extension_backend.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('real v3 connection: profile isolation and approved remote install',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final proc =
        await Process.start('python3', ['-m', 'backend.tests.plugin_fixture']);
    addTearDown(() async {
      proc.kill();
      await proc.exitCode;
    });
    final args = (await proc.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first)
        .split(' ');
    final sessions = RuntimeSessions(() {}, const ResilientTransportConfig());
    final other = RuntimeSessions(() {}, const ResilientTransportConfig(),
        owner: PhoneProfile.two);
    addTearDown(sessions.dispose);
    addTearDown(other.dispose);
    await sessions.connect(args[1], args[0]);
    await other.connect(args[1], args[0]);
    final client = RuntimeExtensionBackend(sessions),
        second = RuntimeExtensionBackend(other);
    expect(client.hosts, ['lab']);
    final preview = await client.call('lab', 'preview_remote',
        {'name': 'Fixture', 'url': 'https://example.org/mcp'});
    final install = {
      'ticket': preview['ticket'],
      'approval': preview['preview']['sha256']
    };
    await expectLater(second.call('lab', 'install', install),
        throwsA(isA<ExtensionFailure>()));
    final installed = await client.call('lab', 'install', install);
    expect(installed['extension']['enabled'], false);
    expect((await second.call('lab', 'list'))['extensions'], isEmpty);
    expect((await client.call('lab', 'list'))['extensions'], hasLength(1));
    final remove = {
      'id': installed['extension']['id'],
      'approval': installed['extension']['sha256'],
      'expectedDigest': installed['extension']['sha256'],
      'expectedRevision': installed['extension']['revision']
    };
    await expectLater(
        second.call('lab', 'remove', remove), throwsA(isA<ExtensionFailure>()));
    await client.call('lab', 'remove', remove);
    expect((await client.call('lab', 'list'))['extensions'], isEmpty);
  });
}
