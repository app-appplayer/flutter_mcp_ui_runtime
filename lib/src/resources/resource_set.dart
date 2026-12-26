/// The MCP resources a scope declares (spec 03 §3.5.6).
library resource_set;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../actions/dispatch_origin.dart';
import '../host/host_parts.dart';
import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';

/// The resources an application or a page declares in `resources`, read
/// while that scope is mounted.
///
/// A set holds each declared resource's value, status and error, reads it
/// through the host's [ResourcePort], follows the server's changes where the
/// declaration asks for it, and lets go of all of it when it is disposed.
/// Nothing is written into the document's state.
class ResourceSet {
  /// The sets of the runtime this one is in, which end with it.
  final ResourceSets? within;

  ResourceSet(
    Object? declared, {
    required RenderContext Function() contextOf,
    this.parent,
    this.serverId,
    this.origin,
    this.within,
  }) : _contextOf = contextOf {
    within?._live.add(this);
    if (declared is! Map) return;
    declared.forEach((name, declaration) {
      if (declaration is! Map || declaration['uri'] is! String) {
        _log.warning('resources.$name: a declaration needs a `uri`');
        return;
      }
      _entries['$name'] = _Entry(
          this, '$name', Map<String, dynamic>.from(declaration));
    });
  }

  static final MCPLogger _log = MCPLogger('ResourceSet');

  /// The set of the scope around this one: a page reads its application's
  /// resources beside its own.
  final ResourceSet? parent;

  /// The server the document came from, and the origin an embedded
  /// definition is served by; both go to the host with each resource.
  final String? serverId;
  final Map<String, Object?>? origin;

  ResourceAddress _address(String uri) =>
      ResourceAddress(uri, serverId: serverId, origin: origin);

  final RenderContext Function() _contextOf;
  final Map<String, _Entry> _entries = {};
  Listenable? _watched;
  bool _mounted = false;
  bool _disposed = false;

  /// Whether the scope declares a resource of its own.
  bool get isEmpty => _entries.isEmpty;

  /// Whether [name] is a declared resource, here or in a scope around.
  bool declares(String name) => _named(name) != null;

  _Entry? _named(String name) => _entries[name] ?? parent?._named(name);

  /// What `resources.<steps>` reads: the declared resource's `value`,
  /// `status`, `subscribed` and `error`, and what lies below them.
  Object? read(List<String> steps) {
    if (steps.isEmpty) return null;
    final entry = _named(steps.first);
    if (entry == null) return null;
    Object? at = entry.fields;
    for (final step in steps.skip(1)) {
      if (at is Map) {
        at = at[step];
      } else if (at is List) {
        final index = int.tryParse(step);
        at = index != null && index >= 0 && index < at.length ? at[index] : null;
      } else {
        return null;
      }
    }
    return at;
  }

  /// Starts reading what the scope declares. The scope is mounted.
  void mount() {
    if (_mounted || _disposed || _entries.isEmpty) return;
    _mounted = true;
    // A `uri` that holds a binding follows what it resolves to.
    if (_entries.values.any((e) => e.template.contains('{{'))) {
      _watched = _contextOf().stateManager..addListener(_follow);
    }
    for (final entry in _entries.values) {
      entry.start();
    }
  }

  void _follow() {
    if (_disposed) return;
    for (final entry in _entries.values) {
      if (entry.template.contains('{{')) entry.follow();
    }
  }

  /// The host's resource part was supplied: what could not be read for
  /// want of one is read now.
  void portSupplied() {
    if (!_mounted || _disposed) return;
    for (final entry in _entries.values) {
      if (entry._link == null && entry.uri != null) entry.start();
    }
  }

  /// Reads the declared resource [name] again (04 §4.5 `refresh`). Throws a
  /// [HostError] where the read fails or nothing of that name is declared.
  Future<void> refresh(String name) {
    final entry = _named(name);
    if (entry == null) {
      throw HostError(HostErrorCodes.notFound,
          'resource.refresh: no declared resource "$name"');
    }
    return entry.read(rethrowFailure: true);
  }

