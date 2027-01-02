import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/runtime/runtime_sessions.dart';
import '../../core/runtime/session_transport.dart';
import '../../core/storage/phone_profile.dart';

abstract interface class ExtensionBackend {
  List<String> get hosts;
  Future<Json> call(String host, String action, [Json payload = const {}]);
  Future<Json> upload(
      String host, Uint8List bytes, void Function(double) progress);
}

class ExtensionFailure implements Exception {
  const ExtensionFailure(this.code);
  final String code;
}

class RuntimeExtensionBackend implements ExtensionBackend {
  RuntimeExtensionBackend(this.sessions);
  final RuntimeSessions sessions;

  // Independent from the notebook pairing vault.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      storageNamespace: 'colab_super_extensions',
    ),
  );
  static final _keys = <PhoneProfile, Future<String>>{};
  static const maxBytes = 8 * 1024 * 1024;

  static Future<String> _loadKey(PhoneProfile owner) async {
    final label = owner.key('colab_super.extensions.v1');
    final old = await _storage.read(key: label);
    if (old != null) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(old)) {
        throw const ExtensionFailure('profile_key_invalid');
      }
      return old;
    }
    final random = Random.secure();
    final secret = List.generate(
            32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    await _storage.write(key: label, value: secret);
    return secret;
  }

  Future<String> _key() async {
    try {
      return await _keys.putIfAbsent(
          sessions.owner, () => _loadKey(sessions.owner));
    } catch (_) {
      _keys.remove(sessions.owner);
      rethrow;
    }
  }

  @override
  List<String> get hosts => sessions.hosts.toList()..sort();

  @override
  Future<Json> call(String host, String action,
      [Json payload = const {}]) async {
    final connection = sessions.lookup(host);
    if (connection == null) throw const ExtensionFailure('offline');
    final key = await _key();
    if (sessions.lookup(host) != connection) {
      throw const ExtensionFailure('runtime_changed');
    }
    final result = await connection.api.request('extensions', body: {
      ...payload,
      'action': action,
      'epoch': connection.epoch,
      'profileKey': key,
    });
    if (sessions.lookup(host) != connection) {
      throw const ExtensionFailure('runtime_changed');
    }
    if (result['error'] case final String code) throw ExtensionFailure(code);
    return result;
  }

  @override
  Future<Json> upload(
      String host, Uint8List bytes, void Function(double) progress) async {
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw const ExtensionFailure('invalid_bundle_size');
    }
    final session = sessions.lookup(host);
    if (session == null) throw const ExtensionFailure('offline');
    Future<Json> request(String action, Json data) async {
      if (sessions.lookup(host) != session) {
        throw const ExtensionFailure('runtime_changed');
      }
      return call(host, action, data);
    }

    final begun = await request('upload_begin', {
      'bytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
    });
    final id = begun['upload'] as String;
    try {
      var offset = 0;
      while (offset < bytes.length) {
        final end = min(offset + 32 * 1024, bytes.length);
        final receipt = await request('upload_chunk', {
          'upload': id,
          'offset': offset,
          'content': base64Encode(Uint8List.sublistView(bytes, offset, end)),
        });
        if (receipt['received'] != end) {
          throw const ExtensionFailure('upload_receipt_mismatch');
        }
        offset = end;
        progress(offset / bytes.length);
      }
      return await request('upload_finish', {'upload': id});
    } catch (_) {
      try {
        await request('upload_cancel', {'upload': id});
      } catch (_) {}
      rethrow;
    }
  }
}

class ExtensionPicker {
  static const channel = MethodChannel('colab_super/extension_file');
  static Future<Uint8List?> pick() => channel.invokeMethod<Uint8List>('pick');
}
