import '../../../core/storage/phone_profile.dart';
import 'package:flutter/material.dart';

import '../../../core/models/workspace_section.dart';
import '../../../core/state/workspace_coordinator.dart';
import '../../../core/widgets/app_bottom_nav.dart';
import '../../agent_factory/presentation/agent_chat_view.dart';
import '../../chat/presentation/home_chat_view.dart';
import '../../extensions/extension_page.dart';
import '../../extensions/extension_backend.dart';
import '../../more/presentation/module_preview_sheet.dart';
import '../../more/presentation/more_grid_view.dart';
import '../../navigation/presentation/app_sidebar_drawer.dart';
import '../../navigation/presentation/workspace_search.dart';
import '../../settings/presentation/settings_sheet.dart';
import '../../sessions/presentation/model_library.dart';
import '../../settings/presentation/stage8_panels.dart';

/// Root workspace shell coordinating all tabs, drawer, settings, and module sheets.
class WorkspaceShell extends StatefulWidget {
  const WorkspaceShell({
    super.key,
    required this.coordinator,
  });

  final WorkspaceCoordinator coordinator;

  @override
  State<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends State<WorkspaceShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  WorkspaceCoordinator get _c => widget.coordinator;

  void _openDrawer() {
    _scaffoldKey.currentState?.openDrawer();
  }

  void _showNotice(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _openModuleById(WorkspaceModuleId id) {
    final module = WorkspaceRegistry.modules.firstWhere((m) => m.id == id);
    _openModule(module);
  }

  void _openModule(WorkspaceModuleItem module) {
    if (module.id == WorkspaceModuleId.customize) {
      _openSettingsSheet();
      return;
    }
    if (module.id == WorkspaceModuleId.modelStore) {
      ModelLibrary.open(context, _c.sessions);
      return;
    }
    if (module.id == WorkspaceModuleId.extensions) {
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ExtensionPage(RuntimeExtensionBackend(_c.sessions))));
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ModulePreviewSheet(
        module: module,
        coordinator: _c,
      ),
    );
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) {
        return ListenableBuilder(
          listenable: _c,
          builder: (context, _) {
            return SettingsSheet(
              isDarkMode: _c.isDarkMode,
              activeGpuCount: _c.gpuPool.onlineGpuNodes.length,
              onToggleTheme: _c.toggleTheme,
              onOpenModule: _openModuleById,
              onOpenNotices: () =>
                  showTaskNotices(context, _c.taskNotices, coordinator: _c),
              onOpenDiagnostics: () => showDiagnostics(context, _c),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        final onlineGpus = _c.gpuPool.onlineGpuNodes.length;
        return Scaffold(
          key: _scaffoldKey,
          drawer: AppSidebarDrawer(
            pinnedModules: _c.pinnedModules,
            conversations: _c.conversations,
            onPin: _c.toggleChatPin,
            onDelete: _c.chat.deleteThread,
            isPinned: _c.isPinned,
            onSelectTab: _c.setTab,
            onNewChat: _c.startNewHomeChat,
            onOpenSettings: _openSettingsSheet,
            onOpenSearch: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => WorkspaceSearch(_c))),
            onSelectConversation: _c.openChat,
            onSelectPinnedModule: _openModule,
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (ProfileScope.maybe(context) case final scope?)
                  Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                          onPressed: scope.leave,
                          icon: const Icon(Icons.switch_account_outlined),
                          label: Text('مستخدم ${scope.owner.number} · تبديل'))),
                ValueListenableBuilder<String?>(
                  valueListenable: _c.storageError,
                  builder: (context, error, _) => error == null
                      ? const SizedBox.shrink()
                      : MaterialBanner(content: Text(error), actions: [
                          TextButton(
                              onPressed: _c.retrySave,
                              child: const Text('حفظ الآن')),
                        ]),
                ),
                RemoteNoticeWarning(
                    statuses: _c.sessions.remoteNotices,
                    open: () => showTaskNotices(context, _c.taskNotices,
                        coordinator: _c)),
                Expanded(
                  child: IndexedStack(
                    index: _c.currentTab,
                    children: [
                      HomeChatView(
                        key: ValueKey((
                          _c.activeProjectId,
                          _c.currentChatId,
                          _c.draftRevision
                        )),
                        workspace: _c,
                        messages: _c.homeMessages,
                        activeGpuCount: onlineGpus,
                        onOpenMenu: _openDrawer,
                        onOpenGpuHub: () =>
                            _openModuleById(WorkspaceModuleId.gpuSessions),
                        onQuickNotice: _showNotice,
                      ),
                      AgentChatView(
                        key: ValueKey(_c.activeProjectId),
                        messages: _c.agentMessages,
                        executionMode: _c.agentConfig.executionMode,
                        onOpenMenu: _openDrawer,
                        onOpenAgentPanel: () =>
                            _openModuleById(WorkspaceModuleId.agentFactory),
                        onSendMessage: (text) async {
                          final project = _c.activeProjectId;
                          final saved = await _c.sendAgentPreviewMessage(text);
                          if (!mounted ||
                              !saved ||
                              _c.activeProjectId != project) return;
                          _showNotice(
                            'تم تسجيل الرسالة محليًا. لفحص المشروع افتح لوحة Super في وضع المراجعة.',
                          );
                        },
                        onQuickNotice: _showNotice,
                      ),
                      MoreGridView(
                        pinnedModuleIds: _c.pinnedModuleIds,
                        onOpenMenu: _openDrawer,
                        onOpenSettings: _openSettingsSheet,
                        onSelectModule: _openModule,
                        onPinModule: (item) {
                          final added = _c.togglePinModule(item);
                          _showNotice(
                            added
                                ? 'تم تثبيت "${item.titleAr}" في القائمة الجانبية.'
                                : 'تم إلغاء تثبيت "${item.titleAr}".',
                          );
                        },
                      ),
                    ],
                  ),
                ),
                AppBottomNav(
                  currentIndex: _c.currentTab,
                  onSelectTab: _c.setTab,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
