import 'dart:async';

import '../models/runtime_connection.dart';
import '../models/transport_contract.dart';
import 'session_transport.dart';

class _Endpoint {
  _Endpoint(this.api, this.key, this.snapshot);
  final SessionApi api;
  final String key;
  RuntimeConnection snapshot;
  late DeviceStream stream;
  bool paused = false;
  bool lost = false;
  TransportMode? mode;

  RuntimeConnection get node =>
      paused || lost ? snapshot.copyWith(status: NodeStatus.offline) : snapshot;
}

/// Ephemeral connections. Credentials and live hardware are never written to disk.
class RuntimeSessions {
  RuntimeSessions(this.changed, this.config);
  final void Function() changed;
  final ResilientTransportConfig config;
  final _servers = <String, SessionApi>{};
  final _endpoints = <String, _Endpoint>{};
  final _pending = <SessionApi>{};
  final _uuids = <String, String>{};
  final _leases = <String, ({String ticket, Timer timer})>{};
  final _reserving = <String>{};
  bool _disposed = false;

  bool reserved(String host) => _leases.containsKey(host);
  bool waiting(String host) => _reserving.contains(host);

  Future<void> reserve(String host, List<int> devices) async {
    final api = _servers[host];
    if (api == null ||
        reserved(host) ||
        devices.isEmpty ||
        devices
            .any((i) => _endpoints['$host:gpu-$i']?.node.isIdleReady != true) ||
        !_reserving.add(host)) throw StateError('Unavailable');
    changed();
    try {
      final data = await api.request('reserve', body: {'devices': devices});
      if (_servers[host] != api) return;
      final ticket = data['ticket'] as String;
      final timer = Timer(Duration(seconds: data['ttlSeconds'] as int), () {
        _leases.remove(host);
        if (!_disposed) changed();
      });
      _leases[host] = (ticket: ticket, timer: timer);
    } finally {
      _reserving.remove(host);
      if (!_disposed) changed();
    }
  }

  Future<void> release(String host) async {
    final lease = _leases[host];
    if (lease == null || !_reserving.add(host)) return;
    changed();
    try {
      await _servers[host]!.request('release', body: {'ticket': lease.ticket});
      if (_leases[host] == lease) _leases.remove(host)?.timer.cancel();
    } finally {
      _reserving.remove(host);
      if (!_disposed) changed();
    }
  }

  bool attached(SessionApi api) => _servers.containsValue(api);
  bool get active => _servers.isNotEmpty;
  Iterable<String> get hosts => _servers.keys;
  Iterable<RuntimeConnection> get nodes => _endpoints.values.map((e) => e.node);
  bool paused(String id) => _endpoints[id]?.paused ?? false;
  TransportMode? mode(String id) => _endpoints[id]?.mode;
  int lastEventId(String id) => _endpoints[id]?.stream.cursor.lastEventId ?? 0;

  RuntimeConnection _decode(
      String host, String key, Json data, SessionApi api) {
    if (data['hostGroupId'] != host)
      throw const FormatException('Host changed');
    final status = NodeStatus.values.byName(data['status'] as String);
    final id = '$host:$key';
    if (key == 'gemini' || key == 'openrouter' || key == 'ollama') {
      if (data['provider'] != key) throw const FormatException();
      final model = data['model'] as String;
      return RuntimeConnection(
          id: id,
          label:
              '${key == 'gemini' ? 'Gemini' : key == 'ollama' ? 'Ollama' : 'OpenRouter'} · $model',
          provider: key == 'ollama'
              ? RuntimeProvider.ollama
              : key == 'gemini'
                  ? RuntimeProvider.geminiApi
                  : RuntimeProvider.openRouterApi,
          endpointUrl: api.base.origin,
          hostGroupId: host,
          role: GpuNodeRole.cloudPlanner,
          gpuCount: 0,
          status: status,
          activeModel: ModelCapabilityProfile(
              modelId: model,
              displayName: model,
              streaming: data['streaming'] == true,
              enabled: data['generationEnabled'] == true,
              supportsNativeTools: data['nativeTools'] == true,
              contextTokens: data['contextTokens'] as int? ?? 0,
              maxInputBytes: data['maxInputBytes'] as int? ?? 0));
    }
    final index = data['deviceIndex'] as int;
    final total = data['totalMiB'] as int;
    final free = data['freeMiB'] as int;
    final uuid = data['uuid'] as String;
    if (index < 0 ||
        key != 'gpu-$index' ||
        total <= 0 ||
        free < 0 ||
        free > total ||
        uuid.isEmpty ||
        _uuids.entries.any((e) => e.key != id && e.value == uuid)) {
      throw const FormatException('Invalid or duplicate GPU');
    }
    if (_uuids[id] != null && _uuids[id] != uuid) {
      throw const FormatException('Hardware changed. Reconnect this server.');
    }
    _uuids[id] = uuid;
    return RuntimeConnection(
        id: id,
        label: '$host · CUDA:$index',
        provider: RuntimeProvider.customServer,
        endpointUrl: api.base.origin,
        deviceIndex: index,
        hostGroupId: host,
        gpuName: data['name'] as String,
        vramGb: total / 1024,
        freeVramGb: free / 1024,
        status: status,
        hardwareAccelerationVerified: status != NodeStatus.offline,
        capabilities: const {
          RuntimeCapability.chatLlm,
          RuntimeCapability.videoRenderGpu,
          RuntimeCapability.sameHostTensorSplit,
          RuntimeCapability.crossNodeRpcWorker
        });
  }

