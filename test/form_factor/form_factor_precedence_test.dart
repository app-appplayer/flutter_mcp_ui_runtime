// §14.1.3: the active form factor is the page pin, else the application pin,
// else a scope the host placed above the runtime, else the window width —
// and `{{runtime.formFactor}}` reads the same answer.
import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _app(
        {String? appPin,
        Map<String, dynamic>? theme,
        Map<String, dynamic>? bp}) =>
    {
      'type': 'application',
      'title': 'ff',
      'version': '1.4',
      'initialRoute': '/',
      if (appPin != null) 'responsive': {'formFactor': appPin},
      if (theme != null) 'theme': theme,
      if (bp != null) 'breakpoints': bp,
      'routes': {'/': 'ui://pages/home'},
    };

Map<String, dynamic> _page({String? pin}) => {
      'type': 'page',
      if (pin != null) 'responsive': {'formFactor': pin},
      'content': {'type': 'text', 'content': 'ff={{runtime.formFactor}}'},
    };

Future<void> _pump(WidgetTester tester, Map<String, dynamic> def,
    {FormFactor? hostPin, String? pagePin}) async {
  tester.view.physicalSize = const Size(1300, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final runtime = MCPUIRuntime();
  await runtime.initialize(def, pageLoader: (uri) async => _page(pin: pagePin));
  addTearDown(runtime.destroy);
  final ui = runtime.buildUI();
  await tester.pumpWidget(
      hostPin == null ? ui : FormFactorScope(formFactor: hostPin, child: ui));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the window width decides when nothing pins', (tester) async {
    await _pump(tester, _app());
    expect(find.text('ff=large'), findsOneWidget);
  });

  testWidgets('a host scope above the runtime is kept', (tester) async {
    await _pump(tester, _app(), hostPin: FormFactor.embedded);
    expect(find.text('ff=embedded'), findsOneWidget,
        reason: 'the runtime used to cover the host pin with its own '
            'width-derived scope');
  });

  testWidgets('the application pin wins over the host', (tester) async {
    await _pump(tester, _app(appPin: 'compact'), hostPin: FormFactor.embedded);
    expect(find.text('ff=compact'), findsOneWidget);
  });

  testWidgets('the page pin wins over the application', (tester) async {
    await _pump(tester, _app(appPin: 'compact'), pagePin: 'expanded');
    expect(find.text('ff=expanded'), findsOneWidget);
  });

  testWidgets('`auto` leaves it to the next rung', (tester) async {
    await _pump(tester, _app(appPin: 'auto'),
        hostPin: FormFactor.medium, pagePin: 'auto');
    expect(find.text('ff=medium'), findsOneWidget);
  });

  testWidgets('a page document pins itself', (tester) async {
    // A page document renders into the host's own app.
    final runtime = MCPUIRuntime();
    await runtime.initialize({
      'type': 'page',
      'version': '1.4',
      'responsive': {'formFactor': 'compact'},
      'content': {'type': 'text', 'content': 'ff={{runtime.formFactor}}'},
    });
    addTearDown(runtime.destroy);
    await tester.pumpWidget(MaterialApp(
      home: FormFactorScope(
        formFactor: FormFactor.large,
        child: Scaffold(body: runtime.buildUI()),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('ff=compact'), findsOneWidget);
  });

  testWidgets('`theme.breakpoints` moves the width boundaries', (tester) async {
    // 1300 wide is `large` by default; starting `large` at 1400 makes it
    // `expanded`.
    await _pump(
        tester,
        _app(theme: {
          'breakpoints': {'large': 1400, 'extraLarge': 1800}
        }));
    expect(find.text('ff=expanded'), findsOneWidget);
  });

  testWidgets('application `breakpoints` wins per boundary over the theme',
      (tester) async {
    await _pump(
        tester,
        _app(theme: {
          'breakpoints': {'large': 1400}
        }, bp: {
          'expanded': 1350
        }));
    expect(find.text('ff=medium'), findsOneWidget,
        reason: 'expanded starts at 1350 from the app, so 1300 is medium');
  });

  testWidgets('a boundary left out keeps its default', (tester) async {
    await _pump(tester, _app(bp: {'compact': 0}));
    expect(find.text('ff=large'), findsOneWidget);
  });

  test('fromWidth with boundaries', () {
    expect(FormFactor.fromWidth(700, {'medium': 720}), FormFactor.compact);
    expect(FormFactor.fromWidth(700, {'medium': 'x'}), FormFactor.medium);
    expect(FormFactor.fromWidth(700), FormFactor.medium);
  });

  test('a document with a `responsive` block passes validation', () async {
    final runtime = MCPUIRuntime();
    await runtime.initialize(_app(appPin: 'expanded'),
        pageLoader: (uri) async => _page(pin: 'compact'));
    await runtime.destroy();
  });
}
