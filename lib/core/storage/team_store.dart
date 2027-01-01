import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'phone_profile.dart';

enum TeamKind { app, video }

typedef _Row = Map<String, dynamic>;
typedef TeamEdit = ({int author, String text, int version});
typedef TeamSource = ({String name, String sha256, int size, int author, int version});

TeamSource _sourceMetadata(_Row source) {
  final name = source['name'], hash = source['sha256'], size = source['size'];
  final author = source['author'], version = source['version'];
  if (name is! String || !RegExp(r'^[a-z][a-z0-9_]{2,35}\.zip$').hasMatch(name) ||
      hash is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
      size is! int || size < 4 || size > 64000 ||
      author is! int || author < 1 || author > 5 ||
      version is! int || version < 1) throw const FormatException('Invalid source metadata');
  return (name: name, sha256: hash, size: size, author: author, version: version);
}

/// Shared material is opt-in. No reference to a private workspace or session.
class TeamView {
  TeamView._(_Row row, PhoneProfile who)
      : id = row['id'],
        name = row['name'],
        kind = TeamKind.values.byName(row['kind']),
        owner = row['owner'],
        revision = row['revision'],
        invited = (row['invites'] as List).contains(who.number),
        members = List<int>.unmodifiable(row['members']),
        invites = List<int>.unmodifiable(row['invites']),
        sources = List<TeamSource>.unmodifiable([
          if ((row['members'] as List).contains(who.number))
            for (final source in (row['sources'] as List? ?? const []))
              _sourceMetadata(source as _Row)
        ]),
        history = List<TeamEdit>.unmodifiable([
          if ((row['members'] as List).contains(who.number))
            for (final edit in row['history'])
              (
                author: edit['author'] as int,
                text: edit['text'] as String,
                version: edit['version'] as int
              )
        ]);
  final String id, name;
  final TeamKind kind;
  final int owner, revision;
  final bool invited;
  final List<int> members, invites;
  final List<TeamEdit> history;
  final List<TeamSource> sources;
}

class TeamConflict implements Exception {}

