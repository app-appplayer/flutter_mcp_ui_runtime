import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/binding/binding_engine.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/render_context.dart';
import 'package:flutter_mcp_ui_runtime/src/renderer/renderer.dart';
import 'package:flutter_mcp_ui_runtime/src/runtime/widget_registry.dart';
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_mcp_ui_runtime/src/theme/theme_manager.dart';

/// An action handler and a context to dispatch into, for a document that
/// declares [version], over whatever host parts a test sets.
class ActionBench {
  ActionBench({String version = '1.5'}) {
    engine = BindingEngine();
    state = StateManager()..initialize(<String, dynamic>{});
    handler = ActionHandler()
      ..capabilitiesSource = (() => parts)
      ..dslVersion = version;
    context = RenderContext(
      renderer: Renderer(
        widgetRegistry: WidgetRegistry(),
        bindingEngine: engine,
        actionHandler: handler,
        stateManager: state,
      ),
      stateManager: state,
      bindingEngine: engine,
      actionHandler: handler,
      themeManager: ThemeManager(),
    );
  }

  late final BindingEngine engine;
  late final StateManager state;
  late final ActionHandler handler;
  late final RenderContext context;
  RuntimeCapabilities parts = RuntimeCapabilities.none;

  /// Runs [action]; what its `onSuccess` or `onError` saw is under `seen`.
  Future<ActionResult> run(Map<String, dynamic> action) {
    Map<String, dynamic> keep(String slot) => {
          'type': 'state',
          'action': 'set',
          'binding': 'seen.$slot',
          'value': '{{event}}',
        };
    state.set('seen', <String, dynamic>{});
    return handler.execute({
      ...action,
      'onSuccess': action['onSuccess'] ?? keep('success'),
      'onError': action['onError'] ?? keep('error'),
    }, context);
  }

  dynamic seen(String path) => state.get<dynamic>('seen.$path');
}

/// Files held in memory, by path.
class MemoryFiles implements FilePort {
  final Map<String, List<int>> held = {};
  List<PickedFile> chosen = const [];
  final List<HostRequest> asked = [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);

  @override
  Future<FileStat> stat(HostRequest request) async {
    asked.add(request);
    final bytes = held[request.target.path];
    return FileStat(exists: bytes != null, size: bytes?.length);
  }

  @override
  Future<Uint8List> read(HostRequest request,
      {int offset = 0, int? length}) async {
    final bytes = held[request.target.path]!;
    return Uint8List.fromList(
        bytes.sublist(offset, offset + (length ?? bytes.length - offset)));
  }

  @override
  Future<void> write(HostRequest request, Uint8List bytes,
      {bool append = false, bool createDirectory = true}) async {
    held[request.target.path!] = bytes;
  }

  @override
  Future<List<PickedFile>> pick(
          HostRequest request, FilePickOptions options) async =>
      chosen;
}

class ScriptedHttp implements HttpPort {
  String contentType = 'application/json';
  String body = '{"a":1}';
  HttpExchange? sent;
  Completer<void>? hold;

  @override
  Future<HttpAnswer> send(HostRequest request, HttpExchange exchange) async {
    sent = exchange;
    await hold?.future;
    return HttpAnswer(
      status: 200,
      headers: {'Content-Type': contentType},
      body: Uint8List.fromList(utf8.encode(body)),
    );
  }
}

class ScriptedProcess implements ProcessPort {
  bool timedOut = false;
  Object? timeoutGiven = 'nothing';
  Completer<void>? hold;

  @override
  Future<ProcessAnswer> run(HostRequest request,
      {String? workingDirectory,
      Map<String, String>? environment,
      Duration? timeout}) async {
    timeoutGiven = timeout;
    await hold?.future;
    return ProcessAnswer(exitCode: 0, stdout: 'out', timedOut: timedOut);
  }
}

class ScriptedConfirm implements ConfirmPort {
  ScriptedConfirm(this.answer);
  final Object answer;
  int asked = 0;

  @override
  Future<bool> confirm(HostRequest request, {String? message}) async {
    asked++;
    if (answer is bool) return answer as bool;
    throw answer;
  }
}

class MemoryStorage implements StoragePort {
  final Map<String?, Object?> held = {};

  @override
  Future<bool> contains(HostRequest request) async =>
      held.containsKey(request.target.key);

  @override
  Future<Object?> get(HostRequest request) async => held[request.target.key];

  @override
  Future<void> set(HostRequest request, Object? value) async {
    held[request.target.key] = value;
  }

  @override
  Future<void> remove(HostRequest request) async {
    held.remove(request.target.key);
  }
}
