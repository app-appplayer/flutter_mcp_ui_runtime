// `gauge` with a measure (spec §10.9, §10.2.3–§10.2.5).
//
// A gauge that uses none of the new keys must draw exactly what it drew
// before, so the legacy painter is kept here verbatim and compared pixel for
// pixel with the current one. The measure keys are checked on screen: the
// label, the arc colour at a limit and `onLimit` with its deadband.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/advanced/gauge_factory.dart';

import 'painted_probe.dart';
import '../support/host_parts/built_in_host_parts.dart';

Future<ByteData> _pixels(CustomPainter painter, Size size) async {
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), size);
  final image = await recorder
      .endRecording()
      .toImage(size.width.round(), size.height.round());
  return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
}

bool _sameBytes(ByteData a, ByteData b) {
  if (a.lengthInBytes != b.lengthInBytes) return false;
  for (var i = 0; i < a.lengthInBytes; i++) {
    if (a.getUint8(i) != b.getUint8(i)) return false;
  }
  return true;
}

int _nonTransparent(ByteData a) {
  var n = 0;
  for (var i = 3; i < a.lengthInBytes; i += 4) {
    if (a.getUint8(i) != 0) n++;
  }
  return n;
}

GaugePainter _painterIn(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(find
      .byWidgetPredicate((w) => w is CustomPaint && w.painter is GaugePainter));
  return paint.painter! as GaugePainter;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a gauge without the new keys is unchanged', () {
    const size = Size(200, 200);
    final cases = <String, ({double value, List<GaugeSegment> segments})>{
      'value arc': (value: 0.72, segments: const []),
      'segments': (
        value: 0.42,
        segments: [
          GaugeSegment(from: 0, to: 30, color: const Color(0xFFF44336)),
          GaugeSegment(from: 30, to: 70, color: const Color(0xFFFF9800)),
          GaugeSegment(from: 70, to: 100, color: const Color(0xFF4CAF50)),
        ],
      ),
    };
    for (final entry in cases.entries) {
      test('${entry.key}: same pixels as the original painter', () async {
        final c = entry.value;
        final legacy = await _pixels(
          _LegacyGaugePainter(
            value: c.value,
            backgroundColor: const Color(0xFFE0E0E0),
            valueColor: const Color(0xFF2196F3),
            strokeWidth: 20,
            startAngle: -220,
            sweepAngle: 260,
            segments: c.segments,
            minValue: 0,
            maxValue: 100,
          ),
          size,
        );
        final current = await _pixels(
          GaugePainter(
            value: c.value,
            backgroundColor: const Color(0xFFE0E0E0),
            valueColor: const Color(0xFF2196F3),
            strokeWidth: 20,
            startAngle: -220,
            sweepAngle: 260,
            segments: c.segments,
            minValue: 0,
            maxValue: 100,
          ),
          size,
        );
        expect(_nonTransparent(current), greaterThan(1000));
        expect(_sameBytes(legacy, current), isTrue);
      });
    }

    testWidgets('the factory takes the original path and label',
        (tester) async {
      final runtime = MCPUIRuntime();
      await runtime.initialize({
        'type': 'page',
        'content': {
          'type': 'gauge',
          'value': 72.6,
          'segments': [
            {'from': 0, 'to': 50, 'color': '#F44336'},
          ],
        },
      });
      await tester
          .pumpWidget(MaterialApp(home: Scaffold(body: runtime.buildUI())));
      await tester.pump();
      expect(find.text('73%'), findsOneWidget,
          reason: '`{value}` is still written as a whole number');
      final p = _painterIn(tester);
      expect(p.limits, isEmpty);
      expect(p.ticks, isEmpty);
      expect(p.setpoint, isNull);
      expect(p.normalFrom, isNull);
      expect(p.showValue, isTrue);
      expect(p.valueAlpha, 1.0);
      expect(find.byType(MeasuredGaugeView), findsNothing);
      runtime.destroy();
    });
  });

  group('repaint', () {
    GaugePainter painter(Color c, {double to = 50}) => GaugePainter(
          value: 0.5,
          backgroundColor: const Color(0xFFE0E0E0),
          valueColor: const Color(0xFF2196F3),
          strokeWidth: 10,
          startAngle: -220,
          sweepAngle: 260,
          segments: [GaugeSegment(from: 0, to: to, color: c)],
          minValue: 0,
          maxValue: 100,
        );

    test('a segment that changes colour or range with the same count repaints',
        () {
      final red = painter(const Color(0xFFFF0000));
      expect(painter(const Color(0xFF00FF00)).shouldRepaint(red), isTrue);
      expect(
          painter(const Color(0xFFFF0000), to: 60).shouldRepaint(red), isTrue);
      expect(painter(const Color(0xFFFF0000)).shouldRepaint(red), isFalse);
    });

    testWidgets('a bound segment colour change reaches the screen',
        (tester) async {
      final runtime = MCPUIRuntime();
      await runtime.initialize({
        'type': 'page',
        'runtime': {
          'services': {
            'state': {
              'initialState': {'c': '#FF0000'},
            },
          },
        },
        'content': {
          'type': 'gauge',
          'value': 10,
          'showLabel': false,
          'segments': [
            {'from': 0, 'to': 100, 'color': '{{c}}'},
          ],
        },
      });
      const key = ValueKey('gauge-repaint');
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Center(child: isolated(runtime.buildUI(), key: key)))));
      await tester.pump();
      late Painted before;
      await tester.runAsync(() async {
        before = await paintedOf(tester, find.byKey(key));
      });
      expect(before.count(const Color(0xFFFF0000)), greaterThan(500));
      runtime.stateManager.set('c', '#00C000');
      await tester.pump();
      await tester.pump();
      late Painted after;
      await tester.runAsync(() async {
        after = await paintedOf(tester, find.byKey(key));
      });
      expect(after.count(const Color(0xFF00C000)), greaterThan(500),
          reason: 'one segment before, one segment after: the new colour '
              'must be drawn');
      expect(after.count(const Color(0xFFFF0000)), lessThan(20));
      runtime.destroy();
    });
  });

  group('measure keys', () {
    Future<MCPUIRuntime> render(WidgetTester tester, Map<String, dynamic> gauge,
        {Map<String, dynamic>? state, bool words = false}) async {
      final runtime = MCPUIRuntime();
      if (words) runtime.engine.capabilities = BuiltInHostParts.all();
      await runtime.initialize({
        'type': 'page',
        if (state != null)
          'runtime': {
            'services': {
              'state': {'initialState': state},
            },
          },
        'content': {
          'type': 'linear',
          'direction': 'vertical',
          'children': [
            {'type': 'gauge', ...gauge},
            {'type': 'text', 'text': 'lvl={{lvl}}'},
          ],
        },
      });
      await tester
          .pumpWidget(MaterialApp(home: Scaffold(body: runtime.buildUI())));
      await tester.pump();
      await tester.pump();
      return runtime;
    }

    testWidgets('decimals, unit and a measure write the label', (tester) async {
      var r = await render(tester, {'value': 72.345, 'decimals': 1});
      expect(find.text('72.3%'), findsOneWidget);
      r.destroy();
      r = await render(tester, {
        'value': 820,
        'measure': {'unit': 'ppm', 'min': 0, 'max': 2000},
      });
      expect(find.text('820 ppm'), findsOneWidget);
      r.destroy();
    });

    testWidgets('quality and staleness are shown', (tester) async {
      var r = await render(tester, {'value': 50, 'quality': 'uncertain'});
      expect(find.text('50% ?'), findsOneWidget);
      r.destroy();
      r = await render(tester, {'value': 50, 'quality': 'bad'});
      expect(find.text('—'), findsOneWidget);
      expect(_painterIn(tester).showValue, isFalse);
      r.destroy();
      const staleGauge = {
        'value': 50,
        'timestamp': '2000-01-01T00:00:00Z',
        'staleAfter': 30,
      };
      r = await render(tester, staleGauge, words: true);
      expect(find.text('stale'), findsOneWidget);
      r.destroy();
      // The mark is the host's word (spec 12 §12.11); with none it is absent.
      r = await render(tester, staleGauge);
      expect(find.text('stale'), findsNothing);
      r.destroy();
    });

    testWidgets('limits: neutral arc, level colour, onLimit with deadband',
        (tester) async {
      final r = await render(
        tester,
        {
          'value': '{{v}}',
          'limits': {'high': 80, 'highHigh': 95},
          'deadband': 5,
          'setpoint': 60,
          'normal': {'from': 20, 'to': 70},
          'ticks': {'step': 20, 'minor': 1},
          'onLimit': {
            'type': 'state',
            'action': 'set',
            'binding': 'lvl',
            'value': '{{event.level}}<{{event.previous}}',
          },
        },
        state: {'v': 50, 'lvl': '-'},
      );
      final neutral = _painterIn(tester).valueColor;
      final p0 = _painterIn(tester);
      expect(p0.limits.length, 2);
      expect(p0.setpoint, 60);
      expect(p0.normalFrom, 20);
      expect(p0.ticks.where((t) => t.major).length, 6);
      expect(p0.ticks.where((t) => !t.major).length, 5);
      expect(find.text('lvl=-'), findsOneWidget);

      Future<void> setV(num v) async {
        r.stateManager.set('v', v);
        await tester.pump();
        await tester.pump();
        await tester.pump();
      }

      await setV(85);
      expect(find.text('lvl=high<normal'), findsOneWidget);
      final warn = _painterIn(tester).valueColor;
      expect(warn, isNot(neutral), reason: 'at a limit the arc takes colour');

      // Inside the deadband: still high, nothing fired.
      r.stateManager.set('lvl', 'quiet');
      await setV(77);
      expect(find.text('lvl=quiet'), findsOneWidget);
      expect(_painterIn(tester).valueColor, warn);

      await setV(97);
      expect(find.text('lvl=highHigh<high'), findsOneWidget);
      expect(_painterIn(tester).valueColor, isNot(warn));

      await setV(74);
      expect(find.text('lvl=normal<highHigh'), findsOneWidget);
      expect(_painterIn(tester).valueColor, neutral);
      r.destroy();
    });
  });
}

