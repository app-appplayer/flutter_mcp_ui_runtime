/// Permission manager for MCP UI DSL v1.1
///
/// Orchestrates permission checking, storage, and prompts for client actions.
library permission_manager;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/ui_definition.dart';
import '../core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show
        DecisionRecords,
        DslRule,
        PermissionCategories,
        PermissionRules,
        StoredDecision;

import '../host/host_parts.dart'
    show HostRequest, PermissionRevoked, PermissionScope;
import '../utils/mcp_logger.dart';
import 'permission_checker.dart';
import 'permission_groups.dart';
import 'permission_storage.dart';
import 'trust_level.dart';

/// Manages permissions for client actions
class PermissionManager {
  /// Permission checker for validation
  final PermissionChecker _checker;

  /// Storage for user decisions
  final PermissionStorage _storage;

  /// Trust level manager for hierarchical permission enforcement
  final TrustLevelManager _trustLevelManager = TrustLevelManager();

  /// Permission group manager for grouped permission handling
  final PermissionGroupManager _groupManager = PermissionGroupManager();

  /// Whether permissions are enabled
  bool enabled = true;

  /// The current trust level governing permission access
  TrustLevel get trustLevel => _trustLevelManager.currentLevel;

  /// Set the trust level for this permission manager
  set trustLevel(TrustLevel level) {
    if (level == _trustLevelManager.currentLevel) return;
    _trustLevelManager.setLevel(level);
    statusRevision.value++;
  }

  /// When permission requests are presented to the user
  PermissionRequestTiming requestTiming = PermissionRequestTiming.justInTime;

  /// How permission prompts are displayed
  PermissionPromptVariant promptVariant = PermissionPromptVariant.modal;

  /// Access the permission group manager
  PermissionGroupManager get groupManager => _groupManager;

  /// Set of currently granted permission identifiers
  final Set<String> _grantedPermissions = {};

  /// Set of currently granted permission identifiers
  Set<String> get grantedPermissions => Set.unmodifiable(_grantedPermissions);

  /// Grant a permission by identifier: the host's own grant. It answers for
  /// the person's consent, and stands in for a category the declaration
  /// leaves out; it does not open what the trust level closes, widen what
  /// a declaration limits, or outrank a refusal the person left.
  ///
  /// It ends a revocation made since this manager was created. One left
  /// before — by an earlier session, or through a runtime that was closed —
  /// stands against it, whether or not the stored decisions are read yet: a
  /// host that grants as it opens does not undo what the person decided. A
  /// host that took the person's own answer records it with
  /// [recordDecision].
  void grant(String permission) {
    final type = PermissionRules.canonicalName(permission);
    _grantedPermissions.add(type);
    if (isRevoked(type) &&
        _revokedHere.contains(_key(type, _storage.serverId))) {
      // The revocation ends here and now; clearing its stored marker follows,
      // and a store that fails leaves the grant standing for this session.
      unawaited(_clearRevocation(type, null).catchError((Object _) {}));
    } else {
      statusRevision.value++;
    }
  }

  /// The categories the host has no part to perform. Such a category is
  /// `unavailable` (08 §8.4.5) and is not asked about: its action answers
  /// `UNSUPPORTED` from the missing part. Empty until the host's parts are
  /// known ([BuiltInPolicy.over]).
  Set<String> get hostLacks => _hostLacks;
  set hostLacks(Set<String> categories) {
    _hostLacks = Set<String>.unmodifiable(categories);
    statusRevision.value++;
  }

  Set<String> _hostLacks = const <String>{};

  /// The client actions and channel types a part the host supplied does not
  /// perform (`client.readFile` for a host that only lets the person choose
  /// a file). Such an action answers `UNSUPPORTED` before anything is
  /// weighed or asked.
  Set<String> get hostDoesNotPerform => _notPerformed;
  set hostDoesNotPerform(Set<String> types) {
    _notPerformed = Set<String>.unmodifiable(types);
    statusRevision.value++;
  }

  Set<String> _notPerformed = const <String>{};

  static const List<String> _channelTypes = [
    'client.watchFile',
    'client.watchDirectory',
    'client.systemMonitor',
    'client.websocket',
  ];

  /// Whether the host has nothing to do under [category]: no part for it,
  /// or a part that performs none of the actions and channels under it.
  bool _lacks(String category) {
    if (_hostLacks.contains(category)) return true;
    if (_notPerformed.isEmpty) return false;
    final under = [
      for (final action in ClientActionTypes.all)
        if (ClientPermissions.getRequiredPermission(action) == category)
          action,
      for (final channel in _channelTypes)
        if (ClientPermissions.getChannelPermission(channel) == category)
          channel,
    ];
    return under.isNotEmpty && under.every(_notPerformed.contains);
  }

  /// Whether [permission] is currently held.
  ///
  /// Used to cap what an embedded subtree may ask for: the effective set of a
  /// `view` is the intersection with its embedder's, never the union, so a
  /// device's own document cannot escalate through the screen it was given
  /// (permissions intersect, never add up).
  ///
  /// A permission the person revoked for the server in use is not held,
  /// whatever the host granted.
  bool isGranted(String permission) {
    final type = PermissionRules.canonicalName(permission);
    return _grantedPermissions.contains(type) && !isRevoked(type);
  }

  /// The application's declaration; a page's own overlays it (§8.4.2).
  final PermissionsConfig? _config;

  /// Create a permission manager with the given configuration
  PermissionManager(PermissionsConfig? config)
      : _config = config,
        _checker = PermissionChecker(config),
        _storage = PermissionStorage() {
    _managers.add(WeakReference<PermissionManager>(this));
    PermissionStorage.onCleared = _onCleared;
    PermissionStorage.onEveryServerCleared = _onEveryServerCleared;
  }

  /// Counts every change of a permission's status — a decision stored, a
  /// grant, a revocation — so what shows a status can follow it (§8.4.5).
  final ValueNotifier<int> statusRevision = ValueNotifier<int>(0);

  /// What is held for each server: decisions are kept per MCP server
  /// identity (08 §8.4.4), so naming another server changes which of them
  /// answer and loses none. Every manager over one store holds the same
  /// record: a revocation made through one runtime stands in every other
  /// runtime of the same server at once.
  static final Expando<_StoreDecisions> _byStore = Expando<_StoreDecisions>();

  static _StoreDecisions get _shared =>
      _byStore[PermissionStorage.store] ??= _StoreDecisions();

  Map<String?, _ServerDecisions> get _servers => _shared.servers;

  _ServerDecisions get _held => _servers[_storage.serverId] ??=
      (_ServerDecisions()..serverId = _storage.serverId);

  static final List<WeakReference<PermissionManager>> _managers = [];

  /// The managers over the store, this one among them. Each may show a
  /// status of any server: a status is read for the server its request
  /// names.
  static List<PermissionManager> get _everyManager {
    _managers.removeWhere((reference) => reference.target == null);
    return [
      for (final reference in _managers)
        if (reference.target case final manager?) manager,
    ];
  }

  /// Signals a change of what is held to everything that shows a status.
  ///
  /// Who listens is not part of the weighing that made the change: it reads
  /// for the server it names, or for the one named on its manager.
  static void _changed() {
    PermissionStorage.outsideServer(() {
      for (final manager in _everyManager) {
        manager.statusRevision.value++;
      }
    });
  }

  /// Runs [body] for the server in use as it is called: naming another one
  /// while [body] waits — on the store, on the person — moves none of it to
  /// that server's record.
  T _forServerInUse<T>(T Function() body) =>
      PermissionStorage.inServer(_storage.serverId, body);

