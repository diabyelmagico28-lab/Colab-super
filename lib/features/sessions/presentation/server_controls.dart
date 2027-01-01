import '../../../core/runtime/session_transport.dart';
import '../../../core/runtime/browser_session.dart';
import '../../../core/runtime/notebook_pairing.dart';
import 'model_manager.dart';
import 'kaggle_jobs_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/models/runtime_connection.dart';
import '../../../core/models/transport_contract.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/widgets/arabic_menu.dart';

class ServerControls extends StatelessWidget {
  const ServerControls(this.sessions, {super.key});
  final RuntimeSessions sessions;

  static Future<void> connectDialog(
          BuildContext context, RuntimeSessions sessions) =>
      showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _ConnectDialog(sessions));

  Future<void> _relink(BuildContext context, String host, bool edit) async {
    String? address;
    if (edit) {
      var value = '';
      address = await showDialog<String>(
          context: context,
          builder: (c) => AlertDialog(
                  title: Text('تحديث عنوان $host'),
                  content: TextField(
                      keyboardType: TextInputType.url,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(hintText: 'https://…'),
                      onChanged: (s) => value = s.trim()),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: () => Navigator.pop(c, value),
                        child: const Text('تحقق واربط'))
                  ]));
      if (address == null || address.isEmpty) return;
    }
    try {
      await sessions.relink(host, address);
    } catch (_) {
      if (context.mounted)
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'تعذر التحقق من المضيف أو الإصدار أو الكروت. لم نغيّر الرابط المحفوظ.')));
    }
  }

  Future<void> _lease(BuildContext context, String host) async {
    try {
      if (sessions.reserved(host)) {
        await sessions.release(host);
        return;
      }
      final cards = sessions.nodes
          .where((n) => !n.isModelService && n.hostGroupId == host)
          .toList();
      final selected = <int>{};
      final ok = await showDialog<bool>(
          context: context,
          builder: (context) => StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    title: const Text('حجز مؤقت'),
                    scrollable: true,
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text(
                          'يمنع الحجز المهام الأخرى داخل السيرفر لمدة ٦٠ ثانية، حتى لو فصلت الاتصال.'),
                      for (final card in cards)
                        CheckboxListTile(
                          value: selected.contains(card.deviceIndex),
                          title: Text(card.cudaBadge),
                          onChanged: !card.isIdleReady
                              ? null
                              : (value) => update(() {
                                    if (value == true) {
                                      selected.add(card.deviceIndex);
                                    } else {
                                      selected.remove(card.deviceIndex);
                                    }
                                  }),
                        ),
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('إلغاء')),
                      FilledButton(
                          onPressed: selected.isEmpty
                              ? null
                              : () => Navigator.pop(context, true),
                          child: const Text('حجز')),
                    ],
                  )));
      if (ok == true && context.mounted)
        await sessions.reserve(host, selected.toList());
    } catch (_) {
      if (context.mounted)
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('تعذّر تحديث الحجز. راجع الاتصال وحالة الكروت.')));
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              icon: const Icon(Icons.add_link_rounded),
              label: const Text('ربط سيرفر'),
              onPressed: () => connectDialog(context, sessions),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const AlertDialog(
                  scrollable: true,
                  content: OfficialNotebookPanel(),
                ),
              ),
              child: const Text('دفاتر مجانية'),
            ),
          ),
        ]),
        if (sessions.warning != null) Text(sessions.warning!),
        for (final host in sessions.saved) ...[
          if (!sessions.hosts.contains(host))
            Wrap(children: [
              TextButton(
                  onPressed: () => _relink(context, host, false),
                  child: Text('إعادة ربط $host')),
              TextButton(
                  onPressed: () => _relink(context, host, true),
                  child: const Text('تحديث الرابط')),
            ]),
          TextButton(
              onPressed: () async {
                try {
                  await sessions.forget(host);
                } catch (_) {
                  if (context.mounted)
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('تعذّر مسح بيانات الاتصال')));
                }
              },
              child: Text('نسيان السيرفر $host')),
        ],
        for (final host in sessions.hosts)
          Column(children: [
            Row(children: [
              Expanded(
                  child:
                      Text(host, maxLines: 1, overflow: TextOverflow.ellipsis)),
              TextButton(
                  onPressed: () => sessions.disconnect(host),
                  child: const Text('قطع اتصال السيرفر')),
            ]),
            TextButton(
                onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => ModelManager(sessions, host)),
                child: const Text('مدير النماذج')),
            for (final card in sessions.offers(host).entries)
              TextButton(
                  onPressed: () async {
                    try {
                      await sessions.approveGpu(host, card.key, card.value);
                    } catch (_) {
                      if (context.mounted)
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content: Text(
                                'تعذّر التحقق من الكارت. راجع هوية الجهاز.')));
                    }
                  },
                  child: Text(
                      'تحقق من هوية ${card.key} ثم اضغط للثقة بهذه الجلسة فقط · ${card.value}')),
            if (sessions.reserved(host) ||
                sessions.nodes
                    .any((n) => n.hostGroupId == host && !n.isModelService))
              TextButton.icon(
                icon: const Icon(Icons.timer_outlined, size: 18),
                onPressed:
                    sessions.waiting(host) ? null : () => _lease(context, host),
                label: Text(sessions.reserved(host)
                    ? 'تحرير الحجز'
                    : 'حجز كروت لمدة دقيقة'),
              ),
          ]),
        const SizedBox(height: 8),
      ]);
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog(this.sessions);
  final RuntimeSessions sessions;
  @override
  State<_ConnectDialog> createState() => _ConnectState();
}

