import 'dart:convert';
import 'package:flutter/services.dart';
import 'session_transport.dart';

class SessionVault {
  static const channel = MethodChannel('colab_super/vault');
  Future<void> _tail = Future.value();
  Future<Json> read() async {
    final text = await channel.invokeMethod<String>('read');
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
        await channel.invokeMethod<void>('clear');
      } else {
        await channel.invokeMethod<void>('write', jsonEncode(all));
      }
    });
    _tail = next.catchError((Object _) {});
    return next;
  }
}
