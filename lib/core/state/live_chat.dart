import 'dart:async';
import 'dart:convert';

import '../models/chat_models.dart';
import '../models/runtime_connection.dart';
import '../runtime/chat_turn.dart';
import '../runtime/runtime_sessions.dart';
import '../runtime/session_transport.dart';
import '../storage/workspace_storage.dart';

/// Only completed turns from the same thread and model enter the prompt.
List<Json> chatHistory(
    List<PreviewMessage> thread, String prompt, String key, int limit) {
  final result = <Json>[
    {'role': 'user', 'content': prompt}
  ];
  var used = utf8.encode(prompt).length;
  if (used > limit) throw const FormatException('input too long');
  for (int i = thread.length - 1; i > 0 && result.length < 21; i -= 2) {
    final answer = thread[i], question = thread[i - 1];
    if (!question.isUser ||
        answer.isUser ||
        answer.replyStatus != ReplyStatus.done ||
        answer.modelKey != key) break;
    used += utf8.encode(question.text).length + utf8.encode(answer.text).length;
    if (used > limit) break;
    result.insertAll(0, [
      {'role': 'user', 'content': question.text},
      {'role': 'assistant', 'content': answer.text},
    ]);
  }
  return result;
}

class LiveChat {
  LiveChat(
      this.sessions, this.data, this.changed, this.refresh, this.blockedHosts);
  final RuntimeSessions sessions;
  final WorkspaceData data;
  final void Function() changed, refresh;
  final Set<String> Function() blockedHosts;
  final _active = <String, ChatTurn>{};
  // Keep the prior reply on disk until a replacement actually arrives.
  final _retrying = <String, PreviewMessage>{};
  final _notices = <String, String>{};
  String? get note => current?.note ?? _notices[data.current];
  List<PreviewMessage> get visibleMessages {
    final overlay = _retrying[data.current];
    final messages = data.messages;
    if (overlay == null) return List.unmodifiable(messages);
    return List.unmodifiable([...messages.take(messages.length - 1), overlay]);
  }

  final _choices = <String, String>{};
  final _timers = <String, Timer>{};
  String get _scope => data.current ?? 'new:${data.project}';
  ChatTurn? get current => _active[data.current];
  bool get running => current != null;
  String? get selection => _choices[_scope];
  bool get isLive =>
      sessions.active ||
      selection != null ||
      (data.messages.isNotEmpty &&
          data.messages.last.replyStatus != ReplyStatus.preview);

  String key(RuntimeConnection n) =>
      '${n.endpointUrl}|${n.id}|${n.activeModel!.modelId}';
  List<RuntimeConnection> get models =>
      sessions.nodes.where((n) => n.isModelService).toList();
  String? unavailable(RuntimeConnection n) {
    final p = n.activeModel;
    if (!n.isIdleReady) return 'افحص الخدمة من جلسات GPU';
    if (p == null || !p.streaming || p.maxInputBytes <= 0)
      return 'البث غير متاح';
    if (!p.enabled) return 'التوليد مغلق على السيرفر';
    if (!n.isCloudApi &&
        (blockedHosts().contains(n.hostGroupId) ||
            sessions.nodes.any((d) =>
                d.hostGroupId == n.hostGroupId &&
                !d.isModelService &&
                (!d.isIdleReady || sessions.paused(d.id)))))
      return 'الكروت غير متاحة';
    return null;
  }

  RuntimeConnection? get route {
    final options = models.where((n) => unavailable(n) == null).toList();
    if (selection != null) {
      for (final n in options) {
        if (key(n) == selection) return n;
      }
      return null;
    }
    // No implicit cloud fallback, even when a local model drops mid-turn.
    options.removeWhere((n) => n.isCloudApi);
    options.sort((a, b) {
      final diff =
          b.activeModel!.contextTokens.compareTo(a.activeModel!.contextTokens);
      return diff == 0 ? a.id.compareTo(b.id) : diff;
    });
    return options.firstOrNull;
  }

  void choose(RuntimeConnection? model) {
    if (running) return;
    if (model == null) {
      _choices.remove(_scope);
    } else {
      _choices[_scope] = key(model);
    }
    refresh();
  }

  void resetDraftChoice() => _choices.remove('new:${data.project}');

  void syncConnections() {
    for (final turn in _active.values.toList()) {
      if (!sessions.attached(turn.api)) turn.disconnected();
    }
  }

