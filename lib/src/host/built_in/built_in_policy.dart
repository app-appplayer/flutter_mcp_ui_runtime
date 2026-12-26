/// The standard permission policy (MCP UI DSL 08 §8.4), as a host part.
///
/// It weighs each call against the trust level, the declaration in effect
/// and the decisions held, and asks the person through the window the host
/// registered. It draws nothing and performs nothing: the window and the
/// operations are the host's.
library built_in_policy;

import 'dart:async';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart'
    show
        DeclaredPath,
        FilePermissionConfig,
        PermissionChecker,
        PermissionRules,
        TrustLevel;
import 'package:path/path.dart' as p;

import '../../binding/client_binding_resolver.dart';
import '../../capabilities/runtime_capabilities.dart';
import '../../core/constants/client_action_types.dart';
import '../../models/ui_definition.dart';
import '../../permissions/permission_manager.dart';
import '../host_parts.dart';

/// The standard policy: trust levels, declarations and stored decisions,
/// held by a [PermissionManager]. A host gives the manager the window it
/// asks through ([PermissionManager.requestPromptHandler]); with none, what
/// needs the person's consent is refused.
class BuiltInPolicy implements PermissionPort, ProtectedStatePort {
  BuiltInPolicy({PermissionManager? manager, this.identityOf})
      : manager = manager ?? PermissionManager(null);

  /// Names whose decisions answer in a scope, in place of
  /// [PermissionScope.identity]. An embedded scope is told apart by the
  /// connection it names; a host that hands out one connection id to
  /// different servers over time names the server behind it here.
  final String? Function(PermissionScope scope)? identityOf;

  /// Trust level, grants, the prompt handler and stored decisions.
  final PermissionManager manager;

  /// Lays this policy over the host's [operations]: every operation part it
  /// carries is guarded, and the permission part is this policy unless
  /// [operations] already carries its own.
  ///
  /// The categories [operations] has no part for are the ones the host
  /// lacks: their status is `unavailable`, and nobody is asked about them.
  /// [notPerformed] names the client actions and channel types a supplied
  /// part does not perform — a browser host whose file part lets the person
  /// choose a file and reads no path passes `client.readFile`,
  /// `client.writeFile`, `client.listFiles`, `client.watchFile` and
  /// `client.watchDirectory`. Each answers `UNSUPPORTED` before anything is
  /// weighed or asked.
  RuntimeCapabilities over(RuntimeCapabilities operations,
      {Set<String> notPerformed = const <String>{}}) {
    manager.hostDoesNotPerform = notPerformed;
    manager.hostLacks = {
      if (operations.files == null) ...{
        ClientPermissions.fileRead,
        ClientPermissions.fileWrite,
      },
      if (operations.http == null) ClientPermissions.http,
      if (operations.sockets == null) ClientPermissions.websocket,
      if (operations.processes == null) ClientPermissions.shell,
      if (operations.clipboard == null) ClientPermissions.clipboard,
      if (operations.notification == null) ClientPermissions.notification,
      if (operations.deviceFacts == null) ClientPermissions.systemInfo,
      if (operations.speech == null) ClientPermissions.microphone,
    };
    return operations.copyWith(
        files: operations.files == null
            ? null
            : _GuardedFiles(this, operations.files!),
        http: operations.http == null
            ? null
            : _GuardedHttp(this, operations.http!),
        sockets: operations.sockets == null
            ? null
            : _GuardedSockets(this, operations.sockets!),
        clipboard: operations.clipboard == null
            ? null
            : _GuardedClipboard(this, operations.clipboard!),
        deviceFacts: operations.deviceFacts == null
            ? null
            : _GuardedFacts(this, operations.deviceFacts!),
        processes: operations.processes == null
            ? null
            : _GuardedProcesses(this, operations.processes!),
        notification: operations.notification == null
            ? null
            : _GuardedNotification(this, operations.notification!),
        storage: operations.storage == null
            ? null
            : _GuardedStorage(this, operations.storage!),
        speech: operations.speech == null
            ? null
            : _GuardedSpeech(this, operations.speech!),
        permissions: operations.permissions ?? this,
      );
  }

  // -------------------------------------------------------------------------
  // Weighing a call
  // -------------------------------------------------------------------------

  final Expando<Map<String, Future<void>>> _admitted =
      Expando<Map<String, Future<void>>>();

