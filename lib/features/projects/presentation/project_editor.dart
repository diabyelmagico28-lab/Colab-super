import 'package:flutter/material.dart';
import '../../../core/widgets/arabic_menu.dart';

import '../../../core/models/chat_models.dart';
import '../../../core/state/workspace_coordinator.dart';

Future<void> editProject(BuildContext context, WorkspaceCoordinator workspace,
    [ProjectSpace? original]) async {
  var name = original?.name ?? '';
  var description = original?.description ?? '';
  String? error;
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        scrollable: true,
        title: Text(original == null ? 'مشروع جديد' : 'تعديل المشروع'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextFormField(
            contextMenuBuilder: arabicMenu,
            autofocus: true,
            initialValue: name,
            maxLength: 80,
            decoration:
                InputDecoration(labelText: 'اسم المشروع', errorText: error),
            onChanged: (value) => name = value,
          ),
          TextFormField(
            contextMenuBuilder: arabicMenu,
            initialValue: description,
            maxLines: 3,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'الوصف'),
            onChanged: (value) => description = value,
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(
            onPressed: () {
              if (workspace.saveProject(name, description,
                  original: original)) {
                Navigator.pop(context);
              } else {
                update(() => error = 'اكتب اسمًا غير مكرر');
              }
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    ),
  );
}
