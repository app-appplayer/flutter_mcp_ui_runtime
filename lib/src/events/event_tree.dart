import 'dart:async';

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;

import '../actions/action_result.dart';
import '../renderer/render_context.dart';
import '../utils/mcp_logger.dart';
import 'event_system.dart';

/// Event names, and the property a widget writes a handler for one in.
abstract final class EventNames {
  static const String tap = 'tap';

  /// The events of a pointer. A widget around the one they land on runs its
  /// own handler of the same name (14 §14.6); every other event reports a
  /// value of the widget that emits it.
  static const Set<String> pointer = {tap, 'doubleTap', 'longPress'};

  /// The older names of 17 §17.3.3.
  static const Map<String, String> _older = {
    'click': tap,
    'pressed': tap,
    'doubleClick': 'doubleTap',
    'changed': 'change',
    'valueChange': 'change',
  };

  /// The event [key] stands for: `onTap`, `click` and `tap` are one.
  static String of(String key) {
    var name = key.contains('-')
        ? key.replaceAllMapped(
            RegExp(r'-(\w)'), (match) => match[1]!.toUpperCase())
        : key;
    if (RegExp(r'^on[A-Z]').hasMatch(name)) {
      name = name[2].toLowerCase() + name.substring(3);
    }
    return _older[name] ?? name;
  }
}

/// One widget of a drawn document, as events see it: what it declares, what
/// it stands in, and the context its handlers run in.
class EventNode {
  EventNode._(this.parent, this.definition, this._ownTap);

  /// The node of [definition], drawn in [context].
  /// [ownTap] says that the widget reads `onTap` itself.
  factory EventNode.under(
      RenderContext context, Map<String, dynamic> definition,
      {bool ownTap = true}) {
    final node = EventNode._(context.eventNode, definition, ownTap);
    node.context = context.withEventNode(node);
    return node;
  }

  final EventNode? parent;
  final bool _ownTap;
  final Map<String, dynamic> definition;
  late final RenderContext context;

  /// What the widget declares as [name], also in the older `properties` form.
  Object? property(String name) {
    final own = definition[name];
    if (own != null) return own;
    final properties = definition['properties'];
    return properties is Map ? properties[name] : null;
  }

  Iterable<EventNode> get ancestors sync* {
    for (var node = parent; node != null; node = node.parent) {
      yield node;
    }
  }

  /// The key and value of the handler written on the widget for [event].
  (String, Object?)? handlerOf(String event) {
    final properties = definition['properties'];
    for (final source in [definition, if (properties is Map) properties]) {
      for (final MapEntry(:key, :value) in source.entries) {
        if (key is! String || value is! Map && value is! List) continue;
        if (_isHandlerKey(key) && EventNames.of(key) == event) {
          return (key, value);
        }
      }
    }
    return null;
  }

  /// The names without `on` that 17 §17.3.3 lists for these events.
  static const Set<String> _bareHandlers = {
    'click', 'double-click', 'long-press', 'longPress', 'change', //
  };

  static bool _isHandlerKey(String key) =>
      _bareHandlers.contains(key) || RegExp(r'^on[A-Z]').hasMatch(key);

  /// The event [raw] is this widget's handler for.
  String? eventOf(Object? raw) {
    final properties = definition['properties'];
    for (final source in [definition, if (properties is Map) properties]) {
      for (final MapEntry(:key, :value) in source.entries) {
        if (identical(value, raw) && key is String && _isHandlerKey(key)) {
          return EventNames.of(key);
        }
      }
    }
    return null;
  }

  /// Whether [raw] is the `{delegate, action}` form (14 §14.7.1).
  static bool isSelectorForm(Object? raw) =>
      raw is Map && raw['type'] == null && raw['delegate'] != null;

  /// Whether the handlers of the widget are for its descendants.
  late final bool delegates = switch (property('delegate')) {
    final bool value => value,
    final String selector => selector.isNotEmpty,
    _ => false,
  };

  bool get _delegatesTap {
    final handler = handlerOf(EventNames.tap);
    return handler != null && (delegates || isSelectorForm(handler.$2));
  }

  /// Whether taps on descendants without a handler are events for it.
  late final bool gathersTaps = _delegatesTap ||
      switch (property('on')) {
        final Map<dynamic, dynamic> on =>
          on.keys.any((key) => EventNames.of('$key') == EventNames.tap),
        _ => false,
      };

  /// Whether it stands in, or is, a widget that [gathersTaps].
  late final bool inTapZone = gathersTaps || (parent?.inTapZone ?? false);

