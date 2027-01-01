import '../storage/phone_profile.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'session_transport.dart';

class SessionVault {
  static const channel = MethodChannel('colab_super/vault');
  // Keep the established iOS native Keychain channel unchanged. Android uses
  // the platform encrypted store; never fall back to plaintext preferences.
  static const _android = FlutterSecureStorage(
      aOptions: AndroidOptions(
    resetOnError: false,
    storageNamespace: 'colab_super_sessions',
  ));
  SessionVault({bool? useAndroid, this.owner = PhoneProfile.one})
      : _useAndroid = useAndroid ?? Platform.isAndroid;
  final bool _useAndroid;
  final PhoneProfile owner;
  String get _key => owner.key('colab_super.sessions.v1');
  Future<void> _tail = Future.value();
  Future<Json> read() async {
    final text = _useAndroid
        ? await _android.read(key: _key)
        : await channel.invokeMethod<String>(owner.key('read'));
    return text == null ? <String, dynamic>{} : jsonDecode(text) as Json;
  }

  Future<void> set(String host, Json? value) {
    final next = _tail.then((_) async {
      final all = await read();
      if (value == null) {
        all.remove(host);
      } else {
        all[host] = value;
      }
      if (all.isEmpty) {
        if (_useAndroid) {
          await _android.delete(key: _key);
        } else {
          await channel.invokeMethod<void>(owner.key('clear'));
        }
      } else {
        if (_useAndroid) {
          await _android.write(key: _key, value: jsonEncode(all));
        } else {
          await channel.invokeMethod<void>(owner.key('write'), jsonEncode(all));
        }
      }
    });
    _tail = next.catchError((Object _) {});
    return next;
  }
}
