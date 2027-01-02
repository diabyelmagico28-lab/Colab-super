import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'backend_pin.dart';

import '../models/transport_contract.dart';

typedef Json = Map<String, dynamic>;

class IncompatibleServer implements Exception {}

// WebSocket.connect opens a GET through this client. An upgrade must stay
// on the origin that passed the signed handshake, including across ports.
class _UpgradeClient implements HttpClient {
  _UpgradeClient(this.client);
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

class SessionApi {
  SessionApi(String address, this._token) : base = Uri.parse(address.trim()) {
    if (!base.hasAuthority ||
        base.host.isEmpty ||
        (base.scheme != 'https' &&
            !(base.scheme == 'http' &&
                const {'localhost', '127.0.0.1', '::1'}.contains(base.host))) ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        !const {'', '/'}.contains(base.path) ||
        !RegExp(r'^[a-zA-Z0-9_-]{32,256}$').hasMatch(_token)) {
      throw const FormatException('Invalid server or token');
    }
  }

  final Uri base;
  final String _token;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  String? _session;
  Map<String, String> get _headers {
    if (_session == null) throw StateError('Handshake required');
    return {'Authorization': 'Bearer $_session'};
  }

  String _sign(String value) =>
      Hmac(sha256, utf8.encode(_token)).convert(utf8.encode(value)).toString();
  String identity(String host) => _sign('host|$host');

  String gpuIdentity(String host, String uuid) => _sign('gpu|$host|$uuid');

  // Digest equality scans every byte for fixed-size HMACs.
  bool _validProof(Object? proof, String message) =>
      proof is String &&
      proof.length == 64 &&
      Digest(proof.codeUnits) == Digest(_sign(message).codeUnits);

  String _orderedCards(Json info, String host) {
    final cards = <(String, int)>[];
    final seen = <String>{};
    for (final e in (info['channels'] as Json).entries) {
      if (!e.key.startsWith('gpu-')) continue;
      final state = e.value['state'];
      final uuid = state['uuid'], index = state['deviceIndex'];
      if (uuid is! String ||
          !RegExp(r'^GPU-[A-Za-z0-9_-]{1,128}$').hasMatch(uuid) ||
          index is! int ||
          index < 0 ||
          e.key != 'gpu-$index' ||
          state['hostGroupId'] != host ||
          !seen.add(uuid)) {
        throw const FormatException('GPU identity');
      }
      cards.add((uuid, index));
    }
    cards.sort((a, b) => a.$1.compareTo(b.$1));
    return jsonEncode([
      for (final card in cards) [card.$1, card.$2]
    ]);
  }

  static bool _isTransientTunnelError(Object error) {
    if (error is SocketException || error is TimeoutException) return true;
    if (error is HttpException) {
      return const {
        'HTTP 502',
        'HTTP 503',
        'HTTP 504',
        'HTTP 522',
        'HTTP 524',
        'HTTP 530',
      }.contains(error.message);
    }
    return false;
  }

  Future<Json> handshake(
    String? expected, {
    int maxAttempts = 4,
    Duration retryDelay = const Duration(milliseconds: 250),
  }) async {
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await _handshakeOnce(expected);
      } catch (error) {
        if (attempt >= maxAttempts || !_isTransientTunnelError(error)) {
          rethrow;
        }
        await Future<void>.delayed(retryDelay * attempt);
      }
    }
    throw StateError('Handshake failed');
  }

  Future<Json> _handshakeOnce(String? expected) async {
    _session = null;
    final random = Random.secure();
    final nonce = List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    Json hello;
    try {
      hello = await request(
        'hello',
        query: {'api': '$backendApi', 'nonce': nonce},
      );
    } on HttpException catch (e) {
      if (['HTTP 404', 'HTTP 401', 'HTTP 426'].contains(e.message)) {
        throw IncompatibleServer();
      }
      rethrow;
    }
    final host = hello['hostGroupId'], epoch = hello['epoch'];
    if (hello['api'] != backendApi ||
        hello['base'] != backendBase ||
        hello['source'] != backendSource) throw IncompatibleServer();
    final scope = '$backendApi|$host|$epoch|$backendSource';
    final challenge = hello['challenge'];
    if (host is! String ||
        epoch is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(epoch) ||
        challenge is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(challenge) ||
        (expected != null && host != expected) ||
        !_validProof(hello['proof'], 'hello|$nonce|$scope'))
      throw const FormatException('Host proof');
    _session = _sign('session|$scope');
    try {
      final info = await request('sessions', query: {'challenge': challenge});
      if (info['hostGroupId'] != host ||
          info['epoch'] != epoch ||
          info['api'] != backendApi ||
          info['source'] != backendSource ||
          !(info['capabilities'] as List)
              .toSet()
              .containsAll(['snapshots', 'poll', 'ws', 'claims']))
        throw IncompatibleServer();
      final ordered = _orderedCards(info, host);
      if (!_validProof(
          info['gpuProof'], 'inventory|$nonce|$challenge|$scope|$ordered')) {
        throw const FormatException('GPU proof');
      }
      return info;
    } catch (_) {
      _session = null;
      rethrow;
    }
  }

  // Re-probe without mutating credentials used by live sockets.
  Future<Json> verifiedInventory(String host) async {
    final probe = SessionApi(base.origin, _token);
    try {
      return await probe.handshake(host);
    } finally {
      probe.close();
    }
  }

  Future<Json> leaseRequest(String path, String secret, Json body) =>
      _request(path, body: body, lease: secret);

  Future<Json> request(String path, {Map<String, String>? query, Json? body}) =>
      _request(path, query: query, body: body);

  Future<Json> _request(String path,
      {Map<String, String>? query, Json? body, String? lease}) async {
    final headers = path == 'hello' ? null : _headers;
    final uri = base.replace(path: '/v1/$path', queryParameters: query);
    final req = await _http.openUrl(body == null ? 'GET' : 'POST', uri);
    req.followRedirects = false;
    if (lease != null) req.headers.set('X-Lease', lease);
    headers?.forEach(req.headers.set);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
    }
    final res = await req.close().timeout(const Duration(seconds: 35));
    final data =
        await utf8.decoder.bind(res).join().timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
    return jsonDecode(data) as Json;
  }

  Future<WebSocket> socket(String channel, Map<String, String> query) =>
      WebSocket.connect(
          base
              .replace(
                  scheme: base.scheme == 'https' ? 'wss' : 'ws',
                  path: '/v1/$channel/ws',
                  queryParameters: query)
              .toString(),
          headers: _headers,
          customClient: _UpgradeClient(_http));

  void close() => _http.close(force: true);
}

