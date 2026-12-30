import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app.dart';
import 'core/storage/file_workspace_storage.dart';
import 'core/storage/workspace_storage.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(WorkspaceBootstrap(
      open: () async =>
          FileWorkspaceStorage.open(await getApplicationSupportDirectory())));
}

class WorkspaceBootstrap extends StatefulWidget {
  const WorkspaceBootstrap({super.key, required this.open});
  final Future<WorkspaceStorage> Function() open;

  @override
  State<WorkspaceBootstrap> createState() => _WorkspaceBootstrapState();
}

class _WorkspaceBootstrapState extends State<WorkspaceBootstrap> {
  late Future<WorkspaceStorage> _storage = widget.open();

  @override
  Widget build(BuildContext context) => FutureBuilder<WorkspaceStorage>(
        future: _storage,
        builder: (context, result) {
          if (result.hasData) return ColabSuperApp(storage: result.requireData);
          return Directionality(
            textDirection: TextDirection.rtl,
            child: Material(
              child: Center(
                child: result.hasError
                    ? Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text('تعذّر فتح بياناتك المحلية. لم يتم مسحها.'),
                        GestureDetector(
                          onTap: () => setState(() {
                            _storage = widget.open();
                          }),
                          child: const Padding(
                            padding: EdgeInsets.all(18),
                            child: Text('إعادة المحاولة'),
                          ),
                        ),
                      ])
                    : const CircularProgressIndicator(),
              ),
            ),
          );
        },
      );
}
