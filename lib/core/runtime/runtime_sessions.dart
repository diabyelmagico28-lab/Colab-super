import 'dart:async';
import 'dart:convert';
import 'session_vault.dart';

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
  RuntimeSessions(this.changed, this.config,
      {this.excludedDevices, this.onForget});
  final void Function(String host)? onForget;
  String? roleKey(RuntimeConnection node) {
    final host = node.hostGroupId;
    final uuid = _uuids[node.id];
    final api = _servers[host];
    if (node.isModelService || uuid == null || api == null) return null;
    return '$host:${api.gpuIdentity(host, uuid)}';
  }

  final Set<String> Function()? excludedDevices;
  List<int> modelDevices(String host, {bool loaded = false}) {
    final excluded = excludedDevices?.call() ?? <String>{};
    return [
      for (final d in nodes)
        if (d.hostGroupId == host &&
            !d.isModelService &&
            !excluded.contains(d.id) &&
            (loaded ? d.isReachable : d.isIdleReady))
          d.deviceIndex
    ];
  }

  Future<Json> manage(String host, {String? action, String? id}) async {
    final target = lookup(host);
    if (target == null) throw StateError('offline');
    return target.api.request('models', body: {
      'epoch': target.epoch,
      'action': action ?? 'inspect',
      'id': id,
      if (action == null || action == 'start' || action == 'download')
        'devices': modelDevices(host),
    });
  }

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
    if (key == 'llama' ||
        key == 'gemini' ||
        key == 'openrouter' ||
        key == 'ollama') {
      if (data['provider'] != key) throw const FormatException();
      final model = data['model'] as String;
      return RuntimeConnection(
          id: id,
          label:
              '${key == 'llama' ? 'llama.cpp' : key == 'gemini' ? 'Gemini' : key == 'ollama' ? 'Ollama' : 'OpenRouter'} · $model',
          provider: key == 'llama'
              ? RuntimeProvider.llama
              : key == 'ollama'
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
              deviceIndices: List<int>.from(data["devices"] ?? const []),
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
        });
  }

  final _vault = SessionVault();
  final saved = <String>{};
  String? warning;
  bool _restoring = false;
  final _joining = <String>{};
  final _manual = <String>{};
  final _forgotten = <String>{};
  Future<void> restore() async {
    if (_restoring || _disposed) return;
    _restoring = true;
    try {
      final all = await _vault.read();
      if (_disposed) return;
      saved.addAll(all.keys);
      warning = null;
      for (final e in all.entries) {
        if (_disposed || _manual.contains(e.key) || _forgotten.contains(e.key))
          continue;
        final current = lookup(e.key);
        if (current != null) {
          if (!_endpoints.values.any((x) => x.api == current.api && x.lost))
            continue;
          disconnect(e.key, manual: false);
        }
        final entry = e.value as Json;
        try {
          await connect(entry['url'], entry['token'],
              expected: e.key, hardware: entry['gpu']);
        } catch (_) {
          warning =
              'تعذّر استعادة ${e.key}. تحقق من الرابط والرمز وهوية الأجهزة.';
        }
      }
    } catch (_) {
      warning = 'تعذّر فتح سلسلة المفاتيح. افتح قفل الجهاز وأعد المحاولة.';
    } finally {
      _restoring = false;
      if (!_disposed) changed();
    }
  }

  Future<void> relink(String host, [String? address]) async {
    if (_servers.containsKey(host)) throw StateError('Disconnect first');
    final entry = (await _vault.read())[host] as Json;
    await connect(address ?? entry['url'], entry['token'],
        expected: host, hardware: entry['gpu'], remember: address != null);
  }

  Future<void> forget(String host) async {
    _forgotten.add(host);
    await _vault.set(host, null);
    saved.remove(host);
    onForget?.call(host);
    warning = null;
    disconnect(host);
  }

  ({SessionApi api, String epoch})? lookup(String host) {
    final api = _servers[host];
    if (api == null) return null;
    return (
      api: api,
      epoch: _endpoints.values.firstWhere((e) => e.api == api).stream.epoch
    );
  }

  Future<void> connect(String address, String token,
      {bool remember = false, String? expected, String? hardware}) async {
    if (_disposed) return;
    final api = SessionApi(address, token.trim());
    _pending.add(api);
    final staged = <_Endpoint>[];
    String? joining;
    try {
      final info =
          await api.handshake(expected).timeout(config.heartbeatTimeout);
      if (_disposed) return;
      final host = info['hostGroupId'] as String;
      final epoch = info['epoch'] as String;
      final channels = info['channels'] as Json;
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(host) ||
          _servers.containsKey(host) ||
          _joining.contains(host) ||
          (expected != null && _forgotten.contains(host)) ||
          _servers.values.any((s) => s.base.origin == api.base.origin)) {
        throw const FormatException('Duplicate host');
      }
      joining = host;
      _joining.add(host);
      if (channels.isEmpty) throw StateError('empty');
      for (final entry in channels.entries) {
        final key = entry.key;
        final node = _decode(host, key, entry.value['state'] as Json, api);
        final endpoint = _Endpoint(api, key, node);
        staged.add(endpoint);
        _bind(endpoint, epoch, entry.value['id'] as int);
      }
      final gpu = jsonEncode((staged
          .where((e) => !e.node.isModelService)
          .map((e) => '${e.key}:${_uuids[e.node.id]}')
          .toList()
        ..sort()));
      if ((expected != null && expected != host) ||
          (hardware != null && hardware != gpu))
        throw const FormatException('Host or GPU changed');
      if (remember) {
        await _vault.set(
            host, {'url': api.base.origin, 'token': token.trim(), 'gpu': gpu});
        if (_disposed) return;
        _forgotten.remove(host);
        saved.add(host);
      }
      _manual.remove(host);
      warning = null;
      _servers[host] = api;
      for (final e in staged) {
        _endpoints[e.node.id] = e;
        unawaited(e.stream.run());
      }
      changed();
    } finally {
      _joining.remove(joining);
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

  void disconnect(String host, {bool manual = true}) {
    if (manual) _manual.add(host);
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
