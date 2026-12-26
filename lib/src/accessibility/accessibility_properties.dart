import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../renderer/render_context.dart';
import '../widgets/widget_factory.dart' show readBool, readNumber, readString;
import 'hidden_semantics.dart';

/// What a widget declares to assistive technology and the keyboard: the
/// `accessibility` object, the `semanticLabel` shorthand and the older
/// names of 17 §17.3.2 (MCP UI DSL 13 §13.1, §13.2, §13.9). The object wins
/// over any of them.
class AccessibilityProperties {
  AccessibilityProperties.of(
    Map<String, dynamic> properties,
    RenderContext context,
  ) : this._(properties, context, _objectOf(properties, context));

  AccessibilityProperties._(
    Map<String, dynamic> properties,
    RenderContext context,
    Map<Object?, Object?> object,
  )   : label = _firstString(context, [
          object['label'],
          for (final name in _labelNames) properties[name],
        ]),
        hint = _firstString(context, [
          object['hint'],
          properties['ariaHint'],
          properties['aria-hint'],
          properties['ariaDescription'],
          properties['aria-description'],
        ]),
        role = _firstString(context, [
          object['role'],
          properties['ariaRole'],
          properties['aria-role'],
          properties['role'],
        ]),
        live = _firstString(context, [
          object['live'],
          properties['ariaLive'],
          properties['aria-live'],
        ]),
        excluded = readBool(
            object['excludeFromSemantics'] ??
                properties['ariaHidden'] ??
                properties['aria-hidden'],
            context),
        atomic = readBool(object['atomic'], context) ?? false,
        isHeader = readBool(object['isHeader'], context) ?? false,
        focusable = readBool(object['focusable'], context),
        focusOrder = readNumber(object['focusOrder'], context),
        traversal = readString(object['focusTraversalOrder'], context),
        focusTrap = readBool(object['focusTrap'], context) ?? false,
        initialFocus = context.resolve<Object?>(object['initialFocus']),
        restoreFocus = readBool(object['restoreFocus'], context);

  static const List<String> _labelNames = [
    'semanticLabel',
    'ariaLabel',
    'aria-label',
  ];

  final String? label;
  final String? hint;
  final String? role;
  final String? live;

  /// Null where the widget says nothing: it is as what stands around it.
  final bool? excluded;
  final bool atomic;
  final bool isHeader;
  final bool? focusable;
  final double? focusOrder;
  final String? traversal;
  final bool focusTrap;

  /// True for this widget, or the `testId` of the widget to focus.
  final Object? initialFocus;
  final bool? restoreFocus;

  static Map<Object?, Object?> _objectOf(
      Map<String, dynamic> properties, RenderContext context) {
    final raw = context.resolve<Object?>(properties['accessibility']);
    return raw is Map ? raw : const {};
  }

  static String? _firstString(RenderContext context, List<Object?> raws) {
    for (final raw in raws) {
      if (raw == null) continue;
      final value = readString(raw, context);
      if (value != null) return value;
    }
    return null;
  }

  /// [properties] with no label, for a widget that gives the label to a
  /// control of its own.
  static Map<String, dynamic> withoutLabel(Map<String, dynamic> properties) {
    final object = properties['accessibility'];
    return {
      for (final entry in properties.entries)
        if (!_labelNames.contains(entry.key) && entry.key != 'accessibility')
          entry.key: entry.value,
      if (object is Map)
        'accessibility': {
          for (final entry in object.entries)
            if (entry.key != 'label') entry.key: entry.value,
        },
    };
  }

  /// The roles the platform tree carries as they are. The others either have
  /// a flag of their own in [apply], or no counterpart in Flutter.
  static const Map<String, SemanticsRole> _roles = {
    'dialog': SemanticsRole.dialog,
    'alertdialog': SemanticsRole.alertDialog,
    'tabpanel': SemanticsRole.tabPanel,
    'list': SemanticsRole.list,
    'form': SemanticsRole.form,
    'alert': SemanticsRole.alert,
    'status': SemanticsRole.status,
  };

  bool get _isLive => live == 'polite' || live == 'assertive';

  SemanticsRole? get _platformRole {
    final role = this.role;
    // A landmark is announced by its name; without one, two of a kind on a
    // screen cannot be told apart and Flutter refuses them.
    if (role == 'navigation' && label != null) return SemanticsRole.navigation;
    if (role == 'region' && label != null) return SemanticsRole.region;
    // An alert and a status are live regions already.
    if (_isLive && (role == 'alert' || role == 'status')) return null;
    return _roles[role];
  }

  bool get _speaks =>
      label != null || hint != null || role != null || live != null || isHeader;

  bool get _movesFocus =>
      focusable != null ||
      focusOrder != null ||
      traversal != null ||
      focusTrap ||
      restoreFocus == true ||
      (initialFocus != null && initialFocus != false);

