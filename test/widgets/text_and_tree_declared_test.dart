import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/widgets/display/drop_cap.dart';
import 'package:flutter_test/flutter_test.dart';

/// Declared properties of `icon`, `text`, `richText`, `diffViewer`,
/// `fileExplorer`, `splitter`, `list`, `permissionPrompt`,
/// `accessibleWrapper`, and of the `batch` and `notification` actions.
void main() {
  late MCPUIRuntime runtime;

  Map<String, dynamic> add(Object? value) => {
        'type': 'state',
        'action': 'append',
        'binding': 'log',
        'value': value,
      };
  List<Object?> log() =>
      List<Object?>.from(runtime.stateManager.get<Object?>('log') as List);

  Future<void> show(WidgetTester tester, Map<String, dynamic> content,
      {Map<String, dynamic> state = const {}}) async {
    runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'state': {
        'initial': {'log': [], ...state}
      },
      'content': content,
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => runtime.buildUI(
                  context: context,
                  onToolCall: (name, args) async {
                    await Future<void>.delayed(
                        const Duration(milliseconds: 100));
                    return {'ok': true};
                  },
                ))));
    await tester.pump();
    await tester.pump();
  }

  TextSpan run(WidgetTester tester, String text) {
    TextSpan? found;
    for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
      rich.text.visitChildren((child) {
        if (child is TextSpan && child.text == text) found = child;
        return true;
      });
    }
    return found!;
  }

  testWidgets('icon.shader fills the icon', (tester) async {
    await show(tester, {
      'type': 'icon',
      'icon': 'home',
      'color': '#FF0000',
      'shader': {
        'type': 'linear',
        'colors': ['#FF0000', '#0000FF']
      },
    });
    expect(
        find.ancestor(of: find.byType(Icon), matching: find.byType(ShaderMask)),
        findsOneWidget);
  });

  group('drop cap', () {
    const words = 'Once upon a time in a land far far away there lived a '
        'runtime that loved its decorations and drew every one of them with '
        'care for the reader who came along later that same day.';

    Map<String, dynamic> of(String type, Map<String, dynamic> cap) => {
          'type': 'center',
          'child': {
            'type': 'box',
            'width': 240,
            'child': {
              'type': type,
              if (type == 'text') 'text': words,
              if (type == 'richText')
                'spans': [
                  {'text': words.substring(0, 40)},
                  {
                    'text': words.substring(40, 80),
                    'style': {'fontWeight': 'bold'}
                  },
                  {'text': words.substring(80)},
                ],
              'style': {'fontSize': 14, 'lineHeight': 1.5},
              'dropCap': cap,
            },
          },
        };

    for (final type in ['text', 'richText']) {
      testWidgets('$type flows round it and loses no text', (tester) async {
        await show(tester, of(type, {'lines': 3}));
        final parts = tester
            .widgetList<RichText>(find.descendant(
                of: find.byType(DropCapText), matching: find.byType(RichText)))
            .map((each) => each.text.toPlainText())
            .toList();
        expect(parts, hasLength(3));
        expect(parts.first, 'O');
        expect('${parts[0]}${parts[1].trimRight()} ${parts[2]}', words);

        // The column beside the cap is as many lines as declared, and what
        // follows starts under it, across the full width.
        final boxes = find.descendant(
            of: find.byType(DropCapText), matching: find.byType(RichText));
        final cap = tester.getRect(boxes.at(0));
        final beside = tester.getRect(boxes.at(1));
        final below = tester.getRect(boxes.at(2));
        expect(beside.height, closeTo(3 * 21, 0.1));
        expect(beside.left, greaterThanOrEqualTo(cap.right));
        expect(below.top, greaterThanOrEqualTo(beside.bottom));
        expect(below.top, greaterThanOrEqualTo(cap.bottom));
        expect(below.left, cap.left);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the span styles survive the cut', (tester) async {
      await show(tester, of('richText', {'lines': 2}));
      final bold = <String>[];
      for (final rich in tester.widgetList<RichText>(find.descendant(
          of: find.byType(DropCapText), matching: find.byType(RichText)))) {
        rich.text.visitChildren((child) {
          if (child is TextSpan &&
              child.style?.fontWeight == FontWeight.bold &&
              child.text != null) {
            bold.add(child.text!);
          }
          return true;
        });
      }
      expect(bold.join(' ').replaceAll('  ', ' '),
          contains(words.substring(41, 60).trim()));
    });

    testWidgets('it is read as one paragraph', (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, of('text', {'lines': 3}));
      expect(find.bySemanticsLabel(words), findsOneWidget);
      handle.dispose();
    });
  });

  group('richText', () {
    testWidgets('style is the base of every span', (tester) async {
      await show(tester, {
        'type': 'richText',
        'style': {'fontSize': 22, 'color': '#112233'},
        'spans': [
          {'text': 'plain '},
          {
            'text': 'bold',
            'style': {'fontWeight': 'bold'}
          },
        ],
      });
      final rich = tester.widget<RichText>(find.byType(RichText));
      final spans = <String, TextStyle?>{};
      void walk(InlineSpan span, TextStyle? above) {
        if (span is! TextSpan) return;
        final style = above?.merge(span.style) ?? span.style;
        if (span.text != null) spans[span.text!] = style;
        span.children?.forEach((child) => walk(child, style));
      }

      walk(rich.text, null);
      expect(spans['plain ']!.fontSize, 22);
      expect(spans['bold']!.fontSize, 22);
      expect(spans['bold']!.color, const Color(0xFF112233));
      expect(spans['bold']!.fontWeight, FontWeight.bold);
    });

    testWidgets('a span runs its onTap, however deep', (tester) async {
      await show(tester, {
        'type': 'richText',
        'spans': [
          {'text': 'one ', 'onTap': add('one')},
          {
            'text': 'two ',
            'children': [
              {
                'text': 'three ',
                'children': [
                  {'text': 'four', 'onTap': add('four')}
                ]
              }
            ]
          },
        ],
      });
      (run(tester, 'one ').recognizer! as TapGestureRecognizer).onTap!();
      (run(tester, 'four').recognizer! as TapGestureRecognizer).onTap!();
      await tester.pumpAndSettle();
      expect(log(), ['one', 'four']);
    });

    testWidgets('an inline widget stands in the line', (tester) async {
      await show(tester, {
        'type': 'richText',
        'spans': [
          {'text': 'Pressed '},
          {
            'widget': {'type': 'icon', 'icon': 'favorite', 'size': 14},
            'alignment': 'middle'
          },
          {'text': ' times'},
        ],
      });
      expect(find.byIcon(Icons.favorite), findsOneWidget);
      final rich = tester.widget<RichText>(find.byType(RichText).first);
      PlaceholderAlignment? alignment;
      rich.text.visitChildren((child) {
        if (child is WidgetSpan) alignment = child.alignment;
        return true;
      });
      expect(alignment, PlaceholderAlignment.middle);
    });
  });

  testWidgets('a text shadow reads dx and dy', (tester) async {
    await show(tester, {
      'type': 'text',
      'text': 'shadowed',
      'style': {
        'shadows': [
          {
            'color': '#000000',
            'offset': {'dx': 3, 'dy': 4}
          }
        ]
      },
    });
    final text = tester.widget<Text>(find.text('shadowed'));
    expect(text.style!.shadows!.single.offset, const Offset(3, 4));
  });

  group('diffViewer', () {
    Map<String, dynamic> diff(Map<String, dynamic> extra) => {
          'type': 'diffViewer',
          'oldValue': '/* a\nb */\nint x = 1;',
          'newValue': '/* a\nb */\nint x = 2;',
          'splitView': false,
          ...extra,
        };

    testWidgets('language colours the text, across lines', (tester) async {
      await show(tester, diff({'language': 'dart'}));
      final first = run(tester, '/* a').style!.color;
      expect(first, isNotNull);
      expect(run(tester, 'b */').style!.color, first);
      expect(run(tester, '2').style!.color, isNot(first));
    });

    testWidgets('highlightLines marks new-side lines', (tester) async {
      await show(tester, diff({
        'highlightLines': [2]
      }));
      final marked = tester
          .widgetList<Container>(find.byType(Container))
          .where((each) =>
              each.decoration is BoxDecoration &&
              (each.decoration! as BoxDecoration).border
                  is BorderDirectional);
      expect(marked, hasLength(1));
    });
  });

  group('fileExplorer', () {
    testWidgets('a flat list makes the tree', (tester) async {
      await show(tester, {
        'type': 'fileExplorer',
        'rootPath': '/home/app',
        'directories': ['/home/app/empty'],
        'files': ['/home/app/src/main.dart', 'readme.md'],
        'expandAll': true,
        'onSelect': add('{{event.value}}'),
      });
      for (final name in ['empty', 'src', 'main.dart', 'readme.md']) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      // A tap is one only once a double tap no longer can be.
      await tester.tap(find.text('main.dart'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('readme.md'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(log(), ['/home/app/src/main.dart', 'readme.md']);
    });

    testWidgets('event.value is the declared path, and Enter opens',
        (tester) async {
      await show(tester, {
        'type': 'fileExplorer',
        'items': [
          {'name': 'a.txt', 'path': '/data/a.txt', 'type': 'file'}
        ],
        'onOpen': add('open {{event.value}}'),
      });
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(log(), ['open /data/a.txt']);
    });
  });

  group('splitter', () {
    Map<String, dynamic> splitter(Map<String, dynamic> extra) => {
          'type': 'splitter',
          'sizes': '{{sizes}}',
          'minSizes': [0.2, 0.2],
          'gutterSize': 10,
          'children': [
            {'type': 'textField', 'value': '{{left}}'},
            {'type': 'text', 'text': 'right'},
          ],
          ...extra,
        };
    final gutter = find.byWidgetPredicate((w) =>
        w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn);
    List<double> sizes() =>
        List<double>.from(runtime.stateManager.get<Object?>('sizes') as List);

    testWidgets('a collapsible pane closes and opens with the pointer',
        (tester) async {
      await show(
          tester,
          splitter({
            'collapsible': [true, false]
          }),
          state: {
            'sizes': [0.5, 0.5],
            'left': 'kept'
          });
      final field = tester.state(find.byType(EditableText));
      final gesture = await tester.startGesture(tester.getCenter(gutter));
      await gesture.moveBy(const Offset(-30, 0));
      await gesture.moveBy(const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(sizes().first, 0);
      expect(tester.takeException(), isNull);
      expect(tester.state(find.byType(EditableText)), same(field));
      await gesture.moveBy(const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(sizes().first, greaterThanOrEqualTo(0.2));
      await gesture.up();
    });

    testWidgets('one that is not stops at its minimum', (tester) async {
      await show(tester, splitter({}), state: {
        'sizes': [0.5, 0.5],
        'left': ''
      });
      await tester.drag(gutter, const Offset(-380, 0));
      await tester.pumpAndSettle();
      expect(sizes().first, 0.2);
    });
  });

  testWidgets('list.itemHeight sizes every item', (tester) async {
    await show(tester, {
      'type': 'list',
      'virtual': true,
      'itemHeight': 50,
      'spacing': 10,
      'items': [for (var i = 0; i < 100; i++) 'row $i'],
      'itemTemplate': {'type': 'text', 'text': '{{item}}'},
    });
    expect(tester.getSize(find.text('row 0')).height, 50);
    expect(
        tester.getTopLeft(find.text('row 2')).dy -
            tester.getTopLeft(find.text('row 1')).dy,
        60);
    // 600 of height is ten items; three more on the side that has them.
    expect(find.text('row 12', skipOffstage: false), findsOneWidget);
    expect(find.text('row 20', skipOffstage: false), findsNothing);
  });

  testWidgets('permissionType is one permission', (tester) async {
    await show(tester, {
      'type': 'permissionPrompt',
      'permissionType': 'camera',
      'onDeny': add('{{event.denied}}'),
    });
    expect(find.text('camera'), findsOneWidget);
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();
    expect(log(), ['camera']);
  });

  group('accessibleWrapper', () {
    testWidgets('autoFocus alone moves the focus in', (tester) async {
      await show(tester, {
        'type': 'accessibleWrapper',
        'autoFocus': true,
        'child': {'type': 'textField', 'label': 'Name'},
      });
      await tester.pumpAndSettle();
      expect(
          tester
              .state<EditableTextState>(find.byType(EditableText))
              .widget
              .focusNode
              .hasFocus,
          isTrue);
    });

    testWidgets('the message is announced once, not on every redraw',
        (tester) async {
      final said = <Object?>[];
      tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility,
              (message) async {
        if (message is Map && message['type'] == 'announce') {
          said.add((message['data'] as Map)['message']);
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
              SystemChannels.accessibility, null));
      await show(tester, {
        'type': 'accessibleWrapper',
        'announceNavigation': true,
        'navigationMessage': 'Orders',
        'child': {'type': 'text', 'text': '{{n}}'},
      }, state: {
        'n': 1
      });
      await tester.pumpAndSettle();
      runtime.stateManager.set('n', 2);
      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
      expect(said, ['Orders']);
    });
  });

  group('batch', () {
    Map<String, dynamic> batch(Map<String, dynamic> extra) => {
          'type': 'button',
          'label': 'go',
          'onTap': {
            'type': 'batch',
            'actions': [
              {'type': 'tool', 'tool': 'slow', 'onSuccess': add('slow')},
              add('quick'),
            ],
            ...extra,
          },
        };

    for (final (extra, expected) in [
      (<String, dynamic>{}, ['slow', 'quick']),
      (<String, dynamic>{'sequential': true}, ['slow', 'quick']),
      (<String, dynamic>{'sequential': false}, ['quick', 'slow']),
      (<String, dynamic>{'parallel': true}, ['quick', 'slow']),
    ]) {
      testWidgets('$extra', (tester) async {
        await show(tester, batch(extra));
        await tester.tap(find.text('go'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(log(), expected);
      });
    }
  });

  group('notification', () {
    Map<String, dynamic> notice(Map<String, dynamic> extra) => {
          'type': 'button',
          'label': 'go',
          'onTap': {'type': 'notification', 'message': 'Saved', ...extra},
        };

    testWidgets('the action button runs onTap', (tester) async {
      await show(
          tester,
          notice({
            'action': {'label': 'Undo', 'onTap': add('undone')}
          }));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(log(), ['undone']);
    });

    testWidgets('position and duration read bindings', (tester) async {
      await show(tester, notice({'position': '{{at}}', 'duration': '{{for}}'}),
          state: {'at': 'center', 'for': 1234});
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      final bar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(bar.duration, const Duration(milliseconds: 1234));
      expect(tester.getCenter(find.text('Saved')).dy, closeTo(300, 40));
    });
  });
}
