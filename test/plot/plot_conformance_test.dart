import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_axis.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_fft.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_measure.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/plot/plot_reduce.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Runs the plot conformance vectors (spec 1.4 `conformance/plot.yaml`,
/// copied here as `plot_vectors.yaml`).
void main() {
  final doc = loadYaml(File('test/plot/plot_vectors.yaml').readAsStringSync())
      as YamlMap;

  test('the copy matches the spec when the spec tree is present', () {
    final spec = File(
        '../../../../specs/mcp_ui_dsl/spec/1.4/conformance/plot.yaml');
    if (!spec.existsSync()) return;
    expect(File('test/plot/plot_vectors.yaml').readAsStringSync(),
        spec.readAsStringSync());
  });

  group('ticks', () {
    for (final v in doc['ticks'] as YamlList) {
      test('$v', () {
        final axis = PlotAxisSpec.fromMap({
          if (v['step'] != null) 'step': v['step'],
          if (v['ticks'] != null) 'ticks': v['ticks'],
          if (v['scale'] != null) 'scale': v['scale'],
        });
        final lo = (v['lo'] as num).toDouble();
        final hi = (v['hi'] as num).toDouble();
        final got = axis.tickValues(lo, hi, legacyEqual: false).values;
        final want = [for (final e in v['expect'] as YamlList) (e as num).toDouble()];
        expect(got.length, want.length);
        for (var i = 0; i < want.length; i++) {
          expect(got[i], closeTo(want[i], want[i].abs() * 1e-9 + 1e-12));
        }
      });
    }
  });

  group('format', () {
    for (final v in doc['format'] as YamlList) {
      test('$v', () {
        final fmt = PlotNumberFormat.fromMap({
          if (v['decimals'] != null) 'decimals': v['decimals'],
          if (v['prefix'] != null) 'prefix': v['prefix'],
          if (v['grouping'] != null) 'grouping': v['grouping'],
        });
        final value = (v['value'] as num).toDouble();
        final String got;
        if (v['step'] != null) {
          got = fmt.tick(value, (v['step'] as num).toDouble());
        } else {
          got = fmt.readout(value);
        }
        expect(got, v['expect']);
      });
    }
  });

  group('alarm', () {
    for (final v in doc['alarm'] as YamlList) {
      test('$v', () {
        final t = AlarmTracker(PlotLimits.fromMap(v['limits']),
            deadband: (v['deadband'] as num).toDouble());
        final got = [
          for (final x in v['values'] as YamlList)
            t.update((x as num).toDouble()).name,
        ];
        expect(got, [for (final e in v['expect'] as YamlList) e]);
      });
    }
  });

  group('reduction', () {
    for (final v in doc['reduction'] as YamlList) {
      test('$v', () {
        final s = v['samples'] as YamlMap;
        final count = s['count'] as int;
        final columns = v['columns'] as int;
        double y(int i) => i == s['spikeAt']
            ? (s['spike'] as num).toDouble()
            : (s['base'] as num).toDouble();
        final idx =
            plotReduceMinMax(count, (i) => i * columns / count, y);
        final e = v['expect'] as YamlMap;
        expect(idx.map(y).reduce(math.max), (e['containsMax'] as num).toDouble());
        expect(idx.length, lessThanOrEqualTo(e['maxLength'] as int));
        expect(idx.first, e['firstIndex']);
        expect(idx.last, e['lastIndex']);
      });
    }
  });

  group('spectrum', () {
    for (final v in doc['spectrum'] as YamlList) {
      test('$v', () {
        final f = (v['frequency'] as num).toDouble();
        final fs = (v['sampleRate'] as num).toDouble();
        final n = v['count'] as int;
        final samples = [
          for (var i = 0; i < n; i++) math.sin(2 * math.pi * f * i / fs),
        ];
        final bins = plotMagnitudeSpectrum(samples, SpectrumWindow.hann);
        final peak = plotSpectrumPeaks(bins, 1).first;
        expect(peak, v['expectBin']);
      });
    }
  });
}
