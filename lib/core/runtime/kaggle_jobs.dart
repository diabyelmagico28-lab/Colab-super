import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef KaggleJson = Map<String, dynamic>;
typedef KaggleRpc = Future<KaggleJson> Function(
  String method,
  String token,
  KaggleJson payload,
);
typedef KaggleFileReader = Future<String> Function(Uri url);

/// Independent, bounded private batch jobs. No live-server or GPU-pool identity
/// is inferred from Kaggle's job state.
class KaggleJob {
  KaggleJob(this.owner, this.slug, this.version) {
    if (!_ownerPattern.hasMatch(owner) ||
        !_slugPattern.hasMatch(slug) ||
        version < 1) {
      throw const FormatException('Invalid job reference');
    }
  }
  final String owner, slug;
  final int version;
  static final _ownerPattern = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');
  static final _slugPattern = RegExp(r'^colab-super-job-[a-f0-9]{24}$');
  String get ref => '$owner/$slug';
  KaggleJson get request => {
        'userName': owner,
        'kernelSlug': slug,
        'versionLabel': 'v$version',
      };
  KaggleJson toJson() => {'owner': owner, 'slug': slug, 'version': version};
  factory KaggleJob.fromJson(KaggleJson json) => KaggleJob(
        json['owner'] as String,
        json['slug'] as String,
        json['version'] as int,
      );
}

enum KaggleJobState {
  queued,
  running,
  complete,
  error,
  cancelling,
  cancelled,
  unknown;

  bool get terminal => const {complete, error, cancelled}.contains(this);
}

class KaggleFailure implements Exception {
  const KaggleFailure(this.code);
  final String code; // Fixed safe code only; never response bodies or URLs.
}

class KaggleOutput {
  KaggleOutput._(this.name, this._url);
  final String name;
  final Uri _url;
  bool get previewable =>
      const ['.txt', '.json', '.csv', '.md'].any(name.toLowerCase().endsWith);
}

class KaggleOutputs {
  const KaggleOutputs(this.files, this.more);
  final List<KaggleOutput> files;
  final bool more;
}

/// Wire format taken from the official Kaggle Python SDK KernelsApiService and
/// OAuthService. Credentials are sent solely to api.kaggle.com, never CDN URLs.
class KaggleJobsApi {
  KaggleJobsApi({KaggleRpc? rpc, KaggleFileReader? readFile})
      : _rpc = rpc ?? _httpRpc,
        _readFile = readFile ?? _httpFile;
  final KaggleRpc _rpc;
  final KaggleFileReader _readFile;
  static const _kernels = 'kernels.KernelsApiService/';
  static const _introspect = 'security.OAuthService/IntrospectToken';
  static const int _maxResponse = 4 * 1024 * 1024;
  static const int maxPreview = 256 * 1024;
  static const _methods = {
    _introspect,
    '${_kernels}SaveKernel',
    '${_kernels}GetKernelSessionStatus',
    '${_kernels}ListKernelSessionOutput',
  };

  static bool validToken(String token) =>
      RegExp(r'^[A-Za-z0-9._~-]{16,2048}$').hasMatch(token);
  static Uri endpoint(String method) {
    if (!_methods.contains(method)) throw const KaggleFailure('invalid');
    return Uri.https('api.kaggle.com', '/v1/$method');
  }