  /// Lets go of every resource: nothing that arrives afterwards is applied,
  /// and the host is asked to end the subscriptions nothing else holds.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    within?._live.remove(this);
    _watched?.removeListener(_follow);
    _watched = null;
    for (final entry in _entries.values) {
      entry.end();
    }
  }

  ResourcePort? get _port => _contextOf().capabilities.resources;

  void _changed() {
    if (_disposed) return;
    _contextOf().bindingEngine.changed('resources');
  }

  void _run(Object? action, Map<String, dynamic> event) {
    if (action == null || _disposed) return;
    final context = _contextOf().createChildContext(variables: {'event': event});
    unawaited(DispatchOrigin.run(
        DispatchOrigin.binding,
        () async {
          try {
            for (final one in action is List ? action : [action]) {
              if (one is Map) {
                await context.actionHandler
                    .execute(Map<String, dynamic>.from(one), context);
              }
            }
          } catch (error) {
            _log.warning('resources: a callback failed: $error');
          }
        }));
  }
}

/// What holds a resource through the host's part: a declaration, or a
/// subscription an action made.
abstract class _Holder {
  /// The resource held; null while its `uri` has not resolved.
  ResourceAddress? get address;

  /// Reads the resource once and applies the answer.
  Future<void> read();

  /// A value has arrived.
  void apply(Object? content);

  /// Whether the host carries the subscription has changed.
  void carried(bool on);
}

/// A resource an action reads or subscribes to through the host's
/// [ResourcePort] (04 §4.5): the runtime reads it and hands each value to
/// [onValue], which writes it at the action's `binding`. It shares the
/// server's subscription with every declaration of the same resource.
class HeldResource implements _Holder {
  HeldResource(this.port, this.address, this.onValue);

  final ResourcePort port;
  @override
  final ResourceAddress address;
  final void Function(Object? value) onValue;
  bool _closed = false;
  bool _open = false;

  /// The resource's content, read once; nothing is held.
  static Future<Object?> readOnce(ResourcePort port, ResourceAddress address) =>
      port.read(address);

  /// Subscribes, then reads the first value. A failure of either is thrown
  /// and nothing stays held.
  Future<void> open() async {
    final link = _PortLink.of(port)..enter(this);
    _open = true;
    try {
      await link.subscribe(this, address);
      final content = await port.read(address);
      apply(content);
    } catch (_) {
      close();
      rethrow;
    }
  }

  /// Ends it: nothing that arrives afterwards is handed on.
  void close() {
    if (_closed) return;
    _closed = true;
    if (_open) _PortLink.of(port).leave(this, address);
  }

  @override
  Future<void> read() async {
    try {
      final content = await port.read(address);
      apply(content);
    } catch (error) {
      ResourceSet._log
          .warning('resources: "${address.uri}" was not read again: $error');
    }
  }

  @override
  void apply(Object? content) {
    if (!_closed) onValue(content);
  }

  @override
  void carried(bool on) {}
}

/// One declared resource.
class _Entry implements _Holder {
  _Entry(this.set, this.name, this.declaration)
      : template = declaration['uri'] as String,
        wantsChanges = declaration['subscribe'] == true;

  final ResourceSet set;
  final String name;
  final Map<String, dynamic> declaration;

  /// `uri` as the document wrote it.
  final String template;
  final bool wantsChanges;

  String? uri;

  @override
  ResourceAddress? get address {
    final at = uri;
    return at == null ? null : set._address(at);
  }

  Object? value;
  String status = 'idle';
  bool subscribed = false;
  Map<String, Object?>? error;

  _PortLink? _link;

  /// Counts the URIs this entry has followed: an answer for an earlier one
  /// is not applied.
  int _turn = 0;
  bool _ended = false;

  /// Whether the read of this entry has been started.
  bool _started = false;

  /// What `status` reads as. A scope draws its first frame before its
  /// resources are read; a declaration with a URI to read is `loading` on
  /// that frame, not `idle`, which says there is none (03 §3.5.6).
  String get _shown => _started || _ended
      ? status
      : (_resolved() == null ? 'idle' : 'loading');

