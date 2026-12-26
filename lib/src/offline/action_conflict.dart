import '../actions/action_result.dart';
import 'conflict_resolver.dart';
import 'held_action.dart';

/// The server says that what an action changes has changed under it
/// (15 §15.5).
class ActionConflict {
  ActionConflict._(this._sent,
      {this.server, this.path, this.version = const {}, this.lastModified});

  /// The conflict [result] reports about [sent]; null for none. A tool names
  /// it with the code `CONFLICT`, an HTTP answer with the status 409 or 412.
  static ActionConflict? of(HeldAction sent, ActionResult result) {
    if (!result.success) {
      if (result.errorCode != ConflictResolver.conflictCode) return null;
      final details = result.errorDetails ?? const <String, dynamic>{};
      final version = details['version'];
      return ActionConflict._(
        sent,
        server: details['server'],
        path: details['path'] as String?,
        version: version is Map ? version.cast<String, dynamic>() : const {},
        lastModified: DateTime.tryParse(
            '${details['lastModified'] ?? (version is Map ? version['lastModified'] : null)}'),
      );
    }
    final data = result.data;
    if (sent.values['type'] != 'client.httpRequest' ||
        data is! Map ||
        (data['status'] != 409 && data['status'] != 412)) {
      return null;
    }
    String? header(String name) => (data['headers'] as Map?)
        ?.entries
        .where((entry) => '${entry.key}'.toLowerCase() == name)
        .firstOrNull
        ?.value
        ?.toString();
    final etag = header('etag');
    final modified = header('last-modified');
    return ActionConflict._(
      sent,
      server: data['data'],
      version: {
        if (etag != null) 'If-Match': etag,
        if (modified != null) 'If-Unmodified-Since': modified,
      },
      lastModified: _httpDate(modified),
    );
  }

  final HeldAction _sent;

  /// What the server holds.
  final Object? server;

  /// Where in the parameters the change stands; null for all of them.
  final String? path;

  /// The server's version, by the names the action carries its own under.
  final Map<String, dynamic> version;
  final DateTime? lastModified;

  bool get _overHttp => _sent.values['type'] == 'client.httpRequest';

  /// Where the action carries what it writes.
  String get _slot => _overHttp
      ? 'body'
      : _sent.values['type'] == 'tool'
          ? 'params'
          : 'content';

  /// What the action wanted to write.
  Object? get client {
    Object? value = _sent.values[_slot];
    if (path == null) {
      return value is Map && !_overHttp
          ? {
              for (final MapEntry(:key, :value) in value.entries)
                if (!version.containsKey(key)) key: value,
            }
          : value;
    }
    for (final step in path!.split('.')) {
      value = value is Map ? value[step] : null;
    }
    return value;
  }

  /// `event.conflict`.
  Map<String, dynamic> toJson() => {
        'server': server,
        'client': client,
        'path': path,
        if (lastModified != null)
          'lastModified': lastModified!.toUtc().toIso8601String(),
      };

  /// The failure of an action whose change is given up.
  ActionResult get failure => ActionResult.error(
      'What the action changes was changed on the server',
      errorCode: ConflictResolver.conflictCode,
      errorDetails: toJson());

  /// The action to send in its place under [strategy], written at [writtenAt];
  /// null where the server's side stands.
  HeldAction? answer(ConflictStrategy strategy, DateTime writtenAt) {
    final server = lastModified;
    final clientIsNewer = server == null || writtenAt.isAfter(server);
    switch (strategy) {
      case ConflictStrategy.serverWins:
      case ConflictStrategy.manual:
        return null;
      case ConflictStrategy.clientWins:
        return _again(client);
      case ConflictStrategy.lastWriteWins:
        return clientIsNewer ? _again(client) : null;
      case ConflictStrategy.merge:
        return _again(_merged(this.server, client, clientIsNewer));
    }
  }

  static Object? _merged(Object? server, Object? client, bool clientIsNewer) {
    if (server is Map && client is Map) {
      return <String, dynamic>{
        for (final key in {...server.keys, ...client.keys})
          '$key': !client.containsKey(key)
              ? server[key]
              : !server.containsKey(key)
                  ? client[key]
                  : _merged(server[key], client[key], clientIsNewer),
      };
    }
    return clientIsNewer ? client : server;
  }

  /// The action writing [value] over the version the server has.
  HeldAction _again(Object? value) {
    final written = _placed(_sent.values[_slot], path?.split('.'), value);
    if (_overHttp) {
      final headers = <String, dynamic>{
        ...?(_sent.values['headers'] as Map?)?.cast<String, dynamic>(),
      };
      for (final name in headers.keys.toList()) {
        for (final MapEntry(:key, :value) in version.entries) {
          if (name.toLowerCase() == key.toLowerCase()) headers[name] = value;
        }
      }
      return _sent.having({_slot: written, 'headers': headers});
    }
    return _sent.having({
      _slot: written is Map ? {...written, ...version} : written,
    });
  }

  static Object? _placed(Object? whole, List<String>? path, Object? value) {
    if (path == null || path.isEmpty) return value;
    return <String, dynamic>{
      if (whole is Map) ...whole.cast<String, dynamic>(),
      path.first:
          _placed(whole is Map ? whole[path.first] : null, path.sublist(1), value),
    };
  }

  static const List<String> _months = [
    'jan', 'feb', 'mar', 'apr', 'may', 'jun', //
    'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
  ];

  /// An HTTP date: `Wed, 21 Oct 2026 07:28:00 GMT`.
  static DateTime? _httpDate(String? text) {
    final match = text == null
        ? null
        : RegExp(r'(\d{1,2}) (\w{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2})')
            .firstMatch(text);
    if (match == null) return null;
    final month = _months.indexOf(match[2]!.toLowerCase()) + 1;
    if (month == 0) return null;
    return DateTime.utc(int.parse(match[3]!), month, int.parse(match[1]!),
        int.parse(match[4]!), int.parse(match[5]!), int.parse(match[6]!));
  }
}