  void preview(String text, String routeLabel) {
    final messages = data.beginTurn(text.trim());
    messages.add(
        PreviewMessage(id: 'u-${messages.length}', text: text, isUser: true));
    messages.add(PreviewMessage(
        id: 'a-${messages.length}',
        text:
            'معاينة التوجيه: $routeLabel.\nاربط سيرفرًا واختر نموذجًا لتلقّي رد حي.',
        isUser: false,
        sourceNodeLabel: routeLabel));
    changed();
  }

  bool get canRetry =>
      !running &&
      data.messages.length >= 2 &&
      data.messages[data.messages.length - 2].isUser &&
      !data.messages.last.isUser &&
      data.messages.last.replyStatus != ReplyStatus.preview;

  String? retry() {
    if (!canRetry) return 'لا توجد رسالة لإعادة المحاولة';
    return send(data.messages[data.messages.length - 2].text, retry: true);
  }

  String? send(String input, {bool retry = false}) {
    if (retry && !canRetry) return 'لا توجد رسالة لإعادة المحاولة';
    final text = input.trim();
    if (running || text.isEmpty) return 'انتظر انتهاء الرد أو أوقفه';
    final target = route;
    if (target == null)
      return 'اربط نموذجًا متاحًا أو اختر خدمة من قائمة النماذج';
    final model = target.activeModel!;
    final identity = key(target);
    final previous = data.messages;
    final history = retry ? previous.sublist(0, previous.length - 2) : previous;
    // Reserve capacity for the model's response. The byte count is a
    // conservative context estimate, not a tokenizer.
    final maxBytes = model.contextTokens > 0
        ? (model.contextTokens * 0.75).floor().clamp(1, model.maxInputBytes)
        : model.maxInputBytes;
    if (utf8.encode(text).length > maxBytes)
      return 'الرسالة أطول من الحد المسموح للنموذج';
    final turns = chatHistory(history, text, identity, maxBytes);
    while (utf8.encode(jsonEncode(turns)).length > 63000) {
      if (turns.length == 1) return 'الرسالة أطول من الحد المسموح';
      turns.removeRange(0, 2);
    }
    final endpoint = sessions.chatEndpoint(target.id);
    final scope = _scope;
    final messages = data.beginTurn(text);
    final id = data.current!;
    if (scope != id && _choices.containsKey(scope))
      _choices[id] = _choices.remove(scope)!;
    _notices.remove(id);
    if (!retry) {
      messages.add(
          PreviewMessage(id: 'u-${messages.length}', text: text, isUser: true));
    }
    final index = retry ? messages.length - 1 : messages.length;
    late final ChatTurn turn;
    PreviewMessage reply(ReplyStatus status, String value) => PreviewMessage(
        id: turn.key,
        text: value,
        isUser: false,
        replyStatus: status,
        modelKey: identity,
        sourceNodeLabel: target.label);
    turn = ChatTurn(endpoint.api, endpoint.epoch, sessions.config,
        (status, value, note) {
      if (_active[id] != turn) return;
      final next = reply(status, value);
      if (_retrying.containsKey(id) && value.isEmpty) {
        if (status == ReplyStatus.streaming) {
          _retrying[id] = next;
          refresh();
          return;
        }
        _retrying.remove(id);
        _notices[id] = 'لم يصل رد جديد. احتفظنا بالرد السابق.';
      } else {
        _retrying.remove(id);
        messages[index] = next;
      }
      if (status == ReplyStatus.streaming) {
        _timers.putIfAbsent(
            id,
            () => Timer(const Duration(seconds: 1), () {
                  _timers.remove(id);
                  changed();
                }));
        refresh();
      } else {
        _timers.remove(id)?.cancel();
        _active.remove(id);
        changed();
      }
    });
    final pending = reply(ReplyStatus.streaming, '');
    if (retry) {
      _retrying[id] = pending;
    } else {
      messages.add(pending);
    }
    _active[id] = turn;
    changed();
    unawaited(turn.start({
      'provider': endpoint.provider,
      'model': model.modelId,
      'messages': turns
    }));
    return null;
  }

  void stop() {
    current?.stop();
  }

  void dispose() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    for (final t in _active.values) {
      t.close();
    }
    _active.clear();
  }
}
