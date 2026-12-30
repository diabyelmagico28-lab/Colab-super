import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'live_chat_test.dart' show connect, waitFor;

void main() {
  test('retain checkpoint while offline at deadline', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final marker = File('${dir.path}/offline')..createSync();
    final c = await connect(offlineMarker: marker.path);
    void Function()? expire;
    await runZoned(() async {
      expect(c.chat.send('offline'), isNull);
      await waitFor(() => expire != null, 'timer started');
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      final id = c.chat.data.pending.values.single['key'];
      expect(c.chat.running, isTrue);
      expire!();
      await waitFor(() => !c.chat.running, 'deadline');
      final first = expire;
      await waitFor(
          () => c.chat.running && first != expire, 'second deadline armed');
      expire!();
      await waitFor(() => !c.chat.running, 'second deadline');
      expect(c.chat.note, contains('تعذّرت'));
      marker.deleteSync();
      final endpoint = c.sessions.lookup('lab')!;
      final result = await endpoint.api.request('$id/events',
          query: {'epoch': endpoint.epoch, 'lastEventId': '0'});
      expect(result['events'].last['state']['status'], 'done');
      expect(c.chat.unresolved, id);
      expect(c.chat.retry(), isNotNull);
      await waitFor(() => c.chat.data.pending.isEmpty, 'automatic resume');
      expect(c.chat.note, isNull);
      expect(c.homeMessages, hasLength(2));
      expect(c.homeMessages.last.id, id);
      expect(c.homeMessages.last.text, 'البداية offline #1 history=0');
    }, zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
      if (duration == const Duration(minutes: 4))
        expire = () => zone.run(callback);
      return parent.createTimer(zone, duration, callback);
    }));
  });
}
