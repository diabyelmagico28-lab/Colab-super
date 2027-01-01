import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';

class ModelManager extends StatefulWidget {
  const ModelManager(this.sessions, this.host, {super.key});
  final RuntimeSessions sessions;
  final String host;
  @override
  State<ModelManager> createState() => _ModelManagerState();
}

class _ModelManagerState extends State<ModelManager> {
  Json? data;
  final controller = TextEditingController();
  int generation = 0;
  bool searching = false;
  String? searchError;
  String query = '';
  String filter = '';
  List<Json>? public;
  Future<void> search() async {
    final target = widget.sessions.lookup(widget.host);
    if (target == null ||
        waiting ||
        searching ||
        query.isEmpty ||
        data?['action'] != null) return;
    final request = ++generation;
    setState(() {
      searching = true;
      searchError = null;
    });
    try {
      final data = await target.api.request('models',
          body: {'epoch': target.epoch, 'action': 'search', 'query': query});
      if (!mounted ||
          generation != request ||
          widget.sessions.lookup(widget.host)?.api != target.api) return;
      final rows = List<Json>.from(data['results'] as List);
      for (final row in rows) {
        final id = row['id'], files = row['files'];
        if (id is! String ||
            id.trim().isEmpty ||
            files is! List ||
            files.any((file) => file is! String)) {
          throw const FormatException('Invalid model metadata');
        }
      }
      public = rows;
    } catch (_) {
      if (mounted && generation == request)
        searchError = 'تعذّر البحث في Hugging Face';
    } finally {
      if (mounted && generation == request) setState(() => searching = false);
    }
  }

