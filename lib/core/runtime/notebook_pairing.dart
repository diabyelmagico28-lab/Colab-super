import 'backend_pin.dart';

/// A clipboard-only pairing envelope. It is not authentication: the original
/// signed SessionApi handshake must still succeed before a session is stored.
class PairingVersionMismatch implements Exception {
  const PairingVersionMismatch();
}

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
    if (parts.length != 5 || parts[0] != 'COLABSUPER1') {
      throw const FormatException('Invalid pairing code');
    }
    if (parts[1] != backendBase || parts[2] != backendSource) {
      throw const PairingVersionMismatch();
    }
    final endpoint = Uri.tryParse(parts[3]);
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
        !RegExp(r'^[a-zA-Z0-9_-]{32,256}$').hasMatch(parts[4])) {
      throw const FormatException('Invalid pairing code');
    }
    return NotebookPairing._(endpoint.origin, parts[4]);
  }
}
