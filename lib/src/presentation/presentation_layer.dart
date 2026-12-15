/// One layer of the presentation chain (spec 06 §6.11.5).
///
/// Screens stack in layers — the host, the application, every document it
/// embeds through `view`, every document those embed. Theme and language
/// resolve over that chain by one rule: a layer's own items first, what it
/// does not declare from the layer above, and a layer that enforces placed
/// before the layers below it (the higher of two enforcing layers wins).
///
/// This mixin holds the shape of the chain only — who is above whom and who
/// enforces — so the theme and the language read the same order and neither
/// keeps a rule of its own.
mixin PresentationLayer<T extends PresentationLayer<T>> {
  /// The layer directly above, or null at the top of the document tree.
  T? get layerParent;

  /// This document enforces its items for everything it embeds
  /// (`theme.enforce` / `i18n.enforce`).
  bool get enforcesBelow;

  /// The `view` that embeds this layer put its embedder first for this
  /// subtree (`view.theme` / `view.i18n` = `"inherit"`).
  bool get embedderFirst;

  List<T>? _order;
  List<T>? _enforcers;

  /// The layers above that enforce over this one, highest first.
  ///
  /// A layer enforces over everything below it when its document says so,
  /// and over one subtree when the view directly below it asked for it.
  List<T> get enforcingAbove => _enforcers ??= _computeEnforcers();

  List<T> _computeEnforcers() {
    final pairs = <(T, T)>[];
    var below = this as T;
    var above = layerParent;
    while (above != null) {
      pairs.add((above, below));
      below = above;
      above = above.layerParent;
    }
    return [
      for (final (layer, child) in pairs.reversed)
        if (layer.enforcesBelow || child.embedderFirst) layer,
    ];
  }

  /// The order this layer looks an item up in: the enforcing layers above,
  /// highest first; then itself; then the layers above, nearest first.
  ///
  /// Bounded by the embedding depth (§6.11.4), and cached — it changes only
  /// when a layer above changes, which [invalidateLayerOrder] reports.
  List<T> get resolutionOrder => _order ??= _computeOrder();

  List<T> _computeOrder() {
    final enforcers = enforcingAbove;
    final order = <T>[...enforcers, this as T];
    var above = layerParent;
    while (above != null) {
      if (!enforcers.contains(above)) order.add(above);
      above = above.layerParent;
    }
    return order;
  }

  /// The top layer of this document tree.
  T get layerRoot {
    var layer = this as T;
    while (true) {
      final parent = layer.layerParent;
      if (parent == null) return layer;
      layer = parent;
    }
  }

  /// Drops the cached order. Called when this layer or one above it changed
  /// what it enforces.
  void invalidateLayerOrder() {
    _order = null;
    _enforcers = null;
  }
}