  Map<String, Object?> get fields => {
        'value': value,
        'status': _shown,
        'subscribed': subscribed,
        'error': error,
      };

  String? _resolved() {
    if (!template.contains('{{')) return template;
    try {
      final at = set._contextOf().resolve<dynamic>(template)?.toString();
      // A `uri` that resolves to nothing leaves nothing to read.
      return at == null || at.isEmpty ? null : at;
    } catch (_) {
      return null;
    }
  }

  void start() {
    _started = true;
    uri = _resolved();
    _begin();
  }

  /// Follows `uri` where what it resolves to has changed.
  void follow() {
    if (_ended) return;
    final now = _resolved();
    if (now == uri) return;
    _leave();
    uri = now;
    value = null;
    error = null;
    _begin();
    set._changed();
  }

  void _begin() {
    _turn++;
    final at = uri;
    if (at == null) {
      status = 'idle';
      return;
    }
    status = 'loading';
    final port = set._port;
    if (port == null) {
      _fail(_turn, const HostError.unsupported(
          'This host has no way to read a resource'));
      return;
    }
    final link = _link = _PortLink.of(port)..enter(this);
    set._changed();
    unawaited(_open(link, at, _turn));
  }

  Future<void> _open(_PortLink link, String at, int turn) async {
    // Subscribed before it is read, so no change falls between the two.
    if (wantsChanges) {
      try {
        final key = set._address(at);
        await link.subscribe(this, key);
        if (!_current(turn)) return;
        subscribed = link.carries(key);
      } catch (thrown) {
        if (!_current(turn)) return;
        subscribed = false;
        _report(thrown);
      }
      set._changed();
    }
    await read();
  }

  bool _current(int turn) => !_ended && turn == _turn;

  /// Reads the resource once and applies the answer.
  @override
  Future<void> read({bool rethrowFailure = false}) async {
    final at = uri;
    final turn = _turn;
    final port = set._port;
    if (at == null) return;
    if (port == null) {
      const missing =
          HostError.unsupported('This host has no way to read a resource');
      _fail(turn, missing);
      if (rethrowFailure) throw missing;
      return;
    }
    try {
      final content = await port.read(set._address(at));
      if (!_current(turn)) return;
      apply(content);
    } catch (thrown) {
      if (!_current(turn)) return;
      _fail(turn, thrown);
      if (rethrowFailure) rethrow;
    }
  }

  /// A value has arrived.
  @override
  void apply(Object? content) {
    if (_ended) return;
    value = content;
    status = 'ready';
    error = null;
    set._changed();
    set._run(declaration['onUpdate'], {'value': content, 'uri': uri});
  }

  /// The host lost, or carries again, the subscription of this resource.
  /// The value, `status` and `error` stay: only `subscribed` tells.
  @override
  void carried(bool on) {
    if (_ended || !wantsChanges || subscribed == on) return;
    subscribed = on;
    set._changed();
  }

  void _fail(int turn, Object thrown) {
    if (!_current(turn)) return;
    status = 'failed';
    _report(thrown);
    set._changed();
  }

  void _report(Object thrown) {
    final code = thrown is HostError ? thrown.code : HostErrorCodes.failed;
    final message = thrown is HostError ? thrown.message : thrown.toString();
    error = {'code': code, 'message': message};
    set._run(declaration['onError'],
        {'code': code, 'message': message, 'uri': uri});
  }

  void _leave() {
    final link = _link;
    final at = uri;
    _link = null;
    subscribed = false;
    if (link == null) return;
    link.leave(this, at == null ? null : set._address(at));
  }

  void end() {
    _ended = true;
    _leave();
  }
}

/// What the resource sets of a runtime share of one [ResourcePort]: a URI
/// several declarations subscribe to is subscribed once, and unsubscribed
/// when the last of them has let go.
class _PortLink {
  _PortLink._(this.port);

  static final Expando<_PortLink> _links = Expando<_PortLink>();
  static final MCPLogger _log = MCPLogger('ResourceSet');

