// `view.route` shows one page of an embedded application as part of that
// application — its theme, language, state and lifecycle (spec 02 §2.13.1,
// 06 §6.11.5). Without `route` a view shows what its source shows by itself.
//
// The case that started it: a bundle's detail screen embedded a device's
// `ui://page/main` alone. A page carries no `i18n` block, so every key read
// `!!nodeLow24`. Embedding the application with the page's route shows the
// device's own text.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/i18n/i18n_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/widget_factory.dart';

/// A device application shaped like the air monitor's: text and theme on the
/// application, a uri route to its main page, app-level state.
Map<String, dynamic> device({Map<String, dynamic>? theme}) => {
      'type': 'application',
      'title': 'Air',
      'i18n': {
        'defaultLocale': 'en',
        'text': {
          'en': {'nodeLow24': '24 h low', 'nodeIndoorAir': 'Indoor air'},
          'ko': {'nodeLow24': '24시간 최저', 'nodeIndoorAir': '실내 공기'},
        },
      },
      'theme': theme ??
          {
            'color': {'primary': '#FFAA0000'},
          },
      'routes': {'/': 'ui://page/main', '/inline': mainPage()},
      'initialRoute': '/',
      'state': {
        'initial': {
          'air': {'co2': 812},
        },
      },
      'dashboard': {
        'content': {'type': 'text', 'content': 'TILE {{i18n.nodeIndoorAir}}'},
      },
    };

Map<String, dynamic> mainPage({Map<String, dynamic>? theme}) => {
      'type': 'page',
      if (theme != null) 'theme': theme,
      'state': {
        'initial': {
          'air': {'co2': 0},
          'unit': 'ppm',
        },
      },
      'content': {
        'type': 'linear',
        'children': [
          {'type': 'text', 'content': '{{i18n.nodeLow24}}'},
          {'type': 'text', 'content': 'CO2 {{air.co2}} {{unit}}'},
          {'type': 'probe'},
        ],
      },
    };

/// Reports the ambient primary colour it is built under.
Color? seenPrimary;

/// How many times a probe has been built.
int probeBuilds = 0;

