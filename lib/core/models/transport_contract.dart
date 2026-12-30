/// Resilient transport contract avoiding fragile SSE streams over temporary tunnels.
enum TransportMode {
  webSocket,
  resumablePolling,
}

/// Event cursor allowing exact resume after short Wi-Fi/cellular drops.
class StreamCursor {
  const StreamCursor({
    required this.jobId,
    this.lastEventId = 0,
    this.activeMode = TransportMode.webSocket,
  });

  final String jobId;
  final int lastEventId;
  final TransportMode activeMode;

  StreamCursor advance(int nextEventId, {TransportMode? mode}) {
    final safeId = nextEventId > lastEventId ? nextEventId : lastEventId;
    return StreamCursor(
      jobId: jobId,
      lastEventId: safeId,
      activeMode: mode ?? activeMode,
    );
  }
}

class ResilientTransportConfig {
  const ResilientTransportConfig({
    this.primaryMode = TransportMode.webSocket,
    this.fallbackMode = TransportMode.resumablePolling,
    this.pollInterval = const Duration(seconds: 2),
    this.heartbeatTimeout = const Duration(seconds: 12),
    this.maxReconnectAttempts = 6,
  });

  final TransportMode primaryMode;
  final TransportMode fallbackMode;
  final Duration pollInterval;
  final Duration heartbeatTimeout;
  final int maxReconnectAttempts;
}
