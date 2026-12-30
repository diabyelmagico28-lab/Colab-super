import 'package:flutter/material.dart';

import '../../../core/models/runtime_connection.dart';
import '../../../core/models/transport_contract.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/widgets/arabic_menu.dart';

class ServerControls extends StatelessWidget {
  const ServerControls(this.sessions, {super.key});
  final RuntimeSessions sessions;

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
        OutlinedButton.icon(
          icon: const Icon(Icons.add_link_rounded),
          label: const Text('ربط سيرفر'),
          onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => _ConnectDialog(sessions)),
        ),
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
  bool waiting = false;
  String? error;

  @override
  void dispose() {
    address.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    setState(() {
      waiting = true;
      error = null;
    });
    try {
      await widget.sessions.connect(address.text, token.text);
      if (mounted) Navigator.of(context).pop();
      return;
    } on FormatException {
      error = 'راجع عنوان HTTPS والرمز وتأكد من عدم تكرار السيرفر أو الكارت.';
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
      canPop: !waiting,
      child: AlertDialog(
        scrollable: true,
        title: const Text('ربط سيرفر'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
              'استخدم عنوان سيرفر Colab Super الموثوق. رمز الاتصال مؤقت ولا يُحفظ على الهاتف.'),
          TextField(
              controller: address,
              contextMenuBuilder: arabicMenu,
              enabled: !waiting,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                  labelText: 'عنوان السيرفر', hintText: 'https://…')),
          TextField(
              controller: token,
              contextMenuBuilder: arabicMenu,
              enabled: !waiting,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(labelText: 'رمز الاتصال')),
          if (error != null)
            Text(error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
        actions: [
          TextButton(
              onPressed: waiting ? null : () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: waiting ? null : connect,
              child: Text(waiting ? 'جارٍ الاتصال…' : 'اتصال')),
        ],
      ));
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
          if (node.isModelService && !sessions.paused(node.id))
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