  /// As [_forServerInUse] for a weighing. One that began before the host
  /// named any server follows the server the host names.
  T _weighing<T>(T Function() body) =>
      _storage.serverId == null ? body() : _forServerInUse(body);

  /// Runs [body] with [serverId] as the server in use, through whatever
  /// [body] awaits. A host that serves several servers and calls the
  /// manager itself — its own settings revoking a permission — names the
  /// server this way; the weighings of other servers go on beside it.
  T inServer<T>(String serverId, T Function() body) =>
      PermissionStorage.inServer(serverId, body);

  /// The decisions of the server in use, kept in memory: a status is read
  /// while a frame is built, and a revocation takes effect in the tick it
  /// is made. They are what was stored before this session, what this
  /// session stored, and what the person granted for this session only.
  Map<String, PermissionDecision> get _decisions => _held.decisions;

  final MCPLogger _logger = MCPLogger('PermissionManager');

  final StreamController<PermissionRevoked> _revoked =
      StreamController<PermissionRevoked>.broadcast(sync: true);

  /// The read of the stored decisions, begun when a status, a prompt or a
  /// channel first needs them: a manager that is only constructed reads
  /// nothing.
  /// Completes once the decisions stored before this session for the server
  /// in use are read.
  ///
  /// A server named while the read ran is the one in use by the time it is
  /// over, so the wait goes on to that server's read: whoever waited is
  /// answered with the decisions of the server in effect.
  Future<void> get ready async {
    while (true) {
      _followStore();
      final held = _held;
      await (held.loaded ??= _loadDecisions(held));
      if (identical(_servers[_storage.serverId], held)) return;
    }
  }

  Future<void> _loadDecisions(_ServerDecisions held) async {
    try {
      // The store is read for the server in use as the read begins; what
      // it returns is that server's, whichever is named by the time it
      // arrives.
      final stored = await _storage.getAllDecisions(strict: true);
      // Every stored decision was cleared while the read ran: what it read
      // is the previous person's.
      if (!identical(_servers[held.serverId], held)) return;
      // What this session already decided is newer than what was stored,
      // and what it cleared while the read ran stays cleared: a permission
      // revoked whole leaves no grant of one of its scopes behind.
      stored.forEach((key, decision) {
        if (held.dropped.contains(key)) return;
        final type = key.split(':').first;
        if (key != type && held.droppedUnder.contains(type)) return;
        if (!held.revokesStored) {
          held.decisions.putIfAbsent(key, () => decision);
          return;
        }
        // Everything was revoked while this could not be read.
        if (held.decisions.containsKey(key)) return;
        final scope = key == type ? null : key.substring(type.length + 1);
        final revoked = PermissionDecision.revoke(scope: scope);
        held.decisions[key] = revoked;
        _storage.storeDecision(type, scope, revoked).then<void>((_) {},
            onError: (Object error) {
          _logger.warning('A revocation of "$type" was not stored: $error');
        });
      });
      held.revokesStored = false;
      held
        ..isLoaded = true
        ..isUnreadable = false
        ..dropped.clear()
        ..droppedUnder.clear();
      _changed();
    } on Object {
      // The store could not be read, so a refusal or a revocation in it is
      // not known. What nothing in this session decided is put to the
      // person until a later request reads the store.
      held.loaded = null;
      if (held.isUnreadable) return;
      held.isUnreadable = true;
      _changed();
    }
  }

  /// Takes the decision under [key] out of what is held. One taken out
  /// while the stored decisions are still being read is not brought back
  /// by the read.
  void _drop(String key) {
    final held = _held;
    held.decisions.remove(key);
    if (!held.isLoaded) held.dropped.add(key);
  }

  /// Drops what is held in memory once every stored decision was cleared
  /// ([PermissionStorage.clearEveryServer]).
  static void _followStore() {
    final shared = _shared;
    if (shared.clearedSeen == PermissionStorage.clearedCount) return;
    shared.clearedSeen = PermissionStorage.clearedCount;
    shared.servers.clear();
  }

  /// Decisions of [server] were cleared from the store: the one under
  /// [key], or all of them.
  static void _onCleared(String? server, String? key) {
    _followStore();
    final servers = _shared.servers;
    final granted = <(String?, String)>[];
    // The record kept under no name is one, however it is asked for.
    final unnamed = server == null || server.isEmpty;
    for (final id in unnamed ? const [null, ''] : [server]) {
      if (key == null) {
        final held = servers[id];
        // Nothing is left to be read, by a read under way least of all.
        servers[id] = _ServerDecisions()
          ..serverId = id
          ..isLoaded = true
          ..loaded = Future<void>.value();
        held?.decisions.forEach((key, decision) {
          if (decision.granted) granted.add((id, key));
        });
        continue;
      }
      final held = servers[id] ??= _ServerDecisions()..serverId = id;
      if (!held.isLoaded) held.dropped.add(key);
      final decision = held.decisions.remove(key);
      if (decision == null) continue;
      held.askedUpfront.remove(key.split(':').first);
      if (decision.granted) granted.add((id, key));
    }
    _changed();
    _endWhatRanUnder(granted);
  }

  /// Every stored decision is being cleared.
  static void _onEveryServerCleared() {
    final granted = [
      for (final held in _shared.servers.values)
        for (final MapEntry(:key, :value) in held.decisions.entries)
          if (value.granted) (held.serverId, key),
    ];
    _followStore();
    _changed();
    _endWhatRanUnder(granted);
  }

  /// Ends what runs under grants that are gone, each a server and a key.
  static void _endWhatRanUnder(List<(String?, String)> granted) {
    for (final (server, key) in granted) {
      final at = key.indexOf(':');
      _announceEnd(server, at < 0 ? key : key.substring(0, at),
          scope: at < 0 ? null : key.substring(at + 1));
    }
  }

  static String _key(String type, String? scope) =>
      DecisionRecords.entryKey(type, scope);

  Future<void> _store(
      String type, String? scope, PermissionDecision decision) async {
    _followStore();
    _decisions[_key(type, scope)] = decision;
    _changed();
    await _storage.storeDecision(type, scope, decision);
  }

  /// Keeps an answer the person gave about [type]. One to be remembered is
  /// stored; a grant given for the permission itself rather than for one
  /// action ([forSession]) is held until the session ends; any other answer
  /// stood for the one request it was given to and is kept nowhere.
  ///
  /// The answer is kept for the scope it names ([at], else its own), and
  /// that is all it ends: a grant for one host does not end the revocation
  /// of the permission for every other. A grant for the permission as a
  /// whole also ends the revocation of the scope that was [asked] about.
  Future<void> _keep(
    String type,
    PermissionDecision decision, {
    String? at,
    String? asked,
    bool forSession = false,
  }) async {
    final scope = at ?? decision.scope;
    if (!decision.remember && !(forSession && decision.granted)) return;
    _followStore();
    _decisions[_key(type, scope)] = decision;
    final ends = decision.granted &&
        scope == null &&
        asked != null &&
        _decisions[_key(type, asked)]?.revoked == true;
    if (ends) _drop(_key(type, asked));
    _changed();
    // Both writes are lined up now, so what is decided after this answer is
    // stored after it.
    await Future.wait([
      if (decision.remember) _storage.storeDecision(type, scope, decision),
      if (ends) _storage.clearDecision(type, asked),
    ]);
  }