  /// What the widget itself is built from. A delegated tap handler is not for
  /// taps on the widget, so the widget has none; the `onTap` of a widget that
  /// does not read one is the common `click` (17 §17.3.3).
  Map<String, dynamic> get built {
    if (!_delegatesTap) {
      final onTap = _ownTap ? null : property('onTap') ?? property('onPressed');
      return onTap == null ? definition : {...definition, 'click': onTap};
    }
    final key = handlerOf(EventNames.tap)!.$1;
    final properties = definition['properties'];
    return {
      ...definition,
      if (properties is Map) 'properties': {...properties}..remove(key),
    }..remove(key);
  }

  /// Whether a tap here is offered to a delegating widget as an activation:
  /// a widget with no handler of its own that a selector names, or a direct
  /// child where there is no selector.
  bool get offersDelegatedTap {
    if (gathersTaps || handlerOf(EventNames.tap) != null) return false;
    for (final node in ancestors) {
      final handler = node.handlerOf(EventNames.tap);
      if (handler == null || !node._delegatesTap) continue;
      final selector = _selectorOf(node, handler.$2);
      return selector == null
          ? identical(node, parent)
          : EventSelector.parse(selector).matches(this);
    }
    return false;
  }

  static String? _selectorOf(EventNode node, Object? raw) {
    final written =
        isSelectorForm(raw) ? (raw! as Map)['delegate'] : node.property('delegate');
    return written is String ? written : null;
  }

  bool get isEnabled {
    final enabled = property('enabled');
    if (enabled != null && context.resolve<dynamic>(enabled) == false) {
      return false;
    }
    final disabled = property('disabled');
    return disabled == null || context.resolve<dynamic>(disabled) != true;
  }

  /// `event.target` and `event.currentTarget` (14 §14.10).
  late final Map<String, dynamic> description = {
    'type': definition['type'],
    'id': context.resolve<dynamic>(property('id')),
    ...data,
  };

  /// The `data-*` properties.
  late final Map<String, dynamic> data = {
    for (final source in [definition['properties'], definition])
      if (source is Map)
        for (final MapEntry(:key, :value) in source.entries)
          if (key is String && key.startsWith('data-'))
            key: context.resolve<dynamic>(value),
  };
}

/// A delegation selector (14 §14.7.1).
class EventSelector {
  const EventSelector._(this._parts);

  factory EventSelector.parse(String text) {
    final parts = <_Compound>[];
    for (final one in text.split(',')) {
      final match = _shape.firstMatch(one.trim());
      if (match == null || match[0]!.isEmpty) continue;
      parts.add((
        type: match[1],
        id: match[2],
        data: [
          for (final part in _attribute.allMatches(match[3] ?? ''))
            (part[1]!, part[2]),
        ],
      ));
    }
    return EventSelector._(parts);
  }

  static final RegExp _shape = RegExp(
      r'''^([A-Za-z]\w*)?(?:#([\w-]+))?((?:\[data-[\w-]+(?:=["']?[^\]"']*["']?)?\])*)$''');
  static final RegExp _attribute =
      RegExp(r'''\[(data-[\w-]+)(?:=["']?([^\]"']*)["']?)?\]''');

  final List<_Compound> _parts;

  bool matches(EventNode node) => _parts.any((part) =>
      (part.type == null || part.type == node.definition['type']) &&
      (part.id == null || part.id == '${node.description['id']}') &&
      part.data.every((attribute) {
        final (name, value) = attribute;
        return node.data.containsKey(name) &&
            (value == null || value == '${node.data[name]}');
      }));
}

typedef _Compound = ({String? type, String? id, List<(String, String?)> data});

/// Whose handler an action is, noted where a widget reads its slot.
class EventHandlerMark {
  const EventHandlerMark(this.node, this.event);

  static final Expando<EventHandlerMark> _marks = Expando();

  /// Notes that [action] was read from [raw], a slot of the widget that
  /// [context] draws.
  static void note(Object action, Object? raw, RenderContext context) {
    final node = context.eventNode;
    final event = node?.eventOf(raw);
    if (event != null) _marks[action] = EventHandlerMark(node!, event);
  }

  static EventHandlerMark? of(Object action, RenderContext context) {
    final noted = _marks[action];
    if (noted != null) return noted;
    final node = context.eventNode;
    final event = node?.eventOf(action);
    return event == null ? null : EventHandlerMark(node!, event);
  }

  final EventNode node;
  final String event;
}

class _Handler {
  const _Handler(this.action,
      {required this.written, this.when, this.delegated = false,
      this.subscribed = false, this.selector});

  /// The action, or list of actions.
  final Object? action;

  /// What carries `phase` and `propagation`.
  final Map<dynamic, dynamic> written;
  final Object? when;
  final bool delegated;
  final bool subscribed;
  final String? selector;