void main() {
  late Renderer renderer;
  late List<String> reads;

  setUp(() {
    seenPrimary = null;
    reads = <String>[];
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    registry.register('probe', _ProbeFactory());
    renderer = Renderer(
      widgetRegistry: registry,
      stateManager: StateManager(),
      bindingEngine: BindingEngine(),
      actionHandler: ActionHandler(),
    )
      ..themeManager = (ThemeManager.scoped()
        ..setTheme({
          'mode': 'light',
          'color': {'primary': '#FF00AA00'},
        }))
      ..i18nManager = I18nManager.scoped();
  });

  void serve({Map<String, dynamic>? app, Map<String, dynamic>? page}) {
    renderer.definitionResolver = (ref, origin) async {
      reads.add('${origin['connection']}|$ref');
      if (ref == 'ui://app') return app ?? device();
      if (ref == 'ui://page/main') return page ?? mainPage();
      throw StateError('no $ref');
    };
  }

  Future<void> show(WidgetTester tester, Map<String, dynamic> view) async {
    await renderer.i18nManager.loadDefinition({
      'defaultLocale': 'en',
      'locales': ['en', 'ko'],
    }, preferredLocales: [
      'ko'
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: renderer.themeManager.toFlutterTheme(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => renderer.renderWidget(
              view,
              renderer.createRootContext(ctx),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> air(String route) => {
        'type': 'view',
        'source': {
          r'$ref': 'ui://app',
          'from': {'connection': 'air'},
        },
        'route': route,
        'fallback': {'type': 'text', 'content': 'FALLBACK'},
      };

  testWidgets(
      'the page of a route shows in its application: its text, theme and state',
      (tester) async {
    serve();
    await show(tester, air('/'));

    expect(find.text('24시간 최저'), findsOneWidget);
    expect(find.textContaining('!!'), findsNothing);
    // The application's state wins; the page fills only what it lacks.
    expect(find.text('CO2 812 ppm'), findsOneWidget);
    expect(seenPrimary, const Color(0xFFAA0000));
    // The page is read from the application's own origin.
    expect(reads, ['air|ui://app', 'air|ui://page/main']);
  });

  testWidgets('an inline route page shows the same way', (tester) async {
    serve();
    await show(tester, air('/inline'));

    expect(find.text('24시간 최저'), findsOneWidget);
    expect(find.text('CO2 812 ppm'), findsOneWidget);
    expect(reads, ['air|ui://app']);
  });

  testWidgets('the page\'s own theme goes over its application\'s',
      (tester) async {
    serve(
      page: mainPage(theme: {
        'color': {'primary': '#FF0000AA'},
      }),
    );
    await show(tester, air('/'));

    expect(seenPrimary, const Color(0xFF0000AA));
  });

  testWidgets('one application as its dashboard and as a page, side by side',
      (tester) async {
    serve();
    await show(tester, {
      'type': 'linear',
      'children': [
        {
          'type': 'view',
          'source': {
            r'$ref': 'ui://app',
            'from': {'connection': 'air'},
          },
        },
        air('/'),
      ],
    });

    expect(tester.takeException(), isNull);
    expect(find.text('TILE 실내 공기'), findsOneWidget);
    expect(find.text('24시간 최저'), findsOneWidget);
  });

  testWidgets('a key the routes do not hold fails the view to its fallback',
      (tester) async {
    serve();
    await show(tester, air('/nowhere'));

    expect(find.text('FALLBACK'), findsOneWidget);
  });

  testWidgets('a route on a source that is not an application fails the view',
      (tester) async {
    serve();
    await show(tester, {
      'type': 'view',
      'source': {
        r'$ref': 'ui://page/main',
        'from': {'connection': 'air'},
      },
      'route': '/',
      'fallback': {'type': 'text', 'content': 'FALLBACK'},
    });

    expect(find.text('FALLBACK'), findsOneWidget);
  });

  testWidgets('without a route an application still shows its dashboard',
      (tester) async {
    serve();
    await show(tester, {
      'type': 'view',
      'source': {
        r'$ref': 'ui://app',
        'from': {'connection': 'air'},
      },
    });

    expect(find.text('TILE 실내 공기'), findsOneWidget);
    expect(find.text('24시간 최저'), findsNothing);
  });

  group('moves inside an embedded application stay in its view', () {
    // A dashboard coded the usual way: tapping the temperature opens the
    // detail page — the application decides, not the runtime.
    Map<String, dynamic> tappable() => device()
      ..['dashboard'] = {
        'content': {
          'type': 'button',
          'label': 'TEMP',
          'onTap': {
            'type': 'navigation',
            'action': 'push',
            'route': '/inline',
          },
        },
      };

    Map<String, dynamic> screen(Map<String, dynamic> view) => {
          'type': 'linear',
          'children': [
            {'type': 'text', 'content': 'OUTER'},
            view,
          ],
        };

    Map<String, dynamic> airView() => {
          'type': 'view',
          'source': {
            r'$ref': 'ui://app',
            'from': {'connection': 'air'},
          },
        };

    testWidgets('a push from the dashboard shows the page in the view',
        (tester) async {
      serve(app: tappable());
      await show(tester, screen(airView()));

      await tester.tap(find.text('TEMP'));
      await tester.pumpAndSettle();

      expect(find.text('OUTER'), findsOneWidget);
      expect(find.text('24시간 최저'), findsOneWidget);
      expect(find.text('TEMP'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('back returns to the dashboard, then leaves', (tester) async {
      serve(app: tappable());
      await show(tester, screen(airView()));
      await tester.tap(find.text('TEMP'));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.text('TEMP'), findsOneWidget);
      expect(find.text('24시간 최저'), findsNothing);
      expect(find.text('OUTER'), findsOneWidget);
    });

    testWidgets('a route the application does not hold moves nothing',
        (tester) async {
      serve(
        app: tappable()
          ..['dashboard'] = {
            'content': {
              'type': 'button',
              'label': 'TEMP',
              'onTap': {
                'type': 'navigation',
                'action': 'push',
                'route': '/nowhere',
              },
            },
          },
      );
      await show(tester, screen(airView()));

      await tester.tap(find.text('TEMP'));
      await tester.pumpAndSettle();

      expect(find.text('OUTER'), findsOneWidget);
      expect(find.text('TEMP'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // The whole card answers a tap when the application declares
    // `dashboard.onTap`; a part coded with its own tap keeps it.
    Map<String, dynamic> card() => device()
      ..['dashboard'] = {
        'content': {
          'type': 'linear',
          'children': [
            {'type': 'text', 'content': 'CARD'},
            {
              'type': 'button',
              'label': 'PART',
              'onTap': {
                'type': 'state',
                'action': 'set',
                'binding': 'tapped',
                'value': 'part',
              },
            },
            {'type': 'text', 'content': 'TAPPED {{tapped}}'},
          ],
        },
        'onTap': {
          'type': 'navigation',
          'action': 'push',
          'route': '/inline',
        },
      };

    testWidgets('dashboard.onTap: the card answers a tap', (tester) async {
      serve(app: card());
      await show(tester, screen(airView()));

      await tester.tap(find.text('CARD'));
      await tester.pumpAndSettle();

      expect(find.text('24시간 최저'), findsOneWidget);
      expect(find.text('OUTER'), findsOneWidget);
    });

    testWidgets('dashboard.onTap: a part with its own tap keeps it',
        (tester) async {
      serve(app: card());
      await show(tester, screen(airView()));

      await tester.tap(find.text('PART'));
      await tester.pumpAndSettle();

      expect(find.text('TAPPED part'), findsOneWidget);
      expect(find.text('24시간 최저'), findsNothing);
    });

    testWidgets('no dashboard.onTap: the card answers nothing', (tester) async {
      serve(app: card()..['dashboard'].remove('onTap'));
      await show(tester, screen(airView()));

      await tester.tap(find.text('CARD'));
      await tester.pumpAndSettle();

      expect(find.text('CARD'), findsOneWidget);
      expect(find.text('24시간 최저'), findsNothing);
    });

    testWidgets('dashboard.refreshInterval re-evaluates the card',
        (tester) async {
      var reads = 0;
      serve(
          app: device()
            ..['dashboard'] = {
              // Not cacheable (it declares a handler), so each refresh
              // builds it again; a static definition is reused by the
              // renderer's widget cache, which is the same output.
              'content': {
                'type': 'probe',
                'onTap': {'type': 'state', 'action': 'set', 'binding': 'x'},
              },
              'refreshInterval': 1000,
            });
      await show(tester, airView());
      final before = probeBuilds;
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 1000));
      }
      reads = probeBuilds - before;
      expect(reads, greaterThanOrEqualTo(3));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('two views of one source side by side build', (tester) async {
      serve();
      await show(tester, screen(airView())..['children'].add(airView()));

      expect(tester.takeException(), isNull);
      expect(find.text('TILE 실내 공기'), findsNWidgets(2));
    });
  });

  testWidgets('the application\'s and the page\'s lifecycles both run',
      (tester) async {
    serve(
      app: device()
        ..['lifecycle'] = {
          'onReady': [
            {
              'type': 'state',
              'action': 'set',
              'binding': 'appReady',
              'value': 'A',
            },
          ],
        },
      page: mainPage()
        ..['lifecycle'] = {
          'onReady': [
            {
              'type': 'state',
              'action': 'set',
              'binding': 'pageReady',
              'value': 'P',
            },
          ],
        }
        ..['content'] = {
          'type': 'text',
          'content': 'READY {{appReady}}{{pageReady}}',
        },
    );
    await show(tester, air('/'));

    expect(find.text('READY AP'), findsOneWidget);
  });
}

class _ProbeFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) {
    return Builder(builder: (ctx) {
      probeBuilds++;
      seenPrimary = Theme.of(ctx).colorScheme.primary;
      return const SizedBox.shrink();
    });
  }
}
