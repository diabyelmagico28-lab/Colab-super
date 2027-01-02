import 'package:flutter/material.dart';

/// Compact collapsible filters, leaving space for model cards on a phone.
class ModelStoreFilters extends StatelessWidget {
  const ModelStoreFilters({
    super.key,
    required this.groups,
    this.extra,
  });

  final List<ModelFilterGroup> groups;
  final Widget? extra;

  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.symmetric(vertical: 6),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: const ValueKey('model-store-filters'),
          leading: const Icon(Icons.tune),
          title: const Text('تصفية النماذج'),
          subtitle: Text(
              groups
                  .where((group) => group.value != 'all')
                  .map((group) => group.labels[group.value] ?? group.value)
                  .join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          children: [
            for (final group in groups) ...[
              InputDecorator(
                decoration: InputDecoration(labelText: group.title),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: ValueKey('model-filter-${group.id}'),
                    value: group.value,
                    isExpanded: true,
                    items: [
                      for (final item in group.labels.entries)
                        DropdownMenuItem(
                          value: item.key,
                          child:
                              Text(item.value, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) group.onChanged(value);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (extra != null) extra!,
            TextButton(
              onPressed: () {
                for (final group in groups) {
                  group.onChanged('all');
                }
              },
              child: const Text('مسح الفلاتر'),
            ),
          ],
        ),
      );
}

class ModelFilterGroup {
  const ModelFilterGroup(
      this.id, this.title, this.labels, this.value, this.onChanged);
  final String id;
  final String title;
  final Map<String, String> labels;
  final String value;
  final ValueChanged<String> onChanged;
}