  /// The weighings under way, by server and category. Two requests of one
  /// server under one category take turns, so the person is asked one
  /// question at a time and the second request meets the answer the first
  /// one was given. Another server's requests do not wait on them.
  final Map<String, Future<void>> _turns = {};

  static final Object _turnZone = Object();

  Future<T> _inTurn<T>(String? category, Future<T> Function() weigh) =>
      category == null ? weigh() : _inTurns([category], weigh);

  /// Takes the turns of all [categories] together, then runs [weigh]. They
  /// are taken in one step, so two that want the same categories are one
  /// behind the other, whatever order each names them in.
  Future<T> _inTurns<T>(
      Iterable<String> categories, Future<T> Function() weigh) async {
    final server = _storage.serverId ?? '';
    // A weighing the turn's own work asks for — the host's window asking
    // for the same category while it answers — is part of that turn, not
    // behind it.
    // Work the turn left running after it is over is behind the next one.
    final enclosing = Zone.current[_turnZone];
    final mine = enclosing is Map<String, Completer<void>>
        ? enclosing
        : const <String, Completer<void>>{};
    final inside = mine.values.any((turn) => !turn.isCompleted);
    final turns = [
      for (final category in categories.toSet())
        if (mine['$server\u0000$category']?.isCompleted != false)
          '$server\u0000$category',
    ];
    if (turns.isEmpty) return weigh();
    final done = Completer<void>();
    final before = [
      for (final turn in turns)
        if (_turns[turn] case final Future<void> under) under,
    ];
    final over = before.isEmpty
        ? done.future
        : Future.wait([...before, done.future]).then<void>((_) {});
    for (final turn in turns) {
      _turns[turn] = over;
    }
    // Work inside an open turn does not wait for another one: that one may
    // be waiting for this.
    if (!inside) {
      for (final under in before) {
        await under;
      }
    }
    try {
      return await runZoned(weigh, zoneValues: {
        _turnZone: {...mine, for (final turn in turns) turn: done},
      });
    } finally {
      for (final turn in turns) {
        if (identical(_turns[turn], over)) _turns.remove(turn);
      }
      done.complete();
    }
  }

  /// As [_keep], for an answer that is letting a request through or
  /// refusing it: it stands for that request, and in memory, whether or not
  /// the store takes it.
  Future<void> _keepAnswer(String type, PermissionDecision decision,
      {String? asked, bool forSession = false}) async {
    try {
      await _keep(type, decision, asked: asked, forSession: forSession);
    } on Object catch (error) {
      _logger.warning('The decision about "$type" was not stored: $error');
    }
  }

  /// The permissions revoked whole since this manager was created, by
  /// server.
  final Set<String> _revokedHere = {};

  /// The canonical name of [permission] (`fileRead` → `file.read`).
  String canonicalName(String permission) =>
      PermissionRules.canonicalName(permission);

  /// Whether [permission] stands revoked, for every scope or for [scope].
  bool isRevoked(String permission, {String? scope}) {
    _followStore();
    final type = PermissionRules.canonicalName(permission);
    bool revoked(PermissionDecision? decision) =>
        decision != null && decision.revoked && !_storage.isExpired(decision);
    if (scope != null) {
      // Revoking a permission whole clears what was decided for its scopes
      // (08 §8.7), so a decision held for a scope was made after it and
      // answers for that scope.
      final scoped = _decisions[_key(type, scope)];
      if (scoped != null && !_storage.isExpired(scoped)) {
        return scoped.revoked;
      }
    }
    return revoked(_decisions[type]);
  }

  /// What a decision about an action or a channel of [type] with [params] is
  /// scoped to: a path, a host, a command; null where it names none.
  static String? targetOf(String type, Map<String, dynamic> params) =>
      ClientPermissions.getChannelPermission(type) == null
          ? _getScope(type, params)
          : ChannelConfig(type: type, params: params).target;

  /// Whether the permission [actionType] needs stands revoked for the scope
  /// its [params] name.
  bool revokes(String actionType, Map<String, dynamic> params) {
    final required = ClientPermissions.getRequiredPermission(actionType);
    return required != null &&
        isRevoked(required, scope: _getScope(actionType, params));
  }

  /// Each permission as it is revoked, or as a grant of it is cleared from
  /// the store, with the server it was revoked for, through whichever
  /// manager over the store it was revoked. An
  /// action running under the permission ends then, without waiting for
  /// what it started, and the channels under it stop (§8.7).
  Stream<PermissionRevoked> get revocations => _revoked.stream;

  void _announceRevocation(String type, {String? scope}) {
    final server = _storage.serverId;
    if (scope == null) {
      for (final manager in _everyManager) {
        manager._revokedHere.add(_key(type, server));
      }
    }
    _announceEnd(server, type, scope: scope);
  }

  /// Tells every manager that the consent for [type] is gone for [server].
  static void _announceEnd(String? server, String type, {String? scope}) {
    for (final manager in _everyManager) {
      manager._revoked.add(PermissionRevoked(
        type,
        serverId: server,
        scope: scope,
        // A runtime that names no server is weighed for the one named on
        // its manager.
        forUnnamed: server == manager._storage.namedServerId,
      ));
    }
  }

  /// Why a channel may not start without asking the user, or null when it
  /// may (spec 08 §8.1, §8.6.2). The [page] is the declaration of the page
  /// that declared the channel.
  String? channelRefusal(ChannelConfig channel,
          {PermissionsConfig? page, String? dslVersion}) =>
      _channelVerdict(channel, page, dslVersion).reason;

  /// Whether the trust level opens the category a channel of [channelType]
  /// runs under (08 §8.4.3). True for a channel that runs under none, and
  /// for one the host does not run, which says `UNSUPPORTED` itself.
  bool trustAllowsChannel(String channelType) {
    if (!enabled) return true;
    final permission = ClientPermissions.getChannelPermission(channelType);
    if (permission == null) return true;
    if (_notPerformed.contains(channelType) || _lacks(permission)) return true;
    return _trustLevelManager.isPermissionAllowed(permission);
  }

  /// Decides whether a channel may start, asking the user on [surface] when
  /// the permission waits for consent or was revoked. Null when it may
  /// start; otherwise the reason it may not.
  Future<String?> admitChannel(
    ChannelConfig channel, {
    PermissionsConfig? page,
    BuildContext? surface,
    HostRequest? request,
    Future<void> Function()? beforeAsking,
    bool aroundAsks = false,
  }) async {
    // A channel that reaches nothing of the user's waits on nothing.
    if (!enabled ||
        ClientPermissions.getChannelPermission(channel.type) == null) {
      return null;
    }
    final permission = ClientPermissions.getChannelPermission(channel.type)!;
    return _weighing(() => _inTurn(permission, () async {
      // What it waited its turn for may have ended meanwhile.
      request?.requireAwaited();
      await ready;
      final verdict =
          _channelVerdict(channel, page, request?.scope.dslVersion,
              aroundAsks: aroundAsks);
      if (verdict.reason == null || !verdict.askable) return verdict.reason;
      // The window is the host's: a channel with no surface of the
      // runtime's is still put to it. A surface that is gone is not drawn
      // on.
      if (surface != null && !surface.mounted) return verdict.reason;

      final params = channel.params ?? const <String, dynamic>{};
      await beforeAsking?.call();
      final decision = await _promptUser(
          surface, _promptActionOf(channel.type), params, request,
          keep: (decision) =>
              _keepAnswer(permission, decision, asked: channel.target));
      if (decision == null) return 'permission prompt cancelled';
      return decision.granted ? null : 'permission "$permission" was denied';
    }));
  }

