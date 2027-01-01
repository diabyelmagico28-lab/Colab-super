import 'package:flutter/material.dart';
import '../../../core/runtime/model_library_data.dart';
import '../../../core/runtime/runtime_sessions.dart';
import 'model_manager.dart';

/// Catalog metadata is available offline. Only a connected server may own,
/// download or run a model. Local estimates are never an availability proof.
class ModelLibrary extends StatefulWidget {
  const ModelLibrary(this.sessions, {super.key});
  final RuntimeSessions sessions;

  @override
  State<ModelLibrary> createState() => _ModelLibraryState();
}

class _ModelLibraryState extends State<ModelLibrary> {
  String query = '';
  String category = 'all';
  String? server;
  bool singleCard = false;

  static const categories = {
    'all': 'الكل',
    'coding': 'برمجة',
    'chat': 'محادثة',
    'reasoning': 'تفكير',
  };

  @override
  Widget build(BuildContext context) {
    final hosts = widget.sessions.hosts.toList(growable: false);
    final selected = hosts.contains(server) ? server : null;
    final rows = modelLibraryRows.where((m) =>
        (category == 'all' || m['category'] == category) &&
        (!singleCard || (m['requiredMiB'] as int) <= 13000) &&
        m.values.join(' ').toLowerCase().contains(query.toLowerCase()));
    return AlertDialog(
      title: const Text('مكتبة النماذج المحلية'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
              'تصفّح المكتبة دون إنترنت. التنزيل والتشغيل على السيرفر المتصل فقط، ولا يتم تنزيل أي نموذج تلقائيًا.'),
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
                      // The live manager is authoritative and requests explicit
                      // confirmations before any model download/delete/start.
                      showDialog<void>(
                        context: context,
                        builder: (_) => ModelManager(widget.sessions, selected),
                      );
                    },
              child: const Text('إدارة النماذج على السيرفر المختار'),
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('local-library-search'),
            decoration: const InputDecoration(labelText: 'ابحث في النماذج'),
            onChanged: (v) => setState(() => query = v.trim()),
          ),
          Wrap(
            spacing: 4,
            children: [
              for (final item in categories.entries)
                ChoiceChip(
                  label: Text(item.value),
                  selected: category == item.key,
                  onSelected: (_) => setState(() => category = item.key),
                ),
            ],
          ),
          FilterChip(
            label: const Text('تقدير يناسب كارت 16GB'),
            selected: singleCard,
            onSelected: (v) => setState(() => singleCard = v),
          ),
          const Text(
              'تقدير الذاكرة للنموذج وسياق 4096 فقط. القرار الفعلي يعتمد على الكروت الموثوقة والحجز والذاكرة الحرة في السيرفر.'),
          if (rows.isEmpty) const Text('لا توجد نماذج مطابقة'),
          for (final row in rows)
            Card(
              child: ExpansionTile(
                title: Text(row['name'] as String,
                    textDirection: TextDirection.ltr),
                subtitle: Text(
                  '${categories[row['category']]} · ${row['quant']} · ${((row['size'] as int) / 1073741824).toStringAsFixed(2)} GiB\n'
                  'VRAM تقديري ${((row['requiredMiB'] as int) / 1024).toStringAsFixed(1)} GiB · ${row['license']}',
                ),
                children: [
                  SelectableText('${row['baseRepo']}\nGGUF: ${row['repo']}\n${row['revision']}',
                      textDirection: TextDirection.ltr),
                  const Text(
                      'Metadata موثقة. لا يُعتبر النموذج منزلًا أو مجربًا من مجرد ظهوره.'),
                ],
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق')),
      ],
    );
  }
}