  bool get captures => written['phase'] == 'capture';
}

/// Passes events through a document (14 §14.6 – §14.8).
class EventDispatcher {
  EventDispatcher(this._run);

  final MCPLogger _logger = MCPLogger('EventDispatcher');
  final Stopwatch _since = Stopwatch()..start();

  /// Runs an action, without passing on an event for it.
  final Future<ActionResult> Function(
      Map<String, dynamic> action, RenderContext context) _run;

  /// The mounted widgets and pages with an `on`.
  final Set<EventNode> _subscribers = {};

  void subscribe(EventNode node) => _subscribers.add(node);
  void unsubscribe(EventNode node) => _subscribers.remove(node);

  /// Runs [own], the handler [mark] names, and the handlers around it.
  Future<ActionResult> dispatch(EventHandlerMark mark,
      Map<String, dynamic> own, RenderContext context) {
    Future<ActionResult>? result;
    _pass(mark.event, mark.node, context, null, (context) {
      result = _run(own, context);
      return own;
    });
    return result ?? Future.value(ActionResult.success());
  }

  /// A tap on [target], which has no handler of its own.
  void tapped(EventNode target) =>
      _pass(EventNames.tap, target, target.context, null, null);

  /// Emits the custom event [name] from the widget [context] draws.
  void emit(String name, Object? data, RenderContext context,
      {required bool bubble}) {
    final event = EventNames.of(name);
    final target = context.eventNode;
    final extra = <String, dynamic>{'type': name, 'data': data};
    final taken = target != null &&
        _pass(event, target, context, extra, null, bubble: bubble, fresh: true);
    if (bubble && !taken) {
      _broadcast(event, extra, target,
          (node) => identical(node.context.stateManager.application,
              context.stateManager.application));
    }
  }

  /// Tells the widget [context] draws, and the ones around it, of an event
  /// that is its own; true when one of them took it.
  bool emitOwn(
      String event, Map<String, dynamic> extra, RenderContext context) {
    final target = context.eventNode;
    return target != null &&
        _pass(event, target, context, extra, null, fresh: true);
  }

  /// An event of the runtime itself, for the subscribers of every document.
  void announce(String name, Object? data) => _broadcast(
      EventNames.of(name), {'type': name, 'data': data}, null, (_) => true);

  void _broadcast(String event, Map<String, dynamic> extra, EventNode? target,
      bool Function(EventNode node) hears) {
    for (final node in _subscribers.where(hears).toList()) {
      final payload = _payload(event, target, extra);
      for (final handler in _handlersOf(node, event)) {
        if (!handler.subscribed) continue;
        _start(handler, node, payload, EventPhase.bubble);
      }
    }
  }

  /// True when a handler took the event or stopped it.
  bool _pass(
    String event,
    EventNode target,
    RenderContext context,
    Map<String, dynamic>? extra,
    Map<String, dynamic>? Function(RenderContext context)? own, {
    bool bubble = true,
    bool fresh = false,
  }) {
    final carried = fresh ? null : context.localVariables['event'];
    final payload = _payload(event, target, {
      if (carried is Map) ...carried.cast<String, dynamic>(),
      ...?extra,
    });
    final around = bubble ? target.ancestors.toList() : const <EventNode>[];
    var taken = false;

    // Null while the event goes on; what stopped it, once something has.
    String? visit(EventNode node, EventPhase phase, {bool ownRan = false}) {
      String? stopped;
      for (final handler in _handlersOf(node, event)) {
        if (!_hears(handler, node, target, event, phase, custom: fresh)) {
          continue;
        }
        if (!_start(handler, node, payload, phase)) continue;
        taken = true;
        final propagation = handler.written['propagation'];
        if (propagation == 'stopImmediate') return 'stopImmediate';
        if (propagation == 'stop') stopped = 'stop';
      }
      return stopped;
    }

    for (final node in around.reversed) {
      if (visit(node, EventPhase.capture) != null) return true;
    }

    String? stopped;
    if (own != null) {
      final written = own(_ownContext(context, carried, payload, target));
      stopped = _propagationOf(written);
    }
    if (stopped == 'stopImmediate') return true;
    stopped = visit(target, EventPhase.target) ?? stopped;
    if (stopped != null) return true;

    for (final node in around) {
      if (visit(node, EventPhase.bubble) != null) return true;
    }
    return taken;
  }

  /// The context the target's own handler runs in.
  RenderContext _ownContext(RenderContext context, Object? carried,
      Map<String, dynamic> payload, EventNode target) {
    // A list may hand its items out under the name `event`.
    if (carried != null && carried is! Map) return context;
    return context.createChildContext(variables: {
      'event': _at(payload, target, EventPhase.target),
    });
  }

