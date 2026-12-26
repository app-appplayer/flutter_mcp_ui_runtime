import 'dart:async';

import 'package:flutter/foundation.dart';

import '../theme/theme_manager.dart';

/// A widget of the host that shows a runtime's document: in full, or as a
/// dashboard.
abstract interface class HostSurface {
  /// The host's brightness, for a document that follows the system.
  ValueListenable<Brightness>? get hostBrightness;

  /// Gives the runtime what this widget's place in the host decides: its
  /// callbacks, and the theme around it.
  void handOver();

  /// Whether this widget draws the application in full, with its navigator.
  bool get drawsPages;

  /// Draws again: what this widget holds of the runtime has changed.
  void drawAgain();
}

/// The widgets showing one runtime, in the order they appeared.
///
/// A host may show one runtime twice at once — a dashboard beside the
/// application, an application opened again while its last screen slides
/// away. The runtime has one set of callbacks, one host theme and one
/// brightness: those of the widget that appeared last, and once that is gone,
/// of the one that stays.
///
/// The navigator of an application, with the pages in it, is one as well. It
/// moves whole to the widget that appeared last; the other lets go of it in
/// the same frame. A widget the host takes out of the tree lets go at once
/// ([letGo]), so that one built in its place in that frame — the host moved
/// the application — has the pages as they were.
class HostSurfaces {
  HostSurfaces({required this.themeManager, required this.isAlive});

  final ThemeManager Function() themeManager;

  /// Whether the runtime still runs.
  final bool Function() isAlive;

  final List<HostSurface> _shown = [];
  ValueListenable<Brightness>? _feed;

  /// Whether the brightness in force came from a widget.
  bool _isFed = false;
  bool _isLater = false;

  bool isFront(HostSurface surface) =>
      _shown.isNotEmpty && identical(_shown.last, surface);

  /// Whether the application's navigator is [surface]'s to draw.
  bool holdsPages(HostSurface surface) => identical(_holder, surface);

  HostSurface? _holder;

  /// [surface] is taken out of the tree, for good or to be put back.
  void letGo(HostSurface surface) {
    if (holdsPages(surface)) _holder = null;
  }

  /// Gives [surface] the pages where nobody holds them.
  bool claim(HostSurface surface) =>
      identical(_holder ??= surface, surface);

  void _passPages() {
    final next = _shown.where((it) => it.drawsPages).lastOrNull;
    if (identical(next, _holder)) return;
    final before = _holder;
    _holder = next;
    if (_shown.contains(before)) before!.drawAgain();
    next?.drawAgain();
  }

  void add(HostSurface surface) {
    _shown.add(surface);
    if (surface.drawsPages) claim(surface);
    surface.handOver();
    _follow();
  }

  /// The host rebuilt [surface] with a feed that may be another.
  void changed(HostSurface surface) => _follow();

  void remove(HostSurface surface) {
    final wasFront = isFront(surface);
    letGo(surface);
    _shown.remove(surface);
    final isFeedGone = !identical(_wanted, _feed);
    if (isFeedGone) {
      // The feed of a widget that is gone is not listened to any more; the
      // brightness it gave stands until the one that stays is heard.
      _feed?.removeListener(_heard);
      _feed = null;
    }
    if (wasFront || isFeedGone || _holder == null) {
      _later(handOver: wasFront);
    }
  }

  ValueListenable<Brightness>? get _wanted {
    for (final surface in _shown.reversed) {
      if (surface.hostBrightness case final feed?) return feed;
    }
    return null;
  }

  /// Another widget that shows the runtime cannot be asked to draw while the
  /// tree is being built or taken down.
  void _follow() => _shown.length > 1 ? _later() : _listen();

  bool _handOver = false;

  void _later({bool handOver = false}) {
    _handOver |= handOver;
    if (_isLater) return;
    _isLater = true;
    scheduleMicrotask(() {
      _isLater = false;
      final hands = _handOver;
      _handOver = false;
      if (!isAlive()) return;
      if (hands && _shown.isNotEmpty) _shown.last.handOver();
      _passPages();
      _listen();
    });
  }

  void _listen() {
    final wanted = _wanted;
    if (!identical(wanted, _feed)) {
      _feed?.removeListener(_heard);
      _feed = wanted?..addListener(_heard);
    }
    if (wanted != null) {
      _isFed = true;
      _heard();
    } else if (_isFed) {
      _isFed = false;
      themeManager().setHostBrightness(null);
    }
  }

  void _heard() => themeManager().setHostBrightness(_feed!.value);
}