  /// Weighs [request] once for the document's action it belongs to; requests
  /// the runtime derives from one action share the answer. Throws
  /// [HostError] where the call is refused.
  ///
  /// [effect] is the client action or channel type the operation amounts
  /// to. The policy applies to an effect however the document asks for it
  /// (06 §6.6): a request that is not itself a client action or a channel —
  /// a `client://` reference, a validation the runtime sends — is weighed
  /// as the action of the same effect, with [effectParams] where the
  /// action's parameters are shaped differently from the request's. With no
  /// [effect] such a request is the person's own act on a control the
  /// runtime drew — choosing a file in a picker, pressing a copy control —
  /// and the act is the consent.
  ///
  /// The answer is shared per effect: a call that reads and then writes is
  /// weighed for each.
  ///
  /// [beforeAsking] runs before the person is asked, and refuses by
  /// throwing what no answer of theirs would admit.
  Future<void> admit(HostRequest request,
      {String? effect,
      Map<String, dynamic>? effectParams,
      Future<void> Function()? beforeAsking}) {
    final ownEffect =
        ClientPermissions.getChannelPermission(request.action) != null ||
            ClientActionTypes.isClientAction(request.action);
    final answers = _admitted[request.call] ??= <String, Future<void>>{};
    return answers[ownEffect ? '' : (effect ?? '-')] ??= _forServer(
        request.scope,
        () => _admit(request, effect, effectParams, beforeAsking));
  }

  String? _identityOf(PermissionScope scope) =>
      identityOf?.call(scope) ?? scope.identity;

  /// The scope that bounds [scope]: the one it is embedded in, of another
  /// origin or of the same. One that names none and has declarations around
  /// it, or an origin, sits in the application under the last of them.
  static PermissionScope? _embedderOf(PermissionScope scope) {
    if (scope.embedder case final embedder?) return embedder;
    final around = scope.enclosing;
    if (around.isEmpty && !scope.isEmbedded) return null;
    return PermissionScope(
      serverId: scope.serverId,
      page: scope.page,
      declaration: around.isEmpty ? scope.declaration : around.last,
      enclosing:
          around.isEmpty ? around : around.sublist(0, around.length - 1),
      dslVersion: scope.dslVersion,
    );
  }

  /// Whether [scope] and the [embedder] around it are one origin's. The
  /// person's decisions then answer in both, and what [scope] leaves
  /// undeclared is the embedder's.
  static bool _isOneOrigin(PermissionScope scope, PermissionScope embedder) =>
      const DeepCollectionEquality().equals(scope.origin, embedder.origin);

  /// Whether a scope of the same origin around [scope] asks for the person's
  /// consent for [permission]. [scope] cannot waive it.
  static bool _aroundAsks(String permission, PermissionScope scope) {
    var inner = scope;
    for (var around = _embedderOf(inner);
        around != null && _isOneOrigin(inner, around);
        around = _embedderOf(inner)) {
      if (PermissionRules.asksConsent(permission, around.declaration) ??
          false) {
        return true;
      }
      inner = around;
    }
    return false;
  }

  /// [scope] and every scope around it, innermost first.
  static Iterable<PermissionScope> _chain(PermissionScope scope) sync* {
    for (PermissionScope? at = scope; at != null; at = _embedderOf(at)) {
      yield at;
    }
  }

  /// Runs [weigh] with the server of [scope] as the one in use, through
  /// whatever it awaits: it meets that server's decisions and keeps its
  /// answers under that server's name, while the weighings of other servers
  /// go on beside it. An embedded scope has its origin's decisions (08
  /// §8.8.1). A request that names no server is weighed for the one the
  /// host named on the manager.
  T _forServer<T>(PermissionScope scope, T Function() weigh) {
    // The first server a request names is the one the manager answers for
    // where the host calls it without naming one.
    if (scope.serverId case final server? when manager.serverId == null) {
      manager.setServerId(server);
    }
    final identity = _identityOf(scope);
    return identity == null ? weigh() : manager.inServer(identity, weigh);
  }

