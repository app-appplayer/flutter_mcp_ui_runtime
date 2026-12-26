import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// One runtime shown by two widgets of the host at once: the one that
/// appeared last decides, and what stays takes over when it is gone.
void main() {
  final definition = {
    'type': 'application',
    'title': 'a',
    'initialRoute': '/',
    'routes': {'/': 'ui://home'},
    'dashboard': {
      'content': {'type': 'text', 'content': 'card'},
    },
  };

  final page = {
    'type': 'page',
    'content': {'type': 'text', 'content': 'home'},
  };

  Future<MCPUIRuntime> start(WidgetTester tester,
      [Map<String, dynamic>? other]) async {
    final runtime = MCPUIRuntime();
    addTearDown(runtime.destroy);
    await runtime.initialize(other ?? definition,
        pageLoader: (uri) async => {
              'type': 'page',
              'content': {'type': 'text', 'content': 'home'},
            });
    return runtime;
  }

  Future<void> show(WidgetTester tester, List<Widget> shown) async {
    await tester.pumpWidget(MaterialApp(
        home: Column(children: [for (final it in shown) Expanded(key: it.key, child: it)])));
    await tester.pump();
    await tester.pump();
  }

  Widget full(MCPUIRuntime runtime, String key,
          {ValueNotifier<Brightness>? brightness, VoidCallback? onExit}) =>
      KeyedSubtree(
          key: ValueKey(key),
          child: runtime.buildUI(hostBrightness: brightness, onExit: onExit));

  Widget card(MCPUIRuntime runtime, String key,
          {ValueNotifier<Brightness>? brightness, VoidCallback? onExit}) =>
      KeyedSubtree(
          key: ValueKey(key),
          child: runtime.buildDashboard(
              hostBrightness: brightness, onExit: onExit)!);

  for (final (name, build, inFull) in [
    ('page', full, page),
    ('dashboard', card, definition)
  ]) {
    testWidgets('$name: the brightness of the host stays', (tester) async {
      // An application has one navigator, so it is in full once; a page may
      // be twice.
      final runtime = await start(tester, inFull);
      final host = ValueNotifier(Brightness.dark);
      String mode() => runtime.engine.themeManager.effectiveMode;
      final first = build(runtime, 'a', brightness: host);
      final second = full(runtime, 'b', brightness: host);
      await show(tester, [first]);
      expect(mode(), 'dark');
      await show(tester, [first, second]);
      expect(mode(), 'dark');
      await show(tester, [second]);
      expect(tester.takeException(), isNull);
      expect(mode(), 'dark');
      host.value = Brightness.light;
      await tester.pump();
      expect(mode(), 'light');
      host.value = Brightness.dark;
      await show(tester, []);
      expect(tester.takeException(), isNull);
      expect(mode(), 'light', reason: 'nothing shows it');
    });
  }

  testWidgets('each its own brightness', (tester) async {
    final runtime = await start(tester);
    final below = ValueNotifier(Brightness.light);
    final above = ValueNotifier(Brightness.dark);
    String mode() => runtime.engine.themeManager.effectiveMode;
    final a = card(runtime, 'a', brightness: below);
    await show(tester, [a]);
    expect(mode(), 'light');
    await show(tester, [a, full(runtime, 'b', brightness: above)]);
    expect(tester.takeException(), isNull);
    expect(mode(), 'dark');
    below.value = Brightness.dark;
    below.value = Brightness.light;
    await tester.pump();
    expect(mode(), 'dark', reason: 'the one below is not the front');
    await show(tester, [a]);
    expect(tester.takeException(), isNull);
    expect(mode(), 'light');
  });

  testWidgets('replaced in one frame, still followed', (tester) async {
    final runtime = await start(tester);
    final host = ValueNotifier(Brightness.dark);
    await show(tester, [full(runtime, 'a', brightness: host)]);
    await show(tester, [full(runtime, 'b', brightness: host)]);
    expect(runtime.engine.themeManager.effectiveMode, 'dark');
    host.value = Brightness.light;
    expect(runtime.engine.themeManager.effectiveMode, 'light');
  });

  testWidgets('callbacks go back to the one that stays', (tester) async {
    final runtime = await start(tester);
    final heard = <String>[];
    final a = card(runtime, 'a', onExit: () => heard.add('a'));
    final b = full(runtime, 'b', onExit: () => heard.add('b'));
    void exit() => runtime.engine.actionHandler.onExit!();
    await show(tester, [a]);
    exit();
    await show(tester, [a, b]);
    exit();
    await show(tester, [a]);
    exit();
    expect(heard, ['a', 'b', 'a']);
  });

  testWidgets('and the theme around it', (tester) async {
    final runtime = await start(tester);
    Widget under(Brightness brightness, Widget child) =>
        Theme(key: child.key, data: ThemeData(brightness: brightness), child: child);
    Object? mode() => runtime.engine.bindingEngine.clientBindingResolver
        .resolvePath('theme.surface');
    final a = under(Brightness.light, card(runtime, 'a'));
    await show(tester, [a]);
    final before = mode();
    await show(tester, [a, under(Brightness.dark, full(runtime, 'b'))]);
    expect(mode(), isNot(before));
    await show(tester, [a]);
    expect(tester.takeException(), isNull);
    expect(mode(), before);
  });

  testWidgets('the pages move to the one that appears', (tester) async {
    final runtime = await start(tester, {
      'type': 'application',
      'title': 'a',
      'initialRoute': '/',
      'routes': {'/': 'ui://home', '/next': 'ui://next'},
    });
    final a = full(runtime, 'a');
    final b = full(runtime, 'b');
    await show(tester, [a]);
    await tester.pumpAndSettle();
    runtime.engine.navigatorKey.currentState!.pushNamed('/next');
    await tester.pumpAndSettle();
    final pages = runtime.engine.navigatorKey.currentState;
    await show(tester, [a, b]);
    expect(tester.takeException(), isNull);
    expect(find.text('home'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('b')), matching: find.text('home')),
        findsOneWidget);
    expect(runtime.engine.navigatorKey.currentState, same(pages));
    expect(pages!.canPop(), isTrue);
    await show(tester, [b]);
    expect(runtime.engine.navigatorKey.currentState, same(pages));
    // The one that stays draws the application when the later one is gone.
    await show(tester, [a, b]);
    await show(tester, [a]);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('one that is gone leaves its pages to one shown later',
      (tester) async {
    final runtime = await start(tester);
    await show(tester, [full(runtime, 'a')]);
    await show(tester, []);
    await show(tester, [full(runtime, 'b')]);
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
