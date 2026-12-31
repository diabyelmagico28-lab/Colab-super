import 'package:flutter/material.dart';
import '../../../core/runtime/browser_session.dart';
import '../../../core/runtime/remote_article.dart';
import '../../../core/state/workspace_coordinator.dart';
import 'dart:async';
import '../../../core/runtime/browser_research.dart';

class BrowserAgent extends StatefulWidget {
  const BrowserAgent(this.c, this.tab, {super.key});
  final WorkspaceCoordinator c;
  final BrowserTab tab;
  @override
  State<BrowserAgent> createState() => _BrowserAgentState();
}

class _BrowserAgentState extends State<BrowserAgent>
    with WidgetsBindingObserver {
  final input = TextEditingController();
  late final int version;
  late final String project;
  String action = 'read', notice = '', page = '';
  String? server;
  bool waiting = false;
  static const actions = {
    'live': 'Browser Use · تصفح ديناميكي حي (معزول)',
    'interactive': 'Browser Use · تفاعل وتحليل صور',
    'remote': 'Browser Use · بحث على السيرفر',
    'explore': 'بحث ذاتي عبر مواقع مختارة',
    'research': 'بحث تلقائي في روابط الصفحة',
    'read': 'قراءة نص الصفحة هنا',
    'summary': 'إرسال النص المعروض للسيرفر لتلخيصه',
    'scroll': 'تمرير لأسفل',
    'open': 'فتح رابط HTTPS',
    'search': 'بحث عبر Google',
    'click': 'نقر رابط بنفس الموقع بعنوانه الكامل',
    'type': 'كتابة في حقل بحث وحيد'
  };
  bool get current {
    final d = widget.c.chatDeck, t = widget.tab;
    return mounted &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true &&
        widget.c.activeProjectId == project &&
        d.visible &&
        d.tabs.isNotEmpty &&
        d.current == t &&
        !t.closed &&
        !t.profile.isIsolated &&
        t.pageVersion == version &&
        t.status == 'ready';
  }

  RemoteArticle? reader;
  bool ocr = false;
  bool get interactive => action == 'interactive';
  bool get live => action == 'live';
  bool get remote => live || interactive || action == 'remote';
  bool get multi => remote || action == 'explore';
  bool get browsing => multi || action == 'research';
  List<Article> candidates = [];
  final allowed = <String>{};
  final results = <Excerpt>[];
  final liveNotices = <String, LiveReadNotice>{};
  BrowserResearch? research;
  bool reading = false;
  void stop() {
    research?.stopped = true;
    if (remote) {
      unawaited(reader?.stop());
      return;
    }
    if (reading || multi && research != null)
      unawaited(widget.tab.agent('abort', '', version).then<void>((_) {},
          onError: (Object e) {
        if (mounted)
          setState(
              () => notice = 'لم يتأكد إيقاف التحميل. تم إلغاء بقية الخطوات.');
      }));
  }

  Future<void> explore() async {
    final tab = widget.tab, h = server;
    if (waiting || h == null) return;
    if (!current) {
      setState(() => notice = 'تغيّر التبويب أو المشروع. افتح الأداة مجددًا.');
      return;
    }
    final target = widget.c.sessions.lookup(h);
    if (target == null) return;
    setState(() {
      waiting = true;
      notice = '';
      results.clear();
      liveNotices.clear();
    });
    try {
      if (candidates.isEmpty) {
        final raw = await tab.agent(multi ? 'sources' : 'links', '', version);
        if (!current) return;
        candidates = publicArticles(raw, tab.host, multiple: multi);
        if (candidates.isEmpty) notice = 'لا توجد روابط عامة مؤهلة في الصفحة.';
        return;
      }
      if (remote)
        reader = RemoteArticle(target.api, target.epoch,
            interactive: interactive,
            ocr: ocr,
            live: live,
            vision: live && ocr,
            onLiveNotice: (url, diagnostic) {
              if (mounted && current) {
                setState(() => liveNotices[url] = diagnostic);
              }
            });
      final mission = BrowserResearch(target.api, target.epoch,
          () => current && widget.c.sessions.lookup(h) == target && server == h,
          (url) async {
        if (remote) return reader!.read(url);
        reading = true;
        try {
          return await tab.agent(multi ? 'explore' : 'article', url, version);
        } finally {
          reading = false;
        }
      });
      research = mission;
      await (multi ? mission.explore : mission.run)(
          input.text.trim(),
          candidates.where((c) => allowed.contains(c.url)).toList(),
          (result) => setState(() => results.add(result)));
      if (mounted && current && !mission.stopped)
        notice = liveNotices.values.any((d) => d.partial)
            ? 'انتهت المهمة بنتائج غير مكتملة (${results.length} مصادر لها مقتطفات).'
            : 'اكتملت قراءة ${results.length} مصادر.';
    } catch (_) {
      notice = remote
          ? 'توقفت القراءة البعيدة. راجع تفعيل Browser Use والمواقع المسموحة على السيرفر.'
          : 'توقفت المهمة. راجع الاتصال والصفحة والمصادر المقروءة قبل محاولة جديدة.';
    } finally {
      await reader?.stop();
      reader = null;
      if (!remote &&
          multi &&
          research != null &&
          !research!.stopped &&
          current) {
        try {
          await tab.agent('abort', '', version);
        } catch (_) {
          notice = 'تعذر تأكيد مسح نطاق المهمة. أعد فتح التبويب.';
        }
      }
      research = null;
      if (mounted) setState(() => waiting = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) stop();
  }

  @override
  void initState() {
    super.initState();
    version = widget.tab.pageVersion;
    project = widget.c.activeProjectId;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    stop();
    input.dispose();
    super.dispose();
  }

  Future<void> run() async {
    if (browsing) {
      await explore();
      return;
    }
    final t = widget.tab, h = server;
    if (waiting || h == null) return;
    final target = widget.c.sessions.lookup(h);
    if (!current || target == null) {
      setState(() => notice = 'تغيّر التبويب أو الاتصال. افتح الأداة مجددًا.');
      return;
    }
    final value = input.text.trim(), step = browserStepId(), op = action;
    setState(() {
      waiting = true;
      notice = '';
    });
    try {
      if (['open', 'click'].contains(op) && !BrowserBridge.valid(value))
        throw const FormatException();
      if (['search', 'type'].contains(op) && value.isEmpty)
        throw const FormatException();
      if (op == 'summary' && page.isEmpty) throw const FormatException();
      final r = await target.api.request('agent/browser', body: {
        'action': op,
        'step': step,
        'profile': t.profile.id,
        'epoch': target.epoch,
        'text': op == 'summary' ? page : ''
      }).timeout(const Duration(seconds: 12));
      if (!current ||
          widget.c.sessions.lookup(h) != target ||
          r['step'] != step ||
          r['action'] != op ||
          r['epoch'] != target.epoch) throw const FormatException();
      if (op == 'summary') {
        final text = r['summary'] as String;
        if (text.length > 900 || text.split('\n').any((s) => !page.contains(s)))
          throw const FormatException();
        notice = 'مقتطفات من ${t.host}\n$text';
      } else if (op == 'search' || op == 'open') {
        final url = op == 'open'
            ? value
            : Uri.https('www.google.com', '/search', {'q': value}).toString();
        await t.command('load', url);
        if (mounted) Navigator.pop(context);
      } else {
        final answer = await t.agent(op, value, version);
        if (!current) return;
        if (op == 'read') {
          page = answer;
          notice = 'المصدر ${t.host}';
        } else {
          notice = 'تم تنفيذ الخطوة داخل الصفحة. راجع النتيجة.';
        }
      }
    } catch (_) {
      notice = 'تعذّر تأكيد الخطوة. راجع الصفحة والاتصال قبل إعادة المحاولة.';
    } finally {
      if (mounted)
        setState(() {
          waiting = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text('Super · ${widget.tab.host}'),
          content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
                'خطوة واحدة لكل موافقة. لا تكتب بيانات دخول. نص الموقع غير موثوق.'),
            if (widget.c.sessions.hosts.isEmpty)
              const Text('اربط سيرفرًا أولًا.'),
            for (final h in widget.c.sessions.hosts)
              ChoiceChip(
                  label: Text(h),
                  selected: h == server,
                  onSelected:
                      waiting ? null : (_) => setState(() => server = h)),
            DropdownButton<String>(
                value: action,
                isExpanded: true,
                items: [
                  for (final e in actions.entries)
                    DropdownMenuItem(value: e.key, child: Text(e.value))
                ],
                onChanged: waiting
                    ? null
                    : (v) => setState(() {
                          action = v!;
                          ocr = false;
                          input.clear();
                          candidates = [];
                          allowed.clear();
                          results.clear();
                          liveNotices.clear();
                          notice = '';
                        })),
            if (['open', 'search', 'type', 'click'].contains(action))
              TextField(controller: input, enabled: !waiting, maxLength: 500),
            if (browsing) ...[
              if (live) ...[
                const Text(
                    'قراءة موقع عام حي على سيرفر Linux مع عزل شبكة Chromium. لا حسابات أو نماذج أو إرسال بيانات. النطاقات المسموحة تُضبط في السيرفر.'),
                CheckboxListTile(
                    value: ocr,
                    title: const Text(
                        'السماح بالرؤية الدلالية الاختيارية عند تعذر النص (حد أقصى استدعاءان؛ قد تستهلك رصيدًا)'),
                    onChanged: waiting
                        ? null
                        : (v) => setState(() => ocr = v == true)),
              ] else if (interactive) ...[
                const Text(
                    'نسخة مؤقتة بلا اتصال مباشر بالموقع. تسمح بتشغيل السكربتات المضمّنة ونقرتين لإظهار المزيد لكل صفحة. لا تسجيل دخول أو إرسال نماذج.'),
                CheckboxListTile(
                    value: ocr,
                    title: const Text(
                        'تحليل اللون والسطوع واستخراج النص (OCR) من صورتين ظاهرتين على السيرفر'),
                    onChanged: waiting
                        ? null
                        : (v) => setState(() => ocr = v == true)),
              ] else if (remote)
                const Text(
                    'قراءة عامة على سيرفر خاص مُجهّز بـ Browser Use. تُرسل الروابط والهدف للسيرفر، بدون كوكيز الهاتف أو تشغيل سكربتات الموقع.'),
              if (candidates.isEmpty)
                const Text(
                    'اعرض روابط الموقع الحالي محليًا لتحديد نطاق القراءة.'),
              if (candidates.isNotEmpty) ...[
                TextField(
                    controller: input,
                    enabled: !waiting,
                    maxLength: 200,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'هدف البحث')),
                if (remote)
                  const Text(
                      'تسمح بقراءة حتى ٦ صفحات من المواقع المحددة بما فيها روابط داخلية. لا تسجيل دخول أو إرسال نماذج.')
                else if (multi)
                  const Text(
                      'تسمح بقراءة حتى ٦ صفحات عامة من المواقع المحددة، بما فيها روابط داخلها يختارها الوكيل. تُرسل العناوين والهدف والمقتطفات للسيرفر. القراءة بدون كوكيز وتتطلب سماح الموقع. لا تسجيل دخول أو إرسال نماذج.')
                else
                  const Text(
                      'سيستقبل السيرفر المختار هدف البحث وعناوين الروابط المحددة ومقتطفات من ٣ صفحات كحد أقصى. اختر الصفحات العامة فقط.'),
                for (final item in candidates)
                  CheckboxListTile(
                      value: allowed.contains(item.url),
                      title: Text(item.title),
                      subtitle:
                          Text(item.url, textDirection: TextDirection.ltr),
                      onChanged: waiting
                          ? null
                          : (v) => setState(() {
                                if (v == true) {
                                  allowed.add(item.url);
                                } else {
                                  allowed.remove(item.url);
                                }
                              })),
                for (final entry in liveNotices.entries)
                  if (entry.value.partial || entry.value.visionNotice.isNotEmpty)
                    LiveBrowserWarning(entry.key, entry.value),
                for (final result in results)
                  SelectableText('${result.url}\n${result.text}'),
              ]
            ] else
              Text(actions[action]!),
            if (waiting) const LinearProgressIndicator(),
            SelectableText(notice),
            if (page.isNotEmpty && !browsing) SelectableText(page)
          ])),
          actions: [
            TextButton(
                onPressed: () {
                  stop();
                  Navigator.pop(context);
                },
                child: const Text('إيقاف وإغلاق')),
            FilledButton(
                onPressed: waiting ||
                        server == null ||
                        (browsing &&
                            candidates.isNotEmpty &&
                            (allowed.isEmpty || input.text.trim().isEmpty))
                    ? null
                    : run,
                child: Text(browsing
                    ? (candidates.isEmpty
                        ? 'عرض الروابط'
                        : 'أوافق على البحث المحدد')
                    : 'أوافق على الخطوة'))
          ]);
}


/// UI-only diagnostic panel. Never included in citations or research summaries.
class LiveBrowserWarning extends StatelessWidget {
  const LiveBrowserWarning(this.url, this.diagnostic, {super.key});
  final String url;
  final LiveReadNotice diagnostic;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(Uri.tryParse(url)?.host ?? '', textDirection: TextDirection.ltr),
      if (diagnostic.partial)
        Text(
          diagnostic.warning,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      if (diagnostic.visionNotice.isNotEmpty)
        SelectableText(
          'ملاحظة الرؤية (ليست نص المصدر)\n${diagnostic.visionNotice}',
        ),
    ],
  );
}
