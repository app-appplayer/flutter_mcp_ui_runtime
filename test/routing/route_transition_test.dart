import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// MCP UI DSL 16 §16.3: a route's `transition`, and the one its navigation
/// action declares in place of it.
void main() {
  Future<void> show(
    WidgetTester tester, {
    Object? onRoute,
    Object? onAction,
  }) async {
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 'app',
      'version': '1.0.0',
      'initialRoute': '/',
      'routes': {
        '/': {
          'type': 'page',
          'content': {
            'type': 'button',
            'label': 'go',
            'onTap': {
              'type': 'navigation',
              'action': 'push',
              'route': '/next/7',
              if (onAction != null) 'transition': onAction,
            },
          },
        },
        '/next/:id': {
          'page': {
            'type': 'page',
            'content': {'type': 'text', 'text': 'next'},
          },
          if (onRoute != null) 'transition': onRoute,
        },
      },
    }, pageLoader: (uri) async => <String, dynamic>{});
    addTearDown(runtime.destroy);
    await tester.pumpWidget(Builder(
        builder: (context) => runtime.buildUI(context: context)));
    await tester.pumpAndSettle();
  }

  double shownOpacity(WidgetTester tester) => tester
      .widget<Opacity>(find
          .ancestor(of: find.text('next'), matching: find.byType(Opacity))
          .first)
      .opacity;

  Future<void> halfway(WidgetTester tester) async {
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('the one the route declares', (tester) async {
    await show(tester,
        onRoute: {'style': 'fade', 'duration': 200, 'curve': 'linear'});
    await halfway(tester);
    expect(shownOpacity(tester), closeTo(0.5, 0.01));
    await tester.pumpAndSettle();
    expect(shownOpacity(tester), 1.0);
  });

  testWidgets('the action overrides the route', (tester) async {
    await show(tester, onRoute: {
      'style': 'fade'
    }, onAction: {
      'style': 'slide',
      'axis': 'vertical',
      'duration': 200,
      'curve': 'linear'
    });
    await halfway(tester);
    expect(tester.getTopLeft(find.byType(Scaffold).last).dy, closeTo(300, 1));
    expect(find.ancestor(of: find.text('next'), matching: find.byType(Opacity)),
        findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(Scaffold).last).dy, 0);
  });

  testWidgets('the covered page moves with it', (tester) async {
    await show(tester, onRoute: {
      'style': 'sharedAxis',
      'duration': 200,
      'curve': 'linear'
    });
    final before = tester.getTopLeft(find.text('go')).dx;
    await halfway(tester);
    expect(tester.getTopLeft(find.text('go')).dx, closeTo(before - 15, 1));
    await tester.pumpAndSettle();
    expect(find.text('next'), findsOneWidget);
  });

  for (final style in const [
    'slide', 'fade', 'scale', 'cube', 'sharedAxis', 'fadeThrough', 'none',
    'slideFade', 'rotation', 'custom', //
  ]) {
    testWidgets('$style ends with the page in place', (tester) async {
      await show(tester, onRoute: {'style': style});
      await halfway(tester);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getTopLeft(find.byType(Scaffold).last), Offset.zero);
      expect(find.text('go'), findsNothing);
      tester.state<NavigatorState>(find.byType(Navigator).last).pop();
      await tester.pumpAndSettle();
      expect(find.text('go'), findsOneWidget);
    });
  }

  testWidgets('without one, the platform page route', (tester) async {
    await show(tester);
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(ModalRoute.of(tester.element(find.text('next'))),
        isA<MaterialPageRoute<dynamic>>());
  });

  group('a finger from the edge, on iOS', () {
    Future<void> enter(WidgetTester tester) async {
      await show(tester, onRoute: {'style': 'slide', 'duration': 200});
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
    }

    testWidgets('takes the page back', (tester) async {
      await enter(tester);
      final finger = await tester.startGesture(const Offset(5, 300));
      await finger.moveBy(const Offset(30, 0));
      await finger.moveBy(const Offset(470, 0));
      await tester.pump();
      expect(tester.getTopLeft(find.text('next')).dx, greaterThan(300));
      await finger.up();
      await tester.pumpAndSettle();
      expect(find.text('next'), findsNothing);
      expect(find.text('go'), findsOneWidget);
      expect(tester.state<NavigatorState>(find.byType(Navigator).last)
          .userGestureInProgress, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('let go early, the page stays', (tester) async {
      await enter(tester);
      final finger = await tester.startGesture(const Offset(5, 300));
      await finger.moveBy(const Offset(30, 0));
      await finger.moveBy(const Offset(100, 0));
      await tester.pump(const Duration(seconds: 1));
      await finger.up();
      await tester.pumpAndSettle();
      expect(find.text('next'), findsOneWidget);
      expect(tester.state<NavigatorState>(find.byType(Navigator).last)
          .userGestureInProgress, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('does nothing elsewhere', (tester) async {
      await enter(tester);
      await tester.dragFrom(const Offset(5, 300), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(find.text('next'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
