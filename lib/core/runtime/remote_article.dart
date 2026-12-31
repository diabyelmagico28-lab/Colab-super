import 'dart:convert';
import 'browser_research.dart';
import 'session_transport.dart';

/// Coordinator diagnostics are never article text or research input.
class LiveReadNotice {
  const LiveReadNotice(this.reasons, this.counts, this.visionNotice);
  final List<String> reasons;
  final Map<String, int> counts;
  final String visionNotice;
  bool get partial => reasons.isNotEmpty;

  static const limits = {
    'steps': 8,
    'requests': 64,
    'denied': 1000000,
    'capped': 1000000,
    'unavailable': 1000000,
    'action_failures': 1000000,
    'frame_failures': 1000000,
    'frames_omitted': 1000000,
    'content_truncated': 1,
  };
  static const settleLimits = {
    'dom_unsettled': 4,
    'dom_samples': 24,
  };
  static const labels = {
    'resource_denied': 'موارد لم تُحمّل',
    'resource_budget': 'بلوغ حد الموارد',
    'resource_unavailable': 'موارد غير متاحة',
    'step_budget': 'بلوغ حد الخطوات',
    'action_failures': 'فشل بعض إجراءات الصفحة',
    'frame_failures': 'فشل قراءة بعض الإطارات',
    'frames_omitted': 'إطارات خارج النطاق أو الحد',
    'content_truncated': 'تم اقتطاع جزء من المحتوى أو العناصر',
    'dom_unsettled': 'لم يستقر محتوى الصفحة خلال مهلة الانتظار',
    'diagnostics_unavailable': 'تشخيص القراءة غير متاح',
  };

  factory LiveReadNotice.parse(Json article) {
    final reasons = article['reasons'];
    final counts = article['counts'];
    final notice = article['vision_notice'];
    final hasSettleCounts = counts is Json &&
        settleLimits.keys.any((key) => counts.containsKey(key));
    final expectedLimits = {
      ...limits,
      if (hasSettleCounts) ...settleLimits,
    };
    if (article['partial'] is! bool ||
        reasons is! List ||
        reasons.length > labels.length ||
        reasons.any((item) => item is! String || !labels.containsKey(item)) ||
        reasons.toSet().length != reasons.length ||
        counts is! Json ||
        counts.length != expectedLimits.length ||
        expectedLimits.entries.any(
          (entry) =>
              counts[entry.key] is! int ||
              (counts[entry.key] as int) < 0 ||
              (counts[entry.key] as int) > entry.value,
        ) ||
        notice is! String ||
        notice.length > 800 ||
        article['partial'] != reasons.isNotEmpty) {
      throw const FormatException();
    }
    final values = Map<String, int>.from(counts);
    final mandatory = [
      if (values['denied']! > 0) 'resource_denied',
      if (values['capped']! > 0 || values['requests'] == limits['requests'])
        'resource_budget',
      if (values['unavailable']! > 0) 'resource_unavailable',
      if (values['steps'] == limits['steps']) 'step_budget',
      if ((values['dom_unsettled'] ?? 0) > 0) 'dom_unsettled',
      for (final key in ['action_failures', 'frame_failures', 'frames_omitted', 'content_truncated'])
        if (values[key]! > 0) key,
    ];
    if (values['capped']! + values['unavailable']! > values['denied']! ||
        mandatory.any((key) => !reasons.contains(key))) {
      throw const FormatException();
    }
    return LiveReadNotice(
      List<String>.unmodifiable(reasons.cast<String>()),
      Map<String, int>.unmodifiable(values),
      notice,
    );
  }

  String get warning {
    if (!partial) return '';
    final labelsText = reasons.map((key) => labels[key]!).join('، ');
    final details = [
      if (counts['denied']! > 0) 'موارد: ${counts['denied']}',
      if (counts['capped']! > 0) 'تجاوز الحد: ${counts['capped']}',
      if (counts['unavailable']! > 0) 'غير متاحة: ${counts['unavailable']}',
      if (counts['action_failures']! > 0)
        'إجراءات: ${counts['action_failures']}',
      if (counts['frame_failures']! > 0) 'إطارات: ${counts['frame_failures']}',
      if (counts['frames_omitted']! > 0)
        'إطارات مستبعدة: ${counts['frames_omitted']}',
      if ((counts['dom_unsettled'] ?? 0) > 0)
        'جولات لم تستقر: ${counts['dom_unsettled']}، عينات: ${counts['dom_samples']}',
    ];
    return 'قراءة غير مكتملة: $labelsText${details.isEmpty ? '' : ' (${details.join('، ')})'}';
  }
}

class RemoteArticle {
  RemoteArticle(
    this.api,
    this.epoch, {
    this.interactive = false,
    this.ocr = false,
    this.live = false,
    this.vision = false,
    this.onLiveNotice,
  });
  final bool interactive;
  final bool ocr, live, vision;
  final void Function(String url, LiveReadNotice notice)? onLiveNotice;
  int _visionRequests = 0;
  final SessionApi api;
  final String epoch;
  String? _pending;
  bool _closed = false;

  Json _body(String step, String action) => {
    'epoch': epoch,
    'profile': 'browser-chat',
    'step': step,
    'action': action,
  };

  Future<String> read(String url) async {
    if (_closed || _pending != null) throw StateError('Reader unavailable');
    final step = browserStepId();
    _pending = step;
    try {
      final result = await api.request(
        'agent/browser-use',
        body: {
          ..._body(
            step,
            live ? 'live' : (interactive ? 'interactive' : 'read'),
          ),
          if (interactive && !live) 'ocr': ocr,
          if (live) 'vision': vision && _visionRequests++ < 2,
          'url': url,
        },
      );
      if (_closed) throw StateError('Stopped');
      if (result.length != 4 ||
          result['epoch'] != epoch ||
          result['step'] != step ||
          result['url'] != url ||
          result['article'] is! Json) {
        throw const FormatException();
      }
      final article = result['article'] as Json;
      if (!live) return jsonEncode(article);
      if (article['excerpt'] is! String || article['links'] is! List) {
        throw const FormatException();
      }
      if (article.length == 2) {
        // Older coordinators have no trustworthy completeness metadata, and
        // when vision was enabled they mixed prose notices into source text.
        onLiveNotice?.call(
          url,
          LiveReadNotice(
            const ['diagnostics_unavailable'],
            {for (final key in LiveReadNotice.limits.keys) key: 0},
            '',
          ),
        );
        return jsonEncode({
          'excerpt': vision ? '' : article['excerpt'],
          'links': article['links'],
        });
      }
      if (article.length != 7 ||
          article['source_excerpt'] is! String ||
          (article['source_excerpt'] as String).length > 4000) {
        throw const FormatException();
      }
      final diagnostic = LiveReadNotice.parse(article);
      onLiveNotice?.call(url, diagnostic);
      return jsonEncode({
        'excerpt': article['source_excerpt'],
        'links': article['links'],
      });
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
