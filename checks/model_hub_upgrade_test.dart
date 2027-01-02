import 'package:colab_super/core/models/transport_contract.dart';
import 'package:colab_super/core/runtime/extended_model_catalog_data.dart';
import 'package:colab_super/core/runtime/runtime_sessions.dart';
import 'package:colab_super/core/runtime/session_transport.dart';
import 'package:colab_super/features/sessions/presentation/model_library.dart';
import 'package:colab_super/features/sessions/presentation/model_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _HubApi extends SessionApi {
  _HubApi() : super('http://localhost', 'x' * 32);
  final requests = <Json>[];

  @override
  Future<Json> request(String path,
      {Map<String, String>? query, Json? body}) async {
    if (body != null) requests.add(body);
    if (path == 'sessions') {
      return {
        'epoch': 'ep-1',
        'hostGroupId': 'hub',
        'channels': {},
      };
    }
    if (body?['action'] == 'search') {
      return {
        'results': [
          {
            'id': 'huihui-ai/Qwen3-Abliterated-GGUF',
            'revision': 'a' * 40,
            'task': 'text-generation',
            'tags': ['gguf', 'abliterated'],
            'files': ['qwen3-Q4_K_M.gguf', 'qwen3-Q8_0.gguf'],
            'source': body?['source'] ?? 'huggingface',
            'uncensored': true,
          }
        ],
      };
    }
    if (body?['action'] == 'hf_inspect') {
      return {
        'id': body?['repo'],
        'source': body?['source'] ?? 'huggingface',
        'revision': 'a' * 40,
        'license': 'apache-2.0',
        'uncensored': true,
        'variants': [
          {
            'file': 'qwen3-Q4_K_M.gguf',
            'name': 'qwen3-Q4_K_M.gguf',
            'quant': 'Q4_K_M',
            'size': 5000000000,
            'requiredMiB': 6800,
            'compatibility': 'optimal',
            'recommended': true,
            'reasonAr': 'ممتاز على كرت واحد',
          },
          {
            'file': 'qwen3-Q8_0.gguf',
            'name': 'qwen3-Q8_0.gguf',
            'quant': 'Q8_0',
            'size': 9000000000,
            'requiredMiB': 11500,
            'compatibility': 'tight',
            'recommended': false,
            'reasonAr': 'مناسب لكن الذاكرة ضيقة',
          },
        ],
      };
    }
    return {'configured': true};
  }
}

class _HubSessions extends RuntimeSessions {
  _HubSessions() : super(() {}, const ResilientTransportConfig());
  final api = _HubApi();
  final extendedCalls = <Json>[];
  bool configured = false;
  bool ollamaRunning = false;
  String? activeAction;

  @override
  ({SessionApi api, String epoch}) lookup(String host) =>
      (api: api, epoch: 'ep-1');

