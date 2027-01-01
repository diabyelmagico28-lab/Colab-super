import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Official notebook editor transport; independent of the GPU session pool.
/// Provider tokens/URLs are never written to logs, vaults, or exception text.
class NotebookTransportError implements Exception {
  const NotebookTransportError(this.code);
  final String code;
  @override
  String toString() => 'NotebookTransportError($code)';
}

class _NoRedirectClient implements HttpClient {
  _NoRedirectClient(this.client);
  final HttpClient client;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await client.openUrl(method, url);
    request.followRedirects = false;
    return request;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

HttpClient _client() {
  final client = HttpClient();
  client.findProxy = (_) => 'DIRECT';
  client.connectionTimeout = const Duration(seconds: 10);
  return client;
}

Future<Object?> _jsonGet(
    HttpClient client, Uri uri, Map<String, String> headers) async {
  try {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final response = await request.close();
    if (response.statusCode != 200) {
      throw NotebookTransportError(switch (response.statusCode) {
        401 || 403 => 'auth',
        404 => 'missing_or_expired',
        429 => 'quota',
        _ => 'http',
      });
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 1024 * 1024) {
        throw const NotebookTransportError('size');
      }
      bytes.addAll(chunk);
    }
    return jsonDecode(utf8.decode(bytes));
  } on NotebookTransportError {
    rethrow;
  } catch (_) {
    throw const NotebookTransportError('network_or_protocol');
  }
}

/// Google Colab API preflight only. A registered native OAuth client must
/// supply a short-lived scoped token. No pasted Google credentials, allocation,
/// billing, automatic retries, or runtime writes here.
class ColabOfficialApi {
  ColabOfficialApi(String accessToken)
    : this._(accessToken, Uri.https('colaboratory.googleapis.com', '/'));

  ColabOfficialApi._(this._accessToken, this._base) {
    if (!RegExp(r'^[A-Za-z0-9._~-]{16,4096}$').hasMatch(_accessToken)) {
      _http.close(force: true);
      throw const NotebookTransportError('auth');
    }
  }

  /// Local read-only protocol fixture; never available to a release build.
  factory ColabOfficialApi.localLab(Uri base, String token) {
    if (const bool.fromEnvironment('dart.vm.product') ||
        base.scheme != 'http' ||
        base.host != '127.0.0.1' ||
        !base.hasPort ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        base.path != '/') {
      throw const NotebookTransportError('invalid_lab');
    }
    return ColabOfficialApi._(token, base);
  }

  final String _accessToken;
  final Uri _base;
  final _http = _client();
  static const scope = 'https://www.googleapis.com/auth/colaboratory.readonly';

  /// Read account tier without allocating a runtime. Unknown tier fails closed.
  Future<String> subscriptionTier() async {
    try {
      final value = await _jsonGet(
        _http,
        _base.resolve('v1beta/subscription'),
        {'Authorization': 'Bearer $_accessToken'},
      ).timeout(const Duration(seconds: 20));
      if (value is! Map ||
          value['name'] != 'subscription' ||
          !const {
            'SUBSCRIPTION_TIER_FREE',
            'SUBSCRIPTION_TIER_PRO',
            'SUBSCRIPTION_TIER_PRO_PLUS',
          }.contains(value['tier'])) {
        throw const NotebookTransportError('protocol');
      }
      return value['tier'] as String;
    } on TimeoutException {
      close();
      throw const NotebookTransportError('timeout');
    }
  }

  /// Eligibility is not availability or authorization to allocate compute.
  Future<({String tier, List<Map<String, dynamic>> eligible})>
  preflight() async {
    final tier = await subscriptionTier();
    return (tier: tier, eligible: await eligibleSpecs());
  }

  Future<List<Map<String, dynamic>>> eligibleSpecs() async {
    try {
      final value = await _jsonGet(
        _http,
        _base.resolve('v1beta/runtimespecs'),
        {'Authorization': 'Bearer $_accessToken'},
      ).timeout(const Duration(seconds: 20));
      if (value is! Map || value['runtimeSpecs'] is! List) {
        throw const NotebookTransportError('protocol');
      }
      final result = <Map<String, dynamic>>[];
      for (final row in value['runtimeSpecs'] as List) {
        if (row is! Map || row['eligible'] is! bool || row['key'] is! Map) {
          throw const NotebookTransportError('protocol');
        }
        if (row['eligible'] != true) continue;
        final key = row['key'] as Map;
        if (key['variant'] is! String ||
            key['accelerator'] is! String ||
            key['shape'] is! String) {
          throw const NotebookTransportError('protocol');
        }
        result.add({
          'variant': key['variant'],
          'accelerator': key['accelerator'],
          'shape': key['shape'],
        });
      }
      return result;
    } on TimeoutException {
      close();
      throw const NotebookTransportError('timeout');
    }
  }

  void close() => _http.close(force: true);
}

class OfficialNotebookKernel {
  OfficialNotebookKernel._(this._base, this._headers);

  /// Accept only the official Kaggle external editor URL, copied from its
  /// Jupyter server dialog. The path itself is a secret; keep it in memory.
  factory OfficialNotebookKernel.kaggle(String raw) {
    final input = raw.trim();
    final match = RegExp(
            r'^https://kkb-production\.jupyter-proxy\.kaggle\.net/k/([0-9]{1,20})/([A-Za-z0-9._~-]{16,4096})/proxy/?$')
        .firstMatch(input);
    if (match == null) throw const NotebookTransportError('invalid_link');
    return OfficialNotebookKernel._(
        Uri.parse(input.endsWith('/') ? input : '$input/'), const {});
  }

