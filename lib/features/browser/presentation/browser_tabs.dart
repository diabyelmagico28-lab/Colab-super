import '../../../core/storage/phone_profile.dart';
import 'dart:async';
import 'dart:io';
import 'browser_agent.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/models/browser_profile.dart';

import '../../../core/state/workspace_coordinator.dart';
import '../../../core/runtime/browser_session.dart';
export '../../../core/runtime/browser_session.dart';

class BrowserHost extends StatefulWidget {
  const BrowserHost(
      {super.key, required this.coordinator, required this.child});
  final WorkspaceCoordinator coordinator;
  final Widget child;
  @override
  State<BrowserHost> createState() => _BrowserHostState();
}

class _BrowserHostState extends State<BrowserHost> with WidgetsBindingObserver {
  BrowserDeck get chat => widget.coordinator.chatDeck;
  BrowserDeck get isolated => widget.coordinator.browserDeck;
  BrowserDeck get deck => chat.visible ? chat : isolated;
  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    if (!Platform.isAndroid) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    chat.pressure();
    isolated.pressure();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      chat.resume();
      isolated.resume();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // This is normal state preservation, not an iOS background keepalive.
      isolated.checkpoint();
    }
  }

  void minimize() {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.coordinator.setTab(0);
    deck.minimize();
  }

  Future<void> restore(BrowserDeck deck) async {
    final target = deck.current;
    if (!target.resident) {
      try {
        await BrowserBridge.call(
            'available', widget.coordinator.owner.key(target.profile.id));
      } catch (_) {
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('تعذر فتح المخزن المعزول. تحقق من إصدار iOS.')));
        return;
      }
    }
    if (mounted &&
        deck.tabs.contains(target) &&
        ModalRoute.of(context)?.isCurrent == true) {
      deck.select(deck.tabs.indexOf(target));
    }
  }

  @override
  Widget build(BuildContext context) => Platform.isAndroid
      ? widget.child
      : ListenableBuilder(
          listenable: Listenable.merge([chat, isolated]),
          builder: (context, _) => PopScope(
              canPop: !deck.visible,
              onPopInvokedWithResult: (didPop, result) {
                if (!didPop && deck.visible) minimize();
              },
              child: Stack(fit: StackFit.expand, children: [
                Offstage(
                    offstage: deck.visible,
                    child: TickerMode(
                        enabled: !deck.visible, child: widget.child)),
                for (final deck in [isolated, chat])
                  if (deck.tabs.isNotEmpty)
                    Offstage(
                        key: ObjectKey(deck),
                        offstage: !deck.visible,
                        child: ExcludeFocus(
                            excluding: !deck.visible,
                            child: TickerMode(
                                enabled: deck.visible,
                                child: BrowserTabs(
                                    deck.profiles
                                        .where((p) =>
                                            p.isIsolated != deck.chatOnly)
                                        .toList(),
                                    deck.current.profile,
                                    deck.current.url,
                                    deck: deck,
                                    coordinator: widget.coordinator,
                                    minimize: minimize)))),
                if (!deck.visible)
                  for (final deck in [isolated, chat])
                    if (deck.tabs.isNotEmpty)
                      PositionedDirectional(
                          end: 12,
                          top: MediaQuery.paddingOf(context).top +
                              (deck.chatOnly ? 116 : 60),
                          child: Material(
                              elevation: 3,
                              shape: const CircleBorder(),
                              child: IconButton(
                                  tooltip: deck.chatOnly
                                      ? 'استعادة متصفح الشات'
                                      : 'استعادة المتصفح',
                                  onPressed: () => restore(deck),
                                  icon: Badge.count(
                                      count: deck.tabs.length,
                                      child: const Icon(Icons.web_asset))))),
              ])));
}

class BrowserTabs extends StatefulWidget {
  const BrowserTabs(this.profiles, this.initial, this.initialUrl,
      {super.key, this.deck, this.minimize, this.coordinator});
  final WorkspaceCoordinator? coordinator;
  final List<BrowserSessionProfile> profiles;
  final BrowserSessionProfile initial;
  final String initialUrl;
  final BrowserDeck? deck;
  final VoidCallback? minimize;
  @override
  State<BrowserTabs> createState() => _BrowserTabsState();
}

class _BrowserTabsState extends State<BrowserTabs> {
  late final tabs =
      widget.deck?.tabs ?? [BrowserTab(widget.initial, widget.initialUrl)];
  int _index = 0;
  int get index => widget.deck?.index ?? _index;
  void select(int i) {
    if (widget.deck != null) {
      widget.deck!.select(i);
    } else {
      setState(() => _index = i);
    }
  }

  BrowserTab get tab => tabs[index];
  @override
  void dispose() {
    if (widget.deck == null)
      for (final t in tabs) {
        t.dispose();
      }
    super.dispose();
  }

