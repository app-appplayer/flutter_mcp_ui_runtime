import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// 02 §2.11 through the `dialog` action (04 §4.6): what a surface declares is
/// what is drawn, and `onClose` tells of the ways out that chose nothing.
void main() {
  late MCPUIRuntime runtime;

  Map<String, dynamic> add(String value) => {
        'type': 'state',
        'action': 'append',
        'binding': 'log',
        'value': value,
      };
  List<Object?> log() =>
      List<Object?>.from(runtime.stateManager.get<Object?>('log') as List);

  Future<void> open(WidgetTester tester, Map<String, dynamic> dialog,
      {Map<String, dynamic> action = const {}, bool settle = true}) async {
    runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'log': [], 'on': false, 'shown': true}
      },
      'content': {
        'type': 'button',
        'label': 'open',
        'onTap': {'type': 'dialog', 'dialog': dialog, ...action},
      },
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) => runtime.buildUI(context: context))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> outside(WidgetTester tester) async {
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  }

  group('alertDialog', () {
    testWidgets('surface properties', (tester) async {
      await open(tester, {
        'type': 'alertDialog',
        'title': 'T',
        'text': 'body',
        'backgroundColor': '#FF102030',
        'elevation': 7,
        'shadowColor': '#FF010101',
        'surfaceTintColor': '#FF020202',
        'insetPadding': 9,
        'scrollable': true,
        'clipBehavior': 'antiAlias',
        'alignment': 'topCenter',
        'shape': {
          'type': 'rounded',
          'radius': {'top': 16}
        },
        'actions': [
          {'label': 'a', 'variant': 'filled'},
          {'label': 'b', 'variant': 'outlined'},
          {'label': 'c', 'variant': 'elevated'},
          {'label': 'd'},
        ],
      });
      final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
      expect(find.text('body'), findsOneWidget);
      expect(dialog.backgroundColor, const Color(0xFF102030));
      expect(dialog.elevation, 7);
      expect(dialog.shadowColor, const Color(0xFF010101));
      expect(dialog.surfaceTintColor, const Color(0xFF020202));
      expect(dialog.insetPadding, const EdgeInsets.all(9));
      expect(dialog.scrollable, isTrue);
      expect(dialog.clipBehavior, Clip.antiAlias);
      expect(dialog.alignment, Alignment.topCenter);
      expect(
          (dialog.shape! as RoundedRectangleBorder)
              .borderRadius
              .resolve(TextDirection.ltr),
          const BorderRadius.vertical(top: Radius.circular(16)));
      expect(find.widgetWithText(FilledButton, 'a'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'b'), findsOneWidget);
      expect(find.widgetWithText(ElevatedButton, 'c'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'd'), findsOneWidget);
    });

    testWidgets('onClose on a tap outside, not on a choice', (tester) async {
      final alert = {
        'type': 'alertDialog',
        'title': 'T',
        'actions': [
          {'label': 'yes', 'onTap': add('yes')}
        ],
        'onClose': add('closed'),
      };
      await open(tester, alert);
      await outside(tester);
      expect(log(), ['closed']);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('yes'));
      await tester.pumpAndSettle();
      expect(log(), ['closed', 'yes']);
    });

    testWidgets('a widget body follows state while open', (tester) async {
      await open(tester, {
        'type': 'alertDialog',
        'content': {
          'type': 'button',
          'label': 'on: {{on}}',
          'onTap': {'type': 'state', 'action': 'toggle', 'binding': 'on'},
        },
      });
      await tester.tap(find.text('on: false'));
      await tester.pumpAndSettle();
      expect(find.text('on: true'), findsOneWidget);
    });

    testWidgets('its accessibility reaches the tree', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, {
        'type': 'alertDialog',
        'content': 'body',
        'accessibility': {'label': 'spoken'},
      });
      expect(find.bySemanticsLabel(RegExp('spoken')), findsOneWidget);
      semantics.dispose();
    });
  });

  testWidgets('simpleDialog: icons, padding, children, onClose',
      (tester) async {
    await open(tester, {
      'type': 'simpleDialog',
      'title': 'Pick',
      'contentPadding': 3,
      'titlePadding': 4,
      'elevation': 5,
      'options': [
        {'value': 1, 'label': 'one', 'icon': 'home'}
      ],
      'onSelect': add('{{event.value}}'),
      'onClose': add('closed'),
    });
    final dialog = tester.widget<SimpleDialog>(find.byType(SimpleDialog));
    expect(dialog.contentPadding, const EdgeInsets.all(3));
    expect(dialog.titlePadding, const EdgeInsets.all(4));
    expect(dialog.elevation, 5);
    expect(find.byIcon(Icons.home), findsOneWidget);
    await outside(tester);
    expect(log(), ['closed']);
  });

  testWidgets('customDialog: title, actions and onClose', (tester) async {
    await open(tester, {
      'type': 'customDialog',
      'title': 'T',
      'content': 'words',
      'elevation': 3,
      'actions': [
        {'type': 'text', 'text': 'act'}
      ],
      'onClose': add('closed'),
    });
    expect(find.text('T'), findsOneWidget);
    expect(find.text('words'), findsOneWidget);
    expect(find.text('act'), findsOneWidget);
    await outside(tester);
    expect(log(), ['closed']);
  });

  testWidgets('bottomSheet: handle, size, onClosing before onClose',
      (tester) async {
    await open(tester, {
      'type': 'bottomSheet',
      'child': {'type': 'text', 'text': 'sheet'},
      'showDragHandle': true,
      'dragHandleColor': '#FF123456',
      'dragHandleSize': {'width': 50, 'height': 6},
      'constraints': {'minWidth': 300, 'maxWidth': 300},
      'elevation': 2,
      'onClosing': add('closing'),
      'onClose': add('closed'),
    });
    final handle = find.byWidgetPredicate((w) =>
        w is Container &&
        w.decoration is BoxDecoration &&
        (w.decoration! as BoxDecoration).color == const Color(0xFF123456));
    expect(handle, findsOneWidget);
    final surface = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(Material));
    expect(tester.getSize(surface.first).width, 300);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump();
    expect(log(), ['closing']);
    await tester.pumpAndSettle();
    expect(log(), ['closing', 'closed']);
  });

  testWidgets('snackBar: look, close control and onClose', (tester) async {
    await open(tester, {
      'type': 'snackBar',
      'content': 'bar',
      'behavior': 'floating',
      'margin': 11,
      'textColor': '#FF00FF00',
      'showCloseIcon': true,
      'closeIconColor': '#FF0000FF',
      'dismissDirection': 'horizontal',
      'onClose': add('closed'),
    });
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.behavior, SnackBarBehavior.floating);
    expect(bar.margin, const EdgeInsets.all(11));
    expect(bar.closeIconColor, const Color(0xFF0000FF));
    expect(bar.dismissDirection, DismissDirection.horizontal);
    expect(tester.widget<Text>(find.text('bar')).style!.color,
        const Color(0xFF00FF00));
    expect(log(), isEmpty);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(log(), ['closed']);
  });

  group('banner', () {
    Future<void> banner(WidgetTester tester) async {
      runtime = MCPUIRuntime();
      await runtime.initialize({
        'type': 'page',
        'state': {
          'initial': {'log': [], 'shown': true}
        },
        'content': {
          'type': 'linear',
          'children': [
            {
              'type': 'banner',
              'message': 'm',
              'visible': '{{shown}}',
              'actions': [
                {'label': 'act', 'onTap': add('act')}
              ],
              'onClose': add('closed'),
            },
            {'type': 'text', 'text': 'rest'},
          ],
        },
      });
      addTearDown(runtime.destroy);
      await tester.pumpWidget(MaterialApp(
          home:
              Builder(builder: (context) => runtime.buildUI(context: context))));
      await tester.pumpAndSettle();
    }

    testWidgets('actions run onTap; the close control takes it away',
        (tester) async {
      await banner(tester);
      await tester.tap(find.text('act'));
      await tester.pumpAndSettle();
      expect(log(), ['act']);
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.text('m'), findsNothing);
      expect(log(), ['act', 'closed']);
    });

    testWidgets('hidden by the document', (tester) async {
      await banner(tester);
      runtime.stateManager.set('shown', false);
      await tester.pumpAndSettle();
      expect(find.text('m'), findsNothing);
      expect(log(), ['closed']);
    });
  });
}
