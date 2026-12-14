import 'package:flutter/widgets.dart';

/// Device form factor class per Material 3 window-size taxonomy.
///
/// Derived from the logical window width; hosts may override it with a
/// [FormFactorScope] to honour per-app / global view-mode pins or to
/// flag off-axis embedded chrome (industrial HMI, vehicle IVI).
enum FormFactor {
  /// `< 600` logical px. Phones, split panes, small popouts.
  compact,

  /// `600 – 839` logical px. Tablet portrait, foldables.
  medium,

  /// `840 – 1199` logical px. Desktop, tablet landscape.
  expanded,

  /// `1200 – 1599` logical px. Large monitors.
  large,

  /// `≥ 1600` logical px. Extra-large monitors, TVs, dashboard walls.
  extraLarge,

  /// Off-axis embedded chrome (industrial HMI, vehicle IVI). Not picked
  /// up from window width — hosts inject this via [FormFactorScope].
  embedded;

  /// Upper bound (exclusive) for each class in logical pixels.
  static const double compactMax = 600;
  static const double mediumMax = 840;
  static const double expandedMax = 1200;
  static const double largeMax = 1600;

  /// Classify a logical-pixel window width into one of the five
  /// width-based classes. [FormFactor.embedded] is never returned —
  /// hosts tag that explicitly.
  ///
  /// [boundaries] are the document's `theme.breakpoints` (§14.1.2): the
  /// width each class starts at, keyed by class name. A boundary not given,
  /// or not a number, keeps its default.
  static FormFactor fromWidth(double width,
      [Map<String, dynamic>? boundaries]) {
    double at(String name, double fallback) {
      final v = boundaries?[name];
      return v is num ? v.toDouble() : fallback;
    }

    if (width < at('medium', compactMax)) return FormFactor.compact;
    if (width < at('expanded', mediumMax)) return FormFactor.medium;
    if (width < at('large', expandedMax)) return FormFactor.expanded;
    if (width < at('extraLarge', largeMax)) return FormFactor.large;
    return FormFactor.extraLarge;
  }

  /// [child] under the scope §14.1.3 picks at this point of the tree: [pin]
  /// when given, else a scope already above [context] (kept as it is), else
  /// the width of [context] classified by [boundaries].
  static Widget scope(BuildContext context, Widget child,
      {FormFactor? pin, Map<String, dynamic>? boundaries}) {
    if (pin != null) return FormFactorScope(formFactor: pin, child: child);
    if (FormFactorScope.maybeOf(context) != null) return child;
    final width = MediaQuery.sizeOf(context).width;
    return FormFactorScope(
        formFactor: fromWidth(width, boundaries), child: child);
  }

  /// The class a document's `responsive` block pins (§14.1.3), or null when
  /// it says `auto`, names no known class, or is absent.
  static FormFactor? pinOf(Object? responsive) {
    if (responsive is! Map) return null;
    final name = responsive['formFactor'];
    for (final f in FormFactor.values) {
      if (f.name == name) return f;
    }
    return null;
  }

  /// Resolve the effective form factor for [context]. Honours any
  /// [FormFactorScope] above the widget; otherwise falls back to
  /// `MediaQuery.sizeOf(context).width`.
  static FormFactor of(BuildContext context) {
    final scope = FormFactorScope.maybeOf(context);
    if (scope != null) return scope.formFactor;
    final width = MediaQuery.sizeOf(context).width;
    return fromWidth(width);
  }

  /// True when the form factor is one of the compact / medium classes —
  /// the standard threshold at which single-column layouts apply.
  bool get isCompactOrMedium =>
      this == FormFactor.compact || this == FormFactor.medium;

  /// True when the form factor is one of the expanded / large / extra-
  /// large classes — the threshold at which multi-column / rail-based
  /// layouts apply.
  bool get isExpandedOrLarger =>
      this == FormFactor.expanded ||
      this == FormFactor.large ||
      this == FormFactor.extraLarge;
}

/// InheritedWidget that pins a [FormFactor] for a subtree.
///
/// Hosts wrap the widget tree in a [FormFactorScope] when the user has
/// set a per-app or global view-mode pin, which forces the pinned class
/// regardless of the physical window width. Derivative players may also
/// inject a scope to flag [FormFactor.embedded].
class FormFactorScope extends InheritedWidget {
  const FormFactorScope({
    super.key,
    required this.formFactor,
    required super.child,
  });

  final FormFactor formFactor;

  static FormFactorScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FormFactorScope>();

  @override
  bool updateShouldNotify(FormFactorScope old) => formFactor != old.formFactor;
}