  /// [child] as these properties present it.
  Widget apply(Widget child) {
    var result = child;
    if (_movesFocus) result = _FocusHost(properties: this, child: result);
    final order = focusOrder;
    if (order != null) {
      result = FocusTraversalOrder(
          order: NumericFocusOrder(order), child: result);
    }
    if (excluded == true) return HiddenSemantics(child: result);
    if (_speaks) result = _spoken(result);
    return excluded == false ? ShownSemantics(child: result) : result;
  }

  Widget _spoken(Widget child) {
    var result = child;
    final role = _platformRole;
    // An atomic region is read whole whichever part of it changed.
    if (atomic && _isLive) result = MergeSemantics(child: result);
    return Semantics(
      // A role belongs to a node of its own, around what it contains.
      container: role != null,
      explicitChildNodes: role != null,
      role: role,
      label: label,
      hint: hint,
      liveRegion: live == null ? null : _isLive,
      button: this.role == 'button' ? true : null,
      link: this.role == 'link' ? true : null,
      header: isHeader || this.role == 'heading' ? true : null,
      textField: this.role == 'textbox' ? true : null,
      image: this.role == 'img' ? true : null,
      slider: this.role == 'slider' ? true : null,
      child: result,
    );
  }

  /// The role §13.3.1 gives [type] where Flutter's own widget carries none.
  static Widget withDefaultRole(
      String type, Map<String, dynamic> properties, Widget widget) {
    final role = switch (type) {
      'list' => SemanticsRole.list,
      'form' => SemanticsRole.form,
      _ => null,
    };
    final object = properties['accessibility'];
    final declared = (object is Map ? object['role'] : null) ??
        properties['role'] ??
        properties['ariaRole'] ??
        properties['aria-role'];
    if (role == null || declared != null) return widget;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      role: role,
      child: widget,
    );
  }
}

/// Holds the focus rules of one widget (13 §13.4).
class _FocusHost extends StatefulWidget {
  const _FocusHost({required this.properties, required this.child});

  final AccessibilityProperties properties;
  final Widget child;

  @override
  State<_FocusHost> createState() => _FocusHostState();
}

class _FocusHostState extends State<_FocusHost> {
  /// Tab goes round inside it.
  FocusScopeNode? _trap;

  /// Takes the focus where nothing inside the widget can.
  FocusNode? _own;

  /// Where the focus was when this came on screen.
  FocusNode? _before;

  AccessibilityProperties get _declared => widget.properties;

  @override
  void initState() {
    super.initState();
    _before = FocusManager.instance.primaryFocus;
    if (_declared.focusTrap) {
      _trap = FocusScopeNode(
        debugLabel: 'accessibility.focusTrap',
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      );
    }
    if (_declared.focusable == true) {
      _own = FocusNode(debugLabel: 'accessibility.focusable');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  void _start() {
    final own = _own;
    if (own != null && own.descendants.any((node) => node.canRequestFocus)) {
      // The control inside is the stop; a second one around it is not.
      own.skipTraversal = true;
    }
    final initial = _declared.initialFocus;
    if (initial == true) {
      _firstIn(context)?.requestFocus();
    } else if (initial is String) {
      _named(initial)?.requestFocus();
    } else if (_trap != null) {
      _trap!.requestFocus();
    }
  }

  /// The first node below [from] that takes the focus.
  static FocusNode? _firstIn(BuildContext from) {
    for (final node in FocusManager.instance.rootScope.descendants) {
      final at = node.context;
      if (at == null ||
          node is FocusScopeNode ||
          !node.canRequestFocus ||
          node.skipTraversal) {
        continue;
      }
      var inside = identical(at, from);
      at.visitAncestorElements((ancestor) {
        inside = inside || identical(ancestor, from);
        return !inside;
      });
      if (inside) return node;
    }
    return null;
  }

  /// The widget whose `testId` is [id]: below this one, or on the screen.
  FocusNode? _named(String id) {
    Element? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget.key == ValueKey<String>(id)) {
        found = element;
        return;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    if (found == null) {
      final route = ModalRoute.of(context)?.subtreeContext;
      route?.visitChildElements(visit);
    }
    final target = found;
    return target == null ? null : _firstIn(target);
  }

  @override
  void dispose() {
    final before = _before;
    if ((_declared.restoreFocus ?? _declared.focusTrap) &&
        before != null &&
        before.context?.mounted == true &&
        before.canRequestFocus) {
      before.requestFocus();
    }
    _own?.dispose();
    _trap?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var result = widget.child;
    if (_declared.focusable == false) {
      result = ExcludeFocus(child: result);
    } else if (_own != null) {
      result = Focus(focusNode: _own, child: result);
    }
    final policy = switch (_declared.traversal) {
      'default' => OrderedTraversalPolicy(secondary: WidgetOrderTraversalPolicy()),
      'numeric' || 'spatial' => OrderedTraversalPolicy(),
      _ => null,
    };
    if (policy != null) {
      result = FocusTraversalGroup(policy: policy, child: result);
    }
    final trap = _trap;
    if (trap != null) result = FocusScope(node: trap, child: result);
    return result;
  }
}
