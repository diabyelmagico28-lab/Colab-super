import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app.dart';
import 'core/storage/phone_profile.dart';
import 'core/storage/file_workspace_storage.dart';
import 'core/storage/workspace_storage.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(ProfileHome(
      open: (owner) async => FileWorkspaceStorage.open(
          owner.directory(await getApplicationSupportDirectory()))));
}

class ProfileHome extends StatefulWidget {
  const ProfileHome({super.key, required this.open});
  final Future<WorkspaceStorage> Function(PhoneProfile) open;
  @override
  State<ProfileHome> createState() => _ProfileHomeState();
}

class _ProfileHomeState extends State<ProfileHome> {
  PhoneProfile? current;
  bool closing = false;
  WorkspaceStorage? active;
  Future<void> leave() async {
    if (closing) return;
    if (active == null) {
      setState(() => current = null);
      return;
    }
    setState(() => closing = true);
    try {
      await active!.save();
      if (mounted && active!.error.value == null) {
        active = null;
        current = null;
      }
    } catch (_) {
      active?.error.value = 'تعذّر حفظ الملف. أعد المحاولة قبل التبديل.';
    } finally {
      if (mounted) setState(() => closing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = current;
    if (owner != null) {
      return ProfileScope(
          key: ValueKey(owner),
          owner: owner,
          leave: leave,
          child: AbsorbPointer(
              absorbing: closing,
              child: WorkspaceBootstrap(open: () async {
                final storage = await widget.open(owner);
                if (mounted && current == owner) active = storage;
                return storage;
              })));
    }
    return MaterialApp(
        debugShowCheckedModeBanner: false,
        initialRoute: '/',
        home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
                body: SafeArea(
                    child: Center(
                        child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.people_outline, size: 48),
                const SizedBox(height: 16),
                const Text('مين بيستخدم الهاتف؟',
                    style:
                        TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final profile in PhoneProfile.values)
                        FilledButton.tonal(
                            onPressed: () => setState(() => current = profile),
                            child: Text('مستخدم ${profile.number}')),
                    ]),
                const SizedBox(height: 20),
                const Text(
                    'الملف 1 يحتفظ ببيانات النسخة السابقة. الأرقام للفصل بدون كلمة مرور. راجع حسابك في Google أو Kaggle قبل التشغيل، فقد يحتفظ المتصفح بحساب سابق.',
                    textAlign: TextAlign.center),
              ]),
            ))))));
  }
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
                        if (ProfileScope.maybe(context) case final scope?)
                          GestureDetector(
                              onTap: scope.leave,
                              child: const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Text('اختيار مستخدم آخر'))),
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