  static Future<KaggleJson> _httpRpc(
    String method,
    String token,
    KaggleJson payload,
  ) async {
    if (!validToken(token)) throw const KaggleFailure('auth');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      return await (() async {
        final request = await client.postUrl(endpoint(method));
        request.followRedirects = false;
        request.headers.contentType = ContentType.json;
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.write(jsonEncode(payload));
        final response = await request.close();
        if (response.statusCode != 200) {
          throw KaggleFailure(switch (response.statusCode) {
            401 || 403 => 'auth',
            404 => 'missing',
            429 => 'quota',
            _ => 'http',
          });
        }
        final value = jsonDecode(
          utf8.decode(await _readBounded(response, _maxResponse)),
        );
        if (value is! KaggleJson) throw const KaggleFailure('protocol');
        if (value['code'] is int && (value['code'] as int) >= 400) {
          throw const KaggleFailure('http');
        }
        return value;
      })()
          .timeout(const Duration(seconds: 35));
    } on TimeoutException {
      throw const KaggleFailure('timeout');
    } on KaggleFailure {
      rethrow;
    } catch (_) {
      throw const KaggleFailure('network');
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<int>> _readBounded(
    HttpClientResponse response,
    int max,
  ) async {
    if (response.contentLength > max) throw const KaggleFailure('size');
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > max) throw const KaggleFailure('size');
      bytes.addAll(chunk);
    }
    return bytes;
  }

  Future<String> authenticate(String token) async {
    if (!validToken(token)) throw const KaggleFailure('auth');
    final body = await _rpc(_introspect, token, {'token': token});
    final owner = body['username'];
    if (body['active'] != true ||
        owner is! String ||
        !KaggleJob._ownerPattern.hasMatch(owner)) {
      throw const KaggleFailure('auth');
    }
    return owner;
  }

  static KaggleJob newJob(String owner) {
    final random = Random.secure();
    final suffix = List.generate(
      12,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return KaggleJob(owner, 'colab-super-job-$suffix', 1);
  }

  Future<void> submit(
    String token,
    KaggleJob job,
    String code, {
    required bool gpu,
  }) async {
    if (job.version != 1 ||
        code.trim().isEmpty ||
        utf8.encode(code).length > 65536 ||
        code.contains(token)) {
      throw const KaggleFailure('invalid');
    }
    // Revalidate owner before any write; never overwrite a known notebook.
    if (await authenticate(token) != job.owner)
      throw const KaggleFailure('auth');
    // One explicit request, never automatically retry a possibly accepted write.
    final value = await _rpc('${_kernels}SaveKernel', token, {
      'slug': job.ref,
      'newTitle': job.slug,
      'text': code,
      'language': 'python',
      'kernelType': 'script',
      'isPrivate': true,
      'enableGpu': gpu,
      'enableTpu': false,
      if (gpu) 'machineShape': 'NvidiaTeslaT4',
      'enableInternet': false,
      'kernelExecutionType': 'SAVE_AND_RUN_ALL',
      'sessionTimeoutSeconds': 1200,
    });
    if ((value['error'] ?? '') != '' ||
        value['ref'] != job.ref ||
        value['versionNumber'] != 1) {
      // The server may still have accepted the write: require status check,
      // not a second submission.
      throw const KaggleFailure('unconfirmed');
    }
  }

  Future<KaggleJobState> status(String token, KaggleJob job) async {
    final value = await _rpc(
      '${_kernels}GetKernelSessionStatus',
      token,
      job.request,
    );
    final raw = value['status'];
    final state = raw is String
        ? raw.toUpperCase().replaceFirst('KERNEL_WORKER_STATUS_', '')
        : raw;
    return switch (state) {
      'QUEUED' || 0 => KaggleJobState.queued,
      'RUNNING' || 1 => KaggleJobState.running,
      'COMPLETE' || 2 => KaggleJobState.complete,
      'ERROR' || 3 => KaggleJobState.error,
      'CANCEL_REQUESTED' || 4 => KaggleJobState.cancelling,
      'CANCEL_ACKNOWLEDGED' || 5 => KaggleJobState.cancelled,
      _ => KaggleJobState.unknown,
    };
  }

  static bool validOutputUri(Uri uri) {
    final host = uri.host.toLowerCase();
    return uri.scheme == 'https' &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        !uri.authority.contains('@') &&
        !uri.hasFragment &&
        (host == 'storage.googleapis.com' ||
            host.endsWith('.storage.googleapis.com') ||
            host.endsWith('.kaggleusercontent.com') ||
            host == 'www.kaggle.com' ||
            host == 'api.kaggle.com');
  }

  Future<KaggleOutputs> outputs(String token, KaggleJob job) async {
    if (await status(token, job) != KaggleJobState.complete) {
      throw const KaggleFailure('notComplete');
    }
    final value = await _rpc('${_kernels}ListKernelSessionOutput', token, {
      ...job.request,
      'pageSize': 50,
    });
    final entries = value['files'];
    if (entries is! List) throw const KaggleFailure('protocol');
    final output = <KaggleOutput>[];
    bool more = entries.length > 50 || (value['nextPageToken'] ?? '') != '';
    for (final file in entries.take(50)) {
      if (file is! Map ||
          file['fileName'] is! String ||
          file['url'] is! String) {
        more = true;
        continue;
      }
      final name = file['fileName'] as String;
      final uri = Uri.tryParse(file['url'] as String);
      if (name.isEmpty ||
          name.length > 240 ||
          name.contains(RegExp(r'[\x00-\x1f\\]')) ||
          name.startsWith('/') ||
          name.split('/').any((s) => s == '..' || s == '.') ||
          uri == null ||
          !validOutputUri(uri)) {
        more = true;
        continue;
      }
      output.add(KaggleOutput._(name, uri));
    }
    return KaggleOutputs(List.unmodifiable(output), more);
  }

  Future<String> preview(KaggleOutput file) async {
    if (!file.previewable || !validOutputUri(file._url)) {
      throw const KaggleFailure('invalid');
    }
    return _readFile(file._url);
  }

  static Future<String> _httpFile(Uri uri) async {
    if (!validOutputUri(uri)) throw const KaggleFailure('invalid');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      return await (() async {
        // A fresh client, with no Kaggle token or cookies. Reject redirects.
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        final response = await req.close();
        if (response.statusCode != 200) throw const KaggleFailure('download');
        return utf8.decode(await _readBounded(response, maxPreview));
      })()
          .timeout(const Duration(seconds: 30));
    } on KaggleFailure {
      rethrow;
    } catch (_) {
      throw const KaggleFailure('download');
    } finally {
      client.close(force: true);
    }
  }

  static const diagnosticScript = '''
import json, pathlib, subprocess
import shutil
completed = subprocess.run(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader"], capture_output=True, text=True, timeout=15) if shutil.which("nvidia-smi") else None
info = completed.stdout.strip() if completed and completed.returncode == 0 else ""
pathlib.Path("/kaggle/working/colab-super-result.json").write_text(json.dumps({"gpu_detected": bool(info), "gpu_info": info}, indent=2))
''';
}