  bool _hears(_Handler handler, EventNode node, EventNode target, String event,
      EventPhase phase, {required bool custom}) {
    if (phase == EventPhase.target) return handler.subscribed;
    if (handler.captures != (phase == EventPhase.capture)) return false;
    if (handler.subscribed) return node.isEnabled;
    if (custom && !handler.delegated) return false;
    if (handler.delegated) {
      final selector = handler.selector;
      if (selector != null) {
        final wanted = EventSelector.parse(selector);
        final between = [
          target,
          ...target.ancestors.takeWhile((other) => !identical(other, node)),
        ];
        if (!between.any(wanted.matches)) return false;
      }
      return node.isEnabled;
    }
    return EventNames.pointer.contains(event) &&
        (handler.captures ||
            DslRule.tapPropagates
                .holds(node.context.documentScope.dslVersion)) &&
        node.isEnabled;
  }

  /// Starts [handler] of [node]; false when its `when` leaves the event out.
  bool _start(_Handler handler, EventNode node, Map<String, dynamic> payload,
      EventPhase phase) {
    final context = node.context
        .createChildContext(variables: {'event': _at(payload, node, phase)});
    final when = handler.when;
    if (when != null && !_isTruthy(context.resolve<dynamic>(when))) {
      return false;
    }
    final action = handler.action;
    final Map<String, dynamic> run;
    if (action is Map) {
      run = action.cast<String, dynamic>();
    } else if (action is List) {
      run = {'type': 'sequence', 'actions': action};
    } else {
      return false;
    }
    // The next handler does not wait for it. What an action fails with
    // reaches `onError` and the host; only a malformed one throws.
    unawaited(_run(run, context).then<void>((_) {}, onError: (Object e) {
      _logger.error('A handler of ${node.definition['type']} failed: $e');
    }));
    return true;
  }

  static Iterable<_Handler> _handlersOf(EventNode node, String event) sync* {
    final written = node.handlerOf(event)?.$2;
    if (EventNode.isSelectorForm(written)) {
      final form = written! as Map;
      yield _Handler(form['action'],
          written: _carrier(form, form['action']),
          when: form['when'],
          delegated: true,
          selector: EventNode._selectorOf(node, form));
    } else if (written != null) {
      yield _Handler(written,
          written: _carrier(written, written),
          delegated: node.delegates,
          selector: node.delegates ? EventNode._selectorOf(node, null) : null);
    }
    final on = node.property('on');
    if (on is! Map) return;
    for (final MapEntry(:key, :value) in on.entries) {
      if (EventNames.of('$key') != event) continue;
      final form = value is Map && value['type'] == null ? value : null;
      final action = form == null ? value : form['action'];
      yield _Handler(action,
          written: _carrier(form ?? value, action),
          when: form?['when'],
          subscribed: true);
    }
  }

  /// What of a handler carries `phase` and `propagation`: the form around the
  /// action, or the action.
  static Map<dynamic, dynamic> _carrier(Object? form, Object? action) => {
        if (action is List && action.isNotEmpty && action.last is Map)
          'propagation': (action.last as Map)['propagation'],
        if (action is Map) ...{
          'phase': action['phase'],
          'propagation': action['propagation'],
        },
        if (form is Map && !identical(form, action))
          for (final key in ['phase', 'propagation'])
            if (form[key] != null) key: form[key],
      };

  /// The `propagation` of the target's own action: that of a list is its last
  /// action's.
  static String? _propagationOf(Map<String, dynamic>? action) {
    final written = _carrier(null, action)['propagation'] ??
        (action?['type'] == 'sequence'
            ? _carrier(null, action!['actions'])['propagation']
            : null);
    return written == 'stop' || written == 'stopImmediate'
        ? written as String
        : null;
  }

  Map<String, dynamic> _payload(
          String event, EventNode? target, Map<String, dynamic> carried) =>
      {
        'type': event,
        if (target != null) 'target': target.description,
        'data': carried['value'],
        'timestamp': _since.elapsedMilliseconds,
        ...carried,
      };

  static Map<String, dynamic> _at(
          Map<String, dynamic> payload, EventNode node, EventPhase phase) =>
      {
        ...payload,
        'currentTarget': node.description,
        'phase': phase.name,
      };

  static bool _isTruthy(Object? value) => switch (value) {
        null => false,
        final bool value => value,
        final num value => value != 0,
        final String value => value.isNotEmpty,
        final Iterable<dynamic> value => value.isNotEmpty,
        final Map<dynamic, dynamic> value => value.isNotEmpty,
        _ => true,
      };
}