  void close() {
    if (widget.deck != null) {
      widget.deck!.close();
      return;
    }
    if (tabs.length == 1) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      tabs.removeAt(index).dispose();
      if (index >= tabs.length) _index = tabs.length - 1;
    });
  }

  Future<void> launchSite(String name) async {
    await tab.command('load', BrowserDeck.sites[name]!);
    if (mounted) widget.deck?.checkpoint();
  }

  Future<void> address() async {
    final target = tab;
    var input = '';
    final key = GlobalKey<FormState>();
    final result = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('فتح رابط HTTPS أو دفتر تشغيل'),
                content: Form(
                    key: key,
                    child: TextFormField(
                        autofocus: true,
                        keyboardType: TextInputType.url,
                        enableSuggestions: false,
                        autocorrect: false,
                        textDirection: TextDirection.ltr,
                        onChanged: (v) => input = v.trim(),
                        validator: (_) => BrowserBridge.valid(input)
                            ? null
                            : 'أدخل رابط HTTPS صالحًا بدون بيانات دخول')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('رجوع')),
                  FilledButton(
                      onPressed: () {
                        if (key.currentState!.validate())
                          Navigator.pop(c, input);
                      },
                      child: const Text('فتح'))
                ]));
    if (mounted && result != null && !target.closed) {
      await target.command('load', result);
      if (mounted) widget.deck?.checkpoint();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(
          leading: widget.minimize == null
              ? null
              : IconButton(
                  tooltip: 'تصغير',
                  onPressed: widget.minimize,
                  icon: const Icon(Icons.keyboard_arrow_down)),
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tab.profile.label.split(' · ').first),
            Text(
                widget.deck == null
                    ? 'الرجوع يغلق كل التبويبات'
                    : 'الرجوع يصغّر المتصفح',
                style: Theme.of(context).textTheme.bodySmall)
          ]),
          actions: [
            if (!tab.profile.isIsolated && widget.coordinator != null)
              IconButton(
                  tooltip: 'تصفح مع Super',
                  icon: const Icon(Icons.auto_awesome_outlined),
                  onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => BrowserAgent(widget.coordinator!, tab))),
            PopupMenuButton<BrowserSessionProfile>(
                tooltip: 'تبويب جديد',
                icon: const Icon(Icons.add),
                enabled: tabs.length < 6,
                onSelected: (p) {
                  if (widget.deck != null) {
                    widget.deck!.add(p, p.initialUrl);
                    return;
                  }
                  setState(() {
                    tabs.add(BrowserTab(p, p.initialUrl));
                    _index = tabs.length - 1;
                  });
                },
                itemBuilder: (_) => [
                      for (final p in widget.profiles)
                        PopupMenuItem(value: p, child: Text(p.label))
                    ]),
            IconButton(
                onPressed: close,
                tooltip: 'إغلاق التبويب',
                icon: const Icon(Icons.close))
          ]),
      body: SafeArea(
          child: Column(children: [
        SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (var i = 0; i < tabs.length; i++)
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                        label: Text(
                            '${i + 1} · ${tabs[i].profile.label.split(' · ').first}'),
                        selected: index == i,
                        onSelected: (_) => select(i)))
            ])),
        ListenableBuilder(
            listenable: tab,
            builder: (context, _) => Column(children: [
                  Row(children: [
                    IconButton(
                        tooltip: 'السابق',
                        onPressed: tab.back ? () => tab.command('back') : null,
                        icon: const Icon(Icons.arrow_back)),
                    IconButton(
                        tooltip: 'التالي',
                        onPressed:
                            tab.forward ? () => tab.command('forward') : null,
                        icon: const Icon(Icons.arrow_forward)),
                    Expanded(
                        child: TextButton(
                            onPressed: address,
                            child: Text(
                                tab.host.isEmpty
                                    ? 'فتح رابط أو دفتر'
                                    : tab.host,
                                textDirection: TextDirection.ltr,
                                overflow: TextOverflow.ellipsis))),
                    IconButton(
                        tooltip: 'تحديث',
                        onPressed: () => tab.command('reload'),
                        icon: const Icon(Icons.refresh)),
                    if (tab.status == 'loading')
                      IconButton(
                          tooltip: 'إيقاف',
                          onPressed: () => tab.command('stop'),
                          icon: const Icon(Icons.stop)),
                  ]),
                  Text(BrowserTab.labels[tab.status]!),
                  if (tab.checkpointFailed)
                    const Text('تعذّر حفظ رابط الدفتر للاستعادة الآمنة.'),
                ])),
        if (tab.profile.isIsolated)
          const Text(
              'نستعيد رابط الدفتر المحفوظ عند ضغط الذاكرة أو إنهاء التطبيق. قد يفصل مزود الخدمة جلسة التشغيل أو تُفقد تغييرات غير محفوظة.',
              textAlign: TextAlign.center),
        if (tab.profile.isIsolated)
          Wrap(children: [
            TextButton(
                onPressed: () => launchSite('colab'),
                child: const Text('Colab')),
            TextButton(
                onPressed: () => launchSite('kaggle'),
                child: const Text('Kaggle')),
            TextButton(onPressed: address, child: const Text('رابط دفتر')),
          ]),
        Expanded(
            child: IndexedStack(index: index, children: [
          for (final t in tabs)
            if (!t.resident)
              SizedBox.shrink(key: ObjectKey(t))
            else
              UiKitView(
                  key: ValueKey((t, t.generation)),
                  viewType: 'colab_super/page',
                  creationParams: t.pageArguments(ProfileScope.read(context)),
                  creationParamsCodec: const StandardMessageCodec(),
                  onPlatformViewCreated: t.attachCurrent)
        ])),
      ])));
}
