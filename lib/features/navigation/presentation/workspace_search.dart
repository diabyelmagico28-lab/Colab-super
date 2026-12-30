import 'package:flutter/material.dart';
import '../../../core/widgets/arabic_menu.dart';

import '../../../core/state/workspace_coordinator.dart';

String normalizeSearch(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'[ً-ٰٟـ]'), '')
    .replaceAll(RegExp('[أإآٱ]'), 'ا')
    .replaceAll('ى', 'ي')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

class WorkspaceSearch extends StatefulWidget {
  const WorkspaceSearch(this.workspace, {super.key});
  final WorkspaceCoordinator workspace;

  @override
  State<WorkspaceSearch> createState() => _WorkspaceSearchState();
}

class _WorkspaceSearchState extends State<WorkspaceSearch> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final workspace = widget.workspace;
    bool matches(String value) => normalizeSearch(value).contains(query);
    final results = <Widget>[];
    void open(VoidCallback action) {
      Navigator.of(context).pop();
      action();
    }

    final projects = {for (final p in workspace.projects) p.id: p};
    for (final p in projects.values) {
      if (matches('${p.name} ${p.description} ${p.repoSlug}')) {
        results.add(ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(p.name),
          subtitle: const Text('فتح المشروع'),
          onTap: () => open(() {
            workspace.setActiveProject(p.id);
            workspace.setTab(0);
          }),
        ));
      }
    }
    for (final c in workspace.conversations) {
      final project = projects[c.projectId]!;
      String? excerpt;
      if (query.isNotEmpty) {
        for (final m in workspace.history(c.id).reversed) {
          if (matches(m.text)) {
            excerpt = m.text;
            break;
          }
        }
      }
      if (excerpt == null && !matches(c.title) && !matches(project.name))
        continue;
      results.add(ListTile(
        leading: const Icon(Icons.chat_bubble_outline),
        title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text([project.name, if (excerpt != null) excerpt].join(' · '),
            maxLines: 2, overflow: TextOverflow.ellipsis),
        onTap: () => open(() => workspace.openChat(c)),
      ));
    }
    if (query.isNotEmpty &&
        workspace.agentMessages.any((m) => matches(m.text))) {
      results.add(ListTile(
        leading: const Icon(Icons.auto_awesome_outlined),
        title: const Text('الوكيل Super'),
        onTap: () => open(() => workspace.setTab(1)),
      ));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('البحث في مساحة العمل')),
      body: SafeArea(
          child: Column(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            contextMenuBuilder: arabicMenu,
            autofocus: true,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'المحادثات والرسائل والمشروعات',
              border: OutlineInputBorder(),
            ),
            onChanged: (text) => setState(() => query = normalizeSearch(text)),
          ),
        ),
        Expanded(
            child: results.isEmpty
                ? const Center(child: Text('لا توجد نتائج مطابقة'))
                : ListView(children: results)),
      ])),
    );
  }
}
