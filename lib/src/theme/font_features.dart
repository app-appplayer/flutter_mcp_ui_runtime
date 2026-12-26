import 'dart:ui';

/// OpenType features by tag (spec 05 §5.4.2 `fontFeatureSettings`): `smcp`
/// turns one on, `zero=1` gives it a value. Null where none is named.
List<FontFeature>? fontFeaturesOf(Object? tags) {
  if (tags is! List) return null;
  final features = <FontFeature>[];
  for (final entry in tags) {
    if (entry is! String) continue;
    final [tag, ...rest] = entry.split('=');
    // A tag is four characters; anything else is refused by the engine.
    if (tag.length != 4) continue;
    final value = rest.isEmpty ? 1 : int.tryParse(rest.first) ?? 1;
    if (value >= 0) features.add(FontFeature(tag, value));
  }
  return features.isEmpty ? null : features;
}
