import 'animation_track.dart' show AnimationTrack;

/// One property of an animation a gesture or a scroll drives: a number, a
/// colour, or anything that changes at the end.
class PropertyRange {
  final Object? from;
  final Object? to;

  const PropertyRange({required this.from, required this.to});

  /// Interpolate value at given progress (0.0 to 1.0)
  Object? interpolate(double progress) =>
      AnimationTrack.interpolate(from, to, progress);

  factory PropertyRange.fromJson(Map<String, dynamic> json) {
    return PropertyRange(
      from: json['from'],
      to: json['to'],
    );
  }
}

/// An `animation` whose `driver` is `gesture` (16 §16.7).
class GestureAnimationController {
  /// `horizontalDrag`, `verticalDrag`, `pull`, `pinch` or `rotate`
  final String gesture;

  /// Minimum gesture range value
  final double rangeMin;

  /// Maximum gesture range value
  final double rangeMax;

  /// Property interpolation ranges
  final Map<String, PropertyRange> properties;

  /// Action to execute on completion (when drag passes threshold)
  final Map<String, dynamic>? onComplete;

  /// Completion threshold (0.0 to 1.0, default 0.5)
  final double threshold;

  const GestureAnimationController({
    this.gesture = 'horizontalDrag',
    required this.rangeMin,
    required this.rangeMax,
    required this.properties,
    this.onComplete,
    this.threshold = 0.5,
  });

  /// What the gesture reads before it starts.
  double get rest => gesture == 'pinch' ? 1 : 0;

  /// Whether the gesture starts at the upper end of the range.
  bool get _fromMax => (rangeMax - rest).abs() < (rangeMin - rest).abs();

  /// Calculate animation progress from gesture offset (clamped 0.0 to 1.0)
  double calculateProgress(double offset) {
    if (rangeMax == rangeMin) return offset >= rangeMin ? 1.0 : 0.0;
    final along = (offset - rangeMin) / (rangeMax - rangeMin);
    return (_fromMax ? 1 - along : along).clamp(0.0, 1.0);
  }

  /// The gesture offset at [progress].
  double offsetAt(double progress) {
    final along = _fromMax ? 1 - progress : progress;
    return rangeMin + (rangeMax - rangeMin) * along;
  }

  /// Get interpolated property values for a given progress
  Map<String, Object?> getPropertyValues(double progress) {
    final values = <String, Object?>{};
    for (final entry in properties.entries) {
      values[entry.key] = entry.value.interpolate(progress);
    }
    return values;
  }

  /// Check if drag has passed the completion threshold
  bool isComplete(double progress) => progress >= threshold;

  /// Create from JSON animation definition
  factory GestureAnimationController.fromJson(Map<String, dynamic> json) {
    final range = json['range'] as Map<String, dynamic>? ?? {};
    final propsJson = json['properties'] as Map<String, dynamic>? ?? {};
    final properties = <String, PropertyRange>{};
    for (final entry in propsJson.entries) {
      if (entry.value is Map<String, dynamic>) {
        properties[entry.key] = PropertyRange.fromJson(
          entry.value as Map<String, dynamic>,
        );
      }
    }
    return GestureAnimationController(
      gesture: json['gesture'] as String? ?? 'horizontalDrag',
      rangeMin: (range['min'] as num?)?.toDouble() ?? 0.0,
      rangeMax: (range['max'] as num?)?.toDouble() ?? 0.0,
      properties: properties,
      onComplete: json['onComplete'] as Map<String, dynamic>?,
      threshold: (json['threshold'] as num?)?.toDouble() ?? 0.5,
    );
  }
}
