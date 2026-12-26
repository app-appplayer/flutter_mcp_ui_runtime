/// How the host is called, and what comes back.
library host_gate;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_mcp_ui_core/flutter_mcp_ui_core.dart' show DslRule;

import '../actions/dispatch_origin.dart';
import '../capabilities/runtime_capabilities.dart';
import 'document_scope.dart';
import 'failure_reporter.dart';
import 'host_closing.dart';
import 'host_parts.dart';
import 'live_runs.dart';

/// One operation a document asks of the host.
class HostOperation {
  HostOperation(
    this.action, {
    required this.scope,
    this.category,
    this.target = HostTarget.none,
    this.params = const {},
    bool? userInitiated,
    this.surface,
    this.confirm,
    this.call,
    this.wait,
    this.awaited,
    this.reports = false,
    this.handledByDocument = false,
  }) : userInitiated = userInitiated ??
            DispatchOrigin.current == DispatchOrigin.act;

  /// Its name, as the host reads it: `client.readFile`, `fileInput`.
  final String action;
  final DocumentScope scope;

  /// The permission category it falls under (08 §8.4.1).
  final String? category;
  final HostTarget target;
  final Map<String, Object?> params;

  /// Whether a person's act began it.
  final bool userInitiated;

  /// Where on screen it was asked for.
  final BuildContext? surface;

  /// Asked of the person first; null where the document asks for none.
  final ConfirmRequest? confirm;

  /// Identity of the action it belongs to, where that makes several calls
  /// ([HostRequest.call]).
  final Object? call;

  /// The wait or the group of actions it is performed in: with that ended,
  /// nothing waits for its answer.
  final LiveRun? wait;

  /// Whether it is still waited for ([HostRequest.isAwaited]). The gate tells
  /// it by the scope and [wait] where this is null.
  final bool Function()? awaited;

  /// Whether the gate reports its failure: for a widget's own operation,
  /// which no action reports.
  final bool reports;
  final bool handledByDocument;
}

/// `confirmMessage` and `requireConfirmation` of an action (04 §4.12).
class ConfirmRequest {
  const ConfirmRequest([this.message]);

  final String? message;
}

/// A failure the host named no code for, in a document whose version gives
/// it none (08 §8.2.5).
class UnnamedFailure implements Exception {
  const UnnamedFailure(this.message, this.cause);

  final String message;
  final Object cause;

  @override
  String toString() => message;
}

/// The one way from a document to the host's parts.
class HostGate {
  HostGate(this._capabilities, this._runs);

  final RuntimeCapabilities Function() _capabilities;
  final LiveRuns _runs;

  /// The request [operation] is put to the host as.
  static HostRequest requestOf(HostOperation operation,
      {bool Function()? awaited}) {
    final surface = operation.surface;
    return HostRequest(
      action: operation.action,
      permission: operation.category,
      target: operation.target,
      params: operation.params,
      scope: operation.scope.permission,
      userInitiated: operation.userInitiated,
      context: surface != null && surface.mounted ? surface : null,
      call: operation.call,
      awaited: awaited ?? operation.awaited,
    );
  }

  /// [requestOf], knowing whether what asks still waits. One that is part of
  /// a longer run is waited for while that is under way.
  HostRequest _asked(HostOperation operation, {LiveRun? within}) {
    final inScope = operation.awaited ??
        (within == null ? _runs.awaitedIn(operation.scope) : null);
    final wait = operation.wait;
    return requestOf(operation, awaited: () {
      if (wait != null && wait.isEnded) return false;
      return within == null ? inScope!() : within.isLive;
    });
  }

  /// Performs [operation] through [part] and completes with its answer. What
  /// goes wrong is thrown as a [HostError], or an [UnnamedFailure] where the
  /// document's version gives it no code.
  ///
  /// A taker the host registered for the action is asked first where
  /// [taken] says what its answer means. [what] is said in front of a
  /// failure the host gave no words of its own.
  Future<T> call<P extends Object, T>(
    HostOperation operation,
    P? part,
    Future<T> Function(P part, HostRequest request) perform, {
    T Function(Object? data)? taken,
    String? what,
    LiveRun? within,
  }) =>
      _guarded(operation, () async {
        final request = _asked(operation, within: within);
        await _confirm(operation, request);
        if (taken != null) {
          final answer =
              await _capabilities().clientActions[operation.action]?.call(request);
          if (answer != null) return taken(openEnvelope(answer));
        }
        return perform(_present(part, operation), request);
      }, what: what, within: within);

  /// Asks the person what [operation] has to have confirmed (04 §4.12);
  /// completes where they agreed.
  Future<void> confirm(HostOperation operation) =>
      _guarded(operation, () => _confirm(operation, _asked(operation)),
          what: 'confirmation');

  /// Offers a channel to the host whole: its stream, or null where the host
  /// leaves the channel to its parts.
  /// It belongs to the run it is taken [within].
  Future<HostStream<Object?>?> takeChannel(HostOperation operation,
          {LiveRun? within}) async =>
      _capabilities()
          .clientChannels[operation.action]
          ?.call(_asked(operation, within: within));

  /// Opens something that goes on. The stream is one of the document's runs:
  /// it ends with its page and with a revocation, and closing it ends the
  /// run. A stream that is part of a longer run is opened [within] it.
  Future<HostStream<T>> open<P extends Object, T>(
    HostOperation operation,
    P? part,
    Future<HostStream<T>> Function(P part, HostRequest request) start, {
    LiveRun? within,
    String? what,
  }) =>
      _guarded(operation, () async {
        final request = _asked(operation, within: within);
        await _confirm(operation, request);
        final stream = await start(_present(part, operation), request);
        if (within != null) return stream;
        if (!request.isAwaited) {
          // It opened for nobody.
          unawaited(stream.close().catchError((Object _) {}));
          throw HostError.withdrawn(operation.action);
        }
        return _followed(operation, stream);
      }, within: within, what: what);

