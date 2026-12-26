// Every failure is handed to the host, whether or not the document handles
// it, and names the scope it came from (06 §6.6.7).

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

class _Failures implements FailureSink {
  final List<HostFailure> told = [];

  @override
  void report(HostFailure failure) => told.add(failure);
}

void main() {
  late _Failures failures;

  setUp(() => failures = _Failures());

  Future<void> show(WidgetTester tester, Map<String, dynamic> content,
      {RuntimeCapabilities? parts}) async {
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities =
        (parts ?? RuntimeCapabilities.none).copyWith(failures: failures);
    runtime.engine.actionHandler.serverId = 'app';
    await runtime.initialize(
        {'type': 'page', 'version': '1.5', 'content': content},
        useCache: false);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    addTearDown(runtime.dispose);
  }

  void expectOne(String action, String? code) {
    expect(failures.told.map((failure) => failure.action), [action]);
    final failure = failures.told.single;
    expect(failure.code, code);
    expect(failure.scope.serverId, 'app');
    expect(failure.scope.dslVersion, '1.5');
  }

  for (final (type, extra) in [
    ('mediaPlayer', {'src': 'https://a.example/a.mp3', 'mediaType': 'audio'}),
    ('webView', {'url': 'https://a.example'}),
  ]) {
    testWidgets('$type with nothing to draw it', (tester) async {
      await show(tester, {'type': type, ...extra});
      expectOne(type, 'UNSUPPORTED');
    });
  }

  for (final type in ['map', 'lottieAnimation']) {
    testWidgets('$type with no part', (tester) async {
      await show(tester, {
        'type': type,
        'src': 'https://a.example/a.json',
        'center': {'lat': 1, 'lng': 1},
      });
      expect(failures.told.single.code, 'UNSUPPORTED');
      expect(failures.told.single.handledByDocument, isFalse);
    });
  }

  testWidgets('a surface that reports an error', (tester) async {
    await show(tester, {
      'type': 'webView',
      'url': 'https://a.example',
    },
        parts: RuntimeCapabilities(
            webViewBuilder: (context, properties, events, assets) => Builder(
                builder: (_) => TextButton(
                    onPressed: () =>
                        events.emit('onError', {'message': 'tls failed'}),
                    child: const Text('fail')))));
    await tester.tap(find.text('fail'));
    await tester.pump();
    expect(failures.told.single.message, 'tls failed');
  });

  group('an image', () {
    testWidgets('that cannot be read, once however often it is redrawn',
        (tester) async {
      await show(tester, {
        'type': 'image',
        'src': 'data:image/png;base64,${base64Encode([1, 2, 3])}',
        'width': 10,
        'height': 10,
      });
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expectOne('image', 'FAILED');
    });

    testWidgets('of a form this runtime cannot load, with a fallback',
        (tester) async {
      await show(tester, {
        'type': 'image',
        'src': 'bundle://a.png',
        'fallback': {'type': 'text', 'content': 'instead'},
      });
      expect(find.text('instead'), findsOneWidget);
      expectOne('image', 'UNSUPPORTED');
      expect(failures.told.single.handledByDocument, isTrue);
    });

    testWidgets('that is a broken vector', (tester) async {
      await show(tester, {
        'type': 'image',
        'src': 'data:image/svg+xml;base64,${base64Encode(utf8.encode('<no'))}',
        'width': 10,
        'height': 10,
        'fallback': {'type': 'text', 'content': 'instead'},
      });
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      await tester.pump();
      expect(find.text('instead'), findsOneWidget);
      expectOne('image', 'FAILED');
      expect(tester.takeException(), isNull);
    });

    testWidgets('whose source is not there yet is no failure',
        (tester) async {
      await show(tester, {'type': 'image', 'src': '{{later}}'});
      expect(failures.told, isEmpty);
    });
  });

  test('a definition that is rejected', () async {
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities = RuntimeCapabilities(failures: failures);
    await expectLater(
        runtime.initialize({'type': 'nothing', 'version': '1.5'},
            useCache: false),
        throwsA(anything));
    expect(failures.told.single.action, 'definition.load');
    expect(failures.told.single.code, 'INVALID_PARAMS');
    expect(failures.told.single.scope.dslVersion, '1.5');
  });
}
