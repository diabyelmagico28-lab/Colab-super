import '../storage/phone_profile.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'session_vault.dart';
import 'diagnostics.dart';
import 'remote_notice_status.dart';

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
  RuntimeSessions(
    this.changed,
    this.config, {
    this.owner = PhoneProfile.one,
    this.excludedDevices,
    this.onForget,
    this.onDiagnostic,
  });
  final void Function(DiagnosticCode)? onDiagnostic;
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
          d.deviceIndex,
    ];
  }

  bool canBenchmark(String host, String id) {
    final node = _endpoints['$host:llama']?.node;
    final model = node?.activeModel;
    return node?.isIdleReady == true &&
        model != null &&
        model.modelId == id &&
        model.deviceIndices.isNotEmpty &&
        model.deviceIndices.every(modelDevices(host, loaded: true).contains);
  }

  Future<Json> manage(String host, {String? action, String? id}) async {
    final target = lookup(host);
    if (target == null) {
      onDiagnostic?.call(DiagnosticCode.runtimeUnavailable);
      throw StateError('offline');
    }
    if (action == 'benchmark' && (id == null || !canBenchmark(host, id))) {
      onDiagnostic?.call(DiagnosticCode.gpuUnavailable);
      throw StateError('GPU unavailable');
    }
    return target.api.request(
      'models',
      body: {
        'epoch': target.epoch,
        'action': action ?? 'inspect',
        'id': id,
        if (action == null ||
            action == 'start' ||
            action == 'download' ||
            action == 'install_start')
          'devices': modelDevices(host),
        if (action == 'benchmark') 'devices': modelDevices(host, loaded: true),
      },
    );
  }

  Future<Json> modelRequest(String host, Json payload) async {
    final target = lookup(host);
    if (target == null) {
      onDiagnostic?.call(DiagnosticCode.runtimeUnavailable);
      throw StateError('offline');
    }
    final body = <String, Object?>{
      'epoch': target.epoch,
      ...payload,
      if (!payload.containsKey('devices')) 'devices': modelDevices(host),
    };
    return target.api.request('models', body: body);
  }

  Future<void> syncProviders(String host) async {
    final target = lookup(host);
    if (target == null || _disposed) return;
    final info = await target.api.request('sessions');
    if (_disposed ||
        _servers[host] != target.api ||
        info['epoch'] != target.epoch ||
        info['hostGroupId'] != host) {
      return;
    }
    final channels = info['channels'];
    if (channels is! Json) return;
    var dirty = false;
    for (final key in const ['llama', 'ollama']) {
      final row = channels[key];
      if (row is! Json) continue;
      final state = row['state'];
      if (state is! Json) continue;
      final id = '$host:$key';
      final node = _decode(host, key, state, target.api, allowReplace: true);
      final existing = _endpoints[id];
      if (existing == null) {
        final endpoint = _Endpoint(target.api, key, node);
        _bind(endpoint, target.epoch, (row['id'] as int?) ?? 0);
        _endpoints[id] = endpoint;
        unawaited(endpoint.stream.run());
        dirty = true;
      } else {
        existing.snapshot = node;
        dirty = true;
      }
    }
    if (dirty && !_disposed) changed();
  }

  final void Function() changed;
  final ResilientTransportConfig config;
  final _servers = <String, SessionApi>{};
  final _noticeStatuses = <String, RemoteNoticeStatus>{};
  final _noticeEpochs = <String, String>{};
  final _noticeRevisions = <String, int>{};

  Map<String, RemoteNoticeStatus?> get remoteNotices => Map.unmodifiable({
        for (final host in _servers.keys)
          host: _endpoints.values.any(
            (e) => e.snapshot.hostGroupId == host && !e.lost && !e.paused,
          )
              ? _noticeStatuses[host]
              : null,
      });

  void _observeNotices(
    String host,
    SessionApi api,
    Object? raw,
    String epoch, {
    bool notify = true,
  }) {
    if (_disposed || _servers[host] != api) return;
    final next =
        _noticeEpochs[host] == epoch ? parseRemoteNoticeStatus(raw) : null;
    final previous = _noticeStatuses[host];
    if (next == null) {
      if (_noticeStatuses.remove(host) != null && notify) changed();
      return;
    }
    final revision = _noticeRevisions[host] ?? -1;
    if (next.revision < revision ||
        (next.revision == revision && previous != null)) return;
    _noticeRevisions[host] = next.revision;
    _noticeStatuses[host] = next;
    if ((next.lastError != null && previous?.lastError != next.lastError) ||
        next.failed > (previous?.failed ?? 0) ||
        next.dropped > (previous?.dropped ?? 0)) {
      onDiagnostic?.call(DiagnosticCode.noticeUnavailable);
    }
    if (notify) changed();
  }

  final _endpoints = <String, _Endpoint>{};
  final _pending = <SessionApi>{};
  final _uuids = <String, String>{};
  final _leases = <String, ({String ticket, Timer timer})>{};
  final _reserving = <String>{};
  bool _disposed = false;

  String _scope(String host, SessionApi api, String epoch) =>
      '${api.identity(host)}:$epoch';
  String? _leaseKey(String host) {
    final t = lookup(host);
    return t == null ? null : _scope(host, t.api, t.epoch);
  }

  bool reserved(String host) => _leases.containsKey(_leaseKey(host));

  Future<bool> _held(SessionApi api, String epoch, String ticket) async =>
      (await api.leaseRequest('reserve', ticket, {
        'epoch': epoch,
        'check': true,
      }))['held'] ==
      true;

  bool waiting(String host) => _reserving.contains(host);

  Future<void> reserve(String host, List<int> devices) async {
    final api = _servers[host];
    if (api == null ||
        reserved(host) ||
        devices.isEmpty ||
        devices.any(
          (i) => _endpoints['$host:gpu-$i']?.node.isIdleReady != true,
        ) ||
        !_reserving.add(host)) throw StateError('Unavailable');
    final epoch = lookup(host)!.epoch;
    final key = _scope(host, api, epoch);
    final random = Random.secure();
    final ticket = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final timer = Timer(const Duration(seconds: 60), () {
      _leases.remove(key);
      if (!_disposed) changed();
    });
    _leases[key] = (ticket: ticket, timer: timer);
    changed();
    try {
      try {
        await api.leaseRequest('reserve', ticket, {
          'epoch': epoch,
          'devices': devices,
        });
      } catch (_) {
        // Never reserve twice. Keep the capability if the check also loses connectivity.
        if (!await _held(api, epoch, ticket)) {
          if (_leases[key]?.ticket == ticket)
            _leases.remove(key)?.timer.cancel();
          rethrow;
        }
      }
    } finally {
      _reserving.remove(host);
      if (!_disposed) changed();
    }
  }

  Future<void> release(String host) async {
    final key = _leaseKey(host);
    final lease = _leases[key];
    if (lease == null || !_reserving.add(host)) return;
    changed();
    try {
      final t = lookup(host)!;
      try {
        await t.api.leaseRequest('release', lease.ticket, {'epoch': t.epoch});
      } catch (_) {
        if (await _held(t.api, t.epoch, lease.ticket)) rethrow;
      }
      if (_leases[key] == lease) _leases.remove(key)?.timer.cancel();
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
    String host,
    String key,
    Json data,
    SessionApi api, {
    bool allowReplace = false,
  }) {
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
          maxInputBytes: data['maxInputBytes'] as int? ?? 0,
        ),
      );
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
        (!allowReplace &&
            _uuids.entries.any((e) => e.key != id && e.value == uuid))) {
      throw const FormatException('Invalid or duplicate GPU');
    }
    if (!allowReplace && _uuids[id] != null && _uuids[id] != uuid) {
      throw const FormatException('Hardware changed. Reconnect this server.');
    }
    if (!allowReplace) _uuids[id] = uuid;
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
      },
    );
  }

  final PhoneProfile owner;
  late final _vault = SessionVault(owner: owner);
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
          await connect(
            entry['url'],
            entry['token'],
            expected: e.key,
            hardware: entry['gpu'],
          );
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
    final entry = (await _vault.read())[host] as Json;
    final replacing = _servers.containsKey(host);
    if (replacing && (address == null || address.trim().isEmpty)) {
      throw StateError('Disconnect first');
    }
    await _connect(
      address ?? entry['url'],
      entry['token'],
      expected: host,
      hardware: entry['gpu'],
      remember: address != null,
      replaceExisting: replacing,
    );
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
      epoch: _endpoints.values.firstWhere((e) => e.api == api).stream.epoch,
    );
  }

  Future<void> connect(
    String address,
    String token, {
    bool remember = false,
    String? expected,
    String? hardware,
  }) =>
      _connect(
        address,
        token,
        remember: remember,
        expected: expected,
        hardware: hardware,
      );

  Future<void> connectPaired(
    String address,
    String token, {
    required String host,
    required String epoch,
    bool remember = false,
  }) =>
      _connect(
        address,
        token,
        remember: remember || saved.contains(host),
        expected: host,
        expectedEpoch: epoch,
        replaceExisting: _servers.containsKey(host),
      );

  Future<void> _connect(
    String address,
    String token, {
    bool remember = false,
    String? expected,
    String? hardware,
    String? expectedEpoch,
    bool replaceExisting = false,
  }) async {
    if (_disposed) return;
    final SessionApi api;
    try {
      api = SessionApi(address, token.trim());
    } catch (error) {
      if (!_disposed) onDiagnostic?.call(connectionDiagnostic(error));
      rethrow;
    }
    _pending.add(api);
    final staged = <_Endpoint>[];
    final stagedUuids = <String, String>{};
    String? joining;
    try {
      final info =
          await api.handshake(expected).timeout(config.heartbeatTimeout);
      if (_disposed) return;
      final host = info['hostGroupId'] as String;
      final epoch = info['epoch'] as String;
      if (expectedEpoch != null && epoch != expectedEpoch)
        throw const FormatException('Runtime changed');
      final channels = info['channels'] as Json;
      final replacing = replaceExisting && _servers.containsKey(host);
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(host) ||
          (!replacing && _servers.containsKey(host)) ||
          _joining.contains(host) ||
          (expected != null && _forgotten.contains(host)) ||
          _servers.entries.any(
            (e) => e.key != host && e.value.base.origin == api.base.origin,
          )) {
        throw const FormatException('Duplicate host');
      }
      joining = host;
      _joining.add(host);
      if (channels.isEmpty) throw StateError('empty');
      final otherHostUuids = {
        for (final e in _uuids.entries)
          if (!replacing || !e.key.startsWith('$host:')) e.key: e.value,
      };
      for (final entry in channels.entries) {
        final key = entry.key;
        final state = entry.value['state'] as Json;
        final id = '$host:$key';
        if (key != 'llama' &&
            key != 'gemini' &&
            key != 'openrouter' &&
            key != 'ollama') {
          final uuid = state['uuid'];
          if (uuid is! String ||
              uuid.isEmpty ||
              otherHostUuids.values.contains(uuid) ||
              stagedUuids.values.contains(uuid)) {
            throw const FormatException('Invalid or duplicate GPU');
          }
          stagedUuids[id] = uuid;
        }
        final node = _decode(host, key, state, api, allowReplace: replacing);
        final endpoint = _Endpoint(api, key, node);
        staged.add(endpoint);
        _bind(endpoint, epoch, entry.value['id'] as int);
      }
      final gpu = jsonEncode(
        (staged
            .where((e) => !e.node.isModelService)
            .map((e) => '${e.key}:${stagedUuids[e.node.id]}')
            .toList()
          ..sort()),
      );
      if ((expected != null && expected != host) ||
          (hardware != null && hardware != gpu))
        throw const FormatException('Host or GPU changed');
      final scope = _scope(host, api, epoch);
      final lease = _leases[scope];
      if (lease != null && !await _held(api, epoch, lease.ticket)) {
        _leases.remove(scope)?.timer.cancel();
      }
      if (_disposed) return;
      if (remember) {
        await _vault.set(host, {
          'url': api.base.origin,
          'token': token.trim(),
          'gpu': gpu,
        });
        if (_disposed) return;
        _forgotten.remove(host);
        saved.add(host);
      }
      if (replacing) {
        _revision.remove(host);
        _offers.remove(host);
        _noticeStatuses.remove(host);
        _noticeEpochs.remove(host);
        _noticeRevisions.remove(host);
        final previousApi = _servers.remove(host);
        _endpoints.removeWhere((id, e) {
          if (e.api != previousApi) return false;
          e.stream.close();
          _uuids.remove(id);
          return true;
        });
        previousApi?.close();
      }
      _manual.remove(host);
      warning = null;
      _servers[host] = api;
      _uuids.addAll(stagedUuids);
      _noticeEpochs[host] = epoch;
      _observeNotices(host, api, info['notices'], epoch, notify: false);
      for (final e in staged) {
        _endpoints[e.node.id] = e;
        unawaited(e.stream.run());
      }
      changed();
    } catch (error) {
      if (!_disposed) onDiagnostic?.call(connectionDiagnostic(error));
      rethrow;
    } finally {
      _joining.remove(joining);
      _pending.remove(api);
      if (!_servers.containsValue(api)) {
        for (final e in staged) {
          if (!_endpoints.containsKey(e.node.id)) {
            _uuids.remove(e.node.id);
          }
        }
        api.close();
      }
    }
  }

  // Hardware approvals are ephemeral. Never silently extend a Keychain pin.
  final _offers = <String, Map<String, String>>{};
  Map<String, String> offers(String host) =>
      Map.unmodifiable(_offers[host] ?? {});

  final _revision = <String, int>{};
  void _inventory(_Endpoint source, Json cards, int revision) {
    final host = source.snapshot.hostGroupId;
    if (_disposed || _servers[host] != source.api) return;
    // WS and polling responses can arrive out of order between devices.
    if (revision <= (_revision[host] ?? -1)) return;
    _revision[host] = revision;
    final pending = _offers.putIfAbsent(host, () => {});
    final old = pending.length;
    pending.removeWhere((key, uuid) => cards[key] != uuid);
    var dirty = old != pending.length;
    for (final entry in cards.entries) {
      final key = entry.key, uuid = entry.value;
      final id = '$host:$key';
      if (!RegExp(r'^gpu-[0-9]+$').hasMatch(key) ||
          uuid is! String ||
          uuid.isEmpty ||
          _uuids[id] == uuid ||
          pending[key] == uuid) continue;
      pending[key] = uuid;
      final previous = _endpoints[id];
      if (previous != null) previous.lost = true;
      dirty = true;
    }
    if (dirty) changed();
  }

  Future<void> approveGpu(String host, String key, String uuid) async {
    final target = lookup(host);
    if (target == null || _offers[host]?[key] != uuid)
      throw StateError('stale');
    final info = await target.api
        .verifiedInventory(host)
        .timeout(config.heartbeatTimeout);
    final row = info['channels'][key] as Json;
    final state = row['state'] as Json;
    if (_disposed ||
        _servers[host] != target.api ||
        info['epoch'] != target.epoch ||
        info['hostGroupId'] != host ||
        state['uuid'] != uuid ||
        state['status'] == 'offline' ||
        _offers[host]?[key] != uuid) throw StateError('stale');
    final id = '$host:$key';
    final old = _endpoints[id];
    final prior = _uuids.remove(id);
    try {
      final node = _decode(host, key, state, target.api);
      final e = _Endpoint(target.api, key, node);
      _bind(e, target.epoch, row['id'] as int);
      old?.stream.close();
      _endpoints[id] = e;
      _offers[host]!.remove(key);
      unawaited(e.stream.run());
    } catch (_) {
      if (prior != null) {
        _uuids[id] = prior;
      } else {
        _uuids.remove(id);
      }
      rethrow;
    }
    changed();
  }

  void _bind(_Endpoint e, String epoch, int cursor) {
    e.stream = DeviceStream(
      e.api,
      e.key,
      epoch,
      cursor,
      (state, mode) {
        if (_disposed ||
            e.paused ||
            _offers[e.snapshot.hostGroupId]?.containsKey(e.key) == true) return;
        final dirty = e.lost || state != null || mode != e.mode;
        if (state != null)
          e.snapshot = _decode(e.snapshot.hostGroupId, e.key, state, e.api);
        e.lost = false;
        e.mode = mode;
        if (dirty) changed();
      },
      () {
        if (_disposed || e.lost || e.paused) return;
        e.lost = true;
        e.mode = null;
        changed();
      },
      config: config,
      onUnauthorized: () {
        final host = e.snapshot.hostGroupId;
        // A stale stream must never invalidate a freshly connected host.
        if (_disposed || e.paused || _servers[host] != e.api ||
            _endpoints[e.node.id] != e) return;
        warning = 'انتهت صلاحية اتصال $host. أعد الربط لتأكيد هوية السيرفر.';
        onDiagnostic?.call(DiagnosticCode.authRequired);
        // Stop retrying the rejected credential until explicit re-pairing.
        // Other hosts, saved project data and pending task records are untouched.
        disconnect(host);
      },
      onInventory: (cards, revision) => _inventory(e, cards, revision),
      onNotices: (value, epoch) {
        if (_endpoints[e.node.id] == e && !e.paused) {
          _observeNotices(e.snapshot.hostGroupId, e.api, value, epoch);
        }
      },
    );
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

    _revision.remove(host);
    _offers.remove(host);
    _noticeStatuses.remove(host);
    _noticeEpochs.remove(host);
    _noticeRevisions.remove(host);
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
    for (final lease in _leases.values) {
      lease.timer.cancel();
    }
    _leases.clear();
    for (final api in _pending) {
      api.close();
    }
    for (final host in hosts.toList()) {
      disconnect(host);
    }
  }
}
