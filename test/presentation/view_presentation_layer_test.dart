// A `view` renders its embedded definition as a theme and language layer of
// its own (spec 02 §2.13.1, 06 §6.11.5), and fails a source nested too deep or
// embedding itself to its fallback (06 §6.11.4).
//
// The case that started it: a board's `ui://app` embedded in a bundle's home
// carries its own `i18n` block, and every tile read `!!indoorAir` because the
// embedded subtree was given the bundle's table.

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
import 'package:flutter_mcp_ui_runtime/src/widgets/utility/view_factory.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/widget_factory.dart';

Map<String, dynamic> board({Map<String, dynamic>? theme}) => {
      'type': 'application',
      'title': 'Air',
      'routes': <String, dynamic>{},
      'i18n': {
        'defaultLocale': 'en',
        'text': {
          'en': {'indoorAir': 'Indoor air'},
          'ko': {'indoorAir': '실내 공기'},
        },
      },
      if (theme != null) 'theme': theme,
      'dashboard': {
        'content': {
          'type': 'linear',
          'children': [
            {'type': 'text', 'content': '{{i18n.indoorAir}}'},
            {'type': 'probe'},
          ],
        },
      },
    };

/// Reports the ambient primary colour it is built under.
Color? seenPrimary;

void main() {
  late Renderer renderer;

  setUp(() {
    seenPrimary = null;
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

  Future<void> show(WidgetTester tester, Map<String, dynamic> view) async {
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

  testWidgets('an embedded board shows its own text, in the host language',
      (tester) async {
    await renderer.i18nManager.loadDefinition({
      'defaultLocale': 'en',
      'locales': ['en', 'ko'],
    }, preferredLocales: [
      'ko'
    ]);
    renderer.definitionResolver = (ref, origin) async => board();

    await show(tester, {
      'type': 'view',
      'source': {
        r'$ref': 'ui://app',
        'from': {'connection': 'air'}
      },
    });

    expect(find.text('실내 공기'), findsOneWidget);
    expect(find.textContaining('!!'), findsNothing);
  });

  testWidgets('own (default): the board draws with its own scheme',
      (tester) async {
    renderer.definitionResolver = (ref, origin) async => board(theme: {
          'color': {'primary': '#FFAA0000'},
        });

    await show(tester, {
      'type': 'view',
      'source': {r'$ref': 'ui://app'},
    });

    expect(seenPrimary, const Color(0xFFAA0000));
  });

  testWidgets('"inherit": the embedder\'s scheme comes first', (tester) async {
    renderer.definitionResolver = (ref, origin) async => board(theme: {
          'color': {'primary': '#FFAA0000'},
        });

    await show(tester, {
      'type': 'view',
      'theme': 'inherit',
      'source': {r'$ref': 'ui://app'},
    });

    expect(seenPrimary, const Color(0xFF00AA00));
  });

  testWidgets('a board with no theme looks like the screen around it',
      (tester) async {
    renderer.definitionResolver = (ref, origin) async => board();

    await show(tester, {
      'type': 'view',
      'source': {r'$ref': 'ui://app'},
    });

    expect(seenPrimary, const Color(0xFF00AA00));
  });

  testWidgets('a source that embeds itself fails to its fallback',
      (tester) async {
    // ui://loop renders a view of ui://loop on the same origin.
    renderer.definitionResolver = (ref, origin) async => {
          'type': 'view',
          'source': {
            r'$ref': 'ui://loop',
            'from': {'connection': 'a'}
          },
          'fallback': {'type': 'text', 'content': 'CYCLE'},
        };

    await show(tester, {
      'type': 'view',
      'source': {
        r'$ref': 'ui://loop',
        'from': {'connection': 'a'}
      },
    });

    expect(find.text('CYCLE'), findsOneWidget);
  });

  testWidgets('nesting past the depth bound fails to the fallback',
      (tester) async {
    final saved = ViewFactory.maxDepth;
    ViewFactory.maxDepth = 3;
    addTearDown(() => ViewFactory.maxDepth = saved);

    Map<String, dynamic> nest(int n) => n == 0
        ? {'type': 'text', 'content': 'BOTTOM'}
        : {
            'type': 'view',
            'source': nest(n - 1),
            'fallback': {'type': 'text', 'content': 'TOO-DEEP'},
          };

    await show(tester, nest(3));
    expect(find.text('BOTTOM'), findsOneWidget);

    await show(tester, nest(4));
    expect(find.text('BOTTOM'), findsNothing);
    expect(find.text('TOO-DEEP'), findsOneWidget);
  });
}

class _ProbeFactory extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) =>
      Builder(builder: (ctx) {
        seenPrimary = Theme.of(ctx).colorScheme.primary;
        return const SizedBox.shrink();
      });
}
