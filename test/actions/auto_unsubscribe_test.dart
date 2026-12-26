import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// `autoUnsubscribe` ends a subscription with the page that made it (04
/// §4.5); without it the subscription outlives the page.
void main() {
  Map<String, dynamic> nav(String action, [String? route]) => {
        'type': 'navigation',
        'action': action,
        if (route != null) 'route': route,
      };

  Future<List<String>> walk(WidgetTester tester, Object? auto) async {
    final ended = <String>[];
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'application',
      'title': 'a',
      'version': '1.0.0',
      'initialRoute': '/',
      'routes': {'/': 'ui://home', '/live': 'ui://live'},
    }, pageLoader: (uri) async => uri == 'ui://home'
        ? {
            'type': 'page',
            'content': {
              'type': 'button',
              'label': 'go',
              'onTap': nav('push', '/live')
            },
          }
        : {
            'type': 'page',
            'lifecycle': {
              'onInit': [
                {
                  'type': 'resource',
                  'action': 'subscribe',
                  'uri': 'data://temperature',
                  'binding': 'app.t',
                  if (auto != null) 'autoUnsubscribe': auto,
                }
              ]
            },
            'content': {
              'type': 'button',
              'label': 'back',
              'onTap': nav('pop')
            },
          });
    await tester.pumpWidget(MaterialApp(
        home: runtime.buildUI(
      onResourceSubscribe: (uri, binding) async {},
      onResourceUnsubscribe: (uri) async => ended.add(uri),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(ended, isEmpty);
    await tester.tap(find.text('back'));
    await tester.pumpAndSettle();
    final seen = [...ended];
    await tester.pumpWidget(const SizedBox());
    await runtime.destroy();
    return seen;
  }

  testWidgets('true: released as the page goes', (tester) async {
    expect(await walk(tester, true), ['data://temperature']);
  });

  testWidgets('omitted: kept', (tester) async {
    expect(await walk(tester, null), isEmpty);
  });
}
