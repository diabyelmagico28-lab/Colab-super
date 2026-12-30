import 'dart:io';

import 'workspace_codec.dart';
import 'workspace_storage.dart';

class FileWorkspaceStorage extends WorkspaceStorage {
  FileWorkspaceStorage._(this._file, this.data);

  final File _file;
  @override
  final WorkspaceData data;
  Future<void>? _writing;
  bool _pending = false;

  static Future<FileWorkspaceStorage> open(Directory directory) async {
    await directory.create(recursive: true);
    final file = File('${directory.path}/workspace.json');
    final backup = File('${file.path}.bak');
    final temporary = File('${file.path}.tmp');
    for (final candidate in [file, temporary, backup]) {
      if (!await candidate.exists()) continue;
      WorkspaceData parsed;
      try {
        parsed = decodeWorkspace(await candidate.readAsString());
      } on UnsupportedWorkspaceVersion {
        rethrow;
      } on FileSystemException {
        rethrow;
      } catch (_) {
        continue;
      }
      final store = FileWorkspaceStorage._(file, parsed);
      if (candidate != file) {
        if (await file.exists()) {
          await file.rename(
              '${file.path}.damaged-${DateTime.now().microsecondsSinceEpoch}');
        }
        await candidate.copy(file.path);
        store.error.value = 'استعدنا نسخة محلية سابقة. راجع آخر الرسائل.';
      }
      return store;
    }
    // Never start over if any committed snapshot exists.
    if (await file.exists() || await backup.exists()) {
      throw const FormatException('Unreadable workspace');
    }
    final store = FileWorkspaceStorage._(file, WorkspaceData());
    if (await temporary.exists()) {
      // First save interrupted before the atomic rename. Keep the fragment.
      await temporary.rename(
          '${temporary.path}.damaged-${DateTime.now().microsecondsSinceEpoch}');
      store.error.value =
          'توقّف الحفظ الأول قبل اكتماله. احتفظنا بالملف الجزئي.';
    }
    return store;
  }

  @override
  Future<void> save() {
    _pending = true;
    return _writing ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_pending) {
        _pending = false;
        try {
          final temp = File('${_file.path}.tmp');
          await temp.writeAsString(encodeWorkspace(data), flush: true);
          if (await _file.exists()) {
            final copy = await _file.copy('${_file.path}.bak.tmp');
            await copy.rename('${_file.path}.bak');
          }
          await temp.rename(_file.path);
          error.value = null;
        } catch (_) {
          error.value = 'تعذّر حفظ التغييرات على الجهاز.';
        }
      }
    } finally {
      _writing = null;
    }
  }
}