  HostStream<T> _followed<T>(HostOperation operation, HostStream<T> stream) {
    final events = StreamController<T>(sync: true);
    late final StreamSubscription<T> source;
    late final LiveRun run;
    run = _run(operation, endsWithOwner: true, onEnd: (end) {
      if (end == LiveRunEnd.revoked) events.addError(_revoked(operation));
      unawaited(source.cancel());
      unawaited(stream.close().catchError((Object _) {}));
      unawaited(events.close());
    });
    source = stream.events.listen(events.add, onError: events.addError,
        onDone: () {
      run.done();
      events.close();
    });
    return HostStream<T>(events.stream, () async {
      run.done();
      await hostClosed(stream.close());
      // What was on its way as it closed is delivered first.
      await Future<void>.value();
      unawaited(source.cancel());
      if (!events.isClosed) unawaited(events.close());
    }, ready: stream.ready);
  }

  LiveRun _run(HostOperation operation,
          {bool endsWithOwner = false,
          void Function(LiveRunEnd end)? onEnd}) =>
      _runs.add(operation.scope,
          id: operation.action,
          category: operation.category,
          target: operation.target.decisionScope,
          endsWithOwner: endsWithOwner,
          onEnd: onEnd);

  static P _present<P extends Object>(P? part, HostOperation operation) =>
      part ??
      (throw HostError.unsupported(
          'The host provides no part for "${operation.action}"'));

  Future<void> _confirm(HostOperation operation, HostRequest request) async {
    final confirm = operation.confirm;
    if (confirm == null) return;
    final part = _capabilities().confirm;
    if (part == null) {
      throw const HostError.unsupported(
          'The host provides no part for "confirmation"');
    }
    final confirmed = await part.confirm(request, message: confirm.message);
    // Agreed to or not, it is of no use to what is gone.
    request.requireAwaited();
    if (!confirmed) {
      throw const HostError(
          HostErrorCodes.cancelled, 'Action cancelled by user');
    }
  }

  static HostError _revoked(HostOperation operation) =>
      HostError.denied('Permission "${operation.category}" was revoked');

  /// Runs [body] until it answers or its permission is revoked, and names
  /// what it throws.
  Future<T> _guarded<T>(HostOperation operation, Future<T> Function() body,
      {LiveRun? within, String? what}) async {
    final run =
        within == null && operation.category != null ? _run(operation) : null;
    try {
      if (run == null) return await body();
      final answer = Completer<T>();
      unawaited(run.ended.then((end) {
        if (answer.isCompleted) return;
        answer.completeError(end == LiveRunEnd.revoked
            ? _revoked(operation)
            : HostError.withdrawn(operation.action));
      }));
      unawaited(Future<T>.sync(body).then((value) {
        if (!answer.isCompleted) answer.complete(value);
      }, onError: (Object error, StackTrace stack) {
        if (!answer.isCompleted) answer.completeError(error, stack);
      }));
      return await answer.future;
    } catch (error, stack) {
      final failure = named(error, operation.scope, what: what);
      final isWithdrawn = failure is HostError && failure.isWithdrawn;
      if (operation.reports && !isWithdrawn) {
        FailureReporter(_capabilities).report(
          operation.scope,
          failure is HostError
              ? failure.message
              : (failure as UnnamedFailure).message,
          // The declared version decides what the document hears; the host
          // is always told a code.
          code: failure is HostError ? failure.code : HostErrorCodes.failed,
          action: operation.action,
          handledByDocument: operation.handledByDocument,
          error: error,
          stackTrace: stack,
        );
      }
      Error.throwWithStackTrace(failure, stack);
    } finally {
      run?.done();
    }
  }

  /// [error] as the failure a document hears of (08 §8.2.5).
  static Exception named(Object error, DocumentScope scope, {String? what}) {
    if (error is HostError) return error;
    if (error is UnnamedFailure) return error;
    final message =
        what == null || error is _Worded ? '$error' : '$what: $error';
    return DslRule.failureCodes.holds(scope.dslVersion)
        ? HostError(HostErrorCodes.failed, message)
        : UnnamedFailure(message, error);
  }

  static const Set<String> _envelopeKeys = {
    'success',
    'data',
    'error',
    'timestamp',
  };

  /// What a host that took an action returned. A map with a boolean
  /// `success` and nothing an envelope does not have is the result envelope
  /// (08 §8.2.5) and is opened; any other map is the data itself — that of
  /// `client.exec` has a `success` of its own beside `code` and `stdout`.
  static Object? openEnvelope(Map<String, Object?> answer) {
    final success = answer['success'];
    if (success is! bool || !answer.keys.every(_envelopeKeys.contains)) {
      return answer;
    }
    if (success) return answer['data'];
    final error = answer['error'];
    final message =
        (error is Map ? error['message'] : error)?.toString() ?? 'Unknown error';
    final code = error is Map ? error['code'] : null;
    if (code == null) throw _Worded(message);
    final details = (error as Map)['details'];
    throw HostError('$code', message,
        details: details is Map ? Map<String, Object?>.from(details) : null);
  }
}

/// A failure whose words are the host's and whose code it left out.
class _Worded implements Exception {
  const _Worded(this.message);
  final String message;

  @override
  String toString() => message;
}
