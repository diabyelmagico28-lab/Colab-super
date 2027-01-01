import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'phone_profile.dart';

enum TeamKind { app, video }

typedef _Row = Map<String, dynamic>;
typedef TeamEdit = ({int author, String text, int version});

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
        'history': []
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
}
