import 'dart:math' as math;

/// Magnitude spectrum of a sampled block (spec §10.36).

/// Window applied before the transform.
enum SpectrumWindow {
  hann,
  hamming,
  blackman,
  rectangular;

  static SpectrumWindow parse(Object? raw) => switch (raw) {
        'hamming' => SpectrumWindow.hamming,
        'blackman' => SpectrumWindow.blackman,
        'rectangular' => SpectrumWindow.rectangular,
        'hann' || _ => SpectrumWindow.hann,
      };

  double weight(int i, int n) {
    if (n <= 1) return 1;
    final p = 2 * math.pi * i / (n - 1);
    return switch (this) {
      SpectrumWindow.hann => 0.5 - 0.5 * math.cos(p),
      SpectrumWindow.hamming => 0.54 - 0.46 * math.cos(p),
      SpectrumWindow.blackman =>
        0.42 - 0.5 * math.cos(p) + 0.08 * math.cos(2 * p),
      SpectrumWindow.rectangular => 1,
    };
  }
}

int plotNextPow2(int n) {
  var p = 1;
  while (p < n) {
    p <<= 1;
  }
  return p;
}

/// Amplitude spectrum: `size / 2 + 1` bins from 0 Hz, each the amplitude of a
/// sine at that frequency (window gain removed). The block is windowed, then
/// zero-padded to the next power of two.
List<double> plotMagnitudeSpectrum(List<double> samples, SpectrumWindow window) {
  final n = samples.length;
  if (n == 0) return const [];
  final size = plotNextPow2(n);
  final re = List<double>.filled(size, 0);
  final im = List<double>.filled(size, 0);
  var gain = 0.0;
  for (var i = 0; i < n; i++) {
    final w = window.weight(i, n);
    gain += w;
    final s = samples[i];
    re[i] = (s.isFinite ? s : 0) * w;
  }
  _fft(re, im);
  final half = size ~/ 2;
  final out = List<double>.filled(half + 1, 0);
  final scale = gain == 0 ? 0 : 2 / gain;
  for (var k = 0; k <= half; k++) {
    final m = math.sqrt(re[k] * re[k] + im[k] * im[k]) * scale;
    out[k] = (k == 0 || k == half) ? m / 2 : m;
  }
  return out;
}

/// In-place iterative radix-2 Cooley–Tukey FFT; length must be a power of 2.
void _fft(List<double> re, List<double> im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; (j & bit) != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * math.pi / len;
    final wr = math.cos(ang);
    final wi = math.sin(ang);
    for (var i = 0; i < n; i += len) {
      var cr = 1.0;
      var ci = 0.0;
      for (var j = 0; j < len ~/ 2; j++) {
        final ar = re[i + j];
        final ai = im[i + j];
        final br = re[i + j + len ~/ 2] * cr - im[i + j + len ~/ 2] * ci;
        final bi = re[i + j + len ~/ 2] * ci + im[i + j + len ~/ 2] * cr;
        re[i + j] = ar + br;
        im[i + j] = ai + bi;
        re[i + j + len ~/ 2] = ar - br;
        im[i + j + len ~/ 2] = ai - bi;
        final nr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = nr;
      }
    }
  }
}

/// Indices of the [count] highest local maxima of [bins], highest first.
List<int> plotSpectrumPeaks(List<double> bins, int count) {
  if (count <= 0 || bins.length < 3) return const [];
  final peaks = <int>[];
  for (var i = 1; i < bins.length - 1; i++) {
    if (bins[i] > bins[i - 1] && bins[i] >= bins[i + 1]) peaks.add(i);
  }
  peaks.sort((a, b) => bins[b].compareTo(bins[a]));
  return peaks.take(count).toList();
}

/// 20·log10(value / reference), floored at -200 dB.
double plotDb(double value, double reference) {
  if (value <= 0 || reference <= 0) return -200;
  return math.max(-200, 20 * math.log(value / reference) / math.ln10);
}
