// `client.*` as a document meets it (08 §8.5): anywhere a binding stands,
// under the declaration of its own page, and drawn again when the host's
// answer changes.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/client_binding_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/action_bench.dart';

class _Facts implements DeviceFactsPort {
  final Map<String, Object?> facts = {};
  final ValueNotifier<int> signal = ValueNotifier(0);
  final List<PermissionScope> scopes = [];

  void set(String name, Object? value) {
    facts[name] = value;
    signal.value++;
  }

  @override
  Object? fact(String name, PermissionScope scope) {
    scopes.add(scope);
    if (name.startsWith('env.') && scope.declaration?.systemInfo != true) {
      return null;
    }
    return facts[name];
  }

  @override
  Listenable get changes => signal;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _Net implements ConnectivityPort {
  @override
  final ValueNotifier<ConnectivityState> state =
      ValueNotifier(const ConnectivityState(online: true, networkType: 'wifi'));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

class _Brand extends ThemeExtension<_Brand> {
  const _Brand(this.success);
  final Color success;

  @override
  _Brand copyWith() => this;
  @override
  _Brand lerp(_Brand? other, double t) => this;
}

void main() {
  Map<String, dynamic> page(String text, {Map<String, dynamic>? permissions}) =>
      {
        'type': 'page',
        'title': 'P',
        if (permissions != null) 'permissions': permissions,
        'content': {'type': 'text', 'content': text},
      };

  Future<MCPUIRuntime> open(
      WidgetTester tester, Map<String, dynamic> definition,
      {RuntimeCapabilities parts = RuntimeCapabilities.none,
      ValueNotifier<ThemeData>? theme}) async {
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities = parts;
    await runtime.initialize(definition, useCache: false);
    addTearDown(runtime.destroy);
    // One widget for the document, so only what changes around it rebuilds.
    final document = runtime.buildUI();
    await tester.pumpWidget(ValueListenableBuilder<ThemeData>(
      valueListenable: theme ?? ValueNotifier(ThemeData.light()),
      builder: (_, data, child) => MaterialApp(
        theme: data,
        themeAnimationDuration: Duration.zero,
        home: Scaffold(body: child),
      ),
      child: document,
    ));
    await tester.pumpAndSettle();
    return runtime;
  }

  group('a client binding stands anywhere an expression does', () {
    final bench = ActionBench();
    setUp(() {
      bench.engine.clientBindingResolver
        ..hostFact = ((name, _) => name == 'userName' ? 'ada' : null)
        ..setHostTheme(ThemeData.dark());
    });

    for (final entry in {
      '{{client.userName}}': 'ada',
      '{{ client.userName }}': 'ada',
      'Hello {{client.userName}}!': 'Hello ada!',
      '{{client.userName}} {{client.userName}}': 'ada ada',
      "{{client.theme.mode == 'dark'}}": true,
      "{{client.theme.mode == 'dark' ? 'night' : 'day'}}": 'night',
      "{{client.workingDirectory ?? 'none'}}": 'none',
    }.entries) {
      test(entry.key, () {
        expect(bench.context.resolve<dynamic>(entry.key), entry.value);
      });
    }

    test("a document's own state under `client` is read as state", () {
      bench.state.set('client', {'name': 'Kim'});
      expect(bench.context.resolve<dynamic>('For {{client.name}}'), 'For Kim');
      expect(bench.context.resolve<dynamic>('{{client.name}}'), 'Kim');
    });
  });

  group('drawn again when it changes', () {
    testWidgets('a device fact', (tester) async {
      final facts = _Facts()..facts['userName'] = 'ada';
      await open(tester, page('user {{client.userName}}'),
          parts: RuntimeCapabilities(deviceFacts: facts));
      expect(find.text('user ada'), findsOneWidget);

      facts.set('userName', 'bob');
      await tester.pumpAndSettle();
      expect(find.text('user bob'), findsOneWidget);
    });

    testWidgets('the connectivity', (tester) async {
      final net = _Net();
      await open(tester, page('{{client.network.status}}/{{client.network.type}}'),
          parts: RuntimeCapabilities(connectivity: net));
      expect(find.text('online/wifi'), findsOneWidget);

      net.state.value =
          const ConnectivityState(online: true, networkType: 'cellular');
      await tester.pumpAndSettle();
      expect(find.text('online/cellular'), findsOneWidget);
    });

    testWidgets('the host theme', (tester) async {
      final theme = ValueNotifier(ThemeData.light());
      await open(tester, page('{{client.theme.mode}}'), theme: theme);
      expect(find.text('light'), findsOneWidget);

      theme.value = ThemeData.dark();
      await tester.pumpAndSettle();
      expect(find.text('dark'), findsOneWidget);
    });

    testWidgets('the orientation', (tester) async {
      tester.view.physicalSize = const Size(600, 1000);
      addTearDown(tester.view.reset);
      await open(tester, page('{{client.orientation}}'));
      expect(find.text('portrait'), findsOneWidget);

      tester.view.physicalSize = const Size(1000, 600);
      await tester.pumpAndSettle();
      expect(find.text('landscape'), findsOneWidget);
    });

    testWidgets('a part set later replaces the one followed', (tester) async {
      final first = _Facts()..facts['userName'] = 'ada';
      final second = _Facts()..facts['userName'] = 'bob';
      final runtime = await open(tester, page('{{client.userName}}'),
          parts: RuntimeCapabilities(deviceFacts: first));
      runtime.engine.capabilities = RuntimeCapabilities(deviceFacts: second);
      await tester.pumpAndSettle();
      expect(find.text('bob'), findsOneWidget);
      // ignore: invalid_use_of_protected_member
      expect(first.signal.hasListeners, isFalse);

      await runtime.destroy();
      // ignore: invalid_use_of_protected_member
      expect(second.signal.hasListeners, isFalse);
    });
  });

  testWidgets('a fact is asked for under the declaration of its page',
      (tester) async {
    final facts = _Facts()..facts['env.HOME'] = '/home/ada';
    final runtime = MCPUIRuntime();
    runtime.engine.capabilities = RuntimeCapabilities(deviceFacts: facts);
    await runtime.initialize({
      'type': 'application',
      'title': 'A',
      'version': '1.0.0',
      'initialRoute': '/open',
      'routes': {'/open': 'ui://open', '/closed': 'ui://closed'},
    }, useCache: false, pageLoader: (route) async {
      return page('home {{client.env.HOME}}',
          permissions: route.contains('open')
              ? {
                  'system': {'info': true}
                }
              : null);
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(home: runtime.buildUI()));
    await tester.pumpAndSettle();
    expect(find.text('home /home/ada'), findsOneWidget);
    expect(facts.scopes.last.declaration?.systemInfo, isTrue);
  });

  group('host theme tokens', () {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF336699));
    late ClientBindingResolver resolver;
    setUp(() {
      final theme = ThemeData(
          colorScheme: scheme,
          extensions: const [_Brand(Color(0xFF00AA11))]);
      // As `Theme.of` hands it over, with the sizes of the script in use.
      resolver = ClientBindingResolver()
        ..setHostTheme(ThemeData.localize(
            theme, theme.typography.geometryThemeFor(ScriptCategory.englishLike)));
    });

    String hex(Color color) =>
        '#${color.toARGB32().toRadixString(16).substring(2)}';
    Object? read(String path) => resolver.resolve('{{client.theme.$path}}');

    test('the flat slots and the roles', () {
      expect(read('onSurface'), hex(scheme.onSurface));
      for (final (role, color) in [
        ('primary', scheme.primary),
        ('onPrimaryContainer', scheme.onPrimaryContainer),
        ('tertiary', scheme.tertiary),
        ('surfaceContainerHigh', scheme.surfaceContainerHigh),
        ('surfaceVariant', scheme.surfaceContainerHighest),
        ('outlineVariant', scheme.outlineVariant),
        ('inverseSurface', scheme.inverseSurface),
        ('scrim', scheme.scrim),
      ]) {
        expect(read('color.$role'), hex(color), reason: role);
      }
    });

    test('a role Material does not have comes from a host extension', () {
      expect(read('success'), '#00aa11');
      expect(read('color.success'), '#00aa11');
      expect(read('warning'), isNull);
      expect(read('muted'), isNull);
    });

    test('a type role is a text style', () {
      final style = read('typography.bodyLarge') as Map;
      expect(style['fontSize'], 16.0);
      expect(style['fontWeight'], 400);
      expect(read('typography.bodyLarge.fontSize'), 16.0);
      expect(read('typography.nothing'), isNull);
    });
  });

  testWidgets('client.locale is a language tag from 1.5', (tester) async {
    tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    expect(
        ActionBench().context.resolve<dynamic>(
            '{{client.locale}} {{runtime.locale}}'),
        'en-US en-US');
    expect(
        ActionBench(version: '1.4')
            .context
            .resolve<dynamic>('{{client.locale}}'),
        'en_US');
  });
}
