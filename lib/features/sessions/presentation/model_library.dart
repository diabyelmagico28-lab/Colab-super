import 'package:flutter/material.dart';
import '../../../core/runtime/extended_model_catalog_data.dart';
import '../../../core/runtime/model_library_data.dart';
import '../../../core/runtime/runtime_sessions.dart';
import 'model_compat.dart';
import 'model_manager.dart';
import 'model_store_filters.dart';

/// Unified offline catalog covering verified GGUF, Ollama, and Uncensored models.
/// Only a connected server may download or run a model. Local estimates are never
/// an availability proof.
class ModelLibrary extends StatefulWidget {
  const ModelLibrary(this.sessions, {super.key});
  final RuntimeSessions sessions;

  static Future<void> open(BuildContext context, RuntimeSessions sessions) {
    final hosts = sessions.hosts.toList(growable: false);
    if (hosts.length == 1)
      return ModelManager.open(context, sessions, hosts.single);
    return Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => ModelLibrary(sessions),
    ));
  }

  @override
  State<ModelLibrary> createState() => _ModelLibraryState();
}

class _ModelLibraryState extends State<ModelLibrary> {
  String query = '';
  String category = 'all';
  String sourceFilter = 'all';
  String tierFilter = 'all';
  String? server;
  bool singleCard = false;
  String sizeFilter = 'all';
  bool guide = false;

  static const sourceLabels = {
    'all': 'الكل',
    'gguf': 'مرجع GGUF',
    'ollama': 'Ollama',
    'uncensored': 'Uncensored',
  };

  static const offlineTierLabels = {
    'all': 'كل الكروت',
    'cpu_small': 'خفيف ≤4GB',
    't4_16g': 'T4 16GB',
    'l4_24g': 'L4 24GB',
    'dual_t4_30g': 'T4×2 30GB',
    'a100_40g': 'A100 40GB+',
  };

