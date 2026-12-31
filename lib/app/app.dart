import 'dart:io';
import '../features/browser/presentation/browser_tabs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../core/state/workspace_coordinator.dart';
import '../core/storage/workspace_storage.dart';
import '../core/theme/app_theme.dart';
import '../features/shell/presentation/workspace_shell.dart';

class ColabSuperApp extends StatefulWidget {
  const ColabSuperApp({super.key, this.storage});
  final WorkspaceStorage? storage;

  @override
  State<ColabSuperApp> createState() => _ColabSuperAppState();
}

class _ColabSuperAppState extends State<ColabSuperApp>
    with WidgetsBindingObserver {
  late final WorkspaceCoordinator _coordinator;

  @override
  void initState() {
    super.initState();
    _coordinator = WorkspaceCoordinator(
      storage: widget.storage ?? InMemoryWorkspaceStorage(),
    );
    if (Platform.isIOS || Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      _coordinator.sessions.restore();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _coordinator.sessions.restore();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _coordinator.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _coordinator,
      builder: (context, _) {
        return MaterialApp(
          title: 'Colab Super',
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          supportedLocales: const [
            Locale('ar'),
            Locale('en'),
          ],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: _coordinator.themeMode,
          home: BrowserHost(
              coordinator: _coordinator,
              child: WorkspaceShell(coordinator: _coordinator)),
        );
      },
    );
  }
}