  /// A channel is held to its category only where the declaration in effect
  /// declares that category: a document that declares nothing for it runs
  /// its channels as it always has. A revocation and a refusal are the
  /// user's own acts and hold either way.
  ({String? reason, bool askable}) _channelVerdict(
      ChannelConfig channel, PermissionsConfig? page, String? dslVersion,
      {bool aroundAsks = false}) {
    const admitted = (reason: null, askable: false);
    if (!enabled) return admitted;
    final permission = ClientPermissions.getChannelPermission(channel.type);
    if (permission == null) return admitted;
    // What the host does not run is not asked about: the channel says
    // `UNSUPPORTED` itself when it starts.
    if (_notPerformed.contains(channel.type) || _lacks(permission)) {
      return admitted;
    }
    _followStore();

    final asksConsent = _asksConsent(declarationInEffect(page), permission);
    if (asksConsent != null) {
      final result =
          _checkerFor(page, dslVersion)
              .checkChannel(channel.type, channel.params);
      if (!result.allowed) {
        return (reason: result.reason ?? 'permission denied', askable: false);
      }
    }
    switch (_decided(permission, aroundAsks || (asksConsent ?? false),
        scope: channel.target)) {
      case 'revoked':
        return (reason: 'permission "$permission" was revoked', askable: true);
      case 'pending':
        return (
          reason: 'permission "$permission" needs the user\'s consent',
          askable: true,
        );
      case 'denied':
        return (reason: 'permission "$permission" was denied', askable: false);
      default:
        return admitted;
    }
  }

  /// The action whose prompt speaks for a channel of [channelType].
  static String _promptActionOf(String channelType) {
    switch (channelType) {
      case 'client.watchFile':
      case 'client.watchDirectory':
        return ClientActionTypes.readFile;
      case 'client.websocket':
        return ClientActionTypes.httpRequest;
      default:
        return ClientActionTypes.getSystemInfo;
    }
  }

  /// The status of [permission] as an action under it would meet it
  /// (§8.4.5), on a page that declares [page]:
  ///
  /// - `unavailable` — the host has no such feature, the trust level does
  ///   not admit it, or the declaration in effect leaves it out;
  /// - `revoked` — a revocation stands;
  /// - `granted` — the host or the user granted it, or it is declared and
  ///   asks for no consent;
  /// - `denied` — the user refused it;
  /// - `pending` — it is declared and waits for the user's consent.
  ///
  /// The status is the one held for [serverId] where it is given, else for
  /// the server in use.
  ///
  /// [aroundAsks] is whether a declaration around [page]'s asks for the
  /// person's consent, which [page] cannot waive.
  String statusOf(String permission,
      {PermissionsConfig? page, String? serverId, bool aroundAsks = false}) {
    if (serverId == null || serverId == _storage.serverId) {
      return _statusOf(permission, page, aroundAsks);
    }
    return PermissionStorage.inServer(
        serverId, () => _statusOf(permission, page, aroundAsks));
  }

  /// The status of the permission [type] needs, for the target its [params]
  /// name: what the person decided for that target answers before what they
  /// decided for the permission as a whole.
  String statusForTarget(String type, Map<String, dynamic> params,
      {PermissionsConfig? page, bool aroundAsks = false}) {
    final required = ClientPermissions.getChannelPermission(type) ??
        ClientPermissions.getRequiredPermission(type);
    if (required == null) return 'granted';
    final status = _statusOf(required, page, aroundAsks);
    final target = targetOf(type, params);
    if (status == 'unavailable' || target == null || !enabled) return status;
    final permission = PermissionRules.canonicalName(required);
    final asksConsent = _asksConsent(declarationInEffect(page), permission);
    return _decided(permission, aroundAsks || (asksConsent ?? false),
        scope: target);
  }

  String _statusOf(
      String permission, PermissionsConfig? page, bool aroundAsks) {
    _followStore();
    final type = PermissionRules.canonicalName(permission);
    if (!PermissionCategories.all.contains(type)) return 'unavailable';
    if (_lacks(type)) return 'unavailable';
    if (!enabled) return 'granted';
    if (!_trustLevelManager.isPermissionAllowed(type)) return 'unavailable';
    final asksConsent = _asksConsent(declarationInEffect(page), type);
    // The host's grant stands in for a category the declaration leaves
    // out; without it the page cannot have the category.
    if (asksConsent == null && !_grantedPermissions.contains(type)) {
      return 'unavailable';
    }
    // What was decided before this session is read once a status depends on
    // it; the status follows through [statusRevision] when it arrives. A
    // store that could not be read is read again by a request, not by a
    // status: a status is read again on every change it signals.
    if (!_held.isUnreadable) unawaited(ready);
    return PermissionRules.decidedForAll(
            type, declarationInEffect(page), _answerUnder) ??
        _decided(type, aroundAsks || (asksConsent ?? false));
  }

  /// The status word of the decision kept under [key] while it holds.
  String? _answerUnder(String key) {
    final decision = _decisions[key];
    if (decision == null || _storage.isExpired(decision)) return null;
    if (decision.revoked) return 'revoked';
    return decision.granted ? 'granted' : 'denied';
  }

  /// What the user and the host have decided about [type], for a permission
  /// that is there to be had: the decision made for the permission as a
  /// whole and, with a [scope], the one made for that scope before it.
  String _decided(String type, bool asksConsent, {String? scope}) {
    if (isRevoked(type, scope: scope)) return 'revoked';
    bool live(PermissionDecision? decision) =>
        decision != null && !decision.revoked && !_storage.isExpired(decision);
    // The person's own decision answers before the host's grant: a refusal
    // the person left stands against it.
    if (scope != null) {
      // What the person decided for the scope answers before what they
      // decided for the permission as a whole, as for an action: a refusal
      // of one target stands under a grant of the rest.
      for (final key in [_key(type, scope), type]) {
        final decision = _decisions[key];
        if (live(decision)) return decision!.granted ? 'granted' : 'denied';
      }
    } else {
      // An answer is kept for what it was given for (08 §8.4.4): one about
      // a single target says nothing of the permission.
      final decision = _decisions[type];
      if (live(decision)) return decision!.granted ? 'granted' : 'denied';
    }
    if (_held.isUnreadable) return 'pending';
    if (_grantedPermissions.contains(type)) return 'granted';
    return asksConsent ? 'pending' : 'granted';
  }

  /// Whether [type] asks for the user's consent under [declared]; null when
  /// the declaration leaves the permission out. One rule answers a status
  /// and an action alike.
  static bool? _asksConsent(PermissionsConfig? declared, String type) =>
      PermissionRules.asksConsent(type, declared);

  /// Ends a revocation once the user has granted the permission again.
  Future<void> _clearRevocation(String type, String? scope) async {
    final keys = [type, if (scope != null) _key(type, scope)]
        .where((key) => _decisions[key]?.revoked == true)
        .toList();
    for (final key in keys) {
      _drop(key);
    }
    _changed();
    await Future.wait([
      for (final key in keys)
        _storage.clearDecision(
            type, key == type ? null : key.substring(type.length + 1)),
    ]);
  }

  /// Records a decision about [permission] that the host took from the user
  /// on its own surface — the consent screen of a host that asks for network
  /// access itself, for one. A decision marked to be remembered is stored;
  /// a grant that is not is held until the session ends; a refusal that is
  /// not is kept nowhere. A status that reads what is kept follows at once.
  /// A grant ends the revocation of what it was given for — the permission
  /// as a whole, or [scope] alone. A host that writes the store itself
  /// leaves a running runtime reading what it held before.
  Future<void> recordDecision(
    String permission,
    PermissionDecision decision, {
    String? scope,
  }) =>
      _forServerInUse(() async {
        // Taken at once, in the order of what else is decided: what is read
        // from the store later is older than this.
        await _keep(PermissionRules.canonicalName(permission), decision,
            at: scope ?? decision.scope, forSession: true);
      });