  Json _status() => {
        'configured': configured,
        'action': activeAction,
        'item': activeAction == null ? null : 'dolphin3:8b',
        'active': configured ? 'demo' : null,
        'metrics': {},
        'gpus': [
          {
            'index': 0,
            'name': 'Tesla T4',
            'uuid': 'GPU-a',
            'totalMiB': 15360,
            'freeMiB': 14800,
            'usedMiB': 560,
            'occupied': false,
            'usableMiB': 12496,
          }
        ],
        'gpuSummary': {
          'count': 1,
          'freeCount': 1,
          'totalMiB': 15360,
          'freeMiB': 14800,
          'usableMiB': 12496,
          'tier': 't4_16g',
        },
        'ollama': {
          'installed': ollamaRunning,
          'running': ollamaRunning,
          'active': null,
          'models': [],
          'runningModels': [],
          'vramMiB': 0,
        },
        'storage': {
          'activeDir': '/tmp/models',
          'diskFreeBytes': 50000000000,
          'driveMounted': true,
          'driveDir': '/content/drive/MyDrive/ColabSuper/models',
          'usingDrive': false,
        },
        'hfTokenConfigured': true,
        'progress': activeAction == null
            ? {'active': false}
            : {
                'active': true,
                'action': activeAction,
                'stage': 'downloading',
                'stageAr': 'جارٍ سحب طبقات النموذج إلى السيرفر',
                'item': 'dolphin3:8b',
                'runtime': 'ollama',
                'received': 2147483648,
                'size': 4294967296,
                'percent': 50,
                'speed': 52428800,
                'etaSeconds': 41,
              },
        'models': configured
            ? [
                {
                  'id': 'demo',
                  'name': 'Verified Demo',
                  'repo': 'org/demo',
                  'license': 'apache-2.0',
                  'revision': 'a' * 40,
                  'quant': 'Q4_K_M',
                  'language': 'multilingual',
                  'category': 'coding',
                  'source': 'huggingface',
                  'uncensored': false,
                  'received': 1024,
                  'size': 1024,
                  'speed': 0,
                  'present': true,
                  'devices': [0],
                  'compatibility': 'optimal',
                  'gpuTier': 't4_16g',
                  'reasonAr': 'ممتاز على كرت واحد',
                }
              ]
            : [],
        'catalog': [
          {
            'id': 'unc-dolphin3-8b',
            'name': 'Dolphin 3 8B (Uncensored)',
            'repoOrTag': 'dolphin3:8b',
            'category': 'chat',
            'quant': 'Q4_K_M',
            'sizeBytes': 5261334937,
            'requiredMiB': 6656,
            'gpuTier': 't4_16g',
            'compatibility': 'optimal',
            'uncensored': true,
            'supportsVision': false,
            'installed': false,
            'active': false,
            'summaryAr': 'نموذج مفتوح غير مقيد',
            'reasonAr': 'ممتاز على كرت واحد',
          },
          {
            'id': 'ollama-llama3-3-70b-a100',
            'name': 'Llama 3.3 70B (A100)',
            'repoOrTag': 'llama3.3:70b',
            'category': 'chat',
            'quant': 'Q4_K_M',
            'sizeBytes': 45634027520,
            'requiredMiB': 47104,
            'gpuTier': 'a100_40g',
            'compatibility': 'incompatible',
            'uncensored': false,
            'supportsVision': false,
            'installed': false,
            'active': false,
            'summaryAr': 'مخصص لكرت A100',
            'reasonAr': 'لا يكفي VRAM',
          },
        ],
      };

  @override
  Future<Json> manage(String host, {String? action, String? id}) async =>
      _status();

  @override
  Future<Json> modelRequest(String host, Json payload) async {
    extendedCalls.add(payload);
    if (payload['action'] == 'model_preflight') {
      return {
        'verified': true,
        'resourcesFit': true,
        'engineReady': true,
        'startReady': true,
        'diskFits': true,
        'size': 5000000000,
        'requiredMiB': 6800,
        'availableMiB': 12000,
        'devices': [0],
        'revision': payload['revision'] ?? 'a' * 40,
        'digest': 'b' * 64,
      };
    }
    if (payload['action'] == 'setup_engine' && payload['engine'] == 'llama') {
      configured = true;
    } else if (payload['action'] == 'setup_engine' &&
        payload['engine'] == 'ollama') {
      ollamaRunning = true;
    } else if (payload['action'] == 'cancel') {
      activeAction = null;
    }
    return _status();
  }
}

