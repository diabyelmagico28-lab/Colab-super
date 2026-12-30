/// Strict boundary between the in-chat browser and isolated multi-account GPU browsers.
enum BrowserMode {
  chatBrowser,
  isolatedSession,
}

class BrowserSessionProfile {
  const BrowserSessionProfile({
    required this.id,
    required this.label,
    required this.mode,
    required this.cookiePartitionKey,
    this.linkedNodeIds = const [],
    this.initialUrl = '',
    this.accountHint = '',
  });

  final String id;
  final String label;
  final BrowserMode mode;

  /// Unique storage partition so Account 1 and Account 2 never mix cookies.
  final String cookiePartitionKey;

  /// Bound GPU connection IDs in MultiGpuPool (e.g., both CUDA:0 & CUDA:1 on one server).
  final List<String> linkedNodeIds;
  final String initialUrl;
  final String accountHint;

  bool get isIsolated => mode == BrowserMode.isolatedSession;
}