  Future<void> _admit(HostRequest request, String? effect,
      Map<String, dynamic>? effectParams,
      Future<void> Function()? beforeAsking) async {
    var type = request.action;
    var params = Map<String, dynamic>.from(request.params);
    if (ClientPermissions.getChannelPermission(type) == null &&
        !ClientActionTypes.isClientAction(type)) {
      if (effect == null) return;
      type = effect;
      if (effectParams != null) params = effectParams;
    }
    // What the host said its part does not perform is answered here, before
    // a permission is weighed or asked for.
    if (manager.hostDoesNotPerform.contains(type)) {
      throw HostError.unsupported('The host does not perform "$type"');
    }
    // An untrusted document has no client actions at all, one under no
    // category among them (08 §8.4.3).
    if (manager.enabled && manager.trustLevel == TrustLevel.untrusted) {
      throw HostError.denied(
          'Trust level "untrusted" does not admit "$type"');
    }
    final channelPermission = ClientPermissions.getChannelPermission(type);
    final required =
        channelPermission ?? ClientPermissions.getRequiredPermission(type);
    // What the host has no part for answers `UNSUPPORTED` from the missing
    // part, before a permission is weighed or asked for.
    if (required != null && manager.hostLacks.contains(required)) return;

    // An embedded subtree cannot out-permission its embedder (08 §8.8.2):
    // every scope around it holds the category and admits the target, and
    // nobody is asked for more.
    if (required != null && manager.enabled) {
      if (_embedderOf(request.scope) case final embedder?) {
        await _holdToEmbedders(request.scope, required, type, params);
        // What the embedded document does not declare is not its to have,
        // whatever the host granted the application around it.
        if (channelPermission == null &&
            !_isOneOrigin(request.scope, embedder) &&
            PermissionManager.judges(type, request.scope.dslVersion) &&
            PermissionRules.asksConsent(
                    required, request.scope.declaration) ==
                null) {
          throw HostError.denied(
              'The embedded view does not declare "$required"');
        }
      }
    }

    // One weighing for every request, whoever started it, whatever version
    // the document declares, and with a surface of the runtime's or without
    // (08 §8.4.4): the window is the host's, so what needs asking is put to
    // it, and the host answers whether it can ask.
    final context = request.context;
    final surface = context != null && context.mounted ? context : null;
    final aroundAsks = required != null &&
        PermissionManager.judges(type, request.scope.dslVersion) &&
        _aroundAsks(required, request.scope);
    if (channelPermission != null) {
      // The trust level is checked before the declaration (08 §8.4.3), for
      // a channel as for an action.
      if (!manager.trustAllowsChannel(type)) {
        throw HostError.denied(
            'Trust level "${manager.trustLevel.name}" does not admit "$type"');
      }
      final reason = await manager.admitChannel(
        ChannelConfig(type: type, params: params),
        page: request.declaration,
        surface: surface,
        request: request,
        beforeAsking: beforeAsking,
        aroundAsks: aroundAsks,
      );
      if (reason != null) throw HostError.denied(reason);
      return;
    }
    final result = await manager.checkAndPrompt(
      context: surface,
      actionType: type,
      params: params,
      page: request.declaration,
      request: request,
      beforeAsking: beforeAsking,
      aroundAsks: aroundAsks,
    );
    if (!result.allowed) {
      throw HostError.denied(result.reason ?? 'Permission denied');
    }
  }

  Future<void> _holdToEmbedders(PermissionScope inner, String required,
      String type, Map<String, dynamic> params) async {
    final around = [
      for (final scope in _chain(inner).skip(1))
        if (PermissionManager.judges(type, scope.dslVersion)) scope,
    ];
    for (final scope in around) {
      // A revocation left by an earlier session is known once it is read.
      await _forServer(scope, () => manager.ready);
      final refusal = manager.declarationRefusal(type, params,
          page: scope.declaration, dslVersion: scope.dslVersion);
      if (refusal != null) {
        throw HostError.denied('The embedding app does not admit it: $refusal');
      }
    }
    // What the person decided answers for the whole of one origin and is
    // weighed with the request itself; there the scope around has only to
    // have the category. Another origin is bounded by what is held for the
    // target.
    var within = inner;
    for (final scope in around) {
      final status = _forServer(
          scope,
          () => manager.statusForTarget(type, params,
              page: scope.declaration,
              aroundAsks: _aroundAsks(required, scope)));
      final isHeld = _isOneOrigin(within, scope)
          // A channel runs where nothing is declared of its category (08
          // §8.6.2).
          ? status != 'unavailable' ||
              ClientPermissions.getChannelPermission(type) != null
          : status == 'granted' && _declares(required, scope);
      if (!isHeld) {
        throw HostError.denied(
            'Permission "$required" is not held by the embedding app — an '
            'embedded view cannot request more than its embedder holds');
      }
      within = scope;
    }
  }

  /// Whether [scope] may hold [permission] by its own declaration: one of
  /// another origin than what is around it has only what it declares.
  static bool _declares(String permission, PermissionScope scope) {
    final around = _embedderOf(scope);
    return around == null ||
        _isOneOrigin(scope, around) ||
        PermissionRules.asksConsent(permission, scope.declaration) != null;
  }

  /// Whose revocation ends what runs in [scope]: its server's, and that of
  /// every scope around it.
  Set<String?> _serversAround(PermissionScope scope) => {
        for (final at in _chain(scope)) _identityOf(at) ?? manager.serverId,
      };

