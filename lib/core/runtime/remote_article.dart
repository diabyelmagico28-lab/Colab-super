import 'dart:convert';
import 'browser_research.dart';
import 'session_transport.dart';

class RemoteArticle {
  RemoteArticle(this.api, this.epoch,
      {this.interactive = false,
      this.ocr = false,
      this.live = false,
      this.vision = false});
  final bool interactive;
  final bool ocr, live, vision;
  int _visionRequests = 0;
  final SessionApi api;
  final String epoch;
  String? _pending;
  bool _closed = false;

  Json _body(String step, String action) => {
        'epoch': epoch,
        'profile': 'browser-chat',
        'step': step,
        'action': action
      };

  Future<String> read(String url) async {
    if (_closed || _pending != null) throw StateError('Reader unavailable');
    final step = browserStepId();
    _pending = step;
    try {
      final result = await api.request('agent/browser-use', body: {
        ..._body(step, live ? 'live' : (interactive ? 'interactive' : 'read')),
        if (interactive && !live) 'ocr': ocr,
        if (live) 'vision': vision && _visionRequests++ < 2,
        'url': url
      });
      if (_closed) throw StateError('Stopped');
      if (result.length != 4 ||
          result['epoch'] != epoch ||
          result['step'] != step ||
          result['url'] != url ||
          result['article'] is! Json) {
        throw const FormatException();
      }
      return jsonEncode(result['article']);
    } finally {
      _pending = null;
    }
  }

  Future<void> stop() async {
    if (_closed) return;
    _closed = true;
    final step = _pending;
    if (step == null) return;
    try {
      await api
          .request('agent/browser-use', body: _body(step, 'stop'))
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // Late replies are ignored; the coordinator independently limits execution.
    }
  }
}
