// Sides named `start` and `end` follow the text direction, sides named `left`
// and `right` stay put, and the layout a widget decides on its own follows
// the text direction too.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/routing/transition_route.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/widget_factory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late StateManager stateManager;
  late RenderContext context;

  setUp(() {
    stateManager = StateManager()..initialize(<String, dynamic>{'gap': 30});
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    final bindingEngine = BindingEngine();
    final actionHandler = ActionHandler();
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: registry,
        bindingEngine: bindingEngine,
        actionHandler: actionHandler,
        stateManager: stateManager,
      ),
      stateManager: stateManager,
      bindingEngine: bindingEngine,
      actionHandler: actionHandler,
      themeManager: ThemeManager.instance,
    );
  });

  Future<void> pump(WidgetTester tester, Map<String, dynamic> definition,
      {TextDirection direction = TextDirection.rtl}) async {
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 300,
              child: AnimatedBuilder(
                animation: stateManager,
                builder: (_, __) => context.renderer.renderWidget(definition, context),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  Map<String, dynamic> mark() => {'type': 'box', 'width': 20, 'height': 20, 'color': '#FF0000', 'key': 'mark'};
  final factory = _Reader();

  group('insets', () {
    test('start and end follow the text direction, left and right add to them', () {
      final insets = factory.insetsOf({'start': 10, 'end': 4, 'top': 2}, context)!;
      expect(insets.resolve(TextDirection.ltr), const EdgeInsets.only(left: 10, right: 4, top: 2));
      expect(insets.resolve(TextDirection.rtl), const EdgeInsets.only(right: 10, left: 4, top: 2));
      final mixed = factory.insetsOf({'start': 10, 'left': 3}, context)!;
      expect(mixed.resolve(TextDirection.ltr), const EdgeInsets.only(left: 13));
      expect(mixed.resolve(TextDirection.rtl), const EdgeInsets.only(right: 10, left: 3));
    });

    test('a map without start or end is the fixed-side inset it always was', () {
      expect(factory.insetsOf({'left': 8, 'top': 1}, context), const EdgeInsets.only(left: 8, top: 1));
      expect(factory.insetsOf(12, context), const EdgeInsets.all(12));
      expect(factory.insetsOf({'horizontal': 6}, context), const EdgeInsets.symmetric(horizontal: 6));
    });

    test('one edge may be bound', () {
      final insets = factory.insetsOf({'start': '{{gap}}'}, context)!;
      expect(insets.resolve(TextDirection.rtl), const EdgeInsets.only(right: 30));
    });

    testWidgets('padding with start pushes the child from the right in a right-to-left place', (tester) async {
      final definition = {
        'type': 'align',
        'alignment': 'topStart',
        'child': {
          'type': 'padding',
          'padding': {'start': 40},
          'child': mark(),
        },
      };
      await pump(tester, definition);
      expect(tester.getTopRight(find.byKey(const ValueKey('mark'))).dx, 400 - 40);
      await pump(tester, definition, direction: TextDirection.ltr);
      expect(tester.getTopLeft(find.byKey(const ValueKey('mark'))).dx, 40);
    });

    testWidgets('box padding and margin take start and end', (tester) async {
      await pump(tester, {
        'type': 'align',
        'alignment': 'topStart',
        'child': {
          'type': 'box',
          'margin': {'start': 10},
          'padding': {'start': 5},
          'child': mark(),
        },
      });
      expect(tester.getTopRight(find.byKey(const ValueKey('mark'))).dx, 400 - 15);
    });
  });

  group('corners', () {
    test('Start and End corners follow the text direction', () {
      final radius = readBorderRadius({'topStart': 12})!;
      expect(radius.resolve(TextDirection.ltr), const BorderRadius.only(topLeft: Radius.circular(12)));
      expect(radius.resolve(TextDirection.rtl), const BorderRadius.only(topRight: Radius.circular(12)));
    });

    test('Left and Right corners are fixed, and a number is every corner', () {
      expect(readBorderRadius({'topLeft': 12}), const BorderRadius.only(topLeft: Radius.circular(12)));
      expect(readBorderRadius(8), BorderRadius.circular(8));
    });

    test('all gives the corners that are not named', () {
      final radius = readBorderRadius({'all': 4, 'topEnd': 12})!;
      expect(
        radius.resolve(TextDirection.rtl),
        const BorderRadius.only(
          topLeft: Radius.circular(12),
          topRight: Radius.circular(4),
          bottomLeft: Radius.circular(4),
          bottomRight: Radius.circular(4),
        ),
      );
      expect(readBorderRadius({'all': 4}), BorderRadius.circular(4));
    });

    testWidgets('an ink well reads the Start and End corners', (tester) async {
      await pump(tester, {
        'type': 'inkWell',
        'borderRadius': {'topStart': 12},
        'click': {'type': 'state', 'action': 'set', 'binding': 'x', 'value': 1},
        'child': mark(),
      });
      final ink = tester.widget<InkWell>(find.byType(InkWell));
      final shape = ink.customBorder as RoundedRectangleBorder;
      expect(shape.borderRadius.resolve(TextDirection.rtl), const BorderRadius.only(topRight: Radius.circular(12)));
    });
  });

  group('positioned', () {
    Map<String, dynamic> stack(Map<String, dynamic> edges, {String type = 'positioned'}) => {
          'type': 'stack',
          'children': [
            {'type': 'box', 'width': 400, 'height': 300},
            {'type': type, ...edges, 'child': mark()},
          ],
        };

    testWidgets('start is measured from the right in a right-to-left place', (tester) async {
      await pump(tester, stack({'start': 30, 'top': 0}));
      expect(tester.getTopRight(find.byKey(const ValueKey('mark'))).dx, 400 - 30);
      await pump(tester, stack({'start': 30, 'top': 0}), direction: TextDirection.ltr);
      expect(tester.getTopLeft(find.byKey(const ValueKey('mark'))).dx, 30);
    });

    testWidgets('left stays the left edge', (tester) async {
      await pump(tester, stack({'left': 30, 'top': 0}));
      expect(tester.getTopLeft(find.byKey(const ValueKey('mark'))).dx, 30);
    });

    testWidgets('animatedPositioned takes end', (tester) async {
      await pump(tester, stack({'end': 30, 'top': 0}, type: 'animatedPositioned'));
      expect(tester.getTopLeft(find.byKey(const ValueKey('mark'))).dx, 30);
    });
  });

  group('layout a widget decides on its own', () {
    testWidgets('a markdown list is indented from the side the text starts at', (tester) async {
      // The bullet's slot starts 16 in from the edge the text starts at.
      Finder slot() => find.ancestor(of: find.byWidgetPredicate((w) => w is Container && w.decoration is BoxDecoration && (w.decoration! as BoxDecoration).shape == BoxShape.circle), matching: find.byType(SizedBox)).first;
      await pump(tester, {'type': 'markdown', 'content': '- one'});
      final rtlEdge = tester.getTopRight(slot()).dx;
      await pump(tester, {'type': 'markdown', 'content': '- one'}, direction: TextDirection.ltr);
      final ltrEdge = tester.getTopLeft(slot()).dx;
      expect(ltrEdge, greaterThanOrEqualTo(16));
      expect(400 - rtlEdge, ltrEdge);
    });

    testWidgets('a banner carries its accent on the edge the text starts at', (tester) async {
      await pump(tester, {'type': 'banner', 'message': 'note'});
      final accents = tester
          .widgetList<Container>(find.byType(Container))
          .map((c) => c.decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.border)
          .whereType<BorderDirectional>();
      expect(accents, isNotEmpty);
      expect(accents.first.start.width, 4);
    });

    testWidgets('a horizontal page transition is mirrored', (tester) async {
      const slide = RouteTransition(style: 'slide', duration: Duration(milliseconds: 300), curve: Curves.linear);
      late Widget ltr, rtl;
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(builder: (c) => ltr = slide.incoming(c, 0, const SizedBox())),
      ));
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(builder: (c) => rtl = slide.incoming(c, 0, const SizedBox())),
      ));
      expect((ltr as FractionalTranslation).translation, const Offset(1, 0));
      expect((rtl as FractionalTranslation).translation, const Offset(-1, 0));
    });
  });

  group('a table column align', () {
    Map<String, dynamic> table(String align, {bool grid = false}) => {
          'type': 'dataTable',
          if (grid) 'resizableColumns': true,
          'columns': [
            {'key': 'name', 'label': 'Name'},
            {'key': 'n', 'label': 'A long heading', 'align': align},
          ],
          'rows': [
            {'name': 'one', 'n': '7'},
          ],
        };

    for (final grid in [false, true]) {
      final path = grid ? 'the laid-out grid' : 'the plain table';

      testWidgets('end puts cell and heading where the text ends, in $path', (tester) async {
        await pump(tester, table('end', grid: grid), direction: TextDirection.ltr);
        expect(tester.getTopRight(find.text('7')).dx,
            closeTo(tester.getTopRight(find.text('A long heading')).dx, 0.5));

        await pump(tester, table('end', grid: grid));
        expect(tester.getTopLeft(find.text('7')).dx,
            closeTo(tester.getTopLeft(find.text('A long heading')).dx, 0.5),
            reason: 'right to left, the end is the left');
      });

      testWidgets('right stays the right in a right-to-left place, in $path', (tester) async {
        await pump(tester, table('right', grid: grid));
        expect(tester.getTopRight(find.text('7')).dx,
            closeTo(tester.getTopRight(find.text('A long heading')).dx, 0.5));
      });

      testWidgets('center centres the cell under its heading, in $path', (tester) async {
        await pump(tester, table('center', grid: grid), direction: TextDirection.ltr);
        expect(tester.getCenter(find.text('7')).dx,
            closeTo(tester.getCenter(find.text('A long heading')).dx, 0.5));
      });
    }

    testWidgets('a column divider dragged towards the end widens the column', (tester) async {
      await pump(tester, table('end', grid: true));
      final divider = find.byType(VerticalDivider).first;
      final before = tester.getSize(find.text('one').first).width;
      final cellBefore = tester.getTopRight(find.text('one')).dx - tester.getTopLeft(divider).dx;
      await tester.drag(divider, const Offset(-40, 0));
      await tester.pumpAndSettle();
      final cellAfter = tester.getTopRight(find.text('one')).dx - tester.getTopLeft(find.byType(VerticalDivider).first).dx;
      expect(before, greaterThan(0));
      expect(cellAfter, greaterThan(cellBefore),
          reason: 'right to left, the end is the left: dragging left widens');
    });
  });

  group('resizable handles', () {
    Map<String, dynamic> panel(List<String> handles) => {
          'type': 'align',
          'alignment': 'center',
          'child': {
            'type': 'resizable',
            'width': '{{w}}',
            'height': '{{h}}',
            'handles': handles,
            'child': {'type': 'text', 'content': 'panel'},
          },
        };

    Future<void> drag(WidgetTester tester, Offset by, {required bool corner}) async {
      final handle = find.byWidgetPredicate((w) =>
          w is Container &&
          (corner ? w.constraints?.maxWidth == 16 : (w.constraints?.maxWidth == 6 || w.constraints?.maxHeight == 6)));
      expect(handle, findsOneWidget);
      await tester.drag(handle, by);
      await tester.pumpAndSettle();
    }

    setUp(() {
      stateManager.set('w', 200);
      stateManager.set('h', 100);
    });

    testWidgets('the end edge changes the width alone and sits where the text ends', (tester) async {
      await pump(tester, panel(['end']), direction: TextDirection.ltr);
      await drag(tester, const Offset(30, 20), corner: false);
      expect(stateManager.get<dynamic>('w'), 230);
      expect(stateManager.get<dynamic>('h'), 100);
    });

    testWidgets('a drag in fractions gives a whole size and loses none of the way', (tester) async {
      await pump(tester, panel(['end']), direction: TextDirection.ltr);
      final handle = find.byWidgetPredicate((w) => w is Container && w.constraints?.maxWidth == 6);
      final gesture = await tester.startGesture(tester.getCenter(handle));
      // Past the drag slop first, then thirty steps of a third of a pixel.
      await gesture.moveBy(const Offset(40, 0));
      final before = (stateManager.get<dynamic>('w') as num).toDouble();
      for (var i = 0; i < 30; i++) {
        await gesture.moveBy(const Offset(1 / 3, 0));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      final after = (stateManager.get<dynamic>('w') as num).toDouble();
      expect(after, after.roundToDouble());
      expect(after - before, 10, reason: 'steps smaller than a pixel still add up');
    });

    testWidgets('eight handles leave the content showing', (tester) async {
      await pump(
        tester,
        panel(['top', 'bottom', 'start', 'end', 'topStart', 'topEnd', 'bottomStart', 'bottomEnd']),
        direction: TextDirection.ltr,
      );
      final painted = tester
          .widgetList<Container>(find.byType(Container))
          .where((c) => c.decoration is BoxDecoration)
          .map((c) => tester.getSize(find.byWidget(c)))
          .toList();
      expect(painted, hasLength(8));
      for (final size in painted) {
        expect(size.shortestSide <= 12 && size.longestSide <= 24, isTrue,
            reason: 'a handle paints a thin mark, not the area it takes drags on');
      }
    });

    testWidgets('in a right-to-left place the end edge is on the left and grows leftwards', (tester) async {
      await pump(tester, panel(['end']));
      final handle = find.byWidgetPredicate((w) => w is Container && w.constraints?.maxWidth == 6);
      expect(tester.getTopLeft(handle).dx, tester.getTopLeft(find.text('panel')).dx - 0,
          reason: 'the handle starts at the left edge of the box');
      await drag(tester, const Offset(-30, 0), corner: false);
      expect(stateManager.get<dynamic>('w'), 230);
    });

    testWidgets('the start and top handles grow the box when dragged outwards', (tester) async {
      await pump(tester, panel(['topStart']), direction: TextDirection.ltr);
      await drag(tester, const Offset(-20, -10), corner: true);
      expect(stateManager.get<dynamic>('w'), 220);
      expect(stateManager.get<dynamic>('h'), 110);
    });

    testWidgets('the bottom edge changes the height alone', (tester) async {
      await pump(tester, panel(['bottom']), direction: TextDirection.ltr);
      await drag(tester, const Offset(15, 25), corner: false);
      expect(stateManager.get<dynamic>('w'), 200);
      expect(stateManager.get<dynamic>('h'), 125);
    });

    testWidgets('every handle named is there', (tester) async {
      await pump(tester, panel(['top', 'bottom', 'start', 'end', 'topStart', 'topEnd', 'bottomStart', 'bottomEnd']));
      expect(find.byType(PositionedDirectional), findsNWidgets(8));
    });
  });
}

class _Reader extends WidgetFactory {
  @override
  Widget build(Map<String, dynamic> definition, RenderContext context) => const SizedBox();
}