  /// Admits [request], then runs [operation]. A permission revoked while
  /// the operation runs ends it refused; what the host already did is not
  /// undone (08 §8.7).
  Future<T> guarded<T>(HostRequest request, Future<T> Function() operation,
      {String? effect,
      Map<String, dynamic>? effectParams,
      Future<void> Function()? beforeAsking}) async {
    await admit(request,
        effect: effect,
        effectParams: effectParams,
        beforeAsking: beforeAsking);
    final required = request.permission ??
        (effect == null
            ? null
            : ClientPermissions.getChannelPermission(effect) ??
                ClientPermissions.getRequiredPermission(effect));
    if (required == null) return operation();

    final ended = Completer<T>();
    // A revocation in any scope around the call ends it.
    final servers = _serversAround(request.scope);
    final ownEffect =
        ClientPermissions.getChannelPermission(request.action) != null ||
            ClientActionTypes.isClientAction(request.action);
    final target = PermissionManager.targetOf(
        ownEffect ? request.action : (effect ?? request.action),
        ownEffect ? request.params : (effectParams ?? request.params));
    final revoked = manager.revocations
        .where((revoked) =>
            revoked.permission == required &&
            servers.contains(revoked.serverId) &&
            // Revoked for one target, the operations on others run on. An
            // operation that names no target may be on that one.
            (revoked.scope == null ||
                target == null ||
                revoked.scope == target))
        .listen((_) {
      if (ended.isCompleted) return;
      ended.completeError(HostError.denied(
          'Permission "$required" was revoked while the action ran'));
    });
    unawaited(operation().then((value) {
      if (!ended.isCompleted) ended.complete(value);
    }, onError: (Object error, StackTrace stack) {
      if (!ended.isCompleted) ended.completeError(error, stack);
    }));
    try {
      return await ended.future;
    } finally {
      // The answer does not wait for the stream to let go.
      unawaited(revoked.cancel());
    }
  }

  // -------------------------------------------------------------------------
  // PermissionPort
  // -------------------------------------------------------------------------

  @override
  String statusOf(String permission, PermissionScope scope) {
    if (_embedderOf(scope) case final embedder? when manager.enabled) {
      // Bounded by what the embedder holds and by what the embedded
      // document declares.
      final around = statusOf(permission, embedder);
      final isBarred = _isOneOrigin(scope, embedder)
          ? around == 'unavailable'
          : around != 'granted' ||
              PermissionRules.asksConsent(permission, scope.declaration) ==
                  null;
      if (isBarred) return 'unavailable';
    }
    return manager.statusOf(permission,
        page: scope.declaration,
        serverId: _identityOf(scope),
        aroundAsks: _aroundAsks(permission, scope));
  }

  @override
  bool admitsProtectedState(PermissionScope scope) =>
      !manager.enabled ||
      manager.trustLevel.index >= TrustLevel.elevated.index;

  @override
  Listenable get changes => manager.statusRevision;

  @override
  Stream<PermissionRevoked> get revocations => manager.revocations;

  @override
  Future<void> revoke(HostRequest request, List<String> permissions) =>
      _forServer(
          request.scope,
          // Each takes effect before any write to the store is waited for.
          () => Future.wait([
                for (final permission in permissions)
                  manager.revokePermission(permission),
              ]));

  /// The window is the host's, so the categories are asked for with a
  /// surface of the runtime's or without; a surface that is gone is not
  /// asked on.
  @override
  Future<void> request(HostRequest request, List<String> permissions) async {
    final surface = request.context;
    if (surface != null && !surface.mounted) return;
    // What an embedded view cannot have whatever is answered is not asked
    // for.
    final toAsk = _embedderOf(request.scope) != null
        ? [
            for (final permission in permissions)
              if (statusOf(permission, request.scope) != 'unavailable')
                permission,
          ]
        : permissions;
    if (toAsk.isEmpty) return;
    await _forServer(
        request.scope,
        () => manager.requestAll(toAsk,
            context: surface, request: request));
  }

  /// Asks for the categories the declaration marks `upfront` (08 §8.4.4),
  /// once the page is on screen. A category already decided is not asked
  /// for again.
  @override
  void pageOpened(HostRequest request) {
    final upfront = request.declaration?.upfront ?? const <String>[];
    if (upfront.isEmpty || !manager.enabled) return;
    final surface = request.context;
    if (surface != null && !surface.mounted) return;
    // A failure to ask leaves the categories undecided: each is asked for
    // when its first action fires.
    unawaited(_forServer(
            request.scope,
            () => manager.requestUpfront(upfront,
                context: surface, request: request))
        .then<void>((_) {}, onError: (Object _) {}));
  }
}

