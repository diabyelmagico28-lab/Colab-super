import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/browser_profile.dart';
import '../storage/workspace_storage.dart';
import '../storage/phone_profile.dart';
import 'browser_checkpoint.dart';

class BrowserBridge {
  static const control = MethodChannel('colab_super/browser');
  static Future<void> call(String action, String value) async {
    final ok = await control
        .invokeMethod<bool>(action, value)
        .timeout(const Duration(seconds: 15));
    if (ok != true) throw StateError('Browser unavailable');
  }

  static bool valid(String input) {
    final url = Uri.tryParse(input);
    final domain = url?.host.toLowerCase().replaceFirst(RegExp(r'\.+$'), '');
    return url != null &&
        domain != 'accounts.google.com' &&
        !domain!.endsWith('.accounts.google.com') &&
        url.scheme == 'https' &&
        url.host.isNotEmpty &&
        url.userInfo.isEmpty &&
        !url.authority.contains('@') &&
        !input.contains(RegExp(r'[\s\\]')) &&
        input.length <= 4096;
  }
}

class BrowserTab extends ChangeNotifier {
  BrowserTab(this.profile, this.url, {String? routeId, bool restore = false})
      : site = _siteFor(url) ?? 'colab',
        routeId = routeId ?? newBrowserCheckpointId(),
        restoreCheckpoint = restore;

  final String routeId;
  bool restoreCheckpoint;
  bool checkpointFailed = false;

  Object pageArguments(PhoneProfile owner) => profile.isIsolated
      ? {
          'profile': owner.key(profile.id),
          'checkpoint': routeId,
          'restore': restoreCheckpoint,
        }
      : owner.key(profile.id);

  static String? _siteFor(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase();
    if (host == 'www.kaggle.com' || host == 'kaggle.com') return 'kaggle';
    if (host == 'colab.research.google.com') return 'colab';
    return null;
  }

  String site;
  bool resident = true;
  int _generation = 0;
  int get generation => _generation;
  void Function(int) get attachCurrent {
    final captured = _generation;
    return (id) {
      if (captured == _generation) attach(id);
    };
  }

  void evict() {
    _generation++;
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _request++;
    _pending = null;
    resident = false;
    restoreCheckpoint = true;
    url = profile.isIsolated ? BrowserDeck.sites[site]! : profile.initialUrl;
    status = 'evicted';
  }

  int get pageVersion => _event;
  Future<String> agent(String action, String value, int version) async {
    final channel = _channel;
    if (closed ||
        !resident ||
        profile.id != 'browser-chat' ||
        profile.isIsolated ||
        channel == null ||
        status != 'ready' ||
        version != _event ||
        !{
          'read',
          'scroll',
          'click',
          'type',
          'links',
          'article',
          'sources',
          'explore',
          'abort',
        }.contains(action)) {
      throw StateError('No active chat page');
    }
    final answer = await channel.invokeMethod<String>('chatStep', {
      'action': action,
      'value': value,
      'host': host,
      'document': _document,
    }).timeout(const Duration(seconds: 8));
    if (closed || channel != _channel || version != _event || answer == null)
      throw StateError('Changed page');
    return answer;
  }

  String _document = '';
  void recover() {
    if (!closed &&
        status == 'terminated' &&
        _channel != null &&
        _pending == null) {
      status = 'loading';
      notifyListeners();
      unawaited(command('recover'));
    }
  }

  final BrowserSessionProfile profile;
  String url;
  String host = '', status = 'loading';
  bool back = false, forward = false, closed = false;
  MethodChannel? _channel;
  int _request = 0, _event = 0;
  (String, String?)? _pending;
  static const labels = {
    'loading': 'جارٍ التحميل',
    'ready': 'تم فتح الصفحة',
    'stopped': 'توقف التحميل',
    'timeout': 'انتهت المهلة. أعد المحاولة.',
    'failed': 'تعذر فتح الصفحة. تحقق من الاتصال.',
    'http': 'رفض الخادم الطلب أو تعذر عرض الصفحة.',
    'blocked': 'التنقل محظور. ارجع للقائمة لفتح Safari داخل التطبيق.',
    'evicted': 'سيُعاد تحميل الموقع بعد ضغط الذاكرة.',
    'terminated': 'توقفت عملية الصفحة. أعد التحميل لاستئنافها.',
  };
  void attach(int id) {
    if (closed || !resident) return;
    _channel?.setMethodCallHandler(null);
    // A pending operation belongs only to its old platform view.
    _pending = null;
    status = 'loading';
    host = '';
    back = forward = false;
    final channel = _channel = MethodChannel('colab_super/tab/$id');
    channel.setMethodCallHandler((call) async {
      if (closed || channel != _channel || call.method != 'state') return;
      _event++;
      final v = call.arguments;
      if (v is! Map ||
          !labels.containsKey(v['status']) ||
          v['host'] is! String ||
          v['back'] is! bool ||
          v['forward'] is! bool) {
        status = 'failed';
      } else {
        status = v['status'];
        _document = v['document'] is String ? v['document'] : '';
        if (status == 'terminated') {
          // No command from a dead WebKit process can still own this tab.
          _request++;
          _pending = null;
        }
        host = v['host'];
        checkpointFailed = v['checkpointFailed'] == true;
        if (status == 'ready' && profile.isIsolated) {
          // The platform page may have reached the other notebook provider
          // through a link rather than an explicit Dart navigation.
          final reached = _siteFor('https://$host');
          if (reached != null) site = reached;
        }
        back = v['back'];
        forward = v['forward'];
      }
      notifyListeners();
    });
    // If Flutter later creates another native view for this same tab, it
    // should attempt its existing secure route, not reset to the initial URL.
    final shouldRestore = restoreCheckpoint && profile.isIsolated;
    restoreCheckpoint = true;
    unawaited(command(shouldRestore ? 'restore' : 'load', url));
  }

