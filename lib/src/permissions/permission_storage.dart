/// Permission storage for MCP UI DSL v1.1
///
/// Keeps the person's permission decisions in the store the host supplies.
library permission_storage;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show DecisionRecords;

/// Where the person's decisions are kept on the device: text values under
/// text keys. The host supplies it ([PermissionStorage.store]) — preferences,
/// a keychain, a database — and the package writes to nothing itself.
abstract class DecisionStore {
  /// The value under [key], or null where there is none.
  Future<String?> read(String key);

  /// Puts [value] under [key].
  Future<void> write(String key, String value);

  /// Removes what is under [key].
  Future<void> remove(String key);

  /// Every key the store holds a value under.
  Future<Iterable<String>> keys();
}

/// Decisions held for as long as the process runs.
class _SessionDecisionStore implements DecisionStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> remove(String key) async => _values.remove(key);

  @override
  Future<Iterable<String>> keys() async => _values.keys.toList();
}

/// Stores and retrieves user permission decisions
class PermissionStorage {
  static const String _keyPrefix = 'mcp_permission_';
  static const String _decisionsKey = '${_keyPrefix}decisions';

  /// The store every decision on this device is kept in. A host sets it
  /// once, before a runtime starts. Left as it is, decisions last for the
  /// session: there is nowhere to keep them longer.
  static DecisionStore store = _SessionDecisionStore();

  /// Current server identifier for per-server permission scoping (PM-08)
  String? _serverId;

  /// The server identifier the decisions are scoped to, if one is set.
  ///
  /// Inside [inServer] it is the server named there: a weighing reads and
  /// writes the record of the server it is for through every await, while
  /// another server's weighing runs beside it.
  String? get serverId {
    final named = Zone.current[_serverZone];
    return named is _NamedServer ? named.id : _serverId;
  }

  /// The server set with [setServerId], whatever weighing is under way.
  String? get namedServerId => _serverId;

  static final Object _serverZone = Object();

  /// Runs [body] with [serverId] as the server every [PermissionStorage]
  /// reads and writes for, through whatever [body] awaits. Null is the
  /// record kept under no server's name.
  static T inServer<T>(String? serverId, T Function() body) =>
      runZoned(body, zoneValues: {_serverZone: _NamedServer(serverId)});

  /// Runs [body] outside any [inServer]: each storage is back to the server
  /// set on it.
  static T outsideServer<T>(T Function() body) =>
      runZoned(body, zoneValues: {_serverZone: null});

  /// Set the server identifier for per-server permission scoping
  void setServerId(String? serverId) {
    _serverId = serverId;
  }

  /// Get the effective storage key (includes server ID if set)
  String get _effectiveDecisionsKey {
    final serverId = this.serverId;
    if (serverId != null && serverId.isNotEmpty) {
      return '$_keyPrefix${serverId}_decisions';
    }
    return _decisionsKey;
  }

  /// Kept for callers that prepare the storage before use; the store is
  /// read when a decision is.
  Future<void> init() async {}

  /// Get a stored permission decision
  Future<PermissionDecision?> getDecision(
    String permissionType,
    String? scope,
  ) async {
    final decisions = await _readSettled(_effectiveDecisionsKey);
    final key = _makeKey(permissionType, scope);

    final stored = decisions[key];
    if (stored == null) return null;

    return PermissionDecision.fromJson(stored);
  }

  /// Store a permission decision
  Future<void> storeDecision(
    String permissionType,
    String? scope,
    PermissionDecision decision,
  ) async {
    final key = _makeKey(permissionType, scope);
    await _change(_effectiveDecisionsKey,
        (decisions) => decisions[key] = decision.toJson());
  }

  /// Told of what is cleared as it is cleared, so what is held in memory
  /// goes with it. The key is the decision's, null for every decision of
  /// the server. [PermissionManager] sets it; a host does not.
  static void Function(String? serverId, String? key)? onCleared;

  /// As [onCleared], for [clearEveryServer].
  static void Function()? onEveryServerCleared;

