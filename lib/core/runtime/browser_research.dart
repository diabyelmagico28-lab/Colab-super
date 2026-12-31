import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'session_transport.dart';

typedef Article = ({String url, String title});
typedef Excerpt = ({String url, String text});

String browserStepId() {
  final random = Random.secure();
  return List.generate(
      16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

final _unsafeText =
    RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]');

List<Article> publicArticles(String raw, String host, {bool multiple = false}) {
  final items = jsonDecode(raw);
  if (items is! List || items.length > 10) throw const FormatException();
  final links = <Article>[];
  final seen = <Uri>{};
  for (final item in items) {
    if (item is! List ||
        item.length != 2 ||
        item.first is! String ||
        item.last is! String) throw const FormatException();
    final url = item.first as String;
    final uri = Uri.parse(url);
    final title = item.last as String;
    if (uri.scheme != 'https' ||
        (!multiple && uri.host != host) ||
        uri.host.length > 253 ||
        !RegExp(r'^[a-z0-9.-]+[.][a-z]{2,}$').hasMatch(uri.host) ||
        uri.host.split('.').any((part) =>
            part.isEmpty ||
            part.length > 63 ||
            part.startsWith('-') ||
            part.endsWith('-')) ||
        url.split('/').any((part) => part == '.' || part == '..') ||
        RegExp(r'(^|[.])(localhost|local|internal|lan|home|accounts[.]google[.]com|kaggle[.]com|colab[.]research[.]google[.]com)$')
            .hasMatch(uri.host) ||
        RegExp(r'logout|signout|delete|confirm|checkout|billing|login|account|auth|token|admin|session|unsubscribe|reset|payment',
                caseSensitive: false)
            .hasMatch(uri.path) ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        url.length > 480 ||
        title.length > 100 ||
        _unsafeText.hasMatch(title) ||
        !RegExp(r'^https://[a-zA-Z0-9.-]+/[a-zA-Z0-9/_.-]*$').hasMatch(url) ||
        !seen.add(uri)) throw const FormatException();
    links.add((
      url: url,
      title: title.isEmpty
          ? uri.path
              .split('/')
              .last
              .substring(0, min(100, uri.path.split('/').last.length))
          : title
    ));
  }
  return links;
}

/// A response can rank approved indices, never supply navigation or JavaScript.
class BrowserResearch {
  BrowserResearch(this.api, this.epoch, this.active, this.read);
  final SessionApi api;
  final String epoch;
  final bool Function() active;
  final Future<String> Function(String url) read;
  // Per mission only. Keep each URL as a separate citation.
  final _summaries = <String, String>{};
  bool _used = false;
  final _cancel = Completer<void>();
  final _clock = Stopwatch();
  bool get stopped => _cancel.isCompleted;
  set stopped(bool value) {
    if (value && !stopped) _cancel.complete();
  }

  List<Article> _start(List<Article> links, {required bool multiple}) {
    _guard();
    final validated = publicArticles(
        jsonEncode([
          for (final item in links) [item.url, item.title]
        ]),
        Uri.parse(links.first.url).host,
        multiple: multiple);
    _used = true;
    _clock.start();
    return validated;
  }

  Future<T> _pending<T>(Future<T> operation) {
    final remaining = const Duration(seconds: 75) - _clock.elapsed;
    return Future.any<T>([
      operation,
      _cancel.future.then<T>((_) => throw StateError('Stopped')),
    ]).timeout(remaining);
  }

  void _guard() {
    if (stopped || !active() || _clock.elapsed >= const Duration(seconds: 75))
      throw StateError('Scope changed');
  }

  Future<Json> _request(String op, Json body) async {
    _guard();
    final step = browserStepId();
    final r = await _pending(api.request('agent/browser', body: {
      'profile': 'browser-chat',
      'epoch': epoch,
      'step': step,
      'action': op,
      ...body
    }).timeout(const Duration(seconds: 12)));
    _guard();
    if (r['step'] != step ||
        r['epoch'] != epoch ||
        r['action'] != op ||
        r.length != 4) throw const FormatException();
    return r;
  }

  // Match the server's extractive summary, including its Unicode limit.
  Future<String?> _summary(String source) async {
    _guard();
    if (_unsafeText.hasMatch(source)) throw const FormatException();
    final cached = _summaries[source];
    if (cached != null) return cached;
    final parts = source
        .split(RegExp(r'\n+|(?<=[.!؟])[\s\u0085]+'))
        .map((part) => part.trim())
        .where((part) => part.runes.length > 24)
        .take(4)
        .toSet();
    if (parts.isEmpty) return null;
    final expected = parts.join('\n');
    final response = await _request('summary', {'text': source});
    final text = response['summary'];
    if (text is! String ||
        text != String.fromCharCodes(expected.runes.take(900))) {
      throw const FormatException();
    }
    _summaries[source] = text;
    return text;
  }

  List<int> _order(Json decision, int limit) {
    final raw = decision['order'];
    if (raw is! List ||
        raw.isEmpty ||
        raw.length > 3 ||
        raw.any((i) => i is! int || i < 0 || i >= limit) ||
        raw.toSet().length != raw.length) {
      throw const FormatException();
    }
    return List<int>.of(raw.cast<int>());
  }

  Future<void> explore(
      String goal, List<Article> seeds, void Function(Excerpt) publish) async {
    if (_used ||
        seeds.isEmpty ||
        seeds.length > 10 ||
        _unsafeText.hasMatch(goal) ||
        goal.trim().isEmpty ||
        goal.length > 200) throw const FormatException();
    final queue = _start(seeds, multiple: true);
    final seen = <Uri>{};
    final visitedHosts = <String>{};
    final hosts = seeds.map((e) => Uri.parse(e.url).host).toSet();
    var published = false;
    while (queue.isNotEmpty && seen.length < 6) {
      _guard();
      // Give each approved host a turn before following deeper links.
      final fresh = queue
          .where((item) => !visitedHosts.contains(Uri.parse(item.url).host));
      final batch = (fresh.isEmpty ? queue : fresh).take(10).toList();
      final decision = await _request('research', {
        'goal': goal,
        'titles': [for (final a in batch) a.title]
      });
      final order = _order(decision, batch.length);
      final item = batch[order.first];
      queue.remove(item);
      if (!seen.add(Uri.parse(item.url))) continue;
      final host = Uri.parse(item.url).host;
      if (!hosts.contains(host)) throw const FormatException();
      visitedHosts.add(host);
      _guard();
      final raw = await _pending(read(item.url));
      _guard();
      if (raw.length > 65536) throw const FormatException();
      final data = jsonDecode(raw);
      if (data is! Json ||
          data.length != 2 ||
          data['excerpt'] is! String ||
          data['links'] is! List) throw const FormatException();
      final excerpt = data['excerpt'] as String;
      if (excerpt.length > 4000) throw const FormatException();
      // Unreadable pages still consume one visit. Never expand their links.
      final follow = publicArticles(jsonEncode(data['links']), host);
      if (excerpt.trim().isEmpty) continue;
      final text = await _summary(excerpt);
      if (text == null) continue;
      _guard();
      publish((url: item.url, text: text));
      published = true;
      for (final next in follow) {
        final target = Uri.parse(next.url);
        if (!seen.contains(target) &&
            !queue.any((x) => Uri.parse(x.url) == target)) queue.add(next);
      }
    }
    if (!published) throw const FormatException();
  }

  Future<void> run(String goal, List<Article> links,
      void Function(Excerpt result) publish) async {
    if (_used ||
        links.isEmpty ||
        links.length > 10 ||
        _unsafeText.hasMatch(goal) ||
        goal.trim().isEmpty ||
        goal.length > 200) throw const FormatException();
    final allowed = _start(links, multiple: false);
    final decision = await _request('research', {
      'goal': goal,
      'titles': [for (final item in allowed) item.title]
    });
    final order = _order(decision, allowed.length);
    var published = false;
    for (final i in order) {
      _guard();
      final url = allowed[i].url;
      final article = await _pending(read(url));
      _guard();
      if (article.length > 4000) throw const FormatException();
      final text = await _summary(article);
      if (text == null) continue;
      _guard();
      publish((url: url, text: text));
      published = true;
    }
    if (!published) throw const FormatException();
  }
}
