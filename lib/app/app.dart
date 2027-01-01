import '../core/storage/phone_profile.dart';
import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'package:crypto/crypto.dart';
import '../core/runtime/notebook_pairing.dart';
import '../core/runtime/profile_pairing.dart';
import '../features/sessions/presentation/notebook_pair_dialog.dart';
import '../features/sessions/presentation/model_manager.dart';
import '../features/browser/presentation/browser_tabs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../core/state/workspace_coordinator.dart';
import '../core/storage/workspace_storage.dart';
import '../core/theme/app_theme.dart';
import '../features/shell/presentation/workspace_shell.dart';

class ColabSuperApp extends StatefulWidget {
  const ColabSuperApp({super.key, this.storage, this.pairingInbox});
  final WorkspaceStorage? storage;
  final ProfilePairingInbox<PhoneProfile>? pairingInbox;

  @override
  State<ColabSuperApp> createState() => _ColabSuperAppState();
}

class _ColabSuperAppState extends State<ColabSuperApp>
    with WidgetsBindingObserver {
  late final WorkspaceCoordinator _coordinator;
  final _navigator = GlobalKey<NavigatorState>();
  NotebookGrant? _pendingPairing;
  ProfilePairingRequest<PhoneProfile>? _profileRequest;
  StreamSubscription<void>? _pairingSubscription;
  String? _lastGrantHash;
  bool _presentingPairing = false;

  @override
  void initState() {
    super.initState();
    _coordinator = WorkspaceCoordinator(
      owner: ProfileScope.read(context),
      storage: widget.storage ?? InMemoryWorkspaceStorage(),
    );
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isIOS || Platform.isAndroid) {
      _coordinator.sessions.restore();
    }
    final initial = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
    if (ProfileScope.maybe(context) == null) _acceptLink(initial);
    _pairingSubscription = widget.pairingInbox?.changes.listen(
      (_) => _receiveProfilePairing(),
    );
    _receiveProfilePairing();
  }

  void _receiveProfilePairing() {
    final inbox = widget.pairingInbox;
    if (!mounted || inbox == null) return;
    final owner = _coordinator.owner;
    final previous = _profileRequest;
    if (previous != null && !inbox.isCurrent(previous, owner)) {
      _profileRequest = null;
      _pendingPairing = null;
    }
    final error = inbox.takeError(owner);
    if (error != null) _pairingError(error);
    if (_presentingPairing) return;
    final request = inbox.take(owner);
    if (request == null) return;
    _profileRequest = request;
    _pendingPairing = request.grant;
    _schedulePairing();
  }

  void _pairingError(String message) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _navigator.currentContext;
      if (mounted && c != null) {
        ScaffoldMessenger.maybeOf(
          c,
        )?.showSnackBar(SnackBar(content: Text(message)));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (Platform.isIOS || Platform.isAndroid) _coordinator.sessions.restore();
      _receiveProfilePairing();
      _schedulePairing();
    }
  }

  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async =>
      _acceptLink(routeInformation.uri.toString());

  bool _acceptLink(String raw) {
    if (!raw.toLowerCase().startsWith('colabsuper:')) return false;
    // A legacy deep link has no owner or request ID. Never attribute it
    // to the current profile after switching or restarting.
    if (!mounted) return true;
    if (ProfileScope.maybe(context) != null) {
      final c = _navigator.currentContext;
      if (c != null)
        ScaffoldMessenger.maybeOf(c)?.showSnackBar(
          const SnackBar(
            content: Text(
              'رابط بلا هوية مستخدم. استخدم مسح QR أو لصق رمز الربط من ملفك.',
            ),
          ),
        );
      return true;
    }
    try {
      final grant = NotebookGrant.parseLink(raw);
      final fingerprint = sha256.convert(utf8.encode(grant.code)).toString();
      if (fingerprint == _lastGrantHash || _presentingPairing) return true;
      _lastGrantHash = fingerprint;
      _pendingPairing = grant;
      _schedulePairing();
    } catch (_) {
      // A malformed app link is consumed, never treated as a Navigator route.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _navigator.currentContext;
        if (mounted && c != null)
          ScaffoldMessenger.maybeOf(c)?.showSnackBar(
            const SnackBar(
              content: Text('رابط ربط غير صالح أو غير مطابق للنسخة.'),
            ),
          );
      });
    }
    return true;
  }

  void _schedulePairing() {
    if (_pendingPairing == null || _presentingPairing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_showPairing());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _showPairing() async {
    final grant = _pendingPairing;
    final request = _profileRequest;
    bool valid() =>
        mounted &&
        (request == null ||
            widget.pairingInbox?.isCurrent(request, _coordinator.owner) ==
                true);
    if (!valid()) {
      _pendingPairing = null;
      _profileRequest = null;
      return;
    }
    final c = _navigator.currentContext;
    final state = WidgetsBinding.instance.lifecycleState;
    if (grant == null ||
        c == null ||
        _presentingPairing ||
        !mounted ||
        (state != null && state != AppLifecycleState.resumed)) return;
    _pendingPairing = null;
    _profileRequest = null;
    _presentingPairing = true;
    try {
      if (Platform.isIOS) {
        try {
          await BrowserBridge.call('dismissNotebookSafari', '');
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.maybeOf(c)?.showSnackBar(
              const SnackBar(
                content: Text(
                  'إذا بقي الدفتر ظاهرًا اضغط تم للعودة إلى تأكيد الربط.',
                ),
              ),
            );
          }
        }
      }
      if (!valid() || !c.mounted) return;
      final paired = await showDialog<bool>(
        context: c,
        barrierDismissible: false,
        builder: (_) => NotebookPairDialog(
          _coordinator.sessions,
          grant,
          confirmProfile: request != null,
          canRedeem: valid,
        ),
      );
      if (paired == true &&
          valid() &&
          c.mounted &&
          _coordinator.sessions.hosts.contains(grant.host)) {
        // Like the earlier workflow, take the user directly to the actual
        // connected host's model manager, not an optimistic offline catalog.
        await showDialog<void>(
          context: c,
          builder: (_) => ModelManager(_coordinator.sessions, grant.host),
        );
      }
    } finally {
      _presentingPairing = false;
      if (mounted) _receiveProfilePairing();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pairingSubscription?.cancel();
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
          navigatorKey: _navigator,
          initialRoute: '/',
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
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
            child: WorkspaceShell(coordinator: _coordinator),
          ),
        );
      },
    );
  }
}
