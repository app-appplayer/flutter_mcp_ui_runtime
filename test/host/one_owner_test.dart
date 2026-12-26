// Each question between a document and the host has one owner in the source:
// who builds a request, who names a scope, who calls a part, who tells the
// host of a failure, and who knows what a version decides.

@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final root = Directory('lib/src');
  final sources = {
    for (final file in root.listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.dart'))
        file.path
            .substring(root.path.length + 1)
            .replaceAll(r'\', '/'): file.readAsLinesSync(),
  };

  /// The files of [pattern] outside [owners], comments aside.
  List<String> elsewhere(Pattern pattern, List<String> owners) => [
        for (final MapEntry(key: path, value: lines) in sources.entries)
          if (!owners.any(path.startsWith))
            for (final (at, line) in lines.indexed)
              if (!line.trimLeft().startsWith('//') && line.contains(pattern))
                '$path:${at + 1}: ${line.trim()}',
      ];

  // The standard policy stands on the host's side of the gate.
  const hostSide = ['host/built_in/', 'permissions/'];

  test('the source is there to be searched', () {
    expect(sources, contains('host/host_gate.dart'));
  });

  test('a request is built by the gate', () {
    expect(
        elsewhere(RegExp(r'(?<![\w.])HostRequest\('),
            ['host/host_gate.dart', 'host/host_parts.dart', ...hostSide]),
        isEmpty);
  });

  test('a scope is named by DocumentScope', () {
    expect(
        elsewhere(RegExp(r'(?<!\w)PermissionScope\('),
            ['host/document_scope.dart', 'host/host_parts.dart', ...hostSide]),
        isEmpty);
  });

  test('what takes an action or a channel whole is asked by the gate', () {
    expect(
        elsewhere(RegExp(r'\.?(clientActions|clientChannels)\s*\['),
            ['host/host_gate.dart']),
        isEmpty);
    expect(elsewhere(RegExp(r'\.confirm\(request'), ['host/host_gate.dart']),
        isEmpty);
  });

  test('the host hears of a failure through FailureReporter', () {
    expect(
        elsewhere(RegExp(r'\.failures(?!\w)|(?<!\w)HostFailure\('), [
          'host/failure_reporter.dart',
          'host/host_parts.dart',
          'capabilities/runtime_capabilities.dart',
        ]),
        isEmpty);
  });

  test('what a version decides is a DslRule', () {
    expect(elsewhere('isAtLeast(', const []), isEmpty);
  });
}