  /// Clears one decision, as if the person had never been asked: the next
  /// request asks. What runs under a grant cleared this way ends, as under
  /// a revocation. It takes effect at once; what is awaited is the store.
  Future<void> clearDecision(String permissionType, String? scope) async {
    final key = _makeKey(permissionType, scope);
    onCleared?.call(serverId, key);
    await _change(
        _effectiveDecisionsKey, (decisions) => decisions.remove(key));
  }

  /// Replaces every decision about [permissionType], for whichever scope,
  /// with its revocation. One write: what is decided after it is stored
  /// after it.
  Future<void> storeRevocation(String permissionType) =>
      _change(_effectiveDecisionsKey, (decisions) {
        decisions
            .removeWhere((key, _) => key.startsWith('$permissionType:'));
        decisions[permissionType] = PermissionDecision.revoke().toJson();
      });

  /// Clears every decision of the server in use, as [clearDecision] clears
  /// one.
  Future<void> clearAllDecisions() async {
    final storeKey = _effectiveDecisionsKey;
    onCleared?.call(serverId, null);
    await _inTurn(storeKey, () => store.remove(storeKey));
  }

  /// Moves when [clearEveryServer] begins and when it is done; what holds
  /// decisions in memory drops them when it changes.
  static int get clearedCount => _cleared;
  static int _cleared = 0;

  /// Clears every decision stored on this device, whichever server it was
  /// stored for. A host on a device several accounts share calls it when the
  /// account changes: the decisions of one person do not answer for the next.
  static Future<void> clearEveryServer() {
    _cleared++;
    onEveryServerCleared?.call();
    late final Future<void> clearing;
    clearing = _clearEveryServer().whenComplete(() {
      if (identical(_clearing, clearing)) _clearing = null;
    });
    return _clearing = clearing;
  }

  /// The [clearEveryServer] under way.
  static Future<void>? _clearing;

  static Future<void> _clearEveryServer() async {
    // A write under way holds the previous person's decisions: each key is
    // removed after the writes to it, one not stored yet included.
    final writing = _turns.keys.toList();
    final keys = {
      ...writing,
      for (final key in await store.keys())
        if (key.startsWith(_keyPrefix) && key.endsWith('decisions')) key,
    };
    try {
      await Future.wait([
        for (final key in keys) _inTurn(key, () => store.remove(key)),
      ]);
    } finally {
      // What was read while the keys were being removed is dropped too.
      _cleared++;
    }
  }

  /// Get all stored decisions
  ///
  /// A record that cannot be read is empty, or a [FormatException] where
  /// [strict]: what was refused or revoked in it is then not known.
  Future<Map<String, PermissionDecision>> getAllDecisions(
      {bool strict = false}) async {
    final decisions =
        await _readSettled(_effectiveDecisionsKey, strict: strict);
    return decisions.map(
      (key, value) => MapEntry(key, PermissionDecision.fromJson(value)),
    );
  }

  /// Check if a decision has expired
  bool isExpired(PermissionDecision decision) {
    if (decision.expiresAt == null) return false;
    return DateTime.now().isAfter(decision.expiresAt!);
  }

  /// Remove expired decisions
  Future<void> cleanupExpired() async {
    await _change(
        _effectiveDecisionsKey,
        (decisions) => decisions.removeWhere((_, value) =>
            isExpired(PermissionDecision.fromJson(value))));
  }

  // Private helpers

  String _makeKey(String permissionType, String? scope) =>
      DecisionRecords.entryKey(permissionType, scope);

  /// The writes under way, by the key they write. The decisions of one
  /// server are one stored value: a write reads it, changes it and writes
  /// it back, so two writes take turns or one of them is lost.
  static final Map<String, Future<void>> _turns = {};