abstract class _Guarded<P> {
  _Guarded(this.policy, this.inner);
  final BuiltInPolicy policy;
  final P inner;
}

/// What one document declares for a file category, and the version it is
/// read by.
typedef _DeclaredFiles = ({FilePermissionConfig files, String? dslVersion});

class _GuardedFiles extends _Guarded<FilePort> implements FilePort {
  _GuardedFiles(super.policy, super.inner);

  static bool _isScratch(HostRequest request) =>
      request.action == 'resource.temp.read' ||
      request.action == 'resource.temp.write';

  /// The effect of a file operation, or none for one in the host's scratch
  /// area: a `client://temp` reference is under no file category (08 §8.3,
  /// §8.4.1).
  static String? _effectOf(HostRequest request, String effect) =>
      _isScratch(request) ? null : effect;

  static bool _writes(HostRequest request) =>
      request.action == 'resource.write' ||
      ClientPermissions.getRequiredPermission(request.action) ==
          ClientPermissions.fileWrite;

  static String? _pathOf(HostRequest request) =>
      request.target.path ?? request.params['path'] as String?;

  /// Holds [request] to the declared paths where its links lead (07
  /// §7.3.1): a path that is declared as it is written and leads out of
  /// every declared one is refused. The declared paths are followed too, so
  /// one that is itself reached through a link admits what is under it.
  /// Where the host cannot say where a path leads, what is written holds.
  ///
  /// A path followed once for a call is not followed again for it, but for
  /// the look [ahead] of asking the person: what it leads to may change
  /// while they answer.
  ///
  /// The file a link leads to is held to the declared extensions as well.
  /// A place the person chose (`client.saveFile`) is theirs, wherever it
  /// leads (08 §8.4.2).
  Future<void> _holdLinks(HostRequest request,
      {required bool write,
      FileStat? known,
      bool directory = false,
      bool ahead = false}) async {
    final path = _pathOf(request);
    if (path == null || _isScratch(request) || !policy.manager.enabled) return;
    if (request.action == ClientActionTypes.saveFile &&
        request.params['path'] == null) {
      return;
    }
    final written = p.normalize(path);
    final held = _heldPaths[request.call] ??= <String>{};
    if (!ahead && held.contains('$write $written')) return;
    for (final declared in _declared(request, write: write)) {
      await _holdTo(request, declared, path, written,
          known: known, directory: directory);
    }
    if (!ahead) held.add('$write $written');
  }

  /// What the document and every one around it declare for the category.
  static List<_DeclaredFiles> _declared(HostRequest request,
          {required bool write}) =>
      [
        for (final scope in BuiltInPolicy._chain(request.scope))
          if ((write ? scope.declaration?.fileWrite : scope.declaration?.fileRead)
              case final declared?)
            (files: declared, dslVersion: scope.dslVersion),
      ];

  Future<void> _holdTo(HostRequest request, _DeclaredFiles files,
      String path, String written,
      {FileStat? known, bool directory = false}) async {
    final declared = files.files;
    if (!declared.admitted.any((entry) => entry.admits(written))) return;
    final leads = await _leadsTo(request, written, known: known);
    if (!declared.admitted.any((entry) => entry.admits(leads)) &&
        !(await _followed(request, declared.admitted))
            .any((entry) => entry.admits(leads))) {
      throw HostError.denied('"$path" leads outside the declared paths');
    }
    if (declared.excluded.any((entry) => entry.excludes(leads)) ||
        (await _followed(request, declared.excluded))
            .any((entry) => entry.excludes(leads))) {
      throw HostError.denied('"$path" leads to an excluded path');
    }
    final extensions = declared.allowedExtensions;
    if (!directory &&
        known?.isDirectory != true &&
        PermissionChecker.narrows(extensions, files.dslVersion) &&
        p.extension(leads) != p.extension(written) &&
        !PermissionChecker.extensionListed(p.extension(leads), extensions!)) {
      throw HostError.denied(
          '"$path" leads to a file the declared extensions leave out');
    }
  }

  /// [entries] where the directories they begin with lead.
  Future<List<DeclaredPath>> _followed(
          HostRequest request, List<DeclaredPath> entries) async =>
      [
        for (final entry in entries)
          if (!entry.isEvery) entry.at(await _leadsTo(request, entry.base)),
      ];

