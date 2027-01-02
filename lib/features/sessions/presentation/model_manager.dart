import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/runtime/runtime_sessions.dart';
import '../../../core/runtime/session_transport.dart';
import 'model_compat.dart';
import 'model_preflight_dialog.dart';
import 'model_store_filters.dart';

class ModelManager extends StatefulWidget {
  const ModelManager(this.sessions, this.host, {super.key});
  final RuntimeSessions sessions;
  final String host;

  static Future<void> open(
          BuildContext context, RuntimeSessions sessions, String host) =>
      Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => ModelManager(sessions, host),
      ));

  @override
  State<ModelManager> createState() => _ModelManagerState();
}

class _ModelManagerState extends State<ModelManager>
    with WidgetsBindingObserver {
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
  String sizeFilter = 'all';
  String section = 'explore';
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
    'gguf': 'GGUF',
    'huggingface': 'Hugging Face',
    'modelscope': 'ModelScope',
    'ollama': 'Ollama',
    'uncensored': 'Uncensored',
    'installed': 'المثبّتة',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) refresh();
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
      final target = widget.sessions.lookup(widget.host);
      final value =
          await widget.sessions.manage(widget.host, action: action, id: id);
      if (!mounted) return;
      if (widget.sessions.lookup(widget.host) != target) {
        data = null;
        error = 'تغيرت جلسة السيرفر أثناء الطلب. أعد تحديث الحالة.';
        return;
      }
      final prevAction = data?['action'];
      data = value;
      if (value['error'] == null &&
          value['action'] == null &&
          (prevAction != null ||
              ['start', 'install_start', 'download'].contains(action)) &&
          ((value['models'] as List?)
                      ?.any((m) => m is Json && m['present'] == true) ==
                  true ||
              (value['catalog'] as List?)
                      ?.any((m) => m is Json && m['installed'] == true) ==
                  true)) {
        section = 'installed';
      }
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
      final target = widget.sessions.lookup(widget.host);
      final value = await widget.sessions.modelRequest(widget.host, payload);
      if (!mounted) return;
      if (widget.sessions.lookup(widget.host) != target) {
        data = null;
        error = 'تغيرت جلسة السيرفر أثناء الطلب. أعد تحديث الحالة.';
        return;
      }
      data = value;
      if (value['error'] == null &&
          value['action'] == null &&
          const [
            'ollama_start',
            'ollama_install_start',
            'ollama_pull',
            'hf_install_start',
            'hf_download'
          ].contains(payload['action'])) {
        section = 'installed';
      }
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
      public = null;
      if (sourceFilter != 'all' &&
          sourceFilter != 'gguf' &&
          sourceFilter != 'uncensored') sourceFilter = source;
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
    if (target == null || inspectingRepo || waiting || searching) return;
    final request = ++generation;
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
      if (!mounted ||
          expandedRepo != repo ||
          generation != request ||
          widget.sessions.lookup(widget.host) != target) return;
      if (result['id'] != repo ||
          result['source'] != source ||
          result['revision'] is! String ||
          result['variants'] is! List) {
        throw const FormatException('Invalid model metadata');
      }
      for (final v in result['variants'] as List) {
        if (v is! Json ||
            v['file'] is! String ||
            v['name'] is! String ||
            v['size'] is! num ||
            v['requiredMiB'] is! num) {
          throw const FormatException('Invalid variant');
        }
      }
      inspectedRepo = result;
    } catch (_) {
      if (mounted && generation == request)
        searchError = 'تعذّر قراءة ملفات GGUF من المستودع';
    } finally {
      if (mounted && generation == request)
        setState(() => inspectingRepo = false);
    }
  }

  Future<void> openCustomOllamaDialog() async {
    final chosen = await showDialog<({String tag, bool start})>(
      context: context,
      builder: (_) => const _CustomOllamaDialog(),
    );
    if (chosen == null || !mounted) return;
    await confirmOllama(
      chosen.start ? 'ollama_install_start' : 'ollama_pull',
      {'repoOrTag': chosen.tag},
      chosen.start ? 'تحميل وتشغيل على السيرفر' : 'تنزيل فقط',
    );
  }

  Future<Json?> _preflight(String model, String actionLabel, Json payload,
      {bool requiresStart = false}) async {
    final target = widget.sessions.lookup(widget.host);
    if (target == null || !mounted) {
      if (mounted)
        setState(() => error = 'السيرفر غير متصل. أعد الاتصال ثم الفحص.');
      return null;
    }
    final check = widget.sessions.modelRequest(widget.host, {
      'action': 'model_preflight',
      ...payload,
    });
    final decision = await showDialog<Json>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ModelPreflightDialog(
        host: widget.host,
        model: model,
        actionLabel: actionLabel,
        check: check,
        requiresStart: requiresStart,
      ),
    );
    if (!mounted || widget.sessions.lookup(widget.host) != target) return null;
    return decision;
  }

  Future<bool> _confirmDelete(String target) async {
    final decision = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف النموذج من السيرفر؟'),
        content: Text(target, textDirection: TextDirection.ltr),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('حذف الملفات')),
        ],
      ),
    );
    return decision == true && mounted;
  }

  Future<void> confirm(String action, Json entry, String label) async {
    final target = widget.sessions.lookup(widget.host);
    if (action == 'delete') {
      if (await _confirmDelete(entry['id'] as String) &&
          widget.sessions.lookup(widget.host) == target) {
        await refresh(action, entry['id']);
      }
      return;
    }
    final check = await _preflight(
      (entry['name'] ?? entry['id']) as String,
      label,
      {'id': entry['id']},
      requiresStart: action != 'download',
    );
    if (check != null) await refresh(action, entry['id']);
  }

  Future<void> confirmOllama(String action, Json entry, String label) async {
    final tag = entry['repoOrTag'] as String;
    final target = widget.sessions.lookup(widget.host);
    if (action == 'ollama_delete') {
      if (await _confirmDelete(tag) &&
          widget.sessions.lookup(widget.host) == target) {
        await sendExtended({'action': action, 'tag': tag});
      }
      return;
    }
    final check = await _preflight(
        tag,
        label,
        {
          'tag': tag,
          if (action == 'ollama_start') 'installedOnly': true,
        },
        requiresStart: action != 'ollama_pull');
    if (check == null) return;
    await sendExtended(
        {'action': action, 'tag': tag, 'digest': check['digest']});
  }

  Future<void> confirmPublic(String action, Json repo, Json variant) async {
    final info = inspectedRepo;
    if (info == null || info['id'] != repo['id']) return;
    final payload = <String, dynamic>{
      'repo': repo['id'],
      'file': variant['file'],
      'source': info['source'],
      'revision': info['revision'],
    };
    final check = await _preflight(
      variant['name'] as String,
      action == 'hf_install_start' ? 'تحميل وتشغيل على السيرفر' : 'تنزيل فقط',
      payload,
      requiresStart: action == 'hf_install_start',
    );
    if (check != null && info['revision'] == check['revision']) {
      await sendExtended({'action': action, ...payload});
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
    final hasAnyActive = data?['active'] != null || ollama?['active'] != null;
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
                    onPressed: waiting ||
                            error != null ||
                            data == null ||
                            data?['action'] != null
                        ? null
                        : () => sendExtended({'action': 'unload_all'}),
                    icon:
                        const Icon(Icons.cleaning_services_outlined, size: 16),
                    label: const Text('تفريغ الـ VRAM'),
                  ),
                if (driveMounted)
                  FilterChip(
                    label: const Text('حفظ على Google Drive'),
                    selected: usingDrive,
                    onSelected:
                        waiting || data?['action'] != null || hasAnyActive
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
                    onPressed: waiting ||
                            error != null ||
                            data == null ||
                            data?['action'] != null
                        ? null
                        : () => sendExtended(
                            {'action': 'setup_engine', 'engine': 'llama'}),
                    icon: const Icon(Icons.build_circle_outlined, size: 16),
                    label: const Text('تجهيز محرك llama.cpp (CUDA)'),
                  ),
                if (needsOllama)
                  OutlinedButton.icon(
                    onPressed: waiting ||
                            error != null ||
                            data == null ||
                            data?['action'] != null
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
    required num size,
  }) {
    if (sourceFilter == 'gguf' && sourceKey == 'ollama') return false;
    if (sourceFilter == 'huggingface' && sourceKey != 'huggingface')
      return false;
    if (sourceFilter == 'modelscope' && sourceKey != 'modelscope') return false;
    if (sourceFilter == 'ollama' && sourceKey != 'ollama') return false;
    if (sourceFilter == 'uncensored' && !isUncensored) return false;
    if (sourceFilter == 'installed' && !isInstalled) return false;
    if (tierFilter == 'compatible' &&
        !const ['optimal', 'tight', 'multi_gpu'].contains(compat)) {
      return false;
    }
    if (tierFilter != 'all' &&
        tierFilter != 'compatible' &&
        tier != tierFilter) {
      return false;
    }
    if (taskFilter != 'all' && category != taskFilter) return false;
    if (!matchesModelSize(sizeFilter, size)) return false;
    if (section == 'explore' &&
        query.isNotEmpty &&
        !searchText.toLowerCase().contains(query)) {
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
    final compat =
        (m['compatibility'] as String?) ?? (fits ? 'optimal' : 'incompatible');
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
              if (!present)
                const Text('مرشح للتنزيل · يلزم فحص ملفات المصدر أولًا'),
              Text(
                  'حجم الملفات: ${formatBytes(size)} · VRAM تقديري: ${formatMiB((m['requiredMiB'] as num?) ?? 0)}'),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  _compatBadge(compat),
                  if (tier.isNotEmpty)
                    _pill(gpuTierLabel(tier), Colors.blueGrey),
                  _pill(sourceName == 'modelscope' ? 'ModelScope' : 'GGUF',
                      Colors.teal),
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
                    [
                      'start',
                      'download',
                      'install_start',
                      'hf_download',
                      'hf_install_start'
                    ].contains(data!['action']))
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
            if (!installed)
              const Text('مرشح · بيانات الحجم من الدليل حتى التحقق من السجل'),
            Text('VRAM تقديري: ${formatMiB((m['requiredMiB'] as num?) ?? 0)}'),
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
                        ? () =>
                            confirmOllama('ollama_start', m, 'تشغيل على GPU')
                        : null,
                    child: const Text('تشغيل على GPU'),
                  ),
                if (!isActive && !installed)
                  FilledButton(
                    onPressed: idle && ollamaRunning && canFit
                        ? () => confirmOllama('ollama_install_start', m,
                            'تحميل وتشغيل على السيرفر')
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
                        ? () =>
                            confirmOllama('ollama_delete', m, 'حذف من السيرفر')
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
        Text('نتائج $srcLabel • اختر المستودع للتحقق من الملفات قبل التنزيل'),
        TextField(
            decoration: const InputDecoration(
                labelText: 'فلترة بالمهمة أو اللغة أو الضغط أو الترخيص'),
            onChanged: (s) => setState(() => filter = s.toLowerCase().trim())),
        if (public!.isEmpty) const Text('لا توجد نتائج'),
        for (final r in public!)
          if (r.values.join(' ').toLowerCase().contains(filter) &&
              (sourceFilter == 'all' ||
                  sourceFilter == 'gguf' ||
                  sourceFilter == r['source'] ||
                  (sourceFilter == 'uncensored' && r['uncensored'] == true)) &&
              (taskFilter == 'all' || modelCategory(r) == taskFilter))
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
                          const Text(
                              'بيانات الملفات من المصدر · افحص الإتاحة والموارد قبل التنزيل'),
                          if ((inspectedRepo!['variants'] as List).isEmpty)
                            const Text(
                                'لا توجد ملفات GGUF كاملة وموثقة البصمة قابلة للفحص'),
                          if (!llamaConfigured)
                            const Text(
                                'جهّز محرك llama.cpp (CUDA) أعلاه أولًا لبدء تحميل ملفات GGUF على السيرفر.'),
                          for (final v
                              in ((inspectedRepo!['variants'] as List?) ??
                                      const [])
                                  .cast<Json>())
                            if (matchesModelSize(
                                    sizeFilter, (v['size'] as num?) ?? 0) &&
                                (tierFilter != 'compatible' ||
                                    const ['optimal', 'tight', 'multi_gpu']
                                        .contains(v['compatibility'])))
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
                                          _pill('⭐ أفضل تقدير للكرت',
                                              const Color(0xFF1F9D63)),
                                        _compatBadge(
                                            (v['compatibility'] as String?) ??
                                                'unknown'),
                                      ],
                                    ),
                                    Text(
                                        'VRAM تقديري: ${formatMiB((v['requiredMiB'] as num?) ?? 0)}'),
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
                                              ? () => confirmPublic(
                                                  'hf_install_start', r, v)
                                              : null,
                                          child: const Text(
                                              'تحميل وتشغيل على السيرفر'),
                                        ),
                                        TextButton(
                                          onPressed: idle && llamaConfigured
                                              ? () => confirmPublic(
                                                  'hf_download', r, v)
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

  Widget _buildSearchBox() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('search'),
            controller: controller,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              labelText: 'اسم النموذج أو المستودع',
              counterText: '',
              suffixIcon: PopupMenuButton<String>(
                tooltip: 'مصطلحات البحث',
                onSelected: (value) {
                  controller.text = value;
                  setState(() {
                    query = value;
                    generation++;
                    searching = false;
                    inspectingRepo = false;
                    public = null;
                    inspectedRepo = null;
                    expandedRepo = null;
                  });
                  search(source: 'huggingface', preset: value);
                },
                itemBuilder: (_) => [
                  for (final preset in _quickPresets)
                    PopupMenuItem(value: preset.$1, child: Text(preset.$2))
                ],
              ),
            ),
            maxLength: 100,
            onChanged: (value) => setState(() {
              generation++;
              searching = false;
              inspectingRepo = false;
              searchError = null;
              filter = '';
              query = value.trim().toLowerCase();
              public = null;
              inspectedRepo = null;
              expandedRepo = null;
            }),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              OutlinedButton(
                onPressed: waiting ||
                        searching ||
                        query.isEmpty ||
                        data?['action'] != null
                    ? null
                    : () => search(source: 'huggingface'),
                child: const Text('بحث Hugging Face'),
              ),
              OutlinedButton(
                onPressed: waiting ||
                        searching ||
                        query.isEmpty ||
                        data?['action'] != null
                    ? null
                    : () => search(source: 'modelscope'),
                child: const Text('بحث ModelScope'),
              ),
              TextButton(
                onPressed: waiting || data?['action'] != null
                    ? null
                    : openCustomOllamaDialog,
                child: const Text('سحب نموذج Ollama بالاسم'),
              ),
            ],
          ),
        ],
      );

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
          isInstalled:
              m['present'] == true || ((m['received'] as num?) ?? 0) > 0,
          sourceKey: (m['source'] as String?) ?? 'huggingface',
          size: (m['size'] as num?) ?? 0,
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
          size: (m['sizeBytes'] as num?) ?? 0,
          searchText: m.values.join(' '),
        ))
          m,
    ];

    final running = data?['ollama']?['running'] == true;
    final configured = data?['configured'] == true;
    final installedSection = section == 'installed';
    final guide = section == 'resources';
    final visibleStored = visibleLlama.where((m) =>
        installedSection ==
        (m['present'] == true || ((m['received'] as num?) ?? 0) > 0));
    final visibleOllama = visibleCatalog
        .where((m) => installedSection == (m['installed'] == true));
    final summary = data?['gpuSummary'] as Json?;
    final storage = data?['storage'] as Json?;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('متجر النماذج'),
          actions: [
            IconButton(
              tooltip: 'تحديث',
              onPressed: waiting ? null : () => refresh(),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('مدير النماذج · ${widget.host}',
                        style: Theme.of(context).textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    Text(
                      summary != null && storage != null
                          ? 'ذاكرة متاحة ${formatMiB((summary["usableMiB"] as num?) ?? 0)} · قرص ${formatBytes((storage["diskFreeBytes"] as num?) ?? 0)}'
                          : 'التنزيل على السيرفر المختار فقط، لا على الهاتف.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                            value: 'explore',
                            label: Text('استكشاف'),
                            icon: Icon(Icons.storefront_outlined, size: 16)),
                        ButtonSegment(
                            value: 'installed',
                            label: Text('المثبتة'),
                            icon: Icon(Icons.download_done, size: 16)),
                        ButtonSegment(
                            value: 'resources',
                            label: Text('الموارد'),
                            icon: Icon(Icons.memory, size: 16)),
                      ],
                      selected: {section},
                      onSelectionChanged: (selected) => setState(() {
                        section = selected.single;
                        if (sourceFilter == 'installed' &&
                            section != 'installed') sourceFilter = 'all';
                      }),
                    ),
                  ],
                ),
              ),
              if (waiting || searching) const LinearProgressIndicator(),
              if (searchError != null)
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(searchError!)),
              if (error != null)
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(error!)),
              if (data?['error'] != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                      'فشلت العملية · ${modelErrorMessage(data!["error"])}'),
                ),
              if (data?['action'] != null)
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _buildProgressCard()),
              Expanded(
                child: ListView(
                  key: ValueKey('model-store-$section'),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                  children: [
                    if (guide) ...[
                      _buildGpuBar(),
                      _buildEngineSetupBanner(),
                    ] else ...[
                      if (!installedSection) ...[
                        if (!configured || !running)
                          Card(
                            child: ListTile(
                              leading:
                                  const Icon(Icons.settings_suggest_outlined),
                              title: const Text('تجهيز المحركات على السيرفر'),
                              subtitle: const Text(
                                  'راجع الجاهزية والقرص والكروت قبل التنزيل'),
                              trailing: const Icon(Icons.chevron_left),
                              onTap: () =>
                                  setState(() => section = 'resources'),
                            ),
                          ),
                        _buildSearchBox(),
                      ],
                      ModelStoreFilters(groups: [
                        ModelFilterGroup(
                            'source',
                            'المصدر',
                            _sourceChips,
                            sourceFilter,
                            (v) => setState(() => sourceFilter = v)),
                        ModelFilterGroup('task', 'المهمة', taskCategoryLabels,
                            taskFilter, (v) => setState(() => taskFilter = v)),
                        ModelFilterGroup(
                            'memory',
                            'توافق الكروت',
                            gpuTierLabels,
                            tierFilter,
                            (v) => setState(() => tierFilter = v)),
                        ModelFilterGroup('size', 'حجم الملفات', modelSizeLabels,
                            sizeFilter, (v) => setState(() => sizeFilter = v)),
                      ]),
                      if (!installedSection) _buildPublicResults(),
                      if (visibleStored.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                            installedSection
                                ? 'ملفات GGUF على السيرفر'
                                : 'GGUF · مرشحات من الدليل',
                            style: Theme.of(context).textTheme.titleMedium),
                        for (final m in visibleStored) tile(m),
                      ],
                      if (visibleOllama.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                            installedSection
                                ? 'نماذج Ollama المثبتة'
                                : 'Ollama · مرشحات من الدليل',
                            style: Theme.of(context).textTheme.titleMedium),
                        for (final m in visibleOllama) _ollamaTile(m),
                      ],
                      if (visibleStored.isEmpty &&
                          visibleOllama.isEmpty &&
                          (installedSection || public == null))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Center(
                              child: Text(installedSection
                                  ? 'لا توجد نماذج مثبتة مطابقة للفلاتر.'
                                  : 'لا توجد مرشحات مطابقة. ابحث في المصادر أو راجع جاهزية المحركات.')),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
              onPressed: () => _submit(false), child: const Text('تنزيل فقط')),
          FilledButton(
              onPressed: () => _submit(true),
              child: const Text('تنزيل وتشغيل على السيرفر')),
        ],
      );
}