class TeamStore {
  TeamStore(Directory root, this.profile)
      : _file = File('${root.path}/teams-v1.json');
  final PhoneProfile profile;
  final File _file;
  int get _me => profile.number;
  // Only one Flutter isolate writes this local store. Serialize even across
  // profile transitions and re-read membership before committing each edit.
  static Future<void> _tail = Future.value();
  Future<T> _access<T>(T Function(List<_Row>) action, {bool write = true}) {
    final next = _tail.then((_) async {
      final rows = await _file.exists()
          ? (jsonDecode(await _file.readAsString()) as List).cast<_Row>()
          : <_Row>[];
      final result = action(rows);
      if (write) {
        final data = utf8.encode(jsonEncode(rows));
        if (data.length > 16 * 1024 * 1024) throw StateError('full');
        await _file.parent.create(recursive: true);
        final tmp = File('${_file.path}.tmp');
        await tmp.writeAsBytes(data, flush: true);
        await tmp.rename(_file.path);
      }
      return result;
    });
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  Future<List<TeamView>> list() => _access(
      (rows) => [
            for (final row in rows)
              if ((row['members'] as List).contains(_me) ||
                  (row['invites'] as List).contains(_me))
                TeamView._(row, profile)
          ],
      write: false);

  Future<void> create(String title, TeamKind kind, Set<PhoneProfile> invited) {
    final name = title.trim();
    final targets =
        invited.where((p) => p != profile).map((p) => p.number).toList();
    return _access((rows) {
      if (name.isEmpty || name.length > 80 || targets.isEmpty)
        throw const FormatException();
      final random = Random.secure();
      rows.add({
        'id': base64UrlEncode(List.generate(16, (_) => random.nextInt(256))),
        'name': name,
        'kind': kind.name,
        'owner': _me,
        'revision': 1,
        'members': [_me],
        'invites': targets,
        'history': [],
        'sources': []
      });
    });
  }

  Future<void> _change(TeamView view,
          void Function(_Row row, List members, List invites) apply) =>
      _access((rows) {
        final row = rows.singleWhere((r) => r['id'] == view.id,
            orElse: () => throw TeamConflict());
        if (row['revision'] != view.revision) throw TeamConflict();
        apply(row, row['members'] as List, row['invites'] as List);
        row['revision'] = view.revision + 1;
      });

  Future<void> respond(TeamView view, bool accept) =>
      _change(view, (row, members, invites) {
        if (!invites.remove(_me)) throw TeamConflict();
        if (accept) members.add(_me);
      });

  Future<void> membership(TeamView view, PhoneProfile target, bool invite) =>
      _change(view, (row, members, invites) {
        if (row['owner'] != _me || target == profile) throw TeamConflict();
        if (invite) {
          if (members.contains(target.number) ||
              invites.contains(target.number)) throw TeamConflict();
          invites.add(target.number);
        } else {
          members.remove(target.number);
          invites.remove(target.number);
        }
      });

  Future<void> publish(TeamView view, String text) =>
      _change(view, (row, members, invites) {
        if (!members.contains(_me)) throw TeamConflict();
        if (text.trim().isEmpty || text.length > 64000)
          throw const FormatException();
        final history = row['history'] as List;
        history
            .add({'author': _me, 'text': text, 'version': view.revision + 1});
        if (history.length > 30) history.removeAt(0);
      });

  /// Publish an explicitly selected, SHA-verified source ZIP, never a private
  /// workspace path. An accepted member may add a bounded immutable snapshot.
  Future<void> publishSource(TeamView view, String name, List<int> bytes,
      String expectedHash) {
    if (bytes.length < 4 || bytes.length > 64000 ||
        bytes.any((b) => b < 0 || b > 255) ||
        !RegExp(r'^[a-z][a-z0-9_]{2,35}\.zip$').hasMatch(name) ||
        bytes[0] != 0x50 || bytes[1] != 0x4b || bytes[2] != 3 || bytes[3] != 4 ||
        sha256.convert(bytes).toString() != expectedHash) {
      throw const FormatException('Invalid source archive');
    }
    // Copy before the serialized async write so callers cannot mutate bytes.
    final data = base64Encode(bytes);
    final size = bytes.length;
    return _change(view, (row, members, invites) {
      if (!members.contains(_me) || row['kind'] != TeamKind.app.name) {
        throw TeamConflict();
      }
      final sources = row.putIfAbsent('sources', () => <_Row>[]) as List;
      if (sources.length >= 20 ||
          sources.any((source) => source['sha256'] == expectedHash)) {
        throw TeamConflict();
      }
      sources.add({
        'name': name,
        'sha256': expectedHash,
        'size': size,
        'author': _me,
        'version': view.revision + 1,
        'data': data,
      });
    });
  }

  /// Recheck current membership, exact revision and payload digest. Listing
  /// an invitation never reveals source metadata or the encoded payload.
  Future<List<int>> readSource(TeamView view, String hash) => _access((rows) {
    final row = rows.singleWhere((r) => r['id'] == view.id,
        orElse: () => throw TeamConflict());
    if (row['revision'] != view.revision || !(row['members'] as List).contains(_me) ||
        row['kind'] != TeamKind.app.name) throw TeamConflict();
    final source = (row['sources'] as List? ?? []).singleWhere(
        (r) => r['sha256'] == hash, orElse: () => throw TeamConflict()) as _Row;
    final meta = _sourceMetadata(source);
    final encoded = source['data'];
    if (encoded is! String || encoded.length > 86000) {
      throw const FormatException('Invalid source payload');
    }
    final bytes = base64Decode(encoded);
    if (bytes.length != meta.size ||
        sha256.convert(bytes).toString() != meta.sha256) {
      throw const FormatException('Source hash mismatch');
    }
    return List<int>.unmodifiable(bytes);
  }, write: false);

  /// An explicit member export saves a separate verified copy under that
  /// profile's documents. Never interpret archive paths or execute the ZIP.
  Future<File> exportSource(TeamView view, String hash, Directory documents) async {
    final bytes = await readSource(view, hash);
    final root = Directory('${profile.directory(documents).path}/shared-sources');
    await root.create(recursive: true);
    final destination = File('${root.path}/ColabSuper-shared-$hash.zip');
    final type = await FileSystemEntity.type(destination.path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      if (type != FileSystemEntityType.file ||
          sha256.convert(await destination.readAsBytes()).toString() != hash) {
        throw const FormatException('Conflicting source export');
      }
      return destination;
    }
    final temp = await root.createTemp('source-');
    try {
      final part = await File('${temp.path}/archive').writeAsBytes(bytes, flush: true);
      // No automatic overwrite of an existing unrelated file.
      final type = await FileSystemEntity.type(destination.path, followLinks: false);
      if (type != FileSystemEntityType.notFound) throw TeamConflict();
      return await part.rename(destination.path);
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
