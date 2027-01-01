import '../../../core/storage/phone_profile.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/runtime/browser_session.dart';
import '../../../core/runtime/kaggle_jobs.dart';
import 'official_jupyter_panel.dart';

/// Separate record from live-session credentials. Never use plaintext storage.
class KaggleJobVault {
  KaggleJobVault({this.owner = PhoneProfile.one});
  final PhoneProfile owner;
  String get _key => owner.key('colab_super.kaggle_jobs.v1');
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      storageNamespace: 'colab_super_kaggle_jobs',
    ),
  );
  Future<String?> read() => _storage.read(key: _key);
  Future<void> write(String value) => _storage.write(key: _key, value: value);
  Future<void> clear() => _storage.delete(key: _key);
}

class OfficialNotebookPanel extends StatelessWidget {
  const OfficialNotebookPanel({super.key});

  Future<void> _openEditor(BuildContext context, String site) async {
    try {
      await BrowserBridge.call('safari', site);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(
            const SnackBar(content: Text('تعذر فتح الدفتر الرسمي.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'الدفاتر المجانية · بدون نفق',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          FilledButton.icon(
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (_) => const KaggleJobsDialog(),
            ),
            icon: const Icon(Icons.play_circle_outline),
            label: const Text('Kaggle · تشغيل مهمة'),
          ),
          OutlinedButton.icon(
            onPressed: () => _openEditor(context, 'colab'),
            icon: const Icon(Icons.open_in_browser),
            label: const Text('فتح Colab المجاني'),
          ),
          OutlinedButton.icon(
            onPressed: () => _openEditor(context, 'colab-notebook'),
            icon: const Icon(Icons.play_circle_outline),
            label: const Text('فتح دفتر النماذج داخل Colab'),
          ),
          OutlinedButton.icon(
            onPressed: () => _openEditor(context, 'kaggle'),
            icon: const Icon(Icons.edit_note),
            label: const Text('Kaggle · محرر الدفتر'),
          ),
          OutlinedButton.icon(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const OfficialJupyterDialog(),
            ),
            icon: const Icon(Icons.link),
            label: const Text('Kaggle · اختبار الربط المباشر'),
          ),
          const Text(
            'للاختبار اختر CPU فقط. إذا تعذر الربط، استخدم الدفتر داخل Kaggle. '
            'للمحررات الخارجية افتح Run ثم Kaggle Jupyter Server. '
            'هذا المسار الرسمي للمحرر ولا يربط جلسة GPU حية داخل التطبيق.',
          ),
          const Text(
            'Kaggle: مهام دفعة خاصة لها بداية ونهاية، لا شات حي. '
            'Colab: تشغيل تفاعلي في المتصفح، وليس سيرفرًا متصلًا بالتطبيق. '
            'زر ربط سيرفر مخصص لبوابة تملكها وبيئة تسمح به. '
            'المواقع الرسمية تُفتح في متصفح النظام خارج ملفات المتصفح المعزول.',
          ),
          const Divider(),
        ],
      );
}

class KaggleJobsDialog extends StatefulWidget {
  const KaggleJobsDialog({super.key, this.api, this.vault});
  final KaggleJobsApi? api;
  final KaggleJobVault? vault;

  @override
  State<KaggleJobsDialog> createState() => _KaggleJobsDialogState();
}

class _KaggleJobsDialogState extends State<KaggleJobsDialog> {
  late final KaggleJobsApi api;
  late final KaggleJobVault vault;
  final tokenInput = TextEditingController();
  final script = TextEditingController(text: KaggleJobsApi.diagnosticScript);
  String? _secret, owner, notice, preview;
  KaggleJob? job;
  KaggleJobState? jobState;
  KaggleOutputs? outputs;
  bool busy = true, remember = false, gpu = false, saved = false;
  Timer? _timer;
  int _checks = 0;

  @override
  void initState() {
    super.initState();
    api = widget.api ?? KaggleJobsApi();
    vault = widget.vault ?? KaggleJobVault(owner: ProfileScope.read(context));
    unawaited(_restore());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _secret = null;
    tokenInput.dispose();
    script.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final text = await vault.read();
      if (text == null) return;
      final json = jsonDecode(text) as Map<String, dynamic>;
      final credential = json['credential'] as String;
      final restoredOwner = await api.authenticate(credential);
      if (restoredOwner != json['owner']) {
        throw const KaggleFailure('auth');
      }
      final restoredJob = json['job'] == null
          ? null
          : KaggleJob.fromJson(json['job'] as Map<String, dynamic>);
      if (restoredJob != null && restoredJob.owner != restoredOwner) {
        throw const KaggleFailure('auth');
      }
      if (!mounted) return;
      _secret = credential;
      owner = restoredOwner;
      job = restoredJob;
      saved = remember = true;
      if (job != null) {
        try {
          await _check();
        } catch (_) {
          if (mounted)
            notice =
                'تم ربط الحساب، لكن تعذر تأكيد حالة المهمة السابقة. تحقق منها قبل تشغيل أخرى.';
        }
      }
      _startTimer();
    } catch (_) {
      if (mounted)
        notice =
            'تعذر استعادة الاتصال الآمن. اربط الحساب مرة أخرى أو امسح البيانات المحفوظة.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _persist() async {
    if (!remember || _secret == null || owner == null) return;
    await vault.write(
      jsonEncode({'credential': _secret, 'owner': owner, 'job': job?.toJson()}),
    );
    saved = true;
  }