  /// The declaration in effect for an action fired from a page that declares
  /// [page]: the page's categories over the application's.
  PermissionsConfig? declarationInEffect(PermissionsConfig? page) =>
      PermissionsConfig.inEffect(_config, page);

  PermissionChecker _checkerFor(PermissionsConfig? page,
      [String? dslVersion]) {
    if (dslVersion == null && (page == null || identical(page, _config))) {
      return _checker;
    }
    return PermissionChecker(PermissionsConfig.inEffect(_config, page),
        dslVersion: dslVersion);
  }

  /// Why what [page] declares leaves out an action or a channel of [type]
  /// with [params]; null where it admits it, or declares nothing of the
  /// category.
  String? declarationRefusal(String type, Map<String, dynamic> params,
      {PermissionsConfig? page, String? dslVersion}) {
    if (!enabled) return null;
    final channel = ClientPermissions.getChannelPermission(type);
    final category = channel ?? ClientPermissions.getRequiredPermission(type);
    if (category == null ||
        _asksConsent(declarationInEffect(page), category) == null) {
      return null;
    }
    final checker = _checkerFor(page, dslVersion);
    final result = channel == null
        ? checker.checkAction(type, params)
        : checker.checkChannel(type, params);
    return result.allowed ? null : result.reason ?? 'Permission denied';
  }

  /// Why what came back from a request is not the document's to have under
  /// what [page] declares; null where it is.
  String? answerRefusal(
      {Uri? finalUri,
      int? bodyBytes,
      PermissionsConfig? page,
      String? dslVersion}) {
    if (!enabled) return null;
    final result = _checkerFor(page, dslVersion)
        .checkHttpAnswer(finalUri: finalUri, bodyBytes: bodyBytes);
    return result.allowed ? null : result.reason;
  }

  /// Initialize the permission manager
  Future<void> init() async {
    await _storage.init();
    await _storage.cleanupExpired();
  }

  /// Check if an action is allowed and prompt if needed
  ///
  /// Returns true if the action is allowed, false otherwise.
  ///
  /// [beforeAsking] runs before the person is asked; where it throws, they
  /// are not: a request that would be refused whatever they answer is
  /// refused there.
  ///
  /// [aroundAsks] is whether a declaration around [page]'s asks for the
  /// person's consent, which [page] cannot waive.
  Future<PermissionCheckResult> checkAndPrompt({
    required BuildContext? context,
    required String actionType,
    required Map<String, dynamic> params,
    PermissionsConfig? page,
    HostRequest? request,
    Future<void> Function()? beforeAsking,
    bool aroundAsks = false,
  }) {
    final required = ClientPermissions.getRequiredPermission(actionType);
    return _weighing(() => _inTurn(
        required == null ? null : PermissionRules.canonicalName(required),
        () => _checkAndPrompt(
              context: context,
              actionType: actionType,
              params: params,
              page: page,
              request: request,
              beforeAsking: beforeAsking,
              aroundAsks: aroundAsks,
            )));
  }

  Future<PermissionCheckResult> _checkAndPrompt({
    required BuildContext? context,
    required String actionType,
    required Map<String, dynamic> params,
    PermissionsConfig? page,
    HostRequest? request,
    Future<void> Function()? beforeAsking,
    bool aroundAsks = false,
  }) async {
    // What it waited its turn for may have ended meanwhile.
    request?.requireAwaited();

    // If permissions are disabled, allow everything
    if (!enabled) {
      return PermissionCheckResult.allowed();
    }

    final isJudged = judges(actionType, request?.scope.dslVersion);

    // Enforce trust level before any other checks
    final requiredPermission = trustKeyFor(actionType, params);
    if (requiredPermission != null &&
        isJudged &&
        !_trustLevelManager.isPermissionAllowed(requiredPermission)) {
      return PermissionCheckResult.denied(
        'Trust level "${trustLevel.name}" insufficient for '
        '"$requiredPermission" (requires '
        '"${_trustLevelManager.getRequiredLevel(requiredPermission).name}")',
      );
    }

    // Check if this is a client action
    if (!ClientActionTypes.isClientAction(actionType) &&
        actionType != ClientPermissions.voiceInput) {
      return PermissionCheckResult.allowed();
    }

    // Check permission against configuration
    var checkResult = isJudged
        ? _checkerFor(page, request?.scope.dslVersion)
            .checkAction(actionType, params)
        : PermissionResult.allowed(requiresConfirmation: true);

    if (!checkResult.allowed) {
      // The host's grant stands in for a category the declaration leaves
      // out: the host vouches for a document that declares nothing of it.
      // Where the document declares the category, what it declared holds —
      // a grant does not widen what the document said of itself.
      final category = ClientPermissions.getRequiredPermission(actionType);
      final type =
          category == null ? null : PermissionRules.canonicalName(category);
      if (type == null ||
          !_grantedPermissions.contains(type) ||
          _asksConsent(declarationInEffect(page), type) != null) {
        return PermissionCheckResult.denied(
            checkResult.reason ?? 'Permission denied');
      }
      checkResult = PermissionResult.allowed();
    }

    // A revoked permission is asked for again, whatever the declaration says
    // about confirmation: nothing remembered answers for it, and it stays
    // refused until the user grants it (§8.4.4, §8.7).
    final revokedType = ClientPermissions.getRequiredPermission(actionType);
    if (revokedType != null) {
      await ready;
      final type = PermissionRules.canonicalName(revokedType);
      final scope = _getScope(actionType, params);
      if (isRevoked(type, scope: scope)) {
        if (context != null && !context.mounted) {
          return PermissionCheckResult.denied('Permission "$type" was revoked');
        }
        await beforeAsking?.call();
        // An answer given this once stands for this request alone; one to
        // be remembered takes the place of the revocation for what it was
        // given for, a refusal as well as a grant.
        final decision = await _promptUser(context, actionType, params, request,
            keep: isClipboardRead(actionType, params)
                ? null
                : (decision) => _keepAnswer(type, decision, asked: scope));
        if (decision == null || !decision.granted) {
          return PermissionCheckResult.denied('Permission "$type" was revoked');
        }
        return PermissionCheckResult.allowed(timeout: checkResult.timeout);
      }
    }

    // A clipboard read can return anything the user last copied, including
    // credentials, and the page's declaration is the author's word, not the
    // user's. So it is asked every time: no stored decision answers it, the
    // answer is never stored, and requireConfirmation cannot turn it off
    // (spec 08 §8.4.3).
    if (isClipboardRead(actionType, params)) {
      await beforeAsking?.call();
      // ignore: use_build_context_synchronously - Dialog is user-blocking
      final decision = await _promptUser(context, actionType, params, request);
      if (decision == null) {
        return PermissionCheckResult.denied('Permission prompt cancelled');
      }
      if (!decision.granted) {
        return PermissionCheckResult.denied('Permission denied by user');
      }
      return PermissionCheckResult.allowed(timeout: checkResult.timeout);
    }

    // Check for stored decision
    final rawPermissionType =
        ClientPermissions.getRequiredPermission(actionType);
    final permissionType = rawPermissionType != null
        ? PermissionRules.canonicalName(rawPermissionType)
        : null;
    if (permissionType != null) {
      // The decision made for this scope answers first; one made for the
      // permission as a whole (an upfront grant, a `permissionPrompt`)
      // answers every scope that has none of its own.
      final scope = _getScope(actionType, params);
      final storedDecision = _liveDecision(permissionType, scope) ??
          (scope == null ? null : _liveDecision(permissionType, null));

      if (storedDecision != null &&
          !_storage.isExpired(storedDecision) &&
          !storedDecision.revoked) {
        if (storedDecision.granted) {
          return PermissionCheckResult.allowed(
            timeout: checkResult.timeout,
          );
        } else {
          return PermissionCheckResult.denied('Permission previously denied');
        }
      }
      // The host's grant answers for the person's consent, and for nothing
      // else: the trust level and the declaration were weighed above, and
      // a decision the person left was read before it.
      if (_grantedPermissions.contains(permissionType) &&
          !_held.isUnreadable) {
        return PermissionCheckResult.allowed(timeout: checkResult.timeout);
      }
    }

    // If confirmation is required, prompt the user. What the person decided
    // before is not known while the store cannot be read, so they are asked.
    if (checkResult.requiresConfirmation ||
        aroundAsks ||
        (permissionType != null && _held.isUnreadable)) {
      await beforeAsking?.call();
      // ignore: use_build_context_synchronously - Dialog is user-blocking
      final decision = await _promptUser(context, actionType, params, request,
          keep: permissionType == null
              ? null
              : (decision) => _keepAnswer(permissionType, decision));

      if (decision == null) {
        return PermissionCheckResult.denied('Permission prompt cancelled');
      }

      if (!decision.granted) {
        return PermissionCheckResult.denied('Permission denied by user');
      }
    }

    return PermissionCheckResult.allowed(
      timeout: checkResult.timeout,
    );
  }

