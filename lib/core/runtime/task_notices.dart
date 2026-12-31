import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/chat_models.dart';

enum TaskNotice { completed, failed, interrupted }

/// No response text, file paths, server addresses or tokens leave this class.
class TaskNotices {
  TaskNotices({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('colab_super/notices');
  final MethodChannel _channel;
  final enabled = ValueNotifier(false);
  final error = ValueNotifier<String?>(null);
  final _seen = LinkedHashSet<String>();
  bool _closed = false;
  int _next = 1, _requestGeneration = 0;
  bool _requesting = false;

  Future<bool> enable() async {
    if (_closed || _requesting) return false;
    final generation = ++_requestGeneration;
    _requesting = true;
    try {
      final allowed = await _channel.invokeMethod<bool>('request') == true;
      if (_closed || generation != _requestGeneration) return false;
      enabled.value = allowed;
      error.value = allowed ? null : 'الإذن غير متاح أو مرفوض.';
      return allowed;
    } catch (_) {
      if (!_closed) error.value = 'الإشعارات المحلية غير متاحة.';
      return false;
    } finally {
      _requesting = false;
    }
  }

  void disable() {
    _requestGeneration++;
    if (!_closed) enabled.value = false;
  }

  Future<void> terminal(String key, ReplyStatus status) async {
    if (_closed || !enabled.value) return;
    final kind = switch (status) {
      ReplyStatus.done => TaskNotice.completed,
      ReplyStatus.failed => TaskNotice.failed,
      ReplyStatus.interrupted => TaskNotice.interrupted,
      _ => null,
    };
    if (kind == null || !_seen.add('$key:${kind.name}')) return;
    if (_seen.length > 256) _seen.remove(_seen.first);
    try {
      final ok = await _channel
          .invokeMethod<bool>('show', {'kind': kind.name, 'id': _next++});
      if (!_closed && ok != true) error.value = 'تعذّر عرض الإشعار على الجهاز.';
    } catch (_) {
      if (!_closed) error.value = 'تعذّر عرض الإشعار على الجهاز.';
    }
  }

  void dispose() {
    _closed = true;
    enabled.dispose();
    error.dispose();
    _seen.clear();
  }
}
