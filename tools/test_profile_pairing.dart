// Dependency-free regression checks: dart tools/test_profile_pairing.dart
// Also registered in the normal Flutter suite by profile_pairing_link_test.dart.
import 'dart:convert';
import 'dart:io';
import '../lib/core/runtime/backend_pin.dart';
import '../lib/core/runtime/profile_pairing.dart';

String fixture({String? code, String? source}) =>
    'colabsuper://pair#${Uri(queryParameters: {
          'api': '$backendApi',
          'base': backendBase,
          'source': source ?? backendSource,
          'origin': 'https://trusted.fixture.invalid',
          'hostGroupId': 'fixture',
          'epoch': 'a' * 32,
          'code': code ?? 'b' * 64,
        }).query}';

void check(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

void withInbox(void Function(ProfilePairingInbox<int>, void Function()) run) {
  var now = DateTime.utc(2027, 1, 2);
  // Only synthetic codes: base64 is a deterministic test fingerprint, not a
  // production security hash. ProfileHome uses SHA-256.
  final inbox = ProfilePairingInbox<int>(
    fingerprint: (code) => base64.encode(utf8.encode(code)),
    now: () => now,
  );
  try {
    run(inbox, () => now = now.add(const Duration(seconds: 301)));
  } finally {
    inbox.dispose();
  }
}

final profileCases = <String, void Function()>{
  'warm grant is claimed once by the active owner': () => withInbox((i, _) {
        i.select(2);
        check(i.offer(fixture()), 'valid link not handled');
        check(i.take(1) == null, 'wrong profile received grant');
        final request = i.take(2);
        check(request != null && i.isCurrent(request, 2),
            'owner did not receive grant');
        check(i.take(2) == null, 'grant claimed twice');
        i.offer(fixture());
        check(i.take(2) == null, 'replayed grant received');
      }),
  'cold grant waits for a selected owner': () => withInbox((i, _) {
        i.offer(fixture());
        check(i.hasUnboundGrant, 'cold grant not queued');
        check(i.take(1) == null, 'grant assigned to default profile');
        i.select(3);
        check(!i.hasUnboundGrant, 'grant not bound');
        check(i.take(2) == null, 'other profile received cold grant');
        check(i.take(3)?.owner == 3, 'selected profile missing grant');
      }),
  'rapid duplicate selection does not discard the cold grant': () =>
      withInbox((i, _) {
        i.offer(fixture());
        i.select(2);
        i.select(2);
        check(i.take(2)?.owner == 2, 'duplicate selection lost cold grant');
      }),
  'switch invalidates a claimed request and its replay': () =>
      withInbox((i, _) {
        i.select(1);
        i.offer(fixture());
        final request = i.take(1)!;
        i.beginLeave();
        check(!i.isCurrent(request, 1), 'old request survived leave');
        i.finishLeave(null);
        i.select(2);
        i.offer(fixture());
        check(i.take(2) == null, 'same code crossed profiles');
        check(!i.isCurrent(request, 2), 'wrong owner accepted old request');
      }),
  'switch invalidates even an unclaimed request': () => withInbox((i, _) {
        i.select(1);
        i.offer(fixture());
        i.beginLeave();
        i.finishLeave(null);
        i.select(2);
        check(i.take(2) == null, 'queued grant crossed profiles');
        i.offer(fixture(code: 'c' * 64));
        check(i.take(2)?.owner == 2, 'fresh grant rejected');
      }),
  'link during leaving is not queued for a different user': () =>
      withInbox((i, _) {
        i.select(1);
        i.beginLeave();
        check(i.offer(fixture()), 'closing route not consumed');
        i.finishLeave(null);
        i.select(2);
        check(i.take(2) == null, 'closing link survived');
        i.offer(fixture());
        check(i.take(2) == null, 'closing link replay crossed profiles');
      }),
  'expired grants are neither assignable nor redeemable': () =>
      withInbox((i, expire) {
        i.offer(fixture());
        expire();
        i.select(1);
        check(i.take(1) == null, 'expired cold grant survived');
        i.offer(fixture(code: 'c' * 64));
        final request = i.take(1)!;
        expire();
        check(!i.isCurrent(request, 1), 'expired review can redeem');
      }),
  'failed workspace leave still invalidates old confirmation': () =>
      withInbox((i, _) {
        i.select(1);
        i.offer(fixture());
        final request = i.take(1)!;
        i.beginLeave();
        i.finishLeave(1);
        check(!i.isCurrent(request, 1), 'failed leave revived request');
        i.offer(fixture(code: 'c' * 64));
        check(
            i.take(1) != null, 'fresh request not accepted after failed leave');
      }),
  'invalid and wrong-version links do not create a grant': () =>
      withInbox((i, _) {
        i.select(1);
        check(
            !i.offer('https://example.invalid'), 'ordinary web link consumed');
        check(i.offer('colabsuper://pair#invalid'),
            'invalid app link not consumed');
        check(i.takeError(1) != null && i.take(1) == null,
            'invalid grant accepted');
        i.offer(fixture(source: '0' * 64));
        check(
            i.takeError(1) != null && i.take(1) == null, 'wrong pin accepted');
      }),
  'latest fresh pending grant replaces the older unclaimed grant': () =>
      withInbox((i, _) {
        i.select(1);
        i.offer(fixture());
        i.offer(fixture(code: 'c' * 64));
        final current = i.take(1);
        check(
            current?.grant.code == 'c' * 64, 'previous pending grant returned');
        i.offer(fixture());
        check(i.take(1) == null, 'replaced grant replayed');
      }),
};

void main() {
  for (final entry in profileCases.entries) {
    entry.value();
    stdout.writeln('PASS: ${entry.key}');
  }
  stdout.writeln('${profileCases.length} profile pairing checks passed');
}
