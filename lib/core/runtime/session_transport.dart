import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/transport_contract.dart';

typedef Json = Map<String, dynamic>;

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
  Map<String, String> get _headers => {'Authorization': 'Bearer $_token'};

  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    final uri = base.replace(path: '/v1/$path', queryParameters: query);
    final req = await _http.openUrl(body == null ? 'GET' : 'POST', uri);
    req.followRedirects = false;
    _headers.forEach(req.headers.set);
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
          customClient: _http);

  void close() => _http.close(force: true);
}

/// One cursor and socket per physical device or cloud provider.
class DeviceStream {
  DeviceStream(
      this.api, this.key, this.epoch, int lastId, this.publish, this.offline,
      {this.config = const ResilientTransportConfig(), this.onExpired})
      : cursor = StreamCursor(jobId: key, lastEventId: lastId);

  final void Function()? onExpired;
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
    if (nextEpoch != epoch && onExpired != null) {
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
          if (!_closed && onExpired != null && e.message == 'HTTP 404') {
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
