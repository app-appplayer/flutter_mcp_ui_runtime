/// Permission manager for MCP UI DSL v1.1
///
/// Orchestrates permission checking, storage, and prompts for client actions.
library permission_manager;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/ui_definition.dart';
import '../core/constants/client_action_types.dart';
import '../platform/host_platform.dart';
import 'permission_checker.dart';
import 'permission_groups.dart';
import 'permission_storage.dart';
import 'permission_prompt.dart';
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
    _trustLevelManager.setLevel(level);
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

  /// Grant a permission by identifier. A grant from the host ends a
  /// revocation of the permission, as the user's own grant does.
  void grant(String permission) {
    final type = _normalizePermissionType(permission);
    _grantedPermissions.add(type);
    if (isRevoked(type)) {
      // The revocation ends here and now; clearing its stored marker follows,
      // and a store that fails leaves the grant standing for this session.
      unawaited(_clearRevocation(type, null).catchError((Object _) {}));
    } else {
      statusRevision.value++;
    }
  }

  /// Whether this host cannot do [actionType] at all — reading, writing and
  /// listing files and running commands in a browser. Such an action answers
  /// `UNSUPPORTED` without the user being asked for a permission that would
  /// change nothing.
  static bool hostCannotDo(String actionType) =>
      HostPlatform.isWeb && _notInBrowserActions.contains(actionType);

  static const Set<String> _notInBrowserActions = {
    ClientActionTypes.readFile,
    ClientActionTypes.writeFile,
    ClientActionTypes.listFiles,
    ClientActionTypes.exec,
  };

  /// Whether [permission] is currently held.
  ///
  /// Used to cap what an embedded subtree may ask for: the effective set of a
  /// `view` is the intersection with its embedder's, never the union, so a
  /// device's own document cannot escalate through the screen it was given
  /// (permissions intersect, never add up).
  bool isGranted(String permission) =>
      _grantedPermissions.contains(_normalizePermissionType(permission));

  /// The application's declaration; a page's own overlays it (§8.4.2).
  final PermissionsConfig? _config;

  /// Checkers for the declarations in effect on pages, by page declaration.
  final Expando<PermissionChecker> _pageCheckers = Expando<PermissionChecker>();

  /// Create a permission manager with the given configuration
  PermissionManager(PermissionsConfig? config)
      : _config = config,
        _checker = PermissionChecker(config),
        _storage = PermissionStorage();

  /// Counts every change of a permission's status — a decision stored, a
  /// grant, a revocation — so what shows a status can follow it (§8.4.5).
  final ValueNotifier<int> statusRevision = ValueNotifier<int>(0);

  /// The decisions as stored for the server in use, kept in memory: a status
  /// is read while a frame is built, and a revocation takes effect in the
  /// tick it is made.
  final Map<String, PermissionDecision> _decisions = {};

  final StreamController<String> _revoked =
      StreamController<String>.broadcast(sync: true);

  /// The read of the stored decisions, begun when a status, a prompt or a
  /// channel first needs them: a manager that is only constructed reads
  /// nothing.
  Future<void>? _loaded;
  int _load = 0;
  int _clearedSeen = PermissionStorage.clearedCount;

  /// Completes once the decisions stored before this session are read.
  Future<void> get ready => _loaded ??= _loadDecisions();

  Future<void> _loadDecisions() async {
    final load = ++_load;
    try {
      final stored = await _storage.getAllDecisions();
      if (load != _load) return;
      // What this session already decided is newer than what was stored.
      stored.forEach(
          (key, decision) => _decisions.putIfAbsent(key, () => decision));
      statusRevision.value++;
    } on Object {
      // No store to read (a host without one): nothing was decided before.
    }
  }

  /// Drops what is held in memory once every stored decision was cleared
  /// ([PermissionStorage.clearEveryServer]).
  void _followStore() {
    if (_clearedSeen == PermissionStorage.clearedCount) return;
    _clearedSeen = PermissionStorage.clearedCount;
    _decisions.clear();
  }

  static String _key(String type, String? scope) =>
      scope == null ? type : '$type:$scope';

  Future<void> _store(
      String type, String? scope, PermissionDecision decision) async {
    _followStore();
    _decisions[_key(type, scope)] = decision;
    statusRevision.value++;
    await _storage.storeDecision(type, scope, decision);
  }

  /// The canonical name of [permission] (`fileRead` → `file.read`).
  String canonicalName(String permission) =>
      _normalizePermissionType(permission);

  /// Whether [permission] stands revoked, for every scope or for [scope].
  bool isRevoked(String permission, {String? scope}) {
    _followStore();
    final type = _normalizePermissionType(permission);
    bool revoked(PermissionDecision? decision) =>
        decision != null && decision.revoked && !_storage.isExpired(decision);
    return revoked(_decisions[type]) ||
        (scope != null && revoked(_decisions[_key(type, scope)]));
  }

  /// Whether the permission [actionType] needs stands revoked for the scope
  /// its [params] name.
  bool revokes(String actionType, Map<String, dynamic> params) {
    final required = ClientPermissions.getRequiredPermission(actionType);
    return required != null &&
        isRevoked(required, scope: _getScope(actionType, params));
  }

  /// The canonical name of each permission as it is revoked. An action
  /// running under the permission ends then, without waiting for what it
  /// started (§8.7).
  Stream<String> get revocations => _revoked.stream;

  void _announceRevocation(String type) => _revoked.add(type);

  /// Why a channel may not start without asking the user, or null when it
  /// may (spec 08 §8.1, §8.6.2). The [page] is the declaration of the page
  /// that declared the channel.
  String? channelRefusal(ChannelConfig channel, {PermissionsConfig? page}) =>
      _channelVerdict(channel, page).reason;

  /// Decides whether a channel may start, asking the user on [surface] when
  /// the permission waits for consent or was revoked. Null when it may
  /// start; otherwise the reason it may not.
  Future<String?> admitChannel(
    ChannelConfig channel, {
    PermissionsConfig? page,
    BuildContext? surface,
  }) async {
    // A channel that reaches nothing of the user's waits on nothing.
    if (!enabled ||
        ClientPermissions.getChannelPermission(channel.type) == null) {
      return null;
    }
    await ready;
    final verdict = _channelVerdict(channel, page);
    if (verdict.reason == null || !verdict.askable) return verdict.reason;
    if (surface == null || !surface.mounted) return verdict.reason;

    final permission = ClientPermissions.getChannelPermission(channel.type)!;
    final params = channel.params ?? const <String, dynamic>{};
    final decision =
        await _promptUser(surface, _promptActionOf(channel.type), params);
    if (decision == null) return 'permission prompt cancelled';
    if (decision.granted) {
      await _clearRevocation(permission, _channelScope(channel));
    }
    if (decision.remember) await _store(permission, decision.scope, decision);
    return decision.granted ? null : 'permission "$permission" was denied';
  }

  /// A channel is held to its category only where the declaration in effect
  /// declares that category: a document that declares nothing for it runs
  /// its channels as it always has. A revocation is the user's own act and
  /// holds either way.
  ({String? reason, bool askable}) _channelVerdict(
      ChannelConfig channel, PermissionsConfig? page) {
    const admitted = (reason: null, askable: false);
    if (!enabled) return admitted;
    final permission = ClientPermissions.getChannelPermission(channel.type);
    if (permission == null) return admitted;
    // What a browser cannot do is not asked about: the channel says
    // `UNSUPPORTED` itself when it starts.
    if (HostPlatform.isWeb && _notInBrowser.contains(permission)) {
      return admitted;
    }
    _followStore();

    final asksConsent = _asksConsent(declarationInEffect(page), permission);
    if (asksConsent != null) {
      final result =
          _checkerFor(page).checkChannel(channel.type, channel.params);
      if (!result.allowed) {
        return (reason: result.reason ?? 'permission denied', askable: false);
      }
    }
    switch (_decided(permission, asksConsent ?? false,
        scope: _channelScope(channel))) {
      case 'revoked':
        return (reason: 'permission "$permission" was revoked', askable: true);
      case 'pending':
        return (
          reason: 'permission "$permission" needs the user\'s consent',
          askable: true,
        );
      case 'denied':
        return asksConsent == null
            ? admitted
            : (reason: 'permission "$permission" was denied', askable: false);
      default:
        return admitted;
    }
  }

  /// What a decision about a channel is scoped to, as the prompt of the
  /// matching action scopes it: the path of a watch, the host of a socket.
  static String? _channelScope(ChannelConfig channel) {
    switch (channel.type) {
      case 'client.watchFile':
      case 'client.watchDirectory':
        return channel.params?['path'] as String?;
      case 'client.websocket':
        final url = channel.params?['url'] as String?;
        return url == null ? null : Uri.tryParse(url)?.host;
      default:
        return null;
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
  String statusOf(String permission, {PermissionsConfig? page}) {
    _followStore();
    final type = _normalizePermissionType(permission);
    if (!_categories.contains(type)) return 'unavailable';
    if (HostPlatform.isWeb && _notInBrowser.contains(type)) {
      return 'unavailable';
    }
    if (!enabled) return 'granted';
    if (!_trustLevelManager.isPermissionAllowed(type)) return 'unavailable';
    final asksConsent = _asksConsent(declarationInEffect(page), type);
    if (asksConsent == null) return 'unavailable';
    // What was decided before this session is read once a status depends on
    // it; the status follows through [statusRevision] when it arrives.
    unawaited(ready);
    return _decided(type, asksConsent);
  }

  /// What the user and the host have decided about [type], for a permission
  /// that is there to be had. With a [scope] only the decisions made for
  /// the permission as a whole or for that scope count; without one, a
  /// decision for any scope does.
  String _decided(String type, bool asksConsent, {String? scope}) {
    if (isRevoked(type, scope: scope)) return 'revoked';
    if (_grantedPermissions.contains(type)) return 'granted';
    final live = _decisions.entries
        .where((entry) =>
            entry.key == type ||
            (scope == null
                ? entry.key.startsWith('$type:')
                : entry.key == _key(type, scope)))
        .map((entry) => entry.value)
        .where((decision) => !decision.revoked && !_storage.isExpired(decision))
        .toList();
    if (live.any((decision) => decision.granted)) return 'granted';
    if (live.isNotEmpty) return 'denied';
    return asksConsent ? 'pending' : 'granted';
  }

  /// Whether [type] asks for the user's consent under [declared]; null when
  /// the declaration leaves the permission out.
  static bool? _asksConsent(PermissionsConfig? declared, String type) {
    if (declared == null) return null;
    switch (type) {
      case ClientPermissions.fileRead:
        return declared.fileRead == null
            ? null
            : declared.fileRead!.requireConfirmation ?? false;
      case ClientPermissions.fileWrite:
        return declared.fileWrite == null
            ? null
            : declared.fileWrite!.requireConfirmation ?? false;
      case ClientPermissions.http:
        return declared.http == null ? null : false;
      case ClientPermissions.websocket:
        return declared.websocket == null ? null : false;
      case ClientPermissions.shell:
        return declared.shell?.requireConfirmation;
      case ClientPermissions.clipboard:
        return declared.clipboard == true ? false : null;
      case ClientPermissions.notification:
        return declared.notification == true ? false : null;
      case ClientPermissions.systemInfo:
        return declared.systemInfo == true ? false : null;
      default:
        return null;
    }
  }

  static const Set<String> _categories = {
    ClientPermissions.fileRead,
    ClientPermissions.fileWrite,
    ClientPermissions.http,
    ClientPermissions.websocket,
    ClientPermissions.shell,
    ClientPermissions.clipboard,
    ClientPermissions.notification,
    ClientPermissions.systemInfo,
  };

  /// What a browser host cannot do at all.
  static const Set<String> _notInBrowser = {
    ClientPermissions.fileRead,
    ClientPermissions.fileWrite,
    ClientPermissions.shell,
  };

  /// Ends a revocation once the user has granted the permission again.
  Future<void> _clearRevocation(String type, String? scope) async {
    final keys = [type, if (scope != null) _key(type, scope)]
        .where((key) => _decisions[key]?.revoked == true)
        .toList();
    for (final key in keys) {
      _decisions.remove(key);
    }
    statusRevision.value++;
    for (final key in keys) {
      await _storage.clearDecision(
          type, key == type ? null : key.substring(type.length + 1));
    }
  }

  /// Records a decision about [permission] that the host took from the user
  /// on its own surface — the consent screen of a host that asks for network
  /// access itself, for one. It stands exactly as a decision given in the
  /// runtime's own prompt: a status that reads it follows at once, a grant
  /// ends a revocation of the permission (or of [scope]), and a decision
  /// marked to be remembered is stored. A host that writes the store itself
  /// leaves a running runtime reading what it held before.
  Future<void> recordDecision(
    String permission,
    PermissionDecision decision, {
    String? scope,
  }) async {
    final type = _normalizePermissionType(permission);
    await ready;
    if (decision.granted) await _clearRevocation(type, scope);
    if (decision.remember) {
      await _store(type, scope ?? decision.scope, decision);
    } else {
      statusRevision.value++;
    }
  }

  /// The declaration in effect for an action fired from a page that declares
  /// [page]: the page's categories over the application's.
  PermissionsConfig? declarationInEffect(PermissionsConfig? page) =>
      PermissionsConfig.inEffect(_config, page);

  PermissionChecker _checkerFor(PermissionsConfig? page) {
    if (page == null || identical(page, _config)) return _checker;
    return _pageCheckers[page] ??=
        PermissionChecker(PermissionsConfig.inEffect(_config, page));
  }

  /// Initialize the permission manager
  Future<void> init() async {
    await _storage.init();
    await _storage.cleanupExpired();
  }

  /// Check if an action is allowed and prompt if needed
  ///
  /// Returns true if the action is allowed, false otherwise.
  Future<PermissionCheckResult> checkAndPrompt({
    required BuildContext context,
    required String actionType,
    required Map<String, dynamic> params,
    PermissionsConfig? page,
  }) async {
    // If permissions are disabled, allow everything
    if (!enabled) {
      return PermissionCheckResult.allowed();
    }

    // Enforce trust level before any other checks
    final requiredPermission = trustKeyFor(actionType, params);
    if (requiredPermission != null &&
        !_trustLevelManager.isPermissionAllowed(requiredPermission)) {
      return PermissionCheckResult.denied(
        'Trust level "${trustLevel.name}" insufficient for '
        '"$requiredPermission" (requires '
        '"${_trustLevelManager.getRequiredLevel(requiredPermission).name}")',
      );
    }

    // Check if this is a client action
    if (!ClientActionTypes.isClientAction(actionType)) {
      return PermissionCheckResult.allowed();
    }

    // Check permission against configuration
    final checkResult = _checkerFor(page).checkAction(actionType, params);

    if (!checkResult.allowed) {
      return PermissionCheckResult.denied(
          checkResult.reason ?? 'Permission denied');
    }

    // A revoked permission is asked for again, whatever the declaration says
    // about confirmation: nothing remembered answers for it, and it stays
    // refused until the user grants it (§8.4.4, §8.7).
    final revokedType = ClientPermissions.getRequiredPermission(actionType);
    if (revokedType != null) {
      await ready;
      final type = _normalizePermissionType(revokedType);
      final scope = _getScope(actionType, params);
      if (isRevoked(type, scope: scope)) {
        if (!context.mounted) {
          return PermissionCheckResult.denied('Permission "$type" was revoked');
        }
        final decision = await _promptUser(context, actionType, params);
        if (decision == null || !decision.granted) {
          return PermissionCheckResult.denied('Permission "$type" was revoked');
        }
        await _clearRevocation(type, scope);
        if (decision.remember && !isClipboardRead(actionType, params)) {
          await _store(type, decision.scope, decision);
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
      // ignore: use_build_context_synchronously - Dialog is user-blocking
      final decision = await _promptUser(context, actionType, params);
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
        ? _normalizePermissionType(rawPermissionType)
        : null;
    if (permissionType != null) {
      final scope = _getScope(actionType, params);
      final storedDecision = await _storage.getDecision(permissionType, scope);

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
    }

    // If confirmation is required, prompt the user
    if (checkResult.requiresConfirmation) {
      // ignore: use_build_context_synchronously - Dialog is user-blocking
      final decision = await _promptUser(context, actionType, params);

      if (decision == null) {
        return PermissionCheckResult.denied('Permission prompt cancelled');
      }

      // Store the decision if user chose to remember
      if (decision.remember && permissionType != null) {
        await _store(permissionType, decision.scope, decision);
      }

      if (!decision.granted) {
        return PermissionCheckResult.denied('Permission denied by user');
      }
    }

    return PermissionCheckResult.allowed(
      timeout: checkResult.timeout,
    );
  }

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
  /// `params.action`, `read` when absent.
  static String clipboardOperation(Map<String, dynamic> action) {
    final inner = action['params'];
    final op = inner is Map ? inner['action'] : null;
    return op is String ? op : 'read';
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

  /// Check permission without prompting
  PermissionResult checkOnly(String actionType, Map<String, dynamic> params,
      {PermissionsConfig? page}) {
    if (!enabled) {
      return PermissionResult.allowed();
    }

    return _checkerFor(page).checkAction(actionType, params);
  }

  /// The server identifier the decisions are scoped to, if one is set.
  String? get serverId => _storage.serverId;

  /// Set the server identifier for per-server permission scoping (PM-08)
  void setServerId(String? serverId) {
    _storage.setServerId(serverId);
    // The decisions held are the previous server's.
    _decisions.clear();
    _load++;
    _loaded = null;
  }

  /// Get permission status as a string enum (PM-14)
  /// Returns: 'granted', 'denied', 'pending', 'revoked', 'unavailable'
  Future<String> getPermissionStatus(
    String permissionType, {
    String? scope,
  }) async {
    if (!enabled) return 'granted';

    // Check if the permission type is configured at all
    final checkResult = _checker.checkAction(
      _actionTypeFromPermission(permissionType),
      {},
    );

    if (!checkResult.allowed &&
        checkResult.reason?.contains('not configured') == true) {
      return 'unavailable';
    }

    // Check stored decision
    final storedDecision = await _storage.getDecision(permissionType, scope);
    if (storedDecision == null) return 'pending';

    if (_storage.isExpired(storedDecision)) return 'pending';

    if (storedDecision.revoked) return 'revoked';

    return storedDecision.granted ? 'granted' : 'denied';
  }

  /// Normalize a permission type string to its canonical dot-namespaced form
  ///
  /// Handles common aliases and variations:
  /// - 'fileRead' / 'file-read' -> 'file.read'
  /// - 'fileWrite' / 'file-write' -> 'file.write'
  /// - 'httpRequest' / 'network' / 'http' -> 'network.http'
  /// - 'shellExec' / 'shell-exec' / 'exec' / 'shell' -> 'system.exec'
  /// - 'clipboard' / 'clipboardRead' / 'clipboardWrite' -> 'system.clipboard'
  /// - 'notification' -> 'system.notification'
  /// - 'systemInfo' / 'system-info' -> 'system.info'
  String _normalizePermissionType(String permissionType) {
    switch (permissionType.toLowerCase()) {
      case 'fileread':
      case 'file-read':
      case 'file_read':
      case 'file.read':
        return 'file.read';
      case 'filewrite':
      case 'file-write':
      case 'file_write':
      case 'file.write':
        return 'file.write';
      case 'httprequest':
      case 'http-request':
      case 'http_request':
      case 'network':
      case 'http':
      case 'network.http':
        return 'network.http';
      case 'websocket':
      case 'web-socket':
      case 'web_socket':
      case 'network.websocket':
        return 'network.websocket';
      case 'shellexec':
      case 'shell-exec':
      case 'shell_exec':
      case 'exec':
      case 'shell':
      case 'system.exec':
        return 'system.exec';
      case 'clipboardread':
      case 'clipboardwrite':
      case 'clipboard-read':
      case 'clipboard-write':
      case 'clipboard':
      case 'system.clipboard':
        return 'system.clipboard';
      case 'notification':
      case 'system.notification':
        return 'system.notification';
      case 'systeminfo':
      case 'system-info':
      case 'system_info':
      case 'system.info':
        return 'system.info';
      default:
        return permissionType;
    }
  }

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
  /// stored for any of its scopes are cleared, a grant the host gave is
  /// withdrawn, and the status reads `revoked` at once.
  Future<void> revokePermission(String permissionType, {String? scope}) async {
    final type = _normalizePermissionType(permissionType);
    _followStore();
    if (scope != null) {
      final stored =
          _store(type, scope, PermissionDecision.revoke(scope: scope));
      _announceRevocation(type);
      await stored;
      return;
    }
    _grantedPermissions.remove(type);
    _decisions.removeWhere((key, _) => key.startsWith('$type:'));
    _decisions[type] = PermissionDecision.revoke();
    statusRevision.value++;
    _announceRevocation(type);

    final stored = await _storage.getAllDecisions();
    for (final key in stored.keys) {
      if (key.startsWith('$type:')) {
        await _storage.clearDecision(type, key.substring(type.length + 1));
      }
    }
    await _storage.storeDecision(type, null, PermissionDecision.revoke());
  }

  /// Revoke all stored permissions
  ///
  /// Replaces each stored decision with a revoked marker so
  /// [getPermissionStatus] returns 'revoked' instead of 'pending'.
  Future<void> revokeAllPermissions() async {
    final decisions = await _storage.getAllDecisions();
    for (final entry in decisions.entries) {
      final parts = entry.key.split(':');
      final permissionType = parts.first;
      final scope = parts.length > 1 ? parts.sublist(1).join(':') : null;
      await _store(
          permissionType, scope, PermissionDecision.revoke(scope: scope));
      _announceRevocation(permissionType);
    }
    _grantedPermissions.clear();
    statusRevision.value++;
  }

  /// Get all stored permission decisions
  Future<Map<String, PermissionDecision>> getAllDecisions() async {
    return _storage.getAllDecisions();
  }

  /// Batch request permissions for multiple permission types
  ///
  /// When a [context] is provided, prompts the user for any permissions
  /// that don't have a stored decision. Without [context], falls back
  /// to deny for unknown permissions.
  Future<Map<String, PermissionDecision>> requestAll(
    List<String> permissions, {
    BuildContext? context,
  }) async {
    final results = <String, PermissionDecision>{};

    for (final permission in permissions) {
      final normalized = _normalizePermissionType(permission);
      final storedDecision = await _storage.getDecision(normalized, null);
      if (storedDecision != null &&
          !_storage.isExpired(storedDecision) &&
          !storedDecision.revoked) {
        results[permission] = storedDecision;
      } else if (context != null && context.mounted) {
        // The storage read above awaited, so re-check the surface is still
        // alive before putting a blocking dialog on it.
        final decision = await PermissionPrompt.show(
          context: context,
          permissionType: normalized,
          title: 'Permission Required',
          description: 'This application requires "$permission" permission.',
        );

        if (decision != null) {
          if (decision.granted) await _clearRevocation(normalized, null);
          if (decision.remember) {
            await _store(normalized, decision.scope, decision);
          }
          results[permission] = decision;
        } else {
          results[permission] = PermissionDecision.deny();
        }
      } else {
        results[permission] = PermissionDecision.deny();
      }
    }

    return results;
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
  bool isDomainAllowed(String domain, {PermissionsConfig? page}) {
    if (!enabled) return true;

    final url = 'https://$domain/';
    final result = _checkerFor(page).checkHttp(url);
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

  // Private helpers

  /// Get the scope for a permission decision
  String? _getScope(String actionType, Map<String, dynamic> params) {
    switch (actionType) {
      case ClientActionTypes.readFile:
      case ClientActionTypes.writeFile:
      case ClientActionTypes.selectFile:
        return params['path'] as String?;

      case ClientActionTypes.httpRequest:
        final url = params['url'] as String?;
        if (url != null) {
          final uri = Uri.tryParse(url);
          return uri?.host;
        }
        return null;

      case ClientActionTypes.exec:
        final command = params['command'] as String?;
        if (command != null) {
          return command.split(RegExp(r'\s+')).first;
        }
        return null;

      default:
        return null;
    }
  }

  /// Prompt the user for permission
  Future<PermissionDecision?> _promptUser(
    BuildContext context,
    String actionType,
    Map<String, dynamic> params,
  ) async {
    // Use custom prompt handler if registered
    if (_promptHandler != null) {
      final result = await Function.apply(
        _promptHandler!,
        [context, actionType, params],
      );
      if (result is PermissionDecision?) {
        return result;
      }
      // The handler ran and declined to answer. It awaited, so the caller's
      // element may since have been unmounted — showing a dialog on a dead
      // context throws. Treat a gone surface as "no decision".
      if (!context.mounted) return null;
    }

    switch (actionType) {
      case ClientActionTypes.readFile:
      case ClientActionTypes.selectFile:
        return PermissionPrompt.showFileAccess(
          context: context,
          path: params['path'] as String? ?? 'Unknown',
          isWrite: false,
        );

      case ClientActionTypes.writeFile:
        return PermissionPrompt.showFileAccess(
          context: context,
          path: params['path'] as String? ?? 'Unknown',
          isWrite: true,
        );

      case ClientActionTypes.httpRequest:
        return PermissionPrompt.showHttpAccess(
          context: context,
          url: params['url'] as String? ?? 'Unknown',
          method: params['method'] as String?,
        );

      case ClientActionTypes.exec:
        return PermissionPrompt.showShellExec(
          context: context,
          command: params['command'] as String? ?? 'Unknown',
          workingDir: params['workingDir'] as String?,
        );

      default:
        return PermissionPrompt.show(
          context: context,
          permissionType:
              ClientPermissions.getRequiredPermission(actionType) ?? 'unknown',
          title: 'Permission Required',
          description: 'This action requires your permission.',
        );
    }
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
