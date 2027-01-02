import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../core/runtime/session_transport.dart';
import 'extension_backend.dart';
import 'extension_store.dart';
part 'extension_operations.dart';

class ExtensionPage extends StatefulWidget {
  const ExtensionPage(this.backend,
      {super.key, this.pick = ExtensionPicker.pick});
  final ExtensionBackend backend;
  final Future<Uint8List?> Function() pick;
  @override
  State<ExtensionPage> createState() => _ExtensionPageState();
}

class _ExtensionPageState extends State<ExtensionPage> {
  String? _host;
  bool _busy = false, _sandbox = false, _serverImport = false;
  double? _progress;
  String? _error;
  List<Json> _rows = [];

  @override
  void initState() {
    super.initState();
    _host = widget.backend.hosts.firstOrNull;
    if (_host != null)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _perform(_refresh);
      });
  }

  Json _identity(Json row) => {
        'id': row['id'],
        'expectedDigest': row['sha256'],
        'expectedRevision': row['revision'],
      };

  Future<Json> _call(String action, [Json payload = const {}]) {
    final host = _host;
    if (host == null) throw const ExtensionFailure('offline');
    return widget.backend.call(host, action, payload);
  }

  Future<void> _refresh() async {
    final data = await _call('list');
    if (!mounted) return;
    setState(() {
      _rows = (data['extensions'] as List).cast<Json>();
      _sandbox = data['sandboxConfigured'] == true;
      _serverImport = data['serverImport'] == true;
    });
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy || !mounted || _host == null) return;
    setState(() {
      _busy = true;
      _progress = null;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _progress = null;
        });
    }
  }

  String _message(Object error) {
    final code = error is ExtensionFailure ? error.code : '';
    return switch (code) {
      'sandbox_unavailable' =>
        'لا توجد بيئة عزل مخصصة ومفعلة على هذا السيرفر. لم يتم تشغيل الحزمة.',
      'unsupported_runtime_or_permissions' =>
        'الحزمة تحتاج محركاً أو صلاحيات غير مدعومة. لم يتم تشغيلها.',
      'remote_auth_required' =>
        'الخادم الخارجي يتطلب مصادقة غير مدعومة حالياً.',
      'remote_unreachable' => 'تعذر الاتصال بالخادم الخارجي. لم يتم التفعيل.',
      'origin_conflict' =>
        'الاسم مستخدم من مصدر مختلف. أزل الإضافة السابقة صراحةً أو اختر اسماً مختلفاً؛ لن نستبدلها تلقائياً.',
      'extension_revision_changed' =>
        'تغيرت الإضافة منذ فتح الصفحة. حدّث البيانات وأعد مراجعة الصلاحيات.',
      'tool_outcome_unknown' =>
        'نتيجة التنفيذ غير محسومة. ربما حدث الأثر الخارجي بالفعل. لا تكرر الطلب تلقائياً.',
      'call_already_attempted' =>
        'الطلب نفسه نُفّذ أو أصبح غير محسوم. راجع حالته قبل أي محاولة جديدة.',
      'tools_changed' => 'تغيرت أدوات الإضافة. أعد التفعيل ومنح الصلاحيات.',
      'runtime_changed' ||
      'offline' =>
        'انقطع الاتصال بالسيرفر أو تغيرت الجلسة. أعد التحقق.',
      'invalid_bundle_size' => 'الحجم المسموح للحزمة الواحدة 8 MiB.',
      'invalid_or_expired_ticket' =>
        'انتهى طلب الموافقة أو استُخدم. أعد المعاينة.',
      'public_https_required' =>
        'أدخل رابط HTTPS عاماً بدون مفاتيح أو منافذ خاصة.',
      _ =>
        'تعذرت العملية (${RegExp(r"^[a-z0-9_]{1,60}$").hasMatch(code) ? code : "unavailable"}). تحقق من الخادم والحزمة.',
    };
  }

  void _update(VoidCallback callback) {
    if (mounted) setState(callback);
  }

  Widget _card(Json row) {
    final enabled = row['enabled'] == true;
    final canEnable =
        row['runnable'] == true && (row['kind'] == 'remote' || _sandbox);
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(row['kind'] == 'remote'
                      ? Icons.cloud_outlined
                      : Icons.extension_outlined),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text('${row['displayName']}',
                          style: Theme.of(context).textTheme.titleMedium)),
                  Chip(label: Text(enabled ? 'مفعّلة' : 'معطّلة')),
                ]),
                Text('${row['description'] ?? row['url'] ?? ''}',
                    maxLines: 3, overflow: TextOverflow.ellipsis),
                Text('${row['origin']} · ${row['version'] ?? 'Remote'}'),
                if (!canEnable)
                  const Text(
                      'التشغيل غير متاح بهذه الصلاحيات أو بيئة العزل الحالية.'),
                Wrap(spacing: 8, children: [
                  if (enabled)
                    OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _perform(() async {
                                  await _call('disable', _identity(row));
                                  await _refresh();
                                }),
                        child: const Text('تعطيل'))
                  else
                    FilledButton(
                        onPressed: _busy || !canEnable
                            ? null
                            : () => _perform(() => _enable(row)),
                        child: const Text('تفعيل')),
                  if (enabled)
                    OutlinedButton(
                        onPressed:
                            _busy ? null : () => _perform(() => _scopes(row)),
                        child: const Text('الصلاحيات')),
                  if (_serverImport && row['kind'] == 'bundle')
                    OutlinedButton(
                        onPressed:
                            _busy ? null : () => _perform(() => _export(row)),
                        child: const Text('تصدير')),
                  TextButton(
                      onPressed: _busy
                          ? null
                          : () => _perform(() async {
                                if (!await _confirm(
                                    'إزالة الإضافة',
                                    'إزالة ${row['displayName']} من هذا الحساب والسيرفر؟',
                                    'إزالة')) return;
                                await _call('remove', {
                                  ..._identity(row),
                                  'approval': row['sha256']
                                });
                                await _refresh();
                              }),
                      child: const Text('إزالة')),
                ]),
                if (enabled)
                  for (final tool in (row['tools'] as List).cast<Json>())
                    if ((row['allowedTools'] as List).contains(tool['name']))
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('${tool['name']}'),
                          subtitle: Text('${tool['description']}'),
                          trailing: IconButton(
                              tooltip: 'تشغيل بموافقة',
                              icon: const Icon(Icons.play_arrow),
                              onPressed: _busy
                                  ? null
                                  : () => _perform(() => _invoke(row, tool)))),
              ],
            )));
  }

  @override
  Widget build(BuildContext context) {
    final hosts = widget.backend.hosts;
    final selected = hosts.contains(_host) ? _host : null;
    return Scaffold(
      appBar: AppBar(title: const Text('الإضافات'), actions: [
        IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh),
            onPressed:
                selected == null || _busy ? null : () => _perform(_refresh)),
      ]),
      body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(16), children: [
        Text('إضافاتك على السيرفر',
            style: Theme.of(context).textTheme.headlineSmall),
        const Text(
            'إدارة إضافات هذا الحساب فقط. لا يتم تشغيل أي كود على الهاتف.'),
        DropdownButton<String>(
            isExpanded: true,
            value: selected,
            hint: const Text('اختر سيرفراً متصلاً'),
            items: [
              for (final host in hosts)
                DropdownMenuItem(value: host, child: Text(host))
            ],
            onChanged: _busy
                ? null
                : (host) {
                    setState(() {
                      _host = host;
                      _rows = [];
                      _sandbox = false;
                      _serverImport = false;
                    });
                    if (host != null) _perform(_refresh);
                  }),
        if (_busy) LinearProgressIndicator(value: _progress),
        if (_error != null)
          Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_error!,
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.error))),
        if (selected == null)
          const Padding(
              padding: EdgeInsets.all(20),
              child: Text('اربط سيرفراً من جلسات GPU أولاً.')),
        if (selected != null) ...[
          FilledButton.icon(
              icon: const Icon(Icons.storefront_outlined),
              onPressed: _busy ? null : () => _perform(_store),
              label: const Text('متجر الإضافات')),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
                icon: const Icon(Icons.upload_file),
                onPressed: _busy ? null : () => _perform(_phone),
                label: const Text('من الهاتف')),
            OutlinedButton.icon(
                icon: const Icon(Icons.folder_open),
                onPressed:
                    _busy || !_serverImport ? null : () => _perform(_server),
                label: const Text('من السيرفر')),
            OutlinedButton.icon(
                icon: const Icon(Icons.add_link),
                onPressed: _busy ? null : () => _perform(_remote),
                label: const Text('خادم MCP')),
          ]),
          const Divider(height: 28),
          if (_rows.isEmpty && !_busy) const Text('لم تُثبت إضافات بعد.'),
          for (final row in _rows) _card(row),
        ],
      ])),
    );
  }
}
