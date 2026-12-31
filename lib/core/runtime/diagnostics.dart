import 'dart:collection';
import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'session_transport.dart';
import 'package:flutter/foundation.dart';

/// Only explicit safe codes are stored. No exceptions, URLs, prompts or tokens.
enum DiagnosticCode {
  connected,
  disconnected,
  authRequired,
  apiIncompatible,
  connectionFailed,
  runtimeUnavailable,
  identityMismatch,
  invalidConnection,
  restoreFailed,
  storageFailed,
  completed,
  generationFailed,
  interrupted,
  providerBusy,
  gpuUnavailable,
  noticeUnavailable
}

/// Classify only known typed failures. Do not include exception text in history.
DiagnosticCode connectionDiagnostic(Object error) {
  if (error is IncompatibleServer) return DiagnosticCode.apiIncompatible;
  if (error is SocketException || error is TimeoutException)
    return DiagnosticCode.connectionFailed;
  if (error is HttpException) {
    if (const {'HTTP 401', 'HTTP 403'}.contains(error.message))
      return DiagnosticCode.authRequired;
    if (const {'HTTP 404', 'HTTP 410'}.contains(error.message))
      return DiagnosticCode.runtimeUnavailable;
    return DiagnosticCode.connectionFailed;
  }
  if (error is FormatException) {
    return const {'Host or GPU changed', 'Duplicate host'}
            .contains(error.message)
        ? DiagnosticCode.identityMismatch
        : DiagnosticCode.invalidConnection;
  }
  if (error is PlatformException) return DiagnosticCode.storageFailed;
  if (error is StateError && error.message == 'empty')
    return DiagnosticCode.gpuUnavailable;
  return DiagnosticCode.restoreFailed;
}

class Diagnostics extends ChangeNotifier {
  Diagnostics({this.limit = 80}) : assert(limit > 0);
  final int limit;
  final _history = ListQueue<({DateTime time, DiagnosticCode code})>();
  bool _closed = false;
  bool enabled = true;
  List<({DateTime time, DiagnosticCode code})> get entries =>
      List.unmodifiable(_history);
  void record(DiagnosticCode code) {
    if (_closed || !enabled) return;
    // Avoid spamming on repeated server snapshots.
    final now = DateTime.now();
    if (_history.isNotEmpty &&
        _history.last.code == code &&
        now.difference(_history.last.time).inSeconds < 5) return;
    if (_history.length == limit) _history.removeFirst();
    _history.add((time: now, code: code));
    notifyListeners();
  }

  void toggle(bool value) {
    if (_closed) return;
    enabled = value;
    if (!value) _history.clear();
    notifyListeners();
  }

  void clear() {
    if (!_closed) {
      _history.clear();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _history.clear();
    super.dispose();
  }
}