  /// Explicit local-only test constructor; not used by any production UI.
  factory OfficialNotebookKernel.localLab(Uri base, String token) {
    if (const bool.fromEnvironment('dart.vm.product') ||
        base.scheme != 'http' ||
        base.host != '127.0.0.1' ||
        !base.hasPort ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        base.path != '/' ||
        !RegExp(r'^[A-Za-z0-9_-]{16,128}$').hasMatch(token)) {
      throw const NotebookTransportError('invalid_lab');
    }
    return OfficialNotebookKernel._(base, {'Authorization': 'token $token'});
  }

  final Uri _base;
  final Map<String, String> _headers;
  final _http = _client();
  bool _closed = false;
  bool _busy = false;
  WebSocket? _socket;
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  Uri _path(String suffix) => _base.resolve(suffix);

  Future<List<String>> kernels() async {
    if (_closed) throw const NotebookTransportError('closed');
    try {
      final value = await _jsonGet(_http, _path('api/kernels'), _headers)
          .timeout(const Duration(seconds: 20));
      if (value is! List || value.length > 128) {
        throw const NotebookTransportError('protocol');
      }
      final ids = <String>[];
      for (final row in value) {
        if (row is! Map ||
            row['id'] is! String ||
            !_idPattern.hasMatch(row['id'] as String) ||
            ids.contains(row['id'])) {
          throw const NotebookTransportError('protocol');
        }
        ids.add(row['id'] as String);
      }
      return ids;
    } on TimeoutException {
      close();
      throw const NotebookTransportError('timeout');
    }
  }

  /// Explicit harmless execution, in a kernel the user selected. Requires
  /// both the correlated shell result and IOPub idle status, plus random
  /// challenge output. Never creates or deletes a runtime or retries a write.
  Future<String> probe(String kernelId) async {
    if (_closed || _busy) throw const NotebookTransportError('busy_or_closed');
    if (!_idPattern.hasMatch(kernelId)) {
      throw const NotebookTransportError('invalid_kernel');
    }
    _busy = true;
    final random = Random.secure();
    String nonce() => List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    final session = nonce(), message = nonce(), expected = 'CS-${nonce()}-42';
    try {
      if (!(await kernels()).contains(kernelId)) {
        throw const NotebookTransportError('missing_or_expired');
      }
      final uri = _path('api/kernels/$kernelId/channels').replace(
          scheme: _base.scheme == 'https' ? 'wss' : 'ws',
          queryParameters: {'session_id': session});
      await (() async {
        final socket = await WebSocket.connect(uri.toString(),
            headers: _headers, customClient: _NoRedirectClient(_http));
        if (_closed) {
          await socket.close();
          throw const NotebookTransportError('closed');
        }
        _socket = socket;
        final pending = Completer<void>();
        var shell = false, idle = false, text = '';
        final subscription = socket.listen((raw) {
          if (pending.isCompleted) return;
          try {
            if (raw is! String || raw.length > 1024 * 1024) {
              throw const NotebookTransportError('protocol');
            }
            final data = jsonDecode(raw);
            if (data is! Map ||
                data['parent_header'] is! Map ||
                data['parent_header']['msg_id'] != message) return;
            final header = data['header'], content = data['content'];
            if (header is! Map || content is! Map) {
              throw const NotebookTransportError('protocol');
            }
            final type = header['msg_type'];
            if (data['channel'] == 'shell' && type == 'execute_reply') {
              if (content['status'] != 'ok') {
                throw const NotebookTransportError('execution');
              }
              shell = true;
            } else if (data['channel'] == 'iopub') {
              if (type == 'error') {
                throw const NotebookTransportError('execution');
              }
              if (type == 'status' && content['execution_state'] == 'idle') {
                idle = true;
              }
              if (type == 'stream' && content['name'] == 'stdout') {
                if (content['text'] is! String) {
                  throw const NotebookTransportError('protocol');
                }
                text += content['text'] as String;
                if (text.length > 1024) {
                  throw const NotebookTransportError('unexpected_output');
                }
              }
            }
            if (shell && idle) {
              if (text.trim() != expected) {
                throw const NotebookTransportError('incorrect_result');
              }
              pending.complete();
            }
          } on NotebookTransportError catch (error) {
            pending.completeError(error);
          } catch (_) {
            pending.completeError(const NotebookTransportError('protocol'));
          }
        }, onError: (Object _) {
          if (!pending.isCompleted) {
            pending.completeError(const NotebookTransportError('network'));
          }
        }, onDone: () {
          if (!pending.isCompleted) {
            pending.completeError(const NotebookTransportError('interrupted'));
          }
        });
        try {
          // This code contains only random hex plus a fixed arithmetic proof.
          socket.add(jsonEncode({
            'header': {
              'msg_id': message,
              'username': 'colab-super',
              'session': session,
              'date': DateTime.now().toUtc().toIso8601String(),
              'msg_type': 'execute_request',
              'version': '5.3',
            },
            'parent_header': {},
            'metadata': {},
            'channel': 'shell',
            'content': {
              'code': 'print("CS-${expected.split('-')[1]}-" + str(6*7))',
              'silent': false,
              'store_history': false,
              'user_expressions': {},
              'allow_stdin': false,
              'stop_on_error': true,
            },
            'buffers': [],
          }));
          await pending.future;
        } finally {
          await subscription.cancel();
          await socket.close();
        }
      })()
          .timeout(const Duration(seconds: 30));
      return expected.substring(3, 11);
    } on TimeoutException {
      close();
      throw const NotebookTransportError('uncertain_execution');
    } on NotebookTransportError {
      rethrow;
    } catch (_) {
      throw const NotebookTransportError('network_or_protocol');
    } finally {
      _socket = null;
      _busy = false;
    }
  }

  void close() {
    _closed = true;
    unawaited(_socket?.close());
    _http.close(force: true);
  }
}
