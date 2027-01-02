import 'dart:async';

import 'notebook_pairing.dart';

/// An in-memory grant, bound to one explicitly selected phone workspace.
/// The generation prevents a delayed callback from surviving a profile switch.
class ProfilePairingRequest<T> {
  const ProfilePairingRequest(
    this.grant,
    this.owner,
    this.generation,
    this.deadline,
  );
  final NotebookGrant grant;
  final T? owner;
  final int generation;
  final DateTime deadline;
}

/// The root of the phone profile tree is the only recipient of OS app links.
/// No secrets are persisted or exchanged here.
class ProfilePairingInbox<T> {
  ProfilePairingInbox({required this.fingerprint, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final String Function(String) fingerprint;
  final DateTime Function() _now;
  final _changes = StreamController<void>.broadcast(sync: true);
  Stream<void> get changes => _changes.stream;

  final _seen = <String, DateTime>{};
  ProfilePairingRequest<T>? _pending;
  Timer? _expiry;
  T? _owner;
  int _generation = 0;
  bool _closing = false;
  String? _error;

  bool get hasUnboundGrant =>
      _pending?.owner == null &&
      _pending != null &&
      _pending!.deadline.isAfter(_now());

  String? takeError(T owner) {
    if (_owner != owner || _closing) return null;
    final error = _error;
    _error = null;
    return error;
  }

  void _discard() {
    _pending = null;
    _expiry?.cancel();
    _expiry = null;
  }

  bool offer(String raw) {
    if (!raw.toLowerCase().startsWith('colabsuper:')) return false;
    try {
      final grant = NotebookGrant.parseLink(raw);
      final now = _now();
      _seen.removeWhere((_, deadline) => !deadline.isAfter(now));
      final hash = fingerprint(grant.code);
      // Do not evict live replay records to make room for an arbitrary link.
      if (_seen.containsKey(hash)) return true;
      if (_seen.length >= 64) {
        if (_closing) return true;
        _error = 'طلبات ربط كثيرة. انتظر انتهاء صلاحيتها ثم جدّد الرمز.';
        _changes.add(null);
        return true;
      }
      final deadline = now.add(const Duration(seconds: 300));
      _seen[hash] = deadline;
      // Consume and remember links arriving during a switch, but never queue
      // them for the next profile (including a delayed duplicate callback).
      if (_closing) return true;
      _discard();
      _error = null;
      _pending = ProfilePairingRequest(grant, _owner, _generation, deadline);
      _expiry = Timer(const Duration(seconds: 300), () {
        _discard();
        _changes.add(null);
      });
      _changes.add(null);
    } catch (_) {
      if (_closing) return true;
      _error = 'رابط ربط غير صالح أو غير مطابق للنسخة.';
      _changes.add(null);
    }
    return true;
  }

  /// Called only when a user taps a profile in the chooser.
  void select(T owner) {
    if (_owner == owner && !_closing) return;
    final candidate = _pending;
    _generation++;
    _owner = owner;
    _closing = false;
    if (candidate != null &&
        candidate.owner == null &&
        candidate.deadline.isAfter(_now())) {
      _pending = ProfilePairingRequest(
        candidate.grant,
        owner,
        _generation,
        candidate.deadline,
      );
    } else {
      _discard();
    }
  }

  /// Invalidate both queued and in-flight UI confirmations before saving
  /// or unmounting the old workspace.
  void beginLeave() {
    _closing = true;
    _generation++;
    _discard();
    _error = null;
    _changes.add(null);
  }

  void finishLeave(T? retainedOwner) {
    _error = null;
    _owner = retainedOwner;
    _closing = false;
  }

  bool isCurrent(ProfilePairingRequest<T> request, T owner) =>
      !_closing &&
      _owner == owner &&
      request.owner == owner &&
      request.generation == _generation &&
      request.deadline.isAfter(_now());

  ProfilePairingRequest<T>? take(T owner) {
    final request = _pending;
    if (request == null || !isCurrent(request, owner)) return null;
    _discard();
    return request;
  }

  void dispose() {
    _discard();
    _seen.clear();
    _changes.close();
  }
}
