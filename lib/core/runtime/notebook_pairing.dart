import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'backend_pin.dart';

/// A clipboard-only pairing envelope. It is not authentication: the original
/// signed SessionApi handshake must still succeed before a session is stored.
class PairingVersionMismatch implements Exception {
  const PairingVersionMismatch();
}

const _transientTunnelStatuses = {502, 503, 504, 522, 524, 530};

class NotebookPairing {
  const NotebookPairing._(this.address, this.token);

  final String address;
  final String token;

  static NotebookPairing parse(String? clipboard) {
    final value = clipboard?.trim() ?? '';
    if (value.isEmpty ||
        value.length > 2048 ||
        value.contains(RegExp(r'[\s\\]'))) {
      throw const FormatException('Invalid pairing code');
    }
    final parts = value.split('|');
    if (parts.length == 5 && parts[0] == 'COLABSUPER1') {
      throw const PairingVersionMismatch();
    }
    if (parts.length != 6 || parts[0] != 'COLABSUPER3') {
      throw const FormatException('Invalid pairing code');
    }
    if (parts[1] != '$backendApi' ||
        parts[2] != backendBase ||
        parts[3] != backendSource) {
      throw const PairingVersionMismatch();
    }
    final endpoint = Uri.tryParse(parts[4]);
    if (endpoint == null ||
        endpoint.scheme != 'https' ||
        !endpoint.hasAuthority ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.authority.contains('@') ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        !const {'', '/'}.contains(endpoint.path) ||
        endpoint.port <= 0 ||
        endpoint.port > 65535 ||
        !RegExp(r'^[a-zA-Z0-9_-]{32,256}$').hasMatch(parts[5])) {
      throw const FormatException('Invalid pairing code');
    }
    return NotebookPairing._(endpoint.origin, parts[5]);
  }
}

/// One tap from a notebook produces a short-lived grant, never the server token.
/// Redeem only after the user reviews the displayed HTTPS origin.
class NotebookGrant {
  const NotebookGrant._(this.address, this.host, this.epoch, this.code);
  final String address, host, epoch, code;

  static NotebookGrant parseLink(String raw) {
    if (raw.length > 2048 || raw.contains(RegExp(r'[\s\\]'))) {
      throw const FormatException('Invalid pairing link');
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'colabsuper' ||
        uri.host != 'pair' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        !const {'', '/'}.contains(uri.path) ||
        !uri.hasFragment) {
      throw const FormatException('Invalid pairing link');
    }
    final values = Uri(query: uri.fragment).queryParametersAll;
    const keys = {
      'api',
      'base',
      'source',
      'origin',
      'hostGroupId',
      'epoch',
      'code',
    };
    if (values.keys.toSet().length != keys.length ||
        !values.keys.toSet().containsAll(keys) ||
        values.values.any((v) => v.length != 1)) {
      throw const FormatException('Invalid pairing grant');
    }
    String value(String key) => values[key]!.single;
    if (value('api') != '$backendApi' ||
        value('base') != backendBase ||
        value('source') != backendSource) throw const PairingVersionMismatch();
    final endpoint = Uri.tryParse(value('origin'));
    if (endpoint == null ||
        endpoint.scheme != 'https' ||
        !endpoint.hasAuthority ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.authority.contains('@') ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        !const {'', '/'}.contains(endpoint.path) ||
        endpoint.port <= 0 ||
        endpoint.port > 65535 ||
        value('origin') != endpoint.origin ||
        !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value('hostGroupId')) ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(value('epoch')) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value('code'))) {
      throw const FormatException('Invalid pairing grant');
    }
    return NotebookGrant._(
      endpoint.origin,
      value('hostGroupId'),
      value('epoch'),
      value('code'),
    );
  }

  Future<String> redeem({
    int maxAttempts = 4,
    Duration retryDelay = const Duration(milliseconds: 500),
  }) async {
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 8);
      try {
        final req = await client.postUrl(
          Uri.parse(address).replace(path: '/v1/notebook/pair/redeem'),
        );
        req.followRedirects = false;
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(requestBody)));
        final response = await req.close().timeout(const Duration(seconds: 12));
        if (_transientTunnelStatuses.contains(response.statusCode) &&
            attempt < maxAttempts) {
          await response.drain<void>();
          await Future<void>.delayed(retryDelay * attempt);
          continue;
        }
        if (response.statusCode != 200) {
          throw HttpException('HTTP ${response.statusCode}');
        }
        final bytes = <int>[];
        await (() async {
          await for (final chunk in response) {
            if (bytes.length + chunk.length > 4096) {
              throw const FormatException('Pairing response');
            }
            bytes.addAll(chunk);
          }
        })()
            .timeout(const Duration(seconds: 8));
        final result = jsonDecode(utf8.decode(bytes));
        if (result is! Map ||
            result['api'] != backendApi ||
            result['base'] != backendBase ||
            result['source'] != backendSource ||
            result['origin'] != address ||
            result['hostGroupId'] != host ||
            result['epoch'] != epoch ||
            result['token'] is! String ||
            !RegExp(
              r'^[A-Za-z0-9_-]{32,256}$',
            ).hasMatch(result['token'] as String)) {
          throw const FormatException('Pairing response');
        }
        return result['token'] as String;
      } on SocketException {
        if (attempt >= maxAttempts) rethrow;
        await Future<void>.delayed(retryDelay * attempt);
      } on TimeoutException {
        if (attempt >= maxAttempts) rethrow;
        await Future<void>.delayed(retryDelay * attempt);
      } finally {
        client.close(force: true);
      }
    }
    throw const HttpException('Pairing rejected');
  }

  Map<String, dynamic> get requestBody => {
        'api': backendApi,
        'base': backendBase,
        'source': backendSource,
        'origin': address,
        'hostGroupId': host,
        'epoch': epoch,
        'code': code,
      };
}
