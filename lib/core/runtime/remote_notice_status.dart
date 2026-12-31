/// Ephemeral, allow-listed external notification status from an authenticated
/// server. Unknown data never affects chat, hardware inventory or session trust.
typedef RemoteNoticeStatus = ({
  String state,
  String? lastError,
  int revision,
  int delivered,
  int failed,
  int dropped,
});

RemoteNoticeStatus? parseRemoteNoticeStatus(Object? raw) {
  if (raw is! Map) return null;
  final state = raw['state'];
  final error = raw['lastError'];
  const states = {
    'disabled',
    'invalid_config',
    'unavailable',
    'ready',
    'delivered',
    'delivery_failed',
    'queue_full'
  };
  const errors = {
    'invalid_config',
    'unavailable',
    'auth',
    'rate_limited',
    'redirect',
    'remote',
    'network',
    'timeout',
    'queue_full'
  };
  if (state is! String ||
      !states.contains(state) ||
      (error != null && (error is! String || !errors.contains(error)))) {
    return null;
  }
  final revision = raw['revision'],
      delivered = raw['delivered'],
      failed = raw['failed'],
      dropped = raw['dropped'];
  bool bounded(Object? n) => n is int && n >= 0 && n <= 9007199254740991;
  if (![revision, delivered, failed, dropped].every(bounded)) return null;
  final consistent = switch (state) {
    'disabled' || 'ready' => error == null,
    'delivered' => error == null && (delivered as int) > 0,
    'invalid_config' => error == 'invalid_config',
    'unavailable' => error == null || error == 'unavailable',
    'delivery_failed' => const {
          'auth',
          'rate_limited',
          'redirect',
          'remote',
          'network',
          'timeout'
        }.contains(error) &&
        (failed as int) > 0,
    'queue_full' => error == 'queue_full' && (dropped as int) > 0,
    _ => false,
  };
  if (!consistent) return null;
  return (
    state: state,
    lastError: error as String?,
    revision: revision as int,
    delivered: delivered as int,
    failed: failed as int,
    dropped: dropped as int,
  );
}