class _ConnectState extends State<_ConnectDialog> {
  final address = TextEditingController();
  final token = TextEditingController();
  bool remember = false;
  bool waiting = false;
  bool preparing = false;
  bool get busy => waiting || preparing;
  String? error, openingTime;

  @override
  void dispose() {
    address.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> importPairing() async {
    if (busy) return;
    setState(() {
      preparing = true;
      error = null;
    });
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final pairing = NotebookPairing.parse(data?.text);
      if (!mounted) return;
      // Display the destination for explicit user review. Never connect or
      // persist the clipboard credential before the user taps Connect.
      address.text = pairing.address;
      token.text = pairing.token;
    } on PairingVersionMismatch {
      if (mounted) {
        error =
            'رمز الربط من دفتر غير مطابق. افتح الدفتر الصحيح من الأزرار أعلاه.';
      }
    } catch (_) {
      if (mounted) {
        error =
            'رمز الربط غير صالح أو لم يُسمح باللصق. لم نغيّر البيانات السابقة.';
      }
    } finally {
      if (mounted) setState(() => preparing = false);
    }
  }

  Future<void> openNotebook(String site) async {
    if (busy) return;
    setState(() {
      preparing = true;
      error = null;
    });
    final watch = Stopwatch()..start();
    try {
      await BrowserBridge.call('safari', site);
      if (mounted)
        openingTime =
            'تم طلب فتح المتصفح خلال ${watch.elapsedMilliseconds} مللي ثانية؛ لا يشمل تحميل صفحة الدفتر.';
    } catch (_) {
      if (mounted) error = 'تعذر فتح الدفتر. راجع المتصفح والاتصال.';
    } finally {
      if (mounted) setState(() => preparing = false);
    }
  }