  /// Where [path] leads with its links followed. What is not there yet lies
  /// where the nearest directory that is there leads. [path] itself where
  /// the host cannot say.
  Future<String> _leadsTo(HostRequest request, String path,
      {FileStat? known}) async {
    final stat = known ?? await _follow(request, path);
    var resolved = stat?.resolvedPath;
    if (resolved != null) return p.normalize(resolved);
    // It is there, and the host does not say where it leads.
    if (stat != null && stat.exists) return path;
    for (var at = path; p.dirname(at) != at;) {
      at = p.dirname(at);
      resolved = (await _follow(request, at))?.resolvedPath;
      if (resolved != null) {
        return p.normalize(p.join(resolved, p.relative(path, from: at)));
      }
    }
    return path;
  }

  /// The paths each call was held to already, by whether it writes.
  static final Expando<Set<String>> _heldPaths = Expando<Set<String>>();

  /// Where [path] leads, as far as the host can say.
  Future<FileStat?> _follow(HostRequest request, String path) async {
    try {
      return await inner
          .stat(request.copyWith(target: HostTarget(path: path)));
    } on Object {
      return null;
    }
  }

  @override
  Future<FileStat> stat(HostRequest request) {
    // Looking at a file on the way to writing it belongs to the write.
    final write = _writes(request);
    return policy.guarded(request, () async {
      final stat = await inner.stat(request);
      await _holdLinks(request, write: write, known: stat);
      return stat;
    },
        effect: _effectOf(request,
            write ? ClientActionTypes.writeFile : ClientActionTypes.readFile),
        beforeAsking: () => _holdLinks(request, write: write, ahead: true),
        effectParams: write
            ? {
                ...request.params,
                'content': Uint8List(request.target.contentBytes ?? 0),
              }
            : null);
  }

  @override
  Future<Uint8List> read(HostRequest request, {int offset = 0, int? length}) =>
      policy.guarded(request, () async {
        await _holdLinks(request, write: false);
        return inner.read(request, offset: offset, length: length);
      },
          effect: _effectOf(request, ClientActionTypes.readFile),
          beforeAsking: () => _holdLinks(request, write: false, ahead: true));

  // A write that is not a client action of its own — a `client://`
  // reference — is weighed with what it writes, so the declared `maxSize`
  // holds it as it holds `client.writeFile`.
  @override
  Future<void> write(HostRequest request, Uint8List bytes,
          {bool append = false, bool createDirectory = true}) =>
      policy.guarded(request, () async {
        await _holdLinks(request, write: true);
        await inner.write(request, bytes,
            append: append, createDirectory: createDirectory);
      },
          effect: _effectOf(request, ClientActionTypes.writeFile),
          effectParams: {...request.params, 'content': bytes},
          beforeAsking: () => _holdLinks(request, write: true, ahead: true));

  @override
  Future<List<FileEntry>> list(HostRequest request,
      {bool recursive = false}) async {
    final entries = await policy.guarded(request, () async {
      await _holdLinks(request, write: false, directory: true);
      return inner.list(request, recursive: recursive);
    },
        effect: ClientActionTypes.listFiles,
        beforeAsking: () =>
            _holdLinks(request, write: false, directory: true, ahead: true));
    // Only what the declaration lets the document read is listed.
    if (!policy.manager.enabled) return entries;
    final reaches = await _reach(request);
    return [
      for (final entry in entries)
        if (reaches(entry.path, isDirectory: entry.isDirectory)) entry,
    ];
  }

  /// Tells whether what a listing or a watch of an admitted directory names
  /// is the document's to know of: no declaration around it leaves it out,
  /// and each admits it by itself where the directory was admitted by a
  /// glob. A file is held to the declared extensions; a directory is told
  /// of wherever it is not left out (08 §8.4.2). Where the host does not
  /// say which it is, a name with no extension may be a directory. Paths
  /// are held as written and as they lead.
  Future<bool Function(String path, {bool? isDirectory})> _reach(
      HostRequest request) async {
    final reaches = [
      for (final declared in _declared(request, write: false))
        await _reachUnder(request, declared),
    ];
    return (path, {isDirectory}) =>
        reaches.every((reaches) => reaches(path, isDirectory: isDirectory));
  }

  Future<bool Function(String path, {bool? isDirectory})> _reachUnder(
      HostRequest request, _DeclaredFiles files) async {
    final declared = files.files;
    final excluded = [
      ...declared.excluded,
      ...await _followed(request, declared.excluded),
    ];
    final admitted = declared.admitted.any((entry) => entry.hasPattern)
        ? [
            ...declared.admitted,
            ...await _followed(request, declared.admitted),
          ]
        : null;
    final extensions =
        PermissionChecker.narrows(declared.allowedExtensions, files.dslVersion)
            ? declared.allowedExtensions
            : null;
    return (path, {isDirectory}) {
      final written = p.normalize(path);
      if (excluded.any((entry) => entry.excludes(written))) return false;
      if (isDirectory == true) return true;
      final extension = p.extension(written);
      if (extensions != null &&
          !(isDirectory == null && extension.isEmpty) &&
          !PermissionChecker.extensionListed(extension, extensions)) {
        return false;
      }
      return admitted == null ||
          admitted.any((entry) => entry.admits(written));
    };
  }

