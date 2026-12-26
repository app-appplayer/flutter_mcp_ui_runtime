// A directory has no extension: where `file.read` names `extensions`,
// `client.listFiles` is held to `paths`, and lists the files of the declared
// extensions and every directory (spec 08 §8.4.2).

import 'dart:io';

import 'package:flutter_mcp_ui_runtime/src/host/document_scope.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_gate.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/file_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/core/constants/client_action_types.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/permission_checker.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
import 'package:flutter_mcp_ui_runtime/src/permissions/trust_level.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/host_parts/built_in_host_parts.dart';
import '../support/built_in_calls.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('list_ext_');
    File('${root.path}/a.txt').writeAsStringSync('a');
    File('${root.path}/b.JSON').writeAsStringSync('{}');
    File('${root.path}/c.bin').writeAsStringSync('c');
    Directory('${root.path}/sub').createSync();
  });

  tearDown(() => root.deleteSync(recursive: true));

  PermissionChecker checkerOf(List<String>? extensions) =>
      PermissionChecker(PermissionsConfig.fromJson({
        'file': {
          'read': {
            'paths': [root.path],
            if (extensions != null) 'extensions': extensions,
          },
        },
      }));

  test('a declared directory is admitted whatever extensions are named', () {
    final checker = checkerOf(['txt', 'json']);
    expect(
        checker.checkAction(
            ClientActionTypes.listFiles, {'path': root.path}).allowed,
        isTrue);
    expect(
        checker.checkAction(
            ClientActionTypes.listFiles, {'path': '${root.path}/sub'}).allowed,
        isTrue);
  });

  test('a directory outside the declared paths is refused', () {
    expect(
        checkerOf(['txt'])
            .checkAction(ClientActionTypes.listFiles, {'path': '/etc'}).allowed,
        isFalse);
  });

  test('a file of an undeclared extension is still refused to read', () {
    expect(
        checkerOf(['txt']).checkAction(
            ClientActionTypes.readFile, {'path': '${root.path}/c.bin'}).allowed,
        isFalse);
  });

  group('the listing', () {
    final executor = FileActionExecutor();

    Future<List<String>> names({List<String>? extensions}) async {
      // Which files are listed is the policy's: the stock files part under
      // the built-in policy, held to a declaration naming [extensions].
      final policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
      final action = <String, dynamic>{'path': root.path};
      final request = hostActionOf(HostOperation(
        ClientActionTypes.listFiles,
        category: ClientPermissions.fileRead,
        target: HostTarget(path: root.path),
        params: action,
        scope: DocumentScope.application(
          declaration: PermissionsConfig.fromJson({
            'file': {
              'read': {
                'paths': [root.path],
                if (extensions != null) 'extensions': extensions,
              },
            },
          }),
        ),
      ));
      final result = await executor.listFiles(
          action, BuiltInHostParts.all(policy: policy).files, request);
      expect(result.success, isTrue, reason: '${result.error}');
      final files = (result.data as Map)['files'] as List;
      return files.map((file) => (file as Map)['name'] as String).toList()
        ..sort();
    }

    test('shows the files of the declared extensions and every directory',
        () async {
      expect(await names(extensions: ['.txt', 'json']),
          ['a.txt', 'b.JSON', 'sub']);
    });

    test('shows everything where no extensions are declared', () async {
      expect(await names(), ['a.txt', 'b.JSON', 'c.bin', 'sub']);
      expect(await names(extensions: const []),
          ['a.txt', 'b.JSON', 'c.bin', 'sub']);
    });
  });
}
