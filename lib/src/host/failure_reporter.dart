/// The one way a failure reaches the host (06 §6.6.7).
library failure_reporter;

import '../capabilities/runtime_capabilities.dart';
import 'document_scope.dart';
import 'host_parts.dart';

class FailureReporter {
  const FailureReporter(this._capabilities);

  final RuntimeCapabilities Function() _capabilities;

  /// Tells the host's failure part, where there is one. What a person or a
  /// `cancel` ended is not a failure. The runtime shows nothing either way.
  void report(
    DocumentScope scope,
    String message, {
    String? code,
    String? action,
    bool handledByDocument = false,
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (code == HostErrorCodes.cancelled || code == 'CANCELLED') return;
    _capabilities().failures?.report(HostFailure(
          message: message,
          code: code,
          action: action,
          scope: scope.permission,
          handledByDocument: handledByDocument,
          error: error,
          stackTrace: stackTrace,
        ));
  }
}
