// What `client://` reads and writes answer in a browser.
//
// A browser has no file system to reach. The refusal names itself with the
// code the client actions use (spec 08 §8.2.5), so a host tells "this
// platform has no such resource" from "the file is not there".

import 'package:flutter_mcp_ui_runtime/src/client_resources/client_resource_resolver.dart';
import 'package:flutter_mcp_ui_runtime/src/platform/host_platform.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/built_in_calls.dart';

void main() {
  late ClientResourceResolver resolver;

  setUp(() {
    resolver = builtInResolver()
      ..setWorkingDirectory('/workspace')
      ..tempDirectory = '/tmp';
    HostPlatform.override(name: 'web');
  });

  tearDown(HostPlatform.clearOverride);

  for (final scheme in const ['file', 'workspace', 'temp']) {
    test('reading client://$scheme is refused as UNSUPPORTED', () async {
      final result = await resolver.resolve('client://$scheme/a.txt');

      expect(result.success, isFalse);
      expect(result.error, contains('not supported on web'));
      expect(result.errorCode, 'UNSUPPORTED');
    });

    test('writing client://$scheme is refused as UNSUPPORTED', () async {
      final result = await resolver.write('client://$scheme/a.txt', 'x');

      expect(result.success, isFalse);
      expect(result.error, contains('not supported on web'));
      expect(result.errorCode, 'UNSUPPORTED');
    });
  }

  test('a failure of another kind carries no code', () async {
    final result = await resolver.resolve('not-a-client-uri');

    expect(result.success, isFalse);
    expect(result.errorCode, isNull);
  });
}
