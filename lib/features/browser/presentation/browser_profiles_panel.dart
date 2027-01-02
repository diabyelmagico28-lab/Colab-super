import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';

import '../../../core/state/workspace_coordinator.dart';
import '../../../core/models/browser_profile.dart';
import '../../sessions/presentation/server_controls.dart';
import 'browser_tabs.dart';
import '../../../core/widgets/info_banner_card.dart';

/// Isolated UI panel distinguishing Chat Browser from multi-account GPU Session Browsers.
class BrowserProfilesPanel extends StatefulWidget {
  const BrowserProfilesPanel({
    super.key,
    required this.coordinator,
    required this.showIsolated,
    required this.cardBg,
    required this.border,
    required this.primaryText,
    required this.secondaryText,
  });

  final WorkspaceCoordinator coordinator;
  final bool showIsolated;
  final Color cardBg;
  final Color border;
  final Color primaryText;
  final Color secondaryText;

  @override
  State<BrowserProfilesPanel> createState() => _PanelState();
}

class _PanelState extends State<BrowserProfilesPanel> {
  bool get android => Platform.isAndroid;
  bool busy = false;
  String? notice;
  WorkspaceCoordinator get c => widget.coordinator;
  List<BrowserSessionProfile> get profiles => c.browserProfiles
      .where((p) => p.isIsolated == widget.showIsolated)
      .toList();
  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await task();
    } on TimeoutException {
      if (mounted)
        notice =
            'انتهت المهلة. تحقق من حالة الملف وأعد اختيار الكروت بعد التأكد من الحساب.';
    } catch (_) {
      if (mounted)
        notice = android
            ? 'تعذّر فتح المتصفح الخارجي.'
            : 'تعذّر تنفيذ العملية. العزل الداخلي يتطلب iOS 17 أو أحدث. راجع الاتصال أو استخدم Safari داخل التطبيق.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openSafari(String site) async {
    final yes = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
                title: Text(
                    android ? 'متصفح Android الخارجي' : 'Safari داخل التطبيق'),
                scrollable: true,
                content: Text(android
                    ? 'المتصفح الخارجي غير معزول. تأكد من الحساب ثم ارجع للتطبيق واربط السيرفر بالرابط والرمز.'
                    : 'جلسة Safari قد تكون مشتركة بين الحسابات داخل التطبيق. تأكد من الحساب، فقد تحتاج لتسجيل الدخول هنا حتى لو دخلت في Safari الخارجي. تسجيل الدخول لن ينتقل إلى التبويب المعزول.\n\n'
                        '${site == 'chat' ? '' : 'شغّل الدفتر هنا وخذ الرابط والرمز قبل الإغلاق. '}'
                        'زر Done يغلق الصفحة ولا يصغّرها. إعادة الفتح تبدأ من صفحة الموقع.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(d, false),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () => Navigator.pop(d, true),
                      child: Text(
                          android ? 'متابعة في المتصفح' : 'متابعة في Safari'))
                ]));
    if (mounted && yes == true) await BrowserBridge.call('safari', site);
  }

  Future<void> clear(BrowserSessionProfile p) async {
    if (c.browserDeck.has(p.id)) {
      notice =
          'أغلق تبويبات هذا الحساب فقط قبل مسح مخزنه، بما فيها التبويبات المصغّرة.';
      return;
    }
    final yes = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
                title: Text('مسح ${p.label}؟'),
                content: const Text(
                    'سيُحذف تسجيل الدخول وبيانات مواقع هذا الملف فقط ويفصل ارتباط الكروت به. لن تُمسح الحسابات الأخرى أو بيانات Safari، وستستمر مهام السيرفر.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(d, false),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () => Navigator.pop(d, true),
                      child: const Text('مسح'))
                ]));
    if (yes != true || !mounted) return;
    await c.clearProfile(
        p.id, () => BrowserBridge.call('clear', c.owner.key(p.id)));
    if (!mounted) return;
    notice = 'تأكدنا من عدم وجود مخزن هذا الملف. لم نطلب مسح أي ملف آخر.';
  }

  Future<void> choose(BrowserSessionProfile p) async {
    final devices = c.sessions.nodes
        .where((n) => !n.isModelService && n.isReachable)
        .toList();
    final pins = {for (final n in devices) n.id: c.sessions.roleKey(n)};
    final picked = <String>{};
    if (devices.isEmpty) {
      notice = 'اربط سيرفرًا بكارت متاح أولًا.';
      return;
    }
    final yes = await showDialog<bool>(
        context: context,
        builder: (d) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                    title: Text('اختيار كروت ${p.label}'),
                    scrollable: true,
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text(
                          'اختر كروت مضيف واحد. تأكد من تطابق الحساب والدفتر قبل الربط.'),
                      for (final n in devices)
                        CheckboxListTile(
                            title: Text(n.label),
                            subtitle: Text(n.gpuName),
                            value: picked.contains(pins[n.id]),
                            onChanged: (v) => update(() {
                                  final pin = pins[n.id]!;
                                  if (v == true) {
                                    picked.removeWhere((k) =>
                                        !k.startsWith('${n.hostGroupId}:'));
                                    picked.add(pin);
                                  } else {
                                    picked.remove(pin);
                                  }
                                }))
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(d, false),
                          child: const Text('رجوع')),
                      FilledButton(
                          onPressed: picked.isEmpty
                              ? null
                              : () => Navigator.pop(d, true),
                          child: const Text('ربط'))
                    ])));
    if (yes == true && mounted && !c.setBrowserDevices(p.id, picked)) {
      notice = 'تغيّرت هوية الكارت أو المضيف مرتبط بجلسة أخرى. راجع الربط.';
    }
  }

  Future<void> openPage(BrowserSessionProfile p, String initialUrl) async {
    await BrowserBridge.call('available', c.owner.key(p.id));
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (p.isIsolated) {
      final deck = c.browserDeck;
      if (!deck.add(p, initialUrl)) {
        notice = 'حد التبويبات ستة. استعد المتصفح وأغلق تبويبًا أولًا.';
        return;
      }
      Navigator.of(context).popUntil((route) => route.isFirst);
      return;
    }
    if (!c.chatDeck.add(p, initialUrl)) {
      notice = 'أغلق أحد تبويبات الشات أولًا.';
      return;
    }
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Widget card(BrowserSessionProfile p) {
    final links = c.browserDevices(p.id);
    final matched = c.sessions.nodes
        .where(
            (n) => !n.isModelService && links.contains(c.sessions.roleKey(n)))
        .toList();
    final host = links.isEmpty ? null : links.first.split(':').first;
    return Card(
        color: widget.cardBg,
        child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(p.label.split(' · ').first,
                      style: TextStyle(
                          color: widget.primaryText,
                          fontWeight: FontWeight.bold)),
                  if (p.isIsolated) ...[
                    if (host == null)
                      const Text('لا يوجد ربط فعلي')
                    else if (matched.length != links.length)
                      Text('$host · مفصول أو تغيّرت هوية الجهاز')
                    else
                      for (final n in matched)
                        Text(
                            '${n.label} · ${!n.isReachable ? 'مفصول' : n.isIdleReady ? 'جاهز' : 'مشغول'}'),
                  ],
                  Wrap(spacing: 8, children: [
                    if (p.isIsolated)
                      for (final site in const {
                        'Colab': 'https://colab.research.google.com/',
                        'Kaggle': 'https://www.kaggle.com/code'
                      }.entries)
                        FilledButton(
                            onPressed: busy
                                ? null
                                : () => run(() => openPage(p, site.value)),
                            child: Text('فتح ${site.key} هنا'))
                    else
                      FilledButton.icon(
                          icon: const Icon(Icons.public),
                          label: const Text('فتح المتصفح'),
                          onPressed: busy
                              ? null
                              : () => run(() => openPage(p, p.initialUrl))),
                    if (p.isIsolated) ...[
                      TextButton(
                          onPressed: busy ? null : () => run(() => choose(p)),
                          child: const Text('اختيار الكروت')),
                      if (host != null) ...[
                        TextButton(
                            onPressed: busy
                                ? null
                                : () => c.setBrowserDevices(p.id, {}),
                            child: const Text('فك الربط')),
                        if (c.sessions.lookup(host) == null &&
                            c.sessions.saved.contains(host))
                          TextButton(
                              onPressed: busy
                                  ? null
                                  : () => run(() async {
                                        await c.sessions.relink(host);
                                        if (mounted &&
                                            !c.sessions.nodes
                                                .map(c.sessions.roleKey)
                                                .toSet()
                                                .containsAll(links)) {
                                          notice =
                                              'الهوية مختلفة. لم نربط هذا الحساب بالكروت.';
                                        }
                                      }),
                              child: const Text('إعادة الاتصال')),
                      ]
                    ],
                    TextButton(
                        onPressed: busy ? null : () => run(() => clear(p)),
                        child: const Text('مسح بيانات المتصفح')),
                  ]),
                ])));
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InfoBannerCard(
            text: android
                ? 'التصفح المعزول غير متاح على Android في هذه النسخة. استخدم المتصفح الخارجي ثم اربط السيرفر؛ لا يشارك التطبيق بيانات المتصفح.'
                : widget.showIsolated
                    ? 'افتح Colab أو Kaggle في تبويب الحساب داخل التطبيق. لكل ملف مخزن دائم مستقل على iOS 17+. لو تعذّر دخول Google، شغّل الدفتر في Safari داخل التطبيق ثم اربط السيرفر بالرابط والرمز. Safari خارج عزل الحسابات، فتأكد من الحساب قبل التشغيل.'
                    : 'متصفح الشات له مخزن دائم مستقل على iOS 17+. الرجوع يصغّر التبويبات. Safari داخل التطبيق خارج العزل.',
            cardBg: widget.cardBg,
            border: widget.border,
            textColor: widget.secondaryText),
        if (widget.showIsolated)
          OutlinedButton(
              onPressed: busy
                  ? null
                  : () => run(
                      () => ServerControls.connectDialog(context, c.sessions)),
              child: const Text('ربط سيرفر بالرابط والرمز')),
        if (notice != null) Text(notice!),
        if (widget.showIsolated && c.browserDeck.checkpointWarning != null)
          Text(c.browserDeck.checkpointWarning!),
        if (c.storageError.value != null) Text(c.storageError.value!),
        if (!android)
          for (final p in profiles) card(p),
        Wrap(children: [
          for (final site
              in widget.showIsolated ? ['colab', 'kaggle'] : ['chat'])
            TextButton(
                onPressed: busy ? null : () => run(() => openSafari(site)),
                child: Text(android
                    ? 'متصفح خارجي · $site'
                    : 'Safari داخل التطبيق · $site'))
        ]),
      ]);
}
