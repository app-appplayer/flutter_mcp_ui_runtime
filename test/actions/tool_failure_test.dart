// What a document hears of a tool that failed (04 §4.2): `event.code`,
// `event.message` and `event.details`, whatever shape the failure came in.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> wire(Object? body) => {
      'content': [
        {'type': 'text', 'text': body is String ? body : jsonEncode(body)}
      ],
      'isError': true,
    };

Map<String, dynamic> set(String binding, Object? value) => {
      'type': 'state',
      'action': 'set',
      'binding': binding,
      'value': value,
    };

void main() {
  const denied = {
    'code': 'PERMISSION_DENIED',
    'message': 'no',
    'details': {'scope': 'ble'},
  };

  final failures = <String, (Object? Function(), List<Object?>)>{
    'a body with a code': (
      () => wire(denied),
      ['PERMISSION_DENIED', 'no', 'ble']
    ),
    'an error object in the body': (
      () => wire({'error': denied}),
      ['PERMISSION_DENIED', 'no', 'ble']
    ),
    'a body with no code': (() => wire({'message': 'no'}), [null, 'no', null]),
    'a text': (() => wire('went wrong'), [null, 'went wrong', null]),
    'no content': (
      () => {'content': <Object?>[], 'isError': true},
      [null, 'Tool execution failed', null]
    ),
    'the envelope': (
      () => {'success': false, 'error': denied},
      ['PERMISSION_DENIED', 'no', 'ble']
    ),
    'the envelope with a text': (
      () => {'success': false, 'error': 'no', 'code': 'BUSY'},
      ['BUSY', 'no', null]
    ),
    'an error the host threw': (
      () => throw const HostError('NOT_FOUND', 'gone', details: {'scope': 'x'}),
      ['NOT_FOUND', 'gone', 'x']
    ),
  };

  final button = {
    'type': 'button',
    'label': 'go',
    'click': {
      'type': 'tool',
      'tool': 'act',
      'onSuccess': set('ran', 'success'),
      'onError': {
        'type': 'batch',
        'actions': [
          set('ran', 'error'),
          set('code', '{{event.code}}'),
          set('message', '{{event.message}}'),
          set('scope', '{{event.details.scope}}'),
        ],
      },
    },
  };

  for (final version in ['1.4', '1.5']) {
    for (final MapEntry(:key, value: (answer, expected))
        in failures.entries) {
      testWidgets('in $version $key', (tester) async {
        final runtime = MCPUIRuntime();
        await tester.runAsync(() => runtime.initialize(
            {'type': 'page', 'version': version, 'content': button},
            useCache: false));
        await tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: runtime.buildUI(
                    onToolCall: (String name, _) async => answer()))));
        await tester.pumpAndSettle();
        await tester.tap(find.text('go'));
        await tester.pumpAndSettle();
        final state = runtime.stateManager;
        expect(state.get<Object?>('ran'), 'error');
        expect([
          state.get<Object?>('code'),
          state.get<Object?>('message'),
          state.get<Object?>('scope'),
        ], expected);
        await tester.runAsync(runtime.destroy);
      });
    }

    testWidgets('in $version a tool on another origin', (tester) async {
      final runtime = MCPUIRuntime();
      await tester.runAsync(() => runtime.initialize({
            'type': 'page',
            'version': version,
            'content': {
              'type': 'view',
              'source': {
                r'$ref': 'ui://app',
                'from': {'connection': 'device-1'},
              },
            },
          }, useCache: false));
      runtime.registerDefinitionResolver((uri, origin) async => {
            'type': 'page',
            'version': version,
            'content': {
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                button,
                {'type': 'text', 'content': '{{ran}} {{code}} {{message}}'},
              ],
            },
          });
      runtime.registerOriginToolCaller((_, __, ___) async => wire(denied));
      await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: runtime.buildUI())));
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.text('error PERMISSION_DENIED no'), findsOneWidget);
      await tester.runAsync(runtime.destroy);
    });
  }
}
