/// An action on its way to the host, and its result as an action's.
library host_action;

import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;

import '../actions/action_result.dart';
import '../host/document_scope.dart';
import '../host/host_gate.dart';
import '../host/host_parts.dart';

/// One action put to the host through the [gate].
class HostAction {
  const HostAction(this.gate, this.operation);

  final HostGate gate;
  final HostOperation operation;

  DocumentScope get scope => operation.scope;

  bool holds(DslRule rule) => rule.holds(scope.dslVersion);

  /// Performs the action through [part], unless the host takes it whole.
  /// [what] is said in front of a failure the host gave no words of its own.
  Future<ActionResult> through<P extends Object>(
    P? part,
    String what,
    Future<ActionResult> Function(P part, HostRequest request) perform,
  ) =>
      resultOf(() => gate.call<P, ActionResult>(operation, part, perform,
          taken: (data) => ActionResult.success(data: data), what: what));

  /// An action whose own parameters cannot be performed: one is missing or
  /// names nothing the action takes. A document of a version that knows no
  /// such code receives [before], or none.
  ActionResult invalid(String message,
          {String? before, Map<String, dynamic>? details}) =>
      ActionResult.error(
        message,
        errorCode: holds(DslRule.failureCodes)
            ? HostErrorCodes.invalidParams
            : before,
        errorDetails: details,
      );

  /// The host tried and the action failed for a reason it named no code for
  /// (08 §8.2.5).
  ActionResult failed(String message) => ActionResult.error(message,
      errorCode: holds(DslRule.failureCodes) ? HostErrorCodes.failed : null);

  /// What the gate answers, as the result of an action: a failure keeps the
  /// host's code, message and details.
  static Future<ActionResult> resultOf(
      Future<ActionResult> Function() call) async {
    try {
      return await call();
    } on HostError catch (error) {
      final details = error.details;
      return ActionResult.error(
        error.message,
        errorCode: error.code,
        errorDetails:
            details == null ? null : Map<String, dynamic>.from(details),
      );
    } on UnnamedFailure catch (error) {
      return ActionResult.error(error.message);
    }
  }
}
