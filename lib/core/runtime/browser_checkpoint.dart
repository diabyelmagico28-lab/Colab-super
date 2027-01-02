import 'dart:math';

/// An opaque identifier, not a URL, account name, login or pairing token.
final _checkpointIdPattern = RegExp(r'^[a-f0-9]{32}$');
bool validBrowserCheckpointId(Object? value) =>
    value is String && _checkpointIdPattern.hasMatch(value);

String newBrowserCheckpointId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}
