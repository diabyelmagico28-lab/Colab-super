import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'model_compat.dart';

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
  bool inspectingRepo = false;
  String? searchError;
  String query = '';
  String filter = '';
  String sourceFilter = 'all';
  String tierFilter = 'all';
  String taskFilter = 'all';
  String? searchSource;
  String? expandedRepo;
  Json? inspectedRepo;
  List<Json>? public;
  String? error;
  Timer? timer;
  bool waiting = false;

  static const _quickPresets = [
    ('uncensored', 'Uncensored'),
    ('abliterated', 'Abliterated'),
    ('unsloth', 'Unsloth'),
    ('bartowski', 'Bartowski'),
    ('mradermacher', 'mradermacher'),
    ('qwen', 'Qwen'),
    ('dolphin', 'Dolphin'),
    ('deepseek', 'DeepSeek'),
  ];

  static const _sourceChips = {
    'all': 'الكل',
    'gguf': 'المعتمدة',
    'ollama': 'Ollama',
    'uncensored': 'Uncensored',
    'installed': 'المثبّتة',
  };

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

  Future<void> _syncProvidersQuietly() async {
    try {
      await widget.sessions.syncProviders(widget.host);
    } catch (_) {}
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
      final prevAction = data?['action'];
      data = value;
      if (value['action'] != null) {
        timer = Timer(const Duration(seconds: 2), () => refresh());
      } else if (prevAction != null ||
          action == 'stop' ||
          action == 'start' ||
          action == 'install_start') {
        unawaited(_syncProvidersQuietly());
      }
    } catch (_) {
      error =
          'تعذر تحديث الحالة. تحقق من الاتصال والحجز وأعد الفحص قبل تكرار العملية.';
    } finally {
      if (mounted) setState(() => waiting = false);
    }
  }

  Future<void> sendExtended(Json payload) async {
    if (waiting || !mounted) return;
    timer?.cancel();
    setState(() {
      waiting = true;
      error = null;
    });
    try {
      final value = await widget.sessions.modelRequest(widget.host, payload);
      if (!mounted) return;
      data = value;
      if (value['action'] != null) {
        timer = Timer(const Duration(seconds: 2), () => refresh());
      } else {
        unawaited(_syncProvidersQuietly());
      }
    } catch (_) {
      error =
          'تعذر تنفيذ الطلب على السيرفر. تحقق من جاهزية المحرك ومساحة الذاكرة ثم أعد المحاولة.';
    } finally {
      if (mounted) setState(() => waiting = false);
    }
  }

  Future<void> search({String source = 'huggingface', String? preset}) async {
    final target = widget.sessions.lookup(widget.host);
    final searchQuery = query.isNotEmpty ? query : (preset ?? '');
    if (target == null ||
        waiting ||
        searching ||
        searchQuery.isEmpty ||
        data?['action'] != null) return;
    final request = ++generation;
    setState(() {
      searching = true;
      searchError = null;
      searchSource = source;
      inspectedRepo = null;
      expandedRepo = null;
    });
    try {
      final body = <String, Object?>{
        'epoch': target.epoch,
        'action': 'search',
        'query': searchQuery,
        if (source != 'huggingface') 'source': source,
        if (preset != null) 'preset': preset,
      };
      final response = await target.api.request('models', body: body);
      if (!mounted ||
          generation != request ||
          widget.sessions.lookup(widget.host)?.api != target.api) return;
      final rows = List<Json>.from(response['results'] as List);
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
      if (mounted && generation == request) {
        searchError = source == 'modelscope'
            ? 'تعذّر البحث في ModelScope'
            : 'تعذّر البحث في Hugging Face';
      }
    } finally {
      if (mounted && generation == request) setState(() => searching = false);
    }
  }

  Future<void> inspectRepo(String repo, String source) async {
    final target = widget.sessions.lookup(widget.host);
    if (target == null || inspectingRepo || waiting) return;
    setState(() {
      inspectingRepo = true;
      searchError = null;
      expandedRepo = repo;
      inspectedRepo = null;
    });
    try {
      final result = await target.api.request('models', body: {
        'epoch': target.epoch,
        'action': 'hf_inspect',
        'repo': repo,
        'source': source,
        'devices': widget.sessions.modelDevices(widget.host),
      });
      if (!mounted || expandedRepo != repo) return;
      inspectedRepo = result;
    } catch (_) {
      if (mounted) searchError = 'تعذّر قراءة ملفات GGUF من المستودع';
    } finally {
      if (mounted) setState(() => inspectingRepo = false);
    }
  }

  Future<void> openCustomOllamaDialog() async {
    final chosen = await showDialog<({String tag, bool start})>(
      context: context,
      builder: (_) => const _CustomOllamaDialog(),
    );
    if (chosen == null || !mounted) return;
    await sendExtended({
      'action': chosen.start ? 'ollama_install_start' : 'ollama_pull',
      'tag': chosen.tag,
    });
  }

  Future<void> confirm(String action, Json entry, String label) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('$label · ${entry["id"]}'),
                content: Text(
                    '${entry["repo"]}\n${entry["revision"]}\nترخيص ${entry["license"]}\n'
                    '${action == "install_start" ? "سيُنزّل الملفات الموثقة على قرص السيرفر، ثم يتحقق من النموذج ويشغله على الكروت الحرة (VRAM). لا يتم تنزيل أي شيء على الهاتف." : action == "download" ? "سيُنزّل السيرفر الملفات من Hugging Face على قرصه. تأكد من حقك في استخدامها." : action == "delete" ? "سيتم حذف الملفات الكاملة والجزئية لهذا الإصدار من قرص السيرفر." : "يستخدم التشغيل كروت السيرفر ويجري اختبار توليد محلي."}'),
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

  Future<void> confirmOllama(String action, Json entry, String label) async {
    final tag = entry['repoOrTag'] as String;
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: Text('$label · $tag'),
              content: Text(action == 'ollama_delete'
                  ? 'سيتم حذف $tag من قرص السيرفر لتحرير المساحة.'
                  : 'سيُحمَّل $tag داخل السيرفر ويُشغَّل مباشرة على كرت الشاشة (VRAM) — ولا ينزل أي ملف على الهاتف.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: const Text('رجوع')),
                FilledButton(
                    onPressed: () => Navigator.pop(c, true), child: Text(label)),
              ],
            ));
    if (ok == true && mounted) {
      await sendExtended({'action': action, 'tag': tag});
    }
  }

  Widget _compatBadge(String status) {
    final meta = compatibilityMeta(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: meta.color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: meta.color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(meta.icon, size: 14, color: meta.color),
          const SizedBox(width: 4),
          Text(meta.label, style: TextStyle(fontSize: 11, color: meta.color)),
        ],
      ),
    );
  }

  Widget _pill(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(text, style: TextStyle(fontSize: 10, color: color)),
      );

  Widget _buildGpuBar() {
    final gpus = (data?['gpus'] as List?)?.cast<Json>() ?? const [];
    final summary = data?['gpuSummary'] as Json?;
    final storage = data?['storage'] as Json?;
    final ollama = data?['ollama'] as Json?;
    final ollamaRunning = ollama?['running'] == true;
    final hasAnyActive =
        data?['active'] != null || ollama?['active'] != null;
    final driveMounted = storage?['driveMounted'] == true;
    final usingDrive = storage?['usingDrive'] == true;
    final diskFree = (storage?['diskFreeBytes'] as num?) ?? 0;

    if (gpus.isEmpty && storage == null && ollama == null) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (summary != null)
                  _pill(
                    'كروت: ${summary["count"]} · ${gpuTierLabel((summary["tier"] as String?) ?? "cpu_small")}',
                    Colors.blueGrey,
                  ),
                if (diskFree > 0)
                  _pill('القرص المتاح: ${formatBytes(diskFree)}', Colors.teal),
                _pill(
                  ollamaRunning ? 'Ollama جاهز' : 'Ollama متوقف',
                  ollamaRunning ? const Color(0xFF1F9D63) : Colors.grey,
                ),
                if (data?['hfTokenConfigured'] == true)
                  _pill('HF_TOKEN مفعّل', Colors.indigo),
              ],
            ),
            for (final gpu in gpus) ...[
              const SizedBox(height: 6),
              Builder(builder: (_) {
                final total = ((gpu['totalMiB'] as num?) ?? 0).toDouble();
                final used = ((gpu['usedMiB'] as num?) ?? 0).toDouble();
                final free = ((gpu['freeMiB'] as num?) ?? 0).toDouble();
                final ratio = total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'GPU ${gpu["index"]}: ${gpu["name"]} · حر ${formatMiB(free)} / ${formatMiB(total)}',
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontSize: 12),
                    ),
                    LinearProgressIndicator(value: ratio),
                  ],
                );
              }),
            ],
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (hasAnyActive)
                  OutlinedButton.icon(
                    onPressed: waiting || data?['action'] != null
                        ? null
                        : () => sendExtended({'action': 'unload_all'}),
                    icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                    label: const Text('تفريغ الـ VRAM'),
                  ),
                if (driveMounted)
                  FilterChip(
                    label: const Text('حفظ على Google Drive'),
                    selected: usingDrive,
                    onSelected: waiting || data?['action'] != null || hasAnyActive
                        ? null
                        : (v) => sendExtended(
                            {'action': 'set_storage', 'useDrive': v}),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressCard() {
    final prog = data?['progress'] as Json?;
    if (data?['action'] == null) return const SizedBox.shrink();
    final received = (prog?['received'] as num?) ?? 0;
    final size = (prog?['size'] as num?) ?? 0;
    final speed = (prog?['speed'] as num?) ?? 0;
    final eta = formatEta(prog?['etaSeconds'] as num?);
    final pct = size > 0
        ? (received / size).clamp(0.0, 1.0)
        : (((prog?['percent'] as num?) ?? 0) / 100.0).clamp(0.0, 1.0);
    final stageAr = prog?['stageAr'] as String?;

    return Card(
      color: Colors.blue.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              data!['action'] == 'install_start'
                  ? 'جارٍ التثبيت والتحقق والتشغيل'
                  : 'قيد التنفيذ · ${data!["action"]}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (stageAr != null && stageAr.isNotEmpty) Text(stageAr),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: size > 0 || pct > 0 ? pct : null),
            const SizedBox(height: 4),
            Text(
              size > 0
                  ? '${(pct * 100).round()}% · ${formatBytes(received)} / ${formatBytes(size)} · ${formatSpeed(speed)}${eta.isNotEmpty ? ' · متبقي $eta' : ''}'
                  : '${(pct * 100).round()}%',
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 12),
            ),
            TextButton.icon(
              onPressed: waiting
                  ? null
                  : () => sendExtended({
                        'action': 'cancel',
                        if (data?['item'] != null) 'id': data!['item'],
                      }),
              icon: const Icon(Icons.cancel_outlined, size: 16),
              label: const Text('إلغاء العملية'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEngineSetupBanner() {
    final ollamaObj = data?['ollama'];
    final needsOllama = ollamaObj is Json && ollamaObj['running'] != true;
    final llamaConfigured = data?['configured'] == true;
    if (llamaConfigured && !needsOllama) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!llamaConfigured)
              const Text(
                  'لم يتم إعداد كتالوج GGUF الموثوق على هذا السيرفر. جهّز محرك النموذج على الخادم أولًا؛ المكتبة متاحة للتصفح دون تنزيل.'),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (!llamaConfigured)
                  FilledButton.icon(
                    onPressed: waiting || data?['action'] != null
                        ? null
                        : () => sendExtended(
                            {'action': 'setup_engine', 'engine': 'llama'}),
                    icon: const Icon(Icons.build_circle_outlined, size: 16),
                    label: const Text('تجهيز محرك llama.cpp (CUDA)'),
                  ),
                if (needsOllama)
                  OutlinedButton.icon(
                    onPressed: waiting || data?['action'] != null
                        ? null
                        : () => sendExtended(
                            {'action': 'setup_engine', 'engine': 'ollama'}),
                    icon: const Icon(Icons.rocket_launch_outlined, size: 16),
                    label: const Text('تجهيز وتشغيل Ollama'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  bool _matchesFilters({
    required String category,
    required String tier,
    required String compat,
    required bool isUncensored,
    required bool isInstalled,
    required String sourceKey,
    required String searchText,
  }) {
    if (sourceFilter == 'gguf' && sourceKey != 'gguf') return false;
    if (sourceFilter == 'ollama' && sourceKey != 'ollama') return false;
    if (sourceFilter == 'uncensored' && !isUncensored) return false;
    if (sourceFilter == 'installed' && !isInstalled) return false;
    if (tierFilter == 'compatible' &&
        !const ['optimal', 'tight', 'multi_gpu'].contains(compat)) {
      return false;
    }
    if (tierFilter != 'all' && tierFilter != 'compatible' && tier != tierFilter) {
      return false;
    }
    if (taskFilter != 'all' && category != taskFilter) return false;
    if (query.isNotEmpty && !searchText.toLowerCase().contains(query)) {
      return false;
    }
    return true;
  }

  Widget tile(Json m) {
    final loaded = data!['active'] == m['id'];
    final eligible =
        loaded && widget.sessions.canBenchmark(widget.host, m["id"]);
    final idle = !waiting && data!['action'] == null && error == null;
    final present = m['present'] == true;
    final fits = (m['devices'] as List).isNotEmpty;
    final size = (m['size'] as num?) ?? 1;
    final received = (m['received'] as num?) ?? 0;
    final progress = size > 0 ? received / size : 0.0;
    final compat = (m['compatibility'] as String?) ??
        (fits ? 'optimal' : 'incompatible');
    final tier = (m['gpuTier'] as String?) ?? '';
    final eta = formatEta(m['etaSeconds'] as num?);
    final isUnc = m['uncensored'] == true;
    final sourceName = (m['source'] as String?) ?? 'huggingface';

    return Card(
        child: Padding(
            padding: const EdgeInsets.all(12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '${m["name"] ?? m["id"]} · ${m["quant"]} · ${m["language"]}'),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  _compatBadge(compat),
                  if (tier.isNotEmpty) _pill(gpuTierLabel(tier), Colors.blueGrey),
                  _pill(sourceName == 'modelscope' ? 'ModelScope' : 'GGUF', Colors.teal),
                  if (isUnc) _pill('Uncensored', Colors.deepOrange),
                ],
              ),
              Text('${m["repo"]} · ${m["license"]}',
                  textDirection: TextDirection.ltr),
              Text(
                  '${formatBytes(received)} / ${formatBytes(size)} · ${formatSpeed((m["speed"] as num?) ?? 0)}${eta.isNotEmpty ? ' · متبقي $eta' : ''}',
                  textDirection: TextDirection.ltr),
              LinearProgressIndicator(value: progress.clamp(0.0, 1.0)),
              Text(loaded
                  ? 'نشط · ${data!["metrics"]}'
                  : (m['reasonAr'] as String?) ??
                      (fits
                          ? 'تقدير الكروت المطلوبة ${m["devices"]}'
                          : 'الذاكرة المتاحة غير كافية. جرّب نموذجًا أصغر.')),
              if (loaded && !eligible)
                const Text(
                    'القياس غير متاح. راجع اتصال كروت النموذج ودورها وانشغال الخدمة.'),
              Wrap(spacing: 4, children: [
                if (data!['item'] == m['id'] &&
                    ['start', 'download', 'install_start', 'hf_download', 'hf_install_start']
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
                if (!loaded && received > 0)
                  TextButton(
                      onPressed: idle
                          ? () => confirm('delete', m, 'حذف الملفات')
                          : null,
                      child: const Text('حذف الملفات')),
              ])
            ])));
  }

  Widget _ollamaTile(Json m) {
    final ollama = (data?['ollama'] as Json?) ?? const {};
    final ollamaRunning = ollama['running'] == true;
    final idle = !waiting && data?['action'] == null && error == null;
    final installed = m['installed'] == true;
    final isActive = m['active'] == true;
    final compat = (m['compatibility'] as String?) ?? 'unknown';
    final tier = (m['gpuTier'] as String?) ?? '';
    final isUnc = m['uncensored'] == true;
    final canFit = const ['optimal', 'tight', 'multi_gpu'].contains(compat);
    final sizeBytes = (m['sizeBytes'] as num?) ?? 0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${m["name"]} · ${m["quant"]}'),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                _compatBadge(compat),
                if (tier.isNotEmpty) _pill(gpuTierLabel(tier), Colors.blueGrey),
                _pill('Ollama', Colors.deepPurple),
                if (isUnc) _pill('Uncensored', Colors.deepOrange),
                if (m['supportsVision'] == true) _pill('Vision', Colors.teal),
              ],
            ),
            Text('${m["repoOrTag"]} · ${formatBytes(sizeBytes)}',
                textDirection: TextDirection.ltr),
            if (m['summaryAr'] != null) Text(m['summaryAr'] as String),
            if (m['reasonAr'] != null)
              Text(m['reasonAr'] as String,
                  style: const TextStyle(fontSize: 11)),
            if (isActive) const Text('نشط · يعمل الآن على Ollama'),
            Wrap(
              spacing: 4,
              children: [
                if (isActive)
                  TextButton(
                    onPressed: idle
                        ? () => sendExtended({'action': 'ollama_stop'})
                        : null,
                    child: const Text('إيقاف وتحرير الذاكرة'),
                  ),
                if (!isActive && installed)
                  FilledButton(
                    onPressed: idle && ollamaRunning && canFit
                        ? () => confirmOllama('ollama_start', m, 'تشغيل على GPU')
                        : null,
                    child: const Text('تشغيل على GPU'),
                  ),
                if (!isActive && !installed)
                  FilledButton(
                    onPressed: idle && ollamaRunning && canFit
                        ? () => confirmOllama(
                            'ollama_install_start', m, 'تحميل وتشغيل على السيرفر')
                        : null,
                    child: const Text('تحميل وتشغيل على السيرفر'),
                  ),
                if (!isActive && !installed)
                  TextButton(
                    onPressed: idle && ollamaRunning
                        ? () => confirmOllama('ollama_pull', m, 'تنزيل فقط')
                        : null,
                    child: const Text('تنزيل فقط'),
                  ),
                if (!isActive && installed)
                  TextButton(
                    onPressed: idle && ollamaRunning
                        ? () => confirmOllama('ollama_delete', m, 'حذف من السيرفر')
                        : null,
                    child: const Text('حذف من السيرفر'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPublicResults() {
    if (public == null) return const SizedBox.shrink();
    final llamaConfigured = data?['configured'] == true;
    final idle = !waiting && data?['action'] == null && error == null;
    final srcLabel =
        searchSource == 'modelscope' ? 'ModelScope' : 'Hugging Face';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
            'نتائج $srcLabel GGUF — اختر ملفًا لتحميله وتشغيله مباشرة على السيرفر/GPU.'),
        TextField(
            decoration: const InputDecoration(
                labelText: 'فلترة بالمهمة أو اللغة أو الضغط أو الترخيص'),
            onChanged: (s) => setState(() => filter = s.toLowerCase().trim())),
        if (public!.isEmpty) const Text('لا توجد نتائج'),
        for (final r in public!)
          if (r.values.join(' ').toLowerCase().contains(filter))
            Card(
              child: ExpansionTile(
                title: Row(
                  children: [
                    Expanded(
                        child: Text(r['id'] as String,
                            textDirection: TextDirection.ltr)),
                    if (r['uncensored'] == true)
                      _pill('Uncensored', Colors.deepOrange),
                  ],
                ),
                subtitle: Text(
                    '${r["source"] ?? searchSource ?? "huggingface"} · ${r["task"] ?? "gguf"}'),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(
                            '${r["revision"] ?? ""}\n${r["task"] ?? ""} · ${r["tags"] ?? ""}\n${(r["files"] as List).join("\n")}'),
                        const SizedBox(height: 6),
                        FilledButton.icon(
                          onPressed: inspectingRepo || waiting
                              ? null
                              : () => inspectRepo(
                                    r['id'] as String,
                                    (r['source'] as String?) ??
                                        searchSource ??
                                        'huggingface',
                                  ),
                          icon: const Icon(Icons.download_for_offline_outlined,
                              size: 16),
                          label: const Text('عرض ملفات GGUF والتحميل'),
                        ),
                        if (expandedRepo == r['id'] && inspectingRepo)
                          const LinearProgressIndicator(),
                        if (expandedRepo == r['id'] &&
                            inspectedRepo != null) ...[
                          const SizedBox(height: 6),
                          if (!llamaConfigured)
                            const Text(
                                'جهّز محرك llama.cpp (CUDA) أعلاه أولًا لبدء تحميل ملفات GGUF على السيرفر.'),
                          for (final v in ((inspectedRepo!['variants'] as List?) ??
                                  const [])
                              .cast<Json>())
                            Container(
                              margin: const EdgeInsets.only(top: 6),
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: v['recommended'] == true
                                      ? const Color(0xFF1F9D63)
                                      : Colors.grey.withValues(alpha: 0.3),
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      Text(
                                        '${v["quant"]} · ${formatBytes((v["size"] as num?) ?? 0)}',
                                        textDirection: TextDirection.ltr,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w600),
                                      ),
                                      if (v['recommended'] == true)
                                        _pill('⭐ الأنسب لكرتك',
                                            const Color(0xFF1F9D63)),
                                      _compatBadge(
                                          (v['compatibility'] as String?) ??
                                              'unknown'),
                                    ],
                                  ),
                                  Text(v['name'] as String,
                                      textDirection: TextDirection.ltr,
                                      style: const TextStyle(fontSize: 11)),
                                  if (v['reasonAr'] != null)
                                    Text(v['reasonAr'] as String,
                                        style: const TextStyle(fontSize: 11)),
                                  Wrap(
                                    spacing: 6,
                                    children: [
                                      FilledButton(
                                        onPressed: idle &&
                                                llamaConfigured &&
                                                const [
                                                  'optimal',
                                                  'tight',
                                                  'multi_gpu'
                                                ].contains(v['compatibility'])
                                            ? () => sendExtended({
                                                  'action': 'hf_install_start',
                                                  'repo': r['id'],
                                                  'file': v['file'],
                                                  'source':
                                                      inspectedRepo!['source'],
                                                })
                                            : null,
                                        child: const Text(
                                            'تحميل وتشغيل على السيرفر'),
                                      ),
                                      TextButton(
                                        onPressed: idle && llamaConfigured
                                            ? () => sendExtended({
                                                  'action': 'hf_download',
                                                  'repo': r['id'],
                                                  'file': v['file'],
                                                  'source':
                                                      inspectedRepo!['source'],
                                                })
                                            : null,
                                        child: const Text('تنزيل فقط'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final llamaModels = (data?['models'] as List?)?.cast<Json>() ?? const [];
    final catalogModels = (data?['catalog'] as List?)?.cast<Json>() ?? const [];

    final visibleLlama = [
      for (final m in llamaModels)
        if (_matchesFilters(
          category: (m['category'] as String?) ?? 'chat',
          tier: (m['gpuTier'] as String?) ?? '',
          compat: (m['compatibility'] as String?) ??
              ((m['devices'] as List?)?.isNotEmpty == true
                  ? 'optimal'
                  : 'incompatible'),
          isUncensored: m['uncensored'] == true,
          isInstalled: m['present'] == true || ((m['received'] as num?) ?? 0) > 0,
          sourceKey: 'gguf',
          searchText: m.values.join(' '),
        ))
          m,
    ];

    final visibleCatalog = [
      for (final m in catalogModels)
        if (_matchesFilters(
          category: (m['category'] as String?) ?? 'chat',
          tier: (m['gpuTier'] as String?) ?? '',
          compat: (m['compatibility'] as String?) ?? 'unknown',
          isUncensored: m['uncensored'] == true,
          isInstalled: m['installed'] == true,
          sourceKey: 'ollama',
          searchText: m.values.join(' '),
        ))
          m,
    ];

    return AlertDialog(
        title: Text('مدير النماذج · ${widget.host}'),
        scrollable: true,
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (waiting || searching) const LinearProgressIndicator(),
              if (searchError != null) Text(searchError!),
              if (error != null) Text(error!),
              if (data?['error'] != null)
                Text('فشلت العملية · ${data!["error"]}'),
              _buildGpuBar(),
              _buildEngineSetupBanner(),
              _buildProgressCard(),
              TextField(
                  key: const ValueKey('search'),
                  controller: controller,
                  decoration: const InputDecoration(
                      labelText: 'اسم النموذج أو المستودع',
                      counterText: ''),
                  maxLength: 100,
                  onChanged: (s) => setState(() {
                        generation++;
                        searching = false;
                        searchError = null;
                        filter = '';
                        query = s.toLowerCase().trim();
                        public = null;
                        inspectedRepo = null;
                        expandedRepo = null;
                      })),
              Wrap(
                spacing: 4,
                runSpacing: 2,
                children: [
                  TextButton(
                      style: TextButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact),
                      onPressed: waiting ||
                              searching ||
                              query.isEmpty ||
                              data?['action'] != null
                          ? null
                          : () => search(source: 'huggingface'),
                      child: const Text('إرسال البحث إلى Hugging Face فقط')),
                  TextButton(
                      style: TextButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact),
                      onPressed: waiting ||
                              searching ||
                              query.isEmpty ||
                              data?['action'] != null
                          ? null
                          : () => search(source: 'modelscope'),
                      child: const Text('بحث ModelScope (GGUF)')),
                  TextButton(
                      style: TextButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact),
                      onPressed: waiting || data?['action'] != null
                          ? null
                          : openCustomOllamaDialog,
                      child: const Text('سحب نموذج Ollama بالاسم')),
                ],
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final preset in _quickPresets)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 4),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(preset.$2),
                          onPressed:
                              waiting || searching || data?['action'] != null
                                  ? null
                                  : () {
                                      controller.text = preset.$1;
                                      setState(() {
                                        query = preset.$1;
                                        public = null;
                                        inspectedRepo = null;
                                        expandedRepo = null;
                                      });
                                      search(
                                          source: 'huggingface',
                                          preset: preset.$1);
                                    },
                        ),
                      ),
                  ],
                ),
              ),
              _buildPublicResults(),
              if (data != null &&
                  llamaModels.length + catalogModels.length > 1) ...[
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final item in _sourceChips.entries)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(item.value),
                            selected: sourceFilter == item.key,
                            onSelected: (_) =>
                                setState(() => sourceFilter = item.key),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final item in gpuTierLabels.entries)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(item.value),
                            selected: tierFilter == item.key,
                            onSelected: (_) =>
                                setState(() => tierFilter = item.key),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final item in taskCategoryLabels.entries)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(item.value),
                            selected: taskFilter == item.key,
                            onSelected: (_) =>
                                setState(() => taskFilter = item.key),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (data?['configured'] == true && visibleLlama.isNotEmpty) ...[
                const SizedBox(height: 6),
                const Text('النماذج المعتمدة على السيرفر'),
                for (final m in visibleLlama) tile(m),
              ],
              if (visibleCatalog.isNotEmpty) ...[
                const SizedBox(height: 6),
                const Text('مكتبة Ollama و Uncensored على السيرفر'),
                for (final m in visibleCatalog) _ollamaTile(m),
              ],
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
}

class _CustomOllamaDialog extends StatefulWidget {
  const _CustomOllamaDialog();

  @override
  State<_CustomOllamaDialog> createState() => _CustomOllamaDialogState();
}

class _CustomOllamaDialogState extends State<_CustomOllamaDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit(bool start) {
    final tag = _controller.text.trim();
    if (tag.isNotEmpty) {
      Navigator.pop(context, (tag: tag, start: start));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('سحب نموذج Ollama بالاسم'),
        content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'وسم النموذج (مثال: dolphin3:8b أو qwen3:14b)',
            hintText: 'hf.co/org/repo-GGUF:Q4_K_M',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('رجوع')),
          TextButton(
              onPressed: () => _submit(false),
              child: const Text('تنزيل فقط')),
          FilledButton(
              onPressed: () => _submit(true),
              child: const Text('تنزيل وتشغيل على السيرفر')),
        ],
      );
}
