import 'package:colab_super/core/runtime/remote_article.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/browser/presentation/browser_agent.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Json payload({int unsettled = 4, int samples = 24}) => {
  'partial': unsettled > 0,
  'reasons': [if (unsettled > 0) 'dom_unsettled'],
  'counts': <String, dynamic>{
    for (final key in LiveReadNotice.limits.keys) key: 0,
    'dom_unsettled': unsettled,
    'dom_samples': samples,
  },
  'vision_notice': '',
};

void main() {
  test('stable DOM is complete; unstable diagnostic is bounded and separate', () {
    final stable = LiveReadNotice.parse(payload(unsettled: 0, samples: 12));
    expect(stable.partial, isFalse);
    expect(stable.warning, isEmpty);
    final unstable = LiveReadNotice.parse(payload());
    expect(unstable.partial, isTrue);
    expect(unstable.counts['dom_samples'], 24);
    expect(unstable.warning, contains('لم يستقر محتوى الصفحة'));
    expect(unstable.warning, contains('عينات: 24'));
  });

  test('reject invalid, incomplete and concealed settling diagnostics', () {
    for (final entry in <MapEntry<String, dynamic>>[
      const MapEntry('dom_unsettled', 5),
      const MapEntry('dom_samples', 25),
      const MapEntry('dom_unsettled', true),
      const MapEntry('dom_samples', 'synthetic private URL'),
    ]) {
      final article = payload();
      (article['counts'] as Json)[entry.key] = entry.value;
      expect(() => LiveReadNotice.parse(article), throwsFormatException);
    }
    final missing = payload();
    (missing['counts'] as Json).remove('dom_samples');
    expect(() => LiveReadNotice.parse(missing), throwsFormatException);
    final concealed = payload()..addAll({'partial': false, 'reasons': []});
    expect(() => LiveReadNotice.parse(concealed), throwsFormatException);
  });

  testWidgets('unstable DOM warning shows no path or query', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: LiveBrowserWarning(
      'https://public.example/private?query=synthetic-sensitive',
      LiveReadNotice.parse(payload()),
    ))));
    expect(find.textContaining('لم يستقر محتوى الصفحة'), findsOneWidget);
    expect(find.textContaining('عينات: 24'), findsOneWidget);
    expect(find.text('public.example'), findsOneWidget);
    expect(find.textContaining('synthetic-sensitive'), findsNothing);
    expect(find.textContaining('/private'), findsNothing);
  });
}
