// A theme switch re-themes the tree; it does not restart pages. A bundle
// that lets its user pick the scheme in its own settings page binds
// `theme.mode` to state (spec 05 §5.2) — picking must not re-run `onInit`
// nor reseed `state.initial`, or the page forgets the choice just made.
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

const _theme = <String, dynamic>{'mode': '{{app.themeMode}}'};

Map<String, dynamic> _app() => {
      'type': 'application',
      'title': 'air',
      'version': '1.4',
      'initialRoute': '/home',
      'theme': _theme,
      'state': {
        'initial': {'themeMode': 'system', 'inits': 0}
      },
      'routes': {
        '/home': 'ui://pages/home',
        '/settings': 'ui://pages/settings'
      },
      'navigation': {
        'type': 'bottom',
        'items': [
          {'title': 'Home', 'route': '/home', 'icon': 'home'},
          {'title': 'Settings', 'route': '/settings', 'icon': 'settings'},
        ]
      },
    };

Map<String, dynamic> _page(String uri) => uri.endsWith('home')
    ? {
        'type': 'page',
        'onInit': [
          {'type': 'state', 'action': 'increment', 'path': 'app.inits'}
        ],
        'content': {'type': 'text', 'content': 'inits={{app.inits}}'},
      }
    : {
        'type': 'page',
        'state': {
          'initial': {'choice': 'system'}
        },
        'content': {
          'type': 'column',
          'children': [
            {'type': 'text', 'content': 'choice={{choice}}'},
            {
              'type': 'button',
              'label': 'dark',
              'onTap': [
                {
                  'type': 'state',
                  'action': 'set',
                  'path': 'choice',
                  'value': 'dark'
                },
                {
                  'type': 'state',
                  'action': 'set',
                  'path': 'app.themeMode',
                  'value': 'dark'
                },
              ],
            },
          ],
        },
      };

Future<MCPUIRuntime> _open(WidgetTester tester) async {
  final runtime = MCPUIRuntime();
  await runtime.initialize(_app(), pageLoader: (uri) async => _page(uri));
  addTearDown(runtime.destroy);
  await tester.pumpWidget(runtime.buildUI());
  await tester.pumpAndSettle();
  return runtime;
}

ThemeMode _mode(WidgetTester tester) =>
    tester.widgetList<MaterialApp>(find.byType(MaterialApp)).last.themeMode!;

void main() {
  for (final (reapply, rebuild) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
        'picking dark in settings keeps the pages'
        '${reapply ? ' — host re-applies the same theme' : ''}'
        '${rebuild ? ' and builds the runtime UI again' : ''}', (tester) async {
      final runtime = await _open(tester);
      expect(find.text('inits=1'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('choice=system'), findsOneWidget);

      await tester.tap(find.text('dark'));
      await tester.pumpAndSettle();
      if (reapply) {
        runtime.themeManager.setTheme(Map<String, dynamic>.from(_theme));
        await tester.pumpAndSettle();
      }
      if (rebuild) {
        // A host's build calls `buildUI` again, as a player session does on
        // every rebuild of its route.
        await tester.pumpWidget(runtime.buildUI(
            hostBrightness: ValueNotifier<Brightness>(Brightness.light)));
        await tester.pumpAndSettle();
      }

      expect(_mode(tester), ThemeMode.dark);
      expect(find.text('choice=dark'), findsOneWidget,
          reason: 'the settings page kept its state');

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(find.text('inits=1'), findsOneWidget,
          reason: 'home onInit ran once');
    });
  }

  testWidgets(
      'a host that re-applies the theme inside its own build keeps the pages',
      (tester) async {
    // The player session's pattern: on every build, re-apply the bundle's
    // declared theme when the theme fingerprint moved since it last applied.
    final runtime = MCPUIRuntime();
    await runtime.initialize(_app(), pageLoader: (uri) async => _page(uri));
    addTearDown(runtime.destroy);
    final tm = runtime.themeManager;
    String? applied;
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);

    await tester.pumpWidget(ListenableBuilder(
      listenable: tm,
      builder: (context, _) {
        if (applied != tm.fingerprint) {
          tm.setTheme(Map<String, dynamic>.from(_theme));
          applied = tm.fingerprint;
        }
        return runtime.buildUI();
      },
    ));
    await tester.pumpAndSettle();
    expect(find.text('inits=1'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('dark'));
    await tester.pumpAndSettle();

    expect(_mode(tester), ThemeMode.dark);
    expect(find.text('choice=dark'), findsOneWidget);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('inits=1'), findsOneWidget);
    expect(errors.map((e) => e.exceptionAsString()).toList(), isEmpty);
  });
}
