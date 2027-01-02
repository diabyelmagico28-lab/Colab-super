import 'package:flutter/material.dart';

import '../../core/runtime/session_transport.dart';
import 'extension_backend.dart';

/// Separate discovery page. Search metadata is never an installed/active state.
class ExtensionStorePage extends StatefulWidget {
  const ExtensionStorePage(
      {super.key,
      required this.backend,
      required this.host,
      this.initialIndex = 0});
  final ExtensionBackend backend;
  final String host;
  final int initialIndex;

  @override
  State<ExtensionStorePage> createState() => _ExtensionStorePageState();
}

class _ExtensionStorePageState extends State<ExtensionStorePage> {
  final _query = TextEditingController();
  final _name = TextEditingController();
  final _version = TextEditingController(text: '1.0.0');
  String _tool = 'word_count';
  String _filter = 'all';
  String? _catalog;
  String? _searched;
  bool _hasMore = false, _busy = false;
  String? _error;
  List<Json> _results = [];
  List<Json> _files = [];
  String? _folder;

  @override
  void dispose() {
    _query.dispose();
    _name.dispose();
    _version.dispose();
    super.dispose();
  }

  Future<Json> _request(String action, [Json value = const {}]) =>
      widget.backend.call(widget.host, action, value);

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        final code = e is ExtensionFailure ? e.code : '';
        setState(() => _error = switch (code) {
              'registry_unavailable' =>
                'تعذر جلب بيانات MCP Registry الحية. لا توجد نتائج وهمية.',
              'package_redirect_unsupported' =>
                'رابط الحزمة يحتاج إعادة توجيه غير مدعومة في التحميل الآمن.',
              'bundle_checksum_mismatch' =>
                'الحزمة لا تطابق البصمة المعلنة. تم رفضها.',
              'invalid_factory_template' =>
                'استخدم اسماً بسيطاً بالإنجليزية وإصداراً مثل 1.0.0.',
              'server_import_unavailable' =>
                'مجلد الاستيراد غير متاح في هذه الجلسة.',
              'invalid_or_expired_ticket' => 'انتهت نتائج البحث. ابحث من جديد.',
              _ =>
                'تعذر التحقق أو الاتصال. ${RegExp(r"^[a-z0-9_]{1,60}$").hasMatch(code) ? code : ""}',
            });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search({bool next = false}) async {
    final text = _query.text.trim();
    if (next && (_catalog == null || _searched != text)) return;
    setState(() {
      _results = [];
      _hasMore = false;
    });
    final result = await _request('registry_search', {
      'query': text,
      if (next) 'catalog': _catalog,
    });
    if (!mounted) return;
    setState(() {
      _catalog = result['catalog'] as String;
      _results = (result['results'] as List).cast<Json>();
      _hasMore = result['hasMore'] == true;
      _searched = text;
    });
  }

  Future<void> _select(int index, int option) async {
    final preview = await _request('registry_preview', {
      'catalog': _catalog,
      'index': index,
      'option': option,
    });
    if (mounted) Navigator.pop(context, preview);
  }

  Future<void> _serverFiles() async {
    final data = await _request('server_files');
    if (!mounted) return;
    setState(() {
      _folder = data['folder'] as String;
      _files = (data['files'] as List).cast<Json>();
    });
  }

