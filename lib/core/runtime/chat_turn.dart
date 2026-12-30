import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../models/chat_models.dart';
import '../models/transport_contract.dart';
import 'session_transport.dart';

/// A logical turn keeps its ID even if the initial POST acknowledgement is lost.
class ChatTurn {
  ChatTurn(this.api, this.epoch, this.config, this.update,
      {required this.fingerprint, String? existing, String initial = ''})
      : key = existing ?? newKey(),
        _text = initial;
  final SessionApi api;
  final String epoch;
  final ResilientTransportConfig config;
  final void Function(ReplyStatus, String, String?) update;
  static final _random = Random.secure();
  final String key, fingerprint;
  static String newKey() =>
      'chat-${List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  DeviceStream? _feed;
  Timer? _deadline;
  bool _ended = false;
  bool stopping = false;
  bool needsAuthentication = false;
  void _unauthorized() {
    needsAuthentication = true;
    disconnected();
  }

  bool _recoverable = false;
  bool get recoverable => _recoverable;
  String _text;
  int get cursor => _feed?.cursor.lastEventId ?? 0;
  String? _note;
  String? get note => _note;

  void _signal(String? note) {
    if (_ended || stopping || note == _note) return;
    _note = note;
    update(ReplyStatus.streaming, _text, note);
  }

  void _finish(ReplyStatus state) {
    if (_ended) return;
    close();
    update(state, _text, null);
  }

  void _receive(Json? state, TransportMode mode) {
    if (_ended) return;
    final label =
        mode == TransportMode.resumablePolling ? 'استكمال عبر HTTP' : null;
    if (state == null) {
      _signal(label);
      return;
    }
    final status = ReplyStatus.values.byName(state['status'] as String);
    if (status == ReplyStatus.preview || status == ReplyStatus.interrupted)
      throw const FormatException();
    final text = state['text'] as String;
    if (!text.startsWith(_text)) throw const FormatException('Changed prefix');
    _text = text;
    if (status != ReplyStatus.streaming) {
      _finish(status);
    } else if (!stopping) {
      _note = label;
      update(status, text, label);
    }
  }

  // iOS may deliver an expired timer before queued socket events on wake.
  // Read the authoritative snapshot before declaring interruption.
  Future<void> _lastSnapshot() async {
    if (_ended) return;
    try {
      final packet = await api.request('$key/events', query: {
        'epoch': epoch,
        'lastEventId': '0'
      }).timeout(config.heartbeatTimeout);
      if (!_ended &&
          packet['channel'] == key &&
          packet['epoch'] == epoch &&
          packet['fingerprint'] == fingerprint) {
        _receive(packet['events'].last['state'] as Json,
            TransportMode.resumablePolling);
      }
    } catch (_) {/* keep the last confirmed partial text */}
    if (!_ended) disconnected();
  }

  void resume(int cursor) {
    if (_ended) return;
    _deadline?.cancel();
    _deadline = Timer(const Duration(minutes: 4), _lastSnapshot);
    final feed = DeviceStream(
        api, key, epoch, cursor, _receive, () => _signal('جارٍ استعادة الطلب…'),
        config: config,
        fingerprint: fingerprint,
        onUnauthorized: _unauthorized,
        onExpired: () => _finish(ReplyStatus.interrupted));
    _feed = feed;
    unawaited(feed.run());
  }

  Future<void> start(Json payload) async {
    if (_ended || stopping) return;
    _deadline = Timer(const Duration(minutes: 4), _lastSnapshot);
    for (int attempt = 0; attempt < 3 && !_ended && !stopping; attempt++) {
      try {
        Json? packet;
        if (attempt > 0) {
          try {
            packet = await api.request('$key/events', query: {
              'epoch': epoch,
              'lastEventId': '0'
            }).timeout(config.heartbeatTimeout);
          } on HttpException catch (e) {
            if (e.message != 'HTTP 404') rethrow;
          }
          if (_ended || stopping) return;
        }
        packet ??= await api.request('chat/$key/start', body: {
          ...payload,
          'epoch': epoch
        }).timeout(config.heartbeatTimeout);
        if (_ended || stopping) return;
        if (packet['epoch'] != epoch) throw const FormatException();
        final feed = DeviceStream(api, key, epoch, 0, _receive,
            () => _signal('انقطع الاتصال، جارٍ الاستكمال…'),
            config: config,
            fingerprint: fingerprint,
            onUnauthorized: _unauthorized,
            onExpired: () => _finish(ReplyStatus.interrupted));
        _feed = feed;
        feed.accept(packet, TransportMode.webSocket);
        if (!_ended) unawaited(feed.run());
        return;
      } on HttpException catch (e) {
        if (e.message == 'HTTP 401' && attempt > 0) {
          _unauthorized();
          return;
        }
        if (e.message == 'HTTP 429') {
          _finish(ReplyStatus.busy);
          return;
        }
        if (e.message == 'HTTP 410') {
          _finish(ReplyStatus.interrupted);
          return;
        }
        if (e.message.startsWith('HTTP 4')) {
          _finish(ReplyStatus.failed);
          return;
        }
      } on FormatException {
        _finish(ReplyStatus.interrupted);
        return;
      } catch (_) {
        // Repeat the exact same request, never a new generation.
      }
      if (attempt < 2 && !_ended && !stopping) {
        _signal('جارٍ تأكيد استلام الطلب…');
        await Future<void>.delayed(config.pollInterval);
      }
    }
    if (!stopping && !_ended) resume(0);
  }

  Future<void> stop() async {
    if (_ended || stopping) return;
    _signal('جارٍ الإيقاف…');
    stopping = true;
    for (var i = 0; i < 2 && !_ended; i++) {
      try {
        final packet = await api.request('chat/$key/stop',
            body: {'epoch': epoch}).timeout(const Duration(seconds: 5));
        if (_ended) return;
        if (packet['channel'] != key || packet['epoch'] != epoch)
          throw const FormatException();
        final state = packet['events'].last['state'] as Json;
        if (packet['fingerprint'] != fingerprint &&
            !(packet['fingerprint'] == null &&
                state['status'] == 'stopped' &&
                state['text'] == '')) throw const FormatException();
        _receive(state, TransportMode.webSocket);
        if (_ended) return;
      } catch (_) {
        // A second stop request is harmless even if the first succeeded.
      }
    }
    disconnected();
  }

  // A failed snapshot or stop is not evidence that the server lost the job.
  void disconnected() {
    if (_ended) return;
    _recoverable = true;
    _finish(ReplyStatus.interrupted);
  }

  void unsent() => _finish(ReplyStatus.interrupted);

  void close() {
    _ended = true;
    _deadline?.cancel();
    _feed?.close();
  }
}
