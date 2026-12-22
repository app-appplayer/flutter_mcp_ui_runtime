// Constructing a runtime reads no store: the stored permission decisions are
// read when a status, a prompt or a channel first needs them. A runtime only
// constructed inside a widget test must leave the tests after it able to
// initialize.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final page = <String, dynamic>{
    'type': 'page',
    'content': {'type': 'text', 'content': 'x'},
  };
  testWidgets('a widget test that only constructs a runtime', (tester) async {
    MCPUIRuntime();
    await tester.pumpWidget(const MaterialApp(home: Text('x')));
  });
  test('init with cache', () async {
    await MCPUIRuntime().initialize(page).timeout(const Duration(seconds: 5));
  });
}