  @override
  Future<List<PickedFile>> pick(HostRequest request, FilePickOptions options) =>
      policy.guarded(request, () => inner.pick(request, options));

  @override
  Future<SaveLocation?> pickSaveLocation(HostRequest request, Uint8List bytes,
          {String? suggestedName, List<String>? extensions, String? title}) =>
      policy.guarded(
          request,
          () => inner.pickSaveLocation(request, bytes,
              suggestedName: suggestedName,
              extensions: extensions,
              title: title));

  @override
  Future<HostStream<FileChange>> watch(HostRequest request,
      {bool recursive = false}) async {
    // A directory may be watched without what is below it.
    final directory =
        recursive || request.action == 'client.watchDirectory';
    await policy.admit(request,
        effect: directory ? 'client.watchDirectory' : 'client.watchFile',
        beforeAsking: () => _holdLinks(request,
            write: false, directory: directory, ahead: true));
    await _holdLinks(request, write: false, directory: directory);
    if (!policy.manager.enabled) {
      return inner.watch(request, recursive: recursive);
    }
    final reaches = await _reach(request);
    final changes = await inner.watch(request, recursive: recursive);
    return HostStream(
        changes.events.where((change) =>
            reaches(change.path, isDirectory: change.isDirectory)),
        changes.close,
        ready: changes.ready);
  }
}

class _GuardedHttp extends _Guarded<HttpPort> implements HttpPort {
  _GuardedHttp(super.policy, super.inner);

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) =>
      policy.guarded(request, () async {
        final answer = await inner.send(request, exchange);
        // Where redirects led and how much came back are known only now.
        for (final scope in BuiltInPolicy._chain(request.scope)) {
          final refusal = policy.manager.answerRefusal(
              finalUri: answer.finalUri,
              bodyBytes: answer.body.length,
              page: scope.declaration,
              dslVersion: scope.dslVersion);
          if (refusal != null) throw HostError.denied(refusal);
        }
        return answer;
      }, effect: ClientActionTypes.httpRequest);
}

class _GuardedStorage extends _Guarded<StoragePort> implements StoragePort {
  _GuardedStorage(super.policy, super.inner);

  // Storage is under no category (08 §8.4.1); what a document of no trust
  // may not do is weighed as for any client action.
  @override
  Future<bool> contains(HostRequest request) => policy.guarded(
      request, () => inner.contains(request),
      effect: 'client.storage.get');

  @override
  Future<Object?> get(HostRequest request) =>
      policy.guarded(request, () => inner.get(request),
          effect: 'client.storage.get');

  @override
  Future<void> set(HostRequest request, Object? value) =>
      policy.guarded(request, () => inner.set(request, value),
          effect: 'client.storage.set');

  @override
  Future<void> remove(HostRequest request) =>
      policy.guarded(request, () => inner.remove(request),
          effect: 'client.storage.remove');
}

class _GuardedSockets extends _Guarded<SocketPort> implements SocketPort {
  _GuardedSockets(super.policy, super.inner);

  @override
  Future<HostSocket> open(HostRequest request,
      {List<String>? protocols, Map<String, String>? headers}) async {
    await policy.admit(request, effect: 'client.websocket');
    return inner.open(request, protocols: protocols, headers: headers);
  }
}

class _GuardedSpeech extends _Guarded<SpeechPort> implements SpeechPort {
  _GuardedSpeech(super.policy, super.inner);

  @override
  Future<HostStream<SpeechUpdate>> listen(
      HostRequest request, SpeechOptions options) async {
    await policy.admit(request, effect: ClientPermissions.voiceInput);
    // A capture under a category is a run of that category, which the
    // runtime ends when it is revoked.
    if (request.permission != null) return inner.listen(request, options);
    return _untilRevoked(request, () => inner.listen(request, options));
  }

