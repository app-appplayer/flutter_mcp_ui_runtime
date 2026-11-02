import 'dart:async';

import 'package:flutter_mcp_ui_runtime/flutter_mcp_ui_runtime.dart';
import 'package:flutter_mcp_ui_runtime/src/actions/action_handler.dart';
import 'package:flutter_mcp_ui_runtime/src/models/ui_definition.dart'
    show BackgroundServiceType;
import 'package:flutter_mcp_ui_runtime/src/state/state_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// 01 §1.2.1 / schema `ServiceDefinition`: `params` may carry bindings and the
/// result goes to `binding`. The runtime passed `params` through unresolved and
/// only knew the result target as `resultPath`.
void main() {
  test('`binding` is read as the result target, `resultPath` still works', () {
    final a = BackgroundServiceDefinition.fromJson('a', {
      'kind': 'polling',
      'tool': 't',
      'binding': 'app.out',
    });
    final b = BackgroundServiceDefinition.fromJson('b', {
      'kind': 'polling',
      'tool': 't',
      'resultPath': 'app.old',
    });
    expect(a.resultPath, 'app.out');
    expect(b.resultPath, 'app.old');
  });

  test('params are resolved when the tool is called, and the result stored',
      () async {
    final state = StateManager()..initialize({'q': 'first', 'out': null});
    final handler = ActionHandler();
    final calls = <Map<String, dynamic>>[];
    handler.registerToolExecutor('search', (Map<String, dynamic> params) async {
      calls.add(params);
      return 'result-for-${params['query']}';
    });

    final manager = BackgroundServiceManager(
      actionHandler: handler,
      stateManager: state,
      paramsResolver: (params) => {
        for (final e in params.entries)
          e.key: e.value == '{{q}}' ? state.get('q') : e.value,
      },
    );
    addTearDown(manager.dispose);

    await manager.startService(
      's',
      BackgroundServiceDefinition(
        id: 's',
        type: BackgroundServiceType.oneoff,
        tool: 'search',
        params: {'query': '{{q}}', 'limit': 5},
        resultPath: 'out',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(calls, [
      {'query': 'first', 'limit': 5},
    ]);
    expect(state.get('out'), 'result-for-first');
  });
}