  /// Whether a document that declares [dslVersion] has [actionType] judged
  /// by the trust level and its declaration. A capture of speech in one that
  /// declares an earlier version than [DslRule.microphoneCategory] is not:
  /// the person is asked, whatever is declared (01 §1.7.5.1).
  static bool judges(String actionType, String? dslVersion) =>
      actionType != ClientPermissions.voiceInput ||
      DslRule.microphoneCategory.holds(dslVersion);

  /// The name the trust level is checked against for [actionType].
  ///
  /// The `ClientPermissions` constant for the action, except that a
  /// clipboard write is `system.clipboard.write`: reading and writing the
  /// clipboard share one declared permission but not one trust level.
  static String? trustKeyFor(String actionType, Map<String, dynamic> params) {
    final permission = ClientPermissions.getRequiredPermission(actionType);
    if (permission == ClientPermissions.clipboard &&
        clipboardOperation(params) == 'write') {
      return '${ClientPermissions.clipboard}.write';
    }
    return permission;
  }

  /// The clipboard sub-operation of a `client.clipboard` action:
  /// `params.action`, `read` when absent. Parameters may be written beside
  /// the type, and `operation` is another spelling of the same field.
  static String clipboardOperation(Map<String, dynamic> action) {
    final inner = action['params'];
    for (final key in const ['action', 'operation']) {
      for (final params in [action, if (inner is Map) inner]) {
        if (params[key] case final String operation) return operation;
      }
    }
    return 'read';
  }

  /// Whether [actionType] with [params] reads the clipboard.
  static bool isClipboardRead(String actionType, Map<String, dynamic> params) =>
      actionType == ClientActionTypes.clipboard &&
      clipboardOperation(params) != 'write';

  /// Whether the current trust level admits [actionType] with [params].
  ///
  /// The same check `checkAndPrompt` makes first; exposed for the path that
  /// has no surface to prompt on, which must still honour the level.
  bool trustAllows(String actionType, Map<String, dynamic> params) {
    if (!enabled) return true;
    final key = trustKeyFor(actionType, params);
    return key == null || _trustLevelManager.isPermissionAllowed(key);
  }

  /// The stored decision for [type] and [scope] that still answers: not
  /// expired and not revoked.
  ///
  /// One record answers an action, a channel and a status alike: what is
  /// held in memory. The caller has awaited [ready], once: a weighing reads
  /// the record in one step, so nothing read later slips past what it has
  /// already checked.
  PermissionDecision? _liveDecision(String type, String? scope) {
    final decision = _decisions[_key(type, scope)];
    if (decision == null ||
        _storage.isExpired(decision) ||
        decision.revoked) {
      return null;
    }
    return decision;
  }

  /// Whether a grant already answers for [actionType] with [params] without
  /// asking: the host's grant, or the person's stored one — for the scope the
  /// parameters name, else for the permission as a whole. A stored refusal
  /// for the scope stands against a grant for the whole.
  Future<bool> holdsGrant(
      String actionType, Map<String, dynamic> params) async {
    final required = ClientPermissions.getRequiredPermission(actionType);
    if (required == null) return false;
    final type = PermissionRules.canonicalName(required);
    await ready;
    final scope = _getScope(actionType, params);
    if (isRevoked(type, scope: scope)) return false;
    final decision = _liveDecision(type, scope) ??
        (scope == null ? null : _liveDecision(type, null));
    return decision?.granted ?? _grantedPermissions.contains(type);
  }

  /// Whether a refusal the person left answers for [actionType] with
  /// [params]: one stored for the scope the parameters name, else for the
  /// permission as a whole. A grant for the scope stands against a refusal
  /// for the whole.
  Future<bool> holdsRefusal(
      String actionType, Map<String, dynamic> params) async {
    final required = ClientPermissions.getRequiredPermission(actionType);
    if (required == null) return false;
    final type = PermissionRules.canonicalName(required);
    await ready;
    final scope = _getScope(actionType, params);
    final decision = _liveDecision(type, scope) ??
        (scope == null ? null : _liveDecision(type, null));
    return decision != null && !decision.granted;
  }

  /// Check permission without prompting
  PermissionResult checkOnly(String actionType, Map<String, dynamic> params,
      {PermissionsConfig? page, String? dslVersion}) {
    if (!enabled) {
      return PermissionResult.allowed();
    }

    return _checkerFor(page, dslVersion).checkAction(actionType, params);
  }

  /// The server identifier the decisions are scoped to, if one is set.
  String? get serverId => _storage.serverId;

  /// Set the server identifier for per-server permission scoping (PM-08)
  void setServerId(String? serverId) {
    // Naming the server already in effect changes nothing: the decisions
    // held and a read in flight are that server's.
    if (serverId == _storage.namedServerId) return;
    _storage.setServerId(serverId);
    // The statuses read are this server's.
    statusRevision.value++;
  }

  /// The status of [permissionType] (08 §8.4.5) with what is in the store
  /// now: for a host that writes the store itself. `granted`, `denied`,
  /// `pending`, `revoked` or `unavailable`. With a [scope], what was decided
  /// for that target answers first. [statusOf] is the synchronous form.
  Future<String> getPermissionStatus(
    String permissionType, {
    String? scope,
    PermissionsConfig? page,
  }) =>
      _forServerInUse(() async {
        final type = PermissionRules.canonicalName(permissionType);
        if (PermissionCategories.all.contains(type) && _lacks(type)) return 'unavailable';
        if (!enabled) return 'granted';
        var unreadable = false;
        final decisions = {..._decisions};
        try {
          decisions.addAll(await _storage.getAllDecisions(strict: true));
        } on Object {
          unreadable = true;
        }
        return PermissionRules.status(
          type,
          offered: true,
          level: trustLevel,
          declaration: declarationInEffect(page),
          decisions: decisions.map((key, decision) =>
              MapEntry(key, StoredDecision.fromJson(decision.toJson()))),
          sessionGranted: _grantedPermissions,
          unreadable: unreadable,
          scope: scope,
        );
      });

