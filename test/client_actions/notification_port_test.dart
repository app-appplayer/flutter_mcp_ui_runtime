// `client.notification` through the host's NotificationPort (spec §4.12.9):
// the request the port receives, each outcome's envelope, and the refusal
// on a host that wired no port.

import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/capabilities/runtime_capabilities.dart';
import 'package:flutter_mcp_ui_runtime/src/client_actions/executors/system_action_executor.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/conformance_claim.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/runtime_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/built_in_calls.dart';

class _Port implements NotificationPort {
  _Port(this.answer);

  final Future<NotificationFailure?> Function() answer;
  final List<NotificationRequest> posted = [];

  @override
  Future<NotificationFailure?> post(NotificationRequest request) {
    posted.add(request);
    return answer();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RuntimeEngine engine;
  late RenderContext context;
  final executor = SystemActionExecutor();

  setUp(() async {
    final state = StateManager()..initialize(<String, dynamic>{});
    final binding = BindingEngine();
    final actions = ActionHandler();
    engine = RuntimeEngine(enableDebugMode: false);
    await engine.initialize(definition: {
      'type': 'page',
      'content': {'type': 'box'},
    });
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: WidgetRegistry(),
        bindingEngine: binding,
        actionHandler: actions,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: binding,
      actionHandler: actions,
      themeManager: ThemeManager(),
      engine: engine,
    );
  });

  tearDown(() => engine.destroy());

  test('the port receives title, body, icon and severity as written', () async {
    final port = _Port(() async => null);
    engine.capabilities = RuntimeCapabilities(notification: port);

    final r = await executor.showNotification(const {
      'title': 'Download Complete',
      'body': 'File saved',
      'icon': 'check_circle',
      'severity': 'success',
    }, context,
          requestOf('client.notification', const {}, context));

    expect(r.success, isTrue);
    expect(r.data, {'shown': true});
    final sent = port.posted.single;
    expect(sent.title, 'Download Complete');
    expect(sent.body, 'File saved');
    expect(sent.icon, 'check_circle');
    expect(sent.severity, 'success');
  });

  test('`message` is read for the body (CA-05); `body` wins when both are set',
      () async {
    final port = _Port(() async => null);
    engine.capabilities = RuntimeCapabilities(notification: port);

    await executor.showNotification(
        const {'title': 'T', 'message': 'from message'}, context,
          requestOf('client.notification', const {}, context));
    await executor.showNotification(
        const {'title': 'T', 'body': 'from body', 'message': 'ignored'},
        context,
          requestOf('client.notification', const {}, context));

    expect(port.posted.map((r) => r.body), ['from message', 'from body']);
    expect(port.posted.first.icon, isNull,
        reason: 'an absent icon must not be invented');
  });

  for (final (failure, code) in const [
    (NotificationFailure.permissionDenied, 'NOTIFICATION_PERMISSION_DENIED'),
    (NotificationFailure.disabled, 'NOTIFICATION_DISABLED'),
    (NotificationFailure.failed, 'NOTIFICATION_FAILED'),
  ]) {
    test('a $failure answer reaches the document as $code', () async {
      engine.capabilities =
          RuntimeCapabilities(notification: _Port(() async => failure));

      final r = await executor
          .showNotification(const {'title': 'T', 'body': 'B'}, context,
          requestOf('client.notification', const {}, context));

      expect(r.success, isFalse);
      expect(r.errorCode, code);
      expect(r.errorDetails?['shown'], isFalse);
    });
  }

  test('a port that throws is NOTIFICATION_FAILED, never success', () async {
    engine.capabilities = RuntimeCapabilities(
        notification: _Port(() async => throw StateError('channel gone')));

    final r = await executor.showNotification(const {'title': 'T'}, context,
          requestOf('client.notification', const {}, context));

    expect(r.success, isFalse);
    expect(r.errorCode, 'NOTIFICATION_FAILED');
    expect(r.errorDetails?['reason'], contains('channel gone'));
  });

  test('no port: UNSUPPORTED, and nothing claims it was shown', () async {
    engine.capabilities = RuntimeCapabilities.none;

    final r = await executor
        .showNotification(const {'title': 'T', 'body': 'B'}, context,
          requestOf('client.notification', const {}, context));

    expect(r.success, isFalse);
    expect(r.errorCode, 'UNSUPPORTED');
    expect(r.errorDetails?['shown'], isFalse);
  });

  test('the declared set and the conformance claim follow the port', () {
    expect(ConformanceClaim.of(engine).optional['notification'], isFalse);

    engine.capabilities =
        RuntimeCapabilities(notification: _Port(() async => null));

    expect(
        engine.capabilities.supports(RuntimeCapability.notification), isTrue);
    expect(ConformanceClaim.of(engine).optional['notification'], isTrue);
    expect(RuntimeCapabilities.none.supports(RuntimeCapability.notification),
        isFalse);
  });
}
