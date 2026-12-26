import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// The host draws the application at another place of its tree: the open page,
/// the text being typed and the scroll position stay as they were.
void main() {
  Widget spot(List<Widget> children) => Expanded(child: Column(children: children));
  Widget fill(Widget child) => Expanded(child: child);
  const row = Text('row');

  final moves = <String, List<Widget Function(Widget)>>{
    'wrapped': [(ui) => ui, (ui) => Column(children: [fill(ui), row])],
    'unwrapped': [(ui) => Column(children: [fill(ui), row]), (ui) => ui],
    'to a later sibling': [
      (ui) => Column(children: [fill(ui), row]),
      (ui) => Column(children: [row, row, fill(ui)]),
    ],
    'to an earlier sibling': [
      (ui) => Column(children: [row, row, fill(ui)]),
      (ui) => Column(children: [fill(ui), row]),
    ],
    'to a parent built after': [
      (ui) => Column(children: [spot([fill(ui)]), spot([row])]),
      (ui) => Column(children: [spot([row]), spot([fill(ui)])]),
    ],
    // The new widget is built while the old one still stands.
    'to a parent built before': [
      (ui) => Column(children: [spot([row]), spot([fill(ui)])]),
      (ui) => Column(children: [spot([fill(ui)]), spot([row])]),
    ],
  };

  Map<String, dynamic> definition(String version, bool tabs) => {
        'type': 'application',
        'title': 'a',
        'version': version,
        'initialRoute': '/',
        'routes': {'/': 'ui://a', '/b': 'ui://b'},
        if (tabs)
          'navigation': {
            'type': 'tabs',
            'items': [
              {'title': 'One', 'route': '/'},
              {'title': 'Two', 'route': '/b'},
            ],
          },
        'dashboard': {
          'content': {'type': 'text', 'content': 'card'},
        },
      };

  final inner = {
    'type': 'page',
    'content': {
      'type': 'singleChildScrollView',
      'child': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {'type': 'text', 'content': 'INNER'},
          {'type': 'textInput', 'label': 'name'},
          for (var i = 0; i < 80; i++) {'type': 'text', 'content': 'line $i'},
        ],
      },
    },
  };

  for (final version in ['1.4', '1.5']) {
    for (final tabs in [false, true]) {
      for (final beside in [false, true]) {
        for (final keyed in [false, true]) {
          for (final MapEntry(key: name, value: places) in moves.entries) {
            testWidgets(
                '$name, $version, tabs $tabs, dashboard $beside, keyed $keyed',
                (tester) async {
              final runtime = MCPUIRuntime();
              addTearDown(runtime.destroy);
              await runtime.initialize(definition(version, tabs),
                  pageLoader: (uri) async => uri == 'ui://b'
                      ? inner
                      : {
                          'type': 'page',
                          'content': {
                            'type': 'button',
                            'label': 'Go',
                            'onTap': {
                              'type': 'navigation',
                              'action': 'push',
                              'route': '/b',
                            },
                          },
                        });
              final key = GlobalKey();
              Widget host(Widget Function(Widget) place) {
                final ui =
                    KeyedSubtree(key: keyed ? key : null, child: runtime.buildUI());
                return MaterialApp(
                  home: beside
                      ? Row(children: [
                          Expanded(child: place(ui)),
                          SizedBox(width: 80, child: runtime.buildDashboard()),
                        ])
                      : place(ui),
                );
              }

              await tester.pumpWidget(host(places[0]));
              await tester.pumpAndSettle();
              await tester.tap(find.text('Go'));
              await tester.pumpAndSettle();
              await tester.enterText(find.byType(TextField), 'typed');
              await tester.pumpAndSettle();
              final scroll = find
                  .descendant(
                      of: find.byType(SingleChildScrollView),
                      matching: find.byType(Scrollable))
                  .first;
              double at() =>
                  tester.state<ScrollableState>(scroll).position.pixels;
              tester.state<ScrollableState>(scroll).position.jumpTo(30);
              await tester.pump();
              expect(at(), 30);

              await tester.pumpWidget(host(places[1]));
              expect(tester.takeException(), isNull);
              // In the very frame of the move, not after an empty one.
              expect(find.text('INNER'), findsOneWidget);
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              expect(find.text('INNER'), findsOneWidget);
              expect(find.text('typed'), findsOneWidget);
              expect(at(), 30);

              // And the application goes on working. A route of the tabs is a
              // tab, any other is a page above.
              if (tabs) {
                await tester.tap(find.text('One'));
              } else {
                final pages = runtime.engine.navigatorKey.currentState!;
                expect(pages.canPop(), isTrue);
                pages.pop();
              }
              await tester.pumpAndSettle();
              expect(find.text('Go'), findsOneWidget);
              expect(tester.takeException(), isNull);
            });
          }
        }
      }
    }
  }
}
