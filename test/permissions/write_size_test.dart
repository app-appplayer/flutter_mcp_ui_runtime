// `maxSize` limits the bytes one write carries (spec 08 §8.4.2), whatever
// form the content arrives in.

import 'dart:convert';

import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_checker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final checker = PermissionChecker(PermissionsConfig.fromJson({
    'file': {
      'write': {
        'paths': ['/out'],
        'maxSize': '1KB',
      },
    },
  }));

  bool admits(dynamic content, {String? encoding}) =>
      checker.checkAction(ClientActionTypes.writeFile, {
        'path': '/out/a.bin',
        'content': content,
        if (encoding != null) 'encoding': encoding,
      }).allowed;

  test('text is measured under its encoding, not by its characters', () {
    // 400 characters, 1200 bytes of UTF-8.
    expect(admits('가' * 400), isFalse);
    expect(admits('가' * 300), isTrue);
    expect(admits('a' * 1024), isTrue);
    expect(admits('a' * 1025), isFalse);
  });

  test('base64 content is measured by the bytes it encodes', () {
    // 900 bytes are 1200 characters of base64.
    expect(
        admits(base64.encode(List.filled(900, 7)), encoding: 'base64'), isTrue);
    expect(admits(base64.encode(List.filled(1025, 7)), encoding: 'base64'),
        isFalse);
  });

  test('bytes are measured as they are', () {
    expect(admits(List<int>.filled(1024, 7)), isTrue);
    expect(admits(List<int>.filled(1025, 7)), isFalse);
  });
}
