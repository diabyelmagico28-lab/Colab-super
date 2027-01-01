import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../../../core/storage/phone_profile.dart';
import '../../../core/storage/team_store.dart';

class TeamButton extends StatelessWidget {
  const TeamButton(this.owner, {super.key, this.kind});
  final PhoneProfile owner;
  final TeamKind? kind;
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        icon: const Icon(Icons.group_outlined),
        label: const Text('مشاريع مشتركة على الهاتف'),
        onPressed: () async {
          try {
            final root = await getApplicationSupportDirectory();
            if (!context.mounted) return;
            await Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) =>
                    TeamProjects(TeamStore(root, owner), kind: kind)));
          } catch (_) {
            if (context.mounted)
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('تعذّر فتح مساحة الفريق.')));
          }
        },
      );
}

class TeamProjects extends StatefulWidget {
  const TeamProjects(this.store, {super.key, this.kind});
  final TeamStore store;
  final TeamKind? kind;
  @override
  State<TeamProjects> createState() => _TeamProjectsState();
}

class _TeamProjectsState extends State<TeamProjects> {
  TeamStore get store => widget.store;
  List<TeamView> teams = [];
  bool busy = false;
  String? error, savedSource;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh([Future<void> Function()? change]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      savedSource = null;
    });
    try {
      if (change != null) await change();
      teams = await store.list();
    } catch (e) {
      teams = [];
      error = e is TeamConflict
          ? 'تغيّرت العضوية أو النسخة. حدّث القائمة.'
          : 'تعذّر حفظ أو قراءة المشاريع. لم تُمسح البيانات.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _create() async {
    String name = '';
    var kind = widget.kind ?? TeamKind.app;
    final selected = <PhoneProfile>{};
    final ok = await showDialog<bool>(
        context: context,
        builder: (d) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  scrollable: true,
                  title: const Text('مشروع مشترك جديد'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextField(
                        maxLength: 80,
                        decoration: const InputDecoration(
                            labelText: 'اسم المشروع المشترك'),
                        onChanged: (v) => update(() => name = v)),
                    Wrap(children: [
                      for (final k in TeamKind.values)
                        ChoiceChip(
                            label: Text(k == TeamKind.app ? 'تطبيق' : 'فيديو'),
                            selected: k == kind,
                            onSelected: widget.kind == null
                                ? (_) => update(() => kind = k)
                                : null)
                    ]),
                    const Text('اختار مين تدعوه. كل شخص يقبل من ملفه.'),
                    Wrap(spacing: 6, children: [
                      for (final p in PhoneProfile.values)
                        if (p != store.profile)
                          FilterChip(
                              label: Text('مستخدم ${p.number}'),
                              selected: selected.contains(p),
                              onSelected: (v) => update(() {
                                    if (v) {
                                      selected.add(p);
                                    } else {
                                      selected.remove(p);
                                    }
                                  }))
                    ]),
                  ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(d),
                        child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: selected.isEmpty || name.trim().isEmpty
                            ? null
                            : () => Navigator.pop(d, true),
                        child: const Text('إرسال دعوات محلية'))
                  ],
                )));
    if (ok == true && mounted)
      await _refresh(() => store.create(name, kind, selected));
  }

  Future<void> _edit(TeamView t) async {
    var text = t.history.lastOrNull?.text ?? '';
    var saving = false;
    String? issue;
    final done = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (d) => StatefulBuilder(
            builder: (context, update) => PopScope(
                canPop: !saving,
                child: AlertDialog(
                  scrollable: true,
                  title: Text(t.name),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text(
                        'النص متاح لكل أعضاء المشروع. احتفظ بالمفاتيح وروابط الجلسات خارج المسودة. نحفظ آخر 30 نسخة.'),
                    TextFormField(
                        initialValue: text,
                        enabled: !saving,
                        minLines: 5,
                        maxLines: 12,
                        maxLength: 64000,
                        decoration: InputDecoration(
                            labelText: t.kind == TeamKind.app
                                ? 'كود التطبيق أو خطة العمل'
                                : 'السيناريو وترتيب المشاهد',
                            errorText: issue,
                            errorMaxLines: 4),
                        onChanged: (v) => text = v),
                  ]),
                  actions: [
                    TextButton(
                        onPressed: saving ? null : () => Navigator.pop(d),
                        child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: saving
                            ? null
                            : () async {
                                if (text.trim().isEmpty) {
                                  update(() => issue = 'اكتب مسودة أولًا');
                                  return;
                                }
                                update(() => saving = true);
                                try {
                                  await store.publish(t, text);
                                  if (d.mounted) Navigator.pop(d, true);
                                } catch (e) {
                                  if (context.mounted)
                                    update(() {
                                      saving = false;
                                      issue = e is TeamConflict
                                          ? 'تغيّرت النسخة أو العضوية. انسخ تعديلاتك قبل الإغلاق ومراجعة النسخة الجديدة.'
                                          : 'تعذّر الحفظ. النص ما زال هنا.';
                                    });
                                }
                              },
                        child: const Text('حفظ للفريق')),
                  ],
                ))));
    if (mounted && (done == true || issue != null)) await _refresh();
  }

  Future<void> _export(TeamView team, TeamSource source) async {
    if (busy) return;
    await _refresh(() async {
      final root = await getApplicationDocumentsDirectory();
      if (!mounted) return;
      final file = await store.exportSource(team, source.sha256, root);
      if (mounted) {
        savedSource = 'حُفظت نسخة المصدر في ملفات مستخدم ${store.profile.number}: ${file.uri.pathSegments.last}';
      }
    });
  }

  Widget _card(TeamView t) => Card(
      child: Padding(
          padding: const EdgeInsets.all(14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(t.name, style: Theme.of(context).textTheme.titleMedium),
            Text(
                '${t.kind == TeamKind.app ? "تطبيق" : "فيديو"} · المالك ${t.owner}'),
            if (t.invited)
              Wrap(children: [
                FilledButton(
                    onPressed: () => _refresh(() => store.respond(t, true)),
                    child: const Text('قبول الدعوة')),
                TextButton(
                    onPressed: () => _refresh(() => store.respond(t, false)),
                    child: const Text('رفض')),
              ])
            else ...[
              Text('الأعضاء: ${t.members.join("، ")}'),
              if (t.history.isNotEmpty) ...[
                Text('آخر تعديل من مستخدم ${t.history.last.author}'),
                SelectableText(t.history.last.text),
                if (t.history.length > 1)
                  ExpansionTile(title: const Text('نسخ سابقة'), children: [
                    for (final e in t.history.reversed.skip(1))
                      ExpansionTile(
                          title: Text('نسخة ${e.version} · مستخدم ${e.author}'),
                          children: [SelectableText(e.text)])
                  ])
              ],
              if (t.sources.isNotEmpty)
                ExpansionTile(
                  title: const Text('ملفات مصدر مشتركة ZIP'),
                  children: [
                    for (final source in t.sources)
                      ListTile(
                        title: Text(source.name),
                        subtitle: Text('مستخدم ${source.author} · ${source.size} بايت'),
                        trailing: IconButton(
                          tooltip: 'حفظ نسخة المصدر',
                          onPressed: () => _export(t, source),
                          icon: const Icon(Icons.download_outlined),
                        ),
                      ),
                  ],
                ),
              FilledButton.tonal(
                  onPressed: () => _edit(t),
                  child: const Text('تحرير المسودة')),
              if (t.owner == store.profile.number)
                ExpansionTile(title: const Text('إدارة الأعضاء'), children: [
                  for (final p in PhoneProfile.values)
                    if (p != store.profile)
                      ListTile(
                          title: Text('مستخدم ${p.number}'),
                          trailing: TextButton(
                              onPressed: () => _refresh(() => store.membership(
                                  t,
                                  p,
                                  !t.members.contains(p.number) &&
                                      !t.invites.contains(p.number))),
                              child: Text(t.invites.contains(p.number)
                                  ? 'إلغاء الدعوة'
                                  : t.members.contains(p.number)
                                      ? 'إزالة'
                                      : 'دعوة')))
                ]),
            ]
          ])));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text('الفريق · مستخدم ${store.profile.number}'),
            actions: [
              IconButton(
                  onPressed: busy ? null : () => _refresh(),
                  icon: const Icon(Icons.refresh),
                  tooltip: 'تحديث')
            ]),
        body: SafeArea(
            child: AbsorbPointer(
                absorbing: busy,
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  const Text(
                      'تعاون على نفس الهاتف. المسودات ونسخ المصدر اللي تختار تشاركها فقط هي المتاحة للأعضاء. المحادثات والحسابات وحصص التشغيل تفضل خاصة.'),
                  FilledButton.icon(
                      onPressed: _create,
                      icon: const Icon(Icons.group_add),
                      label: const Text('مشروع مشترك جديد')),
                  if (busy) const LinearProgressIndicator(),
                  if (error != null) Text(error!),
                  if (savedSource != null) Text(savedSource!),
                  for (final t in teams)
                    if (widget.kind == null || t.kind == widget.kind) _card(t),
                ]))),
      );
}