  Future<void> connect(String address, String token) async {
    final api = SessionApi(address, token.trim());
    _pending.add(api);
    final staged = <_Endpoint>[];
    try {
      final info =
          await api.request('sessions').timeout(config.heartbeatTimeout);
      if (_disposed) return;
      final host = info['hostGroupId'] as String;
      final epoch = info['epoch'] as String;
      final channels = info['channels'] as Json;
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(host) ||
          _servers.containsKey(host) ||
          _servers.values.any((s) => s.base.origin == api.base.origin)) {
        throw const FormatException('Duplicate host');
      }
      if (channels.isEmpty) throw StateError('empty');
      for (final entry in channels.entries) {
        final key = entry.key;
        final node = _decode(host, key, entry.value['state'] as Json, api);
        final endpoint = _Endpoint(api, key, node);
        staged.add(endpoint);
        _bind(endpoint, epoch, entry.value['id'] as int);
      }
      _servers[host] = api;
      for (final e in staged) {
        _endpoints[e.node.id] = e;
        unawaited(e.stream.run());
      }
      changed();
    } finally {
      _pending.remove(api);
      if (!_servers.containsValue(api)) {
        for (final e in staged) {
          _uuids.remove(e.node.id);
        }
        api.close();
      }
    }
  }

  void _bind(_Endpoint e, String epoch, int cursor) {
    e.stream = DeviceStream(e.api, e.key, epoch, cursor, (state, mode) {
      if (_disposed || e.paused) return;
      final dirty = e.lost || state != null || mode != e.mode;
      if (state != null)
        e.snapshot = _decode(e.snapshot.hostGroupId, e.key, state, e.api);
      e.lost = false;
      e.mode = mode;
      if (dirty) changed();
    }, () {
      if (_disposed || e.lost || e.paused) return;
      e.lost = true;
      e.mode = null;
      changed();
    }, config: config);
  }

  void toggle(String id) {
    final e = _endpoints[id];
    if (e == null) return;
    if (e.paused) {
      e.paused = false;
      e.lost = true;
      _bind(e, e.stream.epoch, e.stream.cursor.lastEventId);
      unawaited(e.stream.run());
    } else {
      e.paused = true;
      e.mode = null;
      e.stream.close();
    }
    changed();
  }

  ({SessionApi api, String epoch, String provider}) chatEndpoint(String id) {
    final e = _endpoints[id];
    if (e == null || !e.node.isModelService || !e.node.isIdleReady)
      throw StateError('Unavailable');
    return (api: e.api, epoch: e.stream.epoch, provider: e.key);
  }

  Future<void> verify(String id) async {
    final e = _endpoints[id];
    if (e == null || !e.node.isModelService) throw StateError('not a provider');
    await e.api.request('providers/${e.key}/verify', body: {});
  }

  void disconnect(String host) {
    _leases.remove(host)?.timer.cancel();
    final api = _servers.remove(host);
    _endpoints.removeWhere((id, e) {
      if (e.api != api) return false;
      e.stream.close();
      _uuids.remove(id);
      return true;
    });
    api?.close();
    if (!_disposed) changed();
  }

  void dispose() {
    _disposed = true;
    for (final api in _pending) {
      api.close();
    }
    for (final host in hosts.toList()) {
      disconnect(host);
    }
  }
}
