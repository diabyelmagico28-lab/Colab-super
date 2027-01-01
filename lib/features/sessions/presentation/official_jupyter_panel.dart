import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/runtime/official_notebook.dart';

/// First diagnostic of the provider's official notebook editor connection.
/// Deliberately does not register a GPU session or claim inference works.
class OfficialJupyterDialog extends StatefulWidget {
  const OfficialJupyterDialog({super.key});

  @override
  State<OfficialJupyterDialog> createState() => _OfficialJupyterDialogState();
}

class _OfficialJupyterDialogState extends State<OfficialJupyterDialog> {
  final _link = TextEditingController();
  OfficialNotebookKernel? _api;
  var _kernels = <String>[];
  String? _selected;
  String _status = 'لم يتم الاتصال بعد.';
  bool _busy = false;

  Future<void> _connect({bool fromClipboard = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = 'التحقق من الرابط والجلسات...';
      _kernels = [];
      _selected = null;
    });
    _api?.close();
    _api = null;
    try {
      final link = fromClipboard
          ? (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? ''
          : _link.text;
      if (!mounted) return;
      _link.clear();
      final api = OfficialNotebookKernel.kaggle(link);
      _api = api;
      final ids = await api.kernels();
      if (!mounted) return;
      setState(() {
        _kernels = ids;
        _selected = ids.length == 1 ? ids.first : null;
        _status = ids.isEmpty
            ? 'الرابط متصل، لكن لا توجد نواة نشطة. شغّل خلية في Kaggle.'
            : 'الجلسات متاحة؛ اختر نواة الدفتر لاختبار التنفيذ.';
      });
    } on NotebookTransportError catch (error) {
      if (mounted) {
        setState(() => _status = _failure(error.code));
      }
      _api?.close();
      _api = null;
    } on PlatformException {
      if (mounted) {
        setState(
          () => _status = 'تعذر استيراد الرابط. اسمح باللصق أو أدخله يدويًا.',
        );
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _status = 'اللصق غير متاح هنا. أدخل الرابط يدويًا.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _failure(String code) => switch (code) {
        'invalid_link' => 'الصق رابط VS Code الرسمي من Kaggle فقط.',
        'auth' ||
        'missing_or_expired' =>
          'الرابط مرفوض أو انتهت الجلسة. راجع الدفتر.',
        'quota' => 'حد الاستخدام متاح من لوحة Kaggle؛ لم يُكرر الطلب.',
        'uncertain_execution' ||
        'interrupted' =>
          'لم يتأكد التنفيذ. راجع الدفتر؛ لم نرسل الطلب مرة ثانية.',
        _ => 'تعذر التحقق من الاتصال ($code).',
      };

  Future<void> _probe() async {
    final api = _api, selected = _selected;
    if (_busy || api == null || selected == null) return;
    setState(() {
      _busy = true;
      _status = 'تشغيل خلية حسابية واحدة عبر Jupyter...';
    });
    try {
      final tag = await api.probe(selected);
      if (mounted) {
        setState(() => _status =
            'تطابقت نتيجة 6 × 7 = 42 والوسم $tag. لم يتم اختبار GPU أو نموذج بعد.');
      }
    } on NotebookTransportError catch (error) {
      if (mounted) setState(() => _status = _failure(error.code));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _link.clear();
    _link.dispose();
    _api?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: const Text('اختبار Kaggle Jupyter الرسمي'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
                'افتح نسختك بحسابك في Kaggle واختر Accelerator = None (CPU فقط). شغّل خلية حسابية لبدء الجلسة. من Run ← Kaggle Jupyter Server استخدم Copy بجوار VS Code Compatible URL، ثم عُد هنا واضغط استيراد وربط. تحقق أنه رابط حسابك الحالي؛ لا ترسله لأحد. لا يُخزّن الرابط في التطبيق.'),
            FilledButton.icon(
              icon: const Icon(Icons.content_paste),
              onPressed: _busy || _api != null
                  ? null
                  : () => _connect(fromClipboard: true),
              label: const Text('استيراد الرابط المنسوخ وربطه'),
            ),
            TextField(
              controller: _link,
              enabled: !_busy && _api == null,
              enableIMEPersonalizedLearning: false,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'رابط الجلسة الخاص'),
            ),
            FilledButton(
              onPressed: _busy || _api != null ? null : _connect,
              child: const Text('تحقق من اتصال الدفتر'),
            ),
            if (_api != null && !_busy)
              TextButton(
                onPressed: () {
                  _api?.close();
                  setState(() {
                    _api = null;
                    _selected = null;
                    _kernels = [];
                    _status = 'أُغلق الاتصال المحلي. تحقق من الحساب قبل الربط.';
                  });
                },
                child: const Text('فصل الاتصال وتغيير الدفتر'),
              ),
            if (_kernels.isNotEmpty)
              DropdownButton<String>(
                isExpanded: true,
                value: _selected,
                hint: const Text('اختر نواة الدفتر'),
                items: [
                  for (var i = 0; i < _kernels.length; i++)
                    DropdownMenuItem(
                      value: _kernels[i],
                      child: Text(
                          'نواة ${i + 1} · ${_kernels[i].substring(0, _kernels[i].length < 8 ? _kernels[i].length : 8)}'),
                    ),
                ],
                onChanged:
                    _busy ? null : (value) => setState(() => _selected = value),
              ),
            OutlinedButton(
              onPressed: _busy || _selected == null ? null : _probe,
              child: const Text('نفّذ اختبار خلية'),
            ),
            Text(_status),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'))
        ],
      );
}