  static _PortLink of(ResourcePort port) => _links[port] ??= _PortLink._(port);

  final ResourcePort port;
  final Set<_Holder> _mounted = {};
  final Map<ResourceAddress, Set<_Holder>> _subscribers = {};
  StreamSubscription<ResourceChange>? _changes;
  StreamSubscription<ResourceServer>? _restored;
  StreamSubscription<ResourceAddress>? _lost;

  /// The subscribed resources the host reported lost and has not carried
  /// again since.
  final Set<ResourceAddress> _lostKeys = {};

  void enter(_Holder entry) {
    _mounted.add(entry);
    _changes ??= port.changes.listen(_onChange);
    _restored ??= port.restored.listen(_onRestored);
    _lost ??= port.lost.listen(_onLost);
  }

  /// Whether the host carries the subscription of [key] as far as it has said.
  bool carries(ResourceAddress key) => !_lostKeys.contains(key);

  void _onLost(ResourceAddress key) {
    final holders = _subscribers[key];
    if (holders == null || !_lostKeys.add(key)) return;
    for (final entry in holders.toList()) {
      entry.carried(false);
    }
  }

  void _carriedAgain(ResourceAddress key) {
    if (!_lostKeys.remove(key)) return;
    for (final entry in (_subscribers[key] ?? const <_Holder>{}).toList()) {
      entry.carried(true);
    }
  }

  Future<void> subscribe(_Holder entry, ResourceAddress key) async {
    final holders = _subscribers.putIfAbsent(key, () => {});
    final first = holders.isEmpty;
    holders.add(entry);
    if (!first) return;
    try {
      await port.subscribe(key);
    } catch (_) {
      holders.remove(entry);
      if (holders.isEmpty) _subscribers.remove(key);
      rethrow;
    }
  }

  void leave(_Holder entry, ResourceAddress? key) {
    _mounted.remove(entry);
    if (key != null) {
      final holders = _subscribers[key];
      if (holders != null && holders.remove(entry) && holders.isEmpty) {
        _subscribers.remove(key);
        _lostKeys.remove(key);
        // The runtime has stopped applying already; whether the server
        // stops sending is the host's to carry out.
        unawaited(Future.sync(() => port.unsubscribe(key))
            .catchError((Object error) {
          _log.warning('resources: "${key.uri}" was not unsubscribed: $error');
        }));
      }
    }
    if (_mounted.isEmpty) {
      unawaited(_changes?.cancel());
      unawaited(_restored?.cancel());
      unawaited(_lost?.cancel());
      _changes = null;
      _restored = null;
      _lost = null;
    }
  }

  void _onChange(ResourceChange change) {
    final holders = _subscribers[change.address];
    if (holders == null) return;
    // A change that arrives proves the subscription is carried.
    _carriedAgain(change.address);
    for (final entry in holders.toList()) {
      if (change.hasContent) {
        entry.apply(change.content);
      } else {
        unawaited(entry.read());
      }
    }
  }

  /// The connection to [server] is back: each mounted declaration of that
  /// server is read again and its subscription renewed. What other servers
  /// carry was not interrupted.
  void _onRestored(ResourceServer server) {
    for (final key in _subscribers.keys.toList()) {
      if (key.server != server) continue;
      unawaited(Future.sync(() => port.subscribe(key))
          .then((_) => _carriedAgain(key))
          .catchError((Object error) {
        _log.warning('resources: "${key.uri}" was not subscribed again: $error');
      }));
    }
    for (final entry in _mounted.toList()) {
      if (entry.address?.server != server) continue;
      unawaited(entry.read());
    }
  }
}

/// The resource sets of one runtime. A runtime that ends lets go of all of
/// them at once, whatever is still drawn: a runtime that ended asks its host
/// for nothing afterwards (03 §3.5.6).
class ResourceSets {
  final Set<ResourceSet> _live = {};

  /// Lets go of every set.
  void endAll() {
    for (final set in _live.toList()) {
      set.dispose();
    }
  }
}
