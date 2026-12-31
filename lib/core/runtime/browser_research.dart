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

List<Article> publicArticles(String raw, String host) {
  final items = jsonDecode(raw) as List;
  if (items.length > 10) throw const FormatException();
  final links = <Article>[];
  final seen = <String>{};
  for (final item in items) {
    if (item is! List || item.length != 2) throw const FormatException();
    final url = item.first as String;
    final uri = Uri.parse(url);
    final title = item.last as String;
    if (uri.scheme != 'https' ||
        uri.host != host ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        url.length > 480 ||
        title.length > 100 ||
        !RegExp(r'^https://[a-zA-Z0-9.-]+/[a-zA-Z0-9/_.-]*$').hasMatch(url) ||
        !seen.add(url)) throw const FormatException();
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
  bool _used = false;
  bool stopped = false;
  void _guard() {
    if (stopped || !active()) throw StateError('Scope changed');
  }

  Future<Json> _request(String op, Json body) async {
    _guard();
    final step = browserStepId();
    final r = await api.request('agent/browser', body: {
      'profile': 'browser-chat',
      'epoch': epoch,
      'step': step,
      'action': op,
      ...body
    }).timeout(const Duration(seconds: 12));
    _guard();
    if (r['step'] != step ||
        r['epoch'] != epoch ||
        r['action'] != op ||
        r.length != 4) throw const FormatException();
    return r;
  }

  Future<void> run(String goal, List<Article> links,
      void Function(Excerpt result) publish) async {
    if (_used ||
        links.isEmpty ||
        links.length > 10 ||
        goal.trim().isEmpty ||
        goal.length > 200) throw const FormatException();
    _used = true;
    final allowed = List<Article>.unmodifiable(links);
    final decision = await _request('research', {
      'goal': goal,
      'titles': [for (final item in allowed) item.title]
    });
    final order = List<int>.from(decision['order'] as List);
    if (order.isEmpty ||
        order.length > 3 ||
        order.toSet().length != order.length ||
        order.any((i) => i < 0 || i >= allowed.length))
      throw const FormatException();
    for (final i in order) {
      _guard();
      final url = allowed[i].url;
      final article = await read(url);
      _guard();
      if (article.trim().isEmpty || article.length > 4000)
        throw const FormatException();
      final response = await _request('summary', {'text': article});
      final text = response['summary'] as String;
      if (text.trim().isEmpty ||
          text.runes.length > 900 ||
          text.split('\n').any((line) => !article.contains(line)))
        throw const FormatException();
      _guard();
      publish((url: url, text: text));
    }
  }
}