  String? error;
  Timer? timer;
  bool waiting = false;
  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    controller.dispose();
    super.dispose();
  }

  Future<void> refresh([String? action, String? id]) async {
    if (waiting || !mounted) return;
    timer?.cancel();
    setState(() {
      waiting = true;
      error = null;
    });
    try {
      final value =
          await widget.sessions.manage(widget.host, action: action, id: id);
      if (!mounted) return;
      data = value;
      if (value['action'] != null) {
        timer = Timer(const Duration(seconds: 2), () => refresh());
      }
    } catch (_) {
      error =
          'تعذر تحديث الحالة. تحقق من الاتصال والحجز وأعد الفحص قبل تكرار العملية.';
    } finally {
      if (mounted) setState(() => waiting = false);
    }
  }

  Future<void> confirm(String action, Json entry, String label) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('$label · ${entry["id"]}'),
                content: Text(
                    '${entry["repo"]}\n${entry["revision"]}\nترخيص ${entry["license"]}\n'
                    '${action == "install_start" ? "سيُنزّل الملفات الموثقة، ثم يتحقق من النموذج ويشغله على الكروت الحرة. تأكد من حقك في استخدامه." : action == "download" ? "سيُنزّل السيرفر الملفات من Hugging Face. تأكد من حقك في استخدامها." : action == "delete" ? "سيتم حذف الملفات الكاملة والجزئية لهذا الإصدار." : "يستخدم التشغيل كروت السيرفر ويجري اختبار توليد محلي."}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('رجوع')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(label))
                ]));
    if (ok == true && mounted) await refresh(action, entry['id']);
  }

  Widget tile(Json m) {
    final loaded = data!['active'] == m['id'];
    final eligible =
        loaded && widget.sessions.canBenchmark(widget.host, m["id"]);
    final idle = !waiting && data!['action'] == null && error == null;
    final present = m['present'] == true;
    final fits = (m['devices'] as List).isNotEmpty;
    final progress = m['received'] / m['size'];
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '${m["name"] ?? m["id"]} · ${m["quant"]} · ${m["language"]}'),
              Text('${m["repo"]} · ${m["license"]}',
                  textDirection: TextDirection.ltr),
              Text(
                  '${(m["received"] / 1048576).toStringAsFixed(1)} / ${(m["size"] / 1048576).toStringAsFixed(1)} MiB · ${(m["speed"] / 1048576).toStringAsFixed(1)} MiB/s',
                  textDirection: TextDirection.ltr),
              LinearProgressIndicator(value: progress.clamp(0.0, 1.0)),
              Text(loaded
                  ? 'نشط · ${data!["metrics"]}'
                  : fits
                      ? 'تقدير الكروت المطلوبة ${m["devices"]}'
                      : 'الذاكرة المتاحة غير كافية. جرّب نموذجًا أصغر.'),
              if (loaded && !eligible)
                const Text(
                    'القياس غير متاح. راجع اتصال كروت النموذج ودورها وانشغال الخدمة.'),
              Wrap(children: [
                if (data!['item'] == m['id'] &&
                    ['start', 'download', 'install_start']
                        .contains(data!['action']))
                  TextButton(
                      onPressed:
                          waiting ? null : () => refresh('cancel', m['id']),
                      child: const Text('إلغاء العملية')),
                if (loaded)
                  TextButton(
                      onPressed: idle && eligible
                          ? () => refresh('benchmark', m['id'])
                          : null,
                      child: const Text('قياس الأداء محليًا على السيرفر')),
                if (loaded)
                  TextButton(
                      onPressed: idle ? () => refresh('stop', m['id']) : null,
                      child: const Text('إيقاف وتحرير الذاكرة')),
                if (!loaded)
                  FilledButton(
                      onPressed: idle && fits && data!['active'] == null
                          ? () => confirm('install_start', m, 'تثبيت وتشغيل')
                          : null,
                      child: Text(present ? 'تحقق ثم تشغيل' : 'تثبيت وتشغيل')),
                if (!loaded && !present)
                  TextButton(
                      onPressed: idle && fits
                          ? () => confirm('download', m, 'تنزيل أو استكمال')
                          : null,
                      child: const Text('تنزيل أو استكمال')),
                if (!loaded && present)
                  TextButton(
                      onPressed: idle && fits && data!['active'] == null
                          ? () => confirm('start', m, 'تحقق وتشغيل')
                          : null,
                      child: const Text('تحقق وتشغيل')),
                if (!loaded && m['received'] > 0)
                  TextButton(
                      onPressed: idle
                          ? () => confirm('delete', m, 'حذف الملفات')
                          : null,
                      child: const Text('حذف الملفات')),
              ])
            ])));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('مدير النماذج · ${widget.host}'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            if (waiting || searching) const LinearProgressIndicator(),
            if (searchError != null) Text(searchError!),
            if (error != null) Text(error!),
            if (data?['configured'] == false)
              const Text(
                  'لم يتم إعداد كتالوج GGUF الموثوق على هذا السيرفر. جهّز محرك النموذج على الخادم أولًا؛ المكتبة متاحة للتصفح دون تنزيل.'),
            if (data?['error'] != null)
              Text('فشلت العملية · ${data!["error"]}'),
            if (data?['action'] != null)
              Text(data!['action'] == 'install_start'
                  ? 'جارٍ التثبيت والتحقق والتشغيل'
                  : 'قيد التنفيذ · ${data!["action"]}'),
            TextField(
                key: const ValueKey('search'),
                controller: controller,
                decoration:
                    const InputDecoration(labelText: 'اسم النموذج أو المستودع'),
                maxLength: 100,
                onChanged: (s) => setState(() {
                      generation++;
                      searching = false;
                      searchError = null;
                      filter = '';
                      query = s.toLowerCase().trim();
                      public = null;
                    })),
            TextButton(
                onPressed: waiting ||
                        searching ||
                        query.isEmpty ||
                        data?['action'] != null
                    ? null
                    : search,
                child: const Text('إرسال البحث إلى Hugging Face فقط')),
            if (public != null) ...[
              const Text(
                  'نتائج GGUF للعرض فقط. التثبيت يتطلب اعتماد الإصدار والترخيص والبصمة على السيرفر.'),
              TextField(
                  decoration: const InputDecoration(
                      labelText: 'فلترة بالمهمة أو اللغة أو الضغط أو الترخيص'),
                  onChanged: (s) =>
                      setState(() => filter = s.toLowerCase().trim())),
              if (public!.isEmpty) const Text('لا توجد نتائج'),
              for (final r in public!)
                if (r.values.join(' ').toLowerCase().contains(filter))
                  ExpansionTile(title: Text(r['id']), children: [
                    SelectableText(
                        '${r["revision"]}\n${r["task"]} · ${r["tags"]}\n${(r["files"] as List).join("\n")}')
                  ])
            ],
            if (data?['configured'] == true) ...[
              const Text('النماذج المعتمدة على السيرفر'),
              for (final m in (data!['models'] as List).cast<Json>())
                if (m.values.join(' ').toLowerCase().contains(query)) tile(m),
            ]
          ]),
          actions: [
            TextButton(
                onPressed: waiting ? null : () => refresh(),
                child: const Text('تحديث')),
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إغلاق')),
          ]);
}
