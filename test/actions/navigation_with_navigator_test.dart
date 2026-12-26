// `navigation.*` against a REAL navigator, and the confirmation dialog.
//
// The existing navigation tests run without a navigator attached, which is a
// legitimate case (a headless render reports that nothing moved) but it means
// the entire switch — push, replace, pop, popToRoot, pushAndClear, openApp,
// exitApp, setIndex — had never actually navigated anything. A document's
// buttons are mostly navigation, and the failure mode is a button that looks
// like it worked.
//
// The confirmation dialog in `ActionHandler.execute` was in the same state:
// the gate a `client.*` action passes through before it touches the machine,
// never once shown.

import 'package:flutter/material.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_result.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/default_widgets.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/host/host_parts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ActionHandler handler;
  late StateManager stateManager;

  setUp(() {
    handler = ActionHandler();
    stateManager = StateManager()..initialize(<String, dynamic>{});
    NavigationActionExecutor.clearOnExitCallback();
    NavigationActionExecutor.clearOnOpenAppCallback();
  });

  tearDown(() {
    NavigationActionExecutor.clearOnExitCallback();
    NavigationActionExecutor.clearOnOpenAppCallback();
  });

  RenderContext contextFor(BuildContext? buildContext) {
    final registry = WidgetRegistry();
    DefaultWidgets.registerAll(registry);
    final bindingEngine = BindingEngine();
    return RenderContext(
      renderer: Renderer(
        widgetRegistry: registry,
        bindingEngine: bindingEngine,
        actionHandler: handler,
        stateManager: stateManager,
      ),
      stateManager: stateManager,
      bindingEngine: bindingEngine,
      actionHandler: handler,
      themeManager: ThemeManager.instance,
      buildContext: buildContext,
    );
  }

  /// An app on the navigator key the executor reaches for, with named routes.
  Future<RenderContext> mountApp(WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      navigatorKey: NavigationActionExecutor.navigatorKey,
      routes: {
        '/': (context) {
          ctx = context;
          return const Scaffold(body: Text('home'));
        },
        '/details': (context) => const Scaffold(body: Text('details')),
        '/other': (context) => const Scaffold(body: Text('other')),
      },
    ));
    await tester.pumpAndSettle();
    return contextFor(ctx);
  }

  /// Fires the action, lets the frames run, and hands back the pending result.
  ///
  /// NOT awaited internally, and callers must not await a push. `push`,
  /// `replace`, `pushAndClear` and `openApp` all `await` the navigator's own
  /// future, which by Flutter's contract completes when the pushed route is
  /// POPPED — so the ActionResult for a push does not exist until the user
  /// comes back. Worth knowing: a document that hangs `onSuccess` off a push
  /// sees it fire on the user's RETURN, not when the screen opens. Pinned here
  /// rather than changed; it is a contract decision, and the tests below are
  /// written around it.
  Future<ActionResult> nav(
    RenderContext context,
    Map<String, dynamic> action,
  ) =>
      handler.execute(action, context);

  Future<void> settle(WidgetTester tester) => tester.pumpAndSettle();

  group('with a navigator attached', () {
    testWidgets('push opens the named route and pop comes back',
        (tester) async {
      final context = await mountApp(tester);

      nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/details'});
      await settle(tester);
      expect(find.text('details'), findsOneWidget);
      expect(find.text('home'), findsNothing);

      await nav(context, {'type': 'navigation', 'action': 'pop'});
      await settle(tester);
      expect(find.text('home'), findsOneWidget,
          reason: 'a pop that does not pop leaves a user stuck on a detail '
              'screen with a back button that does nothing');
    });

    testWidgets('the declared params arrive as route arguments', (tester) async {
      Object? received;
      await tester.pumpWidget(MaterialApp(
        navigatorKey: NavigationActionExecutor.navigatorKey,
        routes: {
          '/': (context) => const Scaffold(body: Text('home')),
          '/details': (context) {
            received = ModalRoute.of(context)!.settings.arguments;
            return const Scaffold(body: Text('details'));
          },
        },
      ));
      await tester.pumpAndSettle();

      nav(contextFor(null), {
        'type': 'navigation',
        'action': 'push',
        'route': '/details',
        'params': {'id': 7},
      });
      await settle(tester);

      expect(received, {'id': 7},
          reason: 'the destination reads its subject from the arguments; '
              'dropping them opens the right screen with no data');
    });

    testWidgets('replace swaps the current route rather than stacking',
        (tester) async {
      final context = await mountApp(tester);

      nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/details'});
      await settle(tester);
      nav(context,
          {'type': 'navigation', 'action': 'replace', 'route': '/other'});
      await settle(tester);
      expect(find.text('other'), findsOneWidget);

      await nav(context, {'type': 'navigation', 'action': 'pop'});
      await settle(tester);
      expect(find.text('home'), findsOneWidget,
          reason: 'replace removed /details, so one pop lands on home — if it '
              'had pushed instead, the user would have to press back twice');
    });

    testWidgets('popToRoot unwinds the whole stack', (tester) async {
      final context = await mountApp(tester);

      nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/details'});
      await settle(tester);
      nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/other'});
      await settle(tester);
      await nav(context, {'type': 'navigation', 'action': 'popToRoot'});
      await settle(tester);

      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('pushAndClear leaves nothing to go back to', (tester) async {
      final context = await mountApp(tester);

      nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/details'});
      await settle(tester);
      nav(context,
          {'type': 'navigation', 'action': 'pushAndClear', 'route': '/other'});
      await settle(tester);
      expect(find.text('other'), findsOneWidget);

      final navigator = NavigationActionExecutor.navigatorKey.currentState!;
      expect(navigator.canPop(), isFalse,
          reason: 'this is what a sign-out or a completed onboarding uses; a '
              'back button into the cleared flow is the bug');
    });

    testWidgets('an unknown action is refused by name', (tester) async {
      final context = await mountApp(tester);
      final result =
          await nav(context, {'type': 'navigation', 'action': 'teleport'});

      expect(result.success, isFalse);
      expect(result.error, contains('teleport'),
          reason: 'with a navigator present the switch is reached, and a typo '
              'has to be named rather than silently doing nothing');
    });

    testWidgets('setIndex needs a shell, and says which piece is missing',
        (tester) async {
      final context = await mountApp(tester);

      final noIndex =
          await nav(context, {'type': 'navigation', 'action': 'setIndex'});
      expect(noIndex.success, isFalse);
      expect(noIndex.error, contains('index'));

      final withIndex = await nav(context,
          {'type': 'navigation', 'action': 'setIndex', 'index': 2});
      expect(withIndex.success, isFalse);
      expect(withIndex.error, contains('navigation handler'),
          reason: 'index-based navigation belongs to the shell that owns the '
              'tab strip; the runtime cannot guess it');
    });

    testWidgets('a route that does not exist fails as a reported error',
        (tester) async {
      final context = await mountApp(tester);
      final result = await nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/nowhere'});
      await settle(tester);
      tester.takeException();

      expect(result.success, isFalse);
      expect(result.error, contains('Navigation failed'),
          reason: 'an unregistered route throws inside the navigator, and the '
              'document has to receive that as an answer rather than as a '
              'crash out of a button');
    });
  });

  group('openApp and exitApp', () {
    testWidgets('openApp hands off to the host callback when one is wired',
        (tester) async {
      final calls = <List<String?>>[];
      NavigationActionExecutor.setOnOpenAppCallback(
          (appId, route) => calls.add([appId, route]));

      final context = await mountApp(tester);
      final result = await nav(context, {
        'type': 'navigation',
        'action': 'openApp',
        'appId': 'app-7',
        'route': '/app/7',
      });

      expect(result.success, isTrue);
      expect(calls.single, ['app-7', '/app/7']);
      expect(find.text('home'), findsOneWidget,
          reason: 'the host owns the transition — the runtime must not also '
              'push its own route, or the app opens twice');
    });

    testWidgets('with no host callback it clears the stack and opens the route '
        'itself', (tester) async {
      final context = await mountApp(tester);

      nav(context,
          {'type': 'navigation', 'action': 'openApp', 'route': '/details'});
      await settle(tester);

      expect(find.text('details'), findsOneWidget);
      expect(NavigationActionExecutor.navigatorKey.currentState!.canPop(), isFalse,
          reason: '§4.3.1 — leaving the dashboard behind the app would let a '
              'back gesture drop out of the app that was just opened');
    });

    testWidgets('exitApp calls the host callback', (tester) async {
      var exits = 0;
      NavigationActionExecutor.setOnExitCallback(() => exits++);
      expect(NavigationActionExecutor.hasOnExit, isTrue);

      final context = await mountApp(tester);
      final result =
          await nav(context, {'type': 'navigation', 'action': 'exitApp'});

      expect(result.success, isTrue);
      expect(exits, 1);
    });

    testWidgets('exitApp with nobody listening is still an answer, not a crash',
        (tester) async {
      final context = await mountApp(tester);
      expect(NavigationActionExecutor.hasOnExit, isFalse);

      final result =
          await nav(context, {'type': 'navigation', 'action': 'exitApp'});
      expect(result.success, isTrue);
      expect(find.text('home'), findsOneWidget);
    });
  });

  group('a host navigation handler', () {
    testWidgets('takes the route when it accepts it, and the navigator never '
        'moves', (tester) async {
      final context = await mountApp(tester);
      final taken = <String>[];
      handler.registerNavigationHandler((action, route, params) {
        taken.add(route);
        return true;
      });

      final result = await nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/details'});
      await settle(tester);

      expect(result.success, isTrue);
      expect(taken, ['/details']);
      expect(find.text('home'), findsOneWidget,
          reason: 'a handler that accepted the route has already shown it its '
              'own way; pushing as well would stack two screens');
    });

    testWidgets('declining hands the route to the navigator', (tester) async {
      final context = await mountApp(tester);
      handler.registerNavigationHandler((action, route, params) => false);

      nav(context,
          {'type': 'navigation', 'action': 'push', 'route': '/details'});
      await settle(tester);

      expect(find.text('details'), findsOneWidget,
          reason: 'false means "not mine" — a page not pinned to a tab strip '
              'still has to be reachable from a button or a deep link');
    });
  });

  group('the confirmation gate', () {
    // A confirmation is the host's window (spec 04 §4.12): the runtime asks
    // the host's confirmation part and opens nothing itself.
    late _Confirm confirm;

    setUp(() {
      confirm = _Confirm();
      handler.capabilitiesSource = () => RuntimeCapabilities(confirm: confirm);
    });

    test('a client action with requireConfirmation asks the host first, and '
        'declining stops it', () async {
      confirm.answer = false;

      final result = await handler.execute({
        'type': 'client.exec',
        'requireConfirmation': true,
        'command': 'rm -rf /',
      }, contextFor(null));

      expect(confirm.asked, [null],
          reason: 'with no sentence of the document\'s the host asks in its '
              'own words');
      expect(result.success, isFalse);
      expect(result.errorCode, 'CANCELED',
          reason: 'the whole point of the gate: declining has to stop the '
              'action');
    });

    test('confirmMessage is what the host is handed', () async {
      confirm.answer = false;

      await handler.execute({
        'type': 'client.exec',
        'confirmMessage': 'This will delete the archive. Continue?',
        'command': 'rm archive',
      }, contextFor(null));

      expect(confirm.asked, ['This will delete the archive. Continue?'],
          reason: 'a generic "are you sure" tells the user nothing about what '
              'they are agreeing to');
    });

    test('confirming carries the action on to the operation', () async {
      confirm.answer = true;

      final result = await handler.execute({
        'type': 'client.exec',
        'requireConfirmation': true,
        'command': 'ls',
      }, contextFor(null));

      // This host supplies no part that runs commands, so the two outcomes
      // are told apart by the code alone.
      expect(confirm.asked, hasLength(1));
      expect(result.errorCode, 'UNSUPPORTED',
          reason: 'the two answers have to lead somewhere different — a '
              'confirmation that ends the action the way declining does is a '
              'gate that only ever refuses');
    });

    test('with no confirmation part the action is not performed', () async {
      handler.capabilitiesSource = () => RuntimeCapabilities.none;

      final result = await handler.execute({
        'type': 'client.getSystemInfo',
        'requireConfirmation': true,
      }, contextFor(null));

      expect(result.success, isFalse);
      expect(result.errorCode, 'UNSUPPORTED',
          reason: 'nobody was there to ask, so nobody agreed');
    });

    test('a non-client action is never gated', () async {
      final result = await handler.execute({
        'type': 'state',
        'action': 'set',
        'binding': 'x',
        'value': 1,
        'requireConfirmation': true,
      }, contextFor(null));

      expect(confirm.asked, isEmpty,
          reason: 'setting state is not a capability; a question in front of '
              'it would train the user to agree without reading');
      expect(result.success, isTrue);
      expect(stateManager.get('x'), 1);
    });
  });
}

/// A host confirmation part that records what it is asked.
class _Confirm implements ConfirmPort {
  bool answer = false;
  final List<String?> asked = [];

  @override
  Future<bool> confirm(HostRequest request, {String? message}) async {
    asked.add(message);
    return answer;
  }
}