  /// Map permission type back to a representative action type
  String _actionTypeFromPermission(String permissionType) {
    switch (permissionType) {
      case 'file.read':
        return ClientActionTypes.readFile;
      case 'file.write':
        return ClientActionTypes.writeFile;
      case 'network.http':
        return ClientActionTypes.httpRequest;
      case 'system.exec':
        return ClientActionTypes.exec;
      case 'system.clipboard':
        return ClientActionTypes.clipboard;
      case 'system.notification':
        return ClientActionTypes.notification;
      case 'system.info':
        return ClientActionTypes.getSystemInfo;
      case PermissionCategories.microphone:
        return ClientPermissions.voiceInput;
      default:
        return permissionType;
    }
  }

  /// Revoke a stored permission decision
  ///
  /// Stores a revoked marker so [getPermissionStatus] can distinguish
  /// a revoked permission from one that was never requested.
  ///
  /// Without a [scope] the permission is revoked whole (§8.7): the grants
  /// stored for any of its scopes are cleared, and the status reads
  /// `revoked` at once. The revocation is the person's, for the server in
  /// use: it stands against a grant the host gave, which goes on standing
  /// for the host's other servers.
  ///
  /// It takes effect before this returns; what is awaited is the store.
  Future<void> revokePermission(String permissionType, {String? scope}) =>
      _forServerInUse(() => _revoke(permissionType, scope));

  Future<void> _revoke(String permissionType, String? scope) async {
    final type = PermissionRules.canonicalName(permissionType);
    _followStore();
    if (scope != null) {
      // As it is kept, which is as a request names it.
      scope = _key(type, scope).substring(type.length + 1);
      final stored =
          _store(type, scope, PermissionDecision.revoke(scope: scope));
      _announceRevocation(type, scope: scope);
      await stored;
      return;
    }
    final held = _held;
    _askedUpfront.remove(type);
    held.decisions.removeWhere((key, _) => key.startsWith('$type:'));
    if (!held.isLoaded) held.droppedUnder.add(type);
    held.decisions[type] = PermissionDecision.revoke();
    // Lined up before anyone hears of it, so a grant given in answer is
    // stored after it.
    final stored = _storage.storeRevocation(type);
    _changed();
    _announceRevocation(type);
    await stored;
  }

  /// Revoke all stored permissions
  ///
  /// Replaces each stored decision with a revoked marker so
  /// [getPermissionStatus] returns 'revoked' instead of 'pending'.
  ///
  /// What the host granted, or the person decided as a whole, is revoked
  /// whole; a decision made for one target is revoked for that target.
  /// Every revocation takes effect before the store is waited for, so a
  /// store that fails leaves none of them out.
  Future<void> revokeAllPermissions() => _forServerInUse(() async {
        await ready;
        final held = _held;
        if (held.isUnreadable) held.revokesStored = true;
        final keys = _decisions.keys.toList();
        final whole = {
          ..._grantedPermissions,
          for (final key in keys)
            if (!key.contains(':')) key,
        };
        await Future.wait([
          for (final type in whole) _revoke(type, null),
          for (final key in keys)
            if (key.indexOf(':') case final at
                when at > 0 && !whole.contains(key.substring(0, at)))
              _revoke(key.substring(0, at), key.substring(at + 1)),
        ]);
        for (final key in keys) {
          _askedUpfront.remove(key.split(':').first);
        }
      });

  /// Get all stored permission decisions
  Future<Map<String, PermissionDecision>> getAllDecisions() async {
    return _storage.getAllDecisions();
  }

  /// Batch request permissions for multiple permission types
  ///
  /// The person is asked through the window the host registered, as for an
  /// action; [request] is what the host is handed, and [context] the
  /// surface it came from, where there is one. With no window registered
  /// the category is refused.
  Future<Map<String, PermissionDecision>> requestAll(
    List<String> permissions, {
    BuildContext? context,
    HostRequest? request,
  }) =>
      // The turns of every category are taken together: an action under the
      // second is asked about after this has asked for it, not while the
      // question for the first is open.
      _weighing(() => _inTurns(
            permissions.map(PermissionRules.canonicalName),
            () => _requestAll(permissions, context, request),
          ));

  /// Whether [permission] is asked for at a page's opening for the first
  /// time; from now on it is not.
  bool _firstUpfront(String permission) => _askedUpfront.add(permission);

  Future<Map<String, PermissionDecision>> _requestAll(
    List<String> permissions,
    BuildContext? context,
    HostRequest? request, {
    bool upfront = false,
  }) async {
    final results = <String, PermissionDecision>{};
    await ready;
    final page = request?.scope.declaration;

    for (final permission in permissions) {
      final normalized = PermissionRules.canonicalName(permission);
      Future<PermissionDecision> ask() async {
        // The status decides: only a category that waits for the person
        // (`pending`, `revoked`) is asked for. One the page cannot have is
        // refused, one that needs no consent or holds a grant is granted,
        // and one the person refused stays refused, without a window.
        final whole = _decisions[normalized];
        final kept =
            whole != null && !whole.revoked && !_storage.isExpired(whole);
        switch (statusOf(normalized, page: page)) {
          case 'unavailable':
            return PermissionDecision.deny();
          case 'granted':
            return kept && whole.granted ? whole : PermissionDecision.grant();
          case 'denied':
            return kept && !whole.granted ? whole : PermissionDecision.deny();
        }
        if (context != null && !context.mounted) {
          return PermissionDecision.deny();
        }
        if (upfront && !_firstUpfront(normalized)) {
          return PermissionDecision.deny();
        }
        final host = await _askHost(
          context,
          _actionTypeFromPermission(normalized),
          const <String, dynamic>{},
          request == null
              ? null
              : HostRequest(
                  action: request.action,
                  permission: normalized,
                  scope: request.scope,
                  userInitiated: request.userInitiated,
                  context: context,
                  awaited: () => request.isAwaited,
                ),
        );
        // With no window registered there is nobody to ask: refused, and
        // nothing is kept of it.
        final decision = host.answered ? host.decision : null;
        if (decision == null) return PermissionDecision.deny();
        // The answer is for the category, not for one action: a grant
        // holds for the session where it is not to be remembered.
        await _keepAnswer(normalized, decision, forSession: true);
        return decision;
      }

      // The questions left are not put for what is gone.
      request?.requireAwaited();
      results[permission] = await ask();
    }

    request?.requireAwaited();
    return results;
  }

  /// The categories asked for at a page's opening in this session, for the
  /// server in use.
  Set<String> get _askedUpfront => _held.askedUpfront;

  /// Asks for the categories a declaration marks `upfront` (08 §8.4.4): each
  /// is asked for once. A grant holds for the session where it is not to be
  /// remembered; a refusal that is not is asked about again when an action
  /// needs the category, not when the next page opens. A category revoked
  /// since is asked for again.
  Future<void> requestUpfront(
    List<String> permissions, {
    BuildContext? context,
    HostRequest? request,
  }) async {
    final pending = [
      for (final permission in permissions)
        if (!_askedUpfront.contains(PermissionRules.canonicalName(permission)))
          permission,
    ];
    if (pending.isEmpty) return;
    // A category counts as asked for once its question is put. One that was
    // waiting behind another when its page ended is the next page's to ask.
    await _weighing(() => _inTurns(
          pending.map(PermissionRules.canonicalName),
          () => _requestAll(pending, context, request, upfront: true),
        ));
  }

