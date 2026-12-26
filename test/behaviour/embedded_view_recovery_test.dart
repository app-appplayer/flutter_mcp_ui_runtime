// An embedded `view` keeps updating through the things that stopped a board
// tile on a dashboard: its first parent element being replaced while the view
// lives on, and a render of the tile failing once.
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// A renderer whose next render of a `text` can be made to throw, standing in
/// for any failure inside one render of the embedded tree.
class _FlakyRenderer extends Renderer {
  _FlakyRenderer({
    required super.widgetRegistry,
    required super.stateManager,
    required super.bindingEngine,
    required super.actionHandler,
  });

  bool failText = false;

  @override
  Widget renderWidget(dynamic definition, RenderContext context) {
    if (failText && definition is Map && definition['type'] == 'text') {
      throw StateError('render failed');
    }
    return super.renderWidget(definition, context);
  }
}

void main() {
  late _FlakyRenderer renderer;
  late void Function(dynamic) push;

  setUp(() {
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    renderer = _FlakyRenderer(
      widgetRegistry: registry,
      stateManager: StateManager(),
      bindingEngine: BindingEngine(),
      actionHandler: ActionHandler(),
    );
    // The board: an application whose page subscribes to its reading.
    renderer.definitionResolver = (ref, origin) async => <String, dynamic>{
          'type': 'page',
          'lifecycle': <String, dynamic>{
            'onReady': <Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'resource',
                'action': 'subscribe',
                'uri': 'device://air',
                'binding': 'co2',
              },
            ],
          },
          'content': <String, dynamic>{'type': 'text', 'content': 'CO2 {{co2}}'},
        };
    renderer.originResourceWatcher = (origin, uri, onUpdate) async {
      push = onUpdate;
      return () {};
    };
  });

  const tile = <String, dynamic>{
    'type': 'view',
    'source': <String, dynamic>{
      r'$ref': 'ui://app',
      'from': <String, dynamic>{'connection': 'board-1'},
    },
  };

  /// The tile under a parent that [wrapped] swaps for another kind of
  /// element, while a GlobalKey keeps the view's own state alive.
  Widget host(GlobalKey key, bool wrapped) {
    Widget view() => KeyedSubtree(
          key: key,
          child: Builder(
            builder: (ctx) =>
                renderer.renderWidget(tile, renderer.createRootContext(ctx)),
          ),
        );
    return MaterialApp(
      home: Scaffold(
        body: wrapped
            ? Padding(padding: const EdgeInsets.all(1), child: view())
            : Center(child: view()),
      ),
    );
  }

  testWidgets(
      'a render through a context whose element is gone draws, without an '
      'exception', (tester) async {
    // The embedded scope outlives the element it was first built under; a
    // later update renders with that context. Reading the tree through it
    // threw a Null check from MediaQuery on every update of the tile.
    late BuildContext captured;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (ctx) {
        captured = ctx;
        return const SizedBox();
      }),
    ));
    await tester.pumpWidget(const MaterialApp(home: Text('replaced')));
    expect(captured.mounted, isFalse);

    final dead = renderer.createRootContext(captured);
    expect(dead.liveBuildContext, isNull);
    expect(dead.formFactorName, isNull);
    late Widget drawn;
    expect(
        () => drawn = renderer.renderWidget(
            <String, dynamic>{'type': 'text', 'content': 'CO2 820'}, dead),
        returnsNormally);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: drawn)));
    expect(find.text('CO2 820'), findsOneWidget);
  });

  testWidgets('one failed render keeps the last frame and the next reading '
      'draws', (tester) async {
    await tester.pumpWidget(host(GlobalKey(), false));
    await tester.pumpAndSettle();
    push(500);
    await tester.pumpAndSettle();
    expect(find.text('CO2 500'), findsOneWidget);

    renderer.failText = true;
    push(600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('CO2 500'), findsOneWidget,
        reason: 'the last good frame stays while a render fails');

    renderer.failText = false;
    push(700);
    await tester.pumpAndSettle();
    expect(find.text('CO2 700'), findsOneWidget,
        reason: 'a failed render must not end the tile\'s updates');
  });

  testWidgets('a view that cannot be shown draws its mark and no words',
      (tester) async {
    renderer.definitionResolver =
        (ref, origin) async => throw StateError('unreachable');
    await tester.pumpWidget(host(GlobalKey(), false));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.link_off), findsOneWidget);
    expect(find.text('Unavailable'), findsNothing);
  });
}
