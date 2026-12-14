import 'dart:math' as math;

/// Series reduction before drawing (spec §10.2.6). Both functions return the
/// indices to keep, in order, so the caller keeps quality and time with them.

/// Indices of the first, minimum, maximum and last sample of every pixel
/// column. [x] gives the pixel x of sample i (non-decreasing); NaN values are
/// kept where they fall so a break in the line survives.
List<int> plotReduceMinMax(
    int count, double Function(int i) x, double Function(int i) y) {
  if (count <= 0) return const [];
  final out = <int>[];
  var i = 0;
  while (i < count) {
    final column = x(i).floor();
    final first = i;
    var minI = -1;
    var maxI = -1;
    var last = i;
    final gaps = <int>[];
    while (i < count && x(i).floor() == column) {
      final v = y(i);
      if (v.isNaN) {
        gaps.add(i);
      } else {
        if (minI < 0 || v < y(minI)) minI = i;
        if (maxI < 0 || v > y(maxI)) maxI = i;
      }
      last = i;
      i++;
    }
    final keep = <int>{first, last, ...gaps};
    if (minI >= 0) keep.add(minI);
    if (maxI >= 0) keep.add(maxI);
    out.addAll(keep.toList()..sort());
  }
  return out;
}

/// Largest-triangle-three-buckets: [threshold] indices that keep the visual
/// shape of the series. Keeps every index when there are no more than that.
List<int> plotReduceLttb(int count, double Function(int i) x,
    double Function(int i) y, int threshold) {
  if (threshold >= count || threshold < 3) {
    return [for (var i = 0; i < count; i++) i];
  }
  final out = <int>[0];
  final every = (count - 2) / (threshold - 2);
  var a = 0;
  for (var b = 0; b < threshold - 2; b++) {
    final avgStart = ((b + 1) * every).floor() + 1;
    final avgEnd = math.min(((b + 2) * every).floor() + 1, count);
    var avgX = 0.0;
    var avgY = 0.0;
    var n = 0;
    for (var j = avgStart; j < avgEnd; j++) {
      final v = y(j);
      if (v.isNaN) continue;
      avgX += x(j);
      avgY += v;
      n++;
    }
    if (n > 0) {
      avgX /= n;
      avgY /= n;
    }
    final rangeStart = (b * every).floor() + 1;
    final rangeEnd = math.min(((b + 1) * every).floor() + 1, count - 1);
    var best = rangeStart;
    var bestArea = -1.0;
    final ax = x(a);
    final ay = y(a).isNaN ? avgY : y(a);
    for (var j = rangeStart; j < rangeEnd; j++) {
      final v = y(j);
      if (v.isNaN) continue;
      final area =
          ((ax - avgX) * (v - ay) - (ax - x(j)) * (avgY - ay)).abs();
      if (area > bestArea) {
        bestArea = area;
        best = j;
      }
    }
    out.add(best);
    a = best;
  }
  out.add(count - 1);
  return out;
}