/// One cursor and socket per physical device or cloud provider.
class DeviceStream {
  DeviceStream(
      this.api, this.key, this.epoch, int lastId, this.publish, this.offline,
      {this.config = const ResilientTransportConfig(),
      this.onExpired,
      this.onUnauthorized,
      this.onInventory,
      this.onNotices,
      this.fingerprint})
      : cursor = StreamCursor(jobId: key, lastEventId: lastId);

  final void Function(Json, int)? onInventory;
  final void Function(Object?, String)? onNotices;
  final String? fingerprint;
  final void Function()? onExpired, onUnauthorized;
  final SessionApi api;
  final String key;
  final ResilientTransportConfig config;
  final void Function(Json? state, TransportMode mode) publish;
  final void Function() offline;
  StreamCursor cursor;
  String epoch;
  bool _closed = false;
  WebSocket? _socket;
  Timer? _timer;
  Completer<void>? _delay;

  Future<WebSocket> _open() async {
    var expired = false;
    final opening = api.socket(key, query);
    unawaited(opening.then<void>((ws) {
      if (expired || _closed) ws.close();
    }, onError: (Object _) {}));
    return opening.timeout(config.heartbeatTimeout, onTimeout: () {
      expired = true;
      throw TimeoutException('WebSocket handshake');
    });
  }

  Map<String, String> get query =>
      {'epoch': epoch, 'lastEventId': '${cursor.lastEventId}'};

  void accept(Json data, TransportMode mode) {
    if (_closed) return;
    final nextEpoch = data['epoch'] as String;
    if ((nextEpoch != epoch ||
            (fingerprint != null && data['fingerprint'] != fingerprint)) &&
        onExpired != null) {
      onExpired!();
      return;
    }
    final reset = data['reset'] == true;
    final events = data['events'] as List;
    if (data['channel'] != key ||
        nextEpoch.isEmpty ||
        (!reset && epoch != nextEpoch) ||
        (reset && events.isEmpty)) {
      throw const FormatException('Invalid cursor');
    }
    if (nextEpoch == epoch && data['inventory'] is Json)
      onInventory?.call(data['inventory'], data['revision'] as int);
    var next = reset ? StreamCursor(jobId: key) : cursor;
    Json? state;
    for (final event in events.cast<Json>()) {
      final id = event['id'] as int;
      if (id <= next.lastEventId) continue;
      if (!reset && id != next.lastEventId + 1)
        throw const FormatException('Event gap');
      state = event['state'] as Json;
      next = next.advance(id, mode: mode);
    }
    if (reset && state == null) throw const FormatException('Empty reset');
    // Snapshots replace earlier values. Never replay a side effect on recovery.
    publish(state, mode);
    epoch = nextEpoch;
    cursor = next.advance(next.lastEventId, mode: mode);
    // Only after a valid core packet; the optional diagnostic payload is
    // independent of cursor progression and hardware inventory revision.
    onNotices?.call(data['notices'], nextEpoch);
  }

  Future<void> run() async {
    while (!_closed) {
      try {
        final ws = await _open();
        if (_closed) {
          await ws.close();
          return;
        }
        _socket = ws;
        await for (final value in ws.timeout(config.heartbeatTimeout)) {
          accept(jsonDecode(value as String) as Json, TransportMode.webSocket);
        }
      } catch (_) {
        // The HTTP request below resumes from the last accepted event.
      } finally {
        _socket?.close();
        _socket = null;
      }
      for (var i = 0; !_closed && i < config.maxReconnectAttempts; i++) {
        try {
          final packet = await api
              .request('$key/events', query: query)
              .timeout(config.heartbeatTimeout);
          accept(packet, TransportMode.resumablePolling);
        } on HttpException catch (e) {
          if (!_closed && e.message == 'HTTP 401' && onUnauthorized != null) {
            onUnauthorized!();
            return;
          }
          if (!_closed &&
              onExpired != null &&
              const {'HTTP 404', 'HTTP 410'}.contains(e.message)) {
            onExpired!();
            return;
          }
          if (!_closed) offline();
        } catch (_) {
          if (!_closed) offline();
        }
        if (!_closed) {
          final delay = Completer<void>();
          _delay = delay;
          _timer = Timer(config.pollInterval, delay.complete);
          await delay.future;
          _delay = null;
        }
      }
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    if (_delay?.isCompleted == false) _delay!.complete();
    _socket?.close();
  }
}
