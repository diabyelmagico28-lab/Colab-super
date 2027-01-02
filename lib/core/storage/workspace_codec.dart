import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/runtime_connection.dart';
import '../runtime/browser_checkpoint.dart';
import '../models/chat_models.dart';
import 'workspace_storage.dart';

typedef _Row = Map<String, dynamic>;

_Row _message(PreviewMessage m) => {
      'id': m.id,
      'text': m.text,
      'user': m.isUser,
      'time': m.timestampLabel,
      'node': m.sourceNodeLabel,
      'reply': m.replyStatus.name,
      'modelKey': m.modelKey,
    };

ReplyStatus _restoreStatus(dynamic value) {
  final state = ReplyStatus.values
      .firstWhere((s) => s.name == value, orElse: () => ReplyStatus.preview);
  return state == ReplyStatus.streaming ? ReplyStatus.interrupted : state;
}

List<PreviewMessage> _messages(dynamic rows) => [
      for (final r in (rows as List).cast<_Row>())
        PreviewMessage(
          id: r['id'] as String,
          text: r['text'] as String,
          isUser: r['user'] as bool,
          timestampLabel: r['time'] as String?,
          sourceNodeLabel: r['node'] as String?,
          modelKey: r['modelKey'] as String?,
          replyStatus: _restoreStatus(r['reply']),
        ),
    ];

String encodeWorkspace(WorkspaceData data) => jsonEncode({
      'version': 1,
      'browserTabs': data.browserTabs,
      'browserDevices':
          data.browserDevices.map((id, keys) => MapEntry(id, keys.toList())),
      'gpuRoles': data.gpuRoles.map((k, v) => MapEntry(k, v.name)),
      'pending': data.pending,
      'localModels': data.localModels,
      'theme': data.theme.name,
      'pins': data.pins.toList(),
      'project': data.project,
      'current': data.current,
      'pinnedChats': data.pinnedChats.toList(),
      'projects': [
        for (final p in data.projects)
          {
            'id': p.id,
            'name': p.name,
            'description': p.description,
            'repo': p.repoSlug,
            'drive': p.linkedDriveFolder
          },
      ],
      'chats': [
        for (final c in data.chats)
          {
            'id': c.id,
            'title': c.title,
            'project': c.projectId,
            'messages': data.threads[c.id]?.map(_message).toList() ?? []
          },
      ],
      'agent': data.legacyAgent.map(_message).toList(),
      'agentThreads': data.agentThreads.map(
          (id, rows) => MapEntry(id, rows.map(_message).toList())),
    });

class UnsupportedWorkspaceVersion implements Exception {}

