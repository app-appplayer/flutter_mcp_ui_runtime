// The platform's back in an application the host draws (06 §6.6.1).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late MCPUIRuntime runtime;

  /// What the platform was last told: whether Flutter takes the back.
  late bool handled;
  late bool left;

  Map<String, dynamic> page(String name, {String? next}) => {
        'type': 'page',
        'version': '1.5',
        'content': next == null
            ? {'type': 'text', 'content': name}
            : {
                'type': 'button',
                'label': name,
                'click': {
                  'type': 'navigation',
                  'action': 'push',
                  'route': next,
                },
              },
      };

  Future<void> start(WidgetTester tester, {bool shell = false}) async {
    handled = false;
    left = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
        handled = call.arguments as bool;
      }
      if (call.method == 'SystemNavigator.pop') left = true;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    runtime = MCPUIRuntime();
    await tester.runAsync(() => runtime.initialize({
          'type': 'application',
          'title': 'App',
          'version': '1.5',
          'initialRoute': '/a',
          'routes': {'/a': 'ui://a', '/b': 'ui://b', '/c': 'ui://c'},
          if (shell)
            'navigation': {
              'type': 'bottom',
              'items': [
                {'title': 'One', 'route': '/a'},
                {'title': 'Two', 'route': '/c'},
              ],
            },
        }, pageLoader: (uri) async => switch (uri) {
              'ui://a' => page('first', next: '/b'),
              'ui://b' => page('second'),
              _ => page('third'),
            }, useCache: false));
  }

  /// Android closes the activity itself unless Flutter said it takes the back.
  Future<void> back(WidgetTester tester) async {
    if (handled) {
      await tester.binding.handlePopRoute();
    } else {
      left = true;
    }
    await tester.pumpAndSettle();
  }

  /// The host's home, with a button that opens the application on a route.
  Widget host() => MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => runtime.buildUI())),
            child: const Text('home'),
          ),
        ),
      );

  for (final shell in [false, true]) {
    group(shell ? 'an application with tabs' : 'an application', () {
      testWidgets('on its root route is left for the host\'s screen',
          (tester) async {
        await start(tester, shell: shell);
        await tester.pumpWidget(host());
        await tester.tap(find.text('home'));
        await tester.pumpAndSettle();
        expect(find.text('first'), findsOneWidget);

        await back(tester);
        expect(find.text('home'), findsOneWidget);
        expect(find.text('first'), findsNothing);
        expect(left, isFalse);

        // From the host's own first screen the back leaves it.
        await back(tester);
        expect(left, isTrue);
      });

      testWidgets('goes back through its pages first', (tester) async {
        await start(tester, shell: shell);
        await tester.pumpWidget(host());
        await tester.tap(find.text('home'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('first'));
        await tester.pumpAndSettle();
        expect(find.text('second'), findsOneWidget);

        await back(tester);
        expect(find.text('first'), findsOneWidget);
        expect(find.text('second'), findsNothing);

        await back(tester);
        expect(find.text('home'), findsOneWidget);
        expect(left, isFalse);
      });

      for (final (name, widget) in [
        ('as the first screen of a host', () => MaterialApp(home: runtime.buildUI())),
        ('as the outermost application', () => runtime.buildUI()),
      ]) {
        testWidgets('$name goes back through its pages, then leaves',
            (tester) async {
          await start(tester, shell: shell);
          await tester.pumpWidget(widget());
          await tester.pumpAndSettle();
          await tester.tap(find.text('first'));
          await tester.pumpAndSettle();
          expect(find.text('second'), findsOneWidget);

          await back(tester);
          expect(find.text('first'), findsOneWidget);
          expect(left, isFalse);

          await back(tester);
          expect(left, isTrue);
        });
      }
    });
  }

  testWidgets('a window over an inner page closes first', (tester) async {
    await start(tester);
    await tester.pumpWidget(host());
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    showDialog<void>(
        context: tester.element(find.text('first')),
        useRootNavigator: true,
        builder: (_) => const Text('asked'));
    await tester.pumpAndSettle();
    expect(find.text('asked'), findsOneWidget);
    await back(tester);
    expect(find.text('asked'), findsNothing);
    expect(find.text('first'), findsOneWidget);
    await back(tester);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('an application out of sight holds no back', (tester) async {
    await start(tester);
    final shown = ValueNotifier(0);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => ValueListenableBuilder<int>(
                    valueListenable: shown,
                    builder: (_, index, __) => IndexedStack(
                      index: index,
                      children: [runtime.buildUI(), const Text('other')],
                    ),
                  ))),
          child: const Text('home'),
        ),
      ),
    ));
    await tester.tap(find.text('home'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    shown.value = 1;
    await tester.pumpAndSettle();
    await back(tester);
    expect(find.text('home'), findsOneWidget);
  });
}