  Future<void> connect() async {
    if (busy) return;
    setState(() {
      waiting = true;
      error = null;
    });
    try {
      await widget.sessions.connect(
        address.text,
        token.text,
        remember: remember,
      );
      if (mounted) Navigator.of(context).pop();
      return;
    } on IncompatibleServer {
      error =
          'تعذر التحقق من عقد السيرفر (API 2). افتح الدفتر المطابق أعلاه، ثم تحقق من رابط HTTPS والرمز.';
    } on FormatException {
      error =
          'راجع عنوان HTTPS ورمز الاتصال وهوية السيرفر، وتأكد من عدم تكرار السيرفر أو الكارت.';
    } on StateError {
      error = 'لم نجد كروت أو خدمات مهيأة على السيرفر.';
    } catch (_) {
      error = 'تعذّر الاتصال. راجع حالة السيرفر ورمز الاتصال.';
    }
    if (mounted)
      setState(() {
        waiting = false;
      });
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !busy,
        child: AlertDialog(
          scrollable: true,
          title: const Text('ربط سيرفر'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'الربط المباشر يحتاج سيرفرًا خاصًا أو بيئة تسمح ببوابة HTTPS. تشغيل GPU داخل الدفتر وحده لا يعني اتصال الهاتف.',
              ),
              FilledButton.icon(
                icon: const Icon(Icons.play_circle_outline),
                label: const Text('استخدام الدفاتر المجانية بدون نفق'),
                onPressed: busy ? null : () => showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(
                    scrollable: true,
                    content: OfficialNotebookPanel(),
                  ),
                ),
              ),
              const Text('للسيرفر المسموح بالربط المباشر فقط:'),
              OutlinedButton.icon(
                icon: const Icon(Icons.download_outlined),
                label: const Text('تحميل دفتر الربط التلقائي للسيرفر المملوك'),
                onPressed: busy ? null : () => openNotebook('owned-notebook'),
              ),
              Wrap(
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.open_in_new),
                    onPressed:
                        busy ? null : () => openNotebook('colab-notebook'),
                    label: const Text('فتح دفتر Colab'),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.download_outlined),
                    onPressed:
                        busy ? null : () => openNotebook('kaggle-notebook'),
                    label: const Text('تحميل دفتر Kaggle'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => openNotebook('kaggle'),
                    child: const Text('فتح Kaggle'),
                  ),
                ],
              ),
              const Text(
                'بعد التشغيل المحلي، شغّل خلية الربط الاختيارية إذا كنت تملك بوابة HTTPS مسموحًا بها. زر اتصل بالتطبيق يظهر بعد التحقق فقط. لا ينشئ الدفتر نفقًا تلقائيًا.',
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.content_paste),
                onPressed: busy ? null : importPairing,
                label: const Text('لصق رمز الربط'),
              ),
              const Text(
                'زر الدفتر يفتح تأكيد الربط الآمن. لا تضع عنوان Colab أو Kaggle العادي في خانة السيرفر.',
              ),
              CheckboxListTile(
                title: const Text('حفظ الاتصال في Keychain واستعادته تلقائيًا'),
                value: remember,
                onChanged:
                    busy ? null : (v) => setState(() => remember = v == true),
              ),
              TextField(
                controller: address,
                contextMenuBuilder: arabicMenu,
                enabled: !busy,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'عنوان السيرفر',
                  hintText: 'https://…',
                ),
              ),
              TextField(
                controller: token,
                contextMenuBuilder: arabicMenu,
                enabled: !busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'رمز الاتصال'),
              ),
              if (openingTime != null) Text(openingTime!),
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: busy ? null : connect,
              child: Text(waiting ? 'جارٍ الاتصال…' : 'اتصال'),
            ),
          ],
        ),
      );
}

class LiveStatus extends StatelessWidget {
  const LiveStatus(this.sessions, this.node, {super.key});
  final RuntimeSessions sessions;
  final RuntimeConnection node;

  @override
  Widget build(BuildContext context) {
    final protocol = switch (sessions.mode(node.id)) {
      TransportMode.webSocket => 'WebSocket',
      TransportMode.resumablePolling => 'HTTP',
      null => sessions.paused(node.id) ? 'مفصول' : 'جارٍ الاتصال',
    };
    final status = switch (node.status) {
      NodeStatus.busy => 'مشغول',
      NodeStatus.ready => 'جاهز',
      _ => node.isModelService ? 'غير متحقق' : 'غير متاح',
    };
    final memory = node.freeVramGb;
    return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(
              '$status · $protocol${memory == null ? '' : ' · ${memory.toStringAsFixed(1)} GB حرة'}',
              style: Theme.of(context).textTheme.bodySmall),
          if (node.isModelService &&
              node.provider != RuntimeProvider.llama &&
              !sessions.paused(node.id))
            TextButton(
                onPressed: () async {
                  var message = 'تم التحقق من المفتاح والنموذج';
                  try {
                    await sessions.verify(node.id);
                  } catch (_) {
                    message = 'تعذّر التحقق من الخدمة';
                  }
                  if (context.mounted)
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(message)));
                },
                child: const Text('فحص الخدمة')),
        ]);
  }
}
