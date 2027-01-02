import '../../../core/storage/phone_profile.dart';
import 'verified_download.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import '../../../core/runtime/session_transport.dart';

String patErrorMessageAr(String? code) {
  switch (code) {
    case 'pat_not_configured':
      return 'لم يُضَف COLAB_GITHUB_PAT في أسرار Colab/Kaggle بعد.';
    case 'build_repo_not_set':
      return 'أضف COLAB_GITHUB_BUILD_REPO (مثل user/my-app-builds) في أسرار Colab/Kaggle.';
    case 'build_repo_must_be_separate':
      return 'مستودع البناء يجب أن يكون مستودعًا عامًا منفصلًا عن Colab-super.';
    case 'build_repo_not_found':
      return 'تعذر العثور على مستودع البناء أو لا يملك الـ PAT صلاحية الوصول إليه.';
    case 'build_repo_not_public_writable':
      return 'مستودع البناء يجب أن يكون عامًا (Public) وغير مؤرشف وبصلاحية كتابة (push).';
    case 'build_repo_empty_init_readme':
      return 'مستودع البناء فارغ؛ أنشئ ملف README.md فيه أولًا لتفعيل الفرع الرئيسي.';
    case 'pat_invalid_or_insufficient_scope':
      return 'رمز GitHub PAT غير صالح أو ينقصه صلاحية repo/workflow.';
    default:
      return 'تعذر الربط عبر GitHub PAT؛ راجع الأسرار وإعدادات المستودع.';
  }
}

class AccountPanel extends StatefulWidget {
  const AccountPanel(this.call, {super.key});
  final Future<Json> Function(String, Json) call;
  @override
  State<AccountPanel> createState() => _AccountPanelState();
}

class _AccountPanelState extends State<AccountPanel> {
  Json? device, account, workspace, file, plan, result;
  Json target = {};
  List<Json> rows = [];
  List<String> requests = [];
  String? notice, operation;
  String search = '';
  bool busy = false, more = false, push = false, buildOk = false, dirty = false;
  int page = 1;
  final source = TextEditingController(),
      examples = TextEditingController(),
      path = TextEditingController();
  @override
  void dispose() {
    for (final entry in [source, examples, path]) {
      entry.dispose();
    }
    super.dispose();
  }

  void clearFile() {
    file = null;
    source.clear();
    examples.clear();
    path.clear();
    dirty = false;
  }

  void reset() {
    device = account = workspace = result = plan = null;
    operation = null;
    rows = [];
    requests = [];
    target = {};
    search = '';
    clearFile();
  }