  List<Map<String, Object?>> get _allRows {
    final rows = <Map<String, Object?>>[];
    for (final m in modelLibraryRows) {
      final req = (m['requiredMiB'] as int?) ?? 0;
      rows.add({
        ...m,
        'source': 'gguf',
        'runtime': 'llama',
        'uncensored': false,
        'sizeBytes': m['size'],
        'gpuTier': classifyRequiredMiB(req),
        'repoOrTag': m['repo'],
      });
    }
    for (final m in extendedModelCatalogRows) {
      rows.add(m);
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final hosts = widget.sessions.hosts.toList(growable: false);
    final selected = hosts.contains(server) ? server : null;
    final needle = query.toLowerCase();
    final rows = _allRows.where((m) {
      final req = (m['requiredMiB'] as int?) ?? 0;
      final tier = (m['gpuTier'] as String?) ?? classifyRequiredMiB(req);
      final src = (m['source'] as String?) ?? 'gguf';
      final isUnc = m['uncensored'] == true;
      final matchesCategory = category == 'all' || m['category'] == category;
      final matchesSource = sourceFilter == 'all' ||
          (sourceFilter == 'gguf' && src == 'gguf') ||
          (sourceFilter == 'ollama' && src == 'ollama') ||
          (sourceFilter == 'uncensored' && isUnc);
      final matchesTier = tierFilter == 'all' || tier == tierFilter;
      final matchesSingle = !singleCard || req <= 13000;
      final matchesQuery =
          needle.isEmpty || m.values.join(' ').toLowerCase().contains(needle);
      final size = (m['sizeBytes'] as num?) ?? (m['size'] as num?) ?? 0;
      return matchesModelSize(sizeFilter, size) &&
          matchesCategory &&
          matchesSource &&
          matchesTier &&
          matchesSingle &&
          matchesQuery;
    }).toList(growable: false);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('متجر النماذج')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              const Text(
                  'اختر السيرفر لاستكشاف المصادر مباشرة. المقترحات أدناه دليل مرجعي غير متحقق الآن، وليست إثبات إتاحة للتنزيل.'),
              if (hosts.isEmpty)
                const Text('لا يوجد سيرفر متصل. اتصل أولًا لإدارة النماذج.')
              else ...[
                DropdownButton<String>(
                  isExpanded: true,
                  value: selected,
                  hint: const Text('اختر السيرفر'),
                  items: hosts
                      .map((h) => DropdownMenuItem(value: h, child: Text(h)))
                      .toList(),
                  onChanged: (h) => setState(() => server = h),
                ),
                FilledButton(
                  onPressed: selected == null
                      ? null
                      : () {
                          ModelManager.open(context, widget.sessions, selected);
                        },
                  child: const Text('إدارة النماذج على السيرفر المختار'),
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: Icon(guide
                    ? Icons.visibility_off_outlined
                    : Icons.library_books_outlined),
                onPressed: () => setState(() => guide = !guide),
                label: Text(
                    guide ? 'إخفاء الدليل المرجعي' : 'استعراض دليل دون اتصال'),
              ),
              if (guide) ...[
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('local-library-search'),
                  decoration:
                      const InputDecoration(labelText: 'ابحث في النماذج'),
                  onChanged: (v) => setState(() => query = v.trim()),
                ),
                const SizedBox(height: 6),
                ModelStoreFilters(
                  groups: [
                    ModelFilterGroup('source', 'المصدر', sourceLabels,
                        sourceFilter, (v) => setState(() => sourceFilter = v)),
                    ModelFilterGroup('task', 'المهمة', taskCategoryLabels,
                        category, (v) => setState(() => category = v)),
                    ModelFilterGroup(
                        'memory',
                        'ذاكرة الكروت',
                        offlineTierLabels,
                        tierFilter,
                        (v) => setState(() => tierFilter = v)),
                    ModelFilterGroup('size', 'حجم الملفات', modelSizeLabels,
                        sizeFilter, (v) => setState(() => sizeFilter = v)),
                  ],
                  extra: FilterChip(
                    label: const Text('تقدير يناسب كارت 16GB'),
                    selected: singleCard,
                    onSelected: (v) => setState(() => singleCard = v),
                  ),
                ),
                const Text(
                    'تقدير الذاكرة للنموذج وسياق 4096 فقط. القرار الفعلي يعتمد على الكروت الموثوقة والحجز والذاكرة الحرة في السيرفر.'),
                if (rows.isEmpty) const Text('لا توجد نماذج مطابقة'),
                for (final row in rows) _buildCard(row),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(Map<String, Object?> row) {
    final isOllama = row['source'] == 'ollama';
    final isUnc = row['uncensored'] == true;
    final name = row['name'] as String;
    final titleText = isOllama ? '$name · Ollama' : name;
    final sizeBytes = (row['sizeBytes'] as num?) ?? (row['size'] as num?) ?? 0;
    final reqMiB = (row['requiredMiB'] as int?) ?? 0;
    final tier = (row['gpuTier'] as String?) ?? classifyRequiredMiB(reqMiB);
    final summary = row['summaryAr'] as String?;

    return Card(
      child: ExpansionTile(
        title: Text(titleText, textDirection: TextDirection.ltr),
        subtitle: Text(
          '${taskCategoryLabels[row['category']] ?? row['category']} · ${row['quant']} · ${formatBytes(sizeBytes)}\n'
          'VRAM تقديري ${formatMiB(reqMiB)} · ${gpuTierLabel(tier)}'
          '${isUnc ? ' · Uncensored' : ''}\nغير متحقق الآن',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (summary != null && summary.isNotEmpty) ...[
                  Text(summary),
                  const SizedBox(height: 4),
                ],
                SelectableText(
                  isOllama
                      ? 'Ollama: ${row['repoOrTag']}\nترخيص: ${row['license']}'
                      : '${row['baseRepo']}\nGGUF: ${row['repo']}\n${row['revision']}',
                  textDirection: TextDirection.ltr,
                ),
                const Text(
                    'اقتراح غير متحقق الآن. افحص المصدر والملفات على السيرفر قبل التنزيل.'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