WorkspaceData decodeWorkspace(String source) {
  final root = jsonDecode(source) as _Row;
  // A missing schema marker is corruption, not an upgrade.
  final version = root['version'];
  if (version is! int) throw const FormatException('Invalid schema marker');
  if (version != 1) throw UnsupportedWorkspaceVersion();
  final data = WorkspaceData()
    ..theme = ThemeMode.values.byName(root['theme'] as String)
    ..pins = Set<String>.from(root['pins'] as List)
    ..project = root['project'] as String
    ..current = root['current'] as String?;
  data.projects.clear();
  final ids = <String>{};
  for (final r in (root['projects'] as List).cast<_Row>()) {
    final id = r['id'] as String;
    if (!ids.add(id)) throw const FormatException();
    data.projects.add(ProjectSpace(
      id: id,
      name: r['name'] as String,
      description: r['description'] as String,
      repoSlug: r['repo'] as String,
      linkedDriveFolder: r['drive'] as String,
    ));
  }
  if (!ids.contains(data.project)) throw const FormatException();
  data.chats.clear();
  for (final r in (root['chats'] as List).cast<_Row>()) {
    final id = r['id'] as String;
    final project = r['project'] as String;
    if (!ids.contains(project) ||
        data.threads.containsKey(id) ||
        (id == data.current && project != data.project)) {
      throw const FormatException();
    }
    data.chats.add(ConversationPreview(
      id: id,
      title: r['title'] as String,
      projectId: project,
    ));
    data.threads[id] = _messages(r['messages']);
  }
  if (data.current != null && !data.threads.containsKey(data.current)) {
    throw const FormatException();
  }
  // A broken checkpoint must not discard a readable conversation or trigger a request.
  final tabs = root['browserTabs'];
  if (tabs is List && tabs.length <= 6) {
    final routeIds = <String>{};
    for (final row in tabs) {
      if (row is! _Row ||
          !const {'browser-isolated-1', 'browser-isolated-2'}
              .contains(row['profile']) ||
          !const {'colab', 'kaggle'}.contains(row['site'])) continue;
      data.browserTabs.add({
        'profile': row['profile'],
        'site': row['site'],
        'selected': row['selected'] == true,
        if (validBrowserCheckpointId(row['routeId']) &&
            routeIds.add(row['routeId'] as String))
          'routeId': row['routeId'],
      });
    }
  }
  final links = root['browserDevices'];
  if (links is _Row) {
    final hosts = <String>{};
    for (final entry in links.entries) {
      final devices = entry.value;
      if (!const {'browser-isolated-1', 'browser-isolated-2'}
              .contains(entry.key) ||
          devices is! List ||
          devices.isEmpty ||
          devices.length > 64 ||
          devices.any((v) =>
              v is! String ||
              !RegExp(r'^[A-Za-z0-9_-]{1,64}:[a-f0-9]{64}$').hasMatch(v)))
        continue;
      final keys = devices.cast<String>().toSet();
      final host = keys.first.split(':').first;
      if (keys.length != devices.length ||
          !keys.every((v) => v.startsWith('$host:'))) continue;
      if (!hosts.add(host)) {
        data.browserDevices.removeWhere((_, v) => v.first.startsWith('$host:'));
        continue;
      }
      data.browserDevices[entry.key] = keys;
    }
  }
  final roles = root['gpuRoles'];
  if (roles is _Row) {
    for (final entry in roles.entries) {
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}:[a-f0-9]{64}$').hasMatch(entry.key))
        continue;
      for (final role in [
        GpuNodeRole.chatAndAgent,
        GpuNodeRole.videoRenderOnly
      ]) {
        if (entry.value == role.name) data.gpuRoles[entry.key] = role;
      }
    }
  }
  final choices = root['localModels'];
  if (choices is _Row) {
    for (final e in choices.entries) {
      final model = e.value;
      if (data.threads.containsKey(e.key) &&
          model is String &&
          RegExp(r'^[0-9a-f]{64}\|[A-Za-z0-9_-]{1,64}:(ollama|llama)\|[a-zA-Z0-9._:/-]{1,180}$')
              .hasMatch(model)) {
        data.localModels[e.key] = model;
      }
    }
  }
  final pending = root['pending'];
  if (pending is _Row) {
    final seen = <String>{};
    for (final entry in pending.entries) {
      final row = entry.value;
      final messages = data.threads[entry.key];
      if (row is! _Row ||
          messages == null ||
          messages.length < 2 ||
          messages.last.isUser ||
          messages.last.id != row['slot'] ||
          !messages[messages.length - 2].isUser) continue;
      bool matches(String name, String pattern) =>
          row[name] is String && RegExp(pattern).hasMatch(row[name]);
      if (!matches('host', r'^[a-zA-Z0-9_-]{1,64}$') ||
          !matches('key', r'^chat-[0-9a-f]{32}$') ||
          !matches('epoch', r'^[0-9a-f]{32}$') ||
          !matches('identity', r'^[0-9a-f]{64}$') ||
          !matches('fingerprint', r'^[0-9a-f]{64}$') ||
          row['cursor'] is! int ||
          row['cursor'] < 0 ||
          row['cursor'] > 999999999999999999 ||
          row['label'] is! String ||
          row['model'] is! String ||
          !seen.add(row['key'])) continue;
      data.pending[entry.key] = row;
    }
  }
  data.pinnedChats.addAll((root['pinnedChats'] as List).cast<String>());
  data.legacyAgent.addAll(_messages(root['agent']));
  for (final entry in (root['agentThreads'] as _Row? ?? {}).entries) {
    if (!ids.contains(entry.key)) throw const FormatException();
    data.agentThreads[entry.key] = _messages(entry.value);
  }
  return data;
}