  Future<void> command(String action, [String? address]) async {
    if (closed) return;
    if (_pending == (action, address)) return;
    _pending = (action, address);
    final event = _event;
    final request = ++_request;
    try {
      if (action == 'load') {
        if (address == null || !BrowserBridge.valid(address))
          throw const FormatException();
        url = address;
        site = _siteFor(address) ?? site;
        if (_channel == null) restoreCheckpoint = false;
      }
      final channel = _channel;
      if (channel == null) throw StateError('No page');
      final ok = await channel
          .invokeMethod<bool>(action, address)
          .timeout(const Duration(seconds: 10));
      if (ok != true) throw StateError('Rejected');
    } catch (e) {
      if (!closed && request == _request && event == _event) {
        status = e is TimeoutException ? 'timeout' : 'failed';
        notifyListeners();
      }
    } finally {
      if (request == _request) _pending = null;
    }
  }

  @override
  void dispose() {
    closed = true;
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }
}

// Keep platform views mounted until explicit close or OS memory pressure.
// Workspace stores only site/opaque tab IDs, never private URLs or credentials.
// The native page restores an allow-listed notebook GET route from Keychain.
class BrowserDeck extends ChangeNotifier {
  BrowserDeck(
    this.storage,
    this.profiles, {
    this.chatOnly = false,
    this.owner = PhoneProfile.one,
  }) {
    if (chatOnly) return;
    final restoredIds = <String>{};
    for (final row in storage.data.browserTabs) {
      final p = profiles
          .where((p) => p.id == row['profile'] && p.isIsolated)
          .firstOrNull;
      final site = sites[row['site']];
      if (p == null || site == null || tabs.length >= 6) continue;
      if (row['selected'] == true) index = tabs.length;
      final id = row['routeId'];
      final validId =
          validBrowserCheckpointId(id) && restoredIds.add(id as String);
      _track(
        BrowserTab(
          p,
          site,
          routeId: validId ? id : null,
          restore: validId,
        )..resident = false,
      );
    }
  }
  static const sites = {
    'colab': 'https://colab.research.google.com/',
    'kaggle': 'https://www.kaggle.com/code',
  };
  final bool chatOnly;
  final PhoneProfile owner;
  String? checkpointWarning;
  bool _disposed = false;
  final _lastSites = <BrowserTab, String>{};

  // Save provider changes observed by the native view, but not every status
  // callback. This also keeps the current tab's selection stable.
  void _track(BrowserTab tab) {
    tabs.add(tab);
    _lastSites[tab] = tab.site;
    tab.addListener(() {
      if (_lastSites[tab] == tab.site) return;
      _lastSites[tab] = tab.site;
      checkpoint();
    });
  }

  final WorkspaceStorage storage;
  final List<BrowserSessionProfile> profiles;
  final tabs = <BrowserTab>[];
  int index = 0;
  bool visible = false;
  BrowserTab get current => tabs[index];
  bool has(String id) => tabs.any((t) => t.profile.id == id);
  void checkpoint() {
    if (chatOnly) return;
    storage.data.browserTabs
      ..clear()
      ..addAll([
        for (final t in tabs)
          {
            'profile': t.profile.id,
            'site': t.site,
            'selected': t == current,
            'routeId': t.routeId,
          },
      ]);
    unawaited(storage.save());
  }

  bool add(BrowserSessionProfile profile, String url) {
    if (profile.isIsolated == chatOnly ||
        (chatOnly && profile.id != 'browser-chat') ||
        tabs.length >= 6) return false;
    _track(BrowserTab(profile, url));
    select(tabs.length - 1);
    return true;
  }

  void select(int i) {
    if (i < 0 || i >= tabs.length) return;
    visible = true;
    index = i;
    current.resident = true;
    current.recover();
    checkpoint();
    notifyListeners();
  }

  void minimize() {
    if (!visible) return;
    visible = false;
    checkpoint();
    notifyListeners();
  }

  void resume() {
    // A minimized resident view can have its content process terminated
    // while the app is suspended. Don't create, reload or rerun a healthy tab.
    if (tabs.isNotEmpty && current.resident) current.recover();
  }

  Future<void> _forgetCheckpoint(BrowserTab tab) async {
    try {
      final ok = await BrowserBridge.control
          .invokeMethod<bool>('forgetCheckpoint', {
            'profile': owner.key(tab.profile.id),
            'checkpoint': tab.routeId,
          })
          .timeout(const Duration(seconds: 3));
      if (ok != true) throw StateError('Checkpoint not removed');
    } catch (_) {
      // The tab itself is closed and no URL is in the workspace. Report any
      // unknown secure-deletion outcome; account reset can remove all records.
      if (!_disposed) {
        checkpointWarning =
            'أُغلق التبويب، لكن تعذّر تأكيد حذف رابط الاستعادة. امسح بيانات هذا الحساب عند الحاجة.';
        notifyListeners();
      }
    }
  }

  void close() {
    if (tabs.isEmpty) return;
    final tab = tabs.removeAt(index);
    _lastSites.remove(tab);
    if (tab.profile.isIsolated) unawaited(_forgetCheckpoint(tab));
    tab.dispose();
    if (tabs.isEmpty) {
      visible = false;
      index = 0;
      checkpoint();
      notifyListeners();
    } else {
      select(index.clamp(0, tabs.length - 1));
    }
  }

  void pressure() {
    // Keep the selected page even when minimized. Offload inactive views only.
    for (final t in tabs) {
      if (t != current && t.resident) t.evict();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final t in tabs) {
      t.dispose();
    }
    super.dispose();
  }
}
