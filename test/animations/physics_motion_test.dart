import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/animations/physics_motion.dart';
import 'package:flutter_test/flutter_test.dart';

/// `animation.physics` (16 §16.5).
void main() {
  test('each law starts at 0, ends at 1 and takes its own time', () {
    for (final (physics, seconds) in [
      ({'type': 'gravity', 'magnitude': 200}, 1.0),
      ({'type': 'friction', 'friction': 10}, .69),
    ]) {
      final motion = PhysicsMotion.of(physics, 100)!;
      expect(motion.duration.inMilliseconds / 1000, closeTo(seconds, .01));
      expect(motion.curve.transform(0), 0);
      expect(motion.curve.transform(1), 1);
    }
    expect(PhysicsMotion.of({'type': 'gravity'}, 100)!.curve.transform(.5),
        closeTo(.25, .001));
    expect(PhysicsMotion.of({'type': 'friction'}, 100)!.curve.transform(.5),
        greaterThan(.9));
    expect(PhysicsMotion.of({'type': 'x'}, 1), isNull);
  });

  test('a spring swings past the end with little damping', () {
    double most(num damping) {
      final motion = PhysicsMotion.of(
          {'type': 'spring', 'stiffness': 200, 'damping': damping}, 1)!;
      return [for (var i = 0; i <= 100; i++) motion.curve.transform(i / 100)]
          .reduce((a, b) => a > b ? a : b);
    }

    expect(most(3), greaterThan(1.3));
    expect(most(60), lessThan(1.001));
    expect(
        PhysicsMotion.of({'type': 'spring', 'damping': 0}, 1)!
            .duration
            .inSeconds,
        10);
  });

  testWidgets('a widget falls as far as it says', (tester) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize({
      'type': 'page',
      'content': {
        'type': 'text',
        'content': 'x',
        'animation': {
          'to': 100,
          'physics': {'type': 'gravity', 'magnitude': 200, 'direction': 'down'},
        },
      },
    });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pump();
    final start = tester.getTopLeft(find.text('x')).dy;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getTopLeft(find.text('x')).dy - start, closeTo(25, 2));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('x')).dy - start, 100);
  });
}
