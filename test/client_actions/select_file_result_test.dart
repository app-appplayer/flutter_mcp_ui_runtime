import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class _Files implements FilePort {
  @override
  Future<List<PickedFile>> pick(
          HostRequest request, FilePickOptions options) async =>
      const [
        PickedFile(name: 'a.txt', path: '/a.txt', size: 1),
        PickedFile(name: 'b.txt', path: '/b.txt', size: 2),
      ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What `client.selectFile` hands its document (04 §4.12.1).
void main() {
  for (final (multiple, read) in [
    (false, '{{event.path}}'),
    (true, '{{event.value[0].path}}'),
  ]) {
    testWidgets('multiple: $multiple reads $read', (tester) async {
      final runtime = MCPUIRuntime();
      addTearDown(runtime.destroy);
      runtime.engine.capabilities = RuntimeCapabilities(files: _Files());
      await runtime.initialize({
        'type': 'page',
        'version': '1.5',
        'content': {
          'type': 'button',
          'label': 'pick',
          'onTap': {
            'type': 'client.selectFile',
            'params': {'multiple': multiple},
            'onSuccess': {
              'type': 'state',
              'action': 'set',
              'binding': 'path',
              'value': read,
            },
          },
        },
      });
      await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();
      expect(runtime.stateManager.get<Object?>('path'), '/a.txt');
    });
  }
}
