// What an embedded document may do: what it declares itself, bounded by what
// the application around it holds, decided under its own origin (08 §8.8).

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Http implements HttpPort {
  final List<HostRequest> sent = [];

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) async {
    sent.add(request);
    return HttpAnswer(status: 200, body: Uint8List(0));
  }
}

class _Failures implements FailureSink {
  final List<HostFailure> told = [];

  @override
  void report(HostFailure failure) => told.add(failure);
}

Map<String, dynamic> _http(List<String> domains) => {
      'network.http': {'domains': domains},
    };

Map<String, dynamic> _button(String label, String url) => {
      'type': 'button',
      'label': label,
      'onTap': {
        'type': 'client.httpRequest',
        'url': url,
        'onSuccess': {
          'type': 'state',
          'action': 'set',
          'binding': 'result',
          'value': 'ok',
        },
        'onError': {
          'type': 'state',
          'action': 'set',
          'binding': 'result',
          'value': '{{event.code}}',
        },
      },
    };

void main() {
  late _Http http;
  late _Failures failures;
  late BuiltInPolicy policy;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    http = _Http();
    failures = _Failures();
    policy = BuiltInPolicy()..manager.trustLevel = TrustLevel.full;
  });

  Future<void> open(WidgetTester tester,
      {Map<String, dynamic>? outer,
      Map<String, dynamic>? inner,
      Map<String, dynamic> Function(String uri)? serve,
      String? innerVersion}) async {
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities = policy
        .over(RuntimeCapabilities(http: http))
        .copyWith(failures: failures);
    runtime.engine.actionHandler.serverId = 'app';
    await runtime.initialize({
      'type': 'page',
      'version': '1.5',
      if (outer != null) 'permissions': outer,
      'content': {
        'type': 'linear',
        'direction': 'vertical',
        'children': [
          {
            'type': 'text',
            'content': 'outer {{permissions.network.http.status}}',
          },
          {
            'type': 'view',
            'source': {
              r'$ref': 'ui://app',
              'from': {'connection': 'device-1'},
            },
          },
        ],
      },
    }, useCache: false);
    runtime.registerDefinitionResolver((uri, origin) async =>
          serve?.call(uri) ??
          {
            'type': 'page',
            if (innerVersion != null) 'version': innerVersion,
            if (inner != null) 'permissions': inner,
            'content': {
              'type': 'linear',
              'direction': 'vertical',
              'children': [
                _button('fetch', 'https://a.example/x'),
                {'type': 'text', 'content': 'result {{result}}'},
                {
                  'type': 'text',
                  'content': 'inner {{permissions.network.http.status}} '
                      '{{permissions.network.http}}',
                },
              ],
            },
          });
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    addTearDown(runtime.dispose);
  }

  Future<void> tap(WidgetTester tester) async {
    await tester.tap(find.text('fetch'));
    await tester.pumpAndSettle();
  }

  testWidgets('both declare it: the call goes out under the origin',
      (tester) async {
    await open(tester,
        outer: _http(['a.example']),
        inner: _http(['a.example']),
        innerVersion: '1.4');
    expect(find.text('outer granted'), findsOneWidget);
    expect(find.text('inner granted true'), findsOneWidget);
    await tap(tester);
    expect(find.text('result ok'), findsOneWidget);
    final scope = http.sent.single.scope;
    expect(scope.isEmbedded, isTrue);
    expect(scope.serverId, 'app');
    expect(scope.identity, 'app|origin:device-1');
    expect(scope.dslVersion, '1.4');
    expect(scope.embedder!.dslVersion, '1.5');
    expect(scope.enclosing, [scope.embedder!.declaration]);
    expect(scope.declaration, isNot(same(scope.embedder!.declaration)));
  });

  testWidgets('what the embedded document leaves out is not its to have',
      (tester) async {
    policy.manager.grant('network.http');
    await open(tester, outer: _http(['a.example']));
    expect(find.text('outer granted'), findsOneWidget);
    expect(find.text('inner unavailable false'), findsOneWidget);
    await tap(tester);
    expect(find.text('result PERMISSION_DENIED'), findsOneWidget);
    expect(http.sent, isEmpty);
  });

  testWidgets('what the application does not hold bounds it', (tester) async {
    await open(tester, inner: _http(['a.example']));
    expect(find.text('inner unavailable true'), findsOneWidget);
    await tap(tester);
    expect(find.text('result PERMISSION_DENIED'), findsOneWidget);
    expect(http.sent, isEmpty);
  });

  testWidgets('a host only one of the two names is not reached',
      (tester) async {
    await open(tester,
        outer: _http(['b.example']), inner: _http(['a.example']));
    await tap(tester);
    expect(http.sent, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await open(tester,
        outer: _http(['a.example']), inner: _http(['b.example']));
    await tap(tester);
    expect(http.sent, isEmpty);
    expect(failures.told.last.action, 'client.httpRequest');
    expect(failures.told.last.scope.isEmbedded, isTrue);
  });

  testWidgets('a revocation for one origin is that origin\'s',
      (tester) async {
    await open(tester,
        outer: _http(['a.example']), inner: _http(['a.example']));
    await policy.manager.inServer('app|origin:device-1',
        () => policy.manager.revokePermission('network.http'));
    await tester.pumpAndSettle();
    expect(find.text('outer granted'), findsOneWidget);
    expect(find.text('inner revoked true'), findsOneWidget);
    await tap(tester);
    expect(find.text('result PERMISSION_DENIED'), findsOneWidget);
  });

  testWidgets('a revocation for the application bounds what it embeds',
      (tester) async {
    await open(tester,
        outer: _http(['a.example']), inner: _http(['a.example']));
    await policy.manager
        .inServer('app', () => policy.manager.revokePermission('network.http'));
    await tester.pumpAndSettle();
    expect(find.text('outer revoked'), findsOneWidget);
    expect(find.text('inner unavailable true'), findsOneWidget);
    await tap(tester);
    expect(http.sent, isEmpty);
  });

  testWidgets('a view that cannot be resolved is told to the host',
      (tester) async {
    await open(tester, serve: (_) => throw StateError('gone'));
    expect(failures.told.single.action, 'view');
    expect(failures.told.single.message, contains('gone'));
    expect(failures.told.single.handledByDocument, isFalse);
    expect(failures.told.single.scope.serverId, 'app');
  });
}