/// The gauge painter as it was before the measure keys, kept verbatim as the
/// reference for "draws as it did before".
class _LegacyGaugePainter extends CustomPainter {
  final double value;
  final Color backgroundColor;
  final Color valueColor;
  final double strokeWidth;
  final double startAngle;
  final double sweepAngle;
  final List<GaugeSegment> segments;
  final double minValue;
  final double maxValue;

  _LegacyGaugePainter({
    required this.value,
    required this.backgroundColor,
    required this.valueColor,
    required this.strokeWidth,
    required this.startAngle,
    required this.sweepAngle,
    required this.segments,
    required this.minValue,
    required this.maxValue,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - strokeWidth / 2;
    final backgroundPaint = Paint()
      ..color = backgroundColor
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(Rect.fromCircle(center: center, radius: radius),
        _rad(startAngle), _rad(sweepAngle), false, backgroundPaint);
    if (segments.isNotEmpty) {
      final range = maxValue - minValue;
      for (final segment in segments) {
        final segStart = ((segment.from - minValue) / range).clamp(0.0, 1.0);
        final segEnd = ((segment.to - minValue) / range).clamp(0.0, 1.0);
        final segPaint = Paint()
          ..color = segment.color
          ..strokeWidth = strokeWidth
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.butt;
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius),
          _rad(startAngle + sweepAngle * segStart),
          _rad(sweepAngle * (segEnd - segStart)),
          false,
          segPaint,
        );
      }
      final valuePaint = Paint()
        ..color = valueColor
        ..strokeWidth = strokeWidth + 2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      final indicatorSweep = sweepAngle * 0.02;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        _rad(startAngle + sweepAngle * value - indicatorSweep / 2),
        _rad(indicatorSweep),
        false,
        valuePaint,
      );
    } else {
      final valuePaint = Paint()
        ..color = valueColor
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(Rect.fromCircle(center: center, radius: radius),
          _rad(startAngle), _rad(sweepAngle * value), false, valuePaint);
    }
  }

  double _rad(double degrees) => degrees * (math.pi / 180);

  @override
  bool shouldRepaint(_LegacyGaugePainter oldDelegate) => true;
}