  /// Check if a file path is allowed by the permission configuration
  bool isPathAllowed(String path, {PermissionsConfig? page}) {
    if (!enabled) return true;

    final checker = _checkerFor(page);
    final readResult = checker.checkFileRead(path);
    if (readResult.allowed) return true;

    final writeResult = checker.checkFileWrite(path);
    return writeResult.allowed;
  }

  /// Check if a domain is allowed by the permission configuration
  bool isDomainAllowed(String domain,
      {PermissionsConfig? page, String? dslVersion}) {
    if (!enabled) return true;

    final url = 'https://$domain/';
    final result = _checkerFor(page, dslVersion).checkHttp(url);
    return result.allowed;
  }

  /// Check if a command is allowed by the permission configuration
  bool isCommandAllowed(String command, {PermissionsConfig? page}) {
    if (!enabled) return true;

    final result = _checkerFor(page).checkShellExec(command);
    return result.allowed;
  }

  /// Request all required and group permissions upfront (at page load)
  ///
  /// Collects all permissions from registered groups (required groups first),
  /// then batch-requests them via [requestAll]. Intended for use when
  /// [requestTiming] is [PermissionRequestTiming.upfront].
  Future<Map<String, PermissionDecision>> requestPermissionsUpfront({
    BuildContext? context,
  }) async {
    final allPermissions = <String>[];

    // Collect required groups first, then optional
    final requiredGroups =
        _groupManager.groups.where((g) => g.required).toList();
    final optionalGroups =
        _groupManager.groups.where((g) => !g.required).toList();

    for (final group in [...requiredGroups, ...optionalGroups]) {
      allPermissions.addAll(group.permissions);
    }

    if (allPermissions.isEmpty) {
      return {};
    }

    return requestAll(allPermissions, context: context);
  }

  /// Request permissions contextually with an explanation context
  ///
  /// Requests only the permissions relevant to the given [permissionContext]
  /// string, which is matched against group IDs. Intended for use when
  /// [requestTiming] is [PermissionRequestTiming.contextual].
  Future<Map<String, PermissionDecision>> requestPermissionsContextual(
    String permissionContext, {
    BuildContext? context,
  }) async {
    // Find the group matching the context
    final group = _groupManager.getGroup(permissionContext);
    if (group == null) {
      return {};
    }

    return requestAll(group.permissions, context: context);
  }

  /// Custom prompt handler for permission UI
  Function? _promptHandler;

  /// The registered prompt handler, if any.
  Function? get promptHandler => _promptHandler;

  /// Register a custom prompt handler for permission UI
  void registerPromptHandler(Function handler) {
    _promptHandler = handler;
  }

  /// Asks the person about one request, with everything the request carries
  /// (scope, initiation, surface). Answering null leaves the question to the
  /// handler of [registerPromptHandler]; with no answer from either, what
  /// was asked for is refused.
  Future<PermissionDecision?> Function(HostRequest request)?
      requestPromptHandler;

  // Private helpers

  /// Get the scope for a permission decision

  static String? _getScope(String actionType, Map<String, dynamic> params) =>
      PermissionRules.scopeKey(actionType, params);

  /// Prompt the user for permission
  /// Whether the host registered a window to ask through.
  bool get hasPromptHandler =>
      requestPromptHandler != null || _promptHandler != null;

  /// Asks through the windows the host registered: [requestPromptHandler]
  /// first, then the handler of [registerPromptHandler]. `answered` is false
  /// where neither took the question: there is then nobody to ask.
  Future<({bool answered, PermissionDecision? decision})> _askHost(
    BuildContext? context,
    String actionType,
    Map<String, dynamic> params,
    HostRequest? request,
  ) async {
    final byRequest = requestPromptHandler;
    if (byRequest != null) {
      // A question that reached the manager without a request (a host
      // asking it directly) is put to the same window, carrying what is
      // known of it.
      final decision = await byRequest(request ??
          HostRequest(
            action: actionType,
            permission: ClientPermissions.getRequiredPermission(actionType),
            params: params,
            scope: PermissionScope(serverId: serverId),
            context: context,
          ));
      if (decision != null) return (answered: true, decision: decision);
      // The handler awaited: a dialog is not shown on a surface that is gone.
      if (context != null && !context.mounted) {
        return (answered: true, decision: null);
      }
    }
    // The handler registered by type is given a surface to draw on; with
    // none of the runtime's, only the window that takes the request is
    // asked.
    if (_promptHandler != null && context != null) {
      final result = await Function.apply(
        _promptHandler!,
        [context, actionType, params],
      );
      if (result is PermissionDecision?) {
        return (answered: true, decision: result);
      }
      if (!context.mounted) return (answered: true, decision: null);
    }
    return (answered: false, decision: null);
  }

  /// Puts [request] to the person and has the answer kept by [keep].
  ///
  /// A question nobody waits for is not put, and an answer that comes after
  /// what asked has ended is kept and goes no further (04 §4.15).
  Future<PermissionDecision?> _promptUser(
    BuildContext? context,
    String actionType,
    Map<String, dynamic> params,
    HostRequest? request, {
    Future<void> Function(PermissionDecision decision)? keep,
  }) async {
    request?.requireAwaited();
    final host = await _askHost(context, actionType, params, request);
    final decision = host.decision;
    if (host.answered && decision != null) await keep?.call(decision);
    request?.requireAwaited();
    // The window is the host's (06 §6.6.7). With none registered there is
    // nobody to ask, and what needs consent is refused.
    return host.answered ? decision : PermissionDecision.deny();
  }
}

/// Result of a permission check with prompt
class PermissionCheckResult {
  /// Whether the action is allowed
  final bool allowed;

  /// Reason for denial (if not allowed)
  final String? reason;

  /// Timeout for the action (if applicable)
  final int? timeout;

  const PermissionCheckResult._({
    required this.allowed,
    this.reason,
    this.timeout,
  });

  /// Create an allowed result
  factory PermissionCheckResult.allowed({int? timeout}) {
    return PermissionCheckResult._(
      allowed: true,
      timeout: timeout,
    );
  }

  /// Create a denied result
  factory PermissionCheckResult.denied(String reason) {
    return PermissionCheckResult._(
      allowed: false,
      reason: reason,
    );
  }

  @override
  String toString() {
    if (allowed) {
      return 'PermissionCheckResult(allowed)';
    }
    return 'PermissionCheckResult(denied: $reason)';
  }
}

/// What the managers over one store hold, by server.
class _StoreDecisions {
  final Map<String?, _ServerDecisions> servers = {};
  int clearedSeen = PermissionStorage.clearedCount;
}

/// What a [PermissionManager] holds for one server.
class _ServerDecisions {
  _ServerDecisions();

  final Map<String, PermissionDecision> decisions = {};
  final Set<String> askedUpfront = {};
  Future<void>? loaded;

  /// Whether what was stored before this session is read.
  bool isLoaded = false;

  /// Whether the last read of it failed.
  bool isUnreadable = false;

  /// Whether everything stored is to be revoked once it can be read: all
  /// was revoked while the store could not be.
  bool revokesStored = false;

  /// What was taken out while that read ran: single decisions, and the
  /// permissions whose every scope was cleared.
  final Set<String> dropped = {};
  final Set<String> droppedUnder = {};
  String? serverId;
}