  static Future<void> _inTurn(
      String storeKey, Future<void> Function() write) {
    final before = _turns[storeKey];
    final turn = before == null ? write() : before.then((_) => write());
    // The next write waits for this one whether or not it failed, and
    // nothing is kept once no write is under way.
    late final Future<void> settled;
    settled = turn.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_turns[storeKey], settled)) _turns.remove(storeKey);
    });
    _turns[storeKey] = settled;
    return turn;
  }

  /// Applies [change] to the decisions stored under [storeKey]. The key is
  /// the caller's, read before anything is awaited: a server named while
  /// the write waits does not receive another server's decision.
  Future<void> _change(String storeKey,
          void Function(Map<String, Map<String, dynamic>> decisions) change) =>
      _inTurn(storeKey, () async {
        final decisions = await _loadDecisions(storeKey);
        final before = jsonEncode(decisions);
        change(decisions);
        final after = jsonEncode(decisions);
        if (after != before) await store.write(storeKey, after);
      });

  /// The decisions under [storeKey] once the writes to it that are under
  /// way are over: one being cleared is not read back.
  Future<Map<String, Map<String, dynamic>>> _readSettled(String storeKey,
      {bool strict = false}) async {
    try {
      await _clearing;
    } on Object {
      // Whoever asked for the clearing hears of its failure.
    }
    await _turns[storeKey];
    return _loadDecisions(storeKey, strict: strict);
  }

  /// An entry that is not a decision is left out and the others are read:
  /// one damaged entry does not lose a revocation beside it. A record that
  /// cannot be read at all is empty, or a [FormatException] where [strict].
  Future<Map<String, Map<String, dynamic>>> _loadDecisions(String storeKey,
      {bool strict = false}) async {
    final json = await store.read(storeKey);
    if (json == null || json.isEmpty) return {};
    if (strict && jsonDecode(json) is! Map) {
      throw const FormatException('The stored decisions are not a record');
    }
    return DecisionRecords.decode(json)
        .map((key, decision) => MapEntry(key, decision.toJson()));
  }
}

/// The server a zone of [PermissionStorage.inServer] is for.
class _NamedServer {
  const _NamedServer(this.id);
  final String? id;
}

/// Represents a stored permission decision
class PermissionDecision {
  /// Whether permission was granted
  final bool granted;

  /// Whether permission was explicitly revoked
  final bool revoked;

  /// When the decision was made
  final DateTime decidedAt;

  /// When the decision expires (null = never)
  final DateTime? expiresAt;

  /// Whether to remember this decision
  final bool remember;

  /// Scope of the decision (e.g., specific path or domain)
  final String? scope;

  PermissionDecision({
    required this.granted,
    required this.decidedAt,
    this.revoked = false,
    this.expiresAt,
    this.remember = false,
    this.scope,
  });

  /// Create a decision that grants permission
  factory PermissionDecision.grant({
    bool remember = false,
    Duration? expiresIn,
    String? scope,
  }) {
    final now = DateTime.now();
    return PermissionDecision(
      granted: true,
      decidedAt: now,
      expiresAt: expiresIn != null ? now.add(expiresIn) : null,
      remember: remember,
      scope: scope,
    );
  }

  /// Create a decision that denies permission
  factory PermissionDecision.deny({
    bool remember = false,
    Duration? expiresIn,
    String? scope,
  }) {
    final now = DateTime.now();
    return PermissionDecision(
      granted: false,
      decidedAt: now,
      expiresAt: expiresIn != null ? now.add(expiresIn) : null,
      remember: remember,
      scope: scope,
    );
  }

  /// Create a decision that grants permission once without remembering
  factory PermissionDecision.grantOnce({
    String? scope,
  }) {
    return PermissionDecision(
      granted: true,
      decidedAt: DateTime.now(),
      remember: false,
      scope: scope,
    );
  }

  /// Create a decision marking a previously granted permission as revoked
  factory PermissionDecision.revoke({
    String? scope,
  }) {
    return PermissionDecision(
      granted: false,
      revoked: true,
      decidedAt: DateTime.now(),
      remember: true,
      scope: scope,
    );
  }

  factory PermissionDecision.fromJson(Map<String, dynamic> json) {
    return PermissionDecision(
      granted: json['granted'] as bool,
      revoked: json['revoked'] as bool? ?? false,
      decidedAt: DateTime.parse(json['decidedAt'] as String),
      expiresAt: json['expiresAt'] != null
          ? DateTime.parse(json['expiresAt'] as String)
          : null,
      remember: json['remember'] as bool? ?? false,
      scope: json['scope'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'granted': granted,
      if (revoked) 'revoked': true,
      'decidedAt': decidedAt.toIso8601String(),
      if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
      'remember': remember,
      if (scope != null) 'scope': scope,
    };
  }
}
