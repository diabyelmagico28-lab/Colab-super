import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../models/chat_models.dart';
import '../models/transport_contract.dart';
import 'session_transport.dart';

/// A logical turn keeps its ID even if the initial POST acknowledgement is lost.
class ChatTurn {
  ChatTurn(this.api, this.epoch, this.config, this.update);
  final SessionApi api;
  final String epoch;
  final ResilientTransportConfig config;
  final void Function(ReplyStatus, String, String?) update;
  static final _random = Random.secure();
  final key =
      'chat-${List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  DeviceStream? _feed;
  Timer? _deadline;
  bool _ended = false;
  bool stopping = false;
  String _text = '';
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

  Future<void> start(Json payload) async {
    _deadline = Timer(
        const Duration(minutes: 4), () => _finish(ReplyStatus.interrupted));
    for (int attempt = 0; attempt < 3 && !_ended && !stopping; attempt++) {
      try {
        final packet = await api.request('chat/$key/start', body: {
          ...payload,
          'epoch': epoch
        }).timeout(config.heartbeatTimeout);
        if (_ended || stopping) return;
        if (packet['epoch'] != epoch) throw const FormatException();
        final feed = DeviceStream(api, key, epoch, 0, _receive,
            () => _signal('انقطع الاتصال، جارٍ الاستكمال…'),
            config: config, onExpired: () => _finish(ReplyStatus.interrupted));
        _feed = feed;
        feed.accept(packet, TransportMode.webSocket);
        if (!_ended) unawaited(feed.run());
        return;
      } on HttpException catch (e) {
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
    if (!stopping) _finish(ReplyStatus.interrupted);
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
        final state = packet['events'].last['state'] as Json;
        _receive(state, TransportMode.webSocket);
        if (_ended) return;
      } catch (_) {
        // A second stop request is harmless even if the first succeeded.
      }
    }
    _finish(ReplyStatus.interrupted);
  }

  void disconnected() => _finish(ReplyStatus.interrupted);

  void close() {
    _ended = true;
    _deadline?.cancel();
    _feed?.close();
  }
}
