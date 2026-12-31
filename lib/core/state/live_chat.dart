import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';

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
  LiveChat(this.sessions, this.storage, this.changed, this.refresh,
      this.blockedHosts,
      {this.onTerminal});
  final void Function(
      String request, ReplyStatus status, bool needsAuthentication)? onTerminal;
  final RuntimeSessions sessions;
  final WorkspaceStorage storage;
  WorkspaceData get data => storage.data;
  final void Function() changed, refresh;
  final Set<String> Function() blockedHosts;
  final _authWait = <String, WeakReference<SessionApi>>{};
  final _active = <String, ChatTurn>{};
  // Keep the prior reply on disk until a replacement actually arrives.
  final _retrying = <String, PreviewMessage>{};
  final _notices = <String, String>{};
  final _recoveryNotes = <String, ({String request, String text})>{};
  String? get note =>
      current?.note ??
      _recoveryNotes[data.current]?.text ??
      _notices[data.current];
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
  String? get selection => _choices[_scope] ?? data.localModels[_scope];
  bool get isLive =>
      sessions.active ||
      selection != null ||
      (data.messages.isNotEmpty &&
          data.messages.last.replyStatus != ReplyStatus.preview);

  String key(RuntimeConnection n) =>
      '${sessions.lookup(n.hostGroupId)?.api.identity(n.hostGroupId)}|${n.id}|${n.activeModel!.modelId}';
  List<RuntimeConnection> get models =>
      sessions.nodes.where((n) => n.isModelService).toList();
  String? unavailable(RuntimeConnection n) {
    final p = n.activeModel;
    if (!n.isIdleReady) return 'افحص الخدمة من جلسات GPU';
    if (p == null || !p.streaming || p.maxInputBytes <= 0)
      return 'البث غير متاح';
    if (!p.enabled) return 'التوليد مغلق على السيرفر';
    if (n.provider == RuntimeProvider.llama) {
      final usable = sessions.modelDevices(n.hostGroupId, loaded: true);
      if (p.deviceIndices.isEmpty || !p.deviceIndices.every(usable.contains))
        return 'أحد كروت النموذج مفصول أو مخصص للفيديو';
    }
    if (n.provider != RuntimeProvider.llama &&
        !n.isCloudApi &&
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
    if (data.current != null) {
      if (model == null || model.isCloudApi) {
        data.localModels.remove(_scope);
      } else {
        data.localModels[_scope] = key(model);
      }
      changed();
    } else {
      refresh();
    }
  }

  void resetDraftChoice() => _choices.remove('new:${data.project}');

  void syncConnections() {
    for (final turn in _active.values.toList()) {
      if (!sessions.attached(turn.api)) turn.disconnected();
    }
    for (final entry in data.pending.entries.toList()) {
      final id = entry.key, record = entry.value;
      if (_active.containsKey(id)) continue;
      final endpoint = sessions.lookup(record['host']);
      if (endpoint == null || _authWait[id]?.target == endpoint.api) continue;
      _authWait.remove(id);
      final messages = data.threads[id];
      // A display name can be reused by another authenticated server.
      if (endpoint.api.identity(record['host']) != record['identity']) continue;
      if (endpoint.epoch != record['epoch'] ||
          messages == null ||
          messages.isEmpty ||
          messages.last.id != record['slot']) {
        data.pending.remove(id);
        _recoveryNotes.remove(id);
        _notices[id] = 'تغيرت جلسة السيرفر. لم نُعد إرسال الطلب.';
        storage.save();
        continue;
      }
      _track(id, messages, record, endpoint.api, null);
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

  String? get unresolved =>
      running ? null : data.pending[data.current]?['key'] as String?;

  void abandonRecovery(String key) {
    if (unresolved != key) return;
    _timers.remove(data.current)?.cancel();
    _recoveryNotes.remove(data.current);
    _authWait.remove(data.current);
    data.pending.remove(data.current);
    _notices[data.current!] =
        'تم إلغاء الاستعادة على الجهاز. قد يكون التنفيذ مستمرًا على السيرفر.';
    changed();
  }

  bool get canRetry =>
      unresolved == null &&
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
    if (unresolved != null)
      return 'أعد ربط السيرفر لاستكمال الطلب الحالي أو اختر إلغاء استعادته.';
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
    if (!target.isCloudApi) data.localModels[id] = identity;
    _recoveryNotes.remove(id);
    _notices.remove(id);
    if (history.length > turns.length - 1) {
      _notices[id] =
          'أُرسل آخر ${(turns.length - 1) ~/ 2} من أزواج الرسائل المكتملة لهذا النموذج. باقي السجل محفوظ على جهازك.';
    }
    if (!retry) {
      messages.add(
          PreviewMessage(id: 'u-${messages.length}', text: text, isUser: true));
    }
    final payload = {
      'provider': endpoint.provider,
      'model': model.modelId,
      'messages': turns
    };
    final request = ChatTurn.newKey();
    final record = <String, dynamic>{
      'key': request,
      'host': target.hostGroupId,
      'identity': endpoint.api.identity(target.hostGroupId),
      'epoch': endpoint.epoch,
      'cursor': 0,
      'fingerprint':
          sha256.convert(utf8.encode(jsonEncode(payload))).toString(),
      'slot': retry ? messages.last.id : request,
      'model': identity,
      'label': target.label
    };
    data.pending[id] = record;
    _track(id, messages, record, endpoint.api, payload);
    return null;
  }

  void _track(String id, List<PreviewMessage> messages, Json record,
      SessionApi api, Json? payload) {
    _timers.remove(id)?.cancel();
    final restoring = payload == null;
    final retry = record['slot'] != record['key'];
    final index = restoring || retry ? messages.length - 1 : messages.length;
    final initial = restoring && !retry
        ? messages.last.text
        : record['partial'] is String
            ? record['partial'] as String
            : '';
    late final ChatTurn turn;
    PreviewMessage reply(ReplyStatus status, String value) => PreviewMessage(
        id: turn.key,
        text: value,
        isUser: false,
        replyStatus: status,
        modelKey: record["model"],
        sourceNodeLabel: record["label"]);
    turn = ChatTurn(api, record["epoch"], sessions.config,
        (status, value, note) {
      if (_active[id] != turn) return;
      final next = reply(status, value);
      if (retry && status != ReplyStatus.done) {
        // Checkpoint the replacement separately from committed conversation history.
        record['partial'] = value;
        if (status == ReplyStatus.streaming) {
          _retrying[id] = next;
        } else {
          _retrying.remove(id);
          if (!turn.recoverable)
            _notices[id] = 'لم يكتمل الرد الجديد. احتفظنا بالرد السابق.';
        }
      } else if (retry && value.isEmpty) {
        _retrying.remove(id);
        _notices[id] = 'لم يصل رد جديد. احتفظنا بالرد السابق.';
      } else {
        _retrying.remove(id);
        messages[index] = next;
        record['slot'] = turn.key;
      }
      if (status == ReplyStatus.streaming) {
        _timers.putIfAbsent(
            id,
            () => Timer(const Duration(seconds: 1), () {
                  _timers.remove(id);
                  record['cursor'] = turn.cursor;
                  changed();
                }));
        refresh();
      } else {
        _timers.remove(id)?.cancel();
        _active.remove(id);
        if (turn.recoverable) record['cursor'] = turn.cursor;
        if (turn.needsAuthentication) {
          _authWait[id] = WeakReference(api);
        } else if (!turn.recoverable) {
          data.pending.remove(id);
        } else if (sessions.attached(api)) {
          // The device feed may stay healthy while only chat is unreachable.
          // Resume by cursor, never by issuing another start request.
          _timers[id] = Timer(sessions.config.pollInterval, () {
            _timers.remove(id);
            if (identical(data.pending[id], record)) syncConnections();
          });
        }
        if (!turn.recoverable && _recoveryNotes[id]?.request == turn.key) {
          _recoveryNotes.remove(id);
        }
        if (turn.needsAuthentication ||
            (restoring && status == ReplyStatus.interrupted)) {
          _recoveryNotes[id] = (
            request: turn.key,
            text: turn.needsAuthentication
                ? 'أعد ربط السيرفر لاستعادة الرد بعد تحديث المصادقة.'
                : 'تعذّرت استعادة المهمة. لم نُعد توليد الرد.'
          );
        }
        changed();
        onTerminal?.call(turn.key, status, turn.needsAuthentication);
      }
    },
        existing: record['key'],
        fingerprint: record['fingerprint'],
        initial: initial);
    final pending = reply(ReplyStatus.streaming, initial);
    if (retry) {
      _retrying[id] = pending;
    } else if (restoring) {
      messages[index] = pending;
    } else {
      messages.add(pending);
    }
    _active[id] = turn;
    refresh();
    if (payload == null) {
      turn.resume(record['cursor'] as int);
    } else {
      unawaited(_persistAndSend(id, turn, payload));
    }
  }

  Future<void> _persistAndSend(String id, ChatTurn turn, Json payload) async {
    try {
      await storage.save();
      if (_active[id] != turn) return;
      if (storage.error.value != null) throw StateError('storage');
    } catch (_) {
      _notices[id] = 'تعذّر الحفظ. لم يُرسل الطلب.';
      turn.unsent();
      return;
    }
    await turn.start(payload);
  }

  void deleteThread(String id) {
    final turn = _active.remove(id);
    if (turn != null) unawaited(turn.stop());
    _timers.remove(id)?.cancel();
    _retrying.remove(id);
    _notices.remove(id);
    _authWait.remove(id);
    _recoveryNotes.remove(id);
    _choices.remove(id);
    data.pending.remove(id);
    data.localModels.remove(id);
    data.pinnedChats.remove(id);
    data.threads.remove(id);
    data.chats.removeWhere((c) => c.id == id);
    if (data.current == id) data.current = null;
    changed();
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
