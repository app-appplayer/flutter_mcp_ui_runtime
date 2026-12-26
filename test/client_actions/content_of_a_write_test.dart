// What a write in a document puts in a file or on the clipboard (04 §4.12.3,
// §4.12.7), from the press of a button to the host's part.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class _Clipboard implements ClipboardPort {
  _Clipboard(this.wrote);
  final List<String> wrote;

  @override
  Future<String?> read(HostRequest request) async => null;

  @override
  Future<void> write(HostRequest request, String text) async =>
      wrote.add(text);
}

class _Files implements FilePort {
  _Files(this.wrote);
  final List<String> wrote;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);

  @override
  Future<FileStat> stat(HostRequest request) async =>
      const FileStat(exists: false);

  @override
  Future<void> write(HostRequest request, Uint8List bytes,
          {bool append = false, bool createDirectory = true}) async =>
      wrote.add(utf8.decode(bytes));

  @override
  Future<SaveLocation?> pickSaveLocation(HostRequest request, Uint8List bytes,
          {String? suggestedName,
          List<String>? extensions,
          String? title}) async =>
      const SaveLocation('/data/chosen.json');
}

void main() {
  for (final version in ['1.5', '1.4']) {
    for (final (action, params) in [
      ('client.clipboard', {'action': 'write'}),
      ('client.writeFile', {'path': '/data/a.json'}),
      ('client.saveFile', {'fileName': 'a.json'}),
    ]) {
      Future<(List<String>, Object?)> press(
          WidgetTester tester, Object content) async {
        final wrote = <String>[];
        final runtime = MCPUIRuntime();
        runtime.engine.capabilities = RuntimeCapabilities(
            clipboard: _Clipboard(wrote), files: _Files(wrote));
        addTearDown(runtime.dispose);
        await runtime.initialize({
          'type': 'page',
          'version': version,
          'state': {
            'initial': {'code': '-'},
          },
          'content': {
            'type': 'button',
            'label': 'write',
            'click': {
              'type': action,
              'params': {...params, 'content': '{{held}}'},
              'onError': {
                'type': 'state',
                'action': 'set',
                'binding': 'code',
                'value': '{{event.code}}',
              },
            },
          },
        }, useCache: false);
        runtime.stateManager.set('held', content);
        await tester.pumpWidget(
            MaterialApp(home: Scaffold(body: runtime.buildUI())));
        await tester.pumpAndSettle();
        await tester.tap(find.text('write'));
        await tester.pumpAndSettle();
        return (wrote, runtime.stateManager.get<Object?>('code'));
      }

      testWidgets('$action writes an object, an array and text in $version',
          (tester) async {
        for (final (content, text) in [
          ({'a': 1}, '{"a":1}'),
          (<Object?>[1, 'two'], '[1,"two"]'),
          ('as it is', 'as it is'),
        ]) {
          final (wrote, code) = await press(tester, content);
          expect(code, '-');
          expect(wrote, [text]);
        }
      });

      testWidgets('$action writes nothing JSON has no form for in $version',
          (tester) async {
        final (wrote, code) = await press(tester, {'at': Object()});
        expect(code, 'INVALID_CONTENT');
        expect(wrote, isEmpty);
      });
    }
  }
}
