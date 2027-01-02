import 'dart:io';
import '../../../core/runtime/backend_pin.dart';
import '../../../core/runtime/session_transport.dart';
import '../../../core/runtime/browser_session.dart';
import '../../../core/runtime/notebook_pairing.dart';
import 'model_manager.dart';
import 'notebook_pair_dialog.dart';
import 'kaggle_jobs_panel.dart';
import 'official_jupyter_panel.dart';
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
              if (sessions.saved.contains(host))
                TextButton(
                    onPressed: () => _relink(context, host, true),
                    child: const Text('تحديث الرابط')),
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
  String selectedSource = 'colab';

  static const kaggleImport =
      'https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/b52337f026d7881f95b8d252b6e4a26c38ffff32/notebooks/KaggleSuper_Compact.ipynb';
  static const kaggleCpuImport =
      'https://raw.githubusercontent.com/diabyelmagico28-lab/Colab-super/b52337f026d7881f95b8d252b6e4a26c38ffff32/notebooks/KaggleSuper_CPU.ipynb';

  void selectSource(String value) {
    if (busy || value == selectedSource) return;
    FocusScope.of(context).unfocus();
    address.clear();
    token.clear();
    setState(() {
      selectedSource = value;
      remember = false;
      error = openingTime = null;
    });
  }

  Future<void> copyImportLink({bool cpu = false}) async {
    if (busy) return;
    setState(() {
      preparing = true;
      error = openingTime = null;
    });
    try {
      await Clipboard.setData(ClipboardData(text: cpu ? kaggleCpuImport : kaggleImport));
      if (mounted)
        openingTime =
            'تم نسخ رابط الدفتر العام. افتح Kaggle ثم Import Notebook ← Link.';
    } catch (_) {
      if (mounted) error = 'تعذر النسخ. استخدم تحميل دفتر Kaggle.';
    } finally {
      if (mounted) setState(() => preparing = false);
    }
  }

  @override
  void dispose() {
    address.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> acceptTemporaryLink(String raw) async {
    final grant = NotebookGrant.parseLink(raw);
    if (!mounted) return;
    final paired = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => NotebookPairDialog(widget.sessions, grant),
    );
    if (paired == true &&
        mounted &&
        widget.sessions.hosts.contains(grant.host)) {
      await showDialog<void>(
        context: context,
        builder: (_) => ModelManager(widget.sessions, grant.host),
      );
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> scanPairing() async {
    if (busy || !Platform.isIOS) return;
    setState(() {
      preparing = true;
      error = null;
    });
    try {
      final raw =
          await BrowserBridge.control.invokeMethod<String>('scanPairingQR');
      if (raw != null && mounted) await acceptTemporaryLink(raw);
    } catch (_) {
      if (mounted)
        error =
            'تعذر مسح QR أو انتهت صلاحيته. استخدم زر الدفتر أو لصق الرابط المؤقت.';
    } finally {
      if (mounted) setState(() => preparing = false);
    }
  }

  Future<void> importPairing() async {
    if (busy) return;
    setState(() {
      preparing = true;
      error = null;
    });
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final raw = data?.text?.trim() ?? '';
      if (raw.toLowerCase().startsWith('colabsuper:')) {
        await acceptTemporaryLink(raw);
        return;
      }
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
          'تعذر التحقق من عقد السيرفر (API $backendApi). افتح الدفتر المطابق أعلاه، ثم تحقق من رابط HTTPS والرمز.';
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
              const Text('اختار مصدر كارت الشاشة',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                children: [
                  for (final option in const {
                    'colab': (Icons.cloud_outlined, 'Colab'),
                    'kaggle': (Icons.storage, 'Kaggle'),
                    'owned': (Icons.memory, 'GPU سحابة'),
                    'local': (Icons.computer, 'محلي'),
                  }.entries)
                    ChoiceChip(
                      avatar: Icon(option.value.$1, size: 17),
                      label: Text(option.value.$2),
                      selected: selectedSource == option.key,
                      onSelected: busy ? null : (_) => selectSource(option.key),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(switch (selectedSource) {
                'colab' =>
                  'افتح الدفتر بحسابك وشغّل الخلية. إذا لم تتوفر صلاحية الربط، استخدم الشات داخل الدفتر.',
                'kaggle' =>
                  'انسخ رابط دفتر GPU أو دفتر CPU للتجربة، ثم افتح Kaggle واختر Import Notebook ← Link.',
                'owned' =>
                  'شغّل الدفتر على سيرفرك، ثم اضغط زر الربط في النتيجة وأكّد العنوان لفتح النماذج.',
                _ =>
                  'امسح QR أو الصق رمز الربط من سيرفرك. يمكنك إدخال عنوان HTTPS والرمز يدويًا.',
              }),
              if (selectedSource != 'local')
                FilledButton.icon(
                  icon: const Icon(Icons.open_in_new),
                  onPressed: busy
                      ? null
                      : () => openNotebook(switch (selectedSource) {
                            'kaggle' => 'kaggle',
                            'owned' => 'owned-notebook',
                            _ => 'colab-notebook',
                          }),
                  label: Text(switch (selectedSource) {
                    'kaggle' => 'فتح Kaggle',
                    'owned' => 'تحميل دفتر الربط التلقائي للسيرفر المملوك',
                    _ => 'فتح دفتر Colab',
                  }),
                ),
              if (selectedSource == 'kaggle') ...[
                OutlinedButton.icon(
                  icon: const Icon(Icons.copy),
                  label: const Text('نسخ رابط الدفتر العام'),
                  onPressed: busy ? null : () => copyImportLink(),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.memory),
                  label: const Text('نسخ رابط دفتر Kaggle CPU'),
                  onPressed: busy ? null : () => copyImportLink(cpu: true),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.science_outlined),
                  label: const Text('اختبار اتصال Kaggle عبر CPU'),
                  onPressed: busy
                      ? null
                      : () => showDialog<void>(
                            context: context,
                            builder: (_) => const OfficialJupyterDialog(),
                          ),
                ),
              ],
              if (openingTime != null) Text(openingTime!),
              if (Platform.isIOS)
                OutlinedButton.icon(
                  icon: const Icon(Icons.qr_code_scanner),
                  onPressed: busy ? null : scanPairing,
                  label: const Text('مسح QR للربط المؤقت'),
                ),
              OutlinedButton.icon(
                icon: const Icon(Icons.content_paste),
                onPressed: busy ? null : importPairing,
                label: const Text('لصق رمز الربط'),
              ),
              const Text(
                  'راجع عنوان السيرفر قبل الاتصال. رابط Jupyter الخاص يُستخدم في اختبار Kaggle فقط.'),
              if (selectedSource != 'local') ...[
                const Divider(),
                Wrap(children: [
                  if (selectedSource != 'owned')
                    TextButton(
                        onPressed:
                            busy ? null : () => openNotebook('owned-notebook'),
                        child: const Text(
                            'تحميل دفتر الربط التلقائي للسيرفر المملوك')),
                  if (selectedSource != 'colab')
                    TextButton(
                        onPressed:
                            busy ? null : () => openNotebook('colab-notebook'),
                        child: const Text('فتح دفتر Colab')),
                  TextButton(
                      onPressed:
                          busy ? null : () => openNotebook('kaggle-notebook'),
                      child: const Text('تحميل دفتر Kaggle')),
                  if (selectedSource != 'kaggle')
                    TextButton(
                        onPressed: busy ? null : () => openNotebook('kaggle'),
                        child: const Text('فتح Kaggle')),
                ]),
                FilledButton.icon(
                  icon: const Icon(Icons.play_circle_outline),
                  label: const Text('استخدام الدفاتر المجانية بدون نفق'),
                  onPressed: busy
                      ? null
                      : () => showDialog<void>(
                            context: context,
                            builder: (_) => const AlertDialog(
                              scrollable: true,
                              content: OfficialNotebookPanel(),
                            ),
                          ),
                ),
              ],
              const Divider(),
              const Text('ربط يدوي'),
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
                enableIMEPersonalizedLearning: false,
                contextMenuBuilder: arabicMenu,
                enabled: !busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'رمز الاتصال'),
              ),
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
