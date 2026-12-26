/// Font registration for `theme.fonts` (spec 05 §5.17).
///
/// A theme declares font files under a family name; text that names the
/// family draws with them. Flutter fonts are process-wide, so each declared
/// family is loaded under an engine family name that also carries its file
/// references: two documents declaring the same name with different files
/// never replace each other, and the same files load once.
library font_registry;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../assets/asset_ref.dart';
import '../assets/asset_resolver.dart';
import '../utils/mcp_logger.dart';

/// One variable-font axis tuning (`variableAxes` entry).
class FontAxis {
  const FontAxis({
    required this.tag,
    required this.min,
    required this.max,
    this.defaultValue,
  });

  final String tag;
  final double min;
  final double max;
  final double? defaultValue;

  static FontAxis? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final tag = raw['tag'];
    final min = raw['min'];
    final max = raw['max'];
    if (tag is! String || tag.length != 4 || min is! num || max is! num) {
      return null;
    }
    final def = raw['default'];
    return FontAxis(
      tag: tag,
      min: min.toDouble(),
      max: max.toDouble(),
      defaultValue: def is num ? def.toDouble() : null,
    );
  }

  /// The axis value for [weight]: `wght` follows the weight, every other
  /// axis takes its default (else its minimum).
  double valueFor(int weight) {
    final v = tag == 'wght' ? weight.toDouble() : (defaultValue ?? min);
    return v.clamp(min, max).toDouble();
  }
}

/// One `theme.fonts` entry.
class FontDeclaration {
  const FontDeclaration({
    this.files = const <AssetRef>[],
    this.axes = const <FontAxis>[],
    this.fallbacks = const <String>[],
  });

  /// The `weights` files, in declaration order.
  final List<AssetRef> files;
  final List<FontAxis> axes;
  final List<String> fallbacks;

  static FontDeclaration? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final files = <AssetRef>[];
    final weights = raw['weights'];
    if (weights is Map) {
      for (final value in weights.values) {
        final ref = AssetRef.parse(value);
        if (ref != null) files.add(ref);
      }
    }
    final axes = <FontAxis>[];
    final rawAxes = raw['variableAxes'];
    if (rawAxes is List) {
      for (final a in rawAxes) {
        final axis = FontAxis.fromJson(a);
        if (axis != null) axes.add(axis);
      }
    }
    final fallbacks = <String>[];
    final rawFallbacks = raw['fallbacks'];
    if (rawFallbacks is List) {
      for (final f in rawFallbacks) {
        if (f is String && f.isNotEmpty) fallbacks.add(f);
      }
    }
    return FontDeclaration(files: files, axes: axes, fallbacks: fallbacks);
  }

  /// The family name the engine knows this declaration by.
  ///
  /// A declaration without files names a font the host already ships, so it
  /// keeps its name. Otherwise the name carries the file references, which
  /// keeps two documents' same-named families apart.
  String engineFamily(String name) {
    if (files.isEmpty) return name;
    final key = files
        .map((f) => f.origin == null ? f.uri : '${f.uri}@${f.origin}')
        .join('|');
    return '$name#${_fnv1a(key)}';
  }

  /// FNV-1a over the UTF-16 code units, as 8 hex digits. Stable across runs,
  /// unlike `String.hashCode`, so an engine name never depends on the process.
  static String _fnv1a(String s) {
    var h = 0x811c9dc5;
    for (final unit in s.codeUnits) {
      h ^= unit;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }
}

/// A declared family resolved for drawing.
class ResolvedFont {
  const ResolvedFont({
    required this.engineFamily,
    required this.declaration,
  });

  final String engineFamily;
  final FontDeclaration declaration;
}

/// Loads declared font files into the engine, once per engine family.
class FontRegistry {
  FontRegistry._();

  static final FontRegistry instance = FontRegistry._();

  final MCPLogger _logger = MCPLogger('FontRegistry');
  final Map<String, Future<bool>> _loads = <String, Future<bool>>{};

  /// Reads `http(s)` font files. Replaceable so tests need no network.
  @visibleForTesting
  static Future<Uint8List?> Function(Uri uri) networkReader = _defaultNetwork;

  static Future<Uint8List?> _defaultNetwork(Uri uri) async {
    final response = await http.get(uri);
    if (response.statusCode != 200) return null;
    return response.bodyBytes;
  }

  /// Starts loading [font] unless it has started already. Completes with
  /// whether at least one file was loaded.
  Future<bool> ensureLoaded(ResolvedFont font, AssetResolver resolver) {
    if (font.declaration.files.isEmpty) return Future<bool>.value(true);
    return _loads[font.engineFamily] ??=
        _load(font.engineFamily, font.declaration, resolver);
  }

  /// Whether a load for [engineFamily] has been started.
  bool isRequested(String engineFamily) => _loads.containsKey(engineFamily);

  Future<bool> _load(
    String engineFamily,
    FontDeclaration declaration,
    AssetResolver resolver,
  ) async {
    final loader = FontLoader(engineFamily);
    var added = 0;
    for (final ref in declaration.files) {
      Uint8List? bytes;
      try {
        // A network font goes through the host's fetch part where there is
        // one; what the host refuses is not read directly.
        bytes = ref.form == AssetForm.network && resolver.fetch == null
            ? await networkReader(Uri.parse(ref.uri))
            : await resolver.bytesFor(ref);
      } catch (e) {
        bytes = null;
        _logger.warning('Font file "${ref.uri}" could not be read: $e');
      }
      if (bytes == null || bytes.isEmpty) {
        _logger.warning(
          'Font file "${ref.uri}" for "$engineFamily" is not available; '
          'text keeps its fallbacks.',
        );
        continue;
      }
      loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      added++;
    }
    if (added == 0) return false;
    try {
      await loader.load();
      return true;
    } catch (e) {
      _logger.warning('Font "$engineFamily" failed to load: $e');
      return false;
    }
  }

  /// Forgets every load. Tests only: the engine keeps fonts it has loaded.
  @visibleForTesting
  void reset() => _loads.clear();
}