  Widget _notice() => Column(children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_error!,
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error))),
      ]);

  Widget _internet() => ListView(padding: const EdgeInsets.all(16), children: [
        Text('MCP Registry', style: Theme.of(context).textTheme.titleLarge),
        const Text(
            'بيانات سجل MCP الرسمي. وجود الإضافة هنا لا يعني اعتمادها أو توافقها.'),
        const SizedBox(height: 12),
        TextField(
            controller: _query,
            maxLength: 100,
            enabled: !_busy,
            decoration: const InputDecoration(
                labelText: 'البحث عن إضافة', prefixIcon: Icon(Icons.search)),
            onSubmitted: _busy ? null : (_) => _perform(_search)),
        FilledButton(
            onPressed: _busy ? null : () => _perform(_search),
            child: const Text('بحث في المتجر')),
        Wrap(spacing: 8, children: [
          for (final e in const {
            'all': 'الكل',
            'remote': 'Remote MCP',
            'bundle': 'MCPB'
          }.entries)
            ChoiceChip(
                selected: _filter == e.key,
                label: Text(e.value),
                onSelected: (_) => setState(() => _filter = e.key)),
        ]),
        _notice(),
        if (_searched != null && _results.isEmpty && !_busy)
          const Text('لا توجد نتائج في هذه الصفحة.'),
        for (var i = 0; i < _results.length; i++)
          if (_filter == 'all' ||
              (_results[i]['options'] as List)
                  .cast<Json>()
                  .any((e) => e['kind'] == _filter))
            _result(i, _results[i]),
        if (_hasMore)
          TextButton(
              onPressed: _busy || _query.text.trim() != _searched
                  ? null
                  : () => _perform(() => _search(next: true)),
              child: const Text('الصفحة التالية')),
      ]);

  Widget _result(int index, Json row) {
    final options = (row['options'] as List).cast<Json>();
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.extension_outlined),
                    title: Text('${row['title']}'),
                    subtitle: Text('${row['name']} · ${row['version']}')),
                Text('${row['description']}',
                    maxLines: 4, overflow: TextOverflow.ellipsis),
                const Text('بيانات معلنة فقط · يتحقق التوافق قبل التفعيل'),
                if (options.isEmpty)
                  const Text('لا يوجد نوع تركيب مدعوم حالياً.'),
                if ((row['blocked'] as List).isNotEmpty)
                  const Text(
                      'بعض خيارات الناشر تحتاج مصادقة أو نوع حزمة غير مدعوم.'),
                Wrap(spacing: 8, children: [
                  for (var j = 0; j < options.length; j++)
                    if (_filter == 'all' || options[j]['kind'] == _filter)
                      OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _perform(() => _select(index, j)),
                          child: Text(options[j]['kind'] == 'bundle'
                              ? 'تحقق من الحزمة'
                              : 'معاينة الربط')),
                ]),
              ],
            )));
  }

  Widget _local() => ListView(padding: const EdgeInsets.all(16), children: [
        Text('حزمك المحلية', style: Theme.of(context).textTheme.titleLarge),
        const Text(
            'الحزم التي وضعتها في مجلد الاستيراد الخاص بحسابك على السيرفر أو صدّرتها من المصنع.'),
        FilledButton(
            onPressed: _busy ? null : () => _perform(_serverFiles),
            child: const Text('فحص مجلد السيرفر')),
        _notice(),
        if (_folder != null) SelectableText(_folder!),
        if (_folder != null && _files.isEmpty) const Text('لا توجد حزم صالحة.'),
        for (final file in _files)
          Card(
              child: ListTile(
                  title: Text('${file['name']}'),
                  subtitle: Text('${file['bytes']} بايت'),
                  trailing: const Icon(Icons.arrow_forward),
                  onTap: _busy
                      ? null
                      : () => _perform(() async {
                            final result = await _request(
                                'server_preview', {'name': file['name']});
                            if (mounted) Navigator.pop(context, result);
                          }))),
      ]);

  Widget _factory() => ListView(padding: const EdgeInsets.all(16), children: [
        Text('مصنع الإضافات', style: Theme.of(context).textTheme.titleLarge),
        const Text(
            'إنشاء حزمة MCPB حقيقية داخل السيرفر من قالب أداة نصية محدود ومعتمد. يمكنك تثبيتها معطّلة أو تصديرها بعد التركيب. لإنشاء إضافة برمجية مخصصة، صدّر حزمة معيارية واستوردها من الهاتف أو السيرفر.'),
        TextField(
            controller: _name,
            maxLength: 60,
            decoration:
                const InputDecoration(labelText: 'اسم الحزمة بالإنجليزية')),
        TextField(
            controller: _version,
            maxLength: 25,
            decoration: const InputDecoration(labelText: 'الإصدار')),
        DropdownButton<String>(
            value: _tool,
            isExpanded: true,
            items: const [
              DropdownMenuItem(value: 'word_count', child: Text('عدّ الكلمات')),
              DropdownMenuItem(
                  value: 'normalize_text', child: Text('تنسيق المسافات')),
              DropdownMenuItem(value: 'json_format', child: Text('تنسيق JSON')),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    if (value != null) setState(() => _tool = value);
                  }),
        FilledButton.icon(
            icon: const Icon(Icons.construction),
            onPressed: _busy
                ? null
                : () => _perform(() async {
                      final preview = await _request('factory_preview', {
                        'name': _name.text.trim(),
                        'version': _version.text.trim(),
                        'tool': _tool
                      });
                      if (mounted) Navigator.pop(context, preview);
                    }),
            label: const Text('إنشاء ومعاينة MCPB')),
        _notice(),
      ]);

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        initialIndex: widget.initialIndex,
        child: Scaffold(
          appBar: AppBar(
              title: const Text('متجر الإضافات'),
              bottom: const TabBar(tabs: [
                Tab(text: 'الإنترنت'),
                Tab(text: 'محلية'),
                Tab(text: 'المصنع'),
              ])),
          body: SafeArea(
              child: TabBarView(
                  physics: const NeverScrollableScrollPhysics(),
                  children: [_internet(), _local(), _factory()])),
        ),
      );
}