  Future<void> run(String verb, [Json fields = const {}]) async {
    if (busy) return;
    final previous = plan;
    final oldResult = result;
    setState(() {
      busy = true;
      notice = null;
      plan = null;
      result = null;
      push = false;
      buildOk = false;
    });
    try {
      if (verb == 'download') {
        notice = await verifiedDownload(
            oldResult!,
            (chunk) => widget.call('Account', {
                  'handle': device!['handle'],
                  'verb': 'download',
                  'workspace': workspace!['workspace'],
                  ...chunk
                }),
            () => mounted,
            owner: ProfileScope.read(context));
        result = oldResult;
        return;
      }
      final r = verb == 'start'
          ? await widget.call('Device', {})
          : verb == 'pat'
              ? await widget.call('Pat', {})
              : verb == 'logic'
                  ? await widget.call('Logic', fields)
                  : await widget.call('Account', {
                      'handle': device!['handle'],
                      'verb': verb,
                      if (workspace != null) 'workspace': workspace!['workspace'],
                      ...fields
                    });
      if (!mounted) return;
      switch (verb) {
        case 'pat':
          if (r['connected'] == true) {
            device = {'handle': r['handle']};
            account = {'login': r['login'], 'user': r['user']};
            workspace = r['workspace'] as Json?;
            notice = 'تم الربط عبر GitHub PAT وجاهز للمصنع.';
          } else {
            notice = patErrorMessageAr(r['error'] as String?);
          }
        case 'start':
          if (r['url'] != 'https://github.com/login/device' ||
              !RegExp(r'^[A-Z0-9]{4}-[A-Z0-9]{4}$').hasMatch(r['code']))
            throw const FormatException();
          device = r;
        case 'poll':
          if (r['wait'] != null) {
            notice = 'التفويض لسه معلّق. انتظر ${r["wait"]} ثانية.';
          } else {
            if (r['login'] is! String || r['user'] is! int)
              throw const FormatException();
            account = r;
          }
        case 'disconnect':
          if (r['disconnected'] != true) throw const FormatException();
          reset();
          notice = 'تم فصل الحساب.';
        case 'installations':
        case 'repos':
        case 'branches':
          rows = List<Json>.from(r['rows']);
          more = r['more'] == true;
          page = fields['page'] ?? 1;
          operation = verb;
          target = Map.of(fields)..remove('page');
          search = '';
          workspace = null;
          clearFile();
          requests = [];
        case 'select':
        case 'refresh':
        case 'discard':
        case 'stage':
          if (r['repo'] != (fields['repo'] ?? workspace?['repo']) ||
              r['branch'] != (fields['branch'] ?? workspace?['branch']) ||
              (verb == 'select' && r['base'] != fields['sha']))
            throw const FormatException();
          if (r['requests'] != null)
            requests = List<String>.from(r['requests']);
          workspace = r;
          rows = [];
          operation = null;
          search = '';
          clearFile();
          if ((r['conflicts'] as List).isNotEmpty)
            notice = 'فيه تعارضات. راجع كل ملف قبل الإرسال.';
        case 'diagnose':
          if (r['sha'] != workspace!['base'] ||
              r['request'] != fields['request'] ||
              r['issues'] is! List) throw const FormatException();
          result = {...oldResult!, ...r};
          notice = 'راجع مواضع الخطأ. الفحص المحلي لا يثبت نجاح البناء.';
        case 'correct':
          if (r['sha'] != workspace!['base'] ||
              r['request'] != fields['request'] ||
              r['path'] != fields['path'] ||
              r['after'] != 0 ||
              r['before'] != 1) throw const FormatException();
          file = r;
          source.text = r['source'];
          examples.clear();
          dirty = true;
          notice =
              'تم إثبات الخطأ وفحص التصحيح نحويًا. راجع الفرق ثم اعتمد المسودة قبل طلب رفع وبناء جديدين.';
        case 'open':
          if (r['path'] != fields['path'] || r['version'] is! String)
            throw const FormatException();
          file = r;
          source.text = r['source'] ?? '';
          dirty = false;
          examples.clear();
        case 'logic':
          if (r['before'] is! int ||
              r['before'] < 1 ||
              r['after'] != 0 ||
              r['source'] is! String) throw const FormatException();
          source.text = r['source'];
          dirty = true;
          notice =
              'فشل ${r["before"]} قبل الإصلاح، ونجحت ${r["cases"]} حالات بعده. راجع الاقتراح.';
        case 'preview':
          if (r['base'] != workspace!['base'] ||
              r['repo'] != workspace!['repo'] ||
              r['branch'] != workspace!['branch'] ||
              r['user'] != account!['user'] ||
              r['action'] != 'push' ||
              (r['push'] as String).length != 64 ||
              (r['auto'] == true && (r['build'] as String).length != 64) ||
              (r['diff'] as String).isEmpty) throw const FormatException();
          plan = r;
        case 'send':
        case 'status':
          if (r['request'] != fields['request'] ||
              r['repo'] != workspace!['repo'] ||
              r['user'] != account!['user'] ||
              (verb != 'status' && r['base'] != workspace!['base']) ||
              r['branch'] != workspace!['branch'])
            throw const FormatException();
          result = r;
      }
    } on HttpException catch (e) {
      if (e.message == 'HTTP 410') {
        reset();
        notice = 'انتهت الجلسة. أعد الربط.';
      } else if (e.message == 'HTTP 409') {
        notice =
            'تغيّر المرجع أو تعذرت مطابقة سياسة التغيير. حدّث الفرع وراجع التعارضات.';
      } else if (e.message == 'HTTP 422') {
        notice = 'تعذر إثبات إصلاح وحيد بالأمثلة. لم يتغيّر الملف.';
      } else {
        notice =
            'تعذر إتمام العملية. راجع التفويض وإعداد GitHub App على السيرفر.';
      }
    } catch (_) {
      notice = 'تعذر التحقق من الاستجابة.';
    } finally {
      if (verb == 'send' && result == null) {
        notice =
            'النتيجة غير محسومة. تابع طلب ${previous?["request"]} دون تكراره.';
      }
      if (verb == 'disconnect' && device != null) {
        final previousDevice = device;
        reset();
        device = previousDevice;
        account = {'login': 'بانتظار إلغاء التفويض'};
        notice =
            'تعذر تأكيد الإلغاء. حاول الفصل تاني أو راجع التطبيقات المصرح بها في GitHub.';
      }
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  void repair() {
    try {
      final rows = examples.text.trim().split('\n').map((line) {
        final pair = line.split('->');
        if (pair.length != 2) throw const FormatException();
        final expected = pair.last.trim();
        return <Object>[
          ...pair.first.split(',').map((v) => int.parse(v.trim())),
          switch (expected) {
            'true' => true,
            'false' => false,
            _ => int.parse(expected)
          }
        ];
      }).toList();
      run('logic', {'source': source.text, 'examples': rows});
    } catch (_) {
      setState(() => notice = 'اكتب كل مثال بالطريقة الموضحة.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = workspace, f = file, p = plan, r = result;
    Widget button(String label, VoidCallback action) =>
        OutlinedButton(onPressed: busy ? null : action, child: Text(label));
    Widget code(String text) =>
        SelectableText(text, textDirection: TextDirection.ltr);
    Widget filter(String key) => TextField(
        key: ValueKey(key),
        enabled: !busy,
        decoration: const InputDecoration(labelText: 'بحث في القائمة المعروضة'),
        onChanged: (v) => setState(() => search = v.toLowerCase()));
    const states = {
      'committed': 'تم تسجيل التغييرات',
      'waiting': 'بانتظار التشغيل',
      'uncertain': 'نتيجة غير محسومة',
      'rejected': 'رُفض الإرسال',
      'failed': 'فشل التشغيل',
      'success': 'نجح التشغيل'
    };
    return Column(children: [
      if (device == null) ...[
        button('ربط حساب GitHub', () => run('start')),
        button('ربط سريع بـ GitHub PAT', () => run('pat')),
      ],
      if (device != null) ...[
        if (account == null) ...[
          const Text(
              'افتح الرابط الرسمي في متصفحك وأدخل الكود بنفسك. ما تشاركش الكود مع حد.'),
          code('https://github.com/login/device\n${device!["code"]}'),
          button('تحقق من التفويض', () => run('poll')),
        ] else ...[
          Text('GitHub · ${account!["login"]}'),
          if (!dirty && (w == null || (w['changed'] as List).isEmpty))
            button('عرض التثبيتات', () => run('installations')),
          if (operation != null) ...[
            filter('$operation-$page'),
            if (rows.isEmpty) const Text('لا توجد نتائج متاحة لهذا الحساب.'),
            for (final row in rows.where(
                (v) => v['name'].toString().toLowerCase().contains(search)))
              if (operation == 'installations')
                button('حساب ${row["name"]}',
                    () => run('repos', {'installation': row['id']}))
              else if (operation == 'repos')
                button(
                    'مستودع ${row["name"]}',
                    () => run('branches', {
                          ...target,
                          'repoPage': page,
                          'repoId': row['id'],
                          'repo': row['name']
                        }))
              else
                button(
                    'فرع ${row["name"]}',
                    () => run('select',
                        {...target, 'branch': row['name'], 'sha': row['sha']})),
            if (page > 1)
              button('السابق',
                  () => run(operation!, {...target, 'page': page - 1})),
            if (more)
              button('التالي',
                  () => run(operation!, {...target, 'page': page + 1}))
          ],
          if (w != null) ...[
            code('${w["repo"]} · ${w["branch"]}\n${w["base"]}'),
            const Text(
                'المسودات مؤقتة على السيرفر. إغلاق اللوحة أو فصل الحساب قد يضيّعها.'),
            if (f == null) ...[
              button('تحديث الفرع وفحص التعارضات', () => run('refresh')),
              for (final name in w['changed'])
                Wrap(children: [
                  button(
                      '${w["conflicts"].contains(name) ? "حل تعارض" : "مراجعة"} $name',
                      () => run('open', {'path': name})),
                  button('استبعاد $name', () => run('discard', {'path': name}))
                ]),
              if (w['changed'].isNotEmpty &&
                  w['conflicts'].isEmpty &&
                  w['writable'] == true)
                button('معاينة كل التغييرات', () => run('preview')),
              if (w['writable'] != true) const Text('متاح للقراءة فقط.'),
              if (p == null) ...[
                filter(w['workspace']),
                for (final name in List<String>.from(w['paths'])
                    .where((v) => v.toLowerCase().contains(search))
                    .take(30))
                  button('ملف $name', () => run('open', {'path': name})),
                TextField(
                    controller: path,
                    enabled: !busy,
                    decoration: const InputDecoration(
                        labelText: 'مسار ملف جديد أو موجود')),
                button('فتح المسار',
                    () => run('open', {'path': path.text.trim()})),
              ]
            ] else ...[
              code(f['path']),
              if (f['check'] != null) code(f['remote']),
              if (f['conflict'] == true) ...[
                const Text('قبل التعديل'),
                code(f['original'] ?? 'غير موجود'),
                const Text('النسخة الواردة'),
                code(f['remote'] ?? 'محذوف'),
                const Text(
                    'ادمج التغييرات هنا أو استبعد مسودتك لاستخدام النسخة الواردة.')
              ],
              TextField(
                  controller: source,
                  enabled: !busy,
                  minLines: 3,
                  maxLines: 14,
                  textDirection: TextDirection.ltr,
                  onChanged: (_) => setState(() {
                        dirty = true;
                        notice = null;
                      })),
              if (f['path'].endsWith('.py') || f['path'].endsWith('.dart')) ...[
                const Text(
                    'دالة Python حسابية بشروط، أو دالة Dart بمقارنة أو شرط يُرجع عددًا صحيحًا. أدخل ٣ أمثلة على الأقل، مثال 18 -> true'),
                TextField(
                    key: const ValueKey('cases'),
                    controller: examples,
                    enabled: !busy,
                    minLines: 3,
                    maxLines: 6,
                    textDirection: TextDirection.ltr),
                button('اختبار واقتراح إصلاح منطقي', repair)
              ],
              button(
                  f['conflict'] == true
                      ? 'اعتماد الدمج محليًا'
                      : 'اعتماد المسودة محليًا',
                  () => run('stage', {
                        'path': f['path'],
                        'version': f['version'],
                        'source': source.text,
                        'resolve': f['conflict']
                      })),
              if (f['remote'] != null)
                button(
                    'تجهيز الحذف للمراجعة',
                    () => run('stage', {
                          'path': f['path'],
                          'version': f['version'],
                          'source': null,
                          'resolve': f['conflict']
                        })),
              button('رجوع دون حفظ المحرر', () => setState(clearFile))
            ],
            if (p != null) ...[
              code(p['diff']),
              CheckboxListTile(
                  title: const Text('أوافق على رفع الفرق بالكامل'),
                  value: push,
                  onChanged: (v) => setState(() => push = v!)),
              if (p['auto'] == true)
                CheckboxListTile(
                    title: const Text('أوافق على البناء التلقائي'),
                    value: buildOk,
                    onChanged: (v) => setState(() => buildOk = v!)),
              if (push && (p['auto'] != true || buildOk))
                button('إرسال التغييرات', () {
                  requests = [p['request'], ...requests];
                  run('send', {
                    for (final k in ['request', 'push', 'build']) k: p[k]
                  });
                }),
              button('إلغاء المعاينة', () => setState(() => plan = null))
            ],
            if (r != null)
              SelectableText(
                  '${states[r["state"]] ?? "حالة غير معروفة"}\n${r["sha"]}'),
            if (r != null && r['state'] == 'success')
              button('تنزيل الملف بعد التحقق', () => run('download')),
            if (r != null && r['state'] == 'failed' && f == null) ...[
              if (r['sha'] != w['base'])
                const Text(
                    'حدّث الفرع ثم تابع الطلب مرة أخرى لمطابقة الإصدار الفاشل.')
              else
                button('تحليل فشل التشغيل',
                    () => run('diagnose', {'request': r['request']})),
              if (r['issues'] != null) ...[
                for (final name in r['failed']) Text('خطوة غير ناجحة • $name'),
                if (r['issues'].isEmpty)
                  const Text('لم يُحدّد السجل موضعًا آمنًا للإصلاح.'),
                for (final issue in r['issues'])
                  Wrap(children: [
                    button('فتح ${issue["path"]} • ${issue["line"]}',
                        () => run('open', {'path': issue['path']})),
                    if (issue['path'].endsWith('.py') ||
                        issue['path'].endsWith('.dart'))
                      button(
                          'اقتراح وفحص ${issue["path"]}',
                          () => run('correct', {
                                'request': r['request'],
                                'path': issue['path'],
                                'line': issue['line']
                              }))
                  ])
              ]
            ],
            for (final key in requests)
              button('متابعة $key', () => run('status', {'request': key}))
          ]
        ],
        button('فصل حساب GitHub', () => run('disconnect'))
      ],
      if (busy) const LinearProgressIndicator(),
      if (notice != null) SelectableText(notice!)
    ]);
  }
}