  Future<void> _perform(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await operation();
    } on KaggleFailure catch (e) {
      if (mounted)
        notice = switch (e.code) {
          'auth' => 'تعذر التحقق من الحساب أو الصلاحية. راجع توكن Kaggle.',
          'quota' => 'حد الاستخدام أو الرصيد المجاني لا يسمح بالطلب الآن.',
          'missing' =>
            'لم تظهر المهمة بعد أو لا توجد صلاحية. تحقق من Kaggle قبل إعادة التشغيل.',
          'timeout' ||
          'unconfirmed' =>
            'لم نتأكد من نتيجة الطلب. تحقق من حالة المهمة قبل محاولة جديدة.',
          'size' => 'النتيجة كبيرة للمعاينة. افتح المخرجات على Kaggle.',
          'invalid' =>
            'الكود أو البيانات غير صالحة؛ لا تضع أي مفاتيح داخل الكود.',
          'notComplete' => 'لم تكتمل المهمة بعد.',
          _ => 'تعذر تنفيذ الطلب. تحقق من الشبكة والحالة في Kaggle.',
        };
    } catch (_) {
      if (mounted)
        notice =
            'تعذر إتمام العملية أو حفظها بأمان. لم تتم إعادة الطلب تلقائيًا.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _connect() => _perform(() async {
        final credential = tokenInput.text.trim();
        final user = await api.authenticate(credential);
        if (!mounted) return;
        _secret = credential;
        owner = user;
        job = null;
        jobState = null;
        outputs = null;
        preview = null;
        tokenInput.clear();
        if (remember)
          await _persist();
        else {
          await vault.clear();
          saved = false;
        }
      });

  Future<void> _forget() => _perform(() async {
        await vault.clear();
        if (!mounted) return;
        _timer?.cancel();
        tokenInput.clear();
        _secret = owner = null;
        job = null;
        jobState = null;
        outputs = null;
        preview = null;
        saved = remember = false;
        notice = 'تم مسح بيانات الربط المحلية. أي مهمة بعيدة لم تُلغَ.';
      });

  Future<void> _submit() => _perform(() async {
        final credential = _secret;
        final user = owner;
        if (credential == null ||
            user == null ||
            (job != null && jobState?.terminal != true)) return;
        final source = script.text;
        if (source.trim().isEmpty ||
            utf8.encode(source).length > 65536 ||
            source.contains(credential)) throw const KaggleFailure('invalid');
        final next = KaggleJobsApi.newJob(user);
        // Record intended job before network write. A timeout cannot trigger a
        // duplicate job; the reference stays available for status/website review.
        final previous = job;
        final previousState = jobState;
        final previousOutputs = outputs;
        final previousPreview = preview;
        job = next;
        jobState = KaggleJobState.unknown;
        outputs = null;
        preview = null;
        try {
          await _persist();
        } catch (_) {
          // No request has been sent; it is safe to restore the local prior view.
          job = previous;
          jobState = previousState;
          outputs = previousOutputs;
          preview = previousPreview;
          rethrow;
        }
        if (!mounted) return;
        await api.submit(credential, next, source, gpu: gpu);
        if (!mounted) return;
        jobState = KaggleJobState.queued;
        notice = 'قبل Kaggle طلب التشغيل. في انتظار نتيجة فعلية.';
        _startTimer();
      });

  Future<void> _check() async {
    final credential = _secret;
    final current = job;
    if (credential == null || current == null) return;
    final state = await api.status(credential, current);
    if (!mounted || current != job) return;
    jobState = state;
    if (state.terminal) _timer?.cancel();
    if (state == KaggleJobState.complete) {
      outputs = await api.outputs(credential, current);
      if (!mounted) return;
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _checks = 0;
    if (job == null || jobState?.terminal == true) return;
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted || ++_checks > 60 || jobState?.terminal == true) {
        _timer?.cancel();
        return;
      }
      if (!busy) unawaited(_perform(_check));
    });
  }

  String stateLabel(KaggleJobState? state) => switch (state) {
        KaggleJobState.queued => 'في قائمة الانتظار',
        KaggleJobState.running => 'جارٍ التنفيذ',
        KaggleJobState.complete => 'اكتملت المهمة',
        KaggleJobState.error => 'فشلت المهمة',
        KaggleJobState.cancelling => 'جارٍ الإيقاف',
        KaggleJobState.cancelled => 'أُلغيت المهمة',
        _ => 'غير مؤكد (تحقق من الحالة، لن نعيد التشغيل تلقائيًا)',
      };

  Future<void> _open(String target) =>
      _perform(() => BrowserBridge.call('safari', target));

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !busy,
        child: AlertDialog(
          title: const Text('مهام Kaggle الرسمية'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'تشغيل Python خاص ومحدود (20 دقيقة) لتحليل البيانات '
                'وتعلم الآلة الشخصي. لا خادم دائم ولا اتصال حي. '
                'استخدام GPU يخضع للحصة المجانية.',
              ),
              if (owner == null) ...[
                TextButton(
                  onPressed: busy ? null : () => _open('kaggle-api-settings'),
                  child: const Text('فتح إعدادات توكن Kaggle'),
                ),
                TextField(
                  controller: tokenInput,
                  enabled: !busy,
                  textDirection: TextDirection.ltr,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'API Token'),
                ),
                CheckboxListTile(
                  value: remember,
                  onChanged:
                      busy ? null : (v) => setState(() => remember = v == true),
                  title: const Text('حفظ الربط في التخزين الآمن'),
                ),
                FilledButton(
                  onPressed: busy ? null : _connect,
                  child: const Text('ربط حساب Kaggle'),
                ),
                TextButton(
                  onPressed: busy ? null : _forget,
                  child: const Text('مسح بيانات حساب محفوظ سابقًا'),
                ),
              ] else ...[
                Text(
                  'الحساب: $owner · ${saved ? 'محفوظ بأمان' : 'لهذه الجلسة فقط'}',
                ),
                const Text(
                  'يمكنك استخدام اختبار GPU الجاهز، أو كتابة كود Python '
                  'مسموح به. اضغط تشغيل للموافقة على إرسال هذا الكود إلى دفتر خاص '
                  'في حسابك. لا تضع مفاتيح أو بيانات حساسة. الإنترنت مغلق.',
                ),
                TextField(
                  controller: script,
                  enabled: !busy,
                  textDirection: TextDirection.ltr,
                  minLines: 3,
                  maxLines: 6,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'كود المهمة'),
                ),
                SwitchListTile(
                  value: gpu,
                  onChanged: busy ? null : (v) => setState(() => gpu = v),
                  title: const Text('استخدام GPU من الحصة المجانية'),
                ),
                FilledButton(
                  onPressed: busy || (job != null && jobState?.terminal != true)
                      ? null
                      : _submit,
                  child: const Text('تشغيل مهمة خاصة'),
                ),
                if (job != null) ...[
                  Text('الحالة: ${stateLabel(jobState)}'),
                  SelectableText('${job!.ref} · v${job!.version}'),
                  OutlinedButton(
                    onPressed: busy ? null : () => _perform(_check),
                    child: const Text('تحديث حالة المهمة'),
                  ),
                  if (outputs != null) ...[
                    const Text('ملفات النتيجة'),
                    for (final file in outputs!.files)
                      ListTile(
                        title: Text(
                          file.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: file.previewable
                            ? TextButton(
                                onPressed: busy
                                    ? null
                                    : () => _perform(() async {
                                          final result =
                                              await api.preview(file);
                                          if (mounted) preview = result;
                                        }),
                                child: const Text('معاينة'),
                              )
                            : null,
                      ),
                    if (outputs!.files.isEmpty)
                      const Text('لا توجد ملفات قابلة للعرض في هذه الصفحة.'),
                    if (outputs!.more)
                      const Text(
                        'بعض الملفات لا تظهر هنا. راجع المخرجات الكاملة على Kaggle.',
                      ),
                    if (preview != null)
                      SelectableText(
                        preview!,
                        key: const Key('kaggle-output-preview'),
                      ),
                  ],
                  TextButton(
                    onPressed: busy ? null : () => _open('kaggle'),
                    child: const Text(
                      'فتح Kaggle للمخرجات الكاملة أو إيقاف المهمة',
                    ),
                  ),
                ],
                TextButton(
                  onPressed: busy ? null : _forget,
                  child: const Text('فصل الحساب ومسح الربط'),
                ),
              ],
              if (busy) const LinearProgressIndicator(),
              if (notice != null) Text(notice!),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(context).pop(),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );
}
