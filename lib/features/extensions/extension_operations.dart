part of 'extension_page.dart';

extension _ExtensionOperations on _ExtensionPageState {
  Future<bool> _confirm(String title, String detail, String button) async {
    if (!mounted) return false;
    return await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                  title: Text(title),
                  content: SingleChildScrollView(child: SelectableText(detail)),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: Text(button)),
                  ],
                )) ??
        false;
  }

  String _lineage(Json row) {
    final saved = row['lineage'];
    if (saved is String) return saved;
    final origin = row['origin'] as String;
    if (origin.startsWith('registry:')) return origin.split('@').first;
    return origin == 'server' ? 'manual' : origin;
  }

  Future<void> _preview(Json value) async {
    final meta = value['preview'] as Json;
    final ticket = value['ticket'] as String;
    final old = _rows
        .where(
            (row) => row['name'] == meta['name'] && row['kind'] == meta['kind'])
        .firstOrNull;
    if (old != null && _lineage(old) != _lineage(meta)) {
      await _call('cancel_preview', {'ticket': ticket});
      throw const ExtensionFailure('origin_conflict');
    }
    final detail = [
      if (old != null)
        'الإضافة السابقة: ${old['origin']} · ${old['version'] ?? ''}',
      if (old != null && old['url'] != null) 'الوجهة السابقة: ${old['url']}',
      if (old != null) 'البصمة السابقة: ${old['sha256']}',
      '${meta['displayName']} · ${meta['version'] ?? ''}',
      'المصدر: ${meta['origin']}',
      if (meta['author'] != null) 'المؤلف: ${meta['author']}',
      if (meta['url'] != null) '${meta['url']}',
      if (meta['bytes'] != null) 'الحجم: ${meta['bytes']} بايت',
      'SHA-256: ${meta['sha256']}',
      'التوقيع غير متحقق. البصمة لا تثبت موثوقية الناشر.',
      if (meta['description'] != null) '${meta['description']}',
      if (meta['runnable'] != true)
        'المحرك أو الصلاحيات غير مدعومة. حفظ الحزمة فقط.',
      if (meta['kind'] == 'bundle')
        'التشغيل على السيرفر فقط داخل عزل بلا إنترنت.',
      if (meta['kind'] == 'remote')
        'مدخلات الأدوات التي توافق عليها ستُرسل إلى الخادم الخارجي.',
      'لن يتم التشغيل أو منح صلاحية أدوات تلقائياً.',
    ].join('\n\n');
    if (!await _confirm(old == null ? 'معاينة الإضافة' : 'تحديث الإضافة',
        detail, old == null ? 'تثبيت معطّل' : 'استبدال وتعطيل')) {
      try {
        await _call('cancel_preview', {'ticket': ticket});
      } catch (_) {}
      return;
    }
    if (!mounted) return;
    await _call('install', {
      'ticket': ticket,
      'approval': meta['sha256'],
      if (old != null) 'replace': old['id'],
      if (old != null) ..._identity(old),
    });
    await _refresh();
  }

  Future<void> _store([int index = 0]) async {
    final host = _host;
    if (host == null || !mounted) return;
    final preview = await Navigator.of(context).push<Json>(MaterialPageRoute(
        builder: (_) => ExtensionStorePage(
            backend: widget.backend, host: host, initialIndex: index)));
    if (preview != null && mounted && host == _host) await _preview(preview);
  }

  Future<void> _export(Json row) async {
    if (!await _confirm(
        'تصدير حزمة MCPB',
        'حفظ نسخة من الحزمة في مجلد الاستيراد الخاص بهذا الحساب. البصمة: ${row['sha256']}',
        'تصدير')) return;
    final result = await _call(
        'export_bundle', {..._identity(row), 'approval': row['sha256']});
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        builder: (context) =>
            AlertDialog(
                title: const Text('تم تصدير الحزمة'),
                content:
                    SelectableText("${result['folder']}/${result['name']}"),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إغلاق'))
                ]));
  }

  Future<void> _phone() async {
    final bytes = await widget.pick();
    if (bytes == null || !mounted) return;
    final result = await widget.backend.upload(_host!, bytes, (value) {
      if (!mounted) throw const ExtensionFailure('cancelled');
      _update(() => _progress = value);
    });
    if (mounted) {
      _update(() => _progress = null);
      await _preview(result);
    }
  }

  Future<void> _server() async {
    final data = await _call('server_files');
    if (!mounted) return;
    final files = (data['files'] as List).cast<Json>();
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حزم على السيرفر'),
        content: SingleChildScrollView(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('ضع ملفات .mcpb في مجلد هذا الحساب:'),
            SelectableText('${data['folder']}'),
            if (files.isEmpty) const Text('لا توجد حزم صالحة في المجلد.'),
            for (final row in files)
              ListTile(
                  title: Text('${row['name']}'),
                  subtitle: Text('${row['bytes']} بايت'),
                  onTap: () => Navigator.pop(context, row['name'] as String)),
          ],
        )),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'))
        ],
      ),
    );
    if (picked != null && mounted)
      await _preview(await _call('server_preview', {'name': picked}));
  }

  Future<void> _remote() async {
    final name = TextEditingController(), url = TextEditingController();
    try {
      final value = await showDialog<Json>(
          context: context,
          builder: (context) => AlertDialog(
                title: const Text('ربط Remote MCP'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  TextField(
                      controller: name,
                      maxLength: 128,
                      decoration:
                          const InputDecoration(labelText: 'اسم الإضافة')),
                  TextField(
                      controller: url,
                      keyboardType: TextInputType.url,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                          hintText: 'https://example.org/mcp')),
                  const Text(
                      'HTTPS عام عبر Streamable HTTP (بدون مصادقة خارجية).'),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context,
                          {'name': name.text.trim(), 'url': url.text.trim()}),
                      child: const Text('معاينة')),
                ],
              ));
      if (value != null && mounted)
        await _preview(await _call('preview_remote', value));
    } finally {
      name.dispose();
      url.dispose();
    }
  }

  Future<void> _enable(Json row) async {
    if (!await _confirm(
        'تفعيل ${row['displayName']}',
        'سيتحقق السيرفر من الأدوات. لن تُمنح أي أداة صلاحية تنفيذ تلقائياً.',
        'تحقق وفعّل')) return;
    await _call('enable', {..._identity(row), 'approval': row['sha256']});
    await _refresh();
  }

  Future<void> _scopes(Json row) async {
    final selected = (row['allowedTools'] as List).cast<String>().toSet();
    final tools = (row['tools'] as List).cast<Json>();
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
                title: const Text('صلاحيات الأدوات'),
                content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text(
                      'اختر الأدوات المسموحة. كل استدعاء يحتاج موافقة منفصلة.'),
                  for (final tool in tools)
                    CheckboxListTile(
                        value: selected.contains(tool['name']),
                        title: Text('${tool['name']}'),
                        subtitle: Text('${tool['description']}'),
                        onChanged: tool['supported'] == false
                            ? null
                            : (value) => update(() {
                                  if (value == true) {
                                    selected.add(tool['name'] as String);
                                  } else {
                                    selected.remove(tool['name']);
                                  }
                                })),
                ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, selected.toList()),
                      child: const Text('حفظ الصلاحيات')),
                ],
              )),
    );
    if (result != null && mounted) {
      await _call('scopes',
          {..._identity(row), 'approval': row['sha256'], 'tools': result});
      await _refresh();
    }
  }

  Future<void> _invoke(Json row, Json tool) async {
    final input = TextEditingController(text: '{}');
    try {
      final args = await showDialog<Json>(
          context: context,
          builder: (context) => AlertDialog(
                title: Text('أداة ${tool['name']}'),
                content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  SelectableText(const JsonEncoder.withIndent('  ')
                      .convert(tool['inputSchema'])),
                  TextField(
                      controller: input,
                      maxLines: 5,
                      textDirection: TextDirection.ltr,
                      decoration:
                          const InputDecoration(labelText: 'مدخلات JSON')),
                ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () {
                        try {
                          final parsed = jsonDecode(input.text);
                          if (parsed is Json) {
                            Navigator.pop(context, parsed);
                            return;
                          }
                        } catch (_) {}
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('أدخل كائن JSON صالحاً')));
                      },
                      child: const Text('راجع الطلب')),
                ],
              ));
      if (args == null || !mounted) return;
      final request = <String, dynamic>{
        ..._identity(row),
        'tool': tool['name'],
        'arguments': args,
      };
      var proposal = await _call('prepare_call', request);
      if (proposal['prior'] case final Json prior) {
        final state = prior['state'] == 'completed'
            ? 'تم تلقي نتيجة للمحاولة السابقة'
            : prior['state'] == 'blocked'
                ? 'توقفت المحاولة السابقة قبل التنفيذ'
                : 'أثر المحاولة السابقة غير محسوم وقد يكون حدث فعلاً';
        if (!await _confirm(
            'طلب مكرر',
            '$state. الوجهة: ${proposal['destination']}. '
                'لا تكرر الطلب إلا بعد التحقق من الأثر.',
            'طلب جديد عن قصد')) return;
        proposal = await _call(
            'prepare_call', {...request, 'repeatReceipt': prior['id']});
      }
      if (proposal['call'] == null)
        throw const ExtensionFailure('call_already_attempted');
      if (!await _confirm(
          'تنفيذ الأداة مرة واحدة',
          '${proposal['destination']} · ${proposal['tool']}\n'
              'البصمة: ${proposal['digest']}\n'
              '${const JsonEncoder.withIndent('  ').convert(proposal['arguments'])}\n'
              'قد يسبب الطلب آثاراً خارجية. لن يُعاد تلقائياً.',
          'تنفيذ')) {
        try {
          await _call('cancel_call', {'call': proposal['call']});
        } catch (_) {}
        return;
      }
      final result = await _call('call', {
        'id': row['id'],
        'call': proposal['call'],
        'approval': proposal['approval'],
      });
      if (!mounted) return;
      await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
                title: const Text('نتيجة الأداة (بيانات غير موثوقة)'),
                content: SingleChildScrollView(
                    child: SelectableText(const JsonEncoder.withIndent('  ')
                        .convert(result['result']))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إغلاق'))
                ],
              ));
    } finally {
      input.dispose();
    }
  }
}