void main() {
  testWidgets('offline library includes ollama/uncensored and GPU tier filters',
      (tester) async {
    final sessions = _HubSessions();
    addTearDown(sessions.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelLibrary(sessions)));
    await tester.pumpAndSettle();
    expect(extendedModelCatalogRows.length, greaterThanOrEqualTo(30));

    await tester.tap(find.text('استعراض دليل دون اتصال'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تصفية النماذج'));
    await tester.pumpAndSettle();
    final source = find.byKey(const ValueKey('model-filter-source'));
    await tester.ensureVisible(source);
    await tester.tap(source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Uncensored').last);
    await tester.pumpAndSettle();
    final memory = find.byKey(const ValueKey('model-filter-memory'));
    await tester.ensureVisible(memory);
    await tester.scrollUntilVisible(
        find.textContaining('Dolphin 3 8B (Uncensored)'), 160,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    expect(find.textContaining('Dolphin 3 8B (Uncensored)'), findsOneWidget);
    expect(find.text('Qwen2.5-Coder-7B'), findsNothing);

    await tester.scrollUntilVisible(memory, -160,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.tap(memory);
    await tester.pumpAndSettle();
    await tester.tap(find.text('A100 40GB+').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Dolphin 3 8B (Uncensored)'), findsNothing);
  });

  testWidgets('manager shows GPU bar, engine setup, Drive chip, HF_TOKEN pill',
      (tester) async {
    final s = _HubSessions();
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'hub')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('الموارد'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Tesla T4'), findsOneWidget);
    expect(find.text('HF_TOKEN مفعّل'), findsOneWidget);
    expect(find.text('حفظ على Google Drive'), findsOneWidget);
    expect(find.text('تجهيز محرك llama.cpp (CUDA)'), findsOneWidget);
    expect(find.text('تجهيز وتشغيل Ollama'), findsOneWidget);

    await tester.tap(find.text('تجهيز محرك llama.cpp (CUDA)'));
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last, {'action': 'setup_engine', 'engine': 'llama'});

    await tester.tap(find.text('تجهيز وتشغيل Ollama'));
    await tester.pumpAndSettle();
    expect(
        s.extendedCalls.last, {'action': 'setup_engine', 'engine': 'ollama'});

    await tester.ensureVisible(find.text('تفريغ الـ VRAM'));
    await tester.tap(find.text('تفريغ الـ VRAM'));
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last, {'action': 'unload_all'});
  });

  testWidgets('progress card displays percent, speed, ETA and cancel',
      (tester) async {
    final s = _HubSessions()..activeAction = 'ollama_pull';
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'hub')));
    await tester.pump();
    expect(find.textContaining('50%'), findsOneWidget);
    expect(find.textContaining('50.0 MiB/s'), findsOneWidget);
    expect(find.textContaining('41 ث'), findsOneWidget);
    await tester.ensureVisible(find.text('إلغاء العملية'));
    await tester.tap(find.text('إلغاء العملية'));
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last['action'], 'cancel');
  });

  testWidgets(
      'HF search inspect picks auto-quant and triggers direct server download',
      (tester) async {
    final s = _HubSessions()..configured = true;
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'hub')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const ValueKey('search')));
    await tester.enterText(find.byKey(const ValueKey('search')), 'qwen3');
    await tester.pump();
    await tester.ensureVisible(find.text('بحث Hugging Face'));
    await tester.tap(find.text('بحث Hugging Face'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
        find.text('huihui-ai/Qwen3-Abliterated-GGUF').hitTestable(), 140,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    await tester
        .tap(find.text('huihui-ai/Qwen3-Abliterated-GGUF').hitTestable());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.text('عرض ملفات GGUF والتحميل').hitTestable(), 130,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('عرض ملفات GGUF والتحميل').hitTestable());
    await tester.pumpAndSettle();

    expect(find.text('⭐ أفضل تقدير للكرت'), findsOneWidget);
    expect(find.text('تقدير مناسب لكرتك'), findsWidgets);
    await tester.scrollUntilVisible(
        find.text('تحميل وتشغيل على السيرفر').first.hitTestable(), 130,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('تحميل وتشغيل على السيرفر').first);
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last['action'], 'model_preflight');
    await tester.tap(
        find.widgetWithText(FilledButton, 'تحميل وتشغيل على السيرفر').last);
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last['action'], 'hf_install_start');
    expect(s.extendedCalls.last['repo'], 'huihui-ai/Qwen3-Abliterated-GGUF');
    expect(s.extendedCalls.last['file'], 'qwen3-Q4_K_M.gguf');
  });

  testWidgets('Ollama custom tag dialog triggers ollama_install_start',
      (tester) async {
    final s = _HubSessions()..ollamaRunning = true;
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'hub')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('سحب نموذج Ollama بالاسم'));
    await tester.tap(find.text('سحب نموذج Ollama بالاسم'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).last, 'dolphin3:8b');
    await tester.tap(find.text('تنزيل وتشغيل على السيرفر'));
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last['action'], 'model_preflight');
    await tester.tap(
        find.widgetWithText(FilledButton, 'تحميل وتشغيل على السيرفر').last);
    await tester.pumpAndSettle();
    expect(s.extendedCalls.last, {
      'action': 'ollama_install_start',
      'tag': 'dolphin3:8b',
      'digest': 'b' * 64,
    });
  });

  testWidgets('compatible GPU filter hides incompatible 70B model',
      (tester) async {
    final s = _HubSessions()..ollamaRunning = true;
    addTearDown(s.api.close);
    await tester.pumpWidget(MaterialApp(home: ModelManager(s, 'hub')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
        find.textContaining('Llama 3.3 70B (A100)'), 180,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    expect(find.textContaining('Llama 3.3 70B (A100)'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('تصفية النماذج'), -180,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.tap(find.text('تصفية النماذج'));
    await tester.pumpAndSettle();
    final memory = find.byKey(const ValueKey('model-filter-memory'));
    await tester.ensureVisible(memory);
    await tester.tap(memory);
    await tester.pumpAndSettle();
    await tester.tap(find.text('المتوافق مع كرتي').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.textContaining('Dolphin 3 8B (Uncensored)'), 140,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    expect(find.textContaining('Dolphin 3 8B (Uncensored)'), findsOneWidget);
    expect(find.textContaining('Llama 3.3 70B (A100)'), findsNothing);
  });
}