  /// A capture under no category (01 §1.7.5.1) is known to nobody else as
  /// the microphone's.
  Future<HostStream<SpeechUpdate>> _untilRevoked(HostRequest request,
      Future<HostStream<SpeechUpdate>> Function() open) async {
    final servers = policy._serversAround(request.scope);
    final refusal = HostError.denied(
        'Permission "${ClientPermissions.microphone}" was revoked while the '
        'capture ran');
    final updates = StreamController<SpeechUpdate>();
    HostStream<SpeechUpdate>? capture;
    var isRevoked = false;
    final revoked = policy.manager.revocations
        .where((revoked) =>
            revoked.permission == ClientPermissions.microphone &&
            servers.contains(revoked.serverId))
        .listen((_) {
      if (isRevoked) return;
      isRevoked = true;
      final running = capture;
      if (running == null || updates.isClosed) return;
      updates.addError(refusal);
      unawaited(running.close().catchError((Object _) {}));
    });
    void end() {
      unawaited(revoked.cancel());
      unawaited(updates.close());
    }

    final HostStream<SpeechUpdate> opened;
    try {
      opened = await open();
    } catch (_) {
      end();
      rethrow;
    }
    if (isRevoked) {
      end();
      unawaited(opened.close().catchError((Object _) {}));
      throw refusal;
    }
    capture = opened;
    final heard = opened.events.listen((update) {
      if (!isRevoked) updates.add(update);
    }, onError: (Object error, StackTrace stack) {
      if (!isRevoked) updates.addError(error, stack);
    }, onDone: end);
    updates.onCancel = () {
      unawaited(revoked.cancel());
      unawaited(heard.cancel());
    };
    return HostStream(updates.stream, opened.close, ready: opened.ready);
  }
}

class _GuardedNotification extends _Guarded<NotificationPort>
    implements NotificationPort {
  _GuardedNotification(super.policy, super.inner);

  @override
  Future<NotificationFailure?> post(NotificationRequest request) {
    final host = request.host;
    return host == null
        ? inner.post(request)
        : policy.guarded(host, () => inner.post(request));
  }
}

class _GuardedClipboard extends _Guarded<ClipboardPort>
    implements ClipboardPort {
  _GuardedClipboard(super.policy, super.inner);

  @override
  Future<String?> read(HostRequest request) =>
      policy.guarded(request, () => inner.read(request),
          effect: ClientActionTypes.clipboard,
          effectParams: const {
            'params': {'action': 'read'},
          });

  @override
  Future<void> write(HostRequest request, String text) =>
      policy.guarded(request, () => inner.write(request, text),
          // A copy control the person pressed is the person's own act.
          effect: request.userInitiated ? null : ClientActionTypes.clipboard,
          effectParams: const {
            'params': {'action': 'write'},
          });
}

class _GuardedFacts extends _Guarded<DeviceFactsPort>
    implements DeviceFactsPort {
  _GuardedFacts(super.policy, super.inner);

  @override
  Future<Map<String, Object?>> info(
      HostRequest request, List<String>? items) async {
    final info =
        await policy.guarded(request, () => inner.info(request, items),
            effect: ClientActionTypes.getSystemInfo);
    // A declaration that lists items covers those items alone.
    final declared = [
      for (final scope in BuiltInPolicy._chain(request.scope))
        if (scope.declaration?.systemInfoItems case final items?) items,
    ];
    if (declared.isEmpty) return info;
    return {
      for (final entry in info.entries)
        if (declared.every((items) => items.contains(entry.key)))
          entry.key: entry.value,
    };
  }

  @override
  Object? fact(String name, PermissionScope scope) {
    // An environment variable is handed out only to a document that
    // declared `system.info` and has it: the trust level, the person's
    // decision and the scopes around it answer here as for an action. Its
    // name must be a safe one too.
    if (name.startsWith('env.') && policy.manager.enabled) {
      if (scope.declaration?.systemInfo != true ||
          policy.statusOf(ClientPermissions.systemInfo, scope) != 'granted') {
        return null;
      }
      if (!ClientBindingResolver.isEnvNameAllowed(name.substring(4))) {
        return null;
      }
    }
    return inner.fact(name, scope);
  }

  @override
  Listenable? get changes => inner.changes;

  @override
  Future<HostStream<Map<String, Object?>>> monitor(
      HostRequest request, List<String> metrics, Duration interval) async {
    await policy.admit(request, effect: 'client.systemMonitor');
    return inner.monitor(request, metrics, interval);
  }
}

class _GuardedProcesses extends _Guarded<ProcessPort> implements ProcessPort {
  _GuardedProcesses(super.policy, super.inner);

  @override
  Future<ProcessAnswer> run(HostRequest request,
          {String? workingDirectory,
          Map<String, String>? environment,
          Duration? timeout}) =>
      policy.guarded(
          request,
          () => inner.run(request,
              workingDirectory: workingDirectory,
              environment: environment,
              timeout: timeout),
          effect: ClientActionTypes.exec);
}
